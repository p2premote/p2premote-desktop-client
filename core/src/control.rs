//! IPC 控制协议 — 所有消息统一走 Data enum
//!
//! 跨平台抽象：Windows 用 named pipe，Unix 用 Unix domain socket
//!
//! 协议流程：
//! 1. 客户端连接 IPC 端点
//! 2. 客户端发送 Data::Handshake { secret }
//! 3. 服务端验证后回复 Data::CommandResponse
//! 4. 双方在持久连接上互发 Data 消息（长度前缀帧 + JSON）

use crate::auto_keep::AutoKeepStatus;
use crate::bytes_codec::BytesCodec;
use crate::config::derive_control_secret;
use crate::device::DeviceInfo;
use crate::p2p::ActiveStartResult;
use crate::subnet_router::LanMode;
use anyhow::{anyhow, Context, Result};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use std::time::Duration;
use tokio::time::timeout;
use tokio_util::codec::Framed;

#[cfg(test)]
#[path = "control_coverage_tests.rs"]
mod coverage_tests;

// ---- 平台 IPC 路径 ----

#[cfg(windows)]
pub const IPC_ENDPOINT: &str = r"\\.\pipe\p2premote-service-control";

#[cfg(not(windows))]
pub fn ipc_socket_path() -> std::path::PathBuf {
    crate::config::platform_run_dir().join("p2premote-service.sock")
}

// ---- 消息定义 ----

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommandError {
    pub code: String,
    pub retryable: bool,
}

impl CommandError {
    pub fn new(code: &str, retryable: bool) -> Self {
        Self {
            code: code.into(),
            retryable,
        }
    }

    /// Compatibility boundary for commands still returning diagnostic strings.
    pub fn from_legacy_message(message: &str) -> Option<Self> {
        let value = message.to_lowercase();
        let code = if value.contains("pro 会员或试用已到期")
            || value.contains("pro membership or trial has expired")
        {
            "MEMBERSHIP_EXPIRED_DEVICE_LIMIT"
        } else if value.contains("saved")
            && value.contains("session")
            && (value.contains("expired") || value.contains("invalid"))
        {
            "AUTH_SAVED_SESSION_EXPIRED"
        } else if value.contains("invalid token")
            || value.contains("invalid credential")
            || value.contains("unauthorized")
            || value.contains("session expired")
        {
            "AUTH_SESSION_EXPIRED"
        } else if value.contains("permission denied")
            || value.contains("access denied")
            || value.contains("authorization check failed")
        {
            "SERVICE_PERMISSION_DENIED"
        } else if value.contains("service")
            && (value.contains("not installed") || value.contains("installation is incomplete"))
        {
            "SERVICE_NOT_INSTALLED"
        } else if value.contains("service") && value.contains("disabled") {
            "SERVICE_DISABLED"
        } else if value.contains("service")
            && (value.contains("not ready") || value.contains("unavailable"))
            || value.contains("no persistent connection")
        {
            "SERVICE_NOT_READY"
        } else if value.contains("timed out") || value.contains("timeout") || value.contains("超时")
        {
            "NETWORK_TIMEOUT"
        } else if value.contains("dns")
            || value.contains("name or service not known")
            || value.contains("failed to lookup address")
            || value.contains("域名解析")
        {
            "NETWORK_DNS_FAILED"
        } else if value.contains("offline")
            || value.contains("network is unreachable")
            || value.contains("not connected to a network")
            || value.contains("网络不可用")
            || value.contains("设备不在线")
        {
            "NETWORK_OFFLINE"
        } else if value.contains("connection refused")
            || value.contains("connection reset")
            || value.contains("failed to connect")
            || value.contains("error sending request")
            || value.contains("无法连接服务器")
            || value.contains("网络请求失败")
        {
            "NETWORK_REQUEST_FAILED"
        } else {
            return None;
        };
        Some(Self::new(
            code,
            !code.starts_with("AUTH_")
                && !matches!(
                    code,
                    "SERVICE_PERMISSION_DENIED"
                        | "SERVICE_NOT_INSTALLED"
                        | "SERVICE_DISABLED"
                        | "MEMBERSHIP_EXPIRED_DEVICE_LIMIT"
                ),
        ))
    }

    pub fn from_error(error: &anyhow::Error) -> Option<Self> {
        let code = crate::error::code_of(error);
        if code != crate::error::ErrorCode::RuntimeExecutionUnclassified {
            return Some(Self::new(code.as_str(), crate::error::retry_attempt(&code)));
        }
        if crate::auth::is_invalid_saved_session(error) {
            return Some(Self::new("AUTH_SAVED_SESSION_EXPIRED", false));
        }
        if error
            .downcast_ref::<reqwest::Error>()
            .is_some_and(|error| error.is_timeout())
        {
            return Some(Self::new("NETWORK_TIMEOUT", true));
        }
        Self::from_legacy_message(&error.to_string())
    }
}

/// IPC 消息（tagged enum 序列化，双向统一）
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "t", content = "c")]
pub enum Data {
    // --- 握手 ---
    Handshake {
        secret: String,
    },

    // --- 客户端 → 服务端命令 ---
    Ping,
    Status,
    RegisterDevice,
    StartActiveTunnelJob {
        peer_device_id: i64,
        peer_device_uuid: String,
        #[serde(default)]
        connect_code: Option<String>,
        #[serde(default)]
        temporary_password: Option<String>,
        #[serde(default)]
        lan_cidrs: Vec<String>,
    },
    StartAnonymousActiveTunnelJob {
        connect_code: String,
        temporary_password: String,
    },
    StopActiveTunnelJob {
        peer_device_id: i64,
    },
    StartDesktopSession {
        peer_device_id: i64,
        /// Optional per-device connection target. This never changes RustDeskTiny's listener.
        #[serde(default)]
        rustdesk_tiny_port: Option<u16>,
    },
    ApproveInboundTunnel {
        attempt_id: String,
    },
    RejectInboundTunnel {
        attempt_id: String,
    },
    RefreshTunnelStatus,
    RefreshNetworkInfo,
    ReloadConfig,
    UpdateAuth,
    Logout,
    AcknowledgeDeviceIdentityNotification,
    StopTunnel {
        source_device_id: i64,
    },
    StopActiveTunnel {
        peer_device_id: i64,
    },
    DisconnectActiveTunnel {
        peer_device_id: i64,
        auto_keep_enabled: bool,
    },
    TestTunnelSpeed {
        peer_device_id: i64,
    },
    ShutdownGracefully,

    // --- 客户端 → 服务端：设备管理命令（统一由 service 持有 token 调服务器） ---
    GetDeviceList,
    UpdateDeviceAlias {
        device_id: i64,
        alias: String,
    },
    DeleteDevice {
        device_id: i64,
    },
    WakeDevice {
        device_id: i64,
    },
    SetDevicePassword {
        device_id: i64,
        password: String,
    },
    GenerateConnectCode {
        device_id: i64,
    },
    GetAutoKeepStatuses,
    SetAutoKeep {
        target_device_id: i64,
        enabled: bool,
    },
    MarkCurrentDeviceOffline,

    // --- 客户端 → 服务端：认证命令（统一由 service 持有令牌、负责续期） ---
    /// 登录：service 调 /auth/login 并持久化 token 到 machine config
    Login {
        identifier: String,
        password: String,
    },
    RegisterByEmailCode {
        username: String,
        email: String,
        password: String,
        verification_code: String,
        invite_code: Option<String>,
    },
    SendVerificationCode {
        email: String,
        purpose: String,
    },
    ResetPasswordByEmailCode {
        email: String,
        verification_code: String,
        new_password: String,
    },
    CheckUpdate {
        current_version: String,
    },
    /// 自动登录：service 用已保存 refresh token 恢复会话
    TryAutoLogin,
    /// 用户手动确认使用已保存的 refresh token 恢复会话。
    ResumeSavedSession {
        auto_login: bool,
    },
    /// 获取用户资料：service 调 /auth/profile（走 send_authed 自动刷新）
    GetUserProfile,
    GetLoginSessions,
    RevokeLoginSession { id: String },
    /// 获取邀请信息：service 调 /auth/invite
    GetInviteInfo,

    // --- 客户端 → 服务端：登录设置管理（machine config 受保护，UI 无权直接读写） ---
    /// 保存登录设置：service 仅保存 token 会话偏好，不持久化密码。
    SaveLoginSettings {
        identifier: String,
        remember_me: bool,
        auto_login: bool,
    },
    /// 读取保存的登录标识和自动登录偏好。
    GetSavedLogin,
    /// 读取登录偏好（remember_me / auto_login，用于设置页展示）
    GetLoginPreferences,
    /// 保存开机自启偏好。
    SetAutoStartConfig {
        enabled: bool,
    },
    /// 设置 UI 语言（"zh-CN" | "en"）。service 持久化到 MachineConfig.locale
    /// 并更新内存缓存 RuntimeStatus.locale，供后端 message 选词使用。
    SetLocale {
        locale: String,
    },
    /// 读取本机 wgvpn LAN 访问配置。
    GetWgvpnLanAccessConfig,
    GetServiceAccessPolicy,
    SaveServiceAccessPolicy {
        policy: crate::service_access::ServiceAccessPolicy,
    },
    /// 读取后台 service 内存中的防火墙拦截记录快照（最近 7 天，最多 512 条）。
    GetFirewallBlocks,
    /// 清空后台 service 内存中的防火墙拦截记录（不影响放行规则）。
    ClearFirewallBlocks,
    /// 原子放行某条被拦截的流量（最小权限并入访问控制规则）。
    AllowFirewallBlock {
        scope: String,
        #[serde(default)]
        dst_ip: String,
        protocol: String,
        #[serde(default)]
        port: u16,
        #[serde(default)]
        expected_any_rules: Vec<crate::service_access::AccessRule>,
    },
    /// 读取本机快捷服务目录及关联的入站/LAN 策略快照。
    GetPublishedServices,
    /// 保存本机快捷服务目录，可选执行已确认的入站规则或 LAN 网段联动。
    SavePublishedServices {
        services: Vec<crate::published_services::PublishedService>,
        #[serde(default)]
        adjustment: crate::published_services::RuleAdjustment,
    },
    GetConnectionPreferences,
    SaveConnectionPreferences {
        prefer_ipv6: bool,
        prefer_tcp: bool,
        #[serde(default)]
        bypass_virtual_nic: Option<bool>,
    },
    /// 保存本机 wgvpn LAN 访问配置。
    SaveWgvpnLanAccessConfig {
        enabled: bool,
        #[serde(default)]
        cidrs: Vec<String>,
    },
    /// 查询按需下载远程桌面组件（RustDeskTiny）的状态。
    GetDesktopComponentStatus,
    /// 启动远程桌面组件的按需下载、校验与静默安装/升级。
    InstallDesktopComponent,
    /// 取消正在进行的远程桌面组件下载。
    CancelDesktopComponentInstall,
    /// 卸载已安装的远程桌面组件并刷新设备能力。
    UninstallDesktopComponent,
    // --- 服务端 → 客户端：命令响应 ---
    CommandResponse {
        ok: bool,
        message: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<CommandError>,
        #[serde(default)]
        status: Option<RuntimeStatus>,
        /// 结构化响应数据（如设备列表 JSON）。
        /// #[serde(default)] 保证旧版本互通不受影响。
        #[serde(default)]
        data: Option<serde_json::Value>,
    },

    // --- 服务端 → 客户端：主动推送 ---
    StatusChanged(RuntimeStatus),
}

/// 运行时状态
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct RuntimeStatus {
    /// Identifies the current background-service process lifetime. A new value
    /// is generated on every service start so UIs can distinguish a page reload
    /// from a service restart without persisting credentials.
    #[serde(default)]
    pub service_session_id: String,
    pub logged_in: bool,
    pub device_id: Option<i64>,
    pub device_uuid: Option<String>,
    pub ws_connected: bool,
    pub last_heartbeat_at: Option<i64>,
    pub last_error: Option<String>,
    /// 本机设备注册失败的原因（如设备数达到账号上限）。None 表示注册成功
    /// 或尚未登录。登录成功但注册失败时 logged_in=true，UI 不能只靠
    /// last_error 展示（该字段只在登出场景被消费）。
    #[serde(default)]
    pub device_registration_error: Option<String>,
    #[serde(default)]
    pub device_identity_rebuilt: bool,
    #[serde(default)]
    pub device_identity_message: Option<String>,
    #[serde(default)]
    pub public_ip: Option<String>,
    #[serde(default)]
    pub public_ip_location: Option<String>,
    #[serde(default)]
    pub current_device: Option<DeviceInfo>,
    #[serde(default)]
    pub active_tunnel_jobs: Vec<TunnelJobStatus>,
    #[serde(default)]
    pub invite_temporary_password: Option<String>,
    /// wgvpn 已建立的会话列表（从 WGVPN_SESSIONS 映射）。
    #[serde(default)]
    pub wgvpn_sessions: Vec<WgvpnSessionStatus>,
    /// wgvpn 异步 job 状态（重试中的连接任务）。
    #[serde(default)]
    pub wgvpn_jobs: Vec<TunnelJobStatus>,
    #[serde(default)]
    pub tunnel_lifecycles: Vec<TunnelLifecycleStatus>,
    #[serde(default)]
    pub auto_keep_statuses: Vec<AutoKeepStatus>,
    /// Cross-account passive requests that have completed WG handshake and
    /// are waiting for an explicit local approval.
    #[serde(default)]
    pub pending_inbound_approvals: Vec<InboundApprovalStatus>,
    /// 当前 UI 语言（"zh-CN" | "en"）。None 表示尚未设置，前端兜底探测系统语言。
    #[serde(default)]
    pub locale: Option<String>,
    /// 按需托管的远程桌面组件（RustDeskTiny）实时安装与下载进度。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub desktop_component: Option<DesktopComponentStatus>,
}

/// 远程桌面组件（RustDeskTiny）按需安装状态快照。
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
#[serde(default)]
pub struct DesktopComponentStatus {
    pub supported: bool,
    pub unsupported_reason: Option<String>,
    pub installed: bool,
    pub service_running: bool,
    pub executable_path: Option<String>,
    pub target: String,
    pub installed_version: Option<String>,
    pub target_version: Option<String>,
    pub size_bytes: Option<u64>,
    pub update_available: bool,
    /// not_installed | downloading | verifying | installing | installed | uninstalling | failed
    pub state: String,
    pub downloaded_bytes: u64,
    pub total_bytes: Option<u64>,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TunnelLifecycleState {
    NotEstablished,
    Connecting,
    Connected,
    Recovering,
    AwaitingApproval,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InboundApprovalStatus {
    pub attempt_id: String,
    pub source_user_id: i64,
    #[serde(default)]
    pub source_username: String,
    #[serde(default)]
    pub source_email: String,
    pub source_device_id: i64,
    #[serde(default)]
    pub source_device_name: String,
    #[serde(default)]
    pub source_device_alias: String,
    pub requested_at: i64,
    pub expires_at: i64,
    #[serde(default)]
    pub lan_cidrs: Vec<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TunnelLifecycleRole {
    Active,
    Passive,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TunnelLastResult {
    None,
    UserDisconnected,
    PeerDisconnected,
    AttemptFailed,
    HealthGraceExpired,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TunnelLifecycleStatus {
    pub peer_device_id: i64,
    #[serde(default)]
    pub source_user_id: i64,
    #[serde(default)]
    pub source_username: String,
    #[serde(default)]
    pub source_email: String,
    #[serde(default)]
    pub peer_device_name: String,
    #[serde(default)]
    pub peer_device_alias: String,
    #[serde(default)]
    pub peer_public_ip: String,
    pub role: TunnelLifecycleRole,
    pub state: TunnelLifecycleState,
    pub attempt: u8,
    pub max_attempts: u8,
    #[serde(default)]
    pub stage: Option<String>,
    #[serde(default)]
    pub virtual_ip: Option<String>,
    #[serde(default)]
    pub peer_virtual_ip: Option<String>,
    pub last_result: TunnelLastResult,
    #[serde(default)]
    pub error_code: Option<String>,
    #[serde(default)]
    pub message: Option<String>,
    #[serde(default)]
    pub health_failures: u8,
    #[serde(default)]
    pub health_grace_deadline: Option<i64>,
    /// 会话首次进入 Connected 状态的 Unix 时间戳。后续心跳/重连保留，不清零。
    /// 缺失时由前端回退到 updated_at。
    #[serde(default)]
    pub connected_at: Option<i64>,
    pub updated_at: i64,
}

/// 统一的隧道任务状态（审计 O-1：合并原 ActiveTunnelJobStatus 与 WgvpnJobStatus
/// 双轨）。两个集合语义不同——`active_tunnel_jobs` 是本机主动发起的建链任务、
/// `wgvpn_jobs` 是被动端的重试任务——但元素同构，共用本类型；轨专属字段以
/// `#[serde(default)]` 兼容：active 轨填 `peer_device_uuid`/`result`/
/// `tcp_retry_recommended`（is_active 恒 true），wgvpn 轨填 `is_active`
/// （其余为默认值）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TunnelJobStatus {
    #[serde(default)]
    pub error_code: String,
    #[serde(default)]
    pub peer_device_id: i64,
    #[serde(default)]
    pub peer_device_uuid: String,
    #[serde(default)]
    pub is_active: bool,
    pub state: TunnelJobState,
    pub attempt: u8,
    pub max_attempts: u8,
    pub message: String,
    #[serde(default)]
    pub result: Option<ActiveStartResult>,
    #[serde(default)]
    pub tcp_retry_recommended: bool,
    /// 主动打洞因真实网络条件失败，且任一端检测到对称型 NAT 时，引导用户查看改善指南。
    #[serde(default)]
    pub symmetric_nat_help_recommended: bool,
    #[serde(default)]
    pub network_help_available: bool,
    #[serde(default)]
    pub port_collision: bool,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TunnelJobState {
    Running,
    Waiting,
    Succeeded,
    Failed,
    Cancelled,
}

// ---- wgvpn 状态结构 ----

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum WgvpnHealthState {
    #[default]
    Connected,
    Degraded,
}

/// wgvpn 已建立会话的状态快照（推送给 UI / CLI status）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WgvpnSessionStatus {
    #[serde(default)]
    pub network: String,
    pub peer_device_id: i64,
    pub is_active: bool,
    pub virtual_ip: String,
    pub peer_virtual_ip: String,
    #[serde(default)]
    pub approval_pending: bool,
    pub peer_pubkey: String,
    pub tunnel_name: String,
    #[serde(default)]
    pub health_state: WgvpnHealthState,
    #[serde(default)]
    pub consecutive_failures: u8,
    #[serde(default)]
    pub health_grace_deadline: Option<i64>,
    /// 健康控制连接最近一次测得的往返延迟（毫秒）。首个样本前为空。
    #[serde(default)]
    pub latency_ms: Option<u32>,
    /// UDP 隧道最近最多 128 个 WireGuard 入站序号的估算丢包率（百分比）。
    #[serde(default)]
    pub rx_packet_loss_percent: Option<f64>,
    /// Windows 和 Linux TCP 隧道近期上行字节重传率（百分比）。
    #[serde(default)]
    pub tx_retransmit_percent: Option<f64>,
    /// WireGuard peer 累计接收/发送字节数。接口重建后从零开始。
    #[serde(default)]
    pub received_bytes: u64,
    #[serde(default)]
    pub transmitted_bytes: u64,
    #[serde(default)]
    pub local_forward_port: u16,
    #[serde(default)]
    pub exposed_lan_cidrs: Vec<String>,
    #[serde(default)]
    pub advertised_lan_routes: Vec<String>,
    #[serde(default)]
    pub lan_mode: LanMode,
    #[serde(default)]
    pub subnet_router_handle_id: String,
    #[serde(default)]
    pub userspace_wg_peer_handle: String,
    #[serde(default)]
    pub userspace_wg: bool,
    #[serde(default)]
    pub subnet_router_started: bool,
    #[serde(default)]
    pub subnet_tcp_sessions: u32,
    #[serde(default)]
    pub subnet_udp_sessions: u32,
    #[serde(default)]
    pub subnet_wg_rx_packets: u64,
    #[serde(default)]
    pub subnet_wg_tx_packets: u64,
    /// 用户态 WireGuard Bind 发送批次数，用于计算每批包数和定位逐包退化。
    /// （接收侧每次恰收 1 包，批数恒等于收包数，已于 2026-09-30 移除。）
    #[serde(default)]
    pub userspace_wg_tx_batches: u64,
    #[serde(default)]
    pub subnet_icmp_success: u64,
    #[serde(default)]
    pub subnet_icmp_failed: u64,
    #[serde(default)]
    pub subnet_rejected_flows: u64,
    #[serde(default)]
    pub subnet_last_error: String,
}

// ---- 连接封装 ----

/// IPC 连接 — 包装 Framed<stream, BytesCodec>，提供 send/next
pub struct Connection<T> {
    inner: Framed<T, BytesCodec>,
}

impl<T> Connection<T>
where
    T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin,
{
    /// 从任意流创建连接
    pub fn new(stream: T) -> Self {
        Self {
            inner: Framed::new(stream, BytesCodec::new()),
        }
    }

    /// 发送 Data
    pub async fn send(&mut self, data: &Data) -> Result<()> {
        let json = serde_json::to_vec(data).context("failed to serialize ipc data")?;
        self.inner
            .send(Bytes::from(json))
            .await
            .map_err(|e| anyhow!("ipc send failed: {}", e))
    }

    /// 读取下一帧并反序列化为 Data
    pub async fn next(&mut self) -> Result<Option<Data>> {
        match self.inner.next().await {
            Some(Ok(bytes)) => {
                let data: Data =
                    serde_json::from_slice(&bytes).context("failed to decode ipc data")?;
                Ok(Some(data))
            }
            Some(Err(e)) => Err(anyhow!("ipc read error: {}", e)),
            None => Ok(None),
        }
    }
}

// ---- 跨平台 IPC 流类型 ----

/// 拆分读写的组合类型，用于 trait object
pub struct ReadWrite<R, W> {
    pub read: R,
    pub write: W,
}

impl<R: tokio::io::AsyncRead + Unpin, W: tokio::io::AsyncWrite + Unpin> tokio::io::AsyncRead
    for ReadWrite<R, W>
{
    fn poll_read(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buf: &mut tokio::io::ReadBuf<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().read).poll_read(cx, buf)
    }
}

impl<R: tokio::io::AsyncRead + Unpin, W: tokio::io::AsyncWrite + Unpin> tokio::io::AsyncWrite
    for ReadWrite<R, W>
{
    fn poll_write(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buf: &[u8],
    ) -> std::task::Poll<std::io::Result<usize>> {
        std::pin::Pin::new(&mut self.get_mut().write).poll_write(cx, buf)
    }

    fn poll_flush(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().write).poll_flush(cx)
    }

    fn poll_shutdown(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().write).poll_shutdown(cx)
    }
}

/// 统一的 IPC 流类型
pub type IpcStream = ReadWrite<
    Box<dyn tokio::io::AsyncRead + Unpin + Send>,
    Box<dyn tokio::io::AsyncWrite + Unpin + Send>,
>;

fn to_ipc_stream<S>(stream: S) -> IpcStream
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static,
{
    let (read, write) = tokio::io::split(stream);
    ReadWrite {
        read: Box::new(read),
        write: Box::new(write),
    }
}

// ---- 客户端连接（跨平台） ----

/// 连接到 service IPC 端点并完成握手
pub async fn connect_with_handshake() -> Result<Connection<IpcStream>> {
    let secret = derive_control_secret();

    let stream = timeout(Duration::from_secs(10), connect_ipc_stream())
        .await
        .context("ipc connect timeout")??;

    let mut conn = Connection::new(stream);

    // 握手
    timeout(
        Duration::from_secs(10),
        conn.send(&Data::Handshake { secret }),
    )
    .await
    .context("ipc handshake send timeout")??;

    let ack = timeout(Duration::from_secs(10), conn.next())
        .await
        .context("ipc handshake response timeout")??
        .ok_or_else(|| anyhow!("no handshake response"))?;
    match ack {
        Data::CommandResponse { ok, message, .. } if !ok => {
            return Err(anyhow!("handshake rejected: {}", message));
        }
        Data::CommandResponse { .. } => {}
        _ => return Err(anyhow!("unexpected handshake response")),
    }

    Ok(conn)
}

#[cfg(windows)]
async fn connect_ipc_stream() -> Result<IpcStream> {
    use tokio::net::windows::named_pipe::ClientOptions;
    let client = ClientOptions::new()
        .open(IPC_ENDPOINT)
        .with_context(|| format!("failed to open control pipe {}", IPC_ENDPOINT))?;
    Ok(to_ipc_stream(client))
}

#[cfg(not(windows))]
async fn connect_ipc_stream() -> Result<IpcStream> {
    use tokio::net::UnixStream;
    let stream = UnixStream::connect(ipc_socket_path())
        .await
        .with_context(|| format!("failed to connect to unix socket {:?}", ipc_socket_path()))?;
    Ok(to_ipc_stream(stream))
}

// ---- 服务端 accept（跨平台） ----

#[cfg(windows)]
struct LocalSecurityDescriptor(windows_sys::Win32::Security::PSECURITY_DESCRIPTOR);

#[cfg(windows)]
impl Drop for LocalSecurityDescriptor {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                windows_sys::Win32::Foundation::LocalFree(self.0 as _);
            }
        }
    }
}

#[cfg(windows)]
// SY = LocalSystem，BA = 管理员，IU = 交互登录用户（包括远程桌面登录）。
// RU = Pre-Windows 2000 Compatible Access 组，不是“远程交互用户”。
const CONTROL_PIPE_SDDL: &str = "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;IU)(A;;GRGW;;;RU)";

#[cfg(windows)]
fn pipe_security_descriptor() -> Result<LocalSecurityDescriptor> {
    use windows_sys::Win32::Security::Authorization::{
        ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1,
    };

    let sddl: Vec<u16> = CONTROL_PIPE_SDDL
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect();
    let mut descriptor = std::ptr::null_mut();
    if unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            std::ptr::null_mut(),
        )
    } == 0
    {
        return Err(std::io::Error::last_os_error())
            .context("failed to build control pipe security descriptor");
    }
    Ok(LocalSecurityDescriptor(descriptor))
}

/// accept 一个 IPC 客户端连接（Windows 命名管道需按连接创建实例）
#[cfg(windows)]
async fn accept_windows_ipc_client() -> Result<IpcStream> {
    use std::sync::atomic::{AtomicBool, Ordering};
    use tokio::net::windows::named_pipe::ServerOptions;
    use windows_sys::Win32::Security::SECURITY_ATTRIBUTES;

    static FIRST_PIPE_INSTANCE: AtomicBool = AtomicBool::new(true);

    let first_pipe_instance = FIRST_PIPE_INSTANCE.swap(false, Ordering::SeqCst);
    let server = {
        let descriptor = pipe_security_descriptor()?;
        let mut security_attributes = SECURITY_ATTRIBUTES {
            nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: descriptor.0,
            bInheritHandle: 0,
        };
        unsafe {
            ServerOptions::new()
                .first_pipe_instance(first_pipe_instance)
                .reject_remote_clients(true)
                .create_with_security_attributes_raw(
                    IPC_ENDPOINT,
                    (&mut security_attributes as *mut SECURITY_ATTRIBUTES).cast(),
                )
        }
        .with_context(|| format!("failed to create secured control pipe {}", IPC_ENDPOINT))?
    };

    server
        .connect()
        .await
        .context("failed to accept control client")?;
    Ok(to_ipc_stream(server))
}

/// 跨平台 IPC 服务端监听器。
/// Unix 平台在服务启动时只绑定一次 `UnixListener`，连接间绝不销毁重建 socket 文件。
#[cfg(windows)]
pub struct IpcServer;

#[cfg(windows)]
pub struct PendingIpcClient(IpcStream);

#[cfg(windows)]
impl IpcServer {
    pub fn bind() -> Result<Self> {
        Ok(Self)
    }

    pub async fn accept(&self) -> Result<PendingIpcClient> {
        accept_windows_ipc_client().await.map(PendingIpcClient)
    }
}

#[cfg(windows)]
impl PendingIpcClient {
    pub async fn authorize(self) -> Result<IpcStream> {
        Ok(self.0)
    }
}

#[cfg(not(windows))]
pub struct IpcServer {
    listener: tokio::net::UnixListener,
}

#[cfg(not(windows))]
pub struct PendingIpcClient {
    stream: tokio::net::UnixStream,
}

#[cfg(not(windows))]
impl IpcServer {
    pub fn bind() -> Result<Self> {
        Self::bind_path(&ipc_socket_path())
    }

    fn bind_path(path: &std::path::Path) -> Result<Self> {
        use std::os::unix::fs::PermissionsExt;
        use tokio::net::UnixListener;

        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .with_context(|| format!("failed to create unix socket dir {:?}", parent))?;
            #[cfg(target_os = "linux")]
            {
                use std::os::unix::fs::MetadataExt;
                let metadata = std::fs::symlink_metadata(parent)
                    .with_context(|| format!("failed to inspect unix socket dir {:?}", parent))?;
                if !metadata.file_type().is_dir() || metadata.uid() != unsafe { libc::geteuid() } {
                    anyhow::bail!("unsafe unix socket dir owner or type: {:?}", parent);
                }
                std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o755))
                    .with_context(|| format!("failed to secure unix socket dir {:?}", parent))?;
            }
            #[cfg(not(target_os = "linux"))]
            let _ = std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o755));
        }
        let _ = std::fs::remove_file(path);
        let listener = UnixListener::bind(path)
            .with_context(|| format!("failed to bind unix socket {:?}", path))?;
        // Linux 允许本机用户连接，由服务端根据内核提供的对端 UID 校验图形会话。
        // 握手 secret 来自可读的机器 ID，不能单独作为本机用户的授权依据。
        #[cfg(target_os = "linux")]
        let socket_mode = 0o666;
        #[cfg(target_os = "macos")]
        let socket_mode = 0o660;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(socket_mode))
            .with_context(|| format!("failed to set unix socket permissions for {:?}", path))?;
        // macOS：socket 由 root 后台服务创建，默认属 wheel 组，GUI（admin 组）
        // 无法连接。收敛到 admin 组；本地 admin 用户本就具备完整提权能力，
        // 与 machine logs 目录的共享边界一致。
        #[cfg(target_os = "macos")]
        match crate::config::macos_admin_group_gid() {
            Some(gid) => {
                if let Err(error) = std::os::unix::fs::chown(path, None, Some(gid)) {
                    tracing::warn!("[control] failed to set unix socket group: {error}");
                }
            }
            None => tracing::warn!("[control] failed to resolve admin group gid"),
        }
        Ok(Self { listener })
    }

    pub async fn accept(&self) -> Result<PendingIpcClient> {
        let (stream, _) = self
            .listener
            .accept()
            .await
            .context("failed to accept unix socket client")?;
        Ok(PendingIpcClient { stream })
    }
}

#[cfg(not(windows))]
impl PendingIpcClient {
    /// 在单连接 task 内完成对端身份核验，避免阻塞主 accept 循环。
    pub async fn authorize(self) -> Result<IpcStream> {
        let stream = self.stream;
        #[cfg(target_os = "linux")]
        {
            let credential = stream.peer_cred().map_err(|error| {
                tracing::warn!("rejected local IPC client without peer credentials: {error}");
                anyhow!("IPC access denied: missing peer credentials: {error}")
            })?;
            let uid = credential.uid();
            let authorized =
                tokio::task::spawn_blocking(move || linux_gui_user_is_authorized(uid))
                    .await
                    .context("failed to check Linux IPC peer session")?;
            let rejection = match authorized {
                Ok(true) => None,
                Ok(false) => Some(format!(
                    "IPC access denied: uid {uid} has no logged-in graphical session"
                )),
                Err(error) => Some(format!("IPC authorization check failed: {error:#}")),
            };
            if let Some(message) = rejection {
                tracing::warn!("rejected local IPC client uid={uid}: {message}");
                let mut conn = Connection::new(to_ipc_stream(stream));
                let _ = conn
                    .send(&Data::CommandResponse {
                        ok: false,
                        message: message.clone(),
                        error: Some(CommandError::new("SERVICE_PERMISSION_DENIED", false)),
                        status: None,
                        data: None,
                    })
                    .await;
                return Err(anyhow!(message));
            }
            tracing::debug!(
                "accepted local IPC client uid={} gid={} pid={:?}",
                credential.uid(),
                credential.gid(),
                credential.pid()
            );
        }
        #[cfg(not(target_os = "linux"))]
        match stream.peer_cred() {
            Ok(credential) => tracing::debug!(
                "accepted local IPC client uid={} gid={} pid={:?}",
                credential.uid(),
                credential.gid(),
                credential.pid()
            ),
            Err(error) => tracing::warn!("failed to read local IPC client credentials: {error}"),
        }
        Ok(to_ipc_stream(stream))
    }
}

#[cfg(target_os = "linux")]
fn loginctl_output(args: &[&str]) -> Result<String> {
    let output = std::process::Command::new("/usr/bin/loginctl")
        .arg("--no-pager")
        .args(args)
        .output()
        .with_context(|| format!("failed to run loginctl {}", args.join(" ")))?;
    if !output.status.success() {
        anyhow::bail!(
            "loginctl {} failed: {}",
            args.join(" "),
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    String::from_utf8(output.stdout).context("invalid UTF-8 from loginctl")
}

#[cfg(target_os = "linux")]
fn linux_gui_user_is_authorized(uid: u32) -> Result<bool> {
    if uid == 0 {
        return Ok(true);
    }
    let uid_arg = uid.to_string();
    let sessions = loginctl_output(&["show-user", &uid_arg, "--property=Sessions", "--value"])?;
    for session in sessions.split_whitespace() {
        // A session can disappear between the two loginctl calls; check the others.
        let Ok(properties) = loginctl_output(&[
            "show-session",
            session,
            "--property=User",
            "--property=Class",
            "--property=Type",
            "--property=State",
        ]) else {
            continue;
        };
        if linux_session_is_graphical_user(&properties, uid) {
            return Ok(true);
        }
    }
    Ok(false)
}

#[cfg(target_os = "linux")]
fn linux_session_is_graphical_user(properties: &str, uid: u32) -> bool {
    let mut user = None;
    let mut class = None;
    let mut session_type = None;
    let mut state = None;
    for line in properties.lines() {
        if let Some((key, value)) = line.split_once('=') {
            match key {
                "User" => user = value.parse::<u32>().ok(),
                "Class" => class = Some(value),
                "Type" => session_type = Some(value),
                "State" => state = Some(value),
                _ => {}
            }
        }
    }
    user == Some(uid)
        && class == Some("user")
        && matches!(session_type, Some("x11" | "wayland" | "mir"))
        && matches!(state, Some("active" | "online"))
}

// ---- CLI 便捷封装 ----

/// 持续读取 IPC 帧，跳过 `Data::StatusChanged` 等服务端推送帧，直到收到 `Data::CommandResponse`。
pub async fn next_command_response<S>(conn: &mut Connection<S>) -> Result<Data>
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin,
{
    loop {
        match conn.next().await? {
            Some(resp @ Data::CommandResponse { .. }) => return Ok(resp),
            Some(Data::StatusChanged(_)) => continue,
            Some(other) => {
                tracing::debug!(
                    "skipping unsolicited IPC frame while waiting for CommandResponse: {:?}",
                    other
                );
            }
            None => return Err(anyhow!("no response from service")),
        }
    }
}

async fn send_command_on_connection<S>(
    conn: &mut Connection<S>,
    data: &Data,
    response_timeout: Duration,
) -> Result<Data>
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin,
{
    timeout(Duration::from_secs(10), conn.send(data))
        .await
        .context("ipc command send timeout")??;
    // HTTP 请求自身最多等待 10 秒；IPC 必须留出 service 处理和持久化余量，
    // 避免网络请求刚结束时 GUI 先报后台服务超时。
    timeout(response_timeout, next_command_response(conn))
        .await
        .context("ipc command response timeout")?
}

/// 一次性连接：connect → send command → read response → disconnect
pub async fn send_command(data: Data) -> Result<Data> {
    let mut conn = connect_with_handshake().await?;
    send_command_on_connection(&mut conn, &data, Duration::from_secs(20)).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::duplex;

    fn roundtrip_serialize(data: &Data) {
        let json = serde_json::to_string(data).unwrap();
        let parsed: Data = serde_json::from_str(&json).unwrap();
        let original = serde_json::to_string(data).unwrap();
        let roundtrip = serde_json::to_string(&parsed).unwrap();
        assert_eq!(original, roundtrip);
    }

    #[test]
    fn data_ping_roundtrip() {
        roundtrip_serialize(&Data::Ping);
    }

    #[test]
    fn data_status_roundtrip() {
        roundtrip_serialize(&Data::Status);
    }

    #[test]
    fn data_handshake_roundtrip() {
        roundtrip_serialize(&Data::Handshake {
            secret: "test-secret".to_string(),
        });
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn unix_socket_exposes_local_client_identity() {
        use tokio::net::UnixStream;

        let (server, _client) = UnixStream::pair().expect("create unix socket pair");
        let credential = server.peer_cred().expect("read peer credential");
        assert_eq!(credential.uid(), unsafe { libc::geteuid() });
        assert_eq!(credential.gid(), unsafe { libc::getegid() });
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn linux_ipc_accepts_only_logged_in_graphical_user_sessions() {
        let graphical = "User=1000\nClass=user\nType=x11\nState=active\n";
        assert!(linux_session_is_graphical_user(graphical, 1000));
        assert!(linux_session_is_graphical_user(
            "User=1000\nClass=user\nType=wayland\nState=online\n",
            1000
        ));
        assert!(!linux_session_is_graphical_user(graphical, 1001));
        assert!(!linux_session_is_graphical_user(
            "User=1000\nClass=user\nType=tty\nState=active\n",
            1000
        ));
        assert!(!linux_session_is_graphical_user(
            "User=1000\nClass=greeter\nType=wayland\nState=active\n",
            1000
        ));
        assert!(!linux_session_is_graphical_user(
            "User=1000\nClass=user\nType=wayland\nState=closing\n",
            1000
        ));
    }

    #[cfg(windows)]
    #[test]
    fn control_pipe_dacl_allows_only_local_interactive_principals() {
        assert_eq!(
            CONTROL_PIPE_SDDL,
            "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;IU)(A;;GRGW;;;RU)"
        );
        assert!(!CONTROL_PIPE_SDDL.contains(";;;WD)"));
        assert!(!CONTROL_PIPE_SDDL.contains(";;;AU)"));
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn local_interactive_user_can_connect_to_secured_control_pipe() {
        use tokio::net::windows::named_pipe::{ClientOptions, ServerOptions};
        use windows_sys::Win32::Security::SECURITY_ATTRIBUTES;

        let endpoint = format!(r"\\.\pipe\p2premote-control-test-{}", uuid::Uuid::new_v4());
        let server = {
            let descriptor = pipe_security_descriptor().expect("security descriptor");
            let mut attributes = SECURITY_ATTRIBUTES {
                nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
                lpSecurityDescriptor: descriptor.0,
                bInheritHandle: 0,
            };
            unsafe {
                ServerOptions::new().create_with_security_attributes_raw(
                    &endpoint,
                    (&mut attributes as *mut SECURITY_ATTRIBUTES).cast(),
                )
            }
            .expect("secured pipe")
        };
        let _client = ClientOptions::new().open(&endpoint).expect("pipe client");
        server.connect().await.expect("pipe server connection");
    }

    #[test]
    fn data_command_response_roundtrip() {
        roundtrip_serialize(&Data::CommandResponse {
            ok: true,
            message: "ok".to_string(),
            error: None,
            status: Some(RuntimeStatus {
                service_session_id: "service-session-1".to_string(),
                logged_in: true,
                device_id: Some(42),
                device_uuid: Some("abc-123".to_string()),
                ws_connected: true,
                last_heartbeat_at: Some(1234567890),
                last_error: None,
                device_registration_error: None,
                device_identity_rebuilt: false,
                device_identity_message: None,
                public_ip: None,
                public_ip_location: None,
                current_device: None,
                active_tunnel_jobs: vec![],
                invite_temporary_password: None,
                wgvpn_sessions: vec![],
                wgvpn_jobs: vec![],
                tunnel_lifecycles: vec![],
                auto_keep_statuses: vec![],
                pending_inbound_approvals: vec![],
                locale: Some("zh-CN".to_string()),
                desktop_component: None,
            }),
            data: None,
        });
    }

    /// RuntimeStatus.locale 默认为 None（向后兼容：旧 config 文件无此字段时反序列化得到 None）
    #[test]
    fn runtime_status_locale_defaults_none_on_deserialize() {
        // 模拟旧版本序列化数据（无 locale 字段）
        let legacy_json = serde_json::json!({
            "logged_in": false,
            "device_id": null,
            "device_uuid": null,
            "ws_connected": false,
            "last_heartbeat_at": null,
            "last_error": null
        });
        let status: RuntimeStatus = serde_json::from_value(legacy_json).unwrap();
        assert_eq!(status.locale, None, "locale 缺失时应反序列化为 None");
    }

    #[test]
    fn data_status_changed_roundtrip() {
        roundtrip_serialize(&Data::StatusChanged(RuntimeStatus::default()));
    }

    #[tokio::test]
    async fn connection_send_receive() {
        let (client, server) = duplex(4096);
        let mut client_conn = Connection::new(client);
        let mut server_conn = Connection::new(server);

        client_conn
            .send(&Data::Ping)
            .await
            .expect("client send failed");

        let received = server_conn.next().await.expect("server read failed");
        match received {
            Some(Data::Ping) => {}
            other => panic!("expected Ping, got {:?}", other),
        }

        server_conn
            .send(&Data::CommandResponse {
                ok: true,
                message: "pong".to_string(),
                error: None,
                status: None,
                data: None,
            })
            .await
            .expect("server send failed");

        let response = client_conn.next().await.expect("client read failed");
        match response {
            Some(Data::CommandResponse { ok, message, .. }) => {
                assert!(ok);
                assert_eq!(message, "pong");
            }
            other => panic!("expected CommandResponse, got {:?}", other),
        }
    }

    #[tokio::test]
    async fn send_command_skips_status_changed_broadcasts_until_command_response() {
        let (client, server) = duplex(8192);
        let mut client_conn = Connection::new(client);
        let mut server_conn = Connection::new(server);

        let server_task = tokio::spawn(async move {
            let received = server_conn.next().await.expect("read command");
            assert!(matches!(received, Some(Data::Ping)));

            let mut pushed = RuntimeStatus::default();
            pushed.ws_connected = true;
            server_conn
                .send(&Data::StatusChanged(pushed.clone()))
                .await
                .expect("send first StatusChanged");
            pushed.logged_in = true;
            server_conn
                .send(&Data::StatusChanged(pushed))
                .await
                .expect("send second StatusChanged");
            server_conn
                .send(&Data::CommandResponse {
                    ok: true,
                    message: "pong".to_string(),
                    error: None,
                    status: None,
                    data: Some(serde_json::json!({ "seq": 1 })),
                })
                .await
                .expect("send CommandResponse");
        });

        let resp = send_command_on_connection(&mut client_conn, &Data::Ping, Duration::from_secs(2))
            .await
            .expect("send_command_on_connection should skip StatusChanged");
        server_task.await.expect("server task completed");

        match resp {
            Data::CommandResponse {
                ok, message, data, ..
            } => {
                assert!(ok);
                assert_eq!(message, "pong");
                assert_eq!(data, Some(serde_json::json!({ "seq": 1 })));
            }
            other => panic!("expected CommandResponse, got {:?}", other),
        }
    }

    #[tokio::test]
    async fn send_command_times_out_when_only_status_changed_arrives() {
        let (client, server) = duplex(4096);
        let mut client_conn = Connection::new(client);
        let mut server_conn = Connection::new(server);

        let server_task = tokio::spawn(async move {
            let _ = server_conn.next().await;
            let _ = server_conn
                .send(&Data::StatusChanged(RuntimeStatus::default()))
                .await;
            tokio::time::sleep(Duration::from_millis(300)).await;
        });

        let err =
            send_command_on_connection(&mut client_conn, &Data::Ping, Duration::from_millis(80))
                .await
                .unwrap_err();
        assert!(err.to_string().contains("timeout"), "{err:#}");
        server_task.await.expect("server task completed");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn unix_ipc_server_accepts_multiple_clients_without_rebinding() {
        use std::os::unix::fs::MetadataExt;
        use tokio::net::UnixStream;

        let dir = std::env::temp_dir().join(format!("p2premote-ipc-test-{}", uuid::Uuid::new_v4()));
        let sock_path = dir.join("control.sock");
        let server = IpcServer::bind_path(&sock_path).expect("bind unix ipc server");
        let initial_ino = std::fs::metadata(&sock_path).expect("stat sock").ino();

        let accept_task = tokio::spawn(async move {
            for _ in 0..3 {
                let _pending = server.accept().await.expect("accept client");
            }
        });

        let c1 = UnixStream::connect(&sock_path).await.expect("connect 1");
        let c2 = UnixStream::connect(&sock_path).await.expect("connect 2");
        let c3 = UnixStream::connect(&sock_path).await.expect("connect 3");
        accept_task.await.expect("accept task completed");
        assert_eq!(
            std::fs::metadata(&sock_path).expect("stat sock after accepts").ino(),
            initial_ino
        );
        drop((c1, c2, c3));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
