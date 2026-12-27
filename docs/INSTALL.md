# TokenFleet 社群成员安装与多设备登记

状态：当前源码版本为 beta.20（tag `v0.1.0-beta.20`），源码安装固定检出本次 GitHub Release 标注的完整 commit SHA。源码版只在本人确认后升级；服务端与网页独立部署，客户端升级要求以发布说明为准。现阶段不提供 Developer ID、公证 DMG 或 App Store 版本；上游 TokenStep 的安装包不是 TokenFleet。

本版仅在 [GitHub beta.20 发布页](https://github.com/oreogong2/TokenFleet/releases/tag/v0.1.0-beta.20)提供自愿试用。试用时核对该页的完整提交号或客户端源码包校验值，按[原机升级与恢复](UPGRADE-beta.20.md)操作。官网和应用内检查更新仍保留原版本。现有用户不必升级，不卸载、不清数据、不重新领码。

> **beta.12 macOS 优化：** 已降低采集 helper 与 sqlite3 查询的系统优先级，并把冷启动后的首次自动采集延后约 105 秒；用户手动“立即刷新”仍会立即执行。老用户在原设备原位升级即可，不要卸载、清数据或重新领取设备码。

> **当前源码的统计范围**　macOS 新安装及 Windows 默认统计最近 365 天，含当天。macOS 已保存的天数、手动关闭的来源和换机后的上传日期限制均保留。首次刷新可能补计较早的用量，并通过已开启的同步更新排名。

> **beta.11 升级提醒：** macOS 与 Windows 的实验 Agent 来源将在升级后默认开启（包括老用户），自动只读扫描新增工具的固定目录，当前版本默认统计最近 365 天；macOS 沿用用户原有统计窗口。个人总量和排行榜普遍上涨属于正常补计。用户可随时在 macOS“设置 → 统计与采集”或 Windows 本机页／`tokenfleet experimental disable` 关闭，beta.11 及后续版本中的显式关闭会永久尊重。Windows 的 ZCode 继续默认采集且不受开关控制；Cursor 仍需主动导入 Usage CSV，Copilot OTel 仍需自行开启 exporter，结果可能显示为 Copilot CLI 或 Copilot Chat。

> beta.19 支持复制安装命令、版本检查和确认后升级，新增 DeepSeek 峰时日小计和 Windows 登录启动回退。请阅读[兼容顺序及隐私说明](UPGRADE-beta.19.md)。

## 1. 三套身份不要混在一起

- TokenFleet 的社群身份是“管理员授权的批次 + 唯一昵称参赛者 + 一次性设备码”，不是会员账号，也不是 Codex/Claude 账号。
- 每位成员建议使用自己独立的 Codex、Claude 账号；不建议多人共用一个 AI 供应商账号，否则费用归属和权限撤销都会变得不清楚。TokenFleet 不上传这些供应商账号身份。
- 同一参赛者可以登记多台 Mac 或 Windows 设备。每台设备使用各自的设备码登记，后台按设备分别保存，再对该参赛者求和；v1 不做跨设备去重。
- 其他第三方排行榜或社区服务是独立链路。成员必须使用自己的个人接入，不能共用，也不要把第三方 URL、访问令牌或 secret 填进 TokenFleet 团队连接。

## 2. 安装前向管理员拿三项公开信息（macOS 与 Windows 通用）

管理员通过可信的私聊渠道提供：

1. 官方源码仓库地址；
2. 已复核的版本标签和对应完整 commit SHA（实际安装以 SHA 为准）；
3. 固定社群 HTTPS 地址。官方社群为 `https://token.ipwriter.com`（本文档中的安装命令已直接使用）；它仅作为客户端安装参数，不是网页入口，请勿在浏览器打开裸域名。成员网页只使用 `https://token.ipwriter.com/install`、`https://token.ipwriter.com/rank` 或管理员发来的完整批次邀请链接。自建服务器的社群使用管理员提供的地址。

这些都不是设备邀请码或 device secret。一次性邀请码不要写进命令行、截图或群聊。

## 3. macOS：固定 commit 源码安装

要求 macOS 14+、Apple Silicon 或 Intel Mac，以及 Xcode Command Line Tools。不要使用 `curl | sh`，也不要从聊天附件运行散装脚本。

```bash
git clone --single-branch --no-tags --branch '<reviewed-tag>' --no-checkout '<official-repo-url>' TokenFleet && \
cd TokenFleet && \
git checkout --detach 'refs/tags/<reviewed-tag>^{commit}' && \
test "$(git rev-parse HEAD)" = "<reviewed-commit-sha>" && \
./script/install_from_source.sh \
  --enable-community-sync \
  --community-server https://token.ipwriter.com
```

只获取已核准标签的完整历史。先把示例中的标签、仓库地址和完整提交号换成正式发布信息。每次使用新目录，任一步失败即停止。

脚本只接受公开的固定社群 origin，不接受或打印一次性码。它会：

- 在本机编译 TokenFleet；
- 为这台 Mac 创建或复用独立的本机自签 code-signing identity；
- 将私钥以不可导出形式保存在登录钥匙串，且只授权系统 `codesign` 使用；
- 只把这台 Mac 生成的精确证书加入当前用户的 `codeSign` 信任；不会加入系统级
  信任，也不会信任 TLS、邮件、安装包或软件更新；
- 不声明 iCloud/共享钥匙串 entitlement；
- 校验 Bundle ID、固定 origin、签名证书、designated requirement 和凭据后端；
- 原子安装到 `~/Applications/TokenFleet.app`，升级时保留上一版用于回滚。

安装过程中你会看到的系统弹窗：macOS 会弹出「codesign 想要访问你的钥匙串中的密钥」。这是系统在为上面那把本机签名钥匙做授权——钥匙只存在你自己的登录钥匙串里、不可导出、不会上传；输入的是你这台 Mac 的登录密码，密码只交给 macOS 系统本身，TokenFleet 无法读取。建议点「始终允许」，之后升级不再弹窗。

让 AI 助手代跑安装时注意：脚本在创建签名钥匙前有一个终端确认（`Create it now? [y/N]`），在没有交互终端的环境里会被当作取消而退出（报 `cancelled before changing the login Keychain`）；这种场景请给脚本加 `--yes` 参数跳过该终端确认。上面的系统 codesign 弹窗不受 `--yes` 影响，仍需要你本人在弹窗里操作。

源码自签版本没有 Apple 公证信誉，只适合成员从管理员指定并复核的完整 commit SHA 在自己机器上构建。每台 Mac 必须独立安装，不能复制另一台机器的 App 或签名 identity。

纯本地统计（不启用社群同步）：

```bash
./script/install_from_source.sh
```

常规安装请重新打开原指南。试用本版请按 [beta.20 说明](UPGRADE-beta.20.md)操作，勿混用旧命令。需要回退程序时，先阅读[恢复说明](UPGRADE-beta.20.md)，确认备份兼容后单独运行新版 `./script/rollback_source_install.sh`。只有明确要卸载才单独运行 `./script/uninstall_source_install.sh`。

卸载脚本把 App 移入废纸篓，默认保留本地统计、回滚包、社群凭据和本机签名 identity，避免误删。身份丢失或更换时必须重新登记设备。

## 4. macOS：批次自助登记与一次性设备码

1. 管理员创建单批最多 50 人、最长 90 天且可随时关闭的批次链接（默认 24 小时，90 天需显式选择）；同一社群可创建多个批次，再通过可信社群渠道发给受邀成员；
2. 成员打开链接，页面立即擦除批次令牌；成员填写唯一公开昵称并勾选公开范围；
3. 服务端原子创建参赛者和个人设备码。页面不显示原码，只在成员主动点击时写入剪贴板；
4. 成员打开 TokenFleet → 设置 → 社群同步，粘贴个人设备码；
5. App 已固定唯一社群服务器，只需点“确认并开始同步”；确认后立即上传当前仍可验证的历史日聚合，并持续后台同步；
6. 个人设备码默认 60 分钟有效、使用一次即失效；客户端后续保存独立设备凭据；
7. 第二台 Mac 或 Windows：在已连接的 beta.15 或更新客户端申请“添加另一台设备”单次码，15 分钟内用新设备连接，归入原昵称。重新生成会使本人此前生成的未用码失效；管理员签发码保留。不要再次走批次创建昵称，也不要复制连接目录、设备凭据或 AI 日志。

同一机器原位升级保留设备身份。检测到换机后，新机器清除本机旧连接并要求重新连接；从旧设备获取加设备码，旧设备不可用时联系管理员。旧数据尚未绑定机器时，以第一次合法升级认证绑定为准，既有混合历史不会自动拆分。两台机器复制相同 AI 日志仍可能重复计数，请只统计各机器自己的记录。

## 5. Windows 10/11：源码安装与登记

beta.20 已通过 Windows 云端普通用户、凭据存储、计划任务、安装、升级与卸载检查。个人 Windows 10/11 电脑重启后的自动同步与暂停时零上传仍待验证。要求保持零上传的用户请暂缓试用。

Windows 首版需要 Python 3.10 或更高版本。下载或克隆经过复核的 TokenFleet 发布版本，进入仓库根目录后运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\clients\windows\install.ps1 `
  -CommunityServer https://token.ipwriter.com
```

命令中的 `https://token.ipwriter.com` 是官方社群地址，仅作为客户端安装参数，不是网页入口，请勿在浏览器打开裸域名；成员浏览器只使用 `/install`、`/rank` 或完整批次邀请链接。自建服务器的社群替换为管理员提供的地址，不要自行猜测。

已有连接的设备跳过此步。只有首次接入时，才需要在新终端输入以下命令并使用该设备的单次设备码。

```powershell
tokenfleet connect
```

社群 HTTPS origin 在安装时固定，后续升级必须传入相同值；`connect` 不接受 `--server`。设备码通过隐藏输入读取，不提供会进入命令历史或进程列表的 `--code` 参数。连接成功后，当前用户 DPAPI 保护 device secret，新连接默认使用计划任务或登录启动。已有设备升级时保留原选择，手动同步一次不会重新开启自动同步。可运行以下命令。

```powershell
tokenfleet preview
tokenfleet status
tokenfleet sync
tokenfleet open-rank
```

Windows 参赛端采集 Codex 与 Claude Code 本地 JSONL；若存在 ZCode 独立用量库，还会只读 `model_usage` 完成行，不读取转录或 Coding Plan 额度。beta.11 默认开启 16 个已披露的自动实验来源，可在本机页或 CLI 一键关闭；CC Switch 仍不采集，也没有与 macOS 原生 App 等同的桌面界面。完整说明与卸载方式见 `clients/windows/README.md`。

## 6. 与 TokenStep 短期共存

TokenFleet 使用独立的：

- `~/Applications/TokenFleet.app`；
- 可执行文件 `TokenFleet` 和 Helper `TokenFleetHelper`；
- Bundle ID、LaunchAgent、通知名和单实例锁；
- `~/Library/Application Support/TokenFleet`；
- 源码版不启用更新 API；未来若另行发布 Developer ID 公证包，只能使用维护者控制的独立更新 API。

它不会读取或写入 `~/Library/Application Support/TokenStep`，也不会退出、覆盖或自动更新 TokenStep。因此灰度期两者可以同时运行；代价是两套菜单栏和重复的本地只读采集，会多占少量资源。

灰度期间保留原 TokenStep 只是为了对照旧个人本地看板；其他第三方服务仍由各自独立的客户端负责，不能因为卸载 TokenStep 而停掉。TokenFleet 负责社群账本与榜单，各服务凭据不要互相复制。

## 7. 何时卸载 TokenStep，以及如何回滚

满足以下条件后再卸载原 TokenStep：

- TokenFleet 源码安装、稳定本机签名、升级回滚和社群登记均已在本机通过；
- 成员仍需使用的第三方服务保持独立运行，并已实测当天状态正常；
- 多设备明细与费用连续试运行通过；
- 管理员明确结束灰度。

卸载时先在 TokenStep 自己的设置里关闭开机启动并退出，再把 `TokenStep.app` 移到废纸篓。灰度期不要删除它的 App Support 数据；这样回滚只需把原 App 放回 Applications 并重新启动，历史仍在。TokenFleet 的安装和卸载文档不提供删除 TokenStep 数据的命令，避免误删。

TokenFleet 自己的数据位于：

```text
~/Library/Application Support/TokenFleet
```

需要卸载 TokenFleet 时，先在设置中关闭开机启动、退出 App，再把 `TokenFleet.app` 移到废纸篓。团队端历史是否删除由管理员按留存策略处理，本机卸载不会代替服务端删除。
