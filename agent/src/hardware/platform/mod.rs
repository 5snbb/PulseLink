//! 平台相关的只读采集逻辑。
//!
//! - 电池：Windows（`GetSystemPowerStatus`）与 Linux（`/sys/class/power_supply`）。
//! - 温度：已迁移为独立的可选后端模块 `hardware::temperature_backends`，默认全部关闭，
//!   不接入默认快照采集。
//!
//! 所有平台分支均通过 `#[cfg(target_os = "...")]` 隔离，不会执行提权命令。

use crate::hardware::types::BatteryInfo;

#[cfg(target_os = "linux")]
mod battery_linux;
#[cfg(target_os = "windows")]
mod battery_windows;

/// 电池读取结果。
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum BatteryRead {
    /// 检测到电池并返回数据。
    Present(BatteryInfo),
    /// 当前设备没有电池（如台式机/虚拟机），属于正常情况。
    Absent,
    /// 当前平台尚未实现电池采集。
    #[cfg(not(any(target_os = "windows", target_os = "linux")))]
    Unsupported,
    /// 读取失败，需要降级并在快照中记录 warning。
    Failed(String),
}

#[cfg(target_os = "windows")]
pub(crate) fn read_battery() -> BatteryRead {
    battery_windows::read_battery()
}

#[cfg(target_os = "linux")]
pub(crate) fn read_battery() -> BatteryRead {
    battery_linux::read_battery()
}

#[cfg(not(any(target_os = "windows", target_os = "linux")))]
pub(crate) fn read_battery() -> BatteryRead {
    BatteryRead::Unsupported
}
