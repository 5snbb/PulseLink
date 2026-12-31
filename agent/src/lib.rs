//! PulseLink Agent 库入口。
//!
//! 对外提供硬件信息采集模块 [`hardware`] 和最小只读 HTTP 快照服务 [`server`]。

pub mod hardware;
pub mod server;
