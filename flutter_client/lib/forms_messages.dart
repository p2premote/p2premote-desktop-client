// Track B（设置、表单、日志与远程协助）新增的英文翻译映射，避免并行修改 localization.dart 冲突。
const formsEnglish = <String, String>{
  // 隧道选项：连接偏好与绕过虚拟网卡（明确生效范围与重连要求）。
  '配置本机的隧道连接偏好与直连网卡策略。':
      "Configure this device's tunnel preferences and direct-routing adapter behavior.",
  '优先尝试 IPv6，失败后自动回退 IPv4；连接较慢时可尝试关闭。仅由本机发起连接时生效。':
      'Try IPv6 before IPv4; turn off if connecting is slow. Applies when this device initiates a tunnel.',
  'UDP 受限或不稳定时可尝试开启，失败后自动回退 UDP。仅由本机发起连接时生效。':
      'Enable when UDP is restricted or unstable; falls back to UDP on failure. Applies when this device initiates a tunnel.',
  '绕过虚拟网卡': 'Bypass virtual network adapters',
  '忽略 Clash 等代理软件的 TUN 虚拟网卡，强制直连与打洞流量从物理网卡发出。仅对当前设备生效，主动端与被动端哪台开启了代理，就需在哪台设备上开启。':
      'Ignore virtual TUN adapters from proxy tools such as Clash and route direct traffic through a physical adapter. Applies to this device only—enable it on whichever device (local or remote) runs a proxy TUN.',
  '修改后自动保存。已建立的隧道需断开重连后才会按新设置生效。':
      'Saved automatically. Reconnect any existing tunnel for changes to take effect.',
  '允许访问的局域网网段或主机': 'Allowed LAN subnets or hosts',
  // 远程控制工具（按需下载 RustDeskTiny + 外置工具配置）。
  '远程控制工具': 'Remote Control Tools',
  '管理工具': 'Manage tools',
  '支持按需下载官方 RustDeskTiny，也可自由配置已安装的其他远程桌面或终端工具。配置保存在用户目录 external_tools.json 中。':
      'Download official RustDeskTiny on demand or configure any external remote desktop/terminal tool in external_tools.json.',
  '内置远程桌面组件（RustDeskTiny）': 'Built-in Remote Desktop Component (RustDeskTiny)',
  '当前平台暂不支持自动下载 RustDeskTiny':
      'Automatic RustDeskTiny download is not supported on this platform',
  '正在下载：{downloaded} / {total}': 'Downloading: {downloaded} / {total}',
  '正在校验 SHA-256 完整性…': 'Verifying SHA-256 checksum…',
  '正在静默安装并注册服务…': 'Installing and registering service…',
  '正在卸载组件…': 'Uninstalling component…',
  '已安装 {version} · 被控服务运行中（已同步至外置工具列表）':
      'Installed {version} · Host service running (synced to external tools)',
  '已安装 {version}（已同步至外置工具列表）':
      'Installed {version} (synced to external tools)',
  '未安装（按需下载约 {size}，安装后自动落入下方工具列表）':
      'Not installed (~{size} on-demand download; auto-added to tools list after install)',
  '下载并安装': 'Download & Install',
  '更新': 'Update',
  '卸载': 'Uninstall',
  '卸载远程桌面组件': 'Uninstall Remote Desktop Component',
  '卸载 RustDeskTiny 后将停止其被控服务并从外置工具列表中移除托管项，不影响隧道与你手动添加的其他工具。确认卸载？':
      'Uninstalling RustDeskTiny stops its host service and removes its managed entry without affecting tunnels or your custom tools. Continue?',
  '打开 macOS 屏幕录制与辅助功能授权':
      'Open macOS Screen Recording & Accessibility Settings',
  '外置工具列表': 'External Tools',
  '配置目录': 'Config Folder',
  '从预设添加': 'Add from Preset',
  '从预设添加工具': 'Add Tool from Preset',
  '添加工具': 'Add Tool',
  '添加外置工具': 'Add External Tool',
  '编辑外置工具': 'Edit External Tool',
  '删除外置工具': 'Delete External Tool',
  '确认从配置中移除「{name}」？此操作不会卸载程序本身。':
      'Remove "{name}" from your configuration? The application itself will not be uninstalled.',
  '尚未配置外置工具。安装 RustDeskTiny 后会自动加入此列表，或点击上方「添加工具」接入 RustDesk / VNC / Moonlight / SSH 等已有软件。':
      'No external tools configured yet. Installing RustDeskTiny adds it automatically, or click "Add Tool" to wire RustDesk, VNC, Moonlight, SSH, etc.',
  '未自动检测到安装路径，添加后可手动选择':
      'Install path not detected automatically; you can browse after adding',
  '托管': 'Managed',
  '路径不存在': 'Path missing',
  '上移': 'Move up',
  '下移': 'Move down',
  '编辑': 'Edit',
  '工具名称': 'Tool Name',
  '例如：RustDesk / TigerVNC / SSH': 'e.g. RustDesk / TigerVNC / SSH',
  '程序路径': 'Executable Path',
  '可执行文件或 .app 路径': 'Path to executable or .app bundle',
  '浏览…': 'Browse…',
  '自动提取图标': 'Extract Icon',
  '选择图片…': 'Choose Image…',
  '预设图标': 'Preset Icon',
  '默认端口（可选）': 'Default Port (optional)',
  '启动参数模板（每行一个参数，可留空）': 'Arguments Template (one per line, optional)',
  '可用占位符：{ip} {port} {address} {rdp_port} {device_name}':
      'Placeholders: {ip} {port} {address} {rdp_port} {device_name}',
  '命令预览': 'Command Preview',
  '启动时自动复制连接地址': 'Copy connection address on launch',
  '适用目标系统（全不选表示所有系统均显示）':
      'Target OS filter (leave all unchecked to show for every OS)',
  '工具名称不能为空': 'Tool name is required',
  '程序路径不能为空': 'Executable path is required',
  '端口必须为 1–65535 的整数': 'Port must be an integer between 1 and 65535',
  '下载远程桌面组件': 'Download Remote Desktop Component',
  '本机尚未安装 p2pRemote 远程桌面组件（RustDeskTiny，约 {size}）。下载校验并安装后会自动加入外置工具列表并继续连接。':
      'RustDeskTiny (~{size}) is not installed on this device yet. Download and install it now to register it in your external tools and continue connecting.',
  '取消下载': 'Cancel Download',
  '重试下载': 'Retry Download',
  '下载并启动': 'Download & Launch',
  '首次使用需按需下载': 'On-demand download on first use',
  '请在外置工具中配置': 'Configure in External Tools',
  '当前平台暂不支持自动下载 RustDeskTiny，请在「设置 → 远程控制工具」中配置外置工具':
      'Automatic RustDeskTiny download is not supported on this platform. Configure an external tool in Settings → Remote Control Tools.',
  '对端设备尚未安装远程桌面组件，请在对端「设置 → 远程控制工具」中一键安装，或使用其他外置远程工具':
      'The remote device does not have the p2pRemote Remote Desktop (RustDeskTiny) component installed yet. Install it under Settings → Remote Control Tools on the peer, or use another external tool.',
  '已启动「{name}」，地址已复制：{address}':
      'Launched "{name}". Address copied: {address}',
  '已启动「{name}」': 'Launched "{name}"',
  '「{name}」未能自动启动，地址已复制：{address}，请手动打开并粘贴':
      'Could not launch "{name}". Address copied: {address} — paste it manually.',
  'p2pRemote 桌面': 'p2pRemote Desktop',
  '远程桌面': 'Remote Desktop',
  'VNC 远程控制': 'VNC Viewer',
  '串流 / Moonlight': 'Streaming / Moonlight',
  'SSH / 终端': 'SSH / Terminal',
  '浏览器 / Web': 'Browser / Web',
  '通用应用': 'Application',
};