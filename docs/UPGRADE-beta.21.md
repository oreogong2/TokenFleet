# TokenFleet beta.21 · Codex 历史用量修复与升级

如果用过 Codex，建议在使用过它的每台电脑上原位升级。旧版仍可使用，原来的官网和应用内更新入口可能还显示旧版本。请从 [GitHub 发布页](https://github.com/oreogong2/TokenFleet/releases/tag/v0.1.0-beta.21) 下载本版客户端源码包并核对 SHA-256，或按下方步骤只取本版标签。

## 历史用量怎么补

- 升级完成后打开新版。Mac 启动约两分钟后会检查旧缓存。Windows 会在下次本地统计或原自动同步任务运行时重算。日志多时首次统计需要几分钟，请让程序运行。
- 原已开启同步的设备会自动提交可核实的日汇总，遇到断网或系统授权提示，联网并完成系统授权后再检查上次同步时间。Mac 在重算后会重新确认可上传的 Codex 汇总，服务器按同一设备和日期更新原记录。重复刷新不会把同一笔用量相加。
- 仅本地使用的设备不上传。暂停的设备保留原选择。不要为了补账清数据、重新登记或复制另一台机器的日志。多台电脑需分别升级，未升级设备不自动获得修复。
- 只覆盖还保留在本机、处于原统计窗口且可核实的日志，Mac 沿用已选天数，Windows 默认最近 365 天。换机前禁止补传的日期仍不上传。遇到损坏、来源冲突或缺少前序日志时，部分或全部 Codex 用量可能暂时无法同步。修复也会执行原有去重，合计可能增加、减少或不变。


## 升级前

- 已安装 beta.20 或暂停过 Windows 自动同步的用户，**请勿重跑 beta.19 安装命令**。旧安装器可能覆盖 beta.20 并重新请求启用上传。新记录只在本版成功安装后生效，不会远程改变已装的旧程序。
- 保留原账号、设备连接、备份和源码目录，不卸载、不清空数据、不重新领码。安装前核对版本、最近同步时间、历史天数、启动设置和实验来源。
- 从 beta.10 或更早版本直接升级，旧设置里可能没有记录是否主动关闭实验来源。新默认值可能扩大本机统计范围；已开启同步的设备可能补传新增来源的历史日汇总。先看[隐私说明](PRIVACY.md)。暂停自动同步时，已连接的设备仍可能查询名次或版本；查询名次可能带设备身份，但不会在这次查询中上传用量。
- 必须保持零上传的用户先不要试用。请勿用「立即同步」来检查暂停是否生效，它会主动上传一次。

## Windows

使用原 Windows 账户和原设备。先打开「任务计划程序」和「设置 → 应用 → 启动」，记下自动任务或登录启动项的选择。原来禁用的项目应保持禁用，已删除的启动项不能因升级而重建。

推荐从官方仓库单独取经核准的标签。下面的 PowerShell 命令会在当前目录创建新文件夹，校验标签、完整提交号、工作区与源版本。需要 Git 及 Python 3.10 以上版本。请勿粘贴个人设备码。

```powershell
& {
    $tag = 'v0.1.0-beta.21'
    $sha = Read-Host 'Paste the full commit from the approved release'
    if ($sha -cnotmatch '^[0-9a-f]{40}$') { throw 'Invalid release commit' }
    $folder = 'TokenFleet-0.1.0-beta.21'
    git clone --no-checkout --single-branch --no-tags --branch $tag https://github.com/oreogong2/TokenFleet.git $folder
    if ($LASTEXITCODE -ne 0) { throw 'Clone failed' }
    $actual = git -C $folder rev-parse --verify "refs/tags/$tag^{commit}"
    if ($LASTEXITCODE -ne 0 -or $actual -cne $sha) { throw 'Tag mismatch' }
    git -C $folder checkout --detach $sha
    if ($LASTEXITCODE -ne 0) { throw 'Checkout failed' }
    $head = git -C $folder rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $sha) { throw 'Commit mismatch' }
    $dirty = git -C $folder status --porcelain
    if ($LASTEXITCODE -ne 0 -or $dirty) { throw 'Unverified source' }
    $info = Get-Content -Raw -Encoding ASCII -ErrorAction Stop ".\$folder\config\release_identity.json" | ConvertFrom-Json -ErrorAction Stop
    if ("v$($info.release_version)" -cne $tag) { throw 'Unexpected version' }
    Write-Output 'Verified. Open the new directory before installing.'
}
```

仅在已经确认上述版本已发布、校验成功后，进入新目录。官方社群使用以下命令，自建社群沿用原来的 HTTPS 地址。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\clients\windows\install.ps1 -CommunityServer https://token.ipwriter.com
```

若浏览器下载的 ZIP 解压后被系统阻止，保留原版。不要降低安全策略或关闭系统防护。可请技术人员协助核对官方仓库和提交号，仍有阻拦时停止。已连接的电脑不运行 `tokenfleet connect`。旧安装器遇到新版安装记录时可能显示配置不兼容，请保留该记录与原连接。

## Mac

在核准的新版源码目录中按原有模式安装。纯本地电脑只用 `bash script/install_from_source.sh --local-only`。原来已连接官方社群的电脑使用 `bash script/install_from_source.sh --enable-community-sync --community-server https://token.ipwriter.com`。不要借用另一台机器的签名或配置。

回退到旧版本会重新暴露压缩漏计问题，旧版同步可能把补过的数字改小。回退前先暂停自动同步并确认生效。

如需恢复，先退出程序，使用新版脚本执行 `bash script/rollback_source_install.sh --list` 查看候选备份。列表只显示版本和模式，恢复时还会检查签名与地址。默认恢复最近保存且比当前版本更早的备份，跳过同版本重装产生的备份。当前程序缺失时优先恢复最近可用备份。

确认版本和模式兼容后，才使用 `bash script/rollback_source_install.sh --version 0.1.0-beta.19` 指定版本。前提是列表里有这份备份。已有社群记录时不允许回退至 beta.14 或更早版本。找不到合适的备份时保留原程序、签名和数据，联系维护者。不要反复重装或运行旧回退脚本。

## 核对结果

重启后，核对原昵称、设备数、历史日期及同步开关。由测试人员对照服务端记录，验证暂停设备没有上传、开启设备自然触发并收到回执。遇到异常停止试用，不发送凭据、原始日志或用户明细。
