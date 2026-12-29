#!/usr/bin/env python3
"""One kheetsheet panel session.

Kheetsheet.qml starts this once per open, as its own child process, and ends it
on close. It is only reachable through the stdin/stdout pipes the panel holds:
there is no service, socket or bus name for another program to call.

Prints one JSON line with the focused app's shortcuts, then waits for at most
one command on stdin:

    invoke <index>    run a shortcut
    native            trigger the app's own shortcuts overlay

prints one JSON line with the result, and exits. Closing stdin ends it.

`session.py enable` only turns accessibility on, if the user agreed to that in
install.sh. The panel runs it when the shell starts, since accessibility
starts off at each login and apps should be registered before the first open.
"""
import json
import os
import resource
import signal
import sys
import time

# The panel runs this with -I, which leaves the script's folder off the path.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from helper import accessibility, hypr, native_overlay, terminal_shortcuts

# Hard limits on top of the budgets in accessibility.py, for anything that
# blocks inside a library call. SIGALRM's default action ends the process.
READ_SECONDS = 3
ACTION_SECONDS = 6
MAX_MEMORY = 512 * 1024 * 1024
MAX_COMMAND_CHARS = 64

# Time for the compositor to give keyboard focus back once the panel is hidden.
FOCUS_SETTLE = 0.15


def emit(payload):
    print(json.dumps(payload), flush=True)


def read_shortcuts():
    """Return (payload, accessibles, pid, app_id) for the focused app."""
    pid, app_id = hypr.get_active_window()
    if pid is None:
        return {"app": None, "items": []}, [], None, None

    app_name, shortcuts = accessibility.shortcuts_for_pid(pid, app_id)
    payload = {
        "app": app_name or app_id,
        "items": [{"group": g, "label": l, "key": k} for (g, l, k, _) in shortcuts],
    }
    accessibles = [s[3] for s in shortcuts]

    if not shortcuts and terminal_shortcuts.is_known_terminal_class(app_id):
        # AT-SPI has nothing to say about what runs inside a terminal. Narrow
        # fallback, only when the normal path found nothing.
        keymap = terminal_shortcuts.TERMINAL_KEYMAPS.get(
            terminal_shortcuts.find_descendant_tool(pid))
        if keymap:
            payload["items"] = [{"group": g, "label": l, "key": k} for (g, l, k) in keymap]
            payload["source"] = "builtin"
            accessibles = [None] * len(keymap)
    return payload, accessibles, pid, app_id


def try_native_overlay(pid, app_id):
    """Refocus the app and send it Ctrl+Shift+/, on the user's request only.

    `error` is plain English for debugging. The panel shows a translated text
    for `error_code`.
    """
    def failed(code, error):
        return {"app": app_id, "ok": False, "error": error, "error_code": code}

    if pid is None:
        return failed("no_active_window", "no active window known")
    if not native_overlay.synthetic_input_available():
        return failed("ydotool_missing", "ydotool isn't installed")
    time.sleep(FOCUS_SETTLE)
    if not native_overlay.focus_window(pid):
        return failed("refocus_failed", "couldn't refocus the original window")

    before_windows = native_overlay.window_snapshot()
    # Some apps show the dialog inside their window (AdwDialog), which a list
    # of windows can't reveal. Only the presence of a dialog is checked.
    before_dialog = accessibility.has_dialog_descendant(pid, app_id)
    if not native_overlay.send_key_combo(["ctrl", "shift"], "slash"):
        return failed("send_failed", "couldn't send the key combo (is ydotoold running?)")
    time.sleep(0.4)
    if (native_overlay.window_snapshot() - before_windows
            or (not before_dialog and accessibility.has_dialog_descendant(pid, app_id))):
        return {"app": app_id, "ok": True, "shown": True}
    return {"app": app_id, "ok": True, "shown": False,
            "error": "no shortcuts overlay appeared", "error_code": "no_native_overlay"}


def main():
    resource.setrlimit(resource.RLIMIT_DATA, (MAX_MEMORY, MAX_MEMORY))
    signal.signal(signal.SIGALRM, signal.SIG_DFL)
    signal.alarm(READ_SECONDS)
    if sys.argv[1:] == ["enable"]:
        accessibility.ensure_enabled()
        return 0
    if not accessibility.ensure_enabled():
        emit({"app": None, "items": [], "error_code": "consent_needed"})
        return 0
    payload, accessibles, pid, app_id = read_shortcuts()
    emit(payload)
    signal.alarm(0)

    command = sys.stdin.readline(MAX_COMMAND_CHARS).split()
    if not command:
        return 0
    signal.alarm(ACTION_SECONDS)
    if command == ["native"]:
        emit(try_native_overlay(pid, app_id))
        return 0
    if len(command) == 2 and command[0] == "invoke" and command[1].isdecimal():
        index = int(command[1])
        ok = index < len(accessibles) and accessibility.invoke_shortcut(accessibles[index])
        emit({"ok": ok})
        return 0
    print("unknown command", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
