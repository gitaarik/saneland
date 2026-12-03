#!/usr/bin/env bash
#
# Shared helpers for the eww network scripts. Sourced (not executed).
#
# shellcheck shell=bash

source "${BASH_SOURCE[0]%/*}/state-lib.sh"

# Marker files shared by network-state.sh and the click handlers (the protocol
# is described in state-lib.sh):
#   net_pending_file      the wifi radio target ("on"/"off") while a toggle is
#                         in flight — written by network-toggle-wifi.sh
#   net_wifi_state_dir/   one file per SSID (hashed, see ssid_hash) holding
#                         "connecting", "disconnecting" or "error" —
#                         network-connect.sh
#   net_popup_open_file   exists while the network popup is open; network-state.sh
#                         only builds the (expensive) wifi list while it does
net_pending_file=$runtime/network-wifi-pending
net_wifi_state_dir=$runtime/network-wifi-state
net_popup_open_file=$runtime/eww-network-popup-open

# SSIDs can contain any byte (including `/`); hash for safe filenames.
ssid_hash() { printf '%s' "$1" | sha1sum | cut -c1-16; }

# Run by popup-toggle.sh when the network popup opens: clear stale error
# markers, and flag the popup as open so network-state.sh starts building the
# wifi list — `nmcli device wifi list` forces NM to surface fresh scan data and
# is the dominant cost, so it is skipped while nobody is looking. The flag must
# be touched BEFORE the kick so the immediate emit sees it.
net_popup_opened() {
    clear_error_markers "$net_wifi_state_dir"
    touch "$net_popup_open_file"
    kick_state network
}

# Run by popup-dismiss.sh when it closes: drop the flag, and kick the stream so
# it re-emits with networks:[] right away instead of on its next poll tick.
net_popup_closed() {
    rm -f "$net_popup_open_file"
    kick_state network
}
