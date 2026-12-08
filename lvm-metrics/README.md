# LVM thin-pool metrics · Raspi4

每 60 秒由 `lvm-metrics.timer` 触发 oneshot 服务，以只读 dmsetup 查询两个现有 thin pool：`default/IncusThinPool`、`pogobulk/IncusThinPool`。不扫描 LVM 元数据、不激活设备、不提交元数据。采集程序向 stdout 生成指标，由 service 原子发布 `lvm.prom`；失败时 service 删除旧指标，避免将旧值误作当前状态。

## 安装与激活

依赖 Bash、systemd、dmsetup、awk、GNU coreutils 及已有的 node_exporter textfile 目录。先完成 Exporters 部署；若为覆盖升级，先停止 Timer，等待 service 退出。

```bash
sudo systemctl stop lvm-metrics.timer   # 仅覆盖升级时需要
sudo bash lvm-metrics/install.sh
sudo systemctl start lvm-metrics.timer
```

安装器不访问 LVM、不启动或 enable Timer、不清除既有指标。重复安装保留原启用状态。安装路径由本组件专用；存在其他来源单元或同名符号链接时应先人工核对。管理操作不得并发进行。

## 验收及开机自启

```bash
systemctl list-timers lvm-metrics.timer --all
sudo journalctl -u lvm-metrics.service -n 20 --no-pager
cat /var/lib/node_exporter/textfile/lvm.prom
curl -fsS http://127.0.0.1:9100/metrics | grep '^lvm_thin_pool_'
sudo systemctl enable lvm-metrics.timer   # 仅验收成功后执行
```

确认两个预期 thin pool 均存在，指标持续更新，且与实际状态一致。若目标机器的 VG/POOL 不同，应在部署前审核 service 的固定参数。

## 卸载

```bash
sudo bash lvm-metrics/uninstall.sh
```

停止 Timer 和 service、检查残留 cgroup 进程、禁用 Timer，再删除本组件的程序、两份单元、`lvm.prom` 和 `.lvm.prom.tmp.*`。保留共享 textfile 目录、其他指标、软件包、历史数据和手工 drop-in。不需要安装目录中的其他文件。可重复执行；停止失败或存在残留进程时拒绝删除部署文件。
