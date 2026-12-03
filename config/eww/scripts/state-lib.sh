#!/usr/bin/env bash
#
# Shared machinery for the bar's D-Bus-driven state streams (bluetooth-state.sh,
# network-state.sh) and for the click handlers that poke them. Sourced, not
# executed — via bluetooth-lib.sh / network-lib.sh, which add each subsystem's
# own paths on top.
#
# The pattern both streams follow:
#
#   - a click handler writes a marker file saying what it is about to do (a
#     pending power target, a per-device "connecting"), signals the stream with
#     SIGUSR1, and only then runs the slow command;
#   - the stream re-emits at once, so the popup shows the in-progress state
#     within a tick instead of after the command returns;
#   - the stream clears the marker when the real state catches up.
#
# shellcheck shell=bash

runtime=${XDG_RUNTIME_DIR:-/tmp}

# file_age_ms FILE — milliseconds since FILE was last written.
# `date -r` gives nanoseconds; bash handles 19-digit ints fine. (stat -c '%N'
# is the *quoted filename*, not nanoseconds.)
file_age_ms() {
    local mtime_ns
    mtime_ns=$(date -r "$1" +%s%N 2>/dev/null)
    echo $(( ($(date +%s%N) - ${mtime_ns:-0}) / 1000000 ))
}

# kick_state NAME — make NAME-state.sh re-emit now (SIGUSR1) rather than on its
# next poll tick. A no-op when that stream isn't running.
kick_state() {
    local pid_file=$runtime/eww-$1-state.pid
    [[ -f $pid_file ]] && kill -USR1 "$(<"$pid_file")" 2>/dev/null
    return 0
}

# clear_error_markers DIR — drop the "error" markers left by failed attempts,
# so a popup re-opens with a clean slate.
clear_error_markers() {
    local f
    for f in "$1"/*; do
        [[ -f $f && $(<"$f") == error ]] && rm -f "$f"
    done
    return 0
}

# clear_other_markers DIR KEEP — drop every marker except KEEP's: the user has
# moved on to another row, so a spinner (or an error) on the one they left is
# noise. The abandoned command keeps running in the background; when it returns
# it removes a file that is already gone (harmless) or writes an error marker,
# which clears on the next click or popup re-open.
clear_other_markers() {
    local f
    for f in "$1"/*; do
        [[ -f $f && ${f##*/} != "$2" ]] && rm -f "$f"
    done
    return 0
}

# attempt MARKER COMMAND… — run a slow connect/disconnect and settle its marker:
# removed on success (the stream clears it too once the real state confirms;
# this is the eager copy in case that event is missed), "error" on failure.
attempt() {
    local marker=$1
    shift
    if "$@" >/dev/null 2>&1; then
        rm -f "$marker"
    else
        echo error > "$marker"
    fi
}

# pending_transition FILE HOLD_MS CURRENT — is a power toggle still in flight?
#
# FILE is the pending-target marker ("on"/"off") a toggle script wrote BEFORE
# issuing its command; CURRENT is the real state right now, in the same words.
# Sets TRANSITIONING (true/false) and TARGET ("on"/"off", or "" when idle).
#
#   - held for at least HOLD_MS, so the UI gets a visible beat even when the
#     flip completes near-instantly;
#   - then cleared once CURRENT matches the target;
#   - and wiped after 10s regardless, if the target is never reached (rfkill
#     block, adapter yanked).
pending_transition() {
    local file=$1 hold_ms=$2 current=$3 age_ms
    TRANSITIONING=false
    TARGET=""
    [[ -f $file ]] || return 0
    TARGET=$(<"$file")
    age_ms=$(file_age_ms "$file")
    if (( age_ms < hold_ms )); then
        TRANSITIONING=true
    elif [[ $TARGET == "$current" ]] || (( age_ms > 10000 )); then
        rm -f "$file"
        TARGET=""
    else
        TRANSITIONING=true
    fi
}

# ---------------------------------------------------------------------------
# The stream itself
# ---------------------------------------------------------------------------

# Blocking flock — events that arrive while an emit is running queue behind it
# instead of being dropped (matters when a service fires several
# PropertiesChanged signals in rapid succession during a power-on cycle).
emit_locked() {
    {
        flock 9
        emit
    } 9>"$STATE_LOCK"
}

state_now_ms() { local t=${EPOCHREALTIME/[.,]/}; echo "${t:0:-3}"; }

# state_stream NAME DBUS_DEST EVENT_REGEX MIN_INTERVAL_MS BUSY_FN
#
# Run a deflisten stream forever: one `emit` (the caller's function, printing
# one JSON line) now, then another whenever
#
#   - the D-Bus service DBUS_DEST sends a signal matching EVENT_REGEX — at most
#     once per MIN_INTERVAL_MS, the first event of a quiet spell firing at once
#     (0 = every event);
#   - a click handler calls `kick_state NAME` — immediately, past the throttle;
#   - the poller ticks: every 0.3s while BUSY_FN returns 0 (a toggle or a
#     connect attempt is in flight, so the in-progress indicator clears
#     promptly even if no further signal arrives), every 5s otherwise.
state_stream() {
    local name=$1 dest=$2 events=$3 min_ms=$4 busy=$5
    local line pending=false now last
    STATE_LOCK=$runtime/eww-$name-state.lock
    STATE_PID_FILE=$runtime/eww-$name-state.pid

    # Expose our PID for kick_state. The trap sets a flag instead of calling
    # emit_locked directly: if the poller (or any other emit) already holds
    # the flock, the trap's nested emit_locked would open a fresh fd 9 and
    # block on the same lock, but the trap can't return — leaving the main
    # shell wedged. The flag is drained by the `read -t` loop below.
    echo $$ > "$STATE_PID_FILE"
    STATE_NEED_EMIT=false
    trap 'STATE_NEED_EMIT=true' USR1

    emit_locked

    (
        while :; do
            if "$busy"; then sleep 0.3; else sleep 5; fi
            emit_locked
        done
    ) &
    STATE_POLLER_PID=$!
    # Cleanup on EXIT only; INT/TERM must exit too — a trap that merely cleaned
    # up left the script running, and old copies piled up across eww restarts.
    trap 'kill $STATE_POLLER_PID 2>/dev/null; rm -f "$STATE_PID_FILE"' EXIT
    trap 'exit' INT TERM

    # Process substitution (not `|`) so the loop runs in the main shell, where
    # the SIGUSR1 trap is installed (bash resets traps in pipeline subshells).
    #
    # The outer loop respawns gdbus after a transient dbus hiccup (the service
    # restarting, or this script starting before the system bus is fully up
    # post-login). Without it gdbus exiting drops the read loop to EOF and the
    # whole script exits, leaving eww staring at the deflisten's :initial JSON
    # forever.
    last=$(state_now_ms)
    while :; do
        # On fd 3 so `read -u 3 -t` can poll it: a bare `while read` would
        # block indefinitely (the trap fires but the read stays blocked), so
        # the SIGUSR1 flag would never get drained. The 0.3s timeout is that
        # drain cadence.
        exec 3< <(gdbus monitor --system --dest "$dest" 2>/dev/null)
        while :; do
            if IFS= read -u 3 -t 0.3 -r line; then
                [[ $line =~ $events ]] && pending=true
            elif (( $? <= 128 )); then
                break                   # not a timeout: EOF on the gdbus pipe
            fi
            if $STATE_NEED_EMIT; then
                STATE_NEED_EMIT=false
                pending=false
                emit_locked
                last=$(state_now_ms)
            fi
            if $pending; then
                now=$(state_now_ms)
                if (( now - last >= min_ms )); then
                    pending=false
                    emit_locked
                    last=$now
                fi
            fi
        done
        exec 3<&-
        sleep 2
    done
}
