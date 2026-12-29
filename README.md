# kheetsheet-hypr

A Hyprland/Omarchy port of [kheetsheet](https://github.com/Doghouse-Mike/kheetsheet): press a hotkey, see the focused app's real keyboard shortcuts in an overlay, grouped by menu, pulled live from the app's own accessibility tree. Click one to run it.

Same idea, same underlying mechanism (AT-SPI - the same thing screen readers use), ported from KDE Plasma to Hyprland, packaged as an [Omarchy](https://omarchy.org) shell plugin instead of a KWin script + PyQt6 overlay.

| Real shortcuts, grouped by menu | No shortcuts exposed | Opt-in native-overlay fallback |
| --- | --- | --- |
| ![Overlay showing Kate's real menu shortcuts](screenshots/overlay-menu-shortcuts.png) | ![Empty state for an app with no exposed menu](screenshots/overlay-no-shortcuts-found.png) | ![Nautilus's own native shortcuts dialog, triggered from the empty state](screenshots/overlay-native-fallback.png) |

## Install

```
omarchy plugin add https://github.com/Doghouse-Mike/kheetsheet-hypr
~/.config/omarchy/plugins/doghouse-mike.kheetsheet-hypr/install.sh
```

The first command downloads the plugin. The second checks its dependencies, asks before turning on accessibility (see [Privacy](#privacy)), and enables the plugin through Omarchy. It doesn't replace or delete the plugin folder, and there is no background service.

It does **not** bind a hotkey: no single default is free on every Omarchy setup, so it prints the line to add instead.

You can also run `./install.sh` from a clone or extracted ZIP somewhere else. It then copies the plugin's files into `~/.config/omarchy/plugins/`, unless that folder is already a git checkout, which it leaves alone.

**Upgrading?** Run `install.sh` again, then `omarchy restart shell`. From before 0.3.0, this also removes the background service those versions used. From before 0.2.0, the plugin ID changed too: remove the old copy with `omarchy plugin remove doghouse-mike.kheetsheet`, change the ID in your `o.bind(...)` line in `~/.config/hypr/bindings.lua`, and run `hyprctl reload`.

Test without a hotkey at all:

```
omarchy-shell shell toggle doghouse-mike.kheetsheet-hypr '{}'
```

## Status

Early / in development. It works end-to-end on the machine this was built and tested on (Omarchy 4.0.1, Hyprland 0.56.2) and a separate, definite "potato" class laptop running the same setup. Not yet packaged for general install beyond `install.sh`.

## Dependencies

- `python-gobject` + AT-SPI typelib (`at-spi2-core`)
- `hyprctl` (part of Hyprland)
- `busctl` (part of systemd)
- `omarchy-shell` (part of Omarchy)
- `ydotool` + a running `ydotoold` - soft/optional, only needed for the opt-in native-overlay fallback

`install.sh` checks for these. If `python-gobject`/`at-spi2-core` or the optional `ydotool` are missing, it shows the `pacman` command and asks before running it. Without `hyprctl`, `busctl` or `omarchy-shell` it stops, since that means this isn't Omarchy on Hyprland. Whether `ydotoold` is running is only checked when you use the fallback.

## Removal

```
~/.config/omarchy/plugins/doghouse-mike.kheetsheet-hypr/install.sh --uninstall
```

This offers to turn accessibility off again if it was off before kheetsheet, deletes `~/.config/kheetsheet-hypr/`, and removes the plugin with `omarchy plugin remove`, which asks first. Then remove your `o.bind(...)` line from `~/.config/hypr/bindings.lua` and run `hyprctl reload`.

## Usage

Press your bound hotkey to show the current app's shortcuts; press it again or hit Escape to dismiss. Type to filter. Click a shortcut (or arrow to it and press Enter) to run it directly, the same way upstream does: via AT-SPI's `Action` interface, not a simulated keypress.

## App compatibility

Relies on each app's toolkit and how much it exposes to the accessibility tree, not of the compositor.

- **Works well, via the normal AT-SPI menu path:** Qt/KDE Frameworks apps with a real menu bar (Okular, qBittorrent - both verified with real, complete shortcut lists including nested submenus). Also expected to work: Dolphin, Kate, Konsole, KCalc, Krita, LibreOffice, older GTK apps with a traditional menu bar (GIMP 2.x).
- **Works via the opt-in native-overlay fallback:** GNOME/libadwaita header-bar-only apps with their own `Ctrl+Shift+/` shortcuts dialog (Nautilus - verified). See "Native-overlay fallback" below - this only ever runs when the user explicitly asks for it from the empty state, never automatically.
- **Won't work at all:** Electron apps (Obsidian - verified: registers with AT-SPI but exposes nothing walkable even with Chromium's `--force-renderer-accessibility` flag forced on, tested live; same toolkit-level gap found for VS Code/Discord/Slack/Teams/Spotify). No fallback exists for these
- **Terminals, narrowly:** AT-SPI has nothing to say about what's actually running inside a terminal emulator. If the focused window is a known terminal and the normal AT-SPI path finds nothing, kheetsheet checks whether `nvim` or `tmux` is running as a child process of that terminal (real `/proc` process-tree walk, never reads terminal content/scrollback) and shows a small built-in keymap for whichever it finds, labeled "· built-in keymap" so it's clearly not the app's own real data. Deliberately narrow - not a general per-app catalog.

The idea to walk `/proc`'s child tree was blatantly stolen from [fze-fze/omarchy-shortcut-sheet](https://github.com/fze-fze/omarchy-shortcut-sheet). That plugin does a similar thing to kheetsheet, but also includes all the system shortcuts. Give it a whirl if you think you'd prefer it.

Building an app and want it to show up here? See [COMPATIBILITY.md](COMPATIBILITY.md) for what kheetsheet actually looks for and how to add it, toolkit by toolkit.

## Native-overlay fallback (opt-in)

For apps with no exposed menu at all, the "no shortcuts found" state offers a link: "Try {app}'s own shortcuts overlay." Only if the user clicks it (or presses Enter on that empty state), kheetsheet:

1. Refocuses the app that was focused before the overlay opened.
2. Sends it a real synthetic `Ctrl+Shift+/` via `ydotool` (kernel-level `uinput` injection)

That's it - kheetsheet's own panel hides itself first (releasing the exclusive Wayland keyboard focus it normally holds, so the synthetic keypress actually reaches the target app instead of being swallowed here) and stays out of the way. Whatever native "Keyboard Shortcuts" dialog the app then shows is left on screen exactly as the app renders it in that app's own styling - for the user to read and close themselves. Kheetsheet does not scrape, parse, or re-render it; it only reopens itself if the attempt failed outright (e.g. `ydotool` missing, or the window couldn't be refocused), to report why.

Detecting whether the dialog actually appeared has to check two different things, since apps present it differently: a new toplevel window (older convention, `hyprctl clients` diff) or an in-window `AdwDialog` (newer GNOME/libadwaita convention - confirmed on Nautilus, GNOME 50+), the latter via a bounded AT-SPI check for the mere *presence* of a `dialog`-role node - never its name or contents, same "structure, not content" rule as everywhere else in this project.

This is the *one* piece of the whole project that injects real input rather than only reading AT-SPI passively, and it exists because [I already considered and rejected doing this automatically](https://28mm.coffee/the-reasoning-behind-kheetsheet) ("faking keypresses (creepy), performance hits, and weird vanishing window behaviour"). Making it explicit and user-triggered, and leaving the app's own dialog on screen rather than trying to fake it in this project's own styling, doesn't erase that reasoning - it's a different, smaller claim: *you* asked for this specific action, this once, and what you see afterward is honestly the app's own overlay, not kheetsheet's. Requires `ydotool` + a running `ydotoold` (soft dependency - checked at runtime, not required to install everything else). Also a practical benefit: because this app's own unthemed dialog looks visibly different from kheetsheet's own styled overlay, it's an easy visual tell for "this app has no AT-SPI menu support" versus "this app is fully supported."

## Architecture

There is no daemon, D-Bus service or socket. Each time the panel opens it starts `session.py` as its own child process, and the two only talk over that process's stdin and stdout. Another program can ask the Omarchy shell to open the panel, but there is nothing it can call to read shortcuts, run one, or send a keypress.

- `manifest.json` / `Kheetsheet.qml` - the Omarchy overlay plugin. It's kept loaded so it can turn accessibility on at login, if you agreed to that.
- `session.py` - one panel session: reads the focused app's shortcuts, prints them, waits for at most one command (run a shortcut, or try the app's own overlay), and exits.
- `helper/accessibility.py` - AT-SPI tree walk, GTK/Qt accelerator normalization, Flatpak pid-matching fallback. Ported from upstream, with one fix: some apps (confirmed: Okular) register *two* AT-SPI application objects under the same pid, one of them an empty stub, so the matcher prefers the one with children.
- `helper/hypr.py` - `hyprctl -j activewindow` query.
- `helper/native_overlay.py` - the opt-in fallback: refocuses the app's window and sends the key combination with `ydotool`. Nothing here reads that dialog's contents.
- `helper/terminal_shortcuts.py` - the narrow terminal fallback (nvim/tmux only) described under "App compatibility" above.

An app decides what its accessibility tree and window titles contain, so reading them is limited: 20,000 nodes and 2 seconds per read, 1,000 shortcuts, 300 characters per string, and half a second per call to the app. `hyprctl` output is read in pieces and cut off at its limit. As a backstop, `session.py` is stopped after 3 seconds of reading or 6 seconds of running an action, and can't use more than 512 MB of memory.

Tests: `python3 -m unittest discover -s tests -v`

## Privacy

Same as upstream for the normal path: no network calls, nothing written to disk (apart from your answer about accessibility), nothing retained once the overlay closes. See upstream's README for the full reasoning - it all still applies here unchanged.

The opt-in native-overlay fallback is the one deliberate exception, and it's still narrow: it sends one real keypress to the app that was already focused (nothing else) and leaves it to show its own dialog - kheetsheet never reads or retains anything from it. No network calls or disk writes happen there either. It only ever runs when explicitly triggered - see "Native-overlay fallback" above for the full reasoning on why this exists as opt-in rather than automatic.

**Accessibility (AT-SPI) is turned on for your whole session, with your consent.** kheetsheet can't read shortcuts without it. While it's on, any program running as you can read and operate other apps through it, not just kheetsheet. `install.sh` explains this and asks first; if you decline, it stays as it was. Accessibility starts off at each login, so the plugin turns it on again when the Omarchy shell starts, and when you open the panel. `install.sh --uninstall` offers to turn it off, if it was off before kheetsheet was installed.

The terminal `/proc`-walk fallback (see "App compatibility") only ever reads process names (`nvim`/`tmux`, via `/proc/<pid>/stat`) to decide whether to show a hardcoded keymap - it never reads terminal content, scrollback, or any other process's data.

## Read more
"Landing page" of a sort is [here](https://28mm.coffee/kheetsheet), and there's a bit on the [reasoning](https://28mm.coffee/the-reasoning-behind-kheetsheet). 

If you find this useful, and can spare the cash:

<a href='https://ko-fi.com/Y8Y41LC22H' target='_blank'><img height='36' style='border:0px;height:36px;' src='https://storage.ko-fi.com/cdn/kofi6.png?v=6' border='0' alt='Buy Me a Coffee at ko-fi.com' /></a>

I'll blow it on some combination of bike parts, nerd things, cameras, and music gear. Or food. [Food is good. ](https://www.youtube.com/watch?v=8bpTejGazqk)

