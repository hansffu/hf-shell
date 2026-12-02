//! Wire protocol shared by the backend, the Quickshell UI and the CLI.
//!
//! Transport: a Unix stream socket carrying newline-delimited JSON. Every line
//! is one JSON-RPC 2.0 message (request, response or notification). The first
//! message on a connection is a `hello` request declaring the client's role.
//!
//! The QML side of this contract lives in `qml/services/Backend.qml`. Keep the
//! method names below and the handlers there in sync.

use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const JSONRPC: &str = "2.0";

/// Method names. Convention: `domain.verb` for commands, `state.<topic>` for
/// backend → UI state notifications.
pub mod method {
    /// client → backend, first message. Params: `{ "role": "ui" | "cli" }`.
    pub const HELLO: &str = "hello";

    // CLI → backend, answered by the backend.
    pub const STATUS: &str = "status";

    /// Prefix for commands the backend forwards to the UI unchanged.
    pub const UI_PREFIX: &str = "ui.";
    /// CLI → backend → UI. Result: `{ "pong": true, "screens": [..] }`.
    pub const UI_PING: &str = "ui.ping";
    /// CLI → backend → UI. Result: the state the UI holds/renders, e.g.
    /// `{ "connected", "bars": [{ "output", "visible" }], "theme": {..}, "niri": {..} }`.
    pub const UI_INSPECT: &str = "ui.inspect";
    /// CLI → backend → UI. Params: `{ "action": "toggle"|"show"|"hide", "output": string|null }`.
    pub const UI_BAR: &str = "ui.bar";
    /// CLI → backend → UI. Params: `{ "action": "open"|"toggle"|"close",
    /// "name": string|null, "output": string|null }`.
    pub const UI_PANEL: &str = "ui.panel";

    /// UI → backend notification, sent right after `hello` and whenever the
    /// set of screens changes. Params: `{ "names": [connector, ..] }`.
    pub const UI_SCREENS: &str = "ui.screens";
    /// UI → backend notification. Params: `{ "id": workspace id }`.
    pub const NIRI_FOCUS_WORKSPACE: &str = "niri.focus_workspace";
    /// UI → backend notification. Params: `{ "id": window id }`.
    pub const NIRI_FOCUS_WINDOW: &str = "niri.focus_window";
    /// UI → backend notification. Params: `{ "device": PipeWire device id,
    /// "index": profile index }`; ignored unless it is an available,
    /// inactive profile of a known device.
    pub const AUDIO_SET_PROFILE: &str = "audio.set_profile";
    /// `{ "name": connector|null }`: override the primary output (settings
    /// panel), or go back to automatic; persisted by the backend.
    pub const OUTPUTS_SET_PRIMARY: &str = "outputs.set_primary";

    // backend → UI notifications. Sent as a snapshot after `hello`, then only on change.
    pub const STATE_THEME: &str = "state.theme";
    pub const STATE_OUTPUTS: &str = "state.outputs";
    /// `{ "timeouts": { "low", "normal", "critical" } }`: popup countdowns
    /// in ms (0 = until closed), from `[notifications.timeouts]`.
    pub const STATE_NOTIFICATIONS: &str = "state.notifications";
    /// `{ "name", "automatic", "override" }` (each string|null): the
    /// resolved primary output, what it is without the override, and the
    /// override (kept while disconnected).
    pub const STATE_PRIMARY_OUTPUT: &str = "state.primary_output";
    /// `{ "connected": bool, "workspaces": [{ "id", "idx", "name", "output",
    /// "active", "urgent", "empty" }] }`, sorted by (output, idx).
    pub const STATE_NIRI_WORKSPACES: &str = "state.niri.workspaces";
    /// `{ "focused_output": string|null, "outputs": { connector: [{ "id",
    /// "app_id", "title", "focused" }] } }`: windows of each output's active
    /// workspace, in layout order.
    pub const STATE_NIRI_APPS: &str = "state.niri.apps";
    /// `{ "connected": bool, "devices": [{ "id", "name", "description",
    /// "bluez_address": string|null, "active": index|null, "profiles":
    /// [{ "index", "label", "available" }], "headset_profiles": [..] }] }`:
    /// PipeWire audio devices and their profiles (Quickshell has nodes only).
    pub const STATE_AUDIO_DEVICES: &str = "state.audio.devices";

    /// backend → UI notification (an event, not state): a niri event that
    /// closes an open panel (window opened, window focused, workspace
    /// focused). No params.
    pub const NIRI_DISMISS_PANELS: &str = "niri.dismiss_panels";
    /// backend → UI notification (an event): the screen brightness changed.
    /// Params: `{ "value": 0..1 }`. Not sent for a device's first reading.
    pub const OSD_BRIGHTNESS: &str = "osd.brightness";
}

/// Error codes. -32xxx below -32000 are JSON-RPC standard codes.
pub mod code {
    pub const PARSE_ERROR: i64 = -32700;
    pub const INVALID_REQUEST: i64 = -32600;
    pub const METHOD_NOT_FOUND: i64 = -32601;
    pub const INVALID_PARAMS: i64 = -32602;
    pub const UI_NOT_CONNECTED: i64 = -32000;
    pub const UI_TIMEOUT: i64 = -32001;
    pub const UI_DISCONNECTED: i64 = -32002;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    Ui,
    Cli,
}

#[derive(Debug, Deserialize)]
pub struct HelloParams {
    pub role: Role,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RpcError {
    pub code: i64,
    pub message: String,
}

impl RpcError {
    pub fn new(code: i64, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl std::fmt::Display for RpcError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} (code {})", self.message, self.code)
    }
}

/// One JSON-RPC message. A single struct with optional fields keeps parsing
/// tolerant; use [`Message::kind`] to classify it.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Message {
    #[serde(default)]
    pub jsonrpc: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub method: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub params: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<RpcError>,
}

pub enum Kind<'a> {
    Request { id: &'a Value, method: &'a str },
    Notification { method: &'a str },
    Response { id: &'a Value },
    Invalid,
}

impl Message {
    pub fn request(id: impl Into<Value>, method: &str, params: Option<Value>) -> Self {
        Self {
            jsonrpc: JSONRPC.into(),
            id: Some(id.into()),
            method: Some(method.into()),
            params,
            ..Default::default()
        }
    }

    pub fn notification(method: &str, params: Value) -> Self {
        Self {
            jsonrpc: JSONRPC.into(),
            method: Some(method.into()),
            params: Some(params),
            ..Default::default()
        }
    }

    pub fn response(id: Value, result: Result<Value, RpcError>) -> Self {
        let (result, error) = match result {
            Ok(value) => (Some(value), None),
            Err(error) => (None, Some(error)),
        };
        Self {
            jsonrpc: JSONRPC.into(),
            id: Some(id),
            result,
            error,
            ..Default::default()
        }
    }

    pub fn kind(&self) -> Kind<'_> {
        match (&self.id, self.method.as_deref()) {
            (Some(id), Some(method)) => Kind::Request { id, method },
            (None, Some(method)) => Kind::Notification { method },
            (Some(id), None) => Kind::Response { id },
            (None, None) => Kind::Invalid,
        }
    }

    /// The response payload as a `Result`.
    pub fn into_result(self) -> Result<Value, RpcError> {
        match self.error {
            Some(error) => Err(error),
            None => Ok(self.result.unwrap_or(Value::Null)),
        }
    }

    /// Serialise as one protocol line, including the trailing newline.
    pub fn to_line(&self) -> String {
        let mut line = serde_json::to_string(self).expect("message serialises");
        line.push('\n');
        line
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn classifies_messages() {
        let req: Message =
            serde_json::from_str(r#"{"jsonrpc":"2.0","id":1,"method":"status"}"#).unwrap();
        assert!(matches!(
            req.kind(),
            Kind::Request {
                method: "status",
                ..
            }
        ));

        let note: Message =
            serde_json::from_str(r#"{"jsonrpc":"2.0","method":"niri.focus_window"}"#).unwrap();
        assert!(matches!(
            note.kind(),
            Kind::Notification {
                method: "niri.focus_window"
            }
        ));

        let resp: Message =
            serde_json::from_str(r#"{"jsonrpc":"2.0","id":3,"result":{"a":1}}"#).unwrap();
        assert!(matches!(resp.kind(), Kind::Response { .. }));
        assert_eq!(resp.into_result().unwrap(), json!({"a": 1}));
    }

    #[test]
    fn serialises_without_empty_fields() {
        let line =
            Message::notification(method::STATE_PRIMARY_OUTPUT, json!({"name": "DP-1"})).to_line();
        assert_eq!(
            line,
            "{\"jsonrpc\":\"2.0\",\"method\":\"state.primary_output\",\"params\":{\"name\":\"DP-1\"}}\n"
        );
    }

    #[test]
    fn error_response_round_trips() {
        let msg = Message::response(
            json!(7),
            Err(RpcError::new(code::UI_NOT_CONNECTED, "no ui")),
        );
        let parsed: Message = serde_json::from_str(msg.to_line().trim()).unwrap();
        assert_eq!(
            parsed.into_result().unwrap_err().code,
            code::UI_NOT_CONNECTED
        );
    }
}
