[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$CommunityServer,
    [switch]$ValidateOnly,
    [switch]$NoPathUpdate,
    [switch]$FromUpgradeHelper,
    [switch]$NoOpen
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Resolve-TokenFleetPython {
    $candidates = @()
    if (Get-Command "py.exe" -ErrorAction SilentlyContinue) {
        $candidates += ,@("py.exe", "-3")
    }
    if (Get-Command "python.exe" -ErrorAction SilentlyContinue) {
        $candidates += ,@("python.exe")
    }
    foreach ($candidate in $candidates) {
        $command = $candidate[0]
        $prefix = @($candidate | Select-Object -Skip 1)
        try {
            $output = & $command @prefix -c "import pathlib,sys; assert sys.version_info >= (3,10); print(pathlib.Path(sys.executable).resolve())" 2>$null
            if ($LASTEXITCODE -eq 0 -and $output) {
                return [System.IO.Path]::GetFullPath(($output | Select-Object -Last 1).Trim())
            }
        }
        catch {
            continue
        }
    }
    throw "TokenFleet requires Python 3.10 or newer. Install it first with: winget install Python.Python.3.12"
}

if ($env:OS -ne "Windows_NT") {
    throw "This installer only supports Windows 10/11."
}
if (-not $env:LOCALAPPDATA) {
    throw "LOCALAPPDATA is unavailable."
}

$sourceRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$required = @(
    (Join-Path $sourceRoot "tokenfleet_cli.py"),
    (Join-Path $sourceRoot "tokenfleet"),
    (Join-Path $sourceRoot "uninstall.ps1"),
    (Join-Path $sourceRoot "requirements.txt"),
    (Join-Path $sourceRoot "web")
)
foreach ($item in $required) {
    if (-not (Test-Path -LiteralPath $item)) {
        throw "Incomplete TokenFleet Windows source package."
    }
}

$python = Resolve-TokenFleetPython

$installRoot = Join-Path $env:LOCALAPPDATA "TokenFleet"
$configPath = Join-Path $installRoot "app\community.json"
$digestPath = Join-Path $installRoot "app\community.sha256"
$credentialPath = Join-Path $installRoot "data\credential.dpapi"
$preflight = @'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from tokenfleet.installation import validate_install_request
validate_install_request(
    sys.argv[2],
    config_path=Path(sys.argv[3]),
    digest_path=Path(sys.argv[4]),
    credential_path=Path(sys.argv[5]),
)
'@
& $python -B -c $preflight $sourceRoot $CommunityServer $configPath $digestPath $credentialPath 2>$null
if ($LASTEXITCODE -ne 0) {
    throw "Check the current installation guide. The server, installed version or pinned configuration could not be verified."
}
if ($ValidateOnly) {
    Write-Output "TokenFleet Windows installer validation passed."
    exit 0
}

$expectedParent = [System.IO.Path]::GetFullPath($env:LOCALAPPDATA).TrimEnd('\')
$resolvedRoot = [System.IO.Path]::GetFullPath($installRoot).TrimEnd('\')
if ((Split-Path -Parent $resolvedRoot) -ne $expectedParent -or (Split-Path -Leaf $resolvedRoot) -ne "TokenFleet") {
    throw "Refusing an unexpected installation target."
}

$appRoot = Join-Path $installRoot "app"
$binRoot = Join-Path $installRoot "bin"
$dataRoot = Join-Path $installRoot "data"
$runtimeRoot = Join-Path $installRoot "runtime"
$runtimePython = Join-Path $runtimeRoot "Scripts\python.exe"
$dashboardPidPath = Join-Path $dataRoot "local-dashboard.pid"
$actionTokenPath = Join-Path $dataRoot "local-dashboard.token"
New-Item -ItemType Directory -Force -Path $dataRoot | Out-Null
$operationLease = $null
$installLease = $null
try {
    if (-not $FromUpgradeHelper) {
        $operationLease = [IO.File]::Open((Join-Path $dataRoot "operation.lock"), 'OpenOrCreate', 'ReadWrite', 'None')
    }
    $installLease = [IO.File]::Open((Join-Path $dataRoot "installer.lock"), 'OpenOrCreate', 'ReadWrite', 'None')
    # Upgrades keep the existing task, Run value and Startup Apps choice.
    # Recheck under the installer lease before staging or stopping anything.
    & $python -B -c $preflight $sourceRoot $CommunityServer $configPath $digestPath $credentialPath 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Installation changed during validation." }
$workerPython = Join-Path $installRoot "runtime\Scripts\pythonw.exe"
$workerScript = Join-Path $installRoot "app\tokenfleet_cli.py"
$stagingRoot = Join-Path $installRoot (".install-staging-" + [guid]::NewGuid().ToString("N"))
$stagedApp = Join-Path $stagingRoot "app"
$oldApp = Join-Path $installRoot "app.previous"

New-Item -ItemType Directory -Force -Path $stagedApp | Out-Null
New-Item -ItemType Directory -Force -Path $binRoot | Out-Null
New-Item -ItemType Directory -Force -Path $dataRoot | Out-Null
if (-not (Test-Path -LiteralPath $runtimePython)) {
    & $python -m venv $runtimeRoot
    if ($LASTEXITCODE -ne 0) {
        throw "TokenFleet isolated Python runtime could not be created."
    }
}
& $runtimePython -m pip install --disable-pip-version-check --only-binary=:all: --requirement (Join-Path $sourceRoot "requirements.txt")
if ($LASTEXITCODE -ne 0) {
    throw "TokenFleet Python dependencies could not be installed."
}
Copy-Item -LiteralPath (Join-Path $sourceRoot "tokenfleet") -Destination $stagedApp -Recurse -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "tokenfleet_cli.py") -Destination $stagedApp -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "uninstall.ps1") -Destination $stagedApp -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "README.md") -Destination $stagedApp -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "requirements.txt") -Destination $stagedApp -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "web") -Destination $stagedApp -Recurse -Force

$writeConfig = @'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from tokenfleet.installation import install_config_artifacts
config, digest = install_config_artifacts(sys.argv[2])
Path(sys.argv[3]).write_bytes(config)
Path(sys.argv[4]).write_bytes(digest)
'@
& $python -B -c $writeConfig $sourceRoot $CommunityServer (Join-Path $stagedApp "community.json") (Join-Path $stagedApp "community.sha256")
if ($LASTEXITCODE -ne 0) {
    throw "TokenFleet community configuration could not be staged."
}

if (-not (Test-Path -LiteralPath $actionTokenPath)) {
    $writeActionToken = @'
import secrets
import sys
from pathlib import Path
Path(sys.argv[1]).write_bytes(secrets.token_urlsafe(32).encode() + bytes((10,)))
'@
    & $runtimePython -B -c $writeActionToken $actionTokenPath
    if ($LASTEXITCODE -ne 0) {
        throw "TokenFleet local action token could not be created."
    }
}
$tokenAcl = [System.Security.AccessControl.FileSecurity]::new()
$currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
# The current user created the token. Changing its owner again during an
# in-place upgrade can require privileges a standard user does not hold.
# Only replace the access rules; check the resulting DACL before publishing.
$originalOwner = (Get-Acl -LiteralPath $actionTokenPath).GetOwner([System.Security.Principal.SecurityIdentifier]).Value
if ($originalOwner -notin @($currentUserSid.Value, "S-1-5-18", "S-1-5-32-544")) {
    throw "Unexpected local action token owner."
}
$tokenAcl.SetAccessRuleProtection($true, $false)
foreach ($sidValue in @($currentUserSid.Value, "S-1-5-18", "S-1-5-32-544")) {
    $sid = [System.Security.Principal.SecurityIdentifier]::new($sidValue)
    $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $sid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    [void]$tokenAcl.AddAccessRule($rule)
}
if ($PSVersionTable.PSEdition -eq "Desktop") {
    [IO.File]::SetAccessControl($actionTokenPath, $tokenAcl)
}
else {
    [IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($actionTokenPath), $tokenAcl)
}
$applied = Get-Acl -LiteralPath $actionTokenPath
$expectedSids = @($currentUserSid.Value, "S-1-5-18", "S-1-5-32-544")
$grants = @($applied.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
if (-not $applied.AreAccessRulesProtected -or $grants.Count -ne 3 -or
    $applied.GetOwner([System.Security.Principal.SecurityIdentifier]).Value -ne $originalOwner) {
    throw "Local action token permissions could not be verified."
}
foreach ($expectedSid in $expectedSids) {
    $matchesForSid = @($grants | Where-Object {
        $_.IdentityReference.Value -eq $expectedSid -and
        $_.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow -and
        $_.FileSystemRights -eq [System.Security.AccessControl.FileSystemRights]::FullControl
    })
    if ($matchesForSid.Count -ne 1) { throw "Local action token access rules are incorrect." }
}

& $runtimePython -m compileall -q $stagedApp
if ($LASTEXITCODE -ne 0) {
    throw "TokenFleet source validation failed."
}

# Keep the existing dashboard and login worker running until staging succeeds.
& $runtimePython -B (Join-Path $stagedApp "tokenfleet_cli.py") --version
if ($LASTEXITCODE -ne 0) { throw "Staged application self-check failed." }
$workerWasRunning = $false
$dashboardWasRunning = $false
$published = $false
$movedOriginal = $false
try {
if (Test-Path -LiteralPath $workerPython) {
    Get-CimInstance Win32_Process -Filter "Name='pythonw.exe'" | Where-Object {
        $_.ExecutablePath -ieq $workerPython -and
        $_.CommandLine -match ('(?i)(?:^|\s)"?' + [regex]::Escape($workerScript) + '"?\s+_worker(?:\s|$)')
    } | ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop
        $workerWasRunning = $true
    }
}
if (Test-Path -LiteralPath $dashboardPidPath) {
    $dashboardPidText = [System.IO.File]::ReadAllText($dashboardPidPath).Trim()
    $dashboardPid = 0
    if ([int]::TryParse($dashboardPidText, [ref]$dashboardPid) -and $dashboardPid -gt 0) {
        $dashboardProcess = Get-Process -Id $dashboardPid -ErrorAction SilentlyContinue
        if ($null -ne $dashboardProcess -and (Test-Path -LiteralPath $runtimePython)) {
            $processPath = [System.IO.Path]::GetFullPath($dashboardProcess.Path)
            if ($processPath -ieq [System.IO.Path]::GetFullPath($runtimePython)) {
                Stop-Process -Id $dashboardPid -Force -ErrorAction Stop
                $dashboardWasRunning = $true
            }
        }
    }
}
    if (Test-Path -LiteralPath $oldApp) {
        Remove-Item -LiteralPath $oldApp -Recurse -Force
    }
    if (Test-Path -LiteralPath $appRoot) {
        Move-Item -LiteralPath $appRoot -Destination $oldApp
        $movedOriginal = $true
    }
    Move-Item -LiteralPath $stagedApp -Destination $appRoot
    $published = $true
    & $runtimePython -B (Join-Path $appRoot "tokenfleet_cli.py") --version
    if ($LASTEXITCODE -ne 0) { throw "Installed application self-check failed." }

$launcher = Join-Path $binRoot "tokenfleet.cmd"
$entrypoint = Join-Path $appRoot "tokenfleet_cli.py"
$launcherText = "@echo off`r`n`"$runtimePython`" `"$entrypoint`" %*`r`n"
[System.IO.File]::WriteAllText($launcher, $launcherText, [System.Text.UTF8Encoding]::new($false))
$openLauncher = Join-Path $binRoot "tokenfleet-open.cmd"
$openLauncherText = "@echo off`r`n`"$runtimePython`" `"$entrypoint`" open`r`n"
[System.IO.File]::WriteAllText($openLauncher, $openLauncherText, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllText((Join-Path $installRoot ".installed"), "source-install-v3`r`n", [System.Text.UTF8Encoding]::new($false))

$shell = New-Object -ComObject WScript.Shell
$desktopShortcut = Join-Path ([Environment]::GetFolderPath("Desktop")) "TokenFleet.lnk"
$startMenuShortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "TokenFleet.lnk"
foreach ($shortcutPath in @($desktopShortcut, $startMenuShortcut)) {
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $openLauncher
    $shortcut.WorkingDirectory = $binRoot
    $shortcut.Description = "Open TokenFleet local statistics"
    $shortcut.Save()
}

if (-not $NoPathUpdate) {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $parts = @($userPath -split ';' | Where-Object { $_ })
    if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq $binRoot.TrimEnd('\') })) {
        $updatedPath = (@($parts) + @($binRoot)) -join ';'
        [Environment]::SetEnvironmentVariable("Path", $updatedPath, "User")
    }
    $env:Path = "$binRoot;$env:Path"
}

Write-Output "TokenFleet Windows client installed."
if (-not (Test-Path -LiteralPath $credentialPath)) {
    Write-Output "Open a new terminal, then run: tokenfleet connect"
}
Write-Output "The one-time code is requested with hidden input and is never placed in command history."
Write-Output "Desktop and Start Menu shortcuts open the self-healing local statistics page."
if (-not $NoOpen) {
    Start-Process -FilePath $openLauncher -WorkingDirectory $installRoot | Out-Null
}
elseif ($dashboardWasRunning) {
    Start-Process -WorkingDirectory $installRoot -FilePath $runtimePython -ArgumentList @("`"$entrypoint`"", "_serve") -WindowStyle Hidden | Out-Null
}

}
catch {
    if ($movedOriginal -and (Test-Path -LiteralPath $oldApp)) {
        if ($published -and (Test-Path -LiteralPath $appRoot)) {
            Move-Item -LiteralPath $appRoot -Destination (Join-Path $stagingRoot "failed-app")
        }
        if (-not (Test-Path -LiteralPath $appRoot)) {
            Move-Item -LiteralPath $oldApp -Destination $appRoot
        }
    }
    if (Test-Path -LiteralPath $workerScript) {
        if ($dashboardWasRunning) {
            Start-Process -WorkingDirectory $installRoot -FilePath $runtimePython -ArgumentList @("`"$workerScript`"", "_serve") -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
        }
        if ($workerWasRunning) {
            Write-Warning "Previous app restored. The existing login startup choice applies at next sign-in."
        }
    }
    throw
}
finally {
    if (Test-Path -LiteralPath $stagingRoot) {
        Remove-Item -LiteralPath $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# beta.1-10 ran the installed CLI with a system Python. Update only the
# interpreter on a recognized, enabled, current-user action. Never replace
# the task, triggers, principal or settings. Never turn a placeholder into sync.
if ($movedOriginal) {
    try {
        $oldTask = Get-ScheduledTask -TaskPath '\' -TaskName 'TokenFleet Community Sync' -ErrorAction SilentlyContinue
        if ($null -ne $oldTask -and $oldTask.Settings.Enabled -eq $true -and
            [int]$oldTask.State -eq 3 -and @($oldTask.Actions).Count -eq 1 -and
            @($oldTask.Triggers | Where-Object { $_.Enabled -eq $true }).Count -gt 0) {
            $action = $oldTask.Actions[0]
            # Task Scheduler may return a SID, a bare account name, or a
            # qualified name. Compare the resolved SID, never a name suffix.
            $principal = [string]$oldTask.Principal.UserId
            if ([string]::IsNullOrWhiteSpace($principal)) { throw "No task user" }
            if ($principal -match '^S-1-') {
                $ownerSid = [System.Security.Principal.SecurityIdentifier]::new($principal)
            } else {
                $ownerSid = [System.Security.Principal.NTAccount]::new($principal).Translate([System.Security.Principal.SecurityIdentifier])
            }
            $expected = '"' + $entrypoint + '" sync --quiet'
            $previous = $action.Execute.Trim('"')
            if ($null -ne $oldTask.Principal.RunLevel -and [int]$oldTask.Principal.RunLevel -eq 0 -and
                $ownerSid.Value -eq $currentUserSid.Value -and
                $action.Arguments -in @($expected, ($entrypoint + ' sync --quiet')) -and
                [IO.Path]::GetFileName($previous) -in @('python.exe','pythonw.exe') -and
                $previous -ine $runtimePython) {
                $newArgs = @{ Execute = $runtimePython; Argument = $expected }
                if ($action.WorkingDirectory) { $newArgs.WorkingDirectory = $action.WorkingDirectory }
                $replacement = New-ScheduledTaskAction @newArgs
                Set-ScheduledTask -TaskPath '\' -TaskName $oldTask.TaskName -Action $replacement -ErrorAction Stop | Out-Null
            }
        }
    } catch {
        Write-Warning "Could not verify the legacy task interpreter. Check Task Scheduler before automatic sync."
    }
}

# Only replace the running login process we stopped. The CLI rechecks the
# effective user choice. An enrollment alone never grants startup permission.
if ($workerWasRunning -and (Test-Path -LiteralPath $credentialPath)) {
    try {
        & $runtimePython -B $entrypoint _refresh-schedule
        if ($LASTEXITCODE -ne 0) { throw "Schedule refresh failed" }
    } catch {
        Write-Warning "Could not confirm automatic sync. Run tokenfleet status or tokenfleet sync."
    }
}
}
finally {
    if ($null -ne $installLease) { $installLease.Dispose() }
    if ($null -ne $operationLease) { $operationLease.Dispose() }
}
