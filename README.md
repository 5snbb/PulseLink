# PulseLink（脉联）

电脑负责感知，手机负责呈现：电脑端 Agent 常驻采集硬件状态，手机端主动连接并展示实时快照与最近 60 秒曲线。

## 基本功能

### Agent

- 后台常驻采集 CPU、内存、磁盘、网络与 GPU 指标。
- 将采集结果清洗、聚合为统一快照。
- 缓存 CPU、内存、磁盘、网络与 GPU 的静态信息。
- 多客户端共享同一份采集结果，避免重复采集。
- 提供心跳与订阅机制，按订阅向手机端推送快照。
- 通过配置文件管理运行参数。

### 手机端

- 手动输入 Agent 地址并发起连接。
- 支持多设备切换。
- 展示连接中、在线、断线、重连、认证失败等状态。
- 首页展示当前设备概览。
- 详情页展示指标与最近 60 秒曲线。
- 断线后自动重连。

当前处于架构与原型规划阶段，代码实现尚未开始。

### 指标范围

| 类别 | 主要动态指标 | 主要静态信息 |
| --- | --- | --- |
| CPU | 使用率（%）、频率（MHz） | 型号、核心数 |
| 内存 | 已用容量（bytes）、可用容量（bytes） | 总容量（bytes） |
| 磁盘 | 读写速率（bytes_per_sec）、使用率（%） | 容量（bytes）、文件系统 |
| 网络 | 上行/下行速率（bytes_per_sec） | 接口名、MAC 地址、IP 地址 |
| GPU | 使用率（%）、显存使用（bytes） | 型号、显存总量（bytes） |

### 温度采集（独立可选后端，默认全部关闭）

默认构建（`default = []`）与默认 `collect_snapshot()` **不会**加载 NVML/ADL 等驱动 DLL、执行 `nvidia-smi`、查询 WMI 或访问 PawnIO 设备。快照中的 `cpu.temperature_c`、`cpu.temperature_source`、`gpus[].temperature_c`、`gpus[].temperature_source` 在默认快照中恒为 `null`，并在 `warnings` 中说明温度后端默认关闭。

温度采集拆分为 7 个独立后端（位于 `agent/src/hardware/temperature_backends/`），统一实现 `TemperatureBackend` trait，每个读数都带 `source` 与 `is_core_temperature`，失败返回明确的 `TemperatureBackendError`。所有后端均为默认关闭的 Cargo feature，且**不接入默认快照**，必须显式启用 feature 并手动调用。

| Feature | 后端（`hardware::temperature_backends`） | 来源标识 | 平台 | 驱动/权限前提与说明 |
| --- | --- | --- | --- | --- |
| `temperature-nvml` | `NvmlTemperatureBackend` | `nvml` | Windows | 已安装并加载 NVIDIA 驱动且 `nvml.dll` 可用（自动尝试 NVSMI 目录与 System32）；首次 `read` 才惰性加载 DLL |
| `temperature-nvidia-smi` | `NvidiaSmiTemperatureBackend` | `nvidia_smi` | Windows | NVIDIA 驱动与 `nvidia-smi.exe`；固定只读参数、隐藏窗口、2 秒超时、进程级 5 秒最小调用间隔/缓存；解析多卡逐行输出 |
| `temperature-gpu-adl` | `AdlGpuTemperatureBackend` | `adl` | Windows | AMD 驱动与 `atiadlxx.dll` / `atiadlxy.dll`；薄 ADL2 FFI 桥；仅支持 AMD GPU（适配器顺序同 ADL 枚举）；Intel GPU 不支持（请用 WMI 后端） |
| `temperature-wmi-gpu` | `WmiGpuTemperatureBackend` | `lhm_wmi` / `ohm_wmi` | Windows | 运行 LibreHardwareMonitor 或 OpenHardwareMonitor 并启用 WMI 传感器；优先 LHM 再 OHM；仅匹配 GPU Core，排除 Hot Spot/显存/风扇，不跨厂商匹配 |
| `temperature-wmi-cpu` | `WmiCpuTemperatureBackend` | `lhm_wmi` / `ohm_wmi` | Windows | 同上；只匹配 CPU Package/Core/Tctl/Tdie，排除主板/芯片组/LPC/EC/GPU/存储/电池/VRM/ACPI 热区等非 CPU 传感器 |
| `temperature-pawnio` | `PawnIoTemperatureBackend` | `pawnio` | Windows x64 | 已安装并运行 PawnIO 签名驱动，且提供官方签名模块 `.bin`（`IntelMSR.bin` / `AMDFamily17.bin`）；默认查找 `%ProgramFiles%\PawnIO\modules` 与 `%ProgramFiles%\PawnIO`，也可用 `with_module_path(...)` 指定；通常需要管理员权限；本仓库不内置或安装模块二进制 |
| `temperature-acpi` | `AcpiThermalZoneBackend` | `acpi_thermal_zone` | Windows | WMI `ROOT\WMI` 的 `MSAcpi_ThermalZoneTemperature`；原始值 0.1 K 换算为 °C；`is_core_temperature = false`（可能不是 CPU 核心温度） |

- `temperature-all` 一次性启用上述全部 7 个 feature。
- 可选依赖：`temperature-nvml` → `nvml-wrapper`；`temperature-gpu-adl` → `libloading` + `libc`；`temperature-wmi-gpu` / `temperature-wmi-cpu` / `temperature-acpi` → `wmi`。未启用对应 feature 时这些依赖不参与构建、不会被加载。`sysinfo` 的 `component` feature 已移除。
- 错误分类：`UnsupportedPlatform`、`UnsupportedHardware`、`DriverUnavailable`、`ServiceNotRunning`、`PermissionDenied`、`Timeout`、`InvalidReading`、`ParseError`、`DeviceNotFound`、`InvalidRequest`、`InterfaceError`。
- 保守校验：`0°C`、负数、越界或无法解析的读数一律视为无效并返回明确错误，不用 0 冒充；NVML/ADL/PawnIO/ACPI 同样经过 `(0, 150]` 校验。
- PawnIO 协议严格依据官方公开头文件 `pawnio_um.h`（设备类型 `41394`、`IOCTL_PIO_LOAD_BINARY`、`IOCTL_PIO_EXECUTE_FN`）与官方模块公开函数（`ioctl_read_msr` / `ioctl_read_smn`），未编造 IOCTL 常量；本机未安装 PawnIO 驱动与官方模块二进制，因此真实硬件冒烟测试标记为 `#[ignore]`，协议编码/解码/错误映射/模块加载逻辑由 mock 单元测试覆盖。
- 非 Windows 平台不编译/不导出上述后端；模块不会自动下载或安装驱动、监控软件，不提权、不修改服务或注册表，也不使用 WinRing0。

#### 手动调用示例

```rust
use pulselink_agent::hardware::temperature_backends::{
    GpuTarget, TemperatureBackend, TemperatureBackendRunner, TemperatureRequest,
};

fn demo(request: &TemperatureRequest) {
    // 运行时开关默认关闭：runner 为空，不探测任何硬件
    let mut runner = TemperatureBackendRunner::new();

    // 仅在启用对应 feature 且处于 Windows 时构造具体后端：
    // use pulselink_agent::hardware::temperature_backends::NvmlTemperatureBackend;
    // runner.register(Box::new(NvmlTemperatureBackend::new()));
    // runner.register(Box::new(NvidiaSmiTemperatureBackend::new()));
    // runner.register(Box::new(AdlGpuTemperatureBackend::new()));
    // runner.register(Box::new(WmiGpuTemperatureBackend::new()));
    // runner.register(Box::new(WmiCpuTemperatureBackend::new()));
    // runner.register(Box::new(PawnIoTemperatureBackend::new()));
    // runner.register(Box::new(AcpiThermalZoneBackend::new()));

    for outcome in runner.read_all(request) {
        match outcome.result {
            Ok(readings) => { /* 每条读数含 target/label/temperature_c/source/is_core_temperature */ }
            Err(error) => { /* 明确的 TemperatureBackendError */ }
        }
    }
}
```

后端可直接调用 `TemperatureBackend::read`，也可注册到 `TemperatureBackendRunner` 统一调度；`TemperatureRequest` 的 `gpus` 顺序决定 GPU 读数中的 `TemperatureTarget::Gpu { index, name }`。

#### 验证命令

```bash
cargo fmt --all -- --check
cargo check --workspace --all-targets
cargo test --workspace
cargo check --features temperature-nvml      # 其余 feature 同理逐个验证
cargo check --features temperature-all
cargo test --workspace --features temperature-all   # mock 单元测试 + 默认集成测试
# 真实硬件冒烟测试均标记 #[ignore]，需在满足前提的机器上手动运行：
cargo test --workspace --features temperature-all -- --ignored
```

说明：默认 `collect_snapshot()` 不触发任何温度探测；默认集成测试断言 CPU/GPU 温度与来源为 `null` 且 warnings 包含默认关闭说明。真实硬件测试（`real_nvml_smoke`、`real_nvidia_smi_smoke`、`real_adl_smoke`、`real_wmi_cpu_smoke`、`real_wmi_gpu_smoke`、`real_pawnio_smoke`、`real_acpi_smoke`）因本机仅具 NVIDIA GeForce GT 710（NVML/`nvidia-smi` 返回 0°C）、无 AMD 驱动、无 LHM/OHM、无 PawnIO 模块而未在本机验证通过。

## 架构

```mermaid
flowchart LR
  subgraph Phone["手机端"]
    UI["页面与图表"]
    Ring["环形缓存"]
    Conn["连接管理"]
  end
  subgraph Agent["电脑端 Agent"]
    Collector["采集器"]
    Aggregator["聚合"]
    Publisher["快照发布"]
    WS["WebSocket 服务<br/>认证 / 心跳 / 订阅"]
  end
  Collector --> Aggregator --> Publisher --> WS
  Conn -->|"手机主动建立 WebSocket 长连接"| WS
  Conn --> UI
  UI --> Ring
```

### 数据流

1. Agent 采集器按周期采集 CPU、内存、磁盘、网络与 GPU 指标。
2. 聚合层清洗数据，计算使用率与速率，生成统一快照。
3. 快照发布层更新最新快照，并分发给已订阅的客户端。
4. WebSocket 服务向已认证且订阅的手机端推送 `snapshot`。
5. 手机端连接管理接收消息，写入环形缓存并刷新页面与图表。
6. 慢客户端只保留最新快照，避免旧数据积压。

## 协议

- 传输：WebSocket 长连接，心跳使用 WebSocket 内建 Ping/Pong。
- 格式：UTF-8 JSON。
- 频率：默认 1 Hz 推送。
- 版本：所有消息带 `version` 字段。
- 消息类型：`hello`、`auth`、`auth_ok`、`auth_failed`、`get_static_info`、`static_info`、`subscribe`、`unsubscribe`、`snapshot`、`error`。
- 空值：不可用指标用 `null`，禁止用 `0` 代替。

### 单位

| 指标类型 | 单位 |
| --- | --- |
| 容量 | `bytes` |
| 速率 | `bytes_per_sec` |
| 百分比 | 0–100 |
| 频率 | `MHz` |
| 温度 | `°C` |

### snapshot 示例

```json
{
  "type": "snapshot",
  "version": 1,
  "host_id": "01JEXAMPLEHOSTID",
  "seq": 1024,
  "mono_ms": 38291000,
  "interval_ms": 1000,
  "cpu": {
    "usage_percent": 16.2,
    "frequency_mhz": 4440
  },
  "memory": {
    "used_bytes": 11596411699,
    "available_bytes": 22610000000
  },
  "gpu": null
}
```

## 技术栈与目录

### 技术栈

| 端 | 技术栈 | 状态 |
| --- | --- | --- |
| 电脑端（桌面端） | Rust（Agent 使用 Tokio、Axum WebSocket、serde/serde_json、windows crate/PDH；原型辅助 sysinfo，后续 mdns-sd、windows-service、rustls、tracing） | 已定 |
| 手机端（移动端） | Flutter | 已定 |

### 目录结构

```text
PulseLink/
├── README.md              # 项目入口
├── agent/                 # 电脑端 Agent
├── protocol/
│   ├── README.md          # 协议说明
│   └── schemas/           # JSON Schema
├── mobile/                # 手机端应用
├── docs/                  # 设计文档
└── scripts/               # 构建与开发脚本
```

## 开发路线

1. **阶段一 最小可用闭环（当前里程碑）**
   CPU 与内存采集、第一版 JSON 协议、固定端口 WebSocket 与简单令牌认证、手机输入 IP 连接并显示实时数值、60 秒曲线/心跳/断线提示/基础重连。
2. **阶段二 指标完善（规划中）**
   磁盘网络 GPU、静态信息查询、订阅机制、多客户端、指标口径校准、慢客户端降级、长时间运行测试。
3. **阶段三 易用性与安全（规划中）**
   mDNS 自动发现、扫码配对、TLS 与证书指纹、安全保存长期凭证、Windows Service 与开机启动、安装包与防火墙配置、日志轮转与异常自恢复。
4. **阶段四 扩展能力（规划中）**
   多电脑监控、历史数据、自定义仪表盘、温度功耗风扇指标、阈值提醒与离线通知、只读进程查看、受信组网外网访问。

## 安全默认

- 仅局域网。
- 防火墙限专用网络。
- 不启用 UPnP 或公网映射。
- 正式环境使用 `wss://`，并固定证书/公钥指纹。
- 只读监控，不提供远程控制。
