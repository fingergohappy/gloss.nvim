-- 真实 API 验收：nvim --headless -u NONE -l tests/live.lua
-- 需要 DEEPSEEK_API_KEY。覆盖 mock 测不到的部分：真实分块时序、长文本、异步性。
vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.opt.runtimepath:prepend(vim.fn.expand("~/.local/share/nvim/lazy/snacks.nvim"))
require("snacks")

local gloss = require("gloss")
local ui = require("gloss.ui")

gloss.setup({
  models = {
    fast = {
      protocol = "openai",
      endpoint = "https://api.deepseek.com/chat/completions",
      model = "deepseek-chat",
      api_key_env = "DEEPSEEK_API_KEY",
      params = { temperature = 0.3 },
    },
  },
  default_model = "fast",
  target = "Chinese",
  timeout_ms = 60000,
})

local function float()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= "" then
      return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n"), w
    end
  end
end

local function now()
  return vim.uv.hrtime() / 1e6
end

-- ① 单词模式（非流式）
vim.cmd("enew!")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "beneficiaryActivationAllowed" })
vim.api.nvim_win_set_cursor(0, { 1, 3 })
local t0 = now()
gloss.translate({ mode = "word" })
print("[1] 发起后立刻可见: " .. tostring(float()))
local sets = 0
local orig = ui.set
ui.set = function(s, t)
  sets = sets + 1
  return orig(s, t)
end
vim.wait(30000, function()
  local t = float()
  return t and t ~= "翻译中…"
end, 20)
ui.set = orig
print(("[1] 单词译文（%.0f ms，%d 次刷新 → 一次性显示，非流式）: %s"):format(now() - t0, sets, float()))
ui.close()

-- ② 长文本选区流式 + ③ 异步不卡
-- 刻意用内容各异的段落：重复文本会让模型"只翻一段"，那样测不出跨 chunk 拼接
local long = {
  "The streaming parser must never assume that a single read callback contains a whole line.",
  "Network stacks split payloads at arbitrary byte offsets, sometimes in the middle of a UTF-8 sequence.",
  "A naive implementation decodes each chunk directly and crashes on the first truncated JSON object.",
  "The remedy is a small buffer that only releases complete lines and keeps the remainder for later.",
  "Timeouts deserve equal care: a hung connection should surface a clear message instead of a spinner.",
  "Cancellation is subtle, because the callback of a killed process still fires after the kill returns.",
  "Caching keyed only on the source text quietly returns stale results when the target language changes.",
  "Floating windows must never steal focus, otherwise the user cannot keep typing while waiting.",
  "Error paths deserve tests more than happy paths, since they are the ones nobody exercises by hand.",
  "Silent failure is the worst outcome: an empty window tells the user nothing about what went wrong.",
  "Every exported function should document a constraint that its signature cannot express by itself.",
  "Scope discipline matters more than cleverness when a small tool is meant to stay small forever.",
}
local src_bytes = #table.concat(long, "\n")
vim.cmd("enew!")
vim.api.nvim_buf_set_lines(0, 0, -1, false, long)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.cmd("normal! vG$")

local snaps, stamps = {}, {}
ui.set = function(s, t)
  snaps[#snaps + 1] = t
  stamps[#stamps + 1] = now()
  return orig(s, t)
end
local t1 = now()
gloss.translate({ mode = "selection" })

-- 等待期间不停编辑另一个 buffer：若请求是同步的，这些编辑一次都跑不成
local edit_buf = vim.api.nvim_create_buf(false, true)
local edits, worst_gap, last = 0, 0, now()
vim.wait(60000, function()
  local g = now() - last
  worst_gap = math.max(worst_gap, g)
  last = now()
  edits = edits + 1
  vim.api.nvim_buf_set_lines(edit_buf, -1, -1, false, { "edit " .. edits })
  local t = float()
  return #snaps > 2 and t and stamps[#stamps] and (now() - stamps[#stamps]) > 3000
end, 10)
ui.set = orig

local text = float() or ""
print(("[2] 原文 %d 字节 / 译文 %d 字节"):format(src_bytes, #text))
print(("[2] ui.set 被调用 %d 次 → 逐步出现"):format(#snaps))
local grew = 0
for i = 2, #snaps do
  if #snaps[i] > #snaps[i - 1] then
    grew = grew + 1
  end
end
print(("[2] 其中 %d 次是内容增长；首片 %.0f ms 到达，全文 %.0f ms"):format(
  grew, (stamps[1] or now()) - t1, now() - t1))
-- snaps[1] 是占位符"翻译中…"，从第一片真正的 delta 开始比才有意义
local mono = true
for i = 3, #snaps do
  if #snaps[i] < #snaps[i - 1] or snaps[i]:sub(1, #snaps[i - 1]) ~= snaps[i - 1] then
    mono = false
  end
end
print(("[2] 每一片都是前一片的前缀扩展（无回退/丢字）: %s"):format(tostring(mono)))
print(("[2] 译文行数: %d（原文 %d 行）"):format(#vim.split(text, "\n"), #long))
print(("[2] 译文首部: %s…"):format(text:sub(1, 60)))
print(("[2] 译文尾部: …%s"):format(text:sub(-60)))
print(("[2] 含乱码 U+FFFD: %s"):format(tostring(text:find("\239\191\189") ~= nil)))
print(("[3] 等待期间完成 %d 次 buffer 编辑，事件循环最长停顿 %.0f ms → 未阻塞"):format(edits, worst_gap))
print(("[3] 编辑 buffer 实际行数: %d"):format(vim.api.nvim_buf_line_count(edit_buf)))

-- ④ 缓存：同一选区再来一次
local cache = require("gloss.cache")
local src = table.concat(long, "\n")
print(("[4] 缓存已写入: %s"):format(tostring(cache.get(src, "Chinese", "fast") ~= nil)))
os.exit(0)
