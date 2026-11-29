//! Niri compositor state, fed by niri's IPC event stream (see
//! `niri_ipc.rs` for the socket side). Wire types come from niri's own
//! `niri-ipc` crate, pinned to the niri release we target (the crate follows
//! niri's version and is not semver-stable).
//!
//! Events the shell doesn't use are ignored, and an event a newer niri adds
//! (unknown to the pinned crate) is skipped instead of breaking the stream.
//!
//! The rules ported from the AGS shell live here so they are unit-tested:
//! workspace classes, which windows the workspace-apps widget shows and in
//! what order, and which events close an open panel.

use std::collections::BTreeMap;

use niri_ipc::{Event, Window, Workspace};
use serde::Serialize;
use serde_json::Value;

/// Parse one event-stream line. `Ok(None)`: a well-formed event the pinned
/// `niri-ipc` doesn't know (newer niri).
pub fn parse_event(line: &str) -> Result<Option<Event>, serde_json::Error> {
    match serde_json::from_str::<Event>(line) {
        Ok(event) => Ok(Some(event)),
        Err(err) => match serde_json::from_str::<Value>(line) {
            Ok(Value::Object(map))
                if map.len() == 1
                    && err.is_data()
                    && err.to_string().contains("unknown variant") =>
            {
                tracing::debug!(%err, "skipping niri event unknown to niri-ipc");
                Ok(None)
            }
            _ => Err(err),
        },
    }
}

/// Compositor state as replicated from the event stream.
#[derive(Debug, Clone, Default)]
pub struct State {
    pub workspaces: BTreeMap<u64, Workspace>,
    pub windows: BTreeMap<u64, Window>,
    /// The initial `WindowsChanged` arrived; before it, every window is
    /// "new" and must not count as opened.
    windows_known: bool,
    /// The initial `WorkspacesChanged` arrived (its focus is no "move").
    workspaces_known: bool,
}

impl State {
    /// Apply one event. Returns true when it should close an open panel
    /// (AGS rule): a window opened, focus moved to a window, or a
    /// workspace was activated with focus.
    pub fn apply(&mut self, event: Event) -> bool {
        match event {
            Event::WorkspacesChanged { workspaces } => {
                // Niri reports a focus change that comes with a workspace
                // insert/remove/reindex only here, not as WorkspaceActivated.
                let before = self.focused_workspace();
                self.workspaces = workspaces.into_iter().map(|ws| (ws.id, ws)).collect();
                let known = std::mem::replace(&mut self.workspaces_known, true);
                let after = self.focused_workspace();
                known && after.is_some() && after != before
            }
            Event::WorkspaceUrgencyChanged { id, urgent } => {
                if let Some(ws) = self.workspaces.get_mut(&id) {
                    ws.is_urgent = urgent;
                }
                false
            }
            Event::WorkspaceActivated { id, focused } => {
                let Some(output) = self.workspaces.get(&id).map(|ws| ws.output.clone()) else {
                    return false;
                };
                for ws in self.workspaces.values_mut() {
                    let activated = ws.id == id;
                    if ws.output == output {
                        ws.is_active = activated;
                    }
                    if focused {
                        ws.is_focused = activated;
                    }
                }
                focused
            }
            Event::WindowsChanged { windows } => {
                self.windows = windows.into_iter().map(|win| (win.id, win)).collect();
                self.windows_known = true;
                false
            }
            Event::WindowOpenedOrChanged { window } => {
                let (id, focused) = (window.id, window.is_focused);
                // Niri skips WindowFocusChanged when an existing window gains
                // focus together with another change.
                let focus_moved =
                    focused && self.windows_known && self.focused_window() != Some(id);
                // Also fires for title/app_id changes: only a new id opened.
                let opened = self.windows.insert(id, window).is_none() && self.windows_known;
                if focused {
                    for win in self.windows.values_mut() {
                        win.is_focused = win.id == id;
                    }
                }
                opened || focus_moved
            }
            Event::WindowClosed { id } => {
                self.windows.remove(&id);
                false
            }
            Event::WindowFocusChanged { id } => {
                for win in self.windows.values_mut() {
                    win.is_focused = Some(win.id) == id;
                }
                id.is_some()
            }
            Event::WindowLayoutsChanged { changes } => {
                for (id, layout) in changes {
                    if let Some(win) = self.windows.get_mut(&id) {
                        win.layout = layout;
                    }
                }
                false
            }
            _ => false,
        }
    }

    fn focused_workspace(&self) -> Option<u64> {
        self.workspaces
            .values()
            .find(|ws| ws.is_focused)
            .map(|ws| ws.id)
    }

    fn focused_window(&self) -> Option<u64> {
        self.windows
            .values()
            .find(|win| win.is_focused)
            .map(|win| win.id)
    }

    /// The `state.niri.workspaces` topic.
    pub fn workspaces_view(&self, connected: bool) -> WorkspacesView {
        let mut workspaces: Vec<WorkspaceView> = self
            .workspaces
            .values()
            .map(|ws| {
                let active = ws.is_active || ws.is_focused;
                let has_windows = self
                    .windows
                    .values()
                    .any(|win| win.workspace_id == Some(ws.id));
                WorkspaceView {
                    id: ws.id,
                    idx: ws.idx,
                    name: ws.name.clone(),
                    output: ws.output.clone(),
                    active,
                    urgent: ws.is_urgent,
                    empty: !active && !has_windows,
                }
            })
            .collect();
        workspaces.sort_by(|a, b| (&a.output, a.idx, a.id).cmp(&(&b.output, b.idx, b.id)));
        WorkspacesView {
            connected,
            workspaces,
        }
    }

    /// The `state.niri.apps` topic: per output, the windows of its active
    /// workspace in layout order.
    pub fn apps_view(&self) -> AppsView {
        let mut outputs = BTreeMap::new();
        let names: std::collections::BTreeSet<&String> = self
            .workspaces
            .values()
            .filter_map(|ws| ws.output.as_ref())
            .collect();
        for output in names {
            let on_output = || {
                self.workspaces
                    .values()
                    .filter(move |ws| ws.output.as_ref() == Some(output))
            };
            // is_active → the focused workspace → is_focused, as in AGS.
            let workspace = on_output()
                .find(|ws| ws.is_active)
                .or_else(|| on_output().find(|ws| ws.is_focused));
            let mut windows: Vec<&Window> = workspace
                .map(|ws| {
                    self.windows
                        .values()
                        .filter(|win| win.workspace_id == Some(ws.id))
                        .collect()
                })
                .unwrap_or_default();
            windows.sort_by_key(|win| window_order(win));
            let apps = windows
                .into_iter()
                .map(|win| AppView {
                    id: win.id,
                    app_id: win.app_id.clone().unwrap_or_default(),
                    title: win.title.clone().unwrap_or_default(),
                    focused: win.is_focused,
                })
                .collect();
            outputs.insert(output.clone(), apps);
        }
        let focused_output = self
            .workspaces
            .values()
            .find(|ws| ws.is_focused)
            .and_then(|ws| ws.output.clone());
        AppsView {
            focused_output,
            outputs,
        }
    }
}

/// Tiled windows by (column, row), then floating ones; ties by id.
fn window_order(win: &Window) -> (usize, usize, u64) {
    let (column, row) = win
        .layout
        .pos_in_scrolling_layout
        .filter(|_| !win.is_floating)
        .unwrap_or((usize::MAX, usize::MAX));
    (column, row, win.id)
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct WorkspacesView {
    pub connected: bool,
    /// Sorted by (output, idx).
    pub workspaces: Vec<WorkspaceView>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct WorkspaceView {
    pub id: u64,
    pub idx: u8,
    pub name: Option<String>,
    pub output: Option<String>,
    /// Active on its output or focused: primary colour, tall pill.
    pub active: bool,
    pub urgent: bool,
    /// No windows and not active: dimmed.
    pub empty: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct AppsView {
    /// Output of the focused workspace (for screens niri doesn't name).
    pub focused_output: Option<String>,
    pub outputs: BTreeMap<String, Vec<AppView>>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct AppView {
    pub id: u64,
    pub app_id: String,
    pub title: String,
    pub focused: bool,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    use niri_ipc::WindowLayout;

    fn ws(id: u64, idx: u8, output: &str, active: bool, focused: bool) -> Workspace {
        Workspace {
            id,
            idx,
            name: None,
            output: Some(output.into()),
            is_urgent: false,
            is_active: active,
            is_focused: focused,
            active_window_id: None,
        }
    }

    fn layout(pos: Option<(usize, usize)>) -> WindowLayout {
        WindowLayout {
            pos_in_scrolling_layout: pos,
            tile_size: (1.0, 1.0),
            window_size: (1, 1),
            tile_pos_in_workspace_view: None,
            window_offset_in_tile: (0.0, 0.0),
        }
    }

    fn win(id: u64, workspace: u64, pos: Option<(usize, usize)>) -> Window {
        Window {
            id,
            title: Some(format!("title {id}")),
            app_id: Some(format!("app{id}")),
            pid: None,
            workspace_id: Some(workspace),
            is_focused: false,
            is_floating: pos.is_none(),
            is_urgent: false,
            layout: layout(pos),
            focus_timestamp: None,
        }
    }

    fn workspaces_changed(workspaces: Vec<Workspace>) -> Event {
        Event::WorkspacesChanged { workspaces }
    }
    fn windows_changed(windows: Vec<Window>) -> Event {
        Event::WindowsChanged { windows }
    }
    fn opened_or_changed(window: Window) -> Event {
        Event::WindowOpenedOrChanged { window }
    }

    /// Two outputs: DP-1 has workspaces 1 (active, focused) and 2; HDMI-A-1
    /// has 3 (active) and 4.
    fn state() -> State {
        let mut s = State::default();
        s.apply(workspaces_changed(vec![
            ws(2, 2, "DP-1", false, false),
            ws(1, 1, "DP-1", true, true),
            ws(3, 1, "HDMI-A-1", true, false),
            ws(4, 2, "HDMI-A-1", false, false),
        ]));
        s.apply(windows_changed(vec![
            win(10, 1, Some((2, 1))),
            win(11, 1, Some((1, 2))),
            win(12, 1, Some((1, 1))),
            win(13, 1, None),
            win(20, 4, Some((1, 1))),
        ]));
        s
    }

    #[test]
    fn parses_known_events_from_niri_json() {
        let line = json!({"WorkspacesChanged": {"workspaces": [{
            "id": 5, "idx": 1, "name": null, "output": "DP-1", "is_urgent": false,
            "is_active": true, "is_focused": true, "active_window_id": 7
        }]}})
        .to_string();
        let Some(Event::WorkspacesChanged { workspaces: list }) = parse_event(&line).unwrap()
        else {
            panic!("not WorkspacesChanged");
        };
        let mut want = ws(5, 1, "DP-1", true, true);
        want.active_window_id = Some(7);
        assert_eq!(list[0], want);

        let line = json!({"WindowOpenedOrChanged": {"window": {
            "id": 7, "title": "t", "app_id": "foot", "pid": 1, "workspace_id": 5,
            "is_focused": true, "is_floating": false, "is_urgent": false,
            "layout": {"pos_in_scrolling_layout": [2, 1], "tile_size": [1.0, 2.0],
                       "window_size": [1, 2], "tile_pos_in_workspace_view": null,
                       "window_offset_in_tile": [0.0, 0.0]},
            "focus_timestamp": {"secs": 1, "nanos": 2}
        }}})
        .to_string();
        let Some(Event::WindowOpenedOrChanged { window }) = parse_event(&line).unwrap() else {
            panic!("not WindowOpenedOrChanged");
        };
        assert_eq!(window.layout.pos_in_scrolling_layout, Some((2, 1)));
        assert_eq!(window.app_id.as_deref(), Some("foot"));

        assert!(matches!(
            parse_event(r#"{"WindowFocusChanged":{"id":null}}"#).unwrap(),
            Some(Event::WindowFocusChanged { id: None })
        ));
        assert!(matches!(
            parse_event(r#"{"WorkspaceActivated":{"id":3,"focused":true}}"#).unwrap(),
            Some(Event::WorkspaceActivated {
                id: 3,
                focused: true
            })
        ));
        let line = json!({"WindowLayoutsChanged": {"changes": [[7, {
            "pos_in_scrolling_layout": null, "tile_size": [1.0, 1.0], "window_size": [1, 1],
            "tile_pos_in_workspace_view": null, "window_offset_in_tile": [0.0, 0.0]
        }]]}})
        .to_string();
        let Some(Event::WindowLayoutsChanged { changes }) = parse_event(&line).unwrap() else {
            panic!("not WindowLayoutsChanged");
        };
        assert_eq!(changes, vec![(7, layout(None))]);
    }

    #[test]
    fn unknown_events_are_skipped_not_errors() {
        // Known to niri-ipc but unused: parsed, then ignored by the state.
        let event = parse_event(r#"{"KeyboardLayoutSwitched":{"idx":1}}"#)
            .unwrap()
            .unwrap();
        assert!(!State::default().apply(event));
        // From a newer niri: skipped, not an error that drops the stream.
        assert!(
            parse_event(r#"{"SomethingFromNiri27":{"x":[1,2]}}"#)
                .unwrap()
                .is_none()
        );
        assert!(parse_event("not json").is_err());
        assert!(parse_event("[1, 2]").is_err());
        // A known event that doesn't match the pinned types (older/newer
        // niri changed a field) is an error, so it gets logged loudly.
        assert!(parse_event(r#"{"WindowClosed":{}}"#).is_err());
    }

    #[test]
    fn workspaces_sorted_per_output_with_ags_classes() {
        let mut s = state();
        s.apply(Event::WorkspaceUrgencyChanged {
            id: 2,
            urgent: true,
        });
        let view = s.workspaces_view(true);
        assert!(view.connected);
        let ids: Vec<u64> = view.workspaces.iter().map(|w| w.id).collect();
        assert_eq!(ids, vec![1, 2, 3, 4], "sorted by output, then idx");
        let classes: Vec<(bool, bool, bool)> = view
            .workspaces
            .iter()
            .map(|w| (w.active, w.urgent, w.empty))
            .collect();
        assert_eq!(
            classes,
            vec![
                (true, false, false),  // 1: active + focused, has windows
                (false, true, true),   // 2: urgent, no windows
                (true, false, false),  // 3: active on its output, even without windows
                (false, false, false), // 4: inactive with a window
            ]
        );
    }

    #[test]
    fn focused_counts_as_active_even_if_not_active() {
        let mut s = State::default();
        s.apply(workspaces_changed(vec![ws(1, 1, "DP-1", false, true)]));
        let view = s.workspaces_view(true);
        assert!(view.workspaces[0].active);
        assert!(!view.workspaces[0].empty);
    }

    #[test]
    fn workspace_activation_moves_active_per_output_and_focus_globally() {
        let mut s = state();
        assert!(s.apply(Event::WorkspaceActivated {
            id: 4,
            focused: true
        }));
        let get = |s: &State, id| {
            let w = &s.workspaces[&id];
            (w.is_active, w.is_focused)
        };
        assert_eq!(get(&s, 4), (true, true));
        assert_eq!(get(&s, 3), (false, false));
        assert_eq!(get(&s, 1), (true, false), "other output stays active");

        // Unfocused activation (e.g. on another output) doesn't move focus.
        assert!(!s.apply(Event::WorkspaceActivated {
            id: 2,
            focused: false
        }));
        assert_eq!(get(&s, 2), (true, false));
        assert_eq!(get(&s, 1), (false, false));
        assert_eq!(get(&s, 4), (true, true));

        // Unknown id: ignored, no panic.
        assert!(!s.apply(Event::WorkspaceActivated {
            id: 99,
            focused: true
        }));
    }

    #[test]
    fn apps_follow_active_workspace_in_layout_order() {
        let s = state();
        let view = s.apps_view();
        let ids = |out: &str| -> Vec<u64> { view.outputs[out].iter().map(|a| a.id).collect() };
        assert_eq!(
            ids("DP-1"),
            vec![12, 11, 10, 13],
            "column, row; floating last"
        );
        assert_eq!(
            ids("HDMI-A-1"),
            Vec::<u64>::new(),
            "active workspace 3 is empty"
        );
        assert_eq!(view.focused_output.as_deref(), Some("DP-1"));
        let first = &view.outputs["DP-1"][0];
        assert_eq!(
            (first.app_id.as_str(), first.title.as_str()),
            ("app12", "title 12")
        );
    }

    #[test]
    fn apps_fall_back_to_focused_workspace_and_order_ties_by_id() {
        let mut s = State::default();
        s.apply(workspaces_changed(vec![
            ws(1, 1, "DP-1", false, false),
            ws(2, 2, "DP-1", false, true),
        ]));
        s.apply(windows_changed(vec![
            win(31, 2, Some((1, 1))),
            win(30, 2, Some((1, 1))),
            win(5, 1, Some((1, 1))),
        ]));
        let ids: Vec<u64> = s.apps_view().outputs["DP-1"].iter().map(|a| a.id).collect();
        assert_eq!(ids, vec![30, 31]);
    }

    #[test]
    fn floating_windows_go_last_even_with_a_stale_position() {
        let mut s = state();
        let mut floating = win(14, 1, Some((1, 1)));
        floating.is_floating = true;
        s.apply(opened_or_changed(floating));
        let ids: Vec<u64> = s.apps_view().outputs["DP-1"].iter().map(|a| a.id).collect();
        assert_eq!(ids, vec![12, 11, 10, 13, 14]);
    }

    #[test]
    fn layout_changes_reorder_apps() {
        let mut s = state();
        s.apply(Event::WindowLayoutsChanged {
            changes: vec![(10, layout(Some((1, 0))))],
        });
        let ids: Vec<u64> = s.apps_view().outputs["DP-1"].iter().map(|a| a.id).collect();
        assert_eq!(ids[0], 10);
    }

    #[test]
    fn focus_changes_mark_one_window() {
        let mut s = state();
        assert!(s.apply(Event::WindowFocusChanged { id: Some(11) }));
        let focused: Vec<u64> = s.apps_view().outputs["DP-1"]
            .iter()
            .filter(|a| a.focused)
            .map(|a| a.id)
            .collect();
        assert_eq!(focused, vec![11]);
        assert!(
            !s.apply(Event::WindowFocusChanged { id: None }),
            "focus to a layer surface (id null) doesn't close panels"
        );
        assert!(s.windows.values().all(|w| !w.is_focused));
    }

    #[test]
    fn only_new_windows_count_as_opened() {
        let mut s = State::default();
        // Before the initial window list, nothing counts as opened.
        assert!(!s.apply(opened_or_changed(win(1, 1, None))));
        assert!(!s.apply(windows_changed(vec![win(1, 1, None)])));
        let mut renamed = win(1, 1, None);
        renamed.title = Some("new title".into());
        assert!(
            !s.apply(opened_or_changed(renamed)),
            "title change is not an open"
        );
        assert_eq!(s.windows[&1].title.as_deref(), Some("new title"));
        let mut opened = win(2, 1, Some((1, 1)));
        opened.is_focused = true;
        assert!(s.apply(opened_or_changed(opened)));
        assert!(s.windows[&2].is_focused);
        assert!(!s.windows[&1].is_focused);
        assert!(!s.apply(Event::WindowClosed { id: 2 }));
        assert!(!s.windows.contains_key(&2));
        assert!(
            !s.apply(Event::WindowClosed { id: 99 }),
            "unknown id ignored"
        );
    }

    #[test]
    fn closing_last_window_makes_workspace_empty() {
        let mut s = state();
        s.apply(Event::WindowClosed { id: 20 });
        let ws4 = s
            .workspaces_view(true)
            .workspaces
            .into_iter()
            .find(|w| w.id == 4)
            .unwrap();
        assert!(ws4.empty);
    }

    #[test]
    fn focus_moved_inside_workspaces_changed_dismisses() {
        let mut s = State::default();
        let initial = vec![ws(1, 1, "DP-1", true, true), ws(2, 2, "DP-1", false, false)];
        assert!(
            !s.apply(workspaces_changed(initial.clone())),
            "initial snapshot never dismisses"
        );
        assert!(
            !s.apply(workspaces_changed(initial)),
            "same focus, nothing to dismiss"
        );
        // A workspace was inserted and focused in one go (niri sends only
        // WorkspacesChanged when the set changes).
        assert!(s.apply(workspaces_changed(vec![
            ws(1, 1, "DP-1", false, false),
            ws(3, 2, "DP-1", true, true),
            ws(2, 3, "DP-1", false, false),
        ])));
        // Reindexed without a focus change.
        assert!(!s.apply(workspaces_changed(vec![
            ws(3, 1, "DP-1", true, true),
            ws(1, 2, "DP-1", false, false),
        ])));
    }

    #[test]
    fn existing_window_gaining_focus_with_a_change_dismisses() {
        let mut s = state();
        // Focus 12 first.
        let mut w12 = win(12, 1, Some((1, 1)));
        w12.is_focused = true;
        assert!(s.apply(opened_or_changed(w12.clone())), "focus moved to 12");
        // Title change of the already focused window: no dismiss.
        w12.title = Some("renamed".into());
        assert!(!s.apply(opened_or_changed(w12)));
        // 11 gains focus together with a title change (niri then skips
        // WindowFocusChanged).
        let mut w11 = win(11, 1, Some((1, 2)));
        w11.is_focused = true;
        w11.title = Some("new".into());
        assert!(s.apply(opened_or_changed(w11)));
        assert!(!s.windows[&12].is_focused);
    }
}
