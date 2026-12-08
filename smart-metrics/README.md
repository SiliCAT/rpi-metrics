# smart-metrics v0.0.2-awk · Raspi4

## 1. 设计目标

**需求背景：** 在 Raspi4 现有的 USB/SATA 存储环境中，Crucial BX100（CT500BX100SSD1）的 SMART 访问存在特殊兼容性问题。社区原版 `smartctl_exporter` 的常规采集方式无法满足本机稳定运行的要求，存在 SMART 查询阻塞及存储链路异常的风险，因此不能继续采用该方案。为在不影响正常存储业务的前提下保留四块 SSD 的 SMART 监控能力，本项目采用固定设备、单盘错峰轮询、限定查询范围、禁止扫描和重试的受控采集方式。

经过分阶段实机验证，目前四盘等频采集已稳定运行，故正式版本取消 BX100 的特殊调度策略，但保留错峰轮询及通用安全保护机制。这一结果不代表原版 exporter 的兼容性问题已经解决，也不意味着 BX100 在其他硬件环境中必然存在同样的问题。

根据 Raspi4 的长期实机使用结论，`smartmontools.service`（smartd）未出现上述兼容性问题，允许其与 smart-metrics 共存；不要求停止、禁用或 mask smartd。禁止旧版 `smartctl_exporter` 参与采集，并继续检查残留的 smartctl 进程。采集锁仅保证本采集器自身互斥，不能保证与 smartd 内部查询完全错峰；本次修订后的共存运行仍需实机回归验收。

在不增加常驻进程、采集端口、Prometheus scrape Job 和额外解析器软件包的前提下，使用 systemd timer、Bash、smartctl 与 POSIX awk 实现固定槽位的单盘 SMART 属性采集，并通过现有 node_exporter textfile collector 交付指标。无需 jq。

每 90 秒推进一个槽位，顺序固定，每次最多查询一块 SSD；本采集器禁止自动扫描、自身并发查询及立即重试。唯一的硬件查询命令为：

```bash
/usr/sbin/smartctl -d sat -A "$device"
```

| 槽位 | 磁盘 | 序列号 | 计划采集间隔 |
|---:|---|---|---:|
| 0 | MX500 | 2335E870D7BE | 360 秒 |
| 1 | BX100 | 1545F0102913 | 360 秒 |
| 2 | MX500 | 2118E59C4A4F | 360 秒 |
| 3 | Samsung 860 EVO | S3Z1NB1KB30251T | 360 秒 |

使用稳定的 ATA by-id 路径，不以 `/dev/sdX` 名称识别磁盘。固定四设备循环轮询，按 0 → 1 → 2 → 3 → 0 的顺序异步、错峰采集。每块盘每日计划查询 240 次，四盘合计 960 次；不集中采集、不补采。取消设备在调度层面的特殊待遇，保留设备在数据解析层面的固有差异。

以上为理论周期，实际采样可能因 Timer 调度、查询超时及服务中断而延迟。轮询状态保存在 `/run/smart-metrics/step`，硬件查询之前原子推进；重启后重新开始。新版状态值为 0～3，兼容旧版 0～19 的状态值（读取后取模 4，下一次写入自动收敛）。旧版实验性频率配置不再需要。

## 2. 文件结构与依赖

```text
smart-metrics/
├── etc/systemd/system/smart-metrics.service
├── etc/systemd/system/smart-metrics.timer
├── usr/local/bin/smart-metrics
├── install.sh
├── uninstall.sh
└── README.md
```

依赖已有的 smartmontools、Bash、POSIX awk、util-linux、procps、coreutils、systemd 及 node_exporter textfile 目录。安装及卸载均不调用包管理器。

## 3. 安装（Raspi4）

先确认备份可用，记录存储链路及内核故障基线。覆盖升级请先执行第 7 节的停止及预检步骤，再运行安装脚本。

```bash
sudo bash ./install.sh
ls -l /dev/disk/by-id/ata-CT2000MX500SSD1_2335E870D7BE \
      /dev/disk/by-id/ata-CT500BX100SSD1_1545F0102913 \
      /dev/disk/by-id/ata-CT2000MX500SSD1_2118E59C4A4F \
      /dev/disk/by-id/ata-Samsung_SSD_860_EVO_500GB_S3Z1NB1KB30251T
```

安装不访问磁盘 SMART，不 enable 或 start Timer，不停止其他服务。要求自身 Timer 和服务处于非运行状态；重复安装会覆盖本项目部署文件，并删除旧版 `/etc/default/smart-metrics`（如存在）。不清理运行缓存及已发布指标。

安装路径归本项目专用。若安装前同名文件已由其他项目占用，应先自行备份或解决冲突；当前安装脚本没有历史版本备份机制。

## 4. 启动与开机自启

```bash
systemctl show -p LoadState smartctl_exporter.service
sudo pgrep -ax smartctl_export || true
sudo pgrep -ax smartctl || true
```

确认旧版 smartctl_exporter 已退役（LoadState=not-found），无 smartctl_exporter 或 smartctl 残留进程。若旧版 Exporter 仍存在，先按 exporters/README.md 完成退役或人工处理归属冲突。smartd 的启用及运行状态保持原样，再执行：

```bash
sudo systemctl start smart-metrics.timer
systemctl list-timers smart-metrics.timer --no-pager
```

运行期间允许 smartd 正常运行，但禁止 smartctl_exporter；避免手工发起可能重叠的 smartctl 查询。脚本使用非阻塞排他锁，并检查 smartctl_exporter 和 smartctl 进程，但不能约束任意外部工具或 smartd 内部查询。不要在 Timer 运行期间手动启动 oneshot 服务，以免额外推进槽位。

完成第 5、7 节验收后，如需开机自启，应先确认旧版 smartctl_exporter 已彻底退役、重启后不会重新激活；无需修改 smartd 的启用状态，然后执行：

```bash
sudo systemctl enable smart-metrics.timer
```

安装脚本不会自行更改任何服务的启用状态；覆盖升级保留原 Timer 的启用状态。

## 5. 数据交付与验收

```bash
sudo journalctl -u smart-metrics.service -n 40 --no-pager
cat /var/lib/node_exporter/textfile/smart.prom
curl -fsS --max-time 15 http://127.0.0.1:9100/metrics | grep '^smart_'
```

`smart.prom` 在 `/var/lib/node_exporter/textfile/` 中原子替换，原有 `raspi4-node` scrape Job 自动读取。无需修改 node_exporter 或 Prometheus 配置。正常情况下，首次启动后约 4.5 分钟加查询耗时，四块磁盘均应出现有效数据。确认四盘的 `smart_poll_enabled` 均为 1，`smart_poll_interval_seconds` 均为 360，并核对采样时间持续更新。

本次修订不改变 v0.0.1-awk 的指标名称、标签及数据类型，已接入 `smart_*` 指标的 Dashboard 和告警规则无需因本次调度收敛而修改。若仍有旧查询使用 `smartctl_device_*` 或 smartd 失败日志，则需另行核对其数据来源；本脚本的失败以 `smart_query_success` 及自身 Journal 为准。

## 6. 指标契约

每盘标签为 `device`（稳定 by-id 文件名）、`model`、`serial`。所有指标类型均为 gauge。

| 指标 | 含义 |
|---|---|
| `smart_poll_enabled` | 四盘固定为 1，保留既有指标接口；不代表查询成功 |
| `smart_poll_interval_seconds` | 四盘固定为 360 秒（计划采样周期） |
| `smart_sample_timestamp_seconds` | 最后一次有效硬件采样时间（Unix 秒） |
| `smart_last_attempt_timestamp_seconds` | 最后一次尝试查询时间（Unix 秒） |
| `smart_query_success` | 最近一次查询及解析是否成功，不代表磁盘整体健康 |
| `smart_query_exit_status` | 最近一次实际 smartctl/timeout 调用的退出码（若有） |
| `smart_metrics_last_run_timestamp_seconds` | 最后一次发布指标的时间（不代表硬件查询成功） |
| `smart_temperature_celsius` | 温度 |
| `smart_remaining_life_percent` | 剩余寿命百分比，仅 MX500/BX100 |
| `smart_wear_index` | 磨损归一化指标，MX500/Samsung；不能统一解释为剩余寿命百分比 |
| `smart_reallocated_sector_count` | 重映射扇区数 |
| `smart_pending_sector_count` | 待处理扇区数 |
| `smart_offline_uncorrectable_count` | 离线不可纠正错误数 |
| `smart_reported_uncorrectable_count` | 已报告不可纠正错误数 |
| `smart_crc_error_count` | CRC 错误计数 |
| `smart_power_on_hours` | 通电小时数 |
| `smart_power_cycle_count` | 通电次数 |
| `smart_power_loss_raw` | 厂商特定的断电相关原始值 |

四块盘均输出固定的采集启用状态和计划周期；从未查询过的盘不伪造采样及尝试数据。不支持的属性不输出，不补零。实际采样时间是独立指标，不作为 Prometheus exposition 行的显式时间戳。

不同固件的属性语义、名称及计量单位可能不同，作为告警依据前应与真实属性表核对。`-A` 未显式请求整体健康检查 `-H`，不生成虚假的 `smart_health` 指标。

### 6.1 解析与故障处理

使用 `LC_ALL=C` 与 POSIX awk 解析传统 ATA 属性表。拒绝退出状态低三位（bit 0–2）非零、属性表缺失或格式不合法、输出中出现不一致的序列号、缺少必需温度/重映射/CRC 属性的样本。`-A` 通常不输出序列号，设备身份主要依赖已配置的稳定 by-id 路径。

仅接受明确的数值 RAW_VALUE；温度允许数字后跟括号说明；MX500 的打包温度值大于 255 时取低字节。无法解释的可选复合原始字段省略。高位退出状态保留，不解释为整体健康结果。

失败时保留该盘最后一次有效采样及原时间戳，记录尝试失败，并推进轮询，不立即重试。用户态查询超时 40 秒、强制终止宽限 5 秒；服务启动超时 60 秒、停止超时 5 秒。上述限制不保证终止进入不可中断内核 I/O（D-State）的进程。出现超时或非零状态应调查；出现存储异常应停止采集。

### 6.2 Prometheus 查询（Grafana Explore）

```promql
smart_poll_enabled{instance="Raspi4",job="raspi4-node"}
```

```promql
time() - smart_sample_timestamp_seconds{instance="Raspi4",job="raspi4-node"}
```

温度有效性过滤示例：6 分钟采样的样本年龄上限为 14 分钟（两个计划周期加 120 秒宽限）。

```promql
smart_temperature_celsius{instance="Raspi4",job="raspi4-node"}
and on(instance,job,serial)
(
  (time() - smart_sample_timestamp_seconds{instance="Raspi4",job="raspi4-node"} >= 0)
  and on(instance,job,serial)
  (time() - smart_sample_timestamp_seconds{instance="Raspi4",job="raspi4-node"}
    <= on(instance,job,serial)
    (2 * smart_poll_interval_seconds{instance="Raspi4",job="raspi4-node"} + 120))
)
and on(instance,job) (up{instance="Raspi4",job="raspi4-node"} == 1)
```

结合 `smart_query_success` 区分最近一次查询失败与仍在有效期内的旧样本。重启后旧 `.prom` 可能保留至首次发布，应按采样时间判断；必要时另加 `smart_sample_timestamp_seconds >= on(instance,job) group_left node_boot_time_seconds` 排除上次启动的样本。运行缓存不跨重启恢复，历史样本由 Prometheus 保存。无数据或数据过期均不等于健康。

## 7. 覆盖升级与回归验收

从 v0.0.1-awk 升级无需先卸载。停止 Timer，等待当前服务自然退出；确认 service 已停止、无残留 SMART 进程后再安装。以下预检应在 Raspi4 上执行：

```bash
sudo systemctl stop smart-metrics.timer
systemctl show -p ActiveState -p SubState smart-metrics.service
sudo pgrep -ax smartctl || true
```

确认 service 已退出且无残留进程；若仍在执行，等待其正常退出并重新检查。若存在 D-State 或其他存储异常，不继续升级，不删除锁或运行目录。旧版 smartctl_exporter 须保持退役；smartd 不需要停止。

```bash
sudo bash ./install.sh
sudo test ! -e /etc/default/smart-metrics && sudo test ! -L /etc/default/smart-metrics
sudo systemctl cat smart-metrics.service
sudo systemctl start smart-metrics.timer
```

确认旧配置已不存在，service 不再引用该配置（含手工添加的 drop-in）。升级不主动清除 `/run/smart-metrics/` 或 `smart.prom`，既有槽位和最后一次有效样本得以保留；新状态自动收敛为 0～3。Timer、硬件访问方式和 AWK 解析器不变。

回归验收至少观察一个完整轮询周期，并建议持续观察 24 小时：

- Journal 按固定槽位 0 → 1 → 2 → 3 → 0 循环（升级可能从任意槽位开始），无策略性跳过；每次仅查询一块磁盘。
- 四盘的查询成功状态、采样时间、计划周期及设备标签符合第 5、6 节要求；检查 Prometheus/Grafana 既有查询和指标的连续性。
- 若 smartd 正常运行，确认不再因其常驻而阻断 smart-metrics 的采集，并观察两者共存时的存储链路稳定性。
- 无新增 UAS Abort、USB Reset、USB Disconnect、I/O Error、Hung Task、LVM Timeout 等存储故障；按升级开始时间核查本机及中央日志，不仅依赖 Dashboard 的滚动统计窗口。
- 脚本输出 BEGIN、END、FAIL 等诊断日志；查询失败也可通过 `smart_query_success` 查询。失败时检查样本年龄，不将旧样本视为本次采集成功。

## 8. 紧急停止（保留现场）

```bash
sudo systemctl stop smart-metrics.timer smart-metrics.service
sudo pgrep -ax smartctl || true
```

出现新增存储链路故障立即停止，不等待回归观察期结束。此操作保留采样、轮询状态和部署文件，不是卸载。确认遗留 smartctl 已退出且存储状态已核实之前，不主动启动额外的 SMART 查询；若故障调查期间人工停止了 smartd，应在确认链路安全后再决定是否恢复。

## 9. 完整卸载（install 的逆操作）

```bash
sudo bash ./uninstall.sh
```

卸载脚本独立运行，不需要依赖安装目录中的其他文件；可以重复执行。无需事先手动停止 Timer。卸载按以下顺序进行：

1. 先停止 Timer，阻止新的轮询，再停止 oneshot 服务。确认 systemd 可用、服务已停止且运行锁可获得；若服务 cgroup 仍有进程（cgroup v2），则拒绝清理。
2. disable Timer，清除其持久化及运行期启用链接；如有失败状态则 reset-failed。
3. 删除本项目专属文件、运行缓存、已发布指标和原子写入的残留临时文件。
4. daemon-reload，使 systemd 不再加载已删除的单元。

### 9.1 清理范围

| 类型 | 路径或对象 | 处理方式 |
|---|---|---|
| 可执行文件 | `/usr/local/bin/smart-metrics` | 删除 |
| 旧版遗留配置 | `/etc/default/smart-metrics` | 若存在则删除；新版不再安装或引用 |
| 单元 | `/etc/systemd/system/smart-metrics.service` | 删除 |
| 单元 | `/etc/systemd/system/smart-metrics.timer` | 删除 |
| 启用链接 | `/etc/systemd/system/timers.target.wants/smart-metrics.timer` | disable 并清理残留符号链接 |
| 运行期启用链接 | `/run/systemd/system/timers.target.wants/smart-metrics.timer` | disable --runtime 并清理残留符号链接 |
| 运行目录 | `/run/smart-metrics/` | 删除（轮询计数、锁、采样缓存、查询记录和临时工作目录） |
| 指标 | `/var/lib/node_exporter/textfile/smart.prom` | 删除 |
| 临时指标 | `/var/lib/node_exporter/textfile/.smart.prom.tmp.*` | 删除仅匹配本项目前缀的残留文件 |

若停止失败、运行锁被占用或服务 cgroup 仍有进程，卸载退出，不删除部署文件及运行数据。尤其不要通过删除锁文件绕过阻塞检查。排除故障后重新执行卸载即可。

### 9.2 卸载边界

本项目未修改其他组件的安装或配置，因此卸载不删除 smartmontools、node_exporter、lvm-metrics、zfs_exporter、rsyslog 等软件和共享目录，不修改 Prometheus/Grafana 配置，不改变 smartd 的运行或启用状态，也不自动恢复旧版 smartctl_exporter。若确实要恢复原采集方式，应在确认磁盘及链路安全后另行决定，而不是由卸载脚本自动恢复。

历史 journal、中央 rsyslog/Loki 日志、Prometheus TSDB 历史样本、Shell 历史等不主动清除。删除 `smart.prom` 后，正常成功的下一轮 scrape 将使对应时间序列进入 stale 状态，历史区间仍可查询。手工添加的 systemd drop-in、其他部署之外的配置、用户下载的压缩包及解包目录不属于 install 的产物，不自动删除。同名文件若在安装之前已存在且未备份，无法恢复其原始内容。卸载假定本项目路径由 smart-metrics 专用，且没有并发的人工安装、启动等管理操作。

### 9.3 卸载验收

```bash
systemctl show -p LoadState -p ActiveState smart-metrics.timer smart-metrics.service
systemctl list-timers --all --no-pager | grep smart-metrics || true

for p in /usr/local/bin/smart-metrics \
         /etc/default/smart-metrics \
         /etc/systemd/system/smart-metrics.service \
         /etc/systemd/system/smart-metrics.timer \
         /etc/systemd/system/timers.target.wants/smart-metrics.timer \
         /run/systemd/system/timers.target.wants/smart-metrics.timer \
         /run/smart-metrics \
         /var/lib/node_exporter/textfile/smart.prom; do
    if [ -e "$p" ] || [ -L "$p" ]; then printf '残留：%s\n' "$p"; fi
done
sudo find /var/lib/node_exporter/textfile -maxdepth 1 -name '.smart.prom.tmp.*' -print
curl -fsS --max-time 15 http://127.0.0.1:9100/metrics | grep '^smart_' || true
```

预期两个单元 `LoadState=not-found`、`ActiveState=inactive`，Timer 列表无 smart-metrics，路径和临时文件检查无残留，本地 exporter 不再提供本项目的 `smart_*` 序列。若还有同名前缀的其他采集器，应按指标来源区分，不能据此删除其他文件。确认 curl 本身成功后才可将无匹配结果视为通过。

Prometheus 即时查询 `smart_poll_enabled{instance="Raspi4",job="raspi4-node"}` 在成功 scrape 后应不再返回本项目的序列；历史查询仍然保留。

## 10. 验证情况

此前 awk 版本只修改解析器、命令输出格式和依赖检查，Timer、service、配置、指标契约、缓存及失败处理不变。此前离线测试包括 Bash 语法、三阶段共 60 个模拟槽位（15/16/20 次查询）、BX100 真实文本样本、MX500 和 Samsung 模拟样本、复合/打包温度、缺少必需属性、传输故障和高位退出状态、旧样本保留及 Prometheus exposition 解析。

此前版本的卸载脚本曾通过 Bash 语法检查及隔离目录中的模拟 systemd 安装/卸载、重复卸载、故障阻断及共享文件保留测试。本版保持该卸载脚本原样（包括旧版配置的清理），不改变其既有业务。

v0.0.2-awk 将已在实际使用中稳定运行的四盘等频采集固化为唯一调度模式，删除实验性配置文件及引用；保留固定设备顺序、原硬件查询方式、AWK 解析器、保护机制及指标契约。此次离线验收见交付说明；尚未在 Raspi4 上部署新版或进行真实 SMART 查询与 Prometheus/Grafana 回归验收。
