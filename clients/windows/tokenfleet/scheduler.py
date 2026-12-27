from __future__ import annotations

import os
import getpass
import tempfile
import xml.etree.ElementTree as ET
from datetime import datetime
import subprocess
import sys
from pathlib import Path

from .constants import TASK_NAME
from .source_upgrade import operation_lock, OperationBusy


class SchedulerError(RuntimeError):
    pass


def task_action(script_path: Path, python_executable: Path | None = None) -> str:
    executable = python_executable or Path(sys.executable)
    return f'"{executable}" "{script_path.resolve()}" sync --quiet'


def task_xml(script_path: Path, python_executable: Path | None = None) -> str:
    namespace = "http://schemas.microsoft.com/windows/2004/02/mit/task"
    ET.register_namespace("", namespace)
    def child(parent, name, text=None):
        node = ET.SubElement(parent, f"{{{namespace}}}{name}")
        if text is not None:
            node.text = text
        return node
    task = ET.Element(f"{{{namespace}}}Task", {"version": "1.3"})
    domain = os.environ.get("USERDOMAIN", "")
    user = (domain + "\\" if domain else "") + getpass.getuser()
    triggers = child(task, "Triggers")
    periodic = child(triggers, "CalendarTrigger")
    child(periodic, "Enabled", "true")
    child(periodic, "StartBoundary", datetime.now().replace(microsecond=0).isoformat())
    repetition = child(periodic, "Repetition")
    child(repetition, "Interval", "PT6H")
    child(repetition, "Duration", "P1D")
    child(repetition, "StopAtDurationEnd", "false")
    child(child(periodic, "ScheduleByDay"), "DaysInterval", "1")
    login = child(triggers, "LogonTrigger")
    child(login, "Enabled", "true")
    child(login, "UserId", user)
    principal = child(child(task, "Principals"), "Principal")
    principal.set("id", "CurrentUser")
    child(principal, "UserId", user)
    child(principal, "LogonType", "InteractiveToken")
    child(principal, "RunLevel", "LeastPrivilege")
    settings = child(task, "Settings")
    for name, value in (("MultipleInstancesPolicy", "IgnoreNew"),
                        ("DisallowStartIfOnBatteries", "false"), ("StopIfGoingOnBatteries", "false"),
                        ("StartWhenAvailable", "true"), ("ExecutionTimeLimit", "PT1H"), ("Enabled", "true")):
        child(settings, name, value)
    actions = child(task, "Actions")
    actions.set("Context", "CurrentUser")
    action = child(actions, "Exec")
    child(action, "Command", str(python_executable or Path(sys.executable)))
    child(action, "Arguments", f'"{script_path.resolve()}" sync --quiet')
    return '<?xml version="1.0" encoding="UTF-16"?>' + ET.tostring(task, encoding="unicode")


def create_task_command(script_path: Path, python_executable: Path | None = None,
                        *, xml_path: Path) -> list[str]:
    return ["schtasks.exe", "/Create", "/TN", TASK_NAME, "/XML", str(xml_path), "/F"]


def register(script_path: Path, python_executable: Path | None = None) -> None:
    with tempfile.TemporaryDirectory(prefix="tokenfleet-task-") as temporary:
        xml_path = Path(temporary) / "sync.xml"
        xml_path.write_text(task_xml(script_path, python_executable), encoding="utf-16")
        _run(create_task_command(script_path, python_executable, xml_path=xml_path), operation="create")


def unregister(*, ignore_missing: bool = True) -> None:
    if ignore_missing and not is_registered():
        return
    _run(
        ["schtasks.exe", "/Delete", "/TN", TASK_NAME, "/F"],
        operation="delete",
        check=True,
    )


def is_registered() -> bool:
    if os.name != "nt":
        return False
    result = _run(
        ["schtasks.exe", "/Query", "/TN", TASK_NAME],
        operation="query",
        check=False,
    )
    return result.returncode == 0


def _run(
    command: list[str], *, operation: str, check: bool = True
) -> subprocess.CompletedProcess[str]:
    if os.name != "nt":
        raise SchedulerError("Windows Task Scheduler is unavailable")
    creation_flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    try:
        result = subprocess.run(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=30,
            check=False,
            creationflags=creation_flags,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise SchedulerError(f"TokenFleet scheduled sync {operation} failed") from exc
    if check and result.returncode != 0:
        raise SchedulerError(f"TokenFleet scheduled sync {operation} failed")
    return result


# One fixed value per Windows user. Never use the shell or embed a credential.
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_VALUE = "TokenFleetCommunitySync"
INTERVAL = 6 * 3600


def _worker_command(script: Path, python: Path) -> list[str]:
    executable = python.with_name("pythonw.exe")
    if not executable.is_file():
        raise SchedulerError("找不到当前安装的后台运行环境")
    return [str(executable.resolve()), str(script.resolve()), "_worker"]


def _run_value(value: str | None = None, *, remove: bool = False) -> str | None:
    if os.name != "nt":
        return None
    import winreg
    try:
        if value is not None:
            with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
                winreg.SetValueEx(key, RUN_VALUE, 0, winreg.REG_SZ, value)
            return value
        access = winreg.KEY_SET_VALUE if remove else winreg.KEY_QUERY_VALUE
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, access) as key:
            if remove:
                winreg.DeleteValue(key, RUN_VALUE)
                return None
            return winreg.QueryValueEx(key, RUN_VALUE)[0]
    except FileNotFoundError:
        if value is None:
            return None
        raise SchedulerError("无法写入当前用户登录启动项") from None
    except OSError:
        raise SchedulerError("无法访问当前用户登录启动项") from None


def _login_approved() -> bool:
    """An existing Run value may still have been disabled in Startup Apps."""
    if os.name != "nt":
        return True
    import winreg
    key_name = r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key_name, 0, winreg.KEY_QUERY_VALUE) as key:
            data, kind = winreg.QueryValueEx(key, RUN_VALUE)
    except FileNotFoundError:
        return True  # No per-user override on a fresh Run entry.
    except OSError:
        raise SchedulerError("无法确认登录启动状态") from None
    if kind != winreg.REG_BINARY or not isinstance(data, bytes) or len(data) != 12:
        raise SchedulerError("登录启动状态待确认")
    # Read-only compatibility check. Never guess that an unknown state is active.
    state = int.from_bytes(data[:4], "little")
    if state not in (2, 3, 6, 7):
        raise SchedulerError("登录启动状态待确认")
    return state in (2, 6)


def _task_mode() -> str:
    try:
        result = subprocess.run(["schtasks.exe", "/Query", "/TN", TASK_NAME, "/XML"],
                                capture_output=True, check=True, timeout=15,
                                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        payload = result.stdout
        if payload.startswith((b"\xff\xfe", b"\xfe\xff")):
            payload = payload.decode("utf-16")
        elif payload.startswith(b"<\x00"):
            payload = payload.decode("utf-16-le")
        elif payload.startswith(b"<?xml"):
            # schtasks may redirect text in the console code page while the
            # declaration still describes the original UTF-16 task.
            payload = payload.decode("utf-8-sig", errors="replace")
        root = ET.fromstring(payload)
        enabled = root.findtext("{*}Settings/{*}Enabled")
        if enabled in ("false", "0"):
            return "paused"
        if enabled not in (None, "true", "1") or not root.tag.endswith("}Task"):
            return "unknown"
        triggers = root.findall("{*}Triggers/*")
        if not triggers:
            return "manual"
        if all(t.findtext("{*}Enabled") in ("false", "0") for t in triggers):
            return "paused"
        return "task"
    except (OSError, subprocess.SubprocessError, ET.ParseError, ValueError):
        return "unknown"


def fallback_enabled(script: Path, python: Path | None = None) -> bool:
    value = _run_value()
    if not isinstance(value, str) or not value:
        return False
    command = subprocess.list2cmdline(_worker_command(script, python or Path(sys.executable)))
    return value.casefold() == command.casefold() and _login_approved()


def clear_fallback() -> None:
    _run_value(remove=True)


def ensure_schedule(script: Path, python: Path | None = None, *, upgrade: bool = False) -> str:
    # Paths do not change during in-place replacement. Only initial enrollment
    # creates startup entries. An upgrade must never issue /Create /F.
    if upgrade:
        return schedule_mode(script, python)
    python = python or Path(sys.executable)
    try:
        existing = is_registered()
    except SchedulerError:
        existing = None
    if existing:
        return _task_mode()
    try:
        if fallback_enabled(script, python):
            return "login"
    except SchedulerError:
        pass
    try:
        register(script, python_executable=python)
    except SchedulerError:
        try:
            still_registered = is_registered()
        except SchedulerError:
            still_registered = existing
        if still_registered:
            # In-place upgrades retain the same executable and entrypoint.
            # Never add a second login trigger if the previous task survived.
            return "task"
        command = subprocess.list2cmdline(_worker_command(script, python))
        if len(command.encode("utf-16-le")) // 2 >= 260:
            raise SchedulerError("登录启动路径过长") from None
        _run_value(command)
        if not fallback_enabled(script, python):
            raise SchedulerError("登录启动注册未生效")
        return "login"
    try:
        if fallback_enabled(script, python):
            clear_fallback()
    except SchedulerError:
        # A worker also checks for a registered task before each upload.
        pass
    return "task"


def schedule_mode(script: Path, python: Path | None = None) -> str:
    try:
        if is_registered():
            return _task_mode()
        if fallback_enabled(script, python):
            return "login"
        if _run_value() and not _login_approved():
            return "paused"
        return "manual"
    except SchedulerError:
        return "unknown"


def launch_worker(script: Path, python: Path | None = None, *, delay: int = 0) -> None:
    command = _worker_command(script, python or Path(sys.executable))
    if delay:
        command += ["--delay", str(delay)]
    try:
        subprocess.Popen(command, cwd=script.resolve().parent.parent, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, close_fds=True,
                         creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except OSError:
        raise SchedulerError("登录启动项已保存，本次后台启动失败") from None


def run_worker(script: Path, data: Path, sync, delay: int = 0) -> int:
    import time
    import msvcrt
    data.mkdir(parents=True, exist_ok=True)
    # OS-owned lock is released even after a crash. Poll for removal during sleep.
    with (data / "login-sync.lock").open("a+b") as lock:
        lock.seek(0)
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            if error.errno not in (11, 13, 36):
                raise
            return 0
        due = time.time() + delay
        failures = 0
        while True:
            try:
                if not fallback_enabled(script):
                    return 0
            except SchedulerError:
                time.sleep(60)
                continue
            remaining = due - time.time()
            if remaining > 0:
                time.sleep(min(30, remaining))
                continue
            try:
                with operation_lock(data):
                    try:
                        if is_registered():
                            return 0
                    except SchedulerError:
                        pass  # The login fallback remains useful without schtasks.
                    # Startup settings may change while waiting for the app lease.
                    if not fallback_enabled(script):
                        return 0
                    sync()
            except OperationBusy:
                due = time.time() + 30
            except (OSError, RuntimeError, ValueError):
                failures = min(failures + 1, 7)
                due = time.time() + min(3600, 60 * 2 ** (failures - 1))
            else:
                failures = 0
                due = time.time() + INTERVAL
    return 0
