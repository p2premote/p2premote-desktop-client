//! 服务端运行时主循环 + IPC 控制服务器
//!
//! 对齐 RustDesk 模式：
//! - accept + tokio::spawn 每连接独立 task
//! - 握手验证后进入消息循环
//! - 状态变化时通过持久连接推送 StatusChanged

use crate::auth::{
    fetch_invite_info, fetch_profile, is_invalid_saved_session, is_stale_auth_session,
    persist_login_and_commit, refresh_with_config_checked, register_by_email_code,
    reset_password_by_email_code, send_verification_code, StaleAuthSession,
};
use crate::auto_keep::{AutoKeepSetting, AutoKeepStatus};
use crate::config::{derive_control_secret, ensure_machine_config, load_machine_config};
use crate::control::{
    Connection, Data, IpcServer, IpcStream, RuntimeStatus, TunnelJobState, TunnelJobStatus,
    TunnelLastResult, TunnelLifecycleRole, TunnelLifecycleState, TunnelLifecycleStatus,
    WgvpnHealthState, WgvpnSessionStatus,
};
use crate::device::{
    anonymous_connect, collect_device_status_report, delete_device, generate_connect_code,
    get_device_list, get_public_network_info, get_rdp_port_from_registry,
    is_permanent_device_registration_rejection, is_rdp_enabled, mark_current_device_offline,
    register_current_device_auto_checked, send_device_status_report, set_connect_password,
    set_device_password, update_device_alias, DeviceStatusReport,
};
use crate::device_identity::{detect_clone, ensure_device_uuid, CloneDetectionResult};
use crate::error::{code_of, coded, retry_attempt, AppError, ErrorCode};
use crate::gonc_ffi;
use crate::health::{
    spawn_health_server, HealthDisconnectHandler, HealthServerHandle, PassiveHealthEvent,
};
use crate::i18n::localized_message;
use crate::p2p::wgvpn_flow;
use crate::p2p::{
    build_punch_token, open_active_p2p_job, wgvpn_health_monitor_loop, ActiveP2POpenResult,
    ActiveStartResult, PassivePeerInfo, TunnelHealthEvent,
};
use crate::speed_test::TunnelSpeedTestCommand;
use crate::subnet_router;
use crate::ws::{ServiceWsClient, WsEvent};
use anyhow::{anyhow, Context, Result};
use parking_lot::Mutex;
use rand::Rng;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};
use tokio::sync::{mpsc, oneshot, watch, Notify};
use tokio::time::Instant;
use tokio::time::{interval, Duration};
use tracing::{debug, error, info, warn};

mod active_jobs;
mod auto_keep_runtime;
pub(crate) mod desktop_component;
mod desktop_engine;
mod ipc;
mod p2p_signal;
mod status;
mod tunnel_health;
mod tunnel_jobs;
mod web_admin;

#[cfg(test)]
#[path = "runtime/coverage_tests.rs"]
mod coverage_tests;

use active_jobs::*;
use auto_keep_runtime::*;
use ipc::*;
use p2p_signal::*;
use status::{
    clear_active_tunnel_job_status, current_locale, localize_tunnel_job_feedback,
    relocalize_runtime_status, tunnel_job_lifecycle_projection, update_active_tunnel_job_status,
    update_active_tunnel_job_status_guarded, update_status, upsert_tunnel_lifecycle,
};
use tunnel_health::*;
use tunnel_jobs::*;

/// 状态变化广播通道容量
const STATUS_BROADCAST_CAPACITY: usize = 16;
const ACTIVE_TUNNEL_JOB_MAX_ATTEMPTS: u8 = 30;
const ACTIVE_TUNNEL_JOB_ATTEMPT_TOTAL_SECS: u64 = 120;
const ACTIVE_TUNNEL_JOB_BACKOFF_SECS: u64 = 60;
/// wgvpn job 最大重试次数（打洞/握手失败时重试）。
const WGVPN_JOB_MAX_ATTEMPTS: u8 = 30;
/// wgvpn job 单次尝试超时（含公钥交换 + 打洞 + 握手）。
const WGVPN_JOB_ATTEMPT_SECS: u64 = 120;
/// wgvpn job 失败后的退避间隔。
const WGVPN_JOB_BACKOFF_SECS: u64 = 30;
static NEXT_WGVPN_JOB_GENERATION: AtomicU64 = AtomicU64::new(1);
static NEXT_WGVPN_HEALTH_GENERATION: AtomicU64 = AtomicU64::new(1);
static NEXT_PASSIVE_HEALTH_GRACE_GENERATION: AtomicU64 = AtomicU64::new(1);
static NEXT_PASSIVE_HEALTH_WATCHDOG_GENERATION: AtomicU64 = AtomicU64::new(1);
/// 主动端每 5 秒评估一次健康状态，连续 12 次失败约 60 秒后进入网络异常。
const WGVPN_HEALTH_FAILURE_THRESHOLD: u8 = 12;
const WGVPN_HEALTH_GRACE_SECS: u64 = 300;
/// 被动会话建立或恢复后，等待主动端首次健康连接的时间。
const PASSIVE_HEALTH_CONNECT_WAIT_SECS: u64 = 60;
const DEVICE_STATUS_POLL_SECS: u64 = 30;
const DEVICE_STATUS_REPORT_FALLBACK_SECS: u64 = 300;

struct WgvpnJobControl {
    generation: u64,
    cancel_tx: watch::Sender<bool>,
}

struct WgvpnHealthControl {
    generation: u64,
    stop_tx: watch::Sender<bool>,
    speed_tx: mpsc::UnboundedSender<TunnelSpeedTestCommand>,
    /// 测速是否正在进行（true 时拒绝新请求，避免在 health loop 里堆积串行）。
    speed_test_busy: Arc<std::sync::atomic::AtomicBool>,
}

struct PassiveHealthGraceControl {
    generation: u64,
    cancel_tx: watch::Sender<bool>,
}

#[derive(Clone, Copy)]
enum CleanupGuard {
    None,
    Monitor(u64),
    Grace(u64),
}

#[derive(Debug, Clone)]
struct WgvpnHealthRuntime {
    state: WgvpnHealthState,
    consecutive_failures: u8,
    grace_deadline: Option<i64>,
    latency_ms: Option<u32>,
}

impl Default for WgvpnHealthRuntime {
    fn default() -> Self {
        Self {
            state: WgvpnHealthState::Connected,
            consecutive_failures: 0,
            grace_deadline: None,
            latency_ms: None,
        }
    }
}

#[derive(Default)]
pub(super) struct SharedRuntimeState {
    status: RuntimeStatus,
    /// 连接偏好在 service 生命周期内以内存为准；仅保存时落盘。
    connection_preferences: crate::traversal_policy::Preferences,
    bypass_virtual_nic: bool,
    config_server_url: String,
    /// 当前 service 生命周期是否已获准使用持久化令牌登录。
    /// service 启动时仅由记住会话 + 自动登录 + token 开启；显式登录后保持到进程退出。
    login_session_enabled: bool,
    /// 单调递增的认证会话代次：每次登录、登出、切换服务器或会话吊销时递增。
    /// 后台令牌刷新、设备注册、状态上报与会话失效写回前均需核对该代次一致。
    auth_session_generation: u64,
    /// 当前或正在建立的 WS 连接所属的认证会话代次。
    ws_auth_session_generation: Option<u64>,
    reconnect_requested: bool,
    bootstrap_wake: Arc<Notify>,
    shutdown_requested: bool,
    active_tunnel_job_cancels: HashMap<i64, watch::Sender<bool>>,
    /// wgvpn job 的取消句柄，key 为 peer_device_id。
    wgvpn_job_cancels: HashMap<i64, WgvpnJobControl>,
    /// 主动端基于 WGVPN 虚拟 IP 建立的持久 TCP 健康监测任务。
    wgvpn_health_controls: HashMap<i64, WgvpnHealthControl>,
    /// 被动端健康连接断开后的宽限清理任务；重连或显式 Stop 时取消。
    passive_health_grace_controls: HashMap<i64, PassiveHealthGraceControl>,
    /// 被动端每个设备当前有效的健康 TCP 连接代次。
    passive_health_connection_generations: HashMap<i64, u64>,
    /// 被动会话等待首次健康连接的看门狗代次。
    passive_health_watchdog_generations: HashMap<i64, u64>,
    /// 健康状态只保存在本次 service 进程内，不写入 session 文件。
    wgvpn_health_runtime: HashMap<i64, WgvpnHealthRuntime>,
    /// health server 句柄，用于被动端主动关闭指定 peer 的 health TCP 连接
    /// （方案 A：触发 TCP FIN 立即通知主动端断开，避免长时间无感知）。
    health_server_handle: Option<Arc<HealthServerHandle>>,
    ws_client: Option<ServiceWsClient>,
    p2p_attempt_waiters: HashMap<String, mpsc::UnboundedSender<P2PAttemptEvent>>,
    passive_p2p_attempts: HashMap<i64, PassiveP2PAttempt>,
    /// Current in-memory account identity used to classify inbound attempts.
    current_user_id: Option<i64>,
    /// At most one temporary inbound approval can exist on a passive endpoint.
    /// This is intentionally a single slot rather than a queue: remote assistance
    /// is a one-shot interaction and concurrent inbound approvals are rejected.
    pending_inbound_approval: Option<PendingInboundApprovalRuntime>,
    /// 被动连接请求附带的来源设备展示信息，仅用于本次进程内通知。
    passive_peer_infos: HashMap<i64, PassivePeerInfo>,
    p2p_notify_tails: HashMap<i64, oneshot::Receiver<()>>,
    /// 本机注册已被服务端拒绝（如设备数超限）后停止周期重试，避免每分钟
    /// 打一次注定失败的请求。重新登录或 service 重启后才会再试。
    device_registration_abandoned: bool,
    auto_keep_retries: HashMap<i64, AutoKeepRetryRuntime>,
    /// 休眠/睡眠唤醒后的自动恢复内存抑制集合:集合内的 target 在唤醒后不再由
    /// auto-keep 自动建链。仅本进程生命周期内有效,service 重启天然清除;
    /// 手动对该 target 建链、修改其 auto-keep 设置或登出重置时移除。
    auto_keep_sleep_suppressed: HashSet<i64>,
    auto_keep_settings: Vec<AutoKeepSetting>,
    status_tx: Option<tokio::sync::broadcast::Sender<RuntimeStatus>>,
    web_admin_reload: Option<web_admin::WebAdminReloadHandle>,
}

impl SharedRuntimeState {
    // Reserve the peer's position before spawning. Task polling order can differ
    // from WebSocket receive order, including for adjacent Result and Close frames.
    fn enqueue_peer_event(
        &mut self,
        peer: i64,
        event: impl std::future::Future<Output = ()> + Send + 'static,
    ) {
        let (done, tail) = oneshot::channel();
        let previous = self.p2p_notify_tails.insert(peer, tail);
        tokio::spawn(async move {
            if let Some(previous) = previous {
                let _ = previous.await;
            }
            event.await;
            let _ = done.send(());
        });
    }

    fn apply_connection_config(&mut self, config: &crate::config::MachineConfig) {
        self.connection_preferences = crate::traversal_policy::Preferences {
            prefer_ipv6: config.prefer_ipv6,
            prefer_tcp: config.prefer_tcp,
        };
        self.bypass_virtual_nic = config.bypass_virtual_nic;
        self.config_server_url = config.server_url.clone();
        p2premote_punch::api::set_bypass_virtual_nic(config.bypass_virtual_nic);
    }

    pub(super) fn bump_auth_session_generation(&mut self) -> u64 {
        self.auth_session_generation = self.auth_session_generation.wrapping_add(1);
        self.ws_auth_session_generation = None;
        crate::auth::bump_auth_session_generation();
        self.auth_session_generation
    }
}

#[derive(Debug, Clone)]
struct PassiveP2PAttempt {
    connection_id: String,
    attempt_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PassiveApprovalDecision {
    Pending,
    Granted,
    Denied,
}

struct PendingInboundApprovalRuntime {
    status: crate::control::InboundApprovalStatus,
    decision_tx: watch::Sender<PassiveApprovalDecision>,
    connection_id: String,
    source_device_id: i64,
    access_grant: String,
    ws_client: ServiceWsClient,
}

#[derive(Debug, Clone)]
enum P2PAttemptEvent {
    Ready {
        rdp_port: u16,
        approval_required: bool,
        traversal_negotiation: Option<crate::traversal_policy::Negotiation>,
        signal_transport: Option<p2premote_punch::easyp2p::signal::TransportSelection>,
    },
    ApprovalRequired,
    ApprovalGranted,
    ApprovalDenied,
    ApprovalTimeout,
    Failed {
        error_code: String,
        message: String,
    },
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum P2PAttemptMessage {
    AttemptStart {
        protocol_version: u8,
        #[serde(default)]
        error_contract_version: u8,
        client_job_id: String,
        attempt_id: String,
        attempt: u8,
        max_attempts: u8,
        punch_token: String,
        #[serde(default)]
        source_user_id: i64,
        #[serde(default)]
        source_username: String,
        #[serde(default)]
        source_email: String,
        #[serde(default)]
        source_device_name: String,
        #[serde(default)]
        source_device_alias: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        traversal_negotiation: Option<crate::traversal_policy::Negotiation>,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "p2premote_punch::easyp2p::signal::deserialize_offer"
        )]
        signal_transport: Option<p2premote_punch::easyp2p::signal::TransportOffer>,
    },
    AttemptReady {
        protocol_version: u8,
        #[serde(default)]
        error_contract_version: u8,
        attempt_id: String,
        stage: String,
        rdp_enabled: bool,
        rdp_port: u16,
        #[serde(default)]
        approval_required: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        traversal_negotiation: Option<crate::traversal_policy::Negotiation>,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "p2premote_punch::easyp2p::signal::deserialize_selection"
        )]
        signal_transport: Option<p2premote_punch::easyp2p::signal::TransportSelection>,
    },
    PunchSignal {
        #[serde(flatten)]
        frame: p2premote_punch::easyp2p::signal::SignalFrame,
    },
    Traversal {
        attempt_id: String,
        frame: crate::traversal::Frame,
    },
    ApprovalRequired {
        protocol_version: u8,
        attempt_id: String,
        expires_at: i64,
    },
    ApprovalGranted {
        protocol_version: u8,
        attempt_id: String,
    },
    ApprovalDenied {
        protocol_version: u8,
        attempt_id: String,
    },
    ApprovalTimeout {
        protocol_version: u8,
        attempt_id: String,
    },
    AttemptFailed {
        protocol_version: u8,
        attempt_id: String,
        stage: String,
        error: P2PAttemptErrorPayload,
    },
    AttemptCancel {
        protocol_version: u8,
        attempt_id: String,
        reason: String,
    },
}

#[derive(Debug, Clone)]
struct P2PAttemptErrorPayload {
    code: String,
    message: String,
}

impl<'de> Deserialize<'de> for P2PAttemptErrorPayload {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        struct Wire {
            #[serde(default)]
            error_code: Option<String>,
            #[serde(default)]
            code: Option<String>,
            message: String,
        }
        let wire = Wire::deserialize(deserializer)?;
        let code = if let Some(code) = wire.error_code {
            if !p2premote_punch::error::valid_code(&code) {
                return Err(serde::de::Error::custom("invalid structured error code"));
            }
            code
        } else if let Some(code) = wire.code {
            crate::error::legacy_code(&code).to_owned()
        } else {
            return Err(serde::de::Error::missing_field("error_code"));
        };
        Ok(Self {
            code,
            message: wire.message,
        })
    }
}

// Send both fields during 1.14 so legacy clients can still decode failures.
impl Serialize for P2PAttemptErrorPayload {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        use serde::ser::SerializeStruct;
        let mut state = serializer.serialize_struct("P2PAttemptErrorPayload", 3)?;
        state.serialize_field("error_code", &self.code)?;
        let legacy = match self.code.as_str() {
            "traversal.execution.exhausted" => "hole_punch_wait_timeout",
            "connection.peer_prepare.timeout" => "peer_prepare_timeout",
            "connection.peer_prepare.offline" => "peer_offline",
            "connection.execution.peer_cancelled" => "peer_cancelled",
            "connection.execution.user_cancelled" => "user_cancelled",
            "connection.approval.denied" => "approval_denied",
            "connection.approval.timeout" => "approval_timeout",
            "connection.approval.busy" => "approval_busy",
            "connection.approval.request_missing" => "approval_request_missing",
            "connection.route_validation.invalid_cidr" => "invalid_lan_cidr",
            "runtime.config.load_failed" => "config_load_failed",
            "wireguard.configure.failed" => "wireguard_config_failed",
            "wireguard.handshake.failed" | "wireguard.handshake.timeout" => {
                "wireguard_handshake_failed"
            }
            _ => "internal_error",
        };
        state.serialize_field("code", legacy)?;
        state.serialize_field("message", &self.message)?;
        state.end()
    }
}

impl P2PAttemptErrorPayload {
    fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        let code = code.into();
        let error = AppError::from_wire(&code, message);
        Self {
            code: error.code().as_str().to_owned(),
            message: error.to_string(),
        }
    }
    fn localized_message(&self, locale: Option<&str>) -> String {
        let key = format!("p2p.attempt.{}", self.code);
        let localized = localized_message(locale, &key, &[]);
        if localized == key {
            self.message.clone()
        } else if self.message.is_empty() || self.message == self.code || self.message == localized
        {
            localized
        } else {
            format!("{}: {}", localized, self.message)
        }
    }
}

impl SharedRuntimeState {
    fn status_tx(&self) -> Option<&tokio::sync::broadcast::Sender<RuntimeStatus>> {
        self.status_tx.as_ref()
    }
}

pub(super) fn resolve_inbound_approval(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    attempt_id: &str,
    allow: bool,
) -> Option<Data> {
    let approval_context = {
        shared
            .lock()
            .pending_inbound_approval
            .as_ref()
            .filter(|pending| pending.status.attempt_id == attempt_id)
            .map(|pending| (pending.decision_tx.clone(), pending.status.expires_at))
    };
    let Some((decision_tx, expires_at)) = approval_context else {
        return Some(cmd_response(
            false,
            "inbound approval request not found or expired",
            Some(shared.lock().status.clone()),
        ));
    };
    if now_ts() >= expires_at {
        let _ = decision_tx.send(PassiveApprovalDecision::Denied);
        return Some(cmd_response(
            false,
            "inbound approval request expired",
            Some(shared.lock().status.clone()),
        ));
    }
    let decision = if allow {
        PassiveApprovalDecision::Granted
    } else {
        PassiveApprovalDecision::Denied
    };
    let _ = decision_tx.send(decision);
    Some(cmd_response(
        true,
        if allow {
            "inbound tunnel approval granted"
        } else {
            "inbound tunnel approval denied"
        },
        Some(shared.lock().status.clone()),
    ))
}

fn generate_temporary_password() -> String {
    let mut rng = rand::thread_rng();
    (0..6)
        .map(|_| char::from(b'0' + rng.gen_range(0..10) as u8))
        .collect()
}

async fn rotate_invite_temporary_password_for_generation(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    expected_generation: u64,
) -> Result<()> {
    if shared.lock().auth_session_generation != expected_generation {
        return Ok(());
    }
    let mut config = load_machine_config()?;
    let password = generate_temporary_password();
    set_connect_password(&mut config, &password).await?;
    if shared.lock().auth_session_generation != expected_generation {
        return Ok(());
    }
    // 密码已在服务器端生效；持久化失败只影响重启后复用，不应视为轮换失败。
    match crate::config::update_machine_state_if(
        || shared.lock().auth_session_generation == expected_generation,
        |state| {
            state.invite_temporary_password = Some(password.clone());
        },
    ) {
        Ok(false) => return Ok(()),
        Ok(true) => {}
        Err(err) => {
            warn!(
                "[ServiceRuntime] persist rotated invite password failed: {}",
                err
            );
        }
    }
    if shared.lock().auth_session_generation == expected_generation {
        update_status(shared, |status| {
            status.invite_temporary_password = Some(password);
        });
    }
    Ok(())
}

static EXTERNAL_SHUTDOWN_REQUESTED: AtomicBool = AtomicBool::new(false);
static EXTERNAL_SHUTDOWN_WAKE: once_cell::sync::Lazy<Mutex<Option<Arc<Notify>>>> =
    once_cell::sync::Lazy::new(|| Mutex::new(None));

struct ExternalShutdownGuard;

impl Drop for ExternalShutdownGuard {
    fn drop(&mut self) {
        *EXTERNAL_SHUTDOWN_WAKE.lock() = None;
        EXTERNAL_SHUTDOWN_REQUESTED.store(false, Ordering::SeqCst);
    }
}

pub async fn run_service_foreground() -> Result<()> {
    // Web UI 使用 HTTP 时，TLS provider 仍会被 API/P2P HTTPS 客户端使用。
    // 必须在任何 Rustls 客户端初始化前设置进程级默认 provider。ring
    // 对 Windows 7 的系统 API 依赖更低；reqwest 的 rustls-tls feature
    // 已启用同一 provider，因此不再强制加载 aws-lc native backend。
    let provider = rustls::crypto::ring::default_provider();
    let _ = provider.install_default();
    info!("[ServiceRuntime] starting, pid={}", std::process::id());
    let _shutdown_guard = ExternalShutdownGuard;
    if let Err(err) = crate::config::clear_cached_public_network_info() {
        info!(
            "[ServiceRuntime] failed to clear stale public network cache: {}",
            err
        );
    }
    // 启动路径只加载一次 machine config：locale 恢复、wgvpn 残留清理、
    // 登录会话判定与 Web Admin 启动/日志共用，避免同一文件重复读 4-6 次。
    // 无法读取安全配置时停止启动，避免静默恢复为无限制访问。
    let startup_config = match crate::config::load_machine_config() {
        Ok(config) => config,
        Err(err) => {
            info!(
                "[ServiceRuntime] config load failed during startup: {}",
                err
            );
            return Err(err.context("Cannot start service with unreadable security configuration"));
        }
    };
    let startup_locale = startup_config.locale.clone();
    crate::device::initialize_public_network_group(startup_locale.as_deref());

    // WGVPN 数据面属于 service 进程，重启后不可恢复；这里只清理崩溃残留。
    wgvpn_flow::cleanup_stale_sessions(&startup_config)
        .context("failed to clear stale wgvpn state before service startup")?;
    crate::service_access::initialize(&startup_config)
        .context("failed to initialize service access policy")?;

    let startup_login_enabled = persistent_login_enabled(&startup_config);
    let (status_tx, _) = tokio::sync::broadcast::channel(STATUS_BROADCAST_CAPACITY);
    let shared = Arc::new(Mutex::new(SharedRuntimeState {
        status: RuntimeStatus {
            service_session_id: uuid::Uuid::new_v4().to_string(),
            desktop_component: Some(desktop_component::probe_status()),
            ..Default::default()
        },
        status_tx: Some(status_tx),
        login_session_enabled: startup_login_enabled,
        ..Default::default()
    }));
    // 从持久化配置恢复 locale 到内存缓存，保证 service 重启后
    // 第一批 message（批次4）能按正确语言选词，避免短暂显示默认语言。
    {
        let config = &startup_config;
        #[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
        p2premote_punch::easyp2p::portmap::set_enabled(true);
        shared.lock().apply_connection_config(config);
        if let Some(locale) = config.locale.clone() {
            shared.lock().status.locale = Some(locale);
        }
        // 恢复邀请临时密码，邀请页挂载时优先复用而不是重新生成覆盖。
        if let Some(password) = config
            .invite_temporary_password
            .clone()
            .filter(|value| !value.is_empty())
        {
            shared.lock().status.invite_temporary_password = Some(password);
        }
    }
    let wake = shared.lock().bootstrap_wake.clone();
    *EXTERNAL_SHUTDOWN_WAKE.lock() = Some(wake.clone());
    if EXTERNAL_SHUTDOWN_REQUESTED.load(Ordering::SeqCst) {
        wake.notify_one();
    }
    spawn_control_server(shared.clone(), wake.clone());
    info!("[ServiceRuntime] IPC control server started");
    spawn_auto_keep_coordinator(shared.clone());
    spawn_forwarder_diagnostics_monitor(shared.clone());
    info!("[ServiceRuntime] automatic tunnel keep coordinator started");
    web_admin::spawn_web_admin_server(shared.clone(), wake.clone(), startup_config.clone());
    info!(
        "[ServiceRuntime] web admin server scheduled on {}",
        web_admin::web_admin_addr_for_log(&startup_config)
    );

    let health_shared = shared.clone();
    let health_handler: HealthDisconnectHandler = Arc::new(
        move |peer_device_id, generation, event| {
            if matches!(&event, PassiveHealthEvent::HeartbeatSucceeded { .. }) {
                debug!(
                    "[ServiceRuntime] tunnel health event: peer_device_id={}, event={:?}",
                    peer_device_id, event
                );
            } else {
                info!(
                    "[ServiceRuntime] tunnel health event: peer_device_id={}, event={:?}",
                    peer_device_id, event
                );
            }
            if event == PassiveHealthEvent::Connected {
                {
                    let mut state = health_shared.lock();
                    state
                        .passive_health_connection_generations
                        .insert(peer_device_id, generation);
                    state
                        .passive_health_watchdog_generations
                        .remove(&peer_device_id);
                }
                record_wgvpn_health_success(&health_shared, peer_device_id, None, None);
                return;
            }
            let is_current = health_shared
                .lock()
                .passive_health_connection_generations
                .get(&peer_device_id)
                .copied()
                == Some(generation);
            if !is_current {
                debug!(
                "[ServiceRuntime] ignored stale health connection event: peer_device_id={}, generation={}, event={:?}",
                peer_device_id, generation, event
            );
                return;
            }
            match event {
                PassiveHealthEvent::Connected => {}
                PassiveHealthEvent::HeartbeatSucceeded { latency_ms } => {
                    record_wgvpn_health_success(&health_shared, peer_device_id, None, latency_ms)
                }
                PassiveHealthEvent::Disconnected {
                    reason: reason @ "remote_stop",
                } => {
                    cancel_passive_health_grace(&health_shared, peer_device_id);
                    cleanup_wgvpn_session_async(
                        health_shared.clone(),
                        peer_device_id,
                        reason,
                        CleanupGuard::None,
                    );
                }
                PassiveHealthEvent::Disconnected { reason } => {
                    mark_wgvpn_health_degraded(health_shared.clone(), peer_device_id, reason)
                }
            }
        },
    );
    let peer_validator = Arc::new(move |source_device_id: i64, peer_ip: std::net::IpAddr| {
        let peer_ip = peer_ip.to_string();
        let session = wgvpn_flow::snapshot_sessions()
            .into_iter()
            .find(|session| session.peer_device_id == source_device_id)
            .ok_or_else(|| "wgvpn session not found".to_string())?;
        if session.approval_pending {
            return Err("wgvpn session is still awaiting approval".to_string());
        }
        if session.peer_virtual_ip != peer_ip {
            return Err(format!(
                "expected peer virtual ip {}, received {}",
                session.peer_virtual_ip, peer_ip
            ));
        }
        Ok(())
    });
    let health_server = match spawn_health_server(health_handler, peer_validator).await {
        Ok(handle) => {
            let handle = Arc::new(handle);
            shared.lock().health_server_handle = Some(handle.clone());
            Some(handle)
        }
        Err(err) => {
            warn!("[ServiceRuntime] health server start failed: {}", err);
            return Err(err.context("Cannot reserve the tunnel health control listener"));
        }
    };
    let ws_client = ServiceWsClient::new();
    shared.lock().ws_client = Some(ws_client.clone());
    let (event_tx, mut event_rx) = mpsc::unbounded_channel::<WsEvent>();
    let mut device_status_tick = interval(Duration::from_secs(DEVICE_STATUS_POLL_SECS));
    let device_report_state = Arc::new(tokio::sync::Mutex::new((
        Option::<DeviceStatusReport>::None,
        Option::<Instant>::None,
    )));
    // 配置刷新、设备注册和状态上报可能同时读写 machine config；后台执行但仍串行化，
    // 既不阻塞 WS 事件分发，也避免多个维护任务互相覆盖配置。
    let maintenance_lock = Arc::new(tokio::sync::Mutex::new(()));
    let mut refresh_tick = interval(Duration::from_secs(60));
    let mut bootstrap_tick = interval(Duration::from_secs(60));

    if !EXTERNAL_SHUTDOWN_REQUESTED.load(Ordering::SeqCst) {
        let initial_session_gen = shared.lock().auth_session_generation;
        if let Err(err) =
            bootstrap_service(&shared, &ws_client, event_tx.clone(), initial_session_gen).await
        {
            info!("[ServiceRuntime] initial bootstrap failed: {}", err);
            handle_bootstrap_error(&shared, &ws_client, initial_session_gen, err).await;
        } else {
            info!("[ServiceRuntime] initial bootstrap succeeded");
        }
    }

    let mut notify_seq = 0u64;
    loop {
        if shared.lock().shutdown_requested || EXTERNAL_SHUTDOWN_REQUESTED.load(Ordering::SeqCst) {
            info!("[ServiceRuntime] shutdown requested");
            break;
        }

        tokio::select! {
            _ = bootstrap_tick.tick() => {
                spawn_bootstrap_maintenance(
                    shared.clone(), ws_client.clone(), event_tx.clone(), maintenance_lock.clone(), "tick"
                );
            }
            _ = wake.notified() => {
                if shared.lock().shutdown_requested || EXTERNAL_SHUTDOWN_REQUESTED.load(Ordering::SeqCst) {
                    continue;
                }
                debug!("[ServiceRuntime] wake received, running bootstrap");
                spawn_bootstrap_maintenance(
                    shared.clone(), ws_client.clone(), event_tx.clone(), maintenance_lock.clone(), "wake"
                );
            }
            _ = device_status_tick.tick() => {
                let report_shared = shared.clone();
                let report_state = device_report_state.clone();
                let report_lock = maintenance_lock.clone();
                tokio::spawn(async move {
                    let _maintenance_guard = report_lock.lock().await;
                    let session_gen = report_shared.lock().auth_session_generation;
                    let mut report_state = report_state.lock().await;
                    let (last_status, last_report_at) = &mut *report_state;
                    if let Err(err) = maybe_report_device_status(
                        &report_shared,
                        last_status,
                        last_report_at,
                    ).await {
                        if !is_stale_auth_session(&err)
                            && report_shared.lock().auth_session_generation == session_gen
                        {
                            warn!("[ServiceRuntime] device status report failed: {}", err);
                            set_last_error(&report_shared, err.to_string());
                        }
                    }
                });
            }
            _ = refresh_tick.tick() => {
                let refresh_shared = shared.clone();
                let refresh_wake = wake.clone();
                let refresh_lock = maintenance_lock.clone();
                tokio::spawn(async move {
                    let _maintenance_guard = refresh_lock.lock().await;
                    let session_gen = refresh_shared.lock().auth_session_generation;
                    if let Err(err) = maybe_refresh_auth(&refresh_shared, &refresh_wake).await {
                        if !is_stale_auth_session(&err)
                            && refresh_shared.lock().auth_session_generation == session_gen
                        {
                            warn!("[ServiceRuntime] auth refresh failed: {}", err);
                            set_last_error(&refresh_shared, err.to_string());
                        }
                    }
                });
            }
            maybe_event = event_rx.recv() => {
                if let Some(event) = maybe_event {
                    match event {
                        WsEvent::Connected => {
                            if handle_ws_connected(&shared, &ws_client).await {
                                info!("[ServiceRuntime] WebSocket connected");
                            }
                        }
                        WsEvent::SessionRevoked => {
                            let revoked_gen = {
                                let state = shared.lock();
                                (state.ws_auth_session_generation
                                    == Some(state.auth_session_generation))
                                .then_some(state.auth_session_generation)
                            };
                            if let Some(session_gen) = revoked_gen {
                                disconnect_ws_and_mark_disconnected(&shared, &ws_client).await;
                                if let Err(err) =
                                    invalidate_saved_session_for_generation(&shared, session_gen)
                                        .await
                                {
                                    error!("Failed to clear revoked session: {}", err);
                                }
                            }
                        }
                        WsEvent::Disconnected => {
                            info!("[ServiceRuntime] WebSocket disconnected");
                            if ws_client.is_connected().await { continue; }
                            crate::traversal::cancel_ws_sessions();
                            update_status(&shared, |s| {
                                s.ws_connected = false;
                            });
                            wake.notify_one();
                        }
                        WsEvent::P2PStart {
                            source_user_id,
                            source_username,
                            source_email,
                            source_device_id,
                            source_device_name,
                            source_device_alias,
                            source_public_ip,
                            punch_token,
                        } => {
                            info!(
                                "[ServiceRuntime] P2P start request: source_device_id={}",
                                source_device_id
                            );
                            let mut state = shared.lock();
                            let session_gen = state.auth_session_generation;
                            let p2p_shared = shared.clone();
                            let p2p_ws = ws_client.clone();
                            state.enqueue_peer_event(source_device_id, async move {
                                if let Err(err) = handle_p2p_start(
                                    &p2p_shared,
                                    &p2p_ws,
                                    session_gen,
                                    source_device_id,
                                    punch_token,
                                    PassivePeerInfo {
                                        source_user_id,
                                        source_username,
                                        source_email,
                                        source_device_name,
                                        source_device_alias,
                                        source_public_ip,
                                    },
                                )
                                .await
                                {
                                    if p2p_shared.lock().auth_session_generation == session_gen {
                                        info!("[ServiceRuntime] P2P start failed: {}", err);
                                        set_last_error(&p2p_shared, err.to_string());
                                    }
                                }
                            });
                        }
                        WsEvent::P2PNotify {
                            connection_id,
                            source_device_id,
                            message_id: _,
                            access_grant,
                            data,
                        } => {
                            notify_seq += 1;
                            let received_seq = notify_seq;
                            let notify_shared = shared.clone();
                            let notify_ws = ws_client.clone();
                            shared.lock().enqueue_peer_event(source_device_id, async move {
                                if let Err(err) = handle_p2p_notify(
                                    &notify_shared,
                                    &notify_ws,
                                    connection_id,
                                    source_device_id,
                                    access_grant,
                                    data,
                                    received_seq,
                                )
                                .await
                                {
                                    info!(peer = source_device_id, received_seq, "[ServiceRuntime] p2p_notify handling failed: {}", err);
                                    set_last_error(&notify_shared, err.to_string());
                                }
                            });
                        }
                        WsEvent::TempPasswordConsumed { device_id } => {
                            info!(
                                "[ServiceRuntime] temporary password consumed for device_id={}",
                                device_id
                            );
                            let session_gen = shared.lock().auth_session_generation;
                            let rotate_shared = shared.clone();
                            tokio::spawn(async move {
                                if let Err(err) = rotate_invite_temporary_password_for_generation(
                                    &rotate_shared,
                                    session_gen,
                                )
                                .await
                                {
                                    if !is_stale_auth_session(&err)
                                        && rotate_shared.lock().auth_session_generation
                                            == session_gen
                                    {
                                        info!(
                                            "[ServiceRuntime] rotate temporary password failed: {}",
                                            err
                                        );
                                        set_last_error(&rotate_shared, err.to_string());
                                    }
                                }
                            });
                        }
                        WsEvent::WOLRequest {
                            request_id,
                            macs,
                            target_ipv4,
                            prefix_len,
                        } => {
                            let client = ws_client.clone();
                            tokio::spawn(async move {
                                let result =
                                    crate::wol::send_magic_packets(&macs, &target_ipv4, prefix_len)
                                        .await;
                                let success = result.is_ok();
                                let code = if success {
                                    "sent".to_string()
                                } else {
                                    "send_failed".to_string()
                                };
                                let _ = client.send_wol_result(request_id, success, code).await;
                            });
                        }
                    }
                }
            }
        }
    }

    cancel_all_wgvpn_jobs(&shared).await;
    p2premote_punch::easyp2p::portmap::shutdown().await;
    if cfg!(any(windows, target_os = "macos")) {
        let punch_lib = load_machine_config()
            .ok()
            .filter(|cfg| !cfg.p2p_punch_path.is_empty())
            .map(|cfg| std::path::PathBuf::from(cfg.p2p_punch_path))
            .unwrap_or_else(crate::config::default_p2p_punch_path);
        if let Err(err) = gonc_ffi::stop_userspace_wg_engine(&punch_lib) {
            warn!(
                "[ServiceRuntime] userspace WG engine shutdown failed: {:#}",
                err
            );
        }
    }
    ws_client.disconnect().await;
    // 先释放 SharedRuntimeState 对 health_server_handle 的 Arc 引用，
    // 再尝试拿回唯一所有权调用 stop()。若 try_unwrap 失败（理论上不会，
    // 因为 shared 已不再被引用），则放弃显式停止——进程退出时 task 自然终止。
    shared.lock().health_server_handle = None;
    if let Some(handle) = health_server {
        match Arc::try_unwrap(handle) {
            Ok(handle) => handle.stop(),
            Err(_) => {
                debug!("[ServiceRuntime] health server handle still shared, skip explicit stop")
            }
        }
    }
    info!("[ServiceRuntime] stopped");
    Ok(())
}

fn spawn_bootstrap_maintenance(
    shared: Arc<Mutex<SharedRuntimeState>>,
    ws_client: ServiceWsClient,
    event_tx: mpsc::UnboundedSender<WsEvent>,
    maintenance_lock: Arc<tokio::sync::Mutex<()>>,
    reason: &'static str,
) {
    tokio::spawn(async move {
        let _maintenance_guard = maintenance_lock.lock().await;
        let session_gen = shared.lock().auth_session_generation;
        if let Err(err) = bootstrap_service(&shared, &ws_client, event_tx, session_gen).await {
            if !is_stale_auth_session(&err) {
                info!("[ServiceRuntime] bootstrap {} failed: {}", reason, err);
            }
            handle_bootstrap_error(&shared, &ws_client, session_gen, err).await;
        }
    });
}

/// 强制断开 WS 并立即清除 `status.ws_connected`（广播状态变化），
/// 避免 `ws_client.disconnect()` abort 消息循环且后续重连失败时残留 `ws_connected = true`。
pub(super) async fn disconnect_ws_and_mark_disconnected(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    ws_client: &ServiceWsClient,
) {
    ws_client.disconnect().await;
    let was_connected = {
        let mut state = shared.lock();
        state.ws_auth_session_generation = None;
        state.status.ws_connected
    };
    if was_connected {
        update_status(shared, |status| {
            status.ws_connected = false;
        });
    }
}

/// 仅当当前 WS 连接代次已通过 Pong 确认且与当前认证会话代次一致时，才将 `ws_connected` 置为 true。
pub(super) async fn handle_ws_connected(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    ws_client: &ServiceWsClient,
) -> bool {
    if !ws_client.is_current_generation_confirmed().await {
        return false;
    }
    let is_current_session = {
        let state = shared.lock();
        state.login_session_enabled
            && state.ws_auth_session_generation == Some(state.auth_session_generation)
    };
    if !is_current_session {
        return false;
    }
    update_status(shared, |s| {
        s.ws_connected = true;
        s.last_error = None;
    });
    true
}

pub fn request_shutdown() {
    EXTERNAL_SHUTDOWN_REQUESTED.store(true, Ordering::SeqCst);
    if let Some(wake) = EXTERNAL_SHUTDOWN_WAKE.lock().as_ref() {
        wake.notify_one();
    }
}

fn persistent_login_enabled(config: &crate::config::MachineConfig) -> bool {
    config.remember_me
        && config.auto_login
        && config.auth_token.is_some()
        && config.refresh_token.is_some()
}

async fn bootstrap_service(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    ws_client: &ServiceWsClient,
    event_tx: mpsc::UnboundedSender<WsEvent>,
    session_gen: u64,
) -> Result<()> {
    let mut config = load_machine_config()?;
    let reconnect_requested = shared.lock().reconnect_requested;

    let uuid_created = ensure_device_uuid(&mut config);
    let clone_result = detect_clone(&mut config);
    let config_changed = uuid_created
        || matches!(
            clone_result,
            CloneDetectionResult::BaselineCreated | CloneDetectionResult::CloneDetected
        );
    if config_changed {
        crate::config::update_machine_state(|state| {
            state.device_id = config.device_id;
            state.device_uuid = config.device_uuid.clone();
            state.device_fingerprint = config.device_fingerprint.clone();
            state.device_fingerprint_platform = config.device_fingerprint_platform.clone();
            state.device_fingerprint_version = config.device_fingerprint_version;
        })?;
    }
    match &clone_result {
        CloneDetectionResult::CloneDetected => {
            info!("[device-identity] desktop clone detected; device identity rebuilt");
            disconnect_ws_and_mark_disconnected(shared, ws_client).await;
            cancel_all_wgvpn_jobs(shared).await;
            update_status(shared, |status| {
                status.device_identity_rebuilt = true;
                status.device_identity_message = Some(localized_message(
                    status.locale.as_deref(),
                    "device_identity.cloned_rebuilt",
                    &[],
                ));
            });
        }
        CloneDetectionResult::BaselineCreated => {
            info!("[device-identity] desktop fingerprint baseline created");
        }
        CloneDetectionResult::Unavailable(error) => {
            info!("[device-identity] clone fingerprint unavailable: {}", error);
        }
        CloneDetectionResult::Unchanged | CloneDetectionResult::Unsupported => {}
    }

    // Token 始终需要持久化供当前 service 生命周期调用 API，但只有用户明确开启
    // “记住会话 + 自动登录”时，新的 service 进程才可据此恢复登录。
    if !shared.lock().login_session_enabled {
        disconnect_ws_and_mark_disconnected(shared, ws_client).await;
        if shared.lock().auth_session_generation != session_gen {
            return Ok(());
        }
        update_status(shared, |status| {
            status.logged_in = false;
            status.ws_connected = false;
            status.device_id = config.device_id;
            status.device_uuid = config.device_uuid.clone();
        });
        shared.lock().reconnect_requested = false;
        return Ok(());
    }

    if config.auth_token.is_none() || config.refresh_token.is_none() {
        disconnect_ws_and_mark_disconnected(shared, ws_client).await;
        if shared.lock().auth_session_generation != session_gen {
            return Ok(());
        }
        update_status(shared, |s| {
            s.logged_in = false;
            s.ws_connected = false;
            s.device_id = config.device_id;
            s.device_uuid = config.device_uuid.clone();
        });
        shared.lock().reconnect_requested = false;
        return Ok(());
    }

    if token_expires_soon(config.access_token_expires_at, 300) {
        let _ = refresh_with_config_checked(&mut config, || {
            shared.lock().auth_session_generation == session_gen
        })
        .await?;
    }

    if shared.lock().auth_session_generation != session_gen {
        return Ok(());
    }

    // Keep the account identity in process memory only. This is needed before
    // the authenticated WebSocket can deliver an inbound attempt so the
    // passive side can classify same-account versus cross-account requests.
    if shared.lock().current_user_id.is_none() {
        let profile = fetch_profile(&mut config).await?;
        let mut state = shared.lock();
        if state.auth_session_generation != session_gen {
            return Ok(());
        }
        state.current_user_id = Some(profile.user_id);
    }

    let mut current_device = None;
    if config.device_id.is_none() || config.device_uuid.is_none() {
        if shared.lock().device_registration_abandoned {
            // 注册已被服务端明确业务拒绝（如设备数超限）：不再周期重试，横幅状态
            // 已暴露给 UI。重新登录或 service 重启后才会再试。静默返回，
            // 避免每分钟刷一条 error 日志并重推 status。
            return Ok(());
        }
        match register_current_device_auto_checked(&mut config, || {
            shared.lock().auth_session_generation == session_gen
        })
        .await
        {
            Ok(device) => {
                if shared.lock().auth_session_generation != session_gen {
                    return Ok(());
                }
                current_device = Some(device);
                update_status(shared, |s| {
                    s.device_registration_error = None;
                });
            }
            Err(err) => {
                if is_stale_auth_session(&err)
                    || shared.lock().auth_session_generation != session_gen
                {
                    return Ok(());
                }
                let _ = record_device_registration_failure(shared, session_gen, &err);
                return Err(err);
            }
        }
    }

    if reconnect_requested || !ws_client.is_connected().await {
        disconnect_ws_and_mark_disconnected(shared, ws_client).await;
        {
            let mut state = shared.lock();
            if state.auth_session_generation != session_gen || !state.login_session_enabled {
                return Ok(());
            }
            state.ws_auth_session_generation = Some(session_gen);
        }
        if let Err(err) = ws_client
            .connect(
                &config.server_url,
                config.auth_token.as_deref().unwrap_or_default(),
                config.device_id.unwrap_or_default(),
                config.device_uuid.as_deref().unwrap_or_default(),
                event_tx,
            )
            .await
        {
            let mut state = shared.lock();
            if state.ws_auth_session_generation == Some(session_gen) {
                state.ws_auth_session_generation = None;
            }
            return Err(anyhow!("failed to connect service websocket: {}", err));
        }
        if shared.lock().auth_session_generation != session_gen
            || !shared.lock().login_session_enabled
        {
            disconnect_ws_and_mark_disconnected(shared, ws_client).await;
            return Ok(());
        }
        shared.lock().reconnect_requested = false;
    }

    if shared.lock().auth_session_generation != session_gen {
        return Ok(());
    }

    update_status(shared, |s| {
        s.logged_in = true;
        s.device_id = config.device_id;
        s.device_uuid = config.device_uuid.clone();
        if current_device.is_some() {
            s.public_ip = current_device
                .as_ref()
                .and_then(|device| device.public_ip.clone());
            s.public_ip_location = current_device
                .as_ref()
                .and_then(|device| device.public_ip_location.clone());
            s.current_device = current_device;
        }
    });
    Ok(())
}

async fn maybe_report_device_status(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    last_status: &mut Option<DeviceStatusReport>,
    last_report_at: &mut Option<Instant>,
) -> Result<()> {
    let (login_enabled, session_gen) = {
        let state = shared.lock();
        (state.login_session_enabled, state.auth_session_generation)
    };
    if !login_enabled {
        return Ok(());
    }
    let _report_guard = crate::device::lock_status_report().await;
    let mut config = load_machine_config()?;
    if config.auth_token.is_none() || config.device_id.is_none() {
        return Ok(());
    }
    let status = collect_device_status_report(&mut config).await?;
    {
        let state = shared.lock();
        if !state.login_session_enabled || state.auth_session_generation != session_gen {
            return Ok(());
        }
    }
    let status_changed = last_status.as_ref() != Some(&status);
    let fallback_due = last_report_at
        .map(|at| at.elapsed() >= Duration::from_secs(DEVICE_STATUS_REPORT_FALLBACK_SECS))
        .unwrap_or(true);
    if !status_changed && !fallback_due {
        return Ok(());
    }
    send_device_status_report(&mut config, &status).await?;
    if shared.lock().auth_session_generation != session_gen {
        return Ok(());
    }
    *last_status = Some(status);
    *last_report_at = Some(Instant::now());
    update_status(shared, |s| {
        s.last_heartbeat_at = Some(now_ts());
    });
    Ok(())
}

async fn refresh_network_info(shared: &Arc<Mutex<SharedRuntimeState>>) -> Result<Option<String>> {
    let mut config = load_machine_config()?;
    let public_network = crate::device::refresh_public_network_info(&mut config, true).await;
    let public_ip = (!public_network.ip.is_empty()).then(|| public_network.ip.clone());
    let public_ip_location =
        (!public_network.location.is_empty()).then(|| public_network.location.clone());
    if shared.lock().login_session_enabled
        && config.auth_token.is_some()
        && config.device_id.is_some()
    {
        // 状态上报是尽力而为，并复用全局串行上报通道重新读取最新配置，
        // 避免公网探测期间目录被修改后旧快照覆盖服务端状态。
        if let Err(err) = crate::device::report_latest_device_status_serialized().await {
            warn!("[ServiceRuntime] device status report failed: {}", err);
        }
    }
    update_status(shared, |s| {
        s.public_ip = public_ip.clone();
        s.public_ip_location = public_ip_location.clone();
        if let Some(device) = &mut s.current_device {
            device.public_ip = public_ip.clone();
            device.public_ip_location = public_ip_location.clone();
        }
    });
    Ok(public_ip)
}

async fn maybe_refresh_auth(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    wake: &Arc<Notify>,
) -> Result<()> {
    let (login_enabled, session_gen) = {
        let state = shared.lock();
        (state.login_session_enabled, state.auth_session_generation)
    };
    if !login_enabled {
        return Ok(());
    }
    let mut config = load_machine_config()?;
    if config.refresh_token.is_none() {
        return Ok(());
    }
    if token_expires_soon(config.access_token_expires_at, 600) {
        match refresh_with_config_checked(&mut config, || {
            shared.lock().auth_session_generation == session_gen
        })
        .await
        {
            Ok(_) => {
                let mut state = shared.lock();
                if state.auth_session_generation == session_gen && state.login_session_enabled {
                    state.reconnect_requested = true;
                    drop(state);
                    wake.notify_one();
                }
            }
            Err(err) if is_stale_auth_session(&err) => return Ok(()),
            Err(err) => return Err(err),
        }
    }
    Ok(())
}

fn set_last_error(shared: &Arc<Mutex<SharedRuntimeState>>, error: String) {
    error!("[ServiceRuntime] {}", error);
    update_status(shared, |s| {
        s.last_error = Some(error);
    });
}

fn contains_standalone_http_code(text: &str, code: &str) -> bool {
    let bytes = text.as_bytes();
    let code_bytes = code.as_bytes();
    if code_bytes.is_empty() || bytes.len() < code_bytes.len() {
        return false;
    }
    for start in 0..=(bytes.len() - code_bytes.len()) {
        if &bytes[start..start + code_bytes.len()] != code_bytes {
            continue;
        }
        let left_ok = start == 0 || !bytes[start - 1].is_ascii_digit();
        let right_idx = start + code_bytes.len();
        let right_ok = right_idx == bytes.len() || !bytes[right_idx].is_ascii_digit();
        if left_ok && right_ok {
            return true;
        }
    }
    false
}

fn is_auth_session_error(error: &anyhow::Error) -> bool {
    if is_stale_auth_session(error) {
        return false;
    }
    if is_invalid_saved_session(error) {
        return true;
    }
    let error = error.to_string().to_ascii_lowercase();
    if contains_standalone_http_code(&error, "401") {
        return true;
    }
    [
        "unauthorized",
        "invalid token",
        "expired token",
        "token expired",
        "token revoked",
        "session revoked",
        "device revoked",
        "invalid credentials",
        "无效或已过期的令牌",
        "令牌已过期",
        "会话已失效",
        "会话已被吊销",
        "设备已被吊销",
        "用户名或密码错误",
    ]
    .iter()
    .any(|needle| error.contains(needle))
}

pub(super) fn record_device_registration_failure(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    expected_generation: u64,
    err: &anyhow::Error,
) -> bool {
    if shared.lock().auth_session_generation != expected_generation {
        return false;
    }
    if is_permanent_device_registration_rejection(err) {
        update_status(shared, |s| {
            s.device_registration_error = Some(err.to_string());
        });
        let mut state = shared.lock();
        if state.auth_session_generation == expected_generation {
            state.device_registration_abandoned = true;
        }
        true
    } else {
        false
    }
}

/// 切换 server_url 时先清理旧服务器的持久化凭据、WS 连接与内存会话态（保留 device_uuid），
/// 防止将旧服务器令牌与 device_id 发送给新服务器。
pub(super) async fn clear_session_for_server_url_change(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    new_config: &crate::config::MachineConfig,
) -> Result<()> {
    crate::traversal::cancel_ws_sessions();
    cancel_all_active_tunnel_jobs(shared);
    cancel_all_wgvpn_jobs(shared).await;
    let ws_client = shared.lock().ws_client.clone();
    if let Some(ws_client) = ws_client {
        disconnect_ws_and_mark_disconnected(shared, &ws_client).await;
    }
    crate::config::clear_persisted_credentials_and_commit(|| {
        let mut state = shared.lock();
        state.bump_auth_session_generation();
        reset_session_memory_state_locked(&mut state, false);
        state.apply_connection_config(new_config);
    })?;
    update_status(shared, |s| {
        s.logged_in = false;
        s.ws_connected = false;
        s.device_id = None;
        s.current_device = None;
        s.last_error = None;
        s.device_registration_error = None;
    });
    Ok(())
}

pub(super) fn reset_session_memory_state_locked(
    state: &mut SharedRuntimeState,
    reconnect_requested: bool,
) {
    state.current_user_id = None;
    state.login_session_enabled = false;
    state.ws_auth_session_generation = None;
    state.reconnect_requested = reconnect_requested;
    state.device_registration_abandoned = false;
    state.active_tunnel_job_cancels.clear();
    state.wgvpn_job_cancels.clear();
    state.wgvpn_health_runtime.clear();
    state.passive_p2p_attempts.clear();
    state.passive_peer_infos.clear();
    state.pending_inbound_approval = None;
    state.p2p_attempt_waiters.clear();
    state.status.active_tunnel_jobs.clear();
    state.status.tunnel_lifecycles.clear();
    state.status.wgvpn_jobs.clear();
    state.status.wgvpn_sessions.clear();
    state.status.pending_inbound_approvals.clear();
    clear_auto_keep_runtime_state(state);
}

pub(super) async fn invalidate_saved_session_for_generation(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    expected_generation: u64,
) -> Result<bool> {
    if shared.lock().auth_session_generation != expected_generation {
        return Ok(false);
    }
    crate::traversal::cancel_ws_sessions();
    cancel_all_active_tunnel_jobs(shared);
    cancel_all_wgvpn_jobs(shared).await;
    let (applied, cleared) = crate::config::clear_persisted_credentials_guarded(
        || shared.lock().auth_session_generation == expected_generation,
        || {
            let mut state = shared.lock();
            state.bump_auth_session_generation();
            reset_session_memory_state_locked(&mut state, false);
        },
    );
    if !applied {
        return Ok(false);
    }
    update_status(shared, |status| {
        status.logged_in = false;
        status.ws_connected = false;
        status.device_id = None;
        status.current_device = None;
        status.device_registration_error = None;
        status.last_error = Some(localized_message(
            status.locale.as_deref(),
            "auth.token_expired",
            &[],
        ));
    });
    cleared.map(|()| true)
}

#[allow(dead_code)]
async fn invalidate_saved_session(shared: &Arc<Mutex<SharedRuntimeState>>) -> Result<()> {
    let current_gen = shared.lock().auth_session_generation;
    let _ = invalidate_saved_session_for_generation(shared, current_gen).await?;
    Ok(())
}

async fn handle_bootstrap_error(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    ws_client: &ServiceWsClient,
    expected_generation: u64,
    err: anyhow::Error,
) {
    if is_stale_auth_session(&err) || shared.lock().auth_session_generation != expected_generation {
        return;
    }
    if !is_auth_session_error(&err) {
        set_last_error(shared, err.to_string());
        return;
    }

    warn!("[ServiceRuntime] saved session is no longer valid; signing out");
    disconnect_ws_and_mark_disconnected(shared, ws_client).await;
    match invalidate_saved_session_for_generation(shared, expected_generation).await {
        Ok(_) => {}
        Err(clear_err) => error!(
            "[ServiceRuntime] failed to clear invalid saved credentials: {}",
            clear_err
        ),
    }
}

fn token_expires_soon(expires_at: Option<i64>, threshold_secs: i64) -> bool {
    match expires_at {
        Some(expires_at) => expires_at <= now_ts() + threshold_secs,
        None => true,
    }
}

fn now_ts() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or_default()
}

pub(super) fn refresh_pending_inbound_approvals(shared: &Arc<Mutex<SharedRuntimeState>>) {
    let pending = {
        let state = shared.lock();
        state
            .pending_inbound_approval
            .as_ref()
            .map(|item| vec![item.status.clone()])
            .unwrap_or_default()
    };
    update_status(shared, |status| {
        status.pending_inbound_approvals = pending;
    });
}

// ---- IPC 控制服务器 ----

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn peer_events_preserve_result_close_order_without_blocking_other_peers() {
        let mut state = SharedRuntimeState::default();
        let (release, gate) = oneshot::channel();
        let (tx, mut rx) = mpsc::unbounded_channel();
        let result = tx.clone();
        state.enqueue_peer_event(1, async move {
            gate.await.unwrap();
            result.send("result").unwrap();
        });
        let close = tx.clone();
        state.enqueue_peer_event(1, async move {
            close.send("close").unwrap();
        });
        state.enqueue_peer_event(2, async move {
            tx.send("other peer").unwrap();
        });
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            assert_eq!(rx.recv().await, Some("other peer"));
            release.send(()).unwrap();
            assert_eq!(rx.recv().await, Some("result"));
            assert_eq!(rx.recv().await, Some("close"));
        })
        .await
        .unwrap();
    }

    #[test]
    fn passive_tunnel_popup_uses_runtime_username_or_explicit_unknown_user() {
        let (title, body) =
            tunnel_jobs::passive_tunnel_popup_text(Some("zh-CN"), "alice", "笔记本上虚拟机60");
        assert_eq!(title, "远程设备已连接");
        assert_eq!(body, "用户 alice 已使用设备 笔记本上虚拟机60 连接到本机。");

        let (_, unknown_body) =
            tunnel_jobs::passive_tunnel_popup_text(Some("zh-CN"), "", "设备 #42");
        assert_eq!(unknown_body, "未知用户已使用设备 设备 #42 连接到本机。");

        let (english_title, english_body) =
            tunnel_jobs::passive_tunnel_popup_text(Some("en"), "alice", "Laptop");
        assert_eq!(english_title, "Remote device connected");
        assert_eq!(
            english_body,
            "User alice connected to this device using Laptop."
        );
    }

    #[test]
    fn attempt_start_carries_source_device_identity_to_passive_peer() {
        let message = P2PAttemptMessage::AttemptStart {
            protocol_version: 1,
            error_contract_version: crate::error::CONTRACT_VERSION,
            client_job_id: "job-1".to_string(),
            attempt_id: "attempt-1".to_string(),
            attempt: 1,
            max_attempts: 30,
            punch_token: "token".to_string(),
            source_user_id: 7,
            source_username: "alice".to_string(),
            source_email: "alice@example.com".to_string(),
            source_device_name: "Living Room PC".to_string(),
            source_device_alias: "客厅电脑".to_string(),
            traversal_negotiation: None,
            signal_transport: None,
        };

        let encoded = serde_json::to_string(&message).expect("serialize attempt start");
        let decoded: P2PAttemptMessage =
            serde_json::from_str(&encoded).expect("deserialize attempt start");
        assert!(encoded.contains("\"error_contract_version\":1"));

        match decoded {
            P2PAttemptMessage::AttemptStart {
                source_device_name,
                source_device_alias,
                ..
            } => {
                assert_eq!(source_device_name, "Living Room PC");
                assert_eq!(source_device_alias, "客厅电脑");
            }
            _ => panic!("expected attempt_start"),
        }
    }

    #[test]
    fn compatibility_legacy_failure_matrix_preserves_identity_message_and_retry_policy() {
        let cases = [
            ("hole_punch_wait_timeout", "traversal.execution.exhausted"),
            ("punch_exhausted", "traversal.execution.exhausted"),
            ("traversal_signal_timeout", "traversal.execution.exhausted"),
            ("peer_prepare_timeout", "connection.peer_prepare.timeout"),
            ("peer_offline", "connection.peer_prepare.offline"),
            ("peer_cancelled", "connection.execution.peer_cancelled"),
            ("user_cancelled", "connection.execution.user_cancelled"),
            (
                "invalid_lan_cidr",
                "connection.route_validation.invalid_cidr",
            ),
            ("config_load_failed", "runtime.config.load_failed"),
            ("wireguard_config_failed", "wireguard.configure.failed"),
            ("wireguard_handshake_failed", "wireguard.handshake.failed"),
            ("approval_denied", "connection.approval.denied"),
            ("approval_timeout", "connection.approval.timeout"),
            (
                "approval_request_missing",
                "connection.approval.request_missing",
            ),
            ("approval_busy", "connection.approval.busy"),
            ("passive_start_failed", "runtime.execution.unclassified"),
            ("internal_error", "runtime.execution.unclassified"),
            ("unknown_old_error", "runtime.execution.unclassified"),
            ("", "runtime.execution.unclassified"),
        ];
        // Decode an actual attempt envelope, not just the standalone error type.
        for (legacy, expected) in cases {
            for message in [
                "old peer failed",
                "旧端失败",
                "unrelated timeout cancel text",
                "",
            ] {
                let wire = serde_json::json!({
                    "type": "attempt_failed", "protocol_version": 1,
                    "attempt_id": "legacy-attempt", "stage": "passive_start",
                    "error": {"code": legacy, "message": message,
                              "message_key": "old.key", "message_params": {"n": 1}}
                });
                let P2PAttemptMessage::AttemptFailed {
                    error, attempt_id, ..
                } = serde_json::from_value(wire).unwrap()
                else {
                    panic!("expected failure")
                };
                assert_eq!(attempt_id, "legacy-attempt");
                assert_eq!(error.code, expected, "legacy={legacy}");
                assert_eq!(error.message, message);
                let business = AppError::from_wire(&error.code, error.message.clone());
                assert_eq!(business.code().as_str(), expected);
                assert_eq!(
                    retry_attempt(&business.code()),
                    matches!(
                        expected,
                        "traversal.execution.exhausted"
                            | "connection.peer_prepare.timeout"
                            | "wireguard.handshake.failed"
                    )
                );
                let encoded = serde_json::to_value(&error).unwrap();
                #[derive(Deserialize)]
                struct OldError {
                    code: String,
                    message: String,
                }
                let old: OldError = serde_json::from_value(encoded.clone()).unwrap();
                let expected_legacy = match legacy {
                    "punch_exhausted" | "traversal_signal_timeout" => "hole_punch_wait_timeout",
                    "passive_start_failed" | "unknown_old_error" | "" => "internal_error",
                    other => other,
                };
                assert_eq!(old.code, expected_legacy, "legacy={legacy}");
                assert_eq!(old.message, message);
                let decoded: P2PAttemptErrorPayload = serde_json::from_value(encoded).unwrap();
                assert_eq!(decoded.code, expected);
            }
        }
        // Additional serializer arms and fallback for future codes.
        for (canonical, legacy) in [
            ("wireguard.handshake.timeout", "wireguard_handshake_failed"),
            ("future.stage.failure", "internal_error"),
        ] {
            let wire =
                serde_json::to_value(P2PAttemptErrorPayload::new(canonical, "detail")).unwrap();
            assert_eq!(wire["code"], legacy);
            assert_eq!(wire["error_code"], canonical);
        }
    }

    #[test]
    fn compatibility_start_and_ready_version_matrix() {
        for kind in ["attempt_start", "attempt_ready"] {
            let base = serde_json::json!({
                "type": kind, "protocol_version": 1, "attempt_id": "a",
                "client_job_id": "j", "attempt": 1, "max_attempts": 3,
                "punch_token": "token", "stage": "ready", "rdp_enabled": false, "rdp_port": 3389
            });
            for version in [None, Some(0), Some(1), Some(2), Some(255)] {
                let mut wire = base.clone();
                if let Some(version) = version {
                    wire["error_contract_version"] = version.into();
                }
                let decoded: P2PAttemptMessage = serde_json::from_value(wire).unwrap();
                let version = match decoded {
                    P2PAttemptMessage::AttemptStart {
                        error_contract_version,
                        ..
                    }
                    | P2PAttemptMessage::AttemptReady {
                        error_contract_version,
                        ..
                    } => error_contract_version,
                    _ => panic!("wrong message"),
                };
                assert_eq!(
                    crate::error::require_contract(version).is_ok(),
                    version == crate::error::CONTRACT_VERSION
                );
            }
            for invalid in [
                serde_json::json!(null),
                serde_json::json!("1"),
                serde_json::json!(true),
                serde_json::json!(-1),
                serde_json::json!(256),
                serde_json::json!(1.5),
            ] {
                let mut wire = base.clone();
                wire["error_contract_version"] = invalid;
                assert!(serde_json::from_value::<P2PAttemptMessage>(wire).is_err());
            }
        }
    }

    #[test]
    fn compatibility_failure_payload_validation_matrix() {
        for invalid in [
            serde_json::json!({}),
            serde_json::json!({"message": "missing code"}),
            serde_json::json!({"code": "peer_offline"}),
            serde_json::json!({"code": 7, "message": "bad type"}),
            serde_json::json!({"error_code": 7, "message": "bad type"}),
            serde_json::json!({"error_code": "", "code": "peer_offline", "message": "no fallback"}),
            serde_json::json!({"error_code": "INVALID", "code": "peer_offline", "message": "no fallback"}),
            serde_json::json!({"error_code": "a.b", "message": "invalid format"}),
        ] {
            assert!(
                serde_json::from_value::<P2PAttemptErrorPayload>(invalid.clone()).is_err(),
                "{invalid}"
            );
        }
        let wire = serde_json::json!({"error_code": "future.stage.failure", "code": "peer_offline", "message": "detail"});
        let decoded: P2PAttemptErrorPayload = serde_json::from_value(wire).unwrap();
        assert_eq!(decoded.code, "future.stage.failure");
    }

    #[test]
    fn transitional_error_payload_supports_both_peer_generations() {
        let legacy: P2PAttemptErrorPayload = serde_json::from_str(
            r#"{"code":"hole_punch_wait_timeout","message":"old peer failed"}"#,
        )
        .unwrap();
        assert_eq!(legacy.code, "traversal.execution.exhausted");
        let wire = serde_json::to_value(&legacy).unwrap();
        assert_eq!(wire["code"], "hole_punch_wait_timeout");
        assert_eq!(wire["error_code"], "traversal.execution.exhausted");
        let decoded: P2PAttemptErrorPayload = serde_json::from_value(wire).unwrap();
        assert_eq!(decoded.code, legacy.code);
        let future: P2PAttemptErrorPayload = serde_json::from_str(
            r#"{"error_code":"future.stage.failure","code":"internal_error","message":"future"}"#,
        )
        .unwrap();
        assert_eq!(future.code, "future.stage.failure");
        assert!(serde_json::from_str::<P2PAttemptErrorPayload>(
            r#"{"error_code":"invalid","code":"internal_error","message":"bad"}"#,
        )
        .is_err());
    }

    #[test]
    fn missing_contract_is_rejected_and_explicit_null_transport_is_invalid() {
        let legacy = r#"{"type":"attempt_ready","protocol_version":1,"attempt_id":"a","stage":"ready","rdp_enabled":false,"rdp_port":3389}"#;
        let P2PAttemptMessage::AttemptReady {
            error_contract_version,
            ..
        } = serde_json::from_str::<P2PAttemptMessage>(legacy).unwrap()
        else {
            panic!("expected ready")
        };
        assert_eq!(error_contract_version, 0);
        assert!(crate::error::require_contract(error_contract_version).is_err());
        assert!(crate::error::require_contract(1).is_ok());
        assert!(crate::error::require_contract(2).is_err());
        let explicit = legacy.trim_end_matches('}').to_owned() + ",\"signal_transport\":null}";
        assert!(serde_json::from_str::<P2PAttemptMessage>(&explicit).is_err());
    }

    #[test]
    fn native_signal_dispatch_uses_flat_wire_frame() {
        let json = r#"{"type":"punch_signal","version":1,"attempt_id":"a","call_id":"network/1","channel":"addresses","step":0,"message_id":"m","packet":{"nonce":"n","data":"d"}}"#;
        assert!(
            matches!(serde_json::from_str::<P2PAttemptMessage>(json).unwrap(), P2PAttemptMessage::PunchSignal { frame } if frame.call_id == "network/1" && frame.channel == "addresses")
        );
    }

    #[test]
    fn p2p_attempt_error_includes_transitional_legacy_code() {
        let error = P2PAttemptErrorPayload::new(
            "wireguard.handshake.failed",
            "wireguard handshake timeout",
        );
        let json = serde_json::to_value(&error).unwrap();
        assert_eq!(json.as_object().unwrap().len(), 3);
        assert_eq!(json["code"], "wireguard_handshake_failed");
        assert_eq!(json["error_code"], "wireguard.handshake.failed");
        assert_eq!(
            error.localized_message(Some("en")),
            "WireGuard handshake failed: wireguard handshake timeout"
        );
    }
    #[test]
    fn p2p_attempt_error_preserves_unknown_new_codes_and_classifies_unknown_legacy() {
        let error: P2PAttemptErrorPayload = serde_json::from_str(
            r#"{"error_code":"future.exchange.failed","message":"future message"}"#,
        )
        .unwrap();
        assert_eq!(error.code, "future.exchange.failed");
        assert_eq!(error.localized_message(Some("en")), "future message");
        let legacy = serde_json::from_str::<P2PAttemptErrorPayload>(
            r#"{"code":"old_error","message":"old"}"#,
        )
        .unwrap();
        assert_eq!(legacy.code, "runtime.execution.unclassified");
        assert_eq!(legacy.message, "old");
    }

    #[test]
    fn relocalize_runtime_status_updates_existing_job_messages() {
        let mut status = RuntimeStatus {
            locale: Some("zh-CN".to_string()),
            active_tunnel_jobs: vec![TunnelJobStatus {
                error_code: crate::error::ErrorCode::TraversalPunchTimeout
                    .as_str()
                    .to_owned(),
                is_active: true,
                tcp_retry_recommended: false,
                symmetric_nat_help_recommended: false,
                network_help_available: false,
                port_collision: false,
                peer_device_id: 29,
                peer_device_uuid: "peer-29".to_string(),
                state: TunnelJobState::Waiting,
                attempt: 2,
                max_attempts: ACTIVE_TUNNEL_JOB_MAX_ATTEMPTS,
                message: "本次建立失败：等待打洞响应超时；60 秒后自动重试".to_string(),
                result: None,
                updated_at: 1,
            }],
            tunnel_lifecycles: vec![TunnelLifecycleStatus {
                peer_device_id: 29,
                source_user_id: 0,
                source_username: String::new(),
                source_email: String::new(),
                peer_device_name: String::new(),
                peer_device_alias: String::new(),
                peer_public_ip: String::new(),
                role: TunnelLifecycleRole::Active,
                state: TunnelLifecycleState::Connecting,
                attempt: 2,
                max_attempts: ACTIVE_TUNNEL_JOB_MAX_ATTEMPTS,
                stage: Some("retry_wait".to_string()),
                virtual_ip: None,
                peer_virtual_ip: None,
                last_result: TunnelLastResult::None,
                error_code: Some("traversal.punch.timeout".to_string()),
                message: Some("本次建立失败：等待打洞响应超时；60 秒后自动重试".to_string()),
                health_failures: 0,
                health_grace_deadline: None,
                connected_at: None,
                updated_at: 1,
            }],
            ..RuntimeStatus::default()
        };

        status.locale = Some("en".to_string());
        relocalize_runtime_status(&mut status);

        assert_eq!(
            status.active_tunnel_jobs[0].message,
            "Establishment failed: A direct connection could not be established this time; retrying in 60s"
        );
        assert_eq!(
            status.tunnel_lifecycles[0].message.as_deref(),
            Some(
                "Establishment failed: A direct connection could not be established this time; retrying in 60s"
            )
        );
    }

    #[test]
    fn lan_cidrs_for_config_are_normalized_and_deduped() {
        let cidrs = normalize_lan_cidrs_for_config(vec![
            "192.0.2.181/24".to_string(),
            "192.0.2.0/24".to_string(),
            "192.0.2.130/32".to_string(),
        ])
        .unwrap();

        assert_eq!(cidrs, vec!["192.0.2.0/24", "192.0.2.130/32"]);
    }

    #[test]
    fn stale_wgvpn_generation_cannot_overwrite_or_remove_current_job() {
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let (cancel_tx, _cancel_rx) = watch::channel(false);
        shared.lock().wgvpn_job_cancels.insert(
            29,
            WgvpnJobControl {
                generation: 2,
                cancel_tx,
            },
        );

        let stale_status = TunnelJobStatus {
            error_code: String::new(),
            peer_device_id: 29,
            peer_device_uuid: String::new(),
            is_active: false,
            state: TunnelJobState::Running,
            attempt: 1,
            max_attempts: WGVPN_JOB_MAX_ATTEMPTS,
            message: "stale token".to_string(),
            result: None,
            tcp_retry_recommended: false,
            symmetric_nat_help_recommended: false,
            network_help_available: false,
            port_collision: false,
            updated_at: 1,
        };
        assert!(!update_wgvpn_job_status(&shared, stale_status, Some(1)));
        remove_wgvpn_job_if_current(&shared, 29, 1);

        let state = shared.lock();
        assert!(state.status.wgvpn_jobs.is_empty());
        assert_eq!(state.wgvpn_job_cancels.get(&29).unwrap().generation, 2);
    }

    #[test]
    fn stale_health_monitor_event_cannot_change_current_session() {
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let (stop_tx, _stop_rx) = watch::channel(false);
        let (speed_tx, _speed_rx) = mpsc::unbounded_channel();
        shared.lock().wgvpn_health_controls.insert(
            29,
            WgvpnHealthControl {
                generation: 2,
                stop_tx,
                speed_tx,
                speed_test_busy: Arc::new(AtomicBool::new(false)),
            },
        );

        record_wgvpn_health_failure(shared.clone(), 29, Some(1));
        assert!(!shared.lock().wgvpn_health_runtime.contains_key(&29));

        record_wgvpn_health_failure(shared.clone(), 29, Some(2));
        assert_eq!(
            shared
                .lock()
                .wgvpn_health_runtime
                .get(&29)
                .unwrap()
                .consecutive_failures,
            1
        );
    }

    #[tokio::test]
    async fn health_reconnect_cancels_cleanup_grace() {
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        mark_wgvpn_health_degraded(shared.clone(), 29, "peer_disconnected");
        assert!(shared
            .lock()
            .passive_health_grace_controls
            .contains_key(&29));
        record_wgvpn_health_success(&shared, 29, None, Some(12));
        let state = shared.lock();
        assert!(!state.passive_health_grace_controls.contains_key(&29));
        let health = &state.wgvpn_health_runtime[&29];
        assert_eq!(health.state, WgvpnHealthState::Connected);
        assert_eq!(health.consecutive_failures, 0);
        assert_eq!(health.grace_deadline, None);
        assert_eq!(health.latency_ms, Some(12));
    }

    #[tokio::test]
    async fn health_enters_degraded_after_twelve_failures() {
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        record_wgvpn_health_success(&shared, 29, None, Some(42));
        assert_eq!(shared.lock().wgvpn_health_runtime[&29].latency_ms, Some(42));

        for _ in 0..(WGVPN_HEALTH_FAILURE_THRESHOLD - 1) {
            record_wgvpn_health_failure(shared.clone(), 29, None);
        }
        assert_eq!(
            shared.lock().wgvpn_health_runtime[&29].state,
            WgvpnHealthState::Connected
        );

        record_wgvpn_health_failure(shared.clone(), 29, None);
        let state = shared.lock();
        let health = &state.wgvpn_health_runtime[&29];
        assert_eq!(health.state, WgvpnHealthState::Degraded);
        assert_eq!(health.consecutive_failures, WGVPN_HEALTH_FAILURE_THRESHOLD);
        assert_eq!(health.latency_ms, None);
        assert!(health.grace_deadline.is_some());
    }

    #[test]
    fn recovered_session_cannot_be_claimed_by_expired_grace_task() {
        let mut state = SharedRuntimeState::default();
        let (cancel_tx, _cancel_rx) = watch::channel(false);
        state.passive_health_grace_controls.insert(
            29,
            PassiveHealthGraceControl {
                generation: 7,
                cancel_tx,
            },
        );
        state
            .wgvpn_health_runtime
            .insert(29, WgvpnHealthRuntime::default());

        assert!(!claim_wgvpn_cleanup_locked(
            &mut state,
            29,
            CleanupGuard::Grace(7)
        ));
        assert!(state.wgvpn_health_runtime.contains_key(&29));
    }

    #[test]
    fn websocket_auth_failures_are_narrowed_and_ignore_http_403() {
        // P2-08: 网关/代理/WAF 返回的 HTTP 403 / forbidden 不应触发强制登出清凭据
        assert!(!is_auth_session_error(&anyhow::anyhow!(
            "failed to connect service websocket: HTTP error: 403 Forbidden"
        )));
        assert!(!is_auth_session_error(&anyhow::anyhow!("403 Forbidden")));
        assert!(!is_auth_session_error(&anyhow::anyhow!(
            "cloudflare waf forbidden"
        )));
        assert!(!is_auth_session_error(&anyhow::anyhow!(
            "port 4010 connection refused"
        )));
        // 明确认证失效错误（401 / InvalidSavedSession / token 失效 / 会话吊销）仍触发清理
        assert!(is_auth_session_error(&anyhow::anyhow!(
            "failed to connect service websocket: HTTP error: 401 Unauthorized"
        )));
        assert!(is_auth_session_error(&anyhow::anyhow!("401 Unauthorized")));
        assert!(is_auth_session_error(&anyhow::anyhow!("expired token")));
        assert!(is_auth_session_error(&anyhow::anyhow!("session revoked")));
        assert!(is_auth_session_error(&anyhow::anyhow!(
            crate::auth::InvalidSavedSession {
                code: 1004,
                message: "invalid token".to_string(),
            }
        )));
        assert!(!is_auth_session_error(&anyhow::anyhow!(StaleAuthSession)));
        assert!(!is_auth_session_error(&anyhow::anyhow!(
            "connection reset by peer"
        )));
        assert!(!is_auth_session_error(&anyhow::anyhow!(
            "operation timed out"
        )));
    }

    #[tokio::test]
    async fn stale_invalidation_and_bootstrap_error_do_not_clear_newer_login_session() {
        // P1-09: 旧代次的会话失效或刷新失败在换号/重新登录后返回，不得清掉新会话。
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let ws_client = ServiceWsClient::new();
        let old_gen = {
            let mut state = shared.lock();
            state.current_user_id = Some(100);
            state.login_session_enabled = true;
            state.status.logged_in = true;
            state.status.device_id = Some(10);
            state.auth_session_generation
        };

        // 模拟登出并重新登录为新用户（代次递增）
        {
            let mut state = shared.lock();
            state.bump_auth_session_generation();
            state.current_user_id = Some(200);
            state.login_session_enabled = true;
            state.status.logged_in = true;
            state.status.device_id = Some(20);
            state.status.last_error = None;
        }

        let applied = invalidate_saved_session_for_generation(&shared, old_gen)
            .await
            .unwrap();
        assert!(!applied);

        handle_bootstrap_error(
            &shared,
            &ws_client,
            old_gen,
            anyhow::anyhow!(crate::auth::InvalidSavedSession {
                code: 401,
                message: "old token expired".to_string(),
            }),
        )
        .await;

        let state = shared.lock();
        assert_eq!(state.current_user_id, Some(200));
        assert!(state.login_session_enabled);
        assert!(state.status.logged_in);
        assert_eq!(state.status.device_id, Some(20));
        assert!(state.status.last_error.is_none());
    }

    #[tokio::test]
    async fn background_report_and_refresh_skip_when_login_session_disabled() {
        // P1-10: 关闭自动登录（login_session_enabled = false）时，后台周期上报与续期必须直接跳过。
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        assert!(!shared.lock().login_session_enabled);

        let mut last_status = None;
        let mut last_report_at = None;
        maybe_report_device_status(&shared, &mut last_status, &mut last_report_at)
            .await
            .unwrap();
        assert!(last_status.is_none());
        assert!(last_report_at.is_none());
        assert!(shared.lock().status.last_heartbeat_at.is_none());

        let wake = Arc::new(Notify::new());
        maybe_refresh_auth(&shared, &wake).await.unwrap();
        assert!(!shared.lock().reconnect_requested);
    }

    #[test]
    fn transient_device_registration_failure_preserves_periodic_retry() {
        // P1-11: 临时故障（超时、5xx、连接失败）不得设置 device_registration_abandoned；
        // 仅明确业务拒绝（DeviceRegistrationRejected）置放弃标志。
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let session_gen = shared.lock().auth_session_generation;

        let transient = anyhow::anyhow!("register device transient http error: 503 Service Unavailable");
        assert!(!record_device_registration_failure(&shared, session_gen, &transient));
        assert!(!shared.lock().device_registration_abandoned);
        assert!(shared.lock().status.device_registration_error.is_none());

        let permanent = anyhow::anyhow!(crate::device::DeviceRegistrationRejected {
            http_status: 400,
            api_code: 2051,
            message: "device limit reached".to_string(),
        });
        assert!(record_device_registration_failure(&shared, session_gen, &permanent));
        assert!(shared.lock().device_registration_abandoned);
        assert_eq!(
            shared.lock().status.device_registration_error.as_deref(),
            Some("device limit reached")
        );
    }

    #[tokio::test]
    async fn server_url_change_clears_session_and_device_id_while_preserving_device_uuid() {
        // P1-14: 切换 server_url 清空旧会话与 device_id，递增代次并保留本机 device_uuid。
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let initial_gen = {
            let mut state = shared.lock();
            state.config_server_url = "https://old.example.com".to_string();
            state.current_user_id = Some(42);
            state.login_session_enabled = true;
            state.reconnect_requested = true;
            state.status.logged_in = true;
            state.status.ws_connected = true;
            state.status.device_id = Some(77);
            state.status.device_uuid = Some("keep-device-uuid-001".to_string());
            state.auth_session_generation
        };

        let mut new_config = crate::config::MachineConfig::default();
        new_config.server_url = "https://new.example.com".to_string();

        clear_session_for_server_url_change(&shared, &new_config)
            .await
            .unwrap();

        let state = shared.lock();
        assert_eq!(state.auth_session_generation, initial_gen + 1);
        assert_eq!(state.config_server_url, "https://new.example.com");
        assert!(state.current_user_id.is_none());
        assert!(!state.login_session_enabled);
        assert!(!state.reconnect_requested);
        assert!(!state.status.logged_in);
        assert!(!state.status.ws_connected);
        assert!(state.status.device_id.is_none());
        assert_eq!(
            state.status.device_uuid.as_deref(),
            Some("keep-device-uuid-001")
        );
    }

    #[tokio::test]
    async fn forced_reconnect_disconnect_clears_ws_connected_and_rejects_stale_connected_event() {
        // P2-12: disconnect 立即清除 ws_connected 并广播状态变更；
        // 断开期间或重连失败时过时 WsEvent::Connected 不得误将 ws_connected 置回 true。
        use futures_util::{SinkExt, StreamExt};

        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let (status_tx, mut status_rx) = tokio::sync::broadcast::channel(16);
        let ws_client = ServiceWsClient::new();
        {
            let mut state = shared.lock();
            state.status_tx = Some(status_tx);
            state.login_session_enabled = true;
            state.ws_auth_session_generation = Some(state.auth_session_generation);
            state.status.ws_connected = true;
        }

        disconnect_ws_and_mark_disconnected(&shared, &ws_client).await;
        assert!(!shared.lock().status.ws_connected);
        let broadcasted = status_rx.try_recv().expect("status change should broadcast");
        assert!(!broadcasted.ws_connected);

        // 重连失败或尚未连接时，过时 Connected 事件不得恢复 ws_connected
        assert!(!handle_ws_connected(&shared, &ws_client).await);
        assert!(!shared.lock().status.ws_connected);

        // 真正重新连接并在当前代次收到 Pong 后，handle_ws_connected 才置 true
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (event_tx, mut event_rx) = mpsc::unbounded_channel();
        {
            let mut state = shared.lock();
            state.ws_auth_session_generation = Some(state.auth_session_generation);
        }
        let (connect_res, mut server_ws) = tokio::join!(
            ws_client.connect(&url, "tok", 1, "dev-uuid", event_tx),
            async {
                let (stream, _) = listener.accept().await.unwrap();
                tokio_tungstenite::accept_async(stream).await.unwrap()
            }
        );
        connect_res.unwrap();
        // 尚未收到 Pong 前不应置 true
        assert!(!handle_ws_connected(&shared, &ws_client).await);
        assert!(!shared.lock().status.ws_connected);

        // 服务端读取客户端 Ping 并冲刷自动 Pong，等待 WsEvent::Connected
        assert!(matches!(
            server_ws.next().await,
            Some(Ok(tokio_tungstenite::tungstenite::Message::Ping(_)))
        ));
        server_ws.flush().await.unwrap();
        assert!(matches!(
            tokio::time::timeout(Duration::from_secs(5), event_rx.recv())
                .await
                .unwrap(),
            Some(WsEvent::Connected)
        ));
        assert!(handle_ws_connected(&shared, &ws_client).await);
        assert!(shared.lock().status.ws_connected);

        disconnect_ws_and_mark_disconnected(&shared, &ws_client).await;
        assert!(!shared.lock().status.ws_connected);
    }

    #[tokio::test]
    async fn background_ws_slow_handlers_skip_when_session_generation_changes() {
        // P2-14: 后台慢任务（P2PStart 与 TempPasswordConsumed）在会话代次过期后直接跳过写回。
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        let ws_client = ServiceWsClient::new();
        let old_gen = shared.lock().auth_session_generation;
        shared.lock().bump_auth_session_generation();

        rotate_invite_temporary_password_for_generation(&shared, old_gen)
            .await
            .unwrap();
        assert!(shared.lock().status.invite_temporary_password.is_none());

        handle_p2p_start(
            &shared,
            &ws_client,
            old_gen,
            99,
            "stale-token".to_string(),
            PassivePeerInfo::default(),
        )
        .await
        .unwrap();
        assert!(shared.lock().passive_peer_infos.is_empty());
    }

    #[test]
    fn passive_watchdog_only_expires_without_health_connection() {
        let mut state = SharedRuntimeState::default();
        state.passive_health_watchdog_generations.insert(29, 7);
        assert!(!claim_passive_health_watchdog_timeout(&mut state, 29, 6));
        assert_eq!(state.passive_health_watchdog_generations.get(&29), Some(&7));

        state.passive_health_connection_generations.insert(29, 3);
        assert!(!claim_passive_health_watchdog_timeout(&mut state, 29, 7));
        assert!(!state.passive_health_watchdog_generations.contains_key(&29));

        state.passive_health_connection_generations.remove(&29);
        state.passive_health_watchdog_generations.insert(29, 8);
        assert!(claim_passive_health_watchdog_timeout(&mut state, 29, 8));
    }

    #[test]
    fn only_current_monitor_generation_can_claim_immediate_cleanup() {
        let mut state = SharedRuntimeState::default();
        let (stop_tx, _stop_rx) = watch::channel(false);
        let (speed_tx, _speed_rx) = mpsc::unbounded_channel();
        state.wgvpn_health_controls.insert(
            29,
            WgvpnHealthControl {
                generation: 4,
                stop_tx,
                speed_tx,
                speed_test_busy: Arc::new(AtomicBool::new(false)),
            },
        );
        state
            .wgvpn_health_runtime
            .insert(29, WgvpnHealthRuntime::default());

        assert!(!claim_wgvpn_cleanup_locked(
            &mut state,
            29,
            CleanupGuard::Monitor(3)
        ));
        assert!(claim_wgvpn_cleanup_locked(
            &mut state,
            29,
            CleanupGuard::Monitor(4)
        ));
    }

    #[test]
    fn service_restart_login_requires_preferences_and_tokens() {
        let mut config = crate::config::MachineConfig::default();
        config.auth_token = Some("token".to_string());
        config.refresh_token = Some("refresh".to_string());
        assert!(!persistent_login_enabled(&config));

        config.remember_me = true;
        config.auto_login = true;
        assert!(persistent_login_enabled(&config));

        config.auto_login = false;
        assert!(!persistent_login_enabled(&config));
    }

    fn passive_lifecycle(peer_device_id: i64) -> TunnelLifecycleStatus {
        TunnelLifecycleStatus {
            peer_device_id,
            source_user_id: 0,
            source_username: String::new(),
            source_email: String::new(),
            peer_device_name: String::new(),
            peer_device_alias: String::new(),
            peer_public_ip: String::new(),
            role: TunnelLifecycleRole::Passive,
            state: TunnelLifecycleState::Connecting,
            attempt: 1,
            max_attempts: ACTIVE_TUNNEL_JOB_MAX_ATTEMPTS,
            stage: None,
            virtual_ip: None,
            peer_virtual_ip: None,
            last_result: TunnelLastResult::None,
            error_code: None,
            message: None,
            health_failures: 0,
            health_grace_deadline: None,
            connected_at: None,
            updated_at: 1,
        }
    }

    #[test]
    fn upsert_lifecycle_preserves_source_user_when_new_value_is_empty() {
        // Bug1 回归：AttemptStart 已写入 source_user，后续 Running/connected 路径
        // 用空 source_user 整体 upsert 时，必须保留已有值，不能覆盖成空。
        let mut status = RuntimeStatus::default();

        // 第一次：AttemptStart 写入正确用户名。
        let mut attempt = passive_lifecycle(31);
        attempt.source_username = "alice".to_string();
        attempt.source_user_id = 7;
        attempt.source_email = "alice@example.com".to_string();
        attempt.peer_device_name = "Alice PC".to_string();
        attempt.peer_device_alias = "Office".to_string();
        attempt.peer_public_ip = "203.0.113.10".to_string();
        upsert_tunnel_lifecycle(&mut status, attempt);

        // 第二次：被动端 Running 首次写入（source_user 尚未到达，全空）。
        let mut running = passive_lifecycle(31);
        running.state = TunnelLifecycleState::Connected;
        upsert_tunnel_lifecycle(&mut status, running);

        let got = &status.tunnel_lifecycles[0];
        assert_eq!(got.source_username, "alice");
        assert_eq!(got.source_user_id, 7);
        assert_eq!(got.source_email, "alice@example.com");
        assert_eq!(got.peer_device_name, "Alice PC");
        assert_eq!(got.peer_device_alias, "Office");
        assert_eq!(got.peer_public_ip, "203.0.113.10");
    }

    #[test]
    fn upsert_lifecycle_records_connected_at_only_on_first_connected() {
        // Bug2 回归：连接时间只在首次进入 Connected 时记录一次，
        // 后续心跳刷新（仍 Connected）不更新 connected_at。
        let mut status = RuntimeStatus::default();

        // Connecting 态：不记录 connected_at。
        upsert_tunnel_lifecycle(&mut status, passive_lifecycle(42));
        assert!(status.tunnel_lifecycles[0].connected_at.is_none());

        // 首次转 Connected：记录 connected_at。
        let mut connected = passive_lifecycle(42);
        connected.state = TunnelLifecycleState::Connected;
        upsert_tunnel_lifecycle(&mut status, connected);
        let first_connected_at = status.tunnel_lifecycles[0].connected_at;
        assert!(first_connected_at.is_some());

        // 再次 Connected（心跳刷新）：connected_at 不变。
        let mut refresh = passive_lifecycle(42);
        refresh.state = TunnelLifecycleState::Connected;
        upsert_tunnel_lifecycle(&mut status, refresh);
        let after = now_ts();
        assert_eq!(
            status.tunnel_lifecycles[0].connected_at, first_connected_at,
            "connected_at must be stable across subsequent connected refreshes"
        );
        // 即使经过了一次 now_ts() 调用，记录的值也不应晚于当前时刻。
        if let Some(ts) = status.tunnel_lifecycles[0].connected_at {
            assert!(ts <= after && ts >= 1);
        }
    }

    #[test]
    fn upsert_lifecycle_disconnect_keeps_state_not_established() {
        // 断开后 lifecycle state 应为 NotEstablished；前端仅在 connected/recovering
        // 态渲染连接时间，connected_at 保留与否不影响显示。
        let mut status = RuntimeStatus::default();

        let mut connected = passive_lifecycle(99);
        connected.state = TunnelLifecycleState::Connected;
        upsert_tunnel_lifecycle(&mut status, connected);
        assert!(status.tunnel_lifecycles[0].connected_at.is_some());

        let mut disconnected = passive_lifecycle(99);
        disconnected.state = TunnelLifecycleState::NotEstablished;
        upsert_tunnel_lifecycle(&mut status, disconnected);
        assert_eq!(
            status.tunnel_lifecycles[0].state,
            TunnelLifecycleState::NotEstablished
        );
    }

    #[tokio::test]
    async fn request_shutdown_wakes_registered_runtime_notifier_immediately() {
        let _guard = ExternalShutdownGuard;
        let wake = Arc::new(Notify::new());
        *EXTERNAL_SHUTDOWN_WAKE.lock() = Some(wake.clone());
        EXTERNAL_SHUTDOWN_REQUESTED.store(false, Ordering::SeqCst);

        let notified = wake.notified();
        request_shutdown();
        assert!(EXTERNAL_SHUTDOWN_REQUESTED.load(Ordering::SeqCst));
        tokio::time::timeout(Duration::from_millis(100), notified)
            .await
            .expect("request_shutdown should wake runtime loop immediately");
    }
}
