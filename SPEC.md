# gloss.nvim — 实现规格

> 本文写给**没有其他上下文的实现者**。读完它应当足以完成实现，不需要追问设计意图。
> 偏离本规格的任何决定，先停下来问，不要自行改设计。

## 1. 这是什么

一个 Neovim 插件：把光标下的单词（或 visual 选区）送给 LLM 翻译，结果显示在浮窗里。

用户按一个键 → 浮窗弹出译文 → 按 `<Esc>` 浮窗消失。就这些。

## 2. MVP 范围

**做：**

| 能力 | 说明 |
|---|---|
| normal 模式取词 | 光标下的标识符/单词，**一次性返回，不流式** |
| visual 模式取选区 | 支持 `v` / `V` / `<C-v>`，**流式输出** |
| 两种协议 | `openai` 与 `anthropic`，见 3.2 |
| 多模型配置 | 一张 profile 表，`:GlossUse` 运行时切换激活（见 4.3） |
| 模型参数透传 | 每个 profile 一个 `params` 字典，原样合并进请求体 |
| 自定义 prompt | 支持字符串模板与函数两种形式 |
| 目标语言 | 全局默认 + 命令参数覆盖 |
| 浮窗显示 | 光标附近，移动光标时保留，按 `<Esc>` 才关 |
| 内存缓存 | 同一 (文本, 语言, 模型) 不重复请求 |
| 错误可见 | 失败必须让用户看到原因 |

**明确不做（MVP 阶段不要实现，即使你觉得很容易）：**

- ❌ **第三种协议** —— 只有 `openai` 和 `anthropic` 两个，见 3.2
- ❌ **对 `params` 做校验或转换** —— 纯透传，见 4.2
- ❌ 持久化缓存（写文件/sqlite）—— 内存表足够
- ❌ 替换缓冲区文本 / 写入寄存器 —— 只显示，不改用户的 buffer
- ❌ 翻译整个文件 / 整段注释块
- ❌ 语言自动检测
- ❌ **浮窗内的任何交互** —— 浮窗是只读展示，按 `<Esc>` 关闭。不在浮窗里挂键位、
  不做「浮窗内切模型重译」、不让浮窗可进入。换模型走 `pick_model()`，
  换完重新 `:Gloss` 一次即可
- ❌ 历史记录、侧边栏、telescope 集成
- ❌ 单词模式的流式 —— 见 3.5

范围膨胀是这个项目最大的风险。上面每一条都有人会觉得"顺手就加了"，不要加。

## 3. 已定案的技术决策

**这些不要重新提议。** 每条的理由已经过调研，重新讨论只会浪费时间。

### 3.1 用 `vim.system()`，不要用 `vim.loop.spawn` / `luv.read_start`

调研过 `uga-rosa/translate.nvim`，它用 `luv.spawn` + `luv.read_start`，每次 stdout
read 回调都直接处理并输出，分块到达时半截 JSON 会解析失败或浮窗闪现两次。

`vim.system()` 两种模式都支持，已在 nvim 0.12.4 实测：

```lua
-- 一次性（单词模式）：回调只触发一次，stdout 已完整收集
vim.system(cmd, { text = true }, function(result) end)

-- 流式（选区模式）：stdout 为函数时按块回调
vim.system(cmd, { stdout = function(err, chunk) end }, function(result) end)
```

**两种模式都用 `vim.system`，不要为了流式换回 luv。**

### 3.2 恰好两种协议：`openai` 与 `anthropic`

差异只有 5 个点（认证头、system 位置、max_tokens 是否必填、响应取文本路径、
SSE 增量与终止标记），封在两个协议模块里，**上层完全不感知协议**。

```
lua/gloss/protocol/openai.lua
lua/gloss/protocol/anthropic.lua
```

每个模块导出且只导出三个函数，签名完全一致：

```lua
--- 构造 curl 参数。stream 为 true 时请求流式响应。
--- @return string[] curl 的参数数组（不含 "curl" 本身）
M.build_args(profile, system_prompt, text, stream)

--- 从完整（非流式）响应体提取译文。
--- @return string|nil text, string|nil err  -- err 非 nil 时 text 必须为 nil
M.extract(body)

--- 解析一行 SSE。返回值三选一：
---   "delta", <文本片段>  —— 增量内容
---   "done",  nil         —— 流正常结束
---   nil,     nil         —— 本行无内容（心跳、event: 行、空行），忽略
M.parse_line(line)
```

**硬边界：不加第三种协议，不做协议自动探测，不写 provider 注册表。**
需要 Gemini 原生、Ollama 原生等，走它们的 OpenAI 兼容端点或 OpenRouter 网关。

一旦出现第三个 `protocol/*.lua`，或 `build_args` 里出现 `if profile.provider == ...`
这类二级分支，说明越界了。

### 3.3 `params` 是纯透传，不校验不转换

每个 profile 的 `params` 字典原样合并进请求体顶层。gloss **不认识**里面任何键，
不做校验、不做重命名、不做协议间转换。

**这是刻意的**：参数集随模型演进，任何白名单都会过时并挡住合法用法。
代价是配错参数会得到 provider 返回的 400 —— 这没问题，因为 6.4 要求
把 API 的错误原文显示出来，用户能直接看到是哪个参数不对。

> ⚠️ **必须写进 README 的坑**：`temperature` / `top_p` / `top_k` 在
> **Claude Opus 4.8 / 4.7、Sonnet 5、Fable 5 上已被移除，发送会返回 400**
> （不是忽略，是报错）。Sonnet 4.6、Haiku 4.5 及更早的 Claude 模型，
> 以及所有 OpenAI 兼容端点仍然接受。给 `params` 写文档时要提示这一条。

### 3.4 浮窗用 `Snacks.win()`，不用 `vim.lsp.util.open_floating_preview()`

流式场景文本不断变长，窗口尺寸要跟着变。

- `open_floating_preview` 的尺寸在创建时算死，流式要自己 `nvim_win_set_config` 重算
- `Snacks.win()` 的 `win:update()` 直接重算，`win.buf` 可写

省的正是重算尺寸那部分。snacks.nvim 是本插件唯一的第三方依赖。

### 3.5 流式只在选区模式

单词模式响应通常 3~5 个字、1~2 秒返回，流式收益接近零，还会看到字一个个蹦出来。
选区模式（多行文本）才有真实收益。

**不要「顺手给单词模式也加上」** —— 那是两条代码路径的复杂度换零收益。

### 3.6 取词：normal 用 `<cword>`，可用时优先 treesitter 节点

`vim.fn.expand("<cword>")` 对 `foo.bar` 只取到 `foo`。代码场景的主要目标是
`beneficiaryActivationAllowed` 这类驼峰长标识符，`<cword>` 够用；
若 treesitter 可用，优先取光标所在 identifier 节点的文本。

**不要用 `viw` 之类的 normal 命令取词** —— 会改变 visual 选区和光标位置，有副作用。

### 3.7 缓存 key 是 `(text, target, model_name)` 三元组

只改目标语言或只换模型都该重新请求。只用 text 做 key 是错的。

**流式结果也要进缓存**，命中后一次性显示（不重放流式过程）。

### 3.8 API key 只从环境变量读

配置里只接受环境变量名，**不提供直接传 key 字符串的选项** ——
那会诱导用户把密钥写进 dotfiles 提交上去。

## 4. 配置项

### 4.1 完整配置

```lua
require("gloss").setup({
  -- 模型 profile 表。key 是给用户用的短名，任意字符串。
  models = {
    fast = {
      -- 以下四个是连接必需字段
      protocol    = "openai",                                  -- "openai" | "anthropic"
      endpoint    = "https://api.deepseek.com/chat/completions",
      model       = "deepseek-chat",
      api_key_env = "DEEPSEEK_API_KEY",

      -- 其余一切模型参数放这里，原样合并进请求体顶层。
      -- gloss 不认识、不校验、不转换任何键（见 3.3）。
      params = {
        temperature = 0.3,
        max_tokens  = 1024,
      },
    },

    claude = {
      protocol    = "anthropic",
      endpoint    = "https://api.anthropic.com/v1/messages",
      model       = "claude-opus-4-8",
      api_key_env = "ANTHROPIC_API_KEY",
      params = {
        max_tokens = 1024,
        -- 注意：Opus 4.8 不接受 temperature，写了会 400（见 3.3）
      },
    },
  },

  default_model = "fast",   -- 必须是 models 里存在的 key

  -- 默认目标语言。自由字符串，直接插进 prompt，不做枚举校验
  target = "Chinese",

  -- prompt 支持三种形式：
  --   string   —— 模板，替换 {target} 占位符
  --   function —— fun(text, target, mode: "word"|"selection"): string
  --   nil      —— 使用内置默认（见 6.2）
  prompt = nil,

  timeout_ms = 10000,

  -- 仅选区模式流式（见 3.4）；此项用于整体关闭流式，调试用
  stream = true,

  cache = { enabled = true, max_entries = 500 },  -- 超出按插入顺序淘汰最旧

  win = {},   -- 透传给 Snacks.win()
})
```

### 4.2 `params` 的边界

**profile 的固定字段只有四个**：`protocol` / `endpoint` / `model` / `api_key_env`。
除此之外的一切模型参数 —— `temperature`、`max_tokens`、`top_p`、`stop`、
`presence_penalty`、以后出现的任何新参数 —— **一律走 `params`，不要在 profile
上新开固定字段，也不要在代码里列举支持哪些参数**。

实现要求：

- `params` 的键值原样合并进请求体顶层，晚于 gloss 自己设的字段，**允许覆盖**
  （用户想覆盖 `stream` 或 `model` 就让他覆盖，那是他的选择）
- 不做白名单、不做类型检查、不做协议间键名转换（例如**不要**把 OpenAI 的
  `max_tokens` 自动翻译成别的名字）
- `params` 缺省为空表

**唯一的例外**：Anthropic 协议要求 `max_tokens` 必填。协议模块在合并 `params`
**之前**先填一个默认值（`1024`），用户在 `params` 里给了就自然覆盖掉。
这是为了让没读文档的用户也能跑起来，不是给 `max_tokens` 开特权字段。

### 4.3 激活哪个 profile —— 三层，就近覆盖

```
命令参数 -model=   >   运行时激活的 profile   >   config.default_model
（单次）              （:GlossUse 设置，会话内持续）    （配置文件里的兜底）
```

- **配置层**：`default_model` 是启动时激活的 profile
- **会话层**：`:GlossUse claude` 切换当前激活的 profile，之后所有 `:Gloss`
  都用它，直到再次切换或重启 nvim。**不写回配置文件**（不改用户的 dotfiles）
- **单次层**：`:Gloss -model=fast` 只影响这一次，不改变激活状态

`target`（目标语言）同理：`config.target` → `:GlossLang Japanese` → `:Gloss Japanese`。

### 4.4 命令接口

```vim
:Gloss                      " 用当前激活的 profile + 语言
:Gloss Japanese             " 单次覆盖目标语言
:Gloss -model=claude        " 单次覆盖模型
:Gloss -model=claude Japanese
:'<,'>Gloss                 " 选区（流式）

:GlossUse                   " 无参数：弹出选择器，选中即切换（见 4.5）
:GlossUse claude            " 直接切换到指定 profile
:GlossLang Japanese         " 切换目标语言（会话内持续）
```

参数解析规则：以 `-` 开头的是选项，其余第一个位置参数是目标语言。

补全要求：`:GlossUse` 和 `:Gloss -model=` 之后都要能补出 `models` 表里的 key。
`:GlossUse` 切到不存在的 key 时报错并列出可用的，**不要静默失败**。

### 4.5 公开 API

```lua
require("gloss").setup(config)
require("gloss").translate(opts)   -- opts: { model?, target?, mode? }
require("gloss").use(name)         -- 切换激活的 profile，返回 ok, err
require("gloss").pick_model()      -- 弹选择器切换激活的 profile
require("gloss").current()         -- 返回 { model = "...", target = "..." }
```

**`pick_model()` 必须用 `vim.ui.select()`，不要用 `Snacks.picker`。**
`vim.ui.select` 是内置接口，用户装了 snacks / dressing / telescope 任意一个都会
自动接管并美化它 —— 零额外代码就能得到好看的选择器，而直接调 `Snacks.picker`
反而把用户锁死在一种 UI 上。

选择器每项显示 `<key>  (<model>)`，当前激活的加前缀标记，例如：

```
> fast    (deepseek-chat)     ← 当前
  claude  (claude-opus-4-8)
```

`:GlossUse` 无参数时调用的就是这个函数。用户自己绑快捷键：

```lua
vim.keymap.set("n", "<leader>tm", function()
  require("gloss").pick_model()
end, { desc = "gloss: 切换翻译模型" })
```

`current()` 是给 statusline 用的。**不要自己写 statusline 组件**，暴露函数就够了。

## 5. 目录结构

```
lua/gloss/init.lua              -- setup()、公开 API
lua/gloss/config.lua            -- 默认值、合并、校验
lua/gloss/select.lua            -- 取词/取选区
lua/gloss/client.lua            -- 调协议模块拿 curl 参数 + vim.system（两种模式）
lua/gloss/protocol/openai.lua   -- build_args / extract / parse_line
lua/gloss/protocol/anthropic.lua-- 同上，签名一致
lua/gloss/sse.lua               -- 跨 chunk 行缓冲（协议无关，只切行）
lua/gloss/ui.lua                -- Snacks.win 封装：创建、增量追加、关闭
lua/gloss/cache.lua             -- 内存缓存
plugin/gloss.lua                -- :Gloss 命令注册与补全
tests/                          -- 见第 8 节
```

模块单向依赖：`init` → 其他；`client` → `protocol/*`；
`ui`/`cache`/`select`/`sse` 之间不互相 require。

**`sse.lua` 只负责把字节流切成完整的行**（处理跨 chunk 截断），
每一行交给协议模块的 `parse_line` 去理解 —— 行缓冲逻辑两个协议共用，不要写两遍。

## 6. 行为契约

### 6.1 两种协议的请求

**`protocol = "openai"`** — `POST <endpoint>`

```
Content-Type: application/json
Authorization: Bearer <os.getenv(api_key_env)>
```
```json
{
  "model": "<profile.model>",
  "stream": false,
  "messages": [
    { "role": "system", "content": "<见 6.2>" },
    { "role": "user",   "content": "<待翻译文本>" }
  ]
}
```

**`protocol = "anthropic"`** — `POST <endpoint>`

```
Content-Type: application/json
x-api-key: <os.getenv(api_key_env)>
anthropic-version: 2023-06-01
```
```json
{
  "model": "<profile.model>",
  "max_tokens": 1024,
  "stream": false,
  "system": "<见 6.2>",
  "messages": [
    { "role": "user", "content": "<待翻译文本>" }
  ]
}
```

两者的差异**只有这些**：

| | openai | anthropic |
|---|---|---|
| 认证头 | `Authorization: Bearer` | `x-api-key` + `anthropic-version: 2023-06-01` |
| system 位置 | `messages[0]`，role 为 `"system"` | **顶层 `system` 字段**，不进 messages |
| `max_tokens` | 可选，不填 | **必填**，默认 1024（见 4.2） |

选区模式时两者都设 `"stream": true`。`params` 在这些字段**之后**合并（见 4.2）。

### 6.2 默认 prompt

```
You are a translation engine. Translate the user's text into {target}.
The input may be a single word, an identifier, or a code comment.
Return ONLY the translation. No explanation, no quotes, no original text.
```

用户传字符串时替换 `{target}`；传函数时直接用返回值。

### 6.3 非流式响应取文本

**openai** — `choices[1].message.content`（Lua 下标从 1 开始）

**anthropic** — `content` 是**块数组**，取第一个 `type == "text"` 的块的 `.text`：

```lua
for _, block in ipairs(body.content or {}) do
  if block.type == "text" then return block.text end
end
```

> 不要写死 `content[1].text` —— 开了思考的模型会在前面插 `thinking` 块。
> 本插件不开思考，但硬编码下标会在用户换模型时突然坏掉。

**anthropic 额外检查**：`stop_reason == "refusal"` 表示模型拒绝了请求，
此时 `content` 可能为空。按 6.4 当作错误显示，不要显示空浮窗。

### 6.4 SSE 解析（选区模式）

**openai** 的流式响应：

```
data: {"choices":[{"delta":{"content":"翻"}}]}

data: [DONE]
```
增量在 `choices[1].delta.content`（首片常只有 role，可能不存在，要容错）；
终止标记是 `data: [DONE]` —— **不要送去 `vim.json.decode`**。

**anthropic** 的流式响应：

```
event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"翻"}}

event: message_stop
data: {"type":"message_stop"}
```

增量在 `delta.text`，且**必须先判断 `delta.type == "text_delta"`**
（还有 `thinking_delta`、`input_json_delta` 等其他类型）。
终止是 `event: message_stop` / `data` 里 `type == "message_stop"`，
**Anthropic 没有 `[DONE]`** —— 照搬 OpenAI 的终止判断会导致流永远不结束。

以 `event:` 开头的行直接忽略（`data:` 行里的 `type` 字段已经足够判断）。

两个协议共同的解析要点：

1. **一个 chunk 可能包含半行** —— `sse.lua` 维护缓冲区，只把以 `\n` 结尾的完整行
   交给 `parse_line`，剩余不完整部分留到下个 chunk 拼接。**这是流式最容易出错的地方。**
2. 只处理以 `data: ` 开头的行，其余（`event:` 行、空行、注释行）返回 `nil` 忽略
3. 终止标记不同（`[DONE]` vs `message_stop`），且都不能盲目送去 `vim.json.decode`
4. 增量字段可能不存在（首片常只有 role / 只有块开始事件），要容错
5. 累积的完整文本在流结束后进缓存

### 6.5 错误处理 —— 全部 fail-loud


**绝不静默失败。** 每种情况都要让用户看到具体原因：

| 情况 | 行为 |
|---|---|
| `default_model` 不在 `models` 里 | setup 时就报错，不要等到第一次调用 |
| `-model=` 指定了不存在的 profile | notify ERROR，列出可用的 key |
| 环境变量未设置 | notify ERROR，指明缺哪个变量名 |
| curl 退出码非 0 | 显示退出码 + stderr 前 200 字符 |
| 响应不是合法 JSON | 显示原始响应前 200 字符 |
| 无 `choices[1].message.content` | 显示整个响应体（大概率是 API 报错，里面有原因） |
| 超时 | 明确说超时，附上 timeout_ms 值 |
| 取词为空 | notify WARN，不发请求 |
| **流式中途失败** | 保留已显示的内容，**在窗口末尾追加一行错误说明**，不要清空也不要静默 |

空浮窗、静默 return、只打印 "failed" 都不接受。

### 6.6 并发

一次只允许一个在途请求。第二次调用时若上一个未完成，取消上一个
（`vim.system` 返回的 handle 有 `:kill()`），并关闭其窗口。

## 7. 已知的坑（调研来的，别踩）

1. **`vim.system` 的回调在 libuv 线程**，直接调 `vim.api.*` 会报
   `E5560: nvim_xxx must not be called in a lua loop callback`。
   碰任何 vim API 前先 `vim.schedule()`。**流式回调每一片都要注意这点。**

2. **`vim.json.decode` 遇到非 JSON 会 error 而不是返回 nil**，必须 `pcall` 包起来。

3. **SSE 跨 chunk 截断** —— 见 6.3 第 1 点。这是流式实现最常见的 bug，
   且在短文本测试时不会暴露，必须用长文本验证。

4. **curl 的 `-d` 参数含特殊字符**：用 `vim.system` 传参数数组（不经 shell），
   不要拼成一整条 shell 命令字符串，否则引号转义会出问题。

5. **流式要给 curl 加 `-N`**（禁用 buffering），否则 curl 自己会攒够一批才吐，
   流式效果消失。

6. **visual 模式下 `'<` `'>` 标记在命令执行时才更新**。若从 `<Cmd>` 映射调用，
   `mode()` 仍是 visual；若从 `:` 映射调用，已退回 normal。取选区要覆盖这个差异。

7. **流式期间不要让窗口抢焦点**，否则用户没法继续编辑。`Snacks.win` 建
   窗口时注意 `enter = false`。

8. **Anthropic 的流没有 `[DONE]`** —— 终止是 `message_stop`。照搬 OpenAI 的
   终止判断会让流式永远等不到结束，浮窗一直转。

9. **Anthropic 的 `delta` 有多种 type** —— 必须判 `delta.type == "text_delta"`
   再取 `.text`，否则会把思考内容或工具参数当成译文显示出来。

10. **Anthropic 非流式响应的 `content` 是块数组** —— 用 `type == "text"` 找块，
    不要写死 `content[1]`（见 6.3）。

11. **`max_tokens` 在 Anthropic 是必填** —— 漏了会 400 而不是用默认值。

## 8. 验收标准

**编译通过、没有 lua 语法错误，都不算完成。** 以下每一条都要实际操作验证：

### 基本路径
1. buffer 里输入 `hello`，光标放上面，`:Gloss` → 3 秒内浮窗出现中文译文
2. 移动光标 → 浮窗仍保留；按 `<Esc>` → 浮窗消失
3. visual 选中 3 行以上文本 `:Gloss` → 译文覆盖全部选中内容，不是只翻第一行

### 流式
4. **选区模式能观察到文字逐步出现**（不是等全部完成才一次性显示）
5. **选区流式时窗口尺寸跟着内容增长**，文字不溢出、不被截断
6. **用一段长文本（≥ 500 字）验证 SSE 跨 chunk 拼接**，译文完整无乱码、无丢字
7. 单词模式 `:Gloss` **不走流式**（一次性出现）

### 配置与协议
8. `models` 配两个 profile，`:Gloss -model=<另一个>` 能单次切换成功
9. **`:GlossUse <name>` 切换后，后续 `:Gloss` 持续用新 profile**（会话内生效）
10. `:GlossUse` 无参数 / `pick_model()` 弹出选择器，标出当前激活的，选中即切换
11. `:GlossUse <不存在的key>` → 报错并列出可用 key，不静默失败
12. `:Gloss Japanese` 能单次覆盖目标语言；`:GlossLang` 能持续覆盖
13. 自定义 `prompt` 为函数时生效（返回值确实作为 system prompt 发出）
14. `default_model` 配一个不存在的 key → **setup 时就报错**
15. **两个协议都跑通**：配一个 `protocol="openai"` 的和一个 `protocol="anthropic"`
    的 profile，各自单词翻译 + 选区流式都正常
16. **`params` 确实透传**：在 params 里放一个该 provider 认识的参数
    （如 openai 的 `temperature`），抓包或看 provider 报错确认它进了请求体
17. **`params` 能覆盖默认**：anthropic profile 的 params 里写 `max_tokens = 64`，
    验证长文本被截断（证明覆盖了协议模块填的 1024 默认值）

### 错误路径
18. `unset DEEPSEEK_API_KEY` 后 `:Gloss` → 明确报错说缺这个变量，不是空浮窗
19. endpoint 改成不存在的域名 → 明确报错
20. model 改成不存在的模型名 → 显示 API 返回的错误内容
21. 光标放空行 `:Gloss` → WARN 提示，不发请求
22. **流式进行到一半断网** → 已显示内容保留，末尾追加错误说明
23. **anthropic profile 的 params 里塞 `temperature = 0.5` 配 Opus 4.8**
    → 显示 API 返回的 400 原文（这是 3.3 说的「用户能看到是哪个参数不对」）

### 缓存与并发
24. 同一个词第二次 `:Gloss` → 立即出结果，且无网络请求
25. 只改目标语言再查同一个词 → **重新请求**（验证 key 是三元组）
26. `:GlossUse` 换 profile 后查同一个词 → **重新请求**（同上）
27. 第一次请求未返回时再按一次 `:Gloss` → 不出现两个浮窗，不崩溃

### 异步
28. **翻译过程中编辑器不卡** —— 能继续移动光标、输入字符
    这条是验证异步是否真的生效的唯一方式，读代码看不出来

**第 4、6、9、15、16、22、24、28 条的实际操作结果必须写进提交说明**
——不是"应该可以"，是"我执行了什么、看到了什么"。

## 9. 代码风格

- 每个导出函数要有注释，且**注释必须包含从签名读不出来的信息**：一条约束、一个边界、
  或一个"为什么这样做"。禁止把函数名拆成句子当注释
  （`-- translate translates the text` 这种直接删掉重写）。
- 错误信息统一格式：`gloss: <动作>: <原因>`
- 第三方依赖只有 `snacks.nvim`。除此之外只用 Neovim 内置 API + 系统的 `curl`。
- 单个文件不超过 150 行。超了说明模块该拆。
