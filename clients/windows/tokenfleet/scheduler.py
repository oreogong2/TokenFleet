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
    return [str(executable), str(script.resolve()), "_worker"]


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


def fallback_enabled(script: Path, python: Path | None = None) -> bool:
    value = _run_value()
    return bool(value and value == subprocess.list2cmdline(
        _worker_command(script, python or Path(sys.executable))))


def clear_fallback() -> None:
    _run_value(remove=True)


def ensure_schedule(script: Path, python: Path | None = None, *, upgrade: bool = False) -> str:
    python = python or Path(sys.executable)
    if not upgrade:
        if fallback_enabled(script, python):
            return "login"
        try:
            if is_registered():
                return "task"
        except SchedulerError:
            # A blocked query should not prevent trying the two registration paths.
            pass
    try:
        register(script, python_executable=python)
    except SchedulerError:
        command = subprocess.list2cmdline(_worker_command(script, python))
        if len(command.encode("utf-16-le")) // 2 >= 260:
            raise SchedulerError("登录启动路径过长") from None
        _run_value(command)
        if not fallback_enabled(script, python):
            raise SchedulerError("登录启动注册未生效")
        return "login"
    if _run_value():
        clear_fallback()
    return "task"


def schedule_mode(script: Path) -> str:
    try:
        if fallback_enabled(script):
            return "login"
        return "task" if is_registered() else "manual"
    except SchedulerError:
        return "unknown"


def launch_worker(script: Path, python: Path | None = None, *, delay: int = 0) -> None:
    command = _worker_command(script, python or Path(sys.executable))
    if delay:
        command += ["--delay", str(delay)]
    try:
        subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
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
        while fallback_enabled(script):
            remaining = due - time.time()
            if remaining > 0:
                time.sleep(min(5, remaining))
                continue
            try:
                sync()
            except (OSError, RuntimeError, ValueError):
                failures = min(failures + 1, 7)
                due = time.time() + min(3600, 60 * 2 ** (failures - 1))
            else:
                failures = 0
                due = time.time() + INTERVAL
    return 0
