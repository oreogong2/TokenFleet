from __future__ import annotations

import json
import os
import stat
import subprocess
import tempfile
import unittest
from contextlib import ExitStack
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from tokenfleet import collectors


class ProfileBoundaryTests(unittest.TestCase):
    def test_reparse_attribute_alone_prevents_descent(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            redirected = root / "redirected"
            redirected.mkdir()
            (redirected / "foreign.jsonl").touch()
            (root / "local.jsonl").touch()
            lstat = Path.lstat

            def inspect(path: Path):
                if path == redirected:
                    return SimpleNamespace(st_mode=stat.S_IFDIR,
                                           st_file_attributes=stat.FILE_ATTRIBUTE_REPARSE_POINT)
                self.assertNotIn(redirected, path.parents)
                return lstat(path)

            with mock.patch.object(Path, "lstat", inspect):
                self.assertEqual(list(collectors._profile_files(root, "*.jsonl", True)), [root / "local.jsonl"])

    def test_extra_profiles_prune_redirected_logs_and_archives(self) -> None:
        with tempfile.TemporaryDirectory() as temp, ExitStack() as links:
            base = Path(temp).resolve()
            home = base / "home"
            outside = base / "outside"
            sessions = home / "work/sessions"
            projects = home / "work/projects"
            for directory in (outside, sessions, projects):
                directory.mkdir(parents=True)

            def assistant(directory: Path, tokens: int) -> None:
                row = {"type": "assistant", "timestamp": datetime.now(timezone.utc).isoformat(),
                       "message": {"id": directory.name, "model": "test", "usage": {"input_tokens": tokens}}}
                (directory / "chat.jsonl").write_text(json.dumps(row) + "\n", encoding="utf-8")

            assistant(projects, 12)
            assistant(outside, 99)
            (outside / "foreign.jsonl.zst").touch()
            (sessions / "local.jsonl").touch()
            (sessions / "local.jsonl.zst").touch()
            for link in (sessions / "nested", projects / "nested", home / "work/archived_sessions"):
                if os.name == "nt":
                    # Use only fixture-relative arguments. /J needs no symlink privilege.
                    subprocess.run(["cmd.exe", "/d", "/c", "mklink", "/J",
                                    str(link.relative_to(base)), "outside"],
                                   cwd=base, check=True, capture_output=True)
                    links.callback(link.rmdir)
                else:
                    link.symlink_to(outside, target_is_directory=True)
                    links.callback(link.unlink)
                self.assertTrue((link / "chat.jsonl").is_file())

            env = {"CODEX_HOME": str(home / "work"), "CLAUDE_CONFIG_DIR": str(home / "work")}
            with mock.patch.dict(os.environ, env, clear=True), mock.patch.object(
                collectors, "_collect_codex", wraps=collectors._collect_codex
            ) as scan:
                result = collectors.collect_usage(home, include_experimental=True)
            self.assertEqual(result.total_tokens, 12)
            self.assertEqual(scan.call_args.args[0], [sessions / "local.jsonl"])
            self.assertCountEqual(scan.call_args.kwargs["history_paths"],
                                  [sessions / "local.jsonl", sessions / "local.jsonl.zst"])
