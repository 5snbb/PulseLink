//! 带超时与隐藏窗口的只读外部命令调用（仅 Windows 使用）。

use std::ffi::OsStr;
use std::io::Read;
use std::os::windows::process::CommandExt;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

/// `CREATE_NO_WINDOW`：不创建控制台窗口。
const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const POLL_INTERVAL: Duration = Duration::from_millis(10);

/// 外部命令执行结果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct CommandOutput {
    pub code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

/// 外部命令执行失败原因。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum CommandError {
    /// 超过超时时间，子进程已被终止。
    Timeout { timeout: Duration },
    /// 无法启动进程（例如可执行文件不存在）。
    Spawn { message: String },
    /// 等待进程或读取输出时发生 IO 错误。
    Io { message: String },
}

/// 执行外部命令并等待退出，超过 `timeout` 则终止子进程。
///
/// 不经过 shell 拼接参数，stdin 设为 null，Windows 下使用 `CREATE_NO_WINDOW` 隐藏窗口。
pub(crate) fn run_command_with_timeout(
    program: &OsStr,
    args: &[&str],
    timeout: Duration,
) -> Result<CommandOutput, CommandError> {
    let mut command = Command::new(program);
    command
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .creation_flags(CREATE_NO_WINDOW);

    let mut child = command.spawn().map_err(|error| CommandError::Spawn {
        message: error.to_string(),
    })?;

    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                let stdout = read_pipe(child.stdout.take());
                let stderr = read_pipe(child.stderr.take());
                return Ok(CommandOutput {
                    code: status.code(),
                    stdout,
                    stderr,
                });
            }
            Ok(None) => {
                if start.elapsed() >= timeout {
                    let _ = child.kill();
                    let _ = child.wait();
                    return Err(CommandError::Timeout { timeout });
                }
                thread::sleep(POLL_INTERVAL);
            }
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(CommandError::Io {
                    message: error.to_string(),
                });
            }
        }
    }
}

fn read_pipe<R: Read>(pipe: Option<R>) -> String {
    let Some(mut pipe) = pipe else {
        return String::new();
    };
    let mut buffer = Vec::new();
    if pipe.read_to_end(&mut buffer).is_err() {
        return String::new();
    }
    String::from_utf8_lossy(&buffer).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_program_returns_spawn_error() {
        let result = run_command_with_timeout(
            OsStr::new("pulselink-definitely-missing-program.exe"),
            &[],
            Duration::from_millis(100),
        );
        assert!(matches!(result, Err(CommandError::Spawn { .. })));
    }

    #[test]
    fn long_running_command_is_killed_and_reports_timeout() {
        // 使用系统自带 cmd/ping 验证真实超时终止路径（不涉及硬件或 nvidia-smi）。
        let result = run_command_with_timeout(
            OsStr::new("cmd.exe"),
            &["/C", "ping -n 10 127.0.0.1"],
            Duration::from_millis(100),
        );
        match result {
            Err(CommandError::Timeout { timeout }) => {
                assert_eq!(timeout, Duration::from_millis(100));
            }
            other => panic!("期望 Timeout，实际 {other:?}"),
        }
    }
}
