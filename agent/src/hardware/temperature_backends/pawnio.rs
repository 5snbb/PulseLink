//! PawnIO 签名内核驱动 + 官方模块 CPU 温度后端（独立、可选）。
//!
//! ## 官方协议（不编造 IOCTL 常量）
//!
//! 常量与结构布局来自官方公开头文件 `PawnIO/include/pawnio_um.h`：
//! - `k_device_type = 41394`，`IOCTL_PIO_LOAD_BINARY = CTL_CODE(41394, 0x821, METHOD_BUFFERED, FILE_ANY_ACCESS)`
//! - `IOCTL_PIO_EXECUTE_FN = CTL_CODE(41394, 0x841, METHOD_BUFFERED, FILE_ANY_ACCESS)`
//! - 设备路径 `\\?\GLOBALROOT\Device\PawnIO`（回退 `\\.\PawnIO`）
//! - `IOCTL_PIO_EXECUTE_FN` 输入：32 字节 NUL 填充的 ASCII 函数名 + 若干
//!   little-endian `u64` 参数；输出：若干 little-endian `u64`。
//!
//! 模块函数名来自官方 `namazso/PawnIO.Modules`：
//! - `IntelMSR.bin`：`ioctl_read_msr(msr)`；读取 `MSR_IA32_TEMPERATURE_TARGET (0x1A2)`、
//!   `MSR_IA32_PACKAGE_THERM_STATUS (0x1B1)`、`MSR_IA32_THERM_STATUS (0x19C)`。
//!   TjMax 取 `0x1A2` bits 23:16（为 0 时按公开实现约定回退 100°C）；温度状态 bit 31
//!   为有效位，温度 = TjMax − bits 16..22。
//! - `AMDFamily17.bin`：`ioctl_read_smn(offset)`；读取 `SMN THM_TCON_CUR_TMP (0x0005_9800)`，
//!   按官方模块/公开实现约定在 `Access_PCI` 互斥锁保护下解码：
//!   `Tctl = ((val >> 21) & 0x7FF) * 0.125`，bit 19 置位时再减 49.0。
//!
//! ## 前置条件与阻塞项
//!
//! 本后端**不安装**任何驱动或模块，也不内置 `.bin` 模块二进制。需要用户侧已安装并
//! 运行 PawnIO 签名驱动，并提供对应官方签名的 `.bin` 模块（默认在
//! `%ProgramFiles%\PawnIO\modules` 与 `%ProgramFiles%\PawnIO` 查找，或用
//! [`PawnIoTemperatureBackend::with_module_path`] 显式指定）。访问设备通常需要管理员
//! 权限；没有 PawnIO 驱动/模块时返回明确的 [`TemperatureBackendError`]，不会伪造读数。
//! 模块二进制未随本仓库分发，因此真实硬件冒烟测试标记为 `#[ignore]`；协议编码、IOCTL
//! 常量、错误映射与解码逻辑均有 mock 单元测试覆盖。

use std::ffi::c_void;
use std::path::PathBuf;

use super::util::valid_temperature;
use super::{
    TemperatureBackend, TemperatureBackendError, TemperatureReading, TemperatureRequest,
    TemperatureTarget,
};
use crate::hardware::types::TemperatureSource;

/// 官方 `pawnio_um.h` 的 `k_device_type = 41394`。
pub(crate) const PAWNIO_DEVICE_TYPE: u32 = 41394;
/// `CTL_CODE(k_device_type, 0x821, METHOD_BUFFERED=0, FILE_ANY_ACCESS=0)`。
pub(crate) const IOCTL_PIO_LOAD_BINARY: u32 = (PAWNIO_DEVICE_TYPE << 16) | (0x821 << 2);
/// `CTL_CODE(k_device_type, 0x841, METHOD_BUFFERED=0, FILE_ANY_ACCESS=0)`。
pub(crate) const IOCTL_PIO_EXECUTE_FN: u32 = (PAWNIO_DEVICE_TYPE << 16) | (0x841 << 2);

/// 官方函数名缓冲区固定为 32 字节。
pub(crate) const FN_NAME_LENGTH: usize = 32;

const DEVICE_PATH_PRIMARY: &str = r"\\?\GLOBALROOT\Device\PawnIO";
const DEVICE_PATH_FALLBACK: &str = r"\\.\PawnIO";
const MUTEX_ACCESS_PCI: &str = r"\BaseNamedObjects\Access_PCI";
const HARDWARE_MUTEX_WAIT_MS: u32 = 100;

const MSR_IA32_TEMPERATURE_TARGET: u64 = 0x1A2;
const MSR_IA32_THERM_STATUS: u64 = 0x19C;
const MSR_IA32_PACKAGE_THERM_STATUS: u64 = 0x1B1;
const SMN_THM_TCON_CUR_TMP: u64 = 0x0005_9800;

const MODULE_INTEL_MSR: &str = "IntelMSR.bin";
const MODULE_AMD_FAMILY17: &str = "AMDFamily17.bin";

const GENERIC_READ: u32 = 0x8000_0000;
const GENERIC_WRITE: u32 = 0x4000_0000;
const FILE_SHARE_READ: u32 = 0x0000_0001;
const FILE_SHARE_WRITE: u32 = 0x0000_0002;
const FILE_SHARE_DELETE: u32 = 0x0000_0004;
const OPEN_EXISTING: u32 = 3;
const INVALID_HANDLE_VALUE: *mut c_void = usize::MAX as *mut c_void;

const SYNCHRONIZE: u32 = 0x0010_0000;
const MUTEX_MODIFY_STATE: u32 = 0x0001;
const WAIT_OBJECT_0: u32 = 0;
const WAIT_ABANDONED: u32 = 0x80;
const WAIT_TIMEOUT: u32 = 0x102;

// --- PawnIO 协议编解码（纯函数，可单元测试） ---------------------------------

/// 编码 `IOCTL_PIO_EXECUTE_FN` 输入：32 字节 NUL 填充 ASCII 函数名 + LE u64 参数。
pub(crate) fn encode_execute_input(
    function: &str,
    input: &[u64],
) -> Result<Vec<u8>, TemperatureBackendError> {
    if function.is_empty() || !function.is_ascii() || function.bytes().any(|byte| byte == 0) {
        return Err(TemperatureBackendError::InvalidRequest(
            "PawnIO 函数名必须是非空 ASCII 且不含 NUL".to_owned(),
        ));
    }
    if function.len() >= FN_NAME_LENGTH {
        return Err(TemperatureBackendError::InvalidRequest(format!(
            "PawnIO 函数名超过 {} 字节：{function}",
            FN_NAME_LENGTH - 1
        )));
    }
    let payload_bytes = input
        .len()
        .checked_mul(std::mem::size_of::<u64>())
        .and_then(|bytes| bytes.checked_add(FN_NAME_LENGTH))
        .ok_or_else(|| {
            TemperatureBackendError::InvalidRequest("PawnIO 输入缓冲区大小溢出".to_owned())
        })?;
    if payload_bytes > u32::MAX as usize {
        return Err(TemperatureBackendError::InvalidRequest(
            "PawnIO 输入缓冲区超过 u32 长度限制".to_owned(),
        ));
    }

    let mut buffer = vec![0u8; payload_bytes];
    buffer[..function.len()].copy_from_slice(function.as_bytes());
    for (index, value) in input.iter().copied().enumerate() {
        let offset = FN_NAME_LENGTH + index * std::mem::size_of::<u64>();
        buffer[offset..offset + 8].copy_from_slice(&value.to_le_bytes());
    }
    Ok(buffer)
}

/// 解码 `IOCTL_PIO_EXECUTE_FN` 返回的 little-endian u64 输出。
pub(crate) fn decode_execute_output(
    bytes: &[u8],
    out: &mut [u64],
) -> Result<usize, TemperatureBackendError> {
    if !bytes.len().is_multiple_of(8) {
        return Err(TemperatureBackendError::ParseError(format!(
            "PawnIO 输出长度 {0} 不是 8 字节的整数倍",
            bytes.len()
        )));
    }
    let word_count = bytes.len() / 8;
    if word_count > out.len() {
        return Err(TemperatureBackendError::ParseError(format!(
            "PawnIO 输出 {word_count} 个 u64 超过缓冲区容量 {}",
            out.len()
        )));
    }
    let mut offset = 0_usize;
    for slot in out.iter_mut().take(word_count) {
        let mut word = [0u8; 8];
        word.copy_from_slice(&bytes[offset..offset + 8]);
        *slot = u64::from_le_bytes(word);
        offset += 8;
    }
    Ok(word_count)
}

/// 将 Win32 错误码映射为明确的后端错误。
pub(crate) fn map_win32_error(code: u32, operation: &str) -> TemperatureBackendError {
    match code {
        // ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND
        2 | 3 => TemperatureBackendError::DriverUnavailable(format!(
            "{operation}：PawnIO 设备不存在（PawnIO 驱动未安装或未运行，Win32 错误码 {code}）"
        )),
        // ERROR_ACCESS_DENIED / ERROR_PRIVILEGE_NOT_HELD
        5 | 1314 => TemperatureBackendError::PermissionDenied(format!(
            "{operation}：无法访问 PawnIO 设备（权限不足，通常需要管理员权限，Win32 错误码 {code}）"
        )),
        // ERROR_INVALID_FUNCTION / ERROR_NOT_SUPPORTED
        1 | 50 => TemperatureBackendError::UnsupportedHardware(format!(
            "{operation}：PawnIO 驱动不支持该操作（Win32 错误码 {code}）"
        )),
        other => TemperatureBackendError::InterfaceError(format!(
            "{operation} 失败（Win32 错误码 {other}）"
        )),
    }
}

/// CPU 厂商分类（仅用于选择官方模块与解码方式）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CpuVendorKind {
    Intel,
    Amd,
    Unsupported,
}

pub(crate) fn cpu_vendor_from_bytes(vendor: &[u8; 12]) -> CpuVendorKind {
    match vendor {
        b"GenuineIntel" => CpuVendorKind::Intel,
        b"AuthenticAMD" => CpuVendorKind::Amd,
        _ => CpuVendorKind::Unsupported,
    }
}

fn detect_cpu_vendor() -> CpuVendorKind {
    #[cfg(target_arch = "x86_64")]
    {
        let leaf = core::arch::x86_64::__cpuid(0);
        let mut vendor = [0u8; 12];
        vendor[0..4].copy_from_slice(&leaf.ebx.to_le_bytes());
        vendor[4..8].copy_from_slice(&leaf.edx.to_le_bytes());
        vendor[8..12].copy_from_slice(&leaf.ecx.to_le_bytes());
        cpu_vendor_from_bytes(&vendor)
    }
    #[cfg(not(target_arch = "x86_64"))]
    {
        CpuVendorKind::Unsupported
    }
}

pub(crate) fn module_file_name(vendor: CpuVendorKind) -> Option<&'static str> {
    match vendor {
        CpuVendorKind::Intel => Some(MODULE_INTEL_MSR),
        CpuVendorKind::Amd => Some(MODULE_AMD_FAMILY17),
        CpuVendorKind::Unsupported => None,
    }
}

/// Intel TjMax 解码：`MSR_IA32_TEMPERATURE_TARGET` bits 23:16；0 时回退 100°C。
pub(crate) fn decode_intel_tjmax(msr_target: u64) -> f32 {
    let raw = ((msr_target >> 16) & 0xFF) as u8;
    if raw == 0 {
        100.0
    } else {
        f32::from(raw)
    }
}

/// Intel 温度状态解码：bit 31 必须为 1；温度 = TjMax − bits 16..22；再经 `(0, 150]` 校验。
pub(crate) fn decode_intel_therm_status(tjmax_c: f32, status: u64) -> Option<f32> {
    if (status & (1_u64 << 31)) == 0 {
        return None;
    }
    let delta = ((status >> 16) & 0x7F) as f32;
    valid_temperature(tjmax_c - delta)
}

/// AMD `THM_TCON_CUR_TMP` 解码：Tctl = bits 29..21 × 0.125，bit 19 置位时减 49°C。
pub(crate) fn decode_amd_tctl(raw: u32) -> Option<f32> {
    if raw == 0 || raw == u32::MAX {
        return None;
    }
    let raw_temperature = ((raw >> 21) & 0x7FF) as f32;
    let mut temperature = raw_temperature * 0.125;
    if (raw & (1 << 19)) != 0 {
        temperature -= 49.0;
    }
    valid_temperature(temperature)
}

// --- 传输层抽象与真实设备实现 ----------------------------------------------

/// PawnIO 设备访问抽象（测试注入 mock）。
pub(crate) trait PawnIoTransport {
    fn load_module(
        &mut self,
        module_name: &str,
        binary: &[u8],
    ) -> Result<(), TemperatureBackendError>;

    fn execute(
        &mut self,
        function: &str,
        input: &[u64],
    ) -> Result<Vec<u64>, TemperatureBackendError>;

    /// 获取 AMD SMN 访问所需的 `\BaseNamedObjects\Access_PCI` 互斥锁；返回 guard 自动释放。
    fn acquire_pci_lock(&mut self) -> Result<Box<dyn PciLockGuard>, TemperatureBackendError>;
}

/// 互斥锁 guard 标记 trait：drop 时由实现释放锁。
pub(crate) trait PciLockGuard {}

#[cfg(target_os = "windows")]
#[link(name = "kernel32")]
unsafe extern "system" {
    fn CreateFileW(
        lpfilename: *const u16,
        dwdesiredaccess: u32,
        dwsharemode: u32,
        lpsecurityattributes: *mut c_void,
        dwcreationdisposition: u32,
        dwflagsandattributes: u32,
        htemplatefile: *mut c_void,
    ) -> *mut c_void;
    fn DeviceIoControl(
        hdevice: *mut c_void,
        dwiocontrolcode: u32,
        lpinbuffer: *const c_void,
        ninbuffersize: u32,
        lpoutbuffer: *mut c_void,
        noutbuffersize: u32,
        lpbytesreturned: *mut u32,
        lpoverlapped: *mut c_void,
    ) -> i32;
    fn CloseHandle(hobject: *mut c_void) -> i32;
    fn GetLastError() -> u32;
    fn OpenMutexW(dwdesiredaccess: u32, binherithandle: i32, lpname: *const u16) -> *mut c_void;
    fn CreateMutexW(
        lpsecurityattributes: *mut c_void,
        binitialowner: i32,
        lpname: *const u16,
    ) -> *mut c_void;
    fn WaitForSingleObject(hhandle: *mut c_void, dwmilliseconds: u32) -> u32;
    fn ReleaseMutex(hhandle: *mut c_void) -> i32;
}

fn to_wide_null(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
}

struct WinDevice {
    handle: *mut c_void,
}

impl Drop for WinDevice {
    fn drop(&mut self) {
        if !self.handle.is_null() && self.handle != INVALID_HANDLE_VALUE {
            // SAFETY: handle 由本结构体独占并在 drop 时关闭一次。
            unsafe {
                let _ = CloseHandle(self.handle);
            }
        }
    }
}

fn open_pawnio_device() -> Result<WinDevice, TemperatureBackendError> {
    let mut last_error = 0_u32;
    for path in [DEVICE_PATH_PRIMARY, DEVICE_PATH_FALLBACK] {
        let wide = to_wide_null(path);
        // SAFETY: wide 为以 NUL 结尾的 UTF-16 字符串并在调用期间存活。
        let handle = unsafe {
            CreateFileW(
                wide.as_ptr(),
                GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                std::ptr::null_mut(),
                OPEN_EXISTING,
                0,
                std::ptr::null_mut(),
            )
        };
        if !handle.is_null() && handle != INVALID_HANDLE_VALUE {
            return Ok(WinDevice { handle });
        }
        // SAFETY: 只读获取当前线程的 last-error，无副作用。
        last_error = unsafe { GetLastError() };
    }
    Err(map_win32_error(last_error, "打开 PawnIO 设备"))
}

struct HardwareMutex {
    handle: *mut c_void,
}

impl PciLockGuard for HardwareMutex {}

impl Drop for HardwareMutex {
    fn drop(&mut self) {
        if !self.handle.is_null() && self.handle != INVALID_HANDLE_VALUE {
            // SAFETY: 仅在成功 acquire 后构造本结构体；释放并关闭一次。
            unsafe {
                let _ = ReleaseMutex(self.handle);
                let _ = CloseHandle(self.handle);
            }
        }
    }
}

fn acquire_pci_mutex() -> Result<HardwareMutex, TemperatureBackendError> {
    let wide = to_wide_null(MUTEX_ACCESS_PCI);
    let access = SYNCHRONIZE | MUTEX_MODIFY_STATE;
    // SAFETY: wide 以 NUL 结尾且存活；先尝试打开已有互斥锁，失败再创建。
    let handle = unsafe {
        let opened = OpenMutexW(access, 0, wide.as_ptr());
        if !opened.is_null() {
            opened
        } else {
            let created = CreateMutexW(std::ptr::null_mut(), 0, wide.as_ptr());
            if created.is_null() {
                let error = GetLastError();
                return Err(map_win32_error(error, "打开/创建 PawnIO Access_PCI 互斥锁"));
            }
            created
        }
    };

    // SAFETY: handle 是有效的互斥锁句柄。
    let wait = unsafe { WaitForSingleObject(handle, HARDWARE_MUTEX_WAIT_MS) };
    if wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED {
        Ok(HardwareMutex { handle })
    } else {
        // SAFETY: 未取得所有权，关闭句柄。
        unsafe {
            let _ = CloseHandle(handle);
        }
        if wait == WAIT_TIMEOUT {
            Err(TemperatureBackendError::Timeout {
                operation: "PawnIO Access_PCI 互斥锁",
                timeout_ms: Some(u64::from(HARDWARE_MUTEX_WAIT_MS)),
            })
        } else {
            Err(TemperatureBackendError::InterfaceError(format!(
                "等待 PawnIO Access_PCI 互斥锁失败（WaitForSingleObject 返回 0x{wait:08X}）"
            )))
        }
    }
}

struct RealPawnIoTransport {
    device: Option<WinDevice>,
}

impl RealPawnIoTransport {
    fn new() -> Self {
        Self { device: None }
    }
}

impl PawnIoTransport for RealPawnIoTransport {
    fn load_module(
        &mut self,
        module_name: &str,
        binary: &[u8],
    ) -> Result<(), TemperatureBackendError> {
        if binary.is_empty() || binary.len() > u32::MAX as usize {
            return Err(TemperatureBackendError::InvalidRequest(format!(
                "PawnIO 模块 `{module_name}` 二进制大小无效（{} 字节）",
                binary.len()
            )));
        }
        if self.device.is_none() {
            self.device = Some(open_pawnio_device()?);
        }
        let Some(device) = &self.device else {
            return Err(TemperatureBackendError::DriverUnavailable(
                "PawnIO 设备打开状态未知".to_owned(),
            ));
        };
        let handle = device.handle;
        let mut bytes_returned = 0_u32;
        // SAFETY: handle 有效；binary 在调用期间存活且长度已限制为 u32。
        let loaded = unsafe {
            DeviceIoControl(
                handle,
                IOCTL_PIO_LOAD_BINARY,
                binary.as_ptr().cast::<c_void>(),
                binary.len() as u32,
                std::ptr::null_mut(),
                0,
                &mut bytes_returned,
                std::ptr::null_mut(),
            )
        };
        if loaded == 0 {
            // SAFETY: 失败后立即读取 last-error；随后关闭设备句柄。
            let error = unsafe { GetLastError() };
            self.device = None;
            return Err(map_win32_error(
                error,
                &format!("加载 PawnIO 模块 {module_name}"),
            ));
        }
        Ok(())
    }

    fn execute(
        &mut self,
        function: &str,
        input: &[u64],
    ) -> Result<Vec<u64>, TemperatureBackendError> {
        let Some(device) = &self.device else {
            return Err(TemperatureBackendError::DriverUnavailable(
                "PawnIO 模块尚未加载（设备未打开）".to_owned(),
            ));
        };
        let handle = device.handle;
        let encoded = encode_execute_input(function, input)?;
        let mut raw_out = [0u64; 1];
        let mut bytes_returned = 0_u32;
        // SAFETY: handle 有效；输入/输出缓冲区在调用期间存活且大小准确。
        let executed = unsafe {
            DeviceIoControl(
                handle,
                IOCTL_PIO_EXECUTE_FN,
                encoded.as_ptr().cast::<c_void>(),
                encoded.len() as u32,
                raw_out.as_mut_ptr().cast::<c_void>(),
                std::mem::size_of_val(&raw_out) as u32,
                &mut bytes_returned,
                std::ptr::null_mut(),
            )
        };
        if executed == 0 {
            // SAFETY: 只读获取当前线程的 last-error。
            let error = unsafe { GetLastError() };
            return Err(map_win32_error(
                error,
                &format!("执行 PawnIO 函数 {function}"),
            ));
        }
        if bytes_returned as usize > std::mem::size_of_val(&raw_out) {
            return Err(TemperatureBackendError::ParseError(format!(
                "PawnIO 输出长度 {bytes_returned} 超过缓冲区大小 {}",
                std::mem::size_of_val(&raw_out)
            )));
        }

        let mut raw_bytes = Vec::with_capacity(bytes_returned as usize);
        for word in raw_out {
            raw_bytes.extend_from_slice(&word.to_le_bytes());
        }
        let mut decoded = [0u64; 1];
        let count = decode_execute_output(&raw_bytes[..bytes_returned as usize], &mut decoded)?;
        Ok(decoded[..count].to_vec())
    }

    fn acquire_pci_lock(&mut self) -> Result<Box<dyn PciLockGuard>, TemperatureBackendError> {
        Ok(Box::new(acquire_pci_mutex()?))
    }
}

// --- 后端实现 ----------------------------------------------------------------

enum ModuleSource {
    /// 从标准安装目录查找官方模块二进制。
    Auto,
    /// 调用方显式指定的官方模块 `.bin` 路径。
    Path(PathBuf),
    /// 测试用内存模块（不访问文件系统/真实设备）。
    #[cfg(test)]
    InMemory { name: String, bytes: Vec<u8> },
}

/// PawnIO 签名驱动 CPU 温度后端。
pub struct PawnIoTemperatureBackend {
    transport: Box<dyn PawnIoTransport>,
    module_source: ModuleSource,
    loaded_vendor: Option<CpuVendorKind>,
    #[cfg(test)]
    vendor_override: Option<CpuVendorKind>,
}

impl PawnIoTemperatureBackend {
    /// 创建后端；构造函数不打开 PawnIO 设备、不加载模块，首次 `read` 才访问驱动。
    pub fn new() -> Self {
        Self {
            transport: Box::new(RealPawnIoTransport::new()),
            module_source: ModuleSource::Auto,
            loaded_vendor: None,
            #[cfg(test)]
            vendor_override: None,
        }
    }

    /// 创建后端并显式指定官方签名模块 `.bin` 文件路径（如 `IntelMSR.bin` / `AMDFamily17.bin`）。
    pub fn with_module_path(path: impl Into<PathBuf>) -> Self {
        Self {
            transport: Box::new(RealPawnIoTransport::new()),
            module_source: ModuleSource::Path(path.into()),
            loaded_vendor: None,
            #[cfg(test)]
            vendor_override: None,
        }
    }

    #[cfg(test)]
    fn with_mock(
        transport: Box<dyn PawnIoTransport>,
        vendor: CpuVendorKind,
        module_name: &str,
        module_bytes: &[u8],
    ) -> Self {
        Self {
            transport,
            module_source: ModuleSource::InMemory {
                name: module_name.to_owned(),
                bytes: module_bytes.to_vec(),
            },
            loaded_vendor: None,
            vendor_override: Some(vendor),
        }
    }

    fn resolve_module_bytes(
        &self,
        vendor: CpuVendorKind,
    ) -> Result<(String, Vec<u8>), TemperatureBackendError> {
        match &self.module_source {
            ModuleSource::Auto => {
                let Some(file_name) = module_file_name(vendor) else {
                    return Err(TemperatureBackendError::UnsupportedHardware(
                        "当前 CPU 厂商不在 PawnIO 官方模块支持范围内".to_owned(),
                    ));
                };
                let path = locate_installed_module(file_name)?;
                let bytes = std::fs::read(&path).map_err(|error| {
                    TemperatureBackendError::DriverUnavailable(format!(
                        "无法读取 PawnIO 模块 {}：{error}",
                        path.display()
                    ))
                })?;
                Ok((file_name.to_owned(), bytes))
            }
            ModuleSource::Path(path) => {
                let bytes = std::fs::read(path).map_err(|error| {
                    TemperatureBackendError::DriverUnavailable(format!(
                        "无法读取 PawnIO 模块 {}：{error}",
                        path.display()
                    ))
                })?;
                let name = path
                    .file_name()
                    .and_then(|name| name.to_str())
                    .filter(|name| !name.is_empty())
                    .unwrap_or("PawnIO-module.bin")
                    .to_owned();
                Ok((name, bytes))
            }
            #[cfg(test)]
            ModuleSource::InMemory { name, bytes } => Ok((name.clone(), bytes.clone())),
        }
    }
}

impl Default for PawnIoTemperatureBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl TemperatureBackend for PawnIoTemperatureBackend {
    fn id(&self) -> &'static str {
        "pawnio"
    }

    fn read(
        &mut self,
        _request: &TemperatureRequest,
    ) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
        let vendor = match self.loaded_vendor {
            Some(vendor) => vendor,
            None => {
                #[cfg(test)]
                let vendor = self.vendor_override.unwrap_or_else(detect_cpu_vendor);
                #[cfg(not(test))]
                let vendor = detect_cpu_vendor();
                if vendor == CpuVendorKind::Unsupported {
                    return Err(TemperatureBackendError::UnsupportedHardware(
                        "PawnIO CPU 温度仅支持 x86_64 Intel/AMD 处理器（未知厂商或非 x86_64）"
                            .to_owned(),
                    ));
                }
                let (module_name, bytes) = self.resolve_module_bytes(vendor)?;
                self.transport.load_module(&module_name, &bytes)?;
                self.loaded_vendor = Some(vendor);
                vendor
            }
        };
        read_cpu_temperature(self.transport.as_mut(), vendor)
    }
}

fn locate_installed_module(file_name: &str) -> Result<PathBuf, TemperatureBackendError> {
    let mut directories = Vec::new();
    for variable in ["ProgramFiles", "ProgramW6432"] {
        if let Some(program_files) = std::env::var_os(variable) {
            let base = PathBuf::from(program_files).join("PawnIO");
            directories.push(base.join("modules"));
            directories.push(base);
        }
    }
    for directory in directories {
        let candidate = directory.join(file_name);
        if candidate.is_file() {
            return Ok(candidate);
        }
    }
    Err(TemperatureBackendError::DriverUnavailable(format!(
        "未找到 PawnIO 官方模块 `{file_name}`（已检查 %ProgramFiles%\\PawnIO\\modules 与 %ProgramFiles%\\PawnIO）；\
         请先安装 PawnIO 签名驱动与对应官方模块，或使用 PawnIoTemperatureBackend::with_module_path 指定官方模块 .bin 文件"
    )))
}

fn read_cpu_temperature(
    transport: &mut dyn PawnIoTransport,
    vendor: CpuVendorKind,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    match vendor {
        CpuVendorKind::Intel => read_intel_temperatures(transport),
        CpuVendorKind::Amd => read_amd_temperatures(transport),
        CpuVendorKind::Unsupported => Err(TemperatureBackendError::UnsupportedHardware(
            "PawnIO CPU 温度仅支持 Intel/AMD 处理器".to_owned(),
        )),
    }
}

fn execute_single(
    transport: &mut dyn PawnIoTransport,
    function: &str,
    input: &[u64],
    operation: &str,
) -> Result<u64, TemperatureBackendError> {
    let output = transport.execute(function, input)?;
    match output.first() {
        Some(value) => Ok(*value),
        None => Err(TemperatureBackendError::ParseError(format!(
            "{operation}：PawnIO 函数 `{function}` 未返回任何 u64 数据"
        ))),
    }
}

fn cpu_reading(label: &str, temperature_c: f32) -> TemperatureReading {
    TemperatureReading {
        target: TemperatureTarget::Cpu,
        label: label.to_owned(),
        temperature_c,
        source: TemperatureSource::PawnIo,
        is_core_temperature: true,
    }
}

fn read_intel_temperatures(
    transport: &mut dyn PawnIoTransport,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    let target_raw = execute_single(
        transport,
        "ioctl_read_msr",
        &[MSR_IA32_TEMPERATURE_TARGET],
        "读取 Intel MSR_IA32_TEMPERATURE_TARGET",
    )?;
    let tjmax_c = decode_intel_tjmax(target_raw);

    let mut readings = Vec::new();
    let mut invalid_sensors = 0_usize;
    let mut deferred_error: Option<TemperatureBackendError> = None;

    for (label, msr) in [
        ("CPU Package", MSR_IA32_PACKAGE_THERM_STATUS),
        ("CPU Core", MSR_IA32_THERM_STATUS),
    ] {
        match execute_single(
            transport,
            "ioctl_read_msr",
            &[msr],
            &format!("读取 Intel {label} 温度状态"),
        ) {
            Ok(status) => match decode_intel_therm_status(tjmax_c, status) {
                Some(temperature_c) => readings.push(cpu_reading(label, temperature_c)),
                None => invalid_sensors += 1,
            },
            Err(error) => {
                // 权限/驱动/超时/平台错误优先直接返回；传感器级不支持错误可以先尝试另一个传感器。
                if matches!(
                    error,
                    TemperatureBackendError::PermissionDenied(_)
                        | TemperatureBackendError::DriverUnavailable(_)
                        | TemperatureBackendError::Timeout { .. }
                        | TemperatureBackendError::UnsupportedPlatform(_)
                ) {
                    return Err(error);
                }
                invalid_sensors += 1;
                if deferred_error.is_none() {
                    deferred_error = Some(error);
                }
            }
        }
    }

    if !readings.is_empty() {
        return Ok(readings);
    }
    if let Some(error) = deferred_error {
        return Err(error);
    }
    Err(TemperatureBackendError::InvalidReading(format!(
        "Intel MSR 温度状态无效（bit31 未置位或读数 0°C/越界，共 {invalid_sensors} 个传感器）"
    )))
}

fn read_amd_temperatures(
    transport: &mut dyn PawnIoTransport,
) -> Result<Vec<TemperatureReading>, TemperatureBackendError> {
    // 官方 AMDFamily17 模块要求访问 SMN（PCI 0:0:0 索引/数据寄存器）时持有 Access_PCI 锁。
    let _pci_lock = transport.acquire_pci_lock()?;
    let raw = execute_single(
        transport,
        "ioctl_read_smn",
        &[SMN_THM_TCON_CUR_TMP],
        "读取 AMD SMN THM_TCON_CUR_TMP",
    )?;
    let raw_u32 = u32::try_from(raw).map_err(|_| {
        TemperatureBackendError::ParseError(format!("AMD SMN 返回值超出 u32 范围：0x{raw:X}"))
    })?;
    let Some(temperature_c) = decode_amd_tctl(raw_u32) else {
        return Err(TemperatureBackendError::InvalidReading(format!(
            "AMD SMN 返回无效 Tctl 原始值 0x{raw_u32:08X}（0/全 1/0°C 或越界）"
        )));
    };
    Ok(vec![cpu_reading("CPU (Tctl)", temperature_c)])
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::collections::VecDeque;
    use std::rc::Rc;

    struct MockLock;
    impl PciLockGuard for MockLock {}

    #[derive(Default)]
    struct MockState {
        load_calls: usize,
        loaded_name: Option<String>,
        loaded_bytes: Option<Vec<u8>>,
        execute_calls: Vec<(String, Vec<u64>)>,
        lock_calls: usize,
    }

    struct MockTransport {
        load_result: Option<TemperatureBackendError>,
        responses: VecDeque<Result<Vec<u64>, TemperatureBackendError>>,
        lock_error: Option<TemperatureBackendError>,
        state: Rc<RefCell<MockState>>,
    }

    impl MockTransport {
        fn new(
            responses: Vec<Result<Vec<u64>, TemperatureBackendError>>,
        ) -> (Self, Rc<RefCell<MockState>>) {
            let state = Rc::new(RefCell::new(MockState::default()));
            (
                Self {
                    load_result: None,
                    responses: VecDeque::from(responses),
                    lock_error: None,
                    state: state.clone(),
                },
                state,
            )
        }
    }

    impl PawnIoTransport for MockTransport {
        fn load_module(
            &mut self,
            module_name: &str,
            binary: &[u8],
        ) -> Result<(), TemperatureBackendError> {
            let mut state = self.state.borrow_mut();
            state.load_calls += 1;
            if let Some(error) = self.load_result.take() {
                return Err(error);
            }
            state.loaded_name = Some(module_name.to_owned());
            state.loaded_bytes = Some(binary.to_vec());
            Ok(())
        }

        fn execute(
            &mut self,
            function: &str,
            input: &[u64],
        ) -> Result<Vec<u64>, TemperatureBackendError> {
            self.state
                .borrow_mut()
                .execute_calls
                .push((function.to_owned(), input.to_vec()));
            self.responses.pop_front().unwrap_or_else(|| {
                Err(TemperatureBackendError::DriverUnavailable(
                    "mock 没有更多 execute 响应".to_owned(),
                ))
            })
        }

        fn acquire_pci_lock(&mut self) -> Result<Box<dyn PciLockGuard>, TemperatureBackendError> {
            self.state.borrow_mut().lock_calls += 1;
            if let Some(error) = self.lock_error.take() {
                return Err(error);
            }
            Ok(Box::new(MockLock))
        }
    }

    fn request() -> TemperatureRequest {
        TemperatureRequest::default()
    }

    fn intel_valid_responses() -> Vec<Result<Vec<u64>, TemperatureBackendError>> {
        vec![
            Ok(vec![(105_u64) << 16]),
            Ok(vec![(1_u64 << 31) | (40_u64 << 16)]),
            Ok(vec![(1_u64 << 31) | (45_u64 << 16)]),
        ]
    }

    fn amd_raw_tctl(temp_c: f32, with_offset_bit: bool) -> u32 {
        let base = if with_offset_bit {
            ((temp_c + 49.0) / 0.125).round() as u32
        } else {
            (temp_c / 0.125).round() as u32
        };
        let mut value = base << 21;
        if with_offset_bit {
            value |= 1 << 19;
        }
        value
    }

    #[test]
    fn protocol_constants_match_official_header() {
        assert_eq!(PAWNIO_DEVICE_TYPE, 41394);
        assert_eq!(IOCTL_PIO_LOAD_BINARY, 0xA1B2_2084);
        assert_eq!(IOCTL_PIO_EXECUTE_FN, 0xA1B2_2104);
        assert_eq!(IOCTL_PIO_LOAD_BINARY, (41394 << 16) | (0x821 << 2));
        assert_eq!(IOCTL_PIO_EXECUTE_FN, (41394 << 16) | (0x841 << 2));
    }

    #[test]
    fn execute_input_packs_null_padded_name_and_little_endian_arguments() {
        let encoded = encode_execute_input("ioctl_read_msr", &[0x1A2]).expect("编码应成功");
        assert_eq!(encoded.len(), 40);
        assert_eq!(&encoded[..14], b"ioctl_read_msr");
        assert!(encoded[14..32].iter().all(|byte| *byte == 0));
        assert_eq!(&encoded[32..40], &0x1A2_u64.to_le_bytes());

        let two_args = encode_execute_input("fn", &[1, 0x0102_0304_0506_0708]).expect("编码应成功");
        assert_eq!(two_args.len(), 48);
        assert_eq!(&two_args[32..40], &1_u64.to_le_bytes());
        assert_eq!(&two_args[40..48], &0x0102_0304_0506_0708_u64.to_le_bytes());
    }

    #[test]
    fn execute_input_rejects_invalid_function_names() {
        assert!(matches!(
            encode_execute_input("", &[]),
            Err(TemperatureBackendError::InvalidRequest(_))
        ));
        assert!(matches!(
            encode_execute_input(&"a".repeat(32), &[]),
            Err(TemperatureBackendError::InvalidRequest(_))
        ));
        assert!(matches!(
            encode_execute_input("a\0b", &[]),
            Err(TemperatureBackendError::InvalidRequest(_))
        ));
        assert!(matches!(
            encode_execute_input("函数", &[]),
            Err(TemperatureBackendError::InvalidRequest(_))
        ));
        // 31 字节（不含 NUL）是允许的最大长度。
        assert!(encode_execute_input(&"a".repeat(31), &[]).is_ok());
    }

    #[test]
    fn execute_output_decoding_handles_alignment_and_capacity() {
        let mut out = [0_u64; 2];
        let count =
            decode_execute_output(&[1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0], &mut out)
                .expect("解码应成功");
        assert_eq!(count, 2);
        assert_eq!(out, [1, 2]);

        assert!(matches!(
            decode_execute_output(&[0_u8; 7], &mut out),
            Err(TemperatureBackendError::ParseError(_))
        ));
        assert!(matches!(
            decode_execute_output(&[0_u8; 24], &mut out),
            Err(TemperatureBackendError::ParseError(_))
        ));
    }

    #[test]
    fn win32_errors_map_to_explicit_categories() {
        assert!(matches!(
            map_win32_error(2, "open"),
            TemperatureBackendError::DriverUnavailable(_)
        ));
        assert!(matches!(
            map_win32_error(3, "open"),
            TemperatureBackendError::DriverUnavailable(_)
        ));
        assert!(matches!(
            map_win32_error(5, "open"),
            TemperatureBackendError::PermissionDenied(_)
        ));
        assert!(matches!(
            map_win32_error(1314, "open"),
            TemperatureBackendError::PermissionDenied(_)
        ));
        assert!(matches!(
            map_win32_error(1, "ioctl"),
            TemperatureBackendError::UnsupportedHardware(_)
        ));
        assert!(matches!(
            map_win32_error(50, "ioctl"),
            TemperatureBackendError::UnsupportedHardware(_)
        ));
        let other = map_win32_error(87, "ioctl");
        assert!(matches!(other, TemperatureBackendError::InterfaceError(_)));
        assert!(other.to_string().contains("87"));
    }

    #[test]
    fn cpu_vendor_bytes_and_module_selection() {
        assert_eq!(
            cpu_vendor_from_bytes(b"GeniuneIntel"),
            CpuVendorKind::Unsupported
        );
        assert_eq!(cpu_vendor_from_bytes(b"GenuineIntel"), CpuVendorKind::Intel);
        assert_eq!(cpu_vendor_from_bytes(b"AuthenticAMD"), CpuVendorKind::Amd);
        assert_eq!(
            cpu_vendor_from_bytes(b"UnknownVendo"),
            CpuVendorKind::Unsupported
        );
        assert_eq!(module_file_name(CpuVendorKind::Intel), Some("IntelMSR.bin"));
        assert_eq!(
            module_file_name(CpuVendorKind::Amd),
            Some("AMDFamily17.bin")
        );
        assert_eq!(module_file_name(CpuVendorKind::Unsupported), None);
    }

    #[test]
    fn decodes_intel_tjmax_and_temperature_status_including_invalid_values() {
        assert_eq!(decode_intel_tjmax(0), 100.0);
        assert_eq!(decode_intel_tjmax(105_u64 << 16), 105.0);
        assert_eq!(decode_intel_tjmax((95_u64 << 16) | 0xFF), 95.0);

        assert_eq!(decode_intel_therm_status(100.0, 35_u64 << 16), None);
        assert_eq!(
            decode_intel_therm_status(100.0, (1_u64 << 31) | (35_u64 << 16)),
            Some(65.0)
        );
        // delta=100 => 0°C 无效。
        assert_eq!(
            decode_intel_therm_status(100.0, (1_u64 << 31) | (100_u64 << 16)),
            None
        );
        // 负温度/越界无效。
        assert_eq!(
            decode_intel_therm_status(100.0, (1_u64 << 31) | (120_u64 << 16)),
            None
        );
        assert_eq!(
            decode_intel_therm_status(105.0, (1_u64 << 31) | (35_u64 << 16)),
            Some(70.0)
        );
    }

    #[test]
    fn decodes_amd_tctl_and_rejects_invalid_raw_values() {
        assert_eq!(decode_amd_tctl(0), None);
        assert_eq!(decode_amd_tctl(u32::MAX), None);
        assert_eq!(decode_amd_tctl(520_u32 << 21), Some(65.0));
        assert_eq!(decode_amd_tctl((912_u32 << 21) | (1_u32 << 19)), Some(65.0));
        // 0°C 与越界值无效。
        assert_eq!(decode_amd_tctl(1), None);
        assert_eq!(decode_amd_tctl((2047_u32 << 21) | (1_u32 << 19)), None);
    }

    #[test]
    fn intel_backend_reads_package_and_core_with_source_and_caches_module_load() {
        let (transport, state) = MockTransport::new(intel_valid_responses());
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"official-module-bytes",
        );
        let readings = backend.read(&request()).expect("应读取 Intel 温度");
        assert_eq!(readings.len(), 2);
        assert_eq!(readings[0].label, "CPU Package");
        assert_eq!(readings[0].temperature_c, 65.0);
        assert_eq!(readings[0].source, TemperatureSource::PawnIo);
        assert_eq!(readings[0].target, TemperatureTarget::Cpu);
        assert!(readings[0].is_core_temperature);
        assert_eq!(readings[1].label, "CPU Core");
        assert_eq!(readings[1].temperature_c, 60.0);

        let state_ref = state.borrow();
        assert_eq!(state_ref.load_calls, 1);
        assert_eq!(state_ref.loaded_name.as_deref(), Some("IntelMSR.bin"));
        assert_eq!(
            state_ref.loaded_bytes.as_deref(),
            Some(&b"official-module-bytes"[..])
        );
        assert_eq!(
            state_ref.execute_calls,
            vec![
                (
                    "ioctl_read_msr".to_owned(),
                    vec![MSR_IA32_TEMPERATURE_TARGET]
                ),
                (
                    "ioctl_read_msr".to_owned(),
                    vec![MSR_IA32_PACKAGE_THERM_STATUS]
                ),
                ("ioctl_read_msr".to_owned(), vec![MSR_IA32_THERM_STATUS]),
            ]
        );
        drop(state_ref);

        // 第二次读取不应重新加载模块（六次 execute 响应供两轮读取使用）。
        let mut repeated = intel_valid_responses();
        repeated.extend(intel_valid_responses());
        let (transport2, state2) = MockTransport::new(repeated);
        let mut backend2 = PawnIoTemperatureBackend::with_mock(
            Box::new(transport2),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let _ = backend2.read(&request()).expect("首次读取应成功");
        let _ = backend2.read(&request()).expect("第二次读取应成功");
        assert_eq!(state2.borrow().load_calls, 1);
    }

    #[test]
    fn intel_zero_or_invalid_status_returns_invalid_reading() {
        let responses = vec![
            Ok(vec![100_u64 << 16]),
            // delta=100 -> 0°C
            Ok(vec![(1_u64 << 31) | (100_u64 << 16)]),
            // bit31 未置位
            Ok(vec![(120_u64 << 16)]),
        ];
        let (transport, state) = MockTransport::new(responses);
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let error = backend.read(&request()).expect_err("0°C/无效状态必须报错");
        assert!(matches!(error, TemperatureBackendError::InvalidReading(_)));
        assert!(error.to_string().contains("2"));
        assert_eq!(state.borrow().load_calls, 1);
    }

    #[test]
    fn intel_skips_invalid_sensor_when_other_sensor_is_valid() {
        let responses = vec![
            Ok(vec![100_u64 << 16]),
            Ok(vec![100_u64 << 16]),                  // package 0°C 无效
            Ok(vec![(1_u64 << 31) | (40_u64 << 16)]), // core 60°C 有效
        ];
        let (transport, _) = MockTransport::new(responses);
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let readings = backend.read(&request()).expect("应保留有效 Core 读数");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].label, "CPU Core");
        assert_eq!(readings[0].temperature_c, 60.0);
    }

    #[test]
    fn amd_backend_acquires_access_pci_lock_and_decodes_tctl() {
        let (transport, state) =
            MockTransport::new(vec![Ok(vec![u64::from(amd_raw_tctl(60.0, false))])]);
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Amd,
            "AMDFamily17.bin",
            b"amd-module",
        );
        let readings = backend.read(&request()).expect("应读取 AMD Tctl");
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].label, "CPU (Tctl)");
        assert_eq!(readings[0].temperature_c, 60.0);
        assert_eq!(readings[0].source, TemperatureSource::PawnIo);
        assert!(readings[0].is_core_temperature);
        let state_ref = state.borrow();
        assert_eq!(state_ref.load_calls, 1);
        assert_eq!(state_ref.loaded_name.as_deref(), Some("AMDFamily17.bin"));
        assert_eq!(state_ref.lock_calls, 1);
        assert_eq!(
            state_ref.execute_calls,
            vec![("ioctl_read_smn".to_owned(), vec![SMN_THM_TCON_CUR_TMP])]
        );
        drop(state_ref);

        // bit19 置位的 49°C 偏置路径也必须正确解码。
        let (transport_with_offset, _) =
            MockTransport::new(vec![Ok(vec![u64::from(amd_raw_tctl(65.0, true))])]);
        let mut backend_with_offset = PawnIoTemperatureBackend::with_mock(
            Box::new(transport_with_offset),
            CpuVendorKind::Amd,
            "AMDFamily17.bin",
            b"amd-module",
        );
        let readings = backend_with_offset
            .read(&request())
            .expect("应解码带偏置的 Tctl");
        assert_eq!(readings[0].temperature_c, 65.0);
    }

    #[test]
    fn amd_zero_and_out_of_range_smn_value_return_invalid_reading() {
        for raw in [0_u32, u32::MAX, (2047_u32 << 21) | (1 << 19)] {
            let (transport, _) = MockTransport::new(vec![Ok(vec![u64::from(raw)])]);
            let mut backend = PawnIoTemperatureBackend::with_mock(
                Box::new(transport),
                CpuVendorKind::Amd,
                "AMDFamily17.bin",
                b"amd-module",
            );
            let error = backend.read(&request()).expect_err("无效 SMN 值必须报错");
            assert!(
                matches!(error, TemperatureBackendError::InvalidReading(_)),
                "raw={raw:#X}, error={error:?}"
            );
        }
    }

    #[test]
    fn permission_driver_timeout_and_unsupported_errors_are_explicit() {
        // 加载模块权限不足。
        let (mut transport, state) = MockTransport::new(Vec::new());
        transport.load_result = Some(TemperatureBackendError::PermissionDenied(
            "mock 权限".to_owned(),
        ));
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let error = backend.read(&request()).expect_err("权限错误应返回");
        assert!(matches!(
            error,
            TemperatureBackendError::PermissionDenied(_)
        ));
        assert_eq!(state.borrow().load_calls, 1);

        // 执行超时。
        let (transport, _) = MockTransport::new(vec![Err(TemperatureBackendError::Timeout {
            operation: "mock execute",
            timeout_ms: Some(2000),
        })]);
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let error = backend.read(&request()).expect_err("超时应返回");
        assert!(matches!(error, TemperatureBackendError::Timeout { .. }));

        // 两个 Intel 传感器均报不支持，返回 UnsupportedHardware。
        let (transport, _) = MockTransport::new(vec![
            Ok(vec![100_u64 << 16]),
            Err(TemperatureBackendError::UnsupportedHardware(
                "包温度不支持".to_owned(),
            )),
            Err(TemperatureBackendError::UnsupportedHardware(
                "核心温度不支持".to_owned(),
            )),
        ]);
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let error = backend.read(&request()).expect_err("不支持错误应返回");
        assert!(matches!(
            error,
            TemperatureBackendError::UnsupportedHardware(_)
        ));

        // AMD Access_PCI 互斥锁超时。
        let (mut transport, state) = MockTransport::new(Vec::new());
        transport.lock_error = Some(TemperatureBackendError::Timeout {
            operation: "Access_PCI",
            timeout_ms: Some(100),
        });
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Amd,
            "AMDFamily17.bin",
            b"amd",
        );
        let error = backend.read(&request()).expect_err("锁超时应返回");
        assert!(matches!(error, TemperatureBackendError::Timeout { .. }));
        assert_eq!(state.borrow().lock_calls, 1);

        // 未知 CPU 厂商不支持且不触碰传输层。
        let (transport, state) = MockTransport::new(Vec::new());
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Unsupported,
            "unsupported",
            b"bytes",
        );
        let error = backend.read(&request()).expect_err("未知厂商应报错");
        assert!(matches!(
            error,
            TemperatureBackendError::UnsupportedHardware(_)
        ));
        assert_eq!(state.borrow().load_calls, 0);
    }

    #[test]
    fn load_module_driver_unavailable_propagates() {
        let (mut transport, _) = MockTransport::new(Vec::new());
        transport.load_result = Some(TemperatureBackendError::DriverUnavailable(
            "PawnIO 设备不存在".to_owned(),
        ));
        let mut backend = PawnIoTemperatureBackend::with_mock(
            Box::new(transport),
            CpuVendorKind::Intel,
            "IntelMSR.bin",
            b"bytes",
        );
        let error = backend.read(&request()).expect_err("驱动缺失应返回");
        assert!(matches!(
            error,
            TemperatureBackendError::DriverUnavailable(_)
        ));
    }

    #[test]
    fn backend_construction_is_inert_and_id_is_pawnio() {
        let backend = PawnIoTemperatureBackend::with_module_path("IntelMSR.bin");
        assert_eq!(backend.id(), "pawnio");
        assert!(backend.loaded_vendor.is_none());
        let backend = PawnIoTemperatureBackend::new();
        assert_eq!(backend.id(), "pawnio");
        assert!(backend.loaded_vendor.is_none());
    }

    #[test]
    #[ignore = "需要本机已安装 PawnIO 签名驱动与官方模块二进制，且通常需要管理员权限；默认测试不触碰真实设备"]
    fn real_pawnio_smoke() {
        let mut backend = PawnIoTemperatureBackend::new();
        match backend.read(&request()) {
            Ok(readings) => {
                assert!(!readings.is_empty());
                for reading in readings {
                    assert!(reading.temperature_c > 0.0 && reading.temperature_c <= 150.0);
                    assert_eq!(reading.source, TemperatureSource::PawnIo);
                }
            }
            Err(error) => {
                eprintln!("PawnIO 真实冒烟测试未取得温度（未安装驱动/模块或权限不足）：{error}");
            }
        }
    }
}
