local M = {}

local store = {} -- key -> text
local order = {} -- 插入顺序，用于淘汰最旧
local count = 0

--- key 是 (text, target, model_name) 三元组：只改目标语言或只换模型都该重新请求，
--- 只用 text 做 key 是错的（SPEC 3.7）。
--- 用 \0 分隔而不是拼字符串，避免不同三元组拼出同一个 key。
local function make_key(text, target, model)
  return table.concat({ text, target, model }, "\0")
end

--- @return string|nil 命中的译文
function M.get(text, target, model)
  return store[make_key(text, target, model)]
end

--- 写入缓存。流式结果也走这里，命中后一次性显示、不重放流式过程（SPEC 3.7）。
--- 超出 max_entries 时按插入顺序淘汰最旧的（不是 LRU：重复命中不会延长寿命，
--- 换来的是 get 路径上零写操作）。
function M.set(text, target, model, value, max_entries)
  local key = make_key(text, target, model)
  if store[key] == nil then
    count = count + 1
    table.insert(order, key)
  end
  store[key] = value
  while count > (max_entries or 500) do
    local oldest = table.remove(order, 1)
    if store[oldest] ~= nil then
      store[oldest] = nil
      count = count - 1
    end
  end
end

--- 清空。测试和调试用；插件本身不会自动清。
function M.clear()
  store, order, count = {}, {}, 0
end

return M
