"""Interactive source upgrades. No device credentials, arbitrary URLs or shell commands."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

REPOSITORY = "https://github.com/oreogong2/TokenFleet.git"
VERSION = re.compile(r"([0-9]{1,5})\.([0-9]{1,5})\.([0-9]{1,5})-beta\.([0-9]{1,6})")


def parts(version: str):
    match = VERSION.fullmatch(version)
    if not match:
        raise ValueError("unsupported client channel")
    return tuple(map(int, match.groups()))


def check_pin(data, current: str) -> dict:
    if (not isinstance(data, dict) or not isinstance(data.get("version"), str)
            or not isinstance(data.get("commit"), str)
            or not re.fullmatch("[0-9a-f]{40}", data["commit"])):
        raise ValueError("invalid version announcement")
    return {"version": data["version"], "commit": data["commit"],
            "current": current, "available": parts(data["version"]) > parts(current)}


def checkout(path: Path, pin: dict) -> None:
    # The announcement cannot choose the repository, remote ref format or installer.
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("GIT_")}
    env.update(GIT_TERMINAL_PROMPT="0", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
               GIT_ALLOW_PROTOCOL="https")
    def git(*args):
        return subprocess.check_output(["git", "-c", "http.followRedirects=false", *args],
                                       cwd=path, env=env, timeout=240, text=True).strip()
    git("clone", "--quiet", "--no-checkout", REPOSITORY, ".")
    commit = pin["commit"]
    if git("rev-parse", "--verify", "refs/tags/v" + pin["version"] + "^{commit}") != commit:
        raise ValueError("tag mismatch")
    git("checkout", "--quiet", "--detach", commit)
    if git("rev-parse", "HEAD") != commit or git("status", "--porcelain"):
        raise ValueError("unverified checkout")
    if json.loads((path / "config/release_identity.json").read_text())["release_version"] != pin["version"]:
        raise ValueError("release version mismatch")


def install(pin: dict, origin: str, parent: int) -> None:
    data = check_pin(pin, pin["current"])
    url = urlsplit(origin)
    if (not data["available"] or not url.hostname or url.scheme != "https"
            or origin != "https://" + url.netloc or url.username or url.password):
        raise ValueError("invalid source or version")
    with tempfile.TemporaryDirectory(prefix="TokenFleet-upgrade-") as temp:
        root = Path(temp)
        checkout(root, data)
        if sys.platform == "darwin":
            for _ in range(60):
                try:
                    os.kill(parent, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.5)
            else:
                raise ValueError("app still active")
            command = ["/bin/bash", "script/install_from_source.sh", "--enable-community-sync",
                       "--community-server", origin, "--yes"]
        elif sys.platform == "win32":
            command = [str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"),
                       "-NoProfile", "-ExecutionPolicy", "RemoteSigned", "-File", str(root / "clients/windows/install.ps1"),
                       "-CommunityServer", origin]
        else:
            raise ValueError("unsupported platform")
        subprocess.run(command, cwd=root, check=True)


def main() -> int:
    parser = argparse.ArgumentParser()
    for key in ("version", "current", "commit", "origin"):
        parser.add_argument("--" + key, required=True)
    parser.add_argument("--parent", type=int, default=0)
    args = parser.parse_args()
    try:
        install(vars(args), args.origin, args.parent)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        print("TokenFleet upgrade failed. Check Git, the approved release and the installation guide.", file=sys.stderr)
        if sys.platform == "darwin":
            subprocess.run(["/usr/bin/open", str(Path.home() / "Applications/TokenFleet.app")])
            subprocess.run(["/usr/bin/osascript", "-e", 'display alert "TokenFleet" message "升级未完成。请核对正式版本和网络，原有数据保留。"'])
        elif sys.platform == "win32":
            import ctypes
            ctypes.windll.user32.MessageBoxW(None, "升级未完成。请核对正式版本和安装环境。", "TokenFleet", 16)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
