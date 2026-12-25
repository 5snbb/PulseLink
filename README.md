# PulseLink（脉联）

电脑负责感知，手机负责呈现：电脑端 Agent 常驻采集硬件状态，手机端主动连接并展示实时快照与最近 60 秒曲线。

## 基本功能

### Agent

- 后台常驻采集 CPU、内存、磁盘、网络与 GPU 指标。
- 将采集结果清洗、聚合为统一快照。
- 缓存 CPU、内存、磁盘、网络与 GPU 的静态信息。
- 多客户端共享同一份采集结果，避免重复采集。
- 提供心跳与订阅机制，按订阅向手机端推送快照。
- 通过配置文件管理运行参数。

### 手机端

- 手动输入 Agent 地址并发起连接。
- 支持多设备切换。
- 展示连接中、在线、断线、重连、认证失败等状态。
- 首页展示当前设备概览。
- 详情页展示指标与最近 60 秒曲线。
- 断线后自动重连。

当前处于架构与原型规划阶段，代码实现尚未开始。

### 指标范围

| 类别 | 主要动态指标 | 主要静态信息 |
| --- | --- | --- |
| CPU | 使用率（%）、频率（MHz） | 型号、核心数 |
| 内存 | 已用容量（bytes）、可用容量（bytes） | 总容量（bytes） |
| 磁盘 | 读写速率（bytes_per_sec）、使用率（%） | 容量（bytes）、文件系统 |
| 网络 | 上行/下行速率（bytes_per_sec） | 接口名、MAC 地址、IP 地址 |
| GPU | 使用率（%）、显存使用（bytes） | 型号、显存总量（bytes） |

## 架构

```mermaid
flowchart LR
  subgraph Phone["手机端"]
    UI["页面与图表"]
    Ring["环形缓存"]
    Conn["连接管理"]
  end
  subgraph Agent["电脑端 Agent"]
    Collector["采集器"]
    Aggregator["聚合"]
    Publisher["快照发布"]
    WS["WebSocket 服务<br/>认证 / 心跳 / 订阅"]
  end
  Collector --> Aggregator --> Publisher --> WS
  Conn -->|"手机主动建立 WebSocket 长连接"| WS
  Conn --> UI
  UI --> Ring
```

### 数据流

1. Agent 采集器按周期采集 CPU、内存、磁盘、网络与 GPU 指标。
2. 聚合层清洗数据，计算使用率与速率，生成统一快照。
3. 快照发布层更新最新快照，并分发给已订阅的客户端。
4. WebSocket 服务向已认证且订阅的手机端推送 `snapshot`。
5. 手机端连接管理接收消息，写入环形缓存并刷新页面与图表。
6. 慢客户端只保留最新快照，避免旧数据积压。

## 协议

- 传输：WebSocket 长连接，心跳使用 WebSocket 内建 Ping/Pong。
- 格式：UTF-8 JSON。
- 频率：默认 1 Hz 推送。
- 版本：所有消息带 `version` 字段。
- 消息类型：`hello`、`auth`、`auth_ok`、`auth_failed`、`get_static_info`、`static_info`、`subscribe`、`unsubscribe`、`snapshot`、`error`。
- 空值：不可用指标用 `null`，禁止用 `0` 代替。

### 单位

| 指标类型 | 单位 |
| --- | --- |
| 容量 | `bytes` |
| 速率 | `bytes_per_sec` |
| 百分比 | 0–100 |
| 频率 | `MHz` |
| 温度 | `°C` |

### snapshot 示例

```json
{
  "type": "snapshot",
  "version": 1,
  "host_id": "01JEXAMPLEHOSTID",
  "seq": 1024,
  "mono_ms": 38291000,
  "interval_ms": 1000,
  "cpu": {
    "usage_percent": 16.2,
    "frequency_mhz": 4440
  },
  "memory": {
    "used_bytes": 11596411699,
    "available_bytes": 22610000000
  },
  "gpu": null
}
```

## 技术栈与目录

### 技术栈

| 端 | 技术栈 | 状态 |
| --- | --- | --- |
| 电脑端（桌面端） | Rust（Agent 使用 Tokio、Axum WebSocket、serde/serde_json、windows crate/PDH；原型辅助 sysinfo，后续 mdns-sd、windows-service、rustls、tracing） | 已定 |
| 手机端（移动端） | Flutter | 已定 |

### 目录结构

```text
PulseLink/
├── README.md              # 项目入口
├── agent/                 # 电脑端 Agent
├── protocol/
│   ├── README.md          # 协议说明
│   └── schemas/           # JSON Schema
├── mobile/                # 手机端应用
├── docs/                  # 设计文档
└── scripts/               # 构建与开发脚本
```

## 开发路线

1. **阶段一 最小可用闭环（当前里程碑）**
   CPU 与内存采集、第一版 JSON 协议、固定端口 WebSocket 与简单令牌认证、手机输入 IP 连接并显示实时数值、60 秒曲线/心跳/断线提示/基础重连。
2. **阶段二 指标完善（规划中）**
   磁盘网络 GPU、静态信息查询、订阅机制、多客户端、指标口径校准、慢客户端降级、长时间运行测试。
3. **阶段三 易用性与安全（规划中）**
   mDNS 自动发现、扫码配对、TLS 与证书指纹、安全保存长期凭证、Windows Service 与开机启动、安装包与防火墙配置、日志轮转与异常自恢复。
4. **阶段四 扩展能力（规划中）**
   多电脑监控、历史数据、自定义仪表盘、温度功耗风扇指标、阈值提醒与离线通知、只读进程查看、受信组网外网访问。

## 安全默认

- 仅局域网。
- 防火墙限专用网络。
- 不启用 UPnP 或公网映射。
- 正式环境使用 `wss://`，并固定证书/公钥指纹。
- 只读监控，不提供远程控制。
