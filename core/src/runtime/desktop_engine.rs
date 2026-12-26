use super::*;
use std::{
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

/// RustDeskTiny owns its listener and defaults to this direct-access port.
/// A future per-device preference may override the connection target only; p2pRemote must never
/// write the value into RustDeskTiny's configuration or manage its host lifecycle.
pub(super) const DEFAULT_RUSTDESK_TINY_PORT: u16 = 21118;

pub(super) async fn start_active_desktop_session(
    _shared: &Arc<Mutex<SharedRuntimeState>>,
    peer_device_id: i64,
    rustdesk_tiny_port: Option<u16>,
) -> Result<serde_json::Value> {
    let (address, port) = resolve_session_target(peer_device_id, rustdesk_tiny_port)?;
    if !cfg!(windows) {
        return Err(anyhow!(
            "desktop_platform_unsupported: open RustDeskTiny manually and connect to the peer virtual IP"
        ));
    }
    if is_windows_session_zero() {
        return Err(anyhow!(
            "desktop_session_requires_interactive_caller: launch RustDeskTiny from the interactive user session (GUI or CLI) instead of Windows Session 0 service"
        ));
    }

    let executable = resolve_desktop_executable()?;
    let address_for_process = address.clone();
    tokio::task::spawn_blocking(move || launch_controller(&executable, &address_for_process))
        .await
        .map_err(|error| anyhow!("desktop_controller_start_task_failed: {error}"))??;

    Ok(serde_json::json!({
        "state": "launched",
        "window": "native",
        "address": address,
        "port": port,
    }))
}

/// 校验目标设备是否具备已生效的主动 WGVPN 隧道并返回远程桌面连接地址与端口。
fn resolve_session_target(
    peer_device_id: i64,
    rustdesk_tiny_port: Option<u16>,
) -> Result<(String, u16)> {
    let session = require_wgvpn_session(peer_device_id)?;
    if !session.is_active || session.approval_pending {
        return Err(anyhow!("desktop_controller_requires_active_tunnel"));
    }
    let port = rustdesk_tiny_port.unwrap_or(DEFAULT_RUSTDESK_TINY_PORT);
    if port == 0 {
        return Err(anyhow!("desktop_port_invalid"));
    }
    let address = format!("{}:{}", session.peer_virtual_ip, port);
    Ok((address, port))
}

/// 判断当前进程是否运行在 Windows Session 0（非交互式 SCM 服务会话）。
#[cfg(windows)]
fn is_windows_session_zero() -> bool {
    #[link(name = "kernel32")]
    extern "system" {
        fn GetCurrentProcessId() -> u32;
        fn ProcessIdToSessionId(dw_process_id: u32, p_session_id: *mut u32) -> i32;
    }
    let mut session_id: u32 = u32::MAX;
    let ok = unsafe { ProcessIdToSessionId(GetCurrentProcessId(), &mut session_id) };
    ok != 0 && session_id == 0
}

#[cfg(not(windows))]
fn is_windows_session_zero() -> bool {
    false
}

fn launch_controller(executable: &Path, address: &str) -> Result<()> {
    let child = Command::new(executable)
        .args(["--connect", address])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .with_context(|| format!("start RustDeskTiny controller at {address}"))?;
    info!(
        pid = child.id(),
        address, "[Desktop] RustDeskTiny controller launched"
    );
    Ok(())
}

fn require_wgvpn_session(peer_device_id: i64) -> Result<crate::p2p::wgvpn_flow::WgVpnSession> {
    wgvpn_flow::snapshot_sessions()
        .into_iter()
        .find(|session| session.peer_device_id == peer_device_id)
        .ok_or_else(|| anyhow!("desktop_wgvpn_session_not_found"))
}

fn resolve_desktop_executable() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os("RUSTDESK_TINY_PATH") {
        return validate_desktop_path(PathBuf::from(path));
    }
    #[cfg(windows)]
    {
        let resources_dir = std::env::current_exe()
            .ok()
            .and_then(|path| path.parent().map(Path::to_path_buf))
            .ok_or_else(|| anyhow!("engine_path_resolution_failed"))?;
        let engine_dir = resources_dir.join("RustDeskTiny");
        for executable_name in ["rustdesk.exe", "RustDeskTiny.exe", "RustDeskTinyLegacy.exe"] {
            let candidate = engine_dir.join(executable_name);
            if candidate.is_file() {
                return Ok(candidate);
            }
        }
        Err(anyhow!(
            "desktop_executable_not_found: expected rustdesk.exe, RustDeskTiny.exe, or RustDeskTinyLegacy.exe under {}",
            engine_dir.display()
        ))
    }
    #[cfg(not(windows))]
    Err(anyhow!("desktop_platform_unsupported"))
}

fn validate_desktop_path(path: PathBuf) -> Result<PathBuf> {
    if path.is_file() {
        Ok(path)
    } else {
        Err(anyhow!("desktop_executable_not_found: {}", path.display()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_port_matches_rustdesk_tiny_direct_access() {
        assert_eq!(DEFAULT_RUSTDESK_TINY_PORT, 21118);
    }
}
