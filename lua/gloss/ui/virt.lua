local M = {}

local NS = vim.api.nvim_create_namespace("gloss_virt")

-- 默认高亮：link 到 Comment（淡灰，像 inlay hint）。用 default=true，用户
-- 可以自己 :hi GlossVirtualText / GlossVirtualError 覆盖，不必进插件配置。
vim.api.nvim_set_hl(0, "GlossVirtualText", { link = "Comment", default = true })
vim.api.nvim_set_hl(0, "GlossVirtualError", { link = "DiagnosticVirtualTextError", default = true })

--- 把当前 text/error 画成 extmark：word 模式贴光标行尾（eol virt_text），
--- selection 模式在锚点行下方铺成虚拟行块（virt_lines）。用同一个 id 覆盖更新，
--- 所以流式每来一片重画一次，行数自然增长，不像浮窗要重算尺寸。
local function render(state)
  if not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  -- 锚点行可能因用户编辑而越界，夹一下免得 set_extmark 报错
  local last = vim.api.nvim_buf_line_count(state.buf) - 1
  local row = math.max(0, math.min(state.row, last))

  local lines = state.text ~= "" and vim.split(state.text, "\n", { plain = true }) or {}
  local opts = { id = state.id }

  if state.mode == "selection" then
    local vl = {}
    for _, l in ipairs(lines) do
      vl[#vl + 1] = { { l, "GlossVirtualText" } }
    end
    if state.err then
      vl[#vl + 1] = { { "⚠ " .. state.err, "GlossVirtualError" } }
    end
    -- 空块 nvim 不接受，占位一行防止流式首帧 set_extmark 失败
    opts.virt_lines = #vl > 0 and vl or { { { " ", "GlossVirtualText" } } }
  else
    local s = table.concat(lines, " ")
    if state.err then
      s = (s ~= "" and s .. "  " or "") .. "⚠ " .. state.err
    end
    opts.virt_text = { { "  " .. s, state.err and "GlossVirtualError" or "GlossVirtualText" } }
    opts.virt_text_pos = "eol"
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
