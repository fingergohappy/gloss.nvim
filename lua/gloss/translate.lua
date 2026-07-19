local cache = require("gloss.cache")
local client = require("gloss.client")
local config = require("gloss.config")
local select_ = require("gloss.select")
local ui = require("gloss.ui")

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.ERROR, { title = "gloss" })
end

--- 翻译并显示（浮窗或虚拟文本，由 config.display 决定）。
--- mode 缺省时按当前是否在 visual 模式判断；命令层已经知道答案，应显式传入。
--- 流式只在 selection 模式启用（SPEC 3.5）：单词响应 3~5 个字，流式收益为零。
--- @param opts table|nil { model?, target?, mode? = "word"|"selection" }
return function(opts)
  opts = opts or {}
  local resolved, err = config.resolve(opts)
  if not resolved then
    return notify(err)
  end

  local in_visual = vim.fn.mode():match("^[vV\22]") ~= nil
  local mode = opts.mode or (in_visual and "selection" or "word")
  local text = mode == "selection" and select_.selection() or select_.word()
  -- 锚点行必须在退出 visual 之前取（见 select.anchor_row）
  local anchor_buf = vim.api.nvim_get_current_buf()
  local anchor_row = select_.anchor_row(mode)

  -- 从 visual 发起时（<cmd> 映射下 mode() 仍是 visual），选区已取完，就退回 normal：
  -- 否则显示弹出后人还挂在 visual 里，选区高亮不消、后续按键也落在 visual 上。
  -- 不能带 x 标志同步执行：<cmd> 映射执行期间有 textlock，同步 feedkeys 会失败、
  -- 连累 translate 中断。所以把 <Esc> 排进 typeahead，等映射返回后才处理——那个
  -- <Esc> 会先于 ui 的关窗监听跑掉（ui 用 exit_visual 吸收它），只退 visual、不误关窗。
  if in_visual then
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
  end

  if not text or vim.trim(text) == "" then
    return notify("gloss: 取词: 光标下没有可翻译的文本", vim.log.levels.WARN)
  end

  local o = config.options
  local title = ("gloss · %s → %s"):format(resolved.name, resolved.target)
  local function open_ui()
    return ui.open({
      title = title,
      mode = mode,
      buf = anchor_buf,
      anchor_row = anchor_row,
      win = o.win,
      exit_visual = in_visual, -- 见上：吸收退回 normal 排进 typeahead 的那个 <Esc>
    })
  end

  local hit = o.cache.enabled and cache.get(text, resolved.target, resolved.name)
  if hit then
    -- 命中后一次性显示，不重放流式过程（SPEC 3.7）
    client.cancel()
    ui.set(open_ui(), hit)
    return
  end

  local stream = o.stream and mode == "selection"
  local state = open_ui()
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
