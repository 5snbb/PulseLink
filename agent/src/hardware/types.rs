//! 硬件快照的数据模型。
//!
//! 所有结构体都是拥有所有权的 DTO，不借用 `sysinfo` 的内部对象，可自由跨线程传递和序列化。
//!
//! # 单位与取值约定
//!
//! - 容量（内存、磁盘、显存）：字节（`bytes`，`u64`）。
//! - 频率：MHz（`u64`）。
//! - 温度：摄氏度（°C，`f32`）。
//! - 百分比：0–100（`f32`）；用量类百分比由“用量 / 总量”计算，总量为 0 时为 `0.0`，
//!   瞬时统计超出 0–100 时收敛到边界，不会出现 `NaN` 或 `Infinity`。
//! - 时长：秒（`s`，`u64`）。
//! - 可选字段为 `None` 表示“不可用/未知”，不使用 0 或空字符串冒充。

use std::fmt;

use serde::{Deserialize, Serialize};

/// 将百分比收敛到 0–100 并保留两位小数；`NaN`/`Infinity` 返回 `None`。
pub(crate) fn sanitize_percent(value: f32) -> Option<f32> {
    if !value.is_finite() {
        return None;
    }
    let rounded = (value.clamp(0.0, 100.0) * 100.0).round() / 100.0;
    Some(rounded.clamp(0.0, 100.0))
}

/// 计算 `part / total * 100`，结果收敛到 0–100 并保留两位小数。
///
/// `total == 0` 时返回 `0.0`，不产生 `NaN` 或 `Infinity`。
pub(crate) fn ratio_percent(part: u64, total: u64) -> f32 {
    if total == 0 {
        return 0.0;
    }
    let raw = (part as f64 / total as f64) * 100.0;
    sanitize_percent(raw as f32).unwrap_or(0.0)
}

/// 温度数据的来源。
///
/// 序列化为简短的蛇形字符串，便于前端展示与本地存储。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TemperatureSource {
    /// NVIDIA NVML 驱动接口（通过 `nvml-wrapper` 复用实例）。
    #[serde(rename = "nvml")]
    Nvml,
    /// `nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader` 只读查询。
    #[serde(rename = "nvidia_smi")]
    NvidiaSmi,
    /// LibreHardwareMonitor 的 WMI 传感器（`ROOT\LibreHardwareMonitor`）。
    #[serde(rename = "lhm_wmi")]
    LhmWmi,
    /// OpenHardwareMonitor 的 WMI 传感器（`ROOT\OpenHardwareMonitor`）。
    #[serde(rename = "ohm_wmi")]
    OhmWmi,
    /// ACPI 热区（`MSAcpi_ThermalZoneTemperature`），实验性回退，可能不是 CPU 核心温度。
    #[serde(rename = "acpi_thermal_zone")]
    AcpiThermalZone,
    /// `sysinfo` 暴露的平台组件传感器（非 Windows 平台，如 Linux hwmon）。
    #[serde(rename = "sysinfo_components")]
    SysinfoComponents,
    /// AMD ADL（`atiadlxx.dll`）薄 FFI 桥读取的 GPU 温度。
    #[serde(rename = "adl")]
    Adl,
    /// PawnIO 签名内核驱动 + 官方 PawnIO 模块（如 `IntelMSR.bin` / `AMDFamily17.bin`）读取的 CPU 温度。
    #[serde(rename = "pawnio")]
    PawnIo,
}

/// 一次完整的硬件快照。
///
/// 由 [`crate::hardware::collect_snapshot`] 或 [`crate::hardware::HardwareCollector`] 生成。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HardwareSnapshot {
    /// 采集完成时的 Unix 时间戳，单位毫秒（UTC）。
    pub collected_at_unix_ms: u64,
    /// 操作系统与运行时信息（静态/低频变化）。
    pub system: SystemInfo,
    /// CPU 型号、核心数与实时使用率。
    pub cpu: CpuInfo,
    /// 物理内存与 Swap 的容量和实时占用。
    pub memory: MemoryInfo,
    /// 磁盘/卷及其挂载点列表；同一物理卷的多个挂载点会分别列出，不做合并。
    pub disks: Vec<DiskInfo>,
    /// GPU 列表；没有可用 GPU 接口或未检测到 GPU 时为空列表。
    pub gpus: Vec<GpuInfo>,
    /// 电池信息；设备没有电池或当前平台不支持采集时为 `None`。
    pub battery: Option<BatteryInfo>,
    /// 采集过程中发生的非致命降级/缺失原因；核心信息正常时可以为空。
    pub warnings: Vec<String>,
}

/// 操作系统与运行时信息。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SystemInfo {
    /// 操作系统名称（例如 `"Windows"`、`"Ubuntu"`、`"macOS"`）。
    pub os_name: String,
    /// 操作系统版本（如 `"10 (19045)"`、`"24.04"`）；无法获取时为 `None`。
    pub os_version: Option<String>,
    /// 内核版本（Windows 为构建号，Linux 为内核 release）；无法获取时为 `None`。
    pub kernel_version: Option<String>,
    /// CPU 架构（例如 `"x86_64"`、`"aarch64"`）。
    pub arch: String,
    /// 系统已运行时长，单位秒。
    pub uptime_secs: u64,
}

/// CPU 静态信息与实时状态。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CpuInfo {
    /// CPU 型号（品牌字符串）；底层未提供时为 `"Unknown"` 并记录 warning。
    pub model: String,
    /// 物理核心数；无法可靠获取时为 `None`。
    pub physical_cores: Option<usize>,
    /// 逻辑核心（线程）数，对应 [`CpuInfo::per_core_usage_percent`] 的长度。
    pub logical_cores: usize,
    /// 所有逻辑核心当前频率的平均值，单位 MHz；底层全部返回 0 或不可用时为 `None`。
    pub frequency_mhz: Option<u64>,
    /// 整体 CPU 使用率，范围 0–100（%）。基于两次刷新之间的差值计算，已做边界收敛。
    pub usage_percent: f32,
    /// 每个逻辑核心的使用率（%），范围 0–100，顺序与底层 CPU 列表一致。
    pub per_core_usage_percent: Vec<f32>,
    /// CPU 温度，单位摄氏度（°C）；没有可靠数据源时为 `None`，不会用 0 冒充。
    pub temperature_c: Option<f32>,
    /// CPU 温度来源；仅当 [`CpuInfo::temperature_c`] 为 `Some` 时为 `Some`。
    ///
    /// 可能的值：`lhm_wmi`、`ohm_wmi`（Windows 监控软件 WMI）、
    /// `acpi_thermal_zone`（Windows 实验性回退，可能不是 CPU 核心温度）、
    /// `pawnio`（PawnIO 签名驱动模块）、`sysinfo_components`（旧版流程）。
    pub temperature_source: Option<TemperatureSource>,
}

/// 物理内存与 Swap 的容量和占用。
///
/// 使用率口径：`usage_percent = used_bytes / total_bytes * 100`，
/// `swap_usage_percent = swap_used_bytes / swap_total_bytes * 100`；
/// 两者均以总量为分母（不使用 available 作分母），总量为 0 时为 `0.0`。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MemoryInfo {
    /// 物理内存总量，单位字节。
    pub total_bytes: u64,
    /// 已用物理内存，单位字节；不超过 `total_bytes`。
    pub used_bytes: u64,
    /// 可用物理内存，单位字节；不超过 `total_bytes`。
    ///
    /// Linux 下近似 `MemAvailable`，Windows 下为系统报告的可用内存。
    pub available_bytes: u64,
    /// Swap（页面文件）总量，单位字节。
    pub swap_total_bytes: u64,
    /// Swap 已用量，单位字节；不超过 `swap_total_bytes`。
    pub swap_used_bytes: u64,
    /// 物理内存使用率，单位百分比（0–100），口径见结构体文档。
    pub usage_percent: f32,
    /// Swap 使用率，单位百分比（0–100），口径见结构体文档。
    pub swap_usage_percent: f32,
}

impl MemoryInfo {
    /// 由底层读数组装，并统一收敛非法/越界值。
    pub(crate) fn from_usage(
        total_bytes: u64,
        used_bytes: u64,
        available_bytes: u64,
        swap_total_bytes: u64,
        swap_used_bytes: u64,
    ) -> Self {
        let used_bytes = used_bytes.min(total_bytes);
        let available_bytes = available_bytes.min(total_bytes);
        let swap_used_bytes = swap_used_bytes.min(swap_total_bytes);
        Self {
            total_bytes,
            used_bytes,
            available_bytes,
            swap_total_bytes,
            swap_used_bytes,
            usage_percent: ratio_percent(used_bytes, total_bytes),
            swap_usage_percent: ratio_percent(swap_used_bytes, swap_total_bytes),
        }
    }
}

/// 单个磁盘/卷挂载条目的容量信息。
///
/// 每条记录对应一个挂载点（Windows 下通常是一个盘符，Unix 下是一个挂载目录）。
/// 同一物理卷如果存在多个挂载点/盘符，会分别列出，**不做合并或去重**；
/// 因此不能把多条记录的总容量简单相加当作物理磁盘总容量。
///
/// 有意不包含卷序列号、磁盘 ID 等可能用于标识设备的敏感字段。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DiskInfo {
    /// 磁盘名称或卷标（底层返回空字符串时可能为空）。
    pub name: String,
    /// 挂载点/盘符（例如 `"C:\\"` 或 `"/"`）。
    pub mount_point: String,
    /// 文件系统类型（例如 `"NTFS"`、`"ext4"`）；无法获取时为 `None`。
    pub file_system: Option<String>,
    /// 该挂载点的总容量，单位字节。
    pub total_bytes: u64,
    /// 可用空间，单位字节；不超过 `total_bytes`。
    pub available_bytes: u64,
    /// 已用空间，单位字节，等于 `total_bytes - available_bytes`。
    pub used_bytes: u64,
    /// 空间使用率，单位百分比（0–100）：`used_bytes / total_bytes * 100`。
    /// `total_bytes` 为 0 时为 `0.0`。
    pub usage_percent: f32,
}

impl DiskInfo {
    /// 由容量读数组装，保证 `available <= total`、`used = total - available` 且百分比有界。
    pub(crate) fn from_capacity(
        name: String,
        mount_point: String,
        file_system: Option<String>,
        total_bytes: u64,
        available_bytes: u64,
    ) -> Self {
        let available_bytes = available_bytes.min(total_bytes);
        let used_bytes = total_bytes.saturating_sub(available_bytes);
        Self {
            name,
            mount_point,
            file_system,
            total_bytes,
            available_bytes,
            used_bytes,
            usage_percent: ratio_percent(used_bytes, total_bytes),
        }
    }
}

/// GPU 静态信息与实时状态。
///
/// 显存字段只反映独立显存（不包含与系统内存共享的部分），
/// 某些平台不会提供该项。缺失字段统一为 `None`，不以 0 冒充。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct GpuInfo {
    /// GPU 型号/名称；型号不可用时回退为厂商名称，仍不可用时为 `"Unknown GPU"` 并记录 warning。
    pub name: String,
    /// GPU 厂商名称；无法获取时为 `None`。
    pub vendor: Option<String>,
    /// GPU 使用率，单位百分比（0–100）；底层未提供或采样失败时为 `None`。
    ///
    /// Windows 上底层会把各引擎利用率求和，瞬时结果可能超过 100，此处统一收敛到 100。
    pub usage_percent: Option<f32>,
    /// 独立显存总量，单位字节；无法获取或底层返回 0 时为 `None`。
    pub vram_total_bytes: Option<u64>,
    /// 已用独立显存，单位字节；无法获取时为 `None`（真实的 0 是合法值，会保留为 `Some(0)`）。
    pub vram_used_bytes: Option<u64>,
    /// GPU 温度，单位摄氏度（°C）；所有来源均无有效读数时为 `None`，不会用 0 冒充。
    ///
    /// Windows 采集顺序：NVIDIA 优先经 NVML，再回退 `nvidia-smi`，最后尝试
    /// LibreHardwareMonitor/OpenHardwareMonitor WMI；AMD/其他 GPU 只尝试后两者。
    /// 非 Windows 平台当前未接入 GPU 温度来源。
    pub temperature_c: Option<f32>,
    /// GPU 温度来源；仅当 [`GpuInfo::temperature_c`] 为 `Some` 时为 `Some`。
    ///
    /// 可能的值：`nvml`、`nvidia_smi`、`lhm_wmi`、`ohm_wmi`、`adl`。
    pub temperature_source: Option<TemperatureSource>,
}

/// 电池信息。
///
/// 目前通过只读原生接口在 Windows（`GetSystemPowerStatus`）与 Linux
///（`/sys/class/power_supply`）上采集，其他平台返回 `None` 并在 `warnings` 中说明。
/// 未检测到电池（台式机/虚拟机）时整个字段为 `None`，不视为异常。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BatteryInfo {
    /// 电池名称/标识；Windows 上不可用时为 `None`。
    pub name: Option<String>,
    /// 剩余电量百分比（0–100）；无法获取时为 `None`。
    pub percentage: Option<f32>,
    /// 是否正在充电；无法判断时为 `None`。
    pub charging: Option<bool>,
    /// 是否已接通外部电源；无法判断时为 `None`。
    pub plugged_in: Option<bool>,
    /// 预计放电剩余时间，单位秒；无法估算或不在放电状态时为 `None`。
    pub time_to_empty_secs: Option<u64>,
    /// 预计充满剩余时间，单位秒；无法估算或不在充电状态时为 `None`。
    pub time_to_full_secs: Option<u64>,
    /// 电池健康度（当前满容量 / 设计容量 * 100，%）；无法获取时为 `None`。
    pub health_percent: Option<f32>,
}

/// 硬件信息采集的致命错误。
///
/// 仅用于无法构成快照的核心步骤（初始化采集器、读取系统运行时长）。
/// 单个磁盘/GPU/温度/电池等可选指标的失败会降级为 `None`/空列表并记录到
/// [`HardwareSnapshot::warnings`]，不会返回错误。
#[derive(Debug)]
pub enum HardwareError {
    /// 无法初始化系统信息采集器。
    SystemInit(sysinfo::Error),
    /// 无法读取系统运行时长（核心字段，无法降级）。
    Uptime(sysinfo::Error),
}

impl fmt::Display for HardwareError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::SystemInit(error) => write!(f, "初始化系统信息采集器失败: {error}"),
            Self::Uptime(error) => write!(f, "读取系统运行时长失败: {error}"),
        }
    }
}

impl std::error::Error for HardwareError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::SystemInit(error) | Self::Uptime(error) => Some(error),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ratio_percent_handles_zero_total_without_nan() {
        let value = ratio_percent(0, 0);
        assert_eq!(value, 0.0);
        assert!(value.is_finite());

        let value = ratio_percent(1024, 0);
        assert_eq!(value, 0.0);
        assert!(value.is_finite());
    }

    #[test]
    fn ratio_percent_clamps_and_rounds() {
        assert_eq!(ratio_percent(50, 100), 50.0);
        assert_eq!(ratio_percent(0, 100), 0.0);
        // part 大于 total 时收敛到 100
        assert_eq!(ratio_percent(150, 100), 100.0);
        // 两位小数四舍五入
        assert_eq!(ratio_percent(1, 3), 33.33);
        assert_eq!(ratio_percent(2, 3), 66.67);
        // u64 大数值不溢出、不产生 NaN
        let value = ratio_percent(u64::MAX / 2, u64::MAX);
        assert!(value.is_finite());
        assert!((0.0..=100.0).contains(&value));
    }

    #[test]
    fn sanitize_percent_rejects_non_finite_and_clamps() {
        assert_eq!(sanitize_percent(f32::NAN), None);
        assert_eq!(sanitize_percent(f32::INFINITY), None);
        assert_eq!(sanitize_percent(f32::NEG_INFINITY), None);
        assert_eq!(sanitize_percent(-5.0), Some(0.0));
        assert_eq!(sanitize_percent(150.0), Some(100.0));
        assert_eq!(sanitize_percent(42.126), Some(42.13));
        assert_eq!(sanitize_percent(100.0), Some(100.0));
    }

    #[test]
    fn memory_info_usage_is_bounded() {
        let memory = MemoryInfo::from_usage(16 << 30, 8 << 30, 8 << 30, 4 << 30, 1 << 30);
        assert_eq!(memory.usage_percent, 50.0);
        assert_eq!(memory.swap_usage_percent, 25.0);
        assert_eq!(memory.used_bytes, 8 << 30);
        assert_eq!(memory.swap_used_bytes, 1 << 30);
    }

    #[test]
    fn memory_info_zero_total_does_not_produce_nan() {
        let memory = MemoryInfo::from_usage(0, 1024, 512, 0, 0);
        assert_eq!(memory.total_bytes, 0);
        assert_eq!(memory.used_bytes, 0);
        assert_eq!(memory.available_bytes, 0);
        assert_eq!(memory.usage_percent, 0.0);
        assert_eq!(memory.swap_usage_percent, 0.0);
        assert!(memory.usage_percent.is_finite());
        assert!(memory.swap_usage_percent.is_finite());
    }

    #[test]
    fn memory_info_clamps_out_of_range_readings() {
        let memory = MemoryInfo::from_usage(100, 150, 120, 10, 20);
        assert_eq!(memory.used_bytes, 100);
        assert_eq!(memory.available_bytes, 100);
        assert_eq!(memory.swap_used_bytes, 10);
        assert_eq!(memory.usage_percent, 100.0);
        assert_eq!(memory.swap_usage_percent, 100.0);
    }

    #[test]
    fn disk_info_used_and_usage_are_consistent() {
        let disk = DiskInfo::from_capacity(
            "Data".to_owned(),
            "D:\\".to_owned(),
            Some("NTFS".to_owned()),
            1000,
            250,
        );
        assert_eq!(disk.used_bytes, 750);
        assert_eq!(disk.usage_percent, 75.0);
        assert_eq!(disk.total_bytes, 1000);
        assert_eq!(disk.available_bytes, 250);
    }

    #[test]
    fn disk_info_zero_total_and_overflow_are_safe() {
        let zero = DiskInfo::from_capacity("Empty".to_owned(), "/mnt/empty".to_owned(), None, 0, 0);
        assert_eq!(zero.usage_percent, 0.0);
        assert_eq!(zero.used_bytes, 0);
        assert!(zero.usage_percent.is_finite());

        // 可用空间大于总容量时收敛，保证 total >= available 且 used 不为负
        let overflow =
            DiskInfo::from_capacity("Odd".to_owned(), "/mnt/odd".to_owned(), None, 100, 150);
        assert_eq!(overflow.available_bytes, 100);
        assert_eq!(overflow.used_bytes, 0);
        assert_eq!(overflow.usage_percent, 0.0);
    }

    #[test]
    fn snapshot_serializes_to_json_with_key_fields() {
        let snapshot = HardwareSnapshot {
            collected_at_unix_ms: 1_700_000_000_000,
            system: SystemInfo {
                os_name: "TestOS".to_owned(),
                os_version: Some("1.0".to_owned()),
                kernel_version: None,
                arch: "x86_64".to_owned(),
                uptime_secs: 42,
            },
            cpu: CpuInfo {
                model: "Test CPU".to_owned(),
                physical_cores: Some(4),
                logical_cores: 8,
                frequency_mhz: Some(3200),
                usage_percent: 12.5,
                per_core_usage_percent: vec![10.0; 8],
                temperature_c: Some(55.0),
                temperature_source: Some(TemperatureSource::LhmWmi),
            },
            memory: MemoryInfo::from_usage(16 << 30, 8 << 30, 8 << 30, 0, 0),
            disks: vec![DiskInfo::from_capacity(
                "Disk".to_owned(),
                "C:\\".to_owned(),
                Some("NTFS".to_owned()),
                1000,
                400,
            )],
            gpus: vec![GpuInfo {
                name: "Test GPU".to_owned(),
                vendor: Some("TestVendor".to_owned()),
                usage_percent: None,
                vram_total_bytes: Some(4 << 30),
                vram_used_bytes: Some(0),
                temperature_c: None,
                temperature_source: None,
            }],
            battery: None,
            warnings: vec!["cpu temperature unavailable".to_owned()],
        };

        let json = serde_json::to_string(&snapshot);
        let json = match json {
            Ok(json) => json,
            Err(error) => panic!("序列化失败: {error}"),
        };
        for key in [
            "collected_at_unix_ms",
            "\"system\"",
            "\"cpu\"",
            "\"memory\"",
            "\"disks\"",
            "\"gpus\"",
            "\"battery\"",
            "\"warnings\"",
            "logical_cores",
            "usage_percent",
            "total_bytes",
        ] {
            assert!(json.contains(key), "JSON 缺少关键字段 {key}: {json}");
        }
        assert!(json.contains("\"battery\":null"));
        assert!(json.contains("\"temperature_c\":null"));
        assert!(json.contains("\"temperature_source\":null"));
        assert!(json.contains("\"temperature_source\":\"lhm_wmi\""));

        let parsed: Result<HardwareSnapshot, _> = serde_json::from_str(&json);
        match parsed {
            Ok(roundtrip) => assert_eq!(roundtrip, snapshot),
            Err(error) => panic!("反序列化失败: {error}"),
        }
    }
}
