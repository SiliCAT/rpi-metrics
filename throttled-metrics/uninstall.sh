#!/bin/bash
# Remove only raspi-throttled-metrics deployment and its own textfile output.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run as root' >&2; exit 1; }

CTL=/usr/bin/systemctl
UNITDIR=/etc/systemd/system
TEXTDIR=/var/lib/node_exporter/textfile
TIMER=raspi-throttled-metrics.timer
SERVICE=raspi-throttled-metrics.service
fail() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
"$CTL" show -p Version --value >/dev/null || fail 'Cannot reach systemd'
load_state() {
    local state
    if state=$("$CTL" show -p LoadState --value "$1"); then :
    elif [[ "$state" != not-found ]]; then fail "Cannot inspect $1"
    fi
    printf '%s\n' "$state"
}

# Preflight the unit paths before stopping anything.
for unit in "$TIMER" "$SERVICE"; do
    [[ ! -L "$UNITDIR/$unit" && ( ! -e "$UNITDIR/$unit" || -f "$UNITDIR/$unit" ) ]] || fail "Unexpected target: $unit"
    state=$(load_state "$unit") || exit 1
    if [[ "$state" != not-found ]]; then
        [[ "$state" == loaded ]] || fail "Unexpected LoadState for $unit: $state"
        fragment=$("$CTL" show -p FragmentPath --value "$unit") || fail "Cannot inspect $unit"
        [[ "$fragment" == "$UNITDIR/$unit" ]] || fail "Unexpected unit source: $fragment"
    fi
done
[[ ! -L /usr/local/libexec/raspi-throttled-metrics && ( ! -e /usr/local/libexec/raspi-throttled-metrics || -f /usr/local/libexec/raspi-throttled-metrics ) ]] || fail 'Unexpected executable target'

printf '%s\n' '[01] Stop timer, then service'
for unit in "$TIMER" "$SERVICE"; do
    state=$(load_state "$unit") || exit 1
    if [[ "$state" != not-found ]]; then
        "$CTL" stop "$unit" || fail "Cannot stop $unit"
        state=$("$CTL" show -p ActiveState --value "$unit") || fail "Cannot inspect $unit"
        case "$state" in inactive|failed) ;; *) fail "$unit has not stopped: $state" ;; esac
    fi
done
cg=''
state=$(load_state "$SERVICE") || exit 1
if [[ "$state" != not-found ]]; then
    cg=$("$CTL" show -p ControlGroup --value "$SERVICE") || fail "Cannot inspect $SERVICE cgroup"
fi
for path in "$cg" "/system.slice/$SERVICE"; do
    [[ "$path" == /* ]] || continue
    events="/sys/fs/cgroup${path}/cgroup.events"
    if [[ -f "$events" ]] && ! /usr/bin/grep -qx 'populated 0' "$events"; then
        fail "Residual processes in $path"
    fi
done

printf '%s\n' '[02] Disable timer and clear failure states'
state=$(load_state "$TIMER") || exit 1
if [[ "$state" != not-found || -f "$UNITDIR/$TIMER" ]]; then
    "$CTL" disable "$TIMER"
    "$CTL" --runtime disable "$TIMER"
fi
for link in "$UNITDIR/timers.target.wants/$TIMER" "/run/systemd/system/timers.target.wants/$TIMER"; do
    if [[ -L "$link" ]]; then /usr/bin/rm -- "$link"; fi
done
for unit in "$TIMER" "$SERVICE"; do
    state=$(load_state "$unit") || exit 1
    if [[ "$state" != not-found ]]; then
        state=$("$CTL" show -p ActiveState --value "$unit") || fail "Cannot inspect $unit"
        if [[ "$state" == failed ]]; then "$CTL" reset-failed "$unit"; fi
    fi
done

printf '%s\n' '[03] Remove component files and textfile output'
/usr/bin/rm -f -- /usr/local/libexec/raspi-throttled-metrics "$UNITDIR/$SERVICE" "$UNITDIR/$TIMER" "$TEXTDIR/raspi_throttled.prom"
shopt -s nullglob
for tmp in "$TEXTDIR"/.raspi-throttled.*; do /usr/bin/rm -f -- "$tmp"; done
"$CTL" daemon-reload
printf '%s\n' 'Uninstalled; shared textfile directory and other metrics retained.'
