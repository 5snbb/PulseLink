//! 独立温度采集后端（可选 Cargo features，默认全部关闭）。
//!
//! 本模块中的 7 类后端与默认快照采集完全隔离：默认 `cargo build`/`collect_snapshot()`
//! 不会编译或调用任何温度后端，因此不会加载 NVML 驱动 DLL、执行 `nvidia-smi`、查询 WMI
//! 或访问 PawnIO 设备。后端需要在开启对应 feature 后，由调用方显式创建并调用
//! [`TemperatureBackend::read`]；[`TemperatureBackendRunner`] 默认为空（运行时开关关闭），
//! 只有手动 `register` 后才会调用。
//!
//! | Feature | 后端 | 平台 | 前提 |
//! | --- | --- | --- | --- |
//! | `temperature-nvml` | [`NvmlTemperatureBackend`] | Windows | NVIDIA 驱动与 `nvml.dll` |
//! | `temperature-nvidia-smi` | [`NvidiaSmiTemperatureBackend`] | Windows | NVIDIA 驱动与 `nvidia-smi.exe` |
//! | `temperature-gpu-adl` | [`AdlGpuTemperatureBackend`] | Windows | AMD 驱动与 `atiadlxx.dll` |
//! | `temperature-wmi-gpu` | [`WmiGpuTemperatureBackend`] | Windows | 运行中的 LHM/OHM 并开放 WMI |
//! | `temperature-wmi-cpu` | [`WmiCpuTemperatureBackend`] | Windows | 运行中的 LHM/OHM 并开放 WMI |
//! | `temperature-pawnio` | [`PawnIoTemperatureBackend`] | Windows | PawnIO 签名驱动与官方模块二进制 |
//! | `temperature-acpi` | [`AcpiThermalZoneBackend`] | Windows | ACPI 热区 WMI（非核心温度参考） |

#[cfg(all(
    target_os = "windows",
    any(
        feature = "temperature-acpi",
        feature = "temperature-gpu-adl",
        feature = "temperature-nvidia-smi",
        feature = "temperature-nvml",
        feature = "temperature-pawnio",
        feature = "temperature-wmi-cpu",
        feature = "temperature-wmi-gpu"
    )
))]
mod util;

#[cfg(all(feature = "temperature-acpi", target_os = "windows"))]
mod acpi;
#[cfg(all(feature = "temperature-acpi", target_os = "windows"))]
pub use acpi::AcpiThermalZoneBackend;

#[cfg(all(feature = "temperature-gpu-adl", target_os = "windows"))]
mod adl;
#[cfg(all(feature = "temperature-gpu-adl", target_os = "windows"))]
pub use adl::AdlGpuTemperatureBackend;

#[cfg(all(feature = "temperature-nvidia-smi", target_os = "windows"))]
mod nvidia_smi;
#[cfg(all(feature = "temperature-nvidia-smi", target_os = "windows"))]
mod process;
#[cfg(all(feature = "temperature-nvidia-smi", target_os = "windows"))]
pub use nvidia_smi::NvidiaSmiTemperatureBackend;

#[cfg(all(feature = "temperature-nvml", target_os = "windows"))]
mod nvml;
#[cfg(all(feature = "temperature-nvml", target_os = "windows"))]
pub use nvml::NvmlTemperatureBackend;

#[cfg(all(feature = "temperature-pawnio", target_os = "windows"))]
mod pawnio;
#[cfg(all(feature = "temperature-pawnio", target_os = "windows"))]
pub use pawnio::PawnIoTemperatureBackend;

#[cfg(all(
    any(
        feature = "temperature-acpi",
        feature = "temperature-wmi-gpu",
        feature = "temperature-wmi-cpu"
    ),
    target_os = "windows"
))]
mod wmi_common;

#[cfg(all(
    any(feature = "temperature-wmi-gpu", feature = "temperature-wmi-cpu"),
    target_os = "windows"
))]
mod wmi_monitor;

#[cfg(all(feature = "temperature-wmi-gpu", target_os = "windows"))]
mod wmi_gpu;
#[cfg(all(feature = "temperature-wmi-gpu", target_os = "windows"))]
pub use wmi_gpu::WmiGpuTemperatureBackend;

#[cfg(all(feature = "temperature-wmi-cpu", target_os = "windows"))]
mod wmi_cpu;
#[cfg(all(feature = "temperature-wmi-cpu", target_os = "windows"))]
pub use wmi_cpu::WmiCpuTemperatureBackend;

use std::fmt;

use crate::hardware::types::TemperatureSource;

/// 温度后端的统一错误类型。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TemperatureBackendError {
    /// 当前平台不支持该后端（例如非 Windows 或非 x86_64 的 PawnIO）。
    UnsupportedPlatform(String),
    /// 当前硬件/驱动不支持该功能（例如传感器不受支持、Intel GPU 无 ADL）。
    UnsupportedHardware(String),
    /// 驱动或动态库缺失/未加载（NVML 库、PawnIO 设备、模块文件等）。
    DriverUnavailable(String),
    /// 外部监控服务未运行/未安装或其 WMI 命名空间/类不存在。
    ServiceNotRunning(String),
    /// 权限不足（NVML/WMI/PawnIO 设备访问被拒绝）。
    PermissionDenied(String),
    /// 外部命令或互斥锁等待超时；`timeout_ms` 为 `None` 表示底层未给出具体时长。
    Timeout {
        operation: &'static str,
        timeout_ms: Option<u64>,
    },
    /// 读数为 0°C、负数、越界或非有限值，按不可信处理。
    InvalidReading(String),
    /// 命令/接口输出无法解析或格式不符合预期。
    ParseError(String),
    /// 请求中没有该后端可处理的设备，或设备数量不匹配。
    DeviceNotFound(String),
    /// 调用请求不适用于该后端（例如 GPU 后端未提供 GPU 目标）。
    InvalidRequest(String),
    /// 其他接口/IO 错误。
    InterfaceError(String),
}

impl fmt::Display for TemperatureBackendError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedPlatform(detail) => write!(f, "当前平台不支持该温度后端：{detail}"),
            Self::UnsupportedHardware(detail) => write!(f, "当前硬件或驱动不支持：{detail}"),
            Self::DriverUnavailable(detail) => write!(f, "驱动或动态库不可用：{detail}"),
            Self::ServiceNotRunning(detail) => write!(f, "监控服务未运行或不可用：{detail}"),
            Self::PermissionDenied(detail) => write!(f, "权限不足：{detail}"),
            Self::Timeout {
                operation,
                timeout_ms,
            } => match timeout_ms {
                Some(milliseconds) => write!(f, "操作 `{operation}` 超时（{milliseconds} ms）"),
                None => write!(f, "操作 `{operation}` 超时"),
            },
            Self::InvalidReading(detail) => write!(f, "温度读数无效：{detail}"),
            Self::ParseError(detail) => write!(f, "温度输出解析失败：{detail}"),
            Self::DeviceNotFound(detail) => write!(f, "未找到可用设备：{detail}"),
            Self::InvalidRequest(detail) => write!(f, "温度请求无效：{detail}"),
            Self::InterfaceError(detail) => write!(f, "温度接口调用失败：{detail}"),
        }
    }
}

impl std::error::Error for TemperatureBackendError {}

/// GPU 目标描述（由调用方从快照或配置中提供，用于把 GPU 温度与具体设备对应）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GpuTarget {
    /// GPU 名称/型号（例如 `"NVIDIA GeForce RTX 3060"`）。
    pub name: String,
    /// GPU 厂商名称；可为空。
    pub vendor: Option<String>,
}

/// 一次手动温度采集请求。CPU 后端使用默认值；GPU 后端需要提供 `gpus`。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TemperatureRequest {
    /// GPU 目标列表，顺序与读数中的 `TemperatureTarget::Gpu::index` 对应。
    pub gpus: Vec<GpuTarget>,
}

impl TemperatureRequest {
    /// 创建仅包含 GPU 目标的请求。
    pub fn with_gpus(gpus: Vec<GpuTarget>) -> Self {
        Self { gpus }
    }
}

/// 读数对应的目标。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TemperatureTarget {
    /// CPU（含 Package/Core/热区等，具体由读数 `label` 与 `is_core_temperature` 说明）。
    Cpu,
    /// 请求 `gpus` 中的第 `index` 个 GPU。
    Gpu { index: usize, name: String },
}

/// 单个有效温度读数。
#[derive(Debug, Clone, PartialEq)]
pub struct TemperatureReading {
    /// 读数对应的目标。
    pub target: TemperatureTarget,
    /// 传感器或读数标签（例如 `"CPU Package"`、`"GPU Core"`、`"ACPI ThermalZone (TZ00_0)"`）。
    pub label: String,
    /// 摄氏度（°C），已校验位于 `(0, 150]` 并保留 1 位小数。
    pub temperature_c: f32,
    /// 数据来源。
    pub source: TemperatureSource,
    /// 是否为 CPU/GPU 内部核心/封装传感器读数。
    ///
    /// ACPI 热区为 `false`：它可能是主板/机箱热区参考值，不一定代表 CPU 核心温度。
    pub is_core_temperature: bool,
}

/// 温度后端统一接口。
pub trait TemperatureBackend {
    /// 后端稳定标识（例如 `"nvml"`、`"nvidia_smi"`、`"adl"`、`"wmi_gpu"`、`"wmi_cpu"`、`"pawnio"`、`"acpi"`）。
    fn id(&self) -> &'static str;

    /// 执行一次只读温度采集。
    ///
    /// 返回的每条读数都带有 [`TemperatureSource`]；失败返回明确的
    /// [`TemperatureBackendError`]，不会返回伪造的 0°C。
    fn read(
        &mut self,
        request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError>;
}

/// 手动调用单个后端的结果。
#[derive(Debug, Clone, PartialEq)]
pub struct BackendOutcome {
    /// 后端标识。
    pub backend_id: &'static str,
    /// 后端返回的读数或错误。
    pub result: Result<Vec<TemperatureReading>, TemperatureBackendError>,
}

/// 运行时后端容器（运行时开关）：默认为空，不会触发任何探测。
///
/// 调用方显式 `register` 后才会执行对应后端；默认快照采集从不创建或使用该容器。
#[derive(Default)]
pub struct TemperatureBackendRunner {
    backends: Vec<Box<dyn TemperatureBackend>>,
}

impl TemperatureBackendRunner {
    /// 创建一个包含 0 个后端的运行时容器（默认关闭）。
    pub fn new() -> Self {
        Self::default()
    }

    /// 是否未注册任何后端。
    pub fn is_empty(&self) -> bool {
        self.backends.is_empty()
    }

    /// 已注册的后端数量。
    pub fn len(&self) -> usize {
        self.backends.len()
    }

    /// 显式注册一个后端（运行时开关）。
    pub fn register(&mut self, backend: Box<dyn TemperatureBackend>) -> &mut Self {
        self.backends.push(backend);
        self
    }

    /// 依次调用已注册的后端；未注册任何后端时直接返回空列表，不做任何探测。
    pub fn read_all(&mut self, request: &TemperatureRequest) -> Vec<BackendOutcome> {
        self.backends
            .iter_mut()
            .map(|backend| BackendOutcome {
                backend_id: backend.id(),
                result: backend.read(request),
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct MockBackend {
        id: &'static str,
        result: Result<Vec<TemperatureReading>, TemperatureBackendError>,
    }

    impl TemperatureBackend for MockBackend {
        fn id(&self) -> &'static str {
            self.id
        }

        fn read(
            &mut self,
            _request: &TemperatureRequest,
        ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
            self.result.clone()
        }
    }

    #[test]
    fn default_runner_is_empty_and_does_not_probe() {
        let mut runner = TemperatureBackendRunner::new();
        assert!(runner.is_empty());
        assert_eq!(runner.len(), 0);
        let outcomes = runner.read_all(&TemperatureRequest::default());
        assert!(outcomes.is_empty());
    }

    #[test]
    fn runner_calls_only_explicitly_registered_backends_in_order() {
        let mut runner = TemperatureBackendRunner::new();
        runner.register(Box::new(MockBackend {
            id: "first",
            result: Ok(vec![TemperatureReading {
                target: TemperatureTarget::Cpu,
                label: "CPU Package".to_owned(),
                temperature_c: 55.0,
                source: TemperatureSource::LhmWmi,
                is_core_temperature: true,
            }]),
        }));
        runner.register(Box::new(MockBackend {
            id: "second",
            result: Err(TemperatureBackendError::PermissionDenied(
                "访问被拒绝".to_owned(),
            )),
        }));
        assert_eq!(runner.len(), 2);

        let outcomes = runner.read_all(&TemperatureRequest::default());
        assert_eq!(outcomes.len(), 2);
        assert_eq!(outcomes[0].backend_id, "first");
        assert!(outcomes[0].result.is_ok());
        assert_eq!(outcomes[1].backend_id, "second");
        assert_eq!(
            outcomes[1].result,
            Err(TemperatureBackendError::PermissionDenied(
                "访问被拒绝".to_owned()
            ))
        );
    }

    #[test]
    fn error_display_distinguishes_categories() {
        let timeout = TemperatureBackendError::Timeout {
            operation: "nvidia-smi",
            timeout_ms: Some(2000),
        };
        assert!(timeout.to_string().contains("超时"));
        assert!(timeout.to_string().contains("2000"));
        assert!(TemperatureBackendError::PermissionDenied("x".to_owned())
            .to_string()
            .contains("权限不足"));
        assert!(
            TemperatureBackendError::UnsupportedPlatform("linux".to_owned())
                .to_string()
                .contains("不支持")
        );
        assert!(TemperatureBackendError::ServiceNotRunning("x".to_owned())
            .to_string()
            .contains("未运行"));
    }
}
