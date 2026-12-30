//! ACPI 热区回退后端（独立、可选）。
//!
//! 只读查询 `ROOT\WMI` 命名空间中的 `MSAcpi_ThermalZoneTemperature`：
//! `CurrentTemperature` 单位为 0.1 K（十分之一开尔文），换算公式为
//! `°C = CurrentTemperature / 10 - 273.15`，换算后仍需通过 `(0, 150]` 校验。
//!
//! ACPI 热区通常是主板/固件暴露的热区参考温度，**可能不是 CPU 核心温度**；因此本后端
//! 返回的所有读数都显式设置 `is_core_temperature = false`，标签中带 `"ACPI ThermalZone"`。

use serde::Deserialize;
use wmi::WMIConnection;

use super::util::valid_temperature;
use super::wmi_common::{classify_wmi_error, kind_detail, WmiErrorKind};
use super::{
    TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};
use crate::hardware::types::TemperatureSource;

const ACPI_WMI_NAMESPACE: &str = "ROOT\\WMI";
const ACPI_THERMAL_ZONE_QUERY: &str = "SELECT * FROM MSAcpi_ThermalZoneTemperature";

#[derive(Debug, Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ThermalZoneRow {
    instance_name: Option<String>,
    current_temperature: Option<u32>,
}

/// ACPI 热区 WMI CPU/系统温度回退后端。
pub struct AcpiThermalZoneBackend;

impl AcpiThermalZoneBackend {
    /// 创建后端；构造函数不查询 WMI，首次 `read` 才访问 ACPI 热区。
    pub fn new() -> Self {
        Self
    }
}

impl Default for AcpiThermalZoneBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for AcpiThermalZoneBackend {
    fn id(&self) -> &'static str {
        "acpi_thermal_zone"
    }

    fn read(
        &mut self,
        _request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
        let connection =
            WMIConnection::with_namespace_path(ACPI_WMI_NAMESPACE).map_err(map_acpi_wmi_error)?;
        let rows: Vec<ThermalZoneRow> = connection
            .raw_query(ACPI_THERMAL_ZONE_QUERY)
            .map_err(map_acpi_wmi_error)?;
        readings_from_rows(rows)
    }
}

/// 将 ACPI 原始值（0.1 K）换算为摄氏度并通过 `(0, 150]` 校验。
///
/// 例：`3010`（301.0 K）→ `27.85°C` → 舍入为 `27.9°C`。
pub(crate) fn tenths_kelvin_to_celsius(raw: u32) -> Option<f32> {
    let celsius = f64::from(raw) / 10.0 - 273.15;
    valid_temperature(celsius as f32)
}

fn readings_from_rows(
    rows: Vec<ThermalZoneRow>,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    if rows.is_empty() {
        return Err(TemperatureBackendError::DeviceNotFound(
            "未找到 ACPI 热区（MSAcpi_ThermalZoneTemperature 查询结果为空）".to_owned(),
        ));
    }

    let mut readings = Vec::new();
    let mut invalid_count = 0_usize;
    for row in rows {
        let Some(raw) = row.current_temperature else {
            invalid_count += 1;
            continue;
        };
        let Some(temperature_c) = tenths_kelvin_to_celsius(raw) else {
            invalid_count += 1;
            continue;
        };
        let instance = row
            .instance_name
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty());
        let label = match instance {
            Some(instance) => format!("ACPI ThermalZone ({instance})"),
            None => "ACPI ThermalZone".to_owned(),
        };
        readings.push(TemperatureReading {
            target: TemperatureTarget::Cpu,
            label,
            temperature_c,
            source: TemperatureSource::AcpiThermalZone,
            // ACPI 热区可能不是 CPU 核心温度，必须显式标注为非核心温度。
            is_core_temperature: false,
        });
    }

    if readings.is_empty() {
        return Err(TemperatureBackendError::InvalidReading(format!(
            "ACPI 热区共 {invalid_count} 个读数，全部无效（0°C/越界或原始值缺失）"
        )));
    }
    Ok(readings)
}

fn map_acpi_wmi_error(error: wmi::WMIError) -> TemperatureBackendError {
    let kind = classify_wmi_error(error);
    match kind {
        WmiErrorKind::NamespaceMissing | WmiErrorKind::ClassMissing => {
            TemperatureBackendError::UnsupportedHardware(format!(
                "ACPI 热区 WMI 不可用（{}）",
                kind_detail(&kind)
            ))
        }
        WmiErrorKind::AccessDenied => TemperatureBackendError::PermissionDenied(format!(
            "访问 ACPI 热区 WMI 被拒绝（权限不足：{}）",
            kind_detail(&kind)
        )),
        WmiErrorKind::Other(detail) => {
            TemperatureBackendError::InterfaceError(format!("查询 ACPI 热区失败：{detail}"))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn converts_tenths_kelvin_to_celsius_with_validation() {
        assert_eq!(tenths_kelvin_to_celsius(3010), Some(27.9));
        assert_eq!(tenths_kelvin_to_celsius(3000), Some(26.9));
        assert_eq!(tenths_kelvin_to_celsius(4000), Some(126.9));
        assert_eq!(tenths_kelvin_to_celsius(4500), None);
        assert_eq!(tenths_kelvin_to_celsius(0), None);
        assert_eq!(tenths_kelvin_to_celsius(2731), None);
        assert_eq!(tenths_kelvin_to_celsius(2732), Some(0.1));
    }

    #[test]
    fn readings_mark_non_core_temperature_and_carry_source_and_label() {
        let rows = vec![
            ThermalZoneRow {
                instance_name: Some("ACPI\\ThermalZone\\TZ00_0".to_owned()),
                current_temperature: Some(3010),
            },
            ThermalZoneRow {
                instance_name: None,
                current_temperature: Some(3000),
            },
        ];
        let readings = readings_from_rows(rows).expect("应读取两个热区");
        assert_eq!(readings.len(), 2);
        assert_eq!(readings[0].target, TemperatureTarget::Cpu);
        assert_eq!(
            readings[0].label,
            "ACPI ThermalZone (ACPI\\ThermalZone\\TZ00_0)"
        );
        assert_eq!(readings[0].temperature_c, 27.9);
        assert_eq!(readings[0].source, TemperatureSource::AcpiThermalZone);
        assert!(
            !readings[0].is_core_temperature,
            "ACPI 热区必须标注为非核心温度"
        );
        assert_eq!(readings[1].label, "ACPI ThermalZone");
        assert_eq!(readings[1].temperature_c, 26.9);
        assert!(!readings[1].is_core_temperature);
    }

    #[test]
    fn skips_invalid_rows_when_valid_zone_exists() {
        let rows = vec![
            ThermalZoneRow {
                instance_name: Some("TZ00".to_owned()),
                current_temperature: Some(0),
            },
            ThermalZoneRow {
                instance_name: Some("TZ01".to_owned()),
                current_temperature: None,
            },
            ThermalZoneRow {
                instance_name: Some("TZ02".to_owned()),
                current_temperature: Some(3010),
            },
        ];
        let readings = readings_from_rows(rows).expect("应保留有效的 TZ02");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].label, "ACPI ThermalZone (TZ02)");
        assert_eq!(readings[0].temperature_c, 27.9);
    }

    #[test]
    fn all_zero_or_out_of_range_rows_return_invalid_reading() {
        let rows = vec![
            ThermalZoneRow {
                instance_name: Some("TZ00".to_owned()),
                current_temperature: Some(0),
            },
            ThermalZoneRow {
                instance_name: Some("TZ01".to_owned()),
                current_temperature: Some(5000),
            },
            ThermalZoneRow {
                instance_name: Some("TZ02".to_owned()),
                current_temperature: None,
            },
        ];
        let error = readings_from_rows(rows).expect_err("全部无效必须报错");
        assert!(matches!(error, TemperatureBackendError::InvalidReading(_)));
        assert!(error.to_string().contains("3"));
    }

    #[test]
    fn empty_rows_return_device_not_found() {
        let error = readings_from_rows(Vec::new()).expect_err("空结果必须报错");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
    }

    #[test]
    fn maps_wmi_failures_to_unsupported_permission_and_interface_errors() {
        let unsupported = map_acpi_wmi_error(wmi::WMIError::HResultError {
            hres: 0x8004_1010_u32 as i32,
        });
        assert!(matches!(
            unsupported,
            TemperatureBackendError::UnsupportedHardware(_)
        ));

        let missing = map_acpi_wmi_error(wmi::WMIError::HResultError {
            hres: 0x8004_100E_u32 as i32,
        });
        assert!(matches!(
            missing,
            TemperatureBackendError::UnsupportedHardware(_)
        ));

        let denied = map_acpi_wmi_error(wmi::WMIError::HResultError {
            hres: 0x8004_1003_u32 as i32,
        });
        assert!(matches!(
            denied,
            TemperatureBackendError::PermissionDenied(_)
        ));
        assert!(denied.to_string().contains("权限不足"));

        let other = map_acpi_wmi_error(wmi::WMIError::HResultError {
            hres: 0x8004_1001_u32 as i32,
        });
        assert!(matches!(other, TemperatureBackendError::InterfaceError(_)));
    }

    #[test]
    fn wmi_integer_variants_deserialize_into_u32_thermal_value() {
        use serde::Deserialize;
        use wmi::Variant;

        let from_i4: u32 = match u32::deserialize(Variant::I4(3010)) {
            Ok(value) => value,
            Err(error) => panic!("I4 应可反序列化为 u32: {error}"),
        };
        assert_eq!(from_i4, 3010);
        let from_ui4: Option<u32> = match Option::<u32>::deserialize(Variant::UI4(3010)) {
            Ok(value) => value,
            Err(error) => panic!("UI4 应可反序列化为 Option<u32>: {error}"),
        };
        assert_eq!(from_ui4, Some(3010));
    }

    #[test]
    fn backend_construction_is_inert_and_id_is_acpi_thermal_zone() {
        assert_eq!(AcpiThermalZoneBackend::new().id(), "acpi_thermal_zone");
    }

    #[test]
    #[ignore = "需要本机 ACPI WMI 热区；默认测试不触碰 WMI"]
    fn real_acpi_smoke() {
        let mut backend = AcpiThermalZoneBackend::new();
        match backend.read(&TemperatureRequest::default()) {
            Ok(readings) => {
                assert!(!readings.is_empty());
                for reading in readings {
                    assert!(!reading.is_core_temperature);
                    assert_eq!(reading.source, TemperatureSource::AcpiThermalZone);
                }
            }
            Err(error) => {
                eprintln!("ACPI 热区真实冒烟测试未取得温度（环境受限）：{error}");
            }
        }
    }
}
