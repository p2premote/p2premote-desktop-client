bool desktopSessionReady(Map session) =>
    session['approval_pending'] != true &&
    session['health_state'] != 'degraded' &&
    (session['is_active'] != true || session['latency_ms'] != null);

bool showNetworkHelp(Map? job) =>
    job != null &&
    ['running', 'waiting', 'failed'].contains(job['state']) &&
    (job['network_help_available'] == true ||
        (job['state'] == 'failed' &&
            job['symmetric_nat_help_recommended'] == true &&
            job['tcp_retry_recommended'] != true));

String desktopJobStateLabel(Map job) => switch (job['state']) {
      'running' => '正在连接',
      'waiting' => '等待重试',
      'failed' => '连接失败',
      'cancelled' => '已取消',
      _ => '正在确认连接',
    };
