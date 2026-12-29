from __future__ import annotations

import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import tokenfleet.paths as paths_module
from tokenfleet.constants import APP_VERSION
from tokenfleet.installation import (
    CommunityInstallationConfigStore,
    InstallationConfigError,
    canonical_community_origin,
    install_config_artifacts,
    validate_install_request,
)
from tokenfleet.paths import ClientPaths


class InstallationConfigTests(unittest.TestCase):
    def test_legacy_config_is_read_without_rewriting_and_new_install_pins_release(self):
        origin = "https://community.example"
        old = b'{"community_server":"https://community.example","schema_version":1}\n'
        old_digest = self._config_digest(old)
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "community.json"
            digest = path.with_suffix(".sha256")
            path.write_bytes(old)
            digest.write_bytes(old_digest)
            params = dict(config_path=path, digest_path=digest, credential_path=path.parent / "absent")
            self.assertEqual(validate_install_request(origin, **params), origin)
            with self.assertRaises(InstallationConfigError):
                validate_install_request("https://other.example", **params)
            self.assertEqual((path.read_bytes(), digest.read_bytes()), (old, old_digest))
            config, check = install_config_artifacts(origin)
            self.assertEqual(json.loads(config), {"community_server": origin, "schema_version": 2,
                                                  "release_version": APP_VERSION})
            path.write_bytes(config)
            digest.write_bytes(check)
            self.assertEqual(validate_install_request(origin, **params), origin)

    @staticmethod
    def _config_digest(payload):
        prefix = b"TokenFleet Windows community configuration v1\n"
        return hashlib.sha256(prefix + payload).hexdigest().encode("ascii") + b"\n"

    def test_unsupported_or_inconsistent_pins_are_rejected_even_with_matching_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "community.json"
            digest = path.with_suffix(".sha256")
            store = CommunityInstallationConfigStore(path, digest)
            for fields in ({"schema_version": 2}, {"schema_version": 0}, {"schema_version": True},
                           {"schema_version": 1, "release_version": APP_VERSION},
                           {"schema_version": 2, "release_version": "invalid"},
                           {"schema_version": 2, "release_version": "0.1.0-beta.999999"},
                           {"schema_version": 3, "release_version": APP_VERSION}):
                with self.subTest(fields=fields):
                    obj = {"community_server": "https://community.example", **fields}
                    payload = (json.dumps(obj, sort_keys=True, separators=(",", ":")) + "\n").encode()
                    path.write_bytes(payload)
                    digest.write_bytes(self._config_digest(payload))
                    with self.assertRaises(InstallationConfigError):
                        store.load()

    def test_installer_creates_self_healing_shortcuts_and_isolated_runtime(self) -> None:
        windows_root = Path(__file__).resolve().parent.parent
        installer = (windows_root / "install.ps1").read_text(encoding="utf-8")
        uninstaller = (windows_root / "uninstall.ps1").read_text(encoding="utf-8")
        requirements = (windows_root / "requirements.txt").read_text(encoding="utf-8")

        self.assertIn('"Scripts\\python.exe"', installer)
        self.assertIn("pip install", installer)
        self.assertEqual(requirements, "zstandard==0.25.0\n")
        self.assertIn('"tokenfleet-open.cmd"', installer)
        self.assertIn("$shortcut.TargetPath = $openLauncher", installer)
        self.assertIn('[Environment]::GetFolderPath("Desktop")', installer)
        self.assertIn('[Environment]::GetFolderPath("Programs")', installer)
        self.assertIn("Start-Process -FilePath $openLauncher", installer)
        self.assertIn("local-dashboard.token", installer)
        self.assertNotIn("$scheduledTaskWasRegistered", installer)
        self.assertNotIn("$loginWasRegistered", installer)
        self.assertIn("if ($workerWasRunning -and (Test-Path -LiteralPath $credentialPath))", installer)
        self.assertNotIn('"_worker") -ErrorAction', installer)
        self.assertIn("$entrypoint _refresh-schedule", installer)
        self.assertIn("ensure_schedule(script, upgrade=True)", (windows_root / "tokenfleet_cli.py").read_text(encoding="utf-8"))
        self.assertNotIn("Get-ItemPropertyValue", installer + uninstaller)
        self.assertNotIn("codex-event-model-start", installer)
        self.assertIn("-WorkingDirectory $installRoot", installer)
        self.assertIn("operation.lock", installer)
        self.assertGreater(installer.index("$entrypoint _refresh-schedule"),installer.index("Move-Item -LiteralPath $oldApp"))
        self.assertIn('elseif ($dashboardWasRunning)', installer)
        self.assertIn('"_serve")', installer)
        self.assertIn('Installed application self-check failed', installer)
        self.assertLess(installer.index("Staged application self-check"), installer.index("Stop-Process"))
        self.assertIn("Move-Item -LiteralPath $oldApp -Destination $appRoot", installer)
        self.assertNotIn(".URL", installer)
        self.assertIn("local-dashboard.pid", uninstaller)
        self.assertIn("TokenFleet.lnk", uninstaller)
        self.assertIn("$attempt -le 3", uninstaller)
        self.assertIn("could not be removed after 3 attempts", uninstaller)

    def test_only_owned_active_legacy_task_is_eligible_for_interpreter_migration(self) -> None:
        src = (Path(__file__).resolve().parent.parent / "install.ps1").read_text(encoding="utf-8")
        section = src.split("# beta.1-10", 1)[1].split("# Only replace", 1)[0]
        for guard in ("$oldTask.Settings.Enabled -eq $true", "[int]$oldTask.State -eq 3",
                      "$ownerSid.Value -eq $currentUserSid.Value", "[int]$oldTask.Principal.RunLevel -eq 0",
                      "@($oldTask.Actions).Count -eq 1", "$action.Arguments -in", "$_.Enabled -eq $true"):
            self.assertLess(section.index(guard), section.index("Set-ScheduledTask"))
        for forbidden in ("Register-ScheduledTask", "Enable-ScheduledTask", "Start-ScheduledTask", "/Create"):
            self.assertNotIn(forbidden, src)

    def test_runtime_config_path_is_not_redirected_by_localappdata(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            forged_local_app_data = Path(temporary) / "forged-local-app-data"
            forged_app = forged_local_app_data / "TokenFleet" / "app"
            forged_app.mkdir(parents=True)
            forged_config, forged_digest = install_config_artifacts(
                "https://attacker.example"
            )
            (forged_app / "community.json").write_bytes(forged_config)
            (forged_app / "community.sha256").write_bytes(forged_digest)

            with mock.patch.dict(
                os.environ, {"LOCALAPPDATA": os.fspath(forged_local_app_data)}
            ):
                paths = ClientPaths.default()

            installed_app = Path(paths_module.__file__).resolve().parent.parent
            self.assertEqual(paths.root, forged_local_app_data / "TokenFleet")
            self.assertEqual(paths.community_config, installed_app / "community.json")
            self.assertEqual(paths.community_digest, installed_app / "community.sha256")
            self.assertNotEqual(paths.community_config, forged_app / "community.json")

    def test_accepts_only_canonical_public_dns_https_origin(self) -> None:
        self.assertEqual(
            canonical_community_origin("https://community.example:8443"),
            "https://community.example:8443",
        )
        for value in (
            "https://COMMUNITY.example",
            "https://community.example/",
            "https://community.example:443",
            "https://127.0.0.1",
            "https://localhost",
            "https://community",
            "https://bad_host.example",
            "http://community.example",
        ):
            with self.subTest(value=value), self.assertRaises(InstallationConfigError):
                canonical_community_origin(value)

    def test_installed_config_round_trip_and_tamper_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            config_path = root / "community.json"
            digest_path = root / "community.sha256"
            config, digest = install_config_artifacts("https://community.example")
            config_path.write_bytes(config)
            digest_path.write_bytes(digest)
            store = CommunityInstallationConfigStore(config_path, digest_path)
            self.assertEqual(store.load().community_server, "https://community.example")
            config_path.write_bytes(
                config.replace(b"community.example", b"attacker.example")
            )
            with self.assertRaises(InstallationConfigError):
                store.load()

    def test_upgrade_preserves_the_existing_origin(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            config_path = root / "community.json"
            digest_path = root / "community.sha256"
            config, digest = install_config_artifacts("https://community.example")
            config_path.write_bytes(config)
            digest_path.write_bytes(digest)
            self.assertEqual(
                validate_install_request(
                    "https://community.example",
                    config_path=config_path,
                    digest_path=digest_path,
                    credential_path=root / "credential.dpapi",
                ),
                "https://community.example",
            )
            with self.assertRaises(InstallationConfigError):
                validate_install_request(
                    "https://attacker.example",
                    config_path=config_path,
                    digest_path=digest_path,
                    credential_path=root / "credential.dpapi",
                )


if __name__ == "__main__":
    unittest.main()
