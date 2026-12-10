// Track B（设置、表单、日志与远程协助）新增的英文翻译映射，避免并行修改 localization.dart 冲突。
const formsEnglish = <String, String>{
  // 隧道选项：绕过虚拟网卡（与主线 NetworkSettings.vue / zh-CN.ts / en.ts 对齐）。
  '绕过虚拟网卡': 'Bypass virtual network adapters',
  '忽略 Clash 等代理软件的 TUN 虚拟网卡，强制直连流量从物理网卡发出。':
      'Ignore virtual TUN adapters from proxy tools such as Clash and route direct traffic through a physical adapter.',
};