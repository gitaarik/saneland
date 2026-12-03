#!/usr/bin/env bash
#
# Toggle the wifi radio. Drops a pending-target file BEFORE invoking
# nmcli so network-state.sh can surface a "transitioning" indicator
# during the brief flap (same pattern as bluetooth-toggle.sh).

set -uo pipefail

source "${BASH_SOURCE[0]%/*}/network-lib.sh"

state=$(nmcli -t -f WIFI radio 2>/dev/null)
[[ $state == enabled ]] && target=off || target=on

# Write the pending-target file FIRST, then signal, THEN call nmcli.
# `nmcli radio wifi on` takes ~1.5s to return — signalling only after
# would push the first emit past the minimum hold, so the "Turning on..."
# beat would never appear.
echo "$target" > "$net_pending_file"
kick_state network

nmcli radio wifi "$target" >/dev/null
