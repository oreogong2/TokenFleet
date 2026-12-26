# TokenFleet Agent 支持策略

TokenFleet 的原则是：能从本地日志中稳定读到 token 数，才进入正式统计。不能稳定验证的 Agent 先放在候选区，不用猜测数据污染用户的总量。

## 当前正式支持

| Agent | 状态 | 数据来源 | 说明 |
| --- | --- | --- | --- |
| Codex | 已支持 | `~/.codex/sessions` / `~/.codex/archived_sessions`，必要时回退 SQLite | 读取本地 token_count 事件，只统计数量；可选读取 5h / 7d 额度。 |
| Claude Code | 已支持 | `~/.claude/projects` | 读取 assistant message 的 usage 字段，按 `message.id` 去重，避免 thinking / text / tool_use 多行重复累计；可选通过 Claude Code 本机钥匙串凭证读取 usage 额度。 |

## 当前实验支持

beta.11 在 macOS 与 Windows 默认开启实验 Agent 来源总开关，升级后对老用户也统一生效；
用户可随时关闭，新版本中的显式关闭会永久尊重。自动来源默认统计最近 365 天；macOS 沿用用户原有统计窗口。Windows
的 ZCode 默认采集且不受该开关控制。Cursor 仍只处理主动导入的 CSV，并使用客户端正常
历史窗口；Copilot OTel 仍需用户自行开启 exporter，结果会标为 Copilot CLI 或 Copilot Chat。

| Agent | 数据来源 | 当前边界 |
| --- | --- | --- |
| ZCode | `~/.zcode/cli/db/db.sqlite` | 只读已完成的 `model_usage` 精确 usage 行。 |
| Hermes Agent | `~/.hermes/state.db` | 只读 session 级 token、请求数与成本字段。 |
| WorkBuddy | `~/.workbuddy/projects`、`~/Library/Application Support/WorkBuddyExtension` | 只解析 JSONL 中的 `usage` / `rawUsage`，不读取正文。 |
| CodeBuddy | `~/.codebuddy/projects`、`~/.codebuddy/sessions` | 按官方 transcript 约定读取 assistant `usage` / `rawUsage`，按会话和响应 ID 去重；已通过协议 fixture，仍待多台真实机器校准。 |
| Qoder | `~/.qoder/projects`、`~/.qoder-cn/projects` 下的 JSONL | 只统计 assistant message 的逐请求 usage，跳过 user 行和 session 汇总；已通过协议 fixture，仍待多台真实机器校准。 |
| Kimi Code / Kimi Work | `~/.kimi-code`、`~/.kimi` 以及应用数据目录内 `kimi-desktop/daimon-share/daimon/runtime/kimi-code/home` 下的 `sessions/**/wire.jsonl`。应用数据目录在 macOS 为 `~/Library/Application Support`，在 Windows 为 `%APPDATA%`。 | 同时扫描独立 CLI 与 Kimi Work 内嵌运行时，沿用实验来源开关；只解析 `step.end` usage，兼容 Anthropic 风格、OpenAI cache details 和 camelCase 三种结构。相同实际文件只读取一次，重复事件按 UUID 去重；每个根目录独立读取模型默认值。 |
| [Gemini CLI](https://github.com/google-gemini/gemini-cli/blob/main/packages/core/src/services/chatRecordingService.ts) | `~/.gemini/tmp/*/chats/session-*.json` 和 `.jsonl` | 只看模型消息，按会话和消息 ID 合并后写入的用量。同一条记录的缓存已包含在输入里。工具输入、回答和思考加上原始输入须与总数一致。旧版 JSON 最多 16 MiB。macOS 上同日同模型且输入、输出、缓存均相同的 CC Switch 记录在 120 秒内逐笔配对，保留代理记录。没有共享 ID 时可能误配或漏配。 |
| [MiMo Code](https://github.com/DaLongZhuaZi/mimo-usage-dashboard) | `~/.local/share/mimocode/mimocode.db`、`~/.mimocode_home/data/mimocode.db`，macOS 也查找 `~/Library/Application Support/mimocode/mimocode.db` | 兼容写出这种账本的小米 MiMo 桌面端。只查询 message 表中的助手用量，按消息 ID 去重。 |
| [MiniMax Code](https://github.com/MiniMax-AI/MiniMax-Code-MiniApps/blob/main/plugins/7723qqq/quota-bottle/miniapp/node/usage.mjs) | `~/.minimax/v2/sqlite/runtime-state.sqlite` | 只读取 local_runtime_token_usage。优先按 msg_id 去重，旧版没有此列时使用行 ID。模型缺失时显示 unknown。只有总数明确另计思考时才加到输出中。 |
| [Roo Code](https://openusage.sh/docs/providers/roocode/) 和 [Kilo Code 旧版扩展](https://github.com/Kilo-Org/kilocode-legacy) | 编辑器 `User/globalStorage` 下 `rooveterinaryinc.roo-cline` 或 `kilocode.kilo-code` 的 `tasks/*/ui_messages.json` | 读取带输入和输出数字的 api_req_started，兼容后续写入的 api_req_finished。按插件、任务和时间去重。没有独立适配新版 Kilo CLI。 |
| OpenCode | `~/.local/share/opencode/opencode*.db` | 兼容 v1 `message`、v2 `session_message` 和两表并存结构；SQL 只抽取模型、时间与精确 token 字段，不向应用层返回正文。 |
| Grok Build | `~/.grok/sessions/**/updates.jsonl` | 只统计 `turn_completed.usage` 的逐轮精确 token；支持多模型拆分、cache、reasoning 和完整的服务器成本，不采用 context window 估算。 |
| Qwen Code | `${QWEN_RUNTIME_DIR:-${QWEN_HOME:-~/.qwen}}/usage/token-usage-YYYY-MM.jsonl` | 读取官方自 v0.19 起写入的逐请求精确 usage；按记录 ID 去重，保留模型、会话和 subagent 来源，不使用曾出现重复问题的 session 汇总作主数据源。 |
| Cursor | 用户从 Cursor Dashboard 主动导入的 Usage CSV | 按新旧表头解析逐请求精确 token 与实际费用，重复导入自动去重；TokenFleet 只持久化时间、模型、token 和费用字段，不保留原始 CSV、账号或会话正文。个人账号没有公开稳定的逐请求 API，因此不读取 Cursor 登录态；团队管理员 API Key 后续作为独立入口。 |
| Cline | `~/.cline/data/sessions/**/*.messages.json`；兼容旧版 VS Code `globalStorage/**/tasks/*/ui_messages.json` | 新版按官方 messages v1 合约读取 assistant 终态的模型、精确 token 与成本；旧版合并 `api_req_started` / `api_req_finished`，并兼容 deleted/subagent usage。迁移后同 ID 新旧任务只计新版，且不读取消息正文。新版 `inputTokens` 已包含缓存，不重复加 cache。 |
| GitHub Copilot CLI / Chat | `${COPILOT_HOME:-~/.copilot}/session-store.db`；`COPILOT_OTEL_FILE_EXPORTER_PATH`；兼容 `~/.copilot/otel` | 当前 CLI 优先读取 `assistant_usage_events` 逐请求记录；旧版 CLI 与 Copilot Chat 读取 OpenTelemetry file exporter 中的 `chat` span，忽略 `invoke_agent` 根 span。同 session 且位于 store 覆盖窗口的 CLI OTel 会被压制；OTel 缺 conversation/session ID 时，只在 store 已覆盖的同一天压制 trace-ID fallback，较早历史与 Chat 仍保留。 |
| [Antigravity](https://github.com/getagentseal/codeburn/blob/main/docs/providers/antigravity.md) | `~/.gemini/` 下 antigravity、antigravity-cli、antigravity-ide 和 antigravity-acp 的 `brain/**/.system_generated/logs/transcript.jsonl` 与 `conversations/*.db` | 先读逐次 usage / usageMetadata 和 MODEL 发出的 DONE 状态 PLANNER_RESPONSE。同一会话没有可计入的日志时，才查询 gen_metadata 中有明确模型、时间和用量的记录。按会话及响应 ID 去重，缺响应 ID 时回退序号。生成记录缺少时间时，只取首个关联步骤的时间戳，不按文件修改日期推断。生成记录超过 4 MiB、步骤元数据超过 512 KiB、时间缺失、占位模型、只有部分日志的会话和旧版 .pb 可能漏计。 |
| Droid | `~/.factory/projects/**/session.jsonl` | 按 Factory SDK 的 result `tokenUsage` 统计逐轮精确 token；主动跳过累计 `TokenUsageUpdate`，避免重复。已通过协议 fixture，仍待真实版本样本校准。 |
| dsh | `${DSH_HOME:-~/.dsh}/sessions/**/session.jsonl.zstd`；兼容未压缩 `session.jsonl` | 按 DeepSeek Harness session 协议统计 `assistant/chunk usage`，没有 usage chunk 时才回退 message usage。压缩日志需要本机可执行的 `zstd`；全部不可读时显示 `missing_decoder`，明文可计但另有压缩-only 会话时显示 `partial_missing_decoder`，不会把缺失部分静默伪装成完整统计。 |
| Pi | `${PI_CODING_AGENT_SESSION_DIR:-${PI_CODING_AGENT_DIR:-~/.pi/agent}/sessions}/**/*.jsonl` | 按官方 session v3 合约读取 assistant message 的模型、provider、精确 usage 与实际成本；按 session ID + entry ID 去重，不保留正文。Pi 是模型路由器，实际模型名原样进入模型统计。 |
| OpenClaw | `${OPENCLAW_HOME:-${OPENCLAW_STATE_DIR:-~/.openclaw}}/agents/*/agent/openclaw-agent.sqlite`，兼容旧版/归档 `sessions/*.jsonl*` | 读取当前 `transcript_events.event_json` 的 assistant usage，并兼容 reset、deleted 和 SQLite 导入归档；按 session ID + event ID 跨 SQLite/JSONL 去重，保留模型、cache 和实际成本，不保存正文。远程 Gateway 的数据只存在远端主机，本地客户端不会假装已采集。 |

新增的五种来源已用模拟数据验证。部分 Claude 桌面端本地记录和 Antigravity 日志也在一台 Mac 上做过离线核对。仅凭安装了某个软件，无法判断它的版本是否保存了所需的用量字段。实验开关关闭时不扫描这些新增来源。

### 通过其他客户端使用 Codex 和 Claude Code

榜单按实际运行的工具归类。例如在 T3 Code 里调用 Codex，消耗计入 Codex。多个客户端共用默认目录时只统计一次。打开实验来源后还会查找下列独立目录，关闭后只保留两个工具的默认目录。远程主机或容器上的日志需要在实际运行工具的环境里采集。

| 客户端 | 额外查找范围 |
| --- | --- |
| [T3 Code](https://github.com/pingdotgg/t3code/blob/main/apps/server/src/project/AgentSessionScanner.ts) | `~/.t3/userdata/settings.json` 内启用的 Codex、Claude Agent 实例指定的 homePath 或环境变量。共享的 shadow home 跳过。 |
| [Paseo](https://github.com/getpaseo/paseo/blob/main/docs/data-model.md) | `~/.paseo/config.json` 中 agents.providers 为 Codex、Claude 或其衍生配置指定的 CODEX_HOME、CLAUDE_CONFIG_DIR。 |
| [Orca](https://github.com/stablyai/orca/blob/main/src/main/codex-usage/codex-session-file-discovery.ts) | macOS 的 Application Support/orca 或 Windows 的 %APPDATA%/orca 下的 codex-runtime-home、codex-accounts、claude-profiles 各自的 home。 |
| [Claude 桌面端的部分本地会话](https://github.com/ccusage/ccusage/issues/1200) | 兼容 Claude 和 Claude-3p 的 `local-agent-mode-sessions`、`claude-code-sessions` 下 `*/*/local_*/.claude/projects`，包括 Windows 商店安装目录。仅统计原生 assistant 用量，普通聊天、仅有 audit.jsonl 汇总或没有本机日志的云端会话不在此范围。 |

TokenFleet 也识别进程可见的 CODEX_HOME、CLAUDE_CONFIG_DIR、T3CODE_HOME 和 PASEO_HOME。扩展目录须位于当前用户主目录内。仅在本机解析配置以定位日志，不上传配置、路径、对话正文或身份凭据。Codex 复用原生会话和分段去重规则，归档仅用于还原历史基线。Claude Code 在同一目录的多个文件之间、不同目录之间都按消息 ID、请求 ID 或事件 UUID 合并镜像记录，优先使用终态。启用额外目录不改变原有记录的去重规则。没有可靠的逐次记录时，不通过额度百分比估算 Token。

为限制后台扫描，配置文件最大 2 MiB，每个原生工具最多额外发现 64 个配置目录。Claude 桌面端另外检查最多 512 个本地会话目录，超出范围的记录可能漏计。这些路径已用模拟目录和日志校验。记录是否进入榜单还取决于实际使用日期和统计天数。不同客户端版本和安装方式仍需单独核实。

## ZCode（macOS 随实验总开关；Windows 自动识别且不受开关控制）

beta.11 macOS 的 ZCode 随默认开启的实验 Agent 来源总开关采集，成员可在“设置 → 统计与采集”
随时关闭；Windows 的 ZCode 默认采集且不受该开关控制。TokenFleet 只读
`~/.zcode/cli/db/db.sqlite` 的独立
`model_usage` 表，只接受已完成且 Token 大于 0 的模型请求，并按用量行 ID 去重。
若非零的 `computed_total_tokens` 或 `provider_total_tokens` 与可上传四类 Token
分项合计不一致，采集器会失败关闭该行，不会猜测 `reasoning_tokens` 是否已包含在输出中。

这项实验采集不读取 `transcript.jsonl`、对话正文、工具参数、代码、项目路径或账号凭据，
也不读取 ZCode Coding Plan 的远程剩余额度。若设置页显示“结构待适配”，说明当前
ZCode 版本的本地用量表与已验证 schema 不一致，应提交脱敏的版本号、列名和行数诊断，
不得上传数据库或完整日志。Windows 客户端在该数据库存在时自动采集，已按 Windows 11、
ZCode 0.16.5 的 `model_usage` 字段补齐回归；它不打开 `transcript.jsonl`。

## 实验支持：CC Switch Proxy

TokenFleet 对 CC Switch 的支持定位为实验性的高级统计来源，source 名称为 `CC Switch Proxy`。它用于识别 Claude Code / Codex / Gemini 等客户端通过 CC Switch 或类似第三方模型路由工具发起真实代理请求时的 token、上游计费模型和成本。

默认主统计仍以 Codex 与 Claude Code 的本地原生日志为准。CC Switch Proxy 不会把数据写回原生 `Codex` / `Claude Code` 口径，而是使用独立客户端名：

- `claude` -> `Claude Code via CC Switch`
- `codex` -> `Codex via CC Switch`
- `gemini` -> `Gemini via CC Switch`
- 其他 `app_type` 会保留原值并追加 experimental 标记

当前 MVP 只读 `~/.cc-switch/cc-switch.db` 的 `proxy_request_logs` 表，并且只统计：

- `status_code >= 200 and status_code < 300`
- beta.19 允许缺少 `pricing_model` 的表依次使用 `model` 和 `request_model`。旧表没有数据时显示暂无有效记录。
- `data_source = proxy`；缺少该列、值为空或为其他来源时都不计入
- `input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens > 0`

Token 总量口径为 `input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens`。模型显示优先使用 `pricing_model`，其次是 `model`、`request_model`，都为空时显示 `unknown`。成本使用 CC Switch 写入的 `total_cost_usd`。

CC Switch 的 `data_source` 在真实库里可能是 `codex_session`、`opencode_session`、`session_log` 等值。这些通常是 CC Switch 从本地会话日志二次导入的统计，容易和 TokenFleet 已有 Codex / Claude Code 原生日志重复，所以 TokenFleet 不把它们计入 `CC Switch Proxy`。`usage_daily_rollups` 不是 MVP 主数据源，后续如果要支持历史 rollup，必须先确认去重策略和来源边界。

TokenFleet 只使用 SQLite 只读访问，不修改 CC Switch 配置，不开启代理接管。只有用户在 CC Switch 中开启 local routing 并实际产生代理请求后，`proxy_request_logs` 才会出现有效请求行；如果数据库存在但没有成功且 token 数大于 0 的请求行，source status 会显示为 `missing_valid_rows`。

## 已参考的项目

### CodeIsland

历史参考点：

- 入口应该轻量，不能打断当前工作流，也不能塞入完整仪表盘。
- 刘海屏与非刘海屏都必须安全，不得强依赖某一种屏幕结构。

TokenFleet beta.8 的最终取舍：

- 固定使用 macOS 原生菜单栏进度圆环，由系统管理位置和拥挤。
- 点击圆环打开轻量快览；完整信息进入原生主窗口。
- 不再提供 Token Island／刘海旁悬浮窗口，避免覆盖 Apple 或其他应用的状态项。

### cc-switch

参考点：

- 对 Claude Code 一类工具，代理层可以看到更完整的请求上下文。
- 对 OpenAI 兼容接口，流式返回如果没有打开 `stream_options.include_usage`，usage 可能缺失。

TokenFleet 不主动接管代理：

- 当前定位是 local-first、低打扰、不开代理。
- CC Switch Proxy 只作为实验数据来源读取真实代理请求元数据，必须单独和原生统计区分。

### TokenTracker

参考点：

- Codex 额度可以从 ChatGPT 使用量接口中识别 5h / 7d 两类窗口。
- Claude Code 额度可参考 Anthropic OAuth usage 接口，但需要用户本机有可用 OAuth 信息。
- Roo / Kilo / 旧版 Cline 这类 VS Code 扩展通常会把任务记录写到 `globalStorage` 下的 `ui_messages.json`。

TokenFleet 采用：

- Codex 额度窗口按 duration 明确区分 5 小时和 7 天。
- Claude Code 额度在设置打开后，尝试读取本机 Keychain 里的 `Claude Code-credentials`，并调用 Anthropic OAuth usage 接口。
- Cline 以官方 messages v1 合约和官方 legacy 实现为依据接入；其他 VS Code 扩展仍需真实样本或稳定合约。

## 候选支持

| Agent | 可行性 | 下一步 |
| --- | --- | --- |
| Kilo Code 新版 | 待确认 | 核实新版存储及与扩展历史的重叠范围。 |
| Windsurf / Trae | 中 | 暂不进入首批，等目标用户出现明确需求后再评估。 |

## 接入规则

1. 优先读官方或工具本地写出的 usage 字段。
2. prompt、代码和回复正文不进入统计或上传；支持来源的日志仍会在本机只读处理。
3. 不用“字数估算 token”作为默认统计口径。
4. 新 Agent 默认先进入实验区，至少用 2-3 台真实机器样本验证后再进入正式统计。
5. UI 上只展示有数据的 Agent，避免空状态造成误解。

官方格式依据：

- Pi session format：<https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/session-format.md>
- OpenClaw session storage：<https://github.com/openclaw/openclaw/blob/main/docs/reference/session-management-compaction.md>
- CodeBuddy hooks 与目录：<https://cloud.tencent.com/document/product/1831/137030>
- Qoder hooks transcript：<https://docs.qoder.com/extensions/hooks>
- Qoder SDK usage：<https://docs.qoder.com/cli/sdk/cost-usage>
- Copilot CLI OpenTelemetry：<https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference>
- Antigravity headless usage：<https://www.antigravity.google/docs/cli/headless/>
- Droid SDK `tokenUsage`：<https://docs.factory.ai/sdk/typescript>
- dsh session format：<https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/session.md>
