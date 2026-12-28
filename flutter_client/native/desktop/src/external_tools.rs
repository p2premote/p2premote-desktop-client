//! 外置远程控制工具配置、图标管理、预设探测与用户态启动器。
//!
//! 权限边界：
//! - 本模块运行在桌面 GUI 用户态进程内（p2premote_flutter 动态库），绝不经由特权后台服务拉起任意程序；
//! - RustDeskTiny 按需安装成功后会自动以 `id = "rustdesk-tiny", managed = true` 同步写入 `external_tools.json`，
//!   与用户自定义外置工具共享同一套展示磁贴与启动链路。

use p2premote_core::control::{send_command, Data};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub const MANAGED_RUSTDESK_TINY_ID: &str = "rustdesk-tiny";

#[cfg(windows)]
use std::os::windows::process::CommandExt;
#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(default)]
pub struct ToolIcon {
    /// "preset" | "file" | "auto"
    #[serde(rename = "type")]
    pub kind: String,
    /// 预设图标名（如 "rustdesk-tiny" / "desktop" / "vnc" / "terminal"）或本地图片绝对路径。
    pub value: String,
}

impl Default for ToolIcon {
    fn default() -> Self {
        Self {
            kind: "preset".to_string(),
            value: "desktop".to_string(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(default)]
pub struct ExternalTool {
    pub id: String,
    pub managed: bool,
    pub enabled: bool,
    pub order: i32,
    pub name: String,
    pub executable_path: String,
    pub default_port: Option<u16>,
    pub args_template: Vec<String>,
    pub icon: ToolIcon,
    pub copy_address_on_launch: bool,
    pub target_platforms: Vec<String>,
    /// 适用的快捷服务协议列表（如 ["ssh"]、["vnc"]）；为空表示通用/远程桌面工具。
    #[serde(default)]
    pub protocols: Vec<String>,
    pub working_dir: Option<String>,
    /// 运行时探测字段（不落盘）：标记当前主机的 executable_path 是否存在。
    #[serde(skip_deserializing)]
    pub executable_exists: bool,
}

impl Default for ExternalTool {
    fn default() -> Self {
        Self {
            id: String::new(),
            managed: false,
            enabled: true,
            order: 0,
            name: String::new(),
            executable_path: String::new(),
            default_port: None,
            args_template: Vec::new(),
            icon: ToolIcon::default(),
            copy_address_on_launch: true,
            target_platforms: Vec::new(),
            protocols: Vec::new(),
            working_dir: None,
            executable_exists: false,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct ExternalToolsConfig {
    pub version: u32,
    pub tools: Vec<ExternalTool>,
}

impl Default for ExternalToolsConfig {
    fn default() -> Self {
        Self {
            version: 1,
            tools: Vec::new(),
        }
    }
}

/// 返回用户级 external_tools.json 路径（支持环境变量 P2PREMOTE_EXTERNAL_TOOLS_FILE 覆盖）。
pub fn config_file_path() -> PathBuf {
    if let Ok(custom) = std::env::var("P2PREMOTE_EXTERNAL_TOOLS_FILE") {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            return PathBuf::from(trimmed);
        }
    }
    config_dir().join("external_tools.json")
}

pub fn config_dir() -> PathBuf {
    #[cfg(windows)]
    {
        let base = std::env::var_os("APPDATA")
            .map(PathBuf::from)
            .unwrap_or_else(|| std::env::temp_dir());
        base.join("p2pRemote")
    }
    #[cfg(target_os = "macos")]
    {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(std::env::temp_dir);
        home.join("Library")
            .join("Application Support")
            .join("p2pRemote")
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if let Some(xdg) = std::env::var_os("XDG_CONFIG_HOME") {
            let path = PathBuf::from(xdg);
            if !path.as_os_str().is_empty() {
                return path.join("p2pRemote");
            }
        }
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(std::env::temp_dir);
        home.join(".config").join("p2pRemote")
    }
}

pub fn icons_dir() -> PathBuf {
    config_file_path()
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(config_dir)
        .join("tool_icons")
}

/// 将检测到的 RustDeskTiny 路径规范化为适合桌面启动器的路径（macOS 归一为 .app bundle）。
pub fn normalized_rustdesk_tiny_launch_path(raw: &Path) -> String {
    #[cfg(target_os = "macos")]
    {
        let text = raw.to_string_lossy();
        if let Some(idx) = text.find(".app/") {
            return text[..idx + 4].to_string();
        }
    }
    raw.to_string_lossy().into_owned()
}

fn check_executable_exists(executable_path: &str) -> bool {
    let trimmed = executable_path.trim();
    if trimmed.is_empty() {
        return false;
    }
    let path = Path::new(trimmed);
    if path.exists() {
        return true;
    }
    // 支持 PATH 中的短命令名（如 mstsc.exe / wt.exe / vncviewer / ssh）。
    if !trimmed.contains('/') && !trimmed.contains('\\') {
        if let Some(paths) = std::env::var_os("PATH") {
            for dir in std::env::split_paths(&paths) {
                let candidate = dir.join(trimmed);
                if candidate.is_file() {
                    return true;
                }
                #[cfg(windows)]
                if !trimmed.to_ascii_lowercase().ends_with(".exe") {
                    if dir.join(format!("{trimmed}.exe")).is_file() {
                        return true;
                    }
                }
            }
        }
    }
    false
}

/// 从指定路径严格读取 external_tools.json：
/// 仅在文件确实不存在（首次运行）时返回默认空配置；权限错误、路径异常或 JSON 损坏一律返回明确错误。
fn read_config_from_path(path: &Path) -> Result<ExternalToolsConfig, String> {
    match std::fs::read_to_string(path) {
        Ok(raw) => serde_json::from_str::<ExternalToolsConfig>(&raw)
            .map_err(|e| format!("解析 external_tools.json 失败（{}）：{e}", path.display())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(ExternalToolsConfig::default()),
        Err(e) => Err(format!(
            "读取外置工具配置失败（{}）：{e}",
            path.display()
        )),
    }
}

/// 仅读取 external_tools.json，不执行托管项同步，也不触发任何写盘（适合高频轮询与工具启动）。
pub fn load_config() -> Result<ExternalToolsConfig, String> {
    let mut cfg = read_config_from_path(&config_file_path())?;
    cfg.tools.sort_by_key(|t| t.order);
    for tool in &mut cfg.tools {
        tool.executable_exists = check_executable_exists(&tool.executable_path);
    }
    Ok(cfg)
}

/// 读取 external_tools.json，并显式把本机已安装的 RustDeskTiny 同步为 managed 条目。
pub fn load_and_sync(explicit_rustdesk_path: Option<&str>) -> Result<ExternalToolsConfig, String> {
    let path = config_file_path();
    let mut cfg = read_config_from_path(&path)?;

    let detected_tiny = explicit_rustdesk_path
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| normalized_rustdesk_tiny_launch_path(Path::new(s)))
        .or_else(|| {
            p2premote_core::device::rustdesk_tiny_executable_path()
                .map(|p| normalized_rustdesk_tiny_launch_path(&p))
        });

    let mut mutated = false;
    if let Some(tiny_path) = detected_tiny {
        if let Some(existing) = cfg
            .tools
            .iter_mut()
            .find(|t| t.id == MANAGED_RUSTDESK_TINY_ID)
        {
            if existing.managed {
                if existing.executable_path != tiny_path {
                    existing.executable_path = tiny_path;
                    mutated = true;
                }
                if existing.default_port == Some(21121) {
                    existing.default_port = Some(21118);
                    mutated = true;
                }
                if existing.protocols.is_empty() {
                    existing.protocols = vec!["rustdesk".to_string()];
                    mutated = true;
                }
            }
        } else {
            for tool in &mut cfg.tools {
                tool.order += 1;
            }
            cfg.tools.insert(
                0,
                ExternalTool {
                    id: MANAGED_RUSTDESK_TINY_ID.to_string(),
                    managed: true,
                    enabled: true,
                    order: 0,
                    name: "RustDesk".to_string(),
                    executable_path: tiny_path,
                    default_port: Some(21118),
                    args_template: vec!["--connect".to_string(), "{ip}:{port}".to_string()],
                    icon: ToolIcon {
                        kind: "preset".to_string(),
                        value: "rustdesk-tiny".to_string(),
                    },
                    copy_address_on_launch: true,
                    target_platforms: Vec::new(),
                    protocols: vec!["rustdesk".to_string()],
                    working_dir: None,
                    executable_exists: true,
                },
            );
            mutated = true;
        }
    } else {
        let before = cfg.tools.len();
        cfg.tools
            .retain(|t| !(t.id == MANAGED_RUSTDESK_TINY_ID && t.managed));
        if cfg.tools.len() != before {
            mutated = true;
        }
    }

    cfg.tools.sort_by_key(|t| t.order);
    if mutated {
        persist_config_to_path(&path, &cfg)?;
    }

    for tool in &mut cfg.tools {
        tool.executable_exists = check_executable_exists(&tool.executable_path);
    }
    Ok(cfg)
}

fn persist_config(cfg: &ExternalToolsConfig) -> Result<(), String> {
    persist_config_to_path(&config_file_path(), cfg)
}

/// 原子替换写入 external_tools.json（Windows 使用 MoveFileExW 覆盖写入，非 Windows 直接 rename，
/// 绝不提前删除旧文件），确保替换失败时原配置文件完整保留。
fn persist_config_to_path(path: &Path, cfg: &ExternalToolsConfig) -> Result<(), String> {
    p2premote_core::config::atomic_write_json(path, cfg)
        .map_err(|e| format!("保存 external_tools.json 失败：{e}"))
}

/// 校验并保存用户编辑的外置工具列表。
pub fn save_tools(mut tools: Vec<ExternalTool>) -> Result<ExternalToolsConfig, String> {
    let mut seen_ids = std::collections::HashSet::new();
    for (index, tool) in tools.iter_mut().enumerate() {
        tool.name = tool.name.trim().to_string();
        tool.executable_path = tool.executable_path.trim().to_string();
        if tool.name.is_empty() {
            return Err("工具名称不能为空".to_string());
        }
        if tool.name.chars().count() > 40 {
            return Err("工具名称不能超过 40 个字符".to_string());
        }
        if tool.executable_path.is_empty() {
            return Err(format!("工具「{}」的程序路径不能为空", tool.name));
        }
        if tool.id.trim().is_empty() {
            tool.id = format!("tool-{}", uuid::Uuid::new_v4().simple());
        }
        if !seen_ids.insert(tool.id.clone()) {
            tool.id = format!("{}-{}", tool.id, index);
            seen_ids.insert(tool.id.clone());
        }
        tool.order = index as i32;
        if let Some(port) = tool.default_port {
            if port == 0 {
                tool.default_port = None;
            }
        }
        tool.protocols = normalize_tool_protocols(&tool.protocols);
        tool.executable_exists = check_executable_exists(&tool.executable_path);
    }

    let cfg = ExternalToolsConfig { version: 1, tools };
    persist_config(&cfg)?;
    cleanup_orphan_icons(&cfg);
    Ok(cfg)
}

fn normalize_tool_protocols(raw: &[String]) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    let mut clean = Vec::new();
    for item in raw {
        let p = item.trim().to_ascii_lowercase();
        if matches!(
            p.as_str(),
            "ssh" | "http" | "https" | "rdp" | "vnc" | "smb" | "rustdesk" | "tcp" | "udp"
        ) && seen.insert(p.clone())
        {
            clean.push(p);
        }
    }
    clean
}

fn cleanup_orphan_icons(cfg: &ExternalToolsConfig) {
    let dir = icons_dir();
    let Ok(entries) = std::fs::read_dir(&dir) else {
        return;
    };
    let active_paths: std::collections::HashSet<PathBuf> = cfg
        .tools
        .iter()
        .filter(|t| matches!(t.icon.kind.as_str(), "file" | "auto") && !t.icon.value.is_empty())
        .map(|t| PathBuf::from(&t.icon.value))
        .collect();
    for entry in entries.flatten() {
        let p = entry.path();
        if p.is_file() && !active_paths.contains(&p) {
            let _ = std::fs::remove_file(p);
        }
    }
}

fn sanitize_id(id: &str) -> String {
    let cleaned: String = id
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    if cleaned.is_empty() {
        "tool".to_string()
    } else {
        cleaned
    }
}

/// 将用户选择的本地图标文件拷贝到 tool_icons/ 目录并返回缓存绝对路径。
pub fn import_tool_icon(tool_id: &str, source_path: &str) -> Result<String, String> {
    let src = Path::new(source_path.trim());
    if !src.is_file() {
        return Err("所选图标文件不存在".to_string());
    }
    let ext = src
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .unwrap_or_default();
    if !matches!(ext.as_str(), "png" | "jpg" | "jpeg" | "webp" | "svg" | "ico") {
        return Err("仅支持 PNG、JPG、WEBP、SVG 或 ICO 图标文件".to_string());
    }
    let dir = icons_dir();
    std::fs::create_dir_all(&dir).map_err(|e| format!("创建图标目录失败：{e}"))?;
    let dst = dir.join(format!("{}.{ext}", sanitize_id(tool_id)));
    std::fs::copy(src, &dst).map_err(|e| format!("复制图标文件失败：{e}"))?;
    Ok(dst.to_string_lossy().into_owned())
}

/// 尝试从可执行文件 / .app / .desktop 提取图标并缓存为 PNG/SVG；提取失败返回 None。
pub fn extract_tool_icon(tool_id: &str, executable_path: &str) -> Option<String> {
    let trimmed = executable_path.trim();
    if trimmed.is_empty() {
        return None;
    }
    let dir = icons_dir();
    std::fs::create_dir_all(&dir).ok()?;
    #[cfg(any(windows, target_os = "macos"))]
    let out_png = dir.join(format!("{}.png", sanitize_id(tool_id)));

    #[cfg(windows)]
    {
        if !Path::new(trimmed).is_file() {
            return None;
        }
        let script = r#"
param([string]$src, [string]$dst)
Add-Type -AssemblyName System.Drawing
$icon = [System.Drawing.Icon]::ExtractAssociatedIcon($src)
if ($null -eq $icon) { exit 1 }
$bmp = $icon.ToBitmap()
$bmp.Save($dst, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
$icon.Dispose()
"#;
        let tmp_script = dir.join(format!(".extract-{}.ps1", sanitize_id(tool_id)));
        std::fs::write(&tmp_script, script).ok()?;
        let status = Command::new("powershell")
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(&tmp_script)
            .arg(trimmed)
            .arg(&out_png)
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .ok();
        let _ = std::fs::remove_file(&tmp_script);
        if status.is_some_and(|s| s.success()) && out_png.is_file() {
            return Some(out_png.to_string_lossy().into_owned());
        }
        None
    }

    #[cfg(target_os = "macos")]
    {
        let app_path = if trimmed.ends_with(".app") {
            PathBuf::from(trimmed)
        } else if let Some(idx) = trimmed.find(".app/") {
            PathBuf::from(&trimmed[..idx + 4])
        } else {
            return None;
        };
        let plist = app_path.join("Contents/Info.plist");
        let output = Command::new("/usr/bin/defaults")
            .args(["read"])
            .arg(&plist)
            .arg("CFBundleIconFile")
            .output()
            .ok()?;
        let mut icon_name = String::from_utf8_lossy(&output.stdout).trim().to_string();
        if icon_name.is_empty() {
            return None;
        }
        if !icon_name.ends_with(".icns") {
            icon_name.push_str(".icns");
        }
        let icns = app_path.join("Contents/Resources").join(icon_name);
        if !icns.is_file() {
            return None;
        }
        let status = Command::new("/usr/bin/sips")
            .args(["-s", "format", "png", "-z", "64", "64"])
            .arg(&icns)
            .arg("--out")
            .arg(&out_png)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .ok()?;
        if status.success() && out_png.is_file() {
            return Some(out_png.to_string_lossy().into_owned());
        }
        None
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let base = Path::new(trimmed).file_name()?.to_str()?;
        let search_dirs = [
            PathBuf::from("/usr/share/applications"),
            std::env::var_os("HOME")
                .map(PathBuf::from)
                .unwrap_or_default()
                .join(".local/share/applications"),
        ];
        for app_dir in search_dirs {
            let Ok(entries) = std::fs::read_dir(app_dir) else {
                continue;
            };
            for entry in entries.flatten() {
                let p = entry.path();
                if p.extension().and_then(|e| e.to_str()) != Some("desktop") {
                    continue;
                }
                let Ok(content) = std::fs::read_to_string(&p) else {
                    continue;
                };
                let mut exec_match = false;
                let mut icon_val = None;
                for line in content.lines() {
                    if let Some(v) = line.strip_prefix("Exec=") {
                        if v.contains(base) {
                            exec_match = true;
                        }
                    } else if let Some(v) = line.strip_prefix("Icon=") {
                        icon_val = Some(v.trim().to_string());
                    }
                }
                if exec_match {
                    if let Some(icon_name) = icon_val {
                        let direct = Path::new(&icon_name);
                        if direct.is_file() {
                            return import_tool_icon(tool_id, &icon_name).ok();
                        }
                        for candidate in [
                            format!("/usr/share/icons/hicolor/256x256/apps/{icon_name}.png"),
                            format!("/usr/share/icons/hicolor/128x128/apps/{icon_name}.png"),
                            format!("/usr/share/icons/hicolor/64x64/apps/{icon_name}.png"),
                            format!("/usr/share/icons/hicolor/scalable/apps/{icon_name}.svg"),
                            format!("/usr/share/pixmaps/{icon_name}.png"),
                            format!("/usr/share/pixmaps/{icon_name}.svg"),
                        ] {
                            if Path::new(&candidate).is_file() {
                                return import_tool_icon(tool_id, &candidate).ok();
                            }
                        }
                    }
                }
            }
        }
        None
    }
}

/// 打开系统原生文件选择对话框（mode: "executable" | "icon"）。
pub fn pick_file(mode: &str) -> Result<Option<String>, String> {
    #[cfg(windows)]
    {
        let filter = if mode == "icon" {
            "图标图片 (*.png;*.jpg;*.jpeg;*.svg;*.ico)|*.png;*.jpg;*.jpeg;*.svg;*.ico|所有文件 (*.*)|*.*"
        } else {
            "可执行程序 (*.exe;*.bat;*.cmd)|*.exe;*.bat;*.cmd|所有文件 (*.*)|*.*"
        };
        let script = format!(
            "Add-Type -AssemblyName System.Windows.Forms; \
             $d = New-Object System.Windows.Forms.OpenFileDialog; \
             $d.Filter = '{filter}'; \
             if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {{ [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); Write-Output $d.FileName }}"
        );
        let output = Command::new("powershell")
            .args(["-NoProfile", "-STA", "-Command", &script])
            .creation_flags(CREATE_NO_WINDOW)
            .output()
            .map_err(|e| format!("无法打开文件选择框：{e}"))?;
        let selected = String::from_utf8_lossy(&output.stdout).trim().to_string();
        if selected.is_empty() {
            Ok(None)
        } else {
            Ok(Some(selected))
        }
    }

    #[cfg(target_os = "macos")]
    {
        let prompt = if mode == "icon" {
            "选择工具图标"
        } else {
            "选择远程控制程序"
        };
        let script = format!("POSIX path of (choose file with prompt \"{prompt}\")");
        let output = Command::new("/usr/bin/osascript")
            .args(["-e", &script])
            .output()
            .map_err(|e| format!("无法打开文件选择框：{e}"))?;
        if !output.status.success() {
            return Ok(None);
        }
        let selected = String::from_utf8_lossy(&output.stdout)
            .trim()
            .trim_end_matches('/')
            .to_string();
        if selected.is_empty() {
            Ok(None)
        } else {
            Ok(Some(selected))
        }
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let title = if mode == "icon" {
            "选择工具图标"
        } else {
            "选择远程控制程序"
        };
        if let Ok(output) = Command::new("zenity")
            .args(["--file-selection", "--title", title])
            .output()
        {
            if output.status.success() {
                let selected = String::from_utf8_lossy(&output.stdout).trim().to_string();
                return Ok(if selected.is_empty() {
                    None
                } else {
                    Some(selected)
                });
            }
            return Ok(None);
        }
        if let Ok(output) = Command::new("kdialog")
            .args(["--getopenfilename", ".", "--title", title])
            .output()
        {
            if output.status.success() {
                let selected = String::from_utf8_lossy(&output.stdout).trim().to_string();
                return Ok(if selected.is_empty() {
                    None
                } else {
                    Some(selected)
                });
            }
            return Ok(None);
        }
        Err("当前系统未安装 zenity/kdialog，请直接输入或粘贴文件路径".to_string())
    }
}

/// 在系统文件管理器中打开 external_tools.json 所在目录。
pub fn open_config_folder() -> Result<(), String> {
    let dir = config_file_path()
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(config_dir);
    std::fs::create_dir_all(&dir).map_err(|e| format!("创建配置目录失败：{e}"))?;
    #[cfg(windows)]
    {
        Command::new("explorer")
            .arg(&dir)
            .spawn()
            .map_err(|e| format!("无法打开目录：{e}"))?;
    }
    #[cfg(target_os = "macos")]
    {
        Command::new("/usr/bin/open")
            .arg(&dir)
            .spawn()
            .map_err(|e| format!("无法打开目录：{e}"))?;
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        Command::new("xdg-open")
            .arg(&dir)
            .spawn()
            .map_err(|e| format!("无法打开目录：{e}"))?;
    }
    Ok(())
}

/// 按实际命中的 SSH 可执行文件生成参数模板，区分终端包装器与直接 ssh 客户端。
pub fn default_ssh_preset_args(executable_path: &str) -> Vec<String> {
    let lower = executable_path.trim().to_ascii_lowercase();
    if lower.ends_with("ssh.exe") || lower.ends_with("/ssh") || lower == "ssh" {
        vec![
            "-p".to_string(),
            "{port}".to_string(),
            "{user_host}".to_string(),
        ]
    } else if lower.ends_with("terminal.app") {
        Vec::new()
    } else if lower.ends_with("wt.exe") || lower == "wt" {
        vec![
            "ssh".to_string(),
            "-p".to_string(),
            "{port}".to_string(),
            "{user_host}".to_string(),
        ]
    } else if cfg!(windows) {
        vec![
            "ssh".to_string(),
            "-p".to_string(),
            "{port}".to_string(),
            "{user_host}".to_string(),
        ]
    } else {
        vec![
            "-e".to_string(),
            "ssh".to_string(),
            "-p".to_string(),
            "{port}".to_string(),
            "{user_host}".to_string(),
        ]
    }
}

/// 探测当前主机上常见第三方远程工具的预设列表（含自动扫描路径）。
pub fn detect_presets() -> Vec<ExternalTool> {
    let first_existing = |candidates: &[&str]| -> String {
        candidates
            .iter()
            .find(|c| check_executable_exists(c))
            .copied()
            .unwrap_or("")
            .to_string()
    };

    #[cfg(windows)]
    let (rustdesk_candidates, vnc_candidates, moonlight_candidates, ssh_candidates) = (
        &[
            r"C:\Program Files\RustDesk\rustdesk.exe",
            r"C:\Program Files (x86)\RustDesk\rustdesk.exe",
        ][..],
        &[
            r"C:\Program Files\RealVNC\VNC Viewer\vncviewer.exe",
            r"C:\Program Files\TigerVNC\vncviewer.exe",
            "vncviewer.exe",
        ][..],
        &[
            r"C:\Program Files\Moonlight Game Streaming\Moonlight.exe",
            r"C:\Program Files\Moonlight Game Streaming Project\Moonlight.exe",
        ][..],
        &["wt.exe", r"C:\Windows\System32\OpenSSH\ssh.exe"][..],
    );

    #[cfg(target_os = "macos")]
    let (rustdesk_candidates, vnc_candidates, moonlight_candidates, ssh_candidates) = (
        &["/Applications/RustDesk.app"][..],
        &[
            "/Applications/VNC Viewer.app",
            "/Applications/TigerVNC Viewer.app",
            "/System/Library/CoreServices/Applications/Screen Sharing.app",
        ][..],
        &["/Applications/Moonlight.app"][..],
        &["/System/Applications/Utilities/Terminal.app"][..],
    );

    #[cfg(all(unix, not(target_os = "macos")))]
    let (rustdesk_candidates, vnc_candidates, moonlight_candidates, ssh_candidates) = (
        &["/usr/bin/rustdesk", "rustdesk"][..],
        &["/usr/bin/vncviewer", "vncviewer", "/usr/bin/remmina"][..],
        &["/usr/bin/moonlight", "moonlight"][..],
        &["/usr/bin/x-terminal-emulator", "/usr/bin/gnome-terminal", "xterm"][..],
    );

    let ssh_executable = first_existing(ssh_candidates);
    let ssh_args = default_ssh_preset_args(&ssh_executable);

    let mut presets = vec![
        ExternalTool {
            id: "rustdesk-official".to_string(),
            name: "RustDesk".to_string(),
            executable_path: first_existing(rustdesk_candidates),
            default_port: Some(21118),
            args_template: vec!["--connect".to_string(), "{ip}:{port}".to_string()],
            icon: ToolIcon {
                kind: "preset".to_string(),
                value: "desktop".to_string(),
            },
            copy_address_on_launch: true,
            protocols: vec!["rustdesk".to_string()],
            ..Default::default()
        },
        ExternalTool {
            id: "vnc-viewer".to_string(),
            name: "VNC Viewer".to_string(),
            executable_path: first_existing(vnc_candidates),
            default_port: Some(5900),
            args_template: vec!["{ip}:{port}".to_string()],
            icon: ToolIcon {
                kind: "preset".to_string(),
                value: "vnc".to_string(),
            },
            copy_address_on_launch: true,
            protocols: vec!["vnc".to_string()],
            ..Default::default()
        },
        ExternalTool {
            id: "moonlight".to_string(),
            name: "Moonlight".to_string(),
            executable_path: first_existing(moonlight_candidates),
            default_port: Some(47984),
            args_template: Vec::new(),
            icon: ToolIcon {
                kind: "preset".to_string(),
                value: "moonlight".to_string(),
            },
            copy_address_on_launch: true,
            ..Default::default()
        },
        ExternalTool {
            id: "ssh-terminal".to_string(),
            name: "SSH 终端".to_string(),
            executable_path: ssh_executable,
            default_port: Some(22),
            args_template: ssh_args,
            icon: ToolIcon {
                kind: "preset".to_string(),
                value: "terminal".to_string(),
            },
            copy_address_on_launch: true,
            protocols: vec!["ssh".to_string()],
            ..Default::default()
        },
    ];
    for p in &mut presets {
        p.executable_exists = check_executable_exists(&p.executable_path);
    }
    presets
}

/// 纯 argv 占位符替换（绝不经由 shell 拼接）。
pub fn resolve_launch_args(
    args_template: &[String],
    ip: &str,
    port: Option<u16>,
    rdp_port: Option<u16>,
    device_name: &str,
    username: &str,
) -> (Vec<String>, String) {
    let port_str = port.map(|p| p.to_string()).unwrap_or_default();
    let address = match port {
        Some(p) if p > 0 => format!("{ip}:{p}"),
        _ => ip.to_string(),
    };
    let rdp_port_str = rdp_port.unwrap_or(3389).to_string();
    let clean_user = username.trim();
    let user_host = if clean_user.is_empty() {
        ip.to_string()
    } else {
        format!("{clean_user}@{ip}")
    };
    let resolved = args_template
        .iter()
        .map(|arg| {
            arg.replace("{address}", &address)
                .replace("{user_host}", &user_host)
                .replace("{username}", clean_user)
                .replace("{ip}", ip)
                .replace("{port}", &port_str)
                .replace("{rdp_port}", &rdp_port_str)
                .replace("{device_name}", device_name)
        })
        .collect();
    (resolved, address)
}

/// 按 tool_id 拉起外置远程控制工具（默认使用对端虚拟 IP；若传入 override_host，则必须在本次会话允许的虚拟 IP 或已开放 LAN 网段内）。
pub fn launch_tool(
    runtime: &tokio::runtime::Runtime,
    peer_device_id: i64,
    tool_id: &str,
    override_host: Option<&str>,
    override_port: Option<u16>,
    rdp_port: Option<u16>,
    device_name: Option<&str>,
    username: Option<&str>,
) -> Result<serde_json::Value, String> {
    let cfg = load_config()?;
    let tool = cfg
        .tools
        .iter()
        .find(|t| t.id == tool_id)
        .ok_or_else(|| format!("未找到外置工具配置：{tool_id}"))?;
    if !check_executable_exists(&tool.executable_path) {
        return Err(format!(
            "程序路径不存在：{}，请在「设置 → 远程控制工具」中重新选择路径",
            tool.executable_path
        ));
    }

    let response = runtime
        .block_on(send_command(Data::Status))
        .map_err(|error| error.to_string())?;
    let status = match response {
        Data::CommandResponse {
            ok: true,
            status: Some(status),
            ..
        } => status,
        Data::StatusChanged(status) => status,
        _ => return Err("后台未返回连接状态".to_string()),
    };
    let session = status
        .wgvpn_sessions
        .iter()
        .find(|session| {
            session.peer_device_id == peer_device_id
                && session.is_active
                && !session.approval_pending
        })
        .ok_or_else(|| "请先连接并等待对端允许".to_string())?;

    let target_host = match override_host.map(str::trim).filter(|s| !s.is_empty()) {
        Some(host) => {
            if host != session.peer_virtual_ip
                && !p2premote_core::published_services::ip_in_cidrs(
                    host,
                    &session.exposed_lan_cidrs,
                )
            {
                return Err(format!("目标主机 {host} 不在本次隧道允许访问的地址范围内"));
            }
            host.to_string()
        }
        None => session.peer_virtual_ip.clone(),
    };

    let effective_port = override_port.or(tool.default_port).filter(|&p| p > 0);
    let (resolved_args, address) = resolve_launch_args(
        &tool.args_template,
        &target_host,
        effective_port,
        rdp_port,
        device_name.unwrap_or(""),
        username.unwrap_or(""),
    );

    spawn_detached(
        &tool.executable_path,
        &resolved_args,
        tool.working_dir.as_deref(),
    )
    .map_err(|e| format!("无法启动「{}」：{e}", tool.name))?;

    Ok(serde_json::json!({
        "state": "launched",
        "tool_id": tool.id,
        "name": tool.name,
        "address": address,
        "copy_address_on_launch": tool.copy_address_on_launch,
    }))
}

fn spawn_detached(
    executable: &str,
    args: &[String],
    working_dir: Option<&str>,
) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    if executable.ends_with(".app") {
        let mut cmd = Command::new("/usr/bin/open");
        cmd.arg("-a").arg(executable);
        if !args.is_empty() {
            cmd.arg("--args").args(args);
        }
        cmd.stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        return Ok(());
    }

    let mut cmd = Command::new(executable);
    cmd.args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if let Some(dir) = working_dir.map(str::trim).filter(|s| !s.is_empty()) {
        if Path::new(dir).is_dir() {
            cmd.current_dir(dir);
        }
    } else if let Some(parent) = Path::new(executable).parent() {
        if parent.is_dir() {
            cmd.current_dir(parent);
        }
    }
    cmd.spawn().map_err(|e| e.to_string())?;
    Ok(())
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::sync::Mutex;

    pub(crate) static ENV_LOCK: Mutex<()> = Mutex::new(());

    pub(crate) struct EnvVarGuard {
        key: &'static str,
        prev: Option<std::ffi::OsString>,
    }

    impl EnvVarGuard {
        pub(crate) fn set(key: &'static str, value: &Path) -> Self {
            let prev = std::env::var_os(key);
            std::env::set_var(key, value);
            Self { key, prev }
        }
    }

    impl Drop for EnvVarGuard {
        fn drop(&mut self) {
            if let Some(prev) = &self.prev {
                std::env::set_var(self.key, prev);
            } else {
                std::env::remove_var(self.key);
            }
        }
    }

    #[test]
    fn resolve_launch_args_substitutes_placeholders_without_shell() {
        let template = vec![
            "--connect".to_string(),
            "{ip}:{port}".to_string(),
            "--title".to_string(),
            "{device_name} ({address})".to_string(),
        ];
        let (args, addr) = resolve_launch_args(
            &template,
            "100.99.71.43",
            Some(21121),
            Some(3390),
            "Office;rm -rf",
            "",
        );
        assert_eq!(addr, "100.99.71.43:21121");
        assert_eq!(
            args,
            vec![
                "--connect",
                "100.99.71.43:21121",
                "--title",
                "Office;rm -rf (100.99.71.43:21121)"
            ]
        );

        let wt_tpl = default_ssh_preset_args("wt.exe");
        let (wt_args, _) = resolve_launch_args(&wt_tpl, "10.10.100.10", Some(2222), None, "NAS", "root");
        assert_eq!(wt_args, vec!["ssh", "-p", "2222", "root@10.10.100.10"]);

        let direct_ssh_tpl = default_ssh_preset_args(r"C:\Windows\System32\OpenSSH\ssh.exe");
        let (direct_args, _) =
            resolve_launch_args(&direct_ssh_tpl, "10.10.100.10", Some(2222), None, "NAS", "root");
        assert_eq!(direct_args, vec!["-p", "2222", "root@10.10.100.10"]);

        let (ssh_no_user, _) =
            resolve_launch_args(&direct_ssh_tpl, "10.10.100.10", Some(22), None, "NAS", "");
        assert_eq!(ssh_no_user, vec!["-p", "22", "10.10.100.10"]);
        assert_eq!(
            normalize_tool_protocols(&[" SSH ".into(), "ssh".into(), "invalid".into(), "VNC".into()]),
            vec!["ssh".to_string(), "vnc".to_string()]
        );
    }

    #[test]
    fn load_and_sync_auto_registers_and_removes_managed_rustdesk_tiny() {
        let _guard = ENV_LOCK.lock().unwrap();
        let tmp = std::env::temp_dir().join(format!(
            "p2p-ext-tools-test-{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&tmp).unwrap();
        let cfg_path = tmp.join("external_tools.json");
        std::env::set_var("P2PREMOTE_EXTERNAL_TOOLS_FILE", &cfg_path);

        // 1. 安装 RustDeskTiny 后自动落入 external_tools.json
        let fake_tiny = tmp.join("RustDeskTiny.exe");
        std::fs::write(&fake_tiny, b"stub").unwrap();
        let synced = load_and_sync(Some(fake_tiny.to_str().unwrap())).unwrap();
        assert_eq!(synced.tools.len(), 1);
        assert_eq!(synced.tools[0].id, MANAGED_RUSTDESK_TINY_ID);
        assert_eq!(synced.tools[0].name, "RustDesk");
        assert!(synced.tools[0].managed);
        assert_eq!(synced.tools[0].default_port, Some(21118));
        assert!(cfg_path.is_file());

        // 2. 用户新增自定义工具 + 重命名 managed 工具后，再次同步保留用户自定义
        let mut edited = synced.tools.clone();
        edited[0].name = "我的桌面".to_string();
        edited.push(ExternalTool {
            id: "my-vnc".to_string(),
            managed: false,
            enabled: true,
            order: 1,
            name: "TigerVNC".to_string(),
            executable_path: fake_tiny.to_string_lossy().into_owned(),
            default_port: Some(5900),
            args_template: vec!["{ip}:{port}".to_string()],
            ..Default::default()
        });
        save_tools(edited).unwrap();
        let synced_again = load_and_sync(Some(fake_tiny.to_str().unwrap())).unwrap();
        assert_eq!(synced_again.tools.len(), 2);
        assert_eq!(synced_again.tools[0].name, "我的桌面");
        assert_eq!(synced_again.tools[1].id, "my-vnc");

        // 3. 清理测试目录
        std::env::remove_var("P2PREMOTE_EXTERNAL_TOOLS_FILE");
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn load_config_distinguishes_missing_corrupted_and_unreadable_paths() {
        let _guard = ENV_LOCK.lock().unwrap();
        let tmp = std::env::temp_dir().join(format!(
            "p2p-ext-tools-read-err-{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&tmp).unwrap();

        // 1. 首次运行文件不存在 -> 返回默认空配置且不落盘
        let missing = tmp.join("missing.json");
        {
            let _env = EnvVarGuard::set("P2PREMOTE_EXTERNAL_TOOLS_FILE", &missing);
            let cfg = load_config().unwrap();
            assert!(cfg.tools.is_empty());
            assert!(!missing.exists());
        }

        // 2. 配置文件损坏 -> load_config 与 load_and_sync 均返回解析错误且不覆盖损坏文件
        let broken = tmp.join("broken.json");
        let broken_content = "{invalid json";
        std::fs::write(&broken, broken_content).unwrap();
        {
            let _env = EnvVarGuard::set("P2PREMOTE_EXTERNAL_TOOLS_FILE", &broken);
            let err = load_config().unwrap_err();
            assert!(err.contains("解析 external_tools.json 失败"), "got: {err}");

            let sync_err = load_and_sync(Some("C:\\fake\\rustdesk.exe")).unwrap_err();
            assert!(
                sync_err.contains("解析 external_tools.json 失败"),
                "got: {sync_err}"
            );
            assert_eq!(std::fs::read_to_string(&broken).unwrap(), broken_content);
        }

        // 3. 路径不可作为文件读取（例如是目录）-> 返回读取错误而非静默回退为空配置
        let dir_as_file = tmp.join("dir_as_config");
        std::fs::create_dir_all(&dir_as_file).unwrap();
        {
            let _env = EnvVarGuard::set("P2PREMOTE_EXTERNAL_TOOLS_FILE", &dir_as_file);
            let err = load_config().unwrap_err();
            assert!(err.contains("读取外置工具配置失败"), "got: {err}");
        }

        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn persist_config_atomically_replaces_and_preserves_old_file_on_failure() {
        let tmp = std::env::temp_dir().join(format!(
            "p2p-ext-tools-atomic-{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&tmp).unwrap();
        let cfg_path = tmp.join("external_tools.json");

        let v1 = ExternalToolsConfig {
            version: 1,
            tools: vec![ExternalTool {
                id: "tool-v1".to_string(),
                name: "Old Tool".to_string(),
                executable_path: "vncviewer".to_string(),
                ..Default::default()
            }],
        };
        let v2 = ExternalToolsConfig {
            version: 1,
            tools: vec![ExternalTool {
                id: "tool-v2".to_string(),
                name: "New Tool".to_string(),
                executable_path: "mstsc.exe".to_string(),
                ..Default::default()
            }],
        };

        // 初始写入 + 正常覆盖替换
        persist_config_to_path(&cfg_path, &v1).unwrap();
        assert_eq!(read_config_from_path(&cfg_path).unwrap().tools[0].id, "tool-v1");

        // 替换失败时，原配置文件必须完整保留
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            let locked = std::fs::OpenOptions::new()
                .read(true)
                .share_mode(0)
                .open(&cfg_path)
                .unwrap();
            let err = persist_config_to_path(&cfg_path, &v2).unwrap_err();
            assert!(err.contains("保存 external_tools.json 失败"), "got: {err}");
            drop(locked);
            let preserved = read_config_from_path(&cfg_path).unwrap();
            assert_eq!(preserved.tools.len(), 1);
            assert_eq!(preserved.tools[0].id, "tool-v1");
            assert_eq!(preserved.tools[0].name, "Old Tool");
        }

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let orig_mode = std::fs::metadata(&tmp).unwrap().permissions().mode();
            std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o555)).unwrap();
            let probe_path = tmp.join(".write-probe");
            let can_write_readonly = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&probe_path)
                .map(|_| {
                    let _ = std::fs::remove_file(&probe_path);
                    true
                })
                .unwrap_or(false);
            let err = persist_config_to_path(&cfg_path, &v2);
            std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(orig_mode)).unwrap();
            if !can_write_readonly {
                assert!(err.is_err());
                let preserved = read_config_from_path(&cfg_path).unwrap();
                assert_eq!(preserved.tools.len(), 1);
                assert_eq!(preserved.tools[0].id, "tool-v1");
            }
        }

        // 解锁后再次原子替换成功
        persist_config_to_path(&cfg_path, &v2).unwrap();
        let replaced = read_config_from_path(&cfg_path).unwrap();
        assert_eq!(replaced.tools.len(), 1);
        assert_eq!(replaced.tools[0].id, "tool-v2");

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
