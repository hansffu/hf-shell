//! The niri IPC client: finds niri's socket, keeps an event-stream
//! connection open (reconnecting with backoff), replicates the compositor
//! state (`niri.rs`) and publishes it as two small topics plus a
//! "close panels" event stream. Actions (focus) use a separate short-lived
//! connection, because niri stops reading requests on an event stream.
//!
//! Without niri the shell keeps working: the topics say `connected: false`
//! and list nothing, and discovery is retried every few seconds.

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

use niri_ipc::{Action, Reply, Request, Response, WorkspaceReferenceArg};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;
use tokio::net::unix::OwnedWriteHalf;
use tokio::sync::{broadcast, watch};

use super::niri::{AppsView, State, WorkspacesView, parse_event};

const MIN_BACKOFF: Duration = Duration::from_millis(200);
const MAX_BACKOFF: Duration = Duration::from_secs(5);
const ACTION_TIMEOUT: Duration = Duration::from_secs(2);
/// Connect + EventStream handshake + first event (niri sends its initial
/// state right away) per candidate socket; a socket that doesn't get there
/// in time is skipped.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(1);

type EventLines = tokio::io::Lines<BufReader<tokio::net::unix::OwnedReadHalf>>;

/// A validated event stream: its first event line, the rest of the
/// stream, and the write half (kept open).
struct EventStream {
    first: String,
    lines: EventLines,
    _write: OwnedWriteHalf,
}

/// Where to look for niri's socket.
#[derive(Debug, Clone, Default)]
pub struct Discovery {
    /// `$NIRI_SOCKET`.
    pub env_socket: Option<PathBuf>,
    /// `$XDG_RUNTIME_DIR`, scanned for `niri.*.sock`.
    pub runtime_dir: Option<PathBuf>,
    /// `$WAYLAND_DISPLAY`: sockets of this display are preferred.
    pub wayland_display: Option<String>,
}

impl Discovery {
    pub fn from_env() -> Self {
        let var = |name| std::env::var_os(name).filter(|v| !v.is_empty());
        Self {
            env_socket: var("NIRI_SOCKET").map(PathBuf::from),
            runtime_dir: var("XDG_RUNTIME_DIR").map(PathBuf::from),
            wayland_display: var("WAYLAND_DISPLAY").map(|v| v.to_string_lossy().into_owned()),
        }
    }

    /// Socket paths to try, in order: `$NIRI_SOCKET`, then the runtime
    /// dir's `niri.*.sock`, those of `$WAYLAND_DISPLAY` first (AGS rule).
    pub fn candidates(&self) -> Vec<PathBuf> {
        let mut found: Vec<PathBuf> = self
            .runtime_dir
            .as_deref()
            .and_then(|dir| std::fs::read_dir(dir).ok())
            .into_iter()
            .flatten()
            .filter_map(|entry| entry.ok())
            .map(|entry| entry.path())
            .filter(|path| {
                path.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.starts_with("niri.") && n.ends_with(".sock") && n.len() > 10)
            })
            .collect();
        let display_prefix = self.wayland_display.as_ref().map(|d| format!("niri.{d}."));
        found.sort_by_key(|path| {
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            let preferred = display_prefix
                .as_ref()
                .is_some_and(|prefix| name.starts_with(prefix.as_str()));
            (!preferred, name.into_owned())
        });
        self.env_socket.iter().cloned().chain(found).collect()
    }

    /// The first candidate that accepts an event stream and sends its first
    /// event, with the stream (that event already read off it) and its
    /// write half (kept open: closing it may end the stream).
    async fn connect(&self) -> Option<(PathBuf, EventStream)> {
        let this = self.clone();
        let candidates = tokio::task::spawn_blocking(move || this.candidates())
            .await
            .unwrap_or_default();
        for path in candidates {
            match tokio::time::timeout(HANDSHAKE_TIMEOUT, open_event_stream(&path)).await {
                Ok(Ok(stream)) => return Some((path, stream)),
                Ok(Err(err)) => {
                    tracing::debug!(socket = %path.display(), %err, "not a usable niri socket")
                }
                Err(_) => tracing::debug!(socket = %path.display(), "niri socket timed out"),
            }
        }
        None
    }
}

pub struct Niri {
    workspaces: watch::Sender<WorkspacesView>,
    apps: watch::Sender<AppsView>,
    dismiss: broadcast::Sender<()>,
    /// Socket of the current event-stream connection, for actions.
    socket: Mutex<Option<PathBuf>>,
}

impl Default for Niri {
    fn default() -> Self {
        Self {
            workspaces: watch::Sender::new(WorkspacesView::default()),
            apps: watch::Sender::new(AppsView::default()),
            dismiss: broadcast::Sender::new(16),
            socket: Mutex::new(None),
        }
    }
}

impl Niri {
    pub fn subscribe_workspaces(&self) -> watch::Receiver<WorkspacesView> {
        self.workspaces.subscribe()
    }

    pub fn subscribe_apps(&self) -> watch::Receiver<AppsView> {
        self.apps.subscribe()
    }

    /// One message per niri event that should close an open panel.
    pub fn subscribe_dismiss(&self) -> broadcast::Receiver<()> {
        self.dismiss.subscribe()
    }

    pub fn connected(&self) -> bool {
        self.workspaces.borrow().connected
    }

    pub fn focus_workspace(&self, id: u64) {
        self.action(Action::FocusWorkspace {
            reference: WorkspaceReferenceArg::Id(id),
        });
    }

    pub fn focus_window(&self, id: u64) {
        self.action(Action::FocusWindow { id });
    }

    /// Send an action on its own connection, without waiting for it.
    fn action(&self, action: Action) {
        let Some(path) = self.socket.lock().unwrap().clone() else {
            tracing::debug!(?action, "niri not connected; dropping action");
            return;
        };
        tokio::spawn(async move {
            let request = Request::Action(action);
            match tokio::time::timeout(ACTION_TIMEOUT, send_request(&path, &request)).await {
                Ok(Ok(Ok(_))) => {}
                Ok(Ok(Err(err))) => tracing::warn!(?request, err, "niri refused an action"),
                Ok(Err(err)) => tracing::warn!(?request, %err, "niri action failed"),
                Err(_) => tracing::warn!(?request, "niri action timed out"),
            }
        });
    }

    fn publish(&self, state: &State, connected: bool) {
        let workspaces = state.workspaces_view(connected);
        self.workspaces.send_if_modified(|current| {
            let changed = *current != workspaces;
            if changed {
                *current = workspaces;
            }
            changed
        });
        let apps = state.apps_view();
        self.apps.send_if_modified(|current| {
            let changed = *current != apps;
            if changed {
                *current = apps;
            }
            changed
        });
    }

    /// Keep an event stream open for the lifetime of the backend.
    pub async fn run(&self, discovery: Discovery) {
        let mut backoff = MIN_BACKOFF;
        let mut announced_absent = false;
        loop {
            match discovery.connect().await {
                Some((path, stream)) => {
                    tracing::info!(socket = %path.display(), "connected to niri");
                    announced_absent = false;
                    *self.socket.lock().unwrap() = Some(path);
                    if let Err(err) = self.stream_events(stream).await {
                        tracing::warn!(%err, "niri event stream failed");
                    } else {
                        tracing::warn!("niri closed the event stream");
                    }
                    *self.socket.lock().unwrap() = None;
                    self.publish(&State::default(), false);
                    backoff = MIN_BACKOFF;
                }
                None => {
                    if !announced_absent {
                        tracing::info!("niri socket not found; retrying in the background");
                        announced_absent = true;
                    }
                }
            }
            tokio::time::sleep(backoff).await;
            backoff = (backoff * 2).min(MAX_BACKOFF);
        }
    }

    async fn stream_events(&self, stream: EventStream) -> std::io::Result<()> {
        let EventStream {
            first,
            mut lines,
            _write,
        } = stream;
        let mut state = State::default();
        self.handle_event(&mut state, &first);
        while let Some(line) = lines.next_line().await? {
            self.handle_event(&mut state, &line);
        }
        Ok(())
    }

    fn handle_event(&self, state: &mut State, line: &str) {
        match parse_event(line) {
            Ok(Some(event)) => {
                let dismiss = state.apply(event);
                self.publish(state, true);
                if dismiss {
                    let _ = self.dismiss.send(());
                }
            }
            // Still connected: publish so `connected` flips even when the
            // first event is one the shell skips.
            Ok(None) => self.publish(state, true),
            Err(err) => {
                tracing::warn!(%err, line, "unparseable niri event");
                self.publish(state, true);
            }
        }
    }
}

/// Connect and request the event stream; Err unless niri accepts it
/// (`Handled`) and sends a parseable first event.
async fn open_event_stream(path: &Path) -> std::io::Result<EventStream> {
    let (read, mut write) = UnixStream::connect(path).await?.into_split();
    write
        .write_all(request_line(&Request::EventStream).as_bytes())
        .await?;
    let mut lines = BufReader::new(read).lines();
    let reply = lines
        .next_line()
        .await?
        .ok_or_else(|| std::io::Error::other("closed before replying"))?;
    match serde_json::from_str::<Reply>(&reply)? {
        Ok(Response::Handled) => {}
        Ok(other) => {
            return Err(std::io::Error::other(format!(
                "unexpected event stream reply: {other:?}"
            )));
        }
        Err(err) => {
            return Err(std::io::Error::other(format!(
                "niri refused the event stream: {err}"
            )));
        }
    }
    let first = lines
        .next_line()
        .await?
        .ok_or_else(|| std::io::Error::other("closed before the initial state"))?;
    // A known event, or a well-formed one from a newer niri; anything else
    // is not a niri we can follow.
    parse_event(&first)
        .map_err(|err| std::io::Error::other(format!("unparseable initial event: {err}")))?;
    Ok(EventStream {
        first,
        lines,
        _write: write,
    })
}

fn request_line(request: &Request) -> String {
    let mut line = serde_json::to_string(request).expect("niri request serialises");
    line.push('\n');
    line
}

/// One request on a fresh connection; returns niri's reply.
async fn send_request(path: &Path, request: &Request) -> std::io::Result<Reply> {
    let stream = UnixStream::connect(path).await?;
    let (read, mut write) = stream.into_split();
    write.write_all(request_line(request).as_bytes()).await?;
    let reply = BufReader::new(read)
        .lines()
        .next_line()
        .await?
        .unwrap_or_default();
    Ok(serde_json::from_str(&reply)?)
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use serde_json::{Value, json};
    use std::sync::Arc;
    use tokio::io::AsyncBufReadExt;
    use tokio::net::UnixListener;
    use tokio::sync::mpsc;

    /// A scripted niri: accepts event-stream clients (feeding them lines
    /// sent through `events`) and records action requests.
    pub struct FakeNiri {
        pub path: PathBuf,
        pub events: mpsc::UnboundedSender<String>,
        pub actions: mpsc::UnboundedReceiver<Value>,
        task: tokio::task::JoinHandle<()>,
    }

    impl FakeNiri {
        /// Sends one event the shell ignores as the "initial state", so
        /// tests feed the real state themselves.
        pub fn start(path: PathBuf) -> Self {
            Self::with_initial(
                path,
                vec![json!({"OverviewOpenedOrClosed": {"is_open": false}})],
            )
        }

        /// Like niri, sends `initial` to every new event stream first.
        pub fn with_initial(path: PathBuf, initial: Vec<Value>) -> Self {
            let listener = UnixListener::bind(&path).unwrap();
            let (events, mut events_rx) = mpsc::unbounded_channel::<String>();
            let (actions_tx, actions) = mpsc::unbounded_channel();
            let task = tokio::spawn(async move {
                let mut streams = Vec::new();
                loop {
                    tokio::select! {
                        Ok((stream, _)) = listener.accept() => {
                            let (read, mut write) = stream.into_split();
                            let mut lines = BufReader::new(read).lines();
                            let Ok(Some(line)) = lines.next_line().await else { continue };
                            let request: Value = serde_json::from_str(&line).unwrap();
                            write.write_all(b"{\"Ok\":\"Handled\"}\n").await.unwrap();
                            if request == json!("EventStream") {
                                for event in &initial {
                                    let line = format!("{event}\n");
                                    write.write_all(line.as_bytes()).await.unwrap();
                                }
                                streams.push(write);
                            } else {
                                actions_tx.send(request).unwrap();
                            }
                        }
                        Some(line) = events_rx.recv() => {
                            for write in &mut streams {
                                let _ = write.write_all(format!("{line}\n").as_bytes()).await;
                            }
                        }
                        else => break,
                    }
                }
            });
            Self {
                path,
                events,
                actions,
                task,
            }
        }

        pub fn send(&self, event: Value) {
            self.events.send(event.to_string()).unwrap();
        }

        /// Close the listener and every stream ("niri exited").
        pub fn stop(self) {
            self.task.abort();
            let _ = std::fs::remove_file(&self.path);
        }
    }

    pub fn discovery(path: &Path) -> Discovery {
        Discovery {
            env_socket: Some(path.to_owned()),
            ..Default::default()
        }
    }

    pub fn two_workspaces() -> Value {
        json!({"WorkspacesChanged": {"workspaces": [
            {"id": 1, "idx": 1, "name": null, "output": "DP-1", "is_urgent": false,
             "is_active": true, "is_focused": true, "active_window_id": null},
            {"id": 2, "idx": 2, "name": null, "output": "DP-1", "is_urgent": false,
             "is_active": false, "is_focused": false, "active_window_id": null}
        ]}})
    }

    pub fn window(id: u64, workspace: u64, focused: bool) -> Value {
        json!({"id": id, "title": format!("w{id}"), "app_id": "foot", "pid": null,
               "workspace_id": workspace, "is_focused": focused, "is_floating": false,
               "is_urgent": false, "focus_timestamp": null,
               "layout": {"pos_in_scrolling_layout": [1, 1], "tile_size": [1.0, 1.0],
                          "window_size": [1, 1], "tile_pos_in_workspace_view": null,
                          "window_offset_in_tile": [0.0, 0.0]}})
    }

    async fn until<T: Clone>(rx: &mut watch::Receiver<T>, pred: impl Fn(&T) -> bool) -> T {
        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                let value = rx.borrow_and_update().clone();
                if pred(&value) {
                    return value;
                }
                rx.changed().await.unwrap();
            }
        })
        .await
        .expect("condition not reached")
    }

    #[test]
    fn candidates_prefer_env_then_this_display() {
        let dir = tempfile::tempdir().unwrap();
        for name in [
            "niri.wayland-0.1.sock",
            "niri.wayland-1.9.sock",
            "niri.sock",
            "other.sock",
            "niri.wayland-1.2.txt",
        ] {
            std::fs::write(dir.path().join(name), "").unwrap();
        }
        let d = Discovery {
            env_socket: Some("/env/niri.sock".into()),
            runtime_dir: Some(dir.path().into()),
            wayland_display: Some("wayland-1".into()),
        };
        let names: Vec<String> = d
            .candidates()
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            names,
            vec![
                "niri.sock",
                "niri.wayland-1.9.sock",
                "niri.wayland-0.1.sock"
            ],
            "env socket first (it is /env/niri.sock), then this display, then others"
        );
        assert_eq!(d.candidates()[0], PathBuf::from("/env/niri.sock"));
    }

    #[tokio::test]
    async fn falls_back_from_dead_env_socket_to_runtime_dir() {
        let dir = tempfile::tempdir().unwrap();
        let fake = FakeNiri::start(dir.path().join("niri.wayland-1.5.sock"));
        let d = Discovery {
            env_socket: Some(dir.path().join("gone.sock")),
            runtime_dir: Some(dir.path().into()),
            wayland_display: None,
        };
        let (path, _stream) = d.connect().await.expect("connects");
        assert_eq!(path, fake.path);
    }

    /// A socket that accepts connections and answers every request with
    /// `reply` lines (None: never answers), then closes or stays silent.
    fn bad_niri(
        path: &Path,
        reply: Option<&'static str>,
        close: bool,
    ) -> tokio::task::JoinHandle<()> {
        let listener = UnixListener::bind(path).unwrap();
        tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((stream, _)) = listener.accept().await {
                let (read, mut write) = stream.into_split();
                let mut lines = BufReader::new(read).lines();
                let _ = lines.next_line().await;
                if let Some(reply) = reply {
                    let _ = write.write_all(format!("{reply}\n").as_bytes()).await;
                }
                if !close {
                    held.push((lines, write));
                }
            }
        })
    }

    #[tokio::test]
    async fn skips_sockets_that_refuse_or_ignore_the_event_stream() {
        let handled = r#"{"Ok":"Handled"}"#;
        let mut cases = tokio::task::JoinSet::new();
        for (name, reply, close) in [
            (
                "refusing",
                Some(r#"{"Err":"no event stream for you"}"#),
                false,
            ),
            ("garbage", Some("hello"), false),
            ("silent", None, false),
            (
                "unexpected success",
                Some(r#"{"Ok":{"Version":"26.04"}}"#),
                false,
            ),
            ("handled, then closed", Some(handled), true),
            ("handled, then no initial state", Some(handled), false),
            (
                "handled, then a malformed event",
                Some(concat!(
                    r#"{"Ok":"Handled"}"#,
                    "\n",
                    r#"{"WindowClosed":{}}"#
                )),
                false,
            ),
            (
                "handled, then junk",
                Some(concat!(r#"{"Ok":"Handled"}"#, "\nnot json")),
                false,
            ),
        ] {
            // Concurrently: the silent ones each wait out the handshake
            // timeout.
            cases.spawn(async move {
                let dir = tempfile::tempdir().unwrap();
                let bad = dir.path().join("bad.sock");
                let _bad = bad_niri(&bad, reply, close);
                let fake = FakeNiri::start(dir.path().join("niri.wayland-1.5.sock"));
                let d = Discovery {
                    env_socket: Some(bad),
                    runtime_dir: Some(dir.path().into()),
                    wayland_display: None,
                };
                let (path, _stream) = tokio::time::timeout(Duration::from_secs(5), d.connect())
                    .await
                    .unwrap_or_else(|_| panic!("{name}: stalled"))
                    .unwrap_or_else(|| panic!("{name}: no socket"));
                assert_eq!(path, fake.path, "{name}");
            });
        }
        while let Some(case) = cases.join_next().await {
            case.unwrap();
        }
    }

    #[tokio::test]
    async fn replicates_publishes_and_reconnects() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("niri.sock");
        let fake = FakeNiri::start(path.clone());
        let niri = Arc::new(Niri::default());
        let mut workspaces = niri.subscribe_workspaces();
        let mut apps = niri.subscribe_apps();
        let mut dismiss = niri.subscribe_dismiss();
        assert!(!niri.connected());
        let runner = niri.clone();
        let d = discovery(&path);
        tokio::spawn(async move { runner.run(d).await });

        until(&mut workspaces, |w| w.connected).await;
        fake.send(two_workspaces());
        fake.send(json!({"WindowsChanged": {"windows": [window(7, 1, true)]}}));
        let view = until(&mut workspaces, |w| w.workspaces.len() == 2).await;
        assert!(view.workspaces[1].empty);
        let view = until(&mut apps, |a| a.outputs.contains_key("DP-1")).await;
        assert_eq!(view.outputs["DP-1"][0].id, 7);
        assert!(dismiss.try_recv().is_err(), "initial state doesn't dismiss");

        // An unknown event in between is skipped.
        fake.send(json!({"OverviewOpenedOrClosed": {"is_open": true}}));
        fake.send(json!({"WindowOpenedOrChanged": {"window": window(8, 1, true)}}));
        tokio::time::timeout(Duration::from_secs(3), dismiss.recv())
            .await
            .unwrap()
            .unwrap();

        // Actions go out on their own connection.
        let mut fake = fake;
        niri.focus_workspace(2);
        niri.focus_window(8);
        let first = tokio::time::timeout(Duration::from_secs(3), fake.actions.recv())
            .await
            .unwrap()
            .unwrap();
        let second = tokio::time::timeout(Duration::from_secs(3), fake.actions.recv())
            .await
            .unwrap()
            .unwrap();
        let mut got = vec![first, second];
        got.sort_by_key(|v| v.to_string());
        assert_eq!(
            got,
            vec![
                json!({"Action": {"FocusWindow": {"id": 8}}}),
                json!({"Action": {"FocusWorkspace": {"reference": {"Id": 2}}}}),
            ]
        );

        // niri exits: state is cleared; niri comes back: reconnect.
        fake.stop();
        let view = until(&mut workspaces, |w| !w.connected).await;
        assert!(view.workspaces.is_empty());
        assert!(apps.borrow().outputs.is_empty());
        let fake = FakeNiri::start(path.clone());
        until(&mut workspaces, |w| w.connected).await;
        fake.send(two_workspaces());
        until(&mut workspaces, |w| w.workspaces.len() == 2).await;
    }

    #[tokio::test]
    async fn the_initial_state_read_during_discovery_is_applied() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("niri.sock");
        let _fake = FakeNiri::with_initial(path.clone(), vec![two_workspaces()]);
        let niri = Arc::new(Niri::default());
        let mut workspaces = niri.subscribe_workspaces();
        let runner = niri.clone();
        tokio::spawn(async move { runner.run(discovery(&path)).await });
        let view = until(&mut workspaces, |w| w.connected).await;
        assert_eq!(view.workspaces.len(), 2);
    }

    #[tokio::test]
    async fn an_initial_event_from_a_newer_niri_is_accepted() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("niri.sock");
        let _fake = FakeNiri::with_initial(path.clone(), vec![json!({"FromNiri27": {"x": 1}})]);
        let (got, _stream) = discovery(&path).connect().await.expect("accepted");
        assert_eq!(got, path);
    }

    #[tokio::test]
    async fn actions_without_niri_are_dropped() {
        let niri = Niri::default();
        niri.focus_workspace(1); // must not panic or block
        assert!(!niri.connected());
    }
}
