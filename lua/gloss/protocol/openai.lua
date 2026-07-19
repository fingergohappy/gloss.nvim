local M = {}

--- 构造 curl 参数（不含 "curl" 本身）。
--- profile.params 在 gloss 自己设的字段之后合并，允许覆盖 model/stream——
--- 那是用户的选择，不校验不转换（SPEC 3.3/4.2）。
--- stream 为 true 时加 -N：否则 curl 自己会攒够一批才吐，流式效果消失（SPEC 7.5）。
--- @return string[]
function M.build_args(profile, system_prompt, text, stream)
  local body = {
    model = profile.model,
    stream = stream and true or false,
    messages = {
      { role = "system", content = system_prompt },
      { role = "user", content = text },
    },
  }
  for k, v in pairs(profile.params or {}) do
    body[k] = v
  end

  local args = { "-sS", "-X", "POST", profile.endpoint }
  if stream then
    table.insert(args, "-N")
  end
  vim.list_extend(args, {
    "-H", "Content-Type: application/json",
    "-H", "Authorization: Bearer " .. os.getenv(profile.api_key_env),
    "-d", vim.json.encode(body), -- 作为独立 argv 元素传给 vim.system，不经 shell（SPEC 7.4）
  })
  return args
end

--- 从完整（非流式）响应体提取译文。
--- 取不到 content 时把整个响应体当错误返回——那多半是 API 的错误 JSON，
--- 里面写着真正的原因（SPEC 6.5）。
--- @return string|nil text, string|nil err
function M.extract(body)
  local ok, obj = pcall(vim.json.decode, body)
  if not ok or type(obj) ~= "table" then
    return nil, "响应不是合法 JSON: " .. body:sub(1, 200)
  end
  local choice = obj.choices and obj.choices[1]
  local content = choice and choice.message and choice.message.content
  if type(content) ~= "string" or content == "" then
    return nil, "响应中无 choices[1].message.content: " .. body:sub(1, 200)
  end
  return content
end

--- 解析一行 SSE。
--- `data: [DONE]` 是终止标记，绝不能送去 vim.json.decode（SPEC 6.4）。
--- 首片 delta 常只有 role 而无 content，属正常情况，返回 nil 忽略。
--- @return "delta"|"done"|nil kind, string|nil chunk
function M.parse_line(line)
  local data = line:match("^data:%s?(.*)$")
  if not data then
    return nil
  end
  if data == "[DONE]" then
    return "done"
  end
  local ok, obj = pcall(vim.json.decode, data)
  if not ok or type(obj) ~= "table" then
    return nil
  end
  local choice = obj.choices and obj.choices[1]
  local content = choice and choice.delta and choice.delta.content
  if type(content) == "string" and content ~= "" then
    return "delta", content
  end
  return nil
end

return M
