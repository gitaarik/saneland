#!/usr/bin/env bash
#
# saneland — lid guard. Installed to /etc/greetd/saneland-lid-guard and run as
# root by saneland-lid-guard.service (both by greeter/install.sh).
#
# While an external display is ATTACHED, hold logind's handle-lid-switch
# inhibitor, so a shut lid never suspends a docked laptop. Nothing attached:
# hold nothing, and logind suspends on lid close as it always did.
#
# WHY LOGIND NEEDS THE HELP. Its own rule sounds the same — HandleLidSwitchDocked
# defaults to `ignore` — but "docked" there means an external connector that is
# connected AND enabled, i.e. one a compositor is driving right now. And logind
# doesn't judge the lid once, when it closes: for as long as it stays shut it
# asks again on every pass of its event loop. So the answer has to hold at every
# instant, and it doesn't:
#
#   - log out with the lid shut: Hyprland switches its outputs off on the way
#     down, a second or two before the greeter's Hyprland switches them on
#     again. In between there is no enabled external display, logind sees
#     "lid shut, not docked", and the laptop is asleep before the login screen
#     ever draws.
#   - log in: the same gap from the other side, greeter out, session in.
#
# The compositors can't cover a gap in which neither of them is running, and an
# inhibitor taken by a session is ignored once that session stops being the
# active one. A system service has no session, which logind counts as always
# active — hence this.
#
# "Attached" is the connector's hotplug status, which survives the display
# being switched off or put to sleep; "enabled" is the part that doesn't.

set -u

external_attached() {
    local c name
    for c in /sys/class/drm/card*-*; do
        name=${c##*/}
        name=${name#card*-}
        case $name in
            eDP-*|LVDS-*|DSI-*|Writeback-*|Virtual-*) continue ;;
        esac
        [[ $(cat "$c/status" 2>/dev/null) == connected ]] && return 0
    done
    return 1
}

holder=""

hold() {
    [[ -n $holder ]] && kill -0 "$holder" 2>/dev/null && return
    systemd-inhibit --what=handle-lid-switch --mode=block \
        --who=saneland --why="External display attached" \
        sleep infinity &
    holder=$!
}

# systemd-inhibit ignores SIGTERM and waits for its command, so the lock goes
# when the `sleep` does.
release() {
    [[ -z $holder ]] && return
    pkill -P "$holder" 2>/dev/null
    wait "$holder" 2>/dev/null
    holder=""
}

sync() {
    if external_attached; then
        hold
        return
    fi
    [[ -z $holder ]] && return
    # Releasing with the lid shut suspends at once, so make sure the display is
    # really gone: a dock re-training its link, or a monitor switching inputs,
    # reads as disconnected for a moment.
    sleep 3
    external_attached || release
}

# No TERM trap: bash would sit on it until the `read` below returns. Untrapped,
# `systemctl stop` kills the whole control group, the `sleep` with it.

sync
# One line per drm uevent (a hotplug is one). The 60s timeout is a safety net
# for a missed event, not the mechanism. `read` fails with >128 on timeout and
# with 1 on EOF — udevadm gone — and then systemd restarts the lot.
while true; do
    read -r -t 60 _ <&3
    rc=$?
    (( rc == 0 || rc > 128 )) || { release; exit 1; }
    sync
done 3< <(udevadm monitor --udev --subsystem-match=drm)
