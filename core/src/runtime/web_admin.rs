// ---- 浏览器管理服务（默认 http://127.0.0.1:48083）----

use super::{handle_data, SharedRuntimeState};
use crate::config::{load_machine_config, update_machine_settings};
use crate::control::{Data, RuntimeStatus};
use crate::service_control::query_service_status;
use anyhow::{Context, Result};
use axum::{
    body::Body,
    extract::ConnectInfo,
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        DefaultBodyLimit, Path, State,
    },
    http::{header, HeaderMap, Method, Request, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use futures_util::{SinkExt, StreamExt};
use ipnet::Ipv4Net;
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};
use subtle::ConstantTimeEq;
use tokio::sync::{watch, Notify};
use tower_http::services::{ServeDir, ServeFile};
use tracing::{error, info};

const DEFAULT_WEB_ADMIN_ADDR: &str = "127.0.0.1:48083";
const DEFAULT_WEB_ADMIN_PORT: u16 = 48083;
const SERVICE_SESSION_PLACEHOLDER: &str = "__service_session__";
const WEB_SESSION_COOKIE: &str = "p2premote_web_session";
const WEB_SESSION_IDLE: Duration = Duration::from_secs(30 * 60);
const WEB_SESSION_MAX_AGE: Duration = Duration::from_secs(8 * 60 * 60);
const WEB_UNLOCK_FAILURE_LIMIT: u32 = 5;
const WEB_UNLOCK_LOCKOUT: Duration = Duration::from_secs(60);
const FIRST_TRUST_CLAIM_IDLE: Duration = Duration::from_secs(10 * 60);

#[derive(Clone)]
struct WebAdminState {
    shared: Arc<Mutex<SharedRuntimeState>>,
    wake: Arc<Notify>,
    security: Arc<WebSecurityState>,
    listener_revision: watch::Sender<u64>,
}

struct WebSecurityState {
    allowed_remote_ip: Mutex<Option<Ipv4Net>>,
    security_code_hash: Mutex<Option<[u8; 32]>>,
    session: Mutex<Option<WebSession>>,
    session_revision: watch::Sender<u64>,
    failures: Mutex<HashMap<IpAddr, UnlockFailure>>,
    /// 首次信任（TOFU）引导期内被信任的首个远程来源 IP，仅存于内存；
    /// 该客户端提交安全码和允许 IP 后清空。
    bootstrap_trusted_ip: Mutex<Option<(IpAddr, Instant)>>,
    bootstrap_setup_lock: Mutex<()>,
}

struct WebSession {
    token: String,
    source_ip: IpAddr,
    created_at: Instant,
    last_active_at: Instant,
}

struct UnlockFailure {
    failures: u32,
    locked_until: Option<Instant>,
}

#[derive(Deserialize)]
struct WebUnlockRequest {
    security_code: String,
}

#[derive(Deserialize)]
struct WebChangeSecurityCodeRequest {
    #[serde(default)]
    current_security_code: Option<String>,
    new_security_code: String,
}

#[derive(Deserialize)]
struct WebFirstTrustSetupRequest {
    new_security_code: String,
    #[serde(alias = "allowed_ip")]
    allowed_cidr: String,
}

#[derive(Deserialize)]
struct WebAccessConfigRequest {
    mode: String,
    #[serde(default, alias = "allowed_ip")]
    allowed_cidr: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ConnectionPreferencesArgs {
    #[serde(alias = "prefer_ipv6")]
    prefer_ipv6: bool,
    #[serde(alias = "prefer_tcp")]
    prefer_tcp: bool,
    #[serde(default, alias = "bypass_virtual_nic")]
    bypass_virtual_nic: Option<bool>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SetAutoKeepArgs {
    #[serde(alias = "target_device_id")]
    target_device_id: i64,
    enabled: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ServiceAccessArgs {
    policy: crate::service_access::ServiceAccessPolicy,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PublishedServicesArgs {
    services: Vec<crate::published_services::PublishedService>,
    #[serde(default)]
    adjustment: crate::published_services::RuleAdjustment,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LanAccessArgs {
    enabled: bool,
    cidrs: Vec<String>,
}

/// Web Admin 统一结构化错误载荷：始终同时提供 `code` 与可读 `message`。
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
struct WebCommandError {
    code: String,
    message: String,
    retryable: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    details: Option<serde_json::Value>,
}

impl WebCommandError {
    fn new(code: impl Into<String>, message: impl Into<String>, retryable: bool) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            retryable,
            details: None,
        }
    }

    fn from_command_response(
        message: String,
        error: Option<crate::control::CommandError>,
        details: Option<serde_json::Value>,
    ) -> Self {
        let resolved = error.or_else(|| crate::control::CommandError::from_legacy_message(&message));
        let (code, retryable) = match resolved {
            Some(err) => (err.code, err.retryable),
            None => ("COMMAND_FAILED".to_string(), false),
        };
        let msg = if message.trim().is_empty() {
            code.clone()
        } else {
            message
        };
        Self {
            code,
            message: msg,
            retryable,
            details,
        }
    }
}

impl From<String> for WebCommandError {
    fn from(message: String) -> Self {
        if message.starts_with("missing ") {
            return Self::new("INVALID_ARGUMENT", message, false);
        }
        Self::from_command_response(message, None, None)
    }
}

impl std::fmt::Display for WebCommandError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for WebCommandError {}

fn command_args<T: serde::de::DeserializeOwned>(
    args: serde_json::Value,
) -> Result<T, WebCommandError> {
    serde_json::from_value(args).map_err(|error| {
        tracing::debug!(%error, "invalid Web command arguments");
        WebCommandError::new("INVALID_ARGUMENT", "INVALID_ARGUMENT", false)
    })
}

#[derive(Serialize)]
struct WebAuthStatus {
    authenticated: bool,
    security_code_required: bool,
    /// 首次信任引导等待完成：全新 Docker 部署尚未设置安全码，前端应
    /// 引导首个客户端设置安全码以锁定远程访问。
    first_trust_pending: bool,
    source_ip: String,
}

#[derive(Debug, Serialize)]
struct WebInvokeResponse {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    value: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<WebCommandError>,
}

#[derive(Debug, Serialize)]
struct WebServiceStatus {
    service: WebServiceInfo,
    runtime: Option<RuntimeStatus>,
    machine_logged_in: bool,
    config_path: String,
    log_dir: String,
}

#[derive(Debug, Serialize)]
struct WebServiceInfo {
    installed: bool,
    running: bool,
    enabled: bool,
    pid: Option<u32>,
    raw_state: String,
}

impl WebSecurityState {
    fn from_config() -> Result<Self> {
        let config = load_machine_config().context("failed to load machine config")?;
        Self::from_values(
            config.web_admin_allowed_ip.as_deref(),
            config.web_admin_security_code.as_deref(),
        )
    }

    fn from_values(allowed_remote_ip: Option<&str>, security_code: Option<&str>) -> Result<Self> {
        let allowed_remote_ip = allowed_remote_ip
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(|value| {
                parse_allowed_cidr(value)
                    .with_context(|| format!("invalid web_admin_allowed_ip: {value}"))
            })
            .transpose()?;
        let security_code = security_code
            .map(str::trim)
            .map(ToOwned::to_owned)
            .filter(|value| !value.is_empty());
        if security_code
            .as_ref()
            .is_some_and(|value| value.len() > 256)
        {
            anyhow::bail!("web_admin_security_code exceeds 256 bytes");
        }
        if allowed_remote_ip.is_some() && security_code.is_none() {
            anyhow::bail!(
                "web_admin_security_code is required when remote Web UI access is enabled"
            );
        }
        let (session_revision, _) = watch::channel(0);
        Ok(Self {
            allowed_remote_ip: Mutex::new(allowed_remote_ip),
            security_code_hash: Mutex::new(
                security_code
                    .as_deref()
                    .map(parse_persisted_security_code)
                    .transpose()?,
            ),
            session: Mutex::new(None),
            session_revision,
            failures: Mutex::new(HashMap::new()),
            bootstrap_trusted_ip: Mutex::new(None),
            bootstrap_setup_lock: Mutex::new(()),
        })
    }

    fn localhost_only() -> Self {
        let (session_revision, _) = watch::channel(0);
        Self {
            allowed_remote_ip: Mutex::new(None),
            security_code_hash: Mutex::new(None),
            session: Mutex::new(None),
            session_revision,
            failures: Mutex::new(HashMap::new()),
            bootstrap_trusted_ip: Mutex::new(None),
            bootstrap_setup_lock: Mutex::new(()),
        }
    }

    fn source_allowed(&self, ip: IpAddr) -> bool {
        let ip = normalize_ip(ip);
        ip.is_loopback()
            || self
                .allowed_remote_ip
                .lock()
                .is_some_and(|allowed| matches!(ip, IpAddr::V4(value) if allowed.contains(&value)))
    }

    /// Docker 部署（Dockerfile 注入 P2PREMOTE_WEB_ADMIN_FIRST_TRUST=1）启用
    /// 首次信任引导：无安全码且无白名单的全新部署，首个远程客户端获得
    /// 引导访问权，设置安全码后白名单锁定到该来源 IP。
    fn first_trust_bootstrap_enabled() -> bool {
        static ENABLED: OnceLock<bool> = OnceLock::new();
        *ENABLED.get_or_init(|| {
            std::env::var("P2PREMOTE_WEB_ADMIN_FIRST_TRUST")
                .map(|value| {
                    let value = value.trim();
                    value == "1" || value.eq_ignore_ascii_case("true")
                })
                .unwrap_or(false)
        })
    }

    /// 引导窗口是否打开：未配置安全码且未配置白名单。
    fn first_trust_bootstrap_window_open(&self) -> bool {
        self.allowed_remote_ip.lock().is_none() && self.security_code_hash.lock().is_none()
    }

    fn first_trust_bootstrap_pending(&self) -> bool {
        Self::first_trust_bootstrap_enabled() && self.first_trust_bootstrap_window_open()
    }

    /// 只有明确调用认领接口的客户端能占用引导名额；闲置后允许其他客户端接手。
    /// `enabled` 参数供单测注入开关状态。
    fn claim_first_trust_bootstrap_with(&self, ip: IpAddr, enabled: bool) -> bool {
        if !enabled {
            return false;
        }
        let _setup_guard = self.bootstrap_setup_lock.lock();
        let ip = normalize_ip(ip);
        if ip.is_loopback() || ip.is_unspecified() || ip.is_multicast() {
            return false;
        }
        if !self.first_trust_bootstrap_window_open() {
            return false;
        }
        let mut slot = self.bootstrap_trusted_ip.lock();
        match *slot {
            Some((trusted, claimed_at)) if claimed_at.elapsed() < FIRST_TRUST_CLAIM_IDLE => {
                if trusted == ip {
                    *slot = Some((ip, Instant::now()));
                    true
                } else {
                    false
                }
            }
            None => {
                *slot = Some((ip, Instant::now()));
                info!(
                    "[WebAdmin] first-use trust: remote client {ip} granted bootstrap Web admin \
                     access; it must submit a security code and allowed IP to persist remote mode"
                );
                true
            }
            Some(_) => {
                *slot = Some((ip, Instant::now()));
                true
            }
        }
    }

    fn claim_first_trust_bootstrap(&self, ip: IpAddr) -> bool {
        let enabled = Self::first_trust_bootstrap_enabled();
        self.claim_first_trust_bootstrap_with(ip, enabled)
    }

    fn first_trust_trusted(&self, ip: IpAddr) -> bool {
        self.bootstrap_trusted_ip
            .lock()
            .is_some_and(|(trusted, claimed_at)| {
                trusted == normalize_ip(ip) && claimed_at.elapsed() < FIRST_TRUST_CLAIM_IDLE
            })
    }

    fn session_valid(&self, headers: &HeaderMap, source_ip: IpAddr, refresh: bool) -> bool {
        if self.security_code_hash.lock().is_none() {
            // 引导客户端仅能调用首次配置接口，普通管理命令在设码前仍被拒绝。
            return source_ip.is_loopback();
        }
        let Some(token) = session_cookie(headers) else {
            return false;
        };
        self.session_token_valid(token, source_ip, refresh)
    }

    fn session_token_valid(&self, token: &str, source_ip: IpAddr, refresh: bool) -> bool {
        let now = Instant::now();
        let mut slot = self.session.lock();
        let valid_time = slot.as_ref().is_some_and(|session| {
            now.duration_since(session.last_active_at) <= WEB_SESSION_IDLE
                && now.duration_since(session.created_at) <= WEB_SESSION_MAX_AGE
        });
        if !valid_time {
            slot.take();
        }
        let Some(session) = slot.as_mut() else {
            return false;
        };
        if session.token != token || session.source_ip != normalize_ip(source_ip) {
            return false;
        }
        if refresh {
            session.last_active_at = now;
        }
        true
    }

    fn replace_session(&self, session: WebSession) {
        *self.session.lock() = Some(session);
        self.session_revision
            .send_modify(|revision| *revision = revision.wrapping_add(1));
    }

    fn remove_session(&self, token: &str) {
        let mut slot = self.session.lock();
        if slot.as_ref().is_some_and(|session| session.token == token) {
            slot.take();
            drop(slot);
            self.session_revision
                .send_modify(|revision| *revision = revision.wrapping_add(1));
        }
    }

    fn clear_session(&self) {
        self.session.lock().take();
        self.session_revision
            .send_modify(|revision| *revision = revision.wrapping_add(1));
    }
}

fn hash_security_code(code: &str) -> [u8; 32] {
    Sha256::digest(code.as_bytes()).into()
}

fn encode_security_code_hash(hash: &[u8; 32]) -> String {
    let mut value = String::with_capacity(7 + hash.len() * 2);
    value.push_str("sha256:");
    for byte in hash {
        use std::fmt::Write as _;
        let _ = write!(value, "{byte:02x}");
    }
    value
}

fn parse_persisted_security_code(value: &str) -> Result<[u8; 32]> {
    let Some(encoded) = value.strip_prefix("sha256:") else {
        // Backward compatibility: old versions persisted the code as plaintext.
        return Ok(hash_security_code(value));
    };
    if encoded.len() != 64 {
        anyhow::bail!("invalid persisted Web security code hash");
    }
    let mut hash = [0_u8; 32];
    for (index, slot) in hash.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&encoded[index * 2..index * 2 + 2], 16)
            .context("invalid persisted Web security code hash")?;
    }
    Ok(hash)
}

fn normalize_ip(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(ip) => ip
            .to_ipv4_mapped()
            .map(IpAddr::V4)
            .unwrap_or(IpAddr::V6(ip)),
        ip => ip,
    }
}

fn session_cookie(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(header::COOKIE)?
        .to_str()
        .ok()?
        .split(';')
        .map(str::trim)
        .find_map(|part| part.strip_prefix(&format!("{}=", WEB_SESSION_COOKIE)))
}

fn session_cookie_value(token: &str, max_age: u64) -> String {
    format!(
        "{}={}; Path=/; HttpOnly; SameSite=Strict; Max-Age={}",
        WEB_SESSION_COOKIE, token, max_age
    )
}

pub(super) fn spawn_web_admin_server(
    shared: Arc<Mutex<SharedRuntimeState>>,
    wake: Arc<Notify>,
    startup_config: crate::config::MachineConfig,
) {
    tokio::spawn(async move {
        if !startup_config.webui_enabled {
            info!("[WebAdmin] listener disabled by webui_enabled=false");
            return;
        }
        let (listener_revision, _) = watch::channel(0_u64);
        loop {
            let security = match WebSecurityState::from_config() {
                Ok(security) => Arc::new(security),
                Err(err) => {
                    error!(
                        "[WebAdmin] invalid security configuration: {}; remote access disabled",
                        err
                    );
                    Arc::new(WebSecurityState::localhost_only())
                }
            };
            let revision_rx = listener_revision.subscribe();
            if let Err(err) = web_admin_server_loop(
                WebAdminState {
                    shared: shared.clone(),
                    wake: wake.clone(),
                    security,
                    listener_revision: listener_revision.clone(),
                },
                revision_rx,
            )
            .await
            {
                error!("[WebAdmin] {}", err);
                return;
            }
            info!("[WebAdmin] listener configuration changed; rebinding");
        }
    });
}

async fn web_admin_server_loop(
    state: WebAdminState,
    mut revision_rx: watch::Receiver<u64>,
) -> Result<()> {
    let web_dir = resolve_web_ui_dir();
    let index_file = web_dir.join("index.html");
    let app = Router::new()
        .route("/api/health", get(web_health))
        .route("/api/web-auth/status", get(web_auth_status))
        .route(
            "/api/web-auth/claim-first-trust",
            post(web_auth_claim_first_trust),
        )
        .route(
            "/api/web-auth/complete-first-trust",
            post(web_auth_complete_first_trust).layer(DefaultBodyLimit::max(1024)),
        )
        .route(
            "/api/web-auth/unlock",
            post(web_auth_unlock).layer(DefaultBodyLimit::max(1024)),
        )
        .route("/api/web-auth/logout", post(web_auth_logout))
        .route(
            "/api/web-auth/change-security-code",
            post(web_auth_change_security_code).layer(DefaultBodyLimit::max(1024)),
        )
        .route("/api/web-admin/settings", get(web_admin_settings))
        .route("/api/web-admin/access", post(web_admin_update_access))
        .route("/api/web-admin/logs.zip", get(web_admin_download_logs))
        .route("/api/events", get(web_events))
        .route("/api/invoke/{command}", post(web_invoke))
        .fallback_service(ServeDir::new(&web_dir).fallback(ServeFile::new(index_file)))
        .with_state(state.clone())
        .layer(middleware::from_fn_with_state(
            state.clone(),
            web_source_ip_guard,
        ));

    // 引导窗口打开期间（首次信任开启且全新部署）也需要监听 0.0.0.0，
    // 否则远程客户端永远无法到达服务来认领首次信任。
    let remote_client_configured = state.security.allowed_remote_ip.lock().is_some();
    let addr =
        web_admin_addr(remote_client_configured || state.security.first_trust_bootstrap_pending())?;
    info!(
        "[WebAdmin] HTTP listening on http://{} , ui_dir={}, remote_client={}, authentication={}",
        addr,
        web_dir.display(),
        state
            .security
            .allowed_remote_ip
            .lock()
            .map(|ip| ip.to_string())
            .unwrap_or_else(|| "disabled".to_string()),
        if state.security.security_code_hash.lock().is_some() {
            "enabled"
        } else {
            "disabled"
        },
    );
    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .context("failed to bind web admin listener")?;
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async move {
        let _ = revision_rx.changed().await;
    })
    .await
    .context("web admin server failed")
}

fn web_admin_addr(remote_enabled: bool) -> Result<SocketAddr> {
    let configured = std::env::var("P2PREMOTE_WEB_ADMIN_ADDR")
        .ok()
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| {
            if remote_enabled {
                format!("0.0.0.0:{}", DEFAULT_WEB_ADMIN_PORT)
            } else {
                DEFAULT_WEB_ADMIN_ADDR.to_string()
            }
        });
    normalize_web_admin_addr(&configured)
        .parse()
        .with_context(|| format!("invalid web admin listen addr: {}", configured))
}

/// 启动日志用的 Web Admin 监听地址（复用启动路径已加载的 config，避免双读）。
pub(super) fn web_admin_addr_for_log(config: &crate::config::MachineConfig) -> String {
    if !config.webui_enabled {
        return "disabled".to_string();
    }
    let security = WebSecurityState::from_values(
        config.web_admin_allowed_ip.as_deref(),
        config.web_admin_security_code.as_deref(),
    )
    .ok();
    let remote_enabled = security
        .as_ref()
        .is_some_and(|security| security.allowed_remote_ip.lock().is_some())
        || security
            .as_ref()
            .is_some_and(|security| security.first_trust_bootstrap_pending());
    web_admin_addr(remote_enabled)
        .map(|addr| format!("http://{}", addr))
        .unwrap_or_else(|_| format!("http://{}", DEFAULT_WEB_ADMIN_ADDR))
}

fn normalize_web_admin_addr(addr: &str) -> String {
    if addr.contains(':') {
        addr.to_string()
    } else {
        format!("{}:{}", addr, DEFAULT_WEB_ADMIN_PORT)
    }
}

fn resolve_web_ui_dir() -> std::path::PathBuf {
    if let Ok(dir) = std::env::var("P2PREMOTE_WEB_UI_DIR") {
        let path = std::path::PathBuf::from(dir);
        if path.join("index.html").exists() {
            return path;
        }
    }

    let mut candidates = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join("web"));
            candidates.push(dir.join("resources").join("web"));
            candidates.push(dir.join("../web"));
        }
    }
    #[cfg(target_os = "linux")]
    {
        candidates.push(crate::config::linux_resources_dir().join("web"));
        candidates.push(crate::config::linux_install_root_dir().join("web"));
    }
    #[cfg(windows)]
    {
        candidates.push(
            crate::config::install_root_dir()
                .join("resources")
                .join("web"),
        );
        candidates.push(crate::config::install_root_dir().join("web"));
    }

    candidates
        .into_iter()
        .find(|path| path.join("index.html").exists())
        .unwrap_or_else(|| crate::config::install_data_dir().join("web"))
}

async fn web_source_ip_guard(
    State(state): State<WebAdminState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    request: Request<Body>,
    next: Next,
) -> Response {
    let ip = normalize_ip(peer.ip());
    if !state.security.source_allowed(ip) {
        if !state.security.first_trust_bootstrap_pending()
            || !first_trust_path_allowed(request.method(), request.uri().path())
        {
            return StatusCode::FORBIDDEN.into_response();
        }
    }
    next.run(request).await
}

fn first_trust_path_allowed(method: &Method, path: &str) -> bool {
    match path {
        "/api/health" | "/api/web-auth/status" => method == Method::GET,
        "/api/web-auth/claim-first-trust" | "/api/web-auth/complete-first-trust" => {
            method == Method::POST
        }
        _ => (method == Method::GET || method == Method::HEAD) && !path.starts_with("/api"),
    }
}

async fn web_health() -> Json<serde_json::Value> {
    Json(serde_json::json!({ "ok": true }))
}

async fn web_auth_status(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
) -> Json<WebAuthStatus> {
    let required = state.security.security_code_hash.lock().is_some();
    let ip = normalize_ip(peer.ip());
    Json(WebAuthStatus {
        authenticated: if required {
            state.security.session_valid(&headers, ip, false)
        } else {
            state.security.source_allowed(ip) || state.security.first_trust_trusted(ip)
        },
        security_code_required: required,
        first_trust_pending: state.security.first_trust_bootstrap_pending() && !ip.is_loopback(),
        source_ip: ip.to_string(),
    })
}

async fn web_auth_claim_first_trust(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
) -> Response {
    if !web_first_trust_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if !state.security.claim_first_trust_bootstrap(peer.ip()) {
        return (
            StatusCode::CONFLICT,
            Json(serde_json::json!({ "ok": false, "error": "first_trust_claimed" })),
        )
            .into_response();
    }
    Json(serde_json::json!({ "ok": true })).into_response()
}

async fn web_auth_complete_first_trust(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
    Json(request): Json<WebFirstTrustSetupRequest>,
) -> Response {
    if !web_first_trust_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    let _setup_guard = state.security.bootstrap_setup_lock.lock();
    if !state.security.first_trust_trusted(peer.ip()) {
        return (
            StatusCode::FORBIDDEN,
            Json(serde_json::json!({ "ok": false, "error": "first_trust_claim_expired" })),
        )
            .into_response();
    }
    if !state.security.first_trust_bootstrap_pending() {
        return StatusCode::CONFLICT.into_response();
    }
    let security_code = request.new_security_code.trim();
    if security_code.len() < 4 || security_code.len() > 256 || security_code == "0000" {
        return (
            StatusCode::BAD_REQUEST,
            Json(serde_json::json!({ "ok": false, "error": "invalid_new_security_code" })),
        )
            .into_response();
    }
    let allowed_cidr = match parse_web_access_config("remote", Some(&request.allowed_cidr)) {
        Ok(Some(cidr)) => cidr,
        _ => {
            return (
                StatusCode::BAD_REQUEST,
                Json(serde_json::json!({ "ok": false, "error": "invalid_allowed_ip" })),
            )
                .into_response()
        }
    };
    let config = match load_machine_config() {
        Ok(config) => config,
        Err(err) => {
            error!("[WebAdmin] failed to load config during first-use setup: {err}");
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        }
    };
    if config.web_admin_security_code.is_some() || config.web_admin_allowed_ip.is_some() {
        return StatusCode::CONFLICT.into_response();
    }
    if let Err(err) = update_machine_settings(|config| {
        if config.web_admin_security_code.is_some() || config.web_admin_allowed_ip.is_some() {
            anyhow::bail!("Web first-use settings already configured");
        }
        config.web_admin_security_code = Some(encode_security_code_hash(&hash_security_code(
            security_code,
        )));
        config.web_admin_allowed_ip = Some(allowed_cidr.clone());
        Ok(())
    }) {
        error!("[WebAdmin] failed to save first-use settings: {err}");
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    }
    *state.security.security_code_hash.lock() = Some(hash_security_code(security_code));
    *state.security.allowed_remote_ip.lock() =
        Some(parse_allowed_cidr(&allowed_cidr).expect("validated IPv4 CIDR"));
    *state.security.bootstrap_trusted_ip.lock() = None;
    state.security.clear_session();
    let source_ip = normalize_ip(peer.ip());
    let source_allowed = state.security.source_allowed(source_ip);
    Json(serde_json::json!({ "ok": true, "allowed_cidr": allowed_cidr, "source_allowed": source_allowed })).into_response()
}

async fn web_auth_unlock(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
    Json(request): Json<WebUnlockRequest>,
) -> Response {
    if !web_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    let source_ip = normalize_ip(peer.ip());
    let Some(expected) = *state.security.security_code_hash.lock() else {
        return Json(serde_json::json!({ "ok": true })).into_response();
    };
    let now = Instant::now();
    {
        let failures = state.security.failures.lock();
        if failures
            .get(&source_ip)
            .and_then(|failure| failure.locked_until)
            .is_some_and(|until| until > now)
        {
            return (
                StatusCode::TOO_MANY_REQUESTS,
                Json(serde_json::json!({ "ok": false, "error": "temporarily_locked" })),
            )
                .into_response();
        }
    }
    let provided = hash_security_code(request.security_code.trim());
    if expected.ct_eq(&provided).unwrap_u8() != 1 {
        let mut failures = state.security.failures.lock();
        let failure = failures.entry(source_ip).or_insert(UnlockFailure {
            failures: 0,
            locked_until: None,
        });
        failure.failures += 1;
        if failure.failures >= WEB_UNLOCK_FAILURE_LIMIT {
            failure.failures = 0;
            failure.locked_until = Some(now + WEB_UNLOCK_LOCKOUT);
        }
        info!("[WebAdmin] unlock failed, source_ip={}", source_ip);
        return (
            StatusCode::UNAUTHORIZED,
            Json(serde_json::json!({ "ok": false, "error": "invalid_security_code" })),
        )
            .into_response();
    }
    state.security.failures.lock().remove(&source_ip);
    let token = format!(
        "{}{}",
        uuid::Uuid::new_v4().simple(),
        uuid::Uuid::new_v4().simple()
    );
    state.security.replace_session(WebSession {
        token: token.clone(),
        source_ip,
        created_at: now,
        last_active_at: now,
    });
    // The Web UI is currently served over plain HTTP. A `Secure` cookie is
    // rejected by browsers for remote HTTP origins, which makes a successful
    // unlock immediately appear unauthenticated. Keep the cookie inaccessible
    // to scripts and same-site only; remote deployments should remain on a
    // trusted network or behind an encrypted tunnel as documented in the UI.
    let cookie = session_cookie_value(&token, WEB_SESSION_MAX_AGE.as_secs());
    let mut response = Json(serde_json::json!({ "ok": true })).into_response();
    if let Ok(value) = cookie.parse() {
        response.headers_mut().insert(header::SET_COOKIE, value);
    }
    response
}

async fn web_auth_change_security_code(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
    Json(request): Json<WebChangeSecurityCodeRequest>,
) -> Response {
    if !web_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if !state.security.session_valid(&headers, peer.ip(), true) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let current_hash = *state.security.security_code_hash.lock();
    // 尚未配置任何安全码时视为首次设置：不要求旧码（loopback 首次使用与
    // Docker 首次信任引导都从这里建立初始安全码）。
    if current_hash.is_some() {
        let Some(current_security_code) = request.current_security_code.as_deref() else {
            return (
                StatusCode::BAD_REQUEST,
                Json(serde_json::json!({ "ok": false, "error": "current_security_code_required" })),
            )
                .into_response();
        };
        let provided = hash_security_code(current_security_code.trim());
        if !current_hash.is_some_and(|current| current.ct_eq(&provided).unwrap_u8() == 1) {
            return (
                StatusCode::UNAUTHORIZED,
                Json(serde_json::json!({ "ok": false, "error": "invalid_current_security_code" })),
            )
                .into_response();
        }
    }

    let security_code = request.new_security_code.trim();
    if security_code.len() < 4 || security_code.len() > 256 || security_code == "0000" {
        return (
            StatusCode::BAD_REQUEST,
            Json(serde_json::json!({ "ok": false, "error": "invalid_new_security_code" })),
        )
            .into_response();
    }
    let new_hash = hash_security_code(security_code);
    if current_hash.is_some_and(|current| current.ct_eq(&new_hash).unwrap_u8() == 1) {
        return (
            StatusCode::BAD_REQUEST,
            Json(serde_json::json!({ "ok": false, "error": "security_code_unchanged" })),
        )
            .into_response();
    }

    if let Err(err) = update_machine_settings(|config| {
        config.web_admin_security_code = Some(encode_security_code_hash(&new_hash));
        Ok(())
    }) {
        error!("[WebAdmin] failed to save changed security code: {err}");
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    }

    *state.security.security_code_hash.lock() = Some(new_hash);
    state.security.clear_session();
    info!(
        "[WebAdmin] security code changed, source_ip={}",
        normalize_ip(peer.ip())
    );
    Json(serde_json::json!({ "ok": true })).into_response()
}

async fn web_admin_settings(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
) -> Response {
    if !state.security.session_valid(&headers, peer.ip(), true) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let config = match load_machine_config() {
        Ok(config) => config,
        Err(err) => {
            error!("[WebAdmin] failed to load Web access settings: {err}");
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        }
    };
    let allowed_cidr = config
        .web_admin_allowed_ip
        .as_deref()
        .and_then(|value| parse_allowed_cidr(value).ok())
        .map(|network| network.to_string());
    Json(serde_json::json!({
        "mode": if allowed_cidr.is_some() { "remote" } else { "local" },
        "allowed_cidr": allowed_cidr,
        "listen_addr": if allowed_cidr.is_some()
            || state.security.first_trust_bootstrap_pending()
        {
            format!("0.0.0.0:{DEFAULT_WEB_ADMIN_PORT}")
        } else {
            DEFAULT_WEB_ADMIN_ADDR.to_string()
        },
        "source_ip": normalize_ip(peer.ip()).to_string(),
    }))
    .into_response()
}

async fn web_admin_update_access(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
    Json(request): Json<WebAccessConfigRequest>,
) -> Response {
    if !web_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if !state.security.session_valid(&headers, peer.ip(), true) {
        return StatusCode::UNAUTHORIZED.into_response();
    }

    let requested_cidr =
        match parse_web_access_config(&request.mode, request.allowed_cidr.as_deref()) {
            Ok(cidr) => cidr,
            Err(error) => return web_access_error(error),
        };

    let config = match load_machine_config() {
        Ok(config) => config,
        Err(err) => {
            error!("[WebAdmin] failed to load config while changing Web access: {err}");
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        }
    };
    if requested_cidr.is_some()
        && config
            .web_admin_security_code
            .as_deref()
            .map(str::trim)
            .map_or(true, str::is_empty)
    {
        return web_access_error("security_code_required");
    }
    let current_cidr = config
        .web_admin_allowed_ip
        .as_deref()
        .and_then(|value| parse_allowed_cidr(value).ok())
        .map(|network| network.to_string());
    if current_cidr == requested_cidr {
        return Json(serde_json::json!({
            "ok": true,
            "changed": false,
            "source_allowed": true,
        }))
        .into_response();
    }

    let config = match update_machine_settings(|config| {
        if requested_cidr.is_some()
            && config
                .web_admin_security_code
                .as_deref()
                .map(str::trim)
                .map_or(true, str::is_empty)
        {
            anyhow::bail!("security_code_required");
        }
        config.web_admin_allowed_ip = requested_cidr.clone();
        Ok(())
    }) {
        Ok(config) => config,
        Err(err) => {
            error!("[WebAdmin] failed to save Web access settings: {err}");
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        }
    };

    let source_ip = normalize_ip(peer.ip());
    let source_allowed = source_ip.is_loopback()
        || requested_cidr
            .as_deref()
            .and_then(|value| parse_allowed_cidr(value).ok())
            .is_some_and(|network| matches!(source_ip, IpAddr::V4(ip) if network.contains(&ip)));
    *state.security.allowed_remote_ip.lock() = requested_cidr
        .as_deref()
        .and_then(|value| parse_allowed_cidr(value).ok());
    state.security.clear_session();
    state
        .listener_revision
        .send_modify(|revision| *revision = revision.wrapping_add(1));
    Json(serde_json::json!({
        "ok": true,
        "changed": true,
        "source_allowed": source_allowed,
        "mode": if requested_cidr.is_some() { "remote" } else { "local" },
        "allowed_cidr": requested_cidr,
        "listen_addr": if config.web_admin_allowed_ip.is_some() {
            format!("0.0.0.0:{DEFAULT_WEB_ADMIN_PORT}")
        } else {
            DEFAULT_WEB_ADMIN_ADDR.to_string()
        },
        "config_path": crate::config::machine_config_path().to_string_lossy(),
    }))
    .into_response()
}

fn web_access_error(error: &str) -> Response {
    (
        StatusCode::BAD_REQUEST,
        Json(serde_json::json!({ "ok": false, "error": error })),
    )
        .into_response()
}

async fn web_admin_download_logs(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
) -> Response {
    if !state.security.session_valid(&headers, peer.ip(), true) {
        return StatusCode::UNAUTHORIZED.into_response();
    }

    match crate::logging::build_logs_zip() {
        Ok((bytes, _count)) => {
            let file_name = crate::logging::default_log_archive_name();
            let disposition = format!("attachment; filename=\"{file_name}\"");
            (
                [
                    (header::CONTENT_TYPE, "application/zip".to_string()),
                    (header::CONTENT_DISPOSITION, disposition),
                    (header::CACHE_CONTROL, "no-store".to_string()),
                ],
                bytes,
            )
                .into_response()
        }
        Err(error) => {
            error!("[WebAdmin] failed to package logs: {error}");
            StatusCode::INTERNAL_SERVER_ERROR.into_response()
        }
    }
}

fn parse_web_access_config(
    mode: &str,
    allowed_cidr: Option<&str>,
) -> std::result::Result<Option<String>, &'static str> {
    match mode {
        "local" => Ok(None),
        "remote" => {
            let value = allowed_cidr.map(str::trim).unwrap_or("");
            parse_allowed_cidr(value)
                .map(|network| Some(network.to_string()))
                .map_err(|_| "invalid_allowed_ip")
        }
        _ => Err("invalid_access_mode"),
    }
}

/// Parse the persisted access rule. Legacy single IPv4 values become /32 and
/// the old wildcard 0.0.0.0 becomes 0.0.0.0/0.
fn parse_allowed_cidr(value: &str) -> Result<Ipv4Net> {
    let value = value.trim();
    let network = if value.contains('/') {
        value.parse::<Ipv4Net>()?
    } else {
        let ip = value.parse::<Ipv4Addr>()?;
        Ipv4Net::new(ip, if ip.is_unspecified() { 0 } else { 32 })?
    };
    let network = Ipv4Net::new(network.network(), network.prefix_len())?;
    if network.prefix_len() != 0
        && (network.network().is_loopback()
            || network.network().is_multicast()
            || network.network().is_broadcast())
    {
        anyhow::bail!("unsupported Web access network");
    }
    Ok(network)
}

async fn web_auth_logout(
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
) -> Response {
    if !web_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if let Some(token) = session_cookie(&headers) {
        state.security.remove_session(token);
    }
    let mut response = Json(serde_json::json!({ "ok": true })).into_response();
    let cookie = session_cookie_value("", 0);
    if let Ok(value) = cookie.parse() {
        response.headers_mut().insert(header::SET_COOKIE, value);
    }
    info!(
        "[WebAdmin] session logged out, source_ip={}",
        normalize_ip(peer.ip())
    );
    response
}

async fn web_events(
    ws: WebSocketUpgrade,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
) -> impl IntoResponse {
    if !web_origin_allowed(&headers) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if !state.security.session_valid(&headers, peer.ip(), true) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let session_token = session_cookie(&headers).map(ToOwned::to_owned);
    ws.on_upgrade(move |socket| web_events_socket(socket, state, peer.ip(), session_token))
        .into_response()
}

async fn web_events_socket(
    socket: WebSocket,
    state: WebAdminState,
    source_ip: IpAddr,
    session_token: Option<String>,
) {
    let Some(tx) = state.shared.lock().status_tx().cloned() else {
        return;
    };
    let mut rx = tx.subscribe();
    let mut session_revision = state.security.session_revision.subscribe();
    let (mut sender, mut receiver) = socket.split();

    let initial = state.shared.lock().status.clone();
    let mut auth_check = tokio::time::interval(Duration::from_secs(30));
    let _ = sender
        .send(Message::Text(
            serde_json::json!({
                "event": "service-status-changed",
                "payload": initial,
            })
            .to_string()
            .into(),
        ))
        .await;

    loop {
        tokio::select! {
            changed = session_revision.changed(), if state.security.security_code_hash.lock().is_some() => {
                if changed.is_err() || !session_token.as_deref().is_some_and(|token| {
                    state.security.session_token_valid(token, source_ip, false)
                }) {
                    let _ = sender.send(Message::Close(Some(axum::extract::ws::CloseFrame {
                        code: 4001,
                        reason: "web session replaced or logged out".into(),
                    }))).await;
                    break;
                }
            }
            _ = auth_check.tick() => {
                if state.security.security_code_hash.lock().is_some()
                    && !session_token.as_deref().is_some_and(|token| {
                        state.security.session_token_valid(token, source_ip, false)
                    })
                {
                    let _ = sender.send(Message::Close(Some(axum::extract::ws::CloseFrame {
                        code: 4001,
                        reason: "web authentication expired".into(),
                    }))).await;
                    break;
                }
            }
            status = rx.recv() => {
                match status {
                    Ok(status) => {
                        let payload = serde_json::json!({
                            "event": "service-status-changed",
                            "payload": status,
                        });
                        if sender.send(Message::Text(payload.to_string().into())).await.is_err() {
                            break;
                        }
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                    Err(_) => break,
                }
            }
            msg = receiver.next() => {
                match msg {
                    Some(Ok(Message::Close(_))) | None => break,
                    Some(Ok(_)) => {}
                    Some(Err(_)) => break,
                }
            }
        }
    }
}

async fn web_invoke(
    Path(command): Path<String>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    State(state): State<WebAdminState>,
    Json(args): Json<serde_json::Value>,
) -> impl IntoResponse {
    if !web_origin_allowed(&headers) {
        return (
            StatusCode::FORBIDDEN,
            Json(WebInvokeResponse {
                ok: false,
                value: None,
                error: Some(WebCommandError::new(
                    "FORBIDDEN_ORIGIN",
                    "forbidden_origin",
                    false,
                )),
            }),
        );
    }
    if !state.security.session_valid(&headers, peer.ip(), true) {
        return (
            StatusCode::UNAUTHORIZED,
            Json(WebInvokeResponse {
                ok: false,
                value: None,
                error: Some(WebCommandError::new(
                    "WEB_AUTH_REQUIRED",
                    "web_auth_required",
                    false,
                )),
            }),
        );
    }
    match handle_web_command(&command, args, &state).await {
        Ok(value) => (
            StatusCode::OK,
            Json(WebInvokeResponse {
                ok: true,
                value: Some(value),
                error: None,
            }),
        ),
        Err(error) => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(WebInvokeResponse {
                ok: false,
                value: None,
                error: Some(error),
            }),
        ),
    }
}

async fn handle_web_command(
    command: &str,
    args: serde_json::Value,
    state: &WebAdminState,
) -> Result<serde_json::Value, WebCommandError> {
    match command {
        "flutter_command" => {
            let data: Data = command_args(args)?;
            if !flutter_web_command_allowed(&data) {
                return Err("unsupported browser command".to_string().into());
            }
            let response = dispatch_web_data(data, state).await?;
            serde_json::to_value(response).map_err(|error| error.to_string().into())
        }
        "check_required_client_files" => Ok(serde_json::json!([])),
        "ensure_background_service_session" | "get_service_status" => Ok(web_status_value(state)),
        "listen_service_events" => Ok(serde_json::json!(true)),
        "sync_service_runtime_config" => {
            let _ = dispatch_web_data(Data::UpdateAuth, state).await?;
            let _ = dispatch_web_data(Data::ReloadConfig, state).await?;
            Ok(web_status_value(state))
        }
        "refresh_service_network_info" => {
            let _ = dispatch_web_data(Data::RefreshNetworkInfo, state).await?;
            Ok(web_status_value(state))
        }
        "refresh_tunnel_status" => {
            let _ = dispatch_web_data(Data::RefreshTunnelStatus, state).await?;
            Ok(web_status_value(state))
        }
        "get_settings" => web_settings_value(state).await,
        "set_locale" => {
            let locale = arg_string(&args, &["locale"])?;
            let _ = dispatch_web_data(Data::SetLocale { locale }, state).await?;
            Ok(serde_json::Value::Null)
        }
        "set_auto_start" => {
            let enabled = arg_bool(&args, &["enabled"])
                .ok_or_else(|| "missing boolean argument: enabled".to_string())?;
            set_web_auto_start(enabled, state).await
        }
        "check_update" => {
            let resp = dispatch_web_data(
                Data::CheckUpdate {
                    current_version: client_version(),
                },
                state,
            )
            .await?;
            command_data(resp)
        }
        "register_by_email_code" => {
            let resp = dispatch_web_data(
                Data::RegisterByEmailCode {
                    username: arg_string(&args, &["username"])?,
                    email: arg_string(&args, &["email"])?,
                    password: arg_string(&args, &["password"])?,
                    verification_code: arg_string(
                        &args,
                        &["verificationCode", "verification_code"],
                    )?,
                    invite_code: arg_optional_string(&args, &["inviteCode", "invite_code"]),
                },
                state,
            )
            .await?;
            command_data(resp)
        }
        "send_registration_verification_code" => {
            let resp = dispatch_web_data(
                Data::SendVerificationCode {
                    email: arg_string(&args, &["email"])?,
                    purpose: "register".to_string(),
                },
                state,
            )
            .await?;
            command_data(resp)
        }
        "send_reset_password_verification_code" => {
            let resp = dispatch_web_data(
                Data::SendVerificationCode {
                    email: arg_string(&args, &["email"])?,
                    purpose: "reset_password".to_string(),
                },
                state,
            )
            .await?;
            command_data(resp)
        }
        "reset_password_by_email_code" => {
            let resp = dispatch_web_data(
                Data::ResetPasswordByEmailCode {
                    email: arg_string(&args, &["email"])?,
                    verification_code: arg_string(
                        &args,
                        &["verificationCode", "verification_code"],
                    )?,
                    new_password: arg_string(&args, &["newPassword", "new_password"])?,
                },
                state,
            )
            .await?;
            command_data(resp)
        }
        "login" => {
            let identifier = arg_string(&args, &["identifier"])?;
            let password = arg_string(&args, &["password"])?;
            let resp = dispatch_web_data(
                Data::Login {
                    identifier,
                    password,
                },
                state,
            )
            .await?;
            let user = command_data(resp)?;
            Ok(serde_json::json!({
                "code": 0,
                "msg": "ok",
                "data": { "user": user },
            }))
        }
        "logout" => {
            let _ = dispatch_web_data(Data::Logout, state).await?;
            Ok(serde_json::Value::Null)
        }
        "mark_current_device_offline" => {
            let _ = dispatch_web_data(Data::MarkCurrentDeviceOffline, state).await?;
            Ok(serde_json::Value::Null)
        }
        "try_auto_login" => {
            let resp = dispatch_web_data(Data::TryAutoLogin, state).await?;
            let data = command_data(resp)?;
            let logged_in = data
                .get("logged_in")
                .and_then(|value| value.as_bool())
                .unwrap_or(false);
            Ok(serde_json::json!(if logged_in {
                SERVICE_SESSION_PLACEHOLDER
            } else {
                ""
            }))
        }
        "resume_saved_session" => {
            let auto_login = arg_bool(&args, &["autoLogin", "auto_login"]).unwrap_or(false);
            let resp = dispatch_web_data(Data::ResumeSavedSession { auto_login }, state).await?;
            let _ = command_data(resp)?;
            Ok(serde_json::Value::Null)
        }
        "is_logged_in" => Ok(serde_json::json!(state.shared.lock().status.logged_in)),
        "get_user_info" | "fetch_user_profile" => {
            match dispatch_web_data(Data::GetUserProfile, state).await {
                Ok(resp) => command_data(resp),
                Err(_) if command == "get_user_info" => Ok(serde_json::Value::Null),
                Err(err) => Err(err),
            }
        }
        "get_invite_info" => {
            let resp = dispatch_web_data(Data::GetInviteInfo, state).await?;
            command_data(resp)
        }
        "get_saved_login" => {
            let resp = dispatch_web_data(Data::GetSavedLogin, state).await?;
            command_data(resp)
        }
        "save_login_settings" => {
            let identifier = arg_string(&args, &["identifier"])?;
            let remember_me = arg_bool(&args, &["rememberMe", "remember_me"]).unwrap_or(false);
            let auto_login = arg_bool(&args, &["autoLogin", "auto_login"]).unwrap_or(false);
            let _ = dispatch_web_data(
                Data::SaveLoginSettings {
                    identifier,
                    remember_me,
                    auto_login,
                },
                state,
            )
            .await?;
            Ok(serde_json::Value::Null)
        }
        "get_connection_preferences" => {
            command_data(dispatch_web_data(Data::GetConnectionPreferences, state).await?)
        }
        "save_connection_preferences" => {
            let args: ConnectionPreferencesArgs = command_args(args)?;
            command_data(
                dispatch_web_data(
                    Data::SaveConnectionPreferences {
                        prefer_ipv6: args.prefer_ipv6,
                        prefer_tcp: args.prefer_tcp,
                        bypass_virtual_nic: args.bypass_virtual_nic,
                    },
                    state,
                )
                .await?,
            )
        }
        "get_wgvpn_lan_access_config" => {
            let resp = dispatch_web_data(Data::GetWgvpnLanAccessConfig, state).await?;
            command_data(resp)
        }
        "get_service_access_policy" => {
            command_data(dispatch_web_data(Data::GetServiceAccessPolicy, state).await?)
        }
        "get_firewall_blocks" => {
            command_data(dispatch_web_data(Data::GetFirewallBlocks, state).await?)
        }
        "clear_firewall_blocks" => {
            command_data(dispatch_web_data(Data::ClearFirewallBlocks, state).await?)
        }
        "allow_firewall_block" => {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct AllowBlockArgs {
                scope: String,
                #[serde(default)]
                dst_ip: String,
                protocol: String,
                #[serde(default)]
                port: u16,
                #[serde(default)]
                expected_any_rules: Vec<crate::service_access::AccessRule>,
            }
            let args: AllowBlockArgs = command_args(args)?;
            command_data(
                dispatch_web_data(
                    Data::AllowFirewallBlock {
                        scope: args.scope,
                        dst_ip: args.dst_ip,
                        protocol: args.protocol,
                        port: args.port,
                        expected_any_rules: args.expected_any_rules,
                    },
                    state,
                )
                .await?,
            )
        }
        "save_service_access_policy" => {
            let args: ServiceAccessArgs = command_args(args)?;
            command_data(
                dispatch_web_data(
                    Data::SaveServiceAccessPolicy {
                        policy: args.policy,
                    },
                    state,
                )
                .await?,
            )
        }
        "get_published_services" => {
            command_data(dispatch_web_data(Data::GetPublishedServices, state).await?)
        }
        "save_published_services" => {
            let args: PublishedServicesArgs = command_args(args)?;
            command_data(
                dispatch_web_data(
                    Data::SavePublishedServices {
                        services: args.services,
                        adjustment: args.adjustment,
                    },
                    state,
                )
                .await?,
            )
        }
        "save_wgvpn_lan_access_config" => {
            let LanAccessArgs { enabled, cidrs } = command_args(args)?;
            let resp =
                dispatch_web_data(Data::SaveWgvpnLanAccessConfig { enabled, cidrs }, state).await?;
            command_data(resp)
        }
        "get_device_list" => {
            let resp = dispatch_web_data(Data::GetDeviceList, state).await?;
            command_data(resp)
        }
        "get_auto_keep_statuses" => {
            let resp = dispatch_web_data(Data::GetAutoKeepStatuses, state).await?;
            command_data(resp)
        }
        "set_auto_keep" => {
            let SetAutoKeepArgs {
                target_device_id,
                enabled,
            } = command_args(args)?;
            let resp = dispatch_web_data(
                Data::SetAutoKeep {
                    target_device_id,
                    enabled,
                },
                state,
            )
            .await?;
            command_data(resp)
        }
        "parse_invite_info" => {
            let input = arg_string(&args, &["input"])?;
            Ok(
                serde_json::to_value(crate::invite::parse_invite_info(&input))
                    .unwrap_or(serde_json::Value::Null),
            )
        }
        "register_current_device_auto" => {
            let resp = dispatch_web_data(Data::RegisterDevice, state).await?;
            command_data(resp)
        }
        "update_device_alias" => {
            let device_id = arg_i64(&args, &["deviceId", "device_id"])?;
            let alias = arg_string(&args, &["alias"])?;
            let _ = dispatch_web_data(Data::UpdateDeviceAlias { device_id, alias }, state).await?;
            Ok(serde_json::Value::Null)
        }
        "delete_device" => {
            let device_id = arg_i64(&args, &["deviceId", "device_id"])?;
            let _ = dispatch_web_data(Data::DeleteDevice { device_id }, state).await?;
            Ok(serde_json::Value::Null)
        }
        "set_device_password" => {
            let device_id = arg_i64(&args, &["deviceId", "device_id"])?;
            let password = arg_string(&args, &["password"])?;
            let _ = dispatch_web_data(
                Data::SetDevicePassword {
                    device_id,
                    password,
                },
                state,
            )
            .await?;
            Ok(serde_json::Value::Null)
        }
        "generate_connect_code" => {
            let device_id = arg_i64(&args, &["deviceId", "device_id"])?;
            let resp = dispatch_web_data(Data::GenerateConnectCode { device_id }, state).await?;
            let data = command_data(resp)?;
            Ok(data
                .get("connect_code")
                .cloned()
                .unwrap_or(serde_json::Value::Null))
        }
        "start_service_active_tunnel" => {
            let peer_device_id = arg_i64(&args, &["peerDeviceId", "peer_device_id"])?;
            let peer_device_uuid = arg_string(&args, &["peerDeviceUuid", "peer_device_uuid"])?;
            let connect_code = arg_optional_string(&args, &["connectCode", "connect_code"]);
            let temporary_password =
                arg_optional_string(&args, &["temporaryPassword", "temporary_password"]);
            let lan_cidrs = arg_string_array(&args, &["lanCidrs", "lan_cidrs"]).unwrap_or_default();
            let resp = dispatch_web_data(
                Data::StartActiveTunnelJob {
                    peer_device_id,
                    peer_device_uuid,
                    connect_code,
                    temporary_password,
                    lan_cidrs,
                },
                state,
            )
            .await?;
            command_message(resp)
        }
        "start_service_anonymous_active_tunnel" => {
            let connect_code = arg_string(&args, &["connectCode", "connect_code"])?;
            let temporary_password =
                arg_string(&args, &["temporaryPassword", "temporary_password"])?;
            let resp = dispatch_web_data(
                Data::StartAnonymousActiveTunnelJob {
                    connect_code,
                    temporary_password,
                },
                state,
            )
            .await?;
            let Data::CommandResponse { message, data, .. } = resp else {
                return Err("unexpected service response".to_string().into());
            };
            Ok(serde_json::json!({
                "success": true,
                "message": message,
                "device": data.and_then(|value| value.get("device").cloned()),
            }))
        }
        "stop_active_tunnel_job" => {
            let peer_device_id = arg_i64(&args, &["peerDeviceId", "peer_device_id"])?;
            let resp =
                dispatch_web_data(Data::StopActiveTunnelJob { peer_device_id }, state).await?;
            command_message(resp)
        }
        "approve_inbound_tunnel" => {
            let attempt_id = arg_string(&args, &["attemptId", "attempt_id"])?;
            let resp = dispatch_web_data(Data::ApproveInboundTunnel { attempt_id }, state).await?;
            command_message(resp)
        }
        "reject_inbound_tunnel" => {
            let attempt_id = arg_string(&args, &["attemptId", "attempt_id"])?;
            let resp = dispatch_web_data(Data::RejectInboundTunnel { attempt_id }, state).await?;
            command_message(resp)
        }
        "stop_service_active_tunnel" => {
            let peer_device_id = arg_i64(&args, &["peerDeviceId", "peer_device_id"])?;
            let _ = dispatch_web_data(Data::StopActiveTunnel { peer_device_id }, state).await?;
            Ok(web_status_value(state))
        }
        "disconnect_active_tunnel" => {
            let peer_device_id = arg_i64(&args, &["peerDeviceId", "peer_device_id"])?;
            let auto_keep_enabled =
                arg_bool(&args, &["autoKeepEnabled", "auto_keep_enabled"]).unwrap_or(false);
            let _ = dispatch_web_data(
                Data::DisconnectActiveTunnel {
                    peer_device_id,
                    auto_keep_enabled,
                },
                state,
            )
            .await?;
            Ok(web_status_value(state))
        }
        "test_tunnel_speed" => {
            let peer_device_id = arg_i64(&args, &["peerDeviceId", "peer_device_id"])?;
            let response =
                dispatch_web_data(Data::TestTunnelSpeed { peer_device_id }, state).await?;
            command_data(response)
        }
        "stop_service_tunnel" => {
            let source_device_id = arg_i64(&args, &["sourceDeviceId", "source_device_id"])?;
            let _ = dispatch_web_data(Data::StopTunnel { source_device_id }, state).await?;
            Ok(web_status_value(state))
        }
        "acknowledge_device_identity_notification" => {
            let _ = dispatch_web_data(Data::AcknowledgeDeviceIdentityNotification, state).await?;
            Ok(serde_json::Value::Null)
        }
        other => Err(format!("unsupported browser command: {}", other).into()),
    }
}

fn flutter_web_command_allowed(data: &Data) -> bool {
    if matches!(
        data,
        Data::InstallDesktopComponent
            | Data::CancelDesktopComponentInstall
            | Data::UninstallDesktopComponent
    ) {
        return crate::device::is_desktop_gui_edition();
    }
    matches!(
        data,
        Data::Status
            | Data::RegisterDevice
            | Data::RefreshTunnelStatus
            | Data::GetDeviceList
            | Data::UpdateDeviceAlias { .. }
            | Data::DeleteDevice { .. }
            | Data::WakeDevice { .. }
            | Data::SetDevicePassword { .. }
            | Data::GenerateConnectCode { .. }
            | Data::GetAutoKeepStatuses
            | Data::SetAutoKeep { .. }
            | Data::Login { .. }
            | Data::Logout
            | Data::RegisterByEmailCode { .. }
            | Data::SendVerificationCode { .. }
            | Data::ResetPasswordByEmailCode { .. }
            | Data::CheckUpdate { .. }
            | Data::TryAutoLogin
            | Data::ResumeSavedSession { .. }
            | Data::GetUserProfile
            | Data::GetLoginSessions
            | Data::RevokeLoginSession { .. }
            | Data::GetInviteInfo
            | Data::SaveLoginSettings { .. }
            | Data::GetSavedLogin
            | Data::GetLoginPreferences
            | Data::SetAutoStartConfig { .. }
            | Data::SetLocale { .. }
            | Data::GetWgvpnLanAccessConfig
            | Data::GetServiceAccessPolicy
            | Data::SaveServiceAccessPolicy { .. }
            | Data::GetFirewallBlocks
            | Data::ClearFirewallBlocks
            | Data::AllowFirewallBlock { .. }
            | Data::GetPublishedServices
            | Data::SavePublishedServices { .. }
            | Data::GetConnectionPreferences
            | Data::SaveConnectionPreferences { .. }
            | Data::SaveWgvpnLanAccessConfig { .. }
            | Data::GetDesktopComponentStatus
            | Data::StartActiveTunnelJob { .. }
            | Data::StartAnonymousActiveTunnelJob { .. }
            | Data::StopActiveTunnelJob { .. }
            | Data::StopActiveTunnel { .. }
            | Data::DisconnectActiveTunnel { .. }
            | Data::StopTunnel { .. }
            | Data::TestTunnelSpeed { .. }
            | Data::ApproveInboundTunnel { .. }
            | Data::RejectInboundTunnel { .. }
            | Data::AcknowledgeDeviceIdentityNotification
    )
}

async fn dispatch_web_data(
    data: Data,
    state: &WebAdminState,
) -> Result<Data, WebCommandError> {
    let response = handle_data(data, &state.shared).await.ok_or_else(|| {
        WebCommandError::new(
            "COMMAND_FAILED",
            "service command produced no response",
            false,
        )
    })?;
    {
        let runtime = state.shared.lock();
        if runtime.reconnect_requested || runtime.shutdown_requested {
            state.wake.notify_one();
        }
    }
    match &response {
        Data::CommandResponse {
            ok: false,
            message,
            error,
            data,
            ..
        } => Err(WebCommandError::from_command_response(
            message.clone(),
            error.clone(),
            data.clone(),
        )),
        _ => Ok(response),
    }
}

fn command_data(resp: Data) -> Result<serde_json::Value, WebCommandError> {
    match resp {
        Data::CommandResponse { ok: true, data, .. } => {
            Ok(data.unwrap_or(serde_json::Value::Null))
        }
        Data::CommandResponse {
            message,
            error,
            data,
            ..
        } => Err(WebCommandError::from_command_response(message, error, data)),
        other => Err(WebCommandError::new(
            "COMMAND_FAILED",
            format!("unexpected service response: {other:?}"),
            false,
        )),
    }
}

fn command_message(resp: Data) -> Result<serde_json::Value, WebCommandError> {
    match resp {
        Data::CommandResponse {
            ok: true, message, ..
        } => Ok(serde_json::Value::String(message)),
        Data::CommandResponse {
            message,
            error,
            data,
            ..
        } => Err(WebCommandError::from_command_response(message, error, data)),
        other => Err(WebCommandError::new(
            "COMMAND_FAILED",
            format!("unexpected service response: {other:?}"),
            false,
        )),
    }
}

fn web_status_value(state: &WebAdminState) -> serde_json::Value {
    let runtime = state.shared.lock().status.clone();
    let service = web_service_info();
    let status = WebServiceStatus {
        service,
        machine_logged_in: runtime.logged_in,
        runtime: Some(runtime),
        config_path: crate::config::machine_config_path()
            .to_string_lossy()
            .to_string(),
        log_dir: crate::config::machine_log_dir()
            .to_string_lossy()
            .to_string(),
    };
    serde_json::to_value(status).unwrap_or(serde_json::Value::Null)
}

async fn web_settings_value(
    state: &WebAdminState,
) -> Result<serde_json::Value, WebCommandError> {
    let data = command_data(dispatch_web_data(Data::GetLoginPreferences, state).await?)?;
    Ok(serde_json::json!({
        "auto_start": data.get("auto_start").and_then(|value| value.as_bool()).unwrap_or(false),
        "remember_me": data.get("remember_me").and_then(|value| value.as_bool()).unwrap_or(false),
        "auto_login": data.get("auto_login").and_then(|value| value.as_bool()).unwrap_or(false),
        "version": client_version(),
    }))
}

/// 浏览器端设置 Windows/macOS 服务的启动类型，不涉及 GUI/notifier 的用户级自启项。
/// 服务进程已有足够权限；不能走
/// runas 提权回退——服务会话内 UAC 弹窗不可见，只会挂起等待。
#[cfg(not(target_os = "linux"))]
fn set_service_auto_start_type(enabled: bool) -> anyhow::Result<()> {
    #[cfg(windows)]
    {
        if enabled {
            crate::service_control::direct::enable_service()
        } else {
            crate::service_control::direct::disable_service()
        }
    }
    #[cfg(not(windows))]
    {
        if enabled {
            crate::service_control::enable_service()
        } else {
            crate::service_control::disable_service()
        }
    }
}

async fn set_web_auto_start(
    enabled: bool,
    state: &WebAdminState,
) -> Result<serde_json::Value, WebCommandError> {
    #[cfg(target_os = "linux")]
    return dispatch_web_data(Data::SetAutoStartConfig { enabled }, state)
        .await
        .map(|_| serde_json::Value::Null);

    #[cfg(not(target_os = "linux"))]
    {
        update_auto_start_with(
            enabled,
            set_service_auto_start_type,
            dispatch_web_data(Data::SetAutoStartConfig { enabled }, state),
        )
        .await
    }
}

#[cfg(not(target_os = "linux"))]
async fn update_auto_start_with(
    enabled: bool,
    set_type: impl Fn(bool) -> anyhow::Result<()>,
    save: impl std::future::Future<Output = Result<Data, WebCommandError>>,
) -> Result<serde_json::Value, WebCommandError> {
    set_type(enabled).map_err(|err| err.to_string())?;
    if let Err(err) = save.await {
        // 状态持久化失败则回滚服务启动类型，避免开关与实际自启状态漂移
        if let Err(rollback) = set_type(!enabled) {
            error!("[WebAdmin] auto start rollback failed: {}", rollback);
        }
        return Err(err);
    }
    Ok(serde_json::Value::Null)
}

fn web_service_info() -> WebServiceInfo {
    match query_service_status() {
        Ok(status) => WebServiceInfo {
            installed: status.installed,
            running: status.running,
            enabled: status.enabled,
            raw_state: status.raw_state,
            pid: Some(std::process::id()),
        },
        Err(err) => WebServiceInfo {
            installed: true,
            running: true,
            enabled: false,
            raw_state: format!("query failed: {}", err),
            pid: Some(std::process::id()),
        },
    }
}

fn client_version() -> String {
    std::env::var("P2PREMOTE_CLIENT_VERSION")
        .ok()
        .filter(|value| !value.trim().is_empty())
        .or_else(|| option_env!("P2PREMOTE_CLIENT_VERSION").map(|value| value.to_string()))
        .unwrap_or_else(|| env!("CARGO_PKG_VERSION").to_string())
}

fn arg_value<'a>(args: &'a serde_json::Value, names: &[&str]) -> Option<&'a serde_json::Value> {
    names.iter().find_map(|name| args.get(*name))
}

fn arg_string(args: &serde_json::Value, names: &[&str]) -> Result<String, String> {
    arg_value(args, names)
        .and_then(|value| value.as_str())
        .map(|value| value.to_string())
        .ok_or_else(|| format!("missing string argument: {}", names.join("/")))
}

fn arg_optional_string(args: &serde_json::Value, names: &[&str]) -> Option<String> {
    arg_value(args, names)
        .and_then(|value| value.as_str())
        .map(|value| value.to_string())
        .filter(|value| !value.is_empty())
}

fn arg_i64(args: &serde_json::Value, names: &[&str]) -> Result<i64, String> {
    arg_value(args, names)
        .and_then(|value| value.as_i64())
        .ok_or_else(|| format!("missing integer argument: {}", names.join("/")))
}

fn arg_bool(args: &serde_json::Value, names: &[&str]) -> Option<bool> {
    arg_value(args, names).and_then(|value| value.as_bool())
}

fn arg_string_array(args: &serde_json::Value, names: &[&str]) -> Option<Vec<String>> {
    arg_value(args, names).and_then(|value| {
        value.as_array().map(|items| {
            items
                .iter()
                .filter_map(|item| item.as_str())
                .map(str::trim)
                .filter(|item| !item.is_empty())
                .map(ToString::to_string)
                .collect()
        })
    })
}

fn web_first_trust_origin_allowed(headers: &HeaderMap) -> bool {
    let Some(origin) = headers.get("origin").and_then(|value| value.to_str().ok()) else {
        return false;
    };
    let Ok(uri) = origin.parse::<axum::http::Uri>() else {
        return false;
    };
    if uri.scheme_str() != Some("http") {
        return false;
    }
    web_origin_matches_host(&uri, headers)
}

fn web_origin_matches_host(uri: &axum::http::Uri, headers: &HeaderMap) -> bool {
    let Some(origin_host) = uri.host() else {
        return false;
    };
    let Some(host) = headers
        .get(header::HOST)
        .and_then(|value| value.to_str().ok())
    else {
        return false;
    };
    let Ok(host_uri) = format!("https://{host}").parse::<axum::http::Uri>() else {
        return false;
    };
    let Some(request_host) = host_uri.host() else {
        return false;
    };
    origin_host
        .trim_matches(|ch| matches!(ch, '[' | ']'))
        .eq_ignore_ascii_case(request_host.trim_matches(|ch| matches!(ch, '[' | ']')))
        && uri.port_u16() == host_uri.port_u16()
}

fn web_origin_allowed(headers: &HeaderMap) -> bool {
    let Some(origin) = headers.get("origin").and_then(|value| value.to_str().ok()) else {
        return false;
    };
    let Ok(uri) = origin.parse::<axum::http::Uri>() else {
        return false;
    };
    if uri.scheme_str() != Some("http") {
        return false;
    }
    let Some(origin_host) = uri.host() else {
        return false;
    };
    // 本机 Web UI 的来源 IP 已由 web_source_ip_guard 限制为 loopback。浏览器
    // 在 HTTP/2 下可能只提供 :authority，或以不同形式表示 Host 端口；因此
    // loopback Origin 不能再依赖 Host 做二次匹配。
    let origin_host = origin_host.trim_matches(|ch| matches!(ch, '[' | ']'));
    if matches!(origin_host, "127.0.0.1" | "localhost" | "::1") {
        return true;
    }

    // 远端 Web UI 仍要求 Origin 与 Host（含端口）精确一致。
    web_origin_matches_host(&uri, headers)
}

#[cfg(test)]
#[path = "web_admin_coverage_tests.rs"]
mod coverage_tests;

#[cfg(test)]
mod tests {
    #[test]
    fn flutter_transport_accepts_ui_commands_and_rejects_process_control() {
        assert!(super::flutter_web_command_allowed(
            &crate::control::Data::Status
        ));
        assert!(super::flutter_web_command_allowed(
            &crate::control::Data::SaveConnectionPreferences {
                prefer_ipv6: true,
                prefer_tcp: false,
                bypass_virtual_nic: None,
            }
        ));
        assert!(!super::flutter_web_command_allowed(
            &crate::control::Data::ShutdownGracefully
        ));
        assert!(!super::flutter_web_command_allowed(
            &crate::control::Data::Handshake {
                secret: String::new(),
            }
        ));
    }
    use super::*;
    use axum::http::{HeaderMap, HeaderValue};

    #[test]
    fn setting_commands_reject_missing_or_wrong_boolean_arguments() {
        for args in [
            serde_json::json!({"targetDeviceId": 42}),
            serde_json::json!({"targetDeviceId": 42, "enabled": "false"}),
        ] {
            assert!(command_args::<SetAutoKeepArgs>(args).is_err());
        }
        let args: SetAutoKeepArgs =
            command_args(serde_json::json!({"target_device_id": 42, "enabled": false})).unwrap();
        assert!(!args.enabled);
        assert_eq!(args.target_device_id, 42);
        assert!(command_args::<LanAccessArgs>(
            serde_json::json!({"enabled": false, "cidrs": [42]})
        )
        .is_err());
    }

    #[test]
    fn browser_response_preserves_structured_service_errors() {
        let error = command_data(Data::CommandResponse {
            ok: false,
            message: "diagnostic may change".into(),
            error: Some(crate::control::CommandError::new(
                "NETWORK_DNS_FAILED",
                true,
            )),
            status: None,
            data: None,
        })
        .unwrap_err();
        assert_eq!(
            serde_json::to_value(error).unwrap(),
            serde_json::json!({
                "code": "NETWORK_DNS_FAILED",
                "message": "diagnostic may change",
                "retryable": true
            })
        );
    }

    fn headers_with_origin(origin: &str) -> HeaderMap {
        let mut headers = HeaderMap::new();
        headers.insert("origin", HeaderValue::from_str(origin).unwrap());
        let uri: axum::http::Uri = origin.parse().unwrap();
        headers.insert(
            "host",
            HeaderValue::from_str(uri.authority().unwrap().as_str()).unwrap(),
        );
        headers
    }

    #[test]
    fn http_web_session_cookie_is_accepted_by_remote_browsers() {
        let cookie = session_cookie_value("token", WEB_SESSION_MAX_AGE.as_secs());
        assert!(cookie.contains("HttpOnly"));
        assert!(cookie.contains("SameSite=Strict"));
        assert!(!cookie.contains("Secure"));
    }

    #[test]
    fn web_origin_accepts_matching_http_host() {
        assert!(web_origin_allowed(&headers_with_origin(
            "http://127.0.0.1:48058"
        )));
        assert!(web_origin_allowed(&headers_with_origin(
            "http://localhost:48130"
        )));
        assert!(web_origin_allowed(&headers_with_origin(
            "http://[::1]:48083"
        )));
        let mut loopback_with_rewritten_host = headers_with_origin("http://127.0.0.1:48083");
        loopback_with_rewritten_host.insert("host", HeaderValue::from_static("127.0.0.1"));
        assert!(web_origin_allowed(&loopback_with_rewritten_host));
        let mut loopback_with_different_host_port = headers_with_origin("http://127.0.0.1:48083");
        loopback_with_different_host_port
            .insert("host", HeaderValue::from_static("127.0.0.1:48084"));
        assert!(web_origin_allowed(&loopback_with_different_host_port));
    }

    #[test]
    fn web_origin_rejects_mismatched_hosts_and_https() {
        assert!(!web_origin_allowed(&headers_with_origin(
            "https://example.com:48083"
        )));
        let mut remote = headers_with_origin("http://example.com:48083");
        remote.insert("host", HeaderValue::from_static("example.com:48083"));
        assert!(web_origin_allowed(&remote));
        remote.insert("host", HeaderValue::from_static("example.com:48084"));
        assert!(!web_origin_allowed(&remote));
    }

    #[test]
    fn source_allowlist_accepts_loopback_mapped_loopback_and_configured_ip() {
        let security = WebSecurityState::from_values(Some("192.0.2.191"), Some("1")).unwrap();
        assert!(security.source_allowed("127.0.0.1".parse().unwrap()));
        assert!(security.source_allowed("::ffff:127.0.0.1".parse().unwrap()));
        assert!(security.source_allowed("192.0.2.191".parse().unwrap()));
        assert!(!security.source_allowed("192.0.2.58".parse().unwrap()));
    }

    #[test]
    fn session_is_bound_to_source_and_expires_when_idle() {
        let security = WebSecurityState::from_values(Some("192.0.2.191"), Some("1")).unwrap();
        let now = Instant::now();
        security.replace_session(WebSession {
            token: "token".to_string(),
            source_ip: "192.0.2.191".parse().unwrap(),
            created_at: now,
            last_active_at: now,
        });
        assert!(security.session_token_valid("token", "192.0.2.191".parse().unwrap(), false));
        assert!(!security.session_token_valid("token", "192.0.2.58".parse().unwrap(), false));
        security.session.lock().as_mut().unwrap().last_active_at =
            now - WEB_SESSION_IDLE - Duration::from_secs(1);
        assert!(!security.session_token_valid("token", "192.0.2.191".parse().unwrap(), false));
    }

    #[test]
    fn a_new_web_session_replaces_the_previous_session() {
        let security = WebSecurityState::from_values(Some("192.0.2.191"), Some("1")).unwrap();
        let now = Instant::now();
        for token in ["first", "second"] {
            security.replace_session(WebSession {
                token: token.to_string(),
                source_ip: "192.0.2.191".parse().unwrap(),
                created_at: now,
                last_active_at: now,
            });
        }
        assert!(!security.session_token_valid("first", "192.0.2.191".parse().unwrap(), false));
        assert!(security.session_token_valid("second", "192.0.2.191".parse().unwrap(), false));
    }

    #[test]
    fn remote_access_requires_valid_cidr_and_non_empty_code() {
        assert!(WebSecurityState::from_values(Some("192.0.2.191"), Some("1")).is_ok());
        let subnet = WebSecurityState::from_values(Some("192.0.2.0/24"), Some("1")).unwrap();
        assert!(subnet.source_allowed("192.0.2.191".parse().unwrap()));
        assert!(!subnet.source_allowed("192.0.3.1".parse().unwrap()));
        assert!(subnet.source_allowed("127.0.0.1".parse().unwrap()));
        assert!(WebSecurityState::from_values(Some("192.0.2.191"), None).is_err());
        let wildcard = WebSecurityState::from_values(Some("0.0.0.0"), Some("1")).unwrap();
        assert!(wildcard.source_allowed("192.0.2.191".parse().unwrap()));
        assert!(!wildcard.source_allowed("2001:db8::1".parse().unwrap()));
        assert!(WebSecurityState::from_values(Some("not-an-ip"), Some("1")).is_err());
        assert!(WebSecurityState::from_values(None, Some("1")).is_ok());
    }

    #[test]
    fn persisted_security_code_hash_round_trips_and_legacy_plaintext_still_loads() {
        let expected = hash_security_code("safe-code");
        let encoded = encode_security_code_hash(&expected);
        assert_eq!(parse_persisted_security_code(&encoded).unwrap(), expected);
        assert_eq!(
            parse_persisted_security_code("safe-code").unwrap(),
            expected
        );
        assert!(parse_persisted_security_code("sha256:not-hex").is_err());
    }

    #[test]
    fn web_access_config_accepts_and_normalizes_ipv4_cidr() {
        assert_eq!(parse_web_access_config("local", Some("10.0.0.8")), Ok(None));
        assert_eq!(
            parse_web_access_config("remote", Some(" 10.0.0.8 ")),
            Ok(Some("10.0.0.8/32".to_string()))
        );
        assert_eq!(
            parse_web_access_config("remote", Some("0.0.0.0")),
            Ok(Some("0.0.0.0/0".to_string()))
        );
        assert_eq!(
            parse_web_access_config("remote", Some("192.168.1.25/24")),
            Ok(Some("192.168.1.0/24".to_string()))
        );
    }

    #[test]
    fn web_access_config_rejects_invalid_remote_addresses() {
        for value in [
            None,
            Some(""),
            Some("127.0.0.1"),
            Some("::1"),
            Some("224.0.0.1"),
            Some("255.255.255.255"),
        ] {
            assert_eq!(
                parse_web_access_config("remote", value),
                Err("invalid_allowed_ip")
            );
        }
        assert_eq!(
            parse_web_access_config("unknown", Some("10.0.0.8")),
            Err("invalid_access_mode")
        );
    }

    #[test]
    fn first_trust_claim_requires_pending_bootstrap_and_first_comer_wins() {
        let fresh = WebSecurityState::from_values(None, None).unwrap();
        let remote: IpAddr = "192.168.31.23".parse().unwrap();
        let other: IpAddr = "192.168.31.99".parse().unwrap();

        // 开关关闭与 loopback 来源都不认领首次信任。
        assert!(!fresh.claim_first_trust_bootstrap_with(remote, false));
        assert!(!fresh.claim_first_trust_bootstrap_with("127.0.0.1".parse().unwrap(), true));

        assert!(fresh.claim_first_trust_bootstrap_with(remote, true));
        assert!(fresh.allowed_remote_ip.lock().is_none());
        assert!(fresh.security_code_hash.lock().is_none());
        // 认领后引导窗口仍保持打开（部署依旧无码无白名单），但信任只属于
        // 首个来源：其他远程来源被拒，认领者继续放行。
        assert!(fresh.first_trust_bootstrap_window_open());
        assert!(!fresh.claim_first_trust_bootstrap_with(other, true));
        assert!(fresh.claim_first_trust_bootstrap_with(remote, true));

        // 已配置安全码或白名单的部署不进入引导窗口。
        let with_code = WebSecurityState::from_values(None, Some("1234")).unwrap();
        assert!(!with_code.claim_first_trust_bootstrap_with(remote, true));
        let with_allowed = WebSecurityState::from_values(Some("10.0.0.8"), Some("1234")).unwrap();
        assert!(!with_allowed.claim_first_trust_bootstrap_with(remote, true));
    }

    #[test]
    fn first_trust_bootstrap_client_cannot_use_admin_session_without_code() {
        let security = WebSecurityState::from_values(None, None).unwrap();
        let remote: IpAddr = "192.168.31.23".parse().unwrap();
        let other: IpAddr = "192.168.31.99".parse().unwrap();
        assert!(security.claim_first_trust_bootstrap_with(remote, true));

        let headers = HeaderMap::new();
        assert!(security.first_trust_trusted(remote));
        assert!(!security.session_valid(&headers, remote, false));
        assert!(security.session_valid(&headers, "127.0.0.1".parse().unwrap(), false));
        // 未认领的其他来源在无码状态下仍然被拒。
        assert!(!security.session_valid(&headers, other, false));

        // 设置安全码后（引导完成），无码分支不再生效，回到会话校验路径。
        *security.security_code_hash.lock() = Some(hash_security_code("1234"));
        assert!(!security.session_valid(&headers, remote, false));
    }

    #[test]
    fn first_trust_only_exposes_page_and_setup_endpoints() {
        assert!(first_trust_path_allowed(&Method::GET, "/"));
        assert!(first_trust_path_allowed(&Method::GET, "/assets/index.js"));
        assert!(first_trust_path_allowed(
            &Method::GET,
            "/api/web-auth/status"
        ));
        assert!(first_trust_path_allowed(
            &Method::POST,
            "/api/web-auth/claim-first-trust"
        ));
        assert!(first_trust_path_allowed(
            &Method::POST,
            "/api/web-auth/complete-first-trust"
        ));
        assert!(!first_trust_path_allowed(
            &Method::POST,
            "/api/invoke/set_auto_start"
        ));
        assert!(!first_trust_path_allowed(&Method::GET, "/api/events"));
    }

    #[test]
    fn first_trust_requires_origin_matching_requested_host() {
        let remote = headers_with_origin("http://192.168.31.23:48083");
        assert!(web_first_trust_origin_allowed(&remote));
        let mut spoofed = headers_with_origin("http://127.0.0.1:48083");
        spoofed.insert("host", HeaderValue::from_static("192.168.31.23:48083"));
        assert!(!web_first_trust_origin_allowed(&spoofed));
    }
}
