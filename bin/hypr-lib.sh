#!/usr/bin/env bash
#
# Shared helpers for every script that talks to Hyprland. Source it:
#
#   source "${HOME}/.local/bin/hypr-lib.sh"
#
# Holds what used to be copy-pasted from script to script: the per-screen
# workspace-block size, the handful of hyprctl one-liners everything repeats,
# and the killable event-socket loop. Geometry (work areas, maximize, snaps,
# remembered sizes) lives in hypr-window-lib.sh, which sources this file — a
# window script only needs that one.
#
# Not executable on its own — it only defines functions.
#
# shellcheck shell=bash

# ---------------------------------------------------------------------------
# Per-screen workspace blocks
# ---------------------------------------------------------------------------
# Each screen owns a block of this many workspaces: monitors sorted by Hyprland
# id, rank r -> offset r * HYPR_WS_PER_MON, so local tag 1..12 on that screen is
# global workspace off+1..off+12 (laptop 1-12, external 13-24). Every script
# that maps a tag to a workspace reads the size from here; see "Which screen a
# workspace block belongs to" in docs/ARCHITECTURE.md.
#
# The number is also the count of tag keys (TAG_KEYS in hypr/lua/binds.lua) and
# of tag buttons in the bar (eww/modules/taskbar.yuck), which can't read it.
HYPR_WS_PER_MON=12

# ---------------------------------------------------------------------------
# Window order
# ---------------------------------------------------------------------------
# The taskbar's (and mod+Tab's) window order, one `WORKSPACE_ID<TAB>ADDRESS`
# line per window. Written by the hypr-window-order daemon and by
# hypr-reorder-window; read by hypr-cycle-maximize and eww's hypr-state.sh.
HYPR_ORDER_FILE=${XDG_CACHE_HOME:-$HOME/.cache}/hypr-window-order

# ---------------------------------------------------------------------------
# hyprctl one-liners
# ---------------------------------------------------------------------------
# Since Hyprland 0.57 every `dispatch` takes a Lua dispatcher expression.

# hypr_dispatch EXPR — run one dispatcher, quietly.
hypr_dispatch() { hyprctl dispatch "$1" >/dev/null; }

hypr_focus_window()  { hypr_dispatch "hl.dsp.focus({ window = \"address:$1\" })"; }
hypr_focus_monitor() { hypr_dispatch "hl.dsp.focus({ monitor = \"$1\" })"; }

# hypr_active_addr — print the focused window's address. Returns 1 (printing
# nothing) when no window is focused, which is a normal state here: an empty
# workspace keeps the monitor focused with no window on it.
hypr_active_addr() {
    local addr
    addr=$(hyprctl -j activewindow 2>/dev/null | jq -r '.address // empty' 2>/dev/null)
    [[ -n $addr ]] && printf '%s\n' "$addr"
}

# hypr_client ADDR — print that window's `hyprctl clients` entry as one line of
# JSON, or nothing if there is no such window (any more).
hypr_client() {
    hyprctl -j clients 2>/dev/null \
        | jq -c --arg a "$1" '.[]? | select(.address == $a)' 2>/dev/null
}

# hypr_move_silently — move windows to workspaces as ONE batch, so Hyprland
# applies the whole plan in a single step, and without following any of them
# (the view stays where it is). Reads a JSON array of {addr, ws} on stdin.
# Returns 1 if the array was empty and nothing was sent.
hypr_move_silently() {
    local batch
    batch=$(jq -r 'map("dispatch hl.dsp.window.move({ workspace = \"\(.ws)\", follow = false, window = \"address:\(.addr)\" })") | join(" ; ")' 2>/dev/null)
    [[ -n $batch ]] || return 1
    hyprctl --batch "$batch" >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# The event socket
# ---------------------------------------------------------------------------
# Hyprland announces window, workspace and monitor changes on socket2, one
# `event>>data` line each.
HYPR_EVENT_SOCK=${XDG_RUNTIME_DIR:-/run/user/$UID}/hypr/${HYPRLAND_INSTANCE_SIGNATURE:-}/.socket2.sock

# hypr_events_require — exit 1 with a message unless the socket is there. For
# daemons that are useless without it, called before they set anything up.
hypr_events_require() {
    [[ -S $HYPR_EVENT_SOCK ]] && return 0
    echo "${0##*/}: Hyprland event socket not found: $HYPR_EVENT_SOCK" >&2
    exit 1
}

# hypr_events_open — follow the event stream on fd 3:
#
#   hypr_events_open || exit 0
#   while IFS= read -r line <&3; do … done
#
# Over a fd rather than `ncat | while`, so the daemon can actually be stopped —
# see "Killable event loops" in docs/ARCHITECTURE.md. The shell then blocks in
# the `read` BUILTIN, which a signal does interrupt, and the loop runs in the
# calling shell, so the state it keeps is visible to the rest of the script.
#
# Installs the two traps that go with it: EXIT reaps ncat, and INT/TERM exit (a
# signal trap that does not exit just resumes the script). A caller with more
# children to reap sets its own EXIT trap afterwards, killing $HYPR_EVENTS_PID
# along with them.
#
# Returns 1, opening nothing, when the socket is missing.
hypr_events_open() {
    [[ -S $HYPR_EVENT_SOCK ]] || return 1
    exec 3< <(ncat -U "$HYPR_EVENT_SOCK" 2>/dev/null)
    HYPR_EVENTS_PID=$!               # bash >= 5.1 sets $! for a process substitution
    trap 'kill "$HYPR_EVENTS_PID" 2>/dev/null' EXIT
    trap 'exit' INT TERM
}
