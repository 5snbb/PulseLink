//! PulseLink 硬件信息采集模块。
//!
//! 提供结构化的本机硬件配置与实时运行状态快照，仅读取公开的硬件与系统运行数据，
//! 不采集硬件序列号、主板 UUID、MAC 地址等敏感标识，也不修改任何系统状态。
//!
//! # 快速开始
//!
//! ```no_run
//! use pulselink_agent::hardware::{collect_snapshot, HardwareError};
//!
//! fn main() -> Result<(), HardwareError> {
//!     // 阻塞约 300 ms 以完成 CPU/GPU 使用率的两次采样
//!     let snapshot = collect_snapshot()?;
//!     println!(
//!         "{} {} | CPU {} 线程 {:.1}% | 内存 {:.1}%",
//!         snapshot.system.os_name,
//!         snapshot.system.arch,
//!         snapshot.cpu.logical_cores,
//!         snapshot.cpu.usage_percent,
//!         snapshot.memory.usage_percent
//!     );
//!     Ok(())
//! }
//! ```
//!
//! # 阻塞与异步调用
//!
//! CPU 使用率依赖两次刷新之间的差值，[`collect_snapshot`] 及其变体会阻塞当前线程
//! 约一个采样间隔（默认 300 ms，最少为 `sysinfo::MINIMUM_CPU_UPDATE_INTERVAL`）。
//! 默认构建与默认快照不会加载 NVML/ADL 等驱动 DLL、不会执行 `nvidia-smi`、不会查询 WMI，
//! 也不会访问 PawnIO 设备。它不会创建后台线程；在异步服务中请使用 `spawn_blocking`
//! 或专用工作线程调用，需要连续轮询时可复用 [`HardwareCollector`]。手动调用温度后端时
//! 才可能发生对应的额外阻塞（例如 `nvidia-smi` 自带 2 秒超时）。
//!
//! # 指标可得性
//!
//! - CPU 型号/核心数/使用率/频率（MHz）、内存与 Swap、磁盘容量等由 `sysinfo` 提供，
//!   在 Windows/Linux/macOS 上可用。
//! - 默认快照中 `cpu.temperature_c`、`cpu.temperature_source`、`gpus[].temperature_c`、
//!   `gpus[].temperature_source` 恒为 `None`/`null`，并在 `warnings` 中说明温度后端默认关闭。
//! - CPU/GPU 温度改由独立的可选后端模块 [`temperature_backends`] 手动采集，默认全部关闭：
//!   - `temperature-nvml`：NVIDIA NVML（`nvml.dll`）→ 来源 `nvml`；
//!   - `temperature-nvidia-smi`：`nvidia-smi` 只读查询（隐藏窗口、2 秒超时、进程级 5 秒限频）→ 来源 `nvidia_smi`；
//!   - `temperature-gpu-adl`：AMD ADL2 薄 FFI 桥（`atiadlxx.dll`）→ 来源 `adl`；
//!   - `temperature-wmi-gpu`：LHM/OHM WMI GPU Core 传感器 → 来源 `lhm_wmi`/`ohm_wmi`；
//!   - `temperature-wmi-cpu`：LHM/OHM WMI CPU Package/Core 传感器 → 来源 `lhm_wmi`/`ohm_wmi`；
//!   - `temperature-pawnio`：PawnIO 签名驱动 + 官方模块（`IntelMSR.bin`/`AMDFamily17.bin`）→ 来源 `pawnio`；
//!   - `temperature-acpi`：ACPI 热区回退（0.1 K 换算，显式标注非核心温度）→ 来源 `acpi_thermal_zone`。
//!     每个后端都返回带 [`TemperatureSource`] 的读数或明确的 [`TemperatureBackendError`]；
//!     驱动返回的 0°C/越界值按无效处理，不会伪造读数。
//! - GPU 列表、使用率与独立显存来自 `sysinfo` 的 GPU 接口（Windows/Linux/macOS）。
//! - 电池信息通过只读原生接口在 Windows（`GetSystemPowerStatus`）和 Linux
//!   （`/sys/class/power_supply`）采集；其他平台返回 `None` 并写入 `warnings`。
//! - 所有可选指标缺失时使用 `None`/空列表，不以 0 冒充，也不会让整个快照失败。
//!
//! # 采样与百分比口径
//!
//! - 百分比统一为 0–100，用量类百分比按“用量 / 总量”计算，总量为 0 时为 `0.0`；
//!   超出 0–100 的瞬时统计会收敛到边界。GPU 使用率在 Windows 上由多个引擎利用率求和，
//!   瞬时值可能超过 100，同样收敛到 100。
//! - 磁盘按挂载点逐条列出，同一物理卷的多个挂载点/盘符不会被合并。

mod collector;
mod platform;
pub mod temperature_backends;
mod types;

pub use collector::{
    collect_snapshot, collect_snapshot_with_options, CollectOptions, HardwareCollector,
    DEFAULT_CPU_SAMPLE_INTERVAL,
};
pub use temperature_backends::{
    BackendOutcome, GpuTarget, TemperatureBackend, TemperatureBackendError,
    TemperatureBackendRunner, TemperatureReading, TemperatureRequest, TemperatureTarget,
};
pub use types::{
    BatteryInfo, CpuInfo, DiskInfo, GpuInfo, HardwareError, HardwareSnapshot, MemoryInfo,
    SystemInfo, TemperatureSource,
};
