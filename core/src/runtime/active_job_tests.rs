use super::*;
use effects::JobFuture;
use std::collections::VecDeque;
use tokio::sync::broadcast;

enum Outcome {
    Error(ErrorCode),
    Success,
    Unsuccessful,
    WaitSuccess,
    Panic,
}
struct Script {
    outcomes: Mutex<VecDeque<Outcome>>,
    calls: Mutex<Vec<String>>,
    reports: Mutex<Vec<JobReport>>,
    release: tokio::sync::Notify,
    cancel_on_success: Option<watch::Sender<bool>>,
}
fn success() -> ActiveStartResult {
    ActiveStartResult {
        success: true,
        rdp_address: "100.99.71.3:3389".into(),
        remote_address: "100.99.71.3:3389".into(),
        remote_protocol: "rdp".into(),
        network: "udp4".into(),
        source_nat_type: "easy".into(),
        target_nat_type: "hard".into(),
        message: "established".into(),
        warning: None,
    }
}
impl ActiveJobEffects for Script {
    fn attempt(&self, n: u8, id: String, _: String) -> JobFuture<'_, Result<ActiveStartResult>> {
        Box::pin(async move {
            assert!(!id.is_empty());
            self.calls.lock().push(format!("attempt:{n}"));
            let outcome = self
                .outcomes
                .lock()
                .pop_front()
                .expect("unexpected extra attempt");
            match outcome {
                Outcome::Error(code) => Err(coded(code, "scripted failure")),
                Outcome::Panic => panic!("scripted task failure"),
                Outcome::Unsuccessful => {
                    let mut r = success();
                    r.success = false;
                    r.message = "not established".into();
                    Ok(r)
                }
                Outcome::Success => {
                    if let Some(tx) = &self.cancel_on_success {
                        tx.send(true).unwrap();
                    }
                    Ok(success())
                }
                Outcome::WaitSuccess => {
                    self.release.notified().await;
                    self.calls.lock().push("drained".into());
                    Ok(success())
                }
            }
        })
    }
    fn cancel(&self, _: String, reason: &'static str) -> JobFuture<'_, ()> {
        Box::pin(async move {
            self.calls.lock().push(format!("cancel:{reason}"));
            self.release.notify_one();
        })
    }
    fn stop(&self) -> JobFuture<'_, ()> {
        Box::pin(async move {
            self.calls.lock().push("stop".into());
        })
    }
    fn report(&self, r: JobReport) -> JobFuture<'_, ()> {
        Box::pin(async move {
            self.calls.lock().push("report".into());
            self.reports.lock().push(r);
        })
    }
    fn established(&self) {
        self.calls.lock().push("established".into());
    }
}
fn script(outcomes: Vec<Outcome>) -> Arc<Script> {
    Arc::new(Script {
        outcomes: Mutex::new(outcomes.into()),
        calls: Mutex::new(vec![]),
        reports: Mutex::new(vec![]),
        release: tokio::sync::Notify::new(),
        cancel_on_success: None,
    })
}
fn state() -> Arc<Mutex<SharedRuntimeState>> {
    Arc::new(Mutex::new(SharedRuntimeState::default()))
}
async fn run(
    shared: Arc<Mutex<SharedRuntimeState>>,
    rx: watch::Receiver<bool>,
    backend: Arc<Script>,
) {
    run_active_job(
        shared,
        rx,
        42,
        "peer".into(),
        MachineConfig::default(),
        backend,
    )
    .await;
}
fn terminal(shared: &Arc<Mutex<SharedRuntimeState>>) -> TunnelJobStatus {
    shared.lock().status.active_tunnel_jobs[0].clone()
}

#[tokio::test(start_paused = true)]
async fn retryable_failures_exhaust_exactly_thirty_attempts_and_report_once() {
    let shared = state();
    let (tx, rx) = watch::channel(false);
    let backend = script(
        (0..ACTIVE_TUNNEL_JOB_MAX_ATTEMPTS)
            .map(|_| Outcome::Error(ErrorCode::TraversalPunchTimeout))
            .collect(),
    );
    let (events, mut statuses) = broadcast::channel(128);
    shared.lock().status_tx = Some(events);
    run(shared.clone(), rx, backend.clone()).await;
    drop(tx);
    let status = terminal(&shared);
    assert_eq!(status.state, TunnelJobState::Failed);
    assert_eq!(status.attempt, 30);
    assert_eq!(status.error_code, ErrorCode::TraversalPunchTimeout.as_str());
    assert!(status.network_help_available);
    let reports = backend.reports.lock();
    assert_eq!(reports.len(), 1);
    assert!(!reports[0].success);
    assert_eq!(reports[0].error_code, status.error_code);
    assert!(!reports[0].attempt_id.is_empty());
    assert_eq!(
        backend
            .calls
            .lock()
            .iter()
            .filter(|s| s.starts_with("attempt:"))
            .count(),
        30
    );
    let mut waiting = 0;
    while let Ok(s) = statuses.try_recv() {
        let job = &s.active_tunnel_jobs[0];
        if job.state == TunnelJobState::Running {
            assert_eq!(job.network_help_available, job.attempt > 1);
        }
        if job.state == TunnelJobState::Waiting {
            assert!(job.network_help_available);
            waiting += 1;
        }
    }
    assert_eq!(waiting, 29);
}

#[tokio::test(start_paused = true)]
async fn fatal_failure_stops_immediately_and_successful_retry_transfers_ownership() {
    for succeeds in [false, true] {
        let shared = state();
        let (_tx, rx) = watch::channel(false);
        let backend = if succeeds {
            script(vec![
                Outcome::Error(ErrorCode::TraversalPunchTimeout),
                Outcome::Success,
            ])
        } else {
            script(vec![Outcome::Error(ErrorCode::ConnectionApprovalDenied)])
        };
        run(shared.clone(), rx, backend.clone()).await;
        let status = terminal(&shared);
        assert!(!status.network_help_available);
        assert_eq!(
            status.state,
            if succeeds {
                TunnelJobState::Succeeded
            } else {
                TunnelJobState::Failed
            }
        );
        assert_eq!(status.attempt, if succeeds { 2 } else { 1 });
        let reports = backend.reports.lock();
        assert_eq!(reports.len(), 1);
        assert_eq!(reports[0].success, succeeds);
        if succeeds {
            assert_eq!(reports[0].source_nat, "easy");
            assert_eq!(reports[0].target_nat, "hard");
            assert_eq!(reports[0].network, "udp4");
            assert!(status.result.unwrap().success);
        }
        assert_eq!(
            backend
                .calls
                .lock()
                .iter()
                .filter(|s| *s == "established")
                .count(),
            usize::from(succeeds)
        );
        assert!(!backend.calls.lock().iter().any(|s| s == "stop"));
    }
}

#[test]
fn probe_progress_only_updates_the_current_running_attempt() {
    let shared = state();
    let status: TunnelJobStatus = serde_json::from_value(serde_json::json!({
        "peer_device_id": 42, "is_active": true, "state": "running",
        "attempt": 2, "max_attempts": 30, "message": "", "updated_at": 0,
        "network_help_available": true,
    }))
    .unwrap();
    shared.lock().status.active_tunnel_jobs.push(status);
    update_port_collision(&shared, 42, 1, true);
    assert!(!terminal(&shared).port_collision);
    update_port_collision(&shared, 42, 2, true);
    assert!(terminal(&shared).port_collision);
    assert!(terminal(&shared).network_help_available);
    update_port_collision(&shared, 42, 2, false);
    assert!(!terminal(&shared).port_collision);
    shared.lock().status.active_tunnel_jobs[0].state = TunnelJobState::Cancelled;
    update_port_collision(&shared, 42, 2, true);
    assert!(!terminal(&shared).port_collision);
}

#[tokio::test(start_paused = true)]
async fn cancellation_before_start_has_no_attempt_and_waiting_cancel_never_retries() {
    for before in [true, false] {
        let shared = state();
        let (tx, rx) = watch::channel(before);
        let backend = script(if before {
            vec![]
        } else {
            vec![Outcome::Error(ErrorCode::TraversalPunchTimeout)]
        });
        let (events, mut statuses) = broadcast::channel(16);
        shared.lock().status_tx = Some(events);
        let task = tokio::spawn(run(shared.clone(), rx, backend.clone()));
        if !before {
            while statuses.recv().await.unwrap().active_tunnel_jobs[0].state
                != TunnelJobState::Waiting
            {}
            tx.send(true).unwrap();
        }
        task.await.unwrap();
        assert_eq!(terminal(&shared).state, TunnelJobState::Cancelled);
        assert_eq!(backend.reports.lock().len(), 1);
        assert_eq!(
            backend.reports.lock()[0].error_code,
            "connection.execution.user_cancelled"
        );
        assert_eq!(
            backend
                .calls
                .lock()
                .iter()
                .filter(|s| s.starts_with("attempt:"))
                .count(),
            usize::from(!before)
        );
    }
}

#[tokio::test(start_paused = true)]
async fn cancel_or_deadline_drains_late_success_before_cleanup_and_never_publishes_it() {
    for cancelled in [true, false] {
        let shared = state();
        let (tx, rx) = watch::channel(false);
        let backend = script(if cancelled {
            vec![Outcome::WaitSuccess]
        } else {
            vec![
                Outcome::WaitSuccess,
                Outcome::Error(ErrorCode::ConnectionApprovalDenied),
            ]
        });
        let task = tokio::spawn(run(shared.clone(), rx, backend.clone()));
        while backend.calls.lock().is_empty() {
            tokio::task::yield_now().await;
        }
        if cancelled {
            tx.send(true).unwrap();
        }
        task.await.unwrap();
        let calls = backend.calls.lock();
        let drained = calls.iter().position(|x| x == "drained").unwrap();
        let stopped = calls.iter().position(|x| x == "stop").unwrap();
        let reported = calls.iter().position(|x| x == "report").unwrap();
        assert!(drained < stopped && stopped < reported);
        assert!(!calls.iter().any(|x| x == "established"));
        assert_eq!(calls.iter().filter(|x| *x == "stop").count(), 1);
        assert_eq!(
            terminal(&shared).state,
            if cancelled {
                TunnelJobState::Cancelled
            } else {
                TunnelJobState::Failed
            }
        );
        assert!(!backend.reports.lock()[0].success);
    }
}

#[tokio::test(start_paused = true)]
async fn completion_racing_cancel_is_never_reported_as_success() {
    let shared = state();
    let (tx, rx) = watch::channel(false);
    let mut backend = script(vec![Outcome::Success]);
    Arc::get_mut(&mut backend).unwrap().cancel_on_success = Some(tx);
    run(shared.clone(), rx, backend.clone()).await;
    assert_eq!(terminal(&shared).state, TunnelJobState::Cancelled);
    assert!(!backend.reports.lock()[0].success);
    assert!(!backend.calls.lock().iter().any(|x| x == "established"));
    assert_eq!(
        backend.calls.lock().iter().filter(|x| *x == "stop").count(),
        1
    );
}

#[tokio::test(start_paused = true)]
async fn unsuccessful_native_result_and_join_failure_preserve_failure_reporting() {
    for outcome in [Outcome::Unsuccessful, Outcome::Panic] {
        let shared = state();
        let (_tx, rx) = watch::channel(false);
        let backend = script(vec![
            outcome,
            Outcome::Error(ErrorCode::ConnectionApprovalDenied),
        ]);
        run(shared.clone(), rx, backend.clone()).await;
        assert_eq!(terminal(&shared).state, TunnelJobState::Failed);
        assert_eq!(backend.reports.lock().len(), 1);
        assert!(!backend.reports.lock()[0].success);
    }
}

#[test]
fn old_job_slot_cannot_remove_a_replacement_slot() {
    let shared = state();
    let (old, _old_rx) = watch::channel(false);
    let (new, _new_rx) = watch::channel(false);
    shared
        .lock()
        .active_tunnel_job_cancels
        .insert(42, old.clone());
    let slot = ActiveTunnelJobSlot {
        shared: shared.clone(),
        peer_device_id: 42,
        owner: Some(old),
    };
    shared
        .lock()
        .active_tunnel_job_cancels
        .insert(42, new.clone());
    drop(slot);
    assert!(shared.lock().active_tunnel_job_cancels[&42].same_channel(&new));
    drop(ActiveTunnelJobSlot {
        shared: shared.clone(),
        peer_device_id: 42,
        owner: Some(new),
    });
    assert!(!shared.lock().active_tunnel_job_cancels.contains_key(&42));
}

#[tokio::test(start_paused = true)]
async fn active_approval_failure_cleans_up_session_for_early_and_awaited_paths() {
    // 覆盖早到拒绝、早到超时、等待拒绝、等待超时与信令关闭五种路径，
    // 均需先按本次 session_id 拆除 WGVPN_SESSIONS 再返回原始错误。
    for (idx, (case, expected)) in [
        ("early_denied", ErrorCode::ConnectionApprovalDenied),
        ("early_timeout", ErrorCode::ConnectionApprovalTimeout),
        ("await_denied", ErrorCode::ConnectionApprovalDenied),
        ("await_timeout", ErrorCode::ConnectionApprovalTimeout),
        ("await_closed", ErrorCode::SignalReceiveClosed),
    ]
    .into_iter()
    .enumerate()
    {
        let peer_id = 910_100 + idx as i64;
        let session_id = wgvpn_flow::next_wgvpn_session_id();
        wgvpn_flow::insert_test_session(wgvpn_flow::WgVpnSession {
            session_id,
            target_device_id: peer_id,
            peer_device_id: peer_id,
            is_active: true,
            userspace_wg: true,
            ..Default::default()
        });
        assert!(wgvpn_flow::snapshot_sessions()
            .iter()
            .any(|s| s.target_device_id == peer_id && s.session_id == session_id));

        let (event_tx, mut event_rx) = mpsc::unbounded_channel();
        let (_cancel_tx, mut cancel_rx) = watch::channel(false);
        let early = match case {
            "early_denied" => Some(Err(coded(
                ErrorCode::ConnectionApprovalDenied,
                "connection.approval.denied",
            ))),
            "early_timeout" => Some(Err(coded(
                ErrorCode::ConnectionApprovalTimeout,
                "connection.approval.timeout",
            ))),
            "await_denied" => {
                event_tx.send(P2PAttemptEvent::ApprovalDenied).unwrap();
                None
            }
            "await_closed" => {
                drop(event_tx);
                None
            }
            _ => None, // await_timeout: 保持通道打开但不发结果，由 65s 定时触发超时
        };

        let cleanup_calls = Arc::new(Mutex::new(0usize));
        let cleanup_calls_for_closure = cleanup_calls.clone();
        let config = MachineConfig::default();
        let err = complete_active_approval_with_cleanup(
            early,
            &mut event_rx,
            true,
            &mut cancel_rx,
            || {
                let cleanup_calls = cleanup_calls_for_closure.clone();
                let config = config.clone();
                async move {
                    *cleanup_calls.lock() += 1;
                    let _ = wgvpn_flow::stop_wgvpn_session(&config, peer_id, session_id, false).await;
                }
            },
        )
        .await
        .unwrap_err();

        assert_eq!(code_of(&err), expected, "case={case}");
        assert_eq!(*cleanup_calls.lock(), 1, "case={case}");
        assert!(
            !wgvpn_flow::snapshot_sessions()
                .iter()
                .any(|s| s.target_device_id == peer_id),
            "WGVPN_SESSIONS should not retain orphaned session for case={case}"
        );
    }
}

#[tokio::test]
async fn cancel_wakes_ready_and_approval_waiters_immediately() {
    // Ready 等待（30s 超时）在触发本地取消后必须毫秒级返回，不能卡死 30s。
    let (_ready_tx, mut ready_rx) = mpsc::unbounded_channel::<P2PAttemptEvent>();
    let (cancel_tx, mut cancel_rx) = watch::channel(false);
    let started_ready = std::time::Instant::now();
    let ready_task = tokio::spawn(async move {
        wait_for_ready_event(&mut ready_rx, &mut cancel_rx).await
    });
    tokio::time::sleep(Duration::from_millis(20)).await;
    cancel_tx.send(true).unwrap();
    let ready_err = ready_task.await.unwrap().unwrap_err();
    assert_eq!(code_of(&ready_err), ErrorCode::ConnectionExecutionUserCancelled);
    assert!(
        started_ready.elapsed() < Duration::from_secs(2),
        "ready wait took too long after cancel: {:?}",
        started_ready.elapsed()
    );

    // 审批等待（65s 超时）在触发本地取消后必须毫秒级返回，并执行会话清理。
    let (_approval_tx, mut approval_rx) = mpsc::unbounded_channel::<P2PAttemptEvent>();
    let (cancel_tx2, mut cancel_rx2) = watch::channel(false);
    let cleaned = Arc::new(Mutex::new(false));
    let cleaned_flag = cleaned.clone();
    let started_approval = std::time::Instant::now();
    let approval_task = tokio::spawn(async move {
        complete_active_approval_with_cleanup(
            None,
            &mut approval_rx,
            true,
            &mut cancel_rx2,
            || {
                let cleaned = cleaned_flag.clone();
                async move {
                    *cleaned.lock() = true;
                }
            },
        )
        .await
    });
    tokio::time::sleep(Duration::from_millis(20)).await;
    cancel_tx2.send(true).unwrap();
    let approval_err = approval_task.await.unwrap().unwrap_err();
    assert_eq!(
        code_of(&approval_err),
        ErrorCode::ConnectionExecutionUserCancelled
    );
    assert!(*cleaned.lock());
    assert!(
        started_approval.elapsed() < Duration::from_secs(2),
        "approval wait took too long after cancel: {:?}",
        started_approval.elapsed()
    );
}

#[tokio::test(start_paused = true)]
async fn auto_keep_job_attempts_once_frees_slot_and_rotates_to_second_target() {
    let shared = state();
    let mut cfg = MachineConfig {
        server_url: "https://example.test".into(),
        user_email: Some("a@example.test".into()),
        device_uuid: Some("source".into()),
        ..Default::default()
    };
    save_local_setting(&mut cfg, 920_001, true).unwrap();
    save_local_setting(&mut cfg, 920_002, true).unwrap();
    let (cancel_tx, cancel_rx) = watch::channel(false);
    {
        let mut s = shared.lock();
        s.status.logged_in = true;
        s.status.ws_connected = true;
        apply_local_settings(&mut s, &cfg);
        s.active_tunnel_job_cancels
            .insert(920_001, cancel_tx.clone());
        note_auto_keep_job_started(&mut s, 920_001, now_ts());
    }

    // 仅给 1 次可重试失败；如果自动保持误走 30 次循环会触发 panic("unexpected extra attempt")。
    let backend = script(vec![Outcome::Error(ErrorCode::TraversalPunchTimeout)]);
    let write_guard = ActiveJobWriteGuard {
        auth_session_generation: Some(0),
        owner: Some(cancel_tx.clone()),
    };
    {
        let _slot = ActiveTunnelJobSlot {
            shared: shared.clone(),
            peer_device_id: 920_001,
            owner: Some(cancel_tx),
        };
        run_active_job_with_guard(
            shared.clone(),
            cancel_rx,
            920_001,
            "peer-1".into(),
            cfg.clone(),
            backend.clone(),
            ActiveTunnelJobOrigin::AutoKeep.max_attempts(),
            write_guard,
        )
        .await;
    }

    assert_eq!(
        backend
            .calls
            .lock()
            .iter()
            .filter(|call| call.starts_with("attempt:"))
            .count(),
        1
    );
    let mut s = shared.lock();
    assert!(s.active_tunnel_job_cancels.is_empty());
    let job = s
        .status
        .active_tunnel_jobs
        .iter()
        .find(|item| item.peer_device_id == 920_001)
        .unwrap();
    assert_eq!(job.state, TunnelJobState::Failed);
    assert_eq!(job.attempt, 1);
    assert_eq!(job.max_attempts, 1);
    assert_eq!(s.auto_keep_retries[&920_001].failures, 1);
    assert!(s.auto_keep_retries[&920_001].next_retry_at > now_ts());

    // 全局槽已释放且目标 1 进入退避，下一轮调度应立即轮转到第二个目标 920_002。
    assert_eq!(select_next_auto_keep_target(&mut s, now_ts()), Some(920_002));
}
