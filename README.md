# rpi-metrics

Raspi4 宿主机监控组件的独立交付与组合部署底本（Debian / systemd）。

## 1. 设计目标与适用范围

在已有 Prometheus / Grafana 体系中，以尽量少的常驻进程和运行时依赖，交付宿主机、ZFS、LVM thin pool、SSD SMART 及 Raspberry Pi 固件状态指标。

- **组件独立**：每个组件自行维护安装、卸载、采集程序、systemd 单元和专项文档，可单独升级或测试。
- **统一部署**：顶层 `deploy.sh` 仅按 PROFILE 编排独立安装器和激活操作；新系统可以一次部署整套监控。
- **原生调度**：常驻 Exporter 使用 Service，周期 Collector 使用 Service + Timer；不引入 Cron、Generator、公共安装器或新的运行时调度框架。
- **统一交付**：周期 Collector 使用 node_exporter textfile collector；诊断日志使用 Journal，由现有日志体系按需接收。不在本仓库部署中央 Prometheus、Grafana、Logging 或 Alerting。

本项目源于 Raspi4 的实际运维需求：现有 USB/SATA 环境中的 Crucial BX100 在社区原版 smartctl_exporter 的采集方式下存在 SMART 查询阻塞和存储链路异常风险，故以受控单盘错峰轮询替代原版 Exporter。四盘等频采集已在此前实机运行中得到验证，设备调度不再特殊对待 BX100，数据解析仍保留型号差异。

本仓库目前包含本机特定磁盘 by-id、LVM 池名和 Raspberry Pi 用户态固件查询接口，并非无需适配的通用 Linux 安装包。换机或更换硬件须先审核对应组件的固定配置。

## 2. 组件总览

| 组件目录 | 业务 | 运行方式 | 计划周期 | 指标交付 |
|---|---|---|---|---|
| [exporters](exporters/README.md) | Node Exporter | 常驻 Service | — | HTTP :9100/metrics |
| [exporters](exporters/README.md) | ZFS Exporter | 常驻 Service | — | HTTP :9134/metrics |
| [lvm-metrics](lvm-metrics/README.md) | LVM thin pool 容量与状态 | oneshot + Timer | 60s | lvm.prom |
| [smart-metrics](smart-metrics/README.md) | 四块 SSD SMART 属性 | oneshot + Timer | 90s/槽位，360s/盘 | smart.prom |
| [throttled-metrics](throttled-metrics/README.md) | 欠压、限频、节流及历史状态位 | oneshot + Timer | 15s | raspi_throttled.prom |

```text
lvm-metrics ────────────┐
smart-metrics ──────────┼─> /var/lib/node_exporter/textfile/
raspi-throttled-metrics ┘                │
                                        v
                                  node_exporter :9100 ──┐
                                  zfs_exporter  :9134 ──┴─> Prometheus ─> Grafana

各组件诊断日志 ─> systemd Journal ─> 现有独立 Logging 体系（如已配置）
```

周期均为正常调度下的计划值，不保证每次均有有效样本。三个 Collector 独立运行，仅共享 textfile 交付目录。LVM 查询失败时清除旧指标；SMART 查询失败时保留最后有效样本及其采样时间；Throttled 读取失败时显式发布失败状态，不伪造正常值。专项数据语义见各组件 README。

## 3. 文件结构

```text
rpi-metrics/
├── README.md
├── deploy.sh
├── exporters/
│   ├── .gitignore
│   ├── README.md
│   ├── install.sh
│   ├── uninstall.sh
│   ├── etc/systemd/system/
│   │   ├── node_exporter.service
│   │   └── zfs_exporter.service
│   └── usr/local/bin/             # 本地准备，外部二进制不纳入 Git
├── lvm-metrics/
│   ├── README.md
│   ├── install.sh
│   ├── uninstall.sh
│   ├── etc/systemd/system/
│   │   ├── lvm-metrics.service
│   │   └── lvm-metrics.timer
│   └── usr/local/bin/lvm-metrics
├── smart-metrics/
│   ├── README.md
│   ├── install.sh
│   ├── uninstall.sh
│   ├── etc/systemd/system/
│   │   ├── smart-metrics.service
│   │   └── smart-metrics.timer
│   └── usr/local/bin/smart-metrics
└── throttled-metrics/
    ├── README.md
    ├── install.sh
    ├── uninstall.sh
    ├── etc/systemd/system/
    │   ├── raspi-throttled-metrics.service
    │   └── raspi-throttled-metrics.timer
    └── usr/local/libexec/raspi-throttled-metrics
```

每个组件的 `etc/`、`usr/` 采用目标系统相对路径组织。安装器按固定规则安装自身文件；卸载器不依赖源码目录中的其他文件。Git 不跟踪空目录，外部二进制目录由用户自行准备，系统上的共享 textfile 目录由 Exporters 安装器创建。

## 4. 统一部署（PROFILE）

### 4.1 前置条件

目标系统应运行 systemd，具备 Bash、GNU coreutils 等基础工具及所选组件的依赖。安装器不负责安装软件包、下载二进制、构建驱动或修改中央监控配置。

| 组件 | 主要专项依赖或环境 |
|---|---|
| Exporters | 适配目标架构及现有 Service 参数的 node_exporter、zfs_exporter；OpenZFS 工具 zpool / zfs；端口 9100、9134 可用 |
| LVM | dmsetup、awk、timeout；两个预期 thin pool：default/IncusThinPool、pogobulk/IncusThinPool |
| SMART | smartmontools（smartctl）、awk、flock、timeout、pgrep；四块固定 ATA by-id 设备；旧 smartctl_exporter 已退役或可由 Exporters 安装器安全退役 |
| Throttled | timeout、cat、mktemp；兼容的 /dev/vchiq；管理员预先安装 /usr/local/bin/raspi-throttled-query（独立交付，不由本仓库安装或卸载） |

部署前确认目标文件归属、现有硬件配置和备份。不要并发执行安装、卸载、人工启动等管理操作。

选择包含 Exporters 的 PROFILE 时，从仓库根目录执行：

```bash
mkdir -p exporters/usr/local/bin
# 将已经取得并核验的两个外部二进制放入上述目录后：
chmod +x exporters/usr/local/bin/{node_exporter,zfs_exporter}
```

不放入 smartctl_exporter，也不将外部二进制提交 Git。

### 4.2 PROFILE 定义

| PROFILE | Exporters | LVM | SMART | Throttled |
|---|:---:|:---:|:---:|:---:|
| full | ✓ | ✓ | ✓ | ✓ |
| exporters | ✓ | — | — | — |
| metrics | — | ✓ | ✓ | ✓ |

```bash
sudo bash deploy.sh full
# 或仅部署所需组合（二选一，按实际需求）：
# sudo bash deploy.sh exporters
# sudo bash deploy.sh metrics

bash deploy.sh --help
```

PROFILE 直接定义在 [deploy.sh](deploy.sh) 的 case 分支中，不另设配置文件。执行顺序为 Exporters → LVM → SMART → Throttled（仅调用选中的组件）；全部选定安装器成功后，再按顺序 enable --now 所选 Metrics Timer。Exporters 的安装器自行启用并启动两个常驻服务。

`metrics` 要求已有共享 textfile 目录，并且旧 smartctl_exporter 已退役；目录存在并不保证 node_exporter 正在提供 HTTP 指标。

### 4.3 新装与覆盖升级的区别

- 新装系统：准备好依赖、二进制并核对硬件后，可以直接使用 full。
- 覆盖升级：先停止所选 Metrics Timer，等待相应 oneshot service 自然退出，再调用 PROFILE。不要用删除锁文件等方式绕过安全检查。Exporters 重装由其安装器负责停止及重启自身服务。
- deploy.sh 不会自动卸载未选中的组件，也不会将 PROFILE 之外的服务禁用；PROFILE 是部署组合，不是全系统状态收敛清单。
- 遇错即停，不提供事务性回滚。失败前已经完成的安装或激活会保留；排除故障后按实际状态重新执行。再次运行含 Metrics 的 PROFILE 前仍须先停止对应 Timer。
- 统一部署会直接激活所选业务；若希望先测试再决定开机启用，请使用第 5 节独立部署方式。

## 5. 独立部署与卸载

组件操作入口均从仓库根目录给出，也可直接在对应组件目录中执行自己的脚本。

| 组件 | 安装 | 卸载 |
|---|---|---|
| Exporters | sudo bash exporters/install.sh | sudo bash exporters/uninstall.sh |
| LVM | sudo bash lvm-metrics/install.sh | sudo bash lvm-metrics/uninstall.sh |
| SMART | sudo bash smart-metrics/install.sh | sudo bash smart-metrics/uninstall.sh |
| Throttled | sudo bash throttled-metrics/install.sh | sudo bash throttled-metrics/uninstall.sh |

Exporters 安装器建立 prometheus 用户和组及共享 textfile 目录，安装、enable 并启动两个常驻 Service。三个 Metrics 安装器只安装，不启动、不 enable、不查询硬件、不主动清除既有指标；重复安装保留原启用状态。共享目录应已存在。

以单独升级 LVM 为例：

```bash
sudo systemctl stop lvm-metrics.timer
systemctl show -p ActiveState -p SubState lvm-metrics.service
# 确认 service 已退出后：
sudo bash lvm-metrics/install.sh
sudo systemctl start lvm-metrics.timer
# 专项验收成功后，如需开机自启：
sudo systemctl enable lvm-metrics.timer
```

SMART 和 Throttled 使用同样的独立操作模式，具体前置检查见各自 README；尤其是 SMART 启动前须确认旧 Exporter 已退出且无竞争查询进程。不要在 Timer 运行时手工启动同一个 oneshot。

卸载不要求先手工停止 Timer。三个 Metrics 卸载器自行停止 Timer、停止 Service、检查安全退出、禁用 Timer、删除本组件文件并 daemon-reload。SMART 另有采集锁保护。停止失败或残留进程阻断时，应先调查，不强制清理。

如需卸载整套体系，可以按依赖逆序分别执行（当前没有顶层卸载器）：

```bash
sudo bash throttled-metrics/uninstall.sh
sudo bash smart-metrics/uninstall.sh
sudo bash lvm-metrics/uninstall.sh
sudo bash exporters/uninstall.sh
```

## 6. 文件归属与卸载边界

### 6.1 部署文件总账

下表列出本项目直接管理的主要目标路径。systemd 单元均位于 `/etc/systemd/system/`。

| 对象 | Exporters | LVM | SMART | Throttled |
|---|---|---|---|---|
| 可执行文件 | /usr/local/bin/node_exporter、/usr/local/bin/zfs_exporter | /usr/local/bin/lvm-metrics | /usr/local/bin/smart-metrics | /usr/local/libexec/raspi-throttled-metrics |
| Service | node_exporter.service、zfs_exporter.service | lvm-metrics.service | smart-metrics.service | raspi-throttled-metrics.service |
| Timer | 无 | lvm-metrics.timer | smart-metrics.timer | raspi-throttled-metrics.timer |
| 持久启用链接 | multi-user.target.wants/ 中对应 Service | timers.target.wants/lvm-metrics.timer | timers.target.wants/smart-metrics.timer | timers.target.wants/raspi-throttled-metrics.timer |

### 6.2 运行产物及专属清理范围

指标文件及临时指标文件均位于 `/var/lib/node_exporter/textfile/`。

| 卸载对象 | LVM | SMART | Throttled |
|---|---|---|---|
| 指标文件 | `lvm.prom` | `smart.prom` | `raspi_throttled.prom` |
| 临时文件 | `.lvm.prom.tmp.*` | `.smart.prom.tmp.*` | `.raspi-throttled.*` |
| 专属运行目录 | 无 | `/run/smart-metrics/` | 无 |
| 专属运行锁 | 无 | 有（`/run/smart-metrics/lock`） | 无 |
| 旧版配置 | 无 | `/etc/default/smart-metrics` | 无 |

上述专属产物由对应 Metrics 卸载器清理；SMART 运行目录还包含轮询状态、有效采样缓存、尝试记录及临时工作目录。持久和运行期 Timer 启用关系也在卸载时清理。

Exporters 不拥有这三个指标文件；其卸载器只停止、禁用和删除具有本套件归属标记的 Service 及对应二进制，并兼容旧版 smartctl_exporter 的清理。无归属标记的单元跳过并保留；符号链接形式的二进制保留并报告。不能将脚本退出成功直接等同于所有旧单元均不存在，仍需检查实际状态。

### 6.3 所有卸载器共同保留的资源

- 共享的 `/var/lib/node_exporter/textfile/` 目录。
- 其他组件生成的指标文件（Exporters 卸载保留全部 textfile 指标）。
- 公共软件包及其他服务，包括 smartmontools。
- Journal、Loki、Prometheus 历史数据及中央配置。
- 管理员手工创建的 drop-in。

Exporters 卸载还保留 prometheus 用户和组。卸载任何一个 Metrics 都不影响其他组件的安装与调度；卸载 Exporters 后 Collector 仍可写入共享目录，但 Node Exporter 的 HTTP 交付会中断。

卸载脚本不依赖安装目录中的其他文件，可以单独取出执行。手工管理的同名文件、额外激活关系及 drop-in 不属于自动清理范围；如果存在，需要管理员核实。Metrics 使用本项目专用安装路径，不是系统级所有权数据库，不能保证恢复安装前未备份的同名文件。

## 7. 服务激活与 SMART 安全约束

### 7.1 full PROFILE 的预期运行状态

| 单元 | UnitFileState 预期 | ActiveState 预期 |
|---|---|---|
| node_exporter.service | enabled | active |
| zfs_exporter.service | enabled | active |
| lvm-metrics.timer | enabled | active |
| smart-metrics.timer | enabled | active |
| raspi-throttled-metrics.timer | enabled | active |
| 三个 Metrics 对应的 .service | static（无独立 Install 定义） | 采集时运行，间隔通常 inactive |
| smartctl_exporter.service | 不再部署（LoadState=not-found） | 不运行 |
| smartmontools.service / smartd.service | 本项目不管理 | 允许正常运行 |

此表是目标状态，不是实时审计结果。管理员手工配置及其他系统业务可能影响实际状态。

### 7.2 SMART 的安全边界

| 对象 | 正式部署策略 |
|---|---|
| smartctl_exporter | 当前 Raspi4 硬件环境下已证实存在兼容性问题；退出正式部署 |
| smartd（smartmontools.service） | 长期实机使用未发现上述问题，允许与 smart-metrics 共存 |
| 手工或残留 smartctl | 避免与采集重叠；存在相应进程时阻断采集或 SMART 部署 |
| smart-metrics | 固定设备单盘轮询；互斥锁、进程检查、超时、原子发布、失败保留有效样本 |

Exporters 安装器负责退役已确认归属的旧 smartctl_exporter（停止、禁用、确认退出、删除）。遇来源不明的单元、mask、drop-in、孤立二进制或残留进程，停止迁移并要求人工处理。

包含 SMART 的 PROFILE 在安装及激活前要求旧 smartctl_exporter 单元为 not-found，并检查 smartctl_exporter 与 smartctl 残留进程。运行期采集器也保留对应的进程检查及旧 Exporter 活跃状态检查。

**不要求停止、禁用或 mask smartd，也不自动解除已有 mask。** smartd 的生命周期独立于本监控体系。采集锁只保证 smart-metrics 自身互斥，不能保证与 smartd 内部 SMART 查询绝对错峰；修订后的共存运行仍须实机回归验收。

## 8. 验收与故障诊断

### 8.1 部署及重启后的基本检查

以下只读检查针对 full PROFILE；部分部署时按实际选择核对。

```bash
systemctl is-enabled node_exporter.service zfs_exporter.service \
    lvm-metrics.timer smart-metrics.timer raspi-throttled-metrics.timer
systemctl is-active node_exporter.service zfs_exporter.service \
    lvm-metrics.timer smart-metrics.timer raspi-throttled-metrics.timer
systemctl list-timers --all --no-pager

systemctl show -p LoadState smartctl_exporter.service
sudo pgrep -ax smartctl_export || true

# 查看 systemd 主单元与实际加载的 drop-in
systemctl cat smart-metrics.service smart-metrics.timer
systemctl show -p FragmentPath -p DropInPaths smart-metrics.service
```

预期两个常驻服务和三个 Timer 均持久启用并运行；旧 smartctl_exporter 不存在且无相应进程。oneshot 服务两次运行之间为 inactive 是正常的。重启后重复上述检查，不能仅凭部署脚本成功或 Timer 存在判定指标有效。

### 8.2 指标及日志检查

```bash
curl -fsS --max-time 15 http://127.0.0.1:9100/metrics >/dev/null
curl -fsS --max-time 15 http://127.0.0.1:9134/metrics >/dev/null
ls -l /var/lib/node_exporter/textfile/
sudo journalctl -u lvm-metrics.service -u smart-metrics.service \
    -u raspi-throttled-metrics.service -n 80 --no-pager
```

| 业务 | 专项验收要点 |
|---|---|
| Exporters | HTTP 抓取成功，Prometheus 对应 target 正常 |
| LVM | 两个预期 thin pool 数据有效，容量、状态与实际一致 |
| SMART | 四盘完成等频轮询，采样时间持续更新，query_success 正常；若 smartd 运行，验证共存时无新增存储链路故障 |
| Throttled | read_success=1，当前及历史状态位合理，持续发布 |
| 整体 | Prometheus 抓取及 Grafana 展示连续，单独卸载不误删其他指标，重启不意外恢复旧 Exporter |

SMART 首次完整采样约需 4.5 分钟加查询耗时；至少观察一个完整轮询周期，建议继续观察 24 小时。若出现 USB Reset、UAS Abort、I/O Error、Hung Task 等新增存储异常，及时停止 SMART 采集、保留现场并按专项文档排查。

### 8.3 专项文档与项目状态

- [Exporters：外部二进制准备、安装、旧版迁移与卸载](exporters/README.md)
- [LVM：固定 thin pool、指标和验收](lvm-metrics/README.md)
- [SMART：BX100 需求背景、受控采集、指标契约及回归验收](smart-metrics/README.md)
- [Throttled：用户态查询接口、状态位与验收](throttled-metrics/README.md)

当前 D01–D06 为部署代码及文档阶段；D07 整体回归验收尚待完成，包括独立安装/升级/卸载、全新系统 PROFILE 部署、指标交付及重启验证。此前的单项实机经验不等于新版整体部署已通过实机验收。
