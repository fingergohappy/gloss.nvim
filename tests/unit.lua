-- headless 单元测试：nvim -l tests/unit.lua
-- 只覆盖纯函数（sse / protocol / cache / config）。端到端见 tests/e2e.lua。
vim.opt.runtimepath:prepend(vim.fn.getcwd())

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

local sse = require("gloss.sse")
local openai = require("gloss.protocol.openai")
local anthropic = require("gloss.protocol.anthropic")
local cache = require("gloss.cache")
local config = require("gloss.config")

-- === SSE 跨 chunk 拼接（SPEC 7.3）===
local st = sse.new()
check("半行不返回", #sse.feed(st, 'data: {"a":') == 0)
local lines = sse.feed(st, '1}\ndata: {"b":2}\n')
check("补齐后返回两行", #lines == 2 and lines[1] == 'data: {"a":1}', lines)
check("残留为空", st.buf == "", st.buf)
sse.feed(st, "data: tail-no-newline")
check("flush 取出残留", sse.flush(st)[1] == "data: tail-no-newline")
check("flush 后清空", #sse.flush(st) == 0)
local st2 = sse.new()
check("CRLF 去掉 \\r", sse.feed(st2, "data: x\r\n")[1] == "data: x")

-- 逐字节喂入一段完整 SSE，结果必须与整段喂入一致
local payload = ""
for i = 1, 40 do
  payload = payload .. ('data: {"choices":[{"delta":{"content":"字%d"}}]}\n\n'):format(i)
end
payload = payload .. "data: [DONE]\n\n"
local function drain(chunks)
  local s, acc, done = sse.new(), {}, false
  for _, c in ipairs(chunks) do
    for _, l in ipairs(sse.feed(s, c)) do
      local kind, text = openai.parse_line(l)
      if kind == "delta" then
        acc[#acc + 1] = text
      elseif kind == "done" then
        done = true
      end
    end
  end
  return table.concat(acc), done
end
local whole = drain({ payload })
local bytewise = {}
for i = 1, #payload do
  bytewise[i] = payload:sub(i, i)
end
local byte_text, byte_done = drain(bytewise)
check("逐字节喂入与整段一致", byte_text == whole and byte_text ~= "", #byte_text)
check("[DONE] 被识别为终止", byte_done)

-- === openai 协议 ===
check("openai delta", select(2, openai.parse_line('data: {"choices":[{"delta":{"content":"你好"}}]}')) == "你好")
check("openai 首片只有 role → nil", openai.parse_line('data: {"choices":[{"delta":{"role":"assistant"}}]}') == nil)
check("openai [DONE] 不送 decode", openai.parse_line("data: [DONE]") == "done")
check("openai 忽略 event 行", openai.parse_line("event: foo") == nil)
check("openai 忽略空行", openai.parse_line("") == nil)
check("openai extract", openai.extract('{"choices":[{"message":{"content":"你好"}}]}') == "你好")
check("openai 非 JSON 报错带原文", select(2, openai.extract("<html>502</html>")):find("502") ~= nil)
check("openai 无 content 显示整体", select(2, openai.extract('{"error":{"message":"bad model"}}')):find("bad model") ~= nil)

-- === anthropic 协议 ===
check("anthropic text_delta", select(2, anthropic.parse_line(
  'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"你"}}')) == "你")
check("anthropic thinking_delta 被忽略", anthropic.parse_line(
  'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"嗯"}}') == nil)
check("anthropic message_stop 终止", anthropic.parse_line('data: {"type":"message_stop"}') == "done")
check("anthropic 没有 [DONE] 概念", anthropic.parse_line("data: [DONE]") == nil)
check("anthropic 跳过 thinking 块取 text", anthropic.extract(
  '{"content":[{"type":"thinking","thinking":"嗯"},{"type":"text","text":"你好"}]}') == "你好")
check("anthropic refusal 当错误", select(2, anthropic.extract('{"stop_reason":"refusal","content":[]}')) ~= nil)

-- === build_args：params 透传与覆盖（SPEC 4.2）===
vim.env.GLOSS_TEST_KEY = "sk-test"
local function body_of(args)
  for i, a in ipairs(args) do
    if a == "-d" then
      return vim.json.decode(args[i + 1])
    end
  end
end
local oa = body_of(openai.build_args({
  endpoint = "http://x", model = "m", api_key_env = "GLOSS_TEST_KEY",
  params = { temperature = 0.3, max_tokens = 7 },
}, "SYS", "hello", false))
check("openai system 进 messages[0]", oa.messages[1].role == "system" and oa.messages[1].content == "SYS")
check("openai params 透传", oa.temperature == 0.3 and oa.max_tokens == 7, oa)
check("openai 非流式 stream=false", oa.stream == false)

local an = body_of(anthropic.build_args({
  endpoint = "http://x", model = "m", api_key_env = "GLOSS_TEST_KEY", params = {},
}, "SYS", "hello", true))
check("anthropic system 在顶层", an.system == "SYS" and #an.messages == 1)
check("anthropic max_tokens 默认 1024", an.max_tokens == 1024, an)
local an2 = body_of(anthropic.build_args({
  endpoint = "http://x", model = "m", api_key_env = "GLOSS_TEST_KEY", params = { max_tokens = 64 },
}, "SYS", "hello", true))
check("params 能覆盖默认 max_tokens", an2.max_tokens == 64, an2)
local streamed = anthropic.build_args({
  endpoint = "http://x", model = "m", api_key_env = "GLOSS_TEST_KEY", params = {},
}, "S", "t", true)
check("流式加 -N", vim.tbl_contains(streamed, "-N"))
check("非流式不加 -N", not vim.tbl_contains(
  openai.build_args({ endpoint = "http://x", model = "m", api_key_env = "GLOSS_TEST_KEY", params = {} }, "S", "t", false),
  "-N"))

-- === cache：三元组 key（SPEC 3.7）===
cache.clear()
cache.set("hello", "Chinese", "fast", "你好", 500)
check("命中", cache.get("hello", "Chinese", "fast") == "你好")
check("换语言不命中", cache.get("hello", "Japanese", "fast") == nil)
check("换模型不命中", cache.get("hello", "Chinese", "claude") == nil)
cache.clear()
for i = 1, 5 do
  cache.set("w" .. i, "Chinese", "fast", "t" .. i, 3)
end
check("超限淘汰最旧", cache.get("w1", "Chinese", "fast") == nil and cache.get("w5", "Chinese", "fast") == "t5")

-- === config ===
check("坏 default_model 在 setup 就 error", not pcall(config.setup, {
  models = { a = { protocol = "openai", endpoint = "e", model = "m", api_key_env = "K" } },
  default_model = "nope",
}))
check("坏 protocol 报错", not pcall(config.setup, {
  models = { a = { protocol = "gemini", endpoint = "e", model = "m", api_key_env = "K" } },
  default_model = "a",
}))
check("缺字段报错", not pcall(config.setup, { models = { a = { protocol = "openai" } }, default_model = "a" }))

config.setup({
  models = {
    a = { protocol = "openai", endpoint = "e", model = "m", api_key_env = "K" },
    b = { protocol = "anthropic", endpoint = "e", model = "m2", api_key_env = "K" },
  },
  default_model = "a",
  target = "Chinese",
})
check("用户 models 整体替换默认", config.options.models.fast == nil)
check("默认 target", config.resolve().target == "Chinese")
check("单次覆盖模型", config.resolve({ model = "b" }).name == "b")
config.active_model = "b"
check("会话层生效", config.resolve().name == "b")
check("单次覆盖优先于会话层", config.resolve({ model = "a" }).name == "a")
config.active_target = "Japanese"
check("会话层语言", config.resolve().target == "Japanese")
check("单次语言优先", config.resolve({ target = "Korean" }).target == "Korean")
check("不存在的模型返回 err 并列出可用", select(2, config.resolve({ model = "zzz" })):find("a") ~= nil)
check("默认 prompt 替换 {target}", config.system_prompt("t", "Chinese", "word"):find("into Chinese%.") ~= nil)
config.setup({
  models = { a = { protocol = "openai", endpoint = "e", model = "m", api_key_env = "K" } },
  default_model = "a",
  prompt = function(text, target, mode)
    return ("FN:%s:%s:%s"):format(text, target, mode)
  end,
})
check("函数式 prompt 生效", config.system_prompt("hi", "Chinese", "word") == "FN:hi:Chinese:word")
check("setup 重置会话状态", config.active_model == nil)
config.setup({
  models = { a = { protocol = "openai", endpoint = "e", model = "m", api_key_env = "K" } },
  default_model = "a",
  prompt = "T={target}!",
})
check("字符串模板 prompt", config.system_prompt("x", "Thai", "word") == "T=Thai!")

print(("\n%d/%d passed"):format(total - fails, total))
os.exit(fails == 0 and 0 or 1)
