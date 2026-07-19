local M = {}

--- 取光标下的词。treesitter 可用且光标正好在 identifier 节点上时优先用节点文本
--- （`<cword>` 对 `foo.bar` 只取到 `foo`），否则退回 `<cword>`。
--- 只认 identifier 类节点：光标落在 comment / string 上时节点文本可能是整段甚至多行，
--- 那不是"光标下的词"。
--- 不用 `viw` 之类的 normal 命令取词 —— 会改变 visual 选区和光标位置（SPEC 3.6）。
--- @return string 可能为空串，调用方需按 SPEC 6.5 给 WARN
function M.word()
  local ok, node = pcall(vim.treesitter.get_node)
  if ok and node and node:type():match("identifier") then
    local ok2, text = pcall(vim.treesitter.get_node_text, node, 0)
    if ok2 and type(text) == "string" and not text:find("\n") and text ~= "" then
      return text
    end
  end
  -- 光标在空行时 expand 会抛 E348 而不是返回空串，必须 pcall——否则用户在空行上
  -- 按一下就是一条报错回溯，而不是 SPEC 6.5 要求的 WARN。
  local ok3, word = pcall(vim.fn.expand, "<cword>")
  return (ok3 and type(word) == "string") and word or ""
end

--- 取 visual 选区文本，支持 v / V / <C-v>。
--- 覆盖 SPEC 7.6 的差异：从 <Cmd> 映射调用时仍在 visual 模式，`'<`/`'>` 还没更新，
--- 必须用 getpos("v") 与光标位置；从 `:` 映射（带 range）调用时已退回 normal，
--- 此时只有 `'<`/`'>` 是对的。
--- @return string 多行以 \n 连接
function M.selection()
  local mode = vim.fn.mode()
  local visual = mode:match("^[vV\22]") ~= nil
  local from, to, kind
  if visual then
    from, to, kind = vim.fn.getpos("v"), vim.fn.getpos("."), mode
  else
    from, to, kind = vim.fn.getpos("'<"), vim.fn.getpos("'>"), vim.fn.visualmode()
  end
  if kind == "" then
    kind = "v"
  end
  local ok, lines = pcall(vim.fn.getregion, from, to, { type = kind })
  if not ok or not lines then
    return ""
  end
  return vim.trim(table.concat(lines, "\n"))
end

--- virtual 显示的锚点行（0-indexed）：word 用光标行，selection 用选区最后一行
--- （译文块铺在它下方）。
--- **必须在退出 visual 之前调用**——退出后 visual 标记失效、光标可能落到选区首行，
--- 那时取到的锚点会把译文块画到选区中间。
function M.anchor_row(mode)
  if mode ~= "selection" then
    return vim.fn.line(".") - 1
  end
  if vim.fn.mode():match("^[vV\22]") then
    return math.max(vim.fn.line("v"), vim.fn.line(".")) - 1
  end
  return vim.fn.line("'>") - 1
end

return M
