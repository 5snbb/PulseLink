//! Linux 电池采集：只读解析 `/sys/class/power_supply` 下的 sysfs 文本文件。
//!
//! 不执行 `upower` 等外部命令，不需要 root 权限。

use std::fs;
use std::path::{Path, PathBuf};

use super::BatteryRead;
use crate::hardware::types::{ratio_percent, BatteryInfo};

const POWER_SUPPLY_DIR: &str = "/sys/class/power_supply";

pub(crate) fn read_battery() -> BatteryRead {
    let entries = match fs::read_dir(POWER_SUPPLY_DIR) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return BatteryRead::Absent,
        Err(error) => {
            return BatteryRead::Failed(format!("读取 {POWER_SUPPLY_DIR} 失败: {error}"));
        }
    };

    let mut batteries: Vec<(String, PathBuf)> = Vec::new();
    let mut ac_online: Option<bool> = None;

    for entry in entries.flatten() {
        let path = entry.path();
        let kind = read_trimmed(&path.join("type")).unwrap_or_default();
        if kind == "Battery" {
            let name = entry.file_name().to_string_lossy().into_owned();
            batteries.push((name, path));
        } else if kind == "Mains" || kind == "USB" {
            match read_trimmed(&path.join("online")).as_deref() {
                Some("1") => ac_online = Some(true),
                Some("0") if ac_online.is_none() => ac_online = Some(false),
                _ => {}
            }
        }
    }

    // read_dir 顺序不保证稳定；按名称排序后只取第一块电池，保证结果可复现。
    batteries.sort_by(|left, right| left.0.cmp(&right.0));
    let Some((name, dir)) = batteries.first() else {
        return BatteryRead::Absent;
    };

    let percentage = read_u64(&dir.join("capacity"))
        .filter(|value| *value <= 100)
        .map(|value| value as f32);

    let charging = match read_trimmed(&dir.join("status")).as_deref() {
        Some("Charging") => Some(true),
        Some("Discharging") | Some("Full") | Some("Not charging") => Some(false),
        _ => None,
    };

    let time_to_empty_secs = read_u64(&dir.join("time_to_empty_now")).filter(|value| *value > 0);
    let time_to_full_secs = read_u64(&dir.join("time_to_full_now")).filter(|value| *value > 0);

    let health_percent = read_u64(&dir.join("energy_full"))
        .zip(read_u64(&dir.join("energy_full_design")))
        .or_else(|| {
            read_u64(&dir.join("charge_full")).zip(read_u64(&dir.join("charge_full_design")))
        })
        .and_then(|(full, design)| {
            if design == 0 {
                None
            } else {
                Some(ratio_percent(full, design))
            }
        });

    BatteryRead::Present(BatteryInfo {
        name: Some(name.clone()),
        percentage,
        charging,
        plugged_in: ac_online,
        time_to_empty_secs,
        time_to_full_secs,
        health_percent,
    })
}

fn read_trimmed(path: &Path) -> Option<String> {
    fs::read_to_string(path)
        .ok()
        .map(|content| content.trim().to_owned())
        .filter(|content| !content.is_empty())
}

fn read_u64(path: &Path) -> Option<u64> {
    read_trimmed(path)?.parse::<u64>().ok()
}
