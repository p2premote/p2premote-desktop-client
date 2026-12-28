//! Unified ingress & LAN-forwarding access policy.
use crate::wgvpn_exchange::{ipv4_mask_from_prefix, ipv4_to_u32, parse_ipv4_cidr};
use anyhow::{anyhow, Result};
use once_cell::sync::Lazy;
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};
use std::net::Ipv4Addr;

pub const MAX_ACCESS_RULES: usize = 256;
pub const ERR_CODE_SCOPE_EXPANDED_BY_ANY: &str = "SCOPE_EXPANDED_BY_ANY";
pub const ERR_CODE_LEGACY_LAN_LOSSY_EDIT: &str = "LEGACY_LAN_LOSSY_EDIT";

/// 访问控制领域需要前端按错误码程序化分支处理的结构化错误。
#[derive(Debug, Clone)]
pub struct AccessControlError {
    pub code: &'static str,
    pub retryable: bool,
    pub message: String,
    pub details: Option<serde_json::Value>,
}

impl AccessControlError {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            retryable: false,
            message: message.into(),
            details: None,
        }
    }

    pub fn with_details(mut self, details: serde_json::Value) -> Self {
        self.details = Some(details);
        self
    }
}

impl std::fmt::Display for AccessControlError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for AccessControlError {}

/// 从 `anyhow::Error` 链中提取结构化访问控制错误。
pub fn access_control_error_of(error: &anyhow::Error) -> Option<&AccessControlError> {
    error
        .chain()
        .find_map(|cause| cause.downcast_ref::<AccessControlError>())
}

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
            let derived_cidrs = self.derived_lan_cidrs();
            crate::p2p::wgvpn_flow::validate_lan_routes_basic(&derived_cidrs)?;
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

fn cidrs_overlap(a: &str, b: &str) -> bool {
    let (Ok((net_a, pref_a)), Ok((net_b, pref_b))) = (parse_ipv4_cidr(a), parse_ipv4_cidr(b)) else {
        return false;
    };
    let mask = ipv4_mask_from_prefix(pref_a.min(pref_b));
    (net_a & mask) == (net_b & mask)
}

fn is_legacy_broad_rule(rule: &AccessRule) -> bool {
    rule.protocol == AccessProtocol::Any && rule.port_any
}

fn ports_covered_by(required: &[PortRange], pool: &[PortRange]) -> bool {
    let mut merged = pool.to_vec();
    if normalize_port_ranges(&mut merged).is_err() {
        return false;
    }
    required.iter().all(|cr| {
        merged
            .iter()
            .any(|er| cr.start >= er.start && cr.end <= er.end)
    })
}

fn normalize_expected_any_rules(expected: &[AccessRule]) -> Vec<AccessRule> {
    let mut normalized = Vec::new();
    for raw in expected {
        if !raw.target.trim().eq_ignore_ascii_case("any") {
            continue;
        }
        let mut rule = raw.clone();
        rule.target = "any".to_string();
        if rule.protocol == AccessProtocol::Icmp {
            rule.port_any = true;
            rule.ports.clear();
        } else if rule.port_any {
            rule.ports.clear();
        } else {
            if rule.ports.is_empty() || normalize_port_ranges(&mut rule.ports).is_err() {
                continue;
            }
        }
        normalized.push(rule);
    }
    normalized
}

fn expected_covers_transport(
    expected: &[AccessRule],
    transport: AccessProtocol,
    port_any: bool,
    ports: &[PortRange],
) -> bool {
    let mut pool = Vec::new();
    for exp in expected {
        if exp.target != "any" {
            continue;
        }
        let proto_ok = exp.protocol == transport || exp.protocol == AccessProtocol::Any;
        if !proto_ok {
            continue;
        }
        if exp.port_any {
            return true;
        }
        pool.extend(exp.ports.iter().cloned());
    }
    if port_any {
        return false;
    }
    ports_covered_by(ports, &pool)
}

fn any_rule_covered_by_expected(current: &AccessRule, expected: &[AccessRule]) -> bool {
    if expected
        .iter()
        .any(|exp| exp.target == "any" && exp.protocol == AccessProtocol::Any && exp.port_any)
    {
        return true;
    }
    match current.protocol {
        AccessProtocol::Icmp => expected
            .iter()
            .any(|exp| exp.target == "any" && exp.protocol == AccessProtocol::Icmp),
        AccessProtocol::Tcp => {
            expected_covers_transport(expected, AccessProtocol::Tcp, current.port_any, &current.ports)
        }
        AccessProtocol::Udp => {
            expected_covers_transport(expected, AccessProtocol::Udp, current.port_any, &current.ports)
        }
        AccessProtocol::Any => {
            if current.port_any {
                expected_covers_transport(expected, AccessProtocol::Tcp, true, &[])
                    && expected_covers_transport(expected, AccessProtocol::Udp, true, &[])
                    && expected
                        .iter()
                        .any(|exp| exp.target == "any" && exp.protocol == AccessProtocol::Icmp)
            } else {
                expected_covers_transport(
                    expected,
                    AccessProtocol::Tcp,
                    false,
                    &current.ports,
                ) && expected_covers_transport(
                    expected,
                    AccessProtocol::Udp,
                    false,
                    &current.ports,
                )
            }
        }
    }
}

/// 返回将 `dst_ip` 加入派生转发网段时会新继承生效的转发 `any` 规则列表。
/// 若 `dst_ip` 已被现有具体网段覆盖，则不会扩大 `any` 规则覆盖范围，返回空列表。
pub fn forwarding_inherited_any_rules(
    policy: &ServiceAccessPolicy,
    dst_ip: &str,
) -> Vec<AccessRule> {
    let clean_ip = dst_ip.trim().strip_suffix("/32").unwrap_or(dst_ip.trim());
    let Ok(ip_u32) = ipv4_to_u32(clean_ip) else {
        return Vec::new();
    };
    if policy
        .derived_lan_cidrs()
        .iter()
        .any(|cidr| target_covers_ipv4(cidr, ip_u32))
    {
        return Vec::new();
    }
    policy
        .rules
        .as_deref()
        .unwrap_or(&[])
        .iter()
        .filter(|r| r.target == "any")
        .cloned()
        .collect()
}

/// 校验新增转发 `/32` 主机是否会因转发 `any` 规则引入超出 `expected_any_rules` 确认快照的新权限。
/// 供防火墙放行与快捷服务目录联动共用。
pub fn validate_forwarding_any_scope_expansion(
    current: &ServiceAccessPolicy,
    dst_ip: &str,
    expected_any_rules: &[AccessRule],
) -> Result<()> {
    let inherited = forwarding_inherited_any_rules(current, dst_ip);
    if inherited.is_empty() {
        return Ok(());
    }
    let normalized_expected = normalize_expected_any_rules(expected_any_rules);
    let has_unconfirmed = inherited
        .iter()
        .any(|rule| !any_rule_covered_by_expected(rule, &normalized_expected));
    if has_unconfirmed {
        let clean_ip = dst_ip.trim().strip_suffix("/32").unwrap_or(dst_ip.trim());
        let target = format!("{clean_ip}/32");
        return Err(AccessControlError::new(
            ERR_CODE_SCOPE_EXPANDED_BY_ANY,
            format!(
                "{ERR_CODE_SCOPE_EXPANDED_BY_ANY}: adding {target} expands unconfirmed forwarding Any rules"
            ),
        )
        .with_details(serde_json::json!({
            "target": target,
            "inherited_any_rules": inherited,
        }))
        .into());
    }
    Ok(())
}

/// 旧版 LAN 网段配置接口的安全策略投影：
/// - 未变更的既有网段保留原有细粒度规则，严禁静默改写为 Any 全端口；
/// - 若存在无法通过旧 `cidrs` 列表无损表达的细粒度编辑（如存在转发 `any` 规则时增删网段、
///   移除含细粒度规则的网段、或新增与细粒度网段重叠的网段），返回 `LEGACY_LAN_LOSSY_EDIT`
///   错误，要求改用统一访问控制接口。
pub fn compute_legacy_lan_access_policy(
    current: &ServiceAccessPolicy,
    enabled: bool,
    target_cidrs: &[String],
) -> Result<Option<ServiceAccessPolicy>> {
    let mut canonical_targets = Vec::new();
    if enabled {
        for raw in target_cidrs {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                continue;
            }
            let normalized = normalize_access_target(trimmed)?;
            if normalized == "local" || normalized == "any" {
                return Err(anyhow!("Invalid LAN CIDR: {raw}"));
            }
            if !canonical_targets.iter().any(|existing| existing == &normalized) {
                canonical_targets.push(normalized);
            }
        }
    }

    let current_rules = current.rules.as_deref().unwrap_or(&[]);
    let existing_cidrs = current.derived_lan_cidrs();
    let existing_set: HashSet<&str> = existing_cidrs.iter().map(String::as_str).collect();
    let target_set: HashSet<&str> = canonical_targets.iter().map(String::as_str).collect();

    // 读回原样保存（网段集合完全一致）：无损保留全部既有细粒度规则与转发 Any 规则。
    if existing_set == target_set {
        return Ok(None);
    }

    let any_rules: Vec<AccessRule> = current_rules
        .iter()
        .filter(|r| r.target == "any")
        .cloned()
        .collect();
    if !any_rules.is_empty() {
        return Err(AccessControlError::new(
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT,
            "Current policy contains forwarding Any rules; edit forwarding subnets via unified Service Access Control",
        )
        .with_details(serde_json::json!({
            "reason": "forwarding_any_rules_present",
            "inherited_any_rules": any_rules,
        }))
        .into());
    }

    let mut rules_by_cidr: BTreeMap<String, Vec<AccessRule>> = BTreeMap::new();
    for rule in current_rules {
        if rule.target != "local" && rule.target != "any" {
            rules_by_cidr
                .entry(rule.target.clone())
                .or_default()
                .push(rule.clone());
        }
    }

    let granular_cidrs: Vec<&String> = rules_by_cidr
        .iter()
        .filter(|(_, rules)| rules.iter().any(|r| !is_legacy_broad_rule(r)))
        .map(|(cidr, _)| cidr)
        .collect();

    let removed_granular: Vec<String> = granular_cidrs
        .iter()
        .filter(|cidr| !target_set.contains(cidr.as_str()))
        .map(|cidr| (*cidr).clone())
        .collect();
    if !removed_granular.is_empty() {
        return Err(AccessControlError::new(
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT,
            "Current policy contains fine-grained forwarding rules; edit or remove them via unified Service Access Control",
        )
        .with_details(serde_json::json!({
            "reason": "granular_cidrs_removed",
            "cidrs": removed_granular,
        }))
        .into());
    }

    let added_cidrs: Vec<&String> = canonical_targets
        .iter()
        .filter(|cidr| !existing_set.contains(cidr.as_str()))
        .collect();
    let overlapping_added: Vec<String> = added_cidrs
        .iter()
        .filter(|added| {
            granular_cidrs
                .iter()
                .any(|granular| cidrs_overlap(added, granular))
        })
        .map(|cidr| (*cidr).clone())
        .collect();
    if !overlapping_added.is_empty() {
        return Err(AccessControlError::new(
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT,
            "Adding a broad LAN CIDR overlapping fine-grained rules would widen permissions; use unified Service Access Control",
        )
        .with_details(serde_json::json!({
            "reason": "granular_cidrs_overlapped",
            "cidrs": overlapping_added,
        }))
        .into());
    }

    let mut next_rules: Vec<AccessRule> = current_rules
        .iter()
        .filter(|r| r.target == "local")
        .cloned()
        .collect();
    for cidr in &canonical_targets {
        if let Some(existing) = rules_by_cidr.get(cidr) {
            // 未变更的既有网段原样保留其细粒度规则。
            next_rules.extend(existing.iter().cloned());
        } else {
            next_rules.push(AccessRule {
                target: cidr.clone(),
                protocol: AccessProtocol::Any,
                port_any: true,
                ports: Vec::new(),
            });
        }
    }

    with_unified_rules_if_changed(current, next_rules)
}

/// 将目标统一规则集规范化并与当前策略比较；无实质变化时返回 `Ok(None)`，否则返回新策略。
pub fn with_unified_rules_if_changed(
    current: &ServiceAccessPolicy,
    rules: Vec<AccessRule>,
) -> Result<Option<ServiceAccessPolicy>> {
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

/// 在当前统一规则集末尾追加一条规则并规范化；若与当前策略无变化则返回 `Ok(None)`。
pub fn append_rule_if_changed(
    current: &ServiceAccessPolicy,
    rule: AccessRule,
) -> Result<Option<ServiceAccessPolicy>> {
    let mut rules = current.rules.clone().unwrap_or_default();
    rules.push(rule);
    with_unified_rules_if_changed(current, rules)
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
    let policy = update_with_settings(|_| Ok(Some(policy)), |_| Ok(()))?;
    let derived_cidrs = policy.derived_lan_cidrs();
    Ok(serde_json::json!({
        "policy": policy,
        "applied": true,
        "lan_access": {
            "enabled": !derived_cidrs.is_empty(),
            "cidrs": derived_cidrs,
        }
    }))
}

/// 策略生效、配置落盘与失败回滚的共用事务核心（供生产路径与单测复用）。
fn execute_policy_transaction<F, A, R, P>(
    previous: ServiceAccessPolicy,
    lan_enabled: bool,
    lan_cidrs: &[String],
    compute_policy: F,
    mut apply_fn: A,
    mut rollback_fn: R,
    persist_fn: P,
) -> Result<ServiceAccessPolicy>
where
    F: FnOnce(&ServiceAccessPolicy) -> Result<Option<ServiceAccessPolicy>>,
    A: FnMut(&ServiceAccessPolicy) -> Result<()>,
    R: FnMut(&ServiceAccessPolicy) -> Result<()>,
    P: FnOnce(Option<&ServiceAccessPolicy>) -> Result<()>,
{
    let next_policy = match compute_policy(&previous)? {
        Some(policy) => {
            let normalized = if policy.rules.is_some() {
                policy.normalized()?
            } else {
                policy.into_unified(lan_enabled, lan_cidrs)?
            };
            if let Err(error) = apply_fn(&normalized) {
                if let Err(rollback) = rollback_fn(&previous) {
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

    if let Err(error) = persist_fn(next_policy.as_ref()) {
        if next_policy.is_some() {
            if let Err(rollback) = rollback_fn(&previous) {
                return Err(anyhow!(
                    "Policy persistence failed: {error}; rollback failed: {rollback}"
                ));
            }
        }
        return Err(error);
    }

    Ok(next_policy.unwrap_or(previous))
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

    let final_policy = execute_policy_transaction(
        previous,
        config.wgvpn_lan_access_enabled,
        &config.wgvpn_lan_cidrs,
        compute_policy,
        |policy| apply_backend(policy, &config),
        |prev| rollback_policy(prev, &config, &mut applied),
        |next_policy| {
            crate::config::update_machine_settings(|cfg| {
                if let Some(policy) = next_policy {
                    let derived = policy.derived_lan_cidrs();
                    cfg.service_access = policy.clone();
                    cfg.wgvpn_lan_access_enabled = !derived.is_empty();
                    cfg.wgvpn_lan_cidrs = derived;
                }
                update_extra(cfg)
            })
            .map(|_| ())
        },
    )?;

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
            rules: None,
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

    /// PR 护栏 #1：同一份“已有具体网段 + 转发 Any TCP 22”基线策略，分别走
    /// 发布目录联动（网段外新主机 TCP 443）、防火墙拦截放行、旧 LAN 保存三条入口，
    /// 断言最终允许/拒绝端口与 Linux iptables 规则无静默扩权，且未确认快照必返回 SCOPE_EXPANDED_BY_ANY。
    #[test]
    fn pr_guardrail_1_three_entry_points_prevent_silent_privilege_escalation() {
        let baseline = ServiceAccessPolicy {
            rules: Some(vec![
                AccessRule {
                    target: "192.168.1.0/24".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange {
                        start: 443,
                        end: 443,
                    }],
                },
                AccessRule {
                    target: "any".into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange { start: 22, end: 22 }],
                },
            ]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        let confirmed_any = vec![AccessRule {
            target: "any".into(),
            protocol: AccessProtocol::Tcp,
            port_any: false,
            ports: vec![PortRange { start: 22, end: 22 }],
        }];
        let stale_any = vec![AccessRule {
            target: "any".into(),
            protocol: AccessProtocol::Tcp,
            port_any: false,
            ports: vec![PortRange { start: 80, end: 80 }],
        }];

        // ---- 入口 1：发布目录联动（网段外新主机 192.168.2.50 TCP 443） ----
        let err_unconfirmed = crate::published_services::compute_adjusted_service_policy(
            &baseline,
            "lan_host",
            "192.168.2.50",
            "tcp",
            443,
            &[],
        )
        .unwrap_err();
        let ac_err = access_control_error_of(&err_unconfirmed).unwrap();
        assert_eq!(ac_err.code, ERR_CODE_SCOPE_EXPANDED_BY_ANY);
        assert_eq!(
            ac_err.details.as_ref().unwrap()["target"],
            serde_json::json!("192.168.2.50/32")
        );

        let err_stale = crate::published_services::compute_adjusted_service_policy(
            &baseline,
            "lan_host",
            "192.168.2.50",
            "tcp",
            443,
            &stale_any,
        )
        .unwrap_err();
        assert_eq!(
            access_control_error_of(&err_stale).unwrap().code,
            ERR_CODE_SCOPE_EXPANDED_BY_ANY
        );

        let from_published = crate::published_services::compute_adjusted_service_policy(
            &baseline,
            "lan_host",
            "192.168.2.50",
            "tcp",
            443,
            &confirmed_any,
        )
        .unwrap()
        .unwrap();

        // ---- 入口 2：防火墙拦截放行（同一网段外新主机 192.168.2.50 TCP 443） ----
        let fw_err = crate::firewall_blocks::compute_allow_blocked_item_policy(
            &baseline,
            "forward",
            "192.168.2.50",
            "tcp",
            443,
            &[],
        )
        .unwrap_err();
        assert_eq!(
            access_control_error_of(&fw_err).unwrap().code,
            ERR_CODE_SCOPE_EXPANDED_BY_ANY
        );

        let from_firewall = crate::firewall_blocks::compute_allow_blocked_item_policy(
            &baseline,
            "forward",
            "192.168.2.50",
            "tcp",
            443,
            &confirmed_any,
        )
        .unwrap()
        .unwrap();

        assert_eq!(from_published, from_firewall);
        for effective in [&from_published, &from_firewall] {
            // 新主机 192.168.2.50 放行确认后的 TCP 443 与继承的 TCP 22，拒绝其他端口与协议。
            assert!(effective.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 443));
            assert!(effective.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 22));
            assert!(!effective.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 80));
            assert!(!effective.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 3389));
            assert!(!effective.allows_service(false, &[], "lan_host", "192.168.2.50", "udp", 443));
            // 既有网段 192.168.1.0/24 仅保持 TCP 443 + TCP 22，未扩权。
            assert!(effective.allows_service(false, &[], "lan_host", "192.168.1.10", "tcp", 443));
            assert!(effective.allows_service(false, &[], "lan_host", "192.168.1.10", "tcp", 22));
            assert!(!effective.allows_service(false, &[], "lan_host", "192.168.1.10", "tcp", 80));
            // 本机入站未受转发规则影响。
            assert!(!effective.allows_service(false, &[], "virtual_ip", "", "tcp", 22));
            assert!(!effective.allows_service(false, &[], "virtual_ip", "", "tcp", 443));

            // 校验 Linux iptables 实际生成的规则。
            let v4 = linux::rules(effective, false);
            let (_, forward_section) = v4.split_once(":P2PREMOTE_FORWARD_SERVICES").unwrap();
            assert!(forward_section.contains(
                "-A P2PREMOTE_FORWARD_SERVICES -d 192.168.2.50/32 -p tcp --dport 443:443 -j RETURN"
            ));
            assert!(forward_section.contains(
                "-A P2PREMOTE_FORWARD_SERVICES -d 192.168.2.50/32 -p tcp --dport 22:22 -j RETURN"
            ));
            assert!(!forward_section.contains("-d 192.168.2.50/32 -j RETURN"));
            assert!(!forward_section.contains("-d 192.168.1.0/24 -j RETURN"));
        }

        // ---- 入口 3：旧 LAN 保存接口 ----
        // 3a) 读回原样保存：必须无损保留原有细粒度规则与转发 Any，严禁静默改为 Any 全端口。
        let legacy_noop =
            compute_legacy_lan_access_policy(&baseline, true, &["192.168.1.0/24".to_string()])
                .unwrap();
        assert!(legacy_noop.is_none());
        assert!(baseline.allows_service(false, &[], "lan_host", "192.168.1.10", "tcp", 443));
        assert!(baseline.allows_service(false, &[], "lan_host", "192.168.1.10", "tcp", 22));
        assert!(!baseline.allows_service(false, &[], "lan_host", "192.168.1.10", "tcp", 80));
        assert!(!baseline.allows_service(false, &[], "lan_host", "192.168.2.50", "tcp", 443));

        // 3b) 尝试通过旧 LAN 接口新增网段或清空网段（存在转发 Any 时）：必须显式拒绝。
        let legacy_add_err = compute_legacy_lan_access_policy(
            &baseline,
            true,
            &["192.168.1.0/24".to_string(), "192.168.2.50/32".to_string()],
        )
        .unwrap_err();
        assert_eq!(
            access_control_error_of(&legacy_add_err).unwrap().code,
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT
        );
        let legacy_disable_err = compute_legacy_lan_access_policy(&baseline, false, &[]).unwrap_err();
        assert_eq!(
            access_control_error_of(&legacy_disable_err).unwrap().code,
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT
        );
    }

    #[test]
    fn legacy_lan_policy_preserves_unchanged_granular_cidrs_and_rejects_lossy_edits() {
        let current = ServiceAccessPolicy {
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
                        start: 443,
                        end: 443,
                    }],
                },
                AccessRule {
                    target: "10.0.0.0/24".into(),
                    protocol: AccessProtocol::Any,
                    port_any: true,
                    ports: Vec::new(),
                },
            ]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        // 保留细粒度 /32、删除纯旧式 Any 全端口网段 10.0.0.0/24、新增不重叠新网段 172.16.0.0/24：
        let next = compute_legacy_lan_access_policy(
            &current,
            true,
            &["192.168.1.50/32".into(), "172.16.0.0/24".into()],
        )
        .unwrap()
        .unwrap();
        assert!(next.allows_service(false, &[], "virtual_ip", "", "tcp", 3389));
        assert!(next.allows_service(false, &[], "lan_host", "192.168.1.50", "tcp", 443));
        assert!(!next.allows_service(false, &[], "lan_host", "192.168.1.50", "tcp", 80));
        assert!(!next.allows_service(false, &[], "lan_host", "10.0.0.8", "tcp", 80));
        assert!(next.allows_service(false, &[], "lan_host", "172.16.0.8", "tcp", 80));

        // 试图新增与细粒度 /32 重叠的 192.168.1.0/24（会静默把 192.168.1.50 扩为全端口）：拒绝。
        let overlap_err = compute_legacy_lan_access_policy(
            &current,
            true,
            &[
                "192.168.1.50/32".into(),
                "10.0.0.0/24".into(),
                "192.168.1.0/24".into(),
            ],
        )
        .unwrap_err();
        assert_eq!(
            access_control_error_of(&overlap_err).unwrap().code,
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT
        );

        // 试图通过旧接口移除细粒度网段 192.168.1.50/32：拒绝。
        let remove_granular_err =
            compute_legacy_lan_access_policy(&current, true, &["10.0.0.0/24".into()]).unwrap_err();
        assert_eq!(
            access_control_error_of(&remove_granular_err).unwrap().code,
            ERR_CODE_LEGACY_LAN_LOSSY_EDIT
        );
    }

    #[test]
    fn shared_policy_transaction_rolls_back_on_apply_or_persist_failure() {
        let prev = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "local".into(),
                protocol: AccessProtocol::Tcp,
                port_any: false,
                ports: vec![PortRange { start: 22, end: 22 }],
            }]),
            ..Default::default()
        }
        .normalized()
        .unwrap();
        let next = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "local".into(),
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

        let mut rolled_back = false;
        let err = execute_policy_transaction(
            prev.clone(),
            false,
            &[],
            |_| Ok(Some(next.clone())),
            |_| Ok(()),
            |p| {
                assert_eq!(p, &prev);
                rolled_back = true;
                Ok(())
            },
            |_| Err(anyhow!("disk full")),
        )
        .unwrap_err();
        assert!(rolled_back);
        assert!(err.to_string().contains("disk full"));
    }

    #[test]
    fn normalized_and_transaction_reject_loopback_and_wgvpn_overlapping_cidrs() {
        for bad_target in [
            "127.0.0.1",
            "127.0.0.0/8",
            "126.0.0.0/7",
            "100.99.71.1",
            "100.99.71.0/24",
            "100.99.70.0/23",
            "100.64.0.0/10",
        ] {
            let policy = ServiceAccessPolicy {
                rules: Some(vec![AccessRule {
                    target: bad_target.into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange {
                        start: 443,
                        end: 443,
                    }],
                }]),
                ..Default::default()
            };
            let err = policy.clone().normalized().unwrap_err();
            let msg = err.to_string();
            if bad_target.starts_with("126.") || bad_target.starts_with("127.") {
                assert!(msg.contains("loopback"), "{bad_target}: {msg}");
            } else {
                assert!(msg.contains("100.99.71.0/24"), "{bad_target}: {msg}");
            }

            let mut applied = false;
            let mut persisted = false;
            let tx_err = execute_policy_transaction(
                ServiceAccessPolicy::default(),
                false,
                &[],
                |_| Ok(Some(policy)),
                |_| {
                    applied = true;
                    Ok(())
                },
                |_| Ok(()),
                |_| {
                    persisted = true;
                    Ok(())
                },
            )
            .unwrap_err();
            assert!(!applied, "invalid route must fail before apply: {bad_target}");
            assert!(
                !persisted,
                "invalid route must fail before persist: {bad_target}"
            );
            assert!(
                tx_err.to_string().contains("overlaps"),
                "{bad_target}: {tx_err}"
            );
        }

        // 合法私网网段与相邻但无重叠的 CGNAT 网段应放行。
        for good_target in ["192.168.1.0/24", "10.0.0.8", "100.99.72.0/24"] {
            let policy = ServiceAccessPolicy {
                rules: Some(vec![AccessRule {
                    target: good_target.into(),
                    protocol: AccessProtocol::Tcp,
                    port_any: false,
                    ports: vec![PortRange {
                        start: 443,
                        end: 443,
                    }],
                }]),
                ..Default::default()
            };
            assert!(policy.normalized().is_ok(), "{good_target} should be valid");
        }
    }
}
