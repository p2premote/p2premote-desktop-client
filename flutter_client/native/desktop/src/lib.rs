use p2premote_core::control::{send_command, Data};
use std::ffi::{c_char, CStr, CString};
use std::sync::OnceLock;
mod desktop;
#[cfg(windows)]
mod events;
mod external_tools;
mod startup;

static RUNTIME: OnceLock<Result<tokio::runtime::Runtime, String>> = OnceLock::new();

fn runtime() -> Result<&'static tokio::runtime::Runtime, String> {
    RUNTIME
        .get_or_init(|| tokio::runtime::Runtime::new().map_err(|error| error.to_string()))
        .as_ref()
        .map_err(Clone::clone)
}

fn execute(request: &str) -> Result<String, String> {
    let value: serde_json::Value =
        serde_json::from_str(request).map_err(|error| error.to_string())?;
    match value["t"].as_str() {
        Some("ParseInviteInfo") => {
            let input = value["c"]["input"]
                .as_str()
                .ok_or_else(|| "input must be a string".to_owned())?;
            let parsed = p2premote_core::invite::parse_invite_info(input);
            return Ok(serde_json::json!({
                "t":"CommandResponse", "c":{"ok":true,"data":parsed}
            })
            .to_string());
        }
        Some("SetAutoStart") => {
            let enabled = value["c"]["enabled"]
                .as_bool()
                .ok_or_else(|| "enabled must be a boolean".to_owned())?;
            startup::set(runtime()?, enabled)?;
            return Ok(serde_json::json!({"t":"CommandResponse","c":{"ok":true,"data":{"auto_start":enabled}}}).to_string());
        }
        Some("LaunchWindowsRdp") => {
            let address = value["c"]["address"]
                .as_str()
                .ok_or_else(|| "缺少远程桌面地址".to_owned())?;
            desktop::launch_windows_rdp(address)?;
            return Ok(serde_json::json!({"t":"CommandResponse","c":{"ok":true}}).to_string());
        }
        Some("GetBackgroundService") => {
            let status = p2premote_core::service_control::query_service_status()
                .map_err(|error| error.to_string())?;
            return Ok(serde_json::json!({
                "t": "CommandResponse", "c": {"ok": true, "data": status}
            })
            .to_string());
        }
        Some("SetBackgroundService") => {
            let enabled = value["c"]["enabled"]
                .as_bool()
                .ok_or_else(|| "enabled must be a boolean".to_owned())?;
            #[cfg(target_os = "linux")]
            {
                let action = if enabled { "enable" } else { "disable" };
                let result = std::process::Command::new("pkexec")
                    .args([
                        "/usr/bin/systemctl",
                        action,
                        "--now",
                        "p2premote-service.service",
                    ])
                    .output()
                    .map_err(|error| format!("无法管理后台服务：{error}"))?;
                if !result.status.success() {
                    return Err(format!(
                        "后台服务操作失败：{}",
                        String::from_utf8_lossy(&result.stderr).trim()
                    ));
                }
                return Ok(serde_json::json!({"t":"CommandResponse","c":{"ok":true}}).to_string());
            }
            #[cfg(not(target_os = "linux"))]
            {
                if enabled {
                    #[cfg(windows)]
                    let executable = std::env::current_exe()
                        .map_err(|error| error.to_string())?
                        .with_file_name("resources")
                        .join("p2premote-service.exe");
                    #[cfg(not(windows))]
                    let executable = p2premote_core::config::default_service_path();
                    p2premote_core::service_control::install_service(&executable)
                        .and_then(|_| p2premote_core::service_control::enable_service())
                        .and_then(|_| p2premote_core::service_control::start_service())
                        .map_err(|error| error.to_string())?;
                } else {
                    p2premote_core::service_control::stop_service()
                        .and_then(|_| p2premote_core::service_control::disable_service())
                        .map_err(|error| error.to_string())?;
                }
                return Ok(
                    serde_json::json!({"t": "CommandResponse", "c": {"ok": true}}).to_string(),
                );
            }
        }
        Some("ShutdownAll") => {
            shutdown_all(runtime()?)?;
            return Ok(
                serde_json::json!({"t": "CommandResponse", "c": {"ok": true}}).to_string(),
            );
        }
        Some("ExportLogs") => {
            let destination = value["c"]["destination"]
                .as_str()
                .filter(|path| !path.trim().is_empty())
                .ok_or_else(|| "请选择日志导出路径".to_owned())?;
            let count = p2premote_core::logging::export_logs(std::path::Path::new(destination))
                .map_err(|error| error.to_string())?;
            return Ok(serde_json::json!({
                "t": "CommandResponse", "c": {"ok": true, "data": count}
            })
            .to_string());
        }
        Some("GetExternalTools") => {
            let sync_managed = value["c"]["sync_managed"].as_bool().unwrap_or(false);
            let cfg = if sync_managed {
                let explicit_tiny = value["c"]["rustdesk_tiny_path"].as_str();
                external_tools::load_and_sync(explicit_tiny)?
            } else {
                external_tools::load_config()?
            };
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {
                    "ok": true,
                    "data": {
                        "version": cfg.version,
                        "config_path": external_tools::config_file_path().to_string_lossy(),
                        "tools": cfg.tools,
                    }
                }
            })
            .to_string());
        }
        Some("SyncExternalTools") => {
            let explicit_tiny = value["c"]["rustdesk_tiny_path"].as_str();
            let cfg = external_tools::load_and_sync(explicit_tiny)?;
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {
                    "ok": true,
                    "data": {
                        "version": cfg.version,
                        "config_path": external_tools::config_file_path().to_string_lossy(),
                        "tools": cfg.tools,
                    }
                }
            })
            .to_string());
        }
        Some("SaveExternalTools") => {
            let tools: Vec<external_tools::ExternalTool> =
                serde_json::from_value(value["c"]["tools"].clone())
                    .map_err(|e| format!("外置工具数据格式无效：{e}"))?;
            let cfg = external_tools::save_tools(tools)?;
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {
                    "ok": true,
                    "data": {
                        "version": cfg.version,
                        "config_path": external_tools::config_file_path().to_string_lossy(),
                        "tools": cfg.tools,
                    }
                }
            })
            .to_string());
        }
        Some("DetectPresetTools") => {
            let presets = external_tools::detect_presets();
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true, "data": presets}
            })
            .to_string());
        }
        Some("ExtractToolIcon") => {
            let tool_id = value["c"]["tool_id"].as_str().unwrap_or("tool");
            let executable_path = value["c"]["executable_path"]
                .as_str()
                .ok_or_else(|| "缺少程序路径".to_owned())?;
            let extracted = external_tools::extract_tool_icon(tool_id, executable_path);
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true, "data": {"path": extracted}}
            })
            .to_string());
        }
        Some("ImportToolIcon") => {
            let tool_id = value["c"]["tool_id"].as_str().unwrap_or("tool");
            let source_path = value["c"]["source_path"]
                .as_str()
                .ok_or_else(|| "缺少图标路径".to_owned())?;
            let cached = external_tools::import_tool_icon(tool_id, source_path)?;
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true, "data": {"path": cached}}
            })
            .to_string());
        }
        Some("PickToolFile") => {
            let mode = value["c"]["mode"].as_str().unwrap_or("executable");
            let picked = external_tools::pick_file(mode)?;
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true, "data": {"path": picked}}
            })
            .to_string());
        }
        Some("OpenExternalToolsFolder") => {
            external_tools::open_config_folder()?;
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true}
            })
            .to_string());
        }
        Some("LaunchExternalTool") => {
            let peer_device_id = value["c"]["peer_device_id"]
                .as_i64()
                .ok_or_else(|| "缺少目标设备 ID".to_owned())?;
            let tool_id = value["c"]["tool_id"]
                .as_str()
                .ok_or_else(|| "缺少外置工具 ID".to_owned())?;
            let override_host = value["c"]["host"].as_str();
            let override_port = value["c"]["port"].as_u64().and_then(|p| u16::try_from(p).ok());
            let rdp_port = value["c"]["rdp_port"]
                .as_u64()
                .and_then(|p| u16::try_from(p).ok());
            let device_name = value["c"]["device_name"].as_str();
            let username = value["c"]["username"].as_str();
            let launched = external_tools::launch_tool(
                runtime()?,
                peer_device_id,
                tool_id,
                override_host,
                override_port,
                rdp_port,
                device_name,
                username,
            )?;
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true, "data": launched}
            })
            .to_string());
        }
        Some("OpenSystemSettings") => {
            #[cfg(target_os = "macos")]
            {
                let target = value["c"]["url"]
                    .as_str()
                    .unwrap_or("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture");
                std::process::Command::new("/usr/bin/open")
                    .arg(target)
                    .spawn()
                    .map_err(|e| format!("无法打开系统设置：{e}"))?;
            }
            return Ok(serde_json::json!({
                "t": "CommandResponse",
                "c": {"ok": true}
            })
            .to_string());
        }
        _ => {}
    }
    let command: Data = serde_json::from_value(value).map_err(|error| error.to_string())?;
    let runtime = runtime()?;
    if let Data::StartDesktopSession {
        peer_device_id,
        rustdesk_tiny_port,
    } = command
    {
        return desktop::launch(runtime, peer_device_id, rustdesk_tiny_port);
    }
    let response = runtime
        .block_on(send_command(command))
        .map_err(|error| error.to_string())?;
    serde_json::to_string(&response).map_err(|error| error.to_string())
}

fn send_graceful_shutdown_ipc(runtime: &tokio::runtime::Runtime) -> bool {
    runtime
        .block_on(async {
            tokio::time::timeout(
                std::time::Duration::from_secs(5),
                send_command(Data::ShutdownGracefully),
            )
            .await
        })
        .ok()
        .and_then(Result::ok)
        .map(|response| {
            matches!(
                response,
                Data::CommandResponse { ok: true, .. }
            )
        })
        .unwrap_or(false)
}

#[cfg(windows)]
fn send_notifier_shutdown_to(addr: std::net::SocketAddr) {
    use std::io::Write;
    let timeout = std::time::Duration::from_millis(500);
    if let Ok(mut stream) = std::net::TcpStream::connect_timeout(&addr, timeout) {
        let _ = stream.set_write_timeout(Some(timeout));
        let _ = stream.write_all(br#"{"command":"shutdown"}"#);
    }
}

#[cfg(windows)]
fn wait_for_windows_service_stopped(timeout: std::time::Duration) -> bool {
    let deadline = std::time::Instant::now() + timeout;
    loop {
        match p2premote_core::service_control::query_service_status() {
            Ok(status) if !status.installed || !status.running => return true,
            _ => {}
        }
        if std::time::Instant::now() >= deadline {
            return false;
        }
        std::thread::sleep(std::time::Duration::from_millis(200));
    }
}

/// 停止后台服务（以及 Windows 上的通知代理），用于托盘"完全关闭"操作。
/// 不修改开机自启配置，以便用户下次打开客户端或重启后正常恢复。
fn shutdown_all(runtime: &tokio::runtime::Runtime) -> Result<(), String> {
    #[cfg(windows)]
    {
        let graceful_sent = send_graceful_shutdown_ipc(runtime);
        let status = p2premote_core::service_control::query_service_status()
            .map_err(|error| error.to_string())?;
        if status.installed && status.running {
            let stopped_gracefully = graceful_sent
                && wait_for_windows_service_stopped(std::time::Duration::from_secs(10));
            if !stopped_gracefully {
                p2premote_core::service_control::stop_service()
                    .map_err(|error| error.to_string())?;
                if !wait_for_windows_service_stopped(std::time::Duration::from_secs(10)) {
                    return Err("停止后台服务超时，请稍后重试".to_owned());
                }
            }
        }
        if let Ok(addr) = "127.0.0.1:48086".parse() {
            send_notifier_shutdown_to(addr);
        }
        Ok(())
    }
    #[cfg(target_os = "linux")]
    {
        let status = p2premote_core::service_control::query_service_status()
            .map_err(|error| error.to_string())?;
        if status.installed && status.running {
            if p2premote_core::service_control::stop_service().is_err() {
                let result = std::process::Command::new("pkexec")
                    .args(["/usr/bin/systemctl", "stop", "p2premote-service.service"])
                    .output()
                    .map_err(|error| format!("无法停止后台服务：{error}"))?;
                if !result.status.success() {
                    return Err(format!(
                        "停止后台服务失败：{}",
                        String::from_utf8_lossy(&result.stderr).trim()
                    ));
                }
            }
        } else {
            let _ = send_graceful_shutdown_ipc(runtime);
        }
        Ok(())
    }
    #[cfg(target_os = "macos")]
    {
        let status = p2premote_core::service_control::query_service_status()
            .map_err(|error| error.to_string())?;
        if status.installed && status.running {
            p2premote_core::service_control::stop_service().map_err(|error| error.to_string())?;
        } else {
            let _ = send_graceful_shutdown_ipc(runtime);
        }
        Ok(())
    }
}

/// The caller supplies a UTF-8, NUL-terminated request and releases the returned
/// buffer with p2premote_free after copying it.
///
/// # Safety
/// request must point to a valid C string for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn p2premote_command(request: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if request.is_null() {
            return Err("Empty request".to_owned());
        }
        let request = unsafe { CStr::from_ptr(request) }
            .to_str()
            .map_err(|error| error.to_string())?;
        execute(request)
    })
    .unwrap_or_else(|_| Err("Native command failed".to_owned()));
    let envelope = match result {
        Ok(response) => serde_json::json!({"response": response}),
        Err(error) => serde_json::json!({"error": error}),
    };
    CString::new(envelope.to_string()).unwrap().into_raw()
}

/// Starts the Windows service event subscription for the installed application.
/// # Safety
/// directory must be a valid, NUL-terminated UTF-8 application directory.
#[cfg(windows)]
#[no_mangle]
pub unsafe extern "C" fn p2premote_events_start(directory: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if directory.is_null() {
            return Err("Application directory is required".to_owned());
        }
        let path = unsafe { CStr::from_ptr(directory) }
            .to_str()
            .map_err(|error| error.to_string())?;
        events::start(std::path::PathBuf::from(path))
    })
    .unwrap_or_else(|_| Err("Cannot start service events".to_owned()));
    let value = match result {
        Ok(()) => serde_json::json!({"ok":true}),
        Err(error) => serde_json::json!({"error":error}),
    };
    CString::new(value.to_string()).unwrap().into_raw()
}

/// Blocks until the next event. A null result marks the end of the subscription.
/// Release non-null buffers with p2premote_free.
#[cfg(windows)]
#[no_mangle]
pub extern "C" fn p2premote_events_next() -> *mut c_char {
    match std::panic::catch_unwind(events::next)
        .unwrap_or_else(|_| Err("Service event reader failed".to_owned()))
    {
        Ok(Some(value)) => CString::new(value).unwrap().into_raw(),
        Ok(None) => std::ptr::null_mut(),
        Err(error) => {
            CString::new(serde_json::json!({"kind":"fatal","data":{"message":error}}).to_string())
                .unwrap()
                .into_raw()
        }
    }
}

/// Cancels the subscription and releases a blocked event reader.
#[cfg(windows)]
#[no_mangle]
pub extern "C" fn p2premote_events_stop() {
    let _ = std::panic::catch_unwind(events::stop);
}

/// # Safety
/// response must be an unreleased pointer returned by p2premote_command.
#[no_mangle]
pub unsafe extern "C" fn p2premote_free(response: *mut c_char) {
    if !response.is_null() {
        drop(unsafe { CString::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_command_returns_a_releasable_error() {
        let request = CString::new(r#"{"t":"UnknownCommand"}"#).unwrap();
        unsafe {
            let response = p2premote_command(request.as_ptr());
            let value: serde_json::Value =
                serde_json::from_slice(CStr::from_ptr(response).to_bytes()).unwrap();
            p2premote_free(response);
            assert!(value["error"].as_str().unwrap().contains("UnknownCommand"));
        }
    }

    #[test]
    fn null_request_returns_an_error() {
        unsafe {
            let response = p2premote_command(std::ptr::null());
            let value: serde_json::Value =
                serde_json::from_slice(CStr::from_ptr(response).to_bytes()).unwrap();
            p2premote_free(response);
            assert_eq!(value["error"], "Empty request");
        }
    }

    #[cfg(windows)]
    #[test]
    fn notifier_shutdown_sends_expected_json_payload() {
        use std::io::Read;
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut body = String::new();
            stream.read_to_string(&mut body).unwrap();
            body
        });
        send_notifier_shutdown_to(addr);
        let received = server.join().unwrap();
        assert_eq!(received, r#"{"command":"shutdown"}"#);
    }

    #[test]
    fn get_external_tools_is_readonly_and_propagates_parse_errors() {
        let _guard = external_tools::tests::ENV_LOCK.lock().unwrap();
        let tmp = std::env::temp_dir().join(format!(
            "p2p-lib-ext-tools-{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&tmp).unwrap();
        let cfg_path = tmp.join("external_tools.json");
        let fake_tiny = tmp.join("RustDeskTiny.exe");
        std::fs::write(&fake_tiny, b"stub").unwrap();
        let _env = external_tools::tests::EnvVarGuard::set("P2PREMOTE_EXTERNAL_TOOLS_FILE", &cfg_path);

        // 1. 默认 GetExternalTools 仅只读，即使带 rustdesk_tiny_path 也不会隐式写盘
        let get_req = serde_json::json!({
            "t": "GetExternalTools",
            "c": {"rustdesk_tiny_path": fake_tiny.to_string_lossy()}
        })
        .to_string();
        let get_resp: serde_json::Value =
            serde_json::from_str(&execute(&get_req).unwrap()).unwrap();
        assert_eq!(get_resp["c"]["ok"], true);
        assert_eq!(get_resp["c"]["data"]["tools"].as_array().unwrap().len(), 0);
        assert!(!cfg_path.exists());

        // 2. 显式 SyncExternalTools 同步托管项并落盘
        let sync_req = serde_json::json!({
            "t": "SyncExternalTools",
            "c": {"rustdesk_tiny_path": fake_tiny.to_string_lossy()}
        })
        .to_string();
        let sync_resp: serde_json::Value =
            serde_json::from_str(&execute(&sync_req).unwrap()).unwrap();
        assert_eq!(sync_resp["c"]["ok"], true);
        assert_eq!(sync_resp["c"]["data"]["tools"].as_array().unwrap().len(), 1);
        assert!(cfg_path.is_file());

        // 3. 配置文件损坏时，GetExternalTools 与 SyncExternalTools 均返回明确错误而不是空列表
        std::fs::write(&cfg_path, "{broken").unwrap();
        let err = execute(&get_req).unwrap_err();
        assert!(err.contains("解析 external_tools.json 失败"), "got: {err}");
        let sync_err = execute(&sync_req).unwrap_err();
        assert!(sync_err.contains("解析 external_tools.json 失败"), "got: {sync_err}");

        drop(_env);
        let _ = std::fs::remove_dir_all(&tmp);
    }
}
