//! AMD GPU ADL（`atiadlxx.dll`）薄 FFI 桥温度后端（独立、可选）。
//!
//! 动态加载 ADL 库并解析以下 ADL2 导出符号（官方 ADL SDK 的公开函数名与签名）：
//! - `ADL2_Main_Control_Create`
//! - `ADL2_Main_Control_Destroy`
//! - `ADL2_Adapter_NumberOfAdapters_Get`
//! - `ADL2_Overdrive5_Temperature_Get`
//!
//! 通过 `ADL2_Overdrive5_Temperature_Get(context, adapterIndex, thermalControllerIndex,
//! &ADLTemperature)` 依次探测热控制器索引 `0..8`，取第一个成功读数；`iTemperature`
//! 单位为毫摄氏度（millidegrees Celsius），换算为 °C 后同样经过 `(0, 150]` 校验。
//!
//! 仅处理 AMD GPU；Intel GPU 温度需使用 LHM/OHM WMI 后端。构造函数惰性，不加载 DLL；
//! 首次 `read` 才初始化并复用 ADL 上下文。适配器序号对应 ADL 枚举顺序（`0` 为第一个
//! ADL 适配器）。

use std::ffi::c_void;
use std::mem::size_of;
use std::ptr::null_mut;

use libloading::Library;

use super::util::{detect_gpu_vendor, valid_temperature, GpuVendor};
use super::{
    GpuTarget, TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};
use crate::hardware::types::TemperatureSource;

// 官方 ADL SDK 错误码（adl_defines.h）。
const ADL_OK: i32 = 0;
const ADL_ERR: i32 = -1;
const ADL_ERR_NOT_INIT: i32 = -2;
const ADL_ERR_INVALID_PARAM: i32 = -3;
const ADL_ERR_INVALID_PARAM_SIZE: i32 = -4;
const ADL_ERR_INVALID_ADL_IDX: i32 = -5;
const ADL_ERR_INVALID_CONTROLLER_IDX: i32 = -6;
const ADL_ERR_INVALID_DISPLAY_IDX: i32 = -7;
const ADL_ERR_NOT_SUPPORTED: i32 = -8;
const ADL_ERR_NULL_POINTER: i32 = -9;
const ADL_ERR_DISABLED_ADAPTER: i32 = -10;
const ADL_ERR_INVALID_CALLBACK: i32 = -11;
const ADL_ERR_RESOURCE_CONFLICT: i32 = -12;
const ADL_ERR_NO_XDISPLAY: i32 = -21;

// ADLThermalControllerInfo.iThermalDomain 中 GPU 域的常量，仅用于文档/语义对照；
// 当前实现通过索引探测温度控制器，不直接枚举该结构。
const MAX_THERMAL_CONTROLLERS_TO_PROBE: i32 = 8;

/// `ADLTemperature`（adl_structures.h）：`iSize` 必须为结构大小，`iTemperature` 为毫摄氏度。
#[repr(C)]
struct AdlTemperature {
    i_size: i32,
    i_temperature: i32,
}

type MainMallocCallback = unsafe extern "system" fn(size: i32) -> *mut c_void;
type MainControlCreateFn =
    unsafe extern "system" fn(MainMallocCallback, i32, *mut *mut c_void) -> i32;
type MainControlDestroyFn = unsafe extern "system" fn(*mut c_void) -> i32;
type AdapterCountGetFn = unsafe extern "system" fn(*mut c_void, *mut i32) -> i32;
type TemperatureGetFn =
    unsafe extern "system" fn(*mut c_void, i32, i32, *mut AdlTemperature) -> i32;

unsafe extern "system" fn adl_malloc_callback(size: i32) -> *mut c_void {
    if size <= 0 {
        null_mut()
    } else {
        // SAFETY: 按 ADL SDK 约定使用进程 CRT 分配；成功与否由返回指针表达。
        unsafe { libc::malloc(size as usize) }
    }
}

struct AdlContext {
    // 必须先声明 library，确保 `Drop` 中销毁上下文时动态库仍已加载。
    _library: Library,
    context: *mut c_void,
    destroy: MainControlDestroyFn,
    adapter_count: AdapterCountGetFn,
    temperature_get: TemperatureGetFn,
}

impl Drop for AdlContext {
    fn drop(&mut self) {
        if !self.context.is_null() {
            // SAFETY: context 由成功的 ADL2_Main_Control_Create 创建，且库仍已加载。
            unsafe {
                let _ = (self.destroy)(self.context);
            }
        }
    }
}

impl AdlContext {
    fn new() -> Result<Self, TemperatureBackendError> {
        let library = load_adl_library()?;

        // SAFETY: 符号类型与官方 ADL SDK 的 C 声明一致；仅在库存活期间调用函数指针。
        let create: MainControlCreateFn = unsafe {
            let symbol = library
                .get::<MainControlCreateFn>(b"ADL2_Main_Control_Create\0")
                .map_err(|error| symbol_error("ADL2_Main_Control_Create", error))?;
            *symbol
        };
        let destroy: MainControlDestroyFn = unsafe {
            let symbol = library
                .get::<MainControlDestroyFn>(b"ADL2_Main_Control_Destroy\0")
                .map_err(|error| symbol_error("ADL2_Main_Control_Destroy", error))?;
            *symbol
        };
        let adapter_count: AdapterCountGetFn = unsafe {
            let symbol = library
                .get::<AdapterCountGetFn>(b"ADL2_Adapter_NumberOfAdapters_Get\0")
                .map_err(|error| symbol_error("ADL2_Adapter_NumberOfAdapters_Get", error))?;
            *symbol
        };
        let temperature_get: TemperatureGetFn = unsafe {
            let symbol = library
                .get::<TemperatureGetFn>(b"ADL2_Overdrive5_Temperature_Get\0")
                .map_err(|error| symbol_error("ADL2_Overdrive5_Temperature_Get", error))?;
            *symbol
        };

        let mut context: *mut c_void = null_mut();
        // SAFETY: 传入的回调在进程生命周期内有效；context 指针有效且可写。
        let status = unsafe { create(adl_malloc_callback, 1, &mut context) };
        if status != ADL_OK {
            return Err(map_adl_error(status, "ADL2_Main_Control_Create"));
        }
        if context.is_null() {
            return Err(TemperatureBackendError::InterfaceError(
                "ADL2_Main_Control_Create 返回成功但上下文为空".to_owned(),
            ));
        }

        Ok(Self {
            _library: library,
            context,
            destroy,
            adapter_count,
            temperature_get,
        })
    }

    fn adapter_count(&self) -> Result<i32, TemperatureBackendError> {
        let mut count = 0_i32;
        // SAFETY: context 有效；&mut count 为有效可写指针。
        let status = unsafe { (self.adapter_count)(self.context, &mut count) };
        if status != ADL_OK {
            return Err(map_adl_error(status, "ADL2_Adapter_NumberOfAdapters_Get"));
        }
        if count < 0 {
            return Err(TemperatureBackendError::InterfaceError(format!(
                "ADL 返回负数适配器数量 {count}"
            )));
        }
        Ok(count)
    }

    fn temperature_millidegrees(&self, adapter_index: i32) -> Result<i32, TemperatureBackendError> {
        let mut saw_not_supported = false;
        let mut first_error: Option<TemperatureBackendError> = None;
        for thermal_controller_index in 0..MAX_THERMAL_CONTROLLERS_TO_PROBE {
            let mut temperature = AdlTemperature {
                i_size: size_of::<AdlTemperature>() as i32,
                i_temperature: 0,
            };
            // SAFETY: context 有效；temperature 结构已设置 iSize；索引在 ADL 约定范围内。
            let status = unsafe {
                (self.temperature_get)(
                    self.context,
                    adapter_index,
                    thermal_controller_index,
                    &mut temperature,
                )
            };
            match status {
                ADL_OK => return Ok(temperature.i_temperature),
                ADL_ERR_NOT_SUPPORTED => {
                    saw_not_supported = true;
                    if first_error.is_none() {
                        first_error =
                            Some(map_adl_error(status, "ADL2_Overdrive5_Temperature_Get"));
                    }
                }
                other => {
                    if first_error.is_none() {
                        first_error = Some(map_adl_error(other, "ADL2_Overdrive5_Temperature_Get"));
                    }
                }
            }
        }
        if saw_not_supported {
            Err(TemperatureBackendError::UnsupportedHardware(format!(
                "ADL 对适配器 {adapter_index} 报告温度不受支持"
            )))
        } else {
            match first_error {
                Some(error) => Err(error),
                None => Err(TemperatureBackendError::DeviceNotFound(format!(
                    "ADL 未找到适配器 {adapter_index} 的温度控制器"
                ))),
            }
        }
    }
}

struct RealAdlApi {
    context: Option<AdlContext>,
    init_attempted: bool,
    init_error: Option<TemperatureBackendError>,
}

impl RealAdlApi {
    fn new() -> Self {
        // 构造函数保持惰性：不加载 atiadlxx.dll。
        Self {
            context: None,
            init_attempted: false,
            init_error: None,
        }
    }

    fn ensure_context(&mut self) -> Result<&AdlContext, TemperatureBackendError> {
        if !self.init_attempted {
            self.init_attempted = true;
            match AdlContext::new() {
                Ok(context) => self.context = Some(context),
                Err(error) => self.init_error = Some(error),
            }
        }
        match (&self.context, &self.init_error) {
            (Some(context), _) => Ok(context),
            (None, Some(error)) => Err(error.clone()),
            (None, None) => Err(TemperatureBackendError::DriverUnavailable(
                "ADL 初始化状态未知".to_owned(),
            )),
        }
    }
}

/// ADL 访问抽象，便于 mock 测试错误分类与无效读数。
trait AdlApi {
    fn adapter_count(&mut self) -> Result<i32, TemperatureBackendError>;
    fn adapter_temperature_millidegrees(
        &mut self,
        adapter_index: i32,
    ) -> Result<i32, TemperatureBackendError>;
}

impl AdlApi for RealAdlApi {
    fn adapter_count(&mut self) -> Result<i32, TemperatureBackendError> {
        let context = self.ensure_context()?;
        context.adapter_count()
    }

    fn adapter_temperature_millidegrees(
        &mut self,
        adapter_index: i32,
    ) -> Result<i32, TemperatureBackendError> {
        let context = self.ensure_context()?;
        context.temperature_millidegrees(adapter_index)
    }
}

/// AMD GPU ADL 温度后端。
pub struct AdlGpuTemperatureBackend {
    api: RealAdlApi,
}

impl AdlGpuTemperatureBackend {
    /// 创建后端；构造函数不加载 `atiadlxx.dll`，首次 `read` 时才初始化。
    pub fn new() -> Self {
        Self {
            api: RealAdlApi::new(),
        }
    }
}

impl Default for AdlGpuTemperatureBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for AdlGpuTemperatureBackend {
    fn id(&self) -> &'static str {
        "adl"
    }

    fn read(
        &mut self,
        request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
        read_with_api(&mut self.api, request)
    }
}

fn read_with_api(
    api: &mut dyn AdlApi,
    request: &TemperatureRequest,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    let amd_targets: Vec<(usize, &GpuTarget)> = request
        .gpus
        .iter()
        .enumerate()
        .filter(|(_, target)| {
            detect_gpu_vendor(&target.name, target.vendor.as_deref()) == GpuVendor::Amd
        })
        .collect();
    if amd_targets.is_empty() {
        let has_intel = request.gpus.iter().any(|target| {
            detect_gpu_vendor(&target.name, target.vendor.as_deref()) == GpuVendor::Intel
        });
        if has_intel {
            return Err(TemperatureBackendError::UnsupportedHardware(
                "ADL 仅支持 AMD GPU；Intel GPU 温度请使用 LHM/OHM WMI 后端".to_owned(),
            ));
        }
        return Err(TemperatureBackendError::InvalidRequest(
            "请求中不包含 AMD GPU 目标".to_owned(),
        ));
    }

    let adapter_count = api.adapter_count()?;
    if adapter_count == 0 {
        return Err(TemperatureBackendError::DeviceNotFound(
            "ADL 未报告任何 AMD 适配器".to_owned(),
        ));
    }

    let mut readings = Vec::with_capacity(amd_targets.len());
    for (ordinal, (index, target)) in amd_targets.iter().enumerate() {
        if ordinal as i32 >= adapter_count {
            return Err(TemperatureBackendError::DeviceNotFound(format!(
                "ADL 适配器数量 {adapter_count} 少于请求的 AMD GPU 序号 {ordinal}（`{}`）",
                target.name
            )));
        }
        let raw_millidegrees = api.adapter_temperature_millidegrees(ordinal as i32)?;
        let raw_celsius = raw_millidegrees as f32 / 1000.0;
        let Some(temperature_c) = valid_temperature(raw_celsius) else {
            return Err(TemperatureBackendError::InvalidReading(format!(
                "ADL 对适配器 {ordinal}（`{}`）返回无效温度 {raw_millidegrees} 毫摄氏度（{raw_celsius}°C，0°C/越界或传感器不支持）",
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
            source: TemperatureSource::Adl,
            is_core_temperature: true,
        });
    }
    Ok(readings)
}

fn load_adl_library() -> Result<Library, TemperatureBackendError> {
    // x64 进程使用 atiadlxx.dll，x86 进程使用 atiadlxy.dll；按顺序尝试。
    let mut attempts = Vec::new();
    for name in ["atiadlxx.dll", "atiadlxy.dll"] {
        // SAFETY: 仅加载系统/AMD 驱动目录中的同名动态库，不执行构造代码之外的操作。
        match unsafe { Library::new(name) } {
            Ok(library) => return Ok(library),
            Err(error) => attempts.push(format!("{name}：{error}")),
        }
    }
    Err(TemperatureBackendError::DriverUnavailable(format!(
        "ADL 动态库不可用（{}）",
        attempts.join("；")
    )))
}

fn symbol_error(symbol: &str, error: libloading::Error) -> TemperatureBackendError {
    TemperatureBackendError::DriverUnavailable(format!("ADL 动态库缺少导出符号 {symbol}：{error}"))
}

/// 将 ADL 错误码映射为后端统一错误。
pub(crate) fn map_adl_error(status: i32, operation: &str) -> TemperatureBackendError {
    match status {
        ADL_OK => {
            TemperatureBackendError::InterfaceError(format!("{operation}：不应将 ADL_OK 视为错误"))
        }
        ADL_ERR_NOT_INIT => TemperatureBackendError::DriverUnavailable(format!(
            "{operation}：ADL 未初始化（错误码 {status}）"
        )),
        ADL_ERR_NOT_SUPPORTED => TemperatureBackendError::UnsupportedHardware(format!(
            "{operation}：ADL 不支持该操作（错误码 {status}）"
        )),
        ADL_ERR_INVALID_ADL_IDX
        | ADL_ERR_INVALID_CONTROLLER_IDX
        | ADL_ERR_INVALID_DISPLAY_IDX
        | ADL_ERR_DISABLED_ADAPTER => TemperatureBackendError::DeviceNotFound(format!(
            "{operation}：ADL 适配器或控制器索引无效/已禁用（错误码 {status}）"
        )),
        ADL_ERR_NO_XDISPLAY => TemperatureBackendError::DriverUnavailable(format!(
            "{operation}：ADL 无法访问显示服务（错误码 {status}）"
        )),
        ADL_ERR
        | ADL_ERR_INVALID_PARAM
        | ADL_ERR_INVALID_PARAM_SIZE
        | ADL_ERR_NULL_POINTER
        | ADL_ERR_INVALID_CALLBACK
        | ADL_ERR_RESOURCE_CONFLICT => {
            TemperatureBackendError::InterfaceError(format!("{operation}：ADL 错误码 {status}"))
        }
        other => {
            TemperatureBackendError::InterfaceError(format!("{operation}：未知 ADL 错误码 {other}"))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct MockAdlApi {
        count: Result<i32, TemperatureBackendError>,
        temperatures: Vec<Result<i32, TemperatureBackendError>>,
        count_calls: usize,
        temperature_calls: Vec<i32>,
    }

    impl MockAdlApi {
        fn new(count: i32, millidegrees: Vec<i32>) -> Self {
            Self {
                count: Ok(count),
                temperatures: millidegrees.into_iter().map(Ok).collect(),
                count_calls: 0,
                temperature_calls: Vec::new(),
            }
        }
    }

    impl AdlApi for MockAdlApi {
        fn adapter_count(&mut self) -> Result<i32, TemperatureBackendError> {
            self.count_calls += 1;
            self.count.clone()
        }

        fn adapter_temperature_millidegrees(
            &mut self,
            adapter_index: i32,
        ) -> Result<i32, TemperatureBackendError> {
            self.temperature_calls.push(adapter_index);
            let index = usize::try_from(adapter_index).unwrap_or(usize::MAX);
            self.temperatures.get(index).cloned().unwrap_or_else(|| {
                Err(TemperatureBackendError::DeviceNotFound(format!(
                    "mock 没有适配器 {adapter_index}"
                )))
            })
        }
    }

    fn amd_target(name: &str) -> GpuTarget {
        GpuTarget {
            name: name.to_owned(),
            vendor: Some("Advanced Micro Devices, Inc.".to_owned()),
        }
    }

    fn request_with(gpus: Vec<GpuTarget>) -> TemperatureRequest {
        TemperatureRequest::with_gpus(gpus)
    }

    #[test]
    fn converts_millidegrees_to_celsius_and_attaches_source() {
        let mut api = MockAdlApi::new(1, vec![55_500]);
        let readings = read_with_api(&mut api, &request_with(vec![amd_target("Radeon RX 580")]))
            .expect("有效读数应成功");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].temperature_c, 55.5);
        assert_eq!(readings[0].source, TemperatureSource::Adl);
        assert_eq!(readings[0].label, "GPU Core");
        assert!(readings[0].is_core_temperature);
        assert_eq!(
            readings[0].target,
            TemperatureTarget::Gpu {
                index: 0,
                name: "Radeon RX 580".to_owned()
            }
        );
        assert_eq!(api.temperature_calls, vec![0]);
    }

    #[test]
    fn maps_mixed_vendor_requests_by_original_gpu_index() {
        let mut api = MockAdlApi::new(2, vec![48_000, 63_500]);
        let request = request_with(vec![
            GpuTarget {
                name: "Intel UHD".to_owned(),
                vendor: Some("Intel".to_owned()),
            },
            amd_target("AMD A"),
            amd_target("AMD B"),
        ]);
        let readings = read_with_api(&mut api, &request).expect("应读取两张 AMD GPU");
        assert_eq!(readings.len(), 2);
        assert!(matches!(
            readings[0].target,
            TemperatureTarget::Gpu { index: 1, .. }
        ));
        assert_eq!(readings[0].temperature_c, 48.0);
        assert!(matches!(
            readings[1].target,
            TemperatureTarget::Gpu { index: 2, .. }
        ));
        assert_eq!(readings[1].temperature_c, 63.5);
        assert_eq!(api.temperature_calls, vec![0, 1]);
    }

    #[test]
    fn zero_negative_and_out_of_range_values_are_invalid_readings() {
        for raw in [0_i32, -1_000, 150_001, 999_000] {
            let mut api = MockAdlApi::new(1, vec![raw]);
            let error = read_with_api(&mut api, &request_with(vec![amd_target("RX 580")]))
                .expect_err("无效读数必须报错");
            assert!(
                matches!(error, TemperatureBackendError::InvalidReading(_)),
                "raw={raw}, error={error:?}"
            );
        }
    }

    #[test]
    fn unsupported_permission_and_unavailable_errors_are_propagated() {
        let mut unsupported = MockAdlApi::new(1, vec![0]);
        unsupported.temperatures = vec![Err(TemperatureBackendError::UnsupportedHardware(
            "mock ADL 不支持".to_owned(),
        ))];
        let error = read_with_api(&mut unsupported, &request_with(vec![amd_target("RX 580")]))
            .expect_err("不支持错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::UnsupportedHardware(_)
        ));

        let mut permission = MockAdlApi::new(1, vec![50_000]);
        permission.temperatures = vec![Err(TemperatureBackendError::PermissionDenied(
            "mock 权限不足".to_owned(),
        ))];
        let error = read_with_api(&mut permission, &request_with(vec![amd_target("RX 580")]))
            .expect_err("权限错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::PermissionDenied(_)
        ));

        let mut timeout = MockAdlApi::new(1, vec![50_000]);
        timeout.temperatures = vec![Err(TemperatureBackendError::Timeout {
            operation: "mock ADL 查询",
            timeout_ms: Some(1000),
        })];
        let error = read_with_api(&mut timeout, &request_with(vec![amd_target("RX 580")]))
            .expect_err("超时错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::Timeout {
                timeout_ms: Some(1000),
                ..
            }
        ));

        let mut unavailable = MockAdlApi::new(1, vec![50_000]);
        unavailable.count = Err(TemperatureBackendError::DriverUnavailable(
            "mock ADL DLL 缺失".to_owned(),
        ));
        let error = read_with_api(&mut unavailable, &request_with(vec![amd_target("RX 580")]))
            .expect_err("驱动错误应传播");
        assert!(matches!(
            error,
            TemperatureBackendError::DriverUnavailable(_)
        ));
    }

    #[test]
    fn no_adapters_or_too_few_adapters_returns_device_not_found() {
        let mut zero = MockAdlApi::new(0, Vec::new());
        let error = read_with_api(&mut zero, &request_with(vec![amd_target("RX 580")]))
            .expect_err("无适配器应报错");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));

        let mut one = MockAdlApi::new(1, vec![50_000]);
        let error = read_with_api(
            &mut one,
            &request_with(vec![amd_target("RX 580"), amd_target("RX 6800")]),
        )
        .expect_err("适配器不足应报错");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
    }

    #[test]
    fn intel_only_request_is_unsupported_without_loading_adl() {
        let mut api = MockAdlApi::new(1, vec![50_000]);
        let error = read_with_api(
            &mut api,
            &request_with(vec![GpuTarget {
                name: "Intel UHD Graphics".to_owned(),
                vendor: Some("Intel".to_owned()),
            }]),
        )
        .expect_err("Intel GPU 不支持 ADL");
        assert!(matches!(
            error,
            TemperatureBackendError::UnsupportedHardware(_)
        ));
        assert!(error.to_string().contains("LHM/OHM"));
        assert_eq!(api.count_calls, 0);
    }

    #[test]
    fn request_without_amd_or_intel_target_is_invalid() {
        let mut api = MockAdlApi::new(1, vec![50_000]);
        let error = read_with_api(
            &mut api,
            &request_with(vec![GpuTarget {
                name: "Virtual GPU".to_owned(),
                vendor: Some("Other".to_owned()),
            }]),
        )
        .expect_err("无 AMD 目标应报错");
        assert!(matches!(error, TemperatureBackendError::InvalidRequest(_)));
        assert_eq!(api.count_calls, 0);
    }

    #[test]
    fn adl_error_codes_map_to_explicit_categories() {
        assert!(matches!(
            map_adl_error(ADL_ERR_NOT_INIT, "test"),
            TemperatureBackendError::DriverUnavailable(_)
        ));
        assert!(matches!(
            map_adl_error(ADL_ERR_NOT_SUPPORTED, "test"),
            TemperatureBackendError::UnsupportedHardware(_)
        ));
        assert!(matches!(
            map_adl_error(ADL_ERR_INVALID_ADL_IDX, "test"),
            TemperatureBackendError::DeviceNotFound(_)
        ));
        assert!(matches!(
            map_adl_error(ADL_ERR_INVALID_CONTROLLER_IDX, "test"),
            TemperatureBackendError::DeviceNotFound(_)
        ));
        assert!(matches!(
            map_adl_error(ADL_ERR_DISABLED_ADAPTER, "test"),
            TemperatureBackendError::DeviceNotFound(_)
        ));
        assert!(matches!(
            map_adl_error(ADL_ERR_NO_XDISPLAY, "test"),
            TemperatureBackendError::DriverUnavailable(_)
        ));
        assert!(matches!(
            map_adl_error(ADL_ERR, "test"),
            TemperatureBackendError::InterfaceError(_)
        ));
        assert!(matches!(
            map_adl_error(-999, "test"),
            TemperatureBackendError::InterfaceError(_)
        ));
        let message =
            map_adl_error(ADL_ERR_NOT_SUPPORTED, "ADL2_Overdrive5_Temperature_Get").to_string();
        assert!(message.contains("-8"));
    }

    #[test]
    fn backend_construction_is_inert() {
        let backend = AdlGpuTemperatureBackend::new();
        assert_eq!(backend.id(), "adl");
        assert!(!backend.api.init_attempted);
        assert!(backend.api.context.is_none());
    }

    #[test]
    #[ignore = "需要本机 AMD 驱动与 atiadlxx.dll；默认测试不触碰真实硬件"]
    fn real_adl_smoke() {
        let mut backend = AdlGpuTemperatureBackend::new();
        let request = request_with(vec![GpuTarget {
            name: "AMD Radeon GPU".to_owned(),
            vendor: Some("AMD".to_owned()),
        }]);
        match backend.read(&request) {
            Ok(readings) => {
                assert!(!readings.is_empty());
                for reading in readings {
                    assert!(reading.temperature_c > 0.0 && reading.temperature_c <= 150.0);
                    assert_eq!(reading.source, TemperatureSource::Adl);
                }
            }
            Err(error) => {
                eprintln!("ADL 真实冒烟测试未取得温度（环境受限）：{error}");
            }
        }
    }
}
