#!/usr/bin/env python3
"""One kheetsheet panel session, held on a single D-Bus connection.

The daemon ties the token from GetShortcuts() to the D-Bus connection that
asked for it, so the follow-up InvokeShortcut/TryNativeOverlay call has to come
from that same connection. Separate `busctl` calls each open their own, and are
rejected. Kheetsheet.qml starts this once per open and ends it on close.

Prints one JSON line with the GetShortcuts() reply (without the token, which
never leaves this process), then waits for at most one command on stdin:

    invoke <index>    run a shortcut
    native            trigger the app's own shortcuts overlay

prints one JSON line with the result, and exits. Closing stdin ends it.
A non-zero exit means the daemon couldn't be reached or replied with nonsense.
"""
import json
import sys

import dbus

BUS_NAME = "com.kheetsheet.HyprDaemon"
OBJECT_PATH = "/KheetSheet"
IFACE = "com.kheetsheet.HyprDaemon"

# Seconds. Kheetsheet.qml has its own, equal or longer, timeouts on top.
FETCH_TIMEOUT = 3
ACTION_TIMEOUT = 6
MAX_RESPONSE_CHARS = 2_000_000
MAX_COMMAND_CHARS = 64


def emit(payload):
    print(json.dumps(payload), flush=True)


def parse_reply(reply):
    if len(reply) > MAX_RESPONSE_CHARS:
        raise ValueError("response too large")
    payload = json.loads(reply)
    if not isinstance(payload, dict):
        raise ValueError("unexpected response")
    return payload


def main():
    proxy = dbus.SessionBus().get_object(BUS_NAME, OBJECT_PATH, introspect=False)
    daemon = dbus.Interface(proxy, IFACE)

    payload = parse_reply(daemon.GetShortcuts(timeout=FETCH_TIMEOUT))
    token = payload.pop("token", "")
    emit(payload)

    command = sys.stdin.readline(MAX_COMMAND_CHARS).split()
    if not command:
        return 0
    if command == ["native"]:
        emit(parse_reply(daemon.TryNativeOverlay(token, timeout=ACTION_TIMEOUT)))
        return 0
    if len(command) == 2 and command[0] == "invoke" and command[1].isdecimal():
        ok = daemon.InvokeShortcut(token, dbus.Int32(int(command[1])), timeout=ACTION_TIMEOUT)
        emit({"ok": bool(ok)})
        return 0
    print("unknown command", file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (dbus.DBusException, ValueError, OverflowError) as e:
        print(f"kheetsheet session: {e}", file=sys.stderr)
        sys.exit(1)
