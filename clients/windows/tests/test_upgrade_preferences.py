"""No scheduler mutation on upgrade, including stale credentials and failed lookups."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, Mock, patch

import tokenfleet_cli as cli
from tokenfleet import scheduler
from tokenfleet.installation import InstallationConfigError, validate_install_request


class TestPreferences(unittest.TestCase):
    def test_upgrade_never_installs_or_replaces_startup(self):
        for expected, registered, enabled in [
            ("task", True, False), ("paused", True, True), ("unknown", True, True),
            ("manual", False, False), ("login", False, True),
        ]:
            with (self.subTest(mode=expected),
                  patch.object(scheduler, "is_registered", return_value=registered),
                  patch.object(scheduler, "_task_mode", return_value=expected),
                  patch.object(scheduler, "register") as register,
                  patch.object(scheduler, "fallback_enabled", return_value=enabled),
                  patch.object(scheduler, "_run_value", return_value=None) as registry):
                self.assertEqual(scheduler.ensure_schedule(Path("app"), upgrade=True), expected)
                register.assert_not_called()
                for call in registry.call_args_list:
                    self.assertEqual((call.args, call.kwargs), ((), {}))

    def test_refresh_only_resumes_confirmed_login(self):
        paths = Mock()
        with tempfile.TemporaryDirectory() as directory, patch.object(cli, "launch_worker") as worker:
            paths.root = Path(directory).resolve()
            script = paths.root / "app/tokenfleet_cli.py"
            for mode in ("paused", "manual", "unknown", "task", "login"):
                with patch.object(cli, "__file__", str(script)), patch.object(cli, "ensure_schedule", return_value=mode):
                    self.assertEqual(cli._refresh_schedule(None, paths), 0)
                    self.assertEqual(worker.call_count, int(mode == "login"))

    def test_disabled_login_and_unknown_registry_are_never_started(self):
        with (patch.object(scheduler, "is_registered", return_value=False),
              patch.object(scheduler, "_worker_command", return_value=["pythonw", "app", "_worker"]),
              patch.object(scheduler, "_run_value", return_value="pythonw app _worker") as registry,
              patch.object(scheduler, "_login_approved", return_value=False) as approval):
            self.assertEqual(scheduler.ensure_schedule(Path("app"), upgrade=True), "paused")
            approval.side_effect = scheduler.SchedulerError()
            self.assertEqual(scheduler.ensure_schedule(Path("app"), upgrade=True), "unknown")
            self.assertTrue(all(not c.args and not c.kwargs for c in registry.call_args_list))

    def test_effective_task_status_does_not_depend_on_display_language(self):
        for enabled, trigger, result in (("false","true","paused"), ("true","false","paused"),
                                         ("true","true","task"), ("x","true","unknown")):
            xml = scheduler.task_xml(Path("example.py")).replace("<Enabled>true</Enabled>",
                f"<Enabled>{trigger}</Enabled>", 2).replace("<Enabled>true</Enabled></Settings>",
                                                            f"<Enabled>{enabled}</Enabled></Settings>")
            for encoding in ("utf-16", "utf-8"):
                with patch.object(subprocess, "run", return_value=Mock(stdout=xml.encode(encoding))):
                    self.assertEqual(scheduler._task_mode(), result)
        with patch.object(subprocess, "run", side_effect=OSError()):
            self.assertEqual(scheduler._task_mode(), "unknown")

    def test_worker_cannot_upload_when_disabled_while_acquiring_lease(self):
        with (tempfile.TemporaryDirectory() as temp, patch.dict(sys.modules, {"msvcrt": Mock()}),
              patch.object(scheduler, "is_registered", return_value=False),
              patch.object(scheduler, "fallback_enabled", side_effect=[True, False])):
            sync = Mock()
            self.assertEqual(scheduler.run_worker(Path("test"), Path(temp), sync), 0)
            sync.assert_not_called()

    def test_startup_override_unknown_or_disabled(self):
        registry = MagicMock()
        registry.REG_BINARY = 3
        with (patch.dict(sys.modules, {"winreg": registry}),
              patch.object(scheduler.os, "name", "nt")):
            for state, expected in [(2, True), (3, False), (6, True), (7, False)]:
                registry.QueryValueEx.return_value = (state.to_bytes(12, "little"), 3)
                self.assertEqual(scheduler._login_approved(), expected)
            for value in (b"", bytes(12), b"bad"):
                registry.QueryValueEx.return_value = (value, 3)
                with self.assertRaises(scheduler.SchedulerError):
                    scheduler._login_approved()
            registry.QueryValueEx.side_effect = PermissionError()
            with self.assertRaises(scheduler.SchedulerError):
                scheduler._login_approved()

    def test_upgrade_version_guard(self):
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp)
            (app / "tokenfleet").mkdir()
            def check(version):
                (app / "tokenfleet/constants.py").write_text(f'APP_VERSION = "{version}"\n', encoding="ascii")
                return validate_install_request("https://community.example", config_path=app / "config",
                                                digest_path=app / "digest", credential_path=app / "credential")
            for version in ("0.1.0", "0.1.0-beta.9", "0.1.0-beta.19", "0.1.0-beta.20"):
                self.assertEqual(check(version), "https://community.example")
            for version in ("0.1.0-beta.999999", "unknown"):
                with self.assertRaises(InstallationConfigError):
                    check(version)
