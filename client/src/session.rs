//! The live half of the client: dial an arbiter and run its commands.
//!
//! `ServerProfile` in [`crate::backend`] is the *saved* description of a server --
//! what the user typed into a form. This module holds the *open* session, which
//! only exists once a connection has been established and welcomed.
//!
//! Everything the UI shows here came back from the arbiter. There is no mock
//! data: a page with no session shows a placeholder rather than invented values.

use std::time::Duration;

use serde_json::{Value, json};
use varden_net::Client;

/// How long a command may take before the UI gives up on it.
pub const COMMAND_TIMEOUT: Duration = Duration::from_secs(30);

/// The client version reported to the arbiter in the hello.
const CLIENT_VERSION: &str = env!("CARGO_PKG_VERSION");

/// One established, welcomed connection.
pub struct Session {
    client: Client,
    /// The address as the user entered it, for display.
    address: String,
}

impl Session {
    /// Dial `host:port` and complete the handshake.
    ///
    /// Blocks until the arbiter welcomes us or the connection fails, so a
    /// returned `Session` is proof the far end answered -- not merely that a
    /// socket opened.
    pub fn open(host: &str, port: u16) -> Result<Self, String> {
        let client = Client::connect(host, port, "tui", CLIENT_VERSION)
            .map_err(|err| format!("could not connect to {host}:{port}: {err}"))?;
        Ok(Self {
            client,
            address: format!("{host}:{port}"),
        })
    }

    /// Open a session for a saved profile.
    pub fn from_profile(profile: &crate::backend::ServerProfile) -> Result<Self, String> {
        Self::open(&profile.host, profile.port)
    }

    /// The arbiter's own name, from its welcome.
    pub fn server(&self) -> &str {
        &self.client.server
    }

    /// Every command the arbiter advertised.
    pub fn commands(&self) -> &[String] {
        &self.client.commands
    }

    /// The librats peer id of the arbiter, for display and logging.
    pub fn peer_id(&self) -> &str {
        self.client.peer_id()
    }

    /// `host:port` of the arbiter.
    pub fn address(&self) -> &str {
        &self.address
    }

    /// Run one command with no parameters.
    pub fn command(&mut self, name: &str) -> Result<Option<Value>, String> {
        self.command_with(name, json!({}))
    }

    /// Run one command with `params`.
    pub fn command_with(&mut self, name: &str, params: Value) -> Result<Option<Value>, String> {
        self.client.call(name, params, COMMAND_TIMEOUT)
    }

    /// The arbiter's config file, verbatim, via `conf.read`.
    pub fn config(&mut self) -> Result<String, String> {
        let result = self
            .command("conf.read")?
            .ok_or_else(|| "conf.read returned nothing".to_string())?;
        match result {
            Value::String(text) => Ok(text),
            Value::Object(map) => match map.get("content").and_then(Value::as_str) {
                Some(content) => Ok(content.to_owned()),
                None => Err(format!(
                    "conf.read returned no 'content': {}",
                    Value::Object(map)
                )),
            },
            other => Ok(other.to_string()),
        }
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        // `Client` stops and destroys its node on drop; nothing to do here, but
        // the impl documents that closing is automatic.
    }
}
