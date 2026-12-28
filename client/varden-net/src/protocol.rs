//! The Varden wire protocol, as the Rust mirror of
//! `arbiter/arbiter/src/wire_proto.nim`.
//!
//! Every message travels on the single librats JSON channel [`MSG_CHANNEL`], and
//! carries its own kind, because librats registers one JSON handler per type and
//! the receiver cannot see the type passed at the send call:
//!
//! ```json
//! {"type": "rpc", "ts": 1730000000, "body": { ... }}
//! ```
//!
//! The other end of this contract is `arbiter/arbiter/src/wire_proto.nim` plus
//! `service.nim`; `docs/docs/connection.md` describes it in prose.

use serde_json::{Map, Value, json};

/// Protocol string bound into the librats handshake. A client and an arbiter
/// that disagree cannot connect at all, which is the version check.
pub const PROTOCOL: &str = "varden/1.0";

/// The port `connector.service` listens on unless it was installed with another.
pub const DEFAULT_PORT: u16 = 7717;

/// The one librats JSON type/channel this protocol uses.
pub const MSG_CHANNEL: &str = "varden";

/// Envelope `type` values.
/// The client's introduction; the arbiter answers with a welcome.
pub const MSG_HELLO: &str = "hello";
/// A command to run, keyed by a client-chosen `id`.
pub const MSG_REQUEST: &str = "rpc";
/// Both the welcome and every command result travel as this type.
pub const MSG_RESPONSE: &str = "result";
/// An unsolicited notification from the arbiter's mailer queue.
pub const MSG_EVENT: &str = "event";

/// Shortest command timeout the arbiter accepts.
pub const MIN_TIMEOUT_MS: u64 = 1_000;
/// Longest command timeout the arbiter accepts.
pub const MAX_TIMEOUT_MS: u64 = 600_000;
/// The timeout the arbiter applies when the client omits one.
pub const DEFAULT_TIMEOUT_MS: u64 = 30_000;

/// An unsolicited notification from the arbiter's mailer queue.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Event {
    /// `info`, `warning` or `error`.
    /// `info`, `warning` or `error`.
    pub level: String,
    /// The notification text.
    pub message: String,
    /// Which arbiter module raised it, e.g. `systemd`.
    pub module: String,
    /// The mailer queue id.
    pub id: i64,
    /// Unix seconds when the notification was created.
    /// Unix seconds when the notification was created.
    pub created_on: i64,
}

/// The answer to a [`Request`].
#[derive(Debug, Clone, PartialEq)]
pub struct Response {
    /// Echoed unchanged from the request that caused it.
    pub id: String,
    /// True when the command ran; then `result` holds its value.
    pub ok: bool,
    /// Present exactly when `ok`.
    /// The command's own return value, when it has one.
    pub result: Option<Value>,
    /// Present exactly when `!ok`.
    /// The arbiter's refusal message, when `ok` is false.
    pub error: Option<String>,
}

impl Response {
    /// The result value, or the arbiter's error message.
    pub fn into_result(self) -> Result<Option<Value>, String> {
        if self.ok {
            Ok(self.result)
        } else {
            Err(self
                .error
                .unwrap_or_else(|| "the arbiter refused the command".to_owned()))
        }
    }
}

/// What the arbiter sent on `MSG_RESPONSE`: either the welcome that answers no
/// request, or the result of a command.
///
/// The welcome is a distinct shape *with no `id`*, so the two can be told apart
/// on one field rather than by guessing from a missing key deeper in the body.
#[derive(Debug, Clone, PartialEq)]
pub enum Incoming {
    /// The arbiter accepted the hello and lists what it can run.
    Welcome {
        /// The arbiter's name, for display.
        server: String,
        /// The protocol string the arbiter speaks.
        protocol: String,
        /// Every command name the arbiter will accept.
        commands: Vec<String>,
    },
    /// The answer to a command.
    Result(Response),
    /// An unprompted notification.
    Event(Event),
    /// Something this version of the client does not understand.
    Unknown,
}

/// The current Unix time in seconds, as the envelope's `ts`.
pub fn now_ts() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Wrap `body` in the envelope every message travels in.
pub fn envelope(kind: &str, body: Value) -> Value {
    json!({
        "type": kind,
        "ts": now_ts(),
        "body": body,
    })
}

/// The message the client sends to introduce itself.
pub fn hello(name: &str, version: &str) -> Value {
    envelope(MSG_HELLO, json!({ "name": name, "version": version }))
}

/// The message the client sends to run one command.
///
/// `timeout_ms` is clamped to the range the arbiter accepts, so a caller cannot
/// send a value the far end will reject outright.
pub fn request(id: &str, command: &str, params: Value, timeout_ms: Option<u64>) -> Value {
    let mut body = Map::new();
    body.insert("id".to_owned(), json!(id));
    body.insert("command".to_owned(), json!(command));
    if let Some(ms) = timeout_ms {
        body.insert(
            "timeout_ms".to_owned(),
            json!(ms.clamp(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)),
        );
    }
    body.insert("params".to_owned(), params);
    envelope(MSG_REQUEST, Value::Object(body))
}

/// Parse one received payload into what it means.
///
/// Anything malformed, or of a type this client does not handle, becomes
/// [`Incoming::Unknown`] rather than an error: a stray or future message must
/// not take down the UI loop.
pub fn parse(raw: &str) -> Incoming {
    let Ok(value) = serde_json::from_str::<Value>(raw) else {
        return Incoming::Unknown;
    };
    let Some(kind) = value.get("type").and_then(Value::as_str) else {
        return Incoming::Unknown;
    };
    let Some(body) = value.get("body") else {
        return Incoming::Unknown;
    };

    match kind {
        MSG_EVENT => parse_event(body),
        MSG_RESPONSE => parse_response(body),
        _ => Incoming::Unknown,
    }
}

/// `MSG_RESPONSE` carries either a welcome or a result.
fn parse_response(body: &Value) -> Incoming {
    // The welcome has no `id`; a result always has one. Branch on that, not on
    // the presence of optional fields deeper down.
    if !body.get("id").is_some_and(Value::is_string) {
        let server = body
            .get("server")
            .and_then(Value::as_str)
            .unwrap_or("arbiter")
            .to_owned();
        let protocol = body
            .get("protocol")
            .and_then(Value::as_str)
            .unwrap_or(PROTOCOL)
            .to_owned();
        let commands = body
            .get("commands")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_owned)
                    .collect()
            })
            .unwrap_or_default();
        return Incoming::Welcome {
            server,
            protocol,
            commands,
        };
    }

    let id = body
        .get("id")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned();
    let ok = body.get("ok").and_then(Value::as_bool).unwrap_or(false);
    Incoming::Result(Response {
        id,
        ok,
        result: body.get("result").cloned(),
        error: body.get("error").and_then(Value::as_str).map(str::to_owned),
    })
}

fn parse_event(body: &Value) -> Incoming {
    let text = |key: &str| {
        body.get(key)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned()
    };
    Incoming::Event(Event {
        level: text("level"),
        message: text("message"),
        module: text("module"),
        id: body.get("id").and_then(Value::as_i64).unwrap_or_default(),
        created_on: body
            .get("created_on")
            .and_then(Value::as_i64)
            .unwrap_or_default(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn envelope_carries_its_own_type() {
        let wrapped = hello("tui", "0.1.0");
        assert_eq!(wrapped["type"], MSG_HELLO);
        assert_eq!(wrapped["body"]["name"], "tui");
        assert!(wrapped["ts"].is_u64());
    }

    #[test]
    fn request_clamps_the_timeout() {
        let wrapped = request("1", "conf.read", json!({}), Some(5));
        assert_eq!(wrapped["body"]["timeout_ms"], MIN_TIMEOUT_MS);

        let wrapped = request("1", "conf.read", json!({}), Some(9_000_000));
        assert_eq!(wrapped["body"]["timeout_ms"], MAX_TIMEOUT_MS);

        // Omitted stays omitted, so the arbiter's own default applies.
        let wrapped = request("1", "conf.read", json!({}), None);
        assert!(wrapped["body"].get("timeout_ms").is_none());
    }

    #[test]
    fn welcome_is_told_apart_from_a_result_by_the_absent_id() {
        let welcome = r#"{"type":"result","ts":1,"body":{"welcome":true,
            "server":"arbiter","protocol":"varden/1.0","commands":["conf.read"]}}"#;
        match parse(welcome) {
            Incoming::Welcome {
                server, commands, ..
            } => {
                assert_eq!(server, "arbiter");
                assert_eq!(commands, vec!["conf.read".to_owned()]);
            }
            other => panic!("expected a welcome, got {other:?}"),
        }
    }

    #[test]
    fn a_result_echoes_its_id_and_result() {
        let raw = r#"{"type":"result","ts":1,"body":{"id":"abc","ok":true,
            "result":{"content":"hello"}}}"#;
        match parse(raw) {
            Incoming::Result(response) => {
                assert_eq!(response.id, "abc");
                assert!(response.ok);
                assert_eq!(response.result.unwrap()["content"], "hello");
            }
            other => panic!("expected a result, got {other:?}"),
        }
    }

    #[test]
    fn a_failure_carries_its_error_text() {
        let raw = r#"{"type":"result","ts":1,"body":{"id":"abc","ok":false,
            "error":"unknown command 'bogus'"}}"#;
        match parse(raw) {
            Incoming::Result(response) => {
                assert!(!response.ok);
                assert_eq!(
                    response.into_result().unwrap_err(),
                    "unknown command 'bogus'"
                );
            }
            other => panic!("expected a result, got {other:?}"),
        }
    }

    #[test]
    fn an_event_decodes_into_its_fields() {
        let raw = r#"{"type":"event","ts":1,"body":{"level":"warning",
            "message":"disk almost full","module":"metric","id":7,"created_on":1766000000}}"#;
        match parse(raw) {
            Incoming::Event(event) => {
                assert_eq!(event.level, "warning");
                assert_eq!(event.module, "metric");
                assert_eq!(event.id, 7);
            }
            other => panic!("expected an event, got {other:?}"),
        }
    }

    #[test]
    fn junk_is_unknown_rather_than_fatal() {
        assert_eq!(parse("not json"), Incoming::Unknown);
        assert_eq!(parse("{}"), Incoming::Unknown);
        assert_eq!(parse(r#"{"type":"nope","body":{}}"#), Incoming::Unknown);
    }
}
