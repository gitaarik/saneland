# Architecture & gotchas

The design notes that aren't obvious from reading the configs — mostly things
that cost real debugging time.

## Where things live

- **`config/hypr/hyprland.lua`** is only the entry point. It sets up what the
  modules share (paths, the `v` variables table, the tag keys, the recorded
  monitor rules) and runs them in order from **`config/hypr/lua/`**:
  `settings` → `autostart` → `rules` → `new-windows` → *(your `local.lua`)* →
  `lid` → `screen-power` → `binds` → `plugins`. Each module is run through `pcall`, and errors
  are raised together at the end, so a typo in one file reaches the
  config-error banner without costing you the keybinds in another. A module
  missing from `~/.config/hypr/lua/` (a per-file overlay install that hasn't
  re-run `install.sh` since the module was added) is loaded from next to the
  real `hyprland.lua` instead. When these notes say "in `hyprland.lua`" they
  mean the config as a whole.
- **`bin/hypr-lib.sh`** is sourced by every script that talks to Hyprland: the
  workspaces-per-screen constant (`HYPR_WS_PER_MON`), the window-order file
  path, the hyprctl one-liners (`hypr_active_addr`, `hypr_client`,
  `hypr_focus_window`, `hypr_move_silently`, …) and the event-socket loop
  (`hypr_events_open`, below). **`bin/hypr-window-lib.sh`** builds on it with
  everything about geometry: the auto-maximize policy, work areas, the
  maximize / snap / column shapes and their chrome (`hypr_place`), and the two
  geometry memories.
- **`config/eww/scripts/`** has three sourced libraries: `popup-lib.sh` (the
  popup open/dismiss protocol), `state-lib.sh` (the D-Bus-driven `deflisten`
  stream that `bluetooth-state.sh` and `network-state.sh` both are, plus the
  marker-file protocol their click handlers use), and on top of that
  `bluetooth-lib.sh` / `network-lib.sh` with each subsystem's own paths and
  popup hooks.

## Session startup (uwsm / portals)

Hyprland is launched via **uwsm** from the login manager. The wrapper matters:
it activates `graphical-session.target`, which `xdg-desktop-portal` and its
backends (`-hyprland`, `-gtk`) gate on via `Requisite=`. Without uwsm the
portal never starts and GTK/Electron apps don't receive live theme changes
from `gsettings`. Log into the "Hyprland (uwsm-managed)" session.

## The eww bar

- Launched from `hyprland.lua` via `eww-bars.sh --watch`, which opens one bar
  per monitor and re-syncs the set on hot-plug. Layout is `eww.yuck`; shared
  styling in `_eww-common.scss`, per-theme palettes in `eww-{dark,light}.scss`
  selected via the `eww.scss` symlink (flipped by `theme`). Reload with
  `eww reload`.
- **Exactly one eww daemon, brought up before any `eww open`.** eww auto-starts
  a daemon for any command that finds no server, so opening N bars in a loop
  from a cold start races N daemons into existence — the first hasn't bound the
  socket by the time the second looks. Each ends up owning one bar, only the
  last to bind is reachable, and `eww close` can never reach the others. Their
  bars survive every sync, and when a monitor is unplugged gtk-layer-shell
  simply moves the orphaned surface onto a remaining screen: two stacked bars,
  `reserved` doubled to 60. `ensure_daemon` in `eww-bars.sh` starts the daemon
  once and waits for `eww ping`, and kills a running-but-unreachable daemon
  first (its surfaces are unreachable too, so nothing else ever cleans them
  up). Check with `ss -xlp | grep eww` — more than one listener is this bug.
- The workspace switcher (`tag`/`tags`) and per-workspace taskbar
  (`taskbar`/`task`) are both driven by `scripts/hypr-state.sh`, which reads
  the **`hypr-window-order` daemon's** state file. That daemon (started from
  `hyprland.lua`) is what keeps window order stable instead of letting it
  reshuffle on focus — the taskbar is not self-contained without it.

## Systray popups: no keyboard grab, one-click switching

Every popup window (`start-popup` + audio/network/bluetooth/battery/clock)
sets **`:focusable false`** — deliberately no keyboard grab.

`:focusable true` maps to gtk-layer-shell's *exclusive* keyboard mode. That
grab broke one-click popup switching: with a popup open, the first click on
another systray icon was spent breaking the grab, so the click-outside
dismiss closed the open popup but the click never reached eww's button — the
new popup only opened on a *second* click. Dropping the grab lets the click
hit the bar immediately.

Because there's no grab, switching can't rely on a click reaching the bar
alone: **`popup-toggle.sh` closes any other open popup synchronously before
opening the new one**, using the live `eww active-windows` list as ground
truth (which also self-heals if a race ever left two popups open).

Escape routes are all grab-independent and armed by `popup-toggle.sh`:

1. **Esc** — a *global* `hyprctl bind` that Hyprland evaluates before key
   delivery regardless of focus (eww has no key handler of its own).
2. **Click outside** — a `bindrn` on `mouse:272` (release, non-consuming) →
   `popup-dismiss-if-outside.sh`, which checks the cursor against the popup's
   layer-shell bounds so clicks *inside* the popup don't dismiss it.
3. **Focus change** — a `hypr` events-socket listener that dismisses when
   another window gains focus.

`popup-dismiss.sh` tears the temporary Esc/mouse binds back down. Never open a
popup with a bare `eww open` (arms none of this) — always go through
`popup-toggle.sh`.

> **eww 0.5.0 quirk:** `:focusable` is a *boolean*. The string enum
> (`"exclusive"`/`"ondemand"`) silently fails to render the surface — the
> popup just doesn't appear. So the on-demand keyboard mode that would give
> focus *without* an exclusive grab isn't available until eww is upgraded.

## Alt-Tab (MRU)

`hypr-alttab-daemon` keeps a most-recently-used window stack so holding Alt and
tapping Tab walks back through focus history. The cycle "commits" (reorders the
MRU) the instant **Alt is physically released** — the daemon reads the real Alt
key straight off `/dev/input/event*` (raw, no python-evdev dependency).

**This requires membership in the `input` group.** Without it the daemon can't
open the keyboard device and falls back to a timer whose guesses are exactly
what makes MRU order feel "mixed up". Hyprland's `bindr` on `Alt_L` release was
tried first but doesn't fire reliably in this build.

If a remapper like keyd is running it grabs the physical keyboards exclusively,
so their nodes go silent; the daemon also opens the `keyd virtual keyboard`
uinput device (found by name in `/sys/class/input`) to keep seeing Alt.

Empty workspaces are part of the MRU too: switching to an empty desktop pushes a
`ws:<id>` sentinel, so Alt-Tab toggles between an empty desktop and the last
window like it toggles two windows.

## Closing the last window on a screen

Hyprland picks what to focus after an unmap by looking at the **cursor**, not at
the keyboard. With `cursor:no_warps = true` the pointer sits wherever it was last
left, so closing the last window on the second screen throws focus back to
whichever monitor the mouse happens to be parked over — and the next mod+Return
opens a terminal *there* instead of on the empty screen you're looking at.

`misc:mouse_move_focuses_monitor = false` does **not** cover this. That stops a
mouse *move* from taking the focused monitor; this refocus is Hyprland's own and
runs whether or not the mouse moved at all.

`bin/hypr-keep-screen-focus` puts it back. Only the *last* window of a screen is
affected — close one of several and Hyprland focuses a sibling on the same
monitor — so the fix keys off a two-event signature rather than a state query:

```
closewindow>>ADDR         the window is gone
focusedmon>>NAME,WS       ...and focus left the screen entirely
```

Nothing else emits that pair back to back, so seeing it *is* the detection: the
daemon dispatches `focusmonitor` at the screen it was tracking before the close.
That leaves the monitor focused with **no window focused**, which Hyprland
handles fine — `hypr-focus-dir` already depends on that state when mod+h/l steps
onto an empty second screen.

Two guards, both about hot-plug: the target connector must still exist, and the
workspace it is *currently showing* must really be empty (the screen may still
hold windows on another tag, and that must not block the restore).

It's a daemon rather than a wrapper around the `killactive` bind because windows
also close via the hyprbars close button and from inside the app (Ctrl+W,
File→Quit), and all of those should behave the same.

## Which screen a workspace block belongs to

Each screen owns a block of 12 workspaces — monitors sorted by Hyprland id,
rank *r* → offset *r*×12, so local tag 1..12 is global workspace off+1..off+12
(laptop 1-12, external 13-24). `hypr-workspace`, `hypr-state.sh` and
`hypr-scroll.sh` all derive it that way, from `HYPR_WS_PER_MON` in
`bin/hypr-lib.sh`.

Hyprland has to be told the same thing, so a workspace lands on the screen it
belongs to instead of following focus — but its rule can only name a
**connector**: `workspace = 13, monitor:DP-2`. A connector name is not a rank.
Put the same monitor on another port — a dock, the other side of the laptop —
and it comes up as `DP-5`, all twelve rules stop matching, and the compositor
and the scripts disagree about the second screen. Everything visible breaks at
once: the screen gets no `default:true` so Hyprland parks it on the first free
workspace (25, outside its own block) and the bar, drawing tags 13-24, shows
**no tags at all**; `mod+shift+N` moves a window to 14 but nothing pulls 14
onto that screen; and an unpinned workspace follows focus, so focus drifts back
to the laptop and the next number key acts on the laptop's block.

`bin/hypr-workspace-blocks --watch` writes those rules instead, from the live
monitor list, where rank is known — nothing in the config names a connector.
It also switches a screen that is showing a workspace outside its own block
onto its first tag, which is the state a monitor is in for the moment between
appearing and being pinned.

It listens for `configreloaded` as well as the monitor events: `hyprctl reload`
re-reads the config from disk and drops every runtime `keyword` with it, and
`bin/theme` reloads on every dark/light switch.

## Directional keys: monitors across, workspaces down

`mod+h/j/k/l` is one grid, not four separate keys. Screens sit side by side, so
the horizontal axis is the monitors; each screen owns a block of 12 workspaces
(above), so that block is the vertical axis. `mod+l` walks right until it runs
out of screen and then crosses to the next one; `mod+j` walks down until it
runs out of window and then drops to the next workspace on the screen you are
on. `mod+ctrl+shift+h/j/k/l` throws the focused window across the same grid.

`hypr-focus-dir` tries three things in order: a neighbouring window on this
workspace, the monitor that way, then — for `u`/`d` only — the next workspace
in the block, delegated to `hypr-workspace switch-dir`. The monitor probe still
runs first vertically, so a genuinely stacked pair of screens keeps working and
only falls through to the block when there is nothing above or below. The
horizontal keys deliberately do **not** fall through to workspaces; that
asymmetry is the whole model.

Two rules make the vertical steps feel like the bar looks:

- **Only tags the taskbar draws are stepped through** — populated, or the
  active one, the same set `hypr-state.sh` calls `tag_visible`. Walking all
  twelve would put four empty workspaces between tag 1 and tag 5.
- **No wrap.** `mod+h` at the outermost screen is inert, so `mod+k` at the top
  of the block is too. Wrapping turns one keypress too many into a silent jump
  across the whole block with no edge to feel.

`move-dir` breaks the symmetry in exactly one place: at the end of the column
it opens the next tag rather than doing nothing, because the window being moved
is itself what populates it — otherwise a screen holding one workspace could
never push a window onto a second. Since the new tag is inside the screen's own
block, `hypr-workspace-blocks` has already pinned it to that screen.

Because nearly every window is maximized (below), stacked windows share a
centre and fail `hypr-focus-dir`'s deadzone test, so in practice `mod+j/k`
changes workspace far more often than it moves focus within one. `mod+Tab`
remains the way through a pile.

## Windows on a screen that goes away

The rank comes from the monitor's position among the **currently connected**
monitors, so unplugging a screen renumbers every block after it. Unplug the
external and Hyprland moves its workspaces — windows intact — onto a surviving
screen, but nothing computes offset 12 any more:

| reaches | before unplug | after |
| --- | --- | --- |
| number keys | 1-12 and 13-24 | 1-12 |
| bar tags / taskbar | both blocks | 1-12 |
| bar scroll | within either block | within 1-12 |

The windows are alive and one `hyprctl dispatch 'hl.dsp.focus({ workspace = 13 })'` away, but no
binding gets you there. Only Alt-Tab still finds them — its MRU spans every
client regardless of workspace — and once you land on ws 13 the bar shows no
tag focused, because the workspace is out of its range.

Closing the lid does the same thing from the other end: `eDP-1` goes away,
every surviving rank drops by one, and it's the *external's* block that falls
out of range.

`bin/hypr-adopt-orphans --watch` (a `monitoradded`/`monitorremoved` listener)
closes the hole with one rule: **a window outside the range the live monitors
can address moves to the same tag on the screen it is on now.** External tag 3
merges into laptop tag 3 — same number, so it's findable without being told,
and windows that were grouped stay grouped. Written as "outside the live
range" rather than "was on the screen that went away", the rule also covers
the lid-close renumbering and a middle monitor of three leaving.

Each adoption is recorded in `~/.cache/hypr-orphan-windows` (window → where it
came from, where it was put), so replugging sends the windows home. A record
is honoured only while the window is still on the tag it was merged into: move
it yourself while undocked and it's yours to keep. Records are dropped when
used, when the window closes, and when you move it, so nothing accumulates —
and a file left by a previous session matches no live address, so it clears
itself. The class is compared alongside the address because Hyprland addresses
are pointers and a closed window's address can be reissued to a new one.

Run it with no arguments for a one-shot "gather my lost windows" — a pass is
idempotent and a no-op whenever everything is already in range.

## A monitor switched off at its power button

Pressing the power button on an external monitor often tells the computer
nothing. Measured on two Philips 243V7 behind a ThinkPad USB-C dock (MST): the
connector stayed `connected`, no hotplug event, no kernel log line, the EDID
still readable. Hyprland keeps the dark panel as a screen, with its
workspaces, its bar and the cursor wandering onto it.

The monitor itself does answer differently, over DDC/CI (the control channel
brightness tools use, an i2c bus on the same cable): one that is on answers
questions, one that is off doesn't. `bin/hypr-screen-power` asks every
external monitor every 2 seconds and keeps the silent ones in a list in
Hyprland's per-instance runtime dir; `lua/screen-power.lua` disables the
listed outputs and gives the others their config rule back. A disabled output
is an unplug to everything else, so the section above applies unchanged:
windows merge into the remaining screen and go home when the monitor returns.

- **"Doesn't answer" does not read as silence.** Behind the MST dock, a read
  from a switched-off monitor returns whatever that monitor last said,
  replayed by the dock, frozen and a few bytes out of line
  (`00 01 00 05 00 01 67 00 …`, cut from `6e 88 02 00 d6 01 00 05 00 01 67`) —
  all zeros only until the first successful read on that bus. The replay
  carries a valid checksum for the frame it was cut from and says "power mode
  1", so a parser forgiving enough to accept misaligned frames keeps a dark
  monitor on the desktop. A replay can't follow the conversation, though: each
  round asks for two different features (power mode `0xD6`, brightness `0x10`)
  and the monitor is alive only if each reply is whole, aligned and names the
  feature its question did.
- **Asleep looks like off.** With no signal a monitor reports mode `4` for a
  few seconds and then stops answering. A monitor being switched on is awake
  for its first ten seconds or so, which is how one we disabled is noticed
  coming back — but that window can be missed during suspend or idle blanking.
  So nothing is judged while the screens are blanked, and after blanking or
  suspend the daemon switches everything it held off back on and judges
  afresh. A monitor that really is off is a ghost for about half a minute
  after each wake.
- **Four misses in a row to drop, one answer to restore, and a 20s settling
  period** after a monitor appears, the machine wakes, or any output is
  switched. Misses inside the settling period don't count at all: a monitor
  coming up misses a few rounds (each can take seconds to time out), and
  letting those wait for the period to end dropped a monitor that was on.
  Every counted miss is logged with the bytes that were read.
- **Never the last enabled screen.**
- **MST outputs have no `ddc` link in sysfs.** Their i2c adapter is named
  `DPMST` and hangs off the GPU, so the bus is matched by reading the EDID
  over it and comparing with the connector's. It has to be one combined
  write+read transaction (`I2C_RDWR`); separate calls return garbage.
- **The list is re-applied on config load**, because a reload starts from the
  config's monitor rules and would switch a dark monitor back on.
- **Needs `udev/60-saneland-ddc.rules`** (i2c devices are root-only). Without
  it the daemon logs that once and exits. Log:
  `$XDG_RUNTIME_DIR/hypr-screen-power.log`; `hypr-screen-power --probe` prints
  what each monitor answers right now.

## `hyprctl` from a stale shell

`hyprctl` targets a compositor via `$HYPRLAND_INSTANCE_SIGNATURE`, captured at
process start. If Hyprland restarts under a long-lived shell the signature goes
stale and every `hyprctl` fails with "Couldn't connect to …/.socket.sock".
Resolve the live one with **`hyprsig`** (reads `hyprctl instances`, which needs
no signature):

```bash
eval "$(hyprsig -x)"                                  # fix the current shell
HYPRLAND_INSTANCE_SIGNATURE=$(hyprsig) hyprctl …      # one-off
```

## Killable event loops

Several daemons here follow Hyprland's event socket. The obvious shape is
wrong:

```bash
ncat -U "$sock" | while IFS= read -r line; do …; done   # DON'T
```

`kill <daemon>` then does one of two bad things. With no trap installed the
main shell dies immediately but `ncat` and the loop subshell are orphaned and
**keep running** — measured: a test daemon in this shape went on appending
output after its main pid was gone, so a "stopped" `hypr-raise-focused` would
still be dispatching `alterzorder` on every focus change. With a trap installed
it is worse: bash defers a trapped signal until the current foreground command
finishes, and a pipeline of external commands never gets interrupted, so the
signal is swallowed outright and only `kill -9` (or killing the whole process
group, so `ncat` gets it too and the pipeline ends on its own) works.

Read from a fd instead:

```bash
exec 3< <(ncat -U "$sock")
ncat_pid=$!                       # bash ≥5.1 sets $! for a process substitution
trap 'kill $ncat_pid 2>/dev/null' EXIT
trap 'exit' INT TERM              # a signal trap that does not exit just resumes
while IFS= read -r line <&3; do … done
```

The shell now blocks in the `read` **builtin**, which a signal does interrupt,
and the loop runs in the main shell rather than a subshell — one process fewer
and any state it keeps lives where the rest of the script can see it.

That block is `hypr_events_open` in `bin/hypr-lib.sh`; nothing spells it out
by hand any more. Used by `hypr-max-on-open`, `hypr-window-order`,
`hypr-raise-focused`, `hypr-keep-screen-focus`, `hypr-adopt-orphans --watch`,
`hypr-workspace-blocks --watch`, `hypr-wallpaper-rotate`, `hypr-state.sh` and
`eww-bars.sh --watch`. `hypr-notify-focus` builds the same shape itself because
it merges a second stream (D-Bus) onto the fd.

`popup-toggle.sh` deliberately keeps the pipeline form: its listener is a
one-shot that exits from inside the loop on the first `activewindow`, and the
comment there explains why the close action has to be inline. It installs no
trap, so a `kill` of the backgrounded subshell works; the orphaned `ncat` reaps
itself on its next write.

## Theme system

`theme dark|light` switches the desktop-shell apps at once with a
**symlink-swap**: each app keeps `config-dark.<ext>` and `config-light.<ext>`
and a `config.<ext>` symlink pointing at the active one. `theme` flips the
symlinks and reloads each daemon — eww (full restart, see below), swaync, rofi.

GTK is handled differently: dark links a settings/CSS override, light removes
it (falling back to the system light theme), and `gsettings` sets the
color-scheme / theme / icon set so portal-aware apps (Firefox, Thunderbird,
file dialogs) follow along. It uses `prefer-light` rather than `default` so the
portal exposes `org.freedesktop.appearance color-scheme = 2` — apps like Qt
6.5+ and Telegram treat `0` ("no preference") as "don't change" and would
otherwise stay dark.

Qt apps read that same portal preference through `QT_QPA_PLATFORMTHEME=
xdgdesktopportal` (set in `hyprland.lua`); without a platform theme Qt reports
"no preference" and KDE apps on their "Default" color scheme always pick Breeze
Light. KDE apps also read colors from `~/.config/kdeglobals` at startup, before
their scheme loads, and Dolphin's file list keeps those, so `theme` copies the
matching Breeze scheme (`config/saneland/kde-colors/`, copies of the ones built
into libKF6ColorScheme) into `kdeglobals` the way Plasma does. Running KDE apps
keep their colors until restarted.

The eww restart is required because eww 0.5 caches its CSS provider for the
daemon's lifetime — `eww reload` re-reads the SCSS but window background colors
stick, so `theme` does a full `eww kill` + `eww open bar` (detached via
`setsid -f`).

The active theme is also written to `~/.cache/current-theme` for anything else
you want to follow it.

## Wallpapers (awww)

Per-theme image pools live in `~/.config/hypr/wallpapers/{dark,light}/`.

- `hypr-wallpaper [scheme]` picks a random image from that pool and crossfades
  to it, avoiding an immediate repeat.
- `hypr-wallpaper-rotate` is a flock singleton timer (started from
  `hyprland.lua`) that re-runs `hypr-wallpaper` every interval for whatever
  theme is active, and paints once at login.
- `hypr-wallpaper-rotate next` (**mod+b**) jumps to the next image now. It
  signals the loop rather than painting directly, so the interval restarts from
  the manual change instead of firing again moments later. The loop is found
  through a PID file in `$XDG_RUNTIME_DIR`: `comm` truncates at 15 characters,
  so `pkill -x hypr-wallpaper-rotate` never matches it, and `pkill -f` would
  match the signalling process too.
- `hypr-wallpaper repaint` re-applies the image that's already showing instead
  of picking a new one. The rotator runs it from a `socket2` watcher on every
  `monitoradded`, because **a screen connected after the last paint gets no
  wallpaper**: awww-daemon gives the new output a surface but leaves it empty,
  and Hyprland's own built-in wallpaper shows through. `awww img` only reaches
  the outputs that exist when it runs. Re-applying the *current* image (rather
  than picking) means plugging in a screen doesn't reshuffle the one you were
  already looking at.
- `theme` calls `hypr-wallpaper "$scheme"` on each switch to repaint at once.

The daemon is `awww-daemon` (a `hyprland.start` autostart in `hyprland.lua`); there is no config
file — the fade lives in the `TRANSITION` array at the top of `hypr-wallpaper`
and is passed per-call.

> **Why not hyprpaper?** It has no transition support of any kind, so every
> rotation tick is a single-frame repaint that reads as a flash. awww (the
> renamed swww) crossfades, which is the whole reason for the swap. The **login
> screen still uses hyprpaper** — see `greeter/wallpaper.sh` — because it paints
> one static image once and has nothing to transition between.
>
> **Naming:** swww renamed itself to awww at 0.12 and the binaries went with it
> (`awww`, `awww-daemon`). Distros below that ship them as `swww`/`swww-daemon`;
> `MIN_VERSION` in `deps/manifest.sh` pins 0.12 for exactly this reason.

> **hyprpaper 0.8.4 quirk** (still relevant to the greeter): the hyprtoolkit
> rewrite ignores `wallpaper=` / `preload` in `hyprpaper.conf` and dropped the
> `preload`/`unload`/`listloaded` IPC subcommands. Only
> `hyprctl hyprpaper wallpaper ,<path>` works (it auto-loads the image). So
> `/etc/greetd/hyprpaper.conf` only turns IPC on and the paint happens from
> `/etc/greetd/saneland-greeter-wallpaper`.

> Both children in the loop are spawned with `9>&-`. Bash leaves fd 9 (the
> flock) inheritable, so a `sleep` orphaned by a compositor crash keeps holding
> the lock, and the next login's rotator finds it taken and silently gives up
> until the old sleep expires.
>
> The hot-plug watcher matches `monitoradded>>*`, not `monitoradded*` —
> Hyprland fires both `monitoradded` and `monitoraddedv2` for a single connect,
> and the loose glob would repaint twice.

## Auto-maximizing new windows

`bin/hypr-max-on-open` listens on Hyprland's event socket and decides how big a
new window should be. In order:

1. **`never`** in the policy (below) — don't touch it, don't remember it.
2. **Not a main window** — don't touch it. For most classes that means "not the
   only window of its class"; for a `multi` class it means "its title is on the
   `popup` list". See "one window at a time" below; this is the rule the rest of
   the section keeps referring back to.
3. **Remembered geometry** for the class *on the screen it opened on*, from
   `~/.cache/hypr-window-state/<class>.json`. This wins over the policy: it is a
   decision you already made about this exact app. See "one geometry per
   screen" below.
4. **`always`** in the policy — maximize to the work area of the monitor the
   window opened on.
5. Otherwise the window keeps the size it asked for.

The policy is data, not code: `config/hypr/window-policy.conf` (tracked,
generic app families) and `window-policy.local.conf` (git-ignored, this
machine). `mod+Alt+m` flips the focused window's class between `always` and
`leave`; `hypr-window-policy show|list|forget|remember` covers the rest.

**One window at a time.** Automatic sizing — the restore, the maximize *and* the
saving — only ever applies to a window that is the only one of its class at that
moment (`alone_of_class`). A second window of an app is a dialog far more often
than it is a second main window: GIMP's Preferences and Export As, Thunderbird's
event details.

This one rule replaced two mechanisms that both tried to answer "is this a main
window?" and both had to be taught app by app: a per-app title classifier
(`classify_by_title`, which knew about browser and Thunderbird titles) and a
"did it open at ≥60% of the work area" size test. Neither could scale — the
classifier needed a new arm for every app, and the size test is blind to a large
dialog. GIMP made both fail at once: every window it opens is app-id `gimp`, so
its remembered full-screen geometry was being applied to every dialog it
showed, and Preferences is ~70% of the laptop work area, big enough to pass the
size test too.

The cost is that a second window of an app that doesn't remember its own size
opens small. `mod+m` sizes that window, and `mod+Alt+Shift+m`
(`hypr-window-policy remember`) records a geometry for the class deliberately.

**…except for a `multi` class.** For a browser the rule above is simply wrong:
its windows are all real main windows, so with four of them open not one could
ever be sized on open or remembered on close, because none is ever alone. A class
listed as `multi` in the policy is treated as if every window were the only one.

That exemption is why `popup` exists. A browser *does* have windows that aren't
browsing windows wearing the same class — Picture-in-Picture, the bookmarks
Library, an extension detached into its own window — and they must not be
maximized on open, nor **remembered**: a detached Bitwarden popup once left
`waterfox.json` holding a centred 1152x744, and every browser start came back
that size. Only a title separates them, so `multi` classes are the one place a
title is consulted, against the `popup` list. That is the old classifier's
knowledge, but as data in `window-policy.conf` rather than a case arm in the
daemon — and anchored, so a page titled `Library — Waterfox` stays a browsing
window while the bookmarks window (`Library`) does not. Everything not marked
`multi` needs no per-app knowledge at all.

`is_main` in `hypr-max-on-open` holds both readings and is asked at all three
points: on open, on close, and by the resize poller (which passes the count it
already has, so the common path costs no extra query).

Nothing you do by hand is gated: `mod+m`, `mod+c`, the snaps, an app's own
maximize button and moving a window between screens all act on whatever window
you point them at.

**Why a list and not a heuristic.** There is no way to ask a Wayland client
whether it is a dialog. `hyprctl clients` exposes no parent window, no window
type and no size hints; `xdgTag` and `contentType` are in the JSON but
`match:xdgTag` is rejected as an invalid windowrule field (0.55.4); and the X11
answers (`_NET_WM_WINDOW_TYPE`, `WM_TRANSIENT_FOR`, `WM_NORMAL_HINTS`) only
exist for XWayland windows. This config used to maximize the first window of
every class, which is why password prompts and file choosers came up
full-screen.

**Why a daemon and not a windowrule.** `size 100% 100%` parses but does nothing
in 0.55.4, and percentages are relative to the *monitor*, so they would ignore
the 30px eww bar; absolute pixels can't serve two outputs of different sizes,
and rules can't match on which monitor a window opened on. The cost is a
one-frame flash on apps that would otherwise be sized before first paint.

**A geometry has to be re-asserted, not just applied.** Under xdg-shell a
configure for a window that is neither maximized nor fullscreen is a
*suggestion* — the client may commit whatever size it likes. A window that is
still sizing itself when the geometry lands therefore keeps only the part it
had already finished with. Firefox-family browsers restore `sizemode=maximized`
plus a stored size from their profile and grow through several sizes in the
first ~250ms, so a browser that was closed maximized came back **full height
and short in width** (measured on Waterfox: asked 1440x930, got 1190x930 — the
height taken, the width discarded). `apply_and_settle` re-checks and re-applies
on a 0.15/0.35/0.7/1.2s schedule, stopping at the first check that matches, so
a client that simply obeys costs one extra `hyprctl clients`. The same loop is
what distinguishes a slow starter from a client that will never comply.

Two self-corrections keep the list small:

- **Refused maximizes are learned.** A client with fixed size constraints
  (`resizable=false`, so `min_size == max_size`) silently keeps its own size —
  Hyprland then reports the client's real geometry, not the box it was handed.
  When that happens (still under 90% of the work area after `apply_and_settle`
  has used up every retry) the class is demoted to `leave` in the local file so
  it never flashes again. It won't overwrite a rule you wrote yourself.
- **Geometry is persisted on resize, not just on close.** Hyprland's event
  socket has no resize event, so the 2s clients poll doubles as the change
  detector: a new geometry is written once it has held still for two ticks — and
  only while it is the app's only window, the same gate as everywhere else (the
  poll counts the class in its own snapshot, so this costs no extra query).
  A window you never touch is never written from there — it still goes through
  the close-time path, which only saves the last window of a class.
- **…except while the monitors are settling.** Unplug an output and Hyprland
  moves every workspace on it to a surviving screen, resizing the windows to
  fit. To the poller that is indistinguishable from you resizing them, so a
  dock cycle used to overwrite the remembered geometry of everything that got
  shuffled — measured: kitty and Telegram lost their half-screen snaps on the
  second monitor and came back remembered as full-screen on the laptop. A
  `monitoradded`/`monitorremoved` event now touches a marker file, and for the
  next 5s the poller *adopts* each new geometry as its baseline instead of
  writing it (so nothing is written when the window closes either), and the
  close-time save is skipped as well.

**One remembered geometry per screen.** A size in pixels means different things
on different monitors, so one number per class cannot serve two of them. With a
single entry (schema v2), a browser closed maximized on the 1440-wide laptop
reopened 1440 wide on the 1920-wide Dell; maximizing it there wrote 1920 back
for every screen, which the laptop then clamped to 1440 on the next open and
saved again — a permanent ping-pong in which neither screen was ever right.

Schema v3 keys the geometry by connector name and records the work area it was
measured in:

```json
{"v": 3, "last": "eDP-1", "mons": {
  "eDP-1": {"width": 1440, "height": 930, "x": 0, "y": 0, "aw": 1440, "ah": 930},
  "DP-2":  {"width": 954, "height": 1044, "x": 963, "y": 3, "aw": 1920, "ah": 1050}}}
```

A window opening on a screen it has been on before gets that screen's own
geometry, and closing it there writes only that screen's entry. On a screen it
has *never* been on, the most recent entry is reinterpreted for this one by
`reanchor_axis`, which is what `aw`/`ah` are for: they turn "1440 px wide" back
into "as wide as the screen". Per axis, each edge of the saved geometry is
matched against the work-area boundaries and the midline; if both land on one,
the geometry is rebuilt from this screen's equivalents, keeping whatever inset
it had — which reproduces `hypr-snap-window`'s 3px border exactly, so a right
half on the Dell reopens as a right half on the laptop. (That inset is also why
the tolerance here is 8px and not `geom_tolerance`: a snapped half is
`work_w/2 - 6` wide and still means "half".)

An edge matching nothing is a size you dialled in by hand, and that is meant
literally — a window you shrank to 900px wants to be 900px on the 4K screen
too, not 60% of it. Only its position is remapped, proportionally to the free
space around it, so a centred window stays centred and one parked against an
edge stays there.

v2 files are still read and are upgraded the next time the window is saved — no
cache wipe. But "the next save" can be a long way off, because a geometry is
only written when the class has one window left: a terminal or a chat app you
always keep one window of stays v2 for as long as you keep it open, and kitty
went on opening laptop-sized on the Dell long after the browser had sorted
itself out. So a v2 entry's screen is inferred instead — a
geometry must have *fit* on the monitor it was saved on, so the smallest
connected work area it fits in is the candidate, which for the case that
matters (something saved filling its screen) is exact. The guess can be wrong
for a window that merely happens to be laptop-sized on the Dell, and that is
fine: it is legacy data, replaced by a real v3 entry the first time it saves.

`hypr-window-policy show <class>` prints one line per screen.

**A maximized or snapped window keeps its shape when it changes screen.** Moving
a window doesn't resize it, so one maximized on the laptop arrives on the Dell
still 1440x930, with a band of desktop down two sides, and one maximized on the
Dell arrives on the laptop 1920x1050, hanging off the edges. The `movewindow`
handler gives it the new screen's equivalent instead, so `mod+Ctrl+Shift+h/j/k/l`
keeps it looking right in both directions — including shrinking it back on the
way to the smaller screen.

Nothing has to be tracked to know what it was, because both shapes **are**
geometries rather than states: mod+m applies a work area (`hypr_fills_work_area`)
and `mod+Ctrl+h/j/k/l` applies half of one (`hypr_snap_axes`), so a window
wearing some **other** connected screen's rectangle was in that shape there a
moment ago, and that alone is the signal. `.monitor` is already the destination
when the event arrives — verified by querying on the event itself — so there is
no address→monitor map to keep either. A window already wearing a rectangle of
the screen it just landed on is left alone, which covers every move that stayed
on one monitor (`mod+Shift+<tag>`) and every move between two screens of the same
size; so are tiled windows, which the layout re-tiles anyway, and real
fullscreen, which Hyprland re-applies per monitor.

A snap needs one thing a maximize doesn't: its **side**. The size says which axis
was halved — half on one axis and full on the other is an edge half, half on both
is a corner quarter — but a left and a right half are the same rectangle in
different places, so which one it was has to come from where the window sits.
Measured on this machine, Hyprland re-places a floating window at the same offset
*into* the new monitor and clamps it inward when it no longer fits: a right half
off the 1920-wide Dell lands hard against the laptop's right edge (x=483 for a
954-wide window on a 1440-wide work area), and a 1044-tall one clamps to y=−117.
So the window's centre is compared against the midline of whichever screen is
*smaller* on that axis — the source's when the offset survived intact, the
destination's when the clamp is what positioned it, which is the same test
written once (`near_side`). It cannot tell apart a window wider than the whole
destination work area, where a left and a right half clamp to identical pixels;
that needs one screen to be roughly twice the other on that axis.

The rectangle itself comes from `hypr_snap_geom` in the shared lib, applied by
`hypr_set_snap`, which `hypr-snap-window` also calls — so a snap redone on
another screen is the same pixels the shortcut would have produced there, chrome
included. `hypr-snap-window` is left holding only the part that is really its
own: turning a keypress (and a second one within 1.5s) into a side.

It is a handler on the event rather than a wrapper around the two move binds
because Hyprland posts `movewindow` from the one function that reassigns a
window's workspace, so dragging a window across the monitor boundary goes
through it too.

## Zoom: why super+scroll needed two different mechanisms

The magnifier (`hypr-zoom`, super+scroll) drives Hyprland's own
`cursor:zoom_factor`. Two compositor details shaped everything around it, and
both first showed up as the same symptom — the window under the cursor
scrolling while the screen zoomed.

**`binds:scroll_event_delay` forwards the events it suppresses.** It reads like
a debounce for scroll binds (default 300ms), but
`CKeybindManager::onAxisEvent` returns `true` while the timer is unexpired, and
`CInputManager::onMouseWheel` treats that return value as *pass the event to
the client*. A bind only consumes an event it actually handled. So at the
default you get one zoom step per 300ms and every other scroll event is
delivered to the surface under the cursor. Setting it to `0` is what makes
super+scroll swallow the wheel; it is safe globally here because the zoom binds
are the only scroll binds in the config (the bar's scroll-to-switch-workspaces
is an eww `:onscroll` handler on a layer surface, which never went through this
timer and keeps its own debounce in `eww/scripts/hypr-scroll.sh`).

**With the delay at 0, one notch is many events.** Keybind dispatch runs per
axis event, and a high-resolution wheel (`REL_WHEEL_HI_RES`, which libinput
delivers as v120 fractions) produces roughly 8-15 of them per physical detent.
So `hypr-zoom` is written for a burst: its step is per event and small
(~1.05, ≈1.48 per notch), and the work splits into *accumulate* under a lock —
every copy of the script, because unserialized read-modify-write silently drops
half the scroll — and *push*, which one copy at a time does while re-reading the
accumulated value, collapsing a burst into a handful of `hyprctl` calls. One
serialized `hyprctl` per event was correct but measured 153ms for 16 events,
i.e. a visible catch-up after every flick. Between bursts (0.5s of quiet, the
same timeout libinput and Hyprland use for their own scroll accumulators) the
script re-reads the compositor, so `hyprctl reload`, super+0 or a manual
`zoom_factor` change can't leave it zooming from a factor that no longer exists.

**Speed comes from the gap between events, smoothness from the compositor.**
The same timestamp that decides the re-read is also the velocity signal: the
step is raised to a boost derived from the gap since the previous event (no
boost at 25ms or slower, up to 2.5× the exponent at the ~8ms the wheel manages
flat out), so a flick crosses the range while a slow turn still lands on an
aimable level. This works because the wheel reports at a fixed rate and encodes
speed as bigger v120 fractions per report — spinning faster means more events
per second, not more events per notch. The gliding between levels is none of
the script's doing: setting `cursor.zoom_factor` (`hyprctl eval
'hl.config({ cursor = { zoom_factor = N } })'`; 0.57 removed `hyprctl keyword`)
assigns to an animated variable (each monitor's `m_cursorZoom`, via the
`REFRESH_CURSOR_ZOOMS` prop refresh), so it is the `zoomFactor` `hl.animation`
in `hyprland.lua` that interpolates, and
without that line the node inherits `global` at speed 0 and every step snaps.
200ms is deliberately short: each event re-aims the goal mid-flight, so a long
curve keeps travelling after you stop scrolling and reads as lag.

**Touchpad scroll can't reach a bind at all, and can't reach a gesture
either.** `onAxisEvent` only looks at events whose source is
`WL_POINTER_AXIS_SOURCE_WHEEL`; touchpad scrolling is `SOURCE_FINGER`, which in
the whole tree is read for nothing but the scroll factor and pointer-frame
deferral. And the gesture system is fed exclusively by libinput's swipe and
pinch events, never by axis events — while libinput reserves two-finger motion
for scrolling and only reports swipes from three fingers up. So a
super+two-finger-scroll zoom is not a config gap, it is an event that neither
path is offered; the only hook that sees it is the cancellable
`input.mouse.axis` bus event, i.e. a compiled plugin.

The touchpad uses trackpad gestures instead, in two flavours:

- `gesture = 2, pinch, mod:SUPER, cursorZoom, 1, live` — continuous, tracking
  the pinch and anchored at the cursor. `mod:SUPER` is what keeps apps' own
  pinch-zoom intact, since gesture matching compares the modifier mask exactly.
- `gesture = 3, up|down, cursorZoom, 1.4|0.714, mult` — one step per
  three-finger vertical swipe, no modifier. `mult` fires when the swipe is
  recognised (~5px in) rather than on release, which is why it isn't a
  `dispatcher` gesture calling `hypr-zoom`: `CDispatcherTrackpadGesture`
  dispatches from `end()`. The factors are inverses so up-then-down lands back
  on exactly 1:1 via the gesture's own clamp, and swipe direction is raw finger
  motion, unaffected by `natural_scroll` (that inverts scroll axis events, not
  gesture deltas). Note `mult` walks every monitor, where the wheel and pinch
  paths zoom only the one under the cursor.

**The keyboard binds are spelled `equal`, not `plus`.** Bind matching resolves
a keycode through an xkb state that `CKeybindManager` creates fresh and never
feeds modifier updates to, so it always sees the unshifted symbol —
`SUPER SHIFT, plus` can't fire, while `SUPER SHIFT, equal` does. They are
`repeating` binds with a per-press step of 1.1, which also lands outside the velocity
boost: repeats arrive 40ms apart at the default 25/s rate, slower than the 25ms
knee, so a held key zooms at a constant rate while a flicked wheel accelerates.

The seam between the wheel and the gestures: a gesture moves the monitor's zoom
as compositor state without updating `cursor:zoom_factor`, and nothing exposes that value (not
even `hyprctl monitors`), so the first wheel notch after a pinch jumps to
whatever the wheel path last knew. super+0 resets either one.

## hyprbars

Hyprland draws no title bars by default. The `plugin.hyprbars` table (plus
`hl.plugin.hyprbars.add_button` calls) in `hyprland.lua` adds a per-window bar with clickable close/maximize buttons (touchpad-friendly
window closing).

The bar shows **only on free-floating windows** — snapped and maximized windows
get none. The bar renders above the window content, so on top/maximized windows
(the eww bar reserves the *bottom* edge, `RES_TOP = 0`) it clips off the top of
the screen anyway, and on bottom snaps it used to appear as a stray mid-screen
titlebar. To make it deterministic, the window-management helpers tag snapped
and maximized windows `nobar` (via `hypr_chrome` in `bin/hypr-window-lib.sh` —
the `max` and `snap` looks add the tag, the `normal` look removes it), and this
window rule hides the bar on anything carrying it:

```
hl.window_rule({ name = "nobar", match = { tag = "nobar" }, ["hyprbars:no_bar"] = true })
```

So: bar on free floats (dialogs, `mod+c` center), no bar on snapped
(`mod+Ctrl+h/j/k/l`) or maximized windows.

It's a **compiled plugin pinned to the Hyprland ABI** — after every `hyprland`
upgrade it silently fails to load until rebuilt:

```bash
hyprpm update    # re-sync headers to the new Hyprland, rebuild plugins
hyprpm list      # confirm hyprbars is enabled
```

`bin/hypr-plugins-load` (a `hyprland.start` autostart in `hyprland.lua`) runs
`hyprpm reload` to load enabled plugins at login, and turns a failure into a
critical swaync notification — hyprpm's own message goes to Hyprland's overlay,
which keeps nothing, so a missed "run hyprpm update" would otherwise be gone. Plugin option keys and the `hyprbars:no_bar` effect
only exist once the plugin is loaded, so `hyprland.lua` applies them behind an
`hl.get_loaded_plugins()` check — skipped on the first pass, applied when the
plugin load re-runs the config. Button glyphs need JetBrainsMono Nerd Font.

## Workspace overview (hyprexpo)

`mod+x` (or a four-finger swipe up) opens an exposé: every screen shows its
own block of 12 tags as a 4x3 grid of live thumbnails. Click a tile to switch,
drag a window thumbnail onto another tile to move it, Escape to back out. It is
the `hyprexpo` plugin — from the **sandwichfarm/hyprexpo** fork, since upstream
dropped it from hyprwm/hyprland-plugins in May 2026 — configured in the
`plugin.hyprexpo` table in `hyprland.lua`.

Three choices make it fit the per-screen tag scheme instead of fighting it:

- **A fixed grid, empty tags included** (`columns = 4`, `rows = 3`,
  `skip_empty = 0`, `dynamic_grid = 0`). The tiles then sit where the keys are
  — 1234 / qwer / asdf — and each tile is labelled with its key
  (`label_token_map`), not the global workspace id. The plugin's dynamic modes
  collapse the grid to populated tags, which would move tiles around between
  openings and break the key ↔ tile mapping.
- **`workspace_method = center current`**, which bounds a screen's grid to the
  workspaces that exist on it plus the ids *reserved* for it by
  workspace rules that name a monitor. Those are exactly the rules
  `hypr-workspace-blocks` issues at runtime ("Which screen a workspace block
  belongs to" above), so a 12-tile grid over a 12-id range is pinned to the
  block: laptop 1-12, external 13-24. Nothing here names a connector, for the
  same reason `local.lua` doesn't.
- **A `hyprexpo` submap** with the plugin's `number_key_mode = passthrough`.
  The plugin enters that submap on open and resets it on close, so plain tag
  keys (and the same keys with mod held) select tiles via `kb_selecti`, whose
  argument is a 1-based tile *position* — in a fixed grid, the local tag.
  `h/j/k/l` walk the grid, Return confirms. In the plugin's own `workspace`
  digit mode a bare `1` would mean *global* workspace 1 on every screen.

`toggle all` opens it on every screen at once; selecting on one screen closes
them all and switches only that screen, matching how mod+1..f act on the
screen holding the focused window.

Same compiled-plugin caveat as hyprbars: rebuild with `hyprpm update` after
every Hyprland upgrade. Its keys call `hl.plugin.hyprexpo.*` from inside a
function, so the lookup happens on keypress rather than while the config is
parsed — before `hyprpm reload` has loaded the plugin, that table doesn't
exist yet. If mod+x does nothing, `hyprctl plugin list` says whether the
plugin loaded.

## Electron secret storage

Electron apps pick their `--password-store` backend from
`XDG_CURRENT_DESKTOP`, which is `Hyprland` here — a string Electron doesn't
recognize, so it falls back to `basic_text` (encryption key stored obfuscated
in a plain file). Force the backend in the launcher instead, e.g. a user
desktop override with `Exec=… --password-store=gnome-libsecret`, for any
Electron app that stores secrets.
