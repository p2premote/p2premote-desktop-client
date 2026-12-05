use p2premote_core::control::{send_command, Data};

fn response(
    runtime: &tokio::runtime::Runtime,
    command: Data,
) -> Result<Option<serde_json::Value>, String> {
    match runtime
        .block_on(send_command(command))
        .map_err(|error| error.to_string())?
    {
        Data::CommandResponse { ok: true, data, .. } => Ok(data),
        Data::CommandResponse { message, .. } => Err(message),
        _ => Err("后台未返回自启动设置".into()),
    }
}

pub fn set(runtime: &tokio::runtime::Runtime, enabled: bool) -> Result<(), String> {
    let preferences = response(runtime, Data::GetLoginPreferences)?
        .ok_or_else(|| "后台未返回登录偏好".to_owned())?;
    preferences["auto_start"]
        .as_bool()
        .ok_or_else(|| "后台未返回自启动状态".to_owned())?;
    #[cfg(windows)]
    let previous_enabled = p2premote_core::service_control::query_service_status()
        .map_err(|error| error.to_string())?
        .enabled;
    let entry = platform::Entry::capture()?;
    #[cfg(windows)]
    let mut service_changed = false;
    #[allow(unused_mut)]
    let mut change = || -> Result<(), String> {
        entry.write(enabled)?;
        #[cfg(windows)]
        {
            set_windows_service_startup(enabled)?;
            service_changed = true;
        }
        response(runtime, Data::SetAutoStartConfig { enabled })?;
        Ok(())
    };
    if let Err(error) = change() {
        let mut failures = vec![error];
        if let Err(error) = entry.restore() {
            failures.push(format!("恢复启动项失败：{error}"));
        }
        #[cfg(windows)]
        if service_changed {
            if let Err(error) = set_windows_service_startup(previous_enabled) {
                failures.push(format!("恢复服务启动方式失败：{error}"));
            }
        }
        return Err(failures.join("；"));
    }
    Ok(())
}

#[cfg(windows)]
fn set_windows_service_startup(enabled: bool) -> Result<(), String> {
    let result = if enabled {
        p2premote_core::service_control::enable_service()
    } else {
        p2premote_core::service_control::disable_service()
    };
    result.map_err(|error| error.to_string())
}

#[cfg(windows)]
mod platform {
    use winreg::{enums::HKEY_CURRENT_USER, RegKey};
    pub struct Entry {
        key: RegKey,
        previous: Option<String>,
        notifier: Option<String>,
    }
    impl Entry {
        pub fn capture() -> Result<Self, String> {
            let (key, _) = RegKey::predef(HKEY_CURRENT_USER)
                .create_subkey(r"Software\Microsoft\Windows\CurrentVersion\Run")
                .map_err(|error| error.to_string())?;
            fn read(key: &RegKey, name: &str) -> Result<Option<String>, String> {
                match key.get_value(name) {
                    Ok(value) => Ok(Some(value)),
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
                    Err(error) => Err(error.to_string()),
                }
            }
            Ok(Self {
                previous: read(&key, "p2premote")?,
                notifier: read(&key, "p2premote-notifier")?,
                key,
            })
        }
        fn save(&self, name: &str, value: Option<&str>) -> Result<(), String> {
            if let Some(value) = value {
                self.key
                    .set_value(name, &value)
                    .map_err(|error| error.to_string())
            } else {
                match self.key.delete_value(name) {
                    Ok(()) => Ok(()),
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
                    Err(error) => Err(error.to_string()),
                }
            }
        }
        pub fn write(&self, enabled: bool) -> Result<(), String> {
            let executable = std::env::current_exe().map_err(|error| error.to_string())?;
            let command = format!("\"{}\"", executable.display());
            self.save("p2premote", if enabled { Some(&command) } else { None })?;
            let notifier = executable.parent().ok_or("无法定位通知程序")?
                .join("resources").join("p2premote-notifier.exe");
            self.save("p2premote-notifier", Some(&format!("\"{}\" --agent", notifier.display())))
        }
        pub fn restore(&self) -> Result<(), String> {
            self.save("p2premote", self.previous.as_deref())?;
            self.save("p2premote-notifier", self.notifier.as_deref())
        }
    }
}

#[cfg(target_os = "linux")]
mod platform {
    use std::path::PathBuf;
    pub struct Entry {
        path: PathBuf,
        previous: Option<Vec<u8>>,
    }
    impl Entry {
        pub fn capture() -> Result<Self, String> {
            let config = std::env::var_os("XDG_CONFIG_HOME")
                .map(PathBuf::from)
                .filter(|path| path.is_absolute())
                .or_else(|| {
                    std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config"))
                })
                .ok_or_else(|| "无法定位当前用户的配置目录".to_owned())?;
            let path = config.join("autostart/p2premote-gui.desktop");
            let previous = match std::fs::read(&path) {
                Ok(bytes) => Some(bytes),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
                Err(error) => return Err(error.to_string()),
            };
            Ok(Self { path, previous })
        }
        fn save(&self, bytes: Option<&[u8]>) -> Result<(), String> {
            if let Some(bytes) = bytes {
                std::fs::create_dir_all(self.path.parent().unwrap())
                    .map_err(|error| error.to_string())?;
                std::fs::write(&self.path, bytes).map_err(|error| error.to_string())
            } else {
                match std::fs::remove_file(&self.path) {
                    Ok(()) => Ok(()),
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
                    Err(error) => Err(error.to_string()),
                }
            }
        }
        pub fn write(&self, enabled: bool) -> Result<(), String> {
            let entry = b"[Desktop Entry]\nType=Application\nName=p2pRemote\nExec=/usr/bin/p2premote\nIcon=p2premote\nTerminal=false\n";
            self.save(if enabled { Some(entry) } else { None })
        }
        pub fn restore(&self) -> Result<(), String> {
            self.save(self.previous.as_deref())
        }
    }
}

#[cfg(target_os = "macos")]
mod platform {
    pub struct Entry {
        previous: String,
    }
    fn script(text: &str) -> Result<String, String> {
        let result = std::process::Command::new("osascript")
            .args(["-e", text])
            .output()
            .map_err(|error| error.to_string())?;
        if !result.status.success() {
            return Err(String::from_utf8_lossy(&result.stderr).trim().to_owned());
        }
        Ok(String::from_utf8_lossy(&result.stdout).trim().to_owned())
    }
    fn quote(value: &str) -> String {
        value.replace('\\', "\\\\").replace('"', "\\\"")
    }
    impl Entry {
        pub fn capture() -> Result<Self, String> {
            Ok(Self { previous: script("tell application \"System Events\"\nif exists login item \"p2pRemote\" then\nreturn path of login item \"p2pRemote\"\nelse\nreturn \"\"\nend if\nend tell")? })
        }
        fn save(&self, path: &str) -> Result<(), String> {
            let create = if path.is_empty() {
                String::new()
            } else {
                format!("make login item at end with properties {{name:\"p2pRemote\", path:\"{}\", hidden:false}}", quote(path))
            };
            script(&format!("tell application \"System Events\"\nif exists login item \"p2pRemote\" then delete login item \"p2pRemote\"\n{create}\nend tell"))?;
            Ok(())
        }
        pub fn write(&self, enabled: bool) -> Result<(), String> {
            let executable = std::env::current_exe().map_err(|error| error.to_string())?;
            let bundle = executable
                .ancestors()
                .nth(3)
                .ok_or_else(|| "无法定位应用包".to_owned())?;
            self.save(if enabled {
                bundle.to_str().ok_or_else(|| "应用路径无效".to_owned())?
            } else {
                ""
            })
        }
        pub fn restore(&self) -> Result<(), String> {
            self.save(&self.previous)
        }
    }
}
