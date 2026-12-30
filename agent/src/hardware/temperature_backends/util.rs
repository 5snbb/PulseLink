//! 温度后端共享的校验与厂商识别辅助函数。

/// 检查原始摄氏度是否为有效读数：必须有限且位于 `(0, 150]` °C，并保留 1 位小数。
///
/// `0°C` 及以下视为无效：部分驱动（例如本机 GT 710 上的 NVML / nvidia-smi）
/// 在传感器不可用时会返回 0，不能当作真实温度；ACPI 热区原始值换算后同样适用。
pub(crate) fn valid_temperature(raw: f32) -> Option<f32> {
    if !raw.is_finite() || raw <= 0.0 || raw > 150.0 {
        return None;
    }
    let rounded = (raw * 10.0).round() / 10.0;
    if rounded > 0.0 && rounded <= 150.0 {
        Some(rounded)
    } else {
        None
    }
}

/// GPU 厂商分类（仅用于后端筛选与匹配，不涉及设备标识）。
#[cfg(any(
    feature = "temperature-gpu-adl",
    feature = "temperature-nvidia-smi",
    feature = "temperature-nvml",
    feature = "temperature-wmi-gpu"
))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum GpuVendor {
    Nvidia,
    Amd,
    Intel,
    Other,
}

#[cfg(any(
    feature = "temperature-gpu-adl",
    feature = "temperature-nvidia-smi",
    feature = "temperature-nvml",
    feature = "temperature-wmi-gpu"
))]
pub(crate) fn detect_gpu_vendor(name: &str, vendor: Option<&str>) -> GpuVendor {
    let combined = format!("{} {}", vendor.unwrap_or(""), name).to_ascii_lowercase();
    if combined.contains("nvidia") {
        GpuVendor::Nvidia
    } else if combined.contains("amd")
        || combined.contains("advanced micro devices")
        || combined.contains("radeon")
    {
        GpuVendor::Amd
    } else if combined.contains("intel") {
        GpuVendor::Intel
    } else {
        GpuVendor::Other
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn valid_temperature_rejects_zero_out_of_range_and_non_finite() {
        assert_eq!(valid_temperature(0.0), None);
        assert_eq!(valid_temperature(-1.0), None);
        assert_eq!(valid_temperature(f32::NAN), None);
        assert_eq!(valid_temperature(f32::INFINITY), None);
        assert_eq!(valid_temperature(150.1), None);
        assert_eq!(valid_temperature(0.04), None);
        assert_eq!(valid_temperature(45.55), Some(45.6));
        assert_eq!(valid_temperature(150.0), Some(150.0));
        assert_eq!(valid_temperature(1.0), Some(1.0));
    }

    #[cfg(any(
        feature = "temperature-gpu-adl",
        feature = "temperature-nvidia-smi",
        feature = "temperature-nvml",
        feature = "temperature-wmi-gpu"
    ))]
    #[test]
    fn detects_gpu_vendors_from_common_strings() {
        assert_eq!(
            detect_gpu_vendor("NVIDIA GeForce GT 710", Some("NVIDIA Corporation")),
            GpuVendor::Nvidia
        );
        assert_eq!(
            detect_gpu_vendor("Radeon RX 580", Some("Advanced Micro Devices, Inc.")),
            GpuVendor::Amd
        );
        assert_eq!(
            detect_gpu_vendor("Intel(R) UHD Graphics 630", None),
            GpuVendor::Intel
        );
        assert_eq!(
            detect_gpu_vendor("Virtual Display", Some("MuMu")),
            GpuVendor::Other
        );
    }
}
