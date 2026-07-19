local config = require("gloss.config")

local M = {}

--- 翻译并显示。编排逻辑（取词/退 visual/缓存/请求/显示）在 gloss.translate，
--- 这里只做门面转发——那部分够长，独立成模块（SPEC 9：超 150 行就该拆）。
--- @param opts table|nil { model?, target?, mode? = "word"|"selection" }
M.translate = require("gloss.translate")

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

return M
