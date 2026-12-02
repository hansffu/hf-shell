//! The backend's socket server. One listener serves two kinds of clients:
//!
//! - **ui**: the Quickshell process. At most one at a time; a new UI
//!   connection replaces the old one. It receives a state snapshot after
//!   `hello`, then `state.*` notifications only when a topic changed, and
//!   answers `ui.*` requests forwarded from the CLI.
//! - **cli**: short-lived `hf-shell <command>` invocations. Request →
//!   response. `ui.*` methods are forwarded to the UI and its answer relayed.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::net::unix::{OwnedReadHalf, OwnedWriteHalf};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::{broadcast, mpsc, oneshot, watch};

use crate::config::Config;
use crate::protocol::{HelloParams, Kind, Message, Role, RpcError, code, method};
use crate::services::audio_devices::AudioDevices;
use crate::services::backlight::Backlight;
use crate::services::niri_ipc::Niri;
use crate::services::outputs::{self, Primary};

const HELLO_TIMEOUT: Duration = Duration::from_secs(5);
const UI_REQUEST_TIMEOUT: Duration = Duration::from_secs(1);

type Reply = oneshot::Sender<Result<Value, RpcError>>;

pub struct Shared {
    pub config: watch::Receiver<Config>,
    pub config_path: PathBuf,
    pub socket_path: PathBuf,
    pub niri: Arc<Niri>,
    pub audio: Arc<AudioDevices>,
    pub backlight: Arc<Backlight>,
    /// The settings panel's primary output, and where it is saved (none in
    /// tests that don't need it).
    primary_override: watch::Sender<Option<String>>,
    override_file: Option<PathBuf>,
    override_save: Arc<tokio::sync::Mutex<()>>,
    started: Instant,
    next_conn: AtomicU64,
    ui: Mutex<Option<UiLink>>,
}

/// The currently connected UI. Never hold the lock across an `.await`.
struct UiLink {
    conn: u64,
    tx: mpsc::UnboundedSender<String>,
    pending: HashMap<u64, Reply>,
    next_id: u64,
    /// Screens this UI reported (`ui.screens`); empty until the first report.
    screens: Vec<String>,
}

impl Shared {
    pub fn new(
        config: watch::Receiver<Config>,
        config_path: PathBuf,
        socket_path: PathBuf,
    ) -> Self {
        Self {
            config,
            config_path,
            socket_path,
            niri: Arc::new(Niri::default()),
            audio: Arc::new(AudioDevices::default()),
            backlight: Arc::new(Backlight::default()),
            primary_override: watch::Sender::new(None),
            override_file: None,
            override_save: Arc::default(),
            started: Instant::now(),
            next_conn: AtomicU64::new(1),
            ui: Mutex::new(None),
        }
    }

    fn ui_connected(&self) -> bool {
        self.ui.lock().unwrap().is_some()
    }

    /// Screens reported by the current UI connection.
    fn screens(&self) -> Vec<String> {
        self.ui
            .lock()
            .unwrap()
            .as_ref()
            .map(|link| link.screens.clone())
            .unwrap_or_default()
    }

    /// Keep the primary-output override in `path` (loaded now, saved on change).
    pub fn with_override_file(mut self, path: PathBuf) -> Self {
        self.primary_override
            .send_replace(outputs::load_override(&path));
        self.override_file = Some(path);
        self
    }

    fn primary(&self, config: &Config, screens: &[String]) -> Primary {
        outputs::primary(
            &config.outputs.primary,
            self.primary_override.borrow().as_deref(),
            screens,
        )
    }

    fn primary_output(&self) -> Option<String> {
        self.primary(&self.config.borrow(), &self.screens()).name
    }

    /// Apply a settings choice at once and save it. Saves run one at a time
    /// and each writes the latest choice, so the file ends up with the last
    /// one however quickly choices follow each other.
    fn set_primary_override(&self, name: Option<String>) {
        if !self.primary_override.send_if_modified(|current| {
            let changed = *current != name;
            *current = name.clone();
            changed
        }) {
            return;
        }
        let Some(path) = self.override_file.clone() else {
            return;
        };
        let latest = self.primary_override.subscribe();
        let lock = self.override_save.clone();
        tokio::spawn(async move {
            let _guard = lock.lock().await;
            let name = latest.borrow().clone();
            if let Err(err) = outputs::save_override(&path, name.as_deref()).await {
                tracing::warn!(%err, path = %path.display(), "saving the primary output failed");
            }
        });
    }
}

pub async fn serve(listener: UnixListener, shared: Arc<Shared>) {
    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                tokio::spawn(handle(stream, shared.clone()));
            }
            Err(err) => {
                tracing::warn!(%err, "accept failed");
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
        }
    }
}

async fn handle(stream: UnixStream, shared: Arc<Shared>) {
    let (read, mut write) = stream.into_split();
    let mut lines = BufReader::new(read).lines();

    let first = match tokio::time::timeout(HELLO_TIMEOUT, lines.next_line()).await {
        Ok(Ok(Some(line))) => line,
        _ => return,
    };
    let hello: Message = match serde_json::from_str(&first) {
        Ok(msg) => msg,
        Err(err) => {
            let error = RpcError::new(code::PARSE_ERROR, err.to_string());
            let _ = write_msg(&mut write, &Message::response(Value::Null, Err(error))).await;
            return;
        }
    };
    let (id, role) = match (hello.kind(), hello.params.clone()) {
        (
            Kind::Request {
                id,
                method: method::HELLO,
            },
            Some(params),
        ) => match serde_json::from_value::<HelloParams>(params) {
            Ok(p) => (id.clone(), p.role),
            Err(err) => {
                let error = RpcError::new(code::INVALID_PARAMS, err.to_string());
                let _ = write_msg(&mut write, &Message::response(id.clone(), Err(error))).await;
                return;
            }
        },
        _ => {
            let error = RpcError::new(
                code::INVALID_REQUEST,
                "first message must be a hello request",
            );
            let _ = write_msg(&mut write, &Message::response(Value::Null, Err(error))).await;
            return;
        }
    };

    let welcome = Message::response(id, Ok(json!({ "version": env!("CARGO_PKG_VERSION") })));
    match role {
        Role::Ui => ui_session(lines, write, welcome, shared).await,
        Role::Cli => {
            if write_msg(&mut write, &welcome).await.is_ok() {
                cli_session(lines, write, shared).await;
            }
        }
    }
}

async fn write_msg(write: &mut OwnedWriteHalf, msg: &Message) -> std::io::Result<()> {
    write.write_all(msg.to_line().as_bytes()).await
}

// ---------------------------------------------------------------------------
// UI sessions

async fn ui_session(
    mut lines: Lines<BufReader<OwnedReadHalf>>,
    mut write: OwnedWriteHalf,
    welcome: Message,
    shared: Arc<Shared>,
) {
    let conn = shared.next_conn.fetch_add(1, Ordering::Relaxed);
    let (tx, mut rx) = mpsc::unbounded_channel::<String>();

    // A single writer task keeps writes ordered and lets other tasks
    // (forwarded CLI requests) send without touching the socket.
    let writer = tokio::spawn(async move {
        while let Some(line) = rx.recv().await {
            if write.write_all(line.as_bytes()).await.is_err() {
                break;
            }
        }
    });

    let previous = shared.ui.lock().unwrap().replace(UiLink {
        conn,
        tx: tx.clone(),
        pending: HashMap::new(),
        next_id: 1,
        screens: Vec::new(),
    });
    if previous.is_some() {
        tracing::warn!("a new UI connected; replacing the previous UI connection");
    }
    tracing::info!(conn, "UI connected");

    let send = |msg: Message| {
        let _ = tx.send(msg.to_line());
    };

    // Snapshot.
    send(welcome);
    let mut config_rx = shared.config.clone();
    let config = config_rx.borrow_and_update().clone();
    send(Message::notification(
        method::STATE_THEME,
        config.theme.to_ui(),
    ));
    send(Message::notification(
        method::STATE_OUTPUTS,
        json!(config.outputs),
    ));
    send(Message::notification(
        method::STATE_NOTIFICATIONS,
        config.notifications.to_ui(),
    ));
    // Unconditional, even when null: this UI has reported no screens yet.
    let mut override_rx = shared.primary_override.subscribe();
    override_rx.borrow_and_update();
    let mut sent_primary = shared.primary(&config, &[]);
    send(primary_message(&sent_primary));
    let mut niri_workspaces = shared.niri.subscribe_workspaces();
    let mut niri_apps = shared.niri.subscribe_apps();
    let mut niri_dismiss = shared.niri.subscribe_dismiss();
    // Last value sent per niri topic: a watch can change and change back
    // before this session reads it, which must not push a duplicate.
    let mut sent_workspaces = niri_workspaces.borrow_and_update().clone();
    let mut sent_apps = niri_apps.borrow_and_update().clone();
    send(Message::notification(
        method::STATE_NIRI_WORKSPACES,
        json!(sent_workspaces),
    ));
    send(Message::notification(
        method::STATE_NIRI_APPS,
        json!(sent_apps),
    ));
    let mut audio = shared.audio.subscribe();
    let mut sent_audio = audio.borrow_and_update().clone();
    send(Message::notification(
        method::STATE_AUDIO_DEVICES,
        json!(sent_audio),
    ));
    let mut brightness = shared.backlight.subscribe();
    let mut sent = config;
    let mut push_primary = |config: &Config, screens: &[String]| {
        let primary = shared.primary(config, screens);
        if primary != sent_primary {
            send(primary_message(&primary));
            sent_primary = primary;
        }
    };

    // Incremental updates, per topic, only on change. Biased, so topics
    // that change together are pushed in a fixed order (workspaces before
    // apps), which keeps tests deterministic.
    loop {
        tokio::select! {
            biased;
            line = lines.next_line() => match line {
                Ok(Some(line)) => {
                    if let Some(screens) = handle_ui_line(&line, conn, &shared) {
                        push_primary(&sent, &screens);
                    }
                }
                Ok(None) => break,
                Err(err) => {
                    tracing::warn!(%err, "UI connection read error");
                    break;
                }
            },
            Ok(()) = config_rx.changed() => {
                let config = config_rx.borrow_and_update().clone();
                if config.theme != sent.theme {
                    send(Message::notification(method::STATE_THEME, config.theme.to_ui()));
                }
                if config.outputs != sent.outputs {
                    send(Message::notification(method::STATE_OUTPUTS, json!(config.outputs)));
                    push_primary(&config, &shared.screens());
                }
                if config.notifications != sent.notifications {
                    send(Message::notification(method::STATE_NOTIFICATIONS, config.notifications.to_ui()));
                }
                sent = config;
            },
            Ok(()) = override_rx.changed() => {
                override_rx.borrow_and_update();
                push_primary(&sent, &shared.screens());
            },
            Ok(()) = niri_workspaces.changed() => {
                let view = niri_workspaces.borrow_and_update().clone();
                if view != sent_workspaces {
                    send(Message::notification(method::STATE_NIRI_WORKSPACES, json!(view)));
                    sent_workspaces = view;
                }
            },
            Ok(()) = niri_apps.changed() => {
                let view = niri_apps.borrow_and_update().clone();
                if view != sent_apps {
                    send(Message::notification(method::STATE_NIRI_APPS, json!(view)));
                    sent_apps = view;
                }
            },
            Ok(()) = audio.changed() => {
                let view = audio.borrow_and_update().clone();
                if view != sent_audio {
                    send(Message::notification(method::STATE_AUDIO_DEVICES, json!(view)));
                    sent_audio = view;
                }
            },
            level = brightness.recv() => match level {
                Ok(value) => send(Message::notification(method::OSD_BRIGHTNESS, json!({ "value": value }))),
                Err(broadcast::error::RecvError::Lagged(_)) => {}
                Err(broadcast::error::RecvError::Closed) => {}
            },
            dismiss = niri_dismiss.recv() => match dismiss {
                Ok(()) | Err(broadcast::error::RecvError::Lagged(_)) => {
                    send(Message::notification(method::NIRI_DISMISS_PANELS, Value::Null));
                }
                Err(broadcast::error::RecvError::Closed) => {}
            },
        }
    }

    // Unregister (unless already replaced). Dropping the link drops pending
    // reply senders, which fails any in-flight forwarded CLI requests.
    {
        let mut ui = shared.ui.lock().unwrap();
        if ui.as_ref().is_some_and(|link| link.conn == conn) {
            *ui = None;
        }
    }
    writer.abort();
    tracing::info!(conn, "UI disconnected");
}

fn primary_message(primary: &Primary) -> Message {
    Message::notification(method::STATE_PRIMARY_OUTPUT, json!(primary))
}

/// Handle one line from the UI connection `conn`. Returns the new screen list
/// when the (still current) UI reported its screens.
fn handle_ui_line(line: &str, conn: u64, shared: &Shared) -> Option<Vec<String>> {
    let msg: Message = match serde_json::from_str(line) {
        Ok(msg) => msg,
        Err(err) => {
            tracing::warn!(%err, "invalid message from UI");
            return None;
        }
    };
    match msg.kind() {
        Kind::Notification {
            method: method::NIRI_FOCUS_WORKSPACE,
        } => match id_param(&msg) {
            Some(id) => shared.niri.focus_workspace(id),
            None => tracing::warn!("niri.focus_workspace without an id"),
        },
        Kind::Notification {
            method: method::NIRI_FOCUS_WINDOW,
        } => match id_param(&msg) {
            Some(id) => shared.niri.focus_window(id),
            None => tracing::warn!("niri.focus_window without an id"),
        },
        Kind::Notification {
            method: method::AUDIO_SET_PROFILE,
        } => {
            let params = msg.params.as_ref();
            let device = params
                .and_then(|p| p.get("device"))
                .and_then(Value::as_u64)
                .and_then(|d| u32::try_from(d).ok());
            let index = params.and_then(|p| p.get("index")).and_then(Value::as_i64);
            match (device, index) {
                (Some(device), Some(index)) => shared.audio.set_profile(device, index),
                _ => tracing::warn!("audio.set_profile without a device and index"),
            }
        }
        Kind::Notification {
            method: method::OUTPUTS_SET_PRIMARY,
        } => match msg.params.as_ref().and_then(|p| p.get("name")) {
            Some(Value::String(name)) if !name.is_empty() => {
                shared.set_primary_override(Some(name.clone()))
            }
            Some(Value::Null) | Some(Value::String(_)) => shared.set_primary_override(None),
            _ => tracing::warn!("outputs.set_primary without a name"),
        },
        Kind::Notification {
            method: method::UI_SCREENS,
        } => {
            let screens: Vec<String> = match msg
                .params
                .as_ref()
                .and_then(|p| p.get("names"))
                .map(|names| serde_json::from_value(names.clone()))
            {
                Some(Ok(screens)) => screens,
                _ => {
                    tracing::warn!("ui.screens without a list of names");
                    return None;
                }
            };
            let mut ui = shared.ui.lock().unwrap();
            let link = ui.as_mut().filter(|link| link.conn == conn)?;
            link.screens = screens.clone();
            return Some(screens);
        }
        Kind::Notification { method } => tracing::debug!(method, "ignoring UI notification"),
        Kind::Response { id } => {
            let id = id.as_u64()?;
            let reply = {
                let mut ui = shared.ui.lock().unwrap();
                ui.as_mut()
                    .filter(|link| link.conn == conn)
                    .and_then(|link| link.pending.remove(&id))
            };
            if let Some(reply) = reply {
                let _ = reply.send(msg.into_result());
            }
        }
        Kind::Request { id, method } => {
            tracing::debug!(method, "UI request for unknown method");
            let error = RpcError::new(code::METHOD_NOT_FOUND, format!("unknown method {method}"));
            let line = Message::response(id.clone(), Err(error)).to_line();
            if let Some(link) = shared
                .ui
                .lock()
                .unwrap()
                .as_ref()
                .filter(|l| l.conn == conn)
            {
                let _ = link.tx.send(line);
            }
        }
        Kind::Invalid => tracing::warn!("invalid message from UI"),
    }
    None
}

fn id_param(msg: &Message) -> Option<u64> {
    msg.params.as_ref()?.get("id")?.as_u64()
}

/// Forward a request to the UI and wait for its answer.
async fn forward_to_ui(
    shared: &Shared,
    method: &str,
    params: Option<Value>,
) -> Result<Value, RpcError> {
    let (id, reply) = {
        let mut ui = shared.ui.lock().unwrap();
        let Some(link) = ui.as_mut() else {
            return Err(RpcError::new(
                code::UI_NOT_CONNECTED,
                "the shell UI is not connected",
            ));
        };
        let id = link.next_id;
        link.next_id += 1;
        let (reply_tx, reply_rx) = oneshot::channel();
        link.pending.insert(id, reply_tx);
        if link
            .tx
            .send(Message::request(id, method, params).to_line())
            .is_err()
        {
            link.pending.remove(&id);
            return Err(RpcError::new(
                code::UI_DISCONNECTED,
                "the shell UI disconnected",
            ));
        }
        (id, reply_rx)
    };

    match tokio::time::timeout(UI_REQUEST_TIMEOUT, reply).await {
        Ok(Ok(result)) => result,
        Ok(Err(_)) => Err(RpcError::new(
            code::UI_DISCONNECTED,
            "the shell UI disconnected",
        )),
        Err(_) => {
            if let Some(link) = shared.ui.lock().unwrap().as_mut() {
                link.pending.remove(&id);
            }
            Err(RpcError::new(
                code::UI_TIMEOUT,
                "the shell UI did not answer in time",
            ))
        }
    }
}

// ---------------------------------------------------------------------------
// CLI sessions

async fn cli_session(
    mut lines: Lines<BufReader<OwnedReadHalf>>,
    mut write: OwnedWriteHalf,
    shared: Arc<Shared>,
) {
    while let Ok(Some(line)) = lines.next_line().await {
        let response = match serde_json::from_str::<Message>(&line) {
            Ok(msg) => match msg.kind() {
                Kind::Request { id, method } => {
                    let result = dispatch_cli(&shared, method, msg.params.clone()).await;
                    Message::response(id.clone(), result)
                }
                _ => Message::response(
                    Value::Null,
                    Err(RpcError::new(code::INVALID_REQUEST, "expected a request")),
                ),
            },
            Err(err) => Message::response(
                Value::Null,
                Err(RpcError::new(code::PARSE_ERROR, err.to_string())),
            ),
        };
        if write_msg(&mut write, &response).await.is_err() {
            break;
        }
    }
}

async fn dispatch_cli(
    shared: &Shared,
    method: &str,
    params: Option<Value>,
) -> Result<Value, RpcError> {
    match method {
        method::STATUS => Ok(json!({
            "version": env!("CARGO_PKG_VERSION"),
            "pid": std::process::id(),
            "uptime_secs": shared.started.elapsed().as_secs(),
            "ui_connected": shared.ui_connected(),
            "primary_output": shared.primary_output(),
            "niri_connected": shared.niri.connected(),
            "backlight": shared.backlight.device(),
            "config_path": shared.config_path,
            "socket_path": shared.socket_path,
        })),
        m if m.starts_with(method::UI_PREFIX) => forward_to_ui(shared, m, params).await,
        m => Err(RpcError::new(
            code::METHOD_NOT_FOUND,
            format!("unknown method {m}"),
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::services::niri_ipc::tests::{self as niri_tests, FakeNiri};
    use tokio::io::AsyncBufReadExt;

    struct Client {
        lines: Lines<BufReader<OwnedReadHalf>>,
        write: OwnedWriteHalf,
    }

    impl Client {
        async fn connect(path: &std::path::Path, role: &str) -> Self {
            let (read, write) = UnixStream::connect(path).await.unwrap().into_split();
            let mut client = Self {
                lines: BufReader::new(read).lines(),
                write,
            };
            client
                .send(Message::request(
                    0,
                    method::HELLO,
                    Some(json!({ "role": role })),
                ))
                .await;
            let welcome = client.recv().await;
            assert!(welcome.into_result().is_ok());
            client
        }
        async fn send(&mut self, msg: Message) {
            self.write
                .write_all(msg.to_line().as_bytes())
                .await
                .unwrap();
        }
        async fn recv(&mut self) -> Message {
            let line = tokio::time::timeout(Duration::from_secs(2), self.lines.next_line())
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            serde_json::from_str(&line).unwrap()
        }
        async fn call(&mut self, method: &str, params: Option<Value>) -> Result<Value, RpcError> {
            self.send(Message::request(1, method, params)).await;
            self.recv().await.into_result()
        }
    }

    struct Harness {
        _dir: tempfile::TempDir,
        socket: std::path::PathBuf,
        config: watch::Sender<Config>,
        audio: Arc<AudioDevices>,
        backlight: Arc<Backlight>,
    }

    async fn start() -> Harness {
        start_with(|_| ()).await
    }

    /// Start a server whose niri service looks for niri at `dir/niri.sock`
    /// (`before` may start a fake niri there first).
    async fn start_with(before: impl FnOnce(&std::path::Path)) -> Harness {
        let dir = tempfile::tempdir().unwrap();
        before(dir.path());
        let socket = dir.path().join("test.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        let (config, config_rx) = watch::channel(Config::default());
        let shared = Arc::new(
            Shared::new(config_rx, "config.toml".into(), socket.clone())
                .with_override_file(dir.path().join("primary-output")),
        );
        let niri = shared.niri.clone();
        let audio = shared.audio.clone();
        let backlight = shared.backlight.clone();
        let discovery = niri_tests::discovery(&dir.path().join("niri.sock"));
        tokio::spawn(async move { niri.run(discovery).await });
        tokio::spawn(serve(listener, shared));
        Harness {
            _dir: dir,
            socket,
            config,
            audio,
            backlight,
        }
    }

    const SNAPSHOT: [&str; 7] = [
        method::STATE_THEME,
        method::STATE_OUTPUTS,
        method::STATE_NOTIFICATIONS,
        method::STATE_PRIMARY_OUTPUT,
        method::STATE_NIRI_WORKSPACES,
        method::STATE_NIRI_APPS,
        method::STATE_AUDIO_DEVICES,
    ];

    /// Read the snapshot sent after hello; returns the primary output it named.
    async fn read_snapshot(ui: &mut Client) -> Value {
        let mut primary = Value::Null;
        for want in SNAPSHOT {
            let msg = ui.recv().await;
            assert_eq!(msg.method.as_deref(), Some(want));
            if want == method::STATE_PRIMARY_OUTPUT {
                primary = msg.params.unwrap()["name"].clone();
            }
        }
        primary
    }

    async fn report_screens(ui: &mut Client, names: &[&str]) {
        ui.send(Message::notification(
            method::UI_SCREENS,
            json!({ "names": names }),
        ))
        .await;
    }

    /// The next message must be a primary-output push naming `want`.
    async fn expect_primary(ui: &mut Client, want: Value) {
        let msg = ui.recv().await;
        assert_eq!(msg.method.as_deref(), Some(method::STATE_PRIMARY_OUTPUT));
        assert_eq!(msg.params.unwrap()["name"], want);
    }

    /// Next message, which must be `method`; returns its params.
    async fn expect_push(ui: &mut Client, method: &str) -> Value {
        let msg = ui.recv().await;
        assert_eq!(msg.method.as_deref(), Some(method));
        msg.params.unwrap_or(Value::Null)
    }

    /// Proves nothing else was queued for the UI: a forwarded CLI request
    /// arrives next. Answers it so the CLI call completes.
    async fn expect_no_push(ui: &mut Client, socket: &std::path::Path) {
        let mut cli = Client::connect(socket, "cli").await;
        let call = tokio::spawn(async move { cli.call(method::UI_PING, None).await });
        let msg = ui.recv().await;
        assert_eq!(msg.method.as_deref(), Some(method::UI_PING));
        ui.send(Message::response(
            msg.id.unwrap(),
            Ok(json!({ "pong": true })),
        ))
        .await;
        call.await.unwrap().unwrap();
    }

    async fn status_field(socket: &std::path::Path, field: &str) -> Value {
        let mut cli = Client::connect(socket, "cli").await;
        cli.call(method::STATUS, None).await.unwrap()[field].clone()
    }

    async fn status_primary(socket: &std::path::Path) -> Value {
        status_field(socket, "primary_output").await
    }

    #[tokio::test]
    async fn primary_output_follows_reported_screens() {
        let h = start().await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        assert_eq!(read_snapshot(&mut ui).await, Value::Null);

        report_screens(&mut ui, &["HDMI-A-1", "DP-1"]).await;
        expect_primary(&mut ui, json!("HDMI-A-1")).await;
        assert_eq!(status_primary(&h.socket).await, json!("HDMI-A-1"));

        // Same result again: no push.
        report_screens(&mut ui, &["HDMI-A-1", "DP-2"]).await;
        expect_no_push(&mut ui, &h.socket).await;

        report_screens(&mut ui, &[]).await;
        expect_primary(&mut ui, Value::Null).await;
    }

    #[tokio::test]
    async fn config_change_recomputes_primary_output() {
        let h = start().await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        read_snapshot(&mut ui).await;
        report_screens(&mut ui, &["HDMI-A-1", "DP-1"]).await;
        expect_primary(&mut ui, json!("HDMI-A-1")).await;

        h.config
            .send_modify(|c| c.outputs.primary = vec!["DP-1".into()]);
        assert_eq!(
            ui.recv().await.method.as_deref(),
            Some(method::STATE_OUTPUTS)
        );
        expect_primary(&mut ui, json!("DP-1")).await;
        assert_eq!(status_primary(&h.socket).await, json!("DP-1"));
    }

    #[tokio::test]
    async fn popup_timeouts_are_pushed_on_change_only() {
        let h = start().await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        read_snapshot(&mut ui).await;

        h.config
            .send_modify(|c| c.notifications.timeouts.low = 2000);
        let pushed = expect_push(&mut ui, method::STATE_NOTIFICATIONS).await;
        assert_eq!(pushed["timeouts"]["low"], 2000);
        assert_eq!(pushed["timeouts"]["normal"], 10000);

        // A theme change pushes the theme only.
        h.config.send_modify(|c| c.theme.background_opacity = 0.5);
        expect_push(&mut ui, method::STATE_THEME).await;
        h.config
            .send_modify(|c| c.notifications.timeouts.low = 3000);
        expect_push(&mut ui, method::STATE_NOTIFICATIONS).await;
    }

    #[tokio::test]
    async fn the_primary_override_is_pushed_and_saved() {
        let h = start().await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        read_snapshot(&mut ui).await;
        report_screens(&mut ui, &["DP-1", "HDMI-A-1"]).await;
        expect_primary(&mut ui, json!("DP-1")).await;

        let set = |name: Value| {
            Message::notification(method::OUTPUTS_SET_PRIMARY, json!({ "name": name }))
        };
        ui.send(set(json!("HDMI-A-1"))).await;
        let pushed = expect_push(&mut ui, method::STATE_PRIMARY_OUTPUT).await;
        assert_eq!(
            pushed,
            json!({ "name": "HDMI-A-1", "automatic": "DP-1", "override": "HDMI-A-1" })
        );
        let file = h._dir.path().join("primary-output");
        for _ in 0..50 {
            if file.exists() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "HDMI-A-1\n");

        ui.send(set(Value::Null)).await;
        expect_primary(&mut ui, json!("DP-1")).await;

        // Quick choices: the file ends up with the last one.
        ui.send(set(json!("HDMI-A-1"))).await;
        ui.send(set(Value::Null)).await;
        ui.send(set(json!("DP-1"))).await;
        ui.send(set(Value::Null)).await;
        expect_no_push_after_primary(&mut ui, &h.socket).await;
        tokio::time::sleep(Duration::from_millis(100)).await;
        assert_eq!(outputs::load_override(&file), None);
    }

    /// Drain primary-output pushes until the UI is idle.
    async fn expect_no_push_after_primary(ui: &mut Client, socket: &std::path::Path) {
        let mut cli = Client::connect(socket, "cli").await;
        let call = tokio::spawn(async move { cli.call(method::UI_PING, None).await });
        loop {
            let msg = ui.recv().await;
            if msg.method.as_deref() == Some(method::UI_PING) {
                ui.send(Message::response(
                    msg.id.unwrap(),
                    Ok(json!({ "pong": true })),
                ))
                .await;
                break;
            }
            assert_eq!(msg.method.as_deref(), Some(method::STATE_PRIMARY_OUTPUT));
        }
        call.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn screens_belong_to_one_ui_connection() {
        let h = start().await;
        let mut first = Client::connect(&h.socket, "ui").await;
        read_snapshot(&mut first).await;
        report_screens(&mut first, &["DP-1"]).await;
        expect_primary(&mut first, json!("DP-1")).await;

        // A replacing UI starts without screens; the old UI's reports no
        // longer count.
        let mut second = Client::connect(&h.socket, "ui").await;
        assert_eq!(read_snapshot(&mut second).await, Value::Null);
        assert_eq!(status_primary(&h.socket).await, Value::Null);
        report_screens(&mut first, &["HDMI-A-1"]).await;
        report_screens(&mut second, &["eDP-1"]).await;
        expect_primary(&mut second, json!("eDP-1")).await;
        assert_eq!(status_primary(&h.socket).await, json!("eDP-1"));

        // Disconnect + reconnect: fresh state again.
        drop(second);
        drop(first);
        let mut third = Client::connect(&h.socket, "ui").await;
        assert_eq!(read_snapshot(&mut third).await, Value::Null);
        assert_eq!(status_primary(&h.socket).await, Value::Null);
    }

    #[tokio::test]
    async fn audio_devices_are_pushed_in_the_snapshot_and_on_change() {
        use crate::services::audio_devices::Dump;
        let h = start().await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        for want in &SNAPSHOT[..6] {
            expect_push(&mut ui, want).await;
        }
        let audio = expect_push(&mut ui, method::STATE_AUDIO_DEVICES).await;
        assert_eq!(audio, json!({ "connected": false, "devices": [] }));
        let mut dump = Dump::default();
        dump.apply(vec![json!({
            "id": 7, "type": "PipeWire:Interface:Device",
            "info": { "props": { "media.class": "Audio/Device", "device.name": "card", "device.description": "Card" },
                      "params": { "EnumProfile": [{ "index": 1, "name": "p", "description": "P", "available": "yes", "priority": 1 }],
                                  "Profile": [{ "index": 1 }] } }
        })]);
        h.audio.publish(&dump);
        let audio = expect_push(&mut ui, method::STATE_AUDIO_DEVICES).await;
        assert_eq!(audio["connected"], json!(true));
        assert_eq!(audio["devices"][0]["description"], json!("Card"));
        assert_eq!(audio["devices"][0]["active"], json!(1));
        assert_eq!(
            audio["devices"][0]["profiles"],
            json!([{ "index": 1, "label": "P", "available": true }])
        );
        // Unchanged: nothing pushed.
        h.audio.publish(&dump);
        expect_no_push(&mut ui, &h.socket).await;
    }

    #[tokio::test]
    async fn brightness_changes_reach_the_ui_and_status_names_the_device() {
        let h = start().await;
        let dev = h._dir.path().join("backlight/panel");
        std::fs::create_dir_all(&dev).unwrap();
        std::fs::write(dev.join("max_brightness"), "100").unwrap();
        std::fs::write(dev.join("brightness"), "40").unwrap();
        let backlight = h.backlight.clone();
        let dir = h._dir.path().join("backlight");
        tokio::spawn(async move { backlight.run(dir).await });
        let mut ui = Client::connect(&h.socket, "ui").await;
        read_snapshot(&mut ui).await;
        for _ in 0..200 {
            if status_field(&h.socket, "backlight").await == json!("panel") {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(status_field(&h.socket, "backlight").await, json!("panel"));
        std::fs::write(dev.join("brightness"), "70").unwrap();
        let osd = expect_push(&mut ui, method::OSD_BRIGHTNESS).await;
        assert_eq!(osd, json!({ "value": 0.7 }));
    }

    #[tokio::test]
    async fn without_niri_the_snapshot_says_disconnected() {
        let h = start().await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        for want in &SNAPSHOT[..4] {
            expect_push(&mut ui, want).await;
        }
        let workspaces = expect_push(&mut ui, method::STATE_NIRI_WORKSPACES).await;
        assert_eq!(workspaces, json!({ "connected": false, "workspaces": [] }));
        let apps = expect_push(&mut ui, method::STATE_NIRI_APPS).await;
        assert_eq!(apps, json!({ "focused_output": null, "outputs": {} }));
        assert_eq!(
            status_field(&h.socket, "niri_connected").await,
            json!(false)
        );
    }

    async fn wait_niri_connected(socket: &std::path::Path) {
        tokio::time::timeout(Duration::from_secs(3), async {
            while status_field(socket, "niri_connected").await != true {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("backend connects to niri");
    }

    async fn next_action(fake: &mut FakeNiri) -> Value {
        tokio::time::timeout(Duration::from_secs(3), fake.actions.recv())
            .await
            .unwrap()
            .unwrap()
    }

    #[tokio::test]
    async fn niri_state_is_pushed_per_topic_on_change() {
        let mut fake = None;
        let h = start_with(|dir| fake = Some(FakeNiri::start(dir.join("niri.sock")))).await;
        let mut fake = fake.unwrap();
        wait_niri_connected(&h.socket).await;
        let mut ui = Client::connect(&h.socket, "ui").await;
        read_snapshot(&mut ui).await;

        fake.send(niri_tests::two_workspaces());
        let workspaces = expect_push(&mut ui, method::STATE_NIRI_WORKSPACES).await;
        assert_eq!(workspaces["workspaces"][0]["active"], true);
        assert_eq!(workspaces["workspaces"][1]["empty"], true);
        // The active workspace has no windows yet: [] for DP-1.
        let apps = expect_push(&mut ui, method::STATE_NIRI_APPS).await;
        assert_eq!(apps["outputs"]["DP-1"], json!([]));

        fake.send(json!({"WindowsChanged": {"windows": [niri_tests::window(7, 1, true)]}}));
        let apps = expect_push(&mut ui, method::STATE_NIRI_APPS).await;
        assert_eq!(apps["outputs"]["DP-1"][0]["app_id"], "foot");
        expect_no_push(&mut ui, &h.socket).await;

        // A title change touches only the apps topic and closes nothing.
        let mut renamed = niri_tests::window(7, 1, true);
        renamed["title"] = json!("renamed");
        fake.send(json!({"WindowOpenedOrChanged": {"window": renamed}}));
        let apps = expect_push(&mut ui, method::STATE_NIRI_APPS).await;
        assert_eq!(apps["outputs"]["DP-1"][0]["title"], "renamed");
        expect_no_push(&mut ui, &h.socket).await;

        // A change and its revert in one batch (urgent on, off) leave the
        // workspaces where the UI already has them: no duplicate push.
        let urgent = |on: bool| json!({"WorkspaceUrgencyChanged": {"id": 2, "urgent": on}});
        // An apps change after it on the same stream proves the batch was
        // consumed: it must be the next push.
        let mut marker = niri_tests::window(7, 1, true);
        marker["title"] = json!("after the batch");
        let marker = json!({"WindowOpenedOrChanged": {"window": marker}});
        fake.events
            .send(format!("{}\n{}\n{marker}", urgent(true), urgent(false)))
            .unwrap();
        let apps = expect_push(&mut ui, method::STATE_NIRI_APPS).await;
        assert_eq!(apps["outputs"]["DP-1"][0]["title"], "after the batch");
        expect_no_push(&mut ui, &h.socket).await;

        // A window opening on workspace 2: workspace 2 is no longer empty
        // (workspaces topic), the active workspace's apps are unchanged (no
        // apps push), and open panels are dismissed.
        fake.send(json!({"WindowOpenedOrChanged": {"window": niri_tests::window(8, 2, false)}}));
        let workspaces = expect_push(&mut ui, method::STATE_NIRI_WORKSPACES).await;
        assert_eq!(workspaces["workspaces"][1]["empty"], false);
        expect_push(&mut ui, method::NIRI_DISMISS_PANELS).await;
        expect_no_push(&mut ui, &h.socket).await;

        // UI events become niri actions.
        ui.send(Message::notification(
            method::NIRI_FOCUS_WORKSPACE,
            json!({ "id": 2 }),
        ))
        .await;
        assert_eq!(
            next_action(&mut fake).await,
            json!({"Action": {"FocusWorkspace": {"reference": {"Id": 2}}}})
        );
        ui.send(Message::notification(
            method::NIRI_FOCUS_WINDOW,
            json!({ "id": 8 }),
        ))
        .await;
        assert_eq!(
            next_action(&mut fake).await,
            json!({"Action": {"FocusWindow": {"id": 8}}})
        );
        assert_eq!(status_field(&h.socket, "niri_connected").await, json!(true));

        // niri goes away: both topics are cleared.
        fake.stop();
        let workspaces = expect_push(&mut ui, method::STATE_NIRI_WORKSPACES).await;
        assert_eq!(workspaces, json!({ "connected": false, "workspaces": [] }));
        let apps = expect_push(&mut ui, method::STATE_NIRI_APPS).await;
        assert_eq!(apps["outputs"], json!({}));
    }

    #[tokio::test]
    async fn cli_ui_requests_are_forwarded() {
        let h = start().await;
        let socket = &h.socket;
        let mut cli = Client::connect(socket, "cli").await;
        let err = cli.call(method::UI_PING, None).await.unwrap_err();
        assert_eq!(err.code, code::UI_NOT_CONNECTED);

        let mut ui = Client::connect(socket, "ui").await;
        read_snapshot(&mut ui).await;
        let ui_task = tokio::spawn(async move {
            let request = ui.recv().await;
            assert_eq!(request.method.as_deref(), Some(method::UI_PING));
            ui.send(Message::response(
                request.id.unwrap(),
                Ok(json!({ "pong": true })),
            ))
            .await;
            ui
        });
        assert_eq!(cli.call(method::UI_PING, None).await.unwrap()["pong"], true);
        let _ui = ui_task.await.unwrap();
    }

    #[tokio::test]
    async fn unknown_cli_method_is_an_error() {
        let h = start().await;
        let socket = &h.socket;
        let mut cli = Client::connect(socket, "cli").await;
        assert_eq!(
            cli.call("nope", None).await.unwrap_err().code,
            code::METHOD_NOT_FOUND
        );
    }
}
