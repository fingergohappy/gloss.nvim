local cache = require("gloss.cache")
local client = require("gloss.client")
local config = require("gloss.config")
local select_ = require("gloss.select")
local ui = require("gloss.ui")

local M = {}

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.ERROR, { title = "gloss" })
end

--- 配置项见 SPEC 4.1。校验失败直接 error（不是 notify），让错误停在用户的
--- dotfiles 调用栈上。可重复调用，会重置 :GlossUse / :GlossLang 的会话状态。
function M.setup(opts)
  config.setup(opts)
end

--- 切换会话内激活的 profile。不写回配置文件（SPEC 4.3）。
--- @return boolean ok, string|nil err  切到不存在的 key 时 err 里列出可用 key，
--- 调用方必须把它显示出来——静默失败不可接受（SPEC 6.5）。
function M.use(name)
  if not config.options.models[name] then
    return false, ("gloss: 切换模型: %q 不存在（可用：%s）"):format(
      tostring(name), table.concat(vim.tbl_keys(config.options.models), ", "))
  end
  config.active_model = name
  return true
end

--- 切换会话内的目标语言。自由字符串，不做枚举校验——它直接插进 prompt。
function M.lang(target)
  config.active_target = target
end

--- @return table { model = "...", target = "..." } 给 statusline 用；
--- 返回的是当前**生效**值（已应用会话层覆盖），不是配置文件里的值。
function M.current()
  local r = config.resolve()
  return { model = r and r.name or "?", target = r and r.target or "?" }
end

--- 弹选择器切换 profile。
--- 用 vim.ui.select 而不是 Snacks.picker：装了 snacks / dressing / telescope
--- 任意一个都会自动接管美化，直接调 Snacks.picker 反而把用户锁死在一种 UI 上（SPEC 4.5）。
function M.pick_model()
  local names = vim.tbl_keys(config.options.models)
  table.sort(names)
  local active = M.current().model
  local pad = 0
  for _, n in ipairs(names) do
    pad = math.max(pad, vim.fn.strdisplaywidth(n))
  end
  vim.ui.select(names, {
    prompt = "gloss: 切换翻译模型",
    format_item = function(name)
      -- 补齐 key 宽度让模型名列对齐；前缀 > 标出当前激活的那个
      local gap = string.rep(" ", pad - vim.fn.strdisplaywidth(name))
      return ("%s %s%s  (%s)"):format(name == active and ">" or " ", name, gap,
        config.options.models[name].model)
    end,
  }, function(choice)
    if not choice then
      return
    end
    local ok, err = M.use(choice)
    if not ok then
      notify(err)
    else
      vim.notify(("gloss: 已切换到 %s"):format(choice), vim.log.levels.INFO, { title = "gloss" })
    end
  end)
end

--- 翻译并显示浮窗。
--- mode 缺省时按当前是否在 visual 模式判断；命令层已经知道答案，应显式传入。
--- 流式只在 selection 模式启用（SPEC 3.5）：单词响应 3~5 个字，流式收益为零。
--- @param opts table|nil { model?, target?, mode? = "word"|"selection" }
function M.translate(opts)
  opts = opts or {}
  local resolved, err = config.resolve(opts)
  if not resolved then
    return notify(err)
  end

  local mode = opts.mode or (vim.fn.mode():match("^[vV\22]") and "selection" or "word")
  local text = mode == "selection" and select_.selection() or select_.word()
  if not text or vim.trim(text) == "" then
    return notify("gloss: 取词: 光标下没有可翻译的文本", vim.log.levels.WARN)
  end

  local o = config.options
  local title = ("gloss · %s → %s"):format(resolved.name, resolved.target)

  local hit = o.cache.enabled and cache.get(text, resolved.target, resolved.name)
  if hit then
    -- 命中后一次性显示，不重放流式过程（SPEC 3.7）
    client.cancel()
    ui.set(ui.open(title, o.win), hit)
    return
  end

  local stream = o.stream and mode == "selection"
  local state = ui.open(title, o.win)
  ui.set(state, "翻译中…")

  client.request({
    profile = resolved.profile,
    system_prompt = config.system_prompt(text, resolved.target, mode),
    text = text,
    stream = stream,
    timeout_ms = o.timeout_ms,
    on_delta = function(acc)
      ui.set(state, acc) -- 全量重设，第一片自然顶掉占位符
    end,
    on_done = function(result, err2)
      if err2 then
        if result then
          ui.set(state, result)
          ui.append_error(state, err2)
        else
          ui.close()
          notify(err2)
        end
        return
      end
      ui.set(state, result)
      if o.cache.enabled then
        cache.set(text, resolved.target, resolved.name, result, o.cache.max_entries)
      end
    end,
  })
end

return M
