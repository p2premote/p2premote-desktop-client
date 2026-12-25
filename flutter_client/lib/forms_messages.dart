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
  // 外部客户端（按需下载 RustDeskTiny + 外置工具配置）。
  '外部客户端': 'External Clients',
  '管理工具': 'Manage tools',
  '按需安装 RustDeskTiny，或添加其他外部工具。':
      'Install RustDeskTiny on demand, or add other external tools.',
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
  '当前平台暂不支持自动下载 RustDeskTiny，请在「设置 → 外部客户端」中配置外置工具':
      'Automatic RustDeskTiny download is not supported on this platform. Configure an external tool in Settings → External Clients.',
  '对端设备尚未安装远程桌面组件，请在对端「设置 → 外部客户端」中一键安装，或使用其他外置远程工具':
      'The remote device does not have the p2pRemote Remote Desktop (RustDeskTiny) component installed yet. Install it under Settings → External Clients on the peer, or use another external tool.',
  '已启动「{name}」，地址已复制：{address}':
      'Launched "{name}". Address copied: {address}',
  '已启动「{name}」': 'Launched "{name}"',
  '「{name}」未能自动启动，地址已复制：{address}，请手动打开并粘贴':
      'Could not launch "{name}". Address copied: {address} — paste it manually.',
  'RustDesk': 'RustDesk',
  '远程桌面': 'Remote Desktop',
  'VNC 远程控制': 'VNC Viewer',
  '串流 / Moonlight': 'Streaming / Moonlight',
  'SSH / 终端': 'SSH / Terminal',
  '浏览器 / Web': 'Browser / Web',
  '通用应用': 'Application',
  // 快捷服务目录与访问控制联动双语模板。
  '快捷服务目录': 'Quick service directory',
  '在主控端可快捷使用勾选了“展示”的服务目录':
      'Services marked "Show" appear as shortcuts on connecting peers',
  '+ 添加服务': '+ Add service',
  '暂未配置快捷服务，可从常用预设快速添加：':
      'No quick services yet. Add one from a preset:',
  '+ 本机 SSH (22)': '+ Local SSH (22)',
  '+ 文件共享 SMB (445)': '+ File sharing SMB (445)',
  '本机 SSH': 'Local SSH',
  'Web 服务': 'Web service',
  'HTTPS 管理台': 'HTTPS console',
  '文件共享 SMB': 'File sharing SMB',
  'p2pRemote 桌面': 'p2pRemote Desktop',
  'UDP 服务': 'UDP service',
  '新增快捷服务': 'Add quick service',
  '服务名称': 'Service name',
  '例如：本机 SSH / 群晖 NAS': 'e.g. Local SSH / Synology NAS',
  '寻址方式': 'Target',
  '本机（虚拟 IP）': 'This device (Virtual IP)',
  '协议': 'Protocol',
  '自定义 TCP': 'Custom TCP',
  '自定义 UDP': 'Custom UDP',
  '端口': 'Port',
  '目标局域网 IPv4': 'Target LAN IPv4',
  '例如 192.168.1.50': 'e.g. 192.168.1.50',
  '用户名（可选，不存密码）': 'Username (optional, no password stored)',
  '例如 root': 'e.g. root',
  '路径（可选）': 'Path (optional)',
  '例如 /admin': 'e.g. /admin',
  '在主控端展示（目录仅同账号设备可见）':
      'Show on connecting peers (visible only to devices on this account)',
  '保存目录': 'Save directory',
  '请输入服务名称': 'Enter a service name',
  '端口必须在 1–65535 之间': 'Port must be between 1 and 65535',
  '请输入合法的目标局域网 IPv4 地址': 'Enter a valid target LAN IPv4 address',
  '请输入合法的目标局域网 IPv4 地址（例如 192.168.1.50）。':
      'Enter a valid target LAN IPv4 address (e.g. 192.168.1.50).',
  '已保存目录': 'Directory saved',
  '已保存目录并更新访问规则': 'Directory saved and access rules updated',
  '已更新访问规则': 'Access rules updated',
  '调整访问规则 — {name}': 'Adjust access rules — {name}',
  '确认应用规则': 'Confirm and apply rule',
  '本机虚拟地址 :{port}': 'Local virtual IP :{port}',
  '规则已放行': 'Allowed by rules',
  '规则已放行（{transport} {port}）': 'Allowed by rules ({transport} {port})',
  '规则已放行（转发 {ip} · {transport} {port}）':
      'Allowed by rules (Forward {ip} · {transport} {port})',
  '当前访问控制未放行本机 {transport} {port}。':
      'Current access control does not allow local {transport} {port}.',
  '当前未开放转发至 {ip}（或未放行 {transport} {port}）。':
      'Forwarding to {ip} is not enabled (or {transport} {port} is not allowed).',
  '已存在转发路由，但当前规则未放行 {ip} 的 {transport} {port}。':
      'Forwarding route exists, but current rules do not allow {transport} {port} to {ip}.',
  '新增规则：本机 · {transport} {port}': 'Add rule: This device · {transport} {port}',
  '生效范围：保存后立即生效，适用于所有对端（快捷服务目录本身仅同账号可见）':
      'Scope: Takes effect immediately for all connected peers (the directory itself is visible only to this account)',
  '新增转发规则：{target} · {transport} {port}（仅放行该主机此端口）':
      'Add forwarding rule: {target} · {transport} {port} (allows only this host and port)',
  '路由提示：新开放的转发目标需重连现有隧道后可路由到达':
      'Routing note: Reconnect active tunnels before routing to a newly exposed forwarding target',
  '继承规则提示：新增 {target} 后，还将同步继承以下已有转发 Any 规则：':
      'Inherited rules: Adding {target} will also inherit these existing forwarding Any rules:',
  '保存并放行本机 {transport} {port}': 'Save and allow local {transport} {port}',
  '放行 {target} 的 {transport} {port}': 'Allow {transport} {port} on {target}',
  '保存并放行 {transport} {port}': 'Save and allow {transport} {port}',
  '保存并放行 {ip}:{port}': 'Save and allow {ip}:{port}',
  '调整入站规则…': 'Adjust inbound rule…',
  '调整 LAN 规则…': 'Adjust LAN rule…',
  '已设为展示': 'Shown in directory',
  '已隐藏该目录项（已有访问规则仍保留）':
      'Hidden from directory (existing access rules are kept)',
  '展示': 'Show',
  '删除（已有访问规则仍保留）': 'Delete (existing access rules are kept)',
  '已删除目录项（已有访问规则仍保留）':
      'Removed from directory (existing access rules are kept)',
  '转发 Any': 'Forwarding Any',
  '访问控制策略已变更，新增主机将同时受转发 Any 规则覆盖，已刷新最新规则预览，请核对后重新确认。':
      'Access policy changed: adding this host will also match existing forwarding Any rules. The preview has been refreshed; please review and confirm again.',
  // 访问控制脏草稿保护。
  '访问控制有未保存的修改': 'Unsaved access control changes',
  '当前访问控制页存在未保存的草稿。继续前往会联动修改访问控制规则的页面前，请先保存或放弃当前修改，以免后续保存覆盖已生效放行。':
      'Access control has unsaved changes. Save or discard them before opening a page that updates access rules so later saves do not overwrite newly allowed rules.',
  '先保存': 'Save first',
  // 防火墙放行与登录会话吊销分离状态提示。
  '已保存，记录刷新失败': 'Saved, but failed to refresh block records',
  '重试刷新': 'Retry refresh',
  '已退出登录，但设备列表刷新失败': 'Signed out, but failed to refresh the session list',
  '刷新登录设备列表失败，请重试': 'Failed to refresh the session list. Please retry.',
  '退出登录失败，请重试': 'Failed to sign out. Please try again.',
};