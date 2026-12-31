# state 状态层（Riverpod 规划）

使用 `flutter_riverpod`。当前为规划说明占位，无 provider 实现。

计划拆分：

- 设备配置与当前设备 provider；
- 连接状态、重连次数、最后更新时间 provider；
- 最新快照 provider 及按指标拆分的 CPU、内存、磁盘、GPU、电池、warnings 视图 provider；
- 每台设备各指标的 60 秒曲线序列 provider。

订阅原则：页面与图表使用 `select` 只监听自身渲染的字段/序列，避免 1 Hz 快照更新触发整页重建。状态层只读取仓储层数据，写操作通过仓储层入口触发连接层；不直接操作 WebSocket 或安全存储。
