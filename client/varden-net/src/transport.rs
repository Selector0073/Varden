//! A blocking Varden client over `librats`.
//!
//! The TUI is synchronous, so this presents the transport as plain calls:
//! connect, wait for the welcome, then `call()` for each command. librats delivers
//! its callbacks on a reactor thread, so the callbacks here do the minimum --
//! copy the bytes into an `mpsc` channel -- and every piece of actual decoding
//! happens on the caller's thread. That split is deliberate: Nim's version of
//! this same client had to build a lock-free queue for exactly this reason, and
//! `mpsc::Sender` is the standard-library equivalent.

use std::ffi::{CString, c_char, c_int, c_void};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender, TryRecvError};
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::ffi;
use crate::protocol::{self, Incoming, PROTOCOL};

/// What the reactor thread hands back to the caller's thread.
enum Raw {
    Message(String),
    PeerConnected(String),
    /// Peer id and the library's name for the close reason.
    PeerDisconnected(String, String),
}

/// State the callbacks write into. Only the `Sender` is touched from the reactor
/// thread; everything else is read on the caller's thread.
struct Shared {
    tx: Sender<Raw>,
    saw_peer: AtomicBool,
    /// Set once the librats handshake completed, so `connect()` can stop waiting.
    connected: AtomicBool,
}

/// A live connection to one arbiter.
pub struct Client {
    node: ffi::RatsT,
    peer: String,
    rx: Receiver<Raw>,
    /// Kept alive for the whole run: the callbacks hold a pointer to it.
    shared: Box<Shared>,
    /// Commands the arbiter advertised in its welcome.
    pub commands: Vec<String>,
    /// The arbiter's name, from its welcome.
    pub server: String,
    /// The protocol string the arbiter reported in its welcome.
    pub protocol_string: String,
    next_id: u64,
}

impl Client {
    /// Dial an arbiter and complete the application-level hello.
    ///
    /// Returns once the arbiter has welcomed this client, so a successful call
    /// means the transport works *and* the arbiter accepts this client -- not
    /// merely that a TCP/UDP path exists.
    pub fn connect(host: &str, port: u16, name: &str, version: &str) -> Result<Self, String> {
        let (tx, rx) = mpsc::channel();
        let shared = Box::new(Shared {
            tx,
            saw_peer: AtomicBool::new(false),
            connected: AtomicBool::new(false),
        });

        let data_dir = std::env::temp_dir().join(format!("varden-client-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&data_dir);

        let protocol_c = CString::new(PROTOCOL).expect("PROTOCOL has no NUL");
        let data_dir_c = CString::new(data_dir.to_string_lossy().as_ref())
            .map_err(|_| "data dir path contains a NUL".to_owned())?;

        let config = ffi::RatsConfig {
            protocol: protocol_c.as_ptr(),
            data_dir: data_dir_c.as_ptr(),
            // A client only dials, so it needs no listener and no fixed port.
            dial_only: 1,
            listen_port: 0,
            ..Default::default()
        };

        // SAFETY: `config` is a valid, fully initialised `rats_config_t` and both
        // strings outlive the call (librats copies them).
        let node = unsafe { ffi::rats_create(&config) };
        if node.is_null() {
            return Err("librats could not create a node (invalid config)".to_owned());
        }

        // JSON messaging is a subsystem, and librats refuses to enable one once
        // the reactor runs (`RATS_ERR_ALREADY_STARTED`); without it every
        // `rats_on_json` registration fails with `RATS_ERR_NOT_ENABLED` (4).
        // SAFETY: `node` was just created and has not been started.
        if let Err(err) = ffi::check(unsafe { ffi::rats_enable_json(node) }) {
            unsafe { ffi::rats_destroy(node) };
            return Err(format!("librats has no JSON support: {err}"));
        }

        // Register every callback BEFORE `rats_start`; registrations after start
        // are refused with RATS_ERR_ALREADY_STARTED, which would silently lose
        // the very messages we are waiting for.
        let user = ffi::user_ptr(&*shared);
        let channel = CString::new(protocol::MSG_CHANNEL).expect("channel has no NUL");
        // SAFETY: `node` is live, `user` points at `shared` which outlives the
        // node, and the callbacks copy immediately without touching Nim/Rust
        // objects owned elsewhere.
        let registered = unsafe {
            ffi::rats_on_json(node, channel.as_ptr(), on_json, user)
                | ffi::rats_on_peer_connected(node, on_peer_connected, user)
                | ffi::rats_on_peer_disconnected(node, on_peer_disconnected, user)
        };
        if let Err(err) = ffi::check(registered) {
            // SAFETY: the node was created and is not running yet.
            unsafe { ffi::rats_destroy(node) };
            return Err(format!("could not register callbacks: {err}"));
        }

        // SAFETY: `node` is live and callbacks are registered.
        if let Err(err) = ffi::check(unsafe { ffi::rats_start(node) }) {
            unsafe { ffi::rats_destroy(node) };
            return Err(format!("could not start the transport: {err}"));
        }

        let mut client = Client {
            node,
            peer: String::new(),
            rx,
            shared,
            commands: Vec::new(),
            server: String::new(),
            protocol_string: PROTOCOL.to_owned(),
            next_id: 1,
        };

        let host_c = CString::new(host).map_err(|_| "host contains a NUL".to_owned())?;
        // SAFETY: `node` is running and `host_c` is a valid C string.
        if let Err(err) = ffi::check(unsafe { ffi::rats_connect(node, host_c.as_ptr(), port) }) {
            client.close();
            return Err(format!("could not dial {host}:{port}: {err}"));
        }

        // `rats_connect` only queues the dial: the peer id appears later, on the
        // reactor thread. Wait for the handshake, pumping the channel as we go.
        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline && !client.shared.connected.load(Ordering::Relaxed) {
            client.pump(Duration::from_millis(25));
        }
        if !client.shared.connected.load(Ordering::Relaxed) {
            client.close();
            return Err(format!(
                "no peer after dialling {host}:{port} -- is the arbiter running and reachable?"
            ));
        }

        client.peer = unsafe { ffi::peer_ids(client.node) }
            .into_iter()
            .next()
            .ok_or_else(|| "librats reported a peer but listed none".to_owned())?;

        // The handshake authenticates the peer id; the hello is the
        // application-level check that this peer may talk to that arbiter.
        client.send(protocol::hello(name, version))?;

        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline {
            match client.next_event(Duration::from_millis(250))? {
                Some(Incoming::Welcome {
                    server,
                    protocol,
                    commands,
                }) => {
                    client.server = server;
                    client.protocol_string = protocol;
                    client.commands = commands;
                    return Ok(client);
                }
                Some(Incoming::Result(response)) => {
                    // A refusal (not on the allowlist) arrives as an ordinary
                    // failed result, so surface the arbiter's own words.
                    client.close();
                    return Err(response
                        .error
                        .unwrap_or_else(|| "the arbiter did not welcome this client".to_owned()));
                }
                _ => {}
            }
        }

        client.close();
        Err("the arbiter did not answer the hello".to_owned())
    }

    /// Run one command and wait for its answer.
    ///
    /// Never blocks past `timeout`; a timeout is an error the UI can show rather
    /// than a frozen interface.
    pub fn call(
        &mut self,
        command: &str,
        params: Value,
        timeout: Duration,
    ) -> Result<Option<Value>, String> {
        self.next_id += 1;
        let id = format!("tui-{}", self.next_id);
        let timeout_ms = timeout
            .as_millis()
            .min(u128::from(protocol::MAX_TIMEOUT_MS)) as u64;
        self.send(protocol::request(&id, command, params, Some(timeout_ms)))?;

        // The arbiter may interleave events with our answer, so match on the id
        // instead of assuming the next message is the result.
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            match self.next_event(Duration::from_millis(100))? {
                Some(Incoming::Result(response)) if response.id == id => {
                    return response.into_result();
                }
                Some(Incoming::Result(_)) => {} // a stale answer
                Some(Incoming::Event(event)) => {
                    // Not this call's business; the UI drains events separately.
                    let _ = event;
                }
                _ => {}
            }
        }
        Err(format!("'{command}' did not answer within {timeout:?}"))
    }

    /// Send a pre-built envelope to the arbiter.
    fn send(&self, message: Value) -> Result<(), String> {
        let text = serde_json::to_string(&message).map_err(|e| e.to_string())?;
        let channel = CString::new(protocol::MSG_CHANNEL).expect("channel has no NUL");
        let peer = CString::new(self.peer.as_str()).map_err(|_| "peer id has a NUL".to_owned())?;
        let payload = CString::new(text).map_err(|_| "payload has a NUL".to_owned())?;
        // SAFETY: all three C strings are valid and outlive the call; `node` is
        // live for as long as `self` is.
        ffi::check(unsafe {
            ffi::rats_send_json(self.node, peer.as_ptr(), channel.as_ptr(), payload.as_ptr())
        })
        .map_err(|err| format!("could not send: {err}"))
    }

    /// Drain the channel for `wait`, returning the next decoded message.
    fn next_event(&mut self, wait: Duration) -> Result<Option<Incoming>, String> {
        let deadline = Instant::now() + wait;
        loop {
            match self.rx.try_recv() {
                Ok(Raw::Message(text)) => match protocol::parse(&text) {
                    // A peer connecting is not a protocol message.
                    Incoming::Unknown => continue,
                    other => return Ok(Some(other)),
                },
                Ok(Raw::PeerConnected(id)) => {
                    // Remember the id as it arrives: the reactor thread knows it
                    // before `peer_ids()` is guaranteed to list the peer.
                    if self.peer.is_empty() {
                        self.peer = id;
                    }
                    continue;
                }
                Ok(Raw::PeerDisconnected(id, reason)) => {
                    // The only peer this client has is its arbiter, so losing it
                    // ends the session rather than being a transient blip.
                    return Err(format!("the arbiter {id} closed the connection: {reason}"));
                }
                Err(TryRecvError::Empty) => {
                    if Instant::now() >= deadline {
                        return Ok(None);
                    }
                    std::thread::sleep(Duration::from_millis(10));
                }
                Err(TryRecvError::Disconnected) => {
                    return Err("the transport stopped".to_owned());
                }
            }
        }
    }

    /// Sleep briefly and service any queued callbacks.
    fn pump(&mut self, wait: Duration) {
        let _ = self.next_event(wait);
    }

    /// The arbiter's peer id, for display and pinning.
    pub fn peer_id(&self) -> &str {
        &self.peer
    }

    /// Stop the node. Safe to call twice.
    pub fn close(&mut self) {
        if self.node.is_null() {
            return;
        }
        // SAFETY: `rats_destroy` stops the node, joins its threads, and
        // invalidates the handle; the callbacks cannot run afterwards, which is
        // what makes dropping `shared` at the end safe.
        unsafe {
            ffi::rats_stop(self.node);
            ffi::rats_destroy(self.node);
        }
        self.node = std::ptr::null_mut();
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        self.close();
    }
}

/// librats JSON callback: copy the payload and hand it to the caller's thread.
///
/// Allocating a `String` here is fine (unlike in Nim, where the collector was
/// not initialised on this thread), but no `Client` state is touched.
extern "C" fn on_json(user: *mut c_void, _peer: *const c_char, json: *const c_char) {
    if user.is_null() || json.is_null() {
        return;
    }
    // SAFETY: `user` is the `Shared` registered at connect time and the string is
    // valid for the duration of the call.
    let shared = unsafe { &*(user.cast::<Shared>()) };
    // SAFETY: librats documents this as compact JSON text, NUL-terminated.
    let Some(text) = (unsafe { ffi::cstr(json) }) else {
        return;
    };
    let _ = shared.tx.send(Raw::Message(text.to_owned()));
}

extern "C" fn on_peer_connected(user: *mut c_void, peer: *const c_char) {
    if user.is_null() {
        return;
    }
    // SAFETY: as above.
    let shared = unsafe { &*(user.cast::<Shared>()) };
    let id = unsafe { ffi::cstr(peer) }.unwrap_or_default().to_owned();
    shared.saw_peer.store(true, Ordering::Relaxed);
    shared.connected.store(true, Ordering::Relaxed);
    let _ = shared.tx.send(Raw::PeerConnected(id));
}

extern "C" fn on_peer_disconnected(user: *mut c_void, peer: *const c_char, reason: c_int) {
    if user.is_null() {
        return;
    }
    // SAFETY: as above.
    let shared = unsafe { &*(user.cast::<Shared>()) };
    let id = unsafe { ffi::cstr(peer) }.unwrap_or_default().to_owned();
    shared.saw_peer.store(false, Ordering::Relaxed);
    let _ = shared.tx.send(Raw::PeerDisconnected(id, unsafe {
        ffi::close_reason(reason)
    }));
}
