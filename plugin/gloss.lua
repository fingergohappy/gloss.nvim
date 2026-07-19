if vim.g.loaded_gloss then
  return
end
vim.g.loaded_gloss = true

local function models()
  local names = vim.tbl_keys(require("gloss.config").options.models)
  table.sort(names)
  return names
end

-- 以 - 开头的是选项，其余第一个位置参数是目标语言（SPEC 4.4）
local function parse(fargs)
  local opts = {}
  for _, a in ipairs(fargs) do
    local model = a:match("^%-model=(.+)$")
    if model then
      opts.model = model
    elseif not a:match("^%-") and not opts.target then
      opts.target = a
    end
  end
  return opts
end

vim.api.nvim_create_user_command("Gloss", function(cmd)
  local opts = parse(cmd.fargs)
  -- range == 2 表示带了 '<,'> 之类的行范围，此时 visual 标记已更新且模式已退回
  -- normal，靠 mode() 判断不出来（SPEC 7.6）
  opts.mode = (cmd.range > 0 or vim.fn.mode():match("^[vV\22]")) and "selection" or "word"
  require("gloss").translate(opts)
end, {
  nargs = "*",
  range = true,
  desc = "翻译光标下的词或选区",
  complete = function(lead)
    if lead:match("^%-model=") then
      return vim.tbl_map(function(n)
        return "-model=" .. n
      end, models())
    end
    return { "-model=" }
  end,
})

vim.api.nvim_create_user_command("GlossUse", function(cmd)
  local gloss = require("gloss")
  if cmd.args == "" then
    return gloss.pick_model()
  end
  local ok, err = gloss.use(cmd.args)
  if not ok then
    vim.notify(err, vim.log.levels.ERROR, { title = "gloss" })
  else
    vim.notify(("gloss: 已切换到 %s"):format(cmd.args), vim.log.levels.INFO, { title = "gloss" })
  end
end, {
  nargs = "?",
  desc = "切换激活的模型 profile（无参数时弹选择器）",
  complete = models,
})

vim.api.nvim_create_user_command("GlossLang", function(cmd)
  require("gloss").lang(cmd.args)
  vim.notify(("gloss: 目标语言已切换到 %s"):format(cmd.args), vim.log.levels.INFO, { title = "gloss" })
end, {
  nargs = 1,
  desc = "切换目标语言（会话内持续）",
})
