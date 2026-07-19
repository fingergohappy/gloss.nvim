-- 交互式验收用的最小 init：nvim -u tests/tui_init.lua <file>
vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.opt.runtimepath:prepend(vim.fn.expand("~/.local/share/nvim/lazy/snacks.nvim"))
vim.opt.termguicolors = true
require("snacks").setup({})

require("gloss").setup({
  models = {
    fast = {
      protocol = "openai",
      endpoint = "https://api.deepseek.com/chat/completions",
      model = "deepseek-chat",
      api_key_env = "DEEPSEEK_API_KEY",
      params = { temperature = 0.3 },
    },
    slow = {
      protocol = "openai",
      endpoint = "https://api.deepseek.com/chat/completions",
      model = "deepseek-reasoner",
      api_key_env = "DEEPSEEK_API_KEY",
      params = { temperature = 0.3 },
    },
    claude = {
      protocol = "anthropic",
      endpoint = "https://api.anthropic.com/v1/messages",
      model = "claude-opus-4-8",
      api_key_env = "ANTHROPIC_API_KEY",
      params = { max_tokens = 1024 },
    },
  },
  default_model = "fast",
  target = "Chinese",
  display = "virtual",
  timeout_ms = 60000,
})

vim.keymap.set({ "n", "v" }, "<leader>tw", "<cmd>Gloss<cr>", { desc = "翻译" })
vim.keymap.set("n", "<leader>tm", function()
  require("gloss").pick_model()
end, { desc = "切换模型" })
