use p2premote_core::control::{connect_with_handshake, Connection, Data, IpcStream, RuntimeStatus};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Arc, Mutex, OnceLock};
use std::time::Duration;

struct EventStream {
    receiver: Arc<Mutex<mpsc::Receiver<String>>>,
    task: tokio::task::JoinHandle<()>,
}

static STREAM: OnceLock<Mutex<Option<EventStream>>> = OnceLock::new();

fn stream() -> &'static Mutex<Option<EventStream>> {
    STREAM.get_or_init(|| Mutex::new(None))
}

pub fn start(directory: PathBuf) -> Result<(), String> {
    stop();
    let (sender, receiver) = mpsc::channel();
    let task = crate::runtime()?.spawn(run(directory, sender));
    *stream().lock().map_err(|error| error.to_string())? = Some(EventStream {
        receiver: Arc::new(Mutex::new(receiver)),
        task,
    });
    Ok(())
}

pub fn stop() {
    if let Some(active) = stream().lock().unwrap().take() {
        active.task.abort();
    }
}

pub fn next() -> Result<Option<String>, String> {
    let receiver = stream()
        .lock()
        .map_err(|error| error.to_string())?
        .as_ref()
        .map(|active| active.receiver.clone());
    let Some(receiver) = receiver else {
        return Ok(None);
    };
    let value = receiver
        .lock()
        .map_err(|error| error.to_string())?
        .recv()
        .ok();
    Ok(value)
}

fn emit(sender: &mpsc::Sender<String>, value: Value) {
    let _ = sender.send(value.to_string());
}

fn progress(sender: &mpsc::Sender<String>, step: &str, percent: u8) {
    emit(
        sender,
        json!({"kind":"startup","data":{"step":step,"progress":percent}}),
    );
}

fn status(sender: &mpsc::Sender<String>, value: &RuntimeStatus, initial: bool) {
    emit(
        sender,
        json!({"kind":"status","data":value,"initial":initial}),
    );
}

fn check_files(directory: &Path) -> Result<(), String> {
    for file in [
        "resources/p2premote-service.exe",
        "resources/p2premote-cli.exe",
        "resources/p2premote-wg.dll",
        "resources/wintun.dll",
    ] {
        let path = directory.join(file);
        if !path.is_file() {
            return Err(format!("Missing client file: {}", path.display()));
        }
    }
    Ok(())
}

async fn snapshot(connection: &mut Connection<IpcStream>) -> Result<RuntimeStatus, String> {
    connection
        .send(&Data::Status)
        .await
        .map_err(|error| error.to_string())?;
    loop {
        match connection.next().await.map_err(|error| error.to_string())? {
            Some(Data::CommandResponse {
                ok: true,
                status: Some(value),
                ..
            }) => return Ok(value),
            Some(Data::CommandResponse { message, .. }) => return Err(message),
            Some(_) => {}
            None => return Err("Background service disconnected".to_owned()),
        }
    }
}

fn authorization_error(message: &str) -> bool {
    message.contains("handshake rejected: IPC access denied:")
        || message.contains("handshake rejected: IPC authorization check failed:")
}

async fn prepare(
    directory: &Path,
    sender: &mpsc::Sender<String>,
) -> Result<Connection<IpcStream>, String> {
    progress(sender, "verifying_files", 0);
    check_files(directory)?;
    progress(sender, "checking_service", 25);
    match connect_with_handshake().await {
        Ok(connection) => return Ok(connection),
        Err(error) if authorization_error(&error.to_string()) => return Err(error.to_string()),
        Err(_) => {}
    }
    let service =
        tokio::task::spawn_blocking(p2premote_core::service_control::query_service_status)
            .await
            .map_err(|error| error.to_string())?
            .map_err(|error| error.to_string())?;
    if !service.installed {
        return Err("Background service is not installed. Reinstall the client.".to_owned());
    }
    if !service.running {
        tokio::task::spawn_blocking(p2premote_core::service_control::start_service)
            .await
            .map_err(|error| error.to_string())?
            .map_err(|error| error.to_string())?;
    }
    let mut last_error = "Background service is not ready".to_owned();
    for _ in 0..20 {
        tokio::time::sleep(Duration::from_millis(500)).await;
        match connect_with_handshake().await {
            Ok(connection) => return Ok(connection),
            Err(error) if authorization_error(&error.to_string()) => return Err(error.to_string()),
            Err(error) => last_error = error.to_string(),
        }
    }
    Err(last_error)
}

async fn bootstrap(
    directory: &Path,
    sender: &mpsc::Sender<String>,
) -> Result<(Connection<IpcStream>, RuntimeStatus), String> {
    let mut connection = prepare(directory, sender).await?;
    progress(sender, "connecting_events", 40);
    let initial = snapshot(&mut connection).await?;
    progress(sender, "ready", 75);
    Ok((connection, initial))
}

async fn run(directory: PathBuf, sender: mpsc::Sender<String>) {
    let (mut connection, initial) =
        match tokio::time::timeout(Duration::from_secs(20), bootstrap(&directory, &sender)).await {
            Ok(Ok(value)) => value,
            result => {
                let message = match result {
                    Ok(Err(error)) => error,
                    _ => "Background service startup timed out".to_owned(),
                };
                emit(
                    &sender,
                    json!({"kind":"startup_error","data":{"message":message}}),
                );
                return;
            }
        };
    emit(
        &sender,
        json!({"kind":"connection","data":{"connected":true}}),
    );
    status(&sender, &initial, true);
    loop {
        while let Ok(Some(data)) = connection.next().await {
            if let Data::StatusChanged(value) = data {
                status(&sender, &value, false);
            }
        }
        emit(
            &sender,
            json!({"kind":"connection","data":{"connected":false,"message":"Background service disconnected","retry_seconds":1}}),
        );
        let mut delay = 1;
        loop {
            tokio::time::sleep(Duration::from_secs(delay)).await;
            let attempt = tokio::time::timeout(Duration::from_secs(20), async {
                let mut next = connect_with_handshake()
                    .await
                    .map_err(|error| error.to_string())?;
                let initial = snapshot(&mut next).await?;
                Ok::<_, String>((next, initial))
            })
            .await;
            match attempt {
                Ok(Ok((next, initial))) => {
                    connection = next;
                    emit(
                        &sender,
                        json!({"kind":"connection","data":{"connected":true}}),
                    );
                    status(&sender, &initial, false);
                    break;
                }
                result => {
                    let message = match result {
                        Ok(Err(error)) => error,
                        _ => "Background service connection timed out".to_owned(),
                    };
                    delay = (delay * 2).min(30);
                    emit(
                        &sender,
                        json!({"kind":"connection","data":{"connected":false,"message":message,"retry_seconds":delay}}),
                    );
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_packaged_backend_is_reported_before_service_start() {
        let folder = std::env::temp_dir().join(format!("p2premote-startup-{}", std::process::id()));
        let error = check_files(&folder).unwrap_err();
        assert!(
            error.contains("resources/p2premote-service.exe")
                || error.contains("resources\\p2premote-service.exe")
        );
    }

    #[tokio::test]
    async fn persistent_status_frames_keep_the_service_snapshot() {
        let (sender, receiver) = tokio::io::duplex(8192);
        let frame = Data::StatusChanged(RuntimeStatus {
            logged_in: true,
            device_id: Some(214),
            ..Default::default()
        });
        let (read, write) = tokio::io::split(receiver);
        let mut connection = Connection::new(p2premote_core::control::ReadWrite {
            read: Box::new(read) as Box<dyn tokio::io::AsyncRead + Unpin + Send>,
            write: Box::new(write) as Box<dyn tokio::io::AsyncWrite + Unpin + Send>,
        });
        let task = tokio::spawn(async move {
            Connection::new(sender).send(&frame).await.unwrap();
        });
        let received = connection.next().await.unwrap().unwrap();
        assert!(
            matches!(received, Data::StatusChanged(value) if value.logged_in && value.device_id == Some(214))
        );
        task.await.unwrap();
    }
}
