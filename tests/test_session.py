"""session.py and its helpers, with the accessibility tree and actions stubbed.

Run: python3 -m unittest discover -s tests -v
Nothing here touches the session bus, Hyprland or real apps.
"""
import json
import os
import resource
import stat
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from helper import accessibility, hypr

STUBBED = r"""
import json, sys
sys.path.insert(0, sys.argv.pop(1))
import session as s
log = lambda *a: print(json.dumps(a), file=sys.stderr, flush=True)
s.accessibility.ensure_enabled = lambda: CONSENT
s.hypr.get_active_window = lambda: (4242, "test.app")
s.accessibility.shortcuts_for_pid = lambda pid, app: ("Test", [("File", "New", "Ctrl+N", "acc-0"), ("File", "Open", "Ctrl+O", "acc-1")])
s.accessibility.invoke_shortcut = lambda acc: log("invoke", acc) or True
s.accessibility.has_dialog_descendant = lambda pid, app: False
s.native_overlay.synthetic_input_available = lambda: True
s.native_overlay.focus_window = lambda pid: log("focus", pid) or True
s.native_overlay.window_snapshot = lambda: set()
s.native_overlay.send_key_combo = lambda mods, key: log("keys", key) or True
sys.exit(s.main())
"""


class SessionTest(unittest.TestCase):
    def run_session(self, command, consent=True):
        p = subprocess.run([sys.executable, "-B", "-c", STUBBED.replace("CONSENT", str(consent)), ROOT],
                           input=command, capture_output=True, text=True, timeout=15)
        actions = [json.loads(l) for l in p.stderr.splitlines() if l.startswith("[")]
        return p.returncode, [json.loads(l) for l in p.stdout.splitlines()], actions

    def test_invoke_runs_the_chosen_shortcut(self):
        code, out, actions = self.run_session("invoke 1\n")
        self.assertEqual([i["label"] for i in out[0]["items"]], ["New", "Open"])
        self.assertEqual((code, out[1], actions), (0, {"ok": True}, [["invoke", "acc-1"]]))

    def test_native_overlay_is_reached(self):
        _, out, actions = self.run_session("native\n")
        self.assertEqual(out[1]["error_code"], "no_native_overlay")
        self.assertEqual(actions, [["focus", 4242], ["keys", "slash"]])

    def test_nothing_runs_without_a_valid_command(self):
        for command, code in (("", 0), ("invoke -1\n", 2), ("invoke x\n", 2), ("other\n", 2)):
            with self.subTest(command=command):
                got, out, actions = self.run_session(command)
                self.assertEqual((got, len(out), actions), (code, 1, []))
        _, out, actions = self.run_session("invoke 2\n")
        self.assertEqual((out[1], actions), ({"ok": False}, []))

    def test_only_one_action_per_session(self):
        _, out, actions = self.run_session("invoke 0\ninvoke 1\n")
        self.assertEqual((len(out), actions), (2, [["invoke", "acc-0"]]))

    def test_nothing_is_read_without_consent(self):
        _, out, actions = self.run_session("invoke 0\n", consent=False)
        self.assertEqual((out, actions), ([{"app": None, "items": [], "error_code": "consent_needed"}], []))


class Node:
    """A stand-in AT-SPI node whose children are made on demand."""
    visits = 0

    def __init__(self, role, children=0, child_role="panel", delay=0, key=""):
        self.role, self.children, self.child_role, self.delay, self.key = role, children, child_role, delay, key

    def get_role_name(self):
        Node.visits += 1
        time.sleep(self.delay)
        return self.role

    def get_name(self):
        return "name"

    def get_key_binding(self, _):
        return self.key

    def get_child_count(self):
        return self.children

    def get_child_at_index(self, _):
        return Node(self.child_role, self.children, self.child_role, self.delay, self.key)


class LimitTest(unittest.TestCase):
    def setUp(self):
        Node.visits = 0

    def test_a_huge_tree_stops_at_the_node_limit(self):
        for root in (Node("frame", 400), Node("menu bar", 400, "menu")):
            Node.visits = 0
            accessibility.collect_shortcuts(root, budget=accessibility.Budget(nodes=3000, seconds=30))
            # A menu bar's direct children cost one extra look each.
            self.assertLessEqual(Node.visits, 3400)

    def test_a_slow_tree_stops_at_the_time_limit(self):
        start = time.monotonic()
        accessibility.collect_shortcuts(Node("frame", 400, delay=0.01), budget=accessibility.Budget(seconds=0.3))
        self.assertLess(time.monotonic() - start, 1)

    def test_the_dialog_check_is_limited_too(self):
        self.assertFalse(accessibility._has_dialog_node(Node("frame", 400), 0, accessibility.Budget(nodes=500)))
        self.assertLessEqual(Node.visits, 500)

    def test_shortcuts_are_still_found(self):
        found = accessibility.collect_shortcuts(Node("menu bar", 3, "menu item", key="Ctrl+N"), max_depth=1)
        self.assertEqual(found[0][:3], ("name", "name", "Ctrl+N"))


class HyprctlTest(unittest.TestCase):
    def fake(self, script):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = os.path.join(folder.name, "hyprctl")
        with open(path, "w") as f:
            f.write("#!/bin/sh\n" + script)
        os.chmod(path, stat.S_IRWXU)
        old = os.environ["PATH"]
        self.addCleanup(os.environ.__setitem__, "PATH", old)
        os.environ["PATH"] = folder.name + ":" + old

    def test_normal_output(self):
        self.fake("echo '{}'")
        self.assertEqual(hypr.run_hyprctl_bounded([]), "{}\n")

    def test_endless_output_is_cut_off_without_being_held(self):
        self.fake("exec cat /dev/zero")
        before = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        start = time.monotonic()
        self.assertIsNone(hypr.run_hyprctl_bounded([], max_bytes=1_000_000))
        self.assertLess(time.monotonic() - start, 1)
        self.assertLess(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss - before, 20_000)

    def test_a_stuck_or_failing_command(self):
        self.fake("exec sleep 30")
        self.assertIsNone(hypr.run_hyprctl_bounded([], timeout=0.3))
        self.fake("echo hi; exit 1")
        self.assertIsNone(hypr.run_hyprctl_bounded([]))


if __name__ == "__main__":
    unittest.main()
