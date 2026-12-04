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

bool mobileTunnelActive(Map? tunnel) => const {
      'requesting_vpn',
      'preparing',
      'exchanging',
      'punching',
      'connecting',
      'waiting_approval',
      'connected',
      'degraded',
    }.contains(tunnel?['state']);

String desktopJobStateLabel(Map job) => switch (job['state']) {
      'running' => '正在连接',
      'waiting' => '等待重试',
      'failed' => '连接失败',
      'cancelled' => '已取消',
      _ => '正在确认连接',
    };

String mobileTunnelStateLabel(Map tunnel) => switch (tunnel['state']) {
      'requesting_vpn' => '等待 VPN 授权',
      'preparing' => '准备连接',
      'exchanging' => '交换连接参数',
      'punching' => '正在打洞',
      'connecting' => '正在握手',
      'waiting_approval' => '等待允许',
      'connected' => tunnel['health_ready'] == true ? '已连接' : '正在确认连接',
      'degraded' => '网络异常，正在恢复',
      'failed' => '连接失败',
      'stopped' => '已断开',
      'aborted' => '已取消',
      _ => '未连接',
    };
