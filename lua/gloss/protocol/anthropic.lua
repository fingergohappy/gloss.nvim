local M = {}

--- 构造 curl 参数（不含 "curl" 本身）。
--- max_tokens 在 Anthropic 是必填，漏了会 400 而不是取默认值（SPEC 7.11），
--- 所以这里先填 1024 —— 它排在 params 合并之前，用户写了自然覆盖掉。
--- 这不是给 max_tokens 开特权字段（SPEC 4.2）。
--- system prompt 走顶层 system 字段，不进 messages，这是与 openai 的唯一结构差异。
--- @return string[]
function M.build_args(profile, system_prompt, text, stream)
  local body = {
    model = profile.model,
    max_tokens = 1024,
    stream = stream and true or false,
    system = system_prompt,
    messages = {
      { role = "user", content = text },
    },
  }
  for k, v in pairs(profile.params or {}) do
    body[k] = v
  end

  local args = { "-sS", "-X", "POST", profile.endpoint }
  if stream then
    table.insert(args, "-N") -- 禁用 curl 自己的 buffering（SPEC 7.5）
  end
  vim.list_extend(args, {
    "-H", "Content-Type: application/json",
    "-H", "x-api-key: " .. os.getenv(profile.api_key_env),
    "-H", "anthropic-version: 2023-06-01",
    "-d", vim.json.encode(body),
  })
  return args
end

--- 从完整（非流式）响应体提取译文。
--- content 是块数组，按 type == "text" 找，不写死 content[1]：开了思考的模型
--- 会在前面插 thinking 块，硬编码下标会在用户换模型时突然坏掉（SPEC 6.3）。
--- @return string|nil text, string|nil err
function M.extract(body)
  local ok, obj = pcall(vim.json.decode, body)
  if not ok or type(obj) ~= "table" then
    return nil, "响应不是合法 JSON: " .. body:sub(1, 200)
  end
  if obj.stop_reason == "refusal" then
    return nil, "模型拒绝了这次请求（stop_reason=refusal）"
  end
  for _, block in ipairs(obj.content or {}) do
    if block.type == "text" and type(block.text) == "string" and block.text ~= "" then
      return block.text
    end
  end
  return nil, "响应中无 text 块: " .. body:sub(1, 200)
end

--- 解析一行 SSE。
--- Anthropic 没有 [DONE]，终止是 message_stop —— 照搬 OpenAI 的终止判断会让流
--- 永远等不到结束（SPEC 7.8）。
--- delta 有 thinking_delta / input_json_delta 等多种 type，必须先判 text_delta，
--- 否则会把思考内容当译文显示出来（SPEC 7.9）。
--- event: 开头的行直接忽略，data 行里的 type 字段已足够判断。
--- @return "delta"|"done"|nil kind, string|nil chunk
function M.parse_line(line)
  local data = line:match("^data:%s?(.*)$")
  if not data then
    return nil
  end
  local ok, obj = pcall(vim.json.decode, data)
  if not ok or type(obj) ~= "table" then
    return nil
  end
  if obj.type == "message_stop" then
    return "done"
  end
  if obj.type == "content_block_delta" and obj.delta and obj.delta.type == "text_delta" then
    local text = obj.delta.text
    if type(text) == "string" and text ~= "" then
      return "delta", text
    end
  end
  return nil
end

return M
