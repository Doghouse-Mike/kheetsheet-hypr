"""The panel's session.py against the real D-Bus service, on a private bus.

Run: XDG_RUNTIME_DIR=$(mktemp -d) dbus-run-session -- python3 -m unittest discover -s tests -v
The separate runtime dir keeps bus-activated services away from your real session.
Only the focused-app lookup and the actions themselves are stubbed.
"""
import json
import os
import subprocess
import sys
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

DAEMON = r"""
import json, sys
sys.path.insert(0, sys.argv[1])
import kheetsheet_hyprd.__main__ as d
log = lambda *a: print(json.dumps(a), flush=True)
d.ensure_accessibility_enabled = lambda: True
d.get_active_window = lambda: (4242, "test.app")
d.shortcuts_for_pid = lambda pid, app: ("Test", [("File", "New", "Ctrl+N", "acc-0"), ("File", "Open", "Ctrl+O", "acc-1")])
d.invoke_shortcut = lambda acc: log("invoke", acc) or True
d.synthetic_input_available = lambda: True
d.focus_window = lambda pid: log("focus", pid) or True
d.window_snapshot = lambda: set()
d.has_dialog_descendant = lambda pid, app: False
d.send_key_combo = lambda mods, key: log("keys", key) or True
d.main()
"""


class SessionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import dbus
        cls.bus = dbus.SessionBus()
        if cls.bus.name_has_owner("com.kheetsheet.HyprDaemon"):
            raise unittest.SkipTest("a real daemon is on this bus - use dbus-run-session")
        cls.daemon = subprocess.Popen([sys.executable, "-c", DAEMON, os.path.join(ROOT, "daemon")],
                                      stdout=subprocess.PIPE, text=True)
        for _ in range(100):
            if cls.bus.name_has_owner("com.kheetsheet.HyprDaemon"):
                return
            time.sleep(0.05)
        cls.daemon.kill()
        raise RuntimeError("daemon did not start")

    @classmethod
    def tearDownClass(cls):
        cls.daemon.kill()
        cls.daemon.communicate()

    def session(self):
        p = subprocess.Popen([sys.executable, "-I", os.path.join(ROOT, "session.py")],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        return p, json.loads(p.stdout.readline())

    def test_invoke_runs_the_chosen_shortcut(self):
        p, listing = self.session()
        self.assertEqual([i["label"] for i in listing["items"]], ["New", "Open"])
        self.assertNotIn("token", listing)
        out, _ = p.communicate("invoke 1\n", timeout=10)
        self.assertEqual(json.loads(out), {"ok": True})
        self.assertEqual(json.loads(self.daemon.stdout.readline()), ["invoke", "acc-1"])

    def test_native_overlay_is_reached(self):
        p, _ = self.session()
        out, _ = p.communicate("native\n", timeout=10)
        self.assertEqual(json.loads(out)["error_code"], "no_native_overlay")
        self.assertEqual(json.loads(self.daemon.stdout.readline()), ["focus", 4242])
        self.assertEqual(json.loads(self.daemon.stdout.readline()), ["keys", "slash"])

    def test_closing_stdin_ends_the_session(self):
        p, _ = self.session()
        out, _ = p.communicate("", timeout=10)
        self.assertEqual((p.returncode, out), (0, ""))

    def test_bad_commands_do_nothing(self):
        for command in ("invoke -1\n", "invoke x\n", "other\n"):
            p, _ = self.session()
            out, _ = p.communicate(command, timeout=10)
            self.assertEqual((p.returncode, out), (2, ""))

    def test_a_token_is_refused_from_another_connection(self):
        import dbus
        iface = "com.kheetsheet.HyprDaemon"
        one, two = (dbus.Interface(dbus.bus.BusConnection(dbus.bus.BusConnection.TYPE_SESSION)
                                   .get_object(iface, "/KheetSheet", introspect=False), iface) for _ in range(2))
        token = json.loads(one.GetShortcuts())["token"]
        self.assertFalse(two.InvokeShortcut(token, dbus.Int32(0)))


if __name__ == "__main__":
    unittest.main()
