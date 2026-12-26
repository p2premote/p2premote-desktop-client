use crate::error::{AppError, ErrorCode};
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{
    atomic::{AtomicU64, Ordering},
    Arc,
};
use tokio::sync::{mpsc, oneshot, Mutex as TokioMutex};
use tokio::time::{interval, Duration, Instant};
use tokio_tungstenite::{
    client_async_tls_with_config, connect_async_tls_with_config,
    tungstenite::{client::IntoClientRequest, Message},
    MaybeTlsStream, WebSocketStream,
};
use tracing::{debug, error, info, warn};

#[derive(Debug, Clone)]
pub enum WsSendType {
    Probe,
    P2PReady {
        punch_token: String,
        public_ip: String,
        public_port: i64,
        target_device_id: i64,
    },
    P2PNotify {
        connection_id: String,
        target_device_id: i64,
        message_id: String,
        access_grant: String,
        data: String,
    },
    WOLResult {
        request_id: String,
        success: bool,
        code: String,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", content = "payload")]
pub enum WsMessage {
    #[serde(rename = "session_revoked")]
    SessionRevoked,
    #[serde(rename = "p2p_start")]
    P2PStart {
        #[serde(default)]
        source_user_id: i64,
        #[serde(default)]
        source_username: String,
        #[serde(default)]
        source_email: String,
        source_device_id: i64,
        #[serde(default)]
        source_device_name: String,
        #[serde(default)]
        source_device_alias: String,
        #[serde(default)]
        source_public_ip: String,
        punch_token: String,
        timestamp: Option<String>,
    },
    #[serde(rename = "p2p_ready")]
    P2PReady {
        punch_token: String,
        public_ip: String,
        public_port: i64,
        #[serde(default)]
        target_user_id: i64,
        #[serde(default)]
        target_device_id: i64,
    },
    #[serde(rename = "p2p_notify")]
    P2PNotify {
        connection_id: String,
        #[serde(default)]
        source_device_id: i64,
        #[serde(default)]
        target_device_id: i64,
        message_id: String,
        access_grant: String,
        data: String,
    },
    #[serde(rename = "p2p_notify_ack")]
    P2PNotifyAck {
        message_id: String,
        accepted: bool,
        #[serde(default)]
        error: Option<serde_json::Value>,
    },
    #[serde(rename = "temp_password_consumed")]
    TempPasswordConsumed { device_id: i64 },
    #[serde(rename = "wol_request")]
    WOLRequest {
        request_id: String,
        macs: Vec<String>,
        target_ipv4: String,
        prefix_len: u8,
    },
    #[serde(rename = "wol_result")]
    WOLResult {
        request_id: String,
        success: bool,
        code: String,
    },
}

#[derive(Debug, Clone)]
pub enum WsEvent {
    SessionRevoked,
    Connected,
    Disconnected,
    P2PStart {
        source_user_id: i64,
        source_username: String,
        source_email: String,
        source_device_id: i64,
        source_device_name: String,
        source_device_alias: String,
        source_public_ip: String,
        punch_token: String,
    },
    P2PNotify {
        connection_id: String,
        source_device_id: i64,
        message_id: String,
        access_grant: String,
        data: String,
    },
    TempPasswordConsumed {
        device_id: i64,
    },
    WOLRequest {
        request_id: String,
        macs: Vec<String>,
        target_ipv4: String,
        prefix_len: u8,
    },
}

const WS_PING_INTERVAL_SECS: u64 = 20;
const WS_PONG_TIMEOUT_SECS: u64 = 10;
const WS_MAX_CONSECUTIVE_FAILURES: u8 = 3;
const WS_TUNNEL_SIGNAL_RETRY_WAKE_SECS: u64 = 3;
const WS_DEFAULT_CONNECT_TIMEOUT_SECS: u64 = 15;

#[derive(Debug, Default)]
struct HeartbeatTracker {
    probe_deadline: Option<Instant>,
    next_sequence: u64,
    waiting_sequence: Option<u64>,
    pong_deadline: Option<Instant>,
    consecutive_failures: u8,
    confirmed: bool,
}

impl HeartbeatTracker {
    fn begin_ping(&mut self, now: Instant) -> Option<u64> {
        if self.waiting_sequence.is_some() {
            return None;
        }
        self.next_sequence = self.next_sequence.wrapping_add(1);
        self.waiting_sequence = Some(self.next_sequence);
        self.pong_deadline = Some(now + Duration::from_secs(WS_PONG_TIMEOUT_SECS));
        Some(self.next_sequence)
    }

    fn accept_pong(&mut self, payload: &[u8]) -> Option<bool> {
        let Ok(bytes) = <[u8; 8]>::try_from(payload) else {
            return None;
        };
        let sequence = u64::from_be_bytes(bytes);
        if self.waiting_sequence != Some(sequence) {
            return None;
        }
        self.waiting_sequence = None;
        self.pong_deadline = None;
        self.probe_deadline = None;
        self.consecutive_failures = 0;
        let first_confirmation = !self.confirmed;
        self.confirmed = true;
        Some(first_confirmation)
    }

    fn check_timeout(&mut self, now: Instant) -> Option<u8> {
        if self.pong_deadline.map_or(true, |deadline| now < deadline) {
            return None;
        }
        self.waiting_sequence = None;
        self.pong_deadline = None;
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
        Some(self.consecutive_failures)
    }

    /// 检查隧道探活超时或常规心跳超时；若探活复用的在途 ping 已先超时，则立即触发重连。
    fn check_reconnect_reason(&mut self, now: Instant) -> Option<&'static str> {
        if self.probe_deadline.is_some_and(|deadline| now >= deadline) {
            return Some("tunnel probe timed out");
        }
        if let Some(missed) = self.check_timeout(now) {
            warn!(
                "[ServiceWS] protocol pong missed: {}/{}",
                missed,
                WS_MAX_CONSECUTIVE_FAILURES
            );
            if self.probe_deadline.is_some() {
                return Some("in-flight ping timed out during tunnel probe");
            }
            if missed >= WS_MAX_CONSECUTIVE_FAILURES {
                return Some("heartbeat failed 3 consecutive times");
            }
        }
        None
    }
}

/// 建立 WebSocket 连接；启用“绕过虚拟网卡”且目标非回环地址时，优先经物理网卡与直连 DNS 建连，
/// 避免信令受 Clash TUN / Fake-IP 影响；失败时平滑回退到默认连接路径。
async fn connect_ws_stream(
    request: tokio_tungstenite::tungstenite::handshake::client::Request,
) -> Result<
    (
        WebSocketStream<MaybeTlsStream<tokio::net::TcpStream>>,
        tokio_tungstenite::tungstenite::handshake::client::Response,
    ),
    tokio_tungstenite::tungstenite::Error,
> {
    if p2premote_punch::api::bypass_virtual_nic_enabled() {
        if let Some((host, port)) = extract_non_loopback_host_port(request.uri()) {
            match try_connect_ws_bypass(&request, &host, port).await {
                Ok(connected) => {
                    info!(
                        "[ServiceWS] connected via physical NIC bypass: host={}, port={}",
                        host, port
                    );
                    return Ok(connected);
                }
                Err(err) => {
                    warn!(
                        "[ServiceWS] physical NIC bypass connect failed (falling back to system route): host={}, port={}, err={}",
                        host, port, err
                    );
                }
            }
        }
    }
    connect_default_ws_stream_with_timeout(
        request,
        Duration::from_secs(WS_DEFAULT_CONNECT_TIMEOUT_SECS),
    )
    .await
}

async fn connect_default_ws_stream_with_timeout(
    request: tokio_tungstenite::tungstenite::handshake::client::Request,
    timeout: Duration,
) -> Result<
    (
        WebSocketStream<MaybeTlsStream<tokio::net::TcpStream>>,
        tokio_tungstenite::tungstenite::handshake::client::Response,
    ),
    tokio_tungstenite::tungstenite::Error,
> {
    let connector = crate::tls::websocket_connector()?;
    tokio::time::timeout(
        timeout,
        connect_async_tls_with_config(request, None, false, connector),
    )
    .await
    .map_err(|_| {
        tokio_tungstenite::tungstenite::Error::Io(std::io::Error::new(
            std::io::ErrorKind::TimedOut,
            format!(
                "websocket default route connect timed out after {}ms",
                timeout.as_millis()
            ),
        ))
    })?
}

fn extract_non_loopback_host_port(
    uri: &tokio_tungstenite::tungstenite::http::Uri,
) -> Option<(String, u16)> {
    let host = uri.host()?.trim_matches(['[', ']']);
    if host.is_empty() || host.eq_ignore_ascii_case("localhost") {
        return None;
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        if ip.is_loopback() {
            return None;
        }
    }
    let port = uri.port_u16().unwrap_or_else(|| {
        if uri.scheme_str() == Some("wss") {
            443
        } else {
            80
        }
    });
    Some((host.to_string(), port))
}

async fn try_connect_ws_bypass(
    request: &tokio_tungstenite::tungstenite::handshake::client::Request,
    host: &str,
    port: u16,
) -> Result<
    (
        WebSocketStream<MaybeTlsStream<tokio::net::TcpStream>>,
        tokio_tungstenite::tungstenite::handshake::client::Response,
    ),
    String,
> {
    const TOTAL_BUDGET: Duration = Duration::from_secs(8);
    const DNS_FAMILY_BUDGET: Duration = Duration::from_millis(2500);
    const RESOLUTION_DELAY: Duration = Duration::from_millis(50);
    const STAGGER_DELAY: Duration = Duration::from_millis(250);
    let deadline = Instant::now() + TOTAL_BUDGET;
    let connector = crate::tls::websocket_connector().map_err(|error| error.to_string())?;

    // A 与 AAAA 各自独立受 DNS 子预算约束并流式交付结果：
    // 任一地址族先返回即启动拨号（仅给另一族 50ms 合并窗口），一族超时绝不丢弃另一族已解析地址。
    let (dns_tx, mut dns_rx) = mpsc::channel::<(bool, Vec<std::net::SocketAddr>)>(2);
    for is_v6 in [false, true] {
        let tx = dns_tx.clone();
        let host = host.to_string();
        tokio::spawn(async move {
            let list = tokio::time::timeout(
                DNS_FAMILY_BUDGET,
                p2premote_punch::api::resolve_host_bypass(&host, port, is_v6),
            )
            .await
            .ok()
            .and_then(std::result::Result::ok)
            .unwrap_or_default();
            let _ = tx.send((is_v6, list)).await;
        });
    }
    drop(dns_tx);

    let mut queue_v4 = std::collections::VecDeque::new();
    let mut queue_v6 = std::collections::VecDeque::new();
    let mut seen = std::collections::HashSet::new();
    let mut dns_pending = 2usize;
    let mut prefer_v4_next = true;

    let mut first_arrived = false;
    while dns_pending > 0 {
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            break;
        }
        let wait = if first_arrived {
            rem.min(RESOLUTION_DELAY)
        } else {
            rem
        };
        match tokio::time::timeout(wait, dns_rx.recv()).await {
            Ok(Some((is_v6, list))) => {
                dns_pending -= 1;
                for addr in list {
                    if seen.insert(addr) {
                        if is_v6 {
                            queue_v6.push_back(addr);
                        } else {
                            queue_v4.push_back(addr);
                        }
                    }
                }
                if !queue_v4.is_empty() || !queue_v6.is_empty() {
                    first_arrived = true;
                }
            }
            Ok(None) => {
                dns_pending = 0;
                break;
            }
            Err(_) => break,
        }
    }

    let pop_next = |q4: &mut std::collections::VecDeque<std::net::SocketAddr>,
                    q6: &mut std::collections::VecDeque<std::net::SocketAddr>,
                    pref_v4: &mut bool|
     -> Option<std::net::SocketAddr> {
        let addr = if *pref_v4 {
            q4.pop_front().or_else(|| q6.pop_front())
        } else {
            q6.pop_front().or_else(|| q4.pop_front())
        };
        if addr.is_some() {
            *pref_v4 = !*pref_v4;
        }
        addr
    };

    // 错峰并发尝试每个候选的完整 TCP + TLS + WebSocket Upgrade 握手，首个成功即胜出并取消其余任务。
    let mut set = tokio::task::JoinSet::new();
    let mut last_err = "bypass dns returned empty address list".to_string();

    loop {
        if let Some(target) = pop_next(&mut queue_v4, &mut queue_v6, &mut prefer_v4_next) {
            let rem = deadline.saturating_duration_since(Instant::now());
            if !rem.is_zero() {
                let req = request.clone();
                let connector = connector.clone();
                set.spawn(async move {
                    tokio::time::timeout(rem, async {
                        let tcp_stream = p2premote_punch::api::connect_tcp_bypass(target)
                            .await
                            .map_err(|e| format!("tcp connect ({}): {}", target, e))?;
                        client_async_tls_with_config(req, tcp_stream, None, connector)
                            .await
                            .map_err(|e| format!("ws/tls handshake ({}): {}", target, e))
                    })
                    .await
                    .unwrap_or_else(|_| Err(format!("ws bypass attempt timeout ({})", target)))
                });
            }
        }

        if set.is_empty() && queue_v4.is_empty() && queue_v6.is_empty() && dns_pending == 0 {
            break;
        }
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            last_err = "bypass ws total budget exhausted".to_string();
            break;
        }
        let has_queued = !queue_v4.is_empty() || !queue_v6.is_empty();
        let wait = if has_queued {
            rem.min(STAGGER_DELAY)
        } else {
            rem
        };

        tokio::select! {
            dns_msg = dns_rx.recv(), if dns_pending > 0 => match dns_msg {
                Some((is_v6, list)) => {
                    dns_pending -= 1;
                    for addr in list {
                        if seen.insert(addr) {
                            if is_v6 {
                                queue_v6.push_back(addr);
                            } else {
                                queue_v4.push_back(addr);
                            }
                        }
                    }
                }
                None => {
                    dns_pending = 0;
                }
            },
            res = tokio::time::timeout(wait, set.join_next()), if !set.is_empty() => match res {
                Ok(Some(Ok(Ok(connected)))) => {
                    set.abort_all();
                    return Ok(connected);
                }
                Ok(Some(Ok(Err(err)))) => {
                    last_err = err;
                }
                Ok(Some(Err(_))) => {}
                Ok(None) => {}
                Err(_) => {
                    if !has_queued && dns_pending == 0 {
                        last_err = "bypass ws total budget exhausted".to_string();
                        break;
                    }
                }
            },
            _ = tokio::time::sleep(wait), if set.is_empty() && !has_queued => {
                last_err = "bypass ws total budget exhausted".to_string();
                break;
            }
        }
    }
    set.abort_all();
    Err(last_err)
}

#[derive(Clone)]
pub struct ServiceWsClient {
    pong_generation: tokio::sync::watch::Sender<u64>,
    connected: Arc<TokioMutex<bool>>,
    connection_generation: Arc<AtomicU64>,
    task_handle: Arc<TokioMutex<Option<tokio::task::JoinHandle<()>>>>,
    send_channel: Arc<TokioMutex<Option<(u64, mpsc::UnboundedSender<WsSendType>)>>>,
    p2p_notify_acks: Arc<TokioMutex<HashMap<String, PendingNotifyAck>>>,
}

struct PendingNotifyAck {
    generation: u64,
    sender: oneshot::Sender<Result<(), AppError>>,
}

impl ServiceWsClient {
    pub fn new() -> Self {
        Self {
            pong_generation: tokio::sync::watch::channel(0).0,
            connected: Arc::new(TokioMutex::new(false)),
            connection_generation: Arc::new(AtomicU64::new(0)),
            task_handle: Arc::new(TokioMutex::new(None)),
            send_channel: Arc::new(TokioMutex::new(None)),
            p2p_notify_acks: Arc::new(TokioMutex::new(HashMap::new())),
        }
    }

    pub async fn connect(
        &self,
        server_url: &str,
        token: &str,
        device_id: i64,
        device_uuid: &str,
        event_tx: mpsc::UnboundedSender<WsEvent>,
    ) -> Result<(), String> {
        let ws_url = format!(
            "{}/ws?device_id={}&device_uuid={}",
            server_url
                .replace("https://", "wss://")
                .replace("http://", "ws://"),
            device_id,
            device_uuid
        );

        let mut request = ws_url
            .into_client_request()
            .map_err(|e| format!("WebSocket request build failed: {}", e))?;
        let auth_value = format!("Bearer {}", token)
            .parse()
            .map_err(|e| format!("invalid Authorization header: {}", e))?;
        request.headers_mut().insert("Authorization", auth_value);

        let (ws_stream, _) = connect_ws_stream(request)
            .await
            .map_err(|e| format!("WebSocket connection failed: {}", e))?;

        let generation = self
            .connection_generation
            .fetch_add(1, Ordering::AcqRel)
            .wrapping_add(1);
        *self.connected.lock().await = true;
        let (send_tx, mut send_rx) = mpsc::unbounded_channel::<WsSendType>();
        *self.send_channel.lock().await = Some((generation, send_tx));

        let connected = self.connected.clone();
        let connection_generation = self.connection_generation.clone();
        let send_channel = self.send_channel.clone();
        let p2p_notify_acks = self.p2p_notify_acks.clone();
        let pong_generation = self.pong_generation.clone();
        let task = tokio::spawn(async move {
            let mut ping_ticker = interval(Duration::from_secs(WS_PING_INTERVAL_SECS));
            let mut timeout_ticker = interval(Duration::from_secs(1));
            let mut heartbeat = HeartbeatTracker::default();
            let (mut write, mut read) = ws_stream.split();

            loop {
                tokio::select! {
                    biased;
                    _ = ping_ticker.tick() => {
                        if let Some(sequence) = heartbeat.begin_ping(Instant::now()) {
                            if let Err(err) = write.send(Message::Ping(sequence.to_be_bytes().to_vec().into())).await {
                                error!("[ServiceWS] send protocol ping failed: {}", err);
                                break;
                            }
                            debug!("[ServiceWS] protocol ping sent: sequence={}", sequence);
                        }
                    }
                    Some(send_msg) = send_rx.recv() => {
                        match send_msg {
                            WsSendType::Probe => {
                                let now = Instant::now();
                                heartbeat.probe_deadline.get_or_insert(now + Duration::from_secs(3));
                                if let Some(sequence) = heartbeat.begin_ping(now) {
                                    if let Err(err) = write.send(Message::Ping(sequence.to_be_bytes().to_vec().into())).await {
                                        warn!("[ServiceWS] tunnel probe failed: {}", err);
                                        break;
                                    }
                                }
                            }
                            WsSendType::P2PReady { punch_token, public_ip, public_port, target_device_id } => {
                                let ws_msg = WsMessage::P2PReady {
                                    punch_token,
                                    public_ip,
                                    public_port,
                                    target_user_id: 0,
                                    target_device_id,
                                };
                                if let Ok(json) = serde_json::to_string(&ws_msg) {
                                    if let Err(err) = write.send(Message::Text(json.into())).await {
                                        error!("[ServiceWS] send p2p_ready failed: {}", err);
                                        break;
                                    }
                                }
                            }
                            WsSendType::P2PNotify { connection_id, target_device_id, message_id, access_grant, data } => {
                                let encoded = if let Some(report) = data.strip_prefix("nat_training:") {
                                    serde_json::to_string(&serde_json::json!({
                                        "type":"nat_training","payload":{
                                            "connection_id":connection_id,"target_device_id":target_device_id,
                                            "message_id":message_id,"access_grant":access_grant,"data":report
                                        }
                                    }))
                                } else {
                                    serde_json::to_string(&WsMessage::P2PNotify {
                                    connection_id,
                                    source_device_id: 0,
                                    target_device_id,
                                    message_id: message_id.clone(),
                                    access_grant,
                                    data,
                                    })
                                };
                                if let Ok(json) = encoded {
                                    if let Err(err) = write.send(Message::Text(json.into())).await {
                                        error!("[ServiceWS] send p2p_notify failed: {}", err);
                                        fail_pending_notify_ack(
                                            &p2p_notify_acks,
                                            &message_id,
                                            generation,
                                            format!("p2p_notify_write_failed: {err}"),
                                        )
                                        .await;
                                        break;
                                    }
                                }
                            }
                            WsSendType::WOLResult {
                                request_id,
                                success,
                                code,
                            } => {
                                let ws_msg = WsMessage::WOLResult {
                                    request_id,
                                    success,
                                    code,
                                };
                                if let Ok(json) = serde_json::to_string(&ws_msg) {
                                    if let Err(err) = write.send(Message::Text(json.into())).await {
                                        error!("[ServiceWS] send wol_result failed: {}", err);
                                        break;
                                    }
                                }
                            }
                        }
                    }
                    msg = read.next() => {
                        match msg {
                            Some(Ok(Message::Text(text))) => {
                                let text = text.to_string();
                                let frame_len = text.len();
                                let newline_count = text.bytes().filter(|byte| *byte == b'\n').count();
                                let message = match serde_json::from_str::<WsMessage>(&text) {
                                    Ok(message) => message,
                                    Err(err) => {
                                        warn!(
                                            "[ServiceWS] invalid text frame: bytes={}, newlines={}, error={}",
                                            frame_len,
                                            newline_count,
                                            err
                                        );
                                        continue;
                                    }
                                };
                                match message {
                                    WsMessage::SessionRevoked => {
                                        let _ = event_tx.send(WsEvent::SessionRevoked);
                                        break;
                                    }
                                    WsMessage::P2PStart {
                                        source_user_id,
                                        source_username,
                                        source_email,
                                        source_device_id,
                                        source_device_name,
                                        source_device_alias,
                                        source_public_ip,
                                        punch_token,
                                        ..
                                    } => {
                                        info!(
                                            "[ServiceWS] p2p_start frame received: source_device_id={}, bytes={}, newlines={}",
                                            source_device_id,
                                            frame_len,
                                            newline_count
                                        );
                                        let _ = event_tx.send(WsEvent::P2PStart {
                                            source_user_id,
                                            source_username,
                                            source_email,
                                            source_device_id,
                                            source_device_name,
                                            source_device_alias,
                                            source_public_ip,
                                            punch_token,
                                        });
                                    }
                                    WsMessage::TempPasswordConsumed { device_id } => {
                                        let _ = event_tx.send(WsEvent::TempPasswordConsumed { device_id });
                                    }
                                    WsMessage::P2PNotify { connection_id, source_device_id, message_id, access_grant, data, .. } => {
                                        let _ = event_tx.send(WsEvent::P2PNotify {
                                            connection_id,
                                            source_device_id,
                                            message_id,
                                            access_grant,
                                            data,
                                        });
                                    }
                                    WsMessage::P2PNotifyAck { message_id, accepted, error } => {
                                        let waiter = {
                                            let mut waiters = p2p_notify_acks.lock().await;
                                            if waiters.get(&message_id).is_some_and(|pending| pending.generation == generation) {
                                                waiters.remove(&message_id)
                                            } else {
                                                None
                                            }
                                        };
                                        if let Some(waiter) = waiter {
                                            let result = if accepted {
                                                Ok(())
                                            } else {
                                                let code = error
                                                    .as_ref()
                                                    .and_then(|value| value.get("code"))
                                                    .and_then(|value| value.as_str())
                                                    .unwrap_or("notify_rejected");
                                                Err(AppError::new(ErrorCode::SignalSendRejected, code))
                                            };
                                            let _ = waiter.sender.send(result);
                                        }
                                        if !accepted {
                                            warn!("[ServiceWS] p2p_notify rejected: message_id={}, error={:?}", message_id, error);
                                        }
                                    }
                                    WsMessage::WOLRequest { request_id, macs, target_ipv4, prefix_len } => { let _=event_tx.send(WsEvent::WOLRequest{request_id,macs,target_ipv4,prefix_len}); }
                                    _ => {}
                                }
                            }
                            Some(Ok(Message::Pong(payload))) => {
                                let confirmation = heartbeat.accept_pong(&payload);
                                if confirmation.is_some() {
                                    pong_generation.send_replace(generation);
                                }
                                match confirmation {
                                    Some(true) => {
                                        info!("[ServiceWS] first protocol pong received, connection confirmed");
                                        let _ = event_tx.send(WsEvent::Connected);
                                    }
                                    Some(false) => debug!("[ServiceWS] protocol pong acknowledged"),
                                    None => debug!("[ServiceWS] ignored unmatched protocol pong"),
                                }
                            }
                            Some(Ok(Message::Close(_))) | None => {
                                debug!("[ServiceWS] connection closed by peer or stream ended");
                                break;
                            }
                            Some(Err(err)) => {
                                error!("[ServiceWS] read message failed: {}", err);
                                break;
                            }
                            Some(Ok(other)) => {
                                debug!("[ServiceWS] non-text frame received: {:?}", other);
                            }
                        }
                    }
                    _ = timeout_ticker.tick() => {
                        if let Some(reason) = heartbeat.check_reconnect_reason(Instant::now()) {
                            warn!("[ServiceWS] {}, reconnecting", reason);
                            break;
                        }
                    }
                }
            }

            let was_current = cleanup_connection_generation(
                &connected,
                &connection_generation,
                &send_channel,
                &p2p_notify_acks,
                generation,
                "websocket_disconnected",
            )
            .await;
            if was_current {
                let _ = event_tx.send(WsEvent::Disconnected);
            }
            debug!("[ServiceWS] message loop exited");
        });

        *self.task_handle.lock().await = Some(task);
        Ok(())
    }

    pub async fn disconnect(&self) {
        let generation = self.connection_generation.load(Ordering::Acquire);
        if let Some(handle) = self.task_handle.lock().await.take() {
            handle.abort();
            let _ = handle.await;
        }
        cleanup_connection_generation(
            &self.connected,
            &self.connection_generation,
            &self.send_channel,
            &self.p2p_notify_acks,
            generation,
            "websocket_disconnected",
        )
        .await;
    }

    /// Require a fresh round trip. If the socket dies, the first pong on its
    /// replacement satisfies the same request without replaying a tunnel job.
    pub async fn wait_for_tunnel_signal(&self, wake: &tokio::sync::Notify) -> Result<(), AppError> {
        let mut pongs = self.pong_generation.subscribe();
        let queued = self
            .send_channel
            .lock()
            .await
            .as_ref()
            .is_some_and(|(_, tx)| tx.send(WsSendType::Probe).is_ok());
        if !queued {
            wake.notify_one();
        }
        let mut retry_wake = interval(Duration::from_secs(WS_TUNNEL_SIGNAL_RETRY_WAKE_SECS));
        retry_wake.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        retry_wake.tick().await;
        let ready = tokio::time::timeout(Duration::from_secs(15), async {
            loop {
                tokio::select! {
                    changed = pongs.changed() => {
                        if changed.is_err() {
                            return false;
                        }
                        let generation = *pongs.borrow_and_update();
                        if self
                            .send_channel
                            .lock()
                            .await
                            .as_ref()
                            .is_some_and(|(current, _)| *current == generation)
                        {
                            return true;
                        }
                    }
                    _ = retry_wake.tick() => {
                        // 网络恢复初期首次 bootstrap 可能快速失败，断连期间按短周期再次唤醒重试。
                        if self.send_channel.lock().await.is_none() {
                            wake.notify_one();
                        }
                    }
                }
            }
        })
        .await;
        if matches!(ready, Ok(true)) {
            Ok(())
        } else {
            Err(AppError::new(
                ErrorCode::SignalSendDisconnected,
                "websocket probe timed out",
            ))
        }
    }

    pub async fn is_connected(&self) -> bool {
        *self.connected.lock().await
    }

    /// 仅当当前连接代次处于已连接状态且已收到该代次的协议 Pong 时返回 true，
    /// 防止旧连接残留的 `WsEvent::Connected` 在断开/重连后误将状态重新标为已连接。
    pub async fn is_current_generation_confirmed(&self) -> bool {
        if !*self.connected.lock().await {
            return false;
        }
        let generation = self.generation();
        generation > 0 && *self.pong_generation.borrow() == generation
    }

    pub fn generation(&self) -> u64 {
        self.connection_generation.load(Ordering::Acquire)
    }

    pub async fn send_p2p_ready(
        &self,
        punch_token: String,
        public_ip: String,
        public_port: i64,
        target_device_id: i64,
    ) -> Result<(), String> {
        let channel = self.send_channel.lock().await;
        if let Some((_, tx)) = channel.as_ref() {
            tx.send(WsSendType::P2PReady {
                punch_token,
                public_ip,
                public_port,
                target_device_id,
            })
            .map_err(|e| format!("failed to queue p2p_ready: {}", e))?;
            Ok(())
        } else {
            Err("websocket not connected".to_string())
        }
    }

    pub async fn send_wol_result(
        &self,
        request_id: String,
        success: bool,
        code: String,
    ) -> Result<(), String> {
        self.send_channel
            .lock()
            .await
            .as_ref()
            .ok_or_else(|| "websocket not connected".to_string())?
            .1
            .send(WsSendType::WOLResult {
                request_id,
                success,
                code,
            })
            .map_err(|e| e.to_string())
    }

    pub async fn send_p2p_notify(
        &self,
        connection_id: String,
        target_device_id: i64,
        message_id: String,
        access_grant: String,
        data: String,
    ) -> Result<(), AppError> {
        self.send_p2p_notify_for_generation(
            connection_id,
            target_device_id,
            message_id,
            access_grant,
            data,
            self.generation(),
            std::time::Instant::now() + Duration::from_secs(5),
        )
        .await
    }

    pub async fn send_p2p_notify_for_generation(
        &self,
        connection_id: String,
        target_device_id: i64,
        message_id: String,
        access_grant: String,
        data: String,
        expected_generation: u64,
        deadline: std::time::Instant,
    ) -> Result<(), AppError> {
        let budget = deadline
            .saturating_duration_since(std::time::Instant::now())
            .min(Duration::from_secs(5));
        if budget.is_zero() {
            return Err(AppError::new(
                ErrorCode::SignalSendTimeout,
                "signal deadline exceeded",
            ));
        }
        let (ack_tx, ack_rx) = oneshot::channel();
        let generation = self.connection_generation.load(Ordering::Acquire);
        if generation == 0 || generation != expected_generation || !*self.connected.lock().await {
            return Err(AppError::new(
                ErrorCode::SignalSendDisconnected,
                "websocket not connected",
            ));
        }
        let mut waiters = self.p2p_notify_acks.lock().await;
        if waiters.contains_key(&message_id) {
            return Err(AppError::new(
                ErrorCode::SignalReceiveContextMismatch,
                "duplicate notify message ID",
            ));
        }
        waiters.insert(
            message_id.clone(),
            PendingNotifyAck {
                generation,
                sender: ack_tx,
            },
        );
        drop(waiters);
        let _registration = NotifyAckRegistration {
            waiters: self.p2p_notify_acks.clone(),
            message_id: message_id.clone(),
            generation,
        };
        let training = data.starts_with("nat_training:");
        let channel = self.send_channel.lock().await;
        let send_result = match channel.as_ref() {
            Some((active_generation, tx)) if *active_generation == generation => tx
                .send(WsSendType::P2PNotify {
                    connection_id,
                    target_device_id,
                    message_id: message_id.clone(),
                    access_grant,
                    data,
                })
                .map_err(|err| {
                    AppError::with_source(
                        ErrorCode::SignalSendDisconnected,
                        "failed to queue signal",
                        err,
                    )
                }),
            _ => Err(AppError::new(
                ErrorCode::SignalSendDisconnected,
                "websocket not connected",
            )),
        };
        drop(channel);
        if let Err(err) = send_result {
            remove_pending_notify_ack(&self.p2p_notify_acks, &message_id, generation).await;
            return Err(err);
        }
        if training {
            return Ok(());
        }
        match tokio::time::timeout(budget, ack_rx).await {
            Ok(Ok(result)) => result,
            Ok(Err(_)) => Err(AppError::new(
                ErrorCode::SignalReceiveCancelled,
                "signal acknowledgement cancelled",
            )),
            Err(_) => {
                remove_pending_notify_ack(&self.p2p_notify_acks, &message_id, generation).await;
                Err(AppError::new(
                    ErrorCode::SignalSendTimeout,
                    "signal acknowledgement timed out",
                ))
            }
        }
    }
}

struct NotifyAckRegistration {
    waiters: Arc<TokioMutex<HashMap<String, PendingNotifyAck>>>,
    message_id: String,
    generation: u64,
}
impl Drop for NotifyAckRegistration {
    fn drop(&mut self) {
        if let Ok(mut waiters) = self.waiters.try_lock() {
            if waiters.get(&self.message_id).map(|w| w.generation) == Some(self.generation) {
                waiters.remove(&self.message_id);
            }
        } else if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            let waiters = self.waiters.clone();
            let message_id = self.message_id.clone();
            let generation = self.generation;
            runtime.spawn(async move {
                remove_pending_notify_ack(&waiters, &message_id, generation).await;
            });
        }
    }
}

async fn remove_pending_notify_ack(
    waiters: &Arc<TokioMutex<HashMap<String, PendingNotifyAck>>>,
    message_id: &str,
    generation: u64,
) -> Option<PendingNotifyAck> {
    let mut waiters = waiters.lock().await;
    if waiters
        .get(message_id)
        .is_some_and(|pending| pending.generation == generation)
    {
        waiters.remove(message_id)
    } else {
        None
    }
}

async fn fail_pending_notify_ack(
    waiters: &Arc<TokioMutex<HashMap<String, PendingNotifyAck>>>,
    message_id: &str,
    generation: u64,
    reason: String,
) {
    if let Some(waiter) = remove_pending_notify_ack(waiters, message_id, generation).await {
        let _ = waiter.sender.send(Err(AppError::new(
            ErrorCode::SignalSendDisconnected,
            reason,
        )));
    }
}

async fn fail_pending_notify_acks_for_generation(
    waiters: &Arc<TokioMutex<HashMap<String, PendingNotifyAck>>>,
    generation: u64,
    reason: &str,
) {
    let pending = {
        let mut waiters = waiters.lock().await;
        let message_ids = waiters
            .iter()
            .filter_map(|(message_id, pending)| {
                (pending.generation == generation).then(|| message_id.clone())
            })
            .collect::<Vec<_>>();
        message_ids
            .into_iter()
            .filter_map(|message_id| waiters.remove(&message_id))
            .collect::<Vec<_>>()
    };
    for waiter in pending {
        let _ = waiter.sender.send(Err(AppError::new(
            ErrorCode::SignalSendDisconnected,
            reason,
        )));
    }
}

async fn cleanup_connection_generation(
    connected: &Arc<TokioMutex<bool>>,
    current_generation: &Arc<AtomicU64>,
    send_channel: &Arc<TokioMutex<Option<(u64, mpsc::UnboundedSender<WsSendType>)>>>,
    waiters: &Arc<TokioMutex<HashMap<String, PendingNotifyAck>>>,
    generation: u64,
    reason: &str,
) -> bool {
    fail_pending_notify_acks_for_generation(waiters, generation, reason).await;
    if current_generation.load(Ordering::Acquire) != generation {
        return false;
    }
    let mut connected = connected.lock().await;
    // The generation may change while cleanup is waiting for the state lock.
    // Recheck under the lock so an old connection cannot mark a newly connected
    // generation as disconnected.
    if current_generation.load(Ordering::Acquire) != generation {
        return false;
    }
    *connected = false;
    drop(connected);
    let mut channel = send_channel.lock().await;
    if channel
        .as_ref()
        .is_some_and(|(active_generation, _)| *active_generation == generation)
    {
        *channel = None;
    }
    true
}

impl Default for ServiceWsClient {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn tunnel_probe_waits_for_replacement_when_old_socket_stops_responding() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let client = ServiceWsClient::new();
        let (tx, mut events) = mpsc::unbounded_channel();
        let connect = || async {
            let (result, socket) = tokio::join!(
                client.connect(&url, "token", 1, "device", tx.clone()),
                async {
                    tokio_tungstenite::accept_async(listener.accept().await.unwrap().0)
                        .await
                        .unwrap()
                }
            );
            result.unwrap();
            socket
        };
        tokio::time::timeout(Duration::from_secs(10), async {
            let mut old = connect().await;
            assert!(matches!(old.next().await, Some(Ok(Message::Ping(_)))));
            old.flush().await.unwrap();
            assert!(matches!(events.recv().await, Some(WsEvent::Connected)));

            let wake = tokio::sync::Notify::new();
            let probe = client.wait_for_tunnel_signal(&wake);
            tokio::pin!(probe);
            tokio::select! {
                _ = &mut probe => panic!("a previous pong cannot confirm a new request"),
                event = events.recv() => assert!(matches!(event, Some(WsEvent::Disconnected))),
            }
            let mut new = connect().await;
            assert!(matches!(new.next().await, Some(Ok(Message::Ping(_)))));
            new.flush().await.unwrap();
            probe.await.unwrap();
            let (ready, _) = tokio::join!(client.wait_for_tunnel_signal(&wake), async {
                assert!(matches!(new.next().await, Some(Ok(Message::Ping(_)))));
                new.flush().await.unwrap();
            });
            ready.unwrap();
            assert_eq!(client.generation(), 2);
            client.disconnect().await;
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn tunnel_probe_wakes_bootstrap_when_already_disconnected() {
        let client = ServiceWsClient::new();
        let wake = tokio::sync::Notify::new();
        tokio::select! {
            _ = client.wait_for_tunnel_signal(&wake) => panic!("no socket"),
            _ = wake.notified() => {}
        }
    }

    #[tokio::test(start_paused = true)]
    async fn tunnel_probe_retries_bootstrap_wake_while_disconnected() {
        let client = ServiceWsClient::new();
        let wake = tokio::sync::Notify::new();
        let wait = client.wait_for_tunnel_signal(&wake);
        tokio::pin!(wait);
        tokio::select! {
            _ = &mut wait => panic!("no socket"),
            _ = wake.notified() => {}
        }
        tokio::select! {
            _ = &mut wait => panic!("should retry wake before timing out"),
            _ = wake.notified() => {}
        }
    }

    #[test]
    fn heartbeat_probe_reconnects_immediately_when_inflight_ping_times_out() {
        let start = Instant::now();
        let mut heartbeat = HeartbeatTracker::default();
        assert_eq!(heartbeat.begin_ping(start), Some(1));
        let probe_at = start + Duration::from_secs(WS_PONG_TIMEOUT_SECS - 1);
        heartbeat
            .probe_deadline
            .get_or_insert(probe_at + Duration::from_secs(3));
        assert_eq!(heartbeat.begin_ping(probe_at), None);

        let inflight_timeout = start + Duration::from_secs(WS_PONG_TIMEOUT_SECS);
        assert!(heartbeat.check_reconnect_reason(inflight_timeout).is_some());
    }

    fn pending_ack(generation: u64) -> (PendingNotifyAck, oneshot::Receiver<Result<(), AppError>>) {
        let (sender, receiver) = oneshot::channel();
        (PendingNotifyAck { generation, sender }, receiver)
    }

    #[tokio::test]
    async fn training_returns_after_queueing_without_peer_ack() {
        let client = ServiceWsClient::new();
        client.connection_generation.store(1, Ordering::Release);
        *client.connected.lock().await = true;
        let (sender, mut outgoing) = mpsc::unbounded_channel();
        *client.send_channel.lock().await = Some((1, sender));
        client.send_p2p_notify_for_generation(
            "test".into(), 2, "report".into(), "grant".into(), "nat_training:{}".into(), 1,
            std::time::Instant::now() + Duration::from_millis(500),
        ).await.unwrap();
        assert!(matches!(outgoing.try_recv(), Ok(WsSendType::P2PNotify { data, .. }) if data=="nat_training:{}"));
        assert!(client.p2p_notify_acks.lock().await.is_empty());
    }

    #[tokio::test]
    async fn cancelling_signal_send_removes_ack_waiter() {
        let client = ServiceWsClient::new();
        client.connection_generation.store(1, Ordering::Release);
        *client.connected.lock().await = true;
        let (sender, mut outgoing) = mpsc::unbounded_channel();
        *client.send_channel.lock().await = Some((1, sender));
        let task = tokio::spawn({
            let client = client.clone();
            async move {
                client
                    .send_p2p_notify_for_generation(
                        "test".into(),
                        2,
                        "message".into(),
                        "synthetic".into(),
                        "{}".into(),
                        1,
                        std::time::Instant::now() + Duration::from_secs(30),
                    )
                    .await
            }
        });
        outgoing.recv().await.unwrap();
        assert_eq!(client.p2p_notify_acks.lock().await.len(), 1);
        task.abort();
        let _ = task.await;
        assert!(client.p2p_notify_acks.lock().await.is_empty());
    }

    #[tokio::test]
    async fn signal_from_old_socket_generation_never_enters_new_sender() {
        let client = ServiceWsClient::new();
        client.connection_generation.store(2, Ordering::Release);
        *client.connected.lock().await = true;
        let (sender, mut outgoing) = mpsc::unbounded_channel();
        *client.send_channel.lock().await = Some((2, sender));
        let result = client
            .send_p2p_notify_for_generation(
                "test".into(),
                2,
                "message".into(),
                "synthetic".into(),
                "{}".into(),
                1,
                std::time::Instant::now() + Duration::from_secs(5),
            )
            .await;
        assert!(result.is_err());
        assert!(outgoing.try_recv().is_err());
        assert!(client.p2p_notify_acks.lock().await.is_empty());
    }

    #[test]
    fn heartbeat_requires_three_consecutive_timeouts() {
        let mut tracker = HeartbeatTracker::default();
        let mut now = Instant::now();

        for expected in 1..=WS_MAX_CONSECUTIVE_FAILURES {
            assert!(tracker.begin_ping(now).is_some());
            now += Duration::from_secs(WS_PONG_TIMEOUT_SECS + 1);
            assert_eq!(tracker.check_timeout(now), Some(expected));
        }
        assert_eq!(tracker.consecutive_failures, WS_MAX_CONSECUTIVE_FAILURES);
    }

    #[test]
    fn matching_pong_confirms_and_resets_failures() {
        let mut tracker = HeartbeatTracker::default();
        let now = Instant::now();
        let first = tracker.begin_ping(now).unwrap();
        assert_eq!(tracker.accept_pong(&first.to_be_bytes()), Some(true));

        tracker.consecutive_failures = 2;
        let second = tracker.begin_ping(now).unwrap();
        assert_eq!(tracker.accept_pong(&second.to_be_bytes()), Some(false));
        assert_eq!(tracker.consecutive_failures, 0);
    }

    #[test]
    fn unmatched_pong_does_not_reset_failure_state() {
        let mut tracker = HeartbeatTracker::default();
        let sequence = tracker.begin_ping(Instant::now()).unwrap();
        tracker.consecutive_failures = 2;

        assert_eq!(tracker.accept_pong(&(sequence + 1).to_be_bytes()), None);
        assert_eq!(tracker.waiting_sequence, Some(sequence));
        assert_eq!(tracker.consecutive_failures, 2);
    }

    #[tokio::test]
    async fn disconnect_fails_only_waiters_from_its_generation() {
        let waiters = Arc::new(TokioMutex::new(HashMap::new()));
        let (old, old_rx) = pending_ack(4);
        let (current, mut current_rx) = pending_ack(5);
        {
            let mut pending = waiters.lock().await;
            pending.insert("old".to_string(), old);
            pending.insert("current".to_string(), current);
        }

        fail_pending_notify_acks_for_generation(&waiters, 4, "websocket_disconnected").await;

        assert_eq!(
            old_rx.await.unwrap().unwrap_err().code(),
            ErrorCode::SignalSendDisconnected
        );
        assert!(matches!(
            current_rx.try_recv(),
            Err(tokio::sync::oneshot::error::TryRecvError::Empty)
        ));
        assert_eq!(waiters.lock().await.len(), 1);
    }

    #[tokio::test]
    async fn stale_connection_cleanup_preserves_current_connection() {
        let connected = Arc::new(TokioMutex::new(true));
        let generation = Arc::new(AtomicU64::new(8));
        let (send_tx, _send_rx) = mpsc::unbounded_channel();
        let send_channel = Arc::new(TokioMutex::new(Some((8, send_tx))));
        let waiters = Arc::new(TokioMutex::new(HashMap::new()));

        let was_current = cleanup_connection_generation(
            &connected,
            &generation,
            &send_channel,
            &waiters,
            7,
            "websocket_disconnected",
        )
        .await;

        assert!(!was_current);
        assert!(*connected.lock().await);
        assert_eq!(send_channel.lock().await.as_ref().unwrap().0, 8);
    }

    #[tokio::test]
    async fn generation_change_while_cleanup_waits_preserves_connected_state() {
        let connected = Arc::new(TokioMutex::new(true));
        let connected_guard = connected.lock().await;
        let generation = Arc::new(AtomicU64::new(10));
        let (send_tx, _send_rx) = mpsc::unbounded_channel();
        let send_channel = Arc::new(TokioMutex::new(Some((11, send_tx))));
        let waiters = Arc::new(TokioMutex::new(HashMap::new()));

        let cleanup = tokio::spawn({
            let connected = connected.clone();
            let generation = generation.clone();
            let send_channel = send_channel.clone();
            let waiters = waiters.clone();
            async move {
                cleanup_connection_generation(
                    &connected,
                    &generation,
                    &send_channel,
                    &waiters,
                    10,
                    "websocket_disconnected",
                )
                .await
            }
        });

        tokio::task::yield_now().await;
        generation.store(11, Ordering::Release);
        drop(connected_guard);

        assert!(!cleanup.await.unwrap());
        assert!(*connected.lock().await);
        assert_eq!(send_channel.lock().await.as_ref().unwrap().0, 11);
    }

    #[tokio::test]
    async fn default_ws_connect_times_out_on_stalled_handshake() {
        // P1-12: 默认路由握手挂起时必须在明确超时内返回可重试的超时错误。
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let _stall_server = tokio::spawn(async move {
            let (_stream, _) = listener.accept().await.unwrap();
            // 保持连接打开但不回写 HTTP Upgrade 响应，模拟半开挂起。
            tokio::time::sleep(Duration::from_secs(30)).await;
        });

        let request = format!("ws://{addr}/ws?device_id=1&device_uuid=test")
            .into_client_request()
            .unwrap();
        let err = tokio::time::timeout(
            Duration::from_secs(2),
            connect_default_ws_stream_with_timeout(request, Duration::from_millis(120)),
        )
        .await
        .expect("connect timeout wrapper should finish promptly")
        .expect_err("stalled handshake must time out");
        assert!(
            matches!(err, tokio_tungstenite::tungstenite::Error::Io(ref io_err) if io_err.kind() == std::io::ErrorKind::TimedOut),
            "expected Io TimedOut, got {err:?}"
        );
    }

    #[tokio::test]
    async fn current_connection_cleanup_clears_sender_and_waiters() {
        let connected = Arc::new(TokioMutex::new(true));
        let generation = Arc::new(AtomicU64::new(9));
        let (send_tx, _send_rx) = mpsc::unbounded_channel();
        let send_channel = Arc::new(TokioMutex::new(Some((9, send_tx))));
        let waiters = Arc::new(TokioMutex::new(HashMap::new()));
        let (pending, receiver) = pending_ack(9);
        waiters.lock().await.insert("pending".to_string(), pending);

        let was_current = cleanup_connection_generation(
            &connected,
            &generation,
            &send_channel,
            &waiters,
            9,
            "websocket_disconnected",
        )
        .await;

        assert!(was_current);
        assert!(!*connected.lock().await);
        assert!(send_channel.lock().await.is_none());
        assert!(waiters.lock().await.is_empty());
        assert_eq!(
            receiver.await.unwrap().unwrap_err().code(),
            ErrorCode::SignalSendDisconnected
        );
    }
}
