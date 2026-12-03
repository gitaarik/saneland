#!/usr/bin/env bash
#
# Stream bluetooth adapter state + paired devices for eww's deflisten.
# Emits one JSON object per change:
#   {"powered": bool, "transitioning": bool, "target": str,
#    "connected_count": int, "connected_name": str,
#    "devices": [{mac, name, connected: bool, state: str}]}
#
# Reactivity:
#   - `gdbus monitor --system --dest org.bluez` for D-Bus PropertyChanged
#     signals (snappy: covers Powered, Connected, new/removed pairings).
#   - Adaptive poller: 300ms while a pending-target file is in flight
#     (so the "Turning on/off..." indicator clears promptly after the
#     transition completes), 5s otherwise. Replaces a recursive emit
#     scheduler that snowballed when bluetoothctl calls were slow.
#
# Per-emit cost is dominated by bluetoothctl invocations, so we make
# exactly THREE: one `show` for adapter state, one `devices Paired`
# for the list, one `devices Connected` for the connected subset.
# Doing per-device `bluetoothctl info MAC` would 8x that cost and was
# the source of an earlier perf cliff.

set -uo pipefail

source "${BASH_SOURCE[0]%/*}/bluetooth-lib.sh"

pending_file=$bt_pending_file
device_state_dir=$bt_device_state_dir
mkdir -p "$device_state_dir"

emit() {
    local powered powered_bool power_state transitioning target
    local paired_raw connected_raw connected_mac_set
    local devices_json connected_count lines=()

    paired_raw=$(bluetoothctl devices Paired 2>/dev/null)
    connected_raw=$(bluetoothctl devices Connected 2>/dev/null)
    powered=$(bluetoothctl show 2>/dev/null \
        | awk -F': ' '/^[[:space:]]+Powered/{print $2; exit}')
    [[ $powered == yes ]] || powered=no

    # Build a lookup set of connected MACs (newline-separated, easy
    # to grep against).
    connected_mac_set=$(echo "$connected_raw" \
        | awk '/^Device /{print $2}')

    # Phantom-connection guard (see bluetooth-lib.sh): for audio devices
    # we additionally require a live PipeWire node, so a stale BlueZ
    # `Connected: yes` with no usable audio route reads as disconnected.
    # Only fetch the PipeWire node set when something is actually
    # connected — nothing connected means nothing to second-guess, and we
    # skip the pactl calls entirely on the idle 5s poll.
    BT_PW_AVAILABLE=0
    BT_PW_MACS=""
    [[ -n $connected_mac_set ]] && bt_pipewire_macs

    # IFS=' ' is explicit because the SIGUSR1 trap (which calls this
    # function) can fire mid-`IFS= read -r line` in the outer gdbus
    # loop, leaving IFS empty — without restoring it here, `read -r
    # mac name` slurps the whole line into $mac.
    while IFS=' ' read -r mac name; do
        [[ -z $mac ]] && continue
        local connected=false device_state
        if grep -qxF "$mac" <<< "$connected_mac_set"; then
            connected=true
            # Downgrade a phantom audio link: BlueZ says connected but
            # there's no live PipeWire node, so the audio route isn't
            # actually up. Non-audio devices (no node by nature) and the
            # PipeWire-unreachable case both skip this and trust BlueZ.
            if (( BT_PW_AVAILABLE )) && [[ $(bt_is_audio "$mac") == audio ]]; then
                grep -qxF "$mac" <<< "$BT_PW_MACS" || connected=false
            fi
        fi
        # Per-device state file written by bluetooth-device.sh:
        # "connecting" / "disconnecting" / "error". If we've reached
        # the implicit target (connected == true after a connect attempt,
        # connected == false after a disconnect attempt), clear the file
        # — bluez has confirmed and the in-progress indicator should
        # vanish.
        if [[ -f $device_state_dir/$mac ]]; then
            device_state=$(<"$device_state_dir/$mac")
            case "$device_state" in
                connecting)    $connected && { rm -f "$device_state_dir/$mac"; device_state=idle; } ;;
                disconnecting) $connected || { rm -f "$device_state_dir/$mac"; device_state=idle; } ;;
            esac
        else
            device_state=idle
        fi
        lines+=("$(jq -nc --arg m "$mac" --arg n "$name" \
                          --argjson c "$connected" --arg s "$device_state" \
            '{mac: $m, name: $n, connected: $c, state: $s}')")
    done < <(echo "$paired_raw" | sed -E 's/^Device ([^ ]+) (.+)$/\1 \2/')

    if (( ${#lines[@]} > 0 )); then
        devices_json="[$(IFS=,; echo "${lines[*]}")]"
    else
        devices_json='[]'
    fi
    connected_count=$(echo "$devices_json" | jq '[.[] | select(.connected)] | length')
    # Name of the first connected device, for the optional systray label
    # (mirrors the network widget's connected-SSID text). Empty when
    # nothing is connected.
    connected_name=$(echo "$devices_json" | jq -r 'first(.[] | select(.connected) | .name) // ""')

    # `transitioning` covers the "user clicked the toggle, adapter is
    # on its way" window. Primary source: the pending-target file
    # dropped by bluetooth-toggle.sh BEFORE invoking bluetoothctl.
    #   - Min 500ms hold so the UI gets a visible beat even when
    #     bluez completes near-instantly.
    #   - Cleared when actual `powered` matches target.
    #   - Stale guard at 10s wipes the file if target never reached.
    # Secondary source: bluez's PowerState=off-enabling/on-disabling
    # for transitions triggered externally (blueman, rfkill CLI, etc.).
    [[ $powered == yes ]] && powered_bool=true || powered_bool=false
    pending_transition "$pending_file" 500 "$($powered_bool && echo on || echo off)"
    transitioning=$TRANSITIONING
    target=$TARGET
    if ! $transitioning; then
        power_state=$(bluetoothctl show 2>/dev/null \
            | awk -F': ' '/^[[:space:]]+PowerState/{print $2; exit}')
        case "$power_state" in
            off-enabling) transitioning=true; target=on  ;;
            on-disabling) transitioning=true; target=off ;;
        esac
    fi

    jq -nc \
        --argjson powered "$powered_bool" \
        --argjson trans "$transitioning" \
        --arg     target "$target" \
        --argjson cc "$connected_count" \
        --arg     cn "$connected_name" \
        --argjson devs "$devices_json" \
        '{powered: $powered, transitioning: $trans, target: $target,
          connected_count: $cc, connected_name: $cn, devices: $devs}'
}

# Is a power toggle or a per-device connect/disconnect attempt in flight?
busy() {
    [[ -f $pending_file ]] \
        || [[ -n $(find "$device_state_dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) ]]
}

# PropertiesChanged covers Powered / Connected / Paired flips; re-emit on every
# one of them (no throttle — bluez is not chatty).
state_stream bluetooth org.bluez 'PropertiesChanged' 0 busy
