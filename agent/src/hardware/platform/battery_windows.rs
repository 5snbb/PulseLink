//! Windows 电池采集：调用只读 Win32 API `GetSystemPowerStatus`。
//!
//! 该接口不需要管理员权限，不修改任何系统电源策略。

use super::BatteryRead;
use crate::hardware::types::BatteryInfo;

/// 对应 Win32 `SYSTEM_POWER_STATUS` 结构体（`winbase.h`）。
#[repr(C)]
#[derive(Default)]
struct SystemPowerStatus {
    ac_line_status: u8,
    battery_flag: u8,
    battery_life_percent: u8,
    system_status_flag: u8,
    battery_life_time: u32,
    battery_full_life_time: u32,
}

#[link(name = "kernel32")]
unsafe extern "system" {
    /// <https://learn.microsoft.com/windows/win32/api/winbase/nf-winbase-getsystpowerstatus>
    fn GetSystemPowerStatus(status: *mut SystemPowerStatus) -> i32;
}

const BATTERY_FLAG_CHARGING: u8 = 0x08;
const BATTERY_FLAG_NO_SYSTEM_BATTERY: u8 = 0x80;
const BATTERY_FLAG_UNKNOWN: u8 = 0xFF;

const AC_LINE_OFFLINE: u8 = 0x00;
const AC_LINE_ONLINE: u8 = 0x01;
#[cfg(test)]
const AC_LINE_UNKNOWN: u8 = 0xFF;

const UNKNOWN_BYTE: u8 = 0xFF;
const UNKNOWN_DWORD: u32 = u32::MAX;

pub(crate) fn read_battery() -> BatteryRead {
    let mut status = SystemPowerStatus::default();
    // SAFETY: `status` 是有效的可写结构体指针；GetSystemPowerStatus 只写入该结构体，
    // 不持有指针，也不修改系统状态。
    let ok = unsafe { GetSystemPowerStatus(&mut status) };
    if ok == 0 {
        return BatteryRead::Failed("GetSystemPowerStatus 调用失败".to_owned());
    }
    interpret(&status)
}

/// 将 Win32 `SYSTEM_POWER_STATUS` 原始字段映射为 [`BatteryRead`]。
///
/// 抽成纯函数便于在不依赖本机电池硬件的情况下测试边界逻辑。
fn interpret(status: &SystemPowerStatus) -> BatteryRead {
    // 电池标志与电量均未知：无法判断是否存在电池，按读取失败降级。
    if status.battery_flag == BATTERY_FLAG_UNKNOWN && status.battery_life_percent == UNKNOWN_BYTE {
        return BatteryRead::Failed("系统未返回有效的电池状态".to_owned());
    }

    // 没有安装电池（台式机/虚拟机）属于正常情况，不算降级。
    if status.battery_flag & BATTERY_FLAG_NO_SYSTEM_BATTERY != 0 {
        return BatteryRead::Absent;
    }

    let percentage = if status.battery_life_percent <= 100 {
        Some(f32::from(status.battery_life_percent))
    } else {
        None
    };

    let charging = if status.battery_flag == BATTERY_FLAG_UNKNOWN {
        None
    } else {
        Some(status.battery_flag & BATTERY_FLAG_CHARGING != 0)
    };

    let plugged_in = match status.ac_line_status {
        AC_LINE_ONLINE => Some(true),
        AC_LINE_OFFLINE => Some(false),
        _ => None,
    };

    let time_to_empty_secs = if charging == Some(true)
        || status.battery_life_time == UNKNOWN_DWORD
        || status.battery_life_time == 0
    {
        None
    } else {
        Some(u64::from(status.battery_life_time))
    };

    let time_to_full_secs = if charging == Some(true)
        && status.battery_full_life_time != UNKNOWN_DWORD
        && status.battery_full_life_time > 0
    {
        Some(u64::from(status.battery_full_life_time))
    } else {
        None
    };

    BatteryRead::Present(BatteryInfo {
        // GetSystemPowerStatus 不提供电池名称。
        name: None,
        percentage,
        charging,
        plugged_in,
        time_to_empty_secs,
        time_to_full_secs,
        // GetSystemPowerStatus 不提供设计容量/健康度。
        health_percent: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn status_with(
        ac_line_status: u8,
        battery_flag: u8,
        battery_life_percent: u8,
        battery_life_time: u32,
        battery_full_life_time: u32,
    ) -> SystemPowerStatus {
        SystemPowerStatus {
            ac_line_status,
            battery_flag,
            battery_life_percent,
            system_status_flag: 0,
            battery_life_time,
            battery_full_life_time,
        }
    }

    #[test]
    fn no_battery_is_absent() {
        let status = status_with(AC_LINE_ONLINE, BATTERY_FLAG_NO_SYSTEM_BATTERY, 255, 0, 0);
        assert_eq!(interpret(&status), BatteryRead::Absent);
    }

    #[test]
    fn all_unknown_is_failed() {
        let status = status_with(AC_LINE_UNKNOWN, BATTERY_FLAG_UNKNOWN, UNKNOWN_BYTE, 0, 0);
        assert!(matches!(interpret(&status), BatteryRead::Failed(_)));
    }

    #[test]
    fn discharging_battery_is_mapped() {
        let status = status_with(AC_LINE_OFFLINE, 0, 80, 7200, 0);
        match interpret(&status) {
            BatteryRead::Present(info) => {
                assert_eq!(info.name, None);
                assert_eq!(info.percentage, Some(80.0));
                assert_eq!(info.charging, Some(false));
                assert_eq!(info.plugged_in, Some(false));
                assert_eq!(info.time_to_empty_secs, Some(7200));
                assert_eq!(info.time_to_full_secs, None);
                assert_eq!(info.health_percent, None);
            }
            other => panic!("期望 Present，实际 {other:?}"),
        }
    }

    #[test]
    fn charging_battery_is_mapped() {
        let status = status_with(AC_LINE_ONLINE, 0x08, 50, UNKNOWN_DWORD, 3600);
        match interpret(&status) {
            BatteryRead::Present(info) => {
                assert_eq!(info.percentage, Some(50.0));
                assert_eq!(info.charging, Some(true));
                assert_eq!(info.plugged_in, Some(true));
                assert_eq!(info.time_to_empty_secs, None);
                assert_eq!(info.time_to_full_secs, Some(3600));
            }
            other => panic!("期望 Present，实际 {other:?}"),
        }
    }

    #[test]
    fn unknown_percentage_is_none_not_zero() {
        let status = status_with(
            AC_LINE_UNKNOWN,
            0,
            UNKNOWN_BYTE,
            UNKNOWN_DWORD,
            UNKNOWN_DWORD,
        );
        match interpret(&status) {
            BatteryRead::Present(info) => {
                assert_eq!(info.percentage, None);
                assert_eq!(info.charging, Some(false));
                assert_eq!(info.plugged_in, None);
                assert_eq!(info.time_to_empty_secs, None);
                assert_eq!(info.time_to_full_secs, None);
            }
            other => panic!("期望 Present，实际 {other:?}"),
        }
    }
}
