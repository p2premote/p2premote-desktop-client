use p2premote_core::config::{ensure_machine_dirs, load_machine_config, machine_log_dir};
use p2premote_core::logging::{register_log_level_reloader, DailyLogWriter};
use p2premote_core::runtime::{request_shutdown, run_service_foreground};
#[cfg(windows)]
use p2premote_core::service_control::SERVICE_NAME;
#[cfg(windows)]
use tracing::error;
use tracing_subscriber::{prelude::*, reload, EnvFilter};

#[cfg(windows)]
use std::ffi::OsString;
#[cfg(windows)]
use windows_service::define_windows_service;

#[cfg(windows)]
const SERVICE_TYPE: windows_service::service::ServiceType =
    windows_service::service::ServiceType::OWN_PROCESS;

#[cfg(windows)]
define_windows_service!(ffi_service_main, service_entry);

fn init_logging() {
    let _ = ensure_machine_dirs();
    let log_dir = machine_log_dir();
    let _ = std::fs::create_dir_all(&log_dir);
    let configured_level = load_machine_config()
        .map(|config| config.log_level)
        .unwrap_or_else(|_| "info".to_string());
    let env_filter =
        service_env_filter(&configured_level).unwrap_or_else(|_| EnvFilter::new("info"));
    let (filter_layer, reload_handle) = reload::Layer::new(env_filter);
    let timer = tracing_subscriber::fmt::time::LocalTime::new(
        time::macros::format_description!("[year]-[month]-[day]T[hour]:[minute]:[second].[subsecond digits:6][offset_hour sign:mandatory]:[offset_minute]"),
    );

    let initialized = if let Ok(file_writer) = DailyLogWriter::new(log_dir, "p2premote-service") {
        tracing_subscriber::registry()
            .with(filter_layer)
            .with(
                tracing_subscriber::fmt::layer()
                    .with_writer(file_writer)
                    .with_ansi(false)
                    .with_timer(timer),
            )
            .try_init()
    } else {
        tracing_subscriber::registry()
            .with(filter_layer)
            .with(
                tracing_subscriber::fmt::layer()
                    .with_ansi(false)
                    .with_timer(timer),
            )
            .try_init()
    };

    if initialized.is_ok() {
        register_log_level_reloader(move |level| {
            let filter = service_env_filter(level)?;
            reload_handle
                .reload(filter)
                .map_err(|err| format!("failed to reload service log level: {}", err))
        });
    }
}

fn service_env_filter(configured_level: &str) -> Result<EnvFilter, String> {
    match std::env::var(EnvFilter::DEFAULT_ENV) {
        Ok(value) => {
            EnvFilter::try_new(value).map_err(|err| format!("invalid RUST_LOG filter: {}", err))
        }
        Err(_) => EnvFilter::try_new(configured_level)
            .map_err(|err| format!("invalid config log_level: {}", err)),
    }
}

fn apply_log_dir_arg() {
    let args: Vec<String> = std::env::args().collect();
    let mut i = 1;
    while i + 1 < args.len() {
        if args[i] == "--log-dir" {
            std::env::set_var("P2PREMOTE_SERVICE_LOG_DIR", &args[i + 1]);
            return;
        }
        i += 1;
    }
}

fn apply_web_listen_arg() {
    let args: Vec<String> = std::env::args().collect();
    let mut i = 1;
    while i + 1 < args.len() {
        if args[i] == "--web-listen" || args[i] == "--web-admin-listen" {
            std::env::set_var("P2PREMOTE_WEB_ADMIN_ADDR", &args[i + 1]);
            return;
        }
        i += 1;
    }
}

fn apply_runtime_args() {
    apply_log_dir_arg();
    apply_web_listen_arg();
}

/// 解析覆盖升级传入的升级前运行态标记（`--was-running [true|false]` 或环境变量 `P2PREMOTE_SCM_WAS_RUNNING`）。
/// 覆盖升级在执行 `--scm setup` 前通常已停服，导致 SCM 当前状态为 Stopped；
/// 回滚时需遵循调用方传入的原运行态以恢复服务。
#[cfg(any(windows, test))]
fn parse_was_running_hint(args: &[String], env_value: Option<&str>) -> Option<bool> {
    let mut i = 0;
    while i < args.len() {
        if args[i] == "--was-running" {
            if let Some(next) = args.get(i + 1) {
                match next.trim().to_ascii_lowercase().as_str() {
                    "1" | "true" | "yes" => return Some(true),
                    "0" | "false" | "no" => return Some(false),
                    _ => return Some(true),
                }
            }
            return Some(true);
        }
        if let Some(raw) = args[i].strip_prefix("--was-running=") {
            return match raw.trim().to_ascii_lowercase().as_str() {
                "1" | "true" | "yes" => Some(true),
                "0" | "false" | "no" => Some(false),
                _ => None,
            };
        }
        i += 1;
    }
    env_value.and_then(|raw| match raw.trim().to_ascii_lowercase().as_str() {
        "1" | "true" | "yes" => Some(true),
        "0" | "false" | "no" => Some(false),
        _ => None,
    })
}

/// 轮询本地 IPC `Ping` 确认服务已完成初始化并可正常响应；若提供 `abort_if_stopped`，
/// 服务已退出为 Stopped 时立即失败，避免无意义等待超时。
#[cfg(windows)]
async fn wait_for_ipc_ping_ready(
    timeout: std::time::Duration,
    check_service_stopped: bool,
) -> anyhow::Result<()> {
    let deadline = tokio::time::Instant::now() + timeout;
    let mut last_err: Option<String> = None;
    loop {
        if check_service_stopped {
            if let Ok(status) = p2premote_core::service_control::direct::query_service_status() {
                if !status.installed || status.raw_state == "Stopped" {
                    return Err(anyhow::anyhow!(
                        "service stopped before IPC Ping became ready (installed={}, state={})",
                        status.installed,
                        status.raw_state
                    ));
                }
            }
        }

        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return Err(anyhow::anyhow!(
                "service IPC Ping did not become ready within {}s{}",
                timeout.as_secs(),
                last_err
                    .map(|err| format!(": {err}"))
                    .unwrap_or_default()
            ));
        }

        let attempt_timeout = remaining.min(std::time::Duration::from_secs(3));
        match tokio::time::timeout(
            attempt_timeout,
            p2premote_core::control::send_command(p2premote_core::control::Data::Ping),
        )
        .await
        {
            Ok(Ok(p2premote_core::control::Data::CommandResponse { ok: true, .. })) => {
                return Ok(());
            }
            Ok(Ok(other)) => {
                last_err = Some(format!("unexpected Ping response: {:?}", other));
            }
            Ok(Err(err)) => {
                last_err = Some(err.to_string());
            }
            Err(_) => {
                last_err = Some("IPC Ping attempt timed out".to_string());
            }
        }
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    }
}

#[cfg(windows)]
fn wait_for_service_ipc_ready(timeout: std::time::Duration) -> anyhow::Result<()> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    runtime.block_on(wait_for_ipc_ping_ready(timeout, true))
}

/// SCM 命令行操作（需管理员权限，由 UI 通过 runas 调用）
/// 用法: p2premote-service.exe --scm <install|uninstall|start|stop|enable|disable|setup> [exe_path] [--was-running] [--exit-code-file <path>]
/// 使用 direct-only 函数，避免在已提权进程内再次触发 UAC
/// 如果指定 --exit-code-file，操作完成后将退出码写入该文件
#[cfg(windows)]
fn handle_scm_command() -> anyhow::Result<()> {
    apply_runtime_args();
    // 释放控制台窗口，避免提权后闪黑窗
    #[link(name = "kernel32")]
    extern "system" {
        fn FreeConsole() -> i32;
    }
    unsafe {
        FreeConsole();
    }

    let args: Vec<String> = std::env::args().collect();
    let action = args
        .get(2)
        .ok_or_else(|| anyhow::anyhow!("usage: p2premote-service.exe --scm <action> [exe_path]"))?;

    let pre_running_override = parse_was_running_hint(
        &args[3..],
        std::env::var("P2PREMOTE_SCM_WAS_RUNNING").ok().as_deref(),
    );

    // 查找 --exit-code-file 参数
    let exit_code_file = {
        let mut path = None;
        let mut i = 3;
        while i < args.len() {
            if args[i] == "--exit-code-file" {
                path = args.get(i + 1).map(|s| std::path::PathBuf::from(s));
                break;
            }
            i += 1;
        }
        path
    };

    // install 的 exe_path 在 --exit-code-file 之前
    let install_exe = if action == "install" || action == "setup" {
        args.get(3)
            .filter(|s| !s.starts_with('-'))
            .map(|s| std::path::PathBuf::from(s))
    } else {
        None
    };

    let main_service_before = p2premote_core::service_control::query_service_status().ok();

    let mut result = match action.as_str() {
        "install" => install_exe
            .ok_or_else(|| anyhow::anyhow!("install requires exe_path argument"))
            .and_then(|exe_path| {
                run_scm_step(|| p2premote_core::service_control::direct::install_service(&exe_path))
            }),
        "uninstall" => run_scm_step(|| {
            // 先停并等停止再删除：对运行中的服务 DeleteService 只会"标记删除"，
            // 残留的标记状态会让紧随其后的 setup（重装场景）以
            // ERROR_SERVICE_MARKED_FOR_DELETE 失败，装完后服务缺失。
            if let Ok(status) = p2premote_core::service_control::direct::query_service_status() {
                if status.installed && status.running {
                    let _ = p2premote_core::service_control::direct::stop_service();
                    wait_until_service_stopped(std::time::Duration::from_secs(60));
                }
            }
            let result = p2premote_core::service_control::direct::uninstall_service();
            if result.is_ok() {
                wait_until_service_gone(std::time::Duration::from_secs(10));
            }
            result
        }),
        "start" => run_scm_step(|| {
            p2premote_core::service_control::direct::start_service()?;
            wait_for_service_ipc_ready(std::time::Duration::from_secs(15))
        }),
        "stop" => run_scm_step(|| {
            p2premote_core::service_control::direct::stop_service()?;
            // SCM acknowledges the stop request before the process has exited.
            // The installer replaces the service executable immediately after
            // this command, so wait until the handle is really stopped.
            wait_until_service_stopped(std::time::Duration::from_secs(60));
            Ok(())
        }),
        "enable" => run_scm_step(|| p2premote_core::service_control::direct::enable_service()),
        "disable" => run_scm_step(|| p2premote_core::service_control::direct::disable_service()),
        // 复合操作：install + enable + start + IPC Ping 就绪确认，一次 UAC 完成
        "setup" => install_exe
            .ok_or_else(|| anyhow::anyhow!("setup requires exe_path argument"))
            .and_then(|exe_path| {
                run_scm_step(|| {
                    p2premote_core::service_control::direct::install_service(&exe_path)
                })?;
                run_scm_step(|| p2premote_core::service_control::direct::enable_service())?;
                // 等待 SCM 完成 config 变更后再启动
                std::thread::sleep(std::time::Duration::from_millis(500));
                // 重试 start 最多 3 次
                let mut start_err = None;
                for attempt in 1..=3 {
                    match run_scm_step(|| p2premote_core::service_control::direct::start_service())
                    {
                        Ok(()) => {
                            start_err = None;
                            break;
                        }
                        Err(e) => {
                            start_err = Some(e);
                            if attempt < 3 {
                                std::thread::sleep(std::time::Duration::from_secs(1));
                            }
                        }
                    }
                }
                if let Some(e) = start_err {
                    return Err(e);
                }
                wait_for_service_ipc_ready(std::time::Duration::from_secs(15))?;
                Ok(())
            }),
        other => Err(anyhow::anyhow!("unknown scm action: {}", other)),
    };

    if result.is_err() && matches!(action.as_str(), "setup" | "enable" | "disable") {
        let mut rollback_errors = Vec::new();
        if let Some(before) = main_service_before {
            let should_restore_running = pre_running_override.unwrap_or(before.running);
            let rollback = (|| -> anyhow::Result<()> {
                if !before.installed {
                    if let Ok(current) = p2premote_core::service_control::query_service_status() {
                        if current.running {
                            let _ = p2premote_core::service_control::direct::stop_service();
                        }
                        if current.installed {
                            p2premote_core::service_control::direct::uninstall_service()?;
                        }
                    }
                    return Ok(());
                }
                if before.enabled {
                    p2premote_core::service_control::direct::enable_service()?;
                } else {
                    p2premote_core::service_control::direct::disable_service()?;
                }
                if should_restore_running {
                    p2premote_core::service_control::direct::start_service()?;
                } else {
                    let _ = p2premote_core::service_control::direct::stop_service();
                }
                Ok(())
            })();
            if let Err(error) = rollback {
                rollback_errors.push(format!("main service rollback failed: {error}"));
            }
        }
        if !rollback_errors.is_empty() {
            let original = result
                .as_ref()
                .err()
                .map(ToString::to_string)
                .unwrap_or_else(|| "SCM transaction failed".to_string());
            result = Err(anyhow::anyhow!(
                "{original}; {}",
                rollback_errors.join("; ")
            ));
        }
    }

    // 将退出码写入临时文件（供 UI 进程读取）
    if let Some(ref path) = exit_code_file {
        let content = match &result {
            Ok(()) => "0".to_string(),
            Err(err) => format!("1\n{:#}", err),
        };
        let _ = std::fs::write(path, content);
    }

    result
}

#[cfg(windows)]
fn run_scm_step<F>(f: F) -> anyhow::Result<()>
where
    F: FnOnce() -> anyhow::Result<()>,
{
    f()
}

/// 轮询等待服务进入 Stopped（或已不存在）；超时不视为错误，交由后续步骤兜底。
#[cfg(windows)]
fn wait_until_service_stopped(timeout: std::time::Duration) {
    let deadline = std::time::Instant::now() + timeout;
    loop {
        let stopped = p2premote_core::service_control::direct::query_service_status()
            .map(|s| !s.installed || s.raw_state == "Stopped")
            .unwrap_or(true);
        if stopped {
            return;
        }
        if std::time::Instant::now() >= deadline {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(200));
    }
}

/// 轮询等待 DeleteService 真正生效（查询返回未安装）。
#[cfg(windows)]
fn wait_until_service_gone(timeout: std::time::Duration) {
    let deadline = std::time::Instant::now() + timeout;
    loop {
        let gone = p2premote_core::service_control::direct::query_service_status()
            .map(|s| !s.installed)
            .unwrap_or(true);
        if gone {
            return;
        }
        if std::time::Instant::now() >= deadline {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(200));
    }
}

#[cfg(windows)]
fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().collect();

    // 构建脚本以 `--version` 校验产物内嵌版本（与设备注册上报同源），
    // 必须放在任何初始化之前，保证无副作用、秒退
    if args.iter().any(|arg| arg == "--version" || arg == "-V") {
        println!(
            "p2premote-service {}",
            p2premote_core::device::client_version()
        );
        return Ok(());
    }

    if args.iter().any(|arg| arg == "--foreground") {
        apply_runtime_args();
        init_logging();
        tracing::info!(
            "[service] starting in foreground mode, pid={}",
            std::process::id()
        );
        return run_foreground();
    }

    if args.iter().any(|arg| arg == "--scm") {
        match handle_scm_command() {
            Ok(()) => std::process::exit(0),
            Err(e) => {
                eprintln!("scm operation failed: {}", e);
                std::process::exit(1);
            }
        }
    }

    apply_runtime_args();
    init_logging();

    match windows_service::service_dispatcher::start(SERVICE_NAME, ffi_service_main) {
        Ok(()) => Ok(()),
        Err(err) => {
            error!("failed to start service dispatcher: {} ({:?})", err, err);
            run_foreground()
        }
    }
}

#[cfg(not(windows))]
fn main() -> anyhow::Result<()> {
    // 构建脚本以 `--version` 校验产物内嵌版本（与设备注册上报同源），
    // 必须放在任何初始化之前，保证无副作用、秒退
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|arg| arg == "--version" || arg == "-V") {
        println!(
            "p2premote-service {}",
            p2premote_core::device::client_version()
        );
        return Ok(());
    }

    apply_runtime_args();
    init_logging();
    #[cfg(target_os = "linux")]
    {
        let backend = p2premote_core::wgvpn::initialize_linux_wireguard_backend();
        tracing::info!(
            "[service] Linux WireGuard backend selected: {}",
            backend.as_str()
        );
    }
    run_foreground()
}

#[cfg(windows)]
fn run_foreground() -> anyhow::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    let result = runtime.block_on(run_service_foreground());
    result
}

#[cfg(not(windows))]
fn run_foreground() -> anyhow::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    runtime.block_on(run_unix_service_foreground())
}

#[cfg(not(windows))]
async fn run_unix_service_foreground() -> anyhow::Result<()> {
    use tokio::signal::unix::{signal, SignalKind};

    let mut sigterm = signal(SignalKind::terminate())
        .map_err(|err| anyhow::anyhow!("failed to register SIGTERM handler: {err}"))?;
    let mut sigint = signal(SignalKind::interrupt())
        .map_err(|err| anyhow::anyhow!("failed to register SIGINT handler: {err}"))?;

    let mut service_task = tokio::spawn(run_service_foreground());

    tokio::select! {
        res = &mut service_task => {
            return match res {
                Ok(inner) => inner,
                Err(join_err) => Err(anyhow::anyhow!("service task panicked: {join_err}")),
            };
        }
        _ = sigterm.recv() => {
            tracing::info!("[service] received SIGTERM, initiating graceful shutdown");
            request_shutdown();
        }
        _ = sigint.recv() => {
            tracing::info!("[service] received SIGINT, initiating graceful shutdown");
            request_shutdown();
        }
    }

    match service_task.await {
        Ok(inner) => inner,
        Err(join_err) => Err(anyhow::anyhow!(
            "service task panicked during graceful shutdown: {join_err}"
        )),
    }
}

#[cfg(windows)]
fn run_foreground_with_readiness(
    ready_tx: std::sync::mpsc::Sender<Result<(), String>>,
) -> anyhow::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    runtime.block_on(async move {
        let mut service_task = tokio::spawn(run_service_foreground());
        let readiness = tokio::select! {
            res = &mut service_task => {
                let err_msg = match res {
                    Ok(Ok(())) => "service exited unexpectedly before IPC became ready".to_string(),
                    Ok(Err(err)) => format!("{err:#}"),
                    Err(join_err) => format!("service task panicked during startup: {join_err}"),
                };
                let _ = ready_tx.send(Err(err_msg.clone()));
                return Err(anyhow::anyhow!(err_msg));
            }
            probe = wait_for_ipc_ping_ready(std::time::Duration::from_secs(30), false) => probe,
        };
        match readiness {
            Ok(()) => {
                let _ = ready_tx.send(Ok(()));
            }
            Err(err) => {
                let err_msg = format!("service initialization failed readiness check: {err:#}");
                let _ = ready_tx.send(Err(err_msg.clone()));
                request_shutdown();
                let _ = tokio::time::timeout(std::time::Duration::from_secs(5), &mut service_task)
                    .await;
                return Err(anyhow::anyhow!(err_msg));
            }
        }
        match service_task.await {
            Ok(res) => res,
            Err(join_err) => Err(anyhow::anyhow!("service task panicked: {join_err}")),
        }
    })
}

#[cfg(windows)]
fn resolve_scm_exit_code(
    stop_requested: bool,
    join_outcome: Result<anyhow::Result<()>, ()>,
) -> windows_service::service::ServiceExitCode {
    use windows_service::service::ServiceExitCode;
    match join_outcome {
        Ok(Ok(())) if stop_requested => ServiceExitCode::Win32(0),
        Ok(Ok(())) => {
            error!("service runtime exited unexpectedly without stop signal");
            ServiceExitCode::ServiceSpecific(1)
        }
        Ok(Err(err)) => {
            error!("service runtime failed: {:#}", err);
            ServiceExitCode::ServiceSpecific(1)
        }
        Err(()) => {
            error!("service runtime panicked");
            ServiceExitCode::ServiceSpecific(1)
        }
    }
}

#[cfg(windows)]
fn service_entry(_arguments: Vec<OsString>) {
    if let Err(err) = service_main() {
        error!("service main failed: {:#?}", err);
    }
}

#[cfg(windows)]
fn service_main() -> anyhow::Result<()> {
    use anyhow::Context;
    use std::sync::mpsc;
    use windows_service::service::{
        ServiceControl, ServiceControlAccept, ServiceExitCode, ServiceState, ServiceStatus,
    };
    use windows_service::service_control_handler::{self, ServiceControlHandlerResult};

    let (shutdown_tx, shutdown_rx) = mpsc::channel::<()>();

    let status_handle =
        service_control_handler::register(SERVICE_NAME, move |control_event| match control_event {
            ServiceControl::Stop | ServiceControl::Shutdown => {
                let _ = shutdown_tx.send(());
                ServiceControlHandlerResult::NoError
            }
            ServiceControl::Interrogate => ServiceControlHandlerResult::NoError,
            _ => ServiceControlHandlerResult::NotImplemented,
        })
        .context("register service control handler")?;

    // 报告 StartPending，直到配置/策略加载与 IPC 监听真正就绪后才切换为 Running
    let mut checkpoint: u32 = 1;
    status_handle
        .set_service_status(ServiceStatus {
            service_type: SERVICE_TYPE,
            current_state: ServiceState::StartPending,
            controls_accepted: ServiceControlAccept::empty(),
            exit_code: ServiceExitCode::Win32(0),
            checkpoint,
            wait_hint: std::time::Duration::from_secs(15),
            process_id: None,
        })
        .context("report StartPending")?;

    let (ready_tx, ready_rx) = mpsc::channel::<Result<(), String>>();

    // 在独立线程运行 service 逻辑
    let service_result = std::thread::spawn(move || {
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || {
            run_foreground_with_readiness(ready_tx)
        }));
        match result {
            Ok(value) => value,
            Err(_) => Err(anyhow::anyhow!("runtime thread panicked")),
        }
    });

    // 等待关键初始化完成（配置/访问策略加载 + IPC Ping 就绪）
    let mut stop_requested = false;
    let mut startup_ready = false;
    let mut last_checkpoint_at = std::time::Instant::now();
    loop {
        match ready_rx.try_recv() {
            Ok(Ok(())) => {
                startup_ready = true;
                break;
            }
            Ok(Err(err)) => {
                error!("service startup initialization failed: {}", err);
                break;
            }
            Err(mpsc::TryRecvError::Disconnected) => {
                error!("service startup readiness channel closed unexpectedly");
                break;
            }
            Err(mpsc::TryRecvError::Empty) => {}
        }
        match shutdown_rx.try_recv() {
            Ok(_) | Err(mpsc::TryRecvError::Disconnected) => {
                stop_requested = true;
                break;
            }
            Err(mpsc::TryRecvError::Empty) => {}
        }
        if service_result.is_finished() {
            break;
        }
        if last_checkpoint_at.elapsed() >= std::time::Duration::from_secs(1) {
            checkpoint = checkpoint.saturating_add(1);
            last_checkpoint_at = std::time::Instant::now();
            let _ = status_handle.set_service_status(ServiceStatus {
                service_type: SERVICE_TYPE,
                current_state: ServiceState::StartPending,
                controls_accepted: ServiceControlAccept::empty(),
                exit_code: ServiceExitCode::Win32(0),
                checkpoint,
                wait_hint: std::time::Duration::from_secs(15),
                process_id: None,
            });
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }

    if !startup_ready {
        request_shutdown();
        let exit_code = resolve_scm_exit_code(stop_requested, service_result.join().map_err(|_| ()));
        status_handle.set_service_status(ServiceStatus {
            service_type: SERVICE_TYPE,
            current_state: ServiceState::Stopped,
            controls_accepted: ServiceControlAccept::empty(),
            exit_code,
            checkpoint: 0,
            wait_hint: std::time::Duration::from_secs(0),
            process_id: None,
        })?;
        return Ok(());
    }

    // 关键初始化已就绪，报告 Running
    status_handle
        .set_service_status(ServiceStatus {
            service_type: SERVICE_TYPE,
            current_state: ServiceState::Running,
            controls_accepted: ServiceControlAccept::STOP | ServiceControlAccept::SHUTDOWN,
            exit_code: ServiceExitCode::Win32(0),
            checkpoint: 0,
            wait_hint: std::time::Duration::from_secs(0),
            process_id: None,
        })
        .context("report Running")?;

    loop {
        match shutdown_rx.try_recv() {
            Ok(_) | Err(mpsc::TryRecvError::Disconnected) => {
                stop_requested = true;
                break;
            }
            Err(mpsc::TryRecvError::Empty) => {}
        }
        if service_result.is_finished() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(200));
    }

    // 报告 StopPending
    status_handle.set_service_status(ServiceStatus {
        service_type: SERVICE_TYPE,
        current_state: ServiceState::StopPending,
        controls_accepted: ServiceControlAccept::empty(),
        exit_code: ServiceExitCode::Win32(0),
        checkpoint: 1,
        wait_hint: std::time::Duration::from_secs(10),
        process_id: None,
    })?;

    // 通知 runtime 停止
    request_shutdown();

    // 等待 service 线程结束，按是否异常退出向 SCM 上报正确退出码
    let exit_code = resolve_scm_exit_code(stop_requested, service_result.join().map_err(|_| ()));

    // 报告 Stopped
    status_handle.set_service_status(ServiceStatus {
        service_type: SERVICE_TYPE,
        current_state: ServiceState::Stopped,
        controls_accepted: ServiceControlAccept::empty(),
        exit_code,
        checkpoint: 0,
        wait_hint: std::time::Duration::from_secs(0),
        process_id: None,
    })?;

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_was_running_hint_handles_cli_flag_and_env() {
        let flag = vec!["--was-running".to_string()];
        assert_eq!(parse_was_running_hint(&flag, None), Some(true));

        let explicit_false = vec!["--was-running".to_string(), "false".to_string()];
        assert_eq!(parse_was_running_hint(&explicit_false, Some("1")), Some(false));

        let kv = vec!["--was-running=1".to_string()];
        assert_eq!(parse_was_running_hint(&kv, None), Some(true));

        let empty: Vec<String> = Vec::new();
        assert_eq!(parse_was_running_hint(&empty, Some("true")), Some(true));
        assert_eq!(parse_was_running_hint(&empty, Some("0")), Some(false));
        assert_eq!(parse_was_running_hint(&empty, None), None);
    }

    #[cfg(windows)]
    #[test]
    fn scm_exit_code_reports_nonzero_on_runtime_failure_or_unexpected_exit() {
        use windows_service::service::ServiceExitCode;

        assert_eq!(
            resolve_scm_exit_code(true, Ok(Ok(()))),
            ServiceExitCode::Win32(0)
        );
        assert_eq!(
            resolve_scm_exit_code(false, Ok(Ok(()))),
            ServiceExitCode::ServiceSpecific(1)
        );
        assert_eq!(
            resolve_scm_exit_code(true, Ok(Err(anyhow::anyhow!("boom")))),
            ServiceExitCode::ServiceSpecific(1)
        );
        assert_eq!(
            resolve_scm_exit_code(false, Err(())),
            ServiceExitCode::ServiceSpecific(1)
        );
    }
}
