from __future__ import annotations

import io
import sys
import tempfile
import unittest
from argparse import Namespace
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

import tokenfleet_cli as cli
from tokenfleet import scheduler
from tokenfleet.collectors import UsageCounts, UsageRecord, _aggregate
from tokenfleet.protocol import ProtocolError, validate_bucket


class WindowsSyncTests(unittest.TestCase):
    def test_access_denied_still_syncs_and_starts_login_worker(self):
        client = Mock()
        client.credential_store.exists = True
        client.connect.return_value.device_public_id = "demo"
        stored = {}
        def registry(value=None, **kwargs):
            if value is not None:
                stored["command"] = value
            return stored.get("command")
        with (patch.object(cli, "_client", return_value=client),
              patch.object(cli.getpass, "getpass", return_value="fixture"),
              patch.object(scheduler, "_worker_command", return_value=["pythonw.exe","demo app.py","_worker"]),
              patch.object(scheduler, "_run_value", side_effect=registry),
              patch.object(scheduler, "is_registered", return_value=False),
              patch.object(scheduler, "register", side_effect=scheduler.SchedulerError("0x80070005")) as task,
              patch.object(cli, "launch_worker") as worker,
              redirect_stderr(io.StringIO()), redirect_stdout(io.StringIO())):
            self.assertEqual(cli._connect(Namespace(no_initial_sync=False), None), 0)
            self.assertEqual(cli._sync(Namespace(quiet=True), None), 0)
            self.assertEqual(scheduler.schedule_mode(Path("demo app.py")), "login")
            self.assertEqual(client.sync.call_count, 2)
            self.assertEqual(task.call_count, 1)
            self.assertEqual(worker.call_args.kwargs["delay"], 21600)
            self.assertEqual(stored["command"], 'pythonw.exe "demo app.py" _worker')

    def test_sync_does_not_recreate_missing_schedule(self):
        with (patch.object(cli, "_client") as create,
              patch.object(cli, "ensure_schedule") as schedule,
              redirect_stderr(io.StringIO()) as warning):
            self.assertEqual(cli._sync(Namespace(quiet=True), None), 0)
            create.return_value.sync.assert_called_once()
            schedule.assert_not_called()
            self.assertEqual(warning.getvalue(), "")

    def test_worker_login_retry_interval_single_instance_and_stop(self):
        now = [0]
        sync_times = []
        def tick(seconds):
            now[0] += seconds
        def sync():
            sync_times.append(now[0])
            if len(sync_times) == 1:
                raise RuntimeError("offline")
        locks = Mock()
        with (tempfile.TemporaryDirectory() as root,
              patch.dict(sys.modules, {"msvcrt": locks}),
              patch.object(scheduler, "is_registered", return_value=False),
              patch("time.time", side_effect=lambda: now[0]),
              patch("time.sleep", side_effect=tick),
              patch.object(scheduler, "fallback_enabled", side_effect=lambda _: len(sync_times) < 3)):
            scheduler.run_worker(Path("app"), Path(root), sync)
            self.assertEqual(sync_times, [0,60,21660])
            locks.locking.side_effect = PermissionError(13, "already locked")
            duplicate = Mock()
            with patch.object(scheduler, "fallback_enabled", side_effect=[True, False]):
                scheduler.run_worker(Path("app"), Path(root), duplicate)
            duplicate.assert_not_called()
            self.assertGreaterEqual(locks.locking.call_count, 2)

    def test_existing_task_survives_denied_upgrade_without_second_entry(self):
        with (patch.object(scheduler,"is_registered",return_value=True),
              patch.object(scheduler,"_task_mode",return_value="task"),
              patch.object(scheduler,"register",side_effect=scheduler.SchedulerError()),
              patch.object(scheduler,"_run_value",side_effect=scheduler.SchedulerError()) as run):
            self.assertEqual(scheduler.ensure_schedule(Path("app.py"),upgrade=True),"task")
            self.assertEqual(scheduler.schedule_mode(Path("app.py")),"task")
            run.assert_not_called()

    def test_worker_recovers_after_transient_registry_failure(self):
        with (patch.object(scheduler,"_run_value",return_value="c:/app/pythonw.exe app.py _worker"),
              patch.object(scheduler,"_worker_command",return_value=["C:/App/pythonw.exe","app.py","_worker"])):
            self.assertTrue(scheduler.fallback_enabled(Path("app.py")))
        with (tempfile.TemporaryDirectory() as root,patch.dict(sys.modules,{"msvcrt":Mock()}),
              patch("time.sleep") as sleep, patch.object(scheduler,"is_registered",return_value=False),
              patch.object(scheduler,"fallback_enabled",side_effect=[scheduler.SchedulerError(),True,True,False])):
            call = Mock()
            scheduler.run_worker(Path("app"),Path(root),call)
            sleep.assert_called_once_with(60)
            call.assert_called_once()

    def test_uninstall_removes_both_entries(self):
        paths = Mock()
        paths.install_marker.is_file.return_value = False
        with (patch.object(cli, "clear_fallback") as login, patch.object(cli, "unregister") as task,
              patch.object(cli, "CredentialStore"), patch.object(cli, "StateStore"), redirect_stdout(io.StringIO())):
            cli._uninstall(Namespace(yes=True), paths)
            login.assert_called_once()
            task.assert_called_once_with(ignore_missing=True)


class TimeOfUseTests(unittest.TestCase):
    def record(self, day, hour, model="deepseek-flash"):
        stamp = None if hour is None else datetime.fromisoformat(day).replace(hour=hour, tzinfo=timezone(timedelta(hours=8)))
        return UsageRecord(day, "Codex", model, UsageCounts(17, 2, 7), stamp)

    def test_mixed_peak_counts_no_timestamps_and_no_unknown_routes(self):
        rows = [self.record("2026-12-28", h) for h in [8,9,11,12,13,14,17,18]]
        item = _aggregate(rows)[0]
        self.assertEqual(item["deepseek_peak"], {"input_tokens":40, "output_tokens":8, "cache_read_tokens":28})
        self.assertEqual(item["input_tokens"], 80)
        self.assertNotIn("timestamp", item)
        for key in ["input_tokens","output_tokens","cache_read_tokens"]:
            with self.assertRaises(ProtocolError):
                validate_bucket(dict(item,deepseek_peak={**item["deepseek_peak"],key:item[key]+1}))
        self.assertNotIn("deepseek_peak", _aggregate(rows + [self.record("2026-12-28",None)])[0])
        for label in ["unknown","router/deepseek-flash","deepseek-v4.1-flash"]:
            self.assertNotIn("deepseek_peak", _aggregate([self.record("2026-12-28",10,label)])[0])

    def test_zero_marker_does_not_discard_real_peak(self):
        real = self.record("2026-12-28",10)
        zero = UsageRecord(real.day, real.tool, real.model, UsageCounts())
        self.assertEqual(_aggregate([real]), _aggregate([zero,real]))
        self.assertEqual(_aggregate([real]), _aggregate([real,zero]))
        self.assertEqual(_aggregate([zero])[0]["input_tokens"],0)

    def test_weekend_holiday_and_unverified_calendar(self):
        for day in ["2026-12-26", "2027-01-01","2027-02-08","2027-10-06"]:
            self.assertEqual(_aggregate([self.record(day,10)])[0]["deepseek_peak"]["input_tokens"], 0)
        for day in ["2026-12-25","2028-01-03"]:
            self.assertNotIn("deepseek_peak", _aggregate([self.record(day,10)])[0])

class AnnualEntryTests(unittest.TestCase):
    def test_annual_link_uses_fixed_origin_and_fragment(self):
        from tokenfleet.client import TokenFleetClient
        from types import SimpleNamespace
        client = Mock()
        client._credential_for_pinned_origin.return_value = SimpleNamespace(
            server_origin="https://community.example", device_id="fixture", device_secret="fixture")
        client.state_store.load.return_value.machine_fingerprint = None
        client._machine_request.side_effect = lambda call: call()
        client.transport.post_bytes.return_value = dict(public_id="member1",grant="a" * 43)
        url = TokenFleetClient.annual_url(client)
        self.assertEqual(url.split("#")[0], "https://community.example/rank")
        self.assertIn("#/rank/p/member1?period=year&share_grant=", url)
        client.transport.post_bytes.return_value = dict(public_id="../other",grant="a" * 43)
        with self.assertRaises(ProtocolError):
            TokenFleetClient.annual_url(client)

    def test_event_model_evidence_does_not_move_old_unknown_buckets(self):
        from tokenfleet.collectors import _scan_codex, _codex_records
        import json
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "fixture.jsonl"
            events = [dict(type="event_msg", timestamp=f"2026-12-{day}T02:00:00Z",
                           payload={"type":"token_count", "info":{"model":"deepseek-flash",
                           "last_token_usage":{"input_tokens":8,"output_tokens":2,
                                               "cached_input_tokens":0,"total_tokens":10}}})
                      for day in (27,28)]
            path.write_text("".join(json.dumps(row)+"\n" for row in events))
            scan = _scan_codex(path)
            self.assertEqual([e.model for e in scan.events], ["unknown", "unknown"])
            self.assertEqual([e.model_hint for e in scan.events], ["deepseek-flash"] * 2)
            rows, _, _ = _codex_records(scan,None)
            buckets = _aggregate(rows)
            self.assertEqual([b["model"] for b in buckets], ["unknown"] * 2)
            self.assertNotIn("deepseek-flash",json.dumps(buckets))
            self.assertEqual(sum(b["input_tokens"] for b in buckets),16)
