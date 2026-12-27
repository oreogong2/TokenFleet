# TokenFleet beta.20 升级与恢复

这是 GitHub 自愿试用版。已装好的版本可以继续使用。官网安装页、原指南和应用内检查更新仍沿用原版本。正在使用 beta.20 时，请勿运行旧安装命令。

如果 Windows 电脑已停用同步，且必须保持零上传，请先留在原版。Windows 个人电脑重启后的自动同步和暂停状态仍待实测。

## 在原电脑上试用

1. 先记下原版本、设备、历史用量、最近成功同步时间和自动同步开关。退出客户端，保留原来的程序、源码目录和连接。不要卸载、清数据、换昵称或重新领码。
2. 前往 [beta.20 发布页](https://github.com/oreogong2/TokenFleet/releases/tag/v0.1.0-beta.20)，下载 `TokenFleet-v0.1.0-beta.20-clients.zip`。在下载目录运行对应命令，核对结果与发布页列出的 SHA-256 一致。不同就停止。
3. 解压到新目录，在包含 `script` 和 `clients` 的目录打开终端。按原系统与安装模式选择下面的一种方式。安装中断时请先核对现有版本，勿连续重复运行。
4. 打开后确认显示 beta.20，查看原昵称、设备数量、历史日期和同步选择。原来启用自动同步的设备可等下一次自动同步后检查回执。暂停的设备不要点「立即同步」，该操作会主动上传一次。发现异常请暂停试用并联系维护者。

### Mac

需要 macOS 14 或更高版本和 Xcode 命令行工具。校验下载文件时运行

```bash
shasum -a 256 TokenFleet-v0.1.0-beta.20-clients.zip
```

已连接官方社群的 Mac 在解压目录执行

```bash
bash script/install_from_source.sh --enable-community-sync --community-server https://token.ipwriter.com
```

纯本地用户只执行以下命令

```bash
bash script/install_from_source.sh --local-only
```

### Windows 10/11

使用普通用户和 Python 3.10 或更高版本。在 PowerShell 校验下载文件

```powershell
Get-FileHash -Algorithm SHA256 .\TokenFleet-v0.1.0-beta.20-clients.zip
```

已连接官方社群的 Windows 用户在解压目录执行

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\clients\windows\install.ps1 -CommunityServer https://token.ipwriter.com
```

如果系统策略不允许执行，保留原版，勿为试用降低安全设置。自建社群请核对原始 HTTPS 地址，勿改用其他社群地址。

## 旧命令误运行与中断

- **Mac**　新版同时读旧签名记录和带版本号的新记录。成功升级后，旧脚本可能报 `recorded signing identity fingerprint is malformed`。这条旧脚本报错可能是因为它读不懂新记录。先核实已安装版本，不要删除签名记录、钥匙串项目或备份。当前版仍能打开就先继续使用。如果也打不开，退出程序后用相同模式和原社群地址重新运行已核准的新版安装器。仍失败时保留现场，联系维护者。需要恢复程序时只能用新版的 `script/rollback_source_install.sh` 恢复已核验且兼容的备份，勿退回不支持现有设备绑定的版本。
- **Windows**　升级沿用已有任务或登录启动项，不为已有连接新建自动任务。保持原来已关闭或删除的设置。原来已启用且能核对身份和命令的早期任务沿用旧计划，只更新 Python 启动路径。早期任务若已停用，日后主动开启前请先核对 Python 路径。已暂停显示 `paused`，无自动启动项显示 `manual`，无法确认显示 `unknown`。主动执行 `tokenfleet sync` 只同步一次。安装失败后先检查原程序和启动项，登录启动方式的后台程序可能要等下一次登录。保留原安装目录和数据，勿用旧安装器重装。
- **无法确认身份或用量**　停在原设备上，记录系统、版本和脱敏错误。不发送设备码、密钥、完整路径或聊天日志。
