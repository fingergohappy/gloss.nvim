-- 端到端：真实 nvim + 真实 curl + 真实 Snacks 浮窗，打 tests/mock_server.py
--   python3 tests/mock_server.py 8777 &
--   nvim --headless -u NONE -l tests/e2e.lua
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
local ui = require("gloss.ui")

local function setup(overrides)
  gloss.setup(vim.tbl_deep_extend("force", {
    models = {
      oa = { protocol = "openai", endpoint = BASE .. "/openai", model = "mock-1", api_key_env = "GLOSS_TEST_KEY",
        params = { temperature = 0.3 } },
      an = { protocol = "anthropic", endpoint = BASE .. "/anthropic", model = "mock-2", api_key_env = "GLOSS_TEST_KEY",
        params = {} },
    },
    default_model = "oa",
    target = "Chinese",
  }, overrides or {}))
end

-- 把文本放进 buffer，光标落在第一个词上
local function with_buf(lines)
  vim.cmd("enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

local function win_text()
  local w = vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_config(w).relative ~= ""
  end, vim.api.nvim_list_wins())
  if #w == 0 then
    return nil
  end
  return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w[1]), 0, -1, false), "\n"), w[1]
end

-- 等条件成立，期间反复回到事件循环（vim.wait 会 poll，异步回调照常跑）
local function wait(cond, ms)
  return vim.wait(ms or 8000, cond, 20)
end

local notes = {}
vim.notify = function(msg, level)
  notes[#notes + 1] = { msg = msg, level = level }
end

local T = {}

T["1 单词非流式：出译文"] = function()
  setup()
  with_buf({ "hello world" })
  gloss.translate({ mode = "word" })
  check("浮窗立刻出现（占位符）", win_text() == "翻译中…", win_text())
  wait(function()
    return win_text() == "你好"
  end)
  check("译文显示", win_text() == "你好", win_text())
  local req = vim.json.decode(table.concat(vim.fn.readfile("/tmp/gloss_last_request.json")))
  check("请求体 stream=false（单词模式不流式）", req.body.stream == false, req.body)
  check("params 透传进请求体", req.body.temperature == 0.3, req.body)
  check("取到的词是 hello", req.body.messages[2].content == "hello", req.body.messages)
  check("system prompt 含目标语言", req.body.messages[1].content:find("into Chinese") ~= nil)
  check("Authorization 头", req.headers.Authorization == "Bearer sk-mock", req.headers)
end

T["2 光标移动不关浮窗"] = function()
  check("移动前窗口在", win_text() ~= nil)
  vim.api.nvim_win_set_cursor(0, { 1, 6 })
  vim.cmd("doautocmd CursorMoved")
  vim.wait(50)
  check("移动后窗口仍在", win_text() == "你好", win_text())
end

T["2b <Esc> 关窗，且不吞掉 Esc 原有作用"] = function()
  setup()
  with_buf({ "hello world" })
  gloss.translate({ mode = "word" })
  wait(function()
    return win_text() == "你好"
  end)
  check("窗口在", win_text() ~= nil)
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "mx", false)
  vim.wait(300, function()
    return win_text() == nil
  end, 10)
  check("按 Esc 后窗口消失", win_text() == nil, win_text())

  -- 我们的回调返回 nil，不吞键，所以 <Esc> 上原有的映射照常执行。
  -- （这里 feedkeys 出来的键 typed 为空、key 是映射结果，所以只断言映射生效；
  --  "真实按下 Esc 也关窗" 由 tmux 里的实机操作验证。）
  gloss.translate({ mode = "word" })
  wait(function()
    return win_text() == "你好"
  end)
  local fired = false
  vim.keymap.set("n", "<Esc>", function()
    fired = true
  end, { buffer = 0 })
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "mx", false)
  vim.wait(200)
  check("用户自己的 <Esc> 映射照常执行", fired)
  vim.keymap.del("n", "<Esc>", { buffer = 0 })
  ui.close()

  -- 关窗后监听必须撤掉，否则每开一次窗就多攒一个回调
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "mx", false)
  vim.wait(100)
  check("窗口已关时按 Esc 不报错", true)
end

T["2c visual 发起翻译后退回 normal"] = function()
  setup()
  with_buf({ "line one", "line two", "line three" })
  -- 带 x 标志同步进入 visual line 并选中三行，之后停在 visual（mode 为 V）
  vim.api.nvim_feedkeys(vim.keycode("ggVjj"), "nx", false)
  check("发起前确实在 visual", vim.fn.mode() == "V", vim.fn.mode())
  gloss.translate({ mode = "selection" })
  -- init 用不带 x 的 feedkeys 把退出 visual 的 <Esc> 排进 typeahead（真实 <cmd>
  -- 映射返回后 nvim 会自然 drain 它；headless 下没有那个时机，这里空 feedkeys 加 x
  -- 强制 drain，等价于真实场景映射结束那一刻）。
  vim.api.nvim_feedkeys("", "x", false)
  check("发起后已退回 normal", vim.fn.mode() == "n", vim.fn.mode())
  wait(function()
    return win_text() ~= nil and win_text() ~= "翻译中…"
  end)
  local req = vim.json.decode(table.concat(vim.fn.readfile("/tmp/gloss_last_request.json")))
  local sel = req.body.messages[#req.body.messages].content
  check("选区仍整段送出（退 visual 没影响取词）", select(2, sel:gsub("\n", "")) == 2, sel)
  ui.close()
end

T["3 缓存命中不发请求"] = function()
  local before = vim.fn.getftime("/tmp/gloss_last_request.json")
  vim.fn.system("sleep 1.1")
  with_buf({ "hello world" })
  gloss.translate({ mode = "word" })
  check("同步就出结果（无网络往返）", win_text() == "你好", win_text())
  check("请求文件未被改写 → 确无请求", vim.fn.getftime("/tmp/gloss_last_request.json") == before)
  ui.close()
end

T["4 换语言 / 换模型都重新请求"] = function()
  with_buf({ "hello world" })
  gloss.translate({ mode = "word", target = "Japanese" })
  check("换语言后回到请求中状态", win_text() == "翻译中…", win_text())
  wait(function()
    return win_text() == "你好"
  end)
  local req = vim.json.decode(table.concat(vim.fn.readfile("/tmp/gloss_last_request.json")))
  check("新请求用了新语言", req.body.messages[1].content:find("into Japanese") ~= nil)

  gloss.use("an")
  with_buf({ "hello world" })
  gloss.translate({ mode = "word" })
  check("换模型后重新请求", win_text() == "翻译中…", win_text())
  wait(function()
    return win_text() == "你好"
  end)
  local req2 = vim.json.decode(table.concat(vim.fn.readfile("/tmp/gloss_last_request.json")))
  check("走的是 anthropic 协议", req2.path == "/anthropic" and req2.body.system ~= nil, req2.path)
  check("anthropic max_tokens 默认填了 1024", req2.body.max_tokens == 1024)
  check("anthropic 认证头", req2.headers["x-api-key"] == "sk-mock" and
    req2.headers["anthropic-version"] == "2023-06-01", req2.headers)
  check("thinking 块没被当成译文", win_text() == "你好", win_text())
  ui.close()
end

local EXPECT = string.rep("这是一段用来验证跨 chunk 拼接的中文译文", 12)
local EXPECT_SRC = "line one\nline two\nline three" -- 流式用例的选区文本，即缓存 key 的第一元

local function stream_case(model, label)
  return function()
    gloss.use(model)
    with_buf({ "line one", "line two", "line three" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd("normal! vG$")
    local snapshots = {}
    local orig = ui.set
    ui.set = function(state, text)
      snapshots[#snapshots + 1] = text
      return orig(state, text)
    end
    gloss.translate({ mode = "selection" })
    wait(function()
      return win_text() == EXPECT
    end)
    ui.set = orig
    check(label .. ": 译文完整无丢字（" .. #EXPECT .. " 字节）", win_text() == EXPECT,
      win_text() and (#win_text() .. " bytes: " .. win_text():sub(1, 80)))
    -- 中间快照 > 2 说明是逐步显示的，不是等全部完成一次性显示
    local growing = 0
    for i = 2, #snapshots do
      if #snapshots[i] > #snapshots[i - 1] then
        growing = growing + 1
      end
    end
    check(label .. ": 逐步出现（" .. growing .. " 次增量刷新）", growing >= 3, snapshots)
    local req = vim.json.decode(table.concat(vim.fn.readfile("/tmp/gloss_last_request.json")))
    check(label .. ": 请求体 stream=true", req.body.stream == true)
    check(label .. ": 选区取到 3 行", select(2, req.body.messages[#req.body.messages].content:gsub("\n", "")) == 2,
      req.body.messages[#req.body.messages].content)
    -- 最后一片 delta 显示完，curl 进程还没退出；on_done（写缓存的地方）在那之后
    vim.wait(500, function()
      return require("gloss.cache").get(EXPECT_SRC, "Chinese", model) ~= nil
    end, 20)
    ui.close()
  end
end

T["5 openai 流式"] = stream_case("oa", "openai")
T["6 anthropic 流式"] = stream_case("an", "anthropic")

T["7 流式缓存命中：一次性显示不重放"] = function()
  with_buf({ "line one", "line two", "line three" })
  vim.cmd("normal! vG$")
  local calls = 0
  local orig = ui.set
  ui.set = function(s, t)
    calls = calls + 1
    return orig(s, t)
  end
  gloss.translate({ mode = "selection" })
  ui.set = orig
  check("命中缓存：一次设置就是全文", calls == 1 and win_text() == EXPECT, calls)
  ui.close()
end

T["8 API 错误原文可见"] = function()
  setup({ models = { bad = { protocol = "openai", endpoint = BASE .. "/error", model = "m",
    api_key_env = "GLOSS_TEST_KEY", params = { temperature = 0.5 } } }, default_model = "bad" })
  notes = {}
  with_buf({ "hello" })
  gloss.translate({ mode = "word" })
  wait(function()
    return #notes > 0
  end)
  local msg = notes[1] and notes[1].msg or ""
  check("显示 API 返回的 400 原文", msg:find("unsupported parameter") ~= nil, msg)
  check("是 ERROR 级别", notes[1] and notes[1].level == vim.log.levels.ERROR)
  check("不留空浮窗", win_text() == nil, win_text())
end

T["9 环境变量缺失"] = function()
  setup({ models = { nokey = { protocol = "openai", endpoint = BASE .. "/openai", model = "m",
    api_key_env = "GLOSS_NO_SUCH_VAR", params = {} } }, default_model = "nokey" })
  notes = {}
  with_buf({ "hello" })
  gloss.translate({ mode = "word" })
  check("指名缺哪个变量", (notes[1] or {}).msg and notes[1].msg:find("GLOSS_NO_SUCH_VAR") ~= nil, notes)
  check("没有浮窗", win_text() == nil)
end

T["10 域名不可达"] = function()
  setup({ models = { dead = { protocol = "openai", endpoint = "http://no-such-host.invalid/v1", model = "m",
    api_key_env = "GLOSS_TEST_KEY", params = {} } }, default_model = "dead" })
  notes = {}
  with_buf({ "hello" })
  gloss.translate({ mode = "word" })
  wait(function()
    return #notes > 0
  end, 15000)
  local msg = (notes[1] or {}).msg or ""
  check("报 curl 退出码 + stderr", msg:find("curl 退出码") ~= nil and msg:find("resolve") ~= nil, msg)
end

T["11 空取词不发请求"] = function()
  setup()
  notes = {}
  local before = vim.fn.getftime("/tmp/gloss_last_request.json")
  with_buf({ "", "x" })
  gloss.translate({ mode = "word" })
  check("WARN 级别提示", (notes[1] or {}).level == vim.log.levels.WARN, notes)
  check("没发请求", vim.fn.getftime("/tmp/gloss_last_request.json") == before)
  check("没有浮窗", win_text() == nil)
end

T["12 流式中途断流：保留已显示内容 + 末尾追加错误"] = function()
  setup({ models = { trunc = { protocol = "openai", endpoint = BASE .. "/truncate", model = "m",
    api_key_env = "GLOSS_TEST_KEY", params = {} } }, default_model = "trunc" })
  with_buf({ "a", "b", "c" })
  vim.cmd("normal! vG$")
  gloss.translate({ mode = "selection" })
  wait(function()
    return (win_text() or ""):find("⚠") ~= nil
  end)
  local t = win_text() or ""
  check("已收到的部分还在", t:find("这是一段") ~= nil, t)
  check("末尾追加了错误说明", t:find("⚠") ~= nil, t)
  check("没被清空也没静默", #t > 10, t)
  ui.close()
end

T["13 超时"] = function()
  setup({ models = { slow = { protocol = "openai", endpoint = BASE .. "/slow", model = "m",
    api_key_env = "GLOSS_TEST_KEY", params = {} } }, default_model = "slow", timeout_ms = 800 })
  notes = {}
  with_buf({ "hello" })
  gloss.translate({ mode = "word" })
  wait(function()
    return #notes > 0
  end, 5000)
  local msg = (notes[1] or {}).msg or ""
  check("明确说超时并带上 timeout_ms", msg:find("超时") ~= nil and msg:find("800") ~= nil, msg)
end

T["13b 流式超时是空闲超时，不是总时长"] = function()
  -- 假端点每 50 ms 吐一片、共 8 片（约 400 ms），然后挂住 30 秒。
  -- timeout_ms 设成 600：若按总时长算，400 ms 的正常输出期就已逼近上限；
  -- 按空闲算则应在最后一片之后约 600 ms 才失败，且保留已收到的 8 个字。
  setup({ models = { stall = { protocol = "openai", endpoint = BASE .. "/stall", model = "m",
    api_key_env = "GLOSS_TEST_KEY", params = {} } }, default_model = "stall", timeout_ms = 600 })
  with_buf({ "a", "b", "c" })
  vim.cmd("normal! vG$")
  local t0 = vim.uv.hrtime()
  gloss.translate({ mode = "selection" })
  wait(function()
    return (win_text() or ""):find("⚠") ~= nil
  end, 10000)
  local elapsed = (vim.uv.hrtime() - t0) / 1e6
  local t = win_text() or ""
  check("正常吐字期间没被砍（耗时 > 600ms）", elapsed > 600, elapsed)
  check("最后一片之后才超时（耗时 < 3000ms）", elapsed < 3000, elapsed)
  check("已收到的内容保留", t:find("先出几个字再挂住") ~= nil, t)
  check("错误说的是没有新内容", t:find("600 ms 内没有收到新内容") ~= nil, t)
  ui.close()
end

T["14 并发：第二次调用取消第一次，只留一个浮窗"] = function()
  setup()
  with_buf({ "hello" })
  gloss.translate({ mode = "word", target = "Korean" })
  gloss.translate({ mode = "word", target = "Korean" })
  gloss.translate({ mode = "word", target = "Korean" })
  local floats = 0
  wait(function()
    return win_text() == "你好"
  end)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= "" then
      floats = floats + 1
    end
  end
  check("只有一个浮窗", floats == 1, floats)
  check("结果正常显示", win_text() == "你好", win_text())
  ui.close()
end

T["15 :GlossUse 不存在的 key 报错并列出可用"] = function()
  setup()
  local ok, err = gloss.use("nope")
  check("返回 false", ok == false)
  check("列出可用 key", err:find("oa") ~= nil and err:find("an") ~= nil, err)
  check("激活状态没被改坏", gloss.current().model == "oa", gloss.current())
end

T["16 current() 反映会话层覆盖"] = function()
  gloss.use("an")
  gloss.lang("Japanese")
  local c = gloss.current()
  check("current 返回生效值", c.model == "an" and c.target == "Japanese", c)
end

T["17 pick_model：选择器内容与选中生效"] = function()
  setup()
  gloss.use("oa")
  local captured
  local orig_select = vim.ui.select
  vim.ui.select = function(items, o, on_choice)
    captured = vim.tbl_map(o.format_item, items)
    on_choice("an")
  end
  gloss.pick_model()
  vim.ui.select = orig_select
  check("列出全部 profile", #captured == 2, captured)
  local joined = table.concat(captured, "\n")
  check("当前激活的带 > 前缀", joined:find("> oa") ~= nil, joined)
  check("未激活的不带前缀", joined:find("^  an") ~= nil or joined:find("\n  an") ~= nil, joined)
  check("每项显示模型名", joined:find("%(mock%-1%)") ~= nil and joined:find("%(mock%-2%)") ~= nil, joined)
  check("选中即切换", gloss.current().model == "an", gloss.current())
end

T["18 命令补全"] = function()
  setup()
  vim.cmd("runtime plugin/gloss.lua")
  local use = vim.fn.getcompletion("GlossUse ", "cmdline")
  check(":GlossUse 补全出所有 key", vim.deep_equal(use, { "an", "oa" }), use)
  local model = vim.fn.getcompletion("Gloss -model=", "cmdline")
  check(":Gloss -model= 补全出所有 key", vim.deep_equal(model, { "-model=an", "-model=oa" }), model)
end

T["19 :Gloss 参数解析"] = function()
  setup()
  vim.cmd("runtime plugin/gloss.lua")
  with_buf({ "aaa", "bbb" }) -- 1,2Gloss 需要 buffer 真有两行
  local got
  local orig_tr = gloss.translate
  gloss.translate = function(o)
    got = o
  end
  vim.cmd("Gloss -model=an Japanese")
  check("同时解析选项与位置参数", got.model == "an" and got.target == "Japanese", got)
  vim.cmd("Gloss Korean")
  check("只有位置参数时是语言", got.model == nil and got.target == "Korean", got)
  vim.cmd("Gloss")
  check("无参数时两者皆空", got.model == nil and got.target == nil, got)
  check("无 range 时按 word 模式", got.mode == "word", got)
  vim.cmd("1,2Gloss")
  check("带 range 时按 selection 模式", got.mode == "selection", got)
  gloss.translate = orig_tr
end

local names = vim.tbl_keys(T)
table.sort(names, function(a, b)
  local na, nb = tonumber(a:match("^%d+")), tonumber(b:match("^%d+"))
  if na ~= nb then return na < nb end
  return a < b
end)
for _, name in ipairs(names) do
  print("\n--- " .. name)
  local ok, err = pcall(T[name])
  if not ok then
    fails = fails + 1
    total = total + 1
    print("FAIL  用例抛错: " .. tostring(err))
  end
end

print(("\n%d/%d passed"):format(total - fails, total))
os.exit(fails == 0 and 0 or 1)
