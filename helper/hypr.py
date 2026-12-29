import json
import os
import selectors
import subprocess
import time


def run_hyprctl_bounded(args, max_bytes=1_000_000, timeout=2):
    """Run `hyprctl <args>` with a hard cap on stdout size and a deadline.

    Window titles come from whatever app is focused, so the output isn't
    trusted to stay small. It's read in pieces, and hyprctl is killed as soon
    as it goes over `max_bytes`, so no more than that is ever held.
    """
    deadline = time.monotonic() + timeout
    try:
        proc = subprocess.Popen(
            ["hyprctl"] + args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
        )
    except Exception:
        return None
    out = bytearray()
    try:
        with proc.stdout, selectors.DefaultSelector() as selector:
            fd = proc.stdout.fileno()
            selector.register(fd, selectors.EVENT_READ)
            while True:
                if not selector.select(max(0, deadline - time.monotonic())):
                    return None
                chunk = os.read(fd, min(65536, max_bytes + 1 - len(out)))
                if not chunk:
                    break
                out += chunk
                if len(out) > max_bytes:
                    return None
        if proc.wait(timeout=max(0.1, deadline - time.monotonic())) != 0:
            return None
    except Exception:
        return None
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    return out.decode(errors="replace")


def get_active_window():
    """Return (pid, app_id) for Hyprland's currently focused toplevel window.

    Queried synchronously, on demand, rather than tracked continuously: a
    Quickshell layer-shell overlay (like this project's own plugin) never
    appears in `hyprctl clients` and never becomes `activewindow` even while
    it holds exclusive keyboard focus - confirmed live against an existing
    Omarchy overlay plugin (Keysmith) before relying on it here. So there is
    no risk of this query racing against our own overlay opening, and no
    need for a KWin-script-style push watcher at all.
    """
    out = run_hyprctl_bounded(["-j", "activewindow"])
    if out is None:
        return None, None
    try:
        data = json.loads(out)
    except Exception:
        return None, None
    pid = data.get("pid")
    app_id = str(data.get("class") or "")[:300] or None
    if not isinstance(pid, int) or pid <= 0:
        return None, app_id
    return pid, app_id
