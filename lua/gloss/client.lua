local sse = require("gloss.sse")

local PROTOCOLS = {
  openai = require("gloss.protocol.openai"),
  anthropic = require("gloss.protocol.anthropic"),
}

local M = {}

local inflight, generation = nil, 0

--- 杀掉在途请求。一次只允许一个（SPEC 6.6）。
--- 被 kill 的进程的 completion 回调**仍然会触发**，所以用自增的 generation 让
--- 旧回调认出自己已过期。不能用一个布尔标记：新请求会把它重置回 false，旧回调
--- 到达时便认不出自己该闭嘴，于是把"请求失败"报到新请求的浮窗上。
function M.cancel()
  generation = generation + 1
  if inflight then
    pcall(function() inflight:kill(9) end)
    inflight = nil
  end
end

--- 流式用的空闲计时器：timeout_ms 在流式下的含义是"多久没有新内容到达"，
--- 而不是请求总时长。vim.system 自带的 timeout 是后者，会把正在正常吐字的流
--- 一起砍掉 —— 长文本翻译本来就要几十秒，用总时长卡它等于给译文设了长度上限
--- （实测 30 段英文在默认 10 s 处被砍，译文只出了一半）。
--- @return table { arm = fun(), stop = fun() } arm 可重复调用，每次重新计时
local function idle_watch(ms, on_timeout)
  local timer = vim.uv.new_timer()
  return {
    arm = function()
      if timer then timer:stop(); timer:start(ms, 0, on_timeout) end
    end,
    stop = function()
      if timer then timer:stop(); timer:close(); timer = nil end
    end,
  }
end

--- 发起一次翻译请求。
--- on_delta 只在 stream 为 true 时调用，参数是**累积到目前为止的全文**（不是增量），
--- 这样 UI 端全量重设即可，不必自己拼接。
--- 所有回调都已过 vim.schedule：vim.system 的回调在 libuv 线程，直接碰 vim.api
--- 会报 E5560（SPEC 7.1），流式每一片都有这个问题。
--- @param opts table { profile, system_prompt, text, stream, timeout_ms, on_delta, on_done }
--- on_done(text, err)：err 非 nil 时 text 可能仍有值（流式中途失败的已收到部分）。
function M.request(opts)
  M.cancel()
  local gen = generation
  local function stale() return gen ~= generation end

  local profile = opts.profile
  local proto = PROTOCOLS[profile.protocol]
  local key = os.getenv(profile.api_key_env)
  if not key or key == "" then
    return opts.on_done(nil, ("gloss: 读取 API key: 环境变量 %s 未设置"):format(profile.api_key_env))
  end

  local ok, args = pcall(proto.build_args, profile, opts.system_prompt, opts.text, opts.stream)
  if not ok then
    return opts.on_done(nil, "gloss: 构造请求: " .. tostring(args))
  end

  local acc, raw, state = {}, {}, sse.new()
  local saw_done, went_idle = false, false
  local sys_opts, watch = { text = true }, nil

  local function consume(lines)
    local pieces = {}
    for _, line in ipairs(lines) do
      local kind, chunk = proto.parse_line(line)
      if kind == "delta" then
        pieces[#pieces + 1] = chunk
      elseif kind == "done" then
        saw_done = true
      end
    end
    if #pieces > 0 then
      acc[#acc + 1] = table.concat(pieces)
      return true
    end
    return false
  end

  if opts.stream then
    watch = idle_watch(opts.timeout_ms, function()
      went_idle = true
      if inflight then pcall(function() inflight:kill(9) end) end
    end)
    sys_opts.stdout = function(err, chunk)
      if err or not chunk or stale() then return end
      watch.arm()
      raw[#raw + 1] = chunk
      if consume(sse.feed(state, chunk)) then
        vim.schedule(function()
          if not stale() then
            opts.on_delta(table.concat(acc))
          end
        end)
      end
    end
  else
    sys_opts.timeout = opts.timeout_ms -- 一次性响应没有"中途"，总时长就是正确语义
  end

  local cmd = { "curl" }
  vim.list_extend(cmd, args)

  inflight = vim.system(cmd, sys_opts, function(res)
    if watch then watch.stop() end
    vim.schedule(function()
      if stale() then return end
      inflight = nil
      if opts.stream then
        consume(sse.flush(state))
      end
      local partial = opts.stream and table.concat(acc) or nil
      if partial == "" then partial = nil end

      if went_idle then
        return opts.on_done(partial, ("gloss: 请求: %d ms 内没有收到新内容"):format(opts.timeout_ms))
      end
      if res.code ~= 0 then
        -- 超时被 kill 时 curl 不是正常退出，signal 非 0；此时 stderr 通常为空，
        -- 只报退出码用户会一头雾水，所以把 timeout_ms 明说出来（SPEC 6.5）。
        local fmt = "gloss: 请求: 超时（timeout_ms=%d）"
        if res.signal and res.signal ~= 0 then return opts.on_done(partial, fmt:format(opts.timeout_ms)) end
        local stderr = vim.trim(res.stderr or "")
        return opts.on_done(partial, ("gloss: 请求: curl 退出码 %d: %s"):format(res.code, stderr:sub(1, 200)))
      end

      if opts.stream then
        if partial then
          -- 收到过内容但没等到终止标记：连接被中途掐断。curl 这时未必给非 0 退出码
          -- （服务端关连接可以看起来像正常结束），只有终止标记能区分"完整"与"半截"。
          local msg = "gloss: 请求: 响应中断（未收到流结束标记），以上是已收到的部分"
          if not saw_done then return opts.on_done(partial, msg) end
          return opts.on_done(partial)
        end
        -- 流里一个 delta 都没有：多半 HTTP 非 200，body 是 API 的错误 JSON
        return opts.on_done(nil, "gloss: 请求: 流式响应无内容: " .. vim.trim(table.concat(raw)):sub(1, 200))
      end

      local text, err = proto.extract(res.stdout or "")
      if not text then return opts.on_done(nil, "gloss: 请求: " .. (err or "未知错误")) end
      opts.on_done(text)
    end)
  end)

  if watch then watch.arm() end -- 首字节到达前也要计时，否则连接挂住时永远不超时
end

return M
