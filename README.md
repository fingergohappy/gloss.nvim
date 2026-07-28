# gloss.nvim

> *gloss* (n.) 释义、注解 — 古籍字里行间写的那种小字注

用 LLM 翻译光标下的单词或选区，结果显示在浮窗或虚拟文本里。按 `<Esc>` 后消失。

**状态：** 已发布（v0.1.0）。规格见 [SPEC.md](SPEC.md)。

## 为什么不用现成的

调研过这几个：

| 插件 | 情况 |
|---|---|
| [llm.nvim](https://github.com/Kurama622/llm.nvim) | 有 WordTranslate，但附带十几个 AI tool，为一个翻译功能太重 |
| [vim-translator](https://github.com/voldikss/vim-translator) | 只支持 google/bing/youdao 等传统引擎，无 LLM，VimScript + Python |
| [translate.nvim](https://github.com/uga-rosa/translate.nvim) | 架构可扩展，但 `luv.read_start` 对分块 stdout 有截断风险，取词依赖 `viw` 有副作用，已一年多未更新 |

需求本身只有三步——取词、请求、显示浮窗——用内置 API 一百多行能做完，
不值得引入一个框架再跟它的抽象打架。

## 安装

```lua
{
  "fingergohappy/gloss.nvim",
  dependencies = { "folke/snacks.nvim" },
  opts = {
    target = "Chinese",
  },
  keys = {
    { "<leader>tw", "<cmd>Gloss<cr>", mode = { "n", "v" }, desc = "翻译光标下的词/选区" },
    { "<leader>tm", function() require("gloss").pick_model() end, desc = "切换翻译模型" },
  },
}
```

需要 `snacks.nvim`、环境变量 `DEEPSEEK_API_KEY`，以及系统里有 `curl`。

## 配置

```lua
require("gloss").setup({
  models = {
    fast = {
      protocol    = "openai",     -- "openai" | "anthropic"
      endpoint    = "https://api.deepseek.com/chat/completions",
      model       = "deepseek-chat",
      api_key_env = "DEEPSEEK_API_KEY",   -- 只接受环境变量名，不接受明文 key
      params      = { temperature = 0.3, max_tokens = 1024 },
    },
    claude = {
      protocol    = "anthropic",
      endpoint    = "https://api.anthropic.com/v1/messages",
      model       = "claude-opus-4-8",
      api_key_env = "ANTHROPIC_API_KEY",
      params      = { max_tokens = 1024 },
    },
  },
  default_model = "fast",
  target = "Chinese",
  prompt = nil,        -- string 模板（含 {target}）、function，或 nil 用内置默认
  timeout_ms = 10000,  -- 流式下是「空闲超时」：多久没有新内容才算超时，不是总时长
  stream = true,       -- 仅选区模式流式，单词模式始终一次性返回
  display = "float",   -- "float" 浮窗 | "virtual" 嵌入式虚拟文本（见下）
})
```

### 显示方式：浮窗还是虚拟文本

`display = "float"`（默认）弹 Snacks 浮窗。`display = "virtual"` 用嵌入式虚拟文本，
像 inlay hint 一样不弹窗、不遮挡代码：**单词的译文贴在光标行尾，选区的译文作为
虚拟行块显示在选区正下方**（流式时向下增长）。移动光标时会保留，按 `<Esc>` 才清除。

虚拟文本的高亮默认 link 到 `Comment` / `DiagnosticVirtualTextError`，想改就自己
覆盖，不必进配置：

```vim
hi! link GlossVirtualText  DiagnosticHint
hi! link GlossVirtualError DiagnosticError
```

profile 的固定字段只有 `protocol` / `endpoint` / `model` / `api_key_env`。
**其余一切模型参数放 `params`，原样透传进请求体** —— gloss 不校验、不转换，
所以新参数不用等插件更新。

> ⚠️ `temperature` / `top_p` / `top_k` 在 **Claude Opus 4.8 / 4.7、Sonnet 5、
> Fable 5 上已被移除，发送会返回 400**（不是忽略，是报错）。Sonnet 4.6、
> Haiku 4.5 及更早的 Claude 模型，以及所有 OpenAI 兼容端点仍然接受。

> ⚠️ **别用推理模型翻译**。开了思考的模型（如 `deepseek-v4-pro`）会把预算花在
> 思考上：实测翻一句话吐 184 个 `reasoning_content` chunk、只有 8 个是正文；
> 长文本则思考直接耗尽 `max_tokens`，译文一个字都出不来（gloss 只取正文增量，
> 不显示思考内容）。要用就在 `params` 里关掉 —— 这类开关都是纯透传，
> 不需要等插件支持：
>
> ```lua
> params = { max_tokens = 2048, thinking = { type = "disabled" } }
> ```

### `timeout_ms` 是空闲超时

流式下它的含义是**多久没有收到新内容**，而不是请求总时长 —— 否则长文本会在正常
吐字的过程中被拦腰砍断（60 行的选区要跑 14 秒，远超默认的 10 秒）。
非流式（单词模式）没有"中途"，仍按总时长计。

## 用法

```vim
:Gloss                      " 翻译光标下的词（一次性返回）
:'<,'>Gloss                 " 翻译选区（流式输出）
:Gloss Japanese             " 单次覆盖目标语言
:Gloss -model=claude        " 单次覆盖模型

:GlossUse                   " 弹出选择器切换模型（等同 pick_model()）
:GlossUse claude            " 直接切到指定 profile
:GlossLang Japanese         " 切换目标语言（会话内持续）
```

优先级：命令参数（单次）> `:GlossUse`（会话内）> `default_model`（配置）。

切模型用 `require("gloss").pick_model()` —— 走 `vim.ui.select`，你装的
snacks / dressing / telescope 会自动接管美化。绑个键就行：

```lua
vim.keymap.set("n", "<leader>tm", function() require("gloss").pick_model() end)
```

## 不做什么

刻意排除的功能，见 [SPEC.md 第 2 节](SPEC.md)：第三种协议、对 `params` 做校验、
**浮窗内的任何交互**（浮窗是只读展示，按 `<Esc>` 关闭）、持久化缓存、
替换缓冲区文本、整文件翻译、单词模式的流式。

## License

MIT
