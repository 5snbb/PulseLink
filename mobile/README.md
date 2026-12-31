# PulseLink 手机端（Flutter）骨架说明

## 当前状态

- Flutter `3.50.4`（stable）/ Dart `3.14.4` 已安装于 `C:\Users\Administrator\flutter`，用户级 PATH 已包含其 `bin`。
- `mobile/` 已初始化为 Flutter 工程（Dart 工程名 `pulselink_mobile`，包名 `com.pulselink.app`），固定技术栈依赖已写入 `pubspec.yaml` 并生成 `pubspec.lock`。
- 启动入口 `lib/main.dart` 使用 `ProviderScope` 包裹最小 `PulseLinkApp`，仅显示静态“PulseLink 框架占位页”；`test/widget_test.dart` 验证该占位页。
- 已通过：`flutter pub get`、`flutter analyze`、`flutter test`、`flutter build apk --debug`。
- 已生成 **debug APK**（仅调试签名，不可作为商店发布包）：`mobile/build/app/outputs/flutter-apk/app-debug.apk`，包名 `com.pulselink.app`。
- 构建环境：JDK `17.0.12`（`C:\Program Files\Java\jdk-17`）；Android SDK `C:\Users\Administrator\AppData\Local\Android\Sdk`（用户级 `ANDROID_HOME` 已设置），包含 command-line tools 24.0、platform-tools、`platforms;android-36`、build-tools 36.0.0、NDK 28.2.13676358；构建过程按 AGP 要求自动补装 `platforms;android-35` 与 CMake 3.22.1。
- 网络说明：本机代理 `127.0.0.1:7897` 仅在当前会话/构建命令中通过环境变量与 JVM 参数使用，未写入全局配置。

仍未覆盖：真机/模拟器安装运行、正式签名与发布包、WebSocket 连接与协议、全部业务页面与功能、iOS 构建（需 macOS + Xcode）。

## 技术栈与依赖

| 依赖 | 版本约束 |
| --- | --- |
| `web_socket_channel` | `^3.0.3` |
| `fl_chart` | `^1.3.2` |
| `flutter_riverpod` | `^3.5.0` |
| `flutter_secure_storage` | `^11.2.0` |

工程名 `pulselink_mobile`；Android namespace/applicationId、`MainActivity` 包名与 iOS bundle id 已统一为 `com.pulselink.app`。Material 导入使用 Flutter 3.50 模板的 `material_ui`。

## 分层目录职责

```text
mobile/
├── README.md                  # 本架构说明
└── lib/
    ├── connection/            # 连接层：协议、心跳、重连
    ├── repository/            # 仓储层：设备配置、最近快照、60 秒环形缓存
    ├── state/                 # 状态层：Riverpod 按指标拆分 provider
    └── ui/
        ├── pages/             # 页面
        ├── widgets/           # 可复用展示组件
        └── charts/            # 图表绘制封装
```

- **`lib/connection/`**：只负责 WebSocket 长连接生命周期、消息编码/解码、WebSocket Ping/Pong 心跳、认证与订阅消息编排、断线退避重连。不持有设备持久化配置，不直接驱动界面。当前仅有 `README.md` 职责说明。
- **`lib/repository/`**：负责设备配置（地址、令牌经安全存储读写）、当前设备最近一次快照、每台设备 60 秒环形缓存。对上层暴露快照与缓存读取接口，向下调用连接层；不包含页面逻辑。当前仅有 `README.md` 职责说明。
- **`lib/state/`**：使用 `flutter_riverpod` 声明状态；按设备配置、连接状态、快照及各指标拆分 provider。界面通过 `select` 订阅自身关心的字段。当前仅有 `README.md` 规划说明。
- **`lib/ui/pages/`**：计划为概览、指标、设备与添加设备页；不直接操作 WebSocket 或安全存储。
- **`lib/ui/widgets/`**：指标卡片、连接状态条、空/加载/断线占位等展示组件。
- **`lib/ui/charts/`**：基于 `fl_chart` 的 60 秒曲线组件封装，只消费已选好的序列数据。

## 数据流向

```text
Agent ── snapshot(JSON, 1 Hz) ──► connection（解码/协议校验）
                                      │
                                      ▼
                              repository（更新最近快照 + 写入环形缓存）
                                      │
                                      ▼
                         state（按指标拆分/派生 provider）
                                      │ select 精确订阅
                                      ▼
                     ui/pages + widgets + charts（只读展示）

用户操作（添加/切换设备、重连）不直接访问 WebSocket：
ui → state → repository（配置/会话）→ connection
```

## 60 秒缓存口径

- 以协议约定的默认推送周期 `interval_ms = 1000`（1 Hz）计算，每个指标序列保留最近 60 秒即 60 个采样点。
- 通用容量按 `N = ceil(60000 / interval_ms)` 计算；若未来推送周期变化，按实际 `interval_ms` 重新确定容量。
- 环形缓存写满后覆盖最旧样本，始终只保留窗口内最新 `N` 条；每台设备独立一份，切换设备不串数据。
- 每个采样点至少关联时间信息与采样序号（`seq` / `mono_ms`），用于曲线横轴和断线缺口判断；缺失值保持 `null`，不得补 0 伪造曲线。
- 缓存只保留最近窗口，不承担历史持久化。

## 按指标监听（Riverpod select 思路）

计划拆分为以下 provider（名称与形态在实现阶段确定，本次不编码）：

- 设备列表、当前设备、设备配置；
- 连接状态、重连次数、最后更新时间；
- 最新快照及拆出的 CPU、内存、磁盘、GPU、电池、warnings 等指标视图；
- 每类指标各自的 60 秒曲线序列。

页面只 `select` 自己渲染的字段（例如概览页只监听 CPU 使用率与内存使用率），避免 1 Hz 快照更新触发整页重建；图表只监听对应序列。写操作通过独立的控制器/仓储入口触发连接层。

## 当前未实现清单

- WebSocket 连接、消息协议解析、认证/订阅、心跳与重连；
- 设备配置持久化、令牌安全存储读写；
- 最近快照存储与 60 秒环形缓存算法；
- Riverpod provider 实现与指标 select；
- 图表绘制、业务页面与组件；
- 真机/模拟器安装运行、正式签名发布包与 iOS 打包；
- 任何服务器连接或真实网络请求测试。

## 本地验证命令

```bash
cd mobile
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```
