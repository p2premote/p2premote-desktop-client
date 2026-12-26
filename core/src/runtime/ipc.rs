//! IPC server, client connection handling, and command response helpers.

use super::*;

fn control_secret_matches(received: &str, expected: &str) -> bool {
    if received.len() != expected.len() {
        return false;
    }
    received
        .as_bytes()
        .iter()
        .zip(expected.as_bytes())
        .fold(0_u8, |difference, (left, right)| {
            difference | (left ^ right)
        })
        == 0
}

pub(super) fn spawn_control_server(shared: Arc<Mutex<SharedRuntimeState>>, wake: Arc<Notify>) {
    tokio::spawn(async move {
        let wake_for_shutdown = wake.clone();
        if let Err(err) = control_server_loop(shared, wake).await {
            error!("[ServiceControl] {}", err);
            request_shutdown();
            wake_for_shutdown.notify_one();
        }
    });
}

pub(super) async fn control_server_loop(
    shared: Arc<Mutex<SharedRuntimeState>>,
    wake: Arc<Notify>,
) -> Result<()> {
    let server = IpcServer::bind()?;
    loop {
        let pending = server.accept().await?;

        let shared = shared.clone();
        let wake = wake.clone();

        // 每个连接 spawn 独立 task，Unix 侧对端凭据核验也在单连接 task 内异步完成
        tokio::spawn(async move {
            let stream = match pending.authorize().await {
                Ok(stream) => stream,
                Err(err) => {
                    tracing::debug!("[ServiceControl] client authorization rejected: {}", err);
                    return;
                }
            };
            if let Err(err) = handle_client(stream, &shared, &wake).await {
                tracing::debug!("[ServiceControl] client handler error: {}", err);
            }
        });
    }
}

pub(super) async fn handle_client(
    stream: IpcStream,
    shared: &Arc<Mutex<SharedRuntimeState>>,
    wake: &Arc<Notify>,
) -> Result<()> {
    use tokio::time::timeout;

    let mut conn = Connection::new(stream);

    // 握手：等待客户端发送 Data::Handshake
    let handshake = match timeout(Duration::from_secs(5), conn.next()).await {
        Ok(Ok(Some(Data::Handshake { secret }))) => secret,
        Ok(Ok(Some(_))) => return Err(anyhow!("expected handshake, got other message")),
        Ok(Ok(None)) => return Err(anyhow!("no handshake received")),
        Ok(Err(e)) => return Err(e),
        Err(_) => return Err(anyhow!("handshake timeout")),
    };

    let _ = ensure_machine_config()?;
    let expected_secret = derive_control_secret();

    if !control_secret_matches(&handshake, &expected_secret) {
        conn.send(&Data::CommandResponse {
            ok: false,
            message: "unauthorized".to_string(),
            error: Some(crate::control::CommandError::new(
                "SERVICE_PERMISSION_DENIED",
                false,
            )),
            status: None,
            data: None,
        })
        .await
        .ok();
        return Err(anyhow!("unauthorized control connection"));
    }

    // 握手成功
    tracing::debug!("[ServiceControl] client connected and authenticated");
    conn.send(&Data::CommandResponse {
        ok: true,
        message: "ok".to_string(),
        error: None,
        status: None,
        data: None,
    })
    .await
    .context("failed to send handshake ack")?;

    // 订阅状态变化广播
    let mut status_rx = shared
        .lock()
        .status_tx()
        .map(|tx| tx.subscribe())
        .unwrap_or_else(|| {
            let (tx, rx) = tokio::sync::broadcast::channel(1);
            drop(tx);
            rx
        });

    // 消息循环
    loop {
        tokio::select! {
            // 客户端命令
            msg = conn.next() => {
                match msg? {
                    Some(data) => {
                        let command_name = data_variant(&data);
                        tracing::debug!("[ServiceControl] received: {:?}", command_name);
                        let response = handle_data(data, shared).await;
                        // 批量唤醒：多条命令只触发一次 bootstrap / shutdown
                        {
                            let state = shared.lock();
                            if state.reconnect_requested || state.shutdown_requested {
                                wake.notify_one();
                            }
                        }
                        if let Some(resp) = response {
                            conn.send(&resp).await.ok();
                        }
                    }
                    None => {
                        break;
                    }
                }
            }
            // 服务端状态变化推送
            status = status_rx.recv() => {
                match status {
                    Ok(status) => {
                        conn.send(&Data::StatusChanged(status)).await.ok();
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                        // 消息太多跳过，下次继续
                    }
                    Err(_) => break,
                }
            }
        }
    }

    Ok(())
}

#[cfg(test)]
mod handshake_tests {
    use super::control_secret_matches;

    #[test]
    fn ipc_handshake_accepts_only_the_exact_secret() {
        assert!(control_secret_matches(
            "0123456789abcdef",
            "0123456789abcdef"
        ));
        assert!(!control_secret_matches(
            "0123456789abcdee",
            "0123456789abcdef"
        ));
        assert!(!control_secret_matches("short", "0123456789abcdef"));
    }

    /// PR 护栏 #2（IPC 侧）：校验成功与失败响应序列化稳定输出 `code` 与可读 `message`。
    #[test]
    fn pr_guardrail_2_ipc_response_serialization_emits_structured_code_and_message() {
        let ok_resp = super::response_from_result(Ok(42), |n| serde_json::json!({ "value": n }));
        let ok_json = serde_json::to_value(&ok_resp).unwrap();
        assert_eq!(ok_json["t"], serde_json::json!("CommandResponse"));
        assert_eq!(ok_json["c"]["ok"], serde_json::json!(true));
        assert_eq!(ok_json["c"]["message"], serde_json::json!("ok"));
        assert!(ok_json["c"].get("error").is_none());
        assert_eq!(ok_json["c"]["data"]["value"], serde_json::json!(42));

        let scope_err: anyhow::Error = crate::service_access::AccessControlError::new(
            crate::service_access::ERR_CODE_SCOPE_EXPANDED_BY_ANY,
            "SCOPE_EXPANDED_BY_ANY: adding 192.168.2.50/32 expands unconfirmed forwarding Any rules",
        )
        .with_details(serde_json::json!({
            "target": "192.168.2.50/32",
            "inherited_any_rules": [{
                "target": "any",
                "protocol": "tcp",
                "port_any": false,
                "ports": [{"start": 22, "end": 22}],
            }],
        }))
        .into();
        let fail_resp = super::response_from_result::<()>(Err(scope_err), |_| serde_json::Value::Null);
        let fail_json = serde_json::to_value(&fail_resp).unwrap();
        assert_eq!(fail_json["t"], serde_json::json!("CommandResponse"));
        assert_eq!(fail_json["c"]["ok"], serde_json::json!(false));
        assert_eq!(
            fail_json["c"]["error"]["code"],
            serde_json::json!("SCOPE_EXPANDED_BY_ANY")
        );
        assert_eq!(fail_json["c"]["error"]["retryable"], serde_json::json!(false));
        assert!(fail_json["c"]["message"]
            .as_str()
            .unwrap()
            .contains("192.168.2.50/32"));
        assert_eq!(
            fail_json["c"]["data"]["target"],
            serde_json::json!("192.168.2.50/32")
        );

        let generic_resp =
            super::response_from_result::<()>(Err(anyhow::anyhow!("unexpected failure")), |_| {
                serde_json::Value::Null
            });
        let generic_json = serde_json::to_value(&generic_resp).unwrap();
        assert_eq!(generic_json["c"]["ok"], serde_json::json!(false));
        assert_eq!(
            generic_json["c"]["error"]["code"],
            serde_json::json!("COMMAND_FAILED")
        );
        assert_eq!(
            generic_json["c"]["message"],
            serde_json::json!("unexpected failure")
        );
    }
}

fn command_error_from_message(message: &str) -> crate::control::CommandError {
    crate::control::CommandError::from_legacy_message(message)
        .unwrap_or_else(|| crate::control::CommandError::new("COMMAND_FAILED", false))
}

fn command_error_from_anyhow(error: &anyhow::Error) -> crate::control::CommandError {
    if let Some(err) = crate::service_access::access_control_error_of(error) {
        return crate::control::CommandError::new(err.code, err.retryable);
    }
    crate::control::CommandError::from_error(error)
        .unwrap_or_else(|| crate::control::CommandError::new("COMMAND_FAILED", false))
}

pub(super) fn cmd_response(ok: bool, message: &str, status: Option<RuntimeStatus>) -> Data {
    Data::CommandResponse {
        ok,
        message: message.to_string(),
        error: if ok {
            None
        } else {
            Some(command_error_from_message(message))
        },
        status,
        data: None,
    }
}

/// 构造带结构化数据（如设备列表）的命令响应。
pub(super) fn cmd_response_with_data(
    ok: bool,
    message: &str,
    status: Option<RuntimeStatus>,
    data: serde_json::Value,
) -> Data {
    Data::CommandResponse {
        ok,
        message: message.to_string(),
        error: if ok {
            None
        } else {
            Some(command_error_from_message(message))
        },
        status,
        data: Some(data),
    }
}

pub(super) fn build_firewall_context() -> (
    std::collections::HashMap<String, (i64, String)>,
    std::collections::HashMap<String, Vec<String>>,
) {
    let mut peer_map = std::collections::HashMap::new();
    let mut peer_routes: std::collections::HashMap<String, Vec<String>> =
        std::collections::HashMap::new();
    for session in crate::p2p::wgvpn_flow::snapshot_sessions() {
        let peer_ip = session
            .peer_virtual_ip
            .split('/')
            .next()
            .unwrap_or(&session.peer_virtual_ip)
            .to_string();
        if !peer_ip.is_empty() {
            peer_map.insert(
                peer_ip.clone(),
                (
                    session.peer_device_id,
                    format!("#{}", session.peer_device_id),
                ),
            );
            if !session.is_active {
                peer_routes
                    .entry(peer_ip)
                    .or_default()
                    .extend(session.exposed_lan_cidrs);
            }
        }
    }
    (peer_map, peer_routes)
}

/// 加载 machine config；失败时返回错误响应（供 handle_data 用 `?`-like 早返回）。
///
/// 消除各 handler 重复的 `match load_machine_config() { Ok(c)=>c, Err(e)=>return Some(cmd_response(false,...)) }` 样板。
pub(super) fn load_config_or_err() -> Result<crate::config::MachineConfig, Data> {
    load_machine_config().map_err(|e| cmd_response(false, &e.to_string(), None))
}

pub(super) fn normalize_lan_cidrs_for_config(
    cidrs: Vec<String>,
) -> std::result::Result<Vec<String>, String> {
    let mut normalized = Vec::new();
    for raw in cidrs {
        let item = raw.trim();
        if item.is_empty() {
            continue;
        }
        let item = normalize_ipv4_cidr_for_config(item)?;
        if !normalized.iter().any(|existing| existing == &item) {
            normalized.push(item);
        }
    }
    Ok(normalized)
}

pub(super) fn normalize_ipv4_cidr_for_config(cidr: &str) -> std::result::Result<String, String> {
    let (ip, bits) =
        crate::wgvpn_exchange::parse_ipv4_cidr(cidr).map_err(|e| format!("{}: {}", e, cidr))?;
    let mask = crate::wgvpn_exchange::ipv4_mask_from_prefix(bits);
    let network = (ip & mask).to_be_bytes();
    Ok(format!(
        "{}.{}.{}.{}/{}",
        network[0], network[1], network[2], network[3], bits
    ))
}

/// 把 anyhow::Result 统一包装成 cmd_response。
/// Ok(()) → 成功响应；Err → 失败响应（稳定输出结构化 error.code 与可读 message）。
pub(super) fn response_from_result<T>(
    result: Result<T>,
    ok_data: impl FnOnce(T) -> serde_json::Value,
) -> Data {
    match result {
        Ok(v) => cmd_response_with_data(true, "ok", None, ok_data(v)),
        Err(e) => {
            let details = crate::service_access::access_control_error_of(&e)
                .and_then(|err| err.details.clone());
            Data::CommandResponse {
                ok: false,
                message: e.to_string(),
                error: Some(command_error_from_anyhow(&e)),
                status: None,
                data: details,
            }
        }
    }
}

async fn resume_saved_token_session(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    auto_login: bool,
    expected_generation: u64,
) -> Result<serde_json::Value> {
    let mut config = load_machine_config()?;
    if !config.remember_me || config.refresh_token.is_none() {
        return Err(anyhow!("no saved session"));
    }

    let bundle = refresh_with_config_checked(&mut config, || {
        shared.lock().auth_session_generation == expected_generation
    })
    .await?;
    // A saved token does not exempt an existing device from login admission.
    // Register before publishing a logged-in state so the refusal reaches UI.
    let device = register_current_device_auto_checked(&mut config, || {
        shared.lock().auth_session_generation == expected_generation
    })
    .await?;
    if shared.lock().auth_session_generation != expected_generation {
        return Err(anyhow!(StaleAuthSession));
    }
    crate::config::update_machine_settings(|config| {
        config.auto_login = auto_login;
        Ok(())
    })?;

    let user_json = serde_json::to_value(&bundle.user).unwrap_or(serde_json::Value::Null);
    {
        let mut state = shared.lock();
        if state.auth_session_generation != expected_generation {
            return Err(anyhow!(StaleAuthSession));
        }
        state.bump_auth_session_generation();
        state.current_user_id = Some(bundle.user.user_id);
        state.login_session_enabled = true;
        state.reconnect_requested = true;
        state.device_registration_abandoned = false;
    }
    update_status(shared, |s| {
        s.logged_in = true;
        s.device_id = Some(device.device_id);
        s.device_uuid = Some(device.device_uuid.clone());
        s.current_device = Some(device);
        s.device_registration_error = None;
    });
    Ok(serde_json::json!({ "logged_in": true, "user": user_json }))
}

pub(super) fn data_variant(data: &Data) -> &'static str {
    match data {
        Data::Handshake { .. } => "Handshake",
        Data::Ping => "Ping",
        Data::Status => "Status",
        Data::RegisterDevice => "RegisterDevice",
        Data::StartActiveTunnelJob { .. } => "StartActiveTunnelJob",
        Data::StartAnonymousActiveTunnelJob { .. } => "StartAnonymousActiveTunnelJob",
        Data::StopActiveTunnelJob { .. } => "StopActiveTunnelJob",
        Data::StartDesktopSession { .. } => "StartDesktopSession",
        Data::ApproveInboundTunnel { .. } => "ApproveInboundTunnel",
        Data::RejectInboundTunnel { .. } => "RejectInboundTunnel",
        Data::RefreshTunnelStatus => "RefreshTunnelStatus",
        Data::RefreshNetworkInfo => "RefreshNetworkInfo",
        Data::ReloadConfig => "ReloadConfig",
        Data::UpdateAuth => "UpdateAuth",
        Data::Logout => "Logout",
        Data::AcknowledgeDeviceIdentityNotification => "AcknowledgeDeviceIdentityNotification",
        Data::StopTunnel { .. } => "StopTunnel",
        Data::StopActiveTunnel { .. } => "StopActiveTunnel",
        Data::DisconnectActiveTunnel { .. } => "DisconnectActiveTunnel",
        Data::TestTunnelSpeed { .. } => "TestTunnelSpeed",
        Data::ShutdownGracefully => "ShutdownGracefully",
        Data::GetDeviceList => "GetDeviceList",
        Data::UpdateDeviceAlias { .. } => "UpdateDeviceAlias",
        Data::DeleteDevice { .. } => "DeleteDevice",
        Data::WakeDevice { .. } => "WakeDevice",
        Data::SetDevicePassword { .. } => "SetDevicePassword",
        Data::GenerateConnectCode { .. } => "GenerateConnectCode",
        Data::GetAutoKeepStatuses => "GetAutoKeepStatuses",
        Data::SetAutoKeep { .. } => "SetAutoKeep",
        Data::MarkCurrentDeviceOffline => "MarkCurrentDeviceOffline",
        Data::Login { .. } => "Login",
        Data::RegisterByEmailCode { .. } => "RegisterByEmailCode",
        Data::SendVerificationCode { .. } => "SendVerificationCode",
        Data::ResetPasswordByEmailCode { .. } => "ResetPasswordByEmailCode",
        Data::CheckUpdate { .. } => "CheckUpdate",
        Data::TryAutoLogin => "TryAutoLogin",
        Data::ResumeSavedSession { .. } => "ResumeSavedSession",
        Data::GetUserProfile => "GetUserProfile",
        Data::GetLoginSessions => "GetLoginSessions",
        Data::RevokeLoginSession { .. } => "RevokeLoginSession",
        Data::GetInviteInfo => "GetInviteInfo",
        Data::SaveLoginSettings { .. } => "SaveLoginSettings",
        Data::GetSavedLogin => "GetSavedLogin",
        Data::GetLoginPreferences => "GetLoginPreferences",
        Data::SetAutoStartConfig { .. } => "SetAutoStartConfig",
        Data::SetLocale { .. } => "SetLocale",
        Data::GetWgvpnLanAccessConfig => "GetWgvpnLanAccessConfig",
        Data::GetServiceAccessPolicy => "GetServiceAccessPolicy",
        Data::SaveServiceAccessPolicy { .. } => "SaveServiceAccessPolicy",
        Data::GetFirewallBlocks => "GetFirewallBlocks",
        Data::ClearFirewallBlocks => "ClearFirewallBlocks",
        Data::AllowFirewallBlock { .. } => "AllowFirewallBlock",
        Data::GetPublishedServices => "GetPublishedServices",
        Data::SavePublishedServices { .. } => "SavePublishedServices",
        Data::GetConnectionPreferences => "GetConnectionPreferences",
        Data::SaveConnectionPreferences { .. } => "SaveConnectionPreferences",
        Data::SaveWgvpnLanAccessConfig { .. } => "SaveWgvpnLanAccessConfig",
        Data::GetDesktopComponentStatus => "GetDesktopComponentStatus",
        Data::InstallDesktopComponent => "InstallDesktopComponent",
        Data::CancelDesktopComponentInstall => "CancelDesktopComponentInstall",
        Data::UninstallDesktopComponent => "UninstallDesktopComponent",
        Data::CommandResponse { .. } => "CommandResponse",
        Data::StatusChanged(_) => "StatusChanged",
    }
}
pub(super) async fn handle_data(
    data: Data,
    shared: &Arc<Mutex<SharedRuntimeState>>,
) -> Option<Data> {
    match data {
        Data::Ping => Some(cmd_response(true, "pong", None)),
        Data::Status => Some(cmd_response(true, "ok", Some(shared.lock().status.clone()))),
        Data::RegisterDevice => {
            let session_gen = shared.lock().auth_session_generation;
            let mut config = match load_machine_config() {
                Ok(config) => config,
                Err(err) => {
                    return Some(cmd_response(
                        false,
                        &err.to_string(),
                        Some(shared.lock().status.clone()),
                    ));
                }
            };
            match register_current_device_auto_checked(&mut config, || {
                shared.lock().auth_session_generation == session_gen
            })
            .await
            {
                Ok(device) => {
                    if shared.lock().auth_session_generation != session_gen {
                        return Some(cmd_response(
                            false,
                            "auth session changed during device registration",
                            Some(shared.lock().status.clone()),
                        ));
                    }
                    let heartbeat_result =
                        crate::device::report_latest_device_status_serialized()
                            .await
                            .map(|_| ());
                    if shared.lock().auth_session_generation != session_gen {
                        return Some(cmd_response(
                            false,
                            "auth session changed during device registration",
                            Some(shared.lock().status.clone()),
                        ));
                    }
                    let device_json =
                        serde_json::to_value(&device).unwrap_or(serde_json::Value::Null);
                    update_status(shared, |s| {
                        s.logged_in = true;
                        s.device_id = Some(device.device_id);
                        s.device_uuid = Some(device.device_uuid.clone());
                        s.current_device = Some(device);
                        s.device_registration_error = None;
                        if heartbeat_result.is_ok() {
                            s.last_heartbeat_at = Some(now_ts());
                        }
                    });
                    shared.lock().device_registration_abandoned = false;
                    shared.lock().reconnect_requested = true;
                    match heartbeat_result {
                        Ok(()) => Some(cmd_response_with_data(
                            true,
                            "device registered",
                            Some(shared.lock().status.clone()),
                            device_json,
                        )),
                        Err(err) => {
                            set_last_error(
                                shared,
                                format!("device registered but heartbeat failed: {}", err),
                            );
                            Some(cmd_response(
                                false,
                                &format!("device registered but heartbeat failed: {}", err),
                                Some(shared.lock().status.clone()),
                            ))
                        }
                    }
                }
                Err(err) => {
                    if is_stale_auth_session(&err)
                        || shared.lock().auth_session_generation != session_gen
                    {
                        return Some(cmd_response(
                            false,
                            "auth session changed during device registration",
                            Some(shared.lock().status.clone()),
                        ));
                    }
                    if !record_device_registration_failure(shared, session_gen, &err) {
                        set_last_error(shared, err.to_string());
                    }
                    Some(cmd_response(
                        false,
                        &err.to_string(),
                        Some(shared.lock().status.clone()),
                    ))
                }
            }
        }
        Data::StartActiveTunnelJob {
            peer_device_id,
            peer_device_uuid,
            connect_code,
            temporary_password,
            lan_cidrs,
        } => {
            // 用户手动建链:清除该 target 的休眠/唤醒自动恢复抑制。web_admin 的
            // start_service_active_tunnel 经 dispatch_web_data 走同一处理臂,一并覆盖。
            shared.lock().auto_keep_sleep_suppressed.remove(&peer_device_id);
            start_active_tunnel_job(
                shared,
                peer_device_id,
                peer_device_uuid,
                connect_code,
                temporary_password,
                lan_cidrs,
            )
        }
        Data::StartAnonymousActiveTunnelJob {
            connect_code,
            temporary_password,
        } => start_anonymous_active_tunnel_job(shared, connect_code, temporary_password).await,
        Data::StopActiveTunnelJob { peer_device_id } => {
            stop_active_tunnel_job(shared, peer_device_id)
        }
        Data::StartDesktopSession {
            peer_device_id,
            rustdesk_tiny_port,
        } => {
            let started = Instant::now();
            info!(
                peer_device_id,
                "[Desktop] service received StartDesktopSession"
            );
            let result = desktop_engine::start_active_desktop_session(
                shared,
                peer_device_id,
                rustdesk_tiny_port,
            )
            .await;
            match &result {
                Ok(_) => info!(
                    peer_device_id,
                    elapsed_ms = started.elapsed().as_millis(),
                    "[Desktop] service completed StartDesktopSession"
                ),
                Err(error) => {
                    error!(peer_device_id, elapsed_ms = started.elapsed().as_millis(), error = %error,
                    "[Desktop] service failed StartDesktopSession")
                }
            }
            Some(response_from_result(result, |value| value))
        }
        Data::ApproveInboundTunnel { attempt_id } => {
            resolve_inbound_approval(shared, &attempt_id, true)
        }
        Data::RejectInboundTunnel { attempt_id } => {
            resolve_inbound_approval(shared, &attempt_id, false)
        }
        Data::RefreshTunnelStatus => {
            refresh_wgvpn_sessions_with_options(shared, false, true);
            Some(cmd_response(
                true,
                "tunnel status refreshed",
                Some(shared.lock().status.clone()),
            ))
        }
        Data::RefreshNetworkInfo => match refresh_network_info(shared).await {
            Ok(public_ip) => Some(cmd_response_with_data(
                true,
                "network info refreshed",
                Some(shared.lock().status.clone()),
                serde_json::json!({ "public_ip": public_ip }),
            )),
            Err(err) => Some(cmd_response(
                false,
                &err.to_string(),
                Some(shared.lock().status.clone()),
            )),
        },
        // --- 设备管理命令：统一由 service 持有 token 调服务器 ---
        Data::GetDeviceList => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match get_device_list(&mut config).await {
                Ok(mut list) => {
                    // 旧服务端尚未返回 public_ip_location 时，当前设备仍可从本机
                    // 已验证的缓存恢复显示；远端设备必须继续以服务端上报值为准。
                    if let (Some(current_device_id), Some(location)) = (
                        config.device_id,
                        config
                            .cached_public_ip_location
                            .clone()
                            .filter(|value| !value.trim().is_empty()),
                    ) {
                        if let Some(current) = list
                            .iter_mut()
                            .find(|item| item.device_id == current_device_id)
                        {
                            if current
                                .public_ip_location
                                .as_deref()
                                .map_or(true, |value| value.trim().is_empty())
                            {
                                current.public_ip_location = Some(location);
                            }
                        }
                    }
                    if let Some(current) = config
                        .device_id
                        .and_then(|device_id| list.iter().find(|item| item.device_id == device_id))
                        .cloned()
                    {
                        update_status(shared, |status| {
                            status.public_ip = current.public_ip.clone();
                            status.current_device = Some(current);
                        });
                    }
                    Some(cmd_response_with_data(
                        true,
                        "ok",
                        Some(shared.lock().status.clone()),
                        serde_json::json!({ "code": 0, "msg": "ok", "data": list }),
                    ))
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::GetAutoKeepStatuses => match refresh_auto_keep_statuses(shared).await {
            Ok(statuses) => Some(cmd_response_with_data(
                true,
                "ok",
                Some(shared.lock().status.clone()),
                serde_json::to_value(statuses).unwrap_or(serde_json::Value::Null),
            )),
            Err(error) => Some(cmd_response(
                false,
                &error.to_string(),
                Some(shared.lock().status.clone()),
            )),
        },
        Data::SetAutoKeep {
            target_device_id,
            enabled,
        } => set_auto_keep_setting(shared, target_device_id, enabled).await,
        Data::UpdateDeviceAlias { device_id, alias } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                update_device_alias(&mut config, device_id, alias).await,
                |_| serde_json::Value::Null,
            ))
        }
        Data::DeleteDevice { device_id } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                delete_device(&mut config, device_id).await,
                |_| serde_json::Value::Null,
            ))
        }
        Data::WakeDevice { device_id } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                crate::device::wake_device(&mut config, device_id).await,
                |status| serde_json::json!({"status":status}),
            ))
        }
        Data::SetDevicePassword {
            device_id,
            password,
        } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            let result = set_device_password(&mut config, device_id, password.clone()).await;
            // 本机设备的密码即邀请页展示的临时密码：成功后回写运行时状态并持久化，
            // 避免邀请页每次挂载（或 service 重启后）重新生成，使已分享未使用的邀请失效。
            if result.is_ok() && config.device_id == Some(device_id) && !password.is_empty() {
                if let Err(err) = crate::config::update_machine_state(|state| {
                    state.invite_temporary_password = Some(password.clone());
                }) {
                    warn!("[ServiceControl] persist invite password failed: {}", err);
                }
                update_status(shared, |status| {
                    status.invite_temporary_password = Some(password);
                });
            }
            Some(response_from_result(result, |_| serde_json::Value::Null))
        }
        Data::GenerateConnectCode { device_id } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                generate_connect_code(&mut config, device_id).await,
                |code| serde_json::json!({ "connect_code": code }),
            ))
        }
        Data::MarkCurrentDeviceOffline => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match mark_current_device_offline(&mut config).await {
                Ok(()) => {
                    // 仅通知服务器该设备下线，不改本地登录态（由后续 Data::Logout 处理）
                    Some(cmd_response(true, "offline", None))
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        // --- 认证命令：login/try_auto_login/profile/invite 统一由 service 处理 ---
        // 注意：登录响应**不返回真实 token**。service 是令牌唯一管理者，token 仅存
        // machine config。UI 用占位符 SERVICE_SESSION_PLACEHOLDER 表示"已登录"，
        // 不接触 access_token/refresh_token。
        Data::Login {
            identifier,
            password,
        } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match crate::auth::login(&config.server_url, &identifier, &password).await {
                Ok(bundle) => {
                    crate::auth::apply_auth_bundle(&mut config, &bundle);
                    if let Err(err) = persist_login_and_commit(&config, || {
                        let mut state = shared.lock();
                        state.bump_auth_session_generation();
                        state.current_user_id = Some(bundle.user.user_id);
                        state.login_session_enabled = true;
                        state.reconnect_requested = true;
                        // 重新登录视为用户已处理过注册失败（如已删除旧设备释放
                        // 名额），重置放弃标记让 bootstrap 再试一次。
                        state.device_registration_abandoned = false;
                    }) {
                        return Some(cmd_response(false, &err.to_string(), None));
                    }
                    let user_json =
                        serde_json::to_value(&bundle.user).unwrap_or(serde_json::Value::Null);
                    update_status(shared, |s| {
                        s.logged_in = true;
                        s.device_registration_error = None;
                    });
                    Some(cmd_response_with_data(
                        true,
                        "login ok",
                        Some(shared.lock().status.clone()),
                        user_json,
                    ))
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::RegisterByEmailCode {
            username,
            email,
            password,
            verification_code,
            invite_code,
        } => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match register_by_email_code(
                &config.server_url,
                &username,
                &email,
                &password,
                &verification_code,
                invite_code.as_deref(),
            )
            .await
            {
                Ok(response) => {
                    let message = if response.code == 0 {
                        response.msg.clone()
                    } else {
                        response.localized_error_message(config.locale.as_deref())
                    };
                    Some(cmd_response_with_data(
                        true,
                        "ok",
                        None,
                        serde_json::json!({
                            "code": response.code,
                            "msg": message,
                            "data": response.data,
                        }),
                    ))
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::SendVerificationCode { email, purpose } => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match send_verification_code(&config.server_url, &email, &purpose).await {
                Ok(response) if response.code == 0 => Some(cmd_response_with_data(
                    true,
                    "ok",
                    None,
                    serde_json::json!({ "code": response.code, "msg": response.msg }),
                )),
                Ok(response) => Some(cmd_response(
                    false,
                    &response.localized_error_message(config.locale.as_deref()),
                    None,
                )),
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::ResetPasswordByEmailCode {
            email,
            verification_code,
            new_password,
        } => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match reset_password_by_email_code(
                &config.server_url,
                &email,
                &verification_code,
                &new_password,
            )
            .await
            {
                Ok(response) if response.code == 0 => Some(cmd_response_with_data(
                    true,
                    "ok",
                    None,
                    serde_json::json!({ "code": response.code, "msg": response.msg }),
                )),
                Ok(response) => Some(cmd_response(
                    false,
                    &response.localized_error_message(config.locale.as_deref()),
                    None,
                )),
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::CheckUpdate { current_version } => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            match crate::update::fetch_version_policy(&config.server_url).await {
                Ok(data) => {
                    let evaluation =
                        crate::update::evaluate_version_policy(&current_version, &data);
                    Some(cmd_response_with_data(
                        true,
                        "ok",
                        None,
                        serde_json::json!({
                            "mode": evaluation.mode.to_string(),
                            "has_update": evaluation.has_update,
                            "force_update": evaluation.force_update,
                            "current": current_version,
                            "latest": data.latest_version,
                            "min_supported": data.min_supported_version,
                            "download_url": data.download_url,
                            "release_notes": data.release_notes,
                            "error": null,
                        }),
                    ))
                }
                Err(err) => Some(cmd_response(
                    false,
                    &err.localized_message(config.locale.as_deref()),
                    None,
                )),
            }
        }
        Data::TryAutoLogin => {
            // 仅在用户开启自动登录且有保存的 refresh token 时恢复会话。
            // 登出会保留"记住密码/自动登录"偏好（仅清除 token），此处对
            // 无 token 的情况按 skip 处理而不是报错。
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            if !config.remember_me || !config.auto_login || config.refresh_token.is_none() {
                return Some(cmd_response_with_data(
                    true,
                    "skip",
                    None,
                    serde_json::json!({ "logged_in": false }),
                ));
            }
            let session_gen = shared.lock().auth_session_generation;
            match resume_saved_token_session(shared, true, session_gen).await {
                Ok(data) => Some(cmd_response_with_data(true, "ok", None, data)),
                Err(err) if is_invalid_saved_session(&err) => {
                    warn!("[ServiceRuntime] saved auto-login session expired");
                    match invalidate_saved_session_for_generation(shared, session_gen).await {
                        Ok(_) => Some(cmd_response_with_data(
                            true,
                            "session expired",
                            None,
                            serde_json::json!({
                                "logged_in": false,
                                "reason": "session_expired",
                            }),
                        )),
                        Err(clear_err) => Some(cmd_response(
                            false,
                            &format!("failed to clear invalid saved session: {clear_err}"),
                            None,
                        )),
                    }
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::ResumeSavedSession { auto_login } => {
            let session_gen = shared.lock().auth_session_generation;
            match resume_saved_token_session(shared, auto_login, session_gen).await {
                Ok(data) => Some(cmd_response_with_data(true, "ok", None, data)),
                Err(err) if is_invalid_saved_session(&err) => {
                    warn!("[ServiceRuntime] manually resumed saved session expired");
                    match invalidate_saved_session_for_generation(shared, session_gen).await {
                        Ok(_) => Some(cmd_response(false, "saved_session_expired", None)),
                        Err(clear_err) => Some(cmd_response(
                            false,
                            &format!("failed to clear invalid saved session: {clear_err}"),
                            None,
                        )),
                    }
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::GetLoginSessions => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                crate::auth::login_sessions(&mut config).await,
                |rows| rows,
            ))
        }
        Data::RevokeLoginSession { id } => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                crate::auth::revoke_session(&mut config, &id).await,
                |_| serde_json::Value::Null,
            ))
        }
        Data::GetUserProfile => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                fetch_profile(&mut config).await,
                |user| serde_json::to_value(&user).unwrap_or(serde_json::Value::Null),
            ))
        }
        Data::GetInviteInfo => {
            let mut config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(response_from_result(
                fetch_invite_info(&mut config).await,
                |invite| serde_json::to_value(&invite).unwrap_or(serde_json::Value::Null),
            ))
        }
        // --- 登录设置管理：machine config 受保护，统一由 service 读写 ---
        Data::SaveLoginSettings {
            identifier,
            remember_me,
            auto_login,
        } => {
            info!(
                "[ServiceRuntime] saving login preferences: remember_me={}, auto_login={}",
                remember_me, auto_login
            );
            let result = crate::config::update_machine_settings(|config| {
                config.remember_me = remember_me;
                config.auto_login = auto_login;
                Ok(())
            })
            .and_then(|_| {
                crate::config::update_machine_state(|state| {
                    if !identifier.trim().is_empty() {
                        state.user_email = Some(identifier);
                    }
                })
            });
            Some(response_from_result(result, |_| serde_json::Value::Null))
        }
        Data::GetSavedLogin => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            if !config.remember_me || config.refresh_token.is_none() {
                return Some(cmd_response_with_data(
                    true,
                    "none",
                    None,
                    serde_json::Value::Null,
                ));
            }
            let email = config.user_email.clone().unwrap_or_default();
            let auto_login = config.auto_login;
            Some(cmd_response_with_data(
                true,
                "ok",
                None,
                serde_json::json!({
                    "identifier": email,
                    "auto_login": auto_login,
                }),
            ))
        }
        Data::GetLoginPreferences => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            Some(cmd_response_with_data(
                true,
                "ok",
                None,
                serde_json::json!({
                    "remember_me": config.remember_me,
                    "auto_login": config.auto_login,
                    "auto_start": config.auto_start,
                }),
            ))
        }
        Data::SetAutoStartConfig { enabled } => {
            #[cfg(target_os = "linux")]
            let previous_enabled = match crate::service_control::query_service_status() {
                Ok(status) => status.enabled,
                Err(err) => return Some(cmd_response(false, &err.to_string(), None)),
            };
            #[cfg(target_os = "linux")]
            {
                let result = if enabled {
                    crate::service_control::enable_service()
                } else {
                    crate::service_control::disable_service()
                };
                if let Err(err) = result {
                    return Some(cmd_response(false, &err.to_string(), None));
                }
            }
            let result = crate::config::update_machine_settings(|config| {
                config.auto_start = enabled;
                Ok(())
            });
            #[cfg(target_os = "linux")]
            if result.is_err() {
                let rollback = if previous_enabled {
                    crate::service_control::enable_service()
                } else {
                    crate::service_control::disable_service()
                };
                if let Err(err) = rollback {
                    error!("[ServiceRuntime] auto start rollback failed: {}", err);
                }
            }
            Some(response_from_result(
                result,
                |_| serde_json::json!({ "auto_start": enabled }),
            ))
        }
        Data::SetLocale { locale } => {
            // 规范化：只接受 zh-CN / en，其余一律归一到 zh-CN，避免脏值入库。
            let normalized = match locale.as_str() {
                "en" | "en-US" | "en-us" => "en".to_string(),
                _ => "zh-CN".to_string(),
            };
            match crate::config::update_machine_settings(|config| {
                config.locale = Some(normalized.clone());
                Ok(())
            }) {
                Ok(_) => {
                    // Existing job/lifecycle messages are service-owned strings. Rebuild the
                    // current snapshot and broadcast it immediately so every UI switches as a
                    // whole instead of waiting for the next state transition.
                    update_status(shared, |status| {
                        status.locale = Some(normalized.clone());
                        relocalize_runtime_status(status);
                    });
                    Some(cmd_response_with_data(
                        true,
                        "ok",
                        None,
                        serde_json::json!({ "locale": normalized }),
                    ))
                }
                Err(err) => Some(cmd_response(false, &err.to_string(), None)),
            }
        }
        Data::GetConnectionPreferences => {
            let (preferences, bypass_virtual_nic) = {
                let guard = shared.lock();
                (guard.connection_preferences, guard.bypass_virtual_nic)
            };
            Some(cmd_response_with_data(
                true,
                "ok",
                None,
                serde_json::json!({
                    "prefer_ipv6": preferences.prefer_ipv6,
                    "prefer_tcp": preferences.prefer_tcp,
                    "bypass_virtual_nic": bypass_virtual_nic,
                }),
            ))
        }
        Data::SaveConnectionPreferences {
            prefer_ipv6,
            prefer_tcp,
            bypass_virtual_nic,
        } => {
            match crate::config::update_machine_settings(|config| {
                config.prefer_ipv6 = prefer_ipv6;
                config.prefer_tcp = prefer_tcp;
                if let Some(bypass) = bypass_virtual_nic {
                    config.bypass_virtual_nic = bypass;
                }
                Ok(())
            }) {
                Ok(config) => {
                    let effective_bypass = config.bypass_virtual_nic;
                    let bypass_changed = {
                        let mut state = shared.lock();
                        let prev_bypass = state.bypass_virtual_nic;
                        state.apply_connection_config(&config);
                        if prev_bypass != effective_bypass {
                            // 切换绕过虚拟网卡后触发信令 WebSocket 重连，避免沿用旧代理/直连路由。
                            state.reconnect_requested = true;
                        }
                        prev_bypass != effective_bypass
                    };
                    info!(
                        "[ServiceRuntime] connection preferences saved: prefer_ipv6={}, prefer_tcp={}, bypass_virtual_nic={}, ws_reconnect={}",
                        prefer_ipv6, prefer_tcp, effective_bypass, bypass_changed
                    );
                    Some(cmd_response_with_data(
                        true,
                        "ok",
                        None,
                        serde_json::json!({
                            "prefer_ipv6": prefer_ipv6,
                            "prefer_tcp": prefer_tcp,
                            "bypass_virtual_nic": effective_bypass,
                        }),
                    ))
                }
                Err(error) => Some(cmd_response(false, &error.to_string(), None)),
            }
        }
        Data::GetServiceAccessPolicy => Some(response_from_result(
            crate::service_access::status(),
            |value| value,
        )),
        Data::GetDesktopComponentStatus => {
            let status = super::desktop_component::current_or_probe_status(shared);
            Some(cmd_response_with_data(
                true,
                "ok",
                None,
                serde_json::to_value(status).unwrap_or_default(),
            ))
        }
        Data::InstallDesktopComponent => {
            Some(response_from_result(
                super::desktop_component::start_install(shared)
                    .and_then(|s| Ok(serde_json::to_value(s)?)),
                |value| value,
            ))
        }
        Data::CancelDesktopComponentInstall => {
            Some(response_from_result(
                super::desktop_component::cancel_install(shared)
                    .and_then(|s| Ok(serde_json::to_value(s)?)),
                |value| value,
            ))
        }
        Data::UninstallDesktopComponent => {
            let result = super::desktop_component::uninstall(shared).await;
            Some(response_from_result(
                result.and_then(|s| Ok(serde_json::to_value(s)?)),
                |value| value,
            ))
        }
        Data::SaveServiceAccessPolicy { policy } => {
            let result =
                tokio::task::spawn_blocking(move || crate::service_access::save(policy)).await;
            Some(match result {
                Ok(result) => response_from_result(result, |value| value),
                Err(error) => cmd_response(false, &error.to_string(), None),
            })
        }
        Data::GetFirewallBlocks => {
            let (peer_map, peer_routes) = build_firewall_context();
            let result = tokio::task::spawn_blocking(move || {
                crate::firewall_blocks::snapshot(&peer_map, &peer_routes)
            })
            .await;
            Some(match result {
                Ok(result) => response_from_result(result, |value| value),
                Err(error) => cmd_response(false, &error.to_string(), None),
            })
        }
        Data::ClearFirewallBlocks => {
            let result = tokio::task::spawn_blocking(crate::firewall_blocks::clear).await;
            Some(match result {
                Ok(result) => response_from_result(result, |_| serde_json::json!({ "ok": true })),
                Err(error) => cmd_response(false, &error.to_string(), None),
            })
        }
        Data::AllowFirewallBlock {
            scope,
            dst_ip,
            protocol,
            port,
            expected_any_rules,
        } => {
            let (peer_map, peer_routes) = build_firewall_context();
            let result = tokio::task::spawn_blocking(move || {
                crate::firewall_blocks::allow_blocked_item_with_snapshot(
                    &scope,
                    &dst_ip,
                    &protocol,
                    port,
                    &expected_any_rules,
                    &peer_map,
                    &peer_routes,
                )
            })
            .await;
            Some(match result {
                Ok(result) => response_from_result(result, |value| value),
                Err(error) => cmd_response(false, &error.to_string(), None),
            })
        }
        Data::GetPublishedServices => Some(response_from_result(
            crate::published_services::get_state(),
            |value| value,
        )),
        Data::SavePublishedServices {
            services,
            adjustment,
        } => {
            let result = tokio::task::spawn_blocking(move || {
                crate::published_services::save_with_adjustment(services, adjustment)
            })
            .await;
            let resp = match result {
                Ok(Ok(value)) => {
                    // 保存成功后通过全局串行上报通道读取最新配置快照并同步到服务端，
                    // 避免连续保存或与周期心跳并发导致旧快照晚到覆盖新状态。
                    if shared.lock().login_session_enabled {
                        tokio::spawn(async {
                            if let Err(err) =
                                crate::device::report_latest_device_status_serialized().await
                            {
                                tracing::warn!(
                                    "[published-services] sync status report failed: {}",
                                    err
                                );
                            }
                        });
                    }
                    cmd_response_with_data(true, "ok", None, value)
                }
                Ok(Err(error)) => {
                    response_from_result::<()>(Err(error), |_| serde_json::Value::Null)
                }
                Err(error) => cmd_response(false, &error.to_string(), None),
            };
            Some(resp)
        }
        Data::GetWgvpnLanAccessConfig => {
            let config = match load_config_or_err() {
                Ok(c) => c,
                Err(resp) => return Some(resp),
            };
            let lan_cidrs = crate::service_access::effective_lan_cidrs(&config);
            Some(cmd_response_with_data(
                true,
                "ok",
                None,
                serde_json::json!({
                    "enabled": !lan_cidrs.is_empty(),
                    "cidrs": lan_cidrs,
                }),
            ))
        }
        Data::SaveWgvpnLanAccessConfig { enabled, cidrs } => {
            let normalized = match normalize_lan_cidrs_for_config(cidrs) {
                Ok(items) => items,
                Err(err) => return Some(cmd_response(false, &err, None)),
            };
            if enabled && normalized.is_empty() {
                let msg = localized_message(
                    current_locale(shared).as_deref(),
                    "errors.lan_empty_when_enabled",
                    &[],
                );
                return Some(cmd_response(false, &msg, None));
            }
            let target_cidrs = if enabled {
                normalized.clone()
            } else {
                Vec::new()
            };
            let target_cidrs_for_task = target_cidrs.clone();
            let result = tokio::task::spawn_blocking(move || {
                crate::service_access::update_with_settings(
                    |current| {
                        crate::service_access::compute_legacy_lan_access_policy(
                            current,
                            enabled,
                            &target_cidrs_for_task,
                        )
                    },
                    |_| Ok(()),
                )
            })
            .await;
            Some(match result {
                Ok(res) => response_from_result(res, |policy| {
                    let effective_cidrs = policy.derived_lan_cidrs();
                    serde_json::json!({
                        "enabled": !effective_cidrs.is_empty(),
                        "cidrs": effective_cidrs,
                    })
                }),
                Err(error) => cmd_response(false, &error.to_string(), None),
            })
        }
        Data::ReloadConfig => {
            let config = match load_machine_config() {
                Ok(config) => config,
                Err(err) => {
                    return Some(cmd_response(
                        false,
                        &format!("failed to reload config: {}", err),
                        Some(shared.lock().status.clone()),
                    ));
                }
            };
            if let Err(error) = crate::service_access::initialize(&config) {
                return Some(cmd_response(false, &error.to_string(), None));
            }
            if let Err(err) = crate::logging::reload_log_level(&config.log_level) {
                return Some(cmd_response(
                    false,
                    &err,
                    Some(shared.lock().status.clone()),
                ));
            }
            let web_admin_reload = shared.lock().web_admin_reload.clone();
            if let Some(reload_handle) = web_admin_reload {
                if let Err(err) = reload_handle.reload_from_config(&config) {
                    return Some(cmd_response(
                        false,
                        &format!("failed to reload web admin config: {}", err),
                        Some(shared.lock().status.clone()),
                    ));
                }
            }
            let previous_server_url = shared.lock().config_server_url.clone();
            let server_changed = !previous_server_url.is_empty()
                && crate::config::server_url_changed(&previous_server_url, &config.server_url);
            if server_changed {
                info!(
                    "[ServiceRuntime] server_url changed ({} -> {}); clearing old server session",
                    previous_server_url, config.server_url
                );
                if let Err(err) = clear_session_for_server_url_change(shared, &config).await {
                    return Some(cmd_response(
                        false,
                        &format!("failed to clear old server session: {}", err),
                        Some(shared.lock().status.clone()),
                    ));
                }
            } else {
                let mut state = shared.lock();
                state.apply_connection_config(&config);
                state.reconnect_requested = true;
            }
            Some(cmd_response(
                true,
                "config reloaded",
                Some(shared.lock().status.clone()),
            ))
        }
        Data::UpdateAuth => {
            shared.lock().reconnect_requested = true;
            Some(cmd_response(
                true,
                "reload scheduled",
                Some(shared.lock().status.clone()),
            ))
        }
        Data::StopTunnel { source_device_id } => stop_wgvpn_job(shared, source_device_id).await,
        Data::StopActiveTunnel { peer_device_id } => {
            stop_active_tunnel(shared, peer_device_id).await
        }
        Data::DisconnectActiveTunnel {
            peer_device_id,
            auto_keep_enabled,
        } => {
            let setting_response =
                set_auto_keep_setting(shared, peer_device_id, auto_keep_enabled).await;
            if !matches!(
                setting_response,
                Some(Data::CommandResponse { ok: true, .. })
            ) {
                return setting_response;
            }
            stop_active_tunnel(shared, peer_device_id).await
        }
        Data::TestTunnelSpeed { peer_device_id } => {
            let passive_health_server = {
                let state = shared.lock();
                let Some(session) = state
                    .status
                    .wgvpn_sessions
                    .iter()
                    .find(|session| session.peer_device_id == peer_device_id)
                    .cloned()
                else {
                    return Some(cmd_response(false, "tunnel is not connected", None));
                };
                if session.is_active {
                    None
                } else {
                    let Some(handle) = state.health_server_handle.clone() else {
                        return Some(cmd_response(
                            false,
                            "health control connection is unavailable",
                            None,
                        ));
                    };
                    Some(handle)
                }
            };

            if let Some(handle) = passive_health_server {
                let result = handle.request_peer_speed_test(peer_device_id).await;
                return Some(response_from_result(result, |value| {
                    serde_json::to_value(value).unwrap_or_default()
                }));
            }

            let (speed_tx, busy_flag) = {
                let state = shared.lock();
                let Some(control) = state.wgvpn_health_controls.get(&peer_device_id) else {
                    return Some(cmd_response(false, "active tunnel is not connected", None));
                };
                // 并发去重：若已有测速在跑，拒绝新请求，避免 unbounded channel
                // 堆积串行导致 health loop 长时间被占用（进而可能误触发断线）。
                if control
                    .speed_test_busy
                    .swap(true, std::sync::atomic::Ordering::SeqCst)
                {
                    return Some(cmd_response(false, "speed test already in progress", None));
                }
                (control.speed_tx.clone(), control.speed_test_busy.clone())
            };
            let (response_tx, response_rx) = oneshot::channel();
            if speed_tx
                .send(TunnelSpeedTestCommand {
                    response: response_tx,
                })
                .is_err()
            {
                // health loop 已退出，释放 busy 标志供下次重试。
                busy_flag.store(false, std::sync::atomic::Ordering::SeqCst);
                return Some(cmd_response(
                    false,
                    "health control connection is unavailable",
                    None,
                ));
            }
            let result = tokio::time::timeout(Duration::from_secs(40), response_rx)
                .await
                .map_err(|_| anyhow!("tunnel speed test timed out"))
                .and_then(|value| value.map_err(|_| anyhow!("health control connection closed")))
                .and_then(|value| value.map_err(anyhow::Error::msg));
            // 兜底：无论结果如何都释放 busy（health loop 正常路径也会释放，
            // 这里防止 timeout 竞态：runtime 超时了但 health loop 还在跑）。
            busy_flag.store(false, std::sync::atomic::Ordering::SeqCst);
            Some(response_from_result(result, |value| {
                serde_json::to_value(value).unwrap_or_default()
            }))
        }
        Data::Logout => {
            crate::traversal::cancel_ws_sessions();
            cancel_all_active_tunnel_jobs(shared);
            cancel_all_wgvpn_jobs(shared).await;
            if let Ok(mut config) = load_config_or_err() {
                if !matches!(tokio::time::timeout(std::time::Duration::from_secs(4), crate::auth::revoke_current(&mut config)).await, Ok(Ok(()))) {
                    warn!("Could not confirm server logout");
                }
            }
            let ws_client = shared.lock().ws_client.clone();
            if let Some(ws_client) = ws_client {
                disconnect_ws_and_mark_disconnected(shared, &ws_client).await;
            }
            // 登出：清除凭据（token/登录标识/设备绑定），下次启动不会自动登录。
            // "记住密码/自动登录"是登录偏好，保留——静默清除会让用户的
            // 无人值守配置在登出后失效。
            if let Err(error) = crate::config::clear_persisted_credentials_and_commit(|| {
                let mut state = shared.lock();
                state.bump_auth_session_generation();
                reset_session_memory_state_locked(&mut state, true);
            }) {
                return Some(cmd_response(false, &error.to_string(), None));
            }
            update_status(shared, |s| {
                s.logged_in = false;
                s.ws_connected = false;
                s.device_id = None;
                s.current_device = None;
                s.last_error = None;
                s.device_registration_error = None;
            });
            Some(cmd_response(
                true,
                "logged out",
                Some(shared.lock().status.clone()),
            ))
        }
        Data::AcknowledgeDeviceIdentityNotification => {
            update_status(shared, |status| {
                status.device_identity_rebuilt = false;
                status.device_identity_message = None;
            });
            Some(cmd_response(
                true,
                "device identity notification acknowledged",
                Some(shared.lock().status.clone()),
            ))
        }
        Data::ShutdownGracefully => {
            shared.lock().shutdown_requested = true;
            Some(cmd_response(
                true,
                "shutdown scheduled",
                Some(shared.lock().status.clone()),
            ))
        }
        // 客户端不应发送这些，忽略
        Data::Handshake { .. } | Data::CommandResponse { .. } | Data::StatusChanged(_) => None,
    }
}
