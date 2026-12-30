//! NVIDIA `nvidia-smi` 温度后端（独立、可选）。
//!
//! - 仅调用固定参数的只读命令：`nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader`；
//! - 隐藏窗口、2 秒超时、进程级 5 秒最小调用间隔（窗口内复用缓存）；
//! - 多卡时每行对应一张 NVIDIA GPU，按请求中 NVIDIA GPU 的顺序配对；
//! - `0°C`、越界、`[N/A]`、`[Not Supported]`、垃圾输出均按明确错误返回，绝不当成真实温度。

use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

use super::process::{run_command_with_timeout, CommandError, CommandOutput};
use super::util::{detect_gpu_vendor, valid_temperature, GpuVendor};
use super::{
    GpuTarget, TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};
use crate::hardware::types::TemperatureSource;

pub(crate) const SMI_TIMEOUT: Duration = Duration::from_secs(2);
pub(crate) const SMI_MIN_INTERVAL: Duration = Duration::from_secs(5);
const SMI_ARGS: [&str; 2] = ["--query-gpu=temperature.gpu", "--format=csv,noheader"];

/// 单行 `nvidia-smi` 输出解析结果。
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum SmiLine {
    /// 有效的摄氏度读数。
    Valid(f32),
    /// 数值可解析但为 0°C、负数或越界，属于不可信读数。
    ZeroOrOutOfRange(f32),
    /// 明确的不支持标记（`[N/A]`、`[Not Supported]` 等）。
    Unsupported(String),
    /// 无法解析的文本。
    Unparseable(String),
}

/// 可注入的 `nvidia-smi` 执行器（单元测试使用 mock）。
trait SmiRunner {
    fn run(
        &mut self,
        program: &Path,
        args: &[&str],
        timeout: Duration,
    ) -> Result<CommandOutput, CommandError>;
}

struct RealSmiRunner;

impl SmiRunner for RealSmiRunner {
    fn run(
        &mut self,
        program: &Path,
        args: &[&str],
        timeout: Duration,
    ) -> Result<CommandOutput, CommandError> {
        run_command_with_timeout(program.as_os_str(), args, timeout)
    }
}

/// 进程级 `nvidia-smi` 缓存，使每次新建后端实例时也能遵守 5 秒最小调用间隔。
#[derive(Default)]
struct GlobalSmiCache {
    last_attempt: Option<Instant>,
    cache: Option<Result<Vec<SmiLine>, TemperatureBackendError>>,
}

static GLOBAL_SMI_CACHE: LazyLock<Mutex<GlobalSmiCache>> =
    LazyLock::new(|| Mutex::new(GlobalSmiCache::default()));

/// `nvidia-smi` 温度回退后端。
pub struct NvidiaSmiTemperatureBackend {
    runner: Box<dyn SmiRunner>,
    program: PathBuf,
    timeout: Duration,
    min_interval: Duration,
    use_global_cache: bool,
    last_attempt: Option<Instant>,
    cache: Option<Result<Vec<SmiLine>, TemperatureBackendError>>,
}

impl NvidiaSmiTemperatureBackend {
    /// 创建后端；构造函数不执行任何命令，首次 `read` 时才调用 `nvidia-smi`。
    pub fn new() -> Self {
        Self {
            runner: Box::new(RealSmiRunner),
            program: resolve_nvidia_smi_program(),
            timeout: SMI_TIMEOUT,
            min_interval: SMI_MIN_INTERVAL,
            use_global_cache: true,
            last_attempt: None,
            cache: None,
        }
    }

    #[cfg(test)]
    fn with_runner(
        runner: Box<dyn SmiRunner>,
        program: PathBuf,
        timeout: Duration,
        min_interval: Duration,
    ) -> Self {
        Self {
            runner,
            program,
            timeout,
            min_interval,
            // 单元测试使用 mock 执行器，不共享进程级真实命令缓存。
            use_global_cache: false,
            last_attempt: None,
            cache: None,
        }
    }

    fn read_lines(&mut self) -> Result<Vec<SmiLine>, TemperatureBackendError> {
        if self.use_global_cache {
            let mut global = match GLOBAL_SMI_CACHE.lock() {
                Ok(guard) => guard,
                Err(poisoned) => poisoned.into_inner(),
            };
            let now = Instant::now();
            if let Some(last) = global.last_attempt {
                if now.saturating_duration_since(last) < self.min_interval {
                    if let Some(cached) = &global.cache {
                        return cached.clone();
                    }
                }
            }
            let result = self.query_lines();
            global.last_attempt = Some(now);
            global.cache = Some(result.clone());
            return result;
        }

        let now = Instant::now();
        if let Some(last) = self.last_attempt {
            if now.saturating_duration_since(last) < self.min_interval {
                if let Some(cached) = &self.cache {
                    return cached.clone();
                }
            }
        }

        let result = self.query_lines();
        self.last_attempt = Some(now);
        self.cache = Some(result.clone());
        result
    }

    fn query_lines(&mut self) -> Result<Vec<SmiLine>, TemperatureBackendError> {
        let output = self
            .runner
            .run(&self.program, &SMI_ARGS, self.timeout)
            .map_err(|error| map_command_error(&self.program, error))?;

        if output.code != Some(0) {
            return Err(map_exit_failure(
                output.code,
                &output.stderr,
                &output.stdout,
            ));
        }

        let lines = parse_smi_output(&output.stdout);
        if lines.is_empty() {
            return Err(TemperatureBackendError::ParseError(
                "nvidia-smi 未输出任何温度行".to_owned(),
            ));
        }
        Ok(lines)
    }
}

impl Default for NvidiaSmiTemperatureBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for NvidiaSmiTemperatureBackend {
    fn id(&self) -> &'static str {
        "nvidia_smi"
    }

    fn read(
        &mut self,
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

        let lines = self.read_lines()?;
        let mut readings = Vec::with_capacity(nvidia_targets.len());
        for (ordinal, (index, target)) in nvidia_targets.iter().enumerate() {
            let Some(line) = lines.get(ordinal) else {
                return Err(TemperatureBackendError::DeviceNotFound(format!(
                    "nvidia-smi 仅返回 {} 行温度，少于请求的 NVIDIA GPU 序号 {ordinal}（`{}`）",
                    lines.len(),
                    target.name
                )));
            };
            let temperature_c = match line {
                SmiLine::Valid(value) => *value,
                SmiLine::ZeroOrOutOfRange(raw) => {
                    return Err(TemperatureBackendError::InvalidReading(format!(
                        "nvidia-smi 对第 {ordinal} 张 NVIDIA GPU（`{}`）返回无效温度 {raw}°C（0°C/越界，驱动或传感器不支持）",
                        target.name
                    )));
                }
                SmiLine::Unsupported(raw) => {
                    return Err(TemperatureBackendError::UnsupportedHardware(format!(
                        "nvidia-smi 报告第 {ordinal} 张 NVIDIA GPU（`{}`）温度不受支持：{raw}",
                        target.name
                    )));
                }
                SmiLine::Unparseable(raw) => {
                    return Err(TemperatureBackendError::ParseError(format!(
                        "nvidia-smi 第 {ordinal} 行无法解析为温度：{raw}"
                    )));
                }
            };
            readings.push(TemperatureReading {
                target: TemperatureTarget::Gpu {
                    index: *index,
                    name: target.name.clone(),
                },
                label: "GPU Core".to_owned(),
                temperature_c,
                source: TemperatureSource::NvidiaSmi,
                is_core_temperature: true,
            });
        }
        Ok(readings)
    }
}

/// 解析 `nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader` 的多行输出。
pub(crate) fn parse_smi_output(stdout: &str) -> Vec<SmiLine> {
    stdout
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(parse_smi_line)
        .collect()
}

fn parse_smi_line(line: &str) -> SmiLine {
    let field = line.split(',').next().unwrap_or("").trim();
    match field.parse::<f32>() {
        Ok(value) => match valid_temperature(value) {
            Some(temperature) => SmiLine::Valid(temperature),
            None => SmiLine::ZeroOrOutOfRange(value),
        },
        Err(_) => {
            let lower = field.to_ascii_lowercase();
            if lower.contains("n/a")
                || lower.contains("not supported")
                || lower.contains("unsupported")
            {
                SmiLine::Unsupported(field.to_owned())
            } else {
                SmiLine::Unparseable(field.to_owned())
            }
        }
    }
}

fn map_command_error(program: &Path, error: CommandError) -> TemperatureBackendError {
    match error {
        CommandError::Timeout { timeout } => TemperatureBackendError::Timeout {
            operation: "nvidia-smi temperature query",
            timeout_ms: Some(timeout.as_millis() as u64),
        },
        CommandError::Spawn { message } => {
            if program == Path::new("nvidia-smi") {
                TemperatureBackendError::DriverUnavailable(format!(
                    "未找到可执行的 nvidia-smi（NVIDIA 驱动可能未安装或不在 PATH）：{message}"
                ))
            } else {
                TemperatureBackendError::DriverUnavailable(format!(
                    "无法启动 {}：{message}",
                    program.display()
                ))
            }
        }
        CommandError::Io { message } => TemperatureBackendError::InterfaceError(format!(
            "调用 nvidia-smi 发生 IO 错误：{message}"
        )),
    }
}

fn map_exit_failure(code: Option<i32>, stderr: &str, stdout: &str) -> TemperatureBackendError {
    let detail = first_non_empty_line(stderr)
        .or_else(|| first_non_empty_line(stdout))
        .unwrap_or_else(|| "无错误输出".to_owned());
    let lower = detail.to_ascii_lowercase();
    let Some(code) = code else {
        return TemperatureBackendError::InterfaceError(format!("nvidia-smi 被异常终止：{detail}"));
    };
    if lower.contains("permission")
        || lower.contains("access is denied")
        || lower.contains("access denied")
        || lower.contains("not permitted")
    {
        return TemperatureBackendError::PermissionDenied(format!(
            "nvidia-smi 退出码 {code}（权限不足）：{detail}"
        ));
    }
    if lower.contains("couldn't communicate with the nvidia driver")
        || lower.contains("driver not loaded")
        || lower.contains("nvidia driver is not loaded")
    {
        return TemperatureBackendError::DriverUnavailable(format!(
            "nvidia-smi 退出码 {code}（NVIDIA 驱动未加载）：{detail}"
        ));
    }
    TemperatureBackendError::InterfaceError(format!("nvidia-smi 退出码 {code}：{detail}"))
}

fn first_non_empty_line(text: &str) -> Option<String> {
    text.lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(str::to_owned)
}

/// 查找 `nvidia-smi`：优先常见安装位置，否则回退 PATH 中的 `nvidia-smi`。
fn resolve_nvidia_smi_program() -> PathBuf {
    let mut candidates = Vec::new();
    if let Some(program_files) = std::env::var_os("ProgramFiles") {
        candidates.push(
            PathBuf::from(program_files)
                .join("NVIDIA Corporation")
                .join("NVSMI")
                .join("nvidia-smi.exe"),
        );
    }
    if let Some(system_root) = std::env::var_os("SystemRoot") {
        candidates.push(
            PathBuf::from(system_root)
                .join("System32")
                .join("nvidia-smi.exe"),
        );
    }
    for candidate in candidates {
        if candidate.is_file() {
            return candidate;
        }
    }
    PathBuf::from("nvidia-smi")
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;
    use std::collections::VecDeque;
    use std::rc::Rc;

    use super::*;

    type Calls = Rc<Cell<usize>>;
    type ArgsLog = Rc<std::cell::RefCell<Vec<String>>>;

    struct MockRunner {
        responses: VecDeque<Result<CommandOutput, CommandError>>,
        calls: Calls,
        last_args: ArgsLog,
    }

    impl MockRunner {
        fn new(
            responses: Vec<Result<CommandOutput, CommandError>>,
            calls: Calls,
            last_args: ArgsLog,
        ) -> Self {
            Self {
                responses: VecDeque::from(responses),
                calls,
                last_args,
            }
        }
    }

    impl SmiRunner for MockRunner {
        fn run(
            &mut self,
            _program: &Path,
            args: &[&str],
            _timeout: Duration,
        ) -> Result<CommandOutput, CommandError> {
            self.calls.set(self.calls.get() + 1);
            *self.last_args.borrow_mut() = args.iter().map(|arg| (*arg).to_owned()).collect();
            self.responses.pop_front().unwrap_or_else(|| {
                Err(CommandError::Io {
                    message: "no mock response".to_owned(),
                })
            })
        }
    }

    fn nvidia_target(name: &str) -> GpuTarget {
        GpuTarget {
            name: name.to_owned(),
            vendor: Some("NVIDIA Corporation".to_owned()),
        }
    }

    fn output(code: Option<i32>, stdout: &str, stderr: &str) -> CommandOutput {
        CommandOutput {
            code,
            stdout: stdout.to_owned(),
            stderr: stderr.to_owned(),
        }
    }

    fn backend_with(
        response: Result<CommandOutput, CommandError>,
        min_interval: Duration,
    ) -> (NvidiaSmiTemperatureBackend, Calls, ArgsLog) {
        let calls = Rc::new(Cell::new(0));
        let args = Rc::new(std::cell::RefCell::new(Vec::new()));
        let backend = NvidiaSmiTemperatureBackend::with_runner(
            Box::new(MockRunner::new(vec![response], calls.clone(), args.clone())),
            PathBuf::from("nvidia-smi"),
            SMI_TIMEOUT,
            min_interval,
        );
        (backend, calls, args)
    }

    fn request_with(gpus: Vec<GpuTarget>) -> TemperatureRequest {
        TemperatureRequest::with_gpus(gpus)
    }

    #[test]
    fn parses_multi_gpu_output_and_ignores_extra_csv_fields() {
        let lines = parse_smi_output("55\n61, extra\r\n\r\n");
        assert_eq!(lines, vec![SmiLine::Valid(55.0), SmiLine::Valid(61.0)]);
    }

    #[test]
    fn parse_classifies_zero_unsupported_out_of_range_and_garbage() {
        assert_eq!(
            parse_smi_output("0\n"),
            vec![SmiLine::ZeroOrOutOfRange(0.0)]
        );
        assert_eq!(parse_smi_output("999\n-5\nNaN\n").len(), 3);
        assert!(parse_smi_output("999\n")
            .iter()
            .all(|line| matches!(line, SmiLine::ZeroOrOutOfRange(_))));
        assert_eq!(
            parse_smi_output("[N/A]\n[Not Supported]\n"),
            vec![
                SmiLine::Unsupported("[N/A]".to_owned()),
                SmiLine::Unsupported("[Not Supported]".to_owned())
            ]
        );
        assert_eq!(
            parse_smi_output("NVIDIA-SMI has failed\n"),
            vec![SmiLine::Unparseable("NVIDIA-SMI has failed".to_owned())]
        );
        assert!(parse_smi_output("  \n").is_empty());
    }

    #[test]
    fn reads_multi_gpu_output_and_maps_against_request_indices() {
        let (mut backend, calls, args) =
            backend_with(Ok(output(Some(0), "55\n61\n", "")), Duration::ZERO);
        let request = request_with(vec![
            GpuTarget {
                name: "AMD Radeon RX 580".to_owned(),
                vendor: Some("AMD".to_owned()),
            },
            nvidia_target("NVIDIA A"),
            nvidia_target("NVIDIA B"),
        ]);
        let readings = backend.read(&request).expect("应成功读取多卡温度");
        assert_eq!(calls.get(), 1);
        assert_eq!(
            *args.borrow(),
            vec![
                "--query-gpu=temperature.gpu".to_owned(),
                "--format=csv,noheader".to_owned()
            ]
        );
        assert_eq!(readings.len(), 2);
        match &readings[0].target {
            TemperatureTarget::Gpu { index, name } => {
                assert_eq!(*index, 1);
                assert_eq!(name, "NVIDIA A");
            }
            other => panic!("目标类型错误: {other:?}"),
        }
        assert_eq!(readings[0].temperature_c, 55.0);
        assert_eq!(readings[0].source, TemperatureSource::NvidiaSmi);
        assert!(readings[0].is_core_temperature);
        match &readings[1].target {
            TemperatureTarget::Gpu { index, .. } => assert_eq!(*index, 2),
            other => panic!("目标类型错误: {other:?}"),
        }
        assert_eq!(readings[1].temperature_c, 61.0);
    }

    #[test]
    fn zero_reading_returns_invalid_reading_error() {
        let (mut backend, _, _) = backend_with(Ok(output(Some(0), "0\n", "")), Duration::ZERO);
        let error = backend
            .read(&request_with(vec![nvidia_target("GT 710")]))
            .expect_err("0°C 必须报错");
        assert!(matches!(error, TemperatureBackendError::InvalidReading(_)));
        assert!(error.to_string().contains("0"));
    }

    #[test]
    fn unsupported_and_unparseable_lines_return_specific_errors() {
        let (mut unsupported, _, _) =
            backend_with(Ok(output(Some(0), "[N/A]\n", "")), Duration::ZERO);
        let error = unsupported
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("N/A 必须报错");
        assert!(matches!(
            error,
            TemperatureBackendError::UnsupportedHardware(_)
        ));

        let (mut unparseable, _, _) =
            backend_with(Ok(output(Some(0), "garbage\n", "")), Duration::ZERO);
        let error = unparseable
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("垃圾输出必须报错");
        assert!(matches!(error, TemperatureBackendError::ParseError(_)));

        let (mut empty, _, _) = backend_with(Ok(output(Some(0), "  \n", "")), Duration::ZERO);
        let error = empty
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("空输出必须报错");
        assert!(matches!(error, TemperatureBackendError::ParseError(_)));
    }

    #[test]
    fn partial_invalid_line_fails_with_context() {
        let (mut backend, _, _) = backend_with(Ok(output(Some(0), "55\n0\n", "")), Duration::ZERO);
        let error = backend
            .read(&request_with(vec![
                nvidia_target("GPU 0"),
                nvidia_target("GPU 1"),
            ]))
            .expect_err("第二张卡 0°C 应报错");
        match error {
            TemperatureBackendError::InvalidReading(detail) => {
                assert!(detail.contains("GPU 1"), "{detail}");
            }
            other => panic!("期望 InvalidReading，实际 {other:?}"),
        }
    }

    #[test]
    fn fewer_lines_than_requested_gpus_returns_device_not_found() {
        let (mut backend, _, _) = backend_with(Ok(output(Some(0), "55\n", "")), Duration::ZERO);
        let error = backend
            .read(&request_with(vec![
                nvidia_target("GPU 0"),
                nvidia_target("GPU 1"),
            ]))
            .expect_err("行数不足应报错");
        assert!(matches!(error, TemperatureBackendError::DeviceNotFound(_)));
    }

    #[test]
    fn timeout_maps_to_explicit_timeout_error() {
        let (mut backend, _, _) = backend_with(
            Err(CommandError::Timeout {
                timeout: Duration::from_secs(2),
            }),
            Duration::ZERO,
        );
        let error = backend
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("超时应报错");
        match error {
            TemperatureBackendError::Timeout {
                timeout_ms: Some(ms),
                ..
            } => assert_eq!(ms, 2000),
            other => panic!("期望 Timeout，实际 {other:?}"),
        }
    }

    #[test]
    fn spawn_failure_maps_to_driver_unavailable() {
        let (mut backend, _, _) = backend_with(
            Err(CommandError::Spawn {
                message: "program not found".to_owned(),
            }),
            Duration::ZERO,
        );
        let error = backend
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("启动失败应报错");
        assert!(matches!(
            error,
            TemperatureBackendError::DriverUnavailable(_)
        ));
    }

    #[test]
    fn permission_and_driver_exit_errors_are_distinguished() {
        let (mut permission, _, _) = backend_with(
            Ok(output(
                Some(1),
                "",
                "Failed to initialize NVML: Insufficient Permissions",
            )),
            Duration::ZERO,
        );
        let error = permission
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("权限错误应报错");
        assert!(matches!(
            error,
            TemperatureBackendError::PermissionDenied(_)
        ));

        let (mut no_driver, _, _) = backend_with(
            Ok(output(
                Some(9),
                "",
                "NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver.",
            )),
            Duration::ZERO,
        );
        let error = no_driver
            .read(&request_with(vec![nvidia_target("GPU")]))
            .expect_err("驱动未加载应报错");
        assert!(matches!(
            error,
            TemperatureBackendError::DriverUnavailable(_)
        ));
    }

    #[test]
    fn request_without_nvidia_gpu_is_invalid_and_does_not_run_command() {
        let (mut backend, calls, _) = backend_with(Ok(output(Some(0), "55\n", "")), Duration::ZERO);
        let error = backend
            .read(&request_with(vec![GpuTarget {
                name: "Intel UHD".to_owned(),
                vendor: Some("Intel".to_owned()),
            }]))
            .expect_err("非 NVIDIA 请求应报错");
        assert!(matches!(error, TemperatureBackendError::InvalidRequest(_)));
        assert_eq!(calls.get(), 0);
    }

    #[test]
    fn rate_limit_returns_cached_result_without_rerunning_command() {
        let calls = Rc::new(Cell::new(0));
        let args = Rc::new(std::cell::RefCell::new(Vec::new()));
        let runner = MockRunner::new(
            vec![
                Ok(output(Some(0), "55\n", "")),
                // 第二次调用若真的执行会返回 61；缓存命中时应继续返回 55。
                Ok(output(Some(0), "61\n", "")),
            ],
            calls.clone(),
            args,
        );
        let mut backend = NvidiaSmiTemperatureBackend::with_runner(
            Box::new(runner),
            PathBuf::from("nvidia-smi"),
            SMI_TIMEOUT,
            Duration::from_secs(5),
        );
        let request = request_with(vec![nvidia_target("GPU")]);
        let first = backend.read(&request).expect("第一次应成功");
        let second = backend.read(&request).expect("缓存应命中");
        assert_eq!(first[0].temperature_c, 55.0);
        assert_eq!(second[0].temperature_c, 55.0);
        assert_eq!(calls.get(), 1);
    }

    #[test]
    fn program_resolution_is_never_empty() {
        assert!(!resolve_nvidia_smi_program().as_os_str().is_empty());
    }

    #[test]
    fn new_backend_is_inert_and_uses_process_wide_rate_limit_cache() {
        let backend = NvidiaSmiTemperatureBackend::new();
        assert_eq!(backend.id(), "nvidia_smi");
        assert!(backend.use_global_cache);
        assert!(backend.last_attempt.is_none());
        assert!(backend.cache.is_none());
    }

    #[test]
    #[ignore = "需要本机 NVIDIA 驱动与 nvidia-smi；默认测试不触碰真实硬件"]
    fn real_nvidia_smi_smoke() {
        let mut backend = NvidiaSmiTemperatureBackend::new();
        let request = request_with(vec![GpuTarget {
            name: "NVIDIA GPU".to_owned(),
            vendor: Some("NVIDIA".to_owned()),
        }]);
        match backend.read(&request) {
            Ok(readings) => {
                assert!(!readings.is_empty());
                for reading in readings {
                    assert!(reading.temperature_c > 0.0 && reading.temperature_c <= 150.0);
                    assert_eq!(reading.source, TemperatureSource::NvidiaSmi);
                }
            }
            Err(error) => {
                eprintln!("nvidia-smi 真实冒烟测试未取得温度（环境受限）：{error}");
            }
        }
    }
}
