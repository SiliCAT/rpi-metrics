#!/bin/bash
# smart-metrics v0.0.1-awk: remove only its own deployment and runtime data.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo '必须以 root 身份运行' >&2; exit 1; }

CTL=/usr/bin/systemctl
UNITDIR=/etc/systemd/system
STATE=/run/smart-metrics
TEXTDIR=/var/lib/node_exporter/textfile
TIMER=smart-metrics.timer
SERVICE=smart-metrics.service

fail() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
# Never interpret an unreachable systemd manager as an uninstalled unit.
"$CTL" show --property=Version --value >/dev/null || fail '无法连接 systemd，停止卸载。'
load_state() {
    local value
    if value=$("$CTL" show --property=LoadState --value "$1"); then
        printf '%s\n' "$value"
    elif [[ "$value" == not-found ]]; then
        printf '%s\n' "$value"
    else
        fail "无法查询 $1"
    fi
}
stop_unit() {
    local unit=$1 state
    state=$(load_state "$unit") || exit 1
    if [[ "$state" != not-found ]]; then
        "$CTL" stop "$unit" || fail "无法停止 $unit，保留部署文件。"
        state=$("$CTL" show --property=ActiveState --value "$unit") || fail "无法确认 $unit 状态"
        case "$state" in
            inactive|failed) ;;
            *) fail "$unit 仍处于 $state 状态，保留部署文件。" ;;
        esac
    fi
}

printf '%s\n' '[01] 停止 Timer，再停止采集服务'
stop_unit "$TIMER"
stop_unit "$SERVICE"

# The collector holds an exclusive lock inherited by its children. Do not
# unlink a live lock (especially when smartctl is stuck in kernel I/O).
if [[ -e "$STATE/lock" ]]; then
    exec 9<"$STATE/lock"
    /usr/bin/flock -n 9 || fail '采集锁仍被占用；可能存在未退出的 smartctl，暂不清除任何文件。'
fi
# Also check the unit's cgroup if systemd still reports it. The fallback is
# the default system.slice path on the target Debian system (cgroup v2).
service_load=$(load_state "$SERVICE") || exit 1
if [[ "$service_load" != not-found ]]; then
    cg=$("$CTL" show --property=ControlGroup --value "$SERVICE") || fail '无法确认采集服务 cgroup'
else
    cg=''
fi
for cgpath in "$cg" "/system.slice/$SERVICE"; do
    [[ "$cgpath" == /* ]] || continue
    events="/sys/fs/cgroup${cgpath}/cgroup.events"
    if [[ -f "$events" ]]; then
        if /usr/bin/grep -qx 'populated 1' "$events"; then
            fail '采集服务 cgroup 仍有进程，暂不清除任何文件。'
        fi
    fi
done

printf '%s\n' '[02] 清除 Timer 自启动及失败状态'
timer_load=$(load_state "$TIMER") || exit 1
if [[ -e "$UNITDIR/$TIMER" || -L "$UNITDIR/$TIMER" || "$timer_load" != not-found ]]; then
    "$CTL" disable "$TIMER" || fail '无法禁用 Timer，停止卸载。'
    "$CTL" --runtime disable "$TIMER" || fail '无法清除运行期 Timer 启用链接，停止卸载。'
fi
# Remove the exact default enable links even after a partially completed
# uninstall, when systemd can no longer resolve the unit file.
for link in "$UNITDIR/timers.target.wants/$TIMER" "/run/systemd/system/timers.target.wants/$TIMER"; do
    if [[ -L "$link" ]]; then
        /usr/bin/rm -- "$link"
    fi
done
for unit in "$TIMER" "$SERVICE"; do
    unit_load=$(load_state "$unit") || exit 1
    if [[ "$unit_load" != not-found ]]; then
        state=$("$CTL" show --property=ActiveState --value "$unit") || fail "无法确认 $unit 状态"
        if [[ "$state" == failed ]]; then
            "$CTL" reset-failed "$unit" || fail "无法清除 $unit 失败状态"
        fi
    fi
done

printf '%s\n' '[03] 删除本项目安装的文件、运行缓存和指标'
/usr/bin/rm -f -- \
    /usr/local/bin/smart-metrics \
    /etc/default/smart-metrics \
    "$UNITDIR/$SERVICE" \
    "$UNITDIR/$TIMER" \
    "$TEXTDIR/smart.prom"
# Only this collector's atomic-output temporary files, never other .prom files.
shopt -s nullglob
for tmp in "$TEXTDIR"/.smart.prom.tmp.*; do
    /usr/bin/rm -f -- "$tmp"
done
/usr/bin/rm -rf --one-file-system -- "$STATE"
[[ ! -e "$STATE" && ! -L "$STATE" ]] || fail '运行目录仍存在，请检查挂载或权限。'

printf '%s\n' '[04] 重新加载 systemd'
"$CTL" daemon-reload

printf '%s\n' '[OK] smart-metrics 已卸载。' \
    '未修改其他服务、软件包、共享目录、日志和 Prometheus 历史数据。' \
    'smartd / smartctl_exporter 不会自动恢复运行。'
