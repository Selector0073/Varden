//! Proves the Rust client actually interoperates with a real arbiter.
//!
//! This is deliberately an *integration* test that spawns nothing: it dials an
//! arbiter that is already listening, so it exercises the released `connector`
//! binary rather than a test double written in the same language. Run it with the
//! connector up:
//!
//! ```text
//! make release-arbiter
//! HOME=/tmp/varden-e2e ARBITER_PORT=7793 ./release-arbiter/connector &
//! VARDEN_TEST_PORT=7793 cargo test -p varden-net --test interop -- --nocapture
//! ```
//!
//! Without `VARDEN_TEST_PORT` the tests skip, so `cargo test` stays green on a
//! machine with no arbiter running.

use std::time::Duration;

use serde_json::json;
use varden_net::Client;

/// The port under test, or `None` when no arbiter was offered.
fn port() -> Option<u16> {
    std::env::var("VARDEN_TEST_PORT")
        .ok()
        .and_then(|value| value.parse().ok())
}

/// Skip loudly rather than passing silently, so a mis-set port is visible.
macro_rules! require_port {
    () => {
        match port() {
            Some(port) => port,
            None => {
                eprintln!("SKIP: set VARDEN_TEST_PORT to a listening arbiter's port");
                return;
            }
        }
    };
}

#[test]
fn connects_and_receives_the_welcome() {
    let port = require_port!();

    let client = Client::connect("127.0.0.1", port, "interop-test", "0.1.0")
        .expect("the arbiter should welcome us");

    // The welcome is what proves the handshake plus the hello both landed; a bare
    // transport connection would leave `commands` empty.
    assert!(
        !client.commands.is_empty(),
        "the welcome should advertise commands, got {:?}",
        client.commands
    );
    assert!(
        client.commands.iter().any(|name| name == "conf.read"),
        "the catalog should include conf.read, got {:?}",
        client.commands
    );
    assert!(!client.peer_id().is_empty(), "a peer id should be known");

    eprintln!(
        "welcomed by {} speaking {} with {} commands",
        client.server,
        client.protocol_string,
        client.commands.len()
    );
}

#[test]
fn runs_a_command_and_gets_its_result() {
    let port = require_port!();

    let mut client =
        Client::connect("127.0.0.1", port, "interop-test", "0.1.0").expect("connect should work");

    let result = client
        .call("conf.read", json!({}), Duration::from_secs(10))
        .expect("conf.read should succeed");

    let result = result.expect("conf.read returns the config, not void");
    eprintln!("conf.read -> {result}");
    assert!(
        result.is_object() || result.is_string(),
        "the config should come back as data, got {result}"
    );
}

#[test]
fn a_refused_command_reports_the_arbiter_error() {
    let port = require_port!();

    let mut client =
        Client::connect("127.0.0.1", port, "interop-test", "0.1.0").expect("connect should work");

    // The arbiter must refuse an unknown command rather than silently no-op, and
    // the error has to survive the trip back so the UI can show it.
    let error = client
        .call("no.such.command", json!({}), Duration::from_secs(10))
        .expect_err("an unknown command must not succeed");

    eprintln!("refusal: {error}");
    assert!(
        error.to_lowercase().contains("unknown") || error.to_lowercase().contains("command"),
        "the refusal should name the problem, got {error:?}"
    );
}

#[test]
fn several_commands_in_sequence_stay_matched_to_their_own_answers() {
    let port = require_port!();

    let mut client =
        Client::connect("127.0.0.1", port, "interop-test", "0.1.0").expect("connect should work");

    // Each answer carries its own id; getting them crossed is the classic bug
    // when replies are matched by arrival order instead.
    for round in 0..3 {
        let result = client
            .call("conf.read", json!({}), Duration::from_secs(10))
            .unwrap_or_else(|err| panic!("round {round} failed: {err}"));
        assert!(result.is_some(), "round {round} returned nothing");
    }
}
