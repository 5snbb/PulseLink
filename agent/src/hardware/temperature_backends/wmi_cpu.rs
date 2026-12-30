//! LHM/OHM WMI CPU Package/Core 温度后端（独立、可选）。
//!
//! 依次尝试 LibreHardwareMonitor（`ROOT\LibreHardwareMonitor`）与
//! OpenHardwareMonitor（`ROOT\OpenHardwareMonitor`）的只读 WMI；只返回明确属于 CPU 的
//! Package/Core/Tctl/Tdie 传感器读数，排除主板、芯片组、LPC、GPU、存储、电池、VRM、
//! 风扇、网络、ACPI 环境温度等非 CPU 传感器。每个读数带来源（`lhm_wmi`/`ohm_wmi`）。

use super::util::valid_temperature;
use super::wmi_monitor::{
    cpu_sensor_candidates, query_available_monitor, valid_candidates, MonitorSnapshot,
};
use super::{
    TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};

/// LHM/OHM WMI CPU 温度后端。
pub struct WmiCpuTemperatureBackend;

impl WmiCpuTemperatureBackend {
    /// 创建后端；构造函数不查询 WMI，首次 `read` 才访问 WMI。
    pub fn new() -> Self {
        Self
    }
}

impl Default for WmiCpuTemperatureBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for WmiCpuTemperatureBackend {
    fn id(&self) -> &'static str {
        "wmi_cpu"
    }

    fn read(
        &mut self,
        _request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
        let snapshot = query_available_monitor()?;
        read_from_snapshot(&snapshot)
    }
}

pub(crate) fn read_from_snapshot(
    snapshot: &MonitorSnapshot,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    let suite_name = snapshot.suite.display_name();
    let candidates = cpu_sensor_candidates(snapshot);
    if candidates.is_empty() {
        return Err(TemperatureBackendError::DeviceNotFound(format!(
            "{suite_name} WMI 中未找到 CPU Package/Core 温度传感器（已排除主板/GPU/存储等非 CPU 传感器）"
        )));
    }

    let (valid, invalid) = valid_candidates(
        candidates,
        |candidate| candidate.sensor,
        |sensor| sensor.value.and_then(valid_temperature),
    );
    if valid.is_empty() {
        return Err(TemperatureBackendError::InvalidReading(format!(
            "{suite_name} WMI 找到 {invalid} 个 CPU 温度传感器，但读数均无效（0°C/越界或缺失）"
        )));
    }

    let source = snapshot.suite.source();
    Ok(valid
        .into_iter()
        .map(|(temperature_c, candidate)| TemperatureReading {
            target: TemperatureTarget::Cpu,
            label: candidate.sensor.name.clone(),
            temperature_c,
            source,
            is_core_temperature: true,
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hardware::temperature_backends::wmi_common::WmiErrorKind;
    use crate::hardware::temperature_backends::wmi_monitor::{
        monitor_failures_to_error, MonitorHardware, MonitorSensor, MonitorSuite,
    };
    use crate::hardware::types::TemperatureSource;

    fn sensor(name: &str, identifier: &str, parent: &str, value: Option<f32>) -> MonitorSensor {
        MonitorSensor {
            name: name.to_owned(),
            identifier: identifier.to_owned(),
            parent: parent.to_owned(),
            value,
        }
    }

    fn hardware(name: &str, identifier: &str) -> MonitorHardware {
        MonitorHardware {
            name: name.to_owned(),
            identifier: identifier.to_owned(),
        }
    }

    fn snapshot(
        suite: MonitorSuite,
        sensors: Vec<MonitorSensor>,
        hardware: Vec<MonitorHardware>,
    ) -> MonitorSnapshot {
        MonitorSnapshot {
            suite,
            sensors,
            hardware,
        }
    }

    #[test]
    fn returns_package_first_then_cores_with_source_and_core_marker() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                sensor(
                    "CPU Core #1",
                    "/intelcpu/0/temperature/1",
                    "/intelcpu/0",
                    Some(50.0),
                ),
                sensor(
                    "CPU Package",
                    "/intelcpu/0/temperature/0",
                    "/intelcpu/0",
                    Some(55.04),
                ),
                sensor(
                    "CPU Core #2",
                    "/intelcpu/0/temperature/2",
                    "/intelcpu/0",
                    Some(52.0),
                ),
            ],
            vec![],
        );
        let readings = read_from_snapshot(&snapshot).expect("应读取 CPU 温度");
        assert_eq!(readings.len(), 3);
        assert_eq!(readings[0].label, "CPU Package");
        assert_eq!(readings[0].temperature_c, 55.0);
        assert_eq!(readings[0].source, TemperatureSource::LhmWmi);
        assert_eq!(readings[0].target, TemperatureTarget::Cpu);
        assert!(readings[0].is_core_temperature);
        assert_eq!(readings[1].label, "CPU Core #1");
        assert_eq!(readings[2].label, "CPU Core #2");
    }

    #[test]
    fn excludes_motherboard_gpu_storage_and_non_core_cpu_sensors() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                // 主板/芯片组/LPC 温度：即使名称含 CPU 或 Core 也不能当成 CPU 核心温度。
                sensor(
                    "System",
                    "/mainboard/0/temperature/0",
                    "/mainboard/0",
                    Some(45.0),
                ),
                sensor(
                    "Temperature #1",
                    "/lpc/0/temperature/0",
                    "/lpc/0",
                    Some(38.0),
                ),
                sensor("CPU", "/lpc/0/temperature/1", "/lpc/0", Some(41.0)),
                sensor(
                    "Core",
                    "/mainboard/0/temperature/1",
                    "/mainboard/0",
                    Some(42.0),
                ),
                sensor("PCH", "/pch/0/temperature/0", "/pch/0", Some(50.0)),
                sensor(
                    "GPU Core",
                    "/gpu-nvidia/0/temperature/0",
                    "/gpu-nvidia/0",
                    Some(70.0),
                ),
                sensor(
                    "NVMe Composite",
                    "/nvme/0/temperature/0",
                    "/nvme/0",
                    Some(40.0),
                ),
                sensor(
                    "Battery",
                    "/battery/0/temperature/0",
                    "/battery/0",
                    Some(30.0),
                ),
                sensor("VRM", "/vrm/0/temperature/0", "/vrm/0", Some(60.0)),
                sensor("CPU VRM", "/vrm/0/temperature/1", "/vrm/0", Some(62.0)),
                sensor(
                    "ACPI Thermal Zone",
                    "/acpi/0/temperature/0",
                    "/acpi/0",
                    Some(27.0),
                ),
                sensor(
                    "CPU IOD Hotspot",
                    "/amdcpu/0/temperature/2",
                    "/amdcpu/0",
                    Some(70.0),
                ),
                sensor(
                    "CPU SOC",
                    "/amdcpu/0/temperature/3",
                    "/amdcpu/0",
                    Some(55.0),
                ),
                sensor(
                    "CPU Package",
                    "/intelcpu/0/temperature/0",
                    "/intelcpu/0",
                    Some(55.5),
                ),
            ],
            vec![hardware("Motherboard", "/mainboard/0")],
        );
        let readings = read_from_snapshot(&snapshot).expect("应只剩 CPU Package");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].label, "CPU Package");
        assert_eq!(readings[0].temperature_c, 55.5);
    }

    #[test]
    fn more_cpu_exclusion_examples_return_device_not_found() {
        let snapshot = snapshot(
            MonitorSuite::OpenHardwareMonitor,
            vec![
                sensor(
                    "System",
                    "/mainboard/0/temperature/0",
                    "/mainboard/0",
                    Some(45.0),
                ),
                sensor(
                    "GPU Core",
                    "/gpu-amd/0/temperature/0",
                    "/gpu-amd/0",
                    Some(60.0),
                ),
                sensor("NVMe", "/nvme/0/temperature/0", "/nvme/0", Some(40.0)),
            ],
            vec![hardware("Motherboard", "/mainboard/0")],
        );
        let error = read_from_snapshot(&snapshot).expect_err("不应匹配到 CPU 温度");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
        assert!(error.to_string().contains("已排除主板"));
    }

    #[test]
    fn skips_zero_and_out_of_range_sensors_when_valid_ones_exist() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                sensor(
                    "CPU Package",
                    "/intelcpu/0/temperature/0",
                    "/intelcpu/0",
                    Some(0.0),
                ),
                sensor(
                    "CPU Cores",
                    "/intelcpu/0/temperature/1",
                    "/intelcpu/0",
                    Some(48.0),
                ),
                sensor(
                    "CPU Core #1",
                    "/intelcpu/0/temperature/2",
                    "/intelcpu/0",
                    Some(151.0),
                ),
            ],
            vec![],
        );
        let readings = read_from_snapshot(&snapshot).expect("应返回有效 CPU Cores");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].label, "CPU Cores");
        assert_eq!(readings[0].temperature_c, 48.0);
    }

    #[test]
    fn all_zero_or_abnormal_cpu_values_return_invalid_reading() {
        for value in [0.0_f32, 151.0, f32::NAN, f32::NEG_INFINITY] {
            let snapshot = snapshot(
                MonitorSuite::LibreHardwareMonitor,
                vec![sensor(
                    "CPU Package",
                    "/intelcpu/0/temperature/0",
                    "/intelcpu/0",
                    Some(value),
                )],
                vec![],
            );
            let error = read_from_snapshot(&snapshot).expect_err("0/异常读数必须报错");
            assert!(matches!(error, TemperatureBackendError::InvalidReading(_)));
        }
    }

    #[test]
    fn missing_sensor_value_returns_invalid_reading() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![sensor(
                "CPU Package",
                "/intelcpu/0/temperature/0",
                "/intelcpu/0",
                None,
            )],
            vec![],
        );
        let error = read_from_snapshot(&snapshot).expect_err("缺失读数必须报错");
        assert!(matches!(error, TemperatureBackendError::InvalidReading(_)));
    }

    #[test]
    fn open_hardware_monitor_snapshot_uses_ohm_source() {
        let snapshot = snapshot(
            MonitorSuite::OpenHardwareMonitor,
            vec![sensor(
                "CPU Core #1",
                "/amdcpu/0/temperature/0",
                "/amdcpu/0",
                Some(49.5),
            )],
            vec![],
        );
        let readings = read_from_snapshot(&snapshot).expect("应读取 OHM 温度");
        assert_eq!(readings[0].source, TemperatureSource::OhmWmi);
        assert_eq!(readings[0].label, "CPU Core #1");
    }

    #[test]
    fn permission_and_missing_service_failures_map_to_explicit_errors() {
        let denied = vec![(
            MonitorSuite::LibreHardwareMonitor,
            WmiErrorKind::AccessDenied,
        )];
        assert!(matches!(
            monitor_failures_to_error(&denied),
            TemperatureBackendError::PermissionDenied(_)
        ));
        let missing = vec![
            (
                MonitorSuite::LibreHardwareMonitor,
                WmiErrorKind::NamespaceMissing,
            ),
            (
                MonitorSuite::OpenHardwareMonitor,
                WmiErrorKind::NamespaceMissing,
            ),
        ];
        assert!(matches!(
            monitor_failures_to_error(&missing),
            TemperatureBackendError::ServiceNotRunning(_)
        ));
    }

    #[test]
    fn backend_construction_is_inert_and_id_is_wmi_cpu() {
        assert_eq!(WmiCpuTemperatureBackend::new().id(), "wmi_cpu");
    }

    #[test]
    #[ignore = "需要本机运行 LibreHardwareMonitor 或 OpenHardwareMonitor；默认测试不触碰 WMI"]
    fn real_wmi_cpu_smoke() {
        let mut backend = WmiCpuTemperatureBackend::new();
        match backend.read(&TemperatureRequest::default()) {
            Ok(readings) => {
                assert!(!readings.is_empty());
                for reading in readings {
                    assert!(reading.temperature_c > 0.0 && reading.temperature_c <= 150.0);
                    assert!(matches!(
                        reading.source,
                        TemperatureSource::LhmWmi | TemperatureSource::OhmWmi
                    ));
                }
            }
            Err(error) => {
                eprintln!("WMI CPU 真实冒烟测试未运行（监控软件未启动）：{error}");
            }
        }
    }
}
