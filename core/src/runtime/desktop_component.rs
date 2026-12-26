//! 按需下载与托管 RustDeskTiny 远程桌面组件。
//!
//! 职责边界：
//! - 运行在特权后台服务 `p2premote-service` 内（Windows SYSTEM / Linux root / macOS root LaunchDaemon），
//!   让用户点击安装或卸载时无需二次提权；
//! - 仅负责官方钉版 `RustDeskTiny` 的清单解析、HTTPS 流式下载、SHA-256 校验、平台静默安装/卸载与能力刷新；
//! - 不负责拉起用户自定义外置程序（外置工具由桌面用户态 `p2premote_flutter` 独立管理与启动）。

use super::status::update_status;
use super::SharedRuntimeState;
use crate::config::{atomic_write_json, install_data_dir, load_machine_config};
#[cfg(windows)]
use crate::config::install_root_dir;
use crate::control::DesktopComponentStatus;
use crate::device::{register_current_device_auto_checked, rustdesk_tiny_executable_path};
use anyhow::{anyhow, Context, Result};
use once_cell::sync::Lazy;
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::io::AsyncWriteExt;
use tracing::{info, warn};

const COMPONENT_STATE_FILE: &str = "desktop-component.json";
const REMOTE_MANIFEST_CACHE_FILE: &str = "desktop-component-manifest-cache.json";
const REMOTE_MANIFEST_TTL: Duration = Duration::from_secs(300);
const DOWNLOAD_PROGRESS_INTERVAL: Duration = Duration::from_millis(250);

static ACTIVE_TASK: Lazy<Mutex<Option<ActiveComponentTask>>> = Lazy::new(|| Mutex::new(None));
static REMOTE_MANIFEST: Lazy<Mutex<RemoteManifestCache>> =
    Lazy::new(|| Mutex::new(RemoteManifestCache::default()));

#[derive(Default)]
struct RemoteManifestCache {
    manifest: Option<ComponentManifestFile>,
    fetched_at: Option<Instant>,
    refreshing: bool,
    disk_loaded: bool,
}

struct ActiveComponentTask {
    cancel: Arc<AtomicBool>,
    can_cancel: Arc<AtomicBool>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ComponentArtifact {
    pub version: String,
    pub filename: String,
    pub size_bytes: u64,
    pub sha256: String,
    pub urls: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
struct InstalledComponentRecord {
    installed_version: String,
    target: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
struct ComponentManifestFile {
    #[serde(default)]
    mirrors: Vec<String>,
    #[serde(default)]
    rustdesk_tiny: HashMap<String, ComponentArtifact>,
}

#[derive(Debug, Deserialize)]
struct RemoteManifestEnvelope {
    data: Option<ComponentManifestFile>,
}

/// 检测当前 Linux 宿主机的原生包管理器格式（"deb" 或 "rpm"）。
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
pub fn detect_linux_package_format() -> &'static str {
    if let Ok(explicit) = std::env::var("P2PREMOTE_LINUX_PKG_FORMAT") {
        match explicit.trim().to_ascii_lowercase().as_str() {
            "rpm" => return "rpm",
            "deb" => return "deb",
            _ => {}
        }
    }
    #[cfg(target_os = "linux")]
    {
        if Path::new("/usr/bin/dpkg").is_file() || Path::new("/var/lib/dpkg/status").is_file() {
            return "deb";
        }
        if Path::new("/usr/bin/rpm").is_file() || Path::new("/var/lib/rpm").is_dir() {
            return "rpm";
        }
    }
    "deb"
}

/// 根据 Linux 架构、GUI/Headless 形态与包格式计算组件清单目标键。
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
pub(crate) fn resolve_linux_component_target(
    arch: &str,
    is_gui: bool,
    pkg_format: &str,
) -> &'static str {
    if !is_gui {
        return "linux-headless";
    }
    match (arch, pkg_format) {
        ("x86_64", "rpm") => "linux-amd64-rpm",
        ("x86_64", _) => "linux-amd64-deb",
        ("aarch64", "rpm") => "linux-arm64-rpm",
        ("aarch64", _) => "linux-arm64-deb",
        _ => "unsupported",
    }
}

/// 返回当前主机对应的 RustDeskTiny 目标标识。
pub fn current_component_target() -> &'static str {
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::SystemInformation::OSVERSIONINFOEXW;
        #[link(name = "ntdll")]
        extern "system" {
            fn RtlGetVersion(version: *mut OSVERSIONINFOEXW) -> i32;
        }
        let mut version = OSVERSIONINFOEXW {
            dwOSVersionInfoSize: std::mem::size_of::<OSVERSIONINFOEXW>() as u32,
            ..unsafe { std::mem::zeroed() }
        };
        let detected = unsafe { RtlGetVersion(&mut version) } == 0;
        if detected && version.dwMajorVersion < 10 {
            return "windows-win7-x64";
        }
        "windows-x64"
    }
    #[cfg(target_os = "linux")]
    {
        resolve_linux_component_target(
            std::env::consts::ARCH,
            crate::device::is_desktop_gui_edition(),
            detect_linux_package_format(),
        )
    }
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    {
        "macos-aarch64"
    }
    #[cfg(all(target_os = "macos", target_arch = "x86_64"))]
    {
        "macos-x86_64"
    }
    #[cfg(not(any(
        windows,
        target_os = "linux",
        all(target_os = "macos", any(target_arch = "x86_64", target_arch = "aarch64"))
    )))]
    {
        "unsupported"
    }
}

/// 默认内置钉版清单（与 scripts/rustdesktiny-artifacts.env 保持同源）。
pub fn default_manifest() -> HashMap<String, ComponentArtifact> {
    let mut map = HashMap::new();
    let mirror_base = std::env::var("P2PREMOTE_COMPONENT_MIRROR_BASE")
        .ok()
        .map(|s| s.trim().trim_end_matches('/').to_string())
        .filter(|s| !s.is_empty());

    let build_urls = |mirror_rel: &str, github_url: &str| -> Vec<String> {
        let mut urls = Vec::new();
        if let Some(base) = &mirror_base {
            urls.push(format!("{base}/{mirror_rel}"));
        }
        urls.push(github_url.to_string());
        urls
    };

    map.insert(
        "windows-x64".to_string(),
        ComponentArtifact {
            version: "1.5.1".to_string(),
            filename: "RustDeskTiny-install.exe".to_string(),
            size_bytes: 23_799_296,
            sha256: "58ec1fc928c52b26473a2e7df14c7c0250edcfa754c3138142330065f2d46a71".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.1/RustDeskTiny-install.exe",
                "https://github.com/p2premote/rustdeskTiny/releases/download/1.5.1/RustDeskTiny-install.exe",
            ),
        },
    );
    map.insert(
        "windows-win7-x64".to_string(),
        ComponentArtifact {
            version: "1.3.7".to_string(),
            filename: "RustDeskTinyLegacy-install.exe".to_string(),
            size_bytes: 20_138_496,
            sha256: "985c013d23700ffd4c0dde9efbfae169bd6cfa97116ef8b2e6224950929155a7".to_string(),
            urls: build_urls(
                "rustdesktiny-legacy/1.3.7/RustDeskTinyLegacy-install.exe",
                "https://github.com/p2premote/RustDeskTinyLegacy/releases/download/1.3.7/RustDeskTinyLegacy-install.exe",
            ),
        },
    );
    map.insert(
        "linux-amd64-deb".to_string(),
        ComponentArtifact {
            version: "1.5.5".to_string(),
            filename: "rustdesk-1.5.5-x86_64.deb".to_string(),
            size_bytes: 25_610_132,
            sha256: "3716e948c1be1c8c998411c250c807a8ec6490b0939bee90282d8b8105a86470".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.5/rustdesk-1.5.5-x86_64.deb",
                "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.5/rustdesk-1.5.5-x86_64.deb",
            ),
        },
    );
    map.insert(
        "linux-arm64-deb".to_string(),
        ComponentArtifact {
            version: "1.5.5".to_string(),
            filename: "rustdesk-1.5.5-aarch64.deb".to_string(),
            size_bytes: 23_844_668,
            sha256: "88a1d920112253d8e61b20e1b4995de82b9032dc1a358b1c6ede3a4d6de93b87".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.5/rustdesk-1.5.5-aarch64.deb",
                "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.5/rustdesk-1.5.5-aarch64.deb",
            ),
        },
    );
    map.insert(
        "linux-amd64-rpm".to_string(),
        ComponentArtifact {
            version: "1.5.5".to_string(),
            filename: "rustdesk-1.5.5-0.x86_64.rpm".to_string(),
            size_bytes: 34_740_030,
            sha256: "290b24bacf9097613e3664e8e8b2ed0b6226b165d22bd89328279764f86ce0e7".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.5/rustdesk-1.5.5-0.x86_64.rpm",
                "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.5/rustdesk-1.5.5-0.x86_64.rpm",
            ),
        },
    );
    map.insert(
        "linux-arm64-rpm".to_string(),
        ComponentArtifact {
            version: "1.5.5".to_string(),
            filename: "rustdesk-1.5.5-0.aarch64.rpm".to_string(),
            size_bytes: 33_867_093,
            sha256: "aae18ca5513d656c728141188b5d7964823db1b923167555f6dff742b9f0cfaf".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.5/rustdesk-1.5.5-0.aarch64.rpm",
                "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.5/rustdesk-1.5.5-0.aarch64.rpm",
            ),
        },
    );
    map.insert(
        "macos-x86_64".to_string(),
        ComponentArtifact {
            version: "1.5.5".to_string(),
            filename: "rustdesk-1.5.5-x86_64.dmg".to_string(),
            size_bytes: 37_471_913,
            sha256: "4b91030da9494772fa07d6b875d55d62b28b3e43003886f26eae395de40dec56".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.5/rustdesk-1.5.5-x86_64.dmg",
                "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.5/rustdesk-1.5.5-x86_64.dmg",
            ),
        },
    );
    map.insert(
        "macos-aarch64".to_string(),
        ComponentArtifact {
            version: "1.5.5".to_string(),
            filename: "rustdesk-1.5.5-aarch64.dmg".to_string(),
            size_bytes: 30_981_320,
            sha256: "8af0a675778427157ff4bdb1786ecd4a08b9d3984654ed2a4cfc70a473fe56a9".to_string(),
            urls: build_urls(
                "rustdesktiny/1.5.5/rustdesk-1.5.5-aarch64.dmg",
                "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.5/rustdesk-1.5.5-aarch64.dmg",
            ),
        },
    );
    map
}

fn apply_mirrors_to_artifact(artifact: &mut ComponentArtifact, mirrors: &[String]) {
    if mirrors.is_empty() {
        return;
    }
    let mut merged = Vec::new();
    let mut push_unique = |url: String| {
        if !url.is_empty() && !merged.iter().any(|existing| existing == &url) {
            merged.push(url);
        }
    };
    for origin in &artifact.urls {
        if origin.starts_with("https://github.com/") {
            for mirror in mirrors {
                let m = mirror.trim();
                if m.is_empty() {
                    continue;
                }
                let mirrored = if m.contains("{url}") {
                    m.replace("{url}", origin)
                } else {
                    format!("{}/{}", m.trim_end_matches('/'), origin)
                };
                push_unique(mirrored);
            }
        }
    }
    for origin in &artifact.urls {
        push_unique(origin.clone());
    }
    artifact.urls = merged;
}

fn remote_manifest_cache_path() -> PathBuf {
    install_data_dir().join(REMOTE_MANIFEST_CACHE_FILE)
}

fn cached_remote_manifest() -> Option<ComponentManifestFile> {
    let mut guard = REMOTE_MANIFEST.lock();
    if !guard.disk_loaded {
        guard.disk_loaded = true;
        if let Ok(raw) = std::fs::read_to_string(remote_manifest_cache_path()) {
            if let Ok(parsed) = serde_json::from_str::<ComponentManifestFile>(&raw) {
                guard.manifest = Some(parsed);
            }
        }
    }
    guard.manifest.clone()
}

/// 从服务端拉取最新组件清单（含最新 GitHub Release 与后台配置的镜像加速站）。
pub async fn fetch_remote_manifest(server_url: &str) -> Result<()> {
    let endpoint = format!(
        "{}/api/v1/client/component-manifest",
        server_url.trim_end_matches('/')
    );
    let resp = crate::http::shared_client()
        .get(&endpoint)
        .timeout(Duration::from_secs(8))
        .send()
        .await
        .with_context(|| format!("请求组件清单失败: {endpoint}"))?;
    if !resp.status().is_success() {
        return Err(anyhow!("组件清单接口返回异常状态码: {}", resp.status()));
    }
    let envelope: RemoteManifestEnvelope = resp
        .json()
        .await
        .context("解析服务端组件清单 JSON 失败")?;
    let manifest = envelope.data.unwrap_or_default();
    if let Err(err) = atomic_write_json(&remote_manifest_cache_path(), &manifest) {
        warn!(error = %err, "[DesktopComponent] failed to persist remote component manifest cache");
    }
    let mut guard = REMOTE_MANIFEST.lock();
    guard.manifest = Some(manifest);
    guard.fetched_at = Some(Instant::now());
    guard.disk_loaded = true;
    Ok(())
}

fn trigger_background_manifest_refresh(shared: &Arc<Mutex<SharedRuntimeState>>) {
    let should_refresh = {
        let mut guard = REMOTE_MANIFEST.lock();
        if guard.refreshing {
            false
        } else if guard
            .fetched_at
            .is_some_and(|ts| ts.elapsed() < REMOTE_MANIFEST_TTL)
        {
            false
        } else {
            guard.refreshing = true;
            true
        }
    };
    if !should_refresh {
        return;
    }
    let Ok(handle) = tokio::runtime::Handle::try_current() else {
        REMOTE_MANIFEST.lock().refreshing = false;
        return;
    };
    let shared_clone = Arc::clone(shared);
    handle.spawn(async move {
        let server_url = load_machine_config()
            .map(|c| c.server_url)
            .unwrap_or_default();
        if !server_url.trim().is_empty() {
            match fetch_remote_manifest(&server_url).await {
                Ok(()) => {
                    if ACTIVE_TASK.lock().is_none() {
                        let fresh = probe_status();
                        set_component_status(&shared_clone, fresh);
                    }
                }
                Err(err) => {
                    warn!(error = %err, "[DesktopComponent] remote manifest refresh failed; keeping cached/default manifest");
                }
            }
        }
        REMOTE_MANIFEST.lock().refreshing = false;
    });
}

/// 加载生效的组件清单：
/// 1. 环境变量 P2PREMOTE_COMPONENT_MANIFEST_FILE 指定的本地覆盖清单；
/// 2. 服务端下发的最新 GitHub Release 清单（已附带后台配置的镜像加速站）；
/// 3. 内置 default_manifest() 兜底（若服务端下发了 mirrors，也会自动用于加速兜底包）。
pub fn resolve_artifact(target: &str) -> Option<ComponentArtifact> {
    let legacy_alias = match target {
        "linux-amd64-deb" => Some("linux-amd64"),
        "linux-arm64-deb" => Some("linux-arm64"),
        _ => None,
    };
    if let Ok(path) = std::env::var("P2PREMOTE_COMPONENT_MANIFEST_FILE") {
        if let Ok(raw) = std::fs::read_to_string(&path) {
            if let Ok(parsed) = serde_json::from_str::<ComponentManifestFile>(&raw) {
                if let Some(entry) = parsed.rustdesk_tiny.get(target) {
                    return Some(entry.clone());
                }
                if let Some(alias) = legacy_alias {
                    if let Some(entry) = parsed.rustdesk_tiny.get(alias) {
                        return Some(entry.clone());
                    }
                }
            }
        }
    }
    let remote = cached_remote_manifest();
    if let Some(ref parsed) = remote {
        if let Some(entry) = parsed.rustdesk_tiny.get(target) {
            let mut artifact = entry.clone();
            apply_mirrors_to_artifact(&mut artifact, &parsed.mirrors);
            return Some(artifact);
        }
        if let Some(alias) = legacy_alias {
            if let Some(entry) = parsed.rustdesk_tiny.get(alias) {
                let mut artifact = entry.clone();
                apply_mirrors_to_artifact(&mut artifact, &parsed.mirrors);
                return Some(artifact);
            }
        }
    }
    let mut manifest = default_manifest();
    let mut artifact = manifest
        .remove(target)
        .or_else(|| legacy_alias.and_then(|alias| manifest.remove(alias)))?;
    if let Some(ref parsed) = remote {
        apply_mirrors_to_artifact(&mut artifact, &parsed.mirrors);
    }
    Some(artifact)
}

fn component_record_path() -> PathBuf {
    install_data_dir().join(COMPONENT_STATE_FILE)
}

fn read_installed_record() -> Option<InstalledComponentRecord> {
    let raw = std::fs::read_to_string(component_record_path()).ok()?;
    serde_json::from_str(&raw).ok()
}

fn write_installed_record(version: &str, target: &str) -> Result<()> {
    let record = InstalledComponentRecord {
        installed_version: version.to_string(),
        target: target.to_string(),
    };
    atomic_write_json(&component_record_path(), &record)
}

fn remove_installed_record() {
    let _ = std::fs::remove_file(component_record_path());
}

#[cfg(target_os = "linux")]
fn check_linux_glibc_floor() -> Option<String> {
    let output = Command::new("ldd").arg("--version").output().ok()?;
    let text = String::from_utf8_lossy(&output.stdout);
    let first = text.lines().next()?;
    let version = first.split_whitespace().last()?;
    let mut parts = version.split('.');
    let major: u32 = parts.next()?.parse().ok()?;
    let minor: u32 = parts.next()?.parse().ok()?;
    if (major, minor) < (2, 28) {
        return Some(format!(
            "当前系统 glibc {major}.{minor} 低于 2.28，无法运行官方 RustDeskTiny，请在外置工具中自行配置远程桌面"
        ));
    }
    None
}

#[cfg(not(target_os = "linux"))]
fn check_linux_glibc_floor() -> Option<String> {
    None
}

#[cfg(windows)]
const MANAGED_TINY_SERVICE_NAMES: &[&str] = &["RustDesk", "RustDeskTiny", "RustDeskTinyLegacy"];

#[cfg(windows)]
fn managed_tiny_dir() -> PathBuf {
    install_root_dir().join("resources").join("RustDeskTiny")
}

/// 规范化 Windows 路径以便做大小写无关、带路径边界且抵抗 `..` 穿越的前缀校验。
#[cfg(any(windows, test))]
fn normalize_windows_path_for_prefix(raw: &str) -> String {
    let trimmed = raw.trim().trim_matches('"').trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let stripped = if let Some(rest) = trimmed.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = trimmed.strip_prefix(r"\\?\") {
        rest.to_string()
    } else {
        trimmed.to_string()
    };
    let unified = stripped.replace('/', "\\");
    let is_unc = unified.starts_with(r"\\");
    let body = if is_unc {
        unified.trim_start_matches('\\')
    } else {
        unified.as_str()
    };

    let mut segments: Vec<String> = Vec::new();
    for part in body.split('\\') {
        if part.is_empty() || part == "." {
            continue;
        }
        if part == ".." {
            // 不允许越过盘符根（如 c:）或 UNC 共享根（\\server\share）
            let min_len = if is_unc {
                2
            } else if segments
                .first()
                .is_some_and(|first| first.len() == 2 && first.ends_with(':'))
            {
                1
            } else {
                0
            };
            if segments.len() > min_len {
                segments.pop();
            }
            continue;
        }
        segments.push(part.to_ascii_lowercase());
    }

    if segments.is_empty() {
        return String::new();
    }
    if is_unc {
        format!(r"\\{}", segments.join("\\"))
    } else {
        segments.join("\\")
    }
}

/// 从 Windows 服务 `binPath` 或进程命令行中提取主可执行文件路径。
#[cfg(any(windows, test))]
fn extract_executable_from_command_line(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(rest) = trimmed.strip_prefix('"') {
        let exe = rest.split('"').next().unwrap_or(rest).trim();
        return (!exe.is_empty()).then(|| exe.to_string());
    }
    let lower = trimmed.to_ascii_lowercase();
    let mut search_from = 0;
    while let Some(rel) = lower[search_from..].find(".exe") {
        let end = search_from + rel + 4;
        let boundary = trimmed[end..]
            .chars()
            .next()
            .map_or(true, |ch| ch.is_ascii_whitespace());
        if boundary {
            let exe = trimmed[..end].trim();
            return (!exe.is_empty()).then(|| exe.to_string());
        }
        search_from = end;
    }
    trimmed
        .split_whitespace()
        .next()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToString::to_string)
}

/// 严格校验可执行路径是否位于托管的 `resources\RustDeskTiny` 目录内，
/// 绝不把独立官方安装（如 `C:\Program Files\RustDesk\rustdesk.exe`）或同名目录前缀误判为托管组件。
#[cfg(any(windows, test))]
pub(crate) fn path_is_within_managed_dir(executable_or_cmd: &str, managed_dir: &Path) -> bool {
    let Some(exe) = extract_executable_from_command_line(executable_or_cmd) else {
        return false;
    };
    let norm_exe = normalize_windows_path_for_prefix(&exe);
    let norm_dir = normalize_windows_path_for_prefix(&managed_dir.to_string_lossy());
    if norm_exe.is_empty() || norm_dir.is_empty() {
        return false;
    }
    norm_exe.starts_with(&format!("{norm_dir}\\"))
}

/// 读取 Windows 可执行文件内嵌的 PE `VS_FIXEDFILEINFO` 版本号（非 PE 或版本为 0.0.0.0 返回 None）。
#[cfg(windows)]
fn read_executable_file_version(path: &Path) -> Option<String> {
    use std::os::windows::ffi::OsStrExt;

    #[repr(C)]
    struct VsFixedFileInfo {
        dw_signature: u32,
        dw_struc_version: u32,
        dw_file_version_ms: u32,
        dw_file_version_ls: u32,
        dw_product_version_ms: u32,
        dw_product_version_ls: u32,
        dw_file_flags_mask: u32,
        dw_file_flags: u32,
        dw_file_os: u32,
        dw_file_type: u32,
        dw_file_subtype: u32,
        dw_file_date_ms: u32,
        dw_file_date_ls: u32,
    }

    #[link(name = "version")]
    extern "system" {
        fn GetFileVersionInfoSizeW(lptstr_filename: *const u16, lpdw_handle: *mut u32) -> u32;
        fn GetFileVersionInfoW(
            lptstr_filename: *const u16,
            dw_handle: u32,
            dw_len: u32,
            lp_data: *mut std::ffi::c_void,
        ) -> i32;
        fn VerQueryValueW(
            p_block: *const std::ffi::c_void,
            lp_sub_block: *const u16,
            lplp_buffer: *mut *const std::ffi::c_void,
            pu_len: *mut u32,
        ) -> i32;
    }

    let wide_path: Vec<u16> = path
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let mut handle: u32 = 0;
    let size = unsafe { GetFileVersionInfoSizeW(wide_path.as_ptr(), &mut handle) };
    if size == 0 {
        return None;
    }
    let mut buffer = vec![0u8; size as usize];
    let ok = unsafe {
        GetFileVersionInfoW(
            wide_path.as_ptr(),
            0,
            size,
            buffer.as_mut_ptr().cast(),
        )
    };
    if ok == 0 {
        return None;
    }
    let sub_block: [u16; 2] = [b'\\' as u16, 0];
    let mut info_ptr: *const std::ffi::c_void = std::ptr::null();
    let mut info_len: u32 = 0;
    let queried = unsafe {
        VerQueryValueW(
            buffer.as_ptr().cast(),
            sub_block.as_ptr(),
            &mut info_ptr,
            &mut info_len,
        )
    };
    if queried == 0
        || info_ptr.is_null()
        || (info_len as usize) < std::mem::size_of::<VsFixedFileInfo>()
    {
        return None;
    }
    let info = unsafe { &*(info_ptr as *const VsFixedFileInfo) };
    if info.dw_signature != 0xFEEF_04BD {
        return None;
    }
    let major = (info.dw_file_version_ms >> 16) & 0xFFFF;
    let minor = info.dw_file_version_ms & 0xFFFF;
    let patch = (info.dw_file_version_ls >> 16) & 0xFFFF;
    let build = info.dw_file_version_ls & 0xFFFF;
    if major == 0 && minor == 0 && patch == 0 && build == 0 {
        return None;
    }
    if build == 0 {
        Some(format!("{major}.{minor}.{patch}"))
    } else {
        Some(format!("{major}.{minor}.{patch}.{build}"))
    }
}

#[cfg(not(windows))]
fn read_executable_file_version(_path: &Path) -> Option<String> {
    None
}

/// 根据安装记录与真实文件版本计算已装版本和更新标记。
/// 无记录且无法读取文件版本时绝不用 `target_version` 冒充已装版本，并返回 `update_available = true` 允许用户更新。
fn resolve_installed_version_and_update(
    installed: bool,
    recorded_version: Option<String>,
    detected_file_version: Option<String>,
    target_version: Option<&str>,
) -> (Option<String>, bool) {
    if !installed {
        return (None, false);
    }
    let installed_version = recorded_version
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
        .or_else(|| {
            detected_file_version
                .map(|v| v.trim().to_string())
                .filter(|v| !v.is_empty())
        });
    let update_available = match (installed_version.as_deref(), target_version) {
        (Some(cur), Some(tgt)) => cur != tgt,
        (None, Some(_)) => true,
        _ => false,
    };
    (installed_version, update_available)
}

/// 探测本机 RustDeskTiny 后台服务运行状态。
fn probe_service_running() -> bool {
    #[cfg(windows)]
    {
        use windows_service::service::{ServiceAccess, ServiceState};
        use windows_service::service_manager::{ServiceManager, ServiceManagerAccess};

        let managed_dir = managed_tiny_dir();
        let Ok(manager) =
            ServiceManager::local_computer(None::<&str>, ServiceManagerAccess::CONNECT)
        else {
            return false;
        };
        for name in MANAGED_TINY_SERVICE_NAMES {
            let Ok(service) = manager.open_service(
                name,
                ServiceAccess::QUERY_CONFIG | ServiceAccess::QUERY_STATUS,
            ) else {
                continue;
            };
            let Ok(config) = service.query_config() else {
                continue;
            };
            let bin_path = config.executable_path.to_string_lossy();
            if !path_is_within_managed_dir(&bin_path, &managed_dir) {
                continue;
            }
            if service
                .query_status()
                .is_ok_and(|status| status.current_state == ServiceState::Running)
            {
                return true;
            }
        }
        false
    }
    #[cfg(target_os = "linux")]
    {
        Command::new("systemctl")
            .args(["is-active", "--quiet", "rustdesk.service"])
            .status()
            .map(|status| status.success())
            .unwrap_or(false)
    }
    #[cfg(target_os = "macos")]
    {
        Command::new("/bin/launchctl")
            .args(["print", "system/com.carriez.RustDesk_service"])
            .output()
            .map(|output| output.status.success())
            .unwrap_or(false)
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        false
    }
}

const HEADLESS_UNSUPPORTED_REASON: &str =
    "Headless/容器版本不支持下载远程桌面组件，如需桌面控制请安装 Linux GUI 版本";

/// 探测当前主机 RustDeskTiny 组件的实时状态。
pub fn probe_status() -> DesktopComponentStatus {
    let target = current_component_target().to_string();
    if !crate::device::is_desktop_gui_edition() {
        return DesktopComponentStatus {
            supported: false,
            unsupported_reason: Some(HEADLESS_UNSUPPORTED_REASON.to_string()),
            installed: false,
            service_running: false,
            executable_path: None,
            target,
            installed_version: None,
            target_version: None,
            size_bytes: None,
            update_available: false,
            state: "unsupported".to_string(),
            downloaded_bytes: 0,
            total_bytes: None,
            error: None,
        };
    }

    let artifact = resolve_artifact(&target);
    let executable = rustdesk_tiny_executable_path();
    let installed = executable.is_some();
    let service_running = if installed {
        probe_service_running()
    } else {
        false
    };
    let record = read_installed_record();
    let detected_file_version = if record.is_none() {
        executable.as_deref().and_then(read_executable_file_version)
    } else {
        None
    };

    let glibc_block = check_linux_glibc_floor();
    let (supported, unsupported_reason) = if let Some(reason) = glibc_block {
        (false, Some(reason))
    } else if artifact.is_some() {
        (true, None)
    } else if target == "linux-amd64-rpm" {
        (
            false,
            Some("RPM 版官方 RustDeskTiny 组件包待发布，发布后将支持一键安装；当前可在外置工具中自行配置远程桌面".to_string()),
        )
    } else if target == "linux-arm64-deb" || target == "linux-arm64-rpm" {
        (
            false,
            Some("Linux ARM64 暂未发布官方 RustDeskTiny 产物，请在外置工具中自行配置".to_string()),
        )
    } else {
        (false, Some("当前平台暂不支持自动下载 RustDeskTiny".to_string()))
    };

    let target_version = artifact.as_ref().map(|a| a.version.clone());
    let (installed_version, update_available) = resolve_installed_version_and_update(
        installed,
        record.map(|r| r.installed_version),
        detected_file_version,
        target_version.as_deref(),
    );

    DesktopComponentStatus {
        supported,
        unsupported_reason,
        installed,
        service_running,
        executable_path: executable.map(|p| p.to_string_lossy().into_owned()),
        target,
        installed_version,
        target_version,
        size_bytes: artifact.as_ref().map(|a| a.size_bytes),
        update_available,
        state: if installed {
            "installed".to_string()
        } else {
            "not_installed".to_string()
        },
        downloaded_bytes: 0,
        total_bytes: artifact.as_ref().map(|a| a.size_bytes),
        error: None,
    }
}

fn set_component_status(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    status: DesktopComponentStatus,
) {
    update_status(shared, |runtime_status| {
        runtime_status.desktop_component = Some(status);
    });
}

/// 查询最新状态（若当前正在下载/安装/卸载，保留进行中的进度快照）。
pub fn current_or_probe_status(shared: &Arc<Mutex<SharedRuntimeState>>) -> DesktopComponentStatus {
    let active = ACTIVE_TASK.lock().is_some();
    if let Some(existing) = shared.lock().status.desktop_component.clone() {
        if active || existing.state == "failed" {
            return existing;
        }
    }
    trigger_background_manifest_refresh(shared);
    let fresh = probe_status();
    set_component_status(shared, fresh.clone());
    fresh
}

/// 启动异步下载、校验并安装 RustDeskTiny。
pub fn start_install(shared: &Arc<Mutex<SharedRuntimeState>>) -> Result<DesktopComponentStatus> {
    let mut guard = ACTIVE_TASK.lock();
    if guard.is_some() {
        let existing = shared
            .lock()
            .status
            .desktop_component
            .clone()
            .unwrap_or_else(probe_status);
        return Ok(existing);
    }

    let initial = probe_status();
    if !initial.supported {
        return Err(anyhow!(
            "{}",
            initial
                .unsupported_reason
                .unwrap_or_else(|| "当前平台不支持按需安装 RustDeskTiny".to_string())
        ));
    }
    let artifact = resolve_artifact(&initial.target)
        .ok_or_else(|| anyhow!("未找到目标 {} 的组件清单", initial.target))?;

    let cancel = Arc::new(AtomicBool::new(false));
    let can_cancel = Arc::new(AtomicBool::new(true));
    *guard = Some(ActiveComponentTask {
        cancel: cancel.clone(),
        can_cancel: can_cancel.clone(),
    });
    drop(guard);

    let mut starting = initial;
    starting.state = "downloading".to_string();
    starting.downloaded_bytes = 0;
    starting.total_bytes = Some(artifact.size_bytes);
    starting.error = None;
    set_component_status(shared, starting.clone());

    let shared_clone = Arc::clone(shared);
    let target_name = starting.target.clone();
    tokio::spawn(async move {
        let mut active_artifact = artifact;
        if REMOTE_MANIFEST.lock().fetched_at.is_none() {
            if let Ok(config) = load_machine_config() {
                if !config.server_url.trim().is_empty()
                    && fetch_remote_manifest(&config.server_url).await.is_ok()
                {
                    if let Some(updated) = resolve_artifact(&target_name) {
                        active_artifact = updated;
                    }
                }
            }
        }
        let outcome = run_install_pipeline(
            &shared_clone,
            &target_name,
            &active_artifact,
            &cancel,
            &can_cancel,
        )
        .await;

        ACTIVE_TASK.lock().take();

        match outcome {
            Ok(()) => {
                if let Err(err) = write_installed_record(&active_artifact.version, &target_name) {
                    warn!(error = %err, "[DesktopComponent] failed to persist installed version record");
                }
                let mut done = probe_status();
                done.state = if done.installed {
                    "installed".to_string()
                } else {
                    "failed".to_string()
                };
                if !done.installed {
                    done.error = Some("安装程序已结束，但未检测到 RustDeskTiny 可执行文件".to_string());
                }
                set_component_status(&shared_clone, done);
                refresh_device_capabilities(&shared_clone).await;
            }
            Err(err) => {
                let cancelled = cancel.load(Ordering::Relaxed);
                let mut next = probe_status();
                if cancelled {
                    info!("[DesktopComponent] install cancelled by user");
                } else {
                    warn!(error = %err, "[DesktopComponent] install failed");
                    next.state = "failed".to_string();
                    next.error = Some(err.to_string());
                }
                set_component_status(&shared_clone, next);
            }
        }
    });

    Ok(starting)
}

/// 取消正在进行的下载任务（若已进入静默安装阶段则不可中断）。
pub fn cancel_install(shared: &Arc<Mutex<SharedRuntimeState>>) -> Result<DesktopComponentStatus> {
    let guard = ACTIVE_TASK.lock();
    let Some(task) = guard.as_ref() else {
        drop(guard);
        return Ok(current_or_probe_status(shared));
    };
    if !task.can_cancel.load(Ordering::Relaxed) {
        return Err(anyhow!("组件正在安装中，请等待安装完成"));
    }
    task.cancel.store(true, Ordering::Relaxed);
    drop(guard);
    Ok(shared
        .lock()
        .status
        .desktop_component
        .clone()
        .unwrap_or_else(probe_status))
}

/// 卸载已安装的 RustDeskTiny 组件并刷新设备能力。
pub async fn uninstall(shared: &Arc<Mutex<SharedRuntimeState>>) -> Result<DesktopComponentStatus> {
    if !crate::device::is_desktop_gui_edition() {
        return Err(anyhow!("{HEADLESS_UNSUPPORTED_REASON}"));
    }
    {
        let mut guard = ACTIVE_TASK.lock();
        if guard.is_some() {
            return Err(anyhow!("组件任务正在执行中，请稍后再试"));
        }
        *guard = Some(ActiveComponentTask {
            cancel: Arc::new(AtomicBool::new(false)),
            can_cancel: Arc::new(AtomicBool::new(false)),
        });
    }

    let mut updating = probe_status();
    updating.state = "uninstalling".to_string();
    updating.error = None;
    set_component_status(shared, updating);

    let result = tokio::task::spawn_blocking(uninstall_platform_component)
        .await
        .map_err(|e| anyhow!("卸载任务异常中断：{e}"))
        .and_then(|inner| inner);

    ACTIVE_TASK.lock().take();

    match result {
        Ok(()) => {
            remove_installed_record();
            let fresh = probe_status();
            set_component_status(shared, fresh.clone());
            refresh_device_capabilities(shared).await;
            Ok(fresh)
        }
        Err(err) => {
            let mut failed = probe_status();
            failed.state = "failed".to_string();
            failed.error = Some(err.to_string());
            set_component_status(shared, failed);
            Err(err)
        }
    }
}

async fn run_install_pipeline(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    target: &str,
    artifact: &ComponentArtifact,
    cancel: &Arc<AtomicBool>,
    can_cancel: &Arc<AtomicBool>,
) -> Result<()> {
    if artifact.urls.is_empty() {
        return Err(anyhow!("组件清单未配置可用下载地址"));
    }
    let downloads_dir = install_data_dir().join("downloads");
    std::fs::create_dir_all(&downloads_dir)
        .with_context(|| format!("创建下载目录失败: {}", downloads_dir.display()))?;
    let partial_path = downloads_dir.join(format!("{}.partial", artifact.filename));
    let verified_path = downloads_dir.join(&artifact.filename);

    let mut last_error: Option<anyhow::Error> = None;
    let mut downloaded = false;
    for url in &artifact.urls {
        if cancel.load(Ordering::Relaxed) {
            let _ = std::fs::remove_file(&partial_path);
            return Err(anyhow!("cancelled"));
        }
        if !url.starts_with("https://") && !url.starts_with("http://127.0.0.1") && !url.starts_with("http://localhost") {
            last_error = Some(anyhow!("拒绝非 HTTPS 下载地址: {url}"));
            continue;
        }
        info!(url, target, "[DesktopComponent] downloading RustDeskTiny");
        match download_and_verify(shared, url, &partial_path, artifact, cancel).await {
            Ok(()) => {
                downloaded = true;
                break;
            }
            Err(err) => {
                let _ = std::fs::remove_file(&partial_path);
                if cancel.load(Ordering::Relaxed) {
                    return Err(anyhow!("cancelled"));
                }
                warn!(url, error = %err, "[DesktopComponent] mirror download failed, trying next");
                last_error = Some(err);
            }
        }
    }
    if !downloaded {
        return Err(last_error.unwrap_or_else(|| anyhow!("下载 RustDeskTiny 失败")));
    }

    if verified_path.exists() {
        let _ = std::fs::remove_file(&verified_path);
    }
    std::fs::rename(&partial_path, &verified_path)
        .with_context(|| format!("重命名下载文件失败: {}", verified_path.display()))?;

    can_cancel.store(false, Ordering::Relaxed);
    update_status(shared, |status| {
        if let Some(comp) = status.desktop_component.as_mut() {
            comp.state = "installing".to_string();
        }
    });

    let install_file = verified_path.clone();
    let target_owned = target.to_string();
    let install_result = tokio::task::spawn_blocking(move || {
        install_platform_package(&target_owned, &install_file)
    })
    .await
    .map_err(|e| anyhow!("安装任务异常中断：{e}"))
    .and_then(|inner| inner);

    let _ = std::fs::remove_file(&verified_path);
    install_result
}

async fn download_and_verify(
    shared: &Arc<Mutex<SharedRuntimeState>>,
    url: &str,
    partial_path: &Path,
    artifact: &ComponentArtifact,
    cancel: &Arc<AtomicBool>,
) -> Result<()> {
    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(20))
        .timeout(Duration::from_secs(600))
        .build()
        .context("创建 HTTP 客户端失败")?;

    let mut response = client
        .get(url)
        .send()
        .await
        .with_context(|| format!("请求下载地址失败: {url}"))?;
    if !response.status().is_success() {
        return Err(anyhow!("下载服务器返回异常状态码: {}", response.status()));
    }

    let total_bytes = response.content_length().or(Some(artifact.size_bytes));
    let mut file = tokio::fs::File::create(partial_path)
        .await
        .with_context(|| format!("创建临时文件失败: {}", partial_path.display()))?;
    let mut hasher = Sha256::new();
    let mut downloaded: u64 = 0;
    let mut last_emit = Instant::now() - DOWNLOAD_PROGRESS_INTERVAL;

    while let Some(chunk) = response.chunk().await.context("读取下载数据流失败")? {
        if cancel.load(Ordering::Relaxed) {
            drop(file);
            return Err(anyhow!("cancelled"));
        }
        file.write_all(&chunk).await.context("写入临时文件失败")?;
        hasher.update(&chunk);
        downloaded += chunk.len() as u64;
        if last_emit.elapsed() >= DOWNLOAD_PROGRESS_INTERVAL {
            last_emit = Instant::now();
            update_status(shared, |status| {
                if let Some(comp) = status.desktop_component.as_mut() {
                    comp.state = "downloading".to_string();
                    comp.downloaded_bytes = downloaded;
                    comp.total_bytes = total_bytes;
                }
            });
        }
    }
    file.flush().await.context("刷新下载文件失败")?;
    drop(file);

    update_status(shared, |status| {
        if let Some(comp) = status.desktop_component.as_mut() {
            comp.state = "verifying".to_string();
            comp.downloaded_bytes = downloaded;
            comp.total_bytes = total_bytes;
        }
    });

    let actual_hex = format!("{:x}", hasher.finalize());
    verify_sha256(&actual_hex, &artifact.sha256)?;
    Ok(())
}

pub fn verify_sha256(actual_hex: &str, expected_hex: &str) -> Result<()> {
    if actual_hex.eq_ignore_ascii_case(expected_hex.trim()) {
        Ok(())
    } else {
        Err(anyhow!(
            "组件 SHA-256 校验失败：期望 {}，实际 {}",
            expected_hex.trim(),
            actual_hex
        ))
    }
}

async fn refresh_device_capabilities(shared: &Arc<Mutex<SharedRuntimeState>>) {
    let (enabled, session_gen) = {
        let state = shared.lock();
        (
            state.login_session_enabled && state.status.logged_in,
            state.auth_session_generation,
        )
    };
    if !enabled {
        return;
    }
    let mut config = match load_machine_config() {
        Ok(cfg) => cfg,
        Err(_) => return,
    };
    if let Err(err) = register_current_device_auto_checked(&mut config, || {
        shared.lock().auth_session_generation == session_gen
    })
    .await
    {
        if !crate::auth::is_stale_auth_session(&err) {
            warn!(error = %err, "[DesktopComponent] failed to refresh device capabilities after component change");
        }
    }
}

#[cfg(windows)]
fn install_platform_package(_target: &str, installer_path: &Path) -> Result<()> {
    let install_dir = install_root_dir().join("resources").join("RustDeskTiny");
    std::fs::create_dir_all(&install_dir)
        .with_context(|| format!("创建组件目录失败: {}", install_dir.display()))?;
    let output = Command::new(installer_path)
        .args(["--silent-install", "--install-dir"])
        .arg(&install_dir)
        .output()
        .with_context(|| format!("执行安装程序失败: {}", installer_path.display()))?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let stdout = String::from_utf8_lossy(&output.stdout);
        return Err(anyhow!(
            "RustDeskTiny 安装失败 (exit {:?}): {} {}",
            output.status.code(),
            stderr.trim(),
            stdout.trim()
        ));
    }
    Ok(())
}

#[cfg(windows)]
fn terminate_processes_in_managed_dir(managed_dir: &Path) -> Result<()> {
    const TH32CS_SNAPPROCESS: u32 = 0x0000_0002;
    const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
    const PROCESS_TERMINATE: u32 = 0x0001;
    const SYNCHRONIZE: u32 = 0x0010_0000;
    const INVALID_HANDLE_VALUE: isize = -1;

    #[repr(C)]
    struct ProcessEntry32W {
        dw_size: u32,
        cnt_usage: u32,
        th32_process_id: u32,
        th32_default_heap_id: usize,
        th32_module_id: u32,
        cnt_threads: u32,
        th32_parent_process_id: u32,
        pc_pri_class_base: i32,
        dw_flags: u32,
        sz_exe_file: [u16; 260],
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn CreateToolhelp32Snapshot(dw_flags: u32, th32_process_id: u32) -> isize;
        fn Process32FirstW(h_snapshot: isize, lppe: *mut ProcessEntry32W) -> i32;
        fn Process32NextW(h_snapshot: isize, lppe: *mut ProcessEntry32W) -> i32;
        fn OpenProcess(dw_desired_access: u32, b_inherit_handle: i32, dw_process_id: u32) -> isize;
        fn QueryFullProcessImageNameW(
            h_process: isize,
            dw_flags: u32,
            lp_exe_name: *mut u16,
            lpdw_size: *mut u32,
        ) -> i32;
        fn TerminateProcess(h_process: isize, u_exit_code: u32) -> i32;
        fn WaitForSingleObject(h_handle: isize, dw_milliseconds: u32) -> u32;
        fn CloseHandle(h_object: isize) -> i32;
    }

    struct HandleGuard(isize);
    impl Drop for HandleGuard {
        fn drop(&mut self) {
            if self.0 != 0 && self.0 != INVALID_HANDLE_VALUE {
                unsafe {
                    CloseHandle(self.0);
                }
            }
        }
    }

    let snapshot = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) };
    if snapshot == INVALID_HANDLE_VALUE || snapshot == 0 {
        return Err(std::io::Error::last_os_error()).context("枚举系统进程快照失败");
    }
    let _snapshot_guard = HandleGuard(snapshot);

    let self_pid = std::process::id();
    let mut entry = ProcessEntry32W {
        dw_size: std::mem::size_of::<ProcessEntry32W>() as u32,
        cnt_usage: 0,
        th32_process_id: 0,
        th32_default_heap_id: 0,
        th32_module_id: 0,
        cnt_threads: 0,
        th32_parent_process_id: 0,
        pc_pri_class_base: 0,
        dw_flags: 0,
        sz_exe_file: [0; 260],
    };

    let mut matched_pids: Vec<(u32, String)> = Vec::new();
    let mut has_entry = unsafe { Process32FirstW(snapshot, &mut entry) } != 0;
    while has_entry {
        let pid = entry.th32_process_id;
        if pid != 0 && pid != self_pid {
            let query_handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
            if query_handle != 0 && query_handle != INVALID_HANDLE_VALUE {
                let _query_guard = HandleGuard(query_handle);
                let mut buf = vec![0u16; 1024];
                let mut len = buf.len() as u32;
                if unsafe {
                    QueryFullProcessImageNameW(query_handle, 0, buf.as_mut_ptr(), &mut len)
                } != 0
                {
                    let exe_path = String::from_utf16_lossy(&buf[..len as usize]);
                    if path_is_within_managed_dir(&exe_path, managed_dir) {
                        matched_pids.push((pid, exe_path));
                    }
                }
            }
        }
        has_entry = unsafe { Process32NextW(snapshot, &mut entry) } != 0;
    }

    for (pid, exe_path) in matched_pids {
        let term_handle = unsafe { OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, 0, pid) };
        if term_handle == 0 || term_handle == INVALID_HANDLE_VALUE {
            let err = std::io::Error::last_os_error();
            // 进程可能在快照后已自行退出（ERROR_INVALID_PARAMETER = 87）
            if err.raw_os_error() == Some(87) {
                continue;
            }
            return Err(err).with_context(|| {
                format!("打开托管 RustDeskTiny 进程失败 (pid={pid}, path={exe_path})")
            });
        }
        let _term_guard = HandleGuard(term_handle);
        if unsafe { TerminateProcess(term_handle, 1) } == 0 {
            let err = std::io::Error::last_os_error();
            // ERROR_ACCESS_DENIED 在进程正退出时可能出现，先等待确认是否已退出
            if unsafe { WaitForSingleObject(term_handle, 2000) } != 0 {
                return Err(err).with_context(|| {
                    format!("结束托管 RustDeskTiny 进程失败 (pid={pid}, path={exe_path})")
                });
            }
        } else {
            let _ = unsafe { WaitForSingleObject(term_handle, 5000) };
        }
        info!(pid, path = %exe_path, "[DesktopComponent] terminated managed RustDeskTiny process");
    }
    Ok(())
}

#[cfg(windows)]
fn uninstall_platform_component() -> Result<()> {
    use windows_service::service::{ServiceAccess, ServiceState};
    use windows_service::service_manager::{ServiceManager, ServiceManagerAccess};

    const ERROR_SERVICE_DOES_NOT_EXIST: i32 = 1060;
    const ERROR_SERVICE_NOT_ACTIVE: i32 = 1062;
    const ERROR_SERVICE_MARKED_FOR_DELETE: i32 = 1072;

    let managed_dir = managed_tiny_dir();
    let manager = ServiceManager::local_computer(None::<&str>, ServiceManagerAccess::CONNECT)
        .context("连接 Windows 服务管理器失败")?;

    for name in MANAGED_TINY_SERVICE_NAMES {
        let service = match manager.open_service(
            name,
            ServiceAccess::QUERY_CONFIG
                | ServiceAccess::QUERY_STATUS
                | ServiceAccess::STOP
                | ServiceAccess::DELETE,
        ) {
            Ok(service) => service,
            Err(windows_service::Error::Winapi(ref io))
                if io.raw_os_error() == Some(ERROR_SERVICE_DOES_NOT_EXIST) =>
            {
                continue;
            }
            Err(err) => {
                return Err(err).with_context(|| format!("打开服务 {name} 失败"));
            }
        };

        let config = service
            .query_config()
            .with_context(|| format!("查询服务 {name} 配置失败"))?;
        let bin_path = config.executable_path.to_string_lossy().into_owned();
        if !path_is_within_managed_dir(&bin_path, &managed_dir) {
            info!(
                service = name,
                bin_path = %bin_path,
                managed_dir = %managed_dir.display(),
                "[DesktopComponent] skipping unmanaged RustDesk service outside managed directory"
            );
            continue;
        }

        let status = service
            .query_status()
            .with_context(|| format!("查询托管服务 {name} 状态失败"))?;
        if !matches!(
            status.current_state,
            ServiceState::Stopped | ServiceState::StopPending
        ) {
            if let Err(err) = service.stop() {
                let not_active = matches!(
                    err,
                    windows_service::Error::Winapi(ref io)
                        if io.raw_os_error() == Some(ERROR_SERVICE_NOT_ACTIVE)
                );
                if !not_active {
                    return Err(err).with_context(|| format!("停止托管服务 {name} 失败"));
                }
            }
        }

        let stop_deadline = Instant::now() + Duration::from_secs(15);
        while Instant::now() < stop_deadline {
            let stopped = service
                .query_status()
                .map(|s| s.current_state == ServiceState::Stopped)
                .unwrap_or(true);
            if stopped {
                break;
            }
            std::thread::sleep(Duration::from_millis(200));
        }

        if let Err(err) = service.delete() {
            let marked = matches!(
                err,
                windows_service::Error::Winapi(ref io)
                    if io.raw_os_error() == Some(ERROR_SERVICE_MARKED_FOR_DELETE)
            );
            if !marked {
                return Err(err).with_context(|| format!("删除托管服务 {name} 失败"));
            }
        }
        info!(service = name, bin_path = %bin_path, "[DesktopComponent] removed managed RustDeskTiny service");
    }

    terminate_processes_in_managed_dir(&managed_dir)?;

    if managed_dir.exists() {
        let mut last_err = None;
        for attempt in 0..3 {
            match std::fs::remove_dir_all(&managed_dir) {
                Ok(()) => {
                    last_err = None;
                    break;
                }
                Err(err) => {
                    last_err = Some(err);
                    if attempt < 2 {
                        std::thread::sleep(Duration::from_millis(300));
                    }
                }
            }
        }
        if let Some(err) = last_err {
            return Err(err)
                .with_context(|| format!("删除组件目录失败: {}", managed_dir.display()));
        }
    }
    Ok(())
}

#[cfg(target_os = "linux")]
fn install_platform_package(target: &str, pkg_path: &Path) -> Result<()> {
    let is_rpm = target.ends_with("-rpm")
        || pkg_path
            .extension()
            .and_then(|e| e.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("rpm"));

    let output = if is_rpm {
        if Command::new("dnf").arg("--version").output().is_ok() {
            Command::new("dnf")
                .args(["install", "-y", "--setopt=install_weak_deps=False"])
                .arg(pkg_path)
                .output()
                .context("执行 dnf 安装 RustDeskTiny RPM 失败")?
        } else if Command::new("yum").arg("--version").output().is_ok() {
            Command::new("yum")
                .args(["localinstall", "-y"])
                .arg(pkg_path)
                .output()
                .context("执行 yum 安装 RustDeskTiny RPM 失败")?
        } else {
            Command::new("rpm")
                .args(["-Uvh", "--replacepkgs"])
                .arg(pkg_path)
                .output()
                .context("执行 rpm 安装 RustDeskTiny RPM 失败")?
        }
    } else if Command::new("apt-get").arg("--version").output().is_ok() {
        Command::new("apt-get")
            .env("DEBIAN_FRONTEND", "noninteractive")
            .args(["install", "-y", "--reinstall"])
            .arg(pkg_path)
            .output()
            .context("执行 apt-get 安装 RustDeskTiny DEB 失败")?
    } else {
        Command::new("dpkg")
            .args(["-i"])
            .arg(pkg_path)
            .output()
            .context("执行 dpkg 安装 RustDeskTiny DEB 失败")?
    };
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let stdout = String::from_utf8_lossy(&output.stdout);
        let kind = if is_rpm { "RPM" } else { "DEB" };
        return Err(anyhow!(
            "Linux RustDeskTiny {kind} 安装失败: {} {}",
            stderr.trim(),
            stdout.trim()
        ));
    }
    let _ = std::fs::remove_file("/usr/bin/rustdesk");
    let _ = std::os::unix::fs::symlink("/usr/share/rustdesk/rustdesk", "/usr/bin/rustdesk");
    let unit_src = Path::new("/usr/share/rustdesk/files/systemd/rustdesk.service");
    let unit_dst = Path::new("/lib/systemd/system/rustdesk.service");
    if unit_src.is_file() {
        if let Ok(content) = std::fs::read_to_string(unit_src) {
            let patched = content.replace("pkill", "/usr/bin/pkill");
            let _ = std::fs::write(unit_dst, patched);
        }
        let _ = Command::new("systemctl").arg("daemon-reload").status();
        let _ = Command::new("systemctl")
            .args(["enable", "--now", "rustdesk.service"])
            .status();
    }
    Ok(())
}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
fn run_component_command(command: &mut Command, action: &str) -> Result<()> {
    let output = command.output().with_context(|| action.to_string())?;
    if !output.status.success() {
        return Err(anyhow!(
            "{action} (exit {:?}): {} {}",
            output.status.code(),
            String::from_utf8_lossy(&output.stderr).trim(),
            String::from_utf8_lossy(&output.stdout).trim()
        ));
    }
    Ok(())
}

#[cfg(target_os = "linux")]
fn uninstall_platform_component() -> Result<()> {
    if detect_linux_package_format() == "rpm" {
        let mut installed = None;
        for package in ["rustdesk", "RustDesk", "rustdesktiny", "RustDeskTiny"] {
            if Command::new("rpm")
                .args(["-q", package])
                .output()
                .context("查询 RustDeskTiny RPM 失败")?
                .status
                .success()
            {
                installed = Some(package);
                break;
            }
        }
        let package = installed.ok_or_else(|| anyhow!("未找到已安装的 RustDeskTiny RPM"))?;
        if Command::new("dnf").arg("--version").output().is_ok() {
            run_component_command(
                Command::new("dnf").args(["remove", "-y", package]),
                "卸载 RustDeskTiny RPM 失败",
            )?;
        } else if Command::new("yum").arg("--version").output().is_ok() {
            run_component_command(
                Command::new("yum").args(["remove", "-y", package]),
                "卸载 RustDeskTiny RPM 失败",
            )?;
        } else {
            run_component_command(
                Command::new("rpm").args(["-e", package]),
                "卸载 RustDeskTiny RPM 失败",
            )?;
        }
    } else {
        let mut installed = None;
        for package in ["rustdesk", "rustdesktiny"] {
            if Command::new("dpkg-query")
                .args(["-W", "-f=${Status}", package])
                .output()
                .ok()
                .is_some_and(|out| {
                    out.status.success()
                        && String::from_utf8_lossy(&out.stdout).contains("installed")
                })
            {
                installed = Some(package);
                break;
            }
        }
        let package = installed.unwrap_or("rustdesk");
        if Command::new("apt-get").arg("--version").output().is_ok() {
            run_component_command(
                Command::new("apt-get")
                    .env("DEBIAN_FRONTEND", "noninteractive")
                    .args(["remove", "-y", package]),
                "卸载 RustDeskTiny DEB 失败",
            )?;
        } else {
            run_component_command(
                Command::new("dpkg").args(["-r", package]),
                "卸载 RustDeskTiny DEB 失败",
            )?;
        }
    }
    for service in ["rustdesk.service", "rustdesktiny.service"] {
        let unit_path = format!("/lib/systemd/system/{service}");
        if Path::new(&unit_path).is_file() {
            let _ = Command::new("systemctl")
                .args(["disable", "--now", service])
                .output();
        }
    }
    for path in [
        "/lib/systemd/system/rustdesk.service",
        "/usr/lib/systemd/system/rustdesk.service",
        "/usr/bin/rustdesk",
        "/lib/systemd/system/rustdesktiny.service",
        "/usr/bin/rustdesktiny",
    ] {
        if let Err(error) = std::fs::remove_file(path) {
            if error.kind() != std::io::ErrorKind::NotFound {
                return Err(error.into());
            }
        }
    }
    run_component_command(
        Command::new("systemctl").arg("daemon-reload"),
        "刷新组件服务失败",
    )?;
    Ok(())
}

#[cfg(any(target_os = "macos", test))]
struct StageCleanupGuard<F: FnOnce(&Path)> {
    stage_dir: PathBuf,
    mounted_dir: Option<PathBuf>,
    detach: Option<F>,
}

#[cfg(any(target_os = "macos", test))]
impl<F: FnOnce(&Path)> StageCleanupGuard<F> {
    fn new(stage_dir: PathBuf, detach: F) -> Self {
        Self {
            stage_dir,
            mounted_dir: None,
            detach: Some(detach),
        }
    }

    fn set_mounted(&mut self, mount_point: PathBuf) {
        self.mounted_dir = Some(mount_point);
    }
}

#[cfg(any(target_os = "macos", test))]
impl<F: FnOnce(&Path)> Drop for StageCleanupGuard<F> {
    fn drop(&mut self) {
        if let (Some(dir), Some(detach)) = (self.mounted_dir.take(), self.detach.take()) {
            detach(&dir);
        }
        let _ = std::fs::remove_dir_all(&self.stage_dir);
    }
}

#[cfg(any(target_os = "macos", test))]
struct DirCleanupGuard {
    path: Option<PathBuf>,
}

#[cfg(any(target_os = "macos", test))]
impl DirCleanupGuard {
    fn new(path: PathBuf) -> Self {
        Self { path: Some(path) }
    }

    fn disarm(&mut self) {
        self.path = None;
    }
}

#[cfg(any(target_os = "macos", test))]
impl Drop for DirCleanupGuard {
    fn drop(&mut self) {
        if let Some(path) = self.path.take() {
            let _ = std::fs::remove_dir_all(&path);
        }
    }
}

#[cfg(any(target_os = "macos", test))]
fn validate_macos_app_bundle(app_dir: &Path) -> Result<()> {
    if !app_dir.join("Contents/MacOS/RustDesk").is_file()
        || !app_dir.join("Contents/MacOS/service").is_file()
    {
        return Err(anyhow!("RustDesk.app 缺少核心可执行文件"));
    }
    Ok(())
}

/// 将已就绪的同卷新目录原子替换到目标目录：
/// 先把旧目录移至备份路径，再移入新目录；移入失败时回滚旧目录，替换成功后再清理备份目录。
#[cfg(any(target_os = "macos", test))]
fn replace_dir_atomically(target_dir: &Path, staged_new_dir: &Path, backup_dir: &Path) -> Result<()> {
    replace_dir_atomically_with(target_dir, staged_new_dir, backup_dir, |from, to| {
        std::fs::rename(from, to)
    })
}

#[cfg(any(target_os = "macos", test))]
fn replace_dir_atomically_with<F>(
    target_dir: &Path,
    staged_new_dir: &Path,
    backup_dir: &Path,
    mut rename_fn: F,
) -> Result<()>
where
    F: FnMut(&Path, &Path) -> std::io::Result<()>,
{
    if !staged_new_dir.is_dir() {
        return Err(anyhow!(
            "待替换的新目录不存在: {}",
            staged_new_dir.display()
        ));
    }
    if backup_dir.exists() {
        std::fs::remove_dir_all(backup_dir)
            .with_context(|| format!("清理残留备份目录失败: {}", backup_dir.display()))?;
    }

    let had_existing = target_dir.exists();
    if had_existing {
        rename_fn(target_dir, backup_dir).with_context(|| {
            format!(
                "备份旧目录失败 ({} -> {})",
                target_dir.display(),
                backup_dir.display()
            )
        })?;
    }

    if let Err(swap_err) = rename_fn(staged_new_dir, target_dir) {
        if had_existing {
            if let Err(rollback_err) = rename_fn(backup_dir, target_dir) {
                return Err(anyhow!(
                    "替换目录失败 ({} -> {}): {swap_err}；且回滚旧版本失败（备份保留在 {}）: {rollback_err}",
                    staged_new_dir.display(),
                    target_dir.display(),
                    backup_dir.display()
                ));
            }
            return Err(anyhow!(
                "替换目录失败 ({} -> {}): {swap_err}（已恢复旧版本）",
                staged_new_dir.display(),
                target_dir.display()
            ));
        }
        return Err(anyhow!(
            "移入新目录失败 ({} -> {}): {swap_err}",
            staged_new_dir.display(),
            target_dir.display()
        ));
    }

    if had_existing {
        if let Err(err) = std::fs::remove_dir_all(backup_dir) {
            warn!(
                backup = %backup_dir.display(),
                error = %err,
                "删除旧版本备份目录失败"
            );
        }
    }
    Ok(())
}

#[cfg(target_os = "macos")]
const MACOS_DAEMON_SERVICE: &str = "system/com.carriez.RustDesk_service";
#[cfg(target_os = "macos")]
const MACOS_DAEMON_PLIST: &str = "/Library/LaunchDaemons/com.carriez.RustDesk_service.plist";
#[cfg(target_os = "macos")]
const MACOS_AGENT_PLIST: &str = "/Library/LaunchAgents/com.carriez.RustDesk_server.plist";

#[cfg(target_os = "macos")]
fn restore_stopped_macos_services(stopped_daemon: bool, stopped_agent_uid: Option<&str>) {
    if stopped_daemon && Path::new(MACOS_DAEMON_PLIST).is_file() {
        let _ = Command::new("/bin/launchctl")
            .args(["enable", MACOS_DAEMON_SERVICE])
            .output();
        let _ = Command::new("/bin/launchctl")
            .args(["bootstrap", "system", MACOS_DAEMON_PLIST])
            .output();
    }
    if let Some(uid) = stopped_agent_uid {
        if Path::new(MACOS_AGENT_PLIST).is_file() {
            let _ = Command::new("/bin/launchctl")
                .args([
                    "asuser",
                    uid,
                    "/bin/launchctl",
                    "enable",
                    &format!("gui/{uid}/com.carriez.RustDesk_server"),
                ])
                .output();
            let _ = Command::new("/bin/launchctl")
                .args([
                    "asuser",
                    uid,
                    "/bin/launchctl",
                    "bootstrap",
                    &format!("gui/{uid}"),
                    MACOS_AGENT_PLIST,
                ])
                .output();
        }
    }
}

#[cfg(target_os = "macos")]
fn install_platform_package(_target: &str, pkg_path: &Path) -> Result<()> {
    let target_app = Path::new("/Applications/RustDesk.app");
    let unique = format!(
        "{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or_default()
    );
    let staged_new_app = PathBuf::from(format!("/Applications/.RustDesk.app.new-{unique}"));
    let backup_old_app = PathBuf::from(format!("/Applications/.RustDesk.app.old-{unique}"));
    let mut staged_app_guard = DirCleanupGuard::new(staged_new_app.clone());

    // 先解压/挂载并拷贝到 /Applications 同卷临时目录完成校验；
    // 作用域退出或任何 `?` 提前返回时由 StageCleanupGuard 必然卸载 DMG 并清理暂存目录。
    {
        let stage = install_data_dir()
            .join("downloads")
            .join(format!("rustdesk-stage-{unique}"));
        let _ = std::fs::remove_dir_all(&stage);
        std::fs::create_dir_all(&stage).context("创建 macOS 暂存目录失败")?;
        let mut stage_guard = StageCleanupGuard::new(stage.clone(), |dir| {
            let _ = Command::new("/usr/bin/hdiutil")
                .args(["detach", "-force"])
                .arg(dir)
                .output();
        });

        let is_dmg = pkg_path
            .extension()
            .and_then(|e| e.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("dmg"));

        let extracted_app = if is_dmg {
            let mount_point = stage.join("mnt");
            std::fs::create_dir_all(&mount_point).context("创建 DMG 挂载目录失败")?;
            let attach = Command::new("/usr/bin/hdiutil")
                .args(["attach", "-nobrowse", "-readonly", "-mountpoint"])
                .arg(&mount_point)
                .arg(pkg_path)
                .output()
                .context("挂载 RustDesk.dmg 失败")?;
            if !attach.status.success() {
                return Err(anyhow!(
                    "hdiutil 挂载失败: {}",
                    String::from_utf8_lossy(&attach.stderr).trim()
                ));
            }
            stage_guard.set_mounted(mount_point.clone());
            mount_point.join("RustDesk.app")
        } else {
            let unpack = Command::new("/usr/bin/ditto")
                .args(["-x", "-k"])
                .arg(pkg_path)
                .arg(&stage)
                .output()
                .context("解压 RustDesk.app 失败")?;
            if !unpack.status.success() {
                return Err(anyhow!(
                    "ditto 解压失败: {}",
                    String::from_utf8_lossy(&unpack.stderr).trim()
                ));
            }
            stage.join("RustDesk.app")
        };

        validate_macos_app_bundle(&extracted_app).context("解压后的 RustDesk.app 校验失败")?;

        let copy = Command::new("/usr/bin/ditto")
            .arg(&extracted_app)
            .arg(&staged_new_app)
            .output()
            .context("拷贝新版本 RustDesk.app 到同卷临时目录失败")?;
        if !copy.status.success() {
            return Err(anyhow!(
                "拷贝 RustDesk.app 失败: {}",
                String::from_utf8_lossy(&copy.stderr).trim()
            ));
        }
        validate_macos_app_bundle(&staged_new_app)
            .context("同卷临时目录中的 RustDesk.app 校验失败")?;
        let _ = Command::new("/usr/bin/xattr")
            .args(["-dr", "com.apple.quarantine"])
            .arg(&staged_new_app)
            .output();
    }

    let console = Command::new("/usr/bin/stat")
        .args(["-f", "%u", "/dev/console"])
        .output()
        .context("查询 macOS 控制台用户失败")?;
    if !console.status.success() {
        return Err(anyhow!("查询 macOS 控制台用户失败"));
    }
    let uid = String::from_utf8_lossy(&console.stdout).trim().to_string();
    let console_uid = if uid.parse::<u32>().ok().filter(|uid| *uid != 0).is_some() {
        Some(uid)
    } else {
        None
    };

    let mut stopped_daemon = false;
    let mut stopped_agent_uid: Option<String> = None;

    if Command::new("/bin/launchctl")
        .args(["print", MACOS_DAEMON_SERVICE])
        .output()
        .context("查询 RustDesk 服务失败")?
        .status
        .success()
    {
        run_component_command(
            Command::new("/bin/launchctl").args(["bootout", MACOS_DAEMON_SERVICE]),
            "停止 RustDesk 服务失败",
        )?;
        stopped_daemon = true;
    }

    if let Some(uid) = &console_uid {
        let agent_service = format!("gui/{uid}/com.carriez.RustDesk_server");
        let query = Command::new("/bin/launchctl")
            .args(["print", &agent_service])
            .output()
            .context("查询 RustDesk 用户服务失败");
        match query {
            Ok(out) if out.status.success() => {
                if let Err(err) = run_component_command(
                    Command::new("/bin/launchctl").args(["bootout", &agent_service]),
                    "停止 RustDesk 用户服务失败",
                ) {
                    restore_stopped_macos_services(stopped_daemon, None);
                    return Err(err);
                }
                stopped_agent_uid = Some(uid.clone());
            }
            Ok(_) => {}
            Err(err) => {
                restore_stopped_macos_services(stopped_daemon, None);
                return Err(err);
            }
        }
    }

    if let Err(err) = replace_dir_atomically(target_app, &staged_new_app, &backup_old_app) {
        restore_stopped_macos_services(stopped_daemon, stopped_agent_uid.as_deref());
        return Err(err);
    }
    staged_app_guard.disarm();

    let daemon_plist = MACOS_DAEMON_PLIST;
    let agent_plist = MACOS_AGENT_PLIST;
    let daemon_xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
    <dict>
        <key>Label</key>
        <string>com.carriez.RustDesk_service</string>
        <key>AssociatedBundleIdentifiers</key>
        <string>com.carriez.rustdesk</string>
        <key>KeepAlive</key>
        <true/>
        <key>ThrottleInterval</key>
        <integer>1</integer>
        <key>ProgramArguments</key>
        <array>
            <string>/bin/sh</string>
            <string>-c</string>
            <string>/Applications/RustDesk.app/Contents/MacOS/service</string>
        </array>
        <key>RunAtLoad</key>
        <true/>
        <key>WorkingDirectory</key>
        <string>/Applications/RustDesk.app/Contents/MacOS/</string>
        <key>StandardErrorPath</key>
        <string>/var/log/rustdesk_service.err</string>
        <key>StandardOutPath</key>
        <string>/var/log/rustdesk_service.out</string>
    </dict>
</plist>
"#;
    let agent_xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
    <dict>
        <key>Label</key>
        <string>com.carriez.RustDesk_server</string>
        <key>AssociatedBundleIdentifiers</key>
        <string>com.carriez.rustdesk</string>
        <key>LimitLoadToSessionType</key>
        <array>
            <string>LoginWindow</string>
            <string>Aqua</string>
        </array>
        <key>KeepAlive</key>
        <dict>
            <key>SuccessfulExit</key>
            <false/>
            <key>AfterInitialDemand</key>
            <false/>
        </dict>
        <key>ThrottleInterval</key>
        <integer>1</integer>
        <key>RunAtLoad</key>
        <true/>
        <key>ProgramArguments</key>
        <array>
            <string>/Applications/RustDesk.app/Contents/MacOS/RustDesk</string>
            <string>--server</string>
        </array>
        <key>WorkingDirectory</key>
        <string>/Applications/RustDesk.app/Contents/MacOS/</string>
        <key>ProcessType</key>
        <string>Interactive</string>
    </dict>
</plist>
"#;
    std::fs::write(daemon_plist, daemon_xml).context("写入 LaunchDaemon plist 失败")?;
    std::fs::write(agent_plist, agent_xml).context("写入 LaunchAgent plist 失败")?;
    run_component_command(
        Command::new("/usr/sbin/chown").args(["root:wheel", daemon_plist, agent_plist]),
        "设置组件所有者失败",
    )?;
    run_component_command(
        Command::new("/bin/chmod").args(["644", daemon_plist, agent_plist]),
        "设置组件权限失败",
    )?;
    run_component_command(
        Command::new("/bin/launchctl").args(["enable", "system/com.carriez.RustDesk_service"]),
        "启用组件服务失败",
    )?;
    run_component_command(
        Command::new("/bin/launchctl").args(["bootstrap", "system", daemon_plist]),
        "启动组件服务失败",
    )?;
    if let Some(uid) = console_uid {
        run_component_command(
            Command::new("/bin/launchctl").args([
                "asuser",
                &uid,
                "/bin/launchctl",
                "enable",
                &format!("gui/{uid}/com.carriez.RustDesk_server"),
            ]),
            "启用组件用户服务失败",
        )?;
        run_component_command(
            Command::new("/bin/launchctl").args([
                "asuser",
                &uid,
                "/bin/launchctl",
                "bootstrap",
                &format!("gui/{uid}"),
                agent_plist,
            ]),
            "启动组件用户服务失败",
        )?;
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn uninstall_platform_component() -> Result<()> {
    for daemon in [
        "system/com.carriez.RustDesk_service",
        "system/com.carriez.RustDeskTiny_service",
    ] {
        let _ = Command::new("/bin/launchctl")
            .args(["bootout", daemon])
            .output();
    }
    if let Ok(out) = Command::new("/usr/bin/stat")
        .args(["-f", "%u", "/dev/console"])
        .output()
    {
        let uid = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !uid.is_empty() && uid != "0" {
            for agent in ["com.carriez.RustDesk_server", "com.carriez.RustDeskTiny_server"] {
                let _ = Command::new("/bin/launchctl")
                    .args([
                        "asuser",
                        &uid,
                        "/bin/launchctl",
                        "bootout",
                        &format!("gui/{uid}/{agent}"),
                    ])
                    .output();
            }
        }
    }
    for plist in [
        "/Library/LaunchDaemons/com.carriez.RustDesk_service.plist",
        "/Library/LaunchAgents/com.carriez.RustDesk_server.plist",
        "/Library/LaunchDaemons/com.carriez.RustDeskTiny_service.plist",
        "/Library/LaunchAgents/com.carriez.RustDeskTiny_server.plist",
    ] {
        let _ = std::fs::remove_file(plist);
    }
    let target_app = Path::new("/Applications/RustDesk.app");
    if target_app.exists() {
        std::fs::remove_dir_all(target_app).context("删除 /Applications/RustDesk.app 失败")?;
    }
    Ok(())
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
fn install_platform_package(_target: &str, _path: &Path) -> Result<()> {
    Err(anyhow!("当前平台不支持按需安装 RustDeskTiny"))
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
fn uninstall_platform_component() -> Result<()> {
    Err(anyhow!("当前平台不支持卸载 RustDeskTiny"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn idle_cancel_returns_and_failed_status_survives_polling() {
        let shared = Arc::new(Mutex::new(SharedRuntimeState::default()));
        assert!(cancel_install(&shared).is_ok());
        let mut failed = probe_status();
        failed.state = "failed".into();
        failed.error = Some("download unavailable".into());
        set_component_status(&shared, failed);
        for _ in 0..2 {
            let snapshot = current_or_probe_status(&shared);
            assert_eq!(snapshot.state, "failed");
            assert_eq!(snapshot.error.as_deref(), Some("download unavailable"));
        }
    }

    #[test]
    fn component_command_failure_preserves_exit_code_and_diagnostic() {
        #[cfg(windows)]
        let mut command = Command::new("cmd.exe");
        #[cfg(windows)]
        command.args(["/C", "echo package manager busy 1>&2 & exit /b 23"]);
        #[cfg(not(windows))]
        let mut command = Command::new("sh");
        #[cfg(not(windows))]
        command.args(["-c", "echo 'package manager busy' >&2; exit 23"]);
        let error = run_component_command(&mut command, "uninstall failed")
            .unwrap_err()
            .to_string();
        assert!(error.contains("23") && error.contains("package manager busy"));
    }

    #[test]
    fn default_manifest_contains_all_pinned_desktop_targets() {
        let manifest = default_manifest();
        for target in [
            "windows-x64",
            "windows-win7-x64",
            "linux-amd64-deb",
            "linux-arm64-deb",
            "linux-amd64-rpm",
            "linux-arm64-rpm",
            "macos-x86_64",
            "macos-aarch64",
        ] {
            let entry = manifest
                .get(target)
                .unwrap_or_else(|| panic!("missing manifest entry for {target}"));
            assert_eq!(entry.sha256.len(), 64, "invalid sha256 length for {target}");
            assert!(!entry.urls.is_empty(), "missing urls for {target}");
            assert!(entry.size_bytes > 1_000_000, "unexpected size for {target}");
        }
        assert!(resolve_artifact("linux-amd64-deb").is_some());
    }

    #[test]
    fn linux_component_target_separates_gui_deb_rpm_arm_and_headless() {
        assert_eq!(resolve_linux_component_target("x86_64", true, "deb"), "linux-amd64-deb");
        assert_eq!(resolve_linux_component_target("x86_64", true, "rpm"), "linux-amd64-rpm");
        assert_eq!(resolve_linux_component_target("aarch64", true, "deb"), "linux-arm64-deb");
        assert_eq!(resolve_linux_component_target("aarch64", true, "rpm"), "linux-arm64-rpm");
        assert_eq!(resolve_linux_component_target("x86_64", false, "deb"), "linux-headless");
        assert_eq!(resolve_linux_component_target("aarch64", false, "rpm"), "linux-headless");
    }

    #[test]
    fn desktop_gui_edition_gate_blocks_headless_and_docker_targets() {
        use crate::device::is_desktop_gui_edition_for;
        assert!(is_desktop_gui_edition_for(Some("linux-gui-x64"), None, "linux"));
        assert!(is_desktop_gui_edition_for(Some("linux-gui-aarch64"), None, "linux"));
        assert!(!is_desktop_gui_edition_for(Some("linux-headless-x64"), None, "linux"));
        assert!(!is_desktop_gui_edition_for(Some("linux-headless-aarch64"), None, "linux"));
        assert!(!is_desktop_gui_edition_for(Some("linux-docker-x64"), None, "linux"));
        assert!(!is_desktop_gui_edition_for(Some("linux-docker-aarch64"), None, "linux"));
        assert!(!is_desktop_gui_edition_for(None, None, "linux"));
        assert!(is_desktop_gui_edition_for(None, None, "windows"));
        assert!(is_desktop_gui_edition_for(None, None, "macos"));
    }

    #[test]
    fn sha256_verification_accepts_case_insensitive_match_and_rejects_mismatch() {
        assert!(verify_sha256(
            "58ec1fc928c52b26473a2e7df14c7c0250edcfa754c3138142330065f2d46a71",
            "58EC1FC928C52B26473A2E7DF14C7C0250EDCFA754C3138142330065F2D46A71"
        )
        .is_ok());
        assert!(verify_sha256("deadbeef", "58ec1fc9").is_err());
    }

    #[test]
    fn probe_status_reports_consistent_target_and_state() {
        let status = probe_status();
        assert_eq!(status.target, current_component_target());
        assert!(matches!(
            status.state.as_str(),
            "installed" | "not_installed" | "unsupported"
        ));
    }

    #[test]
    fn apply_mirrors_prepends_configured_mirrors_and_preserves_origin_fallback() {
        let origin = "https://github.com/p2premote/RustDeskTiny/releases/download/1.5.2/RustDeskTiny-install.exe";
        let mut artifact = ComponentArtifact {
            version: "1.5.2".to_string(),
            filename: "RustDeskTiny-install.exe".to_string(),
            size_bytes: 1024,
            sha256: "a".repeat(64),
            urls: vec![origin.to_string()],
        };
        let mirrors = vec![
            "https://gh-proxy.org/".to_string(),
            "https://ghfast.top".to_string(),
            "https://custom.mirror/{url}".to_string(),
        ];
        apply_mirrors_to_artifact(&mut artifact, &mirrors);
        assert_eq!(
            artifact.urls,
            vec![
                format!("https://gh-proxy.org/{origin}"),
                format!("https://ghfast.top/{origin}"),
                format!("https://custom.mirror/{origin}"),
                origin.to_string(),
            ]
        );
    }

    #[test]
    fn replace_dir_atomically_succeeds_and_cleans_backup() {
        let root = std::env::temp_dir().join(format!(
            "p2p-dir-replace-ok-{}",
            uuid::Uuid::new_v4().simple()
        ));
        let target = root.join("RustDesk.app");
        let staged = root.join(".RustDesk.app.new");
        let backup = root.join(".RustDesk.app.old");
        std::fs::create_dir_all(&target).unwrap();
        std::fs::create_dir_all(&staged).unwrap();
        std::fs::write(target.join("version.txt"), "old").unwrap();
        std::fs::write(staged.join("version.txt"), "new").unwrap();

        let mut staged_guard = DirCleanupGuard::new(staged.clone());
        replace_dir_atomically(&target, &staged, &backup).unwrap();
        staged_guard.disarm();
        drop(staged_guard);

        assert_eq!(
            std::fs::read_to_string(target.join("version.txt")).unwrap(),
            "new"
        );
        assert!(!staged.exists());
        assert!(!backup.exists());

        // 验证 disarm 后不会删除仍存在的目录
        let keep_dir = root.join("keep");
        std::fs::create_dir_all(&keep_dir).unwrap();
        {
            let mut keep_guard = DirCleanupGuard::new(keep_dir.clone());
            keep_guard.disarm();
        }
        assert!(keep_dir.is_dir());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn replace_dir_atomically_rolls_back_old_dir_when_swap_fails() {
        let root = std::env::temp_dir().join(format!(
            "p2p-dir-replace-rollback-{}",
            uuid::Uuid::new_v4().simple()
        ));
        let target = root.join("RustDesk.app");
        let staged = root.join(".RustDesk.app.new");
        let backup = root.join(".RustDesk.app.old");
        std::fs::create_dir_all(&target).unwrap();
        std::fs::create_dir_all(&staged).unwrap();
        std::fs::write(target.join("version.txt"), "old-v1").unwrap();
        std::fs::write(staged.join("version.txt"), "new-v2").unwrap();

        let err = replace_dir_atomically_with(&target, &staged, &backup, |from, to| {
            if from == staged.as_path() && to == target.as_path() {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::PermissionDenied,
                    "simulated swap failure",
                ));
            }
            std::fs::rename(from, to)
        })
        .unwrap_err();

        assert!(err.to_string().contains("已恢复旧版本"));
        assert_eq!(
            std::fs::read_to_string(target.join("version.txt")).unwrap(),
            "old-v1"
        );
        assert!(!backup.exists());
        assert!(staged.exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn stage_and_dir_cleanup_guards_run_on_early_error_return() {
        let root = std::env::temp_dir().join(format!(
            "p2p-stage-guard-{}",
            uuid::Uuid::new_v4().simple()
        ));
        let stage = root.join("stage");
        let mount_point = stage.join("mnt");
        let staged_new = root.join(".RustDesk.app.new");
        std::fs::create_dir_all(&mount_point).unwrap();
        std::fs::create_dir_all(&staged_new).unwrap();
        std::fs::write(staged_new.join("marker"), "partial").unwrap();

        let detached = Arc::new(AtomicBool::new(false));
        let stage_existed_during_detach = Arc::new(AtomicBool::new(false));

        let run = || -> Result<()> {
            let _staged_guard = DirCleanupGuard::new(staged_new.clone());
            let detached_clone = Arc::clone(&detached);
            let existed_clone = Arc::clone(&stage_existed_during_detach);
            let stage_for_check = stage.clone();
            let mut stage_guard = StageCleanupGuard::new(stage.clone(), move |dir| {
                assert_eq!(dir, mount_point.as_path());
                existed_clone.store(stage_for_check.exists(), Ordering::SeqCst);
                detached_clone.store(true, Ordering::SeqCst);
            });
            stage_guard.set_mounted(stage.join("mnt"));
            // 模拟命令执行中途通过 `?` 提前返回错误
            validate_macos_app_bundle(&staged_new)?;
            Ok(())
        };

        assert!(run().is_err());
        assert!(detached.load(Ordering::SeqCst));
        assert!(stage_existed_during_detach.load(Ordering::SeqCst));
        assert!(!stage.exists());
        assert!(!staged_new.exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn managed_windows_path_matching_isolates_managed_tiny_from_standalone_rustdesk() {
        let managed_dir = Path::new(r"C:\Program Files\p2pRemote\resources\RustDeskTiny");

        // 托管目录下的各种路径格式应匹配
        assert!(path_is_within_managed_dir(
            r"C:\Program Files\p2pRemote\resources\RustDeskTiny\rustdesk.exe",
            managed_dir
        ));
        assert!(path_is_within_managed_dir(
            r#""C:\Program Files\p2pRemote\resources\RustDeskTiny\rustdesk.exe" --service"#,
            managed_dir
        ));
        assert!(path_is_within_managed_dir(
            r"C:\Program Files\p2pRemote\resources\RustDeskTiny\RustDeskTinyLegacy.exe --service",
            managed_dir
        ));
        assert!(path_is_within_managed_dir(
            r"\\?\c:\program files\p2premote\resources\rustdesktiny\RustDeskTiny.exe",
            managed_dir
        ));
        assert!(path_is_within_managed_dir(
            r"C:/Program Files/p2pRemote/resources/RustDeskTiny/sub/helper.exe",
            managed_dir
        ));

        // 独立安装的官方 RustDesk 及其他目录绝不能匹配
        assert!(!path_is_within_managed_dir(
            r"C:\Program Files\RustDesk\rustdesk.exe",
            managed_dir
        ));
        assert!(!path_is_within_managed_dir(
            r#""C:\Program Files\RustDesk\rustdesk.exe" --service"#,
            managed_dir
        ));
        assert!(!path_is_within_managed_dir(
            r"C:\Program Files\p2pRemote\resources\RustDeskTiny2\rustdesk.exe",
            managed_dir
        ));
        assert!(!path_is_within_managed_dir(
            r"C:\Program Files\p2pRemote\resources\RustDeskTiny\..\..\RustDesk\rustdesk.exe",
            managed_dir
        ));
        assert!(!path_is_within_managed_dir("", managed_dir));
    }

    #[test]
    fn installed_binary_without_record_does_not_spoof_target_version_and_allows_update() {
        let root = std::env::temp_dir().join(format!(
            "p2p-tiny-no-record-{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let dummy_binary = root.join("rustdesk.exe");
        std::fs::write(&dummy_binary, b"not-a-pe-with-version-info").unwrap();

        // 无版本记录且二进制无法提取文件版本时：installed_version 必须是 None，
        // 绝不回退为 target_version，且 update_available 为 true 允许更新。
        let detected = read_executable_file_version(&dummy_binary);
        assert_eq!(detected, None);
        let target_version = Some("1.5.1");
        let (installed_version, update_available) =
            resolve_installed_version_and_update(true, None, detected, target_version);
        assert_eq!(installed_version, None);
        assert_ne!(installed_version.as_deref(), target_version);
        assert!(update_available);

        // 读取到旧文件版本时：如实上报旧版本并标记可更新
        let (older_ver, older_update) = resolve_installed_version_and_update(
            true,
            None,
            Some("1.4.0".to_string()),
            target_version,
        );
        assert_eq!(older_ver.as_deref(), Some("1.4.0"));
        assert!(older_update);

        // 记录版本与目标版本一致时：不需要更新
        let (same_ver, same_update) = resolve_installed_version_and_update(
            true,
            Some("1.5.1".to_string()),
            None,
            target_version,
        );
        assert_eq!(same_ver.as_deref(), Some("1.5.1"));
        assert!(!same_update);

        // 未安装时：无版本且不提示更新
        let (none_ver, none_update) =
            resolve_installed_version_and_update(false, None, None, target_version);
        assert_eq!(none_ver, None);
        assert!(!none_update);

        let _ = std::fs::remove_dir_all(&root);
    }
}
