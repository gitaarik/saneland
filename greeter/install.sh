#!/usr/bin/env bash
#
# greeter/install.sh — install saneland's login screen (greetd + Hyprland + ReGreet).
#
# This is the ONE part of saneland that touches the system outside your home
# directory, which is why it's opt-in and separate from the top-level
# install.sh. It writes to /etc/greetd, /usr/share/backgrounds and
# /var/lib/greetd, adds one systemd service (saneland-lid-guard, see
# lid-guard.sh), and it needs root.
#
# What it's for: the stock `cage -s -- regreet` greeter spans every connected
# monitor as one surface, so the login box lands on the seam between screens.
# This replaces cage with a stripped-down Hyprland that puts the login window
# on one screen and a wallpaper on the rest. See hyprland.lua for the details.
#
# Usage:
#   sudo ./greeter/install.sh                     install / re-run after a monitor change
#   sudo ./greeter/install.sh --monitor DP-1      pick the login screen explicitly
#   sudo ./greeter/install.sh --scale 1.3333333   shrink the login UI (see below)
#   sudo ./greeter/install.sh --wallpaper IMG     pick the background explicitly
#   sudo ./greeter/install.sh --dry-run           show what it would do
#   sudo ./greeter/install.sh --uninstall         put the previous greeter back
#
# Re-run it whenever you change your monitor layout: your hl.monitor({...})
# lines are copied out of ~/.config/hypr/local.lua at install time, not read
# live (the greeter runs as another user and can't see your home).
#
# --scale is for trying a size out; `v.greeter_scale = 1.3333333` in local.lua
# is the persistent form, and survives the re-runs above.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SRC="$REPO/greeter"
ETC=/etc/greetd
BACKGROUNDS=/usr/share/backgrounds
UNIT=/etc/systemd/system/saneland-lid-guard.service
STAMP=$(date +%Y%m%d-%H%M%S)

MONITOR=""; SCALE=""; WALLPAPER=""; DRY=0; UNINSTALL=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --monitor)   MONITOR=${2:?--monitor needs a name}; shift 2 ;;
    --scale)     SCALE=${2:?--scale needs a number}; shift 2 ;;
    --wallpaper) WALLPAPER=${2:?--wallpaper needs a path}; shift 2 ;;
    --dry-run)   DRY=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help)   sed -n '2,/^set /p' "$0" | sed 's/^# \?//; $d'; exit 0 ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 1 ;;
  esac
done

say()  { printf '  %s\n' "$*"; }
hdr()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [[ $DRY == 1 ]]; then say "would: $*"; else "$@"; fi; }

# did MSG — report something that actually happened. Silent under --dry-run,
# where `run` has already printed the "would:" line: a dry run that says
# "write /etc/greetd/hyprland.lua" reads like it wrote it.
did()  { [[ $DRY == 1 ]] || say "$*"; }

# write DEST < stdin — honours --dry-run, since `run` can't take a redirect.
write() {
  local dest=$1
  if [[ $DRY == 1 ]]; then cat >/dev/null; say "would: write $dest"; return; fi
  cat > "$dest"
  say "write $dest"
}

# back_up FILE — move an existing real file aside, once per run.
back_up() {
  [[ -e $1 ]] || return 0
  run cp -a "$1" "$1.bak-$STAMP"
  did "bak   $1 -> $1.bak-$STAMP"
}

[[ $EUID -eq 0 ]] || die "needs root — run it with sudo."

# The user whose monitor layout and wallpapers we copy. Under sudo that's
# SUDO_USER; a bare root shell has no way to know.
TARGET_USER=${SUDO_USER:-}
[[ -n $TARGET_USER && $TARGET_USER != root ]] ||
  die "run this with sudo from your normal user (SUDO_USER is how it finds your config)."
USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
[[ -d $USER_HOME ]] || die "no home directory for '$TARGET_USER'."

# --- uninstall -------------------------------------------------------------
if [[ $UNINSTALL == 1 ]]; then
  hdr "Restoring the previous greeter"
  [[ -f $ETC/config.toml.saneland-orig ]] ||
    die "no $ETC/config.toml.saneland-orig — nothing to restore from."
  back_up "$ETC/config.toml"
  run cp -a "$ETC/config.toml.saneland-orig" "$ETC/config.toml"
  did "restored $ETC/config.toml"
  if [[ -e $UNIT ]]; then
    run systemctl disable --now saneland-lid-guard.service
    run rm -f "$UNIT"
    run systemctl daemon-reload
    did "removed saneland-lid-guard.service"
  fi
  say ""
  say "Left in place (harmless — delete if you like): $ETC/hyprland.lua,"
  say "$ETC/machine.lua, $ETC/hyprpaper.conf, $ETC/saneland-greeter*,"
  say "$BACKGROUNDS/saneland-greeter.*"
  say ""
  say "Apply with:  sudo systemctl restart greetd     (ends your session!)"
  exit 0
fi

# --- preconditions ---------------------------------------------------------
hdr "Dependencies"
for bin in greetd regreet Hyprland hyprpaper hyprctl; do
  command -v "$bin" >/dev/null || die "'$bin' not found — install it first."
  say "ok    $bin"
done
[[ -f $ETC/config.toml ]] || die "$ETC/config.toml not found — is greetd installed?"
grep -q '^\[default_session\]' "$ETC/config.toml" ||
  die "$ETC/config.toml has no [default_session] section — patch its command line by hand."

# The account greetd runs the greeter as, read from its own config rather than
# assumed: distros don't all call it `greeter`.
GREETER_USER=$(sed -n 's/^[[:space:]]*user[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$ETC/config.toml" | head -1)
GREETER_USER=${GREETER_USER:-greeter}
id "$GREETER_USER" >/dev/null 2>&1 || die "greeter user '$GREETER_USER' does not exist."
say "ok    greeter user: $GREETER_USER"

# lua_str S — S as a double-quoted Lua string literal.
lua_str() {
  local s=${1//\\/\\\\}
  printf '"%s"' "${s//\"/\\\"}"
}

# lua_field LINE KEY — the value of `KEY = ...` inside a one-line Lua table
# call such as hl.monitor({ output = "eDP-1", scale = 1.5 }): a quoted
# string's contents, or a bare number/word as written. Empty if absent.
lua_field() {
  sed -n -E "s/.*[{,][[:space:]]*$2[[:space:]]*=[[:space:]]*(\"([^\"]*)\"|([^,}[:space:]]+)).*/\2\3/p" <<< "$1"
}

# --- which screen gets the login window ------------------------------------
hdr "Monitors"
LOCAL_LUA="$USER_HOME/.config/hypr/local.lua"

# Your session config is Lua too, so the lines go across verbatim: every
# hl.monitor({...}) call that sits on ONE line of local.lua (which is why
# local.lua.example asks for one per line). A call spread over several lines
# is skipped, and the greeter falls back to auto-detecting that display.
MONITOR_LINES=""
if [[ -r $LOCAL_LUA ]]; then
  MONITOR_LINES=$(grep -E '^[[:space:]]*hl\.monitor[[:space:]]*\(.*\)' "$LOCAL_LUA" |
                  sed -E 's/^[[:space:]]+//' || true)
fi
if [[ -z $MONITOR_LINES ]]; then
  say "no hl.monitor lines in $LOCAL_LUA — the greeter will auto-detect."
  say "(fine for one screen; add them there if a display needs a specific mode)"
else
  say "copying $(printf '%s\n' "$MONITOR_LINES" | wc -l) monitor line(s) from $LOCAL_LUA"
fi

# monitor_match LINE — the output a hl.monitor line matches (its `output`).
monitor_match() { lua_field "$1" output; }

# Preference order for the login screen: --monitor, then the first internal
# panel (eDP-*) named in your monitor lines, then the first connector-named
# line, then a live query of your running session, then the eDP-1 default.
#
# `desc:` matches are skipped on purpose: the window rule that pins the login
# window wants a connector name, and there's no guarantee a desc: string
# resolves to one at greeter time.
if [[ -z $MONITOR && -n $MONITOR_LINES ]]; then
  while IFS= read -r line; do
    m=$(monitor_match "$line")
    [[ $m == desc:* || -z $m ]] && continue
    [[ $m == eDP-* ]] && { MONITOR=$m; break; }
    [[ -z $MONITOR ]] && MONITOR=$m
  done <<< "$MONITOR_LINES"
fi
if [[ -z $MONITOR ]]; then
  # Ask the running session, if there is one.
  uid=$(id -u "$TARGET_USER")
  MONITOR=$(sudo -u "$TARGET_USER" XDG_RUNTIME_DIR="/run/user/$uid" \
              hyprctl monitors -j 2>/dev/null |
            sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1 || true)
fi
MONITOR=${MONITOR:-eDP-1}
say "login screen: $MONITOR"
say "(override with --monitor NAME; the others just show the wallpaper)"

# --- how big the login UI comes out ----------------------------------------
# ReGreet's box has no size of its own to tune: its width is fixed in logical
# pixels by GTK size requests, so the font size barely moves it (Cantarell 14
# and 11 render the same box, only with smaller text in it). What decides how
# large it LOOKS is the scale of the screen it's on — which the greeter takes
# from your session, where it's set for reading text all day rather than for
# one centred dialog. `v.greeter_scale` in local.lua (or --scale) overrides it
# for the login screen alone; every other display keeps its session scale.
#
# Hyprland only accepts a scale that divides the mode into a whole number of
# logical pixels, so the useful values are panel-specific — 2256x1504 takes
# 1.3333333 (1692x1128) and 1 but rejects 1.25. The check below says so before
# you find out from a greeter that ignored the line.
if [[ -z $SCALE && -r $LOCAL_LUA ]]; then
  SCALE=$(sed -n -E 's/^[[:space:]]*v\.greeter_scale[[:space:]]*=[[:space:]]*([0-9.]+).*/\1/p' \
            "$LOCAL_LUA" | tail -1)
fi

# The override repeats the main monitor's own rule with only the scale field
# swapped, so its mode and position survive; Hyprland applies the last matching
# rule, and machine.lua emits this one after the copied layout.
SCALE_LINE=""
if [[ -n $SCALE ]]; then
  base=""
  while IFS= read -r line; do
    [[ $(monitor_match "$line") == "$MONITOR" ]] && base=$line
  done <<< "$MONITOR_LINES"

  if [[ -n $base && -n $(lua_field "$base" scale) ]]; then
    SCALE_LINE=$(sed -E "s/([{,][[:space:]]*scale[[:space:]]*=[[:space:]]*)(\"[^\"]*\"|[^,}[:space:]]+)/\1$SCALE/" <<< "$base")

    # Warn, don't fail: the mode may be `preferred`, in which case there's
    # nothing to divide here and only the greeter itself can tell.
    mode=$(lua_field "$base" mode)
    if [[ $mode =~ ^([0-9]+)x([0-9]+) ]]; then
      # Whole number within a hair: a "clean" fractional scale is never exact
      # in decimal (2256 / 1.3333333 is 1692.00008, and Hyprland takes it).
      awk -v w="${BASH_REMATCH[1]}" -v h="${BASH_REMATCH[2]}" -v s="$SCALE" \
        'function off(v) { return (v - int(v + 0.5) < 0) ? int(v + 0.5) - v : v - int(v + 0.5) }
         BEGIN { exit (off(w/s) < 0.01 && off(h/s) < 0.01) ? 0 : 1 }' ||
        say "warn  $mode / $SCALE is not a whole number of logical pixels —" \
            "Hyprland may reject it"
    fi
  else
    SCALE_LINE="hl.monitor({ output = $(lua_str "$MONITOR"), mode = \"preferred\", position = \"auto\", scale = $SCALE })"
  fi
  say "login UI scale: $SCALE (your session's value applies everywhere else)"
fi

# Rendered here rather than inline in the heredoc below, which can't hold a
# multi-line ${VAR:+...}. Empty when there's no override, and then it collapses
# to the blank line that separates the monitor lines from the input block.
SCALE_BLOCK=""
if [[ -n $SCALE_LINE ]]; then
  printf -v SCALE_BLOCK '\n%s\n%s\n%s\n%s\n' \
    '-- v.greeter_scale: the rule above for main_monitor, repeated with only the' \
    '-- scale changed — the login box is a fixed size in LOGICAL pixels, so this' \
    '-- is what decides how big it comes out. The last matching rule wins.' \
    "$SCALE_LINE"
fi

# --- keyboard layout -------------------------------------------------------
# Copied from your session config so the password you type at the greeter is
# the password you think you're typing. local.lua wins over the base config.
# Both are Lua, so a line is `kb_layout = "us",` with maybe a `--` comment.
hdr "Keyboard"
KB=""
# The base config is split into modules (lua/settings.lua holds the input
# block), so those are read too.
for f in "$USER_HOME/.config/hypr/hyprland.lua" "$USER_HOME"/.config/hypr/lua/*.lua "$LOCAL_LUA"; do
  [[ -r $f ]] || continue
  while IFS= read -r line; do
    line=${line%%--*}                                  # strip trailing comment
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    line=${line%,}
    [[ -z $line ]] && continue
    key=${line%%=*}; key=${key%"${key##*[![:space:]]}"}
    val=${line#*=}; val=${val#"${val%%[![:space:]]*}"}
    KB=$(printf '%s\n' "$KB" | grep -v "^        $key = " || true)   # later file wins
    KB="${KB:+$KB$'\n'}        $key = $val,"
  done < <(grep -E '^[[:space:]]*kb_(layout|variant|options)[[:space:]]*=' "$f" || true)
done
if [[ -n $KB ]]; then
  printf '%s\n' "$KB" | while IFS= read -r l; do say "copy ${l#        }"; done
else
  say "none found — the greeter will use the X11 default (us)"
fi

# --- wallpaper -------------------------------------------------------------
# Copied to a world-readable path: the greeter user cannot read your home.
# Defaults to the image currently on your desktop (hypr-wallpaper records it),
# else the first of the dark pool.
hdr "Wallpaper"
if [[ -z $WALLPAPER ]]; then
  last=$(cat "$USER_HOME/.cache/wallpaper-last" 2>/dev/null || true)
  if [[ -n $last && -r $last ]]; then
    WALLPAPER=$last
  else
    WALLPAPER=$(find -L "$USER_HOME/.config/hypr/wallpapers/dark" -maxdepth 1 -type f \
                  \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) \
                  2>/dev/null | sort | head -1 || true)
  fi
fi

INSTALLED_WALLPAPER=""
if [[ -n $WALLPAPER && -r $WALLPAPER ]]; then
  ext=${WALLPAPER##*.}
  INSTALLED_WALLPAPER="$BACKGROUNDS/saneland-greeter.${ext,,}"
  run mkdir -p "$BACKGROUNDS"
  # Drop any earlier copy with a different extension — wallpaper.sh globs.
  if [[ $DRY == 0 ]]; then rm -f "$BACKGROUNDS"/saneland-greeter.*; fi
  run install -m 644 "$WALLPAPER" "$INSTALLED_WALLPAPER"
  say "from  $WALLPAPER"
  say "to    $INSTALLED_WALLPAPER"
else
  say "none found — the greeter falls back to a plain dark backdrop."
  say "(drop images in $USER_HOME/.config/hypr/wallpapers/dark/ and re-run,"
  say " or pass --wallpaper /path/to/image.jpg)"
fi

# --- write the greeter -----------------------------------------------------
hdr "Installing to $ETC"

# machine.lua — everything that differs per machine, generated so the tracked
# config next to this script stays identical for everyone.
write "$ETC/machine.lua" <<EOF
-- Generated by saneland's greeter/install.sh on $(date '+%Y-%m-%d %H:%M:%S').
-- DO NOT EDIT — re-run \`sudo ./greeter/install.sh\` instead; every change here
-- is overwritten. Source: $LOCAL_LUA
--
-- Loaded from /etc/greetd/hyprland.lua with dofile(); returns the values that
-- file needs, and applies the monitor and keyboard settings itself.

-- Your session's monitor layout, so the greeter uses the same modes, scales and
-- positions (cage ran every display at its EDID-preferred mode).
${MONITOR_LINES:--- (none — the wildcard in hyprland.lua auto-detects)}
${SCALE_BLOCK}
hl.config({
    input = {
${KB:-        -- (no kb_* settings found in your session config)}
    },
})

return {
    -- The screen the login window goes on. Everything else shows only wallpaper.
    main_monitor = $(lua_str "$MONITOR"),
}
EOF

# The pre-0.57 hyprlang pair. Hyprland can't read them any more, and a stray
# hyprland.conf next to hyprland.lua only invites pointing at the wrong one.
for old in "$ETC/hyprland.conf" "$ETC/machine.conf"; do
  [[ -e $old ]] || continue
  back_up "$old"
  run rm -f "$old"
  did "rm    $old (hyprlang; superseded by ${old%.conf}.lua)"
done

back_up "$ETC/hyprland.lua"
run install -m 644 "$SRC/hyprland.lua" "$ETC/hyprland.lua"
did "write $ETC/hyprland.lua"

back_up "$ETC/hyprpaper.conf"
run install -m 644 "$SRC/hyprpaper.conf" "$ETC/hyprpaper.conf"
did "write $ETC/hyprpaper.conf"

# The session's lid handling, shared rather than rewritten: lid shut with
# another screen attached switches the laptop panel off, and the login window
# moves to a screen that is on. A copy, like everything else here — the greeter
# user can't read your home — so re-run after changing it.
run install -m 644 "$REPO/config/hypr/lua/lid.lua" "$ETC/lid.lua"
did "write $ETC/lid.lua"

run install -m 755 "$SRC/greeter.sh"   "$ETC/saneland-greeter"
did "write $ETC/saneland-greeter"
run install -m 755 "$SRC/wallpaper.sh" "$ETC/saneland-greeter-wallpaper"
did "write $ETC/saneland-greeter-wallpaper"

# regreet.toml and its stylesheet go in verbatim — neither mentions the
# wallpaper. ReGreet's window is transparent (regreet.css) and hyprpaper paints
# the image behind it, so there's no path to substitute and nothing to strip
# out when there's no image to find. See the comment atop regreet.toml.
back_up "$ETC/regreet.toml"
run install -m 644 "$SRC/regreet.toml" "$ETC/regreet.toml"
did "write $ETC/regreet.toml"

back_up "$ETC/regreet.css"
run install -m 644 "$SRC/regreet.css" "$ETC/regreet.css"
did "write $ETC/regreet.css"

# A writable HOME for the greeter: its account's home is `/`, and Hyprland,
# GTK and ReGreet all want somewhere for caches and state. See greeter.sh.
GREETER_GROUP=$(id -gn "$GREETER_USER")
run install -d -o "$GREETER_USER" -g "$GREETER_GROUP" -m 700 /var/lib/greetd
did "ok    /var/lib/greetd (owned by $GREETER_USER:$GREETER_GROUP)"

# Insurance, not a requirement: with a logind seat the compositor gets its
# input devices handed over by libseat and group membership is irrelevant —
# which is why cage worked. But if that handover ever doesn't happen, a
# compositor that starts with no keyboard is a lockout you can't even Ctrl+Alt+F2
# out of, so make direct device access possible too. The greeter reads your
# keystrokes either way; that's its job.
if getent group input >/dev/null && ! id -nG "$GREETER_USER" | grep -qw input; then
  run gpasswd -a "$GREETER_USER" input
  did "ok    added $GREETER_USER to the 'input' group"
fi

# --- lid guard -------------------------------------------------------------
# Keeps a docked laptop with its lid shut awake across logout and login, the
# two moments when no compositor is driving the external screen and logind
# takes that for "not docked". See lid-guard.sh. Takes effect at once, and it
# is the one piece here that does: everything else waits for the next greeter.
run install -m 755 "$SRC/lid-guard.sh" "$ETC/saneland-lid-guard"
did "write $ETC/saneland-lid-guard"
run install -m 644 "$SRC/saneland-lid-guard.service" "$UNIT"
did "write $UNIT"
run systemctl daemon-reload
run systemctl enable saneland-lid-guard.service
run systemctl restart saneland-lid-guard.service
did "ok    saneland-lid-guard.service enabled and running"

# --- point greetd at it ----------------------------------------------------
# The original is kept verbatim for --uninstall, written once so re-running
# never overwrites the pre-saneland version with a saneland one.
if [[ ! -f $ETC/config.toml.saneland-orig ]]; then
  run cp -a "$ETC/config.toml" "$ETC/config.toml.saneland-orig"
  did "saved $ETC/config.toml.saneland-orig (--uninstall restores this)"
fi

if [[ $DRY == 1 ]]; then
  say "would: set [default_session] command = \"$ETC/saneland-greeter\""
else
  awk -v cmd="$ETC/saneland-greeter" '
    /^[[:space:]]*\[/ { insec = ($0 ~ /^[[:space:]]*\[default_session\][[:space:]]*$/) }
    insec && /^[[:space:]]*command[[:space:]]*=/ { next }   # drop the old command
    { print }
    /^[[:space:]]*\[default_session\][[:space:]]*$/ { print "command = \"" cmd "\"" }
  ' "$ETC/config.toml" > "$ETC/config.toml.new"
  grep -q "^command = \"$ETC/saneland-greeter\"$" "$ETC/config.toml.new" ||
    { rm -f "$ETC/config.toml.new"; die "failed to patch $ETC/config.toml — left untouched."; }
  mv "$ETC/config.toml.new" "$ETC/config.toml"
  chmod 644 "$ETC/config.toml"
  say "set   [default_session] command = \"$ETC/saneland-greeter\""
fi

# --- verify ----------------------------------------------------------------
# Better to fail here than at the next boot with no way in but a text console.
# --verify-config exits 0 either way, so the result has to be read from stdout.
hdr "Verifying"
if [[ $DRY == 1 ]]; then
  say "skipped (--dry-run)"
else
  result=$(Hyprland --verify-config --config "$ETC/hyprland.lua" 2>&1 |
           sed -n '/Config parsing result/,$p')
  if printf '%s' "$result" | grep -q 'config ok'; then
    say "ok    $ETC/hyprland.lua parses cleanly"
  else
    printf '%s\n' "$result" >&2
    die "the greeter config has errors (above). greetd still points at the new
       greeter — fix the errors, or run --uninstall, BEFORE you log out."
  fi
fi

if [[ $DRY == 1 ]]; then
  cat <<EOF

Dry run — nothing was written. Re-run without --dry-run to install the
Hyprland + ReGreet login screen: login window on $MONITOR, wallpaper on every
other screen.
EOF
  exit 0
fi

cat <<EOF

Done. The login screen is now Hyprland + ReGreet: login window on $MONITOR,
wallpaper on every other screen.

To apply it:

  sudo systemctl restart greetd     # ENDS YOUR SESSION — save your work first

The login screen doesn't change until you do that (or reboot). One part is
live already: saneland-lid-guard.service, which stops a shut lid from
suspending the laptop while an external display is attached. Back out of
both with:

  sudo $SRC/install.sh --uninstall

If the greeter ever fails to come up, Ctrl+Alt+F2 still gets you a text
console: log in there and run the --uninstall above. The greeter's own log is
at /var/lib/greetd/.cache/hypr/ and greetd's is in \`journalctl -u greetd\`.

Re-run this script after changing monitors, wallpapers or keyboard layout —
the greeter has a copy of those, not a live view.
EOF
