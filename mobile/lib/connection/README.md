# connection 连接层

职责：协议、心跳、重连。当前为职责说明占位，无实现代码。

- 管理手机端主动发起的 WebSocket 长连接，生命周期与当前设备会话绑定。
- 收发并校验 UTF-8 JSON 协议消息（`version`、`type`：`hello`、`auth`、`auth_ok`、`auth_failed`、`get_static_info`、`static_info`、`subscribe`、`unsubscribe`、`snapshot`、`error`）。
- 使用 WebSocket 内建 Ping/Pong 维护心跳；识别连接超时、认证失败与协议错误。
- 断线后按退避策略重连，恢复认证与订阅；重连状态变化向上层发出。
- 不负责设备配置持久化、不维护 60 秒缓存、不依赖任何 UI 组件。

边界约定：只向上层输出连接状态与已解析的快照/静态信息事件；不直接读写 `flutter_secure_storage`，不绘制图表。
