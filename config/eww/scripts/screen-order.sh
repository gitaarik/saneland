#!/usr/bin/env bash
#
# screen-order.sh — the live monitors' connector names in GDK's order, so that
# line i (counting from 0) is what eww calls `--screen i`.
#
# Usage:
#   screen-order.sh                 print the names, one per line
#   screen-order.sh init            start tracking (eww-bars.sh --watch, once)
#   screen-order.sh added NAME      record a monitoradded event
#   screen-order.sh removed NAME    record a monitorremoved event
#
# WHY NOT SORT BY HYPRLAND ID. eww's --screen is an index into GDK's monitor
# list, and GDK appends a monitor when its wl_output appears and drops it when
# it goes, so the list is in ARRIVAL order. Hyprland ids look like arrival
# order but aren't: a monitor that is disabled and re-enabled gets its old id
# back, while to every client it is a brand-new output at the end of the list.
# The lid handling in hyprland.lua does exactly that to eDP-1. Wake docked
# with the lid shut and the outputs arrive DP-6, DP-7, then eDP-1 when the lid
# opens: GDK says [DP-6, DP-7, eDP-1], the ids say [eDP-1, DP-6, DP-7]. Every
# bar was then drawn on the wrong screen showing another screen's tags, and
# undocking took bar-0 (meant for eDP-1, drawn on DP-6) away with it — while
# eww still listed it as open, so nothing ever reopened it.
#
# Arrival order can't be asked of Hyprland, and eww (0.5) names monitors only
# by EDID model, which identical monitors share. So the watcher in eww-bars.sh,
# which sees every monitoradded/monitorremoved, keeps the list here. A fresh
# eww daemon gets the same order: the compositor hands outputs to a new client
# in the order they were created.
#
# The first line records which Hyprland instance the list belongs to, so a list
# left by an earlier session is ignored rather than trusted. Without a usable
# list (no watcher, or the watcher was restarted mid-session after the order
# had already diverged), it falls back to id order — right unless a monitor has
# been re-enabled.

set -uo pipefail

order_file=${XDG_RUNTIME_DIR:-/run/user/$UID}/eww-screen-order
sig=${HYPRLAND_INSTANCE_SIGNATURE:-}

live_by_id() {
  hyprctl monitors -j 2>/dev/null | jq -r 'sort_by(.id) | .[].name' 2>/dev/null
}

# The recorded order, or nothing if it belongs to another session.
recorded() {
  [[ -r $order_file ]] || return 0
  { IFS= read -r first && [[ $first == "sig $sig" ]] && cat; } < "$order_file"
}

write() {
  { printf 'sig %s\n' "$sig"; printf '%s\n' "$@" | grep -v '^$'; } \
    > "$order_file.tmp" && mv "$order_file.tmp" "$order_file"
}

# Live monitors: those in the recorded order first, in that order, then any
# the record doesn't know about, by id.
ordered() {
  local -a live rec out=()
  local n
  mapfile -t live < <(live_by_id)
  mapfile -t rec < <(recorded)
  for n in "${rec[@]}"; do
    printf '%s\n' "${live[@]}" | grep -qxF -- "$n" && out+=("$n")
  done
  for n in "${live[@]}"; do
    printf '%s\n' "${out[@]}" | grep -qxF -- "$n" || out+=("$n")
  done
  (( ${#out[@]} )) && printf '%s\n' "${out[@]}"
}

case ${1:-} in
  "")      ordered ;;
  init)    mapfile -t cur < <(ordered); write "${cur[@]}" ;;
  added)   mapfile -t cur < <(recorded | grep -vxF -- "$2"); write "${cur[@]}" "$2" ;;
  removed) mapfile -t cur < <(recorded | grep -vxF -- "$2"); write "${cur[@]}" ;;
  *)       echo "usage: ${0##*/} [init | added NAME | removed NAME]" >&2; exit 2 ;;
esac
