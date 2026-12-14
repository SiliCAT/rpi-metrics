#!/bin/bash
# Install raspi-throttled-metrics without starting or enabling its timer.
set -euo pipefail
cd -- "$(dirname -- "$0")"
[[ $EUID -eq 0 ]] || { echo 'Run as root' >&2; exit 1; }

CTL=/usr/bin/systemctl
UNITDIR=/etc/systemd/system
EXEC=/usr/local/libexec/raspi-throttled-metrics
TEXTDIR=/var/lib/node_exporter/textfile
TIMER=raspi-throttled-metrics.timer
SERVICE=raspi-throttled-metrics.service
fail() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
"$CTL" show -p Version --value >/dev/null || fail 'Cannot reach systemd'

# Validate all sources and dependencies before modifying the target.
for file in "$EXEC" "$UNITDIR/$SERVICE" "$UNITDIR/$TIMER"; do
    [[ -f ".$file" ]] || fail "Missing source: .$file"
    [[ ! -L "$file" && ( ! -e "$file" || -f "$file" ) ]] || fail "Unexpected target: $file"
done
for bin in /usr/bin/timeout /usr/bin/cat /usr/bin/mktemp /usr/local/bin/raspi-throttled-query; do
    [[ -x "$bin" ]] || fail "Missing $bin"
done
[[ -d "$TEXTDIR" ]] || fail 'Existing textfile directory missing'

for unit in "$TIMER" "$SERVICE"; do
    if state=$("$CTL" show -p LoadState --value "$unit"); then :
    elif [[ "$state" != not-found ]]; then fail "Cannot inspect $unit"
    fi
    load=$state
    if [[ "$state" != not-found ]]; then
        [[ "$state" == loaded ]] || fail "Unexpected LoadState for $unit: $state"
        fragment=$("$CTL" show -p FragmentPath --value "$unit") || fail "Cannot inspect $unit"
        [[ "$fragment" == "$UNITDIR/$unit" ]] || fail "Unexpected unit source: $fragment"
        state=$("$CTL" show -p ActiveState --value "$unit") || fail "Cannot inspect $unit"
        case "$state" in inactive|failed) ;; *) fail "Stop $unit before installation: $state" ;; esac
    fi
done
# An inactive/failed unit can still have residual processes on cgroup v2.
cg=''
if [[ "$load" == loaded ]]; then
    cg=$("$CTL" show -p ControlGroup --value "$SERVICE") || fail "Cannot inspect $SERVICE cgroup"
fi
for path in "$cg" "/system.slice/$SERVICE"; do
    [[ "$path" == /* ]] || continue
    events="/sys/fs/cgroup${path}/cgroup.events"
    if [[ -f "$events" ]] && ! /usr/bin/grep -qx 'populated 0' "$events"; then
        fail "Residual processes in $path"
    fi
done
install -D -m 0755 ".$EXEC" "$EXEC"
for unit in "$SERVICE" "$TIMER"; do
    install -D -m 0644 ".$UNITDIR/$unit" "$UNITDIR/$unit"
done
"$CTL" daemon-reload
printf '%s\n' 'Installed; no service or timer started.'
