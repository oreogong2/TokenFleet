# Only the disposable, GitHub-hosted Windows job may provision this account.
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted" -or
    $env:RUNNER_OS -ne "Windows" -or $env:GITHUB_EVENT_NAME -ne "pull_request") {
    throw "This check requires the disposable Windows PR job."
}

$name = "TFTest" + [Guid]::NewGuid().ToString("N").Substring(0,10)
$stage = Join-Path $env:ProgramData $name
$account = $null
New-Item -Path $stage -ItemType Directory | Out-Null
try {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "..\clients\windows") -Destination (Join-Path $stage "windows") -Recurse
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "windows_standard_probe.py") -Destination $stage
    python -m pip download --disable-pip-version-check --only-binary=:all: --no-deps -r (Join-Path $stage "windows\requirements.txt") -d (Join-Path $stage "wheels")
    if ($LASTEXITCODE -ne 0) { throw "Cannot stage the runtime wheel." }
    $secure = ConvertTo-SecureString ("Qa+9" + [Guid]::NewGuid().ToString("N")) -AsPlainText -Force
    $account = New-LocalUser -Name $name -Password $secure -AccountExpires (Get-Date).AddHours(1)
    $users = Get-LocalGroup -SID "S-1-5-32-545"
    if (-not (Get-LocalGroupMember -Group $users | Where-Object { $_.SID.Value -eq $account.SID.Value })) {
        Add-LocalGroupMember -Group $users -Member $account
    }
    $python = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
    # Own the process handle until both output streams and the exit code are read.
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $python
    $start.WorkingDirectory = $stage
    $start.Arguments = "-I -B windows_standard_probe.py " + $account.SID.Value
    $start.UserName = $name
    $start.Domain = $env:COMPUTERNAME
    $start.Password = $secure
    $start.LoadUserProfile = $true
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $child = [System.Diagnostics.Process]::Start($start)
    try {
        $outputTask = $child.StandardOutput.ReadToEndAsync()
        $errorTask = $child.StandardError.ReadToEndAsync()
        if (-not $child.WaitForExit(480000)) {
            $child.Kill()
            throw "Standard-user test timed out."
        }
        $resultCode = $child.ExitCode
        $messages = @($outputTask.Result -split "\r?\n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^TF-CI ' })
        $messages | Write-Output
        Write-Output "TF-CI worker exit code $resultCode"
        if ($null -eq $resultCode -or $resultCode -ne 0 -or $messages -notcontains "TF-CI PASS") {
            $errorTask.Result -split "\r?\n" | Select-Object -Last 32 | Write-Output
            throw "Standard-user test failed."
        }
    } finally {
        $child.Dispose()
    }
}
finally {
    if ($null -ne $account) {
        Remove-LocalUser -SID $account.SID
        if (Get-LocalUser -Name $name -ErrorAction SilentlyContinue) { throw "Temporary account was not removed." }
        Write-Output "TF-CI temporary user removed"
    }
    Remove-Item -LiteralPath $stage -Recurse -Force
}
