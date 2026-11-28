# Project Instructions

hf-shell is a Niri desktop shell. **Quickshell (QML)** draws the UI; a
**Rust/Tokio backend** owns configuration, durable state and integrations
Quickshell does not provide; the same Rust binary is the **CLI**. The old
AGS/Astal implementation is on `main` / tag `ags-final` for reference only —
do not port it line by line. The migration backlog is `TODO.org`; keep it
updated (tick items, add discovered edge cases) as part of every change.

## Processes

```
niri ─▶ hf-shell (backend, tokio current_thread)
          ├─ owns config.toml watch, services, state
          ├─ listens on $XDG_RUNTIME_DIR/hf-shell/hf-shell.sock
          └─ supervises ▶ quickshell -p <qml dir>   (UI client of the socket)
hf-shell <command> ──────▶ same socket (CLI client)
```

- The backend binds the socket before spawning Quickshell, restarts the UI
  with backoff when it dies, and the UI dies with the backend (PDEATHSIG).
- Backend state survives UI restarts; the UI gets a full snapshot on connect.
- Quickshell's own crash handler is disabled (`QS_DISABLE_CRASH_HANDLER`);
  restarting is the supervisor's job.

## Where does new code go?

| Put it in **QML** when… | Put it in **Rust** when… |
| --- | --- |
| It is layout, styling, animation, input handling | It needs a persistent socket/stream (Niri IPC, Goblins JSON-RPC) |
| It is transient UI state (panel open, hover, query text) | It must persist, or be shared by all monitors/windows |
| A Quickshell module covers it: `SystemClock`, `Services.Pipewire`, `Services.Notifications`, `Services.SystemTray`, `Services.UPower`, `Services.Mpris`, `Bluetooth`, `Networking`, `DesktopEntries`, `Wayland.ToplevelManager` | It parses files (TOML, JSON state files), samples /proc or /sys, or orchestrates external processes |
| | A CLI command must work even when the UI is down |

Prefer Quickshell built-ins over reimplementing them in Rust. QML must not
poll files or keep long-lived helper processes — ask the backend. Rust must not
make layout decisions.

## Protocol (`src/protocol.rs` ↔ `qml/services/Backend.qml`)

- Newline-delimited JSON-RPC 2.0 over the Unix socket. First message:
  `hello { role: "ui" | "cli" }`.
- Method names are `domain.verb` (`counter.increment`, `ui.bar`).
- Backend → UI state is `state.<topic>` notifications: one snapshot after
  `hello`, then **only when that topic changed**. Keep topics small so a change
  only touches the QML properties that depend on it. Never broadcast "everything changed".
- UI → backend events are notifications (no reply needed); the UI never
  mutates backend-owned properties locally — it sends an event and renders
  the pushed state.
- CLI requests are answered by the backend, except `ui.*`, which the backend
  forwards to the UI (1 s timeout) and relays the answer back. Handlers live in
  `Backend.requestHandlers`; they return JSON-serialisable values and may throw.
- Error codes are in `protocol::code`. CLI exit codes: 0 ok, 1 error,
  2 not running / UI unavailable.
- Adding a command: method constant in `protocol.rs` → handler (backend
  `server::dispatch_cli` or QML `requestHandlers`) → clap subcommand and
  `describe()` in `main.rs` → README CLI table → test.

## Rust conventions

- Single crate; modules: `config` (TOML semantics), `config_watch`,
  `protocol`, `server`, `supervisor`, `client`, `services/*`.
- A service owns its state and publishes it through `tokio::sync::watch`
  (or `broadcast` for event streams). The server subscribes and pushes changes;
  services don't know about sockets. See `services/counter.rs` for the shape.
- Runtime is `current_thread`: never block it. Use async I/O, or
  `spawn_blocking` for unavoidable blocking calls. Prefer event sources
  (inotify, sockets, D-Bus signals) over polling; if you must poll, poll once in
  the backend, not per monitor.
- `anyhow` at the edges (startup, CLI); typed errors / `RpcError` inside the protocol.
- Std `Mutex` is fine for short critical sections; never hold it across `.await`.
- Every behavioural rule inherited from the AGS shell gets a unit test (see `config.rs`).

## QML conventions

- Root-relative imports: `import qs.services`, `import qs.theme`, `import qs.bar`.
  Directories group by feature (`bar/`, later `panels/`, `launcher/`, …);
  `services/` holds singletons that bridge to the backend or wrap Quickshell
  services; `theme/Theme.qml` is the only source of colours and metrics.
- Singletons: `pragma Singleton` + `Singleton { }` (Quickshell registers them
  automatically).
- Never name a property `onSomething` — QML treats it as a signal handler.
- Use typed function signatures (`function f(x: string): void`).
- Per-screen windows come from `Variants { model: Quickshell.screens }`;
  identify screens by `ShellScreen.name` (the connector, e.g. `DP-1`).
- Closed panels should not exist: use `Loader { active: … }` / `LazyLoader`.
- No `Timer`-based polling for data. Timers are for UI mechanics only
  (debounce, animation, popup timeouts).
- Layer surfaces: set `WlrLayershell.namespace` statically (it cannot change
  after the surface is created). Existing namespace contract: `hf-shell-bar`
  (Niri blur rules depend on it).

## External contract — do not break

- Flake output `packages.x86_64-linux.default`, executable `hf-shell`, no-arg
  start; must build with consumer `inputs.nixpkgs.follows` (nixos-26.05+,
  Quickshell ≥ 0.3.0).
- `config.toml` location and semantics (README "Theming"/"Primary output",
  tests in `src/config.rs`), `HF_SHELL_THEME_CONFIG`, `HF_SHELL_ICON_THEME`.
- Layer namespace `hf-shell-bar`; bar anchored left/top/bottom, exclusive.

## Workflow

```sh
nix develop                 # cargo, clippy, rustfmt, rust-analyzer, quickshell, qmllint
cargo test && cargo clippy --all-targets && cargo fmt
cargo run                   # backend + UI from ./qml with QML hot reload
HF_SHELL_LOG=debug cargo run
nix build                   # packaged build, runs tests; flake only sees git-tracked files
```

- Verify Quickshell APIs against the v0.3 docs (https://quickshell.org/docs/)
  or source — not memory. Check that an API exists in 0.3.0 (nixos-26.05), not
  only in the latest release.
- Validate UI changes at runtime: run the shell, use the CLI
  (`hf-shell status`, `hf-shell ui ping`), `niri msg layers`, and a `grim`
  screenshot. When killing processes in scripts, match precisely (e.g.
  `pgrep -f '^/nix/store/[^ ]*quickshell'`) — loose `pkill -f` patterns can match your own shell.
