use anyhow::{anyhow, Context, Result};
use clap::{Args, Parser, Subcommand};
use p2premote_core::config::{
    default_service_binary_name, default_service_path, load_machine_config, machine_config_path,
    machine_log_dir,
};
use p2premote_core::control::{send_command, Data, RuntimeStatus, WgvpnSessionStatus};
use p2premote_core::device::rustdesk_tiny_executable_path;
use p2premote_core::invite::parse_invite_info;
use p2premote_core::service_control::{
    disable_service, enable_service, install_service, query_service_status, restart_service,
    start_service, stop_service, uninstall_service,
};
use p2premote_core::tunnel_view::tunnel_status_view;
use rpassword::prompt_password;
use serde_json::Value;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::Duration;

mod automation;

#[derive(Parser)]
#[command(name = "p2premote-cli")]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Send a bounded JSON IPC command from stdin; emit one redacted JSON response.
    Automation {
        #[arg(long, default_value_t = 30, value_parser = clap::value_parser!(u64).range(1..=300))]
        timeout_secs: u64,
    },
    Login(LoginArgs),
    Logout,
    Status,
    Device {
        #[command(subcommand)]
        command: DeviceCommands,
    },
    Invite {
        #[command(subcommand)]
        command: InviteCommands,
    },
    Tunnel {
        #[command(subcommand)]
        command: TunnelCommands,
    },
    Connect(ConnectArgs),
    Desktop {
        #[command(subcommand)]
        command: DesktopCommands,
    },
    Job {
        #[command(subcommand)]
        command: JobCommands,
    },
    Service {
        #[command(subcommand)]
        command: ServiceCommands,
    },
    Config {
        #[command(subcommand)]
        command: ConfigCommands,
    },
    Logs,
}

#[derive(Args)]
struct LoginArgs {
    #[arg(long)]
    identifier: String,
    #[arg(long)]
    password: Option<String>,
}

#[derive(Subcommand)]
enum DeviceCommands {
    Register,
    Info,
    List,
    UpdateAlias {
        device_id: i64,
        alias: String,
    },
    Delete {
        device_id: i64,
    },
    SetPassword {
        device_id: i64,
        #[arg(long)]
        password: Option<String>,
    },
    GenerateConnectCode {
        device_id: i64,
    },
}

#[derive(Subcommand)]
enum InviteCommands {
    Info,
}

#[derive(Subcommand)]
enum TunnelCommands {
    List,
    Stop(TunnelStopArgs),
}

#[derive(Subcommand)]
enum DesktopCommands {
    Start { peer_device_id: i64 },
}

#[derive(Args)]
struct TunnelStopArgs {
    #[arg(long)]
    peer_device_id: Option<i64>,
    #[arg(long)]
    source_device_id: Option<i64>,
}

#[derive(Args)]
struct ConnectArgs {
    #[arg(long)]
    device_id: Option<i64>,
    #[arg(long)]
    invite: Option<String>,
}

#[derive(Subcommand)]
enum JobCommands {
    List,
    Stop { peer_device_id: i64 },
}

#[derive(Subcommand)]
enum ServiceCommands {
    Install,
    Uninstall,
    Start,
    Stop,
    Restart,
    Enable,
    Disable,
    Status,
}

#[derive(Subcommand)]
enum ConfigCommands {
    Get { key: String },
    Set { key: String, value: String },
}
#[tokio::main]
async fn main() -> Result<()> {
    // 构建脚本以 `--version` 校验产物内嵌版本（与设备注册上报同源）；
    // 在 clap 解析前拦截，避免与子命令/帮助冲突
    if std::env::args()
        .skip(1)
        .any(|arg| arg == "--version" || arg == "-V")
    {
        println!("p2premote-cli {}", p2premote_core::device::client_version());
        return Ok(());
    }

    let cli = Cli::parse();

    match cli.command {
        Commands::Automation { timeout_secs } => automation::run(timeout_secs).await?,
        Commands::Login(args) => {
            let password = match args.password {
                Some(password) => password,
                None => prompt_password("password: ")?,
            };
            ensure_service_running().await?;
            let user = command_data_value(
                send_command(Data::Login {
                    identifier: args.identifier,
                    password,
                })
                .await?,
            )?;
            let device = command_data_value(send_command(Data::RegisterDevice).await?)?;
            println!(
                "logged in as {} ({})",
                user.get("username").and_then(Value::as_str).unwrap_or(""),
                user.get("email").and_then(Value::as_str).unwrap_or("")
            );
            println!(
                "device registered: {} ({})",
                device
                    .get("device_name")
                    .and_then(Value::as_str)
                    .unwrap_or(""),
                device.get("device_id").and_then(Value::as_i64).unwrap_or(0)
            );
        }
        Commands::Logout => {
            ensure_service_running().await?;
            if let Err(err) =
                command_data_value(send_command(Data::MarkCurrentDeviceOffline).await?)
            {
                eprintln!("warning: failed to mark current device offline: {err}");
            }
            command_data_value(send_command(Data::Logout).await?)?;
            stop_service()?;
            println!("logged out");
        }
        Commands::Status => {
            let cfg = load_machine_config()?;
            println!("config: {}", machine_config_path().display());
            println!("server_url: {}", cfg.server_url);
            let service_status = query_service_status()?;
            println!("service_status: {:?}", service_status);
            if service_status.running {
                let runtime = runtime_status().await?;
                println!(
                    "device_uuid: {}",
                    runtime
                        .get("device_uuid")
                        .and_then(Value::as_str)
                        .unwrap_or("not registered")
                );
                println!(
                    "logged_in: {}",
                    runtime
                        .get("logged_in")
                        .and_then(Value::as_bool)
                        .unwrap_or(false)
                );
                println!("{}", serde_json::to_string_pretty(&runtime)?);
            } else {
                println!(
                    "device_uuid: {}",
                    cfg.device_uuid.as_deref().unwrap_or("not registered")
                );
                println!("logged_in: unavailable");
                println!("runtime: unavailable (service is not running)");
            }
        }
        Commands::Device {
            command: DeviceCommands::Register,
        } => {
            ensure_service_running().await?;
            let info = command_data_value(send_command(Data::RegisterDevice).await?)?;
            println!("{}", serde_json::to_string_pretty(&info)?);
        }
        Commands::Device {
            command: DeviceCommands::Info,
        } => {
            if query_service_status()?.running {
                let runtime = runtime_status().await?;
                println!(
                    "device_id: {:?}",
                    runtime.get("device_id").and_then(Value::as_i64)
                );
                println!(
                    "device_uuid: {}",
                    runtime
                        .get("device_uuid")
                        .and_then(Value::as_str)
                        .unwrap_or("not registered")
                );
            } else {
                let cfg = load_machine_config()?;
                println!("device_id: {:?}", cfg.device_id);
                println!(
                    "device_uuid: {}",
                    cfg.device_uuid.as_deref().unwrap_or("not registered")
                );
            }
        }
        Commands::Device {
            command: DeviceCommands::List,
        } => {
            print_command_data(send_service_command(Data::GetDeviceList).await?)?;
        }
        Commands::Device {
            command: DeviceCommands::UpdateAlias { device_id, alias },
        } => {
            print_command_response(
                send_service_command(Data::UpdateDeviceAlias { device_id, alias }).await?,
            )?;
        }
        Commands::Device {
            command: DeviceCommands::Delete { device_id },
        } => {
            print_command_response(send_service_command(Data::DeleteDevice { device_id }).await?)?;
        }
        Commands::Device {
            command:
                DeviceCommands::SetPassword {
                    device_id,
                    password,
                },
        } => {
            let password = match password {
                Some(password) => password,
                None => prompt_password("password: ")?,
            };
            print_command_response(
                send_service_command(Data::SetDevicePassword {
                    device_id,
                    password,
                })
                .await?,
            )?;
        }
        Commands::Device {
            command: DeviceCommands::GenerateConnectCode { device_id },
        } => {
            print_command_data(
                send_service_command(Data::GenerateConnectCode { device_id }).await?,
            )?;
        }
        Commands::Invite {
            command: InviteCommands::Info,
        } => {
            print_command_data(send_service_command(Data::GetInviteInfo).await?)?;
        }
        Commands::Tunnel {
            command: TunnelCommands::List,
        } => {
            let status = refreshed_tunnel_status().await?;
            let mut view = tunnel_status_view(&status);
            sanitize_cli_value(&mut view);
            println!("{}", serde_json::to_string_pretty(&view)?);
        }
        Commands::Tunnel {
            command: TunnelCommands::Stop(args),
        } => match (args.peer_device_id, args.source_device_id) {
            (Some(peer_device_id), None) => {
                print_command_response(
                    send_service_command(Data::StopActiveTunnel { peer_device_id }).await?,
                )?;
            }
            (None, Some(source_device_id)) => {
                print_command_response(
                    send_service_command(Data::StopTunnel { source_device_id }).await?,
                )?;
            }
            _ => {
                return Err(anyhow!(
                    "use exactly one of --target-device-id or --source-device-id"
                ));
            }
        },
        Commands::Connect(args) => match (args.device_id, args.invite) {
            (Some(peer_device_id), None) => {
                let peer_device_uuid = find_device_uuid(peer_device_id).await?;
                print_command_response(
                    send_service_command(Data::StartActiveTunnelJob {
                        peer_device_id,
                        peer_device_uuid,
                        connect_code: None,
                        temporary_password: None,
                        lan_cidrs: Vec::new(),
                    })
                    .await?,
                )?;
            }
            (None, Some(invite)) => {
                let parsed =
                    parse_invite_info(&invite).ok_or_else(|| anyhow!("invalid invite text"))?;
                print_command_response(
                    send_service_command(Data::StartAnonymousActiveTunnelJob {
                        connect_code: parsed.device_code,
                        temporary_password: parsed.temporary_password,
                    })
                    .await?,
                )?;
            }
            _ => return Err(anyhow!("use exactly one of --device-id or --invite")),
        },
        Commands::Desktop {
            command: DesktopCommands::Start { peer_device_id },
        } => {
            let launched = start_desktop_session_locally(peer_device_id, None).await?;
            print_command_response(Data::CommandResponse {
                ok: true,
                message: "ok".to_string(),
                error: None,
                status: None,
                data: Some(launched),
            })?;
        }
        Commands::Job {
            command: JobCommands::List,
        } => {
            let status = runtime_status().await?;
            println!(
                "{}",
                serde_json::to_string_pretty(
                    status
                        .get("active_tunnel_jobs")
                        .unwrap_or(&Value::Array(vec![]))
                )?
            );
        }
        Commands::Job {
            command: JobCommands::Stop { peer_device_id },
        } => {
            print_command_response(
                send_service_command(Data::StopActiveTunnelJob { peer_device_id }).await?,
            )?;
        }
        Commands::Service {
            command: ServiceCommands::Install,
        } => {
            install_service(&default_service_executable()?)?;
            println!("service installed");
        }
        Commands::Service {
            command: ServiceCommands::Uninstall,
        } => {
            uninstall_service()?;
            println!("service uninstalled");
        }
        Commands::Service {
            command: ServiceCommands::Start,
        } => {
            start_service()?;
            println!("service started");
        }
        Commands::Service {
            command: ServiceCommands::Stop,
        } => {
            let _ = send_command(Data::ShutdownGracefully).await;
            stop_service()?;
            println!("service stopped");
        }
        Commands::Service {
            command: ServiceCommands::Restart,
        } => {
            let _ = send_command(Data::ShutdownGracefully).await;
            restart_service()?;
            println!("service restarted");
        }
        Commands::Service {
            command: ServiceCommands::Enable,
        } => {
            enable_service()?;
            println!("service enabled");
        }
        Commands::Service {
            command: ServiceCommands::Disable,
        } => {
            disable_service()?;
            println!("service disabled");
        }
        Commands::Service {
            command: ServiceCommands::Status,
        } => {
            println!(
                "{}",
                serde_json::to_string_pretty(&query_service_status()?)?
            );
        }
        Commands::Config {
            command: ConfigCommands::Get { key },
        } => {
            let cfg = load_machine_config()?;
            match key.as_str() {
                "server_url" => println!("{}", cfg.server_url),
                "device_uuid" => println!("{:?}", cfg.device_uuid),
                "device_id" => println!("{:?}", cfg.device_id),
                "p2p_punch_path" => println!("{}", cfg.p2p_punch_path),
                "log_level" => println!("{}", cfg.log_level),
                "web_admin_allowed_ip" => println!("{:?}", cfg.web_admin_allowed_ip),
                "web_admin_security_code" => println!("{:?}", cfg.web_admin_security_code),
                "webui_enabled" => println!("{}", cfg.webui_enabled),
                other => return Err(anyhow!("unsupported config key: {}", other)),
            }
        }
        Commands::Config {
            command: ConfigCommands::Set { key, value },
        } => {
            let restart_for_webui_change = key == "webui_enabled";
            let service_was_running = if restart_for_webui_change {
                false
            } else {
                query_service_status()?.running
            };
            let mut server_url_changed = false;
            p2premote_core::config::update_machine_settings(|cfg| {
                match key.as_str() {
                    "server_url" => {
                        server_url_changed =
                            p2premote_core::config::server_url_changed(&cfg.server_url, &value);
                        cfg.server_url = value;
                    }
                    "log_level" => cfg.log_level = value,
                    "p2p_punch_path" => cfg.p2p_punch_path = value,
                    "web_admin_allowed_ip" => {
                        cfg.web_admin_allowed_ip = non_empty_config_value(value)
                    }
                    "web_admin_security_code" => {
                        cfg.web_admin_security_code = non_empty_config_value(value)
                    }
                    "webui_enabled" => {
                        cfg.webui_enabled = value
                            .parse::<bool>()
                            .map_err(|_| anyhow!("webui_enabled must be true or false"))?
                    }
                    other => return Err(anyhow!("unsupported config key: {}", other)),
                }
                Ok(())
            })?;
            if restart_for_webui_change {
                restart_service()?;
                println!("config updated; service restarted");
            } else if service_was_running {
                let response = match send_command(Data::ReloadConfig).await {
                    Ok(resp) => resp,
                    Err(err) => {
                        if server_url_changed {
                            let _ = p2premote_core::config::clear_persisted_credentials();
                        }
                        return Err(anyhow!(
                            "config saved, but running service reload failed: {err}"
                        ));
                    }
                };
                if let Err(err) = command_data_value(response) {
                    if server_url_changed {
                        let _ = p2premote_core::config::clear_persisted_credentials();
                    }
                    return Err(anyhow!(
                        "config saved, but running service rejected reload: {err}"
                    ));
                }
                if server_url_changed {
                    println!("config updated; old server session cleared and service reloaded");
                } else {
                    println!("config updated; running service reloaded");
                }
            } else {
                if server_url_changed {
                    p2premote_core::config::clear_persisted_credentials()?;
                    println!("config updated; old server session cleared (reload deferred because service is not running)");
                } else {
                    println!("config updated; reload deferred because service is not running");
                }
            }
        }
        Commands::Logs => {
            println!("{}", machine_log_dir().display());
        }
    }

    Ok(())
}

fn non_empty_config_value(value: String) -> Option<String> {
    let value = value.trim().to_string();
    (!value.is_empty()).then_some(value)
}

async fn ensure_service_running() -> Result<()> {
    let status = query_service_status()?;
    if !status.installed {
        install_service(&default_service_executable()?)?;
    }
    if !status.running {
        start_service()?;
    }

    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    loop {
        if send_command(Data::Ping).await.is_ok() {
            return Ok(());
        }
        if tokio::time::Instant::now() >= deadline {
            return Err(anyhow!(
                "service IPC did not become ready within 10 seconds"
            ));
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

async fn send_service_command(data: Data) -> Result<Data> {
    ensure_service_running().await?;
    Ok(send_command(data).await?)
}

fn default_service_executable() -> Result<PathBuf> {
    let binary_name = default_service_binary_name();
    let current_exe = std::env::current_exe()?;
    let parent = current_exe
        .parent()
        .ok_or_else(|| anyhow!("failed to resolve cli directory"))?;

    let candidates = vec![
        parent.join(binary_name),
        parent.join("service").join(binary_name),
        parent.join("resources").join(binary_name),
        default_service_path(),
    ];

    for candidate in &candidates {
        if candidate.exists() {
            return Ok(candidate.clone());
        }
    }

    Err(anyhow!("{} not found in {}", binary_name, parent.display()))
}

fn print_command_response(resp: Data) -> Result<()> {
    match resp {
        Data::CommandResponse {
            ok,
            message,
            data,
            status,
            ..
        } => {
            let mut output = serde_json::json!({
                "ok": ok,
                "data": data,
                "status": status,
            });
            sanitize_cli_value(&mut output);
            output["message"] = Value::String(message);
            println!("{}", serde_json::to_string_pretty(&output)?);
            if ok {
                Ok(())
            } else {
                Err(anyhow!("service command failed"))
            }
        }
        other => {
            println!("{}", serde_json::to_string_pretty(&other_to_json(other)?)?);
            Ok(())
        }
    }
}

fn print_command_data(resp: Data) -> Result<()> {
    match resp {
        Data::CommandResponse { ok, data, .. } => {
            if !ok {
                return Err(anyhow!("service command failed"));
            }
            let mut data = data.unwrap_or(Value::Null);
            sanitize_cli_value(&mut data);
            println!("{}", serde_json::to_string_pretty(&data)?);
            Ok(())
        }
        other => {
            println!("{}", serde_json::to_string_pretty(&other_to_json(other)?)?);
            Ok(())
        }
    }
}

fn command_data_value(resp: Data) -> Result<Value> {
    match resp {
        Data::CommandResponse { ok, data, .. } => {
            if ok {
                Ok(data.unwrap_or(Value::Null))
            } else {
                Err(anyhow!("service command failed"))
            }
        }
        other => Err(anyhow!(
            "unexpected service response: {:?}",
            other_to_json(other)?
        )),
    }
}

async fn runtime_status() -> Result<Value> {
    let status = command_runtime_status(Data::Status).await?;
    let mut value = serde_json::to_value(status).context("failed to serialize runtime status")?;
    sanitize_cli_value(&mut value);
    Ok(value)
}

async fn refreshed_tunnel_status() -> Result<RuntimeStatus> {
    command_runtime_status(Data::RefreshTunnelStatus).await
}

async fn command_runtime_status(command: Data) -> Result<RuntimeStatus> {
    match send_service_command(command).await? {
        Data::CommandResponse { ok, status, .. } => {
            if !ok {
                return Err(anyhow!("service command failed"));
            }
            status.ok_or_else(|| anyhow!("service response missing runtime status"))
        }
        other => Err(anyhow!(
            "unexpected service response: {:?}",
            other_to_json(other)?
        )),
    }
}

async fn find_device_uuid(peer_device_id: i64) -> Result<String> {
    let devices = match send_service_command(Data::GetDeviceList).await? {
        Data::CommandResponse { ok, data, .. } => {
            if !ok {
                return Err(anyhow!("service command failed"));
            }
            data.ok_or_else(|| anyhow!("device list response missing data"))?
        }
        other => {
            return Err(anyhow!(
                "unexpected service response: {:?}",
                other_to_json(other)?
            ))
        }
    };

    let list_value = devices.get("data").unwrap_or(&devices);
    let list = list_value
        .as_array()
        .ok_or_else(|| anyhow!("device list response data is not an array"))?;
    for device in list {
        if device.get("device_id").and_then(Value::as_i64) == Some(peer_device_id) {
            return device
                .get("device_uuid")
                .and_then(Value::as_str)
                .map(ToString::to_string)
                .ok_or_else(|| anyhow!("target device missing device_uuid"));
        }
    }
    Err(anyhow!("target device not found: {}", peer_device_id))
}

fn other_to_json(data: Data) -> Result<Value> {
    serde_json::to_value(data).context("failed to serialize service response")
}

const DEFAULT_RUSTDESK_TINY_PORT: u16 = 21118;

/// 从后台服务返回的 WGVPN 会话快照中解析远程桌面连接目标。
fn resolve_desktop_session_target(
    sessions: &[WgvpnSessionStatus],
    peer_device_id: i64,
    rustdesk_tiny_port: Option<u16>,
) -> Result<(String, u16)> {
    let session = sessions
        .iter()
        .find(|session| session.peer_device_id == peer_device_id)
        .ok_or_else(|| anyhow!("desktop_wgvpn_session_not_found"))?;
    if !session.is_active || session.approval_pending {
        return Err(anyhow!("desktop_controller_requires_active_tunnel"));
    }
    let port = rustdesk_tiny_port.unwrap_or(DEFAULT_RUSTDESK_TINY_PORT);
    if port == 0 {
        return Err(anyhow!("desktop_port_invalid"));
    }
    Ok((format!("{}:{}", session.peer_virtual_ip, port), port))
}

fn resolve_local_desktop_executable() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os("RUSTDESK_TINY_PATH") {
        let candidate = PathBuf::from(path);
        if candidate.is_file() {
            return Ok(candidate);
        }
        return Err(anyhow!(
            "desktop_executable_not_found: {}",
            candidate.display()
        ));
    }
    rustdesk_tiny_executable_path().ok_or_else(|| {
        anyhow!("desktop_executable_not_found: RustDeskTiny component is not installed")
    })
}

/// 先经 IPC 查询后台会话状态，再在 CLI 当前交互用户会话中本地拉起 RustDeskTiny，
/// 避免由 Windows Session 0 SCM 服务直接 spawn GUI 导致窗口不可见。
async fn start_desktop_session_locally(
    peer_device_id: i64,
    rustdesk_tiny_port: Option<u16>,
) -> Result<Value> {
    let status = command_runtime_status(Data::Status).await?;
    let (address, port) =
        resolve_desktop_session_target(&status.wgvpn_sessions, peer_device_id, rustdesk_tiny_port)?;
    let executable = resolve_local_desktop_executable()?;
    Command::new(&executable)
        .args(["--connect", &address])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .with_context(|| {
            format!(
                "failed to launch RustDeskTiny ({}) for {}",
                executable.display(),
                address
            )
        })?;
    Ok(serde_json::json!({
        "state": "launched",
        "window": "native",
        "address": address,
        "port": port,
    }))
}

fn sanitize_cli_value(value: &mut Value) {
    match value {
        Value::Object(object) => {
            for key in ["message", "last_error", "device_identity_message", "locale"] {
                object.remove(key);
            }
            for child in object.values_mut() {
                sanitize_cli_value(child);
            }
        }
        Value::Array(items) => {
            for item in items {
                sanitize_cli_value(item);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use p2premote_core::control::WgvpnHealthState;
    use p2premote_core::subnet_router::LanMode;

    fn sample_session(
        peer_device_id: i64,
        is_active: bool,
        approval_pending: bool,
        peer_virtual_ip: &str,
    ) -> WgvpnSessionStatus {
        WgvpnSessionStatus {
            network: "100.99.0.0/16".to_string(),
            peer_device_id,
            is_active,
            virtual_ip: "100.99.0.1".to_string(),
            peer_virtual_ip: peer_virtual_ip.to_string(),
            approval_pending,
            peer_pubkey: "pubkey".to_string(),
            tunnel_name: "p2p0".to_string(),
            health_state: WgvpnHealthState::Connected,
            consecutive_failures: 0,
            health_grace_deadline: None,
            latency_ms: None,
            rx_packet_loss_percent: None,
            tx_retransmit_percent: None,
            received_bytes: 0,
            transmitted_bytes: 0,
            local_forward_port: 0,
            exposed_lan_cidrs: Vec::new(),
            advertised_lan_routes: Vec::new(),
            lan_mode: LanMode::default(),
            subnet_router_handle_id: String::new(),
            userspace_wg_peer_handle: String::new(),
            userspace_wg: false,
            subnet_router_started: false,
            subnet_tcp_sessions: 0,
            subnet_udp_sessions: 0,
            subnet_wg_rx_packets: 0,
            subnet_wg_tx_packets: 0,
            userspace_wg_tx_batches: 0,
            subnet_icmp_success: 0,
            subnet_icmp_failed: 0,
            subnet_rejected_flows: 0,
            subnet_last_error: String::new(),
        }
    }

    #[test]
    fn desktop_session_target_requires_active_approved_wgvpn_session() {
        let sessions = vec![
            sample_session(10, true, false, "100.99.1.10"),
            sample_session(11, false, false, "100.99.1.11"),
            sample_session(12, true, true, "100.99.1.12"),
        ];

        assert_eq!(
            resolve_desktop_session_target(&sessions, 10, None).unwrap(),
            ("100.99.1.10:21118".to_string(), 21118)
        );
        assert_eq!(
            resolve_desktop_session_target(&sessions, 10, Some(22222)).unwrap(),
            ("100.99.1.10:22222".to_string(), 22222)
        );
        assert!(resolve_desktop_session_target(&sessions, 10, Some(0))
            .unwrap_err()
            .to_string()
            .contains("desktop_port_invalid"));
        assert!(resolve_desktop_session_target(&sessions, 11, None)
            .unwrap_err()
            .to_string()
            .contains("desktop_controller_requires_active_tunnel"));
        assert!(resolve_desktop_session_target(&sessions, 12, None)
            .unwrap_err()
            .to_string()
            .contains("desktop_controller_requires_active_tunnel"));
        assert!(resolve_desktop_session_target(&sessions, 99, None)
            .unwrap_err()
            .to_string()
            .contains("desktop_wgvpn_session_not_found"));
    }
}
