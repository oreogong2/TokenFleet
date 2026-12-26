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
    $credential = [PSCredential]::new("$env:COMPUTERNAME\$name", $secure)
    $python = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
    $out = Join-Path $stage "result.log"
    $err = Join-Path $stage "errors.log"
    $child = Start-Process -FilePath $python -ArgumentList @("-I","-B","windows_standard_probe.py",$account.SID.Value) -Credential $credential -WorkingDirectory $stage -LoadUserProfile -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $child.WaitForExit(480000)) {
        $child.Kill()
        throw "Standard-user test timed out."
    }
    $child.WaitForExit()
    # Only fixture diagnostics are needed. Never dump the environment or credentials.
    Get-Content -LiteralPath $out | Where-Object { $_ -match '^TF-CI ' } | Write-Output
    if ($child.ExitCode -ne 0 -or -not (Select-String -Path $out -Pattern '^TF-CI PASS$' -Quiet)) {
        Get-Content -LiteralPath $err -Tail 32 | Write-Output
        throw "Standard-user test failed."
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
