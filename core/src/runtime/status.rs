//! Runtime status mutations shared by service tasks.

use super::{
    note_auto_keep_job_failed, now_ts, ErrorCode, SharedRuntimeState,
    ACTIVE_TUNNEL_JOB_ATTEMPT_TOTAL_SECS, ACTIVE_TUNNEL_JOB_BACKOFF_SECS, WGVPN_JOB_BACKOFF_SECS,
};
use crate::control::{
    RuntimeStatus, TunnelJobState, TunnelJobStatus, TunnelLastResult, TunnelLifecycleRole,
    TunnelLifecycleState, TunnelLifecycleStatus,
};
use crate::i18n::{connection_failure_message, localized_message};
use parking_lot::Mutex;
use std::sync::Arc;

#[cfg(test)]
#[path = "status_feedback_tests.rs"]
mod feedback_tests;

/// One presentation boundary for active/passive jobs and locale changes.
/// Original errors remain in logs/reports; display text never drives scheduling.
pub(super) fn localize_tunnel_job_feedback(
    locale: Option<&str>,
    job: &mut TunnelJobStatus,
    backoff_secs: u64,
) {
    if job.state == TunnelJobState::Failed
        && matches!(
            ErrorCode::parse(&job.error_code),
            ErrorCode::ConnectionExecutionUserCancelled
                | ErrorCode::ConnectionExecutionPeerCancelled
                | ErrorCode::TraversalExecutionCancelled
                | ErrorCode::SignalReceiveCancelled
        )
    {
        job.state = TunnelJobState::Cancelled;
    }
    if job.state != TunnelJobState::Failed || !job.is_active {
        job.tcp_retry_recommended = false;
        job.symmetric_nat_help_recommended = false;
    }
    if !job.is_active
        || matches!(
            job.state,
            TunnelJobState::Succeeded | TunnelJobState::Cancelled
        )
    {
        job.network_help_available = false;
    }
    if !job.is_active || job.state != TunnelJobState::Running {
        job.port_collision = false;
    }
    // Prefer the actionable TCP suggestion to a second, overlapping network warning.
    if job.tcp_retry_recommended {
        job.symmetric_nat_help_recommended = false;
    }
    match job.state {
        TunnelJobState::Failed => {
            job.message = connection_failure_message(
                locale,
                &job.error_code,
                job.is_active,
                !job.tcp_retry_recommended && !job.symmetric_nat_help_recommended,
            );
            let advice = if job.tcp_retry_recommended {
                Some("connection.advice.disable_tcp")
            } else if job.symmetric_nat_help_recommended {
                Some("connection.advice.symmetric_nat")
            } else {
                None
            };
            if let Some(advice) = advice {
                job.message.push(' ');
                job.message
                    .push_str(&localized_message(locale, advice, &[]));
            }
        }
        TunnelJobState::Waiting => {
            let reason = connection_failure_message(locale, &job.error_code, job.is_active, false);
            let key = if job.is_active {
                "tunnel.job.attempt_failed_retry"
            } else {
                "wgvpn.job.attempt_failed_retry"
            };
            job.message = localized_message(
                locale,
                key,
                &[
                    ("attempt", &job.attempt.to_string()),
                    ("reason", reason.trim_end_matches(['。', '.'])),
                    ("secs", &backoff_secs.to_string()),
                ],
            );
        }
        TunnelJobState::Cancelled => {
            let code = match ErrorCode::parse(&job.error_code) {
                ErrorCode::ConnectionExecutionPeerCancelled => {
                    "connection.execution.peer_cancelled"
                }
                ErrorCode::ConnectionExecutionUserCancelled => {
                    "connection.execution.user_cancelled"
                }
                _ => "traversal.execution.cancelled",
            };
            job.message = connection_failure_message(locale, code, job.is_active, false);
        }
        _ => {}
    }
}

/// Rebuild all service-owned display messages after the UI language changes.
///
/// RuntimeStatus is also consumed by the CLI and Web UI, so these messages are
/// localized in the service rather than translated by a single frontend.  A
/// locale switch must therefore update the existing snapshot as well as future
/// state transitions.
pub(super) fn relocalize_runtime_status(status: &mut RuntimeStatus) {
    let locale = status.locale.clone();

    if status.device_identity_rebuilt {
        status.device_identity_message = Some(localized_message(
            locale.as_deref(),
            "device_identity.cloned_rebuilt",
            &[],
        ));
    }

    for job in &mut status.active_tunnel_jobs {
        job.message = match job.state {
            TunnelJobState::Running => active_connecting_message(locale.as_deref(), job.attempt),
            TunnelJobState::Succeeded => {
                localized_message(locale.as_deref(), "tunnel.job.auto_established", &[])
            }
            _ => String::new(), // Rebuilt from the error code below.
        };
        localize_tunnel_job_feedback(locale.as_deref(), job, ACTIVE_TUNNEL_JOB_BACKOFF_SECS);
    }

    for job in &mut status.wgvpn_jobs {
        job.message = match job.state {
            TunnelJobState::Running => localized_message(
                locale.as_deref(),
                "wgvpn.job.building",
                &[
                    ("attempt", &job.attempt.to_string()),
                    ("max", &job.max_attempts.to_string()),
                ],
            ),
            TunnelJobState::Succeeded => {
                localized_message(locale.as_deref(), "tunnel.lifecycle.connected", &[])
            }
            _ => String::new(),
        };
        localize_tunnel_job_feedback(locale.as_deref(), job, WGVPN_JOB_BACKOFF_SECS);
    }

    let job_messages: Vec<(i64, TunnelLifecycleRole, String, String, TunnelJobState)> = status
        .active_tunnel_jobs
        .iter()
        .map(|job| {
            (
                job.peer_device_id,
                TunnelLifecycleRole::Active,
                job.message.clone(),
                job.error_code.clone(),
                job.state,
            )
        })
        .chain(status.wgvpn_jobs.iter().map(|job| {
            (
                job.peer_device_id,
                if job.is_active {
                    TunnelLifecycleRole::Active
                } else {
                    TunnelLifecycleRole::Passive
                },
                job.message.clone(),
                job.error_code.clone(),
                job.state,
            )
        }))
        .collect();

    for lifecycle in &mut status.tunnel_lifecycles {
        lifecycle.message = Some(match lifecycle.state {
            TunnelLifecycleState::Connecting => job_messages
                .iter()
                .find(|(device_id, role, _, _, _)| {
                    *device_id == lifecycle.peer_device_id && *role == lifecycle.role
                })
                .map(|(_, _, message, _, _)| message.clone())
                .unwrap_or_else(|| {
                    localized_message(locale.as_deref(), "tunnel.job.waiting_passive", &[])
                }),
            TunnelLifecycleState::AwaitingApproval => {
                localized_message(locale.as_deref(), "tunnel.lifecycle.awaiting_approval", &[])
            }
            TunnelLifecycleState::Connected => {
                localized_message(locale.as_deref(), "tunnel.lifecycle.connected", &[])
            }
            TunnelLifecycleState::Recovering => {
                localized_message(locale.as_deref(), "tunnel.lifecycle.recovering", &[])
            }
            TunnelLifecycleState::NotEstablished => match lifecycle.last_result {
                TunnelLastResult::HealthGraceExpired => localized_message(
                    locale.as_deref(),
                    "tunnel.lifecycle.health_grace_expired",
                    &[],
                ),
                TunnelLastResult::UserDisconnected => localized_message(
                    locale.as_deref(),
                    "tunnel.lifecycle.passive_disconnected",
                    &[],
                ),
                TunnelLastResult::Cancelled => connection_failure_message(
                    locale.as_deref(),
                    lifecycle
                        .error_code
                        .as_deref()
                        .unwrap_or("traversal.execution.cancelled"),
                    lifecycle.role == TunnelLifecycleRole::Active,
                    false,
                ),
                TunnelLastResult::AttemptFailed => job_messages
                    .iter()
                    .find(|(id, role, _, code, state)| {
                        *id == lifecycle.peer_device_id
                            && *role == lifecycle.role
                            && Some(code.as_str()) == lifecycle.error_code.as_deref()
                            && *state == TunnelJobState::Failed
                    })
                    .map(|(_, _, message, _, _)| message.clone())
                    .unwrap_or_else(|| {
                        connection_failure_message(
                            locale.as_deref(),
                            lifecycle.error_code.as_deref().unwrap_or(""),
                            lifecycle.role == TunnelLifecycleRole::Active,
                            true,
                        )
                    }),
                TunnelLastResult::PeerDisconnected | TunnelLastResult::None => {
                    localized_message(locale.as_deref(), "tunnel.lifecycle.disconnected", &[])
                }
            },
        });
    }
}

/// Update the status snapshot and broadcast it to persistent IPC clients.
pub(super) fn update_status(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    f: impl FnOnce(&mut RuntimeStatus),
) {
    let mut state = shared.lock();
    f(&mut state.status);
    if let Some(tx) = &state.status_tx {
        let _ = tx.send(state.status.clone());
    }
}

/// Read the UI locale before generating a user-facing status message.
/// This keeps localization outside a status-locking closure.
pub(super) fn current_locale(shared: &Arc<Mutex<SharedRuntimeState>>) -> Option<String> {
    shared.lock().status.locale.clone()
}

/// Merge an incoming lifecycle projection without losing identity or the first
/// successful connection timestamp from an earlier update.
pub(super) fn upsert_tunnel_lifecycle(
    status: &mut RuntimeStatus,
    mut lifecycle: TunnelLifecycleStatus,
) {
    if let Some(existing) = status
        .tunnel_lifecycles
        .iter_mut()
        .find(|item| item.peer_device_id == lifecycle.peer_device_id && item.role == lifecycle.role)
    {
        if lifecycle.source_username.is_empty() {
            lifecycle.source_username = existing.source_username.clone();
        }
        if lifecycle.source_email.is_empty() {
            lifecycle.source_email = existing.source_email.clone();
        }
        if lifecycle.source_user_id == 0 {
            lifecycle.source_user_id = existing.source_user_id;
        }
        if lifecycle.peer_device_name.is_empty() {
            lifecycle.peer_device_name = existing.peer_device_name.clone();
        }
        if lifecycle.peer_device_alias.is_empty() {
            lifecycle.peer_device_alias = existing.peer_device_alias.clone();
        }
        if lifecycle.peer_public_ip.is_empty() {
            lifecycle.peer_public_ip = existing.peer_public_ip.clone();
        }
        if lifecycle.connected_at.is_none() {
            lifecycle.connected_at = existing.connected_at;
        }
        if lifecycle.state == TunnelLifecycleState::Connected
            && existing.state != TunnelLifecycleState::Connected
            && lifecycle.connected_at.is_none()
        {
            lifecycle.connected_at = Some(now_ts());
        }
        *existing = lifecycle;
    } else {
        if lifecycle.state == TunnelLifecycleState::Connected && lifecycle.connected_at.is_none() {
            lifecycle.connected_at = Some(now_ts());
        }
        status.tunnel_lifecycles.push(lifecycle);
    }
}

/// 统一的 job 状态 → lifecycle 投影（审计 O-1：合并主动/被动两轨的重复映射）。
/// Waiting 和 Failed 保留实际的 canonical code，展示文案不参与分类。
pub(super) fn tunnel_job_lifecycle_projection(
    state: TunnelJobState,
    error_code: &str,
) -> (TunnelLifecycleState, TunnelLastResult, Option<String>) {
    match state {
        TunnelJobState::Running => (
            TunnelLifecycleState::Connecting,
            TunnelLastResult::None,
            None,
        ),
        TunnelJobState::Waiting => (
            TunnelLifecycleState::Connecting,
            TunnelLastResult::None,
            Some(if error_code.is_empty() {
                ErrorCode::RuntimeExecutionUnclassified.as_str().to_owned()
            } else {
                error_code.to_owned()
            }),
        ),
        TunnelJobState::Succeeded => (
            TunnelLifecycleState::Connected,
            TunnelLastResult::None,
            None,
        ),
        TunnelJobState::Failed => (
            TunnelLifecycleState::NotEstablished,
            TunnelLastResult::AttemptFailed,
            Some(if error_code.is_empty() {
                ErrorCode::RuntimeExecutionUnclassified.as_str().to_owned()
            } else {
                error_code.to_owned()
            }),
        ),
        TunnelJobState::Cancelled => (
            TunnelLifecycleState::NotEstablished,
            TunnelLastResult::Cancelled,
            Some(if error_code.is_empty() {
                "connection.execution.user_cancelled".to_string()
            } else {
                error_code.to_string()
            }),
        ),
    }
}

pub(super) fn active_connecting_message(locale: Option<&str>, attempt: u8) -> String {
    if attempt == 0 {
        return localized_message(locale, "tunnel.job.check_signal", &[]);
    }
    localized_message(
        locale,
        "tunnel.job.attempt_total_secs",
        &[("secs", &ACTIVE_TUNNEL_JOB_ATTEMPT_TOTAL_SECS.to_string())],
    )
}

pub(super) fn update_active_tunnel_job_status(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    status: TunnelJobStatus,
) {
    let _ = update_active_tunnel_job_status_guarded(shared, status, None, None);
}

/// 带登录会话代次与任务槽所有权校验的主动任务状态更新。
/// 当登录会话已登出/吊销/切换，或旧主动任务槽已被清理时拒绝回填，返回 `false`。
pub(super) fn update_active_tunnel_job_status_guarded(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    mut status: TunnelJobStatus,
    expected_auth_generation: Option<u64>,
    expected_owner: Option<&tokio::sync::watch::Sender<bool>>,
) -> bool {
    let mut state = shared.lock();
    if let Some(auth_generation) = expected_auth_generation {
        if state.auth_session_generation != auth_generation {
            return false;
        }
    }
    if let Some(owner) = expected_owner {
        let owns_slot = state
            .active_tunnel_job_cancels
            .get(&status.peer_device_id)
            .is_some_and(|current| current.same_channel(owner));
        if !owns_slot {
            return false;
        }
    }
    localize_tunnel_job_feedback(
        state.status.locale.as_deref(),
        &mut status,
        ACTIVE_TUNNEL_JOB_BACKOFF_SECS,
    );
    if let Some(existing) = state
        .status
        .active_tunnel_jobs
        .iter_mut()
        .find(|item| item.peer_device_id == status.peer_device_id)
    {
        *existing = status.clone();
    } else {
        state.status.active_tunnel_jobs.push(status.clone());
    }
    let (lifecycle_state, last_result, error_code) =
        tunnel_job_lifecycle_projection(status.state, &status.error_code);
    let stage = match status.state {
        TunnelJobState::Running => Some("hole_punch_wait".to_string()),
        TunnelJobState::Waiting => Some("retry_wait".to_string()),
        _ => None,
    };
    upsert_tunnel_lifecycle(
        &mut state.status,
        TunnelLifecycleStatus {
            peer_device_id: status.peer_device_id,
            source_user_id: 0,
            source_username: String::new(),
            source_email: String::new(),
            peer_device_name: String::new(),
            peer_device_alias: String::new(),
            peer_public_ip: String::new(),
            role: TunnelLifecycleRole::Active,
            state: lifecycle_state,
            attempt: status.attempt,
            max_attempts: status.max_attempts,
            stage,
            virtual_ip: None,
            peer_virtual_ip: None,
            last_result,
            error_code,
            message: Some(status.message.clone()),
            health_failures: 0,
            health_grace_deadline: None,
            connected_at: None,
            updated_at: status.updated_at,
        },
    );
    if status.state == TunnelJobState::Failed {
        note_auto_keep_job_failed(&mut state, status.peer_device_id, status.updated_at);
    }
    if let Some(tx) = &state.status_tx {
        let _ = tx.send(state.status.clone());
    }
    true
}

pub(super) fn clear_active_tunnel_job_status(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    peer_device_id: i64,
) {
    let mut state = shared.lock();
    state
        .status
        .active_tunnel_jobs
        .retain(|item| item.peer_device_id != peer_device_id);
    if let Some(tx) = &state.status_tx {
        let _ = tx.send(state.status.clone());
    }
}
