use p2premote_core::control::{send_command, Data};
use std::path::PathBuf;
use std::process::{Command, Stdio};

pub fn launch(
    runtime: &tokio::runtime::Runtime,
    peer: i64,
    port: Option<u16>,
) -> Result<String, String> {
    let response = runtime
        .block_on(send_command(Data::Status))
        .map_err(|error| error.to_string())?;
    let status = match response {
        Data::CommandResponse {
            ok: true,
            status: Some(status),
            ..
        } => status,
        Data::StatusChanged(status) => status,
        _ => return Err("后台未返回连接状态".into()),
    };
    let session = status
        .wgvpn_sessions
        .iter()
        .find(|session| {
            session.peer_device_id == peer && session.is_active && !session.approval_pending
        })
        .ok_or_else(|| "请先连接并等待对端允许".to_owned())?;
    let port = port.unwrap_or(21121);
    if port == 0 {
        return Err("远程桌面端口无效".into());
    }
    let address = format!("{}:{}", session.peer_virtual_ip, port);
    let executable = executable()?;
    Command::new(executable)
        .args(["--connect", &address])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|error| format!("无法启动 RustDeskTiny：{error}"))?;
    Ok(
        serde_json::json!({"t":"CommandResponse","c":{"ok":true,"data":{"state":"launched"}}})
            .to_string(),
    )
}

fn executable() -> Result<PathBuf, String> {
    #[cfg(target_os = "linux")]
    let candidates = vec![PathBuf::from(
        p2premote_core::device::LINUX_RUSTDESK_TINY_EXECUTABLE,
    )];
    #[cfg(any(windows, target_os = "macos"))]
    let directory = std::env::current_exe()
        .map_err(|error| error.to_string())?
        .parent()
        .ok_or_else(|| "无法定位应用目录".to_owned())?
        .to_path_buf();
    #[cfg(windows)]
    let candidates = vec![
        directory.join("resources/RustDeskTiny/RustDeskTiny.exe"),
        directory.join("resources/RustDeskTiny/RustDeskTinyLegacy.exe"),
    ];
    #[cfg(target_os = "macos")]
    let candidates =
        vec![directory.join("../Resources/resources/RustDeskTiny.app/Contents/MacOS/RustDeskTiny")];
    candidates
        .into_iter()
        .find(|path| path.is_file())
        .ok_or_else(|| "安装包中缺少 RustDeskTiny".into())
}

pub fn launch_windows_rdp(address: &str) -> Result<(), String> {
    let address = address.trim();
    if address.is_empty() || address.chars().any(char::is_whitespace) {
        return Err("远程桌面地址无效".into());
    }
    #[cfg(windows)]
    {
        let path = write_rdp_file(address)?;
        let child = Command::new("mstsc.exe").arg("/edit").arg(&path).spawn();
        let mut child = match child {
            Ok(child) => child,
            Err(error) => {
                let _ = std::fs::remove_file(path);
                return Err(format!("无法启动 Windows 远程桌面：{error}"));
            }
        };
        std::thread::spawn(move || {
            let _ = child.wait();
            let _ = std::fs::remove_file(path);
        });
        Ok(())
    }
    #[cfg(not(windows))]
    Err("系统 RDP 客户端仅在 Windows 上可用".into())
}

#[cfg(windows)]
fn write_rdp_file(address: &str) -> Result<PathBuf, String> {
    let unique = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let directory = std::env::temp_dir().join("p2premote-rdp");
    std::fs::create_dir_all(&directory).map_err(|error| error.to_string())?;
    let path = directory.join(format!("connection-{}-{unique}.rdp", std::process::id()));
    let contents = format!("full address:s:{address}\r\nprompt for credentials:i:1\r\n");
    let bytes: Vec<u8> = [0xff, 0xfe]
        .into_iter()
        .chain(contents.encode_utf16().flat_map(u16::to_le_bytes))
        .collect();
    std::fs::write(&path, bytes).map_err(|error| error.to_string())?;
    Ok(path)
}

#[cfg(all(test, windows))]
mod tests {
    #[test]
    fn rdp_configuration_preserves_the_peer_address_and_requests_credentials() {
        let path = super::write_rdp_file("100.99.71.43:3390").unwrap();
        let bytes = std::fs::read(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        assert_eq!(&bytes[..2], &[0xff, 0xfe]);
        let text = String::from_utf16(
            &bytes[2..]
                .chunks_exact(2)
                .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
                .collect::<Vec<_>>(),
        )
        .unwrap();
        assert_eq!(
            text,
            "full address:s:100.99.71.43:3390\r\nprompt for credentials:i:1\r\n"
        );
    }
}
