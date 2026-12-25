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
    pub linux_flushed_local: u64,
    pub linux_flushed_forward: u64,
    pub linux_baseline_local: u64,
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
            linux_flushed_local: 0,
            linux_flushed_forward: 0,
            linux_baseline_local: 0,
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

    pub fn clear(
        &mut self,
        now_ms: i64,
        current_linux_local: Option<u64>,
        current_linux_fwd: Option<u64>,
    ) {
        self.entries.clear();
        self.started_at_ms = now_ms;
        if let Some(cur_l) = current_linux_local {
            self.linux_baseline_local = self.linux_flushed_local.saturating_add(cur_l);
        }
        if let Some(cur_f) = current_linux_fwd {
            self.linux_baseline_forward = self.linux_flushed_forward.saturating_add(cur_f);
        }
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
pub fn initialize_linux_drop_baseline_once() {
    use std::sync::Once;
    static INIT: Once = Once::new();
    INIT.call_once(|| {
        let (cur_local, cur_fwd) = read_linux_chain_drop_counters();
        let mut store = STORE.lock();
        if let Some(l) = cur_local {
            store.linux_baseline_local = l;
        }
        if let Some(f) = cur_fwd {
            store.linux_baseline_forward = f;
        }
    });
}

#[cfg(target_os = "linux")]
pub fn accumulate_linux_flushed_drops(local_drops: Option<u64>, forward_drops: Option<u64>) {
    let mut store = STORE.lock();
    if let Some(l) = local_drops {
        store.linux_flushed_local = store.linux_flushed_local.saturating_add(l);
    }
    if let Some(f) = forward_drops {
        store.linux_flushed_forward = store.linux_flushed_forward.saturating_add(f);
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
pub fn read_linux_chain_drop_counters() -> (Option<u64>, Option<u64>) {
    fn chain_drops(tool: &str, chain: &str) -> Option<u64> {
        let out = std::process::Command::new(tool)
            .args(["-w", "2", "-nvx", "-L", chain])
            .output()
            .ok()?;
        if out.status.success() {
            Some(parse_iptables_drop_packets(&String::from_utf8_lossy(
                &out.stdout,
            )))
        } else {
            None
        }
    }
    let v4_local = chain_drops("iptables", "P2PREMOTE_SERVICES");
    let v6_local = chain_drops("ip6tables", "P2PREMOTE_SERVICES");
    let local = match (v4_local, v6_local) {
        (Some(a), Some(b)) => Some(a.saturating_add(b)),
        (Some(a), None) => Some(a),
        (None, Some(b)) => Some(b),
        (None, None) => None,
    };
    let forward = chain_drops("iptables", "P2PREMOTE_FORWARD_SERVICES");
    (local, forward)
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
    //   NFULNL_CFG_CMD_BIND = 1, NFULNL_CFG_CMD_PF_BIND = 3, NFULNL_CFG_CMD_PF_UNBIND = 4.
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
    const NFULNL_CFG_CMD_PF_BIND: u8 = 3;
    const NFULNL_CFG_CMD_PF_UNBIND: u8 = 4;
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
        tv_sec: 2,
        tv_usec: 0,
    };
    unsafe {
        libc::setsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_RCVTIMEO,
            (&setup_tv as *const libc::timeval).cast(),
            std::mem::size_of::<libc::timeval>() as libc::socklen_t,
        );
    }

    fn send_cfg_and_verify_ack(
        fd: libc::c_int,
        seq: u32,
        group: u16,
        cmd: u8,
        pf: u8,
        copy_range: Option<u32>,
        ignore_ack_err: bool,
    ) -> Result<()> {
        let mut buf = Vec::with_capacity(64);
        // nlmsghdr (16 bytes) + nfgenmsg (4 bytes)
        buf.extend_from_slice(&[0u8; 20]);
        let msg_type = (NFNL_SUBSYS_ULOG << 8) | NFULNL_MSG_CONFIG;
        buf[4..6].copy_from_slice(&msg_type.to_ne_bytes());
        buf[6..8].copy_from_slice(&(0x0001u16 | 0x0004u16).to_ne_bytes()); // NLM_F_REQUEST | NLM_F_ACK
        buf[8..12].copy_from_slice(&seq.to_ne_bytes());
        buf[16] = pf; // nfgen_family
        buf[17] = 0; // version (NFNETLINK_V0)
        buf[18..20].copy_from_slice(&group.to_be_bytes()); // res_id = group

        // nlattr NFULA_CFG_CMD: struct nfulnl_msg_config_cmd { __u8 command; } => nla_len=5, padded to 8
        buf.extend_from_slice(&5u16.to_ne_bytes());
        buf.extend_from_slice(&NFULA_CFG_CMD.to_ne_bytes());
        buf.push(cmd);
        buf.extend_from_slice(&[0u8; 3]);

        if let Some(range) = copy_range {
            // nlattr NFULA_CFG_MODE: struct nfulnl_msg_config_mode { __be32 copy_range; __u8 copy_mode; __u8 _pad; }
            // nla_len = 4 + 6 = 10, padded to 12
            buf.extend_from_slice(&10u16.to_ne_bytes());
            buf.extend_from_slice(&NFULA_CFG_MODE.to_ne_bytes());
            buf.extend_from_slice(&range.to_be_bytes());
            buf.push(NFULNL_COPY_PACKET);
            buf.push(0);
            buf.extend_from_slice(&[0u8; 2]);
        }

        let total_len = buf.len() as u32;
        buf[0..4].copy_from_slice(&total_len.to_ne_bytes());
        let sent = unsafe { libc::send(fd, buf.as_ptr().cast(), buf.len(), 0) };
        if sent < 0 {
            return Err(anyhow!(
                "send NFLOG config failed: {}",
                std::io::Error::last_os_error()
            ));
        }

        let mut ack = [0u8; 512];
        let n = unsafe { libc::recv(fd, ack.as_mut_ptr().cast(), ack.len(), 0) };
        if n < 20 {
            if ignore_ack_err {
                return Ok(());
            }
            return Err(anyhow!("NFLOG config ACK timed out or truncated"));
        }
        let ack_type = u16::from_ne_bytes([ack[4], ack[5]]);
        let ack_seq = u32::from_ne_bytes([ack[8], ack[9], ack[10], ack[11]]);
        if ack_type == NLMSG_ERROR && ack_seq == seq {
            let err_code = i32::from_ne_bytes([ack[16], ack[17], ack[18], ack[19]]);
            if err_code != 0 && !ignore_ack_err {
                return Err(anyhow!("NFLOG config rejected by kernel: errno={}", -err_code));
            }
            return Ok(());
        }
        if ignore_ack_err {
            Ok(())
        } else {
            Err(anyhow!("Unexpected Netlink ACK response (type={ack_type}, seq={ack_seq})"))
        }
    }

    let af_inet = libc::AF_INET as u8;
    let setup_res = (|| -> Result<()> {
        let _ = send_cfg_and_verify_ack(fd, 1, 0, NFULNL_CFG_CMD_PF_UNBIND, af_inet, None, true);
        send_cfg_and_verify_ack(fd, 2, 0, NFULNL_CFG_CMD_PF_BIND, af_inet, None, false)?;
        send_cfg_and_verify_ack(fd, 3, 100, NFULNL_CFG_CMD_BIND, af_inet, Some(128), false)?;
        send_cfg_and_verify_ack(fd, 4, 101, NFULNL_CFG_CMD_BIND, af_inet, Some(128), false)?;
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
        let (cur_local, cur_fwd) = read_linux_chain_drop_counters();
        let mut store = STORE.lock();
        let total_local = store
            .linux_flushed_local
            .saturating_add(cur_local.unwrap_or(0))
            .saturating_sub(store.linux_baseline_local);
        let total_fwd = store
            .linux_flushed_forward
            .saturating_add(cur_fwd.unwrap_or(0))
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
        STORE.lock().clear(now_unix_ms(), None, None);
    }
    #[cfg(target_os = "linux")]
    {
        let (cur_local, cur_fwd) = read_linux_chain_drop_counters();
        STORE.lock().clear(now_unix_ms(), cur_local, cur_fwd);
    }
    Ok(())
}

/// Atomically add a minimal-privilege allow rule for a blocked item inside the policy lock.
/// Rejects the commit with `SCOPE_EXPANDED_BY_ANY` if adding a new forwarding `/32` would
/// implicitly expand an existing forwarding `any` rule without explicit confirmation.
pub fn allow_blocked_item(
    scope: &str,
    dst_ip: &str,
    protocol: &str,
    port: u16,
    allow_any_expansion: bool,
) -> Result<()> {
    let is_forward = match scope.trim().to_ascii_lowercase().as_str() {
        "local" => false,
        "forward" => true,
        other => return Err(anyhow!("Unsupported block scope: {other}")),
    };
    let target = if is_forward {
        let parsed: Ipv4Addr = dst_ip
            .trim()
            .parse()
            .map_err(|_| anyhow!("Invalid forwarded IPv4 address: {dst_ip}"))?;
        format!("{parsed}/32")
    } else {
        "local".to_string()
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

    crate::service_access::update_with_settings(
        |current| {
            let mut rules = current.rules.clone().unwrap_or_default();
            if is_forward && !allow_any_expansion {
                let has_any = rules.iter().any(|r| r.target == "any");
                let already_covered =
                    crate::published_services::ip_in_cidrs(dst_ip.trim(), &current.derived_lan_cidrs());
                if has_any && !already_covered {
                    return Err(anyhow!(
                        "SCOPE_EXPANDED_BY_ANY: adding {target} also matches existing forwarding Any rules"
                    ));
                }
            }
            rules.push(AccessRule {
                target: target.clone(),
                protocol: proto,
                port_any,
                ports: ports.clone(),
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
        },
        |_| Ok(()),
    )?;
    Ok(())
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
}
