from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import webbrowser
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable

from .client import AllRejected, TokenFleetClient
from .source_upgrade import OperationBusy, operation_lock
from .collectors import experimental_scan_paths, import_cursor_csv, remove_cursor_import
from .constants import ACCOUNTING_TIMEZONE, DEFAULT_HISTORY_DAYS, LOCAL_DASHBOARD_HOST, LOCAL_DASHBOARD_PORT
from .credential import CredentialStore
from .paths import ClientPaths, default_source_home
from .settings import SettingsStore
from .state import atomic_write

MAX_CURSOR_CSV_BYTES = 10 * 1024 * 1024
RANK_CACHE_SECONDS = 5 * 60
ACTION_TOKEN_HEADER = "X-TokenFleet-Token"
HEALTH_CHALLENGE_HEADER = "X-TokenFleet-Health-Challenge"
_ACTION_TOKEN_PATTERN = re.compile(r"[A-Za-z0-9_-]{43,128}")
_RANK_CACHE_LOCK = threading.Lock()
_ACTION_LOCK = threading.Lock()
_upgrade_process: subprocess.Popen | None = None


def _upgrading() -> bool:
    return _upgrade_process is not None and _upgrade_process.poll() is None


def dashboard_url(action_token: str | None = None) -> str:
    base = f"http://{LOCAL_DASHBOARD_HOST}:{LOCAL_DASHBOARD_PORT}/"
    return f"{base}#{action_token}" if action_token else base


def ensure_action_token(paths: ClientPaths) -> str:
    try:
        existing = paths.dashboard_token.read_text(encoding="ascii").strip()
    except FileNotFoundError:
        existing = ""
    except (OSError, UnicodeError) as exc:
        raise RuntimeError("TokenFleet local action token is unreadable") from exc
    if existing:
        if _ACTION_TOKEN_PATTERN.fullmatch(existing) is None:
            raise RuntimeError("TokenFleet local action token is invalid")
        return existing
    token = secrets.token_urlsafe(32)
    try:
        paths.dashboard_token.parent.mkdir(parents=True, exist_ok=True)
        atomic_write(paths.dashboard_token, f"{token}\n".encode("ascii"))
    except RuntimeError as exc:
        raise RuntimeError("TokenFleet local action token could not be created") from exc
    return token


def _bucket_total(bucket: dict[str, Any]) -> int:
    return sum(
        int(bucket[field])
        for field in (
            "input_tokens",
            "output_tokens",
            "cache_read_tokens",
            "cache_write_tokens",
        )
    )


def _period_summary(buckets: list[dict[str, Any]], days: set[str]) -> dict[str, Any]:
    selected = [bucket for bucket in buckets if bucket["date"] in days]
    tools: dict[str, int] = {}
    models: dict[str, int] = {}
    for bucket in selected:
        total = _bucket_total(bucket)
        tools[bucket["tool"]] = tools.get(bucket["tool"], 0) + total
        models[bucket["model"]] = models.get(bucket["model"], 0) + total
    return {
        "total_tokens": sum(map(_bucket_total, selected)),
        "tools": dict(sorted(tools.items(), key=lambda item: (-item[1], item[0]))),
        "models": dict(sorted(models.items(), key=lambda item: (-item[1], item[0]))),
    }


def _rank_for_dashboard(
    paths: ClientPaths, client: TokenFleetClient
) -> tuple[dict[str, Any] | None, str | None]:
    if not paths.credential.is_file():
        return None, None
    with _RANK_CACHE_LOCK:
        now = time.time()
        # A successful upload or a change of accounting day invalidates a
        # cached position, even within the five-minute read budget.
        synced_at = client.state_store.load().last_sync_at
        if not isinstance(synced_at, str):
            synced_at = None
        day = int((now + 8 * 3600) // 86400)
        try:
            cached = json.loads(paths.rank_cache.read_text(encoding="utf-8"))
            if (
                isinstance(cached, dict)
                and type(cached.get("cached_at")) in (int, float)
                and 0 <= now - cached["cached_at"] < RANK_CACHE_SECONDS
                and cached.get("day") == day
                and cached.get("synced_at") == synced_at
                and isinstance(cached.get("rank"), dict)
            ):
                return cached["rank"], None
        except (OSError, UnicodeError, ValueError, json.JSONDecodeError):
            pass
        try:
            value = client.community_rank()
            rank = {
                "rank": value["rank"],
                "total_entries": value["total_entries"],
                "metric_value": value["metric_value"],
                "primary_tool": value["primary_tool"],
                "primary_model": value["primary_model"],
            }
            paths.rank_cache.parent.mkdir(parents=True, exist_ok=True)
            atomic_write(
                paths.rank_cache,
                json.dumps(
                    {"cached_at": now, "day": day, "synced_at": synced_at, "rank": rank},
                    ensure_ascii=True,
                    sort_keys=True,
                    separators=(",", ":"),
                ).encode("utf-8"),
            )
            return rank, None
        except RuntimeError:
            return None, "暂时无法读取社群名次"


def _identity_error(client: TokenFleetClient) -> str | None:
    try:
        client.validate_machine_binding()
    except RuntimeError:
        return "机器身份需要确认，请检查本机连接状态"
    return None


def dashboard_data(
    paths: ClientPaths, client: TokenFleetClient, *, include_rank: bool = True
) -> dict[str, Any]:
    from .scheduler import schedule_mode
    identity_error = _identity_error(client)
    settings = SettingsStore(paths.settings).load()
    collection = client.preview(history_days=DEFAULT_HISTORY_DAYS)
    # The accounting timezone is fixed at UTC+8; converting from the instant
    # prevents the Windows system timezone from changing TokenFleet day keys.
    today = datetime.now(timezone.utc).astimezone(timezone(timedelta(hours=8))).date()
    today_key = today.isoformat()
    week_start = today - timedelta(days=today.weekday())
    week_days = {(week_start + timedelta(days=offset)).isoformat() for offset in range(today.weekday() + 1)}
    start_day = (today - timedelta(days=DEFAULT_HISTORY_DAYS - 1)).isoformat()
    active_days = {b["date"] for b in collection.buckets
                   if start_day <= b["date"] <= today_key and _bucket_total(b) > 0}
    rank, rank_error = None, identity_error
    if include_rank and not identity_error:
        rank, rank_error = _rank_for_dashboard(paths, client)
    state = client.state_store.load()
    return {
        "sync": {
            "pending": client.pending_count(collection.buckets) if isinstance(client, TokenFleetClient) and not identity_error else None,
            "sources": collection.diagnostics.source_status,
            "records": collection.diagnostics.exact_records,
            "model_hints": sorted(collection.diagnostics.model_hints),
            "connected": paths.credential.is_file() and not identity_error,
            "mode": schedule_mode(Path(__file__).resolve().parent.parent / "tokenfleet_cli.py"),
            "last_success_at": state.last_sync_at,
            "last_attempt_at": state.last_sync_attempt_at,
            "last_error": state.last_sync_error or identity_error,
            "consecutive_failures": state.consecutive_sync_failures,
            "omitted_buckets": state.last_omitted_bucket_count,
            "skipped_records": collection.diagnostics.skipped_records,
        },
        "timezone": ACCOUNTING_TIMEZONE,
        "today": _period_summary(collection.buckets, {today_key}),
        "week": _period_summary(collection.buckets, week_days),
        "history": {
            "days": DEFAULT_HISTORY_DAYS,
            "active_days": len(active_days),
            "total_tokens": sum(_bucket_total(b) for b in collection.buckets if b["date"] in active_days),
        },
        "rank": rank,
        "rank_error": rank_error,
        "experimental": {
            "enabled": settings.experimental_sources_enabled,
            "sources": collection.diagnostics.source_status,
            "scan_paths": experimental_scan_paths(default_source_home()),
        },
        "cursor": {
            "imported": paths.cursor_usage.is_file(),
            "records": collection.diagnostics.exact_records.get("Cursor", 0),
        },
        "privacy": "设备身份含用于识别换机的机器标识摘要，原始标识不上传；只从本机记录中提取结构化 usage 并展示日聚合；只披露固定扫描根目录，不保存、展示或上传 prompt、回复、代码、具体记录路径或设备凭据。",
    }


def _client_for_paths(paths: ClientPaths) -> TokenFleetClient:
    from .installation import CommunityInstallationConfigStore
    from .state import StateStore

    config = CommunityInstallationConfigStore(
        paths.community_config, paths.community_digest
    ).load()
    return TokenFleetClient(
        credential_store=CredentialStore(paths.credential),
        state_store=StateStore(paths.state),
        settings_store=SettingsStore(paths.settings),
        cursor_archive=paths.cursor_usage,
        source_home=default_source_home(),
        community_origin=config.community_server,
    )


class _ExclusiveThreadingHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = False

    def server_bind(self) -> None:
        if os.name == "nt":
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()


def dashboard_handler_class(
    paths: ClientPaths,
    *,
    port: int = LOCAL_DASHBOARD_PORT,
    client_factory: Callable[[ClientPaths], TokenFleetClient] = _client_for_paths,
    action_token: str,
) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        server_version = "TokenFleetLocal/1"
        timeout = 10

        def log_message(self, _format: str, *_args: Any) -> None:
            return

        def _send_json(self, status: int, value: Any) -> None:
            payload = json.dumps(value, ensure_ascii=False, sort_keys=True).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(payload)

        def _send_asset(self, name: str, content_type: str) -> None:
            path = paths.web_root / name
            try:
                payload = path.read_bytes()
            except OSError:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'")
            self.end_headers()
            self.wfile.write(payload)

        def _authorized_action(self) -> bool:
            expected_origin = f"http://{LOCAL_DASHBOARD_HOST}:{port}"
            return (
                self.headers.get("Origin") == expected_origin
                and self.headers.get("X-TokenFleet-Action") == "1"
                and secrets.compare_digest(
                    self.headers.get(ACTION_TOKEN_HEADER, ""), action_token
                )
            )

        def _valid_host(self) -> bool:
            return self.headers.get("Host") == f"{LOCAL_DASHBOARD_HOST}:{port}"

        def do_GET(self) -> None:  # noqa: N802
            if not self._valid_host():
                self._send_json(421, {"error": "本机页面 Host 无效"})
                return
            if self.path == "/health":
                challenge = self.headers.get(HEALTH_CHALLENGE_HEADER, "")
                if re.fullmatch(r"[A-Za-z0-9_-]{32,128}", challenge) is None:
                    self._send_json(403, {"error": "本机服务挑战无效"})
                    return
                proof = hmac.new(
                    action_token.encode("ascii"),
                    challenge.encode("ascii"),
                    hashlib.sha256,
                ).hexdigest()
                self._send_json(200, {"ok": True, "proof": proof})
            elif self.path in ("/api/local", "/api/data"):
                try:
                    self._send_json(200, dashboard_data(
                        paths, client_factory(paths), include_rank=self.path == "/api/data"
                    ))
                except RuntimeError:
                    self._send_json(503, {"error": "本机统计暂时不可用"})
            elif self.path == "/api/rank":
                try:
                    client = client_factory(paths)
                    error = _identity_error(client)
                    rank = None
                    if not error:
                        rank, error = _rank_for_dashboard(paths, client)
                    self._send_json(200, {"rank": rank, "rank_error": error})
                except RuntimeError:
                    self._send_json(503, {"error": "暂时无法读取社群名次"})
            elif self.path in ("/", "/index.html"):
                self._send_asset("index.html", "text/html; charset=utf-8")
            elif self.path == "/app.js":
                self._send_asset("app.js", "text/javascript; charset=utf-8")
            elif self.path == "/styles.css":
                self._send_asset("styles.css", "text/css; charset=utf-8")
            else:
                self.send_error(404)

        def do_POST(self) -> None:  # noqa: N802
            global _upgrade_process
            if not self._valid_host():
                self._send_json(421, {"error": "本机页面 Host 无效"})
                return
            if not self._authorized_action():
                self._send_json(403, {"error": "授权已失效，请从桌面快捷方式重新打开"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self._send_json(400, {"error": "请求长度无效"})
                return
            if length < 0:
                self._send_json(400, {"error": "请求长度无效"})
                return
            if self.path == "/api/version":
                if length != 2 or self.rfile.read(length) != b"{}":
                    self._send_json(400, {"error":"版本请求无效"})
                    return
                try:
                    self._send_json(200, client_factory(paths).source_release())
                except (OSError, RuntimeError, ValueError):
                    self._send_json(503, {"error":"版本检查暂不可用，请稍后重试"})
                return
            if self.path == "/api/upgrade":
                if not 2 <= length <= 256:
                    self._send_json(400, {"error":"版本请求无效"})
                    return
                if not _ACTION_LOCK.acquire(blocking=False):
                    self._send_json(409, {"error":"正在核对版本"})
                    return
                try:
                    if _upgrading():
                        self._send_json(409, {"error":"已有升级在运行，请稍候"})
                        return
                    request = json.loads(self.rfile.read(length))
                    client = client_factory(paths)
                    release = client.source_release()
                    expected = {"version": release["version"], "commit": release["commit"]}
                    if (request != expected or not release["available"] or os.name != "nt"
                            or not paths.install_marker.is_file()):
                        self._send_json(409, {"error":"请重新核对版本，等待同步结束"})
                        return
                    helper = Path(__file__).resolve().with_name("source_upgrade.py")
                    # The child obtains the cross-process lock before network or
                    # install work. Keep the handle throughout the startup gap.
                    with operation_lock(paths.data):
                        pass
                    _upgrade_process = subprocess.Popen([sys.executable, "-I", "-B", str(helper), "--origin", client.community_origin,
                                      "--version", release["version"], "--current", release["current"],
                                      "--commit", release["commit"]], cwd=paths.root,
                                     creationflags=subprocess.CREATE_NEW_CONSOLE, close_fds=True)
                    self._send_json(202, {"started":True})
                except OperationBusy:
                    self._send_json(409, {"error":"正在同步或升级，请稍候"})
                except (OSError, RuntimeError, ValueError):
                    self._send_json(503, {"error":"版本检查暂不可用，请稍后重试"})
                finally:
                    _ACTION_LOCK.release()
                return
            if self.path in ("/api/personal", "/api/sync"):
                if length != 2 or self.rfile.read(length) != b"{}":
                    self._send_json(400, {"error": "请求字段无效"})
                    return
                if self.path == "/api/personal":
                    try:
                        self._send_json(200, client_factory(paths).personal_overview())
                    except (RuntimeError, OSError):
                        self._send_json(503, {"error":"个人统计暂不可用，请检查设备连接与服务端版本"})
                    return
                if not _ACTION_LOCK.acquire(blocking=False):
                    self._send_json(409, {"error":"正在同步，请稍候"})
                    return
                try:
                    if _upgrading():
                        self._send_json(409, {"error":"升级期间请稍后同步"})
                        return
                    with operation_lock(paths.data):
                        result = client_factory(paths).sync()
                    self._send_json(200, {"acknowledged":result.buckets, "omitted":result.omitted})
                except OperationBusy:
                    self._send_json(409, {"error":"正在同步或升级，请稍候"})
                except AllRejected:
                    self._send_json(422, {"error":"服务器没有确认任何记录，上次成功时间未更新"})
                except (RuntimeError, OSError):
                    self._send_json(503, {"error":"未完成同步，请检查网络和设备连接"})
                finally:
                    _ACTION_LOCK.release()
                return
            if self.path == "/api/annual":
                if length != 2 or self.rfile.read(length) != b"{}":
                    self._send_json(400, {"error": "请求字段无效"})
                    return
                try:
                    if not webbrowser.open(client_factory(paths).annual_url(), new=2):
                        raise RuntimeError()
                except (OSError, RuntimeError, webbrowser.Error):
                    self._send_json(400, {"error": "请检查设备连接、公开状态和年度记录，或从公开榜点昵称查看年度报告"})
                    return
                self._send_json(200, {"opened": True})
                return
            if self.path == "/api/devices/add-code":
                if length != 2 or self.rfile.read(length) != b"{}":
                    self._send_json(400, {"error": "请求字段无效"})
                    return
                try:
                    code = client_factory(paths).additional_device_code()
                except RuntimeError:
                    self._send_json(400, {"error": "无法生成设备码，请检查本机连接状态"})
                    return
                self._send_json(201, code)
                return
            if self.path == "/api/settings/experimental":
                if length > 1024:
                    self._send_json(413, {"error": "请求过大"})
                    return
                try:
                    value = json.loads(self.rfile.read(length))
                except (UnicodeError, json.JSONDecodeError):
                    self._send_json(400, {"error": "请求格式无效"})
                    return
                if not isinstance(value, dict) or set(value) != {"enabled"} or type(value["enabled"]) is not bool:
                    self._send_json(400, {"error": "请求字段无效"})
                    return
                try:
                    SettingsStore(paths.settings).set_experimental_sources(value["enabled"])
                except RuntimeError:
                    self._send_json(500, {"error": "实验来源开关无法保存"})
                    return
                self._send_json(200, {"enabled": value["enabled"]})
                return
            if self.path == "/api/cursor/import":
                if length <= 0 or length > MAX_CURSOR_CSV_BYTES:
                    self._send_json(413, {"error": "Cursor CSV 必须小于 10 MiB"})
                    return
                payload = self.rfile.read(length)
                temporary_name: str | None = None
                try:
                    with tempfile.NamedTemporaryFile(suffix=".csv", delete=False) as handle:
                        temporary_name = handle.name
                        handle.write(payload)
                    summary = import_cursor_csv(Path(temporary_name), paths.cursor_usage)
                    self._send_json(200, summary)
                except RuntimeError as exc:
                    self._send_json(400, {"error": str(exc)})
                finally:
                    if temporary_name:
                        try:
                            Path(temporary_name).unlink(missing_ok=True)
                        except OSError:
                            pass
                return
            self.send_error(404)

        def do_DELETE(self) -> None:  # noqa: N802
            if not self._valid_host():
                self._send_json(421, {"error": "本机页面 Host 无效"})
                return
            if self.path != "/api/cursor/import":
                self.send_error(404)
                return
            if not self._authorized_action():
                self._send_json(403, {"error": "授权已失效，请从桌面快捷方式重新打开"})
                return
            try:
                removed = remove_cursor_import(paths.cursor_usage)
            except RuntimeError as exc:
                self._send_json(500, {"error": str(exc)})
                return
            self._send_json(200, {"removed": removed})

    return Handler


def create_dashboard_server(
    paths: ClientPaths,
    *,
    host: str = LOCAL_DASHBOARD_HOST,
    port: int = LOCAL_DASHBOARD_PORT,
    client_factory: Callable[[ClientPaths], TokenFleetClient] = _client_for_paths,
) -> ThreadingHTTPServer:
    if host != LOCAL_DASHBOARD_HOST:
        raise RuntimeError("TokenFleet local page may only bind to 127.0.0.1")
    handler = dashboard_handler_class(
        paths,
        port=port,
        client_factory=client_factory,
        action_token=ensure_action_token(paths),
    )
    return _ExclusiveThreadingHTTPServer((host, port), handler)


def serve_dashboard(paths: ClientPaths) -> None:
    server = create_dashboard_server(paths)
    pid_path = paths.data / "local-dashboard.pid"
    pid_path.parent.mkdir(parents=True, exist_ok=True)
    atomic_write(pid_path, f"{os.getpid()}\n".encode("ascii"))
    try:
        server.serve_forever(poll_interval=0.25)
    finally:
        server.server_close()
        try:
            pid_path.unlink(missing_ok=True)
        except OSError:
            pass


def _is_dashboard_running(action_token: str) -> bool:
    challenge = secrets.token_urlsafe(24)
    request = urllib.request.Request(
        f"http://{LOCAL_DASHBOARD_HOST}:{LOCAL_DASHBOARD_PORT}/health",
        headers={HEALTH_CHALLENGE_HEADER: challenge},
    )
    try:
        with urllib.request.urlopen(
            request,
            timeout=0.4,
        ) as response:
            value = json.loads(response.read(4096))
            expected = hmac.new(
                action_token.encode("ascii"),
                challenge.encode("ascii"),
                hashlib.sha256,
            ).hexdigest()
            return response.status == 200 and value == {"ok": True, "proof": expected}
    except (OSError, ValueError, urllib.error.URLError, json.JSONDecodeError):
        return False


def ensure_dashboard_running(entrypoint: Path, paths: ClientPaths) -> None:
    action_token = ensure_action_token(paths)
    if _is_dashboard_running(action_token):
        return
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    try:
        subprocess.Popen(
            [sys.executable, os.fspath(entrypoint), "_serve"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=flags,
            close_fds=True,
        )
    except OSError as exc:
        raise RuntimeError("TokenFleet local page could not start") from exc
    for _ in range(40):
        if _is_dashboard_running(action_token):
            return
        time.sleep(0.1)
    raise RuntimeError("TokenFleet local page could not start")


def open_dashboard(entrypoint: Path, paths: ClientPaths) -> None:
    ensure_dashboard_running(entrypoint, paths)
    if not webbrowser.open(dashboard_url(ensure_action_token(paths)), new=2):
        raise RuntimeError("系统未能打开默认浏览器")
