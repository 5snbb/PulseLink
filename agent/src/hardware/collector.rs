//! 硬件快照的采集与组装。
//!
//! 采集策略：
//! 1. CPU 与 GPU 使用率依赖两次刷新之间的差值：先刷新建立基线，等待至少
//!    `sysinfo::MINIMUM_CPU_UPDATE_INTERVAL`（默认 300 ms），再次刷新后读取。
//! 2. 内存、磁盘、电池等指标在第二次刷新后读取；单个子系统初始化或读取失败
//!    只会降级为 `None`/空列表并写入 `warnings`，不会导致整个快照失败或 panic。
//! 3. CPU/GPU 温度默认不采集：所有温度后端均为默认关闭的可选 Cargo feature，
//!    不接入本模块的 `collect_snapshot()`；`temperature_c` 与 `temperature_source`
//!    在默认快照中恒为 `None`（并写入一条说明 warning）。
//! 4. 采集全程只读、不创建后台线程；调用会阻塞当前线程约一个采样间隔。

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sysinfo::{
    CpuRefreshKind, Disks, Gpus, MemoryRefreshKind, RefreshKind, System,
    MINIMUM_CPU_UPDATE_INTERVAL,
};

use super::platform::{self, BatteryRead};
use super::types::{
    sanitize_percent, BatteryInfo, CpuInfo, DiskInfo, GpuInfo, HardwareError, HardwareSnapshot,
    MemoryInfo, SystemInfo,
};

/// 默认的 CPU/GPU 使用率采样间隔（两次刷新之间等待 300 ms）。
pub const DEFAULT_CPU_SAMPLE_INTERVAL: Duration = Duration::from_millis(300);

/// 快照采集的可配置参数。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CollectOptions {
    /// CPU/GPU 使用率两次刷新之间的等待时长。
    ///
    /// 低于 [`sysinfo::MINIMUM_CPU_UPDATE_INTERVAL`] 时会被自动提升到该最小值，
    /// 并在快照的 `warnings` 中记录原因，避免把尚未充分刷新的初始值当作真实使用率。
    pub cpu_sample_interval: Duration,
}

impl Default for CollectOptions {
    fn default() -> Self {
        Self {
            cpu_sample_interval: DEFAULT_CPU_SAMPLE_INTERVAL,
        }
    }
}

impl CollectOptions {
    /// 以指定的采样间隔创建配置。
    pub fn new(cpu_sample_interval: Duration) -> Self {
        Self {
            cpu_sample_interval,
        }
    }
}

/// 可复用的硬件采集器。
///
/// 内部持有 `sysinfo` 的刷新状态，适合连续轮询场景；每次 [`HardwareCollector::collect`]
/// 仍会执行完整的“基线刷新 → 等待 → 再次刷新”流程，以保证返回的使用率有效。
///
/// 采集器是同步、只读的，会阻塞调用线程约一个采样间隔（默认 300 ms）。
/// 在异步运行时中使用时，请通过 `spawn_blocking` 或专用工作线程调用。
pub struct HardwareCollector {
    system: System,
    disks: Option<Disks>,
    disks_error: Option<String>,
    gpus: Option<Gpus>,
    gpus_error: Option<String>,
}

impl HardwareCollector {
    /// 创建采集器并初始化各子系统的只读句柄。
    ///
    /// 只有核心的 `System` 初始化失败才会返回错误；磁盘、GPU 子系统初始化失败
    /// 会记录到后续快照的 `warnings` 中。本函数不会等待采样间隔，也不会初始化任何温度后端。
    pub fn new() -> Result<Self, HardwareError> {
        let refreshes = RefreshKind::nothing()
            .with_cpu(CpuRefreshKind::everything())
            .with_memory(MemoryRefreshKind::everything());
        let system = System::new_with_specifics(refreshes).map_err(HardwareError::SystemInit)?;

        let (disks, disks_error) = match Disks::new() {
            Ok(disks) => (Some(disks), None),
            Err(error) => (
                None,
                Some(format!("磁盘信息采集初始化失败，disks 为空列表: {error}")),
            ),
        };
        let (gpus, gpus_error) = match Gpus::new() {
            Ok(gpus) => (Some(gpus), None),
            Err(error) => (
                None,
                Some(format!("GPU 采集初始化失败，gpus 为空列表: {error}")),
            ),
        };

        Ok(Self {
            system,
            disks,
            disks_error,
            gpus,
            gpus_error,
        })
    }

    /// 使用默认采样参数采集一份快照。
    pub fn collect_default(&mut self) -> Result<HardwareSnapshot, HardwareError> {
        self.collect(&CollectOptions::default())
    }

    /// 使用指定采样参数采集一份快照。
    ///
    /// 该调用会阻塞当前线程约 `effective(cpu_sample_interval)`（默认 300 ms）。
    /// 不会调用任何温度后端。
    pub fn collect(&mut self, options: &CollectOptions) -> Result<HardwareSnapshot, HardwareError> {
        let mut warnings = Vec::new();
        let sample_interval = effective_sample_interval(options.cpu_sample_interval, &mut warnings);

        // 第一次刷新：建立 CPU / GPU 使用率的差值基线。
        self.system
            .refresh_cpu_specifics(CpuRefreshKind::everything());
        if let Some(gpus) = self.gpus.as_mut() {
            gpus.refresh(true);
        }

        // 磁盘不需要差值采样，在等待期间前刷新即可。
        if let Some(disks) = self.disks.as_mut() {
            disks.refresh(true);
        }

        // 阻塞当前线程等待采样窗口；不创建后台线程。
        std::thread::sleep(sample_interval);

        // 第二次刷新：读取基于基线差值计算的使用率与最新内存状态。
        self.system
            .refresh_cpu_specifics(CpuRefreshKind::everything());
        self.system
            .refresh_memory_specifics(MemoryRefreshKind::everything());
        if let Some(gpus) = self.gpus.as_mut() {
            gpus.refresh(true);
        }

        let uptime_secs = System::uptime().map_err(HardwareError::Uptime)?;
        let system = collect_system_info(uptime_secs, &mut warnings);
        let memory = collect_memory_info(&self.system, &mut warnings);
        let disks = collect_disks(
            self.disks.as_ref(),
            self.disks_error.as_deref(),
            &mut warnings,
        );
        let gpus = collect_gpus(
            self.gpus.as_ref(),
            self.gpus_error.as_deref(),
            &mut warnings,
        );

        // 温度后端全部默认关闭且不接入默认快照：不加载 NVML DLL、不执行 nvidia-smi、
        // 不查询 WMI、不访问 PawnIO 设备，temperature_c/temperature_source 保持 None。
        warnings.push(
            "温度采集后端默认关闭：默认快照不采集 CPU/GPU 温度，temperature_c 与 temperature_source 为 null；如需温度数据，请启用对应 temperature-* feature 并手动调用 temperature_backends API。"
                .to_owned(),
        );

        let cpu = collect_cpu_info(&self.system, &mut warnings);
        let battery = collect_battery(&mut warnings);

        Ok(HardwareSnapshot {
            collected_at_unix_ms: now_unix_ms(),
            system,
            cpu,
            memory,
            disks,
            gpus,
            battery,
            warnings,
        })
    }
}

/// 使用默认参数采集一份本机硬件快照。
///
/// 这是最常用的入口，等价于 `HardwareCollector::new()?.collect_default()`。
///
/// # 阻塞说明
///
/// CPU 使用率基于两次刷新之间的差值计算，因此本函数会**阻塞当前线程约 300 ms**
/// （默认采样间隔，且不会低于底层库的最小刷新间隔）。在异步服务或 UI 线程中使用时，
/// 请放到 `spawn_blocking` 或独立工作线程执行。
///
/// Windows 上默认快照不调用 `nvidia-smi`、WMI 或任何温度驱动 DLL；手动调用温度后端
/// 时才可能发生对应的额外阻塞（例如 `nvidia-smi` 自带 2 秒超时）。
///
/// # 错误
///
/// 仅在核心采集器初始化失败或无法读取系统运行时长时返回 [`HardwareError`]；
/// 单个可选指标（温度、GPU、电池、磁盘等）读取失败会记录在快照的 `warnings` 中。
///
/// # 示例
///
/// ```no_run
/// use pulselink_agent::hardware::{collect_snapshot, HardwareError, HardwareSnapshot};
///
/// fn print_cpu() -> Result<(), HardwareError> {
///     let snapshot: HardwareSnapshot = collect_snapshot()?;
///     println!("CPU 使用率: {:.1}%", snapshot.cpu.usage_percent);
///     Ok(())
/// }
/// ```
pub fn collect_snapshot() -> Result<HardwareSnapshot, HardwareError> {
    HardwareCollector::new()?.collect_default()
}

/// 使用自定义采样参数采集一份本机硬件快照。
///
/// 若 `options.cpu_sample_interval` 小于底层最小刷新间隔，会自动提升到最小值并在
/// `warnings` 中记录；其余行为与 [`collect_snapshot`] 相同。
pub fn collect_snapshot_with_options(
    options: &CollectOptions,
) -> Result<HardwareSnapshot, HardwareError> {
    HardwareCollector::new()?.collect(options)
}

/// 计算实际使用的采样间隔；低于底层最小值时自动提升并记录 warning。
fn effective_sample_interval(requested: Duration, warnings: &mut Vec<String>) -> Duration {
    let minimum = MINIMUM_CPU_UPDATE_INTERVAL;
    if requested < minimum {
        warnings.push(format!(
            "CPU 采样间隔 {} ms 低于底层库最小刷新间隔 {} ms，已自动提升至最小值。",
            requested.as_millis(),
            minimum.as_millis()
        ));
        minimum
    } else {
        requested
    }
}

fn collect_system_info(uptime_secs: u64, warnings: &mut Vec<String>) -> SystemInfo {
    let os_name = match System::name() {
        Ok(name) if !name.trim().is_empty() => name.trim().to_owned(),
        Ok(_) => {
            warnings.push("操作系统名称返回空值，已回退为编译目标 OS 名称。".to_owned());
            std::env::consts::OS.to_owned()
        }
        Err(error) => {
            warnings.push(format!(
                "读取操作系统名称失败，已回退为编译目标 OS 名称: {error}"
            ));
            std::env::consts::OS.to_owned()
        }
    };

    let os_version = match System::os_version() {
        Ok(version) if !version.trim().is_empty() => Some(version.trim().to_owned()),
        Ok(_) => None,
        Err(error) => {
            warnings.push(format!("读取操作系统版本失败，os_version 为 null: {error}"));
            None
        }
    };

    let kernel_version = match System::kernel_version() {
        Ok(version) if !version.trim().is_empty() => Some(version.trim().to_owned()),
        Ok(_) => None,
        Err(error) => {
            warnings.push(format!("读取内核版本失败，kernel_version 为 null: {error}"));
            None
        }
    };

    let arch = match System::cpu_arch() {
        value if !value.trim().is_empty() => value,
        _ => std::env::consts::ARCH.to_owned(),
    };

    SystemInfo {
        os_name,
        os_version,
        kernel_version,
        arch,
        uptime_secs,
    }
}

fn collect_cpu_info(system: &System, warnings: &mut Vec<String>) -> CpuInfo {
    let cpus = system.cpus();
    let logical_cores = cpus.len();
    if logical_cores == 0 {
        warnings.push("未能获取 CPU 列表，logical_cores 为 0，CPU 使用率与频率不可用。".to_owned());
    }

    let model = match cpus
        .iter()
        .map(|cpu| cpu.brand().trim())
        .find(|brand| !brand.is_empty())
        .or_else(|| {
            cpus.iter()
                .map(|cpu| cpu.name().trim())
                .find(|name| !name.is_empty())
        }) {
        Some(value) => value.to_owned(),
        None => {
            if logical_cores > 0 {
                warnings.push("无法获取 CPU 型号，model 使用 Unknown。".to_owned());
            }
            "Unknown".to_owned()
        }
    };

    let usage_percent = match sanitize_percent(system.global_cpu_usage()) {
        Some(value) => value,
        None => {
            warnings.push("CPU 使用率返回非法值，usage_percent 已降级为 0.0。".to_owned());
            0.0
        }
    };

    let mut invalid_core_usage = false;
    let per_core_usage_percent: Vec<f32> = cpus
        .iter()
        .map(|cpu| match sanitize_percent(cpu.usage()) {
            Some(value) => value,
            None => {
                invalid_core_usage = true;
                0.0
            }
        })
        .collect();
    if invalid_core_usage {
        warnings.push("部分核心 CPU 使用率返回非法值，已降级为 0.0。".to_owned());
    }

    // 所有逻辑核心当前频率的平均值；全部为 0 时视为不可用。
    let mut frequency_sum: u128 = 0;
    let mut frequency_count: u128 = 0;
    for cpu in cpus {
        let frequency = cpu.frequency();
        if frequency > 0 {
            frequency_sum += u128::from(frequency);
            frequency_count += 1;
        }
    }
    let frequency_mhz = frequency_sum
        .checked_div(frequency_count)
        .and_then(|average| u64::try_from(average).ok());

    let physical_cores = match System::physical_core_count() {
        Ok(count) if count > 0 => Some(count),
        Ok(_) => {
            warnings.push("物理核心数返回 0，physical_cores 为 null。".to_owned());
            None
        }
        Err(error) => {
            warnings.push(format!(
                "读取物理核心数失败，physical_cores 为 null: {error}"
            ));
            None
        }
    };

    CpuInfo {
        model,
        physical_cores,
        logical_cores,
        frequency_mhz,
        usage_percent,
        per_core_usage_percent,
        // 默认快照不接入任何温度后端；温度需通过显式启用的独立后端手动读取。
        temperature_c: None,
        temperature_source: None,
    }
}

fn collect_memory_info(system: &System, warnings: &mut Vec<String>) -> MemoryInfo {
    let total_bytes = system.total_memory();
    if total_bytes == 0 {
        warnings.push("物理内存总量读取为 0，内存使用率按 0.0 处理。".to_owned());
    }
    MemoryInfo::from_usage(
        total_bytes,
        system.used_memory(),
        system.available_memory(),
        system.total_swap(),
        system.used_swap(),
    )
}

fn collect_disks(
    disks: Option<&Disks>,
    init_error: Option<&str>,
    warnings: &mut Vec<String>,
) -> Vec<DiskInfo> {
    let Some(disks) = disks else {
        match init_error {
            Some(error) => warnings.push(error.to_owned()),
            None => warnings.push("磁盘信息采集不可用，disks 为空列表。".to_owned()),
        }
        return Vec::new();
    };

    // 每个挂载点独立成一条记录：同一物理卷的重复挂载/多盘符不做合并，避免重复统计或遗漏。
    let mut result: Vec<DiskInfo> = disks.iter().map(disk_info_from_sysinfo).collect();
    result.sort_by(|left, right| {
        left.mount_point
            .cmp(&right.mount_point)
            .then_with(|| left.name.cmp(&right.name))
    });
    result
}

fn disk_info_from_sysinfo(disk: &sysinfo::Disk) -> DiskInfo {
    let name = disk.name().to_string_lossy().trim().to_owned();
    let mount_point = disk.mount_point().to_string_lossy().trim().to_owned();
    let file_system = {
        let raw = disk.file_system().to_string_lossy();
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.to_owned())
        }
    };
    DiskInfo::from_capacity(
        name,
        mount_point,
        file_system,
        disk.total_space(),
        disk.available_space(),
    )
}

fn non_empty(value: Option<&str>) -> Option<String> {
    match value {
        Some(text) => {
            let trimmed = text.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_owned())
            }
        }
        None => None,
    }
}

fn collect_gpus(
    gpus: Option<&Gpus>,
    init_error: Option<&str>,
    warnings: &mut Vec<String>,
) -> Vec<GpuInfo> {
    let Some(gpus) = gpus else {
        match init_error {
            Some(error) => warnings.push(error.to_owned()),
            None => warnings.push("GPU 采集不可用，gpus 为空列表。".to_owned()),
        }
        return Vec::new();
    };

    let mut result = Vec::with_capacity(gpus.len());
    let mut usage_missing = false;
    let mut name_missing = false;

    for gpu in gpus.iter() {
        let vendor = non_empty(gpu.vendor());
        let model = non_empty(gpu.model());
        let name = match (&model, &vendor) {
            (Some(model), _) => model.clone(),
            (None, Some(vendor)) => vendor.clone(),
            (None, None) => {
                name_missing = true;
                "Unknown GPU".to_owned()
            }
        };

        let usage_percent = match gpu.usage() {
            Some(raw) => match sanitize_percent(raw) {
                Some(value) => Some(value),
                None => {
                    warnings.push(format!(
                        "GPU `{name}` 使用率返回非法值，usage_percent 为 null。"
                    ));
                    None
                }
            },
            None => {
                usage_missing = true;
                None
            }
        };

        // 底层把 0 当“未提供”处理；真实已用显存 0 是合法值，保留 Some(0)。
        let vram_total_bytes = gpu.total_memory().filter(|total| *total > 0);
        let vram_used_bytes = gpu.used_memory();

        result.push(GpuInfo {
            name,
            vendor,
            usage_percent,
            vram_total_bytes,
            vram_used_bytes,
            // 温度由独立的可选后端手动采集，默认快照不接入、不探测。
            temperature_c: None,
            temperature_source: None,
        });
    }

    if usage_missing {
        warnings.push(
            "部分 GPU 使用率不可用（底层未提供或采样失败），usage_percent 为 null。".to_owned(),
        );
    }
    if name_missing {
        warnings.push("部分 GPU 无法读取型号与厂商，name 使用 Unknown GPU。".to_owned());
    }

    result
}

fn collect_battery(warnings: &mut Vec<String>) -> Option<BatteryInfo> {
    match platform::read_battery() {
        BatteryRead::Present(info) => Some(info),
        BatteryRead::Absent => None,
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        BatteryRead::Unsupported => {
            warnings.push("当前平台暂不支持电池信息采集，battery 为 null。".to_owned());
            None
        }
        BatteryRead::Failed(error) => {
            warnings.push(format!("读取电池信息失败，battery 为 null: {error}"));
            None
        }
    }
}

fn now_unix_ms() -> u64 {
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(duration) => u64::try_from(duration.as_millis()).unwrap_or(u64::MAX),
        Err(_) => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sample_interval_below_minimum_is_clamped_with_warning() {
        let minimum = MINIMUM_CPU_UPDATE_INTERVAL;
        if minimum.is_zero() {
            return;
        }
        let mut warnings = Vec::new();
        let effective = effective_sample_interval(Duration::from_millis(1), &mut warnings);
        assert_eq!(effective, minimum);
        assert_eq!(warnings.len(), 1);
        assert!(warnings[0].contains("最小刷新间隔"));
    }

    #[test]
    fn sample_interval_at_or_above_minimum_is_respected_without_warning() {
        let requested = MINIMUM_CPU_UPDATE_INTERVAL + Duration::from_millis(50);
        let mut warnings = Vec::new();
        let effective = effective_sample_interval(requested, &mut warnings);
        assert_eq!(effective, requested);
        assert!(warnings.is_empty());
    }

    #[test]
    fn default_options_use_300ms_interval() {
        let options = CollectOptions::default();
        assert_eq!(options.cpu_sample_interval, Duration::from_millis(300));
        assert_eq!(DEFAULT_CPU_SAMPLE_INTERVAL, Duration::from_millis(300));
        assert_eq!(
            CollectOptions::new(Duration::from_millis(250)).cpu_sample_interval,
            Duration::from_millis(250)
        );
    }

    #[test]
    fn now_unix_ms_is_after_year_2020() {
        // 2020-01-01T00:00:00Z 的毫秒时间戳，仅用于确认时钟读数数量级正确。
        assert!(now_unix_ms() > 1_577_836_800_000);
    }
}
