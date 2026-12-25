//! Unified ingress & LAN-forwarding access policy.
use crate::wgvpn_exchange::{ipv4_mask_from_prefix, ipv4_to_u32, parse_ipv4_cidr};
use anyhow::{anyhow, Result};
use once_cell::sync::Lazy;
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::net::Ipv4Addr;

pub const MAX_ACCESS_RULES: usize = 256;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AccessMode {
    #[default]
    All,
    Allowlist,
    Deny,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AccessProtocol {
    Any,
    Tcp,
    Udp,
    Icmp,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PortRange {
    pub start: u16,
    pub end: u16,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AccessRule {
    /// "local" | "any" | canonical IPv4 CIDR (e.g. "192.168.1.50/32", "192.168.1.0/24").
    pub target: String,
    pub protocol: AccessProtocol,
    /// When true, matches any port (always normalized to true for ICMP).
    #[serde(default)]
    pub port_any: bool,
    /// Port ranges (1–65535); empty when `port_any` is true or `protocol == Icmp`.
    #[serde(default)]
    pub ports: Vec<PortRange>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ServiceAccessPolicy {
    #[serde(default)]
    pub mode: AccessMode,
    #[serde(default)]
    pub tcp: Vec<PortRange>,
    #[serde(default)]
    pub udp: Vec<PortRange>,
    #[serde(default)]
    pub allow_ping: bool,
    /// Unified allow-rules union covering both local host and forwarded LAN targets.
    /// `None` preserves legacy `(mode, tcp, udp, allow_ping)` + `wgvpn_lan_*` configs.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rules: Option<Vec<AccessRule>>,
}

fn normalize_port_ranges(ranges: &mut Vec<PortRange>) -> Result<()> {
    if ranges.len() > 256 {
        return Err(anyhow!("At most 256 port ranges per protocol"));
    }
    if ranges.iter().any(|r| r.start == 0 || r.start > r.end) {
        return Err(anyhow!("Ports must be 1–65535, with start <= end"));
    }
    ranges.sort_by_key(|r| (r.start, r.end));
    let mut merged: Vec<PortRange> = Vec::new();
    for range in ranges.drain(..) {
        if let Some(last) = merged.last_mut() {
            if u32::from(range.start) <= u32::from(last.end) + 1 {
                last.end = last.end.max(range.end);
                continue;
            }
        }
        merged.push(range);
    }
    *ranges = merged;
    Ok(())
}

pub fn normalize_access_target(raw: &str) -> Result<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(anyhow!("Target cannot be empty"));
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower == "local" || lower == "any" {
        return Ok(lower);
    }
    if let Some((ip_part, prefix_part)) = trimmed.split_once('/') {
        let ip: Ipv4Addr = ip_part
            .trim()
            .parse()
            .map_err(|_| anyhow!("Invalid IPv4 CIDR: {trimmed}"))?;
        let prefix: u8 = prefix_part
            .trim()
            .parse()
            .map_err(|_| anyhow!("Invalid CIDR prefix: {trimmed}"))?;
        if prefix == 0 || prefix > 32 {
            return Err(anyhow!("CIDR prefix must be 1–32: {trimmed}"));
        }
        let mask = ipv4_mask_from_prefix(prefix);
        let net = Ipv4Addr::from(u32::from(ip) & mask);
        Ok(format!("{net}/{prefix}"))
    } else {
        let ip: Ipv4Addr = trimmed
            .parse()
            .map_err(|_| anyhow!("Invalid IPv4 address or CIDR: {trimmed}"))?;
        Ok(format!("{ip}/32"))
    }
}

fn target_covers_ipv4(target: &str, ip_u32: u32) -> bool {
    if target == "any" {
        return true;
    }
    if target == "local" {
        return false;
    }
    if let Ok((net, prefix)) = parse_ipv4_cidr(target) {
        let mask = ipv4_mask_from_prefix(prefix);
        (ip_u32 & mask) == (net & mask)
    } else {
        false
    }
}

fn rule_matches_transport_port(rule: &AccessRule, transport: &str, port: u16) -> bool {
    let proto_ok = match rule.protocol {
        AccessProtocol::Any => transport == "tcp" || transport == "udp",
        AccessProtocol::Tcp => transport == "tcp",
        AccessProtocol::Udp => transport == "udp",
        AccessProtocol::Icmp => false,
    };
    if !proto_ok {
        return false;
    }
    if rule.port_any {
        return true;
    }
    rule.ports.iter().any(|r| port >= r.start && port <= r.end)
}

impl ServiceAccessPolicy {
    pub fn normalized(mut self) -> Result<Self> {
        normalize_port_ranges(&mut self.tcp)?;
        normalize_port_ranges(&mut self.udp)?;

        if let Some(raw_rules) = self.rules.take() {
            if raw_rules.len() > MAX_ACCESS_RULES {
                return Err(anyhow!("At most {MAX_ACCESS_RULES} access rules allowed"));
            }
            // Merge rules with identical (target, protocol) into union form.
            let mut order: Vec<(String, AccessProtocol)> = Vec::new();
            let mut grouped: BTreeMap<(String, AccessProtocol), (bool, Vec<PortRange>)> =
                BTreeMap::new();
            let mut has_any_target = false;
            let mut has_cidr_target = false;

            for mut rule in raw_rules {
                let target = normalize_access_target(&rule.target)?;
                if target == "any" {
                    has_any_target = true;
                } else if target != "local" {
                    has_cidr_target = true;
                }
                let port_any = match rule.protocol {
                    AccessProtocol::Icmp => {
                        rule.ports.clear();
                        true
                    }
                    _ => {
                        if rule.port_any {
                            rule.ports.clear();
                            true
                        } else {
                            if rule.ports.is_empty() {
                                return Err(anyhow!(
                                    "Rule for {} ({:?}) requires at least one port range or port_any",
                                    target,
                                    rule.protocol
                                ));
                            }
                            normalize_port_ranges(&mut rule.ports)?;
                            false
                        }
                    }
                };

                let key = (target, rule.protocol);
                if let Some(entry) = grouped.get_mut(&key) {
                    if port_any || entry.0 {
                        entry.0 = true;
                        entry.1.clear();
                    } else {
                        entry.1.extend(rule.ports);
                        normalize_port_ranges(&mut entry.1)?;
                    }
                } else {
                    order.push(key.clone());
                    grouped.insert(key, (port_any, rule.ports));
                }
            }

            if has_any_target && !has_cidr_target {
                return Err(anyhow!(
                    "Forwarding rule with target 'any' requires at least one concrete CIDR or IP rule"
                ));
            }

            let mut normalized_rules = Vec::with_capacity(order.len());
            for key in order {
                if let Some((port_any, ports)) = grouped.remove(&key) {
                    normalized_rules.push(AccessRule {
                        target: key.0,
                        protocol: key.1,
                        port_any,
                        ports,
                    });
                }
            }

            // Project local rules onto legacy fields for backward compatibility.
            // Target "any" applies only to declared forwarding subnets, never to local host.
            let local_rules: Vec<&AccessRule> = normalized_rules
                .iter()
                .filter(|r| r.target == "local")
                .collect();
            if local_rules
                .iter()
                .any(|r| r.protocol == AccessProtocol::Any && r.port_any)
            {
                self.mode = AccessMode::All;
                self.tcp.clear();
                self.udp.clear();
                self.allow_ping = false;
            } else if local_rules.is_empty() {
                self.mode = AccessMode::Deny;
                self.tcp.clear();
                self.udp.clear();
                self.allow_ping = false;
            } else {
                self.mode = AccessMode::Allowlist;
                self.tcp.clear();
                self.udp.clear();
                self.allow_ping = false;
                for rule in local_rules {
                    match rule.protocol {
                        AccessProtocol::Any => {
                            if rule.port_any {
                                self.tcp.push(PortRange {
                                    start: 1,
                                    end: 65535,
                                });
                                self.udp.push(PortRange {
                                    start: 1,
                                    end: 65535,
                                });
                                self.allow_ping = true;
                            } else {
                                self.tcp.extend(rule.ports.iter().cloned());
                                self.udp.extend(rule.ports.iter().cloned());
                            }
                        }
                        AccessProtocol::Tcp => {
                            if rule.port_any {
                                self.tcp.push(PortRange {
                                    start: 1,
                                    end: 65535,
                                });
                            } else {
                                self.tcp.extend(rule.ports.iter().cloned());
                            }
                        }
                        AccessProtocol::Udp => {
                            if rule.port_any {
                                self.udp.push(PortRange {
                                    start: 1,
                                    end: 65535,
                                });
                            } else {
                                self.udp.extend(rule.ports.iter().cloned());
                            }
                        }
                        AccessProtocol::Icmp => {
                            self.allow_ping = true;
                        }
                    }
                }
                normalize_port_ranges(&mut self.tcp)?;
                normalize_port_ranges(&mut self.udp)?;
            }

            self.rules = Some(normalized_rules);
        }

        Ok(self)
    }

    /// Convert legacy `(mode, tcp, udp, allow_ping)` + `(lan_enabled, lan_cidrs)` into
    /// unified rules when `self.rules` is `None`.
    pub fn effective_rules(
        &self,
        lan_enabled: bool,
        lan_cidrs: &[String],
    ) -> Result<Vec<AccessRule>> {
        if let Some(ref rules) = self.rules {
            return Ok(rules.clone());
        }
        let legacy = self.clone().normalized()?;
        let mut rules = Vec::new();
        match legacy.mode {
            AccessMode::All => {
                rules.push(AccessRule {
                    target: "local".to_string(),
                    protocol: AccessProtocol::Any,
                    port_any: true,
                    ports: Vec::new(),
                });
            }
            AccessMode::Allowlist => {
                if !legacy.tcp.is_empty() {
                    rules.push(AccessRule {
                        target: "local".to_string(),
                        protocol: AccessProtocol::Tcp,
                        port_any: false,
                        ports: legacy.tcp,
                    });
                }
                if !legacy.udp.is_empty() {
                    rules.push(AccessRule {
                        target: "local".to_string(),
                        protocol: AccessProtocol::Udp,
                        port_any: false,
                        ports: legacy.udp,
                    });
                }
                if legacy.allow_ping {
                    rules.push(AccessRule {
                        target: "local".to_string(),
                        protocol: AccessProtocol::Icmp,
                        port_any: true,
                        ports: Vec::new(),
                    });
                }
            }
            AccessMode::Deny => {}
        }
        if lan_enabled {
            for raw_cidr in lan_cidrs {
                let trimmed = raw_cidr.trim();
                if trimmed.is_empty() {
                    continue;
                }
                let cidr = normalize_access_target(trimmed)?;
                if cidr != "local" && cidr != "any" {
                    rules.push(AccessRule {
                        target: cidr,
                        protocol: AccessProtocol::Any,
                        port_any: true,
                        ports: Vec::new(),
                    });
                }
            }
        }
        Ok(rules)
    }

    /// Produce a normalized unified policy with `rules: Some(...)`.
    pub fn into_unified(&self, lan_enabled: bool, lan_cidrs: &[String]) -> Result<Self> {
        let rules = self.effective_rules(lan_enabled, lan_cidrs)?;
        ServiceAccessPolicy {
            rules: Some(rules),
            ..Default::default()
        }
        .normalized()
    }

    /// Derive unique canonical LAN CIDRs from unified rules.
    pub fn derived_lan_cidrs(&self) -> Vec<String> {
        let mut cidrs = Vec::new();
        if let Some(ref rules) = self.rules {
            for rule in rules {
                if rule.target != "local"
                    && rule.target != "any"
                    && !cidrs.iter().any(|existing| existing == &rule.target)
                {
                    cidrs.push(rule.target.clone());
                }
            }
        }
        cidrs
    }

    /// Unified permission check for published services (local or forwarded LAN host).
    pub fn allows_service(
        &self,
        lan_enabled: bool,
        lan_cidrs: &[String],
        target_type: &str,
        lan_ip: &str,
        transport: &str,
        port: u16,
    ) -> bool {
        let Ok(unified) = self.into_unified(lan_enabled, lan_cidrs) else {
            return false;
        };
        let rules = unified.rules.as_deref().unwrap_or(&[]);
        if target_type == "virtual_ip" {
            return rules
                .iter()
                .any(|r| r.target == "local" && rule_matches_transport_port(r, transport, port));
        }
        let Ok(ip_u32) = ipv4_to_u32(lan_ip.trim()) else {
            return false;
        };
        let derived = unified.derived_lan_cidrs();
        let routed = derived.iter().any(|c| target_covers_ipv4(c, ip_u32));
        if !routed {
            return false;
        }
        rules
            .iter()
            .any(|r| target_covers_ipv4(&r.target, ip_u32) && rule_matches_transport_port(r, transport, port))
    }
}

static APPLIED: Lazy<Mutex<Option<ServiceAccessPolicy>>> = Lazy::new(|| Mutex::new(None));

pub fn effective_lan_cidrs(config: &crate::config::MachineConfig) -> Vec<String> {
    if config.service_access.rules.is_some() {
        return config
            .service_access
            .clone()
            .normalized()
            .map(|p| p.derived_lan_cidrs())
            .unwrap_or_else(|_| config.service_access.derived_lan_cidrs());
    }
    if config.wgvpn_lan_access_enabled {
        config.wgvpn_lan_cidrs.clone()
    } else {
        Vec::new()
    }
}

pub fn status() -> Result<serde_json::Value> {
    let applied = APPLIED.lock();
    let config = crate::config::load_machine_config()?;
    let policy = config
        .service_access
        .into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?;
    let lan_cidrs = policy.derived_lan_cidrs();
    Ok(serde_json::json!({
        "policy": policy,
        "applied": applied.as_ref() == Some(&policy),
        "lan_access": {
            "enabled": !lan_cidrs.is_empty(),
            "cidrs": lan_cidrs,
        }
    }))
}

pub fn initialize(config: &crate::config::MachineConfig) -> Result<()> {
    let mut applied = APPLIED.lock();
    let policy = config
        .service_access
        .into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?;
    if let Err(error) = apply_backend(&policy, config) {
        if let Some(previous) = applied.clone() {
            let _ = rollback_policy(&previous, config, &mut applied);
        }
        return Err(error);
    }
    *applied = Some(policy);
    Ok(())
}

pub fn save(policy: ServiceAccessPolicy) -> Result<serde_json::Value> {
    let mut applied = APPLIED.lock();
    let config = crate::config::load_machine_config()?;
    let previous = applied.clone().unwrap_or(
        config
            .service_access
            .into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?,
    );
    let policy = if policy.rules.is_some() {
        policy.normalized()?
    } else {
        policy.into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?
    };
    let derived_cidrs = policy.derived_lan_cidrs();

    if let Err(error) = apply_backend(&policy, &config) {
        if let Err(rollback) = rollback_policy(&previous, &config, &mut applied) {
            return Err(anyhow!(
                "Policy apply failed: {error}; rollback failed: {rollback}"
            ));
        }
        return Err(error);
    }
    if let Err(error) = crate::config::update_machine_settings(|cfg| {
        cfg.service_access = policy.clone();
        cfg.wgvpn_lan_access_enabled = !derived_cidrs.is_empty();
        cfg.wgvpn_lan_cidrs = derived_cidrs.clone();
        Ok(())
    }) {
        if let Err(rollback) = rollback_policy(&previous, &config, &mut applied) {
            return Err(anyhow!(
                "Policy persistence failed: {error}; rollback failed: {rollback}"
            ));
        }
        return Err(error);
    }
    *applied = Some(policy.clone());
    Ok(serde_json::json!({
        "policy": policy,
        "applied": true,
        "lan_access": {
            "enabled": !derived_cidrs.is_empty(),
            "cidrs": derived_cidrs,
        }
    }))
}

/// 在 `APPLIED` 策略锁内原子计算并生效入站/转发策略，同时在单次配置写入中持久化策略与附加设置。
/// 若防火墙生效或配置持久化失败，沿用原有回滚机制，避免策略与目录分裂。
pub fn update_with_settings<F, P>(
    compute_policy: F,
    update_extra: P,
) -> Result<ServiceAccessPolicy>
where
    F: FnOnce(&ServiceAccessPolicy) -> Result<Option<ServiceAccessPolicy>>,
    P: FnOnce(&mut crate::config::MachineConfig) -> Result<()>,
{
    let mut applied = APPLIED.lock();
    let config = crate::config::load_machine_config()?;
    let previous = applied.clone().unwrap_or(
        config
            .service_access
            .into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?,
    );

    let next_policy = match compute_policy(&previous)? {
        Some(policy) => {
            let normalized = if policy.rules.is_some() {
                policy.normalized()?
            } else {
                policy.into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?
            };
            if let Err(error) = apply_backend(&normalized, &config) {
                if let Err(rollback) = rollback_policy(&previous, &config, &mut applied) {
                    return Err(anyhow!(
                        "Policy apply failed: {error}; rollback failed: {rollback}"
                    ));
                }
                return Err(error);
            }
            Some(normalized)
        }
        None => None,
    };

    if let Err(error) = crate::config::update_machine_settings(|cfg| {
        if let Some(ref policy) = next_policy {
            let derived = policy.derived_lan_cidrs();
            cfg.service_access = policy.clone();
            cfg.wgvpn_lan_access_enabled = !derived.is_empty();
            cfg.wgvpn_lan_cidrs = derived;
        }
        update_extra(cfg)
    }) {
        if next_policy.is_some() {
            if let Err(rollback) = rollback_policy(&previous, &config, &mut applied) {
                return Err(anyhow!(
                    "Policy persistence failed: {error}; rollback failed: {rollback}"
                ));
            }
        }
        return Err(error);
    }

    let final_policy = next_policy.unwrap_or(previous);
    *applied = Some(final_policy.clone());
    Ok(final_policy)
}

fn rollback_policy(
    previous: &ServiceAccessPolicy,
    config: &crate::config::MachineConfig,
    applied: &mut Option<ServiceAccessPolicy>,
) -> Result<()> {
    if let Err(error) = apply_backend(previous, config) {
        fail_closed(config);
        *applied = None;
        return Err(error);
    }
    *applied = Some(previous.clone());
    Ok(())
}

fn fail_closed(config: &crate::config::MachineConfig) {
    let deny = ServiceAccessPolicy {
        mode: AccessMode::Deny,
        rules: Some(Vec::new()),
        ..Default::default()
    };
    if let Err(error) = apply_backend(&deny, config) {
        tracing::error!("Cannot install emergency service deny policy: {error}");
        if let Err(cleanup) = crate::p2p::wgvpn_flow::cleanup_stale_sessions(config) {
            tracing::error!("Emergency tunnel cleanup failed: {cleanup}");
        }
    }
}

pub fn ensure_ready() -> Result<()> {
    if APPLIED.lock().is_none() {
        return Err(anyhow!(
            "Service access policy is not ready; save the policy before connecting"
        ));
    }
    Ok(())
}

#[cfg(not(target_os = "linux"))]
fn apply_backend(
    policy: &ServiceAccessPolicy,
    config: &crate::config::MachineConfig,
) -> Result<()> {
    crate::gonc_ffi::set_service_access_policy(std::path::Path::new(&config.p2p_punch_path), policy)
}

#[cfg(target_os = "linux")]
fn apply_backend(policy: &ServiceAccessPolicy, _: &crate::config::MachineConfig) -> Result<()> {
    linux::apply(policy)
}

#[cfg(any(target_os = "linux", test))]
mod linux {
    use super::*;
    #[cfg(target_os = "linux")]
    use std::io::Write;
    #[cfg(target_os = "linux")]
    use std::process::{Command, Stdio};
    #[cfg(target_os = "linux")]
    use std::time::Duration;
    #[cfg(target_os = "linux")]
    use wait_timeout::ChildExt;
    const CHAIN: &str = "P2PREMOTE_SERVICES";
    const FORWARD_CHAIN: &str = "P2PREMOTE_FORWARD_SERVICES";

    #[cfg(target_os = "linux")]
    fn run(program: &str, args: &[&str], input: Option<&str>) -> Result<bool> {
        let mut child = Command::new(program)
            .args(args)
            .stdin(if input.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        if let Some(input) = input {
            let mut stdin = child
                .stdin
                .take()
                .ok_or_else(|| anyhow!("Missing firewall stdin"))?;
            if let Err(err) = stdin.write_all(input.as_bytes()) {
                if err.kind() != std::io::ErrorKind::BrokenPipe {
                    let _ = child.kill();
                    let _ = child.wait();
                    return Err(err.into());
                }
            }
            drop(stdin);
        }
        match child.wait_timeout(Duration::from_secs(15))? {
            Some(status) => Ok(status.success()),
            None => {
                let _ = child.kill();
                let _ = child.wait();
                Err(anyhow!("Firewall command timed out: {program}"))
            }
        }
    }

    fn emit_rule(out: &mut String, chain: &str, dst: Option<&str>, rule: &AccessRule, ipv6: bool) {
        let dst_arg = match dst {
            Some(cidr) => format!("-d {cidr} "),
            None => String::new(),
        };
        if rule.protocol == AccessProtocol::Any && rule.port_any {
            out.push_str(&format!("-A {chain} {dst_arg}-j RETURN\n"));
            return;
        }
        if rule.protocol == AccessProtocol::Icmp {
            let ping = if ipv6 {
                "ipv6-icmp --icmpv6-type echo-request"
            } else {
                "icmp --icmp-type echo-request"
            };
            out.push_str(&format!("-A {chain} {dst_arg}-p {ping} -j RETURN\n"));
            return;
        }
        let protos: &[&str] = match rule.protocol {
            AccessProtocol::Any => &["tcp", "udp"],
            AccessProtocol::Tcp => &["tcp"],
            AccessProtocol::Udp => &["udp"],
            AccessProtocol::Icmp => &[],
        };
        for proto in protos {
            if rule.port_any {
                out.push_str(&format!("-A {chain} {dst_arg}-p {proto} -j RETURN\n"));
            } else {
                for range in &rule.ports {
                    out.push_str(&format!(
                        "-A {chain} {dst_arg}-p {proto} --dport {}:{} -j RETURN\n",
                        range.start, range.end
                    ));
                }
            }
        }
    }

    pub(super) fn rules(policy: &ServiceAccessPolicy, ipv6: bool) -> String {
        rules_with_nflog(policy, ipv6, false)
    }

    pub(super) fn rules_with_nflog(
        policy: &ServiceAccessPolicy,
        ipv6: bool,
        with_nflog: bool,
    ) -> String {
        let mut out = format!("*filter\n:{CHAIN} - [0:0]\n-F {CHAIN}\n");
        if let Some(ref unified_rules) = policy.rules {
            let local_rules: Vec<&AccessRule> = unified_rules
                .iter()
                .filter(|r| r.target == "local")
                .collect();
            let local_all = local_rules
                .iter()
                .any(|r| r.protocol == AccessProtocol::Any && r.port_any);
            if local_all {
                out.push_str(&format!("-A {CHAIN} -j RETURN\n"));
            } else {
                // Reserved local control ports stay reachable even when all local rules are empty.
                out.push_str(&format!(
                    "-A {CHAIN} -p tcp --dport {} -j RETURN\n",
                    crate::health::HEALTH_PORT
                ));
                out.push_str(&format!(
                    "-A {CHAIN} -p tcp --dport {} -j RETURN\n",
                    crate::speed_test::SPEED_TEST_PORT
                ));
                out.push_str(&format!(
                    "-A {CHAIN} -m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j RETURN\n"
                ));
                for rule in local_rules {
                    emit_rule(&mut out, CHAIN, None, rule, ipv6);
                }
                if with_nflog && !ipv6 {
                    out.push_str(&format!(
                        "-A {CHAIN} -m limit --limit 10/sec --limit-burst 20 -j NFLOG --nflog-group 100 --nflog-prefix p2p-local\n"
                    ));
                }
                out.push_str(&format!("-A {CHAIN} -j DROP\n"));
            }

            if !ipv6 {
                out.push_str(&format!(":{FORWARD_CHAIN} - [0:0]\n-F {FORWARD_CHAIN}\n"));
                // Forwarded LAN traffic never exempts local reserved ports 41119 / 48084.
                out.push_str(&format!(
                    "-A {FORWARD_CHAIN} -m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j RETURN\n"
                ));
                let declared_cidrs = policy.derived_lan_cidrs();
                for rule in unified_rules {
                    if rule.target == "any" {
                        for cidr in &declared_cidrs {
                            emit_rule(&mut out, FORWARD_CHAIN, Some(cidr), rule, false);
                        }
                    } else if rule.target != "local" {
                        emit_rule(&mut out, FORWARD_CHAIN, Some(&rule.target), rule, false);
                    }
                }
                if with_nflog {
                    out.push_str(&format!(
                        "-A {FORWARD_CHAIN} -m limit --limit 10/sec --limit-burst 20 -j NFLOG --nflog-group 101 --nflog-prefix p2p-fwd\n"
                    ));
                }
                out.push_str(&format!("-A {FORWARD_CHAIN} -j DROP\n"));
            }
        } else if policy.mode == AccessMode::All {
            out.push_str(&format!("-A {CHAIN} -j RETURN\n"));
        } else {
            // The dedicated, peer-validated health listener and on-demand tunnel
            // speed-test listener must stay reachable regardless of service policy.
            out.push_str(&format!(
                "-A {CHAIN} -p tcp --dport {} -j RETURN\n",
                crate::health::HEALTH_PORT
            ));
            out.push_str(&format!(
                "-A {CHAIN} -p tcp --dport {} -j RETURN\n",
                crate::speed_test::SPEED_TEST_PORT
            ));
            // Only replies to locally initiated flows bypass the whitelist.
            out.push_str(&format!(
                "-A {CHAIN} -m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j RETURN\n"
            ));
            if policy.mode == AccessMode::Allowlist {
                for (protocol, ranges) in [("tcp", &policy.tcp), ("udp", &policy.udp)] {
                    for range in ranges {
                        out.push_str(&format!(
                            "-A {CHAIN} -p {protocol} --dport {}:{} -j RETURN\n",
                            range.start, range.end
                        ));
                    }
                }
                if policy.allow_ping {
                    let ping = if ipv6 {
                        "ipv6-icmp --icmpv6-type echo-request"
                    } else {
                        "icmp --icmp-type echo-request"
                    };
                    out.push_str(&format!("-A {CHAIN} -p {ping} -j RETURN\n"));
                }
            }
            out.push_str(&format!("-A {CHAIN} -j DROP\n"));
        }
        out.push_str("COMMIT\n");
        out
    }

    #[cfg(target_os = "linux")]
    fn ensure_hook(tool: &str, parent: &str, chain: &str) -> Result<()> {
        while run(tool, &["-w", "5", "-C", parent, "-i", "wg0", "-j", chain], None)? {
            if !run(tool, &["-w", "5", "-D", parent, "-i", "wg0", "-j", chain], None)? {
                return Err(anyhow!("Cannot remove old firewall hook: {tool} {parent}->{chain}"));
            }
        }
        if !run(tool, &["-w", "5", "-I", parent, "1", "-i", "wg0", "-j", chain], None)? {
            return Err(anyhow!("Cannot attach firewall chain: {tool} {parent}->{chain}"));
        }
        Ok(())
    }

    #[cfg(target_os = "linux")]
    pub(super) fn apply(policy: &ServiceAccessPolicy) -> Result<()> {
        crate::firewall_blocks::start_linux_nflog_listener_once();
        crate::firewall_blocks::initialize_linux_drop_baseline_once();

        let has_unified = policy.rules.is_some();
        let local_all = match policy.rules.as_ref() {
            Some(rules) => rules
                .iter()
                .any(|r| r.target == "local" && r.protocol == AccessProtocol::Any && r.port_any),
            None => policy.mode == AccessMode::All,
        };
        let has_forward_rules = policy
            .rules
            .as_ref()
            .is_some_and(|rules| rules.iter().any(|r| r.target != "local"));

        for (tool, restore, ipv6) in [
            ("iptables", "iptables-restore", false),
            ("ip6tables", "ip6tables-restore", true),
        ] {
            let unrestricted = if ipv6 {
                local_all
            } else {
                local_all && !has_forward_rules
            };
            let exists = match run(tool, &["-w", "5", "-S", CHAIN], None) {
                Ok(exists) => exists,
                Err(error)
                    if unrestricted
                        && error
                            .downcast_ref::<std::io::Error>()
                            .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) =>
                {
                    continue
                }
                Err(error) => return Err(error),
            };
            let fwd_exists = if !ipv6 && has_unified {
                match run(tool, &["-w", "5", "-S", FORWARD_CHAIN], None) {
                    Ok(exists) => exists,
                    Err(error)
                        if unrestricted
                            && error
                                .downcast_ref::<std::io::Error>()
                                .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) =>
                    {
                        continue
                    }
                    Err(error) => return Err(error),
                }
            } else {
                false
            };
            if !exists && !fwd_exists && unrestricted {
                continue;
            }
            if !exists && !run(tool, &["-w", "5", "-N", CHAIN], None)? {
                return Err(anyhow!("Cannot create service firewall chain: {tool}"));
            }
            if !ipv6 && has_unified && !fwd_exists {
                if !run(tool, &["-w", "5", "-N", FORWARD_CHAIN], None)? {
                    return Err(anyhow!("Cannot create forward firewall chain: {tool}"));
                }
            }
            // Populate before attaching; --noflush preserves other firewall rules.
            let pre_local = if exists {
                crate::firewall_blocks::read_single_linux_chain_drops(tool, CHAIN).ok()
            } else {
                Some(0)
            };
            let pre_fwd = if !ipv6 && has_unified && fwd_exists {
                crate::firewall_blocks::read_single_linux_chain_drops(tool, FORWARD_CHAIN).ok()
            } else {
                Some(0)
            };
            let try_nflog =
                !ipv6 && has_unified && !crate::firewall_blocks::is_linux_nflog_degraded();
            let applied = if try_nflog {
                if run(
                    restore,
                    &["--noflush", "-w", "5"],
                    Some(&rules_with_nflog(policy, ipv6, true)),
                )? {
                    true
                } else {
                    crate::firewall_blocks::set_linux_nflog_degraded(true);
                    run(
                        restore,
                        &["--noflush", "-w", "5"],
                        Some(&rules_with_nflog(policy, ipv6, false)),
                    )?
                }
            } else {
                run(
                    restore,
                    &["--noflush", "-w", "5"],
                    Some(&rules_with_nflog(policy, ipv6, false)),
                )?
            };
            if !applied {
                return Err(anyhow!("Cannot apply service firewall rules: {restore}"));
            }
            crate::firewall_blocks::accumulate_linux_family_flushed_drops(
                ipv6, pre_local, pre_fwd,
            );
            ensure_hook(tool, "INPUT", CHAIN)?;
            if !ipv6 && has_unified {
                ensure_hook(tool, "FORWARD", FORWARD_CHAIN)?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "requires root and an isolated network namespace"]
    fn linux_backend_installs_and_updates_only_its_own_chain() {
        use std::process::Command;
        assert_ne!(
            std::fs::read_link("/proc/self/ns/net").unwrap(),
            std::fs::read_link("/proc/1/ns/net").unwrap(),
            "Run this test with unshare --net; never modify the host firewall"
        );
        fn command(tool: &str, args: &[&str]) -> String {
            let output = Command::new(tool).args(args).output().unwrap();
            assert!(
                output.status.success(),
                "{tool}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
            String::from_utf8(output.stdout).unwrap()
        }
        command("ip", &["link", "add", "wg0", "type", "dummy"]);
        command("iptables", &["-N", "UNRELATED_TEST"]);
        command("iptables", &["-A", "INPUT", "-j", "UNRELATED_TEST"]);
        let policy = ServiceAccessPolicy {
            mode: AccessMode::Allowlist,
            tcp: vec![PortRange {
                start: 3389,
                end: 3389,
            }],
            udp: vec![PortRange {
                start: 1000,
                end: 2000,
            }],
            allow_ping: true,
        };
        linux::apply(&policy).unwrap();
        // Displace and duplicate the existing hooks before updating the policy.
        for tool in ["iptables", "ip6tables"] {
            command(tool, &["-I", "INPUT", "1", "-i", "wg0", "-j", "ACCEPT"]);
            command(
                tool,
                &["-A", "INPUT", "-i", "wg0", "-j", "P2PREMOTE_SERVICES"],
            );
        }
        linux::apply(&policy).unwrap();
        for tool in ["iptables", "ip6tables"] {
            let rules = command(tool, &["-S", "P2PREMOTE_SERVICES"]);
            assert!(rules.contains("--dport 3389"));
            assert!(rules.contains("--dport 1000:2000"));
            assert!(rules.contains("--ctdir REPLY"));
            let input = command(tool, &["-S", "INPUT"]);
            let first_rule = input
                .lines()
                .find(|line| line.starts_with("-A INPUT "))
                .unwrap();
            assert_eq!(first_rule, "-A INPUT -i wg0 -j P2PREMOTE_SERVICES");
            assert_eq!(input.matches("-i wg0 -j P2PREMOTE_SERVICES").count(), 1);
        }
        linux::apply(&ServiceAccessPolicy {
            mode: AccessMode::Deny,
            ..Default::default()
        })
        .unwrap();
        for tool in ["iptables", "ip6tables"] {
            let rules = command(tool, &["-S", "P2PREMOTE_SERVICES"]);
            assert!(!rules.contains("--dport 3389"));
            assert!(rules.contains("--dport 41119"));
            assert!(rules.contains("-j DROP"));
        }
        linux::apply(&Default::default()).unwrap();
        assert!(!command("iptables", &["-S", "P2PREMOTE_SERVICES"]).contains("DROP"));
        assert!(command("iptables", &["-S", "INPUT"]).contains("-j UNRELATED_TEST"));
    }
    #[cfg(windows)]
    #[test]
    fn userspace_policy_abi_accepts_valid_and_rejects_invalid_ranges() {
        let library = std::env::current_exe()
            .unwrap()
            .parent()
            .unwrap()
            .join("p2premote-wg.dll");
        let capabilities = crate::gonc_ffi::get_wg_capabilities(&library).unwrap();
        assert_eq!(capabilities.abi_version, 3);
        let invalid = ServiceAccessPolicy {
            mode: AccessMode::Allowlist,
            tcp: vec![PortRange { start: 0, end: 100 }],
            ..Default::default()
        };
        assert!(crate::gonc_ffi::set_service_access_policy(&library, &invalid).is_err());
        crate::gonc_ffi::set_service_access_policy(
            &library,
            &ServiceAccessPolicy {
                mode: AccessMode::Deny,
                ..Default::default()
            },
        )
        .unwrap();
        crate::gonc_ffi::set_service_access_policy(&library, &Default::default()).unwrap();
    }
    #[test]
    fn linux_rules_preserve_reply_direction_and_restrict_current_connections() {
        let policy = ServiceAccessPolicy {
            mode: AccessMode::Allowlist,
            tcp: vec![PortRange {
                start: 1000,
                end: 2000,
            }],
            allow_ping: true,
            ..Default::default()
        };
        let v4 = linux::rules(&policy, false);
        assert!(v4.contains("--ctdir REPLY"));
        assert!(v4.contains("-p tcp --dport 1000:2000 -j RETURN"));
        assert!(v4.contains("-p icmp --icmp-type echo-request"));
        assert!(v4.ends_with("-A P2PREMOTE_SERVICES -j DROP\nCOMMIT\n"));
        let v6 = linux::rules(&policy, true);
        assert!(v6.contains("-p ipv6-icmp --icmpv6-type echo-request"));
        let deny = linux::rules(
            &ServiceAccessPolicy {
                mode: AccessMode::Deny,
                ..policy
            },
            false,
        );
        assert!(!deny.contains("--dport 1000:2000"));
        assert!(deny.contains(&format!("--dport {}", crate::health::HEALTH_PORT)));
        assert!(deny.contains(&format!(
            "-p tcp --dport {} -j RETURN",
            crate::speed_test::SPEED_TEST_PORT
        )));
        assert!(!deny.contains("echo-request"));
        let all = linux::rules(&Default::default(), false);
        assert!(!all.contains("DROP"));
    }
    #[test]
    fn ranges_are_validated_and_merged() {
        let policy = ServiceAccessPolicy {
            tcp: vec![
                PortRange {
                    start: 1001,
                    end: 2000,
                },
                PortRange {
                    start: 1000,
                    end: 1000,
                },
            ],
            ..Default::default()
        }
        .normalized()
        .unwrap();
        assert_eq!(
            policy.tcp,
            vec![PortRange {
                start: 1000,
                end: 2000
            }]
        );
        for (start, end) in [(0, 1), (20, 10)] {
            assert!(ServiceAccessPolicy {
                udp: vec![PortRange { start, end }],
                ..Default::default()
            }
            .normalized()
            .is_err());
        }
    }
    #[test]
    fn legacy_config_keeps_unrestricted_policy() {
        let policy: ServiceAccessPolicy = Default::default();
        assert_eq!(policy.mode, AccessMode::All);
        assert!(serde_json::from_str::<ServiceAccessPolicy>(
            r#"{"mode":"allowlist","tcp":[],"udp":[],"allow_ping":false}"#
        )
        .is_ok());
    }

    #[test]
    fn unified_rules_normalize_merge_and_derive_lan_cidrs() {
        let policy = ServiceAccessPolicy {
            rules: Some(vec![
                AccessRule {
                    target: "local".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange { start: 22, end: 22 }],
                },
                AccessRule {
                    target: "LOCAL".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange { start: 23, end: 25 }],
                },
                AccessRule {
                    target: "192.168.1.50".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange {
                        start: 5000,
                        end: 5000,
                    }],
                },
                AccessRule {
                    target: "192.168.1.99/24".into(),
                    protocol: AccessProtocol::Icmp,
                    port_any: false,
                    ports: vec![PortRange { start: 1, end: 1 }],
                },
            ]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        assert_eq!(policy.mode, AccessMode::Allowlist);
        assert_eq!(policy.tcp, vec![PortRange { start: 22, end: 25 }]);
        assert_eq!(
            policy.derived_lan_cidrs(),
            vec!["192.168.1.50/32", "192.168.1.0/24"]
        );
        let rules = policy.rules.as_ref().unwrap();
        assert_eq!(rules.len(), 3);
        assert_eq!(rules[2].target, "192.168.1.0/24");
        assert!(rules[2].port_any);
        assert!(rules[2].ports.is_empty());
    }

    #[test]
    fn unified_rules_reject_any_target_without_concrete_cidr() {
        let policy = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "any".into(),
                protocol: AccessProtocol::Tcp,
                port_any: false,
                ports: vec![PortRange {
                    start: 443,
                    end: 443,
                }],
            }]),
            ..Default::default()
        };
        assert!(policy.normalized().is_err());
    }

    #[test]
    fn unified_linux_dual_chain_exempts_reserved_only_for_local() {
        let policy = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "192.168.1.50/32".into(),
                protocol: AccessProtocol::Tcp,
                port_any: false,
                ports: vec![PortRange {
                    start: 5000,
                    end: 5000,
                }],
            }]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        let v4 = linux::rules(&policy, false);
        let (input_section, forward_section) =
            v4.split_once(":P2PREMOTE_FORWARD_SERVICES").unwrap();
        assert!(input_section.contains(&format!("--dport {}", crate::health::HEALTH_PORT)));
        assert!(input_section.contains(&format!("--dport {}", crate::speed_test::SPEED_TEST_PORT)));
        assert!(input_section.contains("-A P2PREMOTE_SERVICES -j DROP"));

        assert!(!forward_section.contains(&format!("--dport {}", crate::health::HEALTH_PORT)));
        assert!(!forward_section.contains(&format!("--dport {}", crate::speed_test::SPEED_TEST_PORT)));
        assert!(forward_section.contains("-A P2PREMOTE_FORWARD_SERVICES -d 192.168.1.50/32 -p tcp --dport 5000:5000 -j RETURN"));
        assert!(forward_section.ends_with("-A P2PREMOTE_FORWARD_SERVICES -j DROP\nCOMMIT\n"));
    }

    #[test]
    fn allows_service_checks_both_local_and_forwarded_ports() {
        let policy = ServiceAccessPolicy {
            rules: Some(vec![
                AccessRule {
                    target: "local".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange {
                        start: 3389,
                        end: 3389,
                    }],
                },
                AccessRule {
                    target: "192.168.1.50/32".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange {
                        start: 5000,
                        end: 5000,
                    }],
                },
            ]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        assert!(policy.allows_service(false, &[], "virtual_ip", "", "tcp", 3389));
        assert!(!policy.allows_service(false, &[], "virtual_ip", "", "tcp", 22));
        assert!(policy.allows_service(false, &[], "lan_host", "192.168.1.50", "tcp", 5000));
        assert!(!policy.allows_service(false, &[], "lan_host", "192.168.1.50", "tcp", 80));
        assert!(!policy.allows_service(false, &[], "lan_host", "192.168.1.51", "tcp", 5000));

        // Forwarding rule with target "any" must NOT open local host.
        let bastion = ServiceAccessPolicy {
            rules: Some(vec![
                AccessRule {
                    target: "192.168.1.0/24".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange { start: 80, end: 80 }],
                },
                AccessRule {
                    target: "any".into(),
                    protocol: AccessProtocol::Any,
                    port_any: true,
                    ports: Vec::new(),
                },
            ]),
            ..Default::default()
        }
        .normalized()
        .unwrap();
        assert_eq!(bastion.mode, AccessMode::Deny);
        assert!(!bastion.allows_service(false, &[], "virtual_ip", "", "tcp", 3389));
        assert!(bastion.allows_service(false, &[], "lan_host", "192.168.1.50", "tcp", 5000));
        let v4 = linux::rules(&bastion, false);
        let (input_section, forward_section) =
            v4.split_once(":P2PREMOTE_FORWARD_SERVICES").unwrap();
        assert!(input_section.contains("-A P2PREMOTE_SERVICES -j DROP"));
        // Forwarding "any" must expand per declared CIDR with explicit -d, never bare RETURN.
        assert!(forward_section
            .contains("-A P2PREMOTE_FORWARD_SERVICES -d 192.168.1.0/24 -j RETURN"));
        assert!(!forward_section.contains("-A P2PREMOTE_FORWARD_SERVICES -j RETURN"));
    }
}
