//! LibreHardwareMonitor / OpenHardwareMonitor 的只读 WMI 查询与传感器匹配（共享）。
//!
//! 这两个监控软件运行时会注册自己的 WMI 命名空间：
//! - LibreHardwareMonitor：`ROOT\LibreHardwareMonitor`（优先）
//! - OpenHardwareMonitor：`ROOT\OpenHardwareMonitor`
//!
//! 仅查询 `Sensor` / `Hardware` 类的公开读数与硬件标识，不执行任何写操作。
//! 传感器匹配规则：
//! - CPU 后端只接受明确属于 CPU 路径或 CPU Package/Core/Tctl/Tdie 名称的传感器，
//!   排除主板/芯片组/LPC/EC/GPU/显存/存储/电池/VRM/风扇/网络/ACPI/环境温度等；
//! - GPU 后端按厂商筛选监控软件硬件条目，按型号名称或同厂商序号匹配，
//!   且只接受 `GPU Core` 等核心温度，排除 Hot Spot、显存、VRM、风扇等读数；
//! - 所有原始值都必须通过 `(0, 150]` 校验，0°C/越界不产生读数。

use serde::Deserialize;
use wmi::WMIConnection;

#[cfg(feature = "temperature-wmi-gpu")]
use super::util::{detect_gpu_vendor, GpuVendor};
use super::wmi_common::{classify_wmi_error, kind_detail, WmiErrorKind};
use super::TemperatureBackendError;
use crate::hardware::types::TemperatureSource;

/// 支持的硬件监控软件套件。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum MonitorSuite {
    LibreHardwareMonitor,
    OpenHardwareMonitor,
}

impl MonitorSuite {
    pub(crate) const ALL: [Self; 2] = [Self::LibreHardwareMonitor, Self::OpenHardwareMonitor];

    pub(crate) fn display_name(self) -> &'static str {
        match self {
            Self::LibreHardwareMonitor => "LibreHardwareMonitor",
            Self::OpenHardwareMonitor => "OpenHardwareMonitor",
        }
    }

    pub(crate) fn namespace(self) -> &'static str {
        match self {
            Self::LibreHardwareMonitor => "ROOT\\LibreHardwareMonitor",
            Self::OpenHardwareMonitor => "ROOT\\OpenHardwareMonitor",
        }
    }

    pub(crate) fn source(self) -> TemperatureSource {
        match self {
            Self::LibreHardwareMonitor => TemperatureSource::LhmWmi,
            Self::OpenHardwareMonitor => TemperatureSource::OhmWmi,
        }
    }
}

/// 监控软件 WMI 中的一个温度传感器。
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct MonitorSensor {
    pub name: String,
    pub identifier: String,
    pub parent: String,
    /// 摄氏度原始读数（来自 WMI `Value`）。
    pub value: Option<f32>,
}

/// 监控软件 WMI 中的一个硬件条目（用于把 GPU 传感器与物理 GPU 对应）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct MonitorHardware {
    pub name: String,
    pub identifier: String,
}

/// 一次成功读取的监控软件快照。
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct MonitorSnapshot {
    pub suite: MonitorSuite,
    pub sensors: Vec<MonitorSensor>,
    pub hardware: Vec<MonitorHardware>,
}

/// CPU 传感器候选（已按优先级排序，未过滤无效读数）。
#[cfg(feature = "temperature-wmi-cpu")]
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct CpuSensorCandidate<'a> {
    pub sensor: &'a MonitorSensor,
    pub score: u8,
}

/// GPU 传感器候选（已匹配到目标 GPU 硬件；未过滤无效读数）。
#[cfg(feature = "temperature-wmi-gpu")]
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct GpuSensorCandidate<'a> {
    pub sensor: &'a MonitorSensor,
    pub score: u8,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "PascalCase")]
struct SensorRow {
    name: Option<String>,
    identifier: Option<String>,
    parent: Option<String>,
    sensor_type: Option<String>,
    value: Option<f64>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "PascalCase")]
struct HardwareRow {
    name: Option<String>,
    identifier: Option<String>,
}

/// 查询 LHM，再查询 OHM；两者都失败时返回合并后的明确错误。
///
/// 只有成功连接到监控软件并读取到 `Sensor` 类才视为成功。
pub(crate) fn query_available_monitor() -> Result<MonitorSnapshot, TemperatureBackendError> {
    let mut failures: Vec<(MonitorSuite, WmiErrorKind)> = Vec::new();
    for suite in MonitorSuite::ALL {
        match query_monitor(suite) {
            Ok(snapshot) => return Ok(snapshot),
            Err(error) => failures.push((suite, error)),
        }
    }
    Err(monitor_failures_to_error(&failures))
}

fn query_monitor(suite: MonitorSuite) -> Result<MonitorSnapshot, WmiErrorKind> {
    let connection =
        WMIConnection::with_namespace_path(suite.namespace()).map_err(classify_wmi_error)?;

    // 使用 `SELECT *` 兼容 LHM/OHM 的 WMI 提供程序；在 Rust 侧过滤温度传感器。
    let sensor_rows: Vec<SensorRow> = connection
        .raw_query("SELECT * FROM Sensor")
        .map_err(classify_wmi_error)?;

    // 硬件列表缺失时不视为整体失败，退化为按传感器 Parent 与名称匹配。
    let hardware_rows: Vec<HardwareRow> = connection
        .raw_query("SELECT * FROM Hardware")
        .unwrap_or_default();

    let sensors = sensor_rows
        .into_iter()
        .filter_map(sensor_from_row)
        .collect();
    let hardware = hardware_rows
        .into_iter()
        .filter_map(hardware_from_row)
        .collect();

    Ok(MonitorSnapshot {
        suite,
        sensors,
        hardware,
    })
}

/// 把 LHM/OHM 两侧的失败原因合并为明确的 [`TemperatureBackendError`]。
pub(crate) fn monitor_failures_to_error(
    failures: &[(MonitorSuite, WmiErrorKind)],
) -> TemperatureBackendError {
    let any_access_denied = failures
        .iter()
        .any(|(_, error)| matches!(error, WmiErrorKind::AccessDenied));
    let any_other = failures
        .iter()
        .any(|(_, error)| matches!(error, WmiErrorKind::Other(_)));
    let details = failures
        .iter()
        .map(|(suite, error)| {
            format!(
                "{}（WMI 命名空间 {}：{}）",
                suite.display_name(),
                suite.namespace(),
                kind_detail(error)
            )
        })
        .collect::<Vec<_>>()
        .join("；");

    if any_access_denied {
        TemperatureBackendError::PermissionDenied(format!("访问监控软件 WMI 被拒绝：{details}"))
    } else if any_other {
        TemperatureBackendError::InterfaceError(format!("查询监控软件 WMI 失败：{details}"))
    } else {
        TemperatureBackendError::ServiceNotRunning(format!(
            "监控软件未运行或未暴露 WMI 传感器：{details}；需要运行 LibreHardwareMonitor 或 OpenHardwareMonitor 并启用其 WMI 传感器"
        ))
    }
}

fn sensor_from_row(row: SensorRow) -> Option<MonitorSensor> {
    let sensor_type = row.sensor_type?;
    if !sensor_type.trim().eq_ignore_ascii_case("Temperature") {
        return None;
    }
    let name = row.name?.trim().to_owned();
    if name.is_empty() {
        return None;
    }
    Some(MonitorSensor {
        name,
        identifier: row.identifier.unwrap_or_default().trim().to_owned(),
        parent: row.parent.unwrap_or_default().trim().to_owned(),
        value: row.value.map(|value| value as f32),
    })
}

fn hardware_from_row(row: HardwareRow) -> Option<MonitorHardware> {
    let name = row.name?.trim().to_owned();
    let identifier = row.identifier.unwrap_or_default().trim().to_owned();
    if identifier.is_empty() {
        return None;
    }
    Some(MonitorHardware {
        name: if name.is_empty() {
            identifier.clone()
        } else {
            name
        },
        identifier,
    })
}

/// 从监控软件快照中返回 CPU Package/Core 候选传感器（按优先级从高到低排序）。
///
/// 优先级：CPU Package > Tctl > Tdie > CPU Cores/Core Average/Core Max > CPU Core/Core # > CPU。
/// 明确排除主板/机箱/芯片组/LPC/EC/GPU/存储/电池/VRM/风扇/网络/ACPI/环境温度，
/// 以及 CPU IOD Hotspot、SOC 等非 Package/Core 传感器。
#[cfg(feature = "temperature-wmi-cpu")]
pub(crate) fn cpu_sensor_candidates(monitor: &MonitorSnapshot) -> Vec<CpuSensorCandidate<'_>> {
    let mut candidates: Vec<CpuSensorCandidate<'_>> = monitor
        .sensors
        .iter()
        .filter_map(|sensor| {
            cpu_sensor_score(sensor).map(|score| CpuSensorCandidate { sensor, score })
        })
        .collect();
    candidates.sort_by(|left, right| {
        right
            .score
            .cmp(&left.score)
            .then_with(|| left.sensor.name.cmp(&right.sensor.name))
            .then_with(|| left.sensor.identifier.cmp(&right.sensor.identifier))
    });
    candidates
}

#[cfg(feature = "temperature-wmi-cpu")]
fn cpu_sensor_score(sensor: &MonitorSensor) -> Option<u8> {
    let name = sensor.name.trim().to_ascii_lowercase();
    let identifier = sensor.identifier.trim().to_ascii_lowercase();
    let parent = sensor.parent.trim().to_ascii_lowercase();

    const NON_CPU_KEYWORDS: &[&str] = &[
        "gpu",
        "nvme",
        "hdd",
        "ssd",
        "storage",
        "battery",
        "motherboard",
        "mainboard",
        "chipset",
        "vrm",
        "fan",
        "network",
        "wifi",
        "acpi",
        "ambient",
        "memory",
        "pch",
        "/lpc",
        "/ec",
        "/ram",
    ];
    if NON_CPU_KEYWORDS.iter().any(|keyword| {
        name.contains(keyword) || identifier.contains(keyword) || parent.contains(keyword)
    }) {
        return None;
    }

    // Hotspot / IOD / SOC 不是 Package 或 Core 温度。
    if name.contains("hot spot")
        || name.contains("hotspot")
        || name.contains("iod")
        || name.contains("soc")
    {
        return None;
    }

    let cpu_context = identifier.contains("/intelcpu/")
        || identifier.contains("/amdcpu/")
        || parent.contains("/intelcpu/")
        || parent.contains("/amdcpu/")
        || identifier.contains("/cpu/")
        || parent.contains("/cpu/")
        || name.contains("cpu")
        || name.contains("package")
        || name.contains("tctl")
        || name.contains("tdie");
    if !cpu_context {
        return None;
    }

    // 仅名称含 "core" 但既不在 CPU 路径、名称也不含 cpu/package/tctl/tdie 的传感器
    // （例如主板/芯片组提供的泛化 "Core" 名称）不作匹配。
    if !cpu_context_from_path(&identifier, &parent)
        && !name.contains("cpu")
        && !name.contains("package")
        && !name.contains("tctl")
        && !name.contains("tdie")
    {
        return None;
    }

    if name.contains("package") {
        return Some(100);
    }
    if name.contains("tctl") {
        return Some(96);
    }
    if name.contains("tdie") {
        return Some(92);
    }
    if name.contains("cpu cores") || name.contains("core average") || name.contains("core max") {
        return Some(85);
    }
    if name.contains("cpu core") || name.contains("core #") {
        return Some(70);
    }
    if name.contains("cpu") {
        return Some(50);
    }
    if name.contains("core") && cpu_context_from_path(&identifier, &parent) {
        return Some(30);
    }
    None
}

#[cfg(feature = "temperature-wmi-cpu")]
fn cpu_context_from_path(identifier: &str, parent: &str) -> bool {
    identifier.contains("/intelcpu/")
        || identifier.contains("/amdcpu/")
        || identifier.contains("/cpu/")
        || parent.contains("/intelcpu/")
        || parent.contains("/amdcpu/")
        || parent.contains("/cpu/")
}

#[cfg(feature = "temperature-wmi-gpu")]
#[derive(Debug, Clone, PartialEq, Eq)]
struct MonitorGpuEntry {
    identifier: String,
    name: Option<String>,
    vendor: GpuVendor,
}

#[cfg(feature = "temperature-wmi-gpu")]
fn gpu_identifier_vendor(identifier: &str) -> GpuVendor {
    let lower = identifier.to_ascii_lowercase();
    if lower.starts_with("/gpu-nvidia") {
        GpuVendor::Nvidia
    } else if lower.starts_with("/gpu-amd") {
        GpuVendor::Amd
    } else if lower.starts_with("/gpu-intel") {
        GpuVendor::Intel
    } else {
        GpuVendor::Other
    }
}

#[cfg(feature = "temperature-wmi-gpu")]
fn monitor_gpu_entries(monitor: &MonitorSnapshot) -> Vec<MonitorGpuEntry> {
    let mut entries: Vec<MonitorGpuEntry> = Vec::new();

    for hardware in &monitor.hardware {
        let identifier = hardware.identifier.trim();
        if !identifier.to_ascii_lowercase().starts_with("/gpu") {
            continue;
        }
        if entries
            .iter()
            .any(|entry| entry.identifier.eq_ignore_ascii_case(identifier))
        {
            continue;
        }
        let name = hardware.name.trim();
        entries.push(MonitorGpuEntry {
            identifier: identifier.to_owned(),
            name: if name.is_empty() || name == identifier {
                None
            } else {
                Some(name.to_owned())
            },
            vendor: gpu_identifier_vendor(identifier),
        });
    }

    // 硬件列表缺失或不完整时，从传感器 Parent/Identifier 推导 GPU 条目。
    for sensor in &monitor.sensors {
        let parent = sensor.parent.trim();
        let candidate = if parent.to_ascii_lowercase().starts_with("/gpu") {
            Some(parent.to_owned())
        } else {
            let sensor_identifier = sensor.identifier.trim();
            if sensor_identifier.to_ascii_lowercase().starts_with("/gpu") {
                let mut parts = sensor_identifier.split('/');
                let _ = parts.next();
                match (parts.next(), parts.next()) {
                    (Some(kind), Some(index)) => Some(format!("/{kind}/{index}")),
                    _ => None,
                }
            } else {
                None
            }
        };
        let Some(identifier) = candidate else {
            continue;
        };
        if entries
            .iter()
            .any(|entry| entry.identifier.eq_ignore_ascii_case(&identifier))
        {
            continue;
        }
        entries.push(MonitorGpuEntry {
            vendor: gpu_identifier_vendor(&identifier),
            identifier,
            name: None,
        });
    }

    entries
}

/// 规范化 GPU 型号名称（仅保留 ASCII 字母数字，小写，空白压缩）。
#[cfg(feature = "temperature-wmi-gpu")]
pub(crate) fn normalize_gpu_name(name: &str) -> String {
    let mut normalized = String::new();
    for ch in name.chars() {
        if ch.is_ascii_alphanumeric() {
            normalized.push(ch.to_ascii_lowercase());
        } else if !normalized.is_empty() && !normalized.ends_with(' ') {
            normalized.push(' ');
        }
    }
    normalized.trim().to_owned()
}

#[cfg(feature = "temperature-wmi-gpu")]
fn select_gpu_candidate<'a>(
    candidates: &[&'a MonitorGpuEntry],
    gpu_name: &str,
    index_among_vendor: usize,
) -> Option<&'a MonitorGpuEntry> {
    let target = normalize_gpu_name(gpu_name);
    if target.len() >= 3 {
        for candidate in candidates {
            if let Some(name) = &candidate.name {
                let candidate_name = normalize_gpu_name(name);
                if candidate_name.len() >= 3
                    && (candidate_name.contains(&target) || target.contains(&candidate_name))
                {
                    return Some(candidate);
                }
            }
        }
    }
    candidates.get(index_among_vendor).copied()
}

/// 返回指定 GPU 的核心温度候选传感器（按优先级排序，未过滤无效读数）。
///
/// 先按厂商筛选监控软件中的 GPU 硬件条目，再按型号名称匹配，名称无法匹配时按同厂商
/// 序号匹配；传感器只接受 `GPU Core` 等核心温度，排除 Hot Spot、显存、风扇等读数。
/// 不同厂商之间不会互相匹配。
#[cfg(feature = "temperature-wmi-gpu")]
pub(crate) fn gpu_sensor_candidates<'a>(
    monitor: &'a MonitorSnapshot,
    gpu_name: &str,
    gpu_vendor: Option<&str>,
    index_among_vendor: usize,
) -> Vec<GpuSensorCandidate<'a>> {
    let target_vendor = detect_gpu_vendor(gpu_name, gpu_vendor);
    let entries = monitor_gpu_entries(monitor);
    let candidates: Vec<&MonitorGpuEntry> = match target_vendor {
        GpuVendor::Other => entries.iter().collect(),
        vendor => entries
            .iter()
            .filter(|entry| entry.vendor == vendor)
            .collect(),
    };

    let Some(selected) = select_gpu_candidate(&candidates, gpu_name, index_among_vendor) else {
        return Vec::new();
    };

    let mut matches: Vec<GpuSensorCandidate<'_>> = monitor
        .sensors
        .iter()
        .filter_map(|sensor| {
            gpu_sensor_score(sensor, &selected.identifier)
                .map(|score| GpuSensorCandidate { sensor, score })
        })
        .collect();
    matches.sort_by(|left, right| {
        right
            .score
            .cmp(&left.score)
            .then_with(|| left.sensor.name.cmp(&right.sensor.name))
            .then_with(|| left.sensor.identifier.cmp(&right.sensor.identifier))
    });
    matches
}

#[cfg(feature = "temperature-wmi-gpu")]
fn gpu_sensor_score(sensor: &MonitorSensor, hardware_identifier: &str) -> Option<u8> {
    let parent = sensor.parent.trim();
    let identifier = sensor.identifier.trim();
    let belongs = if !parent.is_empty() {
        parent.eq_ignore_ascii_case(hardware_identifier)
    } else {
        let prefix = format!("{}/", hardware_identifier.to_ascii_lowercase());
        identifier.to_ascii_lowercase().starts_with(&prefix)
    };
    if !belongs {
        return None;
    }

    let name = sensor.name.trim().to_ascii_lowercase();
    const EXCLUDED_KEYWORDS: &[&str] = &[
        "hot spot", "hotspot", "memory", "junction", "vram", "vrm", "fan", "power", "clock",
        "board", "mos",
    ];
    if EXCLUDED_KEYWORDS
        .iter()
        .any(|keyword| name.contains(keyword))
    {
        return None;
    }

    if name.contains("gpu core") {
        return Some(100);
    }
    if name == "gpu temperature" || name == "gpu temp" || name == "gpu" {
        return Some(80);
    }
    if name.starts_with("gpu") {
        return Some(50);
    }
    None
}

/// 过滤候选中的有效读数：返回 `(读数, 候选)` 列表与无效候选数量。
pub(crate) fn valid_candidates<'a, T>(
    candidates: Vec<T>,
    sensor_of: impl Fn(&T) -> &'a MonitorSensor,
    temperature_of: impl Fn(&'a MonitorSensor) -> Option<f32>,
) -> (Vec<(f32, T)>, usize) {
    let mut valid = Vec::new();
    let mut invalid = 0_usize;
    for candidate in candidates {
        let sensor = sensor_of(&candidate);
        match temperature_of(sensor) {
            Some(temperature_c) => valid.push((temperature_c, candidate)),
            None => invalid += 1,
        }
    }
    (valid, invalid)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;
    use wmi::Variant;

    #[test]
    fn wmi_float_variants_deserialize_into_f64() {
        let r4: f64 = match f64::deserialize(Variant::R4(55.5_f32)) {
            Ok(value) => value,
            Err(error) => panic!("R4 应可反序列化为 f64: {error}"),
        };
        assert_eq!(r4, 55.5);

        let r8: Option<f64> = match Option::<f64>::deserialize(Variant::R8(61.25_f64)) {
            Ok(value) => value,
            Err(error) => panic!("R8 应可反序列化为 Option<f64>: {error}"),
        };
        assert_eq!(r8, Some(61.25));

        let null: Option<f64> = match Option::<f64>::deserialize(Variant::Null) {
            Ok(value) => value,
            Err(error) => panic!("WMI Null 应可反序列化为 None: {error}"),
        };
        assert_eq!(null, None);
    }

    #[test]
    fn sensor_row_only_keeps_temperature_sensors_and_hardware_row_keeps_identifier() {
        let temperature = sensor_from_row(SensorRow {
            name: Some("CPU Package".to_owned()),
            identifier: Some("/intelcpu/0/0".to_owned()),
            parent: Some("/intelcpu/0".to_owned()),
            sensor_type: Some("Temperature".to_owned()),
            value: Some(55.5_f64),
        });
        match temperature {
            Some(sensor) => {
                assert_eq!(sensor.name, "CPU Package");
                assert_eq!(sensor.value, Some(55.5));
            }
            None => panic!("应保留温度传感器"),
        }

        let fan = sensor_from_row(SensorRow {
            name: Some("CPU Fan".to_owned()),
            identifier: Some("/intelcpu/0/0".to_owned()),
            parent: Some("/intelcpu/0".to_owned()),
            sensor_type: Some("Fan".to_owned()),
            value: Some(1200.0),
        });
        assert!(fan.is_none());

        let hardware = hardware_from_row(HardwareRow {
            name: Some(String::new()),
            identifier: Some("/gpu-nvidia/0".to_owned()),
        });
        match hardware {
            Some(hardware) => assert_eq!(hardware.name, "/gpu-nvidia/0"),
            None => panic!("空名称应回退为 identifier"),
        }
    }

    #[test]
    fn failures_map_to_service_missing_permission_or_interface_errors() {
        let both_missing = vec![
            (
                MonitorSuite::LibreHardwareMonitor,
                WmiErrorKind::NamespaceMissing,
            ),
            (
                MonitorSuite::OpenHardwareMonitor,
                WmiErrorKind::NamespaceMissing,
            ),
        ];
        let error = monitor_failures_to_error(&both_missing);
        assert!(matches!(
            error,
            TemperatureBackendError::ServiceNotRunning(_)
        ));
        let message = error.to_string();
        assert!(message.contains("ROOT\\LibreHardwareMonitor"), "{message}");
        assert!(message.contains("ROOT\\OpenHardwareMonitor"), "{message}");
        assert!(message.contains("未运行"));

        let denied = vec![
            (
                MonitorSuite::LibreHardwareMonitor,
                WmiErrorKind::NamespaceMissing,
            ),
            (
                MonitorSuite::OpenHardwareMonitor,
                WmiErrorKind::AccessDenied,
            ),
        ];
        let error = monitor_failures_to_error(&denied);
        assert!(matches!(
            error,
            TemperatureBackendError::PermissionDenied(_)
        ));
        assert!(error.to_string().contains("权限不足"));

        let class_missing = vec![(
            MonitorSuite::LibreHardwareMonitor,
            WmiErrorKind::ClassMissing,
        )];
        let error = monitor_failures_to_error(&class_missing);
        assert!(matches!(
            error,
            TemperatureBackendError::ServiceNotRunning(_)
        ));
        assert!(error.to_string().contains("类不存在"));

        let other = vec![(
            MonitorSuite::LibreHardwareMonitor,
            WmiErrorKind::Other("COM 错误".to_owned()),
        )];
        let error = monitor_failures_to_error(&other);
        assert!(matches!(error, TemperatureBackendError::InterfaceError(_)));
        assert!(error.to_string().contains("COM 错误"));
    }

    #[cfg(feature = "temperature-wmi-gpu")]
    #[test]
    fn gpu_name_normalization_is_stable() {
        assert_eq!(
            normalize_gpu_name("  NVIDIA GeForce RTX 3060  "),
            "nvidia geforce rtx 3060"
        );
        assert_eq!(
            normalize_gpu_name("AMD Radeon(TM) RX 580"),
            "amd radeon tm rx 580"
        );
        assert_eq!(normalize_gpu_name("!!!"), "");
    }

    #[test]
    fn valid_candidates_filters_invalid_values_and_counts_them() {
        let sensors = [
            MonitorSensor {
                name: "A".to_owned(),
                identifier: String::new(),
                parent: String::new(),
                value: Some(0.0),
            },
            MonitorSensor {
                name: "B".to_owned(),
                identifier: String::new(),
                parent: String::new(),
                value: Some(52.5),
            },
        ];
        let candidates: Vec<&MonitorSensor> = sensors.iter().collect();
        let (valid, invalid) = valid_candidates(
            candidates,
            |s| s,
            |s| super::super::util::valid_temperature(s.value.unwrap_or_default()),
        );
        assert_eq!(invalid, 1);
        assert_eq!(valid.len(), 1);
        assert_eq!(valid[0].0, 52.5);
        assert_eq!(valid[0].1.name, "B");
    }
}
