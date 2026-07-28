-- virtual 显示后端专测：python3 tests/mock_server.py 8777 & 后
--   nvim --headless -u NONE -l tests/virt.lua
-- 读 extmark 的 virt_text / virt_lines 内容做断言（float 的 e2e 覆盖不到这条路径）。
vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.opt.runtimepath:prepend(vim.fn.expand("~/.local/share/nvim/lazy/snacks.nvim"))
require("snacks")

local BASE = "http://127.0.0.1:8777"
vim.env.GLOSS_TEST_KEY = "sk-mock"

local fails, total = 0, 0
local function check(name, cond, got)
  total = total + 1
  if not cond then
    fails = fails + 1
    print(("FAIL  %s   got=%s"):format(name, vim.inspect(got)))
  else
    print("ok    " .. name)
  end
end

local gloss = require("gloss")
local NS = vim.api.nvim_create_namespace("gloss_virt")

local function setup(model)
  gloss.setup({
    models = {
      oa = { protocol = "openai", endpoint = BASE .. "/openai", model = model or "m",
        api_key_env = "GLOSS_TEST_KEY", params = {} },
    },
    default_model = "oa",
    target = "Chinese",
    display = "virtual",
  })
end

-- 读当前 buffer 上 gloss 的 extmark，返回 { eol = "行尾文本" | nil, lines = { 虚拟行... } }
local function marks()
  local ms = vim.api.nvim_buf_get_extmarks(0, NS, 0, -1, { details = true })
  if #ms == 0 then
    return nil
  end
  local d = ms[1][4]
  local out = { row = ms[1][2] }
  if d.virt_text then
    out.eol = d.virt_text[1][1]
  end
  if d.virt_lines then
    out.lines = {}
    for _, vl in ipairs(d.virt_lines) do
      out.lines[#out.lines + 1] = vl[1][1]
    end
  end
  return out
end

local function wait(cond, ms)
  return vim.wait(ms or 8000, cond, 20)
end

local function with_buf(lines)
  vim.cmd("enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

-- === 1. 单词：行尾 virt_text ===
setup()
with_buf({ "hello world", "second line" })
gloss.translate({ mode = "word" })
wait(function()
  local m = marks()
  return m and m.eol and m.eol:find("你好")
end)
local m = marks()
check("单词用 eol virt_text（不是 virt_lines）", m and m.eol ~= nil and m.lines == nil, m)
check("行尾文本含译文", m and m.eol:find("你好") ~= nil, m)
check("锚在光标行（第 0 行）", m and m.row == 0, m and m.row)
check("没有开浮窗", (function()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= "" then
      return false
    end
  end
  return true
end)())

-- === 2. 光标移动保留 extmark，<Esc> 才清除 ===
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.cmd("doautocmd CursorMoved")
vim.wait(50)
check("光标移动后 extmark 仍在", marks() ~= nil, marks())
vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "mx", false)
vim.wait(300, function()
  return marks() == nil
end, 10)
check("按 Esc 后 extmark 清除", marks() == nil, marks())

-- === 3. 选区：virt_lines 成块，多行一一对应 ===
local EXPECT = string.rep("这是一段用来验证跨 chunk 拼接的中文译文", 12)

-- virt 后端会按窗口宽度折行，行数取决于窗口宽，所以只能比内容不能比行数；
-- 且折在空格处时那个空格会被吃掉，比较前统一去掉所有空白。
local function squash(lines)
  return (table.concat(lines or {}):gsub("%s+", ""))
end
local EXPECT_SQ = squash({ EXPECT })
with_buf({ "line one", "line two", "line three" })
vim.cmd("normal! ggVG")
gloss.translate({ mode = "selection" })
wait(function()
  local mm = marks()
  return mm and mm.lines and squash(mm.lines) == EXPECT_SQ
end)
local s = marks()
check("选区用 virt_lines（不是 eol）", s and s.lines ~= nil and s.eol == nil, s)
check("虚拟行拼接等于完整译文", s and squash(s.lines) == EXPECT_SQ, s and #table.concat(s.lines or {}))
check("长译文被折成多行（不是一整条）", s and #s.lines > 1, s and #s.lines)
check("锚在选区最后一行（第 2 行）", s and s.row == 2, s and s.row)
-- 等 on_done 把结果写进缓存（最后一片 delta 显示完后 curl 才退出，cache.set 在那之后）
vim.wait(800, function()
  return require("gloss.cache").get("line one\nline two\nline three", "Chinese", "oa") ~= nil
end, 20)

-- === 4. 流式逐步增长（内容随流增长）===
-- mock 的译文是单段无换行，virt_lines 恒为 1 行，所以看那一行的内容长度递增，
-- 而不是行数——真实多行译文时行数也会增，这里 mock 测不到分行。
with_buf({ "a", "b", "c", "d" })
vim.cmd("normal! ggVG")
local lens = {}
gloss.translate({ mode = "selection" })
for _ = 1, 400 do
  local mm = marks()
  if mm and mm.lines then
    lens[#lens + 1] = #table.concat(mm.lines)
  end
  if mm and mm.lines and table.concat(mm.lines) == EXPECT then
    break
  end
  vim.wait(15)
end
local grew = 0
for i = 2, #lens do
  if lens[i] > lens[i - 1] then
    grew = grew + 1
  end
end
check("流式期间虚拟文本内容递增", grew >= 3, lens)

-- === 5. 缓存命中：同步显示，无浮窗无请求 ===
with_buf({ "line one", "line two", "line three" })
vim.cmd("normal! ggVG")
local before = vim.fn.getftime("/tmp/gloss_last_request.json")
vim.fn.system("sleep 1.1")
gloss.translate({ mode = "selection" })
local hit = marks()
check("缓存命中同步出 virt_lines", hit and hit.lines and squash(hit.lines) == EXPECT_SQ, hit)
check("缓存命中无网络请求", vim.fn.getftime("/tmp/gloss_last_request.json") == before)

-- === 6. 流式中途失败：末尾追加错误虚拟行 ===
gloss.setup({
  models = { trunc = { protocol = "openai", endpoint = BASE .. "/truncate", model = "m",
    api_key_env = "GLOSS_TEST_KEY", params = {} } },
  default_model = "trunc", target = "Chinese", display = "virtual",
})
with_buf({ "x", "y", "z" })
vim.cmd("normal! ggVG")
gloss.translate({ mode = "selection" })
wait(function()
  local mm = marks()
  if not mm or not mm.lines then
    return false
  end
  return table.concat(mm.lines):find("⚠") ~= nil
end)
local e = marks()
check("已收到内容保留", e and table.concat(e.lines):find("这是一段") ~= nil, e)
check("末尾追加了错误虚拟行", e and table.concat(e.lines):find("⚠") ~= nil, e)

print(("\n%d/%d passed"):format(total - fails, total))
os.exit(fails == 0 and 0 or 1)
