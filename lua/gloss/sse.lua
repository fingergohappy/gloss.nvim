local M = {}

--- 新建一个行缓冲状态。协议无关：只切行，不理解行的含义。
function M.new()
  return { buf = "" }
end

--- 喂入一个 stdout chunk，返回本次凑齐的完整行（已去掉行尾 \n 和 \r）。
--- 不完整的尾行留在缓冲里等下个 chunk 拼接 —— 一个 chunk 完全可能带半行 JSON，
--- 直接解析半截 JSON 是流式最常见的 bug，且短文本测试时不会暴露（SPEC 7.3）。
--- @return string[]
function M.feed(state, chunk)
  state.buf = state.buf .. chunk
  local lines = {}
  while true do
    local i = state.buf:find("\n", 1, true)
    if not i then
      break
    end
    local line = state.buf:sub(1, i - 1):gsub("\r$", "")
    table.insert(lines, line)
    state.buf = state.buf:sub(i + 1)
  end
  return lines
end

--- 取出缓冲里剩下的、没有换行符收尾的内容并清空。
--- 流结束时调用：最后一行可能没有 \n（服务端直接关连接），不取就会丢掉它。
--- @return string[] 至多一个元素；缓冲为空时返回空表
function M.flush(state)
  local rest = state.buf
  state.buf = ""
  if rest == "" then
    return {}
  end
  return { (rest:gsub("\r$", "")) }
end

return M
