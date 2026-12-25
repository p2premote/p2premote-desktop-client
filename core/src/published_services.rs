//! 被动端快捷服务目录（仅对同账号设备可见）配置校验与防火墙 / LAN 联动模块。

use crate::service_access::{
    AccessMode, AccessProtocol, AccessRule, PortRange, ServiceAccessPolicy,
};
use crate::wgvpn_exchange::{ipv4_mask_from_prefix, ipv4_to_u32, parse_ipv4_cidr};
use anyhow::{anyhow, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::net::Ipv4Addr;

pub const MAX_PUBLISHED_SERVICES: usize = 64;

fn default_enabled() -> bool {
    true
}

/// 被动端发布的快捷服务条目。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PublishedService {
    pub id: String,
    pub name: String,
    /// 寻址方式："virtual_ip"（被动端本机）或 "lan_host"（被动端局域网主机）。
    pub target_type: String,
    /// 仅 target_type == "lan_host" 时有效，合法 IPv4 字符串。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub lan_ip: String,
    /// 协议类型：ssh / http / https / rdp / vnc / smb / tcp / udp。
    pub protocol: String,
    /// 端口号（1–65535）。
    pub port: u16,
    /// 可选 SSH 用户名（严禁存密码或密钥）。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub username: String,
    /// 可选 HTTP/HTTPS 路径（如 "/admin"）。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub path: String,
    /// 是否在主控端展示（隐藏或删除不影响已有访问规则）。
    #[serde(default = "default_enabled")]
    pub enabled: bool,
}

/// 保存服务或单独调整规则时的显式权限联动指令。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum RuleAdjustment {
    #[default]
    None,
    /// 放行指定传输层协议和端口：
    /// - 当前为 allowlist 时，仅追加该协议的端口；
    /// - 当前为 deny 且 from_deny=true 时，切换为 allowlist 并清空旧白名单，仅放行该协议的端口。
    AllowInboundPort {
        transport: String,
        port: u16,
        #[serde(default)]
        from_deny: bool,
    },
    /// 开启 LAN 网段访问，若现有网段未覆盖该主机则追加 `<lan_ip>/32`。
    ExposeLanHost {
        lan_ip: String,
        #[serde(default)]
        expected_any_rules: Vec<AccessRule>,
    },
    /// 统一最小权限放行：本机或转发目标按精确协议和端口并入统一访问控制规则。
    AllowService {
        target_type: String,
        #[serde(default)]
        lan_ip: String,
        transport: String,
        port: u16,
        #[serde(default)]
        expected_any_rules: Vec<AccessRule>,
    },
}

/// 快捷服务目录联动的结构化预览数据（不含硬编码语言文案，便于前端双语渲染）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServiceLinkagePreview {
    pub service_id: String,
    pub target_type: String,
    /// 规范化访问控制目标："local" 或 "<lan_ip>/32"。
    pub target: String,
    /// 传输层协议："tcp" 或 "udp"。
    pub protocol: String,
    pub port: u16,
    pub already_allowed: bool,
    pub route_covered: bool,
    /// 若该服务新增转发 `/32`，将同步继承生效的转发 `any` 规则列表。
    pub inherited_any_rules: Vec<AccessRule>,
}

fn has_control_char(s: &str) -> bool {
    s.chars().any(|c| c.is_control())
}

fn has_control_or_space(s: &str) -> bool {
    s.chars().any(|c| c.is_control() || c.is_whitespace())
}

/// 校验并规范化单条服务配置。
pub fn normalize_published_service(raw: PublishedService) -> Result<PublishedService> {
    let id = raw.id.trim().to_string();
    if id.is_empty() || id.chars().count() > 64 || has_control_char(&id) {
        return Err(anyhow!("服务 ID 无效（需为 1–64 个非控制字符）"));
    }

    let name = raw.name.trim().to_string();
    if name.is_empty() || name.chars().count() > 64 || has_control_char(&name) {
        return Err(anyhow!("服务名称需为 1–64 个非控制字符"));
    }

    if raw.port == 0 {
        return Err(anyhow!("端口必须在 1–65535 之间"));
    }

    let protocol = raw.protocol.trim().to_ascii_lowercase();
    if !matches!(
        protocol.as_str(),
        "ssh" | "http" | "https" | "rdp" | "vnc" | "smb" | "rustdesk" | "tcp" | "udp"
    ) {
        return Err(anyhow!("不支持的服务协议: {}", raw.protocol));
    }

    let target_type = raw.target_type.trim().to_ascii_lowercase();
    let lan_ip = match target_type.as_str() {
        "virtual_ip" => String::new(),
        "lan_host" => {
            let parsed = raw
                .lan_ip
                .trim()
                .parse::<Ipv4Addr>()
                .map_err(|_| anyhow!("请输入合法的目标局域网 IPv4 地址"))?;
            parsed.to_string()
        }
        _ => return Err(anyhow!("不支持的寻址方式: {}", raw.target_type)),
    };

    let username = if protocol == "ssh" {
        let u = raw.username.trim().to_string();
        if u.chars().count() > 64 || has_control_or_space(&u) {
            return Err(anyhow!("SSH 用户名不能包含空白或控制字符且不超过 64 字符"));
        }
        u
    } else {
        String::new()
    };

    let path = if protocol == "http" || protocol == "https" {
        let raw_p = raw.path.trim();
        let p = if !raw_p.is_empty() && !raw_p.starts_with('/') {
            format!("/{}", raw_p)
        } else {
            raw_p.to_string()
        };
        if p.chars().count() > 256 || has_control_or_space(&p) {
            return Err(anyhow!("路径不能包含空白或控制字符且不超过 256 字符"));
        }
        p
    } else {
        String::new()
    };

    Ok(PublishedService {
        id,
        name,
        target_type,
        lan_ip,
        protocol,
        port: raw.port,
        username,
        path,
        enabled: raw.enabled,
    })
}

/// 校验并规范化完整服务列表（最多 64 条，ID 不可重复）。
pub fn normalize_published_services(
    items: Vec<PublishedService>,
) -> Result<Vec<PublishedService>> {
    if items.len() > MAX_PUBLISHED_SERVICES {
        return Err(anyhow!("快捷服务最多配置 {} 条", MAX_PUBLISHED_SERVICES));
    }
    let mut seen = HashSet::with_capacity(items.len());
    let mut normalized = Vec::with_capacity(items.len());
    for item in items {
        let clean = normalize_published_service(item)?;
        if !seen.insert(clean.id.clone()) {
            return Err(anyhow!("存在重复的服务 ID: {}", clean.id));
        }
        normalized.push(clean);
    }
    Ok(normalized)
}

/// 筛选出勾选了「展示」的服务列表，用于上报服务端（仅同账号设备可见）。
pub fn enabled_published_services(items: &[PublishedService]) -> Vec<PublishedService> {
    items
        .iter()
        .filter(|item| item.enabled)
        .cloned()
        .collect()
}

/// 判断目标 IPv4 是否被给定 CIDR 列表中的任意网段覆盖。
pub fn ip_in_cidrs(ip: &str, cidrs: &[String]) -> bool {
    let Ok(ip_u32) = ipv4_to_u32(ip.trim()) else {
        return false;
    };
    cidrs.iter().any(|cidr| {
        if let Ok((net, prefix)) = parse_ipv4_cidr(cidr.trim()) {
            let mask = ipv4_mask_from_prefix(prefix);
            (ip_u32 & mask) == (net & mask)
        } else {
            false
        }
    })
}

/// 按显式联动指令计算目标入站访问策略（纯函数，便于单元测试）。
///
/// 关键约束：从 `deny` 切换为 `allowlist` 时必须清空此前未启用的旧白名单，
/// 仅放行本次确认的传输层协议和端口，避免意外恢复旧端口。
pub fn compute_adjusted_inbound_policy(
    current: &ServiceAccessPolicy,
    transport: &str,
    port: u16,
    from_deny: bool,
) -> Result<Option<ServiceAccessPolicy>> {
    if port == 0 {
        return Err(anyhow!("端口必须在 1–65535 之间"));
    }
    let transport = transport.trim().to_ascii_lowercase();
    if transport != "tcp" && transport != "udp" {
        return Err(anyhow!("传输层协议必须为 tcp 或 udp"));
    }

    let proto = if transport == "tcp" {
        AccessProtocol::Tcp
    } else {
        AccessProtocol::Udp
    };
    if let Some(ref existing_rules) = current.rules {
        if current.mode == AccessMode::Deny && !from_deny {
            return Err(anyhow!(
                "当前入站策略为阻止对端访问本机，请明确确认切换为白名单模式"
            ));
        }
        let mut next_rules = existing_rules.clone();
        next_rules.push(AccessRule {
            target: "local".to_string(),
            protocol: proto,
            port_any: false,
            ports: vec![PortRange {
                start: port,
                end: port,
            }],
        });
        return Ok(Some(
            ServiceAccessPolicy {
                rules: Some(next_rules),
                ..Default::default()
            }
            .normalized()?,
        ));
    }

    match current.mode {
        AccessMode::All => Ok(None),
        AccessMode::Allowlist => {
            let mut next = current.clone();
            let range = PortRange {
                start: port,
                end: port,
            };
            if transport == "tcp" {
                next.tcp.push(range);
            } else {
                next.udp.push(range);
            }
            Ok(Some(next.normalized()?))
        }
        AccessMode::Deny => {
            if !from_deny {
                return Err(anyhow!(
                    "当前入站策略为阻止对端访问本机，请明确确认切换为白名单模式"
                ));
            }
            let range = PortRange {
                start: port,
                end: port,
            };
            let next = ServiceAccessPolicy {
                mode: AccessMode::Allowlist,
                tcp: if transport == "tcp" {
                    vec![range.clone()]
                } else {
                    Vec::new()
                },
                udp: if transport == "udp" {
                    vec![range]
                } else {
                    Vec::new()
                },
                allow_ping: current.allow_ping,
                rules: None,
            };
            Ok(Some(next.normalized()?))
        }
    }
}

/// 统一最小权限联动：将本机或局域网转发服务的精确目标 + 协议 + 端口并入统一规则集。
/// 若新增转发 `/32` 会因转发 `any` 规则扩大有效权限且超出 `expected_any_rules` 确认快照，返回 `SCOPE_EXPANDED_BY_ANY`。
pub fn compute_adjusted_service_policy(
    current: &ServiceAccessPolicy,
    target_type: &str,
    lan_ip: &str,
    transport: &str,
    port: u16,
    expected_any_rules: &[AccessRule],
) -> Result<Option<ServiceAccessPolicy>> {
    if port == 0 {
        return Err(anyhow!("端口必须在 1–65535 之间"));
    }
    let transport = transport.trim().to_ascii_lowercase();
    let proto = match transport.as_str() {
        "tcp" => AccessProtocol::Tcp,
        "udp" => AccessProtocol::Udp,
        _ => return Err(anyhow!("传输层协议必须为 tcp 或 udp")),
    };
    let target = match target_type.trim().to_ascii_lowercase().as_str() {
        "virtual_ip" => "local".to_string(),
        "lan_host" => {
            let parsed = lan_ip
                .trim()
                .parse::<Ipv4Addr>()
                .map_err(|_| anyhow!("请输入合法的目标局域网 IPv4 地址"))?;
            let ip_str = parsed.to_string();
            crate::service_access::validate_forwarding_any_scope_expansion(
                current,
                &ip_str,
                expected_any_rules,
            )?;
            format!("{ip_str}/32")
        }
        other => return Err(anyhow!("不支持的寻址方式: {other}")),
    };
    let mut rules = current.rules.clone().unwrap_or_default();
    rules.push(AccessRule {
        target,
        protocol: proto,
        port_any: false,
        ports: vec![PortRange {
            start: port,
            end: port,
        }],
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

/// 按显式 `ExposeLanHost` 指令计算目标统一策略（复用共享 Any 范围校验，已全开放覆盖时跳过重复 `/32`）。
pub fn compute_expose_lan_host_policy(
    current: &ServiceAccessPolicy,
    lan_ip: &str,
    expected_any_rules: &[AccessRule],
) -> Result<Option<ServiceAccessPolicy>> {
    let parsed = lan_ip
        .trim()
        .parse::<Ipv4Addr>()
        .map_err(|_| anyhow!("请输入合法的局域网 IPv4 地址"))?;
    let ip_str = parsed.to_string();
    crate::service_access::validate_forwarding_any_scope_expansion(
        current,
        &ip_str,
        expected_any_rules,
    )?;

    let rules = current.rules.as_deref().unwrap_or(&[]);
    let already_broadly_exposed = ip_in_cidrs(&ip_str, &current.derived_lan_cidrs())
        && rules.iter().any(|r| {
            r.protocol == AccessProtocol::Any
                && r.port_any
                && (r.target == "any"
                    || (r.target != "local" && ip_in_cidrs(&ip_str, std::slice::from_ref(&r.target))))
        });
    if already_broadly_exposed {
        return Ok(None);
    }

    let mut next_rules = rules.to_vec();
    next_rules.push(AccessRule {
        target: format!("{ip_str}/32"),
        protocol: AccessProtocol::Any,
        port_any: true,
        ports: Vec::new(),
    });
    let next = ServiceAccessPolicy {
        rules: Some(next_rules),
        ..Default::default()
    }
    .normalized()?;
    if &next == current {
        Ok(None)
    } else {
        Ok(Some(next))
    }
}

/// 为单条已发布服务生成结构化联动预览（含目标、传输层协议、端口及会新继承的转发 `any` 规则）。
pub fn build_service_linkage_preview(
    policy: &ServiceAccessPolicy,
    service: &PublishedService,
) -> ServiceLinkagePreview {
    let transport = if service.protocol.eq_ignore_ascii_case("udp") {
        "udp"
    } else {
        "tcp"
    };
    if service.target_type == "lan_host" {
        let lan_ip = service.lan_ip.trim();
        let target = format!("{lan_ip}/32");
        let route_covered = ip_in_cidrs(lan_ip, &policy.derived_lan_cidrs());
        let already_allowed =
            policy.allows_service(false, &[], "lan_host", lan_ip, transport, service.port);
        let inherited_any_rules =
            crate::service_access::forwarding_inherited_any_rules(policy, lan_ip);
        ServiceLinkagePreview {
            service_id: service.id.clone(),
            target_type: service.target_type.clone(),
            target,
            protocol: transport.to_string(),
            port: service.port,
            already_allowed,
            route_covered,
            inherited_any_rules,
        }
    } else {
        let already_allowed =
            policy.allows_service(false, &[], "virtual_ip", "", transport, service.port);
        ServiceLinkagePreview {
            service_id: service.id.clone(),
            target_type: service.target_type.clone(),
            target: "local".to_string(),
            protocol: transport.to_string(),
            port: service.port,
            already_allowed,
            route_covered: true,
            inherited_any_rules: Vec::new(),
        }
    }
}

/// 读取当前本机快捷服务目录与策略快照（配置异常时显式报错，避免误当空表覆盖）。
pub fn get_state() -> Result<serde_json::Value> {
    let config = crate::config::load_machine_config()?;
    let services = normalize_published_services(config.published_services)?;
    let policy = config
        .service_access
        .into_unified(config.wgvpn_lan_access_enabled, &config.wgvpn_lan_cidrs)?;
    let lan_cidrs = policy.derived_lan_cidrs();
    let forwarding_any_rules: Vec<AccessRule> = policy
        .rules
        .as_deref()
        .unwrap_or(&[])
        .iter()
        .filter(|r| r.target == "any")
        .cloned()
        .collect();
    let linkage_previews: Vec<ServiceLinkagePreview> = services
        .iter()
        .map(|svc| build_service_linkage_preview(&policy, svc))
        .collect();
    Ok(serde_json::json!({
        "services": services,
        "service_access": policy,
        "lan_access": {
            "enabled": !lan_cidrs.is_empty(),
            "cidrs": lan_cidrs,
        },
        "forwarding_any_rules": forwarding_any_rules,
        "linkage_previews": linkage_previews,
    }))
}

/// 保存快捷服务目录，并按需执行已确认的访问控制联动更新。
pub fn save_with_adjustment(
    items: Vec<PublishedService>,
    adjustment: RuleAdjustment,
) -> Result<serde_json::Value> {
    let normalized = normalize_published_services(items)?;

    match adjustment {
        RuleAdjustment::None => {
            crate::config::update_machine_settings(|config| {
                config.published_services = normalized.clone();
                Ok(())
            })?;
        }
        RuleAdjustment::AllowInboundPort {
            transport,
            port,
            from_deny,
        } => {
            crate::service_access::update_with_settings(
                |current| compute_adjusted_inbound_policy(current, &transport, port, from_deny),
                |config| {
                    config.published_services = normalized.clone();
                    Ok(())
                },
            )?;
        }
        RuleAdjustment::ExposeLanHost {
            lan_ip,
            expected_any_rules,
        } => {
            crate::service_access::update_with_settings(
                |current| compute_expose_lan_host_policy(current, &lan_ip, &expected_any_rules),
                |config| {
                    config.published_services = normalized.clone();
                    Ok(())
                },
            )?;
        }
        RuleAdjustment::AllowService {
            target_type,
            lan_ip,
            transport,
            port,
            expected_any_rules,
        } => {
            crate::service_access::update_with_settings(
                |current| {
                    compute_adjusted_service_policy(
                        current,
                        &target_type,
                        &lan_ip,
                        &transport,
                        port,
                        &expected_any_rules,
                    )
                },
                |config| {
                    config.published_services = normalized.clone();
                    Ok(())
                },
            )?;
        }
    }

    get_state()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_service(id: &str) -> PublishedService {
        PublishedService {
            id: id.into(),
            name: "本机 SSH".into(),
            target_type: "virtual_ip".into(),
            lan_ip: String::new(),
            protocol: "SSH".into(),
            port: 22,
            username: "root".into(),
            path: "/ignored".into(),
            enabled: true,
        }
    }

    #[test]
    fn normalize_services_trims_and_validates() {
        let mut s1 = sample_service(" svc-1 ");
        s1.lan_ip = "192.168.1.1".into(); // virtual_ip 应自动清空
        let s2 = PublishedService {
            id: "svc-2".into(),
            name: "群晖 NAS".into(),
            target_type: "lan_host".into(),
            lan_ip: "192.168.1.10".into(),
            protocol: "http".into(),
            port: 5000,
            username: "ignored".into(),
            path: "admin".into(),
            enabled: false,
        };
        let list = normalize_published_services(vec![s1, s2]).unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].id, "svc-1");
        assert_eq!(list[0].protocol, "ssh");
        assert!(list[0].lan_ip.is_empty());
        assert!(list[0].path.is_empty());
        assert_eq!(list[0].username, "root");
        assert_eq!(list[1].lan_ip, "192.168.1.10");
        assert_eq!(list[1].path, "/admin");
        assert!(list[1].username.is_empty());
        assert_eq!(enabled_published_services(&list).len(), 1);
    }

    #[test]
    fn normalize_rejects_invalid_lan_ip_and_duplicate_id() {
        let bad_lan = PublishedService {
            id: "svc-lan".into(),
            name: "坏地址".into(),
            target_type: "lan_host".into(),
            lan_ip: "not-an-ip".into(),
            protocol: "tcp".into(),
            port: 80,
            username: String::new(),
            path: String::new(),
            enabled: true,
        };
        assert!(normalize_published_services(vec![bad_lan]).is_err());

        let dup = vec![sample_service("same"), sample_service("same")];
        assert!(normalize_published_services(dup).is_err());
    }

    #[test]
    fn deny_to_allowlist_clears_stale_ports_and_separates_tcp_udp() {
        let current = ServiceAccessPolicy {
            mode: AccessMode::Deny,
            tcp: vec![
                PortRange {
                    start: 3389,
                    end: 3389,
                },
                PortRange {
                    start: 9443,
                    end: 9443,
                },
            ],
            udp: vec![PortRange {
                start: 514,
                end: 514,
            }],
            allow_ping: true,
            rules: None,
        };

        // 未显式确认 from_deny 时必须拒绝
        assert!(compute_adjusted_inbound_policy(&current, "tcp", 22, false).is_err());

        // 确认从 deny 切换为白名单：旧的 3389/9443/514 必须清空，仅放行 TCP 22
        let next = compute_adjusted_inbound_policy(&current, "tcp", 22, true)
            .unwrap()
            .unwrap();
        assert_eq!(next.mode, AccessMode::Allowlist);
        assert_eq!(
            next.tcp,
            vec![PortRange {
                start: 22,
                end: 22
            }]
        );
        assert!(next.udp.is_empty());
        assert!(next.allow_ping);

        // allowlist 模式下放行 UDP 514 不应污染 TCP，也不应被 TCP 514 误判
        let next_udp = compute_adjusted_inbound_policy(&next, "udp", 514, false)
            .unwrap()
            .unwrap();
        assert_eq!(
            next_udp.tcp,
            vec![PortRange {
                start: 22,
                end: 22
            }]
        );
        assert_eq!(
            next_udp.udp,
            vec![PortRange {
                start: 514,
                end: 514
            }]
        );
    }

    #[test]
    fn expose_lan_host_skips_duplicate_when_already_covered() {
        let current = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "192.168.1.0/24".to_string(),
                protocol: AccessProtocol::Any,
                port_any: true,
                ports: Vec::new(),
            }]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        // 已在 192.168.1.0/24 全开放网段内时，不应重复追加 /32。
        assert!(compute_expose_lan_host_policy(&current, "192.168.1.10", &[])
            .unwrap()
            .is_none());

        // 网段外主机应追加精确 /32。
        let next = compute_expose_lan_host_policy(&current, "192.168.2.50", &[])
            .unwrap()
            .unwrap();
        assert_eq!(
            next.derived_lan_cidrs(),
            vec!["192.168.1.0/24".to_string(), "192.168.2.50/32".to_string()]
        );
    }

    #[test]
    fn linkage_preview_reports_structured_inherited_any_rules_without_localized_text() {
        let policy = ServiceAccessPolicy {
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

        let outside_service = PublishedService {
            id: "svc-out".into(),
            name: "Outside HTTPS".into(),
            target_type: "lan_host".into(),
            lan_ip: "192.168.2.50".into(),
            protocol: "https".into(),
            port: 443,
            username: String::new(),
            path: String::new(),
            enabled: true,
        };
        let preview = build_service_linkage_preview(&policy, &outside_service);
        assert_eq!(preview.target, "192.168.2.50/32");
        assert_eq!(preview.protocol, "tcp");
        assert_eq!(preview.port, 443);
        assert!(!preview.route_covered);
        assert!(!preview.already_allowed);
        assert_eq!(preview.inherited_any_rules.len(), 1);
        assert_eq!(preview.inherited_any_rules[0].target, "any");
        assert_eq!(preview.inherited_any_rules[0].protocol, AccessProtocol::Tcp);
        assert_eq!(
            preview.inherited_any_rules[0].ports,
            vec![PortRange { start: 22, end: 22 }]
        );

        // 已在 192.168.1.0/24 网段内的主机不新继承转发 Any 规则。
        let inside_service = PublishedService {
            id: "svc-in".into(),
            lan_ip: "192.168.1.20".into(),
            port: 8080,
            ..outside_service
        };
        let inside_preview = build_service_linkage_preview(&policy, &inside_service);
        assert!(inside_preview.route_covered);
        assert!(!inside_preview.already_allowed);
        assert!(inside_preview.inherited_any_rules.is_empty());
    }

    #[test]
    fn published_service_enabled_defaults_to_true_when_omitted() {
        let json = r#"{
            "id": "svc-default",
            "name": "SSH",
            "target_type": "virtual_ip",
            "protocol": "ssh",
            "port": 22
        }"#;
        let svc: PublishedService = serde_json::from_str(json).unwrap();
        assert!(svc.enabled);
    }

    #[test]
    fn adjusted_inbound_and_service_policy_preserve_rules_field() {
        let current = ServiceAccessPolicy {
            rules: Some(vec![AccessRule {
                target: "local".into(),
                protocol: AccessProtocol::Tcp,
                port_any: false,
                ports: vec![PortRange {
                    start: 22,
                    end: 22,
                }],
            }]),
            ..Default::default()
        }
        .normalized()
        .unwrap();

        let next_inbound = compute_adjusted_inbound_policy(&current, "tcp", 443, false)
            .unwrap()
            .expect("should append local tcp 443 rule");
        let inbound_rules = next_inbound.rules.as_ref().expect("rules must be preserved");
        assert!(inbound_rules.iter().any(|r| {
            r.target == "local"
                && r.protocol == AccessProtocol::Tcp
                && r.ports.contains(&PortRange {
                    start: 443,
                    end: 443,
                })
        }));

        let next_service =
            compute_adjusted_service_policy(&current, "virtual_ip", "", "tcp", 8080, &[])
                .unwrap()
                .expect("should append local tcp 8080 rule");
        let service_rules = next_service.rules.as_ref().expect("rules must be preserved");
        assert!(service_rules.iter().any(|r| {
            r.target == "local"
                && r.protocol == AccessProtocol::Tcp
                && r.ports.contains(&PortRange {
                    start: 8080,
                    end: 8080,
                })
        }));
    }
}
