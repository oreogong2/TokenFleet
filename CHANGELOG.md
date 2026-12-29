# Changelog

## 0.1.0-beta.21 - 2026-12-29

GitHub 自愿升级版。见[升级须知和恢复步骤](docs/UPGRADE-beta.21.md)。

- Mac 和 Windows 识别 Codex 在会话目录里压缩的历史日志。升级后按原统计范围重新汇总，原本开启同步的设备会在同步时补传可核实的日用量。同一个会话的明文与压缩副本只计一次。
- Mac 阻止升级前缓存抢先覆盖历史，重算后重新核对 Codex 日汇总回执。其他工具的回执保持原样。Windows 读取期间遇到文件切换时会保留旧账，待下一轮重算。
- Windows 安装记录保留来源和版本，兼容旧版迁入，并让不认识新格式的旧安装器在预检时停止。现有 beta.19、beta.20 用户请勿重跑旧安装命令。
- Mac 默认跳过同版本重装的备份，支持查看并选择备份，阻止有社群连接记录的设备降回不支持上传日期保护的版本。
- 统一 Windows 安装说明，明确浏览器下载的脚本可能被系统阻止、暂停同步后的联网范围和早期版本升级前的注意事项。

## 0.1.0-beta.20 - 2026-12-27

GitHub 自愿试用版。已装好的版本可以继续使用，官网安装页和应用内检查更新仍沿用原版本。

- Mac 升级记录加入版本信息，保留原签名身份，防止误跑旧脚本覆盖新版。Windows 原位升级和单次手动同步保留自动启动选择。
- 新版升级助手只取指定标签的完整历史，核对提交号和源码版本。旧版留用、跨版升级与恢复见[升级说明](docs/UPGRADE-beta.20.md)。
- 沿用 beta.19 的服务端、接口和设备绑定规则。原版可继续使用，本次无需数据库迁移。

## 0.1.0-beta.19 - 2026-12-26

- Mac 采集器 0.2.8，Windows 采集器 0.2.0-windows.9。Windows 普通账号升级时保留本机操作凭据文件的所有者，核对现有访问权限。
- 保持未确认型号的历史账本名称。修正全部拒收时的成功提示、空同步回执和年报反馈，避免重复启动升级。Windows 安装器改为在安装验证完成后配置同步，兼容缺少登录项的账号。

- 增加本机健康检查、待上传记录提示和本人设备明细，可对比上周同期、30 天日均、模型增长、缓存占比和两年月度记录。个人设备数据不公开。今日没上榜也可从已连接的设备分享自己的年报。
- 安装页可复制系统对应的固定版本命令，客户端可检查版本，经本人核对确认后升级。Windows 升级保留上一个程序目录。
- 按自然年查看今年和去年的社群用量、活跃天数、峰值单日、月度分布、主力工具和模型、估算覆盖率及排名。本人可从客户端生成年度分享图。
- Mac 在网络恢复后提前补传变化记录，减少聚合内存开销，兼容缺少计价型号的 CC Switch 表。Windows 修复周图漏项、计划任务被拒时首次与手动同步受阻的问题，支持当前用户登录启动。感谢 [@sproulefasial-svg](https://github.com/oreogong2/TokenFleet/pull/5) 提供问题线索与回退思路。
- 支持 DeepSeek 每日峰时小计、Gemini Helium 和 Mac 的 Cursor 专属单价。数据和价格证据不足时继续标明未计价。服务端须先升级，详见 [升级说明](docs/UPGRADE-beta.19.md)。

## 0.1.0-beta.18 - 2026-12-13

- macOS 新安装和 Windows 默认统计最近 365 天，含当天。已有的 macOS 统计窗口和关闭的实验来源会保留。首次刷新可能补计历史用量，已开启同步的设备可能更新个人总量和榜单，换机后的上传日期限制不变。
- 修正多目录中的 Codex、Claude Code 镜像及部分 Gemini、Qoder、MiMo、MiniMax 用量。读取缓存时显示加载状态，合并并发的同步请求。

- 增加对 T3 Code、Paseo、Orca 和部分 Claude 桌面会话的本机日志识别，按底层 Codex 或 Claude Code 归类。补充 Gemini 4 和 GPT-6.3 Astra 的估价支持，未配置单价的用量保留未定价状态。
- Mac 减少启动与历史页重复计算，改善钥匙串读取等待和同步恢复。Windows 分开显示本机用量与社群名次，增加近 365 天用量和活跃天数。
- 网页榜单增加近 365 天、工具及模型筛选，支持查看估价覆盖率与公开单价。管理员需另行升级服务端和网页，新版客户端可先独立安装。
- Mac 采集器 `0.2.7`，Windows 采集器 `0.2.0-windows.8`。见 [beta.18 升级说明](docs/UPGRADE-beta.18.md)。

## 0.1.0-beta.17 - 2026-11-17

- Mac / Windows 按 Codex 物理日志标识和 history_base 的精确字节、序号边界接续累计值；保留已发生的回退分支消耗，不将历史前缀再次计入续写日期。
- Windows 保留同一逻辑会话的不同日志分段，修复只取最长文件造成的续写遗漏；Mac 修正增量缓存的分段锚点与请求去重标识。
- 被引用的压缩前序日志递归纳入完整计量，保留付费尾部；严格验证继承累计值，祖先变化使增量缓存重新核实。
- Mac 派生缓存升级重建，沿原连接自动同步历史纠正；完全重复的日期/型号保留明确零值，覆盖旧错误汇总及其费用。缺少或无法验证前缀时阻止本轮 Codex 桶上传，避免以不完整数据覆盖已有账本。
- Mac collector 0.2.6；Windows collector 0.2.0-windows.7。保持原设备身份、签名、统计窗口及换机上传日期限制，无服务端迁移。

## 0.1.0-beta.16 - 2026-10-27

- macOS Kimi 实验来源新增 Kimi Work 内嵌运行时根目录 `~/Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home`，读取其中的 `sessions/**/wire.jsonl`，保留 `~/.kimi-code/sessions`。实验开关已开启的用户升级后会自动扫描新增目录，并按原有统计窗口补计历史（默认 180 天）；显式关闭仍保留。
- Kimi Work 日志变化纳入自动刷新检测；两个目录共存时按实际文件路径和事件 UUID 去重，分别保留各自的模型默认值。仍只累计 `step.end` 用量，不重复累计 `usage.record`。
- 本次只调整 Mac Kimi 来源和发布身份，Mac 采集器升至 `0.2.5`；Windows 采集器保持 `0.2.0-windows.6`，未增加 Windows Kimi Work 路径支持。无此需求的 Mac 用户及 Windows 用户可继续使用 beta.15；无需重新登记或清理状态。详见 [beta.16 升级说明](docs/UPGRADE-beta.16.md)。

## 0.1.0-beta.15 - 2026-09-27

- Mac、Windows 检测到换机后持久化上传起始日期；重新连接只上报检测当天及以后日桶，重启、再次连接和 Mac 强制同步均保留限制。同机升级、本地完整历史不受影响，服务器旧历史不删除。
- Mac Codex 增量采集仅在等待子会话首次自身设置边界时重扫；边界确认后的每轮设置记录继续增量追加。
- 两端带 `history_base` 的 Codex 引用式 fork 保留旧计数规则，不进入复制型继承新规则；Mac 派生缓存首次升级重建，原始日志保留。
- 补充机器 SHA-256 摘要的隐私说明和服务端回退至机器绑定协议之前的兼容限制。

## 0.1.0-beta.14 - 2026-09-27

### 统一费用与多设备

- Mac 费用统一使用服务端官方公开价格目录并缓存，原日志费用保留；无公开价明确标注。服务端历史价格已备份后重算，费用榜按已计价金额为所有参与成员排名，已有价格行的每周维护保持冻结。
- Mac 与 Windows 绑定机器标识摘要；换机在认证联网前清除本机旧连接并要求重连，同机升级保留身份。原始硬件标识不上传。
- 已连接成员可生成 15 分钟单次码，自助把另一台设备加入同一昵称；仅重发本人未用的自助码，不影响管理员签发码。
- 按 Codex 官方源码确认的分叉规则，在已核验版本和官方复制边界下修正复制型分叉继承计数；基线只扣一次，普通父子关系不新增扣除。保留型号、工具、来源和日期，不迁移服务端旧行。
- 设备码校验兼容签名允许的时钟偏差，Mac 启动连接状态先检查机器，码到期清除。Mac 采集器 0.2.3，Windows 采集器 0.2.0-windows.5。

升级保留原状态与凭据，不卸载、不重新创建昵称；机器绑定后不要降回 beta.13 或更早版本。详见 [升级说明](docs/UPGRADE-beta.14.md)。共享 AI 日志的历史重复、unknown 恢复及 Claude 缓存分项继续保持已披露边界。

## 0.1.0-beta.13 - 2026-09-26

### 同步恢复与统计完整性

- Mac 每次请求重新签名；时钟偏差自动重试一次，临时失败按退避重试，升级后恢复旧版遗留的停止状态。已确认的凭据失效会提示重新连接。
- 服务端明确指出的无效上传桶单独隔离，其余正常桶继续同步；被拒绝的桶不会标记上传成功。Windows 状态页显示最近尝试、最近成功和异常摘要。
- Windows 的 Codex、Claude Code 异常记录按记录隔离，不再连带丢弃同日同型号的正常用量。Mac 本地保留不完整统计，只把可证实的精确部分上传，并显示遗漏诊断。
- Windows 计划任务允许电池运行、补跑错过的任务并在登录时触发，保持当前用户和最低权限。升级须重新运行安装器注册任务。

### 金额与网页

- 金额按整数微货币单位正确四舍五入到两位小数，部分计价显示覆盖率，手机费用大号金额完整显示。
- 管理后台用最近成功上传时间显示设备同步告警。
- 服务端保持旧费用榜口径；新费用榜已经测试，等待补齐官方价格后启用。本版不统一本地与服务端价格目录，不重算历史价格，也不修复设备身份或子会话继承计数。

### 升级边界

- Mac 与 Windows 采用同一发布版本，采集器分别为 `0.2.2` 与 `0.2.0-windows.4`。
- 原位升级保留已有设备 ID、昵称、凭据和历史；恢复漏报可能提高榜单总量，不代表本版完成了全部多设备或价格修复。
- 仍为源码分发，无自动升级、DMG 或 Windows 安装包。升级步骤见 `docs/UPGRADE-beta.13.md`。

## 0.1.0-beta.12 - 2026-09-02

### macOS 后台采集体验优化

- 将采集 helper 与只读 sqlite3 查询调整为 utility 系统优先级，并把 App 冷启动后的首次自动采集延后约 105 秒；用户手动“立即刷新”仍会立即执行。
- Hermes 只查询统计窗口内的会话，避免大型历史数据库每次全表扫描；不改变 Token 口径、上传协议或历史账本。
- 新增本机采集性能日志，记录总耗时、峰值内存及逐来源耗时／文件数／字节数，不记录文件路径或内容；日志超过 2 MiB 后只保留最近 500 行。
- Windows 客户端、本轮默认开启的实验来源与 ZCode 开关语义均保持 beta.11 行为不变。

## 0.1.0-beta.11 - 2026-09-01

### 实验来源默认开启与 Windows 对等

- macOS 与 Windows 的实验 Agent 来源总开关改为默认开启，升级后对老用户也统一生效。用户可随时在 macOS“设置 → 统计与采集”或 Windows 本机页／`tokenfleet experimental disable` 关闭；新版本中的显式关闭会永久尊重。Windows 的 ZCode 继续默认采集且不受该开关控制。
- 升级后会自动只读扫描已披露的新增工具固定目录，并最多补计 180 天历史；个人总量和排行榜普遍上涨属于正常补计。Cursor 仍只读取用户主动导入的 Usage CSV，且不受自动实验来源 180 天上限影响；Copilot OTel 仍需用户自行开启 file exporter，采集结果可能显示为 Copilot CLI 或 Copilot Chat。
- 默认开启后的真实样本继续按 7 天巡检计划复核。发现口径错误会立即修复，并由相同 naturalKey 覆盖自愈；无法通过后续上报消除的旧桶会列出清单，走管理员通道清理。
- Windows 补齐 16 个自动扫描来源、实验来源残缺桶整桶扣留、异常日志失败隔离、本机页写操作令牌与请求级 Host／Origin 防护、排行榜缓存、独占端口绑定及隔离运行时升级任务重注册，并修复 Windows PowerShell 生成令牌和旧代码页 JSON 输出。PowerShell 动态路径和 3 个 Windows 专属用例以本次发布 CI 与首批真机反馈为最终证据。

## 0.1.0-beta.10 - 2026-09-01

### 发布身份与观测修正

- 修正源码安装器、默认构建和用户可见界面仍标记为 beta.8 的问题。窗口与截图标题改为直接读取构建产物中的 `TokenFleetReleaseVersion`，避免后续发布再多处手工改版本。
- 将 macOS 采集器版本升至 `0.2.1`。既有成员不用重新登记设备；下一次日汇总同步会自动更新服务端的采集器版本，便于区分新老样本。
- 新增发布身份门禁：Changelog 首版本、源码安装默认版本、默认构建版本、采集器版本、Git tag 和构建后 App `Info.plist` 必须一致；任一错位都直接使 CI 失败。

### 隐私与支持边界

- 精确披露社群同步元数据：不上传设备名称、序列号或硬件配置；除 Token 日聚合外，会发送随机设备 ID、平台、App／采集器版本、时区与统计完整性等最小元数据。仍不上传提示词、回复、代码、文件或项目路径。
- 本轮新增 Agent 属于 macOS 实验支持；Windows 当前继续采集 Codex、Claude Code 和可自动识别的 ZCode。Cursor 个人账号仍需用户主动导入 Dashboard Usage CSV，不是自动扫描。

## 0.1.0-beta.9 - 2026-09-01

### 升级前必须知道

- “实验 Agent 来源”仍是一个总开关。已经打开该开关的用户升级后不需要再次授权，TokenFleet 会自动把本轮新增来源纳入本地扫描。
- 自动扫描的新增固定位置包括：`~/.zcode/cli/db/db.sqlite`、`~/.hermes/state.db`、`~/.workbuddy/projects`、`~/Library/Application Support/WorkBuddyExtension`、`~/.codebuddy/projects`、`~/.codebuddy/sessions`、`~/.qoder/projects`、`~/.kimi-code/sessions`、`~/.local/share/opencode`、`~/.grok/sessions`、`~/.qwen/usage`、`~/.cline/data` 及受支持 IDE 的 Cline globalStorage、`~/.copilot/session-store.db`、`~/.copilot/otel`、`~/Library/Application Support/GitHub Copilot/otel`、`~/.gemini/antigravity*/brain`、`~/.factory/projects`、`${DSH_HOME:-~/.dsh}/sessions`、`~/.pi/agent/sessions`、`~/.openclaw`。Cursor 个人账号仍只读取用户主动导入的 Usage CSV，不会自动扫描浏览器下载目录。
- 已经打开实验总开关、且本机存在上述日志的用户，升级并刷新后会自动补计最多 180 天历史。个人总量和排行榜可能因此上涨；这是新增来源或修正口径带来的正常历史补计，不是统计失真。

### 采集与兼容性变化

- 新增或补齐 CodeBuddy、Qoder、Kimi Code、OpenCode、Grok Build、Qwen Code、Cursor、Cline、Copilot CLI／Chat、Antigravity、Droid、dsh、Pi 与 OpenClaw 的实验采集。
- ZCode 与 Hermes 放宽了旧版数据库结构要求。以前因 schema 不匹配而显示 0 的用户，可能在不改任何设置的情况下补计最多 180 天历史。
- WorkBuddy 恢复稳定模型标识优先级，新增请求去重，并修正 cache 口径；升级后最多 180 天内的总量、cache 比例或模型分布可能发生合理校正。
- dsh 在可解码时优先同名 `.jsonl.zstd`，并按 session／事件序号去重，避免明文与压缩副本双算；缺少 zstd 解码器且存在明文副本时继续使用明文，另有压缩-only 会话时明确显示部分缺失。
- Copilot 本地数据库只覆盖其实际会话时间窗内的 CLI OTel 记录；OTel 缺 conversation/session ID 时仅压制数据库已覆盖同一天的 CLI trace fallback，不再因为数据库存在就删除全部较早历史。
- Antigravity 的 Gemini thinking token 计入 completion 总量，同时保留为 reasoning 子集，确保本地总量与社群榜同步口径一致。
- Cursor 兼容带 BOM 的 CSV 和旧版纯日期字段；设置页缓存已导入条数，不再在每次界面重绘时同步解码整份归档。
- 所有来源的模型自然键都会移除控制字符，按 Unicode scalar 截断到 128、截断后再次去除首尾空白，并在聚合旧缓存时重新清洗，避免组合字符或旧脏模型名导致整份 TeamSync 报告被拒。

### 服务端与老版本

- TeamSync 的 `tool` 与 `model` 仍是自由字符串，本轮没有服务端 schema 或 migration；旧客户端可继续统计和同步原有来源。
- 想使用新增来源的用户需要升级 Mac 客户端；不使用新增来源的老用户无需强制升级。

## 0.1.0-beta.8 - 2026-08-26

### Desktop identity, accuracy, and recovery

- Replaced the inherited multi-ring fitness skin with one clean TokenFleet goal
  ring while keeping “100M a day”, uncapped goal percentages and lap context,
  familiar navigation, full tool/model detail, quota views, and all three
  share-card workflows.
- Added relative pace, current streak, contextual community rank, a discoverable
  community action, and nine accessible themes with stable tool identity colors.
- Replaced the unrelated external rank card with TokenFleet's device-authenticated
  community rank context; private profiles remain unranked and no schema migration
  is required.
- Fixed the single-screen entry to macOS's native, compact right-side menu-bar
  item so TokenFleet cannot cover Apple or third-party status items. Legacy
  notch/automatic placement values are normalized to the native menu bar; users
  with enough space may opt into the ring plus today's Token count.
- Added an AppKit reopen bridge so a running TokenFleet can always restore its
  single main window from Applications or Spotlight when macOS hides the native
  menu-bar ring on a crowded built-in display. Early reopen requests are held
  until app state binds, and a minimized main window is explicitly restored.
- Kept client-first upgrades compatible with beta.7's production public-board
  rows, which do not yet include beta.8's derived primary tool/model fields.
  The App still rejects partial or malformed beta.8 dimensions, shows the real
  public board without inventing missing fields, and neutrally reports personal
  rank as temporarily unavailable when that separate signed read fails.
- Added a versioned public API price catalog with model- and component-specific
  rates, source-cost priority, pricing coverage, and explicit unpriced handling.
  Ambiguous Anthropic cache-write TTLs no longer erase the known cost components.
- Kept WorkBuddy unsupported because its observed project logs colocate usage with
  conversation/tool content; beta.8 does not open those files. Kimi and DeepSeek
  remain explicitly experimental only when real CC Switch proxy rows exist.
- Added Windows ZCode 0.16.5 usage collection from the dedicated read-only
  `model_usage` SQLite table. Only completed request token metadata is aggregated;
  ZCode transcripts, Coding Plan credentials, and remaining quota are not read.
  Both clients now reject rows whose nonzero computed/provider total disagrees
  with the four upload components instead of guessing reasoning-token semantics.
- Consolidated case-only model-name variants in the public projection and model
  filters without rewriting the underlying immutable usage ledger.
- Reworked image export around explicit render, PNG/JPEG encoding, clipboard,
  and file-write failures, and replaced the inherited icon with a TokenFleet
  progress-ring icon.
- Added a safe existing-member device-code reissue path that keeps the member,
  invitation-batch count, and consumed-code audit rows unchanged, expires every
  older live unused code in the same member-locked transaction, and never stores
  the one-time plaintext code.
- Built the macOS App and helper as universal arm64 + x86_64 binaries and expanded
  CI with a native `macos-15-intel` lifecycle gate; Windows CI exercises install,
  same-origin upgrade, preview, status, DPAPI, scheduled-task, and uninstall paths.
  Windows uninstall is idempotent when the scheduled task is already absent and
  still removes it when present.
- The headless Intel runner validates native x86_64 logic, collectors, builds,
  and source lifecycle; because it exposes no Metal device, the same x86_64
  share-card render/copy/save path is executed under Rosetta on a GPU-capable
  Apple runner instead of being silently skipped.
- Documented strict feasibility and privacy boundaries for Kimi Code, DeepSeek,
  Cursor, and Gemini CLI; only observed CC Switch proxy rows are labeled as
  experimental support. Supported source logs are processed read-only on the
  device; prompt, response, and code fields are not included in statistics or
  uploaded, while local paths and request/session identifiers may be retained
  only as incremental and deduplication metadata. The privacy card counts only
  sources that actually contributed usage, not disabled, missing, or deliberately
  unsupported collectors.
- Added prerelease-channel rules and an explicit beta.7 migration plan. Existing
  source installs can manually upgrade from a reviewed, pinned commit while
  retaining the same per-Mac source-signing identity; this path does not require
  a paid Apple Developer account. A Developer ID signed/notarized package and
  pinned HTTPS automatic-update feed remain optional future distribution work.

## 0.1.0-beta.7 - 2026-08-11

### Community experience refinement

- Rebuilt the public leaderboard as a responsive warm-paper interface with
  direct period, accounting, tool, and model filters and clearer participant
  counts.
- Consolidated sharing into one accessible poster preview with global Top 10
  context, an extra selected-member summary when launched from a member profile,
  a scannable leaderboard QR code, and save/close actions.
- Added mouse-hover and keyboard-focus values to Web trend charts, and simplified
  the Mac client around Today, History, Community, and Settings with explicit
  daily-goal progress and 7/30/90-day/all-time history.
- Added a privacy-safe first-50 feedback checklist for measuring unsupported
  tools without collecting prompts, conversations, code, paths, or secrets.

## 0.1.0-beta.6 - 2026-08-11

### Invitation claim boundary hardening

- Rejected public nicknames whose NFKC/casefold identity exceeds the database
  limit during request validation, before participant or token writes.
- Gave invitation-batch claims a dedicated process-local limiter of 10 attempts
  per verified client IP per minute, independent of the 60/minute device
  enrollment bucket.
- Added direct-client, trusted-proxy, malformed-chain, UDS, SQLite, PostgreSQL,
  and production-configuration regressions for the two boundary fixes.

## 0.1.0-beta.5 - 2026-08-11

### Bounded self-service invitation batches

- Added administrator-created invitation batches capped at 50 people and 24
  hours, with hashed tokens, explicit close, and one uniform unavailable state.
- Added organization-scoped NFKC/casefold nickname uniqueness enforced by a
  database index, not a read-then-write check.
- Made batch claim one PostgreSQL row-locked transaction that creates the
  participant, a 60-minute personal enrollment token, and the capacity count.
- Added `/join/batch` with fragment-only token capture, immediate URL scrubbing,
  closure-only secrets, explicit public-profile consent, and no account system.
- Moved private public-source markers out of repository source and added
  fail-closed ZIP regression fixtures for traversal, encoding, size, and secret
  markers.
## 0.1.0-beta.4 - 2026-08-10

### 50-person invited beta

- Added application- and Nginx-level enrollment rate limits and a real
  PostgreSQL capacity regression for 50 independent participants.
- Prevented source reinstall and rollback from silently disabling community
  sync or changing the pinned community origin.
- Scrubbed unsupported path-shaped join codes, cleared private in-memory Web
  state at logout, and warned when a newly private price makes future public
  usage explicitly unpriced.
- Hardened Codex quota process lookup and added a fail-closed public source ZIP
  verifier for paths, UTF-8 filenames, size limits and sensitive markers.
- Replaced staged eligibility with a same-day 50-person operations checklist;
  each member and device still receives an independent one-time code.

## 0.1.0-beta.3 - 2026-08-10

### Documentation

- Disclosed the optional, default-off Claude quota integration that reads the
  Claude Code Keychain credential only to query Anthropic's usage endpoint.
- Documented the Codex quota child process and the read-only external Token
  Rank identity file separately from TokenFleet community synchronization.
- Marked every Windows installation entry point as an experimental source
  candidate pending real Windows 10/11 E2E validation.

## 0.1.0-beta.2 - 2026-08-10

- Fixed macOS CI portability by using the active Xcode SDK path directly.
- Made reduced-motion rendering deterministic across macOS and Linux Chromium.
- Kept the public source preflight strict without requiring the private maintainer release workflow.
- Ran the real macOS XCTest suite and all GitHub CI jobs successfully before tagging.

## 0.1.0-beta.1 - 2026-08-10

### 首个邀请测试版

- 提供 Apple Silicon、macOS 14+ 的 TokenFleet 原生菜单栏客户端；
- 本地统计 Codex、Claude Code，并保留 macOS 上的实验性 CC Switch 采集；
- 用固定 HTTPS 社群地址、每设备一次性码和本机钥匙串凭据完成安全登记；
- 支持多设备日桶同步、公开社群榜、个人公开页和本地生成的排行榜分享图；
- 提供公开源码安装、升级、回滚、卸载和失败关闭验证脚本；
- 提供 TokenFleet 服务端、Web 管理后台、匿名公榜和阿里云单机部署模板。

### 已知限制

- 当前 Mac 版本从源码在每台设备本地构建和签名，没有 Developer ID 或 Apple 公证；
- 当前没有静默自动更新，升级需切换到维护者公布的完整 commit SHA 后重新运行安装脚本；
- Windows 客户端仍属于实验性源码，未完成真实 Windows 10/11 设备验收，本轮不对外承诺；
- 公开估算费用依赖管理员配置并公开标准价格，未定价用量会明确显示为未定价；
- 部分现代 macOS 环境不允许创建隔离的 legacy file Keychain，自动门禁会明确跳过该项，
  首批真实 Mac 仍需逐台验证首次登记、升级后读取和清除凭据。
