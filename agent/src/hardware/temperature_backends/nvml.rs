//! NVIDIA NVML 温度后端（独立、可选）。
//!
//! 仅在首次 `read` 时才动态加载 `nvml.dll`（先 `Nvml::init()`，再尝试常见安装路径），
//! 之后复用已初始化的句柄；温度通过 `nvmlDeviceGetTemperature(..., NVML_TEMPERATURE_GPU)`
//! 读取。返回 `0°C`、越界或驱动报错时返回明确的 [`TemperatureBackendError`]。

use std::path::PathBuf;

use nvml_wrapper::enum_wrappers::device::TemperatureSensor;
use nvml_wrapper::error::NvmlError;
use nvml_wrapper::Nvml;

use super::util::{detect_gpu_vendor, valid_temperature, GpuVendor};
use super::{
    GpuTarget, TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};
use crate::hardware::types::TemperatureSource;

/// NVML 访问抽象，便于用 mock 对错误与无效读数做单元测试。
trait NvmlApi {
    fn device_count(&mut self) -> Result<u32, TemperatureBackendError>;
    fn gpu_temperature(&mut self, device_index: u32) -> Result<u32, TemperatureBackendError>;
}

struct RealNvmlApi {
    nvml: Option<Nvml>,
    init_attempted: bool,
    init_error: Option<TemperatureBackendError>,
}

impl RealNvmlApi {
    fn new() -> Self {
        // 构造函数保持惰性：不加载 DLL，不接触驱动。
        Self {
            nvml: None,
            init_attempted: false,
            init_error: None,
        }
    }

    fn ensure_init(&mut self) -> Result<&Nvml, TemperatureBackendError> {
        if !self.init_attempted {
            self.init_attempted = true;
            match init_nvml() {
                Ok(nvml) => self.nvml = Some(nvml),
                Err(error) => self.init_error = Some(error),
            }
        }
        match (&self.nvml, &self.init_error) {
            (Some(nvml), _) => Ok(nvml),
            (None, Some(error)) => Err(error.clone()),
            (None, None) => Err(TemperatureBackendError::DriverUnavailable(
                "NVML 初始化状态未知".to_owned(),
            )),
        }
    }
}

impl NvmlApi for RealNvmlApi {
    fn device_count(&mut self) -> Result<u32, TemperatureBackendError> {
        let nvml = self.ensure_init()?;
        nvml.device_count().map_err(map_nvml_error)
    }

    fn gpu_temperature(&mut self, device_index: u32) -> Result<u32, TemperatureBackendError> {
        let nvml = self.ensure_init()?;
        let device = nvml.device_by_index(device_index).map_err(map_nvml_error)?;
        device
            .temperature(TemperatureSensor::Gpu)
            .map_err(map_nvml_error)
    }
}

/// NVML 温度后端。
pub struct NvmlTemperatureBackend {
    api: RealNvmlApi,
}

impl NvmlTemperatureBackend {
    /// 创建后端；构造函数不加载 `nvml.dll`，首次 `read` 时才初始化。
    pub fn new() -> Self {
        Self {
            api: RealNvmlApi::new(),
        }
    }
}

impl Default for NvmlTemperatureBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for NvmlTemperatureBackend {
    fn id(&self) -> &'static str {
        "nvml"
    }

    fn read(
        &mut self,
        request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
        read_with_api(&mut self.api, request)
    }
}

fn read_with_api(
    api: &mut dyn NvmlApi,
    request: &TemperatureRequest,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    let nvidia_targets: Vec<(usize, &GpuTarget)> = request
        .gpus
        .iter()
        .enumerate()
        .filter(|(_, target)| {
            detect_gpu_vendor(&target.name, target.vendor.as_deref()) == GpuVendor::Nvidia
        })
        .collect();
    if nvidia_targets.is_empty() {
        return Err(TemperatureBackendError::InvalidRequest(
            "请求中不包含 NVIDIA GPU 目标".to_owned(),
        ));
    }

    let device_count = api.device_count()? as usize;
    if device_count == 0 {
        return Err(TemperatureBackendError::DeviceNotFound(
            "NVML 未报告任何 NVIDIA 设备".to_owned(),
        ));
    }

    let mut readings = Vec::with_capacity(nvidia_targets.len());
    for (ordinal, (index, target)) in nvidia_targets.iter().enumerate() {
        if ordinal >= device_count {
            return Err(TemperatureBackendError::DeviceNotFound(format!(
                "NVML 设备数 {device_count} 少于请求的 NVIDIA GPU 序号 {ordinal}（`{}`）",
                target.name
            )));
        }
        let raw = api.gpu_temperature(ordinal as u32)?;
        let Some(temperature_c) = valid_temperature(raw as f32) else {
            return Err(TemperatureBackendError::InvalidReading(format!(
                "NVML 对设备 {ordinal}（`{}`）返回无效温度 {raw}°C（0°C/越界，传感器或驱动不支持）",
                target.name
            )));
        };
        readings.push(TemperatureReading {
            target: TemperatureTarget::Gpu {
                index: *index,
                name: target.name.clone(),
            },
            label: "GPU Core".to_owned(),
            temperature_c,
            source: TemperatureSource::Nvml,
            is_core_temperature: true,
        });
    }
    Ok(readings)
}

fn init_nvml() -> Result<Nvml, TemperatureBackendError> {
    let primary = match Nvml::init() {
        Ok(nvml) => return Ok(nvml),
        Err(error) => error,
    };
    let mut permission_denied = matches!(primary, NvmlError::NoPermission);
    let mut attempts = vec![format!("默认加载失败：{primary}")];

    for path in nvml_library_candidates() {
        if !path.is_file() {
            continue;
        }
        match Nvml::builder().lib_path(path.as_os_str()).init() {
            Ok(nvml) => return Ok(nvml),
            Err(error) => {
                if matches!(error, NvmlError::NoPermission) {
                    permission_denied = true;
                }
                attempts.push(format!("{} 加载失败：{error}", path.display()));
            }
        }
    }

    let detail = attempts.join("；");
    if permission_denied {
        Err(TemperatureBackendError::PermissionDenied(format!(
            "NVML 无法访问 NVIDIA 驱动（{detail}）"
        )))
    } else {
        Err(TemperatureBackendError::DriverUnavailable(format!(
            "NVML 不可用（{detail}）"
        )))
    }
}

fn nvml_library_candidates() -> Vec<PathBuf> {
    let mut candidates = Vec::new();
    for variable in ["ProgramFiles", "ProgramW6432"] {
        if let Some(program_files) = std::env::var_os(variable) {
            candidates.push(
                PathBuf::from(program_files)
                    .join("NVIDIA Corporation")
                    .join("NVSMI")
                    .join("nvml.dll"),
            );
        }
    }
    if let Some(system_root) = std::env::var_os("SystemRoot") {
        candidates.push(PathBuf::from(system_root).join("System32").join("nvml.dll"));
    }
    candidates
}

/// 将 NVML 错误分类为后端统一错误，不丢失权限/超时/不支持语义。
pub(crate) fn map_nvml_error(error: NvmlError) -> TemperatureBackendError {
    match error {
        NvmlError::LibraryNotFound
        | NvmlError::FunctionNotFound
        | NvmlError::DriverNotLoaded
        | NvmlError::Uninitialized => {
            TemperatureBackendError::DriverUnavailable(format!("NVML：{error}"))
        }
        NvmlError::NoPermission => {
            TemperatureBackendError::PermissionDenied(format!("NVML：{error}"))
        }
        NvmlError::NotSupported => {
            TemperatureBackendError::UnsupportedHardware(format!("NVML：{error}"))
        }
        NvmlError::Timeout => TemperatureBackendError::Timeout {
            operation: "NVML 温度查询",
            timeout_ms: None,
        },
        NvmlError::GpuLost | NvmlError::ResetRequired => {
            TemperatureBackendError::DeviceNotFound(format!("NVML：{error}"))
        }
        other => TemperatureBackendError::InterfaceError(format!("NVML：{other}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct MockNvmlApi {
        count: Result<u32, TemperatureBackendError>,
        temperatures: Vec<Result<u32, TemperatureBackendError>>,
        count_calls: usize,
        temperature_calls: Vec<u32>,
    }

    impl MockNvmlApi {
        fn new(count: u32, temperatures: Vec<u32>) -> Self {
            Self {
                count: Ok(count),
                temperatures: temperatures.into_iter().map(Ok).collect(),
                count_calls: 0,
                temperature_calls: Vec::new(),
            }
        }
    }

    impl NvmlApi for MockNvmlApi {
        fn device_count(&mut self) -> Result<u32, TemperatureBackendError> {
            self.count_calls += 1;
            self.count.clone()
        }

        fn gpu_temperature(&mut self, device_index: u32) -> Result<u32, TemperatureBackendError> {
            self.temperature_calls.push(device_index);
            self.temperatures
                .get(device_index as usize)
                .cloned()
                .unwrap_or_else(|| {
                    Err(TemperatureBackendError::DeviceNotFound(format!(
                        "mock 没有设备 {device_index}"
                    )))
                })
        }
    }

    fn nvidia_target(name: &str) -> GpuTarget {
        GpuTarget {
            name: name.to_owned(),
            vendor: Some("NVIDIA Corporation".to_owned()),
        }
    }

    fn request_with(gpus: Vec<GpuTarget>) -> TemperatureRequest {
        TemperatureRequest::with_gpus(gpus)
    }

    #[test]
    fn reads_single_gpu_and_attaches_source() {
        let mut api = MockNvmlApi::new(1, vec![55]);
        let readings = read_with_api(&mut api, &request_with(vec![nvidia_target("RTX 3060")]))
            .expect("有效读数应成功");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].temperature_c, 55.0);
        assert_eq!(readings[0].source, TemperatureSource::Nvml);
        assert_eq!(readings[0].label, "GPU Core");
        assert!(readings[0].is_core_temperature);
        assert_eq!(
            readings[0].target,
            TemperatureTarget::Gpu {
                index: 0,
                name: "RTX 3060".to_owned()
            }
        );
        assert_eq!(api.count_calls, 1);
        assert_eq!(api.temperature_calls, vec![0]);
    }

    #[test]
    fn maps_nvidia_targets_to_device_ordinals_including_mixed_vendor_request() {
        let mut api = MockNvmlApi::new(2, vec![50, 61]);
        let request = request_with(vec![
            GpuTarget {
                name: "Radeon RX 580".to_owned(),
                vendor: Some("AMD".to_owned()),
            },
            nvidia_target("RTX A"),
            nvidia_target("RTX B"),
        ]);
        let readings = read_with_api(&mut api, &request).expect("应读取两张 NVIDIA GPU");
        assert_eq!(readings.len(), 2);
        assert!(matches!(
            readings[0].target,
            TemperatureTarget::Gpu { index: 1, .. }
        ));
        assert_eq!(readings[0].temperature_c, 50.0);
        assert!(matches!(
            readings[1].target,
            TemperatureTarget::Gpu { index: 2, .. }
        ));
        assert_eq!(readings[1].temperature_c, 61.0);
        assert_eq!(api.temperature_calls, vec![0, 1]);
    }

    #[test]
    fn zero_and_out_of_range_values_are_invalid_readings() {
        for raw in [0u32, 151, 400] {
            let mut api = MockNvmlApi::new(1, vec![raw]);
            let error = read_with_api(&mut api, &request_with(vec![nvidia_target("GT 710")]))
                .expect_err("无效读数必须报错");
            assert!(
                matches!(error, TemperatureBackendError::InvalidReading(_)),
                "raw={raw}, error={error:?}"
            );
            assert!(error.to_string().contains(&raw.to_string()));
        }
    }

    #[test]
    fn nvml_errors_are_propagated_with_explicit_classification() {
        let mut permission = MockNvmlApi::new(1, vec![55]);
        permission.temperatures = vec![Err(TemperatureBackendError::PermissionDenied(
            "mock 权限不足".to_owned(),
        ))];
        let error = read_with_api(&mut permission, &request_with(vec![nvidia_target("GPU")]))
            .expect_err("权限错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::PermissionDenied(_)
        ));

        let mut unavailable = MockNvmlApi::new(1, vec![55]);
        unavailable.count = Err(TemperatureBackendError::DriverUnavailable(
            "mock 驱动缺失".to_owned(),
        ));
        let error = read_with_api(&mut unavailable, &request_with(vec![nvidia_target("GPU")]))
            .expect_err("驱动错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::DriverUnavailable(_)
        ));

        let mut missing = MockNvmlApi::new(1, vec![55]);
        missing.temperatures = vec![Err(TemperatureBackendError::UnsupportedHardware(
            "no".to_owned(),
        ))];
        let error = read_with_api(&mut missing, &request_with(vec![nvidia_target("GPU")]))
            .expect_err("不支持错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::UnsupportedHardware(_)
        ));
    }

    #[test]
    fn no_devices_or_too_few_devices_returns_device_not_found() {
        let mut zero = MockNvmlApi::new(0, Vec::new());
        let error = read_with_api(&mut zero, &request_with(vec![nvidia_target("GPU")]))
            .expect_err("无设备应报错");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));

        let mut one = MockNvmlApi::new(1, vec![55]);
        let error = read_with_api(
            &mut one,
            &request_with(vec![nvidia_target("GPU 0"), nvidia_target("GPU 1")]),
        )
        .expect_err("设备不足应报错");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
    }

    #[test]
    fn request_without_nvidia_target_is_invalid_and_does_not_call_nvml() {
        let mut api = MockNvmlApi::new(1, vec![55]);
        let error = read_with_api(
            &mut api,
            &request_with(vec![GpuTarget {
                name: "Radeon".to_owned(),
                vendor: Some("AMD".to_owned()),
            }]),
        )
        .expect_err("无 NVIDIA 目标应报错");
        assert!(matches!(error, TemperatureBackendError::InvalidRequest(_)));
        assert_eq!(api.count_calls, 0);
    }

    #[test]
    fn nvml_error_mapping_preserves_categories() {
        assert!(matches!(
            map_nvml_error(NvmlError::LibraryNotFound),
            TemperatureBackendError::DriverUnavailable(_)
        ));
        assert!(matches!(
            map_nvml_error(NvmlError::DriverNotLoaded),
            TemperatureBackendError::DriverUnavailable(_)
        ));
        assert!(matches!(
            map_nvml_error(NvmlError::NoPermission),
            TemperatureBackendError::PermissionDenied(_)
        ));
        assert!(matches!(
            map_nvml_error(NvmlError::NotSupported),
            TemperatureBackendError::UnsupportedHardware(_)
        ));
        match map_nvml_error(NvmlError::Timeout) {
            TemperatureBackendError::Timeout { timeout_ms, .. } => assert!(timeout_ms.is_none()),
            other => panic!("期望 Timeout，实际 {other:?}"),
        }
        assert!(matches!(
            map_nvml_error(NvmlError::GpuLost),
            TemperatureBackendError::DeviceNotFound(_)
        ));
        assert!(matches!(
            map_nvml_error(NvmlError::Unknown),
            TemperatureBackendError::InterfaceError(_)
        ));
    }

    #[test]
    fn backend_construction_is_inert() {
        let backend = NvmlTemperatureBackend::new();
        assert_eq!(backend.id(), "nvml");
        assert!(!backend.api.init_attempted);
        assert!(backend.api.nvml.is_none());
    }

    #[test]
    #[ignore = "需要本机 NVIDIA 驱动与 nvml.dll；默认测试不触碰真实硬件"]
    fn real_nvml_smoke() {
        let mut backend = NvmlTemperatureBackend::new();
        let request = request_with(vec![GpuTarget {
            name: "NVIDIA GPU".to_owned(),
            vendor: Some("NVIDIA".to_owned()),
        }]);
        match backend.read(&request) {
            Ok(readings) => {
                assert!(!readings.is_empty());
                for reading in readings {
                    assert!(reading.temperature_c > 0.0 && reading.temperature_c <= 150.0);
                    assert_eq!(reading.source, TemperatureSource::Nvml);
                }
            }
            Err(error) => {
                eprintln!("NVML 真实冒烟测试未取得温度（环境受限）：{error}");
            }
        }
    }
}
