#!/usr/bin/env bash
set -euo pipefail

# Safe uninstall: remove only binaries and units with our ownership marker.
# Keep textfile data, users, groups, and any unrelated configuration.
MARKER='# Managed by: prometheus-host-exporters'
# Include the retired exporter solely to support uninstalling the old suite.
SERVICES=(node_exporter zfs_exporter smartctl_exporter)

[[ $EUID -eq 0 ]] || { echo '[ERR] 必须以 root 身份运行。' >&2; exit 1; }
[[ -d /run/systemd/system ]] || { echo '[ERR] 目标系统未运行 systemd。' >&2; exit 1; }

systemctl show -p Version --value >/dev/null || { echo '[ERR] 无法连接 systemd。' >&2; exit 1; }

removed=0
for name in "${SERVICES[@]}"; do
    unit="/etc/systemd/system/$name.service"
    bin="/usr/local/bin/$name"
    if [[ -f "$unit" && ! -L "$unit" ]] && grep -Fqx -- "$MARKER" "$unit"; then
        echo "[INFO] 停止/禁用已确认归属的 $name.service"
        systemctl disable --now "$name.service" || {
            echo "[ERR] 无法停止或禁用 $name.service，未删除它的文件。" >&2
            exit 1
        }
        systemctl --runtime disable "$name.service"
        state="$(systemctl show -p ActiveState --value "$name.service")"
        case "$state" in
            inactive|failed) ;;
            *) echo "[ERR] $name.service 尚未停止：$state" >&2; exit 1 ;;
        esac
        # Refuse to remove a symlinked binary.
        if [[ -L "$bin" ]]; then
            echo "[WARN] $bin 是符号链接，保留它。" >&2
        else
            rm -f -- "$bin"
        fi
        rm -f -- "$unit"
        removed=$((removed + 1))
    else
        echo "[SKIP] $name.service 没有本套件归属标记；不停止、不删除。"
    fi
done

if (( removed > 0 )); then
    systemctl daemon-reload
    systemctl reset-failed "${SERVICES[@]/%/.service}" >/dev/null 2>&1 || true
fi

echo '[INFO] 卸载已结束；保留 /var/lib/node_exporter/textfile/ 与所有自定义指标。'
echo '[INFO] 保留 prometheus 账户和组；不触碰其他配置文件。'
