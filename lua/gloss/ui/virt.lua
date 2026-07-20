local M = {}

local NS = vim.api.nvim_create_namespace("gloss_virt")

-- 默认高亮：link 到 Comment（淡灰，像 inlay hint）。用 default=true，用户
-- 可以自己 :hi GlossVirtualText / GlossVirtualError 覆盖，不必进插件配置。
vim.api.nvim_set_hl(0, "GlossVirtualText", { link = "Comment", default = true })
vim.api.nvim_set_hl(0, "GlossVirtualError", { link = "DiagnosticVirtualTextError", default = true })

local MAX_WIDTH = 80

--- 虚拟文本不受 'wrap' 影响——超出窗口右边的部分直接被截掉，不会折行。
--- 所以必须自己算：可用宽度 = 窗口宽 - 行号/折叠等左侧装订线（textoff）- 右侧留白。
local function avail_width()
  local win = vim.api.nvim_get_current_win()
  local info = vim.fn.getwininfo(win)[1]
  local w = vim.api.nvim_win_get_width(win) - (info and info.textoff or 0) - 2
  return math.max(20, math.min(w, MAX_WIDTH))
end

--- 按**显示宽度**折行，不是字符数——CJK 一个字占两列，按字符数折出来的块会参差不齐。
--- 断点优先取空格（英文不切断单词），一整段没有空格时（中文常态）按宽度硬切。
--- 单个字符就超宽的极端情况直接放行，否则会死循环。
local function wrap(line, width)
  if vim.fn.strdisplaywidth(line) <= width then
    return { line }
  end
  local out, rest = {}, line
  while vim.fn.strdisplaywidth(rest) > width do
    -- 二分找恰好不超宽的字符数
    local lo, hi = 1, vim.fn.strchars(rest)
    while lo < hi do
      local mid = math.ceil((lo + hi) / 2)
      if vim.fn.strdisplaywidth(vim.fn.strcharpart(rest, 0, mid)) <= width then
        lo = mid
      else
        hi = mid - 1
      end
    end
    local head = vim.fn.strcharpart(rest, 0, math.max(lo, 1))
    -- 只在切断处右边还有非空格时才回退到空格，避免把 "word " 这种正好切在词尾的
    -- 情况白白往回缩一个词
    local nxt = vim.fn.strcharpart(rest, vim.fn.strchars(head), 1)
    if nxt ~= "" and nxt ~= " " then
      local sp = head:match("^.*()%s")
      if sp and sp > 1 then
        head = head:sub(1, sp - 1)
      end
    end
    out[#out + 1] = head
    rest = rest:sub(#head + 1):gsub("^%s+", "")
  end
  if rest ~= "" then
    out[#out + 1] = rest
  end
  return out
end

--- 把当前 text/error 画成 extmark：word 模式贴光标行尾（eol virt_text），
--- selection 模式在锚点行下方铺成虚拟行块（virt_lines）。用同一个 id 覆盖更新，
--- 所以流式每来一片重画一次，行数自然增长，不像浮窗要重算尺寸。
--- word 模式的译文一旦超过一行宽度，也改走 virt_lines——行尾挂一长条会被窗口
--- 右边界截断，用户看不到后半截。
local function render(state)
  if not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  -- 锚点行可能因用户编辑而越界，夹一下免得 set_extmark 报错
  local last = vim.api.nvim_buf_line_count(state.buf) - 1
  local row = math.max(0, math.min(state.row, last))

  local width = avail_width()
  local raw = state.text ~= "" and vim.split(state.text, "\n", { plain = true }) or {}
  local lines = {}
  for _, l in ipairs(raw) do
    vim.list_extend(lines, wrap(l, width))
  end
  local opts = { id = state.id }

  -- word 模式短译文仍贴行尾（inlay hint 观感）；折出多行就退化成下方块
  if state.mode ~= "selection" and #lines <= 1 then
    local s = lines[1] or ""
    if state.err then
      s = (s ~= "" and s .. "  " or "") .. "⚠ " .. state.err
    end
    opts.virt_text = { { "  " .. s, state.err and "GlossVirtualError" or "GlossVirtualText" } }
    opts.virt_text_pos = "eol"
  else
    local vl = {}
    for _, l in ipairs(lines) do
      vl[#vl + 1] = { { l, "GlossVirtualText" } }
    end
    if state.err then
      for _, l in ipairs(wrap("⚠ " .. state.err, width)) do
        vl[#vl + 1] = { { l, "GlossVirtualError" } }
      end
    end
    -- 空块 nvim 不接受，占位一行防止流式首帧 set_extmark 失败
    opts.virt_lines = #vl > 0 and vl or { { { " ", "GlossVirtualText" } } }
  end
  state.id = vim.api.nvim_buf_set_extmark(state.buf, NS, row, 0, opts)
end

--- 开一块虚拟文本显示。锚点行由调用方在退出 visual **之前**算好传进来——
--- 退出 visual 后光标可能落在选区首行，自己取就会把块画到选区中间。
--- title 不显示（虚拟文本没有边框，硬塞进正文反而乱），profile 靠 :GlossUse 时的
--- notify 和 current() 确认即可。
--- @param cfg table { mode = "word"|"selection", buf, anchor_row }
function M.open(cfg)
  return { buf = cfg.buf or 0, row = cfg.anchor_row or 0, mode = cfg.mode or "word", text = "", err = nil, id = nil }
end

function M.set(state, text)
  state.text = text or ""
  render(state)
end

function M.append_error(state, msg)
  state.err = msg
  render(state)
end

--- 清掉这块虚拟文本。可重复调用。
function M.close(state)
  if state and state.id and vim.api.nvim_buf_is_valid(state.buf) then
    pcall(vim.api.nvim_buf_del_extmark, state.buf, NS, state.id)
  end
end

return M
