import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
from types import SimpleNamespace

from test_local_dashboard import _request
from tokenfleet.local_dashboard import dashboard_handler_class
from tokenfleet.source_upgrade import check_pin, checkout, install, operation_lock, OperationBusy


class DashboardTests(unittest.TestCase):
    def test_actions_require_local_origin_and_action_token(self):
        client = Mock()
        client.personal_overview.return_value = {"devices": [{"label":"Mac 1"}]}
        client.sync.return_value = SimpleNamespace(buckets=3, omitted=0)
        client.source_release.return_value = {"current":"0.1.0-beta.18","version":"0.1.0-beta.19","commit":"a"*40,"available":True}
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        paths = SimpleNamespace(root=root, data=root / "data", install_marker=root / ".installed")
        paths.install_marker.touch()
        handler = dashboard_handler_class(paths, port=8643, action_token="x"*43, client_factory=lambda p:client)
        def request(path, auth, body=b"{}"):
            headers = ("POST /api/" + path + " HTTP/1.1\r\nHost: 127.0.0.1:8643\r\n"
                       "Origin: http://127.0.0.1:8643\r\nX-TokenFleet-Action: 1\r\nX-TokenFleet-Token: " +
                       auth + "\r\nContent-Length: " + str(len(body)) + "\r\n\r\n")
            return _request(handler, headers.encode()+body)
        for key in ("personal","sync","version","upgrade"):
            self.assertEqual(request(key,"wrong")[0],403)
        client.sync.assert_not_called()
        client.personal_overview.assert_not_called()
        self.assertEqual(request("sync","x"*43)[0],200)
        self.assertEqual(request("sync","x"*43,b'{"extra":true}')[0],400)
        self.assertEqual(client.sync.call_count,1)
        status, response = request("personal","x"*43)
        self.assertEqual(status,200)
        self.assertIn(b"no-store",response)
        self.assertIn(b"Mac 1",response)
        self.assertEqual(request("upgrade","x"*43)[0],409)
        from tokenfleet import local_dashboard as dash
        from tokenfleet.source_upgrade import operation_lock
        with dash._ACTION_LOCK:
            self.assertEqual(request("version","x"*43)[0],200)
            self.assertEqual(request("sync","x"*43)[0],409)
        pin = json.dumps({"version":"0.1.0-beta.19","commit":"a"*40}).encode()
        client.community_origin = "https://community.example"
        with (patch.object(dash,"os", SimpleNamespace(name="nt")),
              patch.object(dash,"_upgrade_process",None),
              patch.object(dash,"subprocess") as child):
            with operation_lock(paths.data):
                self.assertEqual(request("sync","x"*43)[0],409)
                self.assertEqual(request("upgrade","x"*43,pin)[0],409)
            child.Popen.return_value.poll.return_value = None
            self.assertEqual(request("upgrade","x"*43,pin)[0],202)
            self.assertEqual(request("upgrade","x"*43,pin)[0],409)
            self.assertEqual(request("sync","x"*43)[0],409)
            self.assertEqual(child.Popen.call_count,1)
            child.Popen.return_value.poll.return_value = 1
            self.assertEqual(request("sync","x"*43)[0],200)
            self.assertEqual(request("upgrade","x"*43,pin)[0],202)

    def test_helper_holds_lock_by_account_for_entire_install(self):
        from tokenfleet import source_upgrade
        import os
        pin = {"version":"0.1.0-beta.19","commit":"a"*40,"current":"0.1.0-beta.18"}
        with tempfile.TemporaryDirectory() as root:
            def running(data, origin, parent, stable):
                with self.assertRaises(OperationBusy):
                    with operation_lock(stable / "data"):
                        self.fail("a concurrent sync started")
                raise ValueError("simulated failed install")
            with (patch.object(source_upgrade.sys,"platform","win32" if os.name == "nt" else "darwin"), patch.object(Path,"home",return_value=Path(root)), patch.dict(os.environ,{"LOCALAPPDATA":root}),
                  patch.object(source_upgrade,"_install_locked",side_effect=running) as stage):
                with self.assertRaisesRegex(ValueError,"simulated"):
                    install(pin, "https://community.example", 1)
                with operation_lock(stage.call_args.args[-1] / "data"):
                    pass

    def test_manifest_order_and_downgrade_guard(self):
        pin = {"version":"0.1.0-beta.19","commit":"a"*40}
        self.assertTrue(check_pin(pin,"0.1.0-beta.9")["available"])
        self.assertFalse(check_pin(pin,"0.1.0-beta.19")["available"])
        self.assertFalse(check_pin(pin,"0.1.0-beta.21")["available"])
        with self.assertRaises(ValueError):
            check_pin(dict(pin,commit="abc"),"0.1.0-beta.9")
        with self.assertRaises(ValueError):
            install(dict(pin,current="0.1.0-beta.20"), "https://community.example", 1)

    def test_unverified_release_never_executes_installer(self):
        pin = {"version":"0.1.0-beta.19","commit":"a"*40,"current":"0.1.0-beta.18"}
        import os
        with (tempfile.TemporaryDirectory() as tmp, patch.object(Path, "home",return_value=Path(tmp)),
              patch("sys.platform", "win32" if os.name == "nt" else "darwin"),
              patch.dict("os.environ", {"LOCALAPPDATA":tmp}),
              patch("subprocess.check_output",side_effect=["","b"*40]), patch("subprocess.run") as execute):
            with self.assertRaises(ValueError):
                install(pin, "https://community.example", 1)
            execute.assert_not_called()
        with tempfile.TemporaryDirectory() as root, patch("subprocess.check_output") as git:
            path = Path(root)
            (path/"config").mkdir()
            (path/"config/release_identity.json").write_text(json.dumps({"release_version":pin["version"]}))
            git.side_effect=["",pin["commit"],"",pin["commit"],""]
            checkout(path, pin)
            self.assertIn("https://github.com/oreogong2/TokenFleet.git",git.call_args_list[0].args[0])
            clone = git.call_args_list[0].args[0]
            self.assertIn("--single-branch", clone)
            self.assertIn("--no-tags", clone)
            self.assertNotIn("--depth", clone)
            self.assertEqual(clone[clone.index("--branch")+1], "v"+pin["version"])
            self.assertIn(pin["commit"],git.call_args_list[2].args[0])
