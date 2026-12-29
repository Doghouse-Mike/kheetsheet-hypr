#!/usr/bin/env bash
# Sets up kheetsheet: checks dependencies, asks before turning on
# accessibility, and enables the plugin. Meant to be run from the folder
# `omarchy plugin add` cloned. It never replaces or deletes that folder.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ID="doghouse-mike.kheetsheet-hypr"
PLUGIN_DEST="$HOME/.config/omarchy/plugins/$PLUGIN_ID"
PLUGIN_FILES=(manifest.json install.sh Kheetsheet.qml i18n.js session.py
    helper/__init__.py helper/accessibility.py helper/hypr.py
    helper/native_overlay.py helper/terminal_shortcuts.py)
CONFIG_DIR="$HOME/.config/kheetsheet-hypr"
CONFIG_FILE="$CONFIG_DIR/config.json"

# Left behind by earlier versions: the plugin ID before 0.2.0, and the
# background service before 0.3.0.
OLD_PLUGIN_ID="doghouse-mike.kheetsheet"
OLD_SERVICE="kheetsheet-hypr-daemon.service"
OLD_UNIT="$HOME/.config/systemd/user/$OLD_SERVICE"
OLD_DAEMON="$HOME/.local/share/kheetsheet-hypr/daemon"

confirm() {
    local reply
    read -r -p "$1 [y/N] " reply || return 1
    [[ $reply =~ ^[yY]([eE][sS])?$ ]]
}

a11y_is_enabled() {
    busctl --user get-property org.a11y.Bus /org/a11y/bus org.a11y.Status IsEnabled 2>/dev/null \
        | grep -q '^b true$'
}

a11y_set_enabled() {
    busctl --user set-property org.a11y.Bus /org/a11y/bus org.a11y.Status IsEnabled b "$1" >/dev/null 2>&1
}

# Prints true, false or nothing for a setting in the config file.
config_value() {
    [ -f "$CONFIG_FILE" ] || return 0
    /usr/bin/python3 -I - "$CONFIG_FILE" "$1" <<'PYEOF'
import json
import sys
try:
    with open(sys.argv[1]) as f:
        value = json.load(f).get(sys.argv[2])
    if isinstance(value, bool):
        print("true" if value else "false")
except Exception:
    pass
PYEOF
}

# Versions before 0.3.0 ran a background service that any program could call.
remove_old_service() {
    [ -e "$OLD_UNIT" ] || [ -d "$OLD_DAEMON" ] || return 0
    echo "==> Removing the background service used before 0.3.0..."
    systemctl --user disable --now "$OLD_SERVICE" 2>/dev/null || true
    rm -f "$OLD_UNIT"
    systemctl --user daemon-reload || true
    rm -rf "$OLD_DAEMON"
    rmdir "$(dirname "$OLD_DAEMON")" 2>/dev/null || true
}

has_atspi() {
    /usr/bin/python3 -I -c "import gi; gi.require_version('Atspi', '2.0'); from gi.repository import Atspi" 2>/dev/null
}

require_deps() {
    echo "==> Checking dependencies..."
    local cmd
    for cmd in hyprctl busctl omarchy omarchy-shell; do
        command -v "$cmd" >/dev/null || { echo "Missing $cmd - this needs Omarchy on Hyprland." >&2; exit 1; }
    done
    if ! has_atspi; then
        echo "python-gobject and at-spi2-core are needed to read shortcuts."
        if command -v pacman >/dev/null && confirm "Run 'sudo pacman -S --needed python-gobject at-spi2-core' now?"; then
            sudo pacman -S --needed python-gobject at-spi2-core
        fi
        has_atspi || { echo "Install them and run this again." >&2; exit 1; }
    fi
    if ! command -v ydotool >/dev/null; then
        echo "Optional: ydotool, with ydotoold running, is needed for the \"try the app's"
        echo "own shortcuts overlay\" fallback. Everything else works without it."
        if command -v pacman >/dev/null && confirm "Run 'sudo pacman -S --needed ydotool' now?"; then
            sudo pacman -S --needed ydotool || echo "Not installed - the fallback won't be available."
        fi
    fi
}

consent_a11y() {
    if [ "$(config_value a11y_consent)" = "true" ]; then
        echo "==> You've already agreed to turn on accessibility."
    else
        cat <<EOF

kheetsheet reads shortcuts through accessibility (AT-SPI), the interface
screen readers use, and needs it turned on for your whole session. While it's
on, any program running as you can read and operate other apps through it, not
just kheetsheet. The plugin turns it on again each time the Omarchy shell
starts, until you run '$0 --uninstall'.

EOF
        confirm "Turn on accessibility and continue?" || { echo "Stopped - accessibility was not changed."; exit 1; }
        local was_enabled=false scratch
        if a11y_is_enabled; then was_enabled=true; fi
        mkdir -p "$CONFIG_DIR"
        scratch="$(mktemp "$CONFIG_DIR/.config.XXXXXX")"
        printf '{"a11y_consent": true, "a11y_was_enabled_before_install": %s}\n' "$was_enabled" > "$scratch"
        mv -fT "$scratch" "$CONFIG_FILE"
    fi
    a11y_is_enabled || a11y_set_enabled true || echo "Couldn't turn on accessibility now; the plugin will try again when it loads."
}

# Only needed when this is run from a checkout somewhere else. Files are
# replaced one at a time, and nothing else in the plugin folder is touched.
copy_plugin() {
    [ "$PROJECT_DIR" -ef "$PLUGIN_DEST" ] && return 0
    if [ -L "$PLUGIN_DEST" ] || [ -e "$PLUGIN_DEST/.git" ]; then
        echo "$PLUGIN_DEST is a link or its own git checkout, so it was left alone." >&2
        echo "Run install.sh from there, or remove it first: omarchy plugin remove $PLUGIN_ID" >&2
        exit 1
    fi
    echo "==> Copying the plugin to $PLUGIN_DEST..."
    local f
    mkdir -p "$PLUGIN_DEST/helper"
    for f in "${PLUGIN_FILES[@]}"; do
        cp "$PROJECT_DIR/$f" "$PLUGIN_DEST/$f.new"
        mv -fT "$PLUGIN_DEST/$f.new" "$PLUGIN_DEST/$f"
    done
}

enable_plugin() {
    echo "==> Enabling the plugin..."
    omarchy-shell shell rescanPlugins >/dev/null || true
    local _
    for _ in 1 2 3 4 5; do
        omarchy plugin enable "$PLUGIN_ID" 2>/dev/null && return 0
        sleep 1
    done
    echo "Couldn't enable it. Once the Omarchy shell is running, run: omarchy plugin enable $PLUGIN_ID" >&2
    return 1
}

install() {
    require_deps
    consent_a11y
    copy_plugin
    remove_old_service
    enable_plugin
    cat <<EOF

==> Done. If you were upgrading, run 'omarchy restart shell' to load the new version.

Try it:
  omarchy-shell shell toggle $PLUGIN_ID '{}'

To give it a hotkey, pick a free one (see 'omarchy menu keybindings --print'),
add this line to ~/.config/hypr/bindings.lua, then run 'hyprctl reload':
  o.bind("<YOUR KEY>", "Kheetsheet", "omarchy-shell shell toggle $PLUGIN_ID '{}'")

SUPER + CTRL + SLASH was free where this was developed.
To remove kheetsheet: $PLUGIN_DEST/install.sh --uninstall
EOF
    if [ -e "$HOME/.config/omarchy/plugins/$OLD_PLUGIN_ID" ]; then
        cat <<EOF

An older copy is still installed as $OLD_PLUGIN_ID. To finish upgrading:
  1. omarchy plugin remove $OLD_PLUGIN_ID
  2. In ~/.config/hypr/bindings.lua, change $OLD_PLUGIN_ID to
     $PLUGIN_ID, then run: hyprctl reload
EOF
    fi
}

uninstall() {
    remove_old_service
    if [ "$(config_value a11y_was_enabled_before_install)" = "false" ] &&
        confirm "Turn accessibility off? It was off before kheetsheet was installed."; then
        a11y_set_enabled false || echo "Couldn't turn it off."
    fi
    rm -f "$CONFIG_FILE"
    rmdir "$CONFIG_DIR" 2>/dev/null || true
    # Last, because this script may be inside the folder it removes.
    if [ -e "$PLUGIN_DEST" ] || [ -L "$PLUGIN_DEST" ]; then
        omarchy plugin remove "$PLUGIN_ID"
    fi
    echo "==> Done. If you added a hotkey, remove its line from ~/.config/hypr/bindings.lua and run 'hyprctl reload'."
}

# In one block, so bash has read all of it before anything can remove the file.
{
    case "${1:-}" in
        "") install ;;
        --uninstall) uninstall ;;
        *) echo "Usage: $0 [--uninstall]" >&2; exit 1 ;;
    esac
    exit
}
