"""Disposable Windows CI probe. All paths below belong to a fresh local test SID."""
from pathlib import Path
import csv
import ctypes
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from unittest.mock import patch


def check(condition, description):
    if not condition:
        raise RuntimeError(description)


def run(*command, expect_ok=True):
    result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=120)
    if (result.returncode == 0) != expect_ok:
        print(result.stderr.decode(errors="replace")[-1400:], file=sys.stderr)
        raise RuntimeError(f"Unexpected exit {result.returncode} for {Path(command[0]).name}")
    return result.stdout


def note(message):
    print("TF-CI " + message, flush=True)


def main():
    import winreg
    stage = Path(__file__).resolve().parent
    check(os.name == "nt" and stage.parent == Path(os.environ["ProgramData"])
          and re.fullmatch("TFTest[a-f0-9]{10}", stage.name), "wrong fixture root")
    user, sid = next(csv.reader(run("whoami.exe", "/user", "/fo", "csv", "/nh").decode().splitlines()))
    check(sid == sys.argv[1] and user.split("\\")[-1].lower() == stage.name.lower(), "wrong test user")
    check(not ctypes.windll.shell32.IsUserAnAdmin(), "worker has administrator rights")
    with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE,
                        r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" + "\\" + sid) as key:
        home = Path(os.path.expandvars(winreg.QueryValueEx(key, "ProfileImagePath")[0]))
    check(home.is_dir() and home.name.lower() == stage.name.lower(), "unexpected user profile")
    local = home / "AppData/Local"
    temp = local / "Temp"
    temp.mkdir(parents=True, exist_ok=True)
    os.environ.update(USERNAME=stage.name, USERPROFILE=str(home), HOME=str(home),
                      USERDOMAIN=os.environ["COMPUTERNAME"], TEMP=str(temp), TMP=str(temp),
                      LOCALAPPDATA=str(local), APPDATA=str(home / "AppData/Roaming"),
                      PY_PYTHON3="3.12", PYTHONUTF8="1", PIP_NO_INDEX="1",
                      PIP_FIND_LINKS=str(stage / "wheels"), PIP_CONFIG_FILE=os.devnull,
                      PATH=str(Path(sys.executable).parent) + os.pathsep + os.environ["PATH"])
    note("non-admin SID and isolated user profile verified")
    root = local / "TokenFleet"
    check(not root.exists(), "expected an empty profile")
    source = stage / "windows"
    ps = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "RemoteSigned"]
    install = [*ps, "-File", str(source / "install.ps1"), "-CommunityServer",
               "https://community.example", "-NoPathUpdate", "-NoOpen"]
    version = run(*ps, "-Command", "$PSVersionTable.PSVersion.ToString()").decode().strip()
    check(version.startswith("5.1."), "Windows PowerShell 5.1 required")
    run(*install)
    entry = root / "app/tokenfleet_cli.py"
    python = root / "runtime/Scripts/python.exe"
    token = root / "data/local-dashboard.token"
    digest = hashlib.sha256(token.read_bytes()).digest()
    local_cmd = [str(python), "-B", str(entry)]
    run(*local_cmd, "preview", "--json")
    status = json.loads(run(*local_cmd, "status", "--json"))
    check(not status["connected"], "unexpected enrollment")
    note("PowerShell 5.1 clean install, preview and status passed")
    sys.path.insert(0, str(entry.parent))
    from tokenfleet import scheduler
    from tokenfleet.credential import DPAPIProtector
    from tokenfleet.source_upgrade import operation_lock
    protector = DPAPIProtector()
    check(protector.unprotect(protector.protect(b"ci-only")) == b"ci-only", "DPAPI round trip failed")
    check(not scheduler.is_registered() and not scheduler._run_value(), "expected no startup entries")
    with operation_lock(root / "data"):
        run(*install, expect_ok=False)
    check(entry.is_file(), "blocked upgrade mutated app")
    note("DPAPI and upgrade contention passed")
    # A real DPAPI file in the disposable profile must not trigger scheduling.
    # Deliberately no server credential. A stale task cannot upload any data.
    fixture = root / "data/credential.dpapi"
    fixture.write_bytes(protector.protect(b"offline-probe"))
    try:
        run(*install)
        check(not scheduler.is_registered() and not scheduler._run_value(), "upgrade recreated removed startup")
        check(protector.unprotect(fixture.read_bytes()) == b"offline-probe", "lost credential")
    finally:
        fixture.unlink()
    note("no startup created from a retained credential")
    marker = root / "app/rollback-fixture"
    marker.write_text("old", encoding="ascii")
    # Hold an installed launcher read-only. Publication will fail after the directory swap.
    hold = r"""
$ErrorActionPreference = 'Stop'
$handle = [IO.File]::Open((Join-Path $env:LOCALAPPDATA 'TokenFleet\bin\tokenfleet.cmd'),
                          'Open','Read','Read')
try {
    $ErrorActionPreference = 'Continue'
    $result = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File .\windows\install.ps1 -CommunityServer https://community.example -NoPathUpdate -NoOpen 2>&1
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($exitCode -eq 0) { throw 'expected publication failure' }
    if (($result | Out-String) -notmatch 'WriteAllText|tokenfleet\.cmd') {
        throw 'upgrade failed before the intended locked-launcher check'
    }
} finally { $handle.Dispose() }
"""
    run(*ps, "-Command", hold)
    check(marker.is_file() and not (root / "app.previous").exists(), "application did not roll back")
    check(hashlib.sha256(token.read_bytes()).digest() == digest, "rollback changed local identity")
    run(*local_cmd, "preview", "--json")
    note("failed upgrade recovered previous app")
    # Exercise the real scheduler first. A hosted image can allow a limited task.
    mode = scheduler.ensure_schedule(entry, python)
    note("native scheduler outcome: " + mode)
    if mode == "task":
        run("schtasks.exe", "/Change", "/TN", scheduler.TASK_NAME, "/Disable")
        run(*install)
        check(json.loads(run(*local_cmd, "status", "--json"))["sync_mode"] == "paused", "task re-enabled")
        check(not scheduler._run_value(), "disabled task replaced by login worker")
        note("disabled native task preserved")
        marker.write_text("old", encoding="ascii")
        scheduler.unregister()
        with patch.object(scheduler, "register", side_effect=scheduler.SchedulerError("access denied")):
            mode = scheduler.ensure_schedule(entry, python)
        note("registration denial injected; HKCU and the installed CLI are real")
    else:
        note("native scheduler failed; fallback used without injection")
    check(mode == "login" and scheduler.fallback_enabled(entry, python), "no login fallback")
    check(json.loads(run(*local_cmd, "status", "--json"))["sync_mode"] == "login", "wrong mode")
    # Launch exactly the installed user-login command (no interactive logon on
    # the hosted runner). No enrollment exists, so sync fails before networking.
    # It must retry, and a second worker must exit without another attempt.
    startup = scheduler._worker_command(entry, python)
    check(scheduler._run_value() == subprocess.list2cmdline(startup), "unexpected Run value")
    worker = subprocess.Popen(startup, cwd=root)
    try:
        state_path = root / "data/state.json"
        def wait_for_attempt(count):
            deadline = time.monotonic() + 100
            while time.monotonic() < deadline:
                check(worker.poll() is None, "login worker exited too early")
                if state_path.is_file():
                    state = json.loads(state_path.read_bytes())
                    if state.get("consecutive_sync_failures", 0) >= count:
                        check(not state.get("last_sync_at"), "offline retry marked successful")
                        return
                time.sleep(1)
            raise RuntimeError("missing offline retry")

        wait_for_attempt(1)
        check(subprocess.run(startup, cwd=root, timeout=15).returncode == 0, "second worker did not exit")
        wait_for_attempt(2)
        note("login command, single instance, offline retry and no false receipt passed")
    finally:
        scheduler.clear_fallback()
        try:
            worker.wait(timeout=45)
        except subprocess.TimeoutExpired:
            worker.kill()
            worker.wait()
            raise
    check(worker.returncode == 0, "worker did not stop after removing the login entry")
    with patch.object(scheduler, "register", side_effect=scheduler.SchedulerError("access denied")):
        check(scheduler.ensure_schedule(entry, python) == "login", "could not restore login fixture")
    run(*install)
    check((root / "app.previous/rollback-fixture").exists() and not marker.exists(), "upgrade did not swap app")
    check(hashlib.sha256(token.read_bytes()).digest() == digest, "upgrade changed local identity")
    check(json.loads(run(*local_cmd, "status", "--json"))["sync_mode"] == "login", "changed startup mode")
    note("current-user startup and in-place upgrade verified")
    run(*ps, "-File", str(source / "uninstall.ps1"), "-Yes")
    check(not root.exists() and not scheduler._run_value() and not scheduler.is_registered(), "uninstall residue")
    note("uninstall removed startup entries and files")
    note("PASS")


if __name__ == "__main__":
    main()
