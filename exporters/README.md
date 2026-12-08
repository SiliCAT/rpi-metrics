# Raspi4 · Exporters

独立部署 Node Exporter 和 ZFS Exporter。SMART 由独立的 `smart-metrics` 采集；本组件不再安装 `smartctl_exporter`，也不要求 smartmontools。

## 安装

在 `exporters/usr/local/bin/` 放入适用于目标机器且支持现有 service 参数的 `node_exporter`、`zfs_exporter` 两个外部可执行文件（不纳入 Git，不自动下载）。目标系统需运行 systemd，已安装 OpenZFS 工具 `zpool`、`zfs`，端口 9100、9134 可用。

```bash
chmod +x exporters/usr/local/bin/{node_exporter,zfs_exporter}
sudo bash exporters/install.sh
```

安装器沿用原行为：检查文件归属、建立 prometheus 账户和共享 textfile 目录、安装并 enable/restart 两个服务。重复安装会短暂中断两个 Exporter 的采集，不会删除现有指标文件。脚本可从任意工作目录调用。

## 从旧三 Exporter 版本升级

安装器会先停止并禁用本套件有归属标记的旧 `smartctl_exporter.service`，清除运行期启用关系，确认没有残留同名进程，再删除其单元及二进制。重新加载后要求旧单元为 `not-found`；不再安装或启用它。

如存在来源不明的旧单元、符号链接（含 mask）、生效的 drop-in、孤立二进制或残留进程，安装器拒绝自动迁移；先人工核对归属及运行状态，不要强行删除。脚本不修改 `smartd` / `smartmontools.service`。依据 Raspi4 长期实机使用结论，smartd 可以与 smart-metrics 共存，无需为本监控部署停止、禁用或 mask smartd；已有 mask 也不会由部署脚本自动解除。其他来源的服务或人工启动的 SMART 工具不属于本组件管理范围。

## 卸载

```bash
sudo bash exporters/uninstall.sh
```

仅停止、禁用并清理有本套件归属标记的服务及对应文件；兼容旧三 Exporter 版本。保留 prometheus 账户、组、共享 `/var/lib/node_exporter/textfile/` 及所有指标，不卸载公共软件包，不修改其他 Collector 或其 Timer。手工 drop-in 不自动删除；归属不明的单元保留并报告。

## 验收

```bash
systemctl is-enabled node_exporter.service zfs_exporter.service
systemctl is-active node_exporter.service zfs_exporter.service
systemctl show -p LoadState smartctl_exporter.service
sudo pgrep -ax smartctl_export || true
curl -fsS --max-time 15 http://127.0.0.1:9100/metrics >/dev/null
curl -fsS --max-time 15 http://127.0.0.1:9134/metrics >/dev/null
```

预期两个 Exporter 均 enabled、active，旧 SMART Exporter 为 not-found，且没有对应残留进程。两份 service 内容沿用原版，二进制版本和实机指标需另行验收。
