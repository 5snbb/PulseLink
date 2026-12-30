//! LHM/OHM WMI GPU 核心温度后端（独立、可选）。
//!
//! 依次尝试 LibreHardwareMonitor（`ROOT\LibreHardwareMonitor`）与
//! OpenHardwareMonitor（`ROOT\OpenHardwareMonitor`）的只读 WMI；按请求中每个 GPU 的
//! 厂商/名称（或同厂商序号）匹配 `Hardware`/传感器 `Parent`，只接受 `GPU Core` 等核心
//! 温度，排除 Hot Spot、显存、VRM、风扇等传感器，且不跨厂商匹配、不把主板温度当成 GPU
//! 温度。每个读数带来源（`lhm_wmi`/`ohm_wmi`）。

use super::util::{detect_gpu_vendor, valid_temperature};
use super::wmi_monitor::{
    gpu_sensor_candidates, query_available_monitor, valid_candidates, MonitorSnapshot,
};
use super::{
    TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};

/// LHM/OHM WMI GPU 温度后端。
pub struct WmiGpuTemperatureBackend;

impl WmiGpuTemperatureBackend {
    /// 创建后端；构造函数不查询 WMI，首次 `read` 才访问 WMI。
    pub fn new() -> Self {
        Self
    }
}

impl Default for WmiGpuTemperatureBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for WmiGpuTemperatureBackend {
    fn id(&self) -> &'static str {
        "wmi_gpu"
    }

    fn read(
        &mut self,
        request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
        let snapshot = query_available_monitor()?;
        read_from_snapshot(&snapshot, request)
    }
}

pub(crate) fn read_from_snapshot(
    snapshot: &MonitorSnapshot,
    request: &TemperatureRequest,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    if request.gpus.is_empty() {
        return Err(TemperatureBackendError::InvalidRequest(
            "请求中未提供 GPU 目标".to_owned(),
        ));
    }

    let suite_name = snapshot.suite.display_name();
    let source = snapshot.suite.source();
    let mut readings = Vec::with_capacity(request.gpus.len());

    for (index, target) in request.gpus.iter().enumerate() {
        let vendor = detect_gpu_vendor(&target.name, target.vendor.as_deref());
        let index_among_vendor = request.gpus[..index]
            .iter()
            .filter(|previous| {
                detect_gpu_vendor(&previous.name, previous.vendor.as_deref()) == vendor
            })
            .count();
        let candidates = gpu_sensor_candidates(
            snapshot,
            &target.name,
            target.vendor.as_deref(),
            index_among_vendor,
        );
        if candidates.is_empty() {
            return Err(TemperatureBackendError::DeviceNotFound(format!(
                "{suite_name} WMI 中未找到 GPU `{}` 的核心温度传感器（仅接受 GPU Core，排除 Hot Spot/显存/主板温度，且不跨厂商匹配）",
                target.name
            )));
        }

        let (valid, invalid) = valid_candidates(
            candidates,
            |candidate| candidate.sensor,
            |sensor| sensor.value.and_then(valid_temperature),
        );
        if valid.is_empty() {
            return Err(TemperatureBackendError::InvalidReading(format!(
                "{suite_name} WMI 对 GPU `{}` 的 {invalid} 个核心温度传感器读数均无效（0°C/越界或缺失）",
                target.name
            )));
        }

        // 候选已按分数与名称排序，取最优先的有效核心温度。
        let (temperature_c, candidate) = &valid[0];
        readings.push(TemperatureReading {
            target: TemperatureTarget::Gpu {
                index,
                name: target.name.clone(),
            },
            label: candidate.sensor.name.clone(),
            temperature_c: *temperature_c,
            source,
            is_core_temperature: true,
        });
    }
    Ok(readings)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hardware::temperature_backends::wmi_common::WmiErrorKind;
    use crate::hardware::temperature_backends::wmi_monitor::{
        monitor_failures_to_error, MonitorHardware, MonitorSensor, MonitorSuite,
    };
    use crate::hardware::temperature_backends::GpuTarget;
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

    fn target(name: &str, vendor: &str) -> GpuTarget {
        GpuTarget {
            name: name.to_owned(),
            vendor: Some(vendor.to_owned()),
        }
    }

    #[test]
    fn selects_gpu_core_not_hotspot_memory_or_fan() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                sensor(
                    "GPU Hot Spot",
                    "/gpu-amd/0/temperature/1",
                    "/gpu-amd/0",
                    Some(80.0),
                ),
                sensor(
                    "GPU Memory",
                    "/gpu-amd/0/temperature/2",
                    "/gpu-amd/0",
                    Some(85.0),
                ),
                sensor(
                    "GPU Fan",
                    "/gpu-amd/0/temperature/3",
                    "/gpu-amd/0",
                    Some(50.0),
                ),
                sensor(
                    "GPU Core",
                    "/gpu-amd/0/temperature/0",
                    "/gpu-amd/0",
                    Some(62.04),
                ),
            ],
            vec![hardware("AMD Radeon RX 580", "/gpu-amd/0")],
        );
        let request = TemperatureRequest::with_gpus(vec![target(
            "AMD Radeon RX 580",
            "Advanced Micro Devices, Inc.",
        )]);
        let readings = read_from_snapshot(&snapshot, &request).expect("应选中 GPU Core");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].label, "GPU Core");
        assert_eq!(readings[0].temperature_c, 62.0);
        assert_eq!(readings[0].source, TemperatureSource::LhmWmi);
        assert!(readings[0].is_core_temperature);
        assert_eq!(
            readings[0].target,
            TemperatureTarget::Gpu {
                index: 0,
                name: "AMD Radeon RX 580".to_owned()
            }
        );
    }

    #[test]
    fn does_not_mistake_motherboard_temperature_for_gpu_temperature() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                sensor(
                    "System",
                    "/mainboard/0/temperature/0",
                    "/mainboard/0",
                    Some(40.0),
                ),
                // 即使名称包含 GPU Core，只要属于主板路径，也不能匹配到 GPU 硬件。
                sensor(
                    "GPU Core",
                    "/mainboard/0/temperature/1",
                    "/mainboard/0",
                    Some(45.0),
                ),
            ],
            vec![
                hardware("Motherboard", "/mainboard/0"),
                hardware("NVIDIA GeForce RTX 3060", "/gpu-nvidia/0"),
            ],
        );
        let request =
            TemperatureRequest::with_gpus(vec![target("NVIDIA GeForce RTX 3060", "NVIDIA")]);
        let error = read_from_snapshot(&snapshot, &request).expect_err("主板温度不得当 GPU 温度");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
    }

    #[test]
    fn does_not_cross_match_vendors() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![sensor(
                "GPU Core",
                "/gpu-amd/0/temperature/0",
                "/gpu-amd/0",
                Some(60.0),
            )],
            vec![hardware("AMD Radeon RX 580", "/gpu-amd/0")],
        );
        let request =
            TemperatureRequest::with_gpus(vec![target("NVIDIA GeForce RTX 3060", "NVIDIA")]);
        let error = read_from_snapshot(&snapshot, &request).expect_err("不应跨厂商匹配");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
    }

    #[test]
    fn matches_multiple_gpus_by_name_then_vendor_index() {
        let snapshot = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                sensor(
                    "GPU Core",
                    "/gpu-nvidia/0/temperature/0",
                    "/gpu-nvidia/0",
                    Some(40.0),
                ),
                sensor(
                    "GPU Core",
                    "/gpu-nvidia/1/temperature/0",
                    "/gpu-nvidia/1",
                    Some(55.0),
                ),
            ],
            vec![
                hardware("NVIDIA GeForce GT 710", "/gpu-nvidia/0"),
                hardware("NVIDIA GeForce RTX 3060", "/gpu-nvidia/1"),
            ],
        );

        // 请求顺序与监控软件硬件列表顺序不同，按名称匹配仍应正确。
        let request = TemperatureRequest::with_gpus(vec![
            target("NVIDIA GeForce RTX 3060", "NVIDIA"),
            target("NVIDIA GeForce GT 710", "NVIDIA"),
        ]);
        let readings = read_from_snapshot(&snapshot, &request).expect("两张卡都应按名称匹配");
        assert_eq!(readings.len(), 2);
        assert_eq!(readings[0].temperature_c, 55.0);
        assert_eq!(
            readings[0].target,
            TemperatureTarget::Gpu {
                index: 0,
                name: "NVIDIA GeForce RTX 3060".to_owned()
            }
        );
        assert_eq!(readings[1].temperature_c, 40.0);
        assert_eq!(
            readings[1].target,
            TemperatureTarget::Gpu {
                index: 1,
                name: "NVIDIA GeForce GT 710".to_owned()
            }
        );

        // 名称无法识别时按同厂商序号回退。
        let unknown_request = TemperatureRequest::with_gpus(vec![
            target("Unknown NVIDIA Device A", "NVIDIA"),
            target("Unknown NVIDIA Device B", "NVIDIA"),
        ]);
        let unknown_readings =
            read_from_snapshot(&snapshot, &unknown_request).expect("应按同厂商序号回退");
        assert_eq!(unknown_readings[0].temperature_c, 40.0);
        assert_eq!(unknown_readings[1].temperature_c, 55.0);
    }

    #[test]
    fn derives_gpu_hardware_from_sensor_parent_without_hardware_list_and_uses_ohm_source() {
        let snapshot = snapshot(
            MonitorSuite::OpenHardwareMonitor,
            vec![sensor(
                "GPU Core",
                "/gpu-intel/0/temperature/0",
                "/gpu-intel/0",
                Some(48.0),
            )],
            vec![],
        );
        let request =
            TemperatureRequest::with_gpus(vec![target("Intel(R) UHD Graphics 630", "Intel")]);
        let readings = read_from_snapshot(&snapshot, &request).expect("应从 Parent 推导 GPU");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].temperature_c, 48.0);
        assert_eq!(readings[0].source, TemperatureSource::OhmWmi);
    }

    #[test]
    fn invalid_gpu_values_return_invalid_reading_or_are_skipped_for_valid_candidate() {
        let only_zero = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![sensor(
                "GPU Core",
                "/gpu-nvidia/0/temperature/0",
                "/gpu-nvidia/0",
                Some(0.0),
            )],
            vec![hardware("NVIDIA GeForce GT 710", "/gpu-nvidia/0")],
        );
        let request =
            TemperatureRequest::with_gpus(vec![target("NVIDIA GeForce GT 710", "NVIDIA")]);
        let error = read_from_snapshot(&only_zero, &request).expect_err("0°C 必须报错");
        assert!(matches!(error, TemperatureBackendError::InvalidReading(_)));

        let fallback = snapshot(
            MonitorSuite::LibreHardwareMonitor,
            vec![
                sensor(
                    "GPU Core",
                    "/gpu-nvidia/0/temperature/0",
                    "/gpu-nvidia/0",
                    Some(0.0),
                ),
                sensor(
                    "GPU Temperature",
                    "/gpu-nvidia/0/temperature/1",
                    "/gpu-nvidia/0",
                    Some(47.5),
                ),
            ],
            vec![hardware("NVIDIA GeForce GT 710", "/gpu-nvidia/0")],
        );
        let readings = read_from_snapshot(&fallback, &request).expect("应跳过 0°C 取有效候选");
        assert_eq!(readings[0].temperature_c, 47.5);
        assert_eq!(readings[0].label, "GPU Temperature");
    }

    #[test]
    fn empty_request_is_invalid() {
        let snapshot = snapshot(MonitorSuite::LibreHardwareMonitor, vec![], vec![]);
        let error = read_from_snapshot(&snapshot, &TemperatureRequest::default())
            .expect_err("空请求应报错");
        assert!(matches!(error, TemperatureBackendError::InvalidRequest(_)));
    }

    #[test]
    fn permission_and_missing_service_failures_map_to_explicit_errors() {
        let denied = vec![(
            MonitorSuite::OpenHardwareMonitor,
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
    fn backend_construction_is_inert_and_id_is_wmi_gpu() {
        assert_eq!(WmiGpuTemperatureBackend::new().id(), "wmi_gpu");
    }

    #[test]
    #[ignore = "需要本机运行 LibreHardwareMonitor 或 OpenHardwareMonitor；默认测试不触碰 WMI"]
    fn real_wmi_gpu_smoke() {
        let mut backend = WmiGpuTemperatureBackend::new();
        let request = TemperatureRequest::with_gpus(vec![GpuTarget {
            name: "NVIDIA GPU".to_owned(),
            vendor: Some("NVIDIA".to_owned()),
        }]);
        match backend.read(&request) {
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
                eprintln!("WMI GPU 真实冒烟测试未运行（监控软件未启动）：{error}");
            }
        }
    }
}
