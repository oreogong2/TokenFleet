# TokenFleet beta.18 升级说明

Mac 和 Windows 用户都可以在原电脑上升级。保留现有账号、设备连接和原始日志，无需重新领码。源码版需要手动升级。

## 升级后会看到什么

- 新装 Mac 和 Windows 默认统计今天在内的最近 365 天。已有 Mac 沿用原设置，原先保存的 180 天不会被自动改写。能补回多少取决于本机还保留了哪些记录。换机后的上传起始日期不变。
- T3 Code、Paseo 和 Orca 调用 Codex 或 Claude Code 时，用量归入实际运行的工具，共享记录只计一次。独立目录需开启实验来源。Claude 桌面版只统计可读取的本地用量记录，普通聊天和远程运行的任务可能没有这类记录。详见[支持范围](AGENT_SUPPORT.md)。
- Mac 减少启动和历史页的重复计算。Windows 增加本机近一年总量和活跃天数，社群名次单独加载。社群汇总关联设备的用量，本机页只统计当前设备。
- 补计和去重都可能改变已同步的总量和排名。首次刷新可能较慢。未定价用量仍计入 Token，估价供参考，实际费用以服务商账单为准。
- 模型名是本机文件路径时，用量只在本机统计，避免上传路径或重复计数。像 `vendor/model` 这样的模型名仍可正常同步。
- 管理员需单独升级服务端和网页才能提供近 365 天榜单、工具和模型筛选、公开单价与扩展价格目录。Gemini 等模型的估价取决于社群已配置的有效价格。

## Mac 原位升级

先退出 TokenFleet，保留原源码目录、昵称、状态、凭据与日志。进入原源码目录，用正式 Release 公布的完整 commit SHA 替换下面占位符，逐步执行并核对结果。

```bash
git fetch --no-tags origin refs/tags/v0.1.0-beta.18
git rev-parse "FETCH_HEAD^{commit}"
# 核对与正式 Release 的完整 SHA 相同
git checkout --detach <reviewed-commit-sha>
test "$(git rev-parse HEAD)" = "<reviewed-commit-sha>"
bash script/install_from_source.sh --enable-community-sync --community-server <原社群HTTPS地址>
```

纯本地用户沿用本地安装方式。无交互终端可加 `--yes`，系统钥匙串弹窗仍由本人授权，沿用原机器签名身份。不要卸载、清数据、复制其他机器的 App 或连接文件，也不要创建新昵称。

## Windows 原位升级

在原源码目录获取并核对上述 tag 与 Release 的完整 commit SHA，再检出该提交。按原安装方式重跑源码安装器，社群地址沿用原值。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\clients\windows\install.ps1 -CommunityServer <原社群HTTPS地址>
```

安装器保留原设备连接。首次刷新完成后，检查版本、统计范围和上次同步时间。已有同步任务会继续使用原连接。Windows 可用 `tokenfleet status` 查看连接状态。

如果用量有差异，请保留原日志，仅反馈版本、来源名称、日期范围与脱敏计数。不要发送设备码、凭据或对话内容。需要退回旧版时，请先联系管理员核对同步范围，避免旧汇总覆盖已更正的数据。
