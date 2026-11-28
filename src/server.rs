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
use tokio::sync::{mpsc, oneshot, watch};

use crate::config::Config;
use crate::protocol::{HelloParams, Kind, Message, Role, RpcError, code, method};
use crate::services::counter::Counter;

const HELLO_TIMEOUT: Duration = Duration::from_secs(5);
const UI_REQUEST_TIMEOUT: Duration = Duration::from_secs(1);

type Reply = oneshot::Sender<Result<Value, RpcError>>;

pub struct Shared {
    pub config: watch::Receiver<Config>,
    pub config_path: PathBuf,
    pub socket_path: PathBuf,
    pub counter: Counter,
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
            counter: Counter::default(),
            started: Instant::now(),
            next_conn: AtomicU64::new(1),
            ui: Mutex::new(None),
        }
    }

    fn ui_connected(&self) -> bool {
        self.ui.lock().unwrap().is_some()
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
    let mut counter_rx = shared.counter.subscribe();
    let config = config_rx.borrow_and_update().clone();
    send(Message::notification(
        method::STATE_THEME,
        config.theme.to_ui(),
    ));
    send(Message::notification(
        method::STATE_OUTPUTS,
        json!(config.outputs),
    ));
    send(counter_message(*counter_rx.borrow_and_update()));
    let mut sent = config;

    // Incremental updates, per topic, only on change.
    loop {
        tokio::select! {
            line = lines.next_line() => match line {
                Ok(Some(line)) => handle_ui_line(&line, conn, &shared),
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
                }
                sent = config;
            },
            Ok(()) = counter_rx.changed() => {
                send(counter_message(*counter_rx.borrow_and_update()));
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

fn counter_message(value: u64) -> Message {
    Message::notification(method::STATE_COUNTER, json!({ "value": value }))
}

fn handle_ui_line(line: &str, conn: u64, shared: &Shared) {
    let msg: Message = match serde_json::from_str(line) {
        Ok(msg) => msg,
        Err(err) => {
            tracing::warn!(%err, "invalid message from UI");
            return;
        }
    };
    match msg.kind() {
        Kind::Notification {
            method: method::COUNTER_INCREMENT,
        } => {
            shared.counter.increment();
        }
        Kind::Notification { method } => tracing::debug!(method, "ignoring UI notification"),
        Kind::Response { id } => {
            let Some(id) = id.as_u64() else { return };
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
            "config_path": shared.config_path,
            "socket_path": shared.socket_path,
        })),
        method::COUNTER_GET => Ok(json!({ "value": shared.counter.get() })),
        method::COUNTER_INCREMENT => Ok(json!({ "value": shared.counter.increment() })),
        method::COUNTER_RESET => Ok(json!({ "value": shared.counter.reset() })),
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

    async fn start() -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let socket = dir.path().join("test.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        let (_tx, config) = watch::channel(Config::default());
        let shared = Arc::new(Shared::new(config, "config.toml".into(), socket.clone()));
        tokio::spawn(serve(listener, shared));
        (dir, socket)
    }

    #[tokio::test]
    async fn ui_gets_snapshot_and_counter_updates() {
        let (_dir, socket) = start().await;
        let mut ui = Client::connect(&socket, "ui").await;
        assert_eq!(ui.recv().await.method.as_deref(), Some(method::STATE_THEME));
        assert_eq!(
            ui.recv().await.method.as_deref(),
            Some(method::STATE_OUTPUTS)
        );
        let counter = ui.recv().await;
        assert_eq!(counter.params.unwrap()["value"], 0);

        ui.send(Message::notification(
            method::COUNTER_INCREMENT,
            Value::Null,
        ))
        .await;
        assert_eq!(ui.recv().await.params.unwrap()["value"], 1);

        let mut cli = Client::connect(&socket, "cli").await;
        assert_eq!(
            cli.call(method::COUNTER_INCREMENT, None).await.unwrap()["value"],
            2
        );
        assert_eq!(ui.recv().await.params.unwrap()["value"], 2);
    }

    #[tokio::test]
    async fn cli_ui_requests_are_forwarded() {
        let (_dir, socket) = start().await;
        let mut cli = Client::connect(&socket, "cli").await;
        let err = cli.call(method::UI_PING, None).await.unwrap_err();
        assert_eq!(err.code, code::UI_NOT_CONNECTED);

        let mut ui = Client::connect(&socket, "ui").await;
        for _ in 0..3 {
            ui.recv().await; // snapshot
        }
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
        let (_dir, socket) = start().await;
        let mut cli = Client::connect(&socket, "cli").await;
        assert_eq!(
            cli.call("nope", None).await.unwrap_err().code,
            code::METHOD_NOT_FOUND
        );
    }
}
