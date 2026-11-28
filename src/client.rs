//! CLI side of the protocol: one connection, `hello`, one request, done.

use std::path::Path;
use std::time::Duration;

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;

use crate::protocol::{Message, RpcError, method};

const CALL_TIMEOUT: Duration = Duration::from_secs(3);

#[derive(Debug)]
pub enum CallError {
    /// No backend is listening on the socket.
    NotRunning,
    Rpc(RpcError),
    Io(String),
}

pub async fn call(socket: &Path, method: &str, params: Option<Value>) -> Result<Value, CallError> {
    match tokio::time::timeout(CALL_TIMEOUT, call_inner(socket, method, params)).await {
        Ok(result) => result,
        Err(_) => Err(CallError::Io("timed out waiting for hf-shell".into())),
    }
}

async fn call_inner(
    socket: &Path,
    method: &str,
    params: Option<Value>,
) -> Result<Value, CallError> {
    let stream = UnixStream::connect(socket)
        .await
        .map_err(|err| match err.kind() {
            std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused => {
                CallError::NotRunning
            }
            _ => CallError::Io(err.to_string()),
        })?;
    let (read, mut write) = stream.into_split();
    let mut lines = BufReader::new(read).lines();

    let hello = Message::request(0, method::HELLO, Some(json!({ "role": "cli" })));
    let request = Message::request(1, method, params);
    let payload = hello.to_line() + &request.to_line();
    write
        .write_all(payload.as_bytes())
        .await
        .map_err(|e| CallError::Io(e.to_string()))?;

    for expected_id in [0, 1] {
        let line = lines
            .next_line()
            .await
            .map_err(|e| CallError::Io(e.to_string()))?
            .ok_or_else(|| CallError::Io("hf-shell closed the connection".into()))?;
        let msg: Message = serde_json::from_str(&line).map_err(|e| CallError::Io(e.to_string()))?;
        if msg.id.as_ref().and_then(Value::as_u64) != Some(expected_id) {
            // A rejected hello comes back with a null id.
            return msg
                .into_result()
                .map_err(CallError::Rpc)
                .and(Err(CallError::Io("unexpected reply".into())));
        }
        let result = msg.into_result().map_err(CallError::Rpc)?;
        if expected_id == 1 {
            return Ok(result);
        }
    }
    unreachable!()
}
