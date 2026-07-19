local M = {}

local DEFAULT_PROMPT = table.concat({
  "You are a translation engine. Translate the user's text into {target}.",
  "The input may be a single word, an identifier, or a code comment.",
  "Return ONLY the translation. No explanation, no quotes, no original text.",
}, "\n")

local DEFAULTS = {
  models = {
    fast = {
      protocol = "openai",
      endpoint = "https://api.deepseek.com/chat/completions",
      model = "deepseek-chat",
      api_key_env = "DEEPSEEK_API_KEY",
      params = { temperature = 0.3, max_tokens = 1024 },
    },
  },
  default_model = "fast",
  target = "Chinese",
  prompt = nil,
  timeout_ms = 10000,
  stream = true,
  cache = { enabled = true, max_entries = 500 },
  -- "float" = Snacks 浮窗（默认，SPEC 3.4）；"virtual" = 嵌入式虚拟文本
  -- （inlay hint 风格：单词贴行尾、选区在下方成块，不遮挡代码）
  display = "float",
  win = {},
}

M.options = vim.deepcopy(DEFAULTS)

-- 会话层状态（:GlossUse / :GlossLang 设置，不写回配置文件——见 SPEC 4.3）
M.active_model = nil
M.active_target = nil

local PROTOCOLS = { openai = true, anthropic = true }

local function validate(o)
  if type(o.models) ~= "table" or next(o.models) == nil then
    error("gloss: 配置校验: models 为空")
  end
  for name, p in pairs(o.models) do
    for _, field in ipairs({ "protocol", "endpoint", "model", "api_key_env" }) do
      if type(p[field]) ~= "string" then
        error(("gloss: 配置校验: models.%s 缺少 %s"):format(name, field))
      end
    end
    if not PROTOCOLS[p.protocol] then
      error(("gloss: 配置校验: models.%s.protocol=%q 不是 openai 或 anthropic"):format(name, p.protocol))
    end
    p.params = p.params or {}
  end
  if not o.models[o.default_model] then
    error(("gloss: 配置校验: default_model=%q 不在 models 里（可用：%s）"):format(
      tostring(o.default_model), table.concat(vim.tbl_keys(o.models), ", ")))
  end
  if o.display ~= "float" and o.display ~= "virtual" then
    error(("gloss: 配置校验: display=%q 不是 float 或 virtual"):format(tostring(o.display)))
  end
end

--- 合并用户配置并立刻校验。
--- 用户给了 models 时整体替换默认表，不做深合并——否则内置的 deepseek profile
--- 会混进用户自己的模型列表，出现在 :GlossUse 补全里让人困惑。
--- 校验失败用 error() 而非 notify：此时用户的 setup 调用栈还在，报错能直接
--- 指到 dotfiles 的哪一行（SPEC 6.5 要求 default_model 错在 setup 时就暴露）。
function M.setup(opts)
  opts = opts or {}
  local o = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), opts)
  if opts.models then
    o.models = vim.deepcopy(opts.models)
  end
  o.prompt = opts.prompt -- deep_extend 不接受 nil，函数式 prompt 也不该被合并
  validate(o)
  M.options = o
  M.active_model = nil
  M.active_target = nil
end

--- 三层就近覆盖：单次 opts > 会话层 active > 配置层默认（SPEC 4.3）。
--- @return table|nil resolved { name, profile, target }, string|nil err
function M.resolve(opts)
  opts = opts or {}
  local o = M.options
  local name = opts.model or M.active_model or o.default_model
  local profile = o.models[name]
  if not profile then
    return nil, ("gloss: 选择模型: %q 不存在（可用：%s）"):format(
      tostring(name), table.concat(vim.tbl_keys(o.models), ", "))
  end
  return {
    name = name,
    profile = profile,
    target = opts.target or M.active_target or o.target,
  }
end

--- 生成 system prompt。字符串形式只替换 {target} 占位符；函数形式的返回值
--- 原样使用，不再做任何替换——用户拿到三个参数自己拼即可。
--- 注意待翻译文本仍然会作为 user message 单独发出，函数式 prompt 拿到 text
--- 只是为了按内容调整指令，不需要（也不该）把它拼进返回值。
--- @param mode "word"|"selection"
function M.system_prompt(text, target, mode)
  local p = M.options.prompt
  if type(p) == "function" then
    return p(text, target, mode)
  end
  return (tostring(p or DEFAULT_PROMPT):gsub("{target}", target))
end

return M
