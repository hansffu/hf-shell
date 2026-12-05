# Project Instructions

hf-shell is a Niri desktop shell. **Quickshell (QML)** draws the UI; a
**Rust/Tokio backend** owns configuration, durable state and integrations
Quickshell does not provide; the same Rust binary is the **CLI**. The old
AGS/Astal implementation is on `main` / tag `ags-final` for reference only —
do not port it line by line. The migration backlog is `TODO.org`; keep it
updated (tick items, add discovered edge cases) as part of every change.
Words for UI parts and internals are defined in `GLOSSARY.org`; use them
consistently and add new ones there.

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
| It is transient UI state (panel open, hover, query text), even if it is lost on a UI restart | It must persist (state files), or must outlive the UI |
| A Quickshell module covers it: `SystemClock`, `Services.Pipewire`, `Services.Notifications`, `Services.SystemTray`, `Services.UPower`, `Services.Mpris`, `Bluetooth`, `Networking`, `DesktopEntries`, `Wayland.ToplevelManager` | It parses config/state files with rules worth unit tests (TOML, JSON state) |
| It reads a few small files (`FileView`, asynchronous) or runs a user-started process (`Process`, `execDetached`), e.g. the system monitor, the screen toolkit | It could block or load the UI thread (heavy parsing, many files, blocking I/O) |
| | A CLI command must work even when the UI is down |

Rust has a real complexity cost (protocol topic, wiring, two places to
test): use it only for a clear benefit from the right column, not to
survive UI restarts (the user doesn't need that). Prefer Quickshell
built-ins over reimplementing them in Rust. QML may read small files on a
`Timer` (one singleton for all bars, `FileView` loads off the GUI thread)
and own a user-started process (a recording); it must not keep helper
processes for data that the backend already has. Starting a desktop app
(e.g. a settings app) is fine from QML: `services/AppLauncher`
(`Quickshell.execDetached`, first installed of a candidate list). Rust must
not make layout decisions.

## Protocol (`src/protocol.rs` ↔ `qml/services/Backend.qml`)

- Newline-delimited JSON-RPC 2.0 over the Unix socket. First message:
  `hello { role: "ui" | "cli" }`.
- Method names are `domain.verb` (`niri.focus_window`, `ui.bar`).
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
  `protocol`, `server`, `supervisor`, `client`, `services/*`
  (`niri`, `niri_ipc`, `outputs`, `audio_devices`: PipeWire device
  profiles via `pw-dump --monitor` / `pw-cli`, which Quickshell lacks;
  `backlight`: brightness for the OSD via inotify + kernel uevents).
- A service owns its state and publishes it through `tokio::sync::watch`
  (or `broadcast` for event streams). The server subscribes and pushes changes;
  services don't know about sockets. See `services/niri_ipc.rs` for the shape
  (two `watch` topics plus a `broadcast` event stream).
- Niri: `services/niri.rs` (state reducer + ported AGS rules, unit-tested)
  and `services/niri_ipc.rs` (socket discovery, event stream, reconnect,
  actions). Wire types come from the `niri-ipc` crate, pinned with `=` to
  one niri release; unknown events are skipped, never fatal. Quickshell's
  `WindowManager` (ext-workspace) and `ToplevelManager` were evaluated and
  not used: no per-workspace windows, layout positions or niri events.
- Runtime is `current_thread`: never block it. Use async I/O, or
  `spawn_blocking` for unavoidable blocking calls. Prefer event sources
  (inotify, sockets, D-Bus signals) over polling; if you must poll, poll once in
  the backend, not per monitor.
- `anyhow` at the edges (startup, CLI); typed errors / `RpcError` inside the protocol.
- Std `Mutex` is fine for short critical sections; never hold it across `.await`.
- Every behavioural rule inherited from the AGS shell gets a unit test (see `config.rs`).

## QML conventions

- Root-relative imports: `import qs.services`, `import qs.theme`, `import qs.bar`.
  Directories group by feature (`bar/`, `panels/`, later `launcher/`, …),
  `widgets/` holds shared controls;
  `services/` holds singletons that bridge to the backend or wrap Quickshell
  services; `theme/Theme.qml` is the only source of colours and metrics.
- Singletons: `pragma Singleton` + `Singleton { }` (Quickshell registers them
  automatically).
- Never name a property `onSomething` — QML treats it as a signal handler.
- Windows whose colour comes from `Theme` set `surfaceFormat.opaque: false`:
  the surface format is fixed at creation, before the theme snapshot (and
  `background_opacity`) arrives.
- Use typed function signatures (`function f(x: string): void`).
- Per-screen windows come from `Variants { model: Quickshell.screens }`;
  identify screens by `ShellScreen.name` (the connector, e.g. `DP-1`).
- Closed panels should not exist: use `Loader { active: … }` / `LazyLoader`,
  or `Variants` keyed by an opening (see below).
- Bar buttons use `bar/BarButton.qml` (hover/active styling, `tooltip`,
  Theme metrics; `geometry()` for `ui inspect` `bars[].buttons`).
- Panel controls live in `widgets/` (`Button`, `Switch`, `ToggleButton`,
  `Slider`, `Select`): they show the state they are given and emit the
  user's action; the owner changes the state. `Select` opens inline (the
  panel grows) and takes focus while open, so Escape closes it before the
  panel.
- Symbolic icons use `widgets/SymbolicIcon.qml` (theme icon as an alpha mask
  over a Theme colour, so it matches the palette exactly); the e2e `HfTest`
  theme's symbolic icons are solid `#ff00ff`, so pixel checks see the
  recolouring.
- Panels (`panels/`): `PanelState` (singleton) holds the one open panel
  `{name, output, gen}`; `PanelHost` (one per bar) draws it **inside the
  bar's own layer surface**: niri computes blur/xray per surface, so a
  separate panel surface got a different backdrop than the bar (a hard edge
  on real niri). While a panel is open the bar (the full-output frame)
  takes `keyboardFocus: Exclusive`, its input mask grows to the whole
  output (a click outside the panel and the strip's buttons dismisses it),
  and its `BackgroundEffect.blurRegion` (ext-background-effect) is the frame
  plus the panel's shape. Not a `PopupWindow`: a grabbing xdg popup needs an
  input serial, so it can't open from the CLI/keybindings. Other outputs get
  a transparent `hf-shell-scrim` surface (their strip stays clickable). Not a
  scrim with an input hole on the panel's own output: a transparent surface
  doesn't redraw, so its changed input region never reached the compositor.
  Shape: square on the bar side, `Theme.panelRadius` outer corners, concave
  `Theme.panelTail` tails into the bar or the frame edge it touches; centred
  on its bar button.
  One shape per bar (`panels/PanelGeometry.js` canonical geometry, drawn
  and animated by `PanelHost`): open grows out of the button, close shrinks
  back, switching morphs it (`Theme.panelBlob*`); content per opening fades
  inside it. `ui inspect` `panelWindow.transition` / `drawn` expose it.
  The e2e-only `kit` panel (`HF_SHELL_E2E_KIT_PANEL`) exercises the framework
  without a real consumer. Panels are created per opening (`gen`), so content
  state resets on every open and an old one can only `dismiss(gen)` its own
  opening. New panel: content component using `Panel`/`PanelSection` chrome,
  its name in `PanelState.names`, a component in `PanelHost.components`, the
  trigger button in the bar's `PanelHost.buttons`; optional `inspect()` on the
  content (with `targets` for e2e clicks) shows up in `ui inspect`.
- Timers are for UI mechanics (debounce, animation, popup timeouts) and
  for sampling small files where nothing notifies (the system monitor's
  one 1 s sampler); never one per bar/monitor.
- Layer surfaces: set `WlrLayershell.namespace` statically (it cannot change
  after the surface is created). Existing namespace contract: `hf-shell-bar`
  (Niri blur rules depend on it): the frame, one full-output surface per
  screen (strip + 7 px edges around a rounded hole, `bar/Bar.qml`) that
  also draws panels, the OSD notch and the notification popups'
  container. `hf-shell-strut`: four invisible
  surfaces per screen reserving the strip and the edges (`bar/Struts.qml`;
  a layer surface reserves one edge only). `hf-shell-scrim` is the
  outside-click catcher on outputs other than the open panel's (must not be
  blurred); on its own output the bar takes outside clicks, and so does
  the bar showing notification popups (no scrim there: the cards must
  stay above the catcher whatever the stacking order).
- Frame painting (`bar/Bar.qml`): frame, panel shape and notch are drawn
  in the opaque RGB of `Theme.bg` in one layer whose opacity is the
  effective alpha (`Theme.panelBg.a`: theme alpha x `background_opacity`),
  so overlaps never blend twice; the shadow is the frame (and notch) in
  black, shifted and blurred, under them in that layer. Its source is a
  `ShaderEffectSource` (`hideSource`), not a hidden layer: Shapes in an
  invisible subtree aren't polished, so a changing path never updated. `PanelHost` covers the
  hole: panel geometry is in hole coordinates (`originY` on screen), its
  `inputRect`/`blurParts` in surface coordinates.
- Notifications: `services/Notifications.qml` owns the server, history,
  popups and do not disturb (UI state: lost on a UI restart, by decision);
  `services/Osd.qml` the OSD (volume/mic from Quickshell, brightness pushed
  by the backend as `osd.brightness`), drawn as `osd/Notch.qml` in the
  primary bar's frame (PanelGeometry transposed onto the top edge), and
  the popups as `notifications/Popups.qml` in the same frame: a container
  in the top-right corner (PanelGeometry mirrored onto the right edge)
  that drops out of the top edge; its cards are `rows` kept in step with
  `Notifications.popups` synchronously (leaving cards stay in place until
  their exit ends; exit kind per removal: `Notifications.exitKinds`), not
  a `ListView` (its removals are deferred to the next layout and a removed
  first item leaves a gap at the top);
  countdowns live in `Notifications`, so the stack is the same on
  whichever bar draws it. Input is limited to the cards and the Dismiss all
  button.

## External contract — do not break

- Flake output `packages.x86_64-linux.default`, executable `hf-shell`, no-arg
  start; must build with consumer `inputs.nixpkgs.follows` (nixos-26.05+,
  Quickshell ≥ 0.3.0).
- `config.toml` location and semantics (README "Theming"/"Primary output",
  tests in `src/config.rs`), `HF_SHELL_THEME_CONFIG`, `HF_SHELL_ICON_THEME`.
- Layer namespace `hf-shell-bar`: the frame, anchored on all four edges,
  not exclusive; `hf-shell-strut` surfaces reserve `[appearance] bar_width`
  (default 40) logical px on the left and `edge_width` (default 7; 0: no
  edge struts) on the other edges, at `scale = 1` (the default; the scale
  is the UI's `QT_SCALE_FACTOR` and multiplies them, a fraction dropped:
  60/10 at 1.5). `ui inspect` reports Qt units (compositor
  logical px / scale). Notification popups and the OSD are
  drawn in `hf-shell-bar` (no `hf-shell-notifications` surface since M5c).

## Testing and visual review

Small visual-only tweaks, such as shadows, colours, or spacing, get a visual
check in the running shell or an existing screenshot scenario. They require
neither TDD nor a reviewer agent. Keep automated assertions focused on
behaviour and integrations.

Behaviour changes are test-driven: **red → green → refactor.** Write the test
first, run it and see it fail *for the expected reason*, then implement until
it passes. A test that was never seen failing is not trusted. Bug fixes start
with a test that reproduces the bug.

Use the lowest layer that can express the behaviour:

| Layer | Tool | For |
| --- | --- | --- |
| Rust unit | `cargo test` (`#[cfg(test)]` next to the code) | parsing, rules ported from AGS, service state transitions |
| Backend integration | `server.rs` tests with fake `ui`/`cli` clients over a real socket | protocol, routing, snapshots, `ui.*` forwarding |
| End-to-end scenario | `tests/e2e/headless.sh` | user-visible behaviour, CLI → UI, config reload, lifecycle |
| Visual inspection | running shell or scenario `snapshot`s read as PNGs | layout, spacing, alignment, colour, typography |

- Keep QML logic thin; QML behaviour is tested end-to-end. Push decisions
  that need unit tests into Rust.
- E2E checks observe through the CLI: backend state (`status`,
  …) and **UI state via `hf-shell ui inspect`** (what QML holds and renders;
  extend its handler in `Backend.qml` as widgets land). Wait for the *UI*, not
  the backend, before asserting on or capturing what is drawn.
- Pixel checks sample logical coordinates over a known background: the e2e
  compositor draws a solid `#5b4a8a` wallpaper, so translucency is testable.
  Prefer `ui inspect` for state and pixels only for what QML can't report
  (colour actually on screen, blending).
- Input: headless sway has no input devices. `key Escape` (wtype) and
  `click [--right] [--output OUT] X Y` (logical coordinates). The pointer is
  wayvnc plus one `vnc-click.py` bridge per output, connected for the whole
  run (one-shot virtual pointers like wlrctl's vanish before clients bind
  them); each action returns once delivered, then the pointer parks in the
  output's bottom-right corner so nothing stays hovered. A bridge that fails
  or doesn't answer within 5 s is a failed check and ends input on that
  output. Start the first action on an output in the scenario's shell, not
  inside `$(...)`. Get click positions from `ui inspect`
  (`panelContent.targets`), not hard-coded layout guesses.
- Niri: the scenario runs `tests/e2e/fake-niri.py` on
  `$XDG_RUNTIME_DIR/niri.wayland-1.e2e.sock` with `fixtures/niri-state.json`.
  `niri_event JSON` emits an event; `niri_got_action JQ` checks the action
  log (clicks round-trip: the fake applies focus actions and emits the
  resulting events). Desktop entries/icons come only from `fixtures/data`
  (`XDG_DATA_DIRS`), with `HF_SHELL_ICON_THEME=HfTest`.
- Hover: `hover X Y` for tooltips; the pointer stays there until `unhover`
  or the next click.
- System D-Bus services: the scenario runs a private system bus
  (`e2e_start_system_bus`, `DBUS_SYSTEM_BUS_ADDRESS`) and python-dbusmock
  templates on it, driven by small helpers (`tests/e2e/nm-mock.py` for
  NetworkManager: devices, access points, saved/active connections;
  `tests/e2e/bt-mock.py` for BlueZ: adapters, devices, battery;
  `tests/e2e/upower-mock.py` for UPower: the display device; fill
  template gaps there). A private session bus too (`e2e_start_session_bus`)
  for the tray: `sni_mock_start` serves a StatusNotifierItem with a dbusmenu
  (`tests/e2e/sni-mock.py`) and registers it; register after the last UI
  restart (each UI start brings a new, empty watcher). Quickshell picks some backends once per UI start
  (Networking): start the mock before a UI (re)start. Keep secrets out of
  logs (the NM mock log redacts PSKs).
- Notifications: `notify_send APP SUMMARY BODY URGENCY [ACTIONS] [HINTS]
  [REPLACES]` (gdbus on the private session bus; prints the id);
  `notify_monitor_start` logs the server's signals, `notify_signal_seen
  MEMBER ID [ARG]` checks them. Popup countdowns keep the screen changing:
  wait for `.notifications.settled` and use `frame_shot` for the popups, and
  `snap_settle=crop snapshot …` for anything else captured while a popup
  counts down.
- Brightness: `HF_SHELL_BACKLIGHT_DIR=$work/backlight`; add a device
  complete (build it aside, `mv` it in), as sysfs does.
- System monitor: `HF_SHELL_PROC_DIR` / `HF_SHELL_SYS_DIR` point at fake
  `/proc` and `/sys` trees in `$work`; `put FILE CONTENT` rewrites a file
  atomically (FileView must never read a half-written one).
- Screen toolkit: the real `scripts/screen-toolkit` with the fakes from
  `tests/e2e/fake-tools/` (grim, slurp, satty, notify-send, a Python
  wf-recorder that exits on SIGINT, `niri msg -j` answered by fake-niri.py)
  on the shell's PATH only (the checks need the real grim); they log to
  `$out/tools.log`.
- Audio: `pipewire_start` runs a private PipeWire + WirePlumber
  (`fixtures/pipewire`: null sinks/sources) before the UI restart; device
  profiles come from fake `pw-dump`/`pw-cli` on `$PATH`
  (`pw_dump_emit FILE` adds devices, `$HF_E2E_PW_CLI_LOG` records calls).
  Wheel: `scroll_at up|down X Y`; drag: `drag X1 Y1 X2 Y2`.
- Typing: `type_text TEXT` (wtype) into the focused field.
- Multi-monitor: `e2e_add_output` / `e2e_remove_output` hotplug HEADLESS-2
  (`swaymsg`); snapshots capture HEADLESS-1 (`snap_output=HEADLESS-2 snapshot …`
  for the other one, with an explicit crop).
- Use `wait_for`, never bare `sleep`. One shell session per run; keep the
  whole run (build included) under ~40 s. `HF_E2E_TIMING=FILE` logs each
  check's end time and duration to find slow steps.
- Don't overtest: this is a personal shell, not a product. E2e covers what
  the user sees and the main paths of each feature: one check per behaviour,
  plus each integration path (CLI → UI, backend → UI, UI → niri / D-Bus /
  PipeWire) and the lifecycle (UI restart, shutdown). Leave out edge cases
  that don't happen on the user's setup (outputs of 1440p-class and up, scale
  1–2: no tiny outputs or overflow layouts), formatting variants (tooltip
  wording per state), animation internals beyond "the shape stays valid",
  races, and re-tests of shared blocks. Rules that need testing belong in
  Rust unit tests.
- Definition of done for behaviour changes: `cargo test`, `cargo clippy --all-targets`,
  `cargo fmt`, `shellcheck -x tests/e2e/*.sh`, `tests/e2e/headless.sh` all green; for UI changes the affected scenario
  snapshots inspected (below); `TODO.org` updated. No HiDPI runs: `--scale`
  is for looking at a new, very custom element at other scales while
  developing it, without assertions guaranteed to pass there.

### Scenarios and visual inspection

`tests/e2e/headless.sh` runs the real backend and UI in headless sway
(software OpenGL, isolated `$HOME`), so it needs no display and works in
sandboxed shells. The e2e scripts are plain files run from the working tree;
the dev shell only provides the tools (sway, wayvnc, grim, …) and
`HF_E2E_EGL_VENDOR` / `HF_E2E_FONTCONFIG_FILE`, which `lib.sh` applies inside
the test session. Don't move them back into Nix packages: editing the
scenario must not need a rebuild. The scenario is a sequence of steps:
drive the shell (CLI commands, config writes), assert, and at meaningful
points take a named screenshot:

```sh
hf bar hide >/dev/null || true
check "bar hide removes the bar" wait_for 5 bar_pixel_is "$wallpaper"
snapshot 04-bar-hidden
```

`snapshot NAME [CROP]` waits until the output has stopped changing for 100 ms
(frames and animations land after the state change; `snap_settle=crop`: only
the crop) and keeps that capture as `NAME.png` (full output) and
`NAME-detail.png` (zoomed crop, default the bar) in `.shots/e2e/`; the images
are written at the end of the run, with `overview.png` (all detail crops side
by side). The previous run moves to `.shots/e2e-prev/`, so every step can be
compared before/after a change.

Workflow for a behaviour change that affects what is drawn:

1. **Write the scenario step first** (TDD): the commands that reach the new
   state (e.g. open a panel), the assertions (`ui inspect` fields, pixels),
   and a `snapshot NN-descriptive-name` once the state is reached. Number
   steps so they sort in scenario order.
2. **Run `tests/e2e/headless.sh`** before implementing: assertions fail (red), and the
   snapshots of existing steps become the "before" baseline.
3. Implement until green.
4. **Read the screenshots**: start with `.shots/e2e/overview.png`, then the
   affected `NN-*-detail.png` next to `.shots/e2e-prev/` (same name). State
   what you see versus the intent: alignment, clipping, spacing, contrast,
   translucency over the wallpaper, state colours. Measure exact colours when
   they matter: `magick .shots/e2e/NN-x.png -format '%[hex:p{X,Y}]' info:`.
5. **Report what you saw.** Anything wrong becomes a failing check before it
   is fixed (that is how the opaque-surface and stale-frame bugs were caught).

`tests/e2e/shot.sh` is for ad-hoc exploration only (try a palette with
`--config`, a size, a quick look); review changes through scenario snapshots.

Defaults: Stylix OneDark palette at `background_opacity = 0.7`
(`tests/e2e/fixtures/`), 1280×720, purple wallpaper, UTC, DejaVu fonts.
`.shots/` is gitignored; don't commit screenshots.

Limits: the compositor is sway, not niri. Niri-specific behaviour (layer
rules, blur, niri IPC) needs a fake niri socket in tests or a manual check in
a real session. Rendering is software, so subtle antialiasing can differ from
the GPU path.

## Workflow

```sh
nix develop                 # cargo, clippy, rustfmt, rust-analyzer, quickshell, qmllint, shellcheck, e2e tools
cargo test && cargo clippy --all-targets && cargo fmt
shellcheck -x tests/e2e/*.sh
tests/e2e/headless.sh       # headless e2e scenario + snapshots in .shots/e2e (builds ./ first)
tests/e2e/headless.sh --scale 1.6 # look at a new custom element scaled -> .shots/e2e-scale1.6
hf-shell ui inspect         # what the running UI holds/renders (JSON)
cargo run                   # backend + UI from ./qml with QML hot reload (needs a display)
HF_SHELL_LOG=debug cargo run
nix build                   # packaged build, runs tests; flake only sees git-tracked files
```

- Verify Quickshell APIs against the v0.3 docs (https://quickshell.org/docs/)
  or source — not memory. Check that an API exists in 0.3.0 (nixos-26.05), not
  only in the latest release.
- When killing processes in scripts, match precisely (e.g.
  `pgrep -f '^/nix/store/[^ ]*quickshell'` or `pgrep -P <backend pid>`) —
  loose `pkill -f` patterns can match your own shell.

## Milestone workflow (developer + reviewer)

Each milestone gets a fresh **developer** and a fresh **reviewer** agent. The
orchestrator only hands over the task and relays clarifications between
milestones; the developer works directly with the user and the reviewer.

- The developer plans and sends the plan to the reviewer before implementing,
  then asks for a code review when the milestone is done (tests green).
- Reviews are **interrogation reviews**: the reviewer first sends the
  developer its questions about anything unclear or odd, **batched in one
  message** where possible. The developer answers; it does not change code
  because of a question. Only the reviewer's final review (BLOCKER /
  SHOULD-FIX / NIT, with file:line and a failure scenario) drives fixes.
- At most **3 review rounds**; after that, involve the user.
- Keep reviews in scope: no new features or refactors from review rounds.
  Good ideas outside the milestone go to `TODO.org`, not into the work.
