//! 真实环境下的只读冒烟测试与序列化测试。
//!
//! 测试只断言不变量（核心数 > 0、内存总量 > 0、百分比在合法范围等），
//! 不依赖特定机器的 CPU 型号、内存容量或盘符。

use std::time::Duration;

use pulselink_agent::hardware::{
    collect_snapshot, collect_snapshot_with_options, CollectOptions, HardwareCollector,
    HardwareSnapshot, DEFAULT_CPU_SAMPLE_INTERVAL,
};

fn assert_percent(value: f32, label: &str) {
    assert!(value.is_finite(), "{label} 必须为有限数值，实际 {value}");
    assert!(
        (0.0..=100.0).contains(&value),
        "{label} 超出 0–100 范围: {value}"
    );
}

fn assert_snapshot_invariants(snapshot: &HardwareSnapshot) {
    // 采集时间应为合理的 Unix 毫秒时间戳（晚于 2020-01-01）。
    assert!(
        snapshot.collected_at_unix_ms > 1_577_836_800_000,
        "collected_at_unix_ms 异常: {}",
        snapshot.collected_at_unix_ms
    );

    // 系统信息
    assert!(!snapshot.system.os_name.trim().is_empty());
    assert!(!snapshot.system.arch.trim().is_empty());
    assert!(snapshot.system.uptime_secs > 0, "系统运行时长应大于 0");

    // CPU
    assert!(!snapshot.cpu.model.trim().is_empty());
    assert!(snapshot.cpu.logical_cores > 0, "逻辑核心数应大于 0");
    assert_eq!(
        snapshot.cpu.per_core_usage_percent.len(),
        snapshot.cpu.logical_cores,
        "每核心使用率数量应与逻辑核心数一致"
    );
    assert_percent(snapshot.cpu.usage_percent, "cpu.usage_percent");
    for (index, usage) in snapshot.cpu.per_core_usage_percent.iter().enumerate() {
        assert_percent(*usage, &format!("cpu.per_core_usage_percent[{index}]"));
    }
    if let Some(physical_cores) = snapshot.cpu.physical_cores {
        assert!(physical_cores > 0, "physical_cores 为 Some 时必须大于 0");
        assert!(
            physical_cores <= snapshot.cpu.logical_cores,
            "physical_cores({physical_cores}) 不应大于 logical_cores({})",
            snapshot.cpu.logical_cores
        );
    }
    if let Some(frequency) = snapshot.cpu.frequency_mhz {
        assert!(frequency > 0, "frequency_mhz 为 Some 时必须大于 0");
    }
    // 默认快照不接入任何温度后端：温度字段恒为 None，并写入一条关闭说明。
    assert!(
        snapshot.cpu.temperature_c.is_none(),
        "默认快照不应采集 CPU 温度: {:?}",
        snapshot.cpu.temperature_c
    );
    assert!(
        snapshot.cpu.temperature_source.is_none(),
        "默认快照 CPU 温度来源应为 None"
    );
    assert!(
        snapshot
            .warnings
            .iter()
            .any(|warning| warning.contains("温度采集后端默认关闭")),
        "默认快照应说明温度后端默认关闭，实际 warnings: {:?}",
        snapshot.warnings
    );

    // 内存与 Swap
    assert!(snapshot.memory.total_bytes > 0, "物理内存总量应大于 0");
    assert!(
        snapshot.memory.used_bytes <= snapshot.memory.total_bytes,
        "已用内存不应超过总量"
    );
    assert!(
        snapshot.memory.available_bytes <= snapshot.memory.total_bytes,
        "可用内存不应超过总量"
    );
    assert!(
        snapshot.memory.swap_used_bytes <= snapshot.memory.swap_total_bytes,
        "Swap 已用量不应超过总量"
    );
    assert_percent(snapshot.memory.usage_percent, "memory.usage_percent");
    assert_percent(
        snapshot.memory.swap_usage_percent,
        "memory.swap_usage_percent",
    );
    if snapshot.memory.total_bytes > 0 {
        let expected =
            snapshot.memory.used_bytes as f64 / snapshot.memory.total_bytes as f64 * 100.0;
        assert!(
            (f64::from(snapshot.memory.usage_percent) - expected).abs() < 0.05,
            "内存使用率与 used/total 口径不一致: {} vs {expected}",
            snapshot.memory.usage_percent
        );
    }

    // 磁盘
    assert!(
        !snapshot.disks.is_empty(),
        "本机应至少枚举到一个磁盘/挂载点"
    );
    assert!(
        snapshot.disks.iter().any(|disk| disk.total_bytes > 0),
        "至少应有一个总容量大于 0 的磁盘"
    );
    for disk in &snapshot.disks {
        assert!(
            !disk.mount_point.trim().is_empty(),
            "磁盘挂载点不应为空: {disk:?}"
        );
        assert!(
            disk.total_bytes >= disk.available_bytes,
            "磁盘总容量不应小于可用空间: {disk:?}"
        );
        assert_eq!(
            disk.used_bytes,
            disk.total_bytes - disk.available_bytes,
            "磁盘已用空间应等于总容量减可用空间: {disk:?}"
        );
        assert_percent(
            disk.usage_percent,
            &format!("disks[{}].usage_percent", disk.mount_point),
        );
    }

    // GPU（可能为空列表）
    for gpu in &snapshot.gpus {
        assert!(!gpu.name.trim().is_empty(), "GPU 名称不应为空");
        if let Some(usage) = gpu.usage_percent {
            assert_percent(usage, "gpu.usage_percent");
        }
        if let Some(total) = gpu.vram_total_bytes {
            assert!(total > 0, "vram_total_bytes 为 Some 时必须大于 0");
        }
        assert!(
            gpu.temperature_c.is_none(),
            "默认快照不应采集 GPU `{}` 温度: {:?}",
            gpu.name,
            gpu.temperature_c
        );
        assert!(
            gpu.temperature_source.is_none(),
            "默认快照 GPU `{}` 温度来源应为 None",
            gpu.name
        );
    }

    // 电池（可能为 None）
    if let Some(battery) = &snapshot.battery {
        if let Some(percentage) = battery.percentage {
            assert_percent(percentage, "battery.percentage");
        }
        if let Some(health) = battery.health_percent {
            assert_percent(health, "battery.health_percent");
        }
    }

    assert!(
        snapshot
            .warnings
            .iter()
            .all(|warning| !warning.trim().is_empty()),
        "warnings 中不应出现空字符串"
    );
}

#[test]
fn collect_snapshot_returns_valid_data_and_serializes_to_json() {
    let snapshot = match collect_snapshot() {
        Ok(snapshot) => snapshot,
        Err(error) => panic!("collect_snapshot 失败: {error}"),
    };
    assert_snapshot_invariants(&snapshot);

    // 序列化为 JSON 并检查关键字段存在、缺失值保持为 null。
    let value = match serde_json::to_value(&snapshot) {
        Ok(value) => value,
        Err(error) => panic!("序列化为 JSON 失败: {error}"),
    };
    for key in [
        "collected_at_unix_ms",
        "system",
        "cpu",
        "memory",
        "disks",
        "gpus",
        "battery",
        "warnings",
    ] {
        assert!(
            value.get(key).is_some(),
            "快照 JSON 缺少顶层字段 `{key}`: {value}"
        );
    }
    for key in [
        "os_name",
        "os_version",
        "kernel_version",
        "arch",
        "uptime_secs",
    ] {
        assert!(
            value["system"].get(key).is_some(),
            "system JSON 缺少字段 `{key}`"
        );
    }
    for key in [
        "model",
        "physical_cores",
        "logical_cores",
        "frequency_mhz",
        "usage_percent",
        "per_core_usage_percent",
        "temperature_c",
        "temperature_source",
    ] {
        assert!(value["cpu"].get(key).is_some(), "cpu JSON 缺少字段 `{key}`");
    }
    for key in [
        "total_bytes",
        "used_bytes",
        "available_bytes",
        "swap_total_bytes",
        "swap_used_bytes",
        "usage_percent",
        "swap_usage_percent",
    ] {
        assert!(
            value["memory"].get(key).is_some(),
            "memory JSON 缺少字段 `{key}`"
        );
    }
    assert!(value["cpu"]["usage_percent"].is_number());
    assert!(
        value["cpu"]["temperature_c"].is_null(),
        "默认快照 JSON 中 cpu.temperature_c 应为 null"
    );
    assert!(
        value["cpu"]["temperature_source"].is_null(),
        "默认快照 JSON 中 cpu.temperature_source 应为 null"
    );
    assert!(value["memory"]["total_bytes"].is_number());
    assert!(value["disks"].is_array());
    assert!(value["gpus"].is_array());
    assert!(value["warnings"].is_array());
    if let Some(gpus) = value["gpus"].as_array() {
        for gpu in gpus {
            for key in ["temperature_c", "temperature_source"] {
                assert!(gpu.get(key).is_some(), "gpu JSON 缺少字段 `{key}`");
            }
            assert!(
                gpu["temperature_c"].is_null(),
                "默认快照 JSON 中 gpu.temperature_c 应为 null"
            );
            assert_eq!(
                gpu["temperature_c"].is_null(),
                gpu["temperature_source"].is_null(),
                "GPU 温度与来源必须同时为 null 或同时有值"
            );
        }
    }

    // JSON 往返后应保持一致（f32 字段经 ryu 最短表示可精确还原）。
    let text = match serde_json::to_string(&snapshot) {
        Ok(text) => text,
        Err(error) => panic!("序列化 JSON 字符串失败: {error}"),
    };
    let roundtrip: Result<HardwareSnapshot, _> = serde_json::from_str(&text);
    match roundtrip {
        Ok(parsed) => assert_eq!(parsed, snapshot),
        Err(error) => panic!("从 JSON 反序列化失败: {error}"),
    }
}

#[test]
fn short_sample_interval_is_clamped_and_warned() {
    let options = CollectOptions::new(Duration::from_millis(1));
    let snapshot = match collect_snapshot_with_options(&options) {
        Ok(snapshot) => snapshot,
        Err(error) => panic!("collect_snapshot_with_options 失败: {error}"),
    };
    assert_snapshot_invariants(&snapshot);
    assert!(
        snapshot
            .warnings
            .iter()
            .any(|warning| warning.contains("最小刷新间隔")),
        "过小的采样间隔应被提升并在 warnings 中说明，实际 warnings: {:?}",
        snapshot.warnings
    );
}

#[test]
fn collector_can_be_reused_for_consecutive_snapshots() {
    let mut collector = match HardwareCollector::new() {
        Ok(collector) => collector,
        Err(error) => panic!("HardwareCollector::new 失败: {error}"),
    };
    let options = CollectOptions::new(DEFAULT_CPU_SAMPLE_INTERVAL);

    let first = match collector.collect(&options) {
        Ok(snapshot) => snapshot,
        Err(error) => panic!("第一次采集失败: {error}"),
    };
    assert_snapshot_invariants(&first);

    let second = match collector.collect(&options) {
        Ok(snapshot) => snapshot,
        Err(error) => panic!("第二次采集失败: {error}"),
    };
    assert_snapshot_invariants(&second);

    assert!(
        second.collected_at_unix_ms >= first.collected_at_unix_ms,
        "连续快照的时间戳不应回退"
    );
    assert_eq!(
        first.cpu.logical_cores, second.cpu.logical_cores,
        "连续快照的逻辑核心数应保持稳定"
    );
}
