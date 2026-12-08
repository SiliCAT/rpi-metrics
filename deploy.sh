#!/bin/bash
# D05: compose the independent component installers; no file installation here.
set -euo pipefail
cd -- "$(dirname -- "$0")"
CTL=/usr/bin/systemctl
fail() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
usage() {
    printf '%s\n' 'Usage: sudo bash deploy.sh {full|exporters|metrics}' \
        '  full       exporters + LVM + SMART + Throttled' \
        '  exporters  Node Exporter + ZFS Exporter' \
        '  metrics    LVM + SMART + Throttled (existing textfile directory required)' \
        'Selected Metrics timers must be stopped before deployment.' \
        'SMART requires smartd persistently masked or absent, and the old exporter removed.' \
        'Installation/activation is fail-fast, not transactional; no automatic rollback.'
}

[[ $# == 1 ]] || { usage >&2; exit 2; }
case "$1" in
    -h|--help) usage; exit 0 ;;
    full)      components=(exporters lvm-metrics smart-metrics throttled-metrics) ;;
    exporters) components=(exporters) ;;
    metrics)   components=(lvm-metrics smart-metrics throttled-metrics) ;;
    *) usage >&2; exit 2 ;;
esac
PROFILE=$1
[[ $EUID == 0 ]] || fail 'Run as root'
"$CTL" show -p Version --value >/dev/null || fail 'Cannot reach systemd'

# Component selection is the only profile policy. Derive the activation list.
timers=()
with_exporters=0
with_smart=0
for component in "${components[@]}"; do
    [[ -f "$component/install.sh" ]] || fail "Missing $component/install.sh"
    case "$component" in
        exporters)         with_exporters=1 ;;
        lvm-metrics)       timers+=(lvm-metrics.timer) ;;
        smart-metrics)     timers+=(smart-metrics.timer); with_smart=1 ;;
        throttled-metrics) timers+=(raspi-throttled-metrics.timer) ;;
    esac
done

load_state() {
    local state
    if state=$("$CTL" show -p LoadState --value "$1"); then :
    elif [[ "$state" != not-found ]]; then fail "Cannot inspect $1"
    fi
    [[ -n "$state" ]] || fail "Empty LoadState for $1"
    printf '%s\n' "$state"
}

# Do not silently stop an existing collector or overwrite an active service.
for timer in "${timers[@]}"; do
    for unit in "$timer" "${timer%.timer}.service"; do
        load=$(load_state "$unit") || exit 1
        case "$load" in
            not-found) continue ;;
            loaded) ;;
            *) fail "Unexpected LoadState for $unit: $load" ;;
        esac
        state=$("$CTL" show -p ActiveState --value "$unit") || fail "Cannot inspect $unit"
        case "$state" in inactive|failed) ;; *) fail "Stop $timer and wait for its service to exit: $unit ($state)" ;; esac
    done
done
if (( ! with_exporters )); then
    [[ -d /var/lib/node_exporter/textfile ]] || fail 'Install exporters first: textfile directory missing'
fi

# The system's smartd policy is a prerequisite, not an implicit side effect.
check_smartd() {
    local unit load state enabled
    for unit in smartmontools.service smartd.service; do
        load=$(load_state "$unit") || return 1
        case "$load" in not-found) continue ;; masked) ;; *) fail "$unit must be persistently masked or absent before SMART deployment" ;; esac
        enabled=$("$CTL" show -p UnitFileState --value "$unit") || fail "Cannot inspect $unit"
        state=$("$CTL" show -p ActiveState --value "$unit") || fail "Cannot inspect $unit"
        [[ "$enabled" == masked && ( "$state" == inactive || "$state" == failed ) ]] || fail "$unit must be persistently masked and stopped (not masked-runtime)"
    done
}
check_smart_exclusive() {
    local proc rc load
    check_smartd
    load=$(load_state smartctl_exporter.service) || return 1
    [[ "$load" == not-found ]] || fail 'Old smartctl_exporter.service still exists; retire it using the exporters installer or resolve ownership manually'
    for proc in smartd smartctl_export smartctl; do
        if /usr/bin/pgrep -x "$proc" >/dev/null; then
            fail "Competing SMART process: $proc"
        else
            rc=$?
            [[ $rc == 1 ]] || fail "Cannot inspect processes: $proc"
        fi
    done
}
if (( with_smart )); then
    [[ -x /usr/bin/pgrep ]] || fail 'Missing pgrep'
    check_smartd
    # Full deployment delegates retirement of the old managed exporter to D01.
    if (( ! with_exporters )); then check_smart_exclusive; fi
fi

printf '[PROFILE] %s\n' "$PROFILE"
for component in "${components[@]}"; do
    printf '[INSTALL] %s\n' "$component"
    if [[ "$component" == smart-metrics ]]; then check_smart_exclusive; fi
    /bin/bash "$component/install.sh"
done

# Exporters already enable and start their services. Metrics installers do not.
# Only activate selected timers after all selected installations succeeded.
if (( with_smart )); then check_smart_exclusive; fi
for timer in "${timers[@]}"; do
    printf '[ACTIVATE] %s\n' "$timer"
    if [[ "$timer" == smart-metrics.timer ]]; then check_smart_exclusive; fi
    "$CTL" enable --now "$timer"
    "$CTL" is-active --quiet "$timer" || fail "$timer is not active"
    [[ $("$CTL" is-enabled "$timer") == enabled ]] || fail "$timer is not persistently enabled"
done
printf '[OK] Profile %s deployed; component metric/hardware acceptance is separate.\n' "$PROFILE"
