local M = {}

local MAX_WIDTH = 60
local MAX_HEIGHT = 20

local function display_width(lines)
  local w = 1
  for _, l in ipairs(lines) do
    w = math.max(w, vim.fn.strdisplaywidth(l))
  end
  return math.min(w, MAX_WIDTH)
end

--- 尺寸靠 Snacks 的函数式 width/height：win:update() 会重新求值，流式追加后
--- 只要 update 一次窗口就跟着长（这正是选 Snacks.win 而非 open_floating_preview
--- 的原因，SPEC 3.4）。height 用 nvim_win_text_height 而不是行数，因为 wrap
--- 打开后一个逻辑行可能占多个屏幕行。
local function size_opts(state, title)
  return {
    -- 标题比内容宽时窗口不能只按内容算，否则 nvim 会从左边把标题截掉
    -- （"gloss · fast → Chinese" 会显示成 "<st → Chinese"）
    min_width = math.min(vim.fn.strdisplaywidth(title), MAX_WIDTH),
    width = function()
      return display_width(state.lines)
    end,
    height = function(self)
      if self:win_valid() then
        local ok, h = pcall(vim.api.nvim_win_text_height, self.win, {})
        if ok then
          return math.min(math.max(h.all, 1), MAX_HEIGHT)
        end
      end
      return math.min(#state.lines, MAX_HEIGHT)
    end,
  }
end

--- 打开浮窗。关窗触发（<Esc>/光标移动）由 dispatcher 统一管，这里不碰。
--- enter = false：流式期间窗口绝不能抢焦点，否则用户没法继续编辑（SPEC 7.7）。
--- @param cfg table { title, win } —— mode/buf/anchor_row 是 virtual 后端才用的，这里忽略
--- @return table state 传给 set / append_error / close
function M.open(cfg)
  local state = { lines = { "" } }
  local title = " " .. cfg.title .. " "
  local opts = vim.tbl_deep_extend("force", {
    relative = "cursor",
    row = 1,
    col = 0,
    border = "rounded",
    enter = false,
    focusable = false,
    title = title,
    title_pos = "left",
    wo = { wrap = true, linebreak = true, winhighlight = "Normal:NormalFloat" },
    bo = { modifiable = true, filetype = "markdown" },
  }, size_opts(state, title), cfg.win or {})
  state.win = Snacks.win(opts)
  return state
end

--- 全量重设内容并重算尺寸。流式每来一片就调一次（传累积后的全文，不是增量）。
--- update 调两次：第一次可能改变窗口宽度，宽度变了 wrap 后的高度才算得准。
function M.set(state, text)
  if not state or not state.win:buf_valid() then
    return
  end
  state.lines = vim.split(text, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(state.win.buf, 0, -1, false, state.lines)
  state.win:update()
  state.win:update()
end

--- 在已有内容末尾追加一行错误说明（SPEC 6.5：流式中途失败要保留已显示内容）。
function M.append_error(state, msg)
  if not state or not state.win:buf_valid() then
    return
  end
  local lines = vim.deepcopy(state.lines)
  if #lines == 1 and lines[1] == "" then
    lines = {}
  end
  table.insert(lines, "⚠ " .. msg)
  M.set(state, table.concat(lines, "\n"))
end

--- 关闭这个窗口。可重复调用；已失效时是空操作。
function M.close(state)
  if state and state.win and state.win:valid() then
    state.win:close()
  end
end

return M
