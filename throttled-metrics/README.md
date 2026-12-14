# Raspberry Pi throttled metrics · Raspi4

每 15 秒由 `raspi-throttled-metrics.timer` 调用 oneshot 服务，执行 `/usr/local/bin/raspi-throttled-query` 并原子发布 `raspi_throttled.prom`。当前和历史状态位分开输出，历史状态位不是事件计数器。读取失败时显式输出 `raspi_throttled_read_success 0`，不伪造正常状态。

## 安装与激活

依赖 Bash、systemd、GNU coreutils、已有的 node_exporter textfile 目录及独立部署的 [`raspi-throttled-query`](https://github.com/SiliCAT/raspi-throttled)。管理员须先核验可信产物并将可执行文件安装到 `/usr/local/bin/raspi-throttled-query`（root:root，0755）；运行环境须提供兼容的 `/dev/vchiq`。安装器只检查必要程序和共享目录，不下载或安装查询程序、不加载驱动、不读取硬件。覆盖升级前停止 Timer，等待 service 退出。

```bash
sudo systemctl stop raspi-throttled-metrics.timer   # 仅覆盖升级时需要
sudo bash throttled-metrics/install.sh
sudo systemctl start raspi-throttled-metrics.timer
```

安装器不启动或 enable Timer，不删除已有指标；重复安装保留原启用状态。安装路径由本组件专用；同名单元或符号链接冲突应先人工核对。管理操作不得并发进行。

## 验收及开机自启

```bash
systemctl list-timers raspi-throttled-metrics.timer --all
sudo journalctl -u raspi-throttled-metrics.service -n 20 --no-pager
cat /var/lib/node_exporter/textfile/raspi_throttled.prom
curl -fsS http://127.0.0.1:9100/metrics | grep '^raspi_throttled_'
sudo systemctl enable raspi-throttled-metrics.timer   # 仅验收成功后执行
```

确认 `raspi_throttled_read_success 1`、当前和历史状态位合理，指标持续发布。service 执行成功本身不代表固件读取成功。无参数运行时使用固定查询程序，保留 4 秒 timeout（1 秒后强制终止）和 10 秒 service 启动超时；查询错误的 stderr 保留在 Journal 中。不改变设备权限，不自动回退 sysfs。双参数 `[input-file output-file]` 仍用于隔离测试，不访问真实固件。

## 卸载

```bash
sudo bash throttled-metrics/uninstall.sh
```

停止 Timer 和 service、检查残留 cgroup 进程、禁用 Timer，再删除本组件的程序、两份单元、`raspi_throttled.prom` 和 `.raspi-throttled.*`。保留共享目录、其他指标、独立查询程序 `/usr/local/bin/raspi-throttled-query`、内核驱动、软件包、历史数据和手工 drop-in。不需要安装目录中的其他文件。可重复执行；停止失败或存在残留进程时拒绝删除部署文件。
