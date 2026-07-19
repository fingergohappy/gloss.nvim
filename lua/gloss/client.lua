local sse = require("gloss.sse")

local PROTOCOLS = {
  openai = require("gloss.protocol.openai"),
  anthropic = require("gloss.protocol.anthropic"),
}

local M = {}

local inflight = nil ---@type table|nil vim.system 的 handle
local generation = 0

--- 杀掉在途请求。一次只允许一个（SPEC 6.6）。
--- 被 kill 的进程的 completion 回调**仍然会触发**，所以用自增的 generation 让
--- 旧回调认出自己已过期。不能用一个布尔标记：新请求会把它重置回 false，旧回调
--- 到达时便认不出自己该闭嘴，于是把"请求失败"报到新请求的浮窗上。
function M.cancel()
  generation = generation + 1
  if inflight then
    pcall(function()
      inflight:kill(9)
    end)
    inflight = nil
  end
end

local function fail(opts, partial, msg)
  opts.on_done(partial, msg)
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
  local function stale()
    return gen ~= generation
  end

  local profile = opts.profile
  local proto = PROTOCOLS[profile.protocol]
  local key = os.getenv(profile.api_key_env)
  if not key or key == "" then
    return fail(opts, nil, ("gloss: 读取 API key: 环境变量 %s 未设置"):format(profile.api_key_env))
  end

  local ok, args = pcall(proto.build_args, profile, opts.system_prompt, opts.text, opts.stream)
  if not ok then
    return fail(opts, nil, "gloss: 构造请求: " .. tostring(args))
  end

  local acc, raw, state = {}, {}, sse.new()
  local saw_done = false
  local sys_opts = { text = true, timeout = opts.timeout_ms }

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
    sys_opts.stdout = function(err, chunk)
      if err or not chunk or stale() then
        return
      end
      raw[#raw + 1] = chunk
      if consume(sse.feed(state, chunk)) then
        vim.schedule(function()
          if not stale() then
            opts.on_delta(table.concat(acc))
          end
        end)
      end
    end
  end

  local cmd = { "curl" }
  vim.list_extend(cmd, args)

  inflight = vim.system(cmd, sys_opts, function(res)
    vim.schedule(function()
      if stale() then
        return
      end
      inflight = nil
      if opts.stream then
        consume(sse.flush(state))
      end
      local partial = opts.stream and table.concat(acc) or nil
      if partial == "" then
        partial = nil
      end

      if res.code ~= 0 then
        -- 超时被 kill 时 curl 不是正常退出，signal 非 0；此时 stderr 通常为空，
        -- 只报退出码用户会一头雾水，所以把 timeout_ms 明说出来（SPEC 6.5）。
        if res.signal and res.signal ~= 0 then
          return fail(opts, partial, ("gloss: 请求: 超时（timeout_ms=%d）"):format(opts.timeout_ms))
        end
        local stderr = vim.trim(res.stderr or "")
        return fail(opts, partial, ("gloss: 请求: curl 退出码 %d: %s"):format(res.code, stderr:sub(1, 200)))
      end

      if opts.stream then
        if partial then
          -- 收到过内容但没等到终止标记：连接被中途掐断。curl 这时未必给非 0 退出码
          -- （服务端关连接可以看起来像正常结束），只有终止标记能区分"完整"与"半截"。
          if not saw_done then
            return fail(opts, partial, "gloss: 请求: 响应中断（未收到流结束标记），以上是已收到的部分")
          end
          return opts.on_done(partial)
        end
        -- 流里一个 delta 都没有：多半 HTTP 非 200，body 是 API 的错误 JSON
        return fail(opts, nil, "gloss: 请求: 流式响应无内容: " .. vim.trim(table.concat(raw)):sub(1, 200))
      end

      local text, err = proto.extract(res.stdout or "")
      if not text then
        return fail(opts, nil, "gloss: 请求: " .. (err or "未知错误"))
      end
      opts.on_done(text)
    end)
  end)
end

return M
