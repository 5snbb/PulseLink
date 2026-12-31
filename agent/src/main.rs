use std::process::ExitCode;

use pulselink_agent::server::{parse_config, serve};

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.iter().any(|arg| arg == "--help" || arg == "-h") {
        println!(
            "用法: pulselink_agent [--host 127.0.0.1] [--port 8765] [--token <TOKEN>]\n\
             默认仅监听本机 127.0.0.1:8765。绑定非回环地址时必须提供 --token 或环境变量 PULSELINK_TOKEN；\n\
             服务为只读，不修改系统防火墙。接口: GET /snapshot、GET /health（需要时携带 Authorization: Bearer <TOKEN>）。"
        );
        return ExitCode::SUCCESS;
    }

    let env_token = std::env::var("PULSELINK_TOKEN").ok();
    let config = match parse_config(args, env_token) {
        Ok(config) => config,
        Err(error) => {
            eprintln!("{error}");
            return ExitCode::from(2);
        }
    };

    match serve(config) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error}");
            ExitCode::from(1)
        }
    }
}
