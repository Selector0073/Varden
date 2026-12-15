//! Non-interactive companion to the TUI.
//!
//! `varden-client` is a terminal UI; this binary does the same job for scripts
//! and for checking a deployment without opening one. It speaks the identical
//! protocol, so a command that works here works from the UI.
//!
//! Usage:
//!   varden-connector keygen [--identity PATH]
//!   varden-connector catalog --host H --pin HEX [--port N] [--identity PATH]
//!   varden-connector call --host H --pin HEX <command> [args...]

#![forbid(unsafe_code)]

use std::path::Path;
use std::process::ExitCode;

use varden_client::connector::{Backend, Endpoint, default_identity_path};
use varden_client::connector_crypto::Identity;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(code) => ExitCode::from(code),
        Err(message) => {
            eprintln!("varden-connector: {message}");
            ExitCode::from(2)
        }
    }
}

fn run(args: &[String]) -> Result<u8, String> {
    let Some(command) = args.first() else {
        return Err(usage());
    };

    match command.as_str() {
        "keygen" => keygen(&args[1..]),
        "catalog" => catalog(&args[1..]),
        "call" => call(&args[1..]),
        "help" | "--help" | "-h" => {
            println!("{}", usage());
            Ok(0)
        }
        other => Err(format!("unknown subcommand '{other}'\n\n{}", usage())),
    }
}

fn usage() -> String {
    "\
usage:
  varden-connector keygen [--identity PATH]
  varden-connector catalog --host H --pin HEX [--port N] [--identity PATH]
  varden-connector call --host H --pin HEX <command> [args...]

The keygen output line is what the arbiter must list in allowed_keys before this
client can connect."
        .to_string()
}

/// Prints this client's public key, creating the identity file if needed.
fn keygen(args: &[String]) -> Result<u8, String> {
    let identity_path = flag(args, "--identity").unwrap_or_else(default_identity_path);
    let path = Path::new(&identity_path);

    let identity = if path.exists() {
        Identity::load(path).map_err(|error| error.0)?
    } else {
        Identity::generate_and_save(path).map_err(|error| error.0)?
    };

    println!("{}", identity.public_hex());
    eprintln!("identity file: {identity_path}");
    Ok(0)
}

fn catalog(args: &[String]) -> Result<u8, String> {
    let mut backend = connect(args)?;
    let (ok, text) = backend
        .call_empty("session.commands")
        .map_err(|error| format!("request failed: {error}"))?;
    println!("{text}");
    Ok(if ok { 0 } else { 1 })
}

fn call(args: &[String]) -> Result<u8, String> {
    // Split the leading options from the command. A flag consumes the next
    // argument whether or not it looks like a flag, otherwise `--port 7461`
    // would treat `7461` as the command. Everything after the command is passed
    // through untouched, because command arguments may legitimately start with
    // a dash.
    let mut split = 0;
    while split < args.len() {
        if args[split].starts_with("--") {
            split += 2;
        } else {
            break;
        }
    }
    if split >= args.len() {
        return Err(format!("missing command\n\n{}", usage()));
    }

    let (flags, rest) = args.split_at(split);
    let command = &rest[0];
    let command_args = &rest[1..];

    let mut backend = connect(flags)?;
    let (ok, text) = backend
        .call(command, command_args)
        .map_err(|error| format!("request failed: {error}"))?;
    println!("{text}");
    Ok(if ok { 0 } else { 1 })
}

fn connect(args: &[String]) -> Result<Backend, String> {
    let host = flag(args, "--host").ok_or("--host is required")?;
    let pin = flag(args, "--pin").ok_or("--pin is required")?;
    let port = match flag(args, "--port") {
        Some(value) => value
            .parse::<u16>()
            .map_err(|_| format!("--port must be a number, got '{value}'"))?,
        None => 7447,
    };

    let mut endpoint = Endpoint::parse(&host, port, &pin);
    if let Some(path) = flag(args, "--identity") {
        endpoint.identity_path = path;
    }

    Backend::connect(&endpoint).map_err(|error| format!("cannot connect: {error}"))
}

fn flag(args: &[String], name: &str) -> Option<String> {
    let index = args.iter().position(|arg| arg == name)?;
    args.get(index + 1).cloned()
}
