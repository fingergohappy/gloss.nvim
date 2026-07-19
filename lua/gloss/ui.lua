local M = {}

local MAX_WIDTH = 60
local MAX_HEIGHT = 20

local ESC = vim.keycode("<Esc>")
local ESC_NS = vim.api.nvim_create_namespace("gloss_dismiss")

local cur = nil ---@type snacks.win|nil
local cur_au = nil ---@type integer|nil 自动关闭用的 autocmd id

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

--- 打开浮窗（先关掉上一个，同一时刻只存在一个）。
--- enter = false：流式期间窗口绝不能抢焦点，否则用户没法继续编辑（SPEC 7.7）。
--- 光标一动就关，因此不注册任何窗口内键位——浮窗是只读展示（SPEC 2）。
--- @param title string 显示在边框上，用来确认当前用的是哪个 profile
--- @return table state 传给 M.set / M.append_error
function M.open(title, win_opts)
  M.close()
  local state = { lines = { "" } }
  title = " " .. title .. " "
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
  }, size_opts(state, title), win_opts or {})

  state.win = Snacks.win(opts)
  cur = state.win

  -- <Esc> 关窗。用 on_key 而不是挂映射：回调返回 nil 表示不吞掉这个键，所以
  -- <Esc> 原有的行为（清搜索高亮、退出 visual…）全都照常发生，我们只是搭个便车。
  -- 挂 buffer-local 映射则会遮蔽用户自己的 <Esc>，还得负责恢复。
  -- key 与 typed 都要看：typed 是映射展开前按下的键，但它在按键并非直接键入时
  -- （feedkeys、映射内部产生的 <Esc>）会是空的，只认 typed 会漏掉这些情况。
  vim.on_key(function(key, typed)
    if key == ESC or typed == ESC then
      vim.schedule(M.close) -- on_key 在按键处理途中触发，关窗要挪出去
    end
  end, ESC_NS)

  -- 延到下一个事件循环再注册：建窗那一刻的 CursorMoved 还没派发完，
  -- 立刻注册会被自己触发、窗口刚出现就消失。
  vim.schedule(function()
    if not state.win:valid() then
      return
    end
    cur_au = vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter", "BufLeave" }, {
      once = true,
      callback = function()
        M.close()
      end,
    })
  end)
  return state
end

--- 全量重设内容并重算尺寸。流式每来一片就调一次（传累积后的全文，不是增量）——
--- 全量重设比追加简单且不会写错位置，几百字的文本重设一次是微秒级的。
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

--- 在已有内容末尾追加一行错误说明。
--- 流式中途失败时用：已经显示出来的译文要保留，不清空也不静默（SPEC 6.5）。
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

--- 关闭当前浮窗，并撤掉为它注册的 on_key 监听与 autocmd。
--- 可重复调用；没有窗口时是空操作。
--- 撤监听这步不能省：窗口若被 <Esc> 关掉，那个 once 的 autocmd 不会触发、
--- 会一直挂着，每开一次窗就多攒一个。
function M.close()
  vim.on_key(nil, ESC_NS)
  if cur_au then
    pcall(vim.api.nvim_del_autocmd, cur_au)
    cur_au = nil
  end
  if cur and cur:valid() then
    cur:close()
  end
  cur = nil
end

return M
