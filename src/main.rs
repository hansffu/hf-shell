//! hf-shell: a Niri desktop shell.
//!
//! `hf-shell` (or `hf-shell run`) starts the backend, which supervises the
//! Quickshell UI. Every other subcommand is a client of the running backend.

mod client;
mod config;
mod config_watch;
mod protocol;
mod server;
mod services;
mod supervisor;

use std::ffi::OsString;
use std::os::fd::AsRawFd;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::Arc;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use serde_json::{Value, json};
use tokio::net::UnixListener;
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::watch;

use client::CallError;
use protocol::{code, method};

#[derive(Parser)]
#[command(
    name = "hf-shell",
    version,
    about = "Niri desktop shell (Quickshell UI, Rust backend)"
)]
struct Cli {
    /// Print command results as JSON.
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    /// Start the shell (the default when no command is given).
    Run,
    /// Show the state of the running shell.
    Status,
    /// Talk to the UI process directly.
    Ui {
        #[command(subcommand)]
        command: UiCommand,
    },
    /// Show or hide the bar.
    Bar {
        #[command(subcommand)]
        action: BarAction,
        /// Only this output (connector name, e.g. DP-1). Default: all outputs.
        #[arg(long, global = true)]
        output: Option<String>,
    },
    /// Open, toggle or close bar panels (e.g. the clock's calendar).
    Panel {
        #[command(subcommand)]
        action: PanelAction,
    },
}

#[derive(Subcommand)]
enum UiCommand {
    /// Round-trip through the backend to the UI and back.
    Ping,
    /// Print the state the UI currently holds and renders (JSON). Used by the
    /// e2e tests to wait for the UI before asserting or taking screenshots.
    Inspect,
}

#[derive(Subcommand, Clone, Copy)]
enum BarAction {
    Toggle,
    Show,
    Hide,
}

#[derive(Subcommand, Clone)]
enum PanelAction {
    /// Open a panel (closing any other open panel).
    Open {
        /// Panel name, e.g. `clock`.
        name: String,
        /// Output to open it on (connector name). Default: the primary output.
        #[arg(long)]
        output: Option<String>,
    },
    /// Open the panel, or close it if it is already open on that output.
    Toggle {
        name: String,
        #[arg(long)]
        output: Option<String>,
    },
    /// Close the named panel, or any open panel when no name is given.
    Close { name: Option<String> },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("tokio runtime");

    match cli.command.unwrap_or(Command::Run) {
        Command::Run => {
            init_tracing();
            match runtime.block_on(run_shell()) {
                Ok(code) => code,
                Err(err) => {
                    tracing::error!("{err:#}");
                    ExitCode::FAILURE
                }
            }
        }
        command => runtime.block_on(run_client(command, cli.json)),
    }
}

fn init_tracing() {
    use tracing_subscriber::EnvFilter;
    let filter = EnvFilter::try_from_env("HF_SHELL_LOG").unwrap_or_else(|_| EnvFilter::new("info"));
    tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_writer(std::io::stderr)
        .init();
}

// ---------------------------------------------------------------------------
// Paths

struct RuntimePaths {
    socket: PathBuf,
    lock: PathBuf,
}

/// `$HF_SHELL_SOCKET`, else `$XDG_RUNTIME_DIR/hf-shell/hf-shell.sock`. The
/// lock file sits next to the socket, so a custom socket gives an
/// independent instance (useful for development).
fn runtime_paths() -> RuntimePaths {
    let socket = std::env::var_os("HF_SHELL_SOCKET")
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            let runtime = std::env::var_os("XDG_RUNTIME_DIR")
                .filter(|s| !s.is_empty())
                .map(PathBuf::from)
                // SAFETY: getuid never fails.
                .unwrap_or_else(|| {
                    PathBuf::from(format!("/tmp/hf-shell-{}", unsafe { libc::getuid() }))
                });
            runtime.join("hf-shell").join("hf-shell.sock")
        });
    let lock = socket.with_extension("lock");
    RuntimePaths { socket, lock }
}

/// The QML entry directory and whether it is the installed (immutable) copy.
fn qml_dir() -> (PathBuf, bool) {
    if let Some(dir) = std::env::var_os("HF_SHELL_QML_DIR").filter(|s| !s.is_empty()) {
        return (dir.into(), false);
    }
    match option_env!("HF_SHELL_DEFAULT_QML_DIR") {
        Some(dir) => (dir.into(), true),
        None => (Path::new(env!("CARGO_MANIFEST_DIR")).join("qml"), false),
    }
}

fn quickshell_bin() -> OsString {
    std::env::var_os("HF_SHELL_QUICKSHELL")
        .filter(|s| !s.is_empty())
        .or_else(|| option_env!("HF_SHELL_DEFAULT_QUICKSHELL").map(OsString::from))
        .unwrap_or_else(|| "quickshell".into())
}

// ---------------------------------------------------------------------------
// Backend

async fn run_shell() -> Result<ExitCode> {
    let paths = runtime_paths();
    if let Some(dir) = paths.socket.parent() {
        std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)
            .with_context(|| format!("creating {}", dir.display()))?;
    }

    let Some(_lock) = acquire_lock(&paths.lock)? else {
        eprintln!(
            "hf-shell is already running (lock: {})",
            paths.lock.display()
        );
        return Ok(ExitCode::FAILURE);
    };

    // We hold the lock, so any existing socket is stale.
    let _ = std::fs::remove_file(&paths.socket);
    let listener = UnixListener::bind(&paths.socket)
        .with_context(|| format!("binding {}", paths.socket.display()))?;
    tracing::info!(socket = %paths.socket.display(), "listening");

    let config_path = config::config_path();
    let config = config_watch::spawn(config_path.clone());
    let shared = Arc::new(
        server::Shared::new(config, config_path, paths.socket.clone())
            .with_override_file(services::outputs::override_path()),
    );
    let ui_config = shared.config.clone();
    let niri = shared.niri.clone();
    tokio::spawn(async move { niri.run(services::niri_ipc::Discovery::from_env()).await });
    let audio = shared.audio.clone();
    tokio::spawn(async move { audio.run().await });
    let backlight = shared.backlight.clone();
    tokio::spawn(async move { backlight.run(services::backlight::dir_from_env()).await });
    tokio::spawn(server::serve(listener, shared));

    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let mut sigterm = signal(SignalKind::terminate())?;
    let mut sigint = signal(SignalKind::interrupt())?;
    tokio::spawn(async move {
        tokio::select! {
            _ = sigterm.recv() => {}
            _ = sigint.recv() => {}
        }
        tracing::info!("shutting down");
        let _ = shutdown_tx.send(true);
    });

    let (qml_dir, packaged) = qml_dir();
    let ui = supervisor::UiCommand {
        quickshell: quickshell_bin(),
        qml_dir,
        socket: paths.socket.clone(),
        packaged,
    };
    let result = supervisor::run(ui, ui_config, shutdown_rx).await;
    let _ = std::fs::remove_file(&paths.socket);
    result.map(|()| ExitCode::SUCCESS)
}

/// Exclusive, non-blocking `flock`. `None` if another instance holds it.
fn acquire_lock(path: &Path) -> Result<Option<std::fs::File>> {
    let file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .mode(0o600)
        .open(path)
        .with_context(|| format!("opening {}", path.display()))?;
    // SAFETY: valid fd owned by `file`.
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
        Ok(Some(file))
    } else {
        let err = std::io::Error::last_os_error();
        if err.raw_os_error() == Some(libc::EWOULDBLOCK) {
            Ok(None)
        } else {
            Err(err).with_context(|| format!("locking {}", path.display()))
        }
    }
}

// ---------------------------------------------------------------------------
// Client commands

async fn run_client(command: Command, as_json: bool) -> ExitCode {
    let (method, params): (&str, Option<Value>) = match &command {
        Command::Run => unreachable!(),
        Command::Status => (method::STATUS, None),
        Command::Ui {
            command: UiCommand::Ping,
        } => (method::UI_PING, None),
        Command::Ui {
            command: UiCommand::Inspect,
        } => (method::UI_INSPECT, None),
        Command::Bar { action, output } => {
            (method::UI_BAR, Some(bar_params(*action, output.clone())))
        }
        Command::Panel { action } => (method::UI_PANEL, Some(panel_params(action))),
    };
    let paths = runtime_paths();
    match client::call(&paths.socket, method, params).await {
        Ok(result) => {
            if as_json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&result).unwrap_or_default()
                );
            } else {
                println!("{}", describe(&command, &result));
            }
            ExitCode::SUCCESS
        }
        Err(CallError::NotRunning) => {
            eprintln!(
                "hf-shell is not running (nothing listening on {})",
                paths.socket.display()
            );
            ExitCode::from(2)
        }
        Err(CallError::Rpc(err)) => {
            eprintln!("hf-shell: {}", err.message);
            let ui_unavailable = matches!(
                err.code,
                code::UI_NOT_CONNECTED | code::UI_TIMEOUT | code::UI_DISCONNECTED
            );
            ExitCode::from(if ui_unavailable { 2 } else { 1 })
        }
        Err(CallError::Io(err)) => {
            eprintln!("hf-shell: {err}");
            ExitCode::FAILURE
        }
    }
}

fn bar_params(action: BarAction, output: Option<String>) -> Value {
    let action = match action {
        BarAction::Toggle => "toggle",
        BarAction::Show => "show",
        BarAction::Hide => "hide",
    };
    json!({ "action": action, "output": output })
}

fn panel_params(action: &PanelAction) -> Value {
    match action {
        PanelAction::Open { name, output } => {
            json!({ "action": "open", "name": name, "output": output })
        }
        PanelAction::Toggle { name, output } => {
            json!({ "action": "toggle", "name": name, "output": output })
        }
        PanelAction::Close { name } => json!({ "action": "close", "name": name, "output": null }),
    }
}

fn describe(command: &Command, result: &Value) -> String {
    match command {
        Command::Status => format!(
            "hf-shell {} (pid {}, up {})\nUI: {}\nniri: {}\nprimary output: {}\nbacklight: {}\nconfig: {}\nsocket: {}",
            result["version"].as_str().unwrap_or("?"),
            result["pid"],
            format_duration(result["uptime_secs"].as_u64().unwrap_or(0)),
            if result["ui_connected"].as_bool() == Some(true) {
                "connected"
            } else {
                "not connected"
            },
            if result["niri_connected"].as_bool() == Some(true) {
                "connected"
            } else {
                "not connected"
            },
            result["primary_output"].as_str().unwrap_or("none"),
            result["backlight"].as_str().unwrap_or("none"),
            result["config_path"].as_str().unwrap_or("?"),
            result["socket_path"].as_str().unwrap_or("?"),
        ),
        Command::Ui {
            command: UiCommand::Ping,
        } => format!("pong from UI (screens: {})", join(&result["screens"])),
        Command::Ui {
            command: UiCommand::Inspect,
        } => serde_json::to_string_pretty(result).unwrap_or_default(),
        Command::Bar { .. } => {
            let hidden = join(&result["hidden"]);
            if hidden.is_empty() {
                "bar visible on all outputs".into()
            } else {
                format!("bar hidden on: {hidden}")
            }
        }
        Command::Panel { .. } => match result["panel"].as_object() {
            Some(panel) => format!(
                "{} open on {}",
                panel["name"].as_str().unwrap_or("?"),
                panel["output"].as_str().unwrap_or("?")
            ),
            None => "no panel open".into(),
        },
        Command::Run => String::new(),
    }
}

fn join(list: &Value) -> String {
    list.as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join(", ")
        })
        .unwrap_or_default()
}

fn format_duration(secs: u64) -> String {
    match secs {
        s if s >= 3600 => format!("{}h {}m", s / 3600, s % 3600 / 60),
        s if s >= 60 => format!("{}m {}s", s / 60, s % 60),
        s => format!("{s}s"),
    }
}
