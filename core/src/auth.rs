use crate::auth_http::send_authed;
use crate::config::{
    load_machine_config, update_machine_state, update_machine_state_and_commit,
    update_machine_state_if, MachineConfig,
};
use crate::http::{shared_client, ApiResponse};
use anyhow::{anyhow, Result};
use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use std::fmt;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserInfo {
    pub user_id: i64,
    pub username: String,
    pub email: String,
    #[serde(default)]
    pub member_level: Option<String>,
    #[serde(default)]
    pub member_expire_time: Option<String>,
    #[serde(default)]
    pub trial_start_time: Option<String>,
    #[serde(default)]
    pub trial_expire_time: Option<String>,
    #[serde(default)]
    pub trial_used: Option<bool>,
    #[serde(default)]
    pub trial_remaining_days: Option<i32>,
    #[serde(default)]
    pub is_pro: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuthBundle {
    pub access_token: String,
    pub refresh_token: String,
    pub expires_in: i64,
    pub user: UserInfo,
}

/// 邀请信息（/auth/invite 响应）
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InviteInfo {
    pub invite_code: String,
    pub invite_link: String,
}

type AuthEnvelope = ApiResponse<Option<AuthBundle>>;

const INVALID_SAVED_SESSION_CODES: &[i32] = &[401, 1001, 1004, 1005];

static GLOBAL_AUTH_SESSION_GENERATION: AtomicU64 = AtomicU64::new(0);

#[derive(Default)]
struct RefreshCache {
    last: Option<(u64, String, AuthBundle)>,
}

static AUTH_REFRESH_LOCK: Lazy<tokio::sync::Mutex<RefreshCache>> =
    Lazy::new(|| tokio::sync::Mutex::new(RefreshCache::default()));

/// 读取进程级认证会话代次（供未直接持有 SharedRuntimeState 的鉴权请求复用）。
pub fn current_auth_session_generation() -> u64 {
    GLOBAL_AUTH_SESSION_GENERATION.load(Ordering::Acquire)
}

/// 推进进程级认证会话代次（每次登录、登出、切换服务器或会话吊销时调用）。
pub fn bump_auth_session_generation() -> u64 {
    GLOBAL_AUTH_SESSION_GENERATION
        .fetch_add(1, Ordering::AcqRel)
        .wrapping_add(1)
}

/// 标记过时的会话异步结果（发起请求后会话已登出、换号或切换服务器）。
#[derive(Debug)]
pub struct StaleAuthSession;

impl fmt::Display for StaleAuthSession {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("auth session changed while request was in flight")
    }
}

impl std::error::Error for StaleAuthSession {}

pub fn is_stale_auth_session(error: &anyhow::Error) -> bool {
    error.downcast_ref::<StaleAuthSession>().is_some()
}

#[derive(Debug)]
pub struct InvalidSavedSession {
    pub code: i32,
    pub message: String,
}

impl fmt::Display for InvalidSavedSession {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            formatter,
            "saved auth session invalid: code={}, message={}",
            self.code, self.message
        )
    }
}

impl std::error::Error for InvalidSavedSession {}

pub fn is_invalid_saved_session(error: &anyhow::Error) -> bool {
    error.downcast_ref::<InvalidSavedSession>().is_some()
}

pub(crate) fn is_invalid_saved_session_code(code: i32) -> bool {
    INVALID_SAVED_SESSION_CODES.contains(&code)
}

fn current_locale() -> Option<String> {
    load_machine_config().ok().and_then(|config| config.locale)
}

#[derive(Debug, Serialize)]
struct LoginRequest<'a> {
    device_name: String,
    identifier: &'a str,
    password: &'a str,
}

#[derive(Debug, Serialize)]
struct RefreshRequest<'a> {
    refresh_token: &'a str,
}

#[derive(Debug, Serialize)]
struct RegisterRequest<'a> {
    username: &'a str,
    email: &'a str,
    password: &'a str,
    verification_code: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    invite_code: Option<&'a str>,
}

#[derive(Debug, Serialize)]
struct VerificationCodeRequest<'a> {
    email: &'a str,
    code_type: &'a str,
}

#[derive(Debug, Serialize)]
struct ResetPasswordRequest<'a> {
    email: &'a str,
    verification_code: &'a str,
    new_password: &'a str,
}

pub async fn send_verification_code(
    server_url: &str,
    email: &str,
    code_type: &str,
) -> Result<ApiResponse<Option<serde_json::Value>>> {
    let url = format!(
        "{}/api/v1/auth/verification-code",
        server_url.trim_end_matches('/')
    );
    let response = shared_client()
        .post(url)
        .json(&VerificationCodeRequest { email, code_type })
        .send()
        .await?;
    Ok(response.json().await?)
}

pub async fn reset_password_by_email_code(
    server_url: &str,
    email: &str,
    verification_code: &str,
    new_password: &str,
) -> Result<ApiResponse<Option<serde_json::Value>>> {
    let url = format!(
        "{}/api/v1/auth/reset-password",
        server_url.trim_end_matches('/')
    );
    let response = shared_client()
        .post(url)
        .json(&ResetPasswordRequest {
            email,
            verification_code,
            new_password,
        })
        .send()
        .await?;
    Ok(response.json().await?)
}

/// 使用邮件验证码注册用户。
///
/// 桌面窗口与 Web 管理界面共用此请求实现，确保服务地址和邀请代码处理一致。
pub async fn register_by_email_code(
    server_url: &str,
    username: &str,
    email: &str,
    password: &str,
    verification_code: &str,
    invite_code: Option<&str>,
) -> Result<ApiResponse<Option<serde_json::Value>>> {
    let invite_code = invite_code.map(str::trim).filter(|value| !value.is_empty());
    let url = format!(
        "{}/api/v1/auth/register/email",
        server_url.trim_end_matches('/')
    );
    let response = shared_client()
        .post(url)
        .json(&RegisterRequest {
            username,
            email,
            password,
            verification_code,
            invite_code,
        })
        .send()
        .await?;
    Ok(response.json().await?)
}

pub async fn login_and_persist(identifier: &str, password: &str) -> Result<AuthBundle> {
    let mut config = load_machine_config()?;
    let bundle = login(&config.server_url, identifier, password).await?;
    apply_auth_bundle(&mut config, &bundle);
    persist_login_and_commit(&config, || {
        bump_auth_session_generation();
    })?;
    Ok(bundle)
}

/// 原子持久化登录凭据并在 CONFIG_UPDATE_LOCK 内执行会话切换提交回调。
pub(crate) fn persist_login_and_commit(
    config: &MachineConfig,
    on_commit: impl FnOnce(),
) -> Result<()> {
    update_machine_state_and_commit(
        |state| {
            state.auth_token = config.auth_token.clone();
            state.refresh_token = config.refresh_token.clone();
            state.access_token_expires_at = config.access_token_expires_at;
            state.user_email = config.user_email.clone();
        },
        on_commit,
    )
}

pub async fn login(server_url: &str, identifier: &str, password: &str) -> Result<AuthBundle> {
    let client = shared_client();
    let url = format!("{}/api/v1/auth/login", server_url.trim_end_matches('/'));
    let response = client
        .post(url)
        .json(&LoginRequest {
            device_name: hostname::get()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned(),
            identifier,
            password,
        })
        .send()
        .await?;

    let envelope: AuthEnvelope = response.json().await?;
    if envelope.code != 0 {
        return Err(anyhow!(
            envelope.localized_error_message(current_locale().as_deref())
        ));
    }
    envelope
        .data
        .ok_or_else(|| anyhow!("login response missing data"))
}

pub async fn refresh_with_config(config: &mut MachineConfig) -> Result<AuthBundle> {
    let expected_generation = current_auth_session_generation();
    refresh_with_config_checked(config, || {
        current_auth_session_generation() == expected_generation
    })
    .await
}

/// 带会话代次核对与并发互斥的令牌刷新。
///
/// 1. 在 `AUTH_REFRESH_LOCK` 互斥下串行刷新，若同代次已有并发请求刚完成刷新则直接复用新令牌；
/// 2. 写回 `state.json` 前在 `CONFIG_UPDATE_LOCK` 内复核 `is_current()`，若期间发生登出、换号或切服，
///    则丢弃过时响应（无论成功或失败），返回 `StaleAuthSession`。
pub async fn refresh_with_config_checked<F>(
    config: &mut MachineConfig,
    is_current: F,
) -> Result<AuthBundle>
where
    F: Fn() -> bool,
{
    if !is_current() {
        return Err(anyhow!(StaleAuthSession));
    }

    let mut refresh_guard = AUTH_REFRESH_LOCK.lock().await;
    if !is_current() {
        return Err(anyhow!(StaleAuthSession));
    }

    let global_gen = current_auth_session_generation();
    let latest_config = load_machine_config().ok();

    if let Some((cached_gen, cached_server, cached_bundle)) = &refresh_guard.last {
        let same_session = *cached_gen == global_gen
            && crate::config::normalize_server_url(cached_server)
                == crate::config::normalize_server_url(&config.server_url);
        let caller_had_older_token =
            config.auth_token.as_deref() != Some(cached_bundle.access_token.as_str());
        let disk_matches_cache = latest_config
            .as_ref()
            .and_then(|cfg| cfg.auth_token.as_deref())
            == Some(cached_bundle.access_token.as_str());
        if same_session && caller_had_older_token && disk_matches_cache {
            let bundle = cached_bundle.clone();
            apply_auth_bundle(config, &bundle);
            return Ok(bundle);
        }
    }

    // 锁内复读磁盘上的最新 refresh_token，避免旧请求携带已被轮换掉的 refresh_token 再次刷新。
    if let Some(latest) = latest_config.as_ref() {
        if crate::config::normalize_server_url(&latest.server_url)
            == crate::config::normalize_server_url(&config.server_url)
            && latest.refresh_token.is_some()
        {
            if latest.refresh_token != config.refresh_token {
                config.refresh_token = latest.refresh_token.clone();
            }
        }
    }

    let refresh_token = config
        .refresh_token
        .clone()
        .ok_or_else(|| anyhow!("missing refresh token"))?;
    let result = refresh(&config.server_url, refresh_token.as_str()).await;
    if !is_current() {
        return Err(anyhow!(StaleAuthSession));
    }
    let bundle = result?;
    let mut updated = config.clone();
    apply_auth_bundle(&mut updated, &bundle);
    let persisted = persist_auth_credentials_if(&updated, &is_current)?;
    if !persisted {
        return Err(anyhow!(StaleAuthSession));
    }
    *config = updated;
    refresh_guard.last = Some((global_gen, config.server_url.clone(), bundle.clone()));
    Ok(bundle)
}

pub async fn login_sessions(config: &mut MachineConfig) -> Result<serde_json::Value> {
    let url = format!(
        "{}/api/v1/auth/sessions",
        config.server_url.trim_end_matches('/')
    );
    let client = shared_client();
    let response = send_authed(config, |token| client.get(&url).bearer_auth(token)).await?;
    let mut envelope: ApiResponse<serde_json::Value> = serde_json::from_str(&response.body)?;
    if !response.status.is_success() || envelope.code != 0 {
        return Err(anyhow!(
            envelope.localized_error_message(config.locale.as_deref())
        ));
    }
    Ok(envelope.data["sessions"].take())
}

pub async fn revoke_current(config: &mut MachineConfig) -> Result<()> {
    revoke_session(config, "current").await
}

fn validate_revoke_target(id: &str) -> Result<()> {
    if matches!(id, "current" | "others") {
        return Ok(());
    }
    if let Some(raw_device_id) = id.strip_prefix("device:") {
        if raw_device_id
            .bytes()
            .next()
            .is_some_and(|b| b.is_ascii_digit() && b != b'0')
            && raw_device_id.bytes().all(|b| b.is_ascii_digit())
            && raw_device_id.parse::<i64>().is_ok_and(|v| v > 0)
        {
            return Ok(());
        }
        return Err(anyhow!("invalid device session target: {id}"));
    }
    uuid::Uuid::parse_str(id)?;
    Ok(())
}

pub async fn revoke_session(config: &mut MachineConfig, id: &str) -> Result<()> {
    validate_revoke_target(id)?;
    let url = format!(
        "{}/api/v1/auth/sessions/{id}/revoke",
        config.server_url.trim_end_matches('/')
    );
    let client = shared_client();
    let response = send_authed(config, |token| client.post(&url).bearer_auth(token)).await?;
    if !response.status.is_success() {
        return Err(anyhow!("logout failed: {}", response.status));
    }
    Ok(())
}

pub async fn refresh(server_url: &str, refresh_token: &str) -> Result<AuthBundle> {
    let client = shared_client();
    let url = format!("{}/api/v1/auth/refresh", server_url.trim_end_matches('/'));
    let response = client
        .post(url)
        .json(&RefreshRequest { refresh_token })
        .send()
        .await?;

    let envelope: AuthEnvelope = response.json().await?;
    if envelope.code != 0 {
        let message = envelope.localized_error_message(current_locale().as_deref());
        if is_invalid_saved_session_code(envelope.code) {
            return Err(anyhow!(InvalidSavedSession {
                code: envelope.code,
                message,
            }));
        }
        return Err(anyhow!(message));
    }
    envelope
        .data
        .ok_or_else(|| anyhow!("refresh response missing data"))
}

pub fn apply_auth_bundle(config: &mut MachineConfig, bundle: &AuthBundle) {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or_default();
    config.auth_token = Some(bundle.access_token.clone());
    config.refresh_token = Some(bundle.refresh_token.clone());
    config.access_token_expires_at = Some(now + bundle.expires_in);
    config.user_email = Some(bundle.user.email.clone());
}

fn persist_auth_credentials_if(
    config: &MachineConfig,
    is_current: impl FnOnce() -> bool,
) -> Result<bool> {
    update_machine_state_if(is_current, |state| {
        state.auth_token = config.auth_token.clone();
        state.refresh_token = config.refresh_token.clone();
        state.access_token_expires_at = config.access_token_expires_at;
        state.user_email = config.user_email.clone();
    })
}

#[allow(dead_code)]
fn persist_auth_credentials(config: &MachineConfig) -> Result<()> {
    update_machine_state(|state| {
        state.auth_token = config.auth_token.clone();
        state.refresh_token = config.refresh_token.clone();
        state.access_token_expires_at = config.access_token_expires_at;
        state.user_email = config.user_email.clone();
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refresh_session_codes_include_old_and_new_servers() {
        for code in [401, 1001, 1004, 1005] {
            assert!(is_invalid_saved_session_code(code));
        }
        for code in [0, 400, 500, 1002] {
            assert!(!is_invalid_saved_session_code(code));
        }
    }

    #[test]
    fn typed_invalid_session_survives_anyhow_wrapping() {
        let error = anyhow!(InvalidSavedSession {
            code: 1004,
            message: "invalid token".to_string(),
        })
        .context("refresh failed");
        assert!(is_invalid_saved_session(&error));
    }

    #[tokio::test]
    async fn stale_refresh_success_and_failure_are_discarded_when_session_changes() {
        use std::sync::atomic::AtomicBool;
        use std::sync::Arc;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::sync::Notify;

        for response_body in [
            r#"{"code":0,"msg":"ok","data":{"access_token":"old-new-access","refresh_token":"old-new-refresh","expires_in":3600,"user":{"user_id":1,"username":"old","email":"old@example.com"}}}"#,
            r#"{"code":1004,"msg":"invalid token","data":null}"#,
        ] {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            let request_arrived = Arc::new(Notify::new());
            let release_response = Arc::new(Notify::new());
            let arrived_server = request_arrived.clone();
            let release_server = release_response.clone();
            let body = response_body.to_string();

            let server = tokio::spawn(async move {
                let (mut socket, _) = listener.accept().await.unwrap();
                let mut buf = [0u8; 2048];
                let _ = socket.read(&mut buf).await;
                arrived_server.notify_one();
                release_server.notified().await;
                let http_resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = socket.write_all(http_resp.as_bytes()).await;
            });

            let is_current = Arc::new(AtomicBool::new(true));
            let is_current_check = is_current.clone();
            let mut config = MachineConfig::default();
            config.server_url = format!("http://{addr}");
            config.auth_token = Some("old-access".to_string());
            config.refresh_token = Some("old-refresh".to_string());

            let refresh_task = tokio::spawn(async move {
                let res = refresh_with_config_checked(&mut config, || {
                    is_current_check.load(Ordering::Acquire)
                })
                .await;
                (res, config)
            });

            request_arrived.notified().await;
            // 在 HTTP 刷新请求返回前模拟登出/换号导致代次失效
            is_current.store(false, Ordering::Release);
            release_response.notify_one();

            let (res, config) = refresh_task.await.unwrap();
            server.await.unwrap();
            let err = res.expect_err("stale refresh must be discarded");
            assert!(is_stale_auth_session(&err), "expected StaleAuthSession, got {err}");
            assert_eq!(config.auth_token.as_deref(), Some("old-access"));
            assert_eq!(config.refresh_token.as_deref(), Some("old-refresh"));
        }
    }

    #[test]
    fn revoke_target_accepts_device_ids_uuids_and_keywords() {
        for valid in [
            "current",
            "others",
            "device:123",
            "550e8400-e29b-41d4-a716-446655440000",
        ] {
            assert!(validate_revoke_target(valid).is_ok(), "should accept {valid}");
        }
        for invalid in [
            "",
            "device:",
            "device:0",
            "device:01",
            "device:-1",
            "device:abc",
            "../others",
            "not-a-uuid",
        ] {
            assert!(validate_revoke_target(invalid).is_err(), "should reject {invalid}");
        }
    }
}

// ---- 带令牌的认证信息查询（走 send_authed 自动刷新）----

/// /auth/profile 响应数据
type ProfileEnvelope = ApiResponse<Option<ProfileData>>;
#[derive(Deserialize)]
struct ProfileData {
    user: UserInfo,
}

/// /auth/invite 响应数据
type InviteEnvelope = ApiResponse<Option<InviteInfo>>;

/// 获取当前用户资料（GET /auth/profile）。
///
/// 走 send_authed，遇令牌失效自动刷新重试一次。
pub async fn fetch_profile(config: &mut MachineConfig) -> Result<UserInfo> {
    let url = format!(
        "{}/api/v1/auth/profile",
        config.server_url.trim_end_matches('/')
    );
    let client = shared_client();
    let resp = send_authed(config, |token| {
        client
            .get(&url)
            .header("Authorization", format!("Bearer {}", token))
    })
    .await?;
    let envelope: ProfileEnvelope = serde_json::from_str(&resp.body)
        .map_err(|e| anyhow!("invalid profile response body={}: {}", resp.body, e))?;
    if envelope.code != 0 {
        return Err(anyhow!(
            envelope.localized_error_message(config.locale.as_deref())
        ));
    }
    envelope
        .data
        .map(|d| d.user)
        .ok_or_else(|| anyhow!("profile response missing data"))
}

/// 获取邀请信息（GET /auth/invite）。
///
/// 走 send_authed，遇令牌失效自动刷新重试一次。
pub async fn fetch_invite_info(config: &mut MachineConfig) -> Result<InviteInfo> {
    let url = format!(
        "{}/api/v1/auth/invite",
        config.server_url.trim_end_matches('/')
    );
    let client = shared_client();
    let resp = send_authed(config, |token| {
        client
            .get(&url)
            .header("Authorization", format!("Bearer {}", token))
    })
    .await?;
    let envelope: InviteEnvelope = serde_json::from_str(&resp.body)
        .map_err(|e| anyhow!("invalid invite response body={}: {}", resp.body, e))?;
    if envelope.code != 0 {
        return Err(anyhow!(
            envelope.localized_error_message(config.locale.as_deref())
        ));
    }
    envelope
        .data
        .ok_or_else(|| anyhow!("invite response missing data"))
}
