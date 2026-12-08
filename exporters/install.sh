#!/usr/bin/env bash
set -euo pipefail

# Requires bash, GNU coreutils, systemd, and a Debian-like user-management environment.
# Run from anywhere; files are loaded relative to this script's directory.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
MARKER='# Managed by: prometheus-host-exporters'
SERVICES=(node_exporter zfs_exporter)
LEGACY=smartctl_exporter

fail() { printf '[ERR] %s\n' "$*" >&2; exit 1; }
info() { printf '[INFO] %s\n' "$*"; }

[[ $EUID -eq 0 ]] || fail '必须以 root 身份运行（sudo）。'
[[ -d /run/systemd/system ]] || fail '目标系统未运行 systemd。'
command -v systemctl >/dev/null || fail '没有 systemctl。'
systemctl show -p Version --value >/dev/null || fail '无法连接 systemd。'

# systemctl may report a missing unit with a non-zero status.
unit_property() {
    local unit=$1 property=$2 state
    if state=$(systemctl show -p LoadState --value "$unit"); then :
    elif [[ "$state" != not-found ]]; then return 1
    fi
    if [[ "$state" == not-found ]]; then
        [[ "$property" != LoadState ]] || printf '%s\n' "$state"
        return 0
    fi
    systemctl show -p "$property" --value "$unit"
}

info '1/6 检查全部安装源文件与目标文件归属'
for name in "${SERVICES[@]}"; do
    src_bin="$SCRIPT_DIR/usr/local/bin/$name"
    src_unit="$SCRIPT_DIR/etc/systemd/system/$name.service"
    dst_bin="/usr/local/bin/$name"
    dst_unit="/etc/systemd/system/$name.service"

    [[ -f "$src_bin" && -x "$src_bin" ]] || fail "二进制缺失或不可执行：$src_bin"
    [[ -f "$src_unit" ]] || fail "systemd 单元缺失：$src_unit"
    grep -Fqx -- "$MARKER" "$src_unit" || fail "单元没有套件归属标记：$src_unit"

    # Never overwrite a symlink or a unit installed by another package.
    [[ ! -L "$dst_bin" && ! -L "$dst_unit" ]] || fail "目标存在符号链接，拒绝覆盖：$name"
    if [[ -e "$dst_unit" ]]; then
        grep -Fqx -- "$MARKER" "$dst_unit" || fail "存在不受本安装包管理的单元：$dst_unit"
    elif [[ -e "$dst_bin" ]]; then
        fail "存在无法确认归属的二进制：$dst_bin"
    fi

    # A systemd unit could exist in /usr/lib or /lib even without /etc unit.
    active_fragment="$(unit_property "$name.service" FragmentPath)" || fail "无法查询 $name.service"
    if [[ -n "$active_fragment" && "$active_fragment" != "$dst_unit" ]]; then
        fail "发现其他来源的 systemd 单元：$name.service -> $active_fragment"
    fi
done

command -v pgrep >/dev/null || fail '缺少 pgrep（procps）。'
command -v zpool >/dev/null || fail '缺少 zpool：请先确认 OpenZFS 工具已安装。'
command -v zfs >/dev/null || fail '缺少 zfs：请先确认 OpenZFS 工具已安装。'

# Retire only the legacy exporter installed by this suite. Unknown ownership
# (including a local mask or an orphan binary) requires manual resolution.
legacy_unit="/etc/systemd/system/$LEGACY.service"
legacy_bin="/usr/local/bin/$LEGACY"
legacy_fragment="$(unit_property "$LEGACY.service" FragmentPath)" || fail "无法查询 $LEGACY.service"
legacy_dropins="$(unit_property "$LEGACY.service" DropInPaths)" || fail "无法查询 $LEGACY.service drop-in"
[[ -z "$legacy_dropins" ]] || fail "旧版 $LEGACY.service 存在 drop-in，请先人工处理：$legacy_dropins"
for dir in /usr/lib/systemd/system /lib/systemd/system /run/systemd/system; do
    [[ ! -e "$dir/$LEGACY.service" && ! -L "$dir/$LEGACY.service" ]] || fail "存在其他来源的旧版单元：$dir/$LEGACY.service"
done
[[ ! -L "$legacy_unit" && ! -L "$legacy_bin" ]] || fail "旧版 $LEGACY 存在符号链接，请先人工处理。"
if [[ -e "$legacy_unit" ]]; then
    [[ -f "$legacy_unit" ]] && grep -Fqx -- "$MARKER" "$legacy_unit" || fail "旧版单元归属不明：$legacy_unit"
    [[ -z "$legacy_fragment" || "$legacy_fragment" == "$legacy_unit" ]] || fail "旧版单元来源不明：$legacy_fragment"
    [[ ! -e "$legacy_bin" || -f "$legacy_bin" ]] || fail "旧版二进制不是普通文件：$legacy_bin"
else
    [[ -z "$legacy_fragment" && ! -e "$legacy_bin" ]] || fail "旧版 $LEGACY 仍有未知来源单元或孤立二进制，请先人工处理。"
fi
[[ ! -e /var/lib/node_exporter/textfile || -d /var/lib/node_exporter/textfile ]] || fail 'textfile 路径不是目录。'

info '2/6 确保 prometheus 运行账户存在'
if ! getent group prometheus >/dev/null; then
    groupadd --system prometheus
fi
if ! getent passwd prometheus >/dev/null; then
    useradd --system --gid prometheus --no-create-home --shell /usr/sbin/nologin prometheus
fi

info '3/6 退出旧版 SMART Exporter，停止受管理服务'
if [[ -f "$legacy_unit" ]]; then
    systemctl disable --now "$LEGACY.service"
    systemctl --runtime disable "$LEGACY.service"
    state="$(systemctl show -p ActiveState --value "$LEGACY.service")" || fail "无法确认 $LEGACY.service 状态"
    case "$state" in inactive|failed) ;; *) fail "$LEGACY.service 尚未停止：$state" ;; esac
fi
# Linux comm is truncated to 15 characters; do not remove a live executable.
if pgrep -x smartctl_export >/dev/null; then
    fail '仍有 smartctl_exporter 进程，请先人工处理。'
else
    [[ $? == 1 ]] || fail '无法检查 smartctl_exporter 进程。'
fi
if [[ -f "$legacy_unit" ]]; then
    rm -f -- "$legacy_bin" "$legacy_unit"
    systemctl daemon-reload
fi
legacy_state="$(unit_property "$LEGACY.service" LoadState)" || fail "无法确认 $LEGACY.service 已退出"
[[ "$legacy_state" == not-found ]] || fail "旧版 $LEGACY.service 未彻底退出：$legacy_state"

for name in "${SERVICES[@]}"; do
    if [[ -f "/etc/systemd/system/$name.service" ]]; then
        systemctl stop "$name.service"
    fi
done

info '4/6 安装二进制与 systemd 单元，创建 textfile 目录'
# Install units first: their ownership markers make an interrupted initial
# installation safe to retry even if some binaries have already been copied.
for name in "${SERVICES[@]}"; do
    install -D -o root -g root -m 0644 \
      "$SCRIPT_DIR/etc/systemd/system/$name.service" "/etc/systemd/system/$name.service"
done
for name in "${SERVICES[@]}"; do
    install -D -o root -g root -m 0755 \
      "$SCRIPT_DIR/usr/local/bin/$name" "/usr/local/bin/$name"
done
if [[ ! -e /var/lib/node_exporter/textfile ]]; then
    install -d -o root -g root -m 0755 /var/lib/node_exporter/textfile
elif [[ ! -d /var/lib/node_exporter/textfile ]]; then
    fail '/var/lib/node_exporter/textfile 已存在但不是目录。'
fi

info '5/6 重新加载 systemd 并启用、重启全部服务'
systemctl daemon-reload
for name in "${SERVICES[@]}"; do
    systemctl enable "$name.service"
    systemctl restart "$name.service"
done

info '6/6 打印服务状态（不进行网络访问）'
for name in "${SERVICES[@]}"; do
    printf '%-26s ' "$name.service"
    systemctl is-active "$name.service"
done
info '安装/重复升级完成。textfile 目录保留，未清理任何已有 .prom 指标文件。'
