//! Service-side bounded memory store for firewall block records (7-day TTL, max 512 entries)
//! plus Linux NFLOG / iptables DROP counter integration and atomic allow-rule helper.

use crate::gonc_ffi::ServiceBlockRecord;
use crate::service_access::{AccessProtocol, AccessRule, PortRange, ServiceAccessPolicy};
use anyhow::{anyhow, Result};
use once_cell::sync::Lazy;
use parking_lot::Mutex;
use std::collections::{HashMap, HashSet};
use std::net::Ipv4Addr;
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAX_BLOCK_RECORDS: usize = 512;
pub const BLOCK_RETENTION_MS: i64 = 7 * 24 * 60 * 60 * 1000;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct BlockKey {
    pub src_ip: String,
    pub dst_ip: String,
    pub scope: String,    // "local" | "forward"
    pub protocol: String, // "tcp" | "udp" | "icmp" | "other"
    pub dst_port: u16,
    pub diagnostic: bool,
}

#[derive(Debug, Clone)]
pub struct BlockEntry {
    pub count: u64,
    pub last_seen_ms: i64,
}

#[derive(Debug)]
pub struct FirewallBlockStore {
    pub started_at_ms: i64,
    pub entries: HashMap<BlockKey, BlockEntry>,
    pub linux_flushed_local_v4: u64,
    pub linux_flushed_local_v6: u64,
    pub linux_flushed_forward: u64,
    pub linux_baseline_local_v4: u64,
    pub linux_baseline_local_v6: u64,
    pub linux_baseline_forward: u64,
    pub linux_nflog_degraded: bool,
}

fn now_unix_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

impl FirewallBlockStore {
    pub fn new(now_ms: i64) -> Self {
        Self {
            started_at_ms: now_ms,
            entries: HashMap::new(),
            linux_flushed_local_v4: 0,
            linux_flushed_local_v6: 0,
            linux_flushed_forward: 0,
            linux_baseline_local_v4: 0,
            linux_baseline_local_v6: 0,
            linux_baseline_forward: 0,
            linux_nflog_degraded: false,
        }
    }

    pub fn prune(&mut self, now_ms: i64) {
        let cutoff = now_ms.saturating_sub(BLOCK_RETENTION_MS);
        self.entries.retain(|_, v| v.last_seen_ms >= cutoff);
    }

    pub fn record(&mut self, key: BlockKey, delta: u64, ts_ms: i64) {
        if delta == 0 {
            return;
        }
        if let Some(entry) = self.entries.get_mut(&key) {
            if ts_ms.saturating_sub(entry.last_seen_ms) > BLOCK_RETENTION_MS {
                entry.count = delta;
            } else {
                entry.count = entry.count.saturating_add(delta);
            }
            if ts_ms > entry.last_seen_ms {
                entry.last_seen_ms = ts_ms;
            }
            return;
        }
        self.prune(ts_ms);
        if self.entries.len() >= MAX_BLOCK_RECORDS {
            if let Some(oldest_key) = self
                .entries
                .iter()
                .min_by_key(|(_, v)| v.last_seen_ms)
                .map(|(k, _)| k.clone())
            {
                self.entries.remove(&oldest_key);
            }
        }
        self.entries.insert(
            key,
            BlockEntry {
                count: delta,
                last_seen_ms: ts_ms,
            },
        );
    }

    pub fn clear(&mut self, now_ms: i64, cur_v4: u64, cur_v6: u64, cur_fwd: u64) {
        self.entries.clear();
        self.started_at_ms = now_ms;
        self.linux_baseline_local_v4 = self.linux_flushed_local_v4.saturating_add(cur_v4);
        self.linux_baseline_local_v6 = self.linux_flushed_local_v6.saturating_add(cur_v6);
        self.linux_baseline_forward = self.linux_flushed_forward.saturating_add(cur_fwd);
    }

    pub fn sorted_records(&mut self, now_ms: i64) -> Vec<ServiceBlockRecord> {
        self.prune(now_ms);
        let mut list: Vec<ServiceBlockRecord> = self
            .entries
            .iter()
            .map(|(k, v)| ServiceBlockRecord {
                src_ip: k.src_ip.clone(),
                dst_ip: k.dst_ip.clone(),
                scope: k.scope.clone(),
                protocol: k.protocol.clone(),
                dst_port: k.dst_port,
                count: v.count,
                last_seen_ms: v.last_seen_ms,
                diagnostic: k.diagnostic,
            })
            .collect();
        list.sort_by(|a, b| b.last_seen_ms.cmp(&a.last_seen_ms));
        list
    }
}

static STORE: Lazy<Mutex<FirewallBlockStore>> =
    Lazy::new(|| Mutex::new(FirewallBlockStore::new(now_unix_ms())));

#[cfg(target_os = "linux")]
pub fn set_linux_nflog_degraded(degraded: bool) {
    STORE.lock().linux_nflog_degraded = degraded;
}

#[cfg(target_os = "linux")]
pub fn is_linux_nflog_degraded() -> bool {
    STORE.lock().linux_nflog_degraded
}

#[cfg(target_os = "linux")]
pub fn read_single_linux_chain_drops(tool: &str, chain: &str) -> Result<u64> {
    let out = std::process::Command::new(tool)
        .args(["-w", "2", "-nvx", "-L", chain])
        .output()?;
    if out.status.success() {
        Ok(parse_iptables_drop_packets(&String::from_utf8_lossy(
            &out.stdout,
        )))
    } else {
        let stderr = String::from_utf8_lossy(&out.stderr);
        if stderr.contains("No chain/target/match by that name") {
            Ok(0)
        } else {
            Err(anyhow!("Failed reading {tool} {chain}: {}", stderr.trim()))
        }
    }
}

#[cfg(target_os = "linux")]
pub fn initialize_linux_drop_baseline_once() {
    use std::sync::Once;
    static INIT: Once = Once::new();
    INIT.call_once(|| {
        let mut store = STORE.lock();
        if let Ok(v4) = read_single_linux_chain_drops("iptables", "P2PREMOTE_SERVICES") {
            store.linux_baseline_local_v4 = v4;
        }
        if let Ok(v6) = read_single_linux_chain_drops("ip6tables", "P2PREMOTE_SERVICES") {
            store.linux_baseline_local_v6 = v6;
        }
        if let Ok(fwd) = read_single_linux_chain_drops("iptables", "P2PREMOTE_FORWARD_SERVICES") {
            store.linux_baseline_forward = fwd;
        }
    });
}

#[cfg(target_os = "linux")]
pub fn accumulate_linux_family_flushed_drops(
    ipv6: bool,
    local_drops: Option<u64>,
    forward_drops: Option<u64>,
) {
    let mut store = STORE.lock();
    if ipv6 {
        if let Some(v6) = local_drops {
            store.linux_flushed_local_v6 = store.linux_flushed_local_v6.saturating_add(v6);
        }
    } else {
        if let Some(v4) = local_drops {
            store.linux_flushed_local_v4 = store.linux_flushed_local_v4.saturating_add(v4);
        }
        if let Some(fwd) = forward_drops {
            store.linux_flushed_forward = store.linux_flushed_forward.saturating_add(fwd);
        }
    }
}

#[cfg(target_os = "linux")]
pub fn parse_iptables_drop_packets(output: &str) -> u64 {
    let mut total = 0u64;
    for line in output.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        // `iptables -nvx -L <CHAIN>` rows: pkts bytes target prot opt in out source dest
        if cols.len() >= 3 && cols[2] == "DROP" {
            if let Ok(pkts) = cols[0].parse::<u64>() {
                total = total.saturating_add(pkts);
            }
        }
    }
    total
}

#[cfg(target_os = "linux")]
pub fn read_linux_chain_drop_counters() -> Result<(u64, u64, u64)> {
    let v4 = read_single_linux_chain_drops("iptables", "P2PREMOTE_SERVICES")?;
    let v6 = match read_single_linux_chain_drops("ip6tables", "P2PREMOTE_SERVICES") {
        Ok(v) => v,
        Err(err)
            if err
                .downcast_ref::<std::io::Error>()
                .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) =>
        {
            0
        }
        Err(err) => return Err(err),
    };
    let fwd = read_single_linux_chain_drops("iptables", "P2PREMOTE_FORWARD_SERVICES")?;
    Ok((v4, v6, fwd))
}

/// Parse an IPv4 packet payload delivered by Linux NFLOG into a bounded `BlockKey`.
pub fn parse_ipv4_packet_to_block_key(packet: &[u8], scope: &str) -> Option<BlockKey> {
    if packet.len() < 20 || (packet[0] >> 4) != 4 {
        return None;
    }
    let hlen = usize::from(packet[0] & 0x0f) * 4;
    if hlen < 20 || packet.len() < hlen {
        return None;
    }
    let src_ip = Ipv4Addr::new(packet[12], packet[13], packet[14], packet[15]).to_string();
    let dst_ip = Ipv4Addr::new(packet[16], packet[17], packet[18], packet[19]).to_string();
    let proto_num = packet[9];
    let payload = &packet[hlen..];

    let (protocol, dst_port, diagnostic) = match proto_num {
        6 => {
            if payload.len() >= 4 {
                ("tcp".to_string(), u16::from_be_bytes([payload[2], payload[3]]), false)
            } else {
                ("other".to_string(), 0, true)
            }
        }
        17 => {
            if payload.len() >= 4 {
                ("udp".to_string(), u16::from_be_bytes([payload[2], payload[3]]), false)
            } else {
                ("other".to_string(), 0, true)
            }
        }
        1 => {
            if payload.len() >= 2 && payload[0] == 8 && payload[1] == 0 {
                ("icmp".to_string(), 0, false)
            } else {
                ("other".to_string(), 0, true)
            }
        }
        _ => ("other".to_string(), 0, true),
    };

    Some(BlockKey {
        src_ip,
        dst_ip,
        scope: scope.to_string(),
        protocol,
        dst_port,
        diagnostic,
    })
}

#[cfg(target_os = "linux")]
pub fn start_linux_nflog_listener_once() {
    use std::sync::Once;
    static START: Once = Once::new();
    START.call_once(|| {
        if let Err(err) = spawn_nflog_thread() {
            tracing::warn!("[firewall_blocks] Linux NFLOG listener unavailable, falling back to counters: {err}");
            set_linux_nflog_degraded(true);
        }
    });
}

#[cfg(target_os = "linux")]
fn spawn_nflog_thread() -> Result<()> {
    // Raw Netlink NETLINK_NETFILTER (12) socket listening to NFULNL groups 100 (local) and 101 (forward).
    // UAPI constants per linux/netfilter/nfnetlink_log.h:
    //   NFULNL_CFG_CMD_BIND = 1.
    const AF_NETLINK: libc::c_int = 16;
    const SOCK_RAW: libc::c_int = 3;
    const NETLINK_NETFILTER: libc::c_int = 12;
    const NLMSG_ERROR: u16 = 2;
    const NFNL_SUBSYS_ULOG: u16 = 4;
    const NFULNL_MSG_CONFIG: u16 = 1;
    const NFULNL_MSG_PACKET: u16 = 0;
    const NFULA_PAYLOAD: u16 = 9;
    const NFULA_CFG_CMD: u16 = 1;
    const NFULA_CFG_MODE: u16 = 2;
    const NFULNL_CFG_CMD_BIND: u8 = 1;
    const NFULNL_COPY_PACKET: u8 = 2;

    let fd = unsafe { libc::socket(AF_NETLINK, SOCK_RAW, NETLINK_NETFILTER) };
    if fd < 0 {
        return Err(anyhow!(
            "socket(AF_NETLINK) failed: {}",
            std::io::Error::last_os_error()
        ));
    }

    let mut addr: libc::sockaddr_nl = unsafe { std::mem::zeroed() };
    addr.nl_family = AF_NETLINK as u16;
    addr.nl_pid = 0;
    addr.nl_groups = 0;
    let bind_rc = unsafe {
        libc::bind(
            fd,
            (&addr as *const libc::sockaddr_nl).cast(),
            std::mem::size_of::<libc::sockaddr_nl>() as libc::socklen_t,
        )
    };
    if bind_rc < 0 {
        let err = std::io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(anyhow!("bind(AF_NETLINK) failed: {err}"));
    }

    // Short receive timeout during setup so ACK verification never hangs.
    let setup_tv = libc::timeval {
        tv_sec: 1,
        tv_usec: 0,
    };
    let rc_to = unsafe {
        libc::setsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_RCVTIMEO,
            (&setup_tv as *const libc::timeval).cast(),
            std::mem::size_of::<libc::timeval>() as libc::socklen_t,
        )
    };
    if rc_to < 0 {
        let err = std::io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(anyhow!("setsockopt(SO_RCVTIMEO) failed: {err}"));
    }

    fn send_group_bind_and_verify_ack(
        fd: libc::c_int,
        seq: u32,
        group: u16,
        pf: u8,
        copy_range: u32,
    ) -> Result<()> {
        let mut buf = Vec::with_capacity(64);
        buf.extend_from_slice(&[0u8; 20]);
        let msg_type = (NFNL_SUBSYS_ULOG << 8) | NFULNL_MSG_CONFIG;
        buf[4..6].copy_from_slice(&msg_type.to_ne_bytes());
        buf[6..8].copy_from_slice(&(0x0001u16 | 0x0004u16).to_ne_bytes()); // NLM_F_REQUEST | NLM_F_ACK
        buf[8..12].copy_from_slice(&seq.to_ne_bytes());
        buf[16] = pf;
        buf[17] = 0;
        buf[18..20].copy_from_slice(&group.to_be_bytes());

        // NFULA_CFG_CMD: nla_len=5, padded to 8
        buf.extend_from_slice(&5u16.to_ne_bytes());
        buf.extend_from_slice(&NFULA_CFG_CMD.to_ne_bytes());
        buf.push(NFULNL_CFG_CMD_BIND);
        buf.extend_from_slice(&[0u8; 3]);

        // NFULA_CFG_MODE: nla_len=10, padded to 12
        buf.extend_from_slice(&10u16.to_ne_bytes());
        buf.extend_from_slice(&NFULA_CFG_MODE.to_ne_bytes());
        buf.extend_from_slice(&copy_range.to_be_bytes());
        buf.push(NFULNL_COPY_PACKET);
        buf.push(0);
        buf.extend_from_slice(&[0u8; 2]);

        let total_len = buf.len() as u32;
        buf[0..4].copy_from_slice(&total_len.to_ne_bytes());
        let sent = unsafe { libc::send(fd, buf.as_ptr().cast(), buf.len(), 0) };
        if sent < 0 {
            return Err(anyhow!(
                "send NFLOG group bind failed: {}",
                std::io::Error::last_os_error()
            ));
        }

        // Loop until deadline, skipping interleaved packet notifications until matching NLMSG_ERROR ACK arrives.
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
        let mut ack = [0u8; 4096];
        while std::time::Instant::now() < deadline {
            let n = unsafe { libc::recv(fd, ack.as_mut_ptr().cast(), ack.len(), 0) };
            if n < 20 {
                continue;
            }
            let total = n as usize;
            let mut off = 0usize;
            while off + 20 <= total {
                let msg_len = u32::from_ne_bytes([
                    ack[off],
                    ack[off + 1],
                    ack[off + 2],
                    ack[off + 3],
                ]) as usize;
                if msg_len < 20 || off + msg_len > total {
                    break;
                }
                let ack_type = u16::from_ne_bytes([ack[off + 4], ack[off + 5]]);
                let ack_seq = u32::from_ne_bytes([
                    ack[off + 8],
                    ack[off + 9],
                    ack[off + 10],
                    ack[off + 11],
                ]);
                if ack_type == NLMSG_ERROR && ack_seq == seq {
                    let err_code = i32::from_ne_bytes([
                        ack[off + 16],
                        ack[off + 17],
                        ack[off + 18],
                        ack[off + 19],
                    ]);
                    if err_code != 0 {
                        return Err(anyhow!(
                            "NFLOG group {group} bind rejected: errno={}",
                            -err_code
                        ));
                    }
                    return Ok(());
                }
                off += (msg_len + 3) & !3;
            }
        }
        Err(anyhow!("NFLOG group {group} bind ACK timed out"))
    }

    let af_inet = libc::AF_INET as u8;
    // Bind NFLOG groups 100 (local) and 101 (forward).
    let setup_res = (|| -> Result<()> {
        send_group_bind_and_verify_ack(fd, 1, 100, af_inet, 128)?;
        send_group_bind_and_verify_ack(fd, 2, 101, af_inet, 128)?;
        Ok(())
    })();
    if let Err(err) = setup_res {
        unsafe { libc::close(fd) };
        return Err(err);
    }

    // Clear receive timeout for blocking packet receive loop.
    let zero_tv = libc::timeval {
        tv_sec: 0,
        tv_usec: 0,
    };
    unsafe {
        libc::setsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_RCVTIMEO,
            (&zero_tv as *const libc::timeval).cast(),
            std::mem::size_of::<libc::timeval>() as libc::socklen_t,
        );
    }

    std::thread::Builder::new()
        .name("p2premote-nflog".into())
        .spawn(move || {
            let mut buf = vec![0u8; 8192];
            loop {
                let n = unsafe { libc::recv(fd, buf.as_mut_ptr().cast(), buf.len(), 0) };
                if n <= 0 {
                    std::thread::sleep(std::time::Duration::from_millis(200));
                    continue;
                }
                let mut off = 0usize;
                let total = n as usize;
                while off + 20 <= total {
                    let msg_len = u32::from_ne_bytes([
                        buf[off],
                        buf[off + 1],
                        buf[off + 2],
                        buf[off + 3],
                    ]) as usize;
                    if msg_len < 20 || off + msg_len > total {
                        break;
                    }
                    let msg_type = u16::from_ne_bytes([buf[off + 4], buf[off + 5]]);
                    if msg_type == ((NFNL_SUBSYS_ULOG << 8) | NFULNL_MSG_PACKET) {
                        let group = u16::from_be_bytes([buf[off + 18], buf[off + 19]]);
                        let scope = match group {
                            100 => "local",
                            101 => "forward",
                            _ => {
                                off += (msg_len + 3) & !3;
                                continue;
                            }
                        };
                        let mut attr_off = off + 20;
                        let msg_end = off + msg_len;
                        let mut payload_slice: Option<&[u8]> = None;
                        while attr_off + 4 <= msg_end {
                            let alen =
                                u16::from_ne_bytes([buf[attr_off], buf[attr_off + 1]]) as usize;
                            let atype =
                                u16::from_ne_bytes([buf[attr_off + 2], buf[attr_off + 3]]) & 0x3fff;
                            if alen < 4 || attr_off + alen > msg_end {
                                break;
                            }
                            if atype == NFULA_PAYLOAD {
                                payload_slice = Some(&buf[attr_off + 4..attr_off + alen]);
                            }
                            attr_off += (alen + 3) & !3;
                        }
                        if let Some(pkt) = payload_slice {
                            if let Some(key) = parse_ipv4_packet_to_block_key(pkt, scope) {
                                STORE.lock().record(key, 1, now_unix_ms());
                            }
                        }
                    }
                    off += (msg_len + 3) & !3;
                }
            }
        })?;
    Ok(())
}

/// Build the full firewall blocks snapshot enriched with active peer names, per-peer routes, and policy.
pub fn snapshot(
    peer_ip_to_device: &HashMap<String, (i64, String)>,
    peer_ip_to_routes: &HashMap<String, Vec<String>>,
) -> Result<serde_json::Value> {
    let config = crate::config::load_machine_config()?;
    let policy_status = crate::service_access::status()?;
    let policy = policy_status["policy"].clone();
    let policy_applied = policy_status["applied"].as_bool().unwrap_or(false);

    #[cfg(not(target_os = "linux"))]
    let (mode, started_at_ms, local_dropped, forward_dropped, raw_items) = {
        let mut snap = crate::gonc_ffi::get_service_access_blocks(std::path::Path::new(
            &config.p2p_punch_path,
        ))?;
        snap.items.sort_by(|a, b| b.last_seen_ms.cmp(&a.last_seen_ms));
        (
            "detail".to_string(),
            snap.started_at_ms,
            snap.local_dropped,
            snap.forward_dropped,
            snap.items,
        )
    };

    #[cfg(target_os = "linux")]
    let (mode, started_at_ms, local_dropped, forward_dropped, raw_items) = {
        let _ = &config;
        let mut store = STORE.lock();
        let (cur_v4, cur_v6, cur_fwd) = read_linux_chain_drop_counters()?;
        let total_local = store
            .linux_flushed_local_v4
            .saturating_add(cur_v4)
            .saturating_sub(store.linux_baseline_local_v4)
            .saturating_add(
                store
                    .linux_flushed_local_v6
                    .saturating_add(cur_v6)
                    .saturating_sub(store.linux_baseline_local_v6),
            );
        let total_fwd = store
            .linux_flushed_forward
            .saturating_add(cur_fwd)
            .saturating_sub(store.linux_baseline_forward);
        if store.linux_nflog_degraded {
            (
                "count_only".to_string(),
                store.started_at_ms,
                total_local,
                total_fwd,
                Vec::new(),
            )
        } else {
            let items = store.sorted_records(now_unix_ms());
            (
                "detail".to_string(),
                store.started_at_ms,
                total_local,
                total_fwd,
                items,
            )
        }
    };

    let enriched_items: Vec<serde_json::Value> = raw_items
        .into_iter()
        .map(|item| {
            let (peer_device_id, peer_name) = peer_ip_to_device
                .get(&item.src_ip)
                .map(|(id, name)| (Some(*id), Some(name.clone())))
                .unwrap_or((None, None));
            let peer_routes = peer_ip_to_routes
                .get(&item.src_ip)
                .cloned()
                .unwrap_or_default();
            serde_json::json!({
                "src_ip": item.src_ip,
                "peer_device_id": peer_device_id,
                "peer_name": peer_name,
                "peer_routes": peer_routes,
                "dst_ip": item.dst_ip,
                "scope": item.scope,
                "protocol": item.protocol,
                "dst_port": item.dst_port,
                "count": item.count,
                "last_seen_ms": item.last_seen_ms,
                "diagnostic": item.diagnostic,
            })
        })
        .collect();

    let mut unique_routes: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for list in peer_ip_to_routes.values() {
        for r in list {
            if seen.insert(r.clone()) {
                unique_routes.push(r.clone());
            }
        }
    }

    Ok(serde_json::json!({
        "mode": mode,
        "started_at_ms": started_at_ms,
        "local_dropped": local_dropped,
        "forward_dropped": forward_dropped,
        "policy_applied": policy_applied,
        "policy": policy,
        "active_tunnel_routes": unique_routes,
        "items": enriched_items,
    }))
}

pub fn clear() -> Result<()> {
    #[cfg(not(target_os = "linux"))]
    {
        let config = crate::config::load_machine_config()?;
        crate::gonc_ffi::clear_service_access_blocks(std::path::Path::new(&config.p2p_punch_path))?;
        STORE.lock().clear(now_unix_ms(), 0, 0, 0);
    }
    #[cfg(target_os = "linux")]
    {
        let mut store = STORE.lock();
        let (cur_v4, cur_v6, cur_fwd) = read_linux_chain_drop_counters()?;
        store.clear(now_unix_ms(), cur_v4, cur_v6, cur_fwd);
    }
    Ok(())
}

/// 纯函数计算单条防火墙拦截项的最小权限放行策略（供策略锁事务与单元测试共用）。
/// 若新增转发 `/32` 会导致转发 `any` 规则覆盖范围超出 `expected_any_rules`，返回 `SCOPE_EXPANDED_BY_ANY`。
pub fn compute_allow_blocked_item_policy(
    current: &ServiceAccessPolicy,
    scope: &str,
    dst_ip: &str,
    protocol: &str,
    port: u16,
    expected_any_rules: &[AccessRule],
) -> Result<Option<ServiceAccessPolicy>> {
    let is_forward = match scope.trim().to_ascii_lowercase().as_str() {
        "local" => false,
        "forward" => true,
        other => return Err(anyhow!("Unsupported block scope: {other}")),
    };
    let (target, parsed_forward_ip) = if is_forward {
        let parsed: Ipv4Addr = dst_ip
            .trim()
            .parse()
            .map_err(|_| anyhow!("Invalid forwarded IPv4 address: {dst_ip}"))?;
        let ip_str = parsed.to_string();
        (format!("{ip_str}/32"), Some(ip_str))
    } else {
        ("local".to_string(), None)
    };
    let (proto, port_any, ports) = match protocol.trim().to_ascii_lowercase().as_str() {
        "tcp" => {
            if port == 0 {
                return Err(anyhow!("Port must be 1–65535"));
            }
            (
                AccessProtocol::Tcp,
                false,
                vec![PortRange {
                    start: port,
                    end: port,
                }],
            )
        }
        "udp" => {
            if port == 0 {
                return Err(anyhow!("Port must be 1–65535"));
            }
            (
                AccessProtocol::Udp,
                false,
                vec![PortRange {
                    start: port,
                    end: port,
                }],
            )
        }
        "icmp" => (AccessProtocol::Icmp, true, Vec::new()),
        other => return Err(anyhow!("Unsupported protocol for allow rule: {other}")),
    };

    if let Some(ref forward_ip) = parsed_forward_ip {
        crate::service_access::validate_forwarding_any_scope_expansion(
            current,
            forward_ip,
            expected_any_rules,
        )?;
    }

    let mut rules = current.rules.clone().unwrap_or_default();
    rules.push(AccessRule {
        target,
        protocol: proto,
        port_any,
        ports,
    });
    let next = ServiceAccessPolicy {
        rules: Some(rules),
        ..Default::default()
    }
    .normalized()?;
    if &next == current {
        Ok(None)
    } else {
        Ok(Some(next))
    }
}

/// Atomically add a minimal-privilege allow rule for a blocked item inside the policy lock.
/// Rejects the commit with `SCOPE_EXPANDED_BY_ANY` if adding a new forwarding `/32` would
/// grant any forwarding `any` permission beyond `expected_any_rules`.
pub fn allow_blocked_item(
    scope: &str,
    dst_ip: &str,
    protocol: &str,
    port: u16,
    expected_any_rules: &[AccessRule],
) -> Result<ServiceAccessPolicy> {
    crate::service_access::update_with_settings(
        |current| {
            compute_allow_blocked_item_policy(
                current,
                scope,
                dst_ip,
                protocol,
                port,
                expected_any_rules,
            )
        },
        |_| Ok(()),
    )
}

/// 解耦“放行策略提交”与“拦截快照刷新”：
/// - 放行提交失败时直接返回错误；
/// - 放行提交成功后即便读取快照失败，也返回成功结果，并显式标记 `snapshot_refreshed: false`、`snapshot: null` 与 `snapshot_error`。
fn allow_blocked_item_with_snapshot_via<A, S>(
    allow_fn: A,
    snapshot_fn: S,
) -> Result<serde_json::Value>
where
    A: FnOnce() -> Result<ServiceAccessPolicy>,
    S: FnOnce() -> Result<serde_json::Value>,
{
    let committed_policy = allow_fn()?;
    match snapshot_fn() {
        Ok(snap) => {
            let mut body = serde_json::Map::new();
            if let Some(obj) = snap.as_object() {
                for (k, v) in obj {
                    body.insert(k.clone(), v.clone());
                }
            }
            body.insert("allowed".to_string(), serde_json::Value::Bool(true));
            body.entry("policy_applied".to_string())
                .or_insert_with(|| serde_json::Value::Bool(true));
            body.entry("policy".to_string()).or_insert_with(|| {
                serde_json::to_value(&committed_policy).unwrap_or(serde_json::Value::Null)
            });
            body.insert(
                "snapshot_refreshed".to_string(),
                serde_json::Value::Bool(true),
            );
            body.insert("snapshot_error".to_string(), serde_json::Value::Null);
            body.insert("snapshot".to_string(), snap);
            Ok(serde_json::Value::Object(body))
        }
        Err(err) => {
            tracing::warn!("[firewall_blocks] allow succeeded but snapshot refresh failed: {err}");
            Ok(serde_json::json!({
                "allowed": true,
                "policy_applied": true,
                "policy": committed_policy,
                "snapshot_refreshed": false,
                "snapshot": null,
                "snapshot_error": err.to_string(),
            }))
        }
    }
}

/// 执行原子放行并尽力刷新拦截快照（写入与快照刷新结果分离）。
pub fn allow_blocked_item_with_snapshot(
    scope: &str,
    dst_ip: &str,
    protocol: &str,
    port: u16,
    expected_any_rules: &[AccessRule],
    peer_ip_to_device: &HashMap<String, (i64, String)>,
    peer_ip_to_routes: &HashMap<String, Vec<String>>,
) -> Result<serde_json::Value> {
    allow_blocked_item_with_snapshot_via(
        || allow_blocked_item(scope, dst_ip, protocol, port, expected_any_rules),
        || snapshot(peer_ip_to_device, peer_ip_to_routes),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn store_aggregates_enforces_512_cap_and_7_day_retention() {
        let mut store = FirewallBlockStore::new(1_000_000);
        let k1 = BlockKey {
            src_ip: "100.99.0.8".into(),
            dst_ip: "100.99.0.1".into(),
            scope: "local".into(),
            protocol: "tcp".into(),
            dst_port: 445,
            diagnostic: false,
        };
        store.record(k1.clone(), 1, 1_000_000);
        store.record(k1.clone(), 2, 1_005_000);
        assert_eq!(store.entries.get(&k1).unwrap().count, 3);

        // Fill beyond MAX_BLOCK_RECORDS (512) -> oldest entry evicted.
        for i in 0..MAX_BLOCK_RECORDS {
            let key = BlockKey {
                src_ip: "100.99.0.9".into(),
                dst_ip: "192.168.1.50".into(),
                scope: "forward".into(),
                protocol: "tcp".into(),
                dst_port: (1000 + i) as u16,
                diagnostic: false,
            };
            store.record(key, 1, 2_000_000 + (i as i64) * 10);
        }
        assert_eq!(store.entries.len(), MAX_BLOCK_RECORDS);
        assert!(!store.entries.contains_key(&k1));

        // Entries older than 7 days are pruned.
        let future = 2_000_000 + BLOCK_RETENTION_MS + 100_000;
        let records = store.sorted_records(future);
        assert!(records.is_empty());
    }

    #[test]
    fn parse_ipv4_packet_extracts_tcp_udp_and_icmp_echo() {
        let mut tcp = vec![0u8; 24];
        tcp[0] = 0x45;
        tcp[9] = 6;
        tcp[12..16].copy_from_slice(&[100, 99, 0, 8]);
        tcp[16..20].copy_from_slice(&[192, 168, 1, 50]);
        tcp[22..24].copy_from_slice(&5001u16.to_be_bytes());
        let key = parse_ipv4_packet_to_block_key(&tcp, "forward").unwrap();
        assert_eq!(key.src_ip, "100.99.0.8");
        assert_eq!(key.dst_ip, "192.168.1.50");
        assert_eq!(key.protocol, "tcp");
        assert_eq!(key.dst_port, 5001);
        assert!(!key.diagnostic);

        let mut icmp = vec![0u8; 28];
        icmp[0] = 0x45;
        icmp[9] = 1;
        icmp[12..16].copy_from_slice(&[100, 99, 0, 8]);
        icmp[16..20].copy_from_slice(&[100, 99, 0, 1]);
        icmp[20] = 8; // echo request
        let key2 = parse_ipv4_packet_to_block_key(&icmp, "local").unwrap();
        assert_eq!(key2.protocol, "icmp");
        assert_eq!(key2.dst_port, 0);
        assert!(!key2.diagnostic);
    }

    /// PR 护栏 #3：放行写入已提交落盘，随后读取拦截快照失败。
    /// 断言策略已持久化，且响应明确返回 `allowed: true` + `snapshot_refreshed: false` + `snapshot: null` + `snapshot_error`。
    #[test]
    fn pr_guardrail_3_allow_commit_succeeds_and_persists_even_when_snapshot_refresh_fails() {
        let temp_path = std::env::temp_dir().join(format!(
            "p2premote_guardrail3_{}_{}.json",
            std::process::id(),
            now_unix_ms()
        ));

        let baseline = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "192.168.1.0/24".into(),
                protocol: AccessProtocol::Tcp,
                port_any: false,
                ports: vec![PortRange {
                    start: 443,
                    end: 443,
                }],
            }]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        let response = allow_blocked_item_with_snapshot_via(
            || {
                let next = compute_allow_blocked_item_policy(
                    &baseline,
                    "forward",
                    "192.168.2.50",
                    "tcp",
                    8443,
                    &[],
                )?
                .expect("new rule must produce updated policy");
                // 模拟策略写入磁盘持久化成功。
                std::fs::write(&temp_path, serde_json::to_vec(&next)?)?;
                Ok(next)
            },
            || Err(anyhow!("FFI block counter read failed")),
        )
        .expect("commit succeeded so overall call must not fail");

        // 1) 校验策略确实已经落盘持久化。
        let persisted: ServiceAccessPolicy =
            serde_json::from_slice(&std::fs::read(&temp_path).unwrap()).unwrap();
        let _ = std::fs::remove_file(&temp_path);
        assert!(persisted.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 8443));
        assert!(!persisted.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 80));

        // 2) 校验返回结构明确区分写入成功与快照刷新失败。
        assert_eq!(response["allowed"], serde_json::json!(true));
        assert_eq!(response["policy_applied"], serde_json::json!(true));
        assert_eq!(
            response["policy"],
            serde_json::to_value(&persisted).unwrap()
        );
        assert_eq!(response["snapshot_refreshed"], serde_json::json!(false));
        assert!(response["snapshot"].is_null());
        assert_eq!(
            response["snapshot_error"],
            serde_json::json!("FFI block counter read failed")
        );

        // 3) 快照读取成功时同时返回新旧兼容字段。
        let ok_response = allow_blocked_item_with_snapshot_via(
            || Ok(persisted.clone()),
            || {
                Ok(serde_json::json!({
                    "mode": "detail",
                    "started_at_ms": 123,
                    "local_dropped": 1,
                    "forward_dropped": 2,
                    "policy_applied": true,
                    "policy": persisted,
                    "active_tunnel_routes": ["192.168.1.0/24"],
                    "items": [],
                }))
            },
        )
        .unwrap();
        assert_eq!(ok_response["allowed"], serde_json::json!(true));
        assert_eq!(ok_response["snapshot_refreshed"], serde_json::json!(true));
        assert!(ok_response["snapshot_error"].is_null());
        assert_eq!(ok_response["mode"], serde_json::json!("detail"));
        assert_eq!(ok_response["snapshot"]["forward_dropped"], serde_json::json!(2));

        // 4) 放行本身失败时不得调用快照读取，直接返回错误。
        let mut snapshot_called = false;
        let err = allow_blocked_item_with_snapshot_via(
            || Err(anyhow!("apply rejected")),
            || {
                snapshot_called = true;
                Ok(serde_json::json!({}))
            },
        )
        .unwrap_err();
        assert!(!snapshot_called);
        assert!(err.to_string().contains("apply rejected"));
    }
}
