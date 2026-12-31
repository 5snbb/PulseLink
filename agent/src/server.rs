//! 最小只读 HTTP 快照服务。
//!
//! 仅暴露 `GET /snapshot`（以及 `GET /health`），复用 [`crate::hardware::collect_snapshot`]
//! 的采集结果，不修改硬件采集算法。服务默认只监听回环地址；绑定非回环地址时必须显式
//! 提供访问令牌。服务不会修改系统防火墙或网络配置。

use std::io::{self, Read, Write};
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use serde_json::json;

use crate::hardware::{collect_snapshot, HardwareError, HardwareSnapshot};

/// 默认仅监听本机回环地址。
pub const DEFAULT_HOST: &str = "127.0.0.1";
/// 默认端口。
pub const DEFAULT_PORT: u16 = 8765;

const MAX_HEADER_BYTES: usize = 16 * 1024;
const IO_TIMEOUT: Duration = Duration::from_secs(5);

/// 服务端配置。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerConfig {
    /// 监听地址。
    pub bind_addr: SocketAddr,
    /// 可选的访问令牌；绑定非回环地址时必填。
    pub token: Option<String>,
}

impl ServerConfig {
    /// 创建并校验配置：非回环监听地址必须配置非空令牌。
    pub fn new(bind_addr: SocketAddr, token: Option<String>) -> Result<Self, String> {
        let token = token.and_then(|value| {
            let trimmed = value.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_owned())
            }
        });

        if !bind_addr.ip().is_loopback() && token.is_none() {
            return Err(
                "绑定非回环地址时必须通过 --token 或 PULSELINK_TOKEN 提供访问令牌".to_owned(),
            );
        }

        Ok(Self { bind_addr, token })
    }
}

/// 从命令行参数与环境变量令牌解析服务配置。
///
/// 支持 `--host <IP>`、`--port <PORT>`、`--token <TOKEN>`。未提供 `--token` 时使用
/// `env_token`（由调用方读取 `PULSELINK_TOKEN`）。
pub fn parse_config<I>(args: I, env_token: Option<String>) -> Result<ServerConfig, String>
where
    I: IntoIterator<Item = String>,
{
    let mut host = DEFAULT_HOST.to_owned();
    let mut port = DEFAULT_PORT;
    let mut token: Option<String> = None;

    let mut iter = args.into_iter();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--host" => {
                host = iter
                    .next()
                    .ok_or_else(|| "--host 需要一个地址参数".to_owned())?;
            }
            "--port" => {
                let value = iter
                    .next()
                    .ok_or_else(|| "--port 需要一个端口参数".to_owned())?;
                port = value
                    .parse::<u16>()
                    .map_err(|_| format!("无效端口: {value}"))?;
            }
            "--token" => {
                token = Some(
                    iter.next()
                        .ok_or_else(|| "--token 需要一个令牌参数".to_owned())?,
                );
            }
            "--help" | "-h" => {
                return Err(usage().to_owned());
            }
            other => {
                return Err(format!("未知参数: {other}\n{}", usage()));
            }
        }
    }

    let ip: IpAddr = if host.eq_ignore_ascii_case("localhost") {
        IpAddr::from([127, 0, 0, 1])
    } else {
        host.parse::<IpAddr>()
            .map_err(|_| format!("无效监听地址（请填写 IP 地址）: {host}"))?
    };

    ServerConfig::new(SocketAddr::new(ip, port), token.or(env_token))
}

fn usage() -> &'static str {
    "用法: pulselink_agent [--host 127.0.0.1] [--port 8765] [--token <TOKEN>]\n\
     非回环地址必须提供 --token 或环境变量 PULSELINK_TOKEN。"
}

/// 启动只读快照服务（阻塞运行）。
pub fn serve(config: ServerConfig) -> Result<(), String> {
    let listener = TcpListener::bind(config.bind_addr)
        .map_err(|error| format!("监听 {} 失败: {error}", config.bind_addr))?;
    let local_addr = listener
        .local_addr()
        .map_err(|error| format!("读取监听地址失败: {error}"))?;

    let auth_state = if config.token.is_some() {
        "已启用访问令牌"
    } else {
        "未启用访问令牌（仅限本机回环监听）"
    };
    eprintln!("PulseLink Agent 只读快照服务已启动: http://{local_addr}/snapshot ({auth_state})");

    serve_listener(listener, Arc::new(config), Arc::new(collect_snapshot))
}

/// 在指定监听器上运行服务循环，采集函数可注入（用于测试）。
pub fn serve_listener<F>(
    listener: TcpListener,
    config: Arc<ServerConfig>,
    collect: Arc<F>,
) -> Result<(), String>
where
    F: Fn() -> Result<HardwareSnapshot, HardwareError> + Send + Sync + 'static,
{
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                let config = Arc::clone(&config);
                let collect = Arc::clone(&collect);
                thread::spawn(move || {
                    let _ = handle_connection(stream, &config, collect.as_ref());
                });
            }
            Err(error) => {
                eprintln!("接受连接失败: {error}");
            }
        }
    }
    Ok(())
}

/// 处理单个 HTTP 连接。
pub fn handle_connection<F>(
    mut stream: TcpStream,
    config: &ServerConfig,
    collect: &F,
) -> io::Result<()>
where
    F: Fn() -> Result<HardwareSnapshot, HardwareError> + ?Sized,
{
    stream.set_read_timeout(Some(IO_TIMEOUT))?;
    stream.set_write_timeout(Some(IO_TIMEOUT))?;

    let Some(head) = read_request_head(&mut stream)? else {
        return Ok(());
    };

    let Some((method, target, _version)) = parse_request_line(&head) else {
        return write_json_response(
            &mut stream,
            "400 Bad Request",
            &json!({"error": "bad_request"}),
        );
    };

    if method != "GET" {
        return write_json_response(
            &mut stream,
            "405 Method Not Allowed",
            &json!({"error": "method_not_allowed"}),
        );
    }

    let path = target.split('?').next().unwrap_or(target);
    if path != "/snapshot" && path != "/health" {
        return write_json_response(&mut stream, "404 Not Found", &json!({"error": "not_found"}));
    }

    if !is_authorized(&head, config.token.as_deref()) {
        return write_json_response(
            &mut stream,
            "401 Unauthorized",
            &json!({"error": "unauthorized"}),
        );
    }

    if path == "/health" {
        return write_json_response(
            &mut stream,
            "200 OK",
            &json!({"status": "ok", "service": "pulselink-agent"}),
        );
    }

    match collect() {
        Ok(snapshot) => write_json_response(&mut stream, "200 OK", &snapshot),
        Err(error) => write_json_response(
            &mut stream,
            "500 Internal Server Error",
            &json!({"error": "collect_failed", "message": error.to_string()}),
        ),
    }
}

fn read_request_head(stream: &mut TcpStream) -> io::Result<Option<String>> {
    let mut buffer = Vec::with_capacity(1024);
    let mut chunk = [0_u8; 1024];

    loop {
        if let Some(position) = find_header_end(&buffer) {
            let head = &buffer[..position];
            return Ok(Some(String::from_utf8_lossy(head).into_owned()));
        }
        if buffer.len() >= MAX_HEADER_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "request headers too large",
            ));
        }

        let read = stream.read(&mut chunk)?;
        if read == 0 {
            return Ok(None);
        }
        buffer.extend_from_slice(&chunk[..read]);
    }
}

fn find_header_end(buffer: &[u8]) -> Option<usize> {
    buffer.windows(4).position(|window| window == b"\r\n\r\n")
}

fn parse_request_line(head: &str) -> Option<(&str, &str, &str)> {
    let mut parts = head.split("\r\n").next()?.split_whitespace();
    Some((parts.next()?, parts.next()?, parts.next()?))
}

fn header_value<'a>(head: &'a str, name: &str) -> Option<&'a str> {
    head.split("\r\n").skip(1).find_map(|line| {
        let (key, value) = line.split_once(':')?;
        if key.trim().eq_ignore_ascii_case(name) {
            Some(value.trim())
        } else {
            None
        }
    })
}

fn is_authorized(head: &str, expected: Option<&str>) -> bool {
    let Some(expected) = expected else {
        return true;
    };
    let Some(value) = header_value(head, "authorization") else {
        return false;
    };
    let Some(token) = value
        .strip_prefix("Bearer ")
        .or_else(|| value.strip_prefix("bearer "))
    else {
        return false;
    };
    constant_time_eq(token.as_bytes(), expected.as_bytes())
}

fn constant_time_eq(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut diff = 0_u8;
    for (lhs, rhs) in left.iter().zip(right.iter()) {
        diff |= lhs ^ rhs;
    }
    diff == 0
}

fn write_json_response<T: serde::Serialize>(
    stream: &mut TcpStream,
    status: &str,
    payload: &T,
) -> io::Result<()> {
    let body = serde_json::to_vec(payload).map_err(|error| {
        io::Error::new(
            io::ErrorKind::Other,
            format!("serialize response failed: {error}"),
        )
    })?;
    let head = format!(
        "HTTP/1.1 {status}\r\n\
         Content-Type: application/json; charset=utf-8\r\n\
         Content-Length: {}\r\n\
         Cache-Control: no-store\r\n\
         Connection: close\r\n\
         \r\n",
        body.len()
    );
    stream.write_all(head.as_bytes())?;
    stream.write_all(&body)?;
    stream.flush()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hardware::{CpuInfo, DiskInfo, MemoryInfo, SystemInfo, TemperatureSource};

    fn sample_snapshot() -> HardwareSnapshot {
        HardwareSnapshot {
            collected_at_unix_ms: 1_700_000_000_000,
            system: SystemInfo {
                os_name: "Windows".to_owned(),
                os_version: Some("11".to_owned()),
                kernel_version: None,
                arch: "x86_64".to_owned(),
                uptime_secs: 100,
            },
            cpu: CpuInfo {
                model: "Test CPU".to_owned(),
                physical_cores: Some(4),
                logical_cores: 8,
                frequency_mhz: Some(3600),
                usage_percent: 12.5,
                per_core_usage_percent: vec![10.0, 15.0],
                temperature_c: None,
                temperature_source: None,
            },
            memory: MemoryInfo {
                total_bytes: 16_000,
                used_bytes: 8_000,
                available_bytes: 8_000,
                swap_total_bytes: 0,
                swap_used_bytes: 0,
                usage_percent: 50.0,
                swap_usage_percent: 0.0,
            },
            disks: vec![DiskInfo {
                name: "C".to_owned(),
                mount_point: "C:\\".to_owned(),
                file_system: Some("NTFS".to_owned()),
                total_bytes: 1000,
                available_bytes: 400,
                used_bytes: 600,
                usage_percent: 60.0,
            }],
            gpus: vec![crate::hardware::GpuInfo {
                name: "Test GPU".to_owned(),
                vendor: Some("Test".to_owned()),
                usage_percent: None,
                vram_total_bytes: None,
                vram_used_bytes: None,
                temperature_c: None,
                temperature_source: None,
            }],
            battery: None,
            warnings: vec!["temperature disabled".to_owned()],
        }
    }

    fn request_once(config: &ServerConfig, request: &str, snapshot: HardwareSnapshot) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind test listener");
        let addr = listener.local_addr().expect("listener addr");
        let server_config = config.clone();
        let handle = thread::spawn(move || {
            if let Ok((stream, _)) = listener.accept() {
                let collect = || Ok(snapshot.clone());
                let _ = handle_connection(stream, &server_config, &collect);
            }
        });

        let mut stream = TcpStream::connect(addr).expect("connect test server");
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .expect("set read timeout");
        stream.write_all(request.as_bytes()).expect("write request");
        stream.flush().expect("flush request");
        let mut response = String::new();
        stream.read_to_string(&mut response).expect("read response");
        handle.join().expect("server thread");
        response
    }

    fn listen_local() -> ServerConfig {
        ServerConfig {
            bind_addr: "127.0.0.1:0".parse().expect("loopback addr"),
            token: None,
        }
    }

    #[test]
    fn parse_config_defaults_to_loopback_without_token() {
        let config = parse_config(Vec::new(), None).expect("default config");
        assert_eq!(config.bind_addr.to_string(), "127.0.0.1:8765");
        assert_eq!(config.token, None);
    }

    #[test]
    fn parse_config_requires_token_for_non_loopback() {
        let args = vec!["--host".to_owned(), "0.0.0.0".to_owned()];
        let error = parse_config(args, None).expect_err("non-loopback must require token");
        assert!(error.contains("令牌"));

        let config = parse_config(
            vec!["--host".to_owned(), "0.0.0.0".to_owned()],
            Some("secret-token".to_owned()),
        )
        .expect("token supplied via env");
        assert_eq!(config.token.as_deref(), Some("secret-token"));
    }

    #[test]
    fn parse_config_accepts_token_argument_and_port() {
        let args = vec![
            "--host".to_owned(),
            "0.0.0.0".to_owned(),
            "--port".to_owned(),
            "9000".to_owned(),
            "--token".to_owned(),
            "abc".to_owned(),
        ];
        let config = parse_config(args, None).expect("valid config");
        assert_eq!(config.bind_addr.to_string(), "0.0.0.0:9000");
        assert_eq!(config.token.as_deref(), Some("abc"));
    }

    #[test]
    fn snapshot_endpoint_returns_collected_json() {
        let config = listen_local();
        let response = request_once(
            &config,
            "GET /snapshot HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
            sample_snapshot(),
        );
        assert!(response.starts_with("HTTP/1.1 200 OK"), "{response}");
        assert!(response.contains("\"usage_percent\":12.5"));
        assert!(response.contains("\"temperature_c\":null"));
        assert!(response.contains("\"warnings\":[\"temperature disabled\"]"));
    }

    #[test]
    fn configured_token_is_required() {
        let config = ServerConfig {
            bind_addr: "127.0.0.1:0".parse().expect("addr"),
            token: Some("secret".to_owned()),
        };

        let missing = request_once(
            &config,
            "GET /snapshot HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
            sample_snapshot(),
        );
        assert!(
            missing.starts_with("HTTP/1.1 401 Unauthorized"),
            "{missing}"
        );

        let wrong = request_once(
            &config,
            "GET /snapshot HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer wrong\r\nConnection: close\r\n\r\n",
            sample_snapshot(),
        );
        assert!(wrong.starts_with("HTTP/1.1 401 Unauthorized"), "{wrong}");

        let right = request_once(
            &config,
            "GET /snapshot HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer secret\r\nConnection: close\r\n\r\n",
            sample_snapshot(),
        );
        assert!(right.starts_with("HTTP/1.1 200 OK"), "{right}");
    }

    #[test]
    fn non_get_and_unknown_path_are_rejected() {
        let config = listen_local();
        let wrong_method = request_once(
            &config,
            "POST /snapshot HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n",
            sample_snapshot(),
        );
        assert!(
            wrong_method.starts_with("HTTP/1.1 405 Method Not Allowed"),
            "{wrong_method}"
        );

        let not_found = request_once(
            &config,
            "GET /missing HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
            sample_snapshot(),
        );
        assert!(
            not_found.starts_with("HTTP/1.1 404 Not Found"),
            "{not_found}"
        );
    }

    #[test]
    fn temperature_source_serializes_with_expected_name() {
        // 保持与硬件快照一致的序列化约定，避免协议字段漂移。
        let mut snapshot = sample_snapshot();
        snapshot.cpu.temperature_c = Some(55.0);
        snapshot.cpu.temperature_source = Some(TemperatureSource::Nvml);
        let response = request_once(
            &listen_local(),
            "GET /snapshot HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
            snapshot,
        );
        assert!(response.contains("\"temperature_c\":55.0"), "{response}");
        assert!(
            response.contains("\"temperature_source\":\"nvml\""),
            "{response}"
        );
    }
}
