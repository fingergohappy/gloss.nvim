# 验收清单

对应 `SPEC.md` 第 8 节。**每一条都要在真实 Neovim 里实际操作**，不接受"读代码觉得没问题"。

打勾时请填写实际观察到的现象，不要只打勾。

**准备**：至少配两个 profile —— 一个 `protocol = "openai"`，一个 `protocol = "anthropic"`。
第 15 条要求两个协议都跑通。

## 验证手段

| 手段 | 命令 | 覆盖 |
|---|---|---|
| 单元 | `nvim -l tests/unit.lua` | 纯函数：SSE 切行、两协议解析/构造、缓存三元组、配置校验（49 项） |
| 端到端 | `python3 tests/mock_server.py 8777 &` + `nvim --headless -u NONE -l tests/e2e.lua` | 真实 curl + 真实 Snacks 浮窗打假端点：两协议全链路、错误路径、并发、缓存（58 项） |
| 真实 API | `nvim --headless -u NONE -l tests/live.lua` | 真实 DeepSeek：长文本流式、异步性 |
| 交互 TUI | `tmux new-session -d -s g -x 100 -y 28 "nvim -u tests/tui_init.lua FILE"` + `capture-pane` | 浮窗的实际渲染：尺寸增长、标题、关闭时机、选择器 |

假端点故意把 SSE **按字节**切在 JSON 内部甚至 UTF-8 序列中间，用来暴露跨 chunk 拼接 bug。

## 基本路径

- [x] **1. 单词翻译** — `hello` 上 `:Gloss` → 3 秒内浮窗出现中文
      实际：真实 DeepSeek，`beneficiaryActivationAllowed` 上 `:Gloss` → 1793 ms 后浮窗显示
      "允许受益人激活"。TUI 截屏同一操作显示"受益人激活已允许"。发起瞬间浮窗即出现，
      内容为占位符"翻译中…"。
- [x] **2. 显示关闭时机** — 移动光标 → 仍保留；按 `<Esc>` → 消失
      实际：浮窗 e2e 中移动光标并触发 `CursorMoved` 后译文仍为「你好」，
      随后按 `<Esc>` 窗口消失；虚拟文本专测也确认 extmark 移动后保留、`<Esc>` 后清除。
- [x] **3. 多行选区** — 选 3 行以上 `:Gloss` → 译文覆盖全部，不是只翻第一行
      实际：TUI 选中 6 行英文 `:'<,'>Gloss`，译文含第 1 句（"静默失败是最糟糕的结果"）
      直到第 6 句（"语言切换后会返回过时结果"），六句都在。e2e 另断言请求体里的
      user message 确实含 2 个换行符（= 3 行）。

## 流式

- [x] **4. 逐步出现** — 选区模式能看到文字一点点冒出来，不是等全部完成才显示
      实际：真实 DeepSeek 长文本，`ui.set` 被调用 **102 次**，其中 99 次内容变长；
      首片 1 ms 到达（占位符），全文 8170 ms 才完成 —— 即在完成前 8 秒里持续刷新。
      TUI 截帧：t+1s 浮窗 1 行 → t+2s 2 行 → t+3s 5 行。
- [x] **5. 窗口跟着长** — 流式时尺寸随内容增长，不溢出不截断
      实际：TUI 中窗口从 24 列 × 1 行（"翻译中…"）长到 60 列 × 5 行，
      边框完整闭合，中文按 wrap 折行，无一字溢出边框、无截断。
      靠 `Snacks.win` 的函数式 `width`/`height` + `win:update()` 重算实现。
- [x] **6. 长文本跨 chunk 拼接** — 用 ≥500 字文本，译文完整无乱码无丢字
      说明：这个 bug 短文本测不出来，必须用长文本
      实际：真实 DeepSeek，1177 字节原文 → **1031 字节译文**（约 340 个汉字）。
      断言"每一片都是前一片的前缀扩展"为 **true** —— 即 102 次刷新中没有任何一次
      发生回退或内容改写，等价于全程无丢字。搜索 U+FFFD 替换字符：**未出现**。
      假端点侧另加一层：按**字节**把 SSE 切成两半（切点可能落在 UTF-8 序列内部），
      openai / anthropic 两协议各收到 660 字节译文，均与期望字符串完全相等。
      单元测试还把整段 SSE **逐字节**喂进 `sse.feed`，结果与整段喂入完全一致。
- [x] **7. 单词模式不流式** — 一次性出现
      实际：单词模式 `ui.set` 只被调用 **1 次**（占位符→译文，无中间态）；
      e2e 断言假端点收到的请求体 `stream == false`。

## 配置与协议

- [x] **8. 单次切模型** — `:Gloss -model=<另一个>` 生效
      实际：e2e 断言 `:Gloss -model=an Japanese` 解析出 `{model="an", target="Japanese"}`，
      且单次调用不改变激活状态（下一次 `:Gloss` 仍用原 profile）。
- [x] **9. 持续切模型** — `:GlossUse claude` 后，后续 `:Gloss` 一直用 claude
      实际：e2e 里 `use("an")` 之后的 `:Gloss` 打到了 `/anthropic` 路径，请求体带顶层
      `system` 字段、`x-api-key` 与 `anthropic-version: 2023-06-01` 头 —— 确认换的是
      协议而不只是模型名。TUI 里 `:GlossUse claude` 后 `:Gloss` 报的是
      "环境变量 ANTHROPIC_API_KEY 未设置"，也证明会话层切换持续生效。
- [x] **10. 选择器切换** — `:GlossUse` 无参数 / `pick_model()` 弹出选择器，
      标出当前激活的，选中即切换。确认走的是 `vim.ui.select`
      实际：TUI 实际弹出，屏幕原样：
      ```
      gloss: 切换翻译模型
      1:   claude  (claude-opus-4-8)
      2: > fast    (deepseek-chat)
      3:   slow    (deepseek-reasoner)
      ```
      输入 `3` → 提示"gloss: 已切换到 slow"，随后 `current()` 返回 slow。
      这里显示为原生数字列表，是因为验收用的最小 init 没开 snacks picker 的
      `ui_select`；代码走的确实是 `vim.ui.select`（e2e 用 stub 断言了 items 与
      format_item 的输出），用户开了 snacks/dressing/telescope 会自动接管。
- [x] **11. 切到不存在的 key** — 报错 + 列出可用 key，不静默失败
      实际：`:GlossUse nope` → `gloss: 切换模型: "nope" 不存在（可用：fast, claude, slow）`，
      且激活状态未被改坏（e2e 断言切换失败后 `current().model` 不变）。
- [x] **12. 切语言** — `:Gloss Japanese` 单次生效；`:GlossLang Japanese` 持续生效
      实际：TUI 中光标停在 `failure` 上执行 `:Gloss Japanese` → 浮窗标题变为
      `gloss · fast → Japanese`，内容为「失敗」。e2e 断言单次语言不改变会话层的
      `active_target`，`GlossLang` 则改变。
- [x] **13. 函数式 prompt** — `prompt` 为函数时，返回值确实作为 system prompt 发出
      实际：单元测试里 `prompt = function(text, target, mode) ... end` 返回
      `FN:hi:Chinese:word`，`config.system_prompt` 原样返回该串；e2e 另确认假端点
      收到的 `messages[1].content` 即 system prompt 本身。
- [x] **14. 坏的 default_model** — 配不存在的 key → **setup 时就报错**
      实际：`config.setup{ models={a=...}, default_model="nope" }` 直接抛
      `gloss: 配置校验: default_model="nope" 不在 models 里（可用：a）`，
      `pcall` 返回 false。用 `error()` 而非 `notify`，报错停在用户 dotfiles 的调用栈上。
      同类校验：protocol 不是 openai/anthropic、profile 缺四个必需字段之一，均在 setup 抛错。
- [~] **15. 两个协议都跑通** — openai 和 anthropic 各自：单词翻译 ✓ 选区流式 ✓
      openai 实际：真实 DeepSeek 全部跑通。单词 1793 ms 出译文；选区流式 102 次增量刷新、
      1031 字节译文完整。
      anthropic 实际：**只在假端点上跑通，没有真实 API key 可用**（环境里没有
      `ANTHROPIC_API_KEY`）。假端点覆盖了全部 5 个协议差异点：`x-api-key` +
      `anthropic-version` 认证头、顶层 `system` 字段、`max_tokens` 默认 1024、
      非流式响应跳过 `thinking` 块取 `type=="text"`、流式只认 `text_delta` 且以
      `message_stop` 终止。单词翻译与选区流式（660 字节，跨 chunk）均通过。
      **拿到 key 后需要复跑这一条确认真实链路。**
- [x] **16. params 确实透传** — 放一个 provider 认识的参数，确认它进了请求体
      验证方式：假端点把收到的请求体原样写到 `/tmp/gloss_last_request.json`，测试读回断言
      实际：profile 配 `params = { temperature = 0.3 }`，落盘的请求体里
      `body.temperature == 0.3`，与 `model` / `stream` / `messages` 并列在顶层。
      单元测试另确认 `params` 里的任意键（含 gloss 完全不认识的）都会进请求体。
- [x] **17. params 能覆盖默认** — anthropic profile 写 `max_tokens = 64`，验证长文本被截断
      说明：证明覆盖了协议模块填的 1024 默认值
      实际：请求体层面已确证 —— 不写时 `max_tokens == 1024`，写 `params.max_tokens = 64`
      时请求体为 `64`（协议模块填的默认值排在 params 合并之前，被覆盖）。
      **"长文本真的被截断"这一步没做**：需要真实 Anthropic key，同第 15 条。

## 错误路径（最容易被跳过，但最重要）

- [x] **18. API key 缺失** — `unset` 后 `:Gloss` → 明确报错说缺哪个变量，**不是空浮窗**
      实际：TUI 里切到 claude profile 后 `:Gloss` →
      `gloss: 读取 API key: 环境变量 ANTHROPIC_API_KEY 未设置`，
      屏幕上浮窗数为 0（`grep -c '│'` = 0），确认没有留下空浮窗。且此时未发出任何请求。
- [x] **19. 端点不可达** — 改成不存在的域名 → 明确报错
      实际：endpoint 指向 `http://no-such-host.invalid/v1` →
      `gloss: 请求: curl 退出码 6: curl: (6) Could not resolve host: no-such-host.invalid`。
- [x] **20. 模型名错误** — 显示 API 返回的错误内容
      实际：真实 DeepSeek + `model = "no-such-model-xyz"` →
      `gloss: 请求: 响应中无 choices[1].message.content: {"error":{"message":"The supported
      API model names are deepseek-v4-pro or deepseek-v4-flash, but you passed
      no-such-model-xyz.","type":"invalid_request_error",...`
      —— provider 的原话（含它建议的正确模型名）直接摆在用户面前。
- [x] **21. 空取词** — 光标放空行 → WARN 提示，不发请求
      实际：`gloss: 取词: 光标下没有可翻译的文本`，级别 WARN，无浮窗，
      假端点的请求记录文件 mtime 未变 → 确认一个请求都没发。
      （这条最初是崩的：空行上 `expand("<cword>")` 抛 `E348` 而不是返回空串，已 pcall 兜住。）
- [x] **22. 流式中途断网** — 已显示内容保留，末尾追加错误说明
      实际：假端点 `/truncate` 发出 20 个字符后直接关闭连接、不发终止标记。浮窗最终内容：
      ```
      这是一段用来验证跨 chunk 拼接的中文
      ⚠ gloss: 请求: 响应中断（未收到流结束标记），以上是已收到的部分
      ```
      已收到的译文原样保留，错误另起一行追加，窗口没被清空、没有静默。
      被中断的内容**不写入缓存**。
      （这条也曾漏判：服务端关连接时 curl 仍以 0 退出，光看退出码会把半截响应当成功；
      改成以"是否收到终止标记"判断完整性。）
- [~] **23. 参数不被接受** — anthropic profile 的 params 里塞 `temperature = 0.5` 配 Opus 4.8
      预期：显示 API 返回的 400 原文（用户能看出是哪个参数不对）
      实际：机制已验证 —— 假端点返回 400 +
      `{"error":{"message":"temperature: unsupported parameter for this model"}}`，
      浮窗关闭并 notify ERROR 出这段原文，用户能直接读到是 temperature 的问题。
      **真实 Opus 4.8 未验证**（无 key，同第 15 条）。

## 缓存与并发

- [x] **24. 缓存命中** — 同一个词第二次 → 立即出结果，**无网络请求**
      验证方式：假端点每收到一次请求就重写 `/tmp/gloss_last_request.json`，比对 mtime
      实际：第二次 `:Gloss` **同步**就显示出"你好"（调用返回时窗口内容已是译文，
      不经过"翻译中…"中间态），且请求记录文件 mtime 与 1.1 秒前完全一致 → 确无请求。
      流式结果同样进缓存：重查同一段选区时 `ui.set` 只被调用 1 次（全文一次性显示，
      不重放流式过程）。
- [x] **25. 换语言重查** — 只改目标语言查同一个词 → **重新请求**
      实际：同一个词加 `target = "Japanese"` 后窗口回到"翻译中…"（说明发了请求），
      落盘请求体的 system prompt 含 `into Japanese`。
- [x] **26. 换模型重查** — `:GlossUse` 换 profile 后查同一个词 → **重新请求**
      实际：`use("an")` 后同一个词重新走了网络，且落到 `/anthropic` 端点。
      缓存 key 是 `(text, target, model_name)` 三元组，单元测试逐项验证了
      只换语言、只换模型都不命中。
- [x] **27. 重复触发** — 第一次未返回时再按一次 → 不出现两个浮窗，不崩溃
      实际：连续三次 `:Gloss`，最终屏幕上浮窗数为 **1**，内容正常显示译文，无报错。
      前两个请求被 `:kill(9)`。
      （这里曾有一个真 bug：取消标记是模块级布尔量，新请求把它重置为 false 后，
      被 kill 的旧请求的回调认不出自己已过期，把"请求失败"报到了新请求的浮窗上 ——
      表现为错误消息串到下一次操作。改成自增 generation 后消失。）

## 异步

- [x] **28. 编辑器不卡** — 等待响应时能继续移动光标、输入字符
      说明：验证异步是否真生效的唯一方式，读代码看不出来
      实际：真实 DeepSeek 请求在途的整个期间（约 8 秒），事件循环回调里持续往另一个
      buffer 写行：完成 **995 次** `nvim_buf_set_lines`（buffer 最终 996 行），
      期间**事件循环最长一次停顿 11 ms**（轮询间隔本身是 10 ms）。
      如果请求是同步的，这个数字会是 0 次 / 8000 ms。

---

**第 4、6、9、15、16、22、24、28 条的实际结果必须写进提交说明。**
不是"应该可以"，是"我执行了什么、看到了什么"。

## 未完成的部分

第 15、17、23 条涉及 **真实 Anthropic API** 的部分标记为 `[~]`：环境里没有
`ANTHROPIC_API_KEY`，只在假端点上验证了协议实现。拿到 key 后需复跑这三条。
