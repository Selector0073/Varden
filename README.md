<div align="center">

<img src="VARDEN_forest.svg" alt="Varden" width="85%">

**A lightweight server management suite for solo developers and small teams.**

Turns an inexpensive VPS into a secure, managed home for your websites, APIs, and bots -
without a control panel, a container runtime, or a vendor in the middle.

[![License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Status](https://img.shields.io/badge/status-under_development-yellow)](#project-status)
[![Nim](https://img.shields.io/badge/Nim-%E2%89%A52.4-ffe953?logo=nim&logoColor=black)](https://nim-lang.org)
[![Rust](https://img.shields.io/badge/Rust-%E2%89%A51.88-b7410e?logo=rust&logoColor=white)](https://www.rust-lang.org)
[![Platform](https://img.shields.io/badge/platform-Debian%20%7C%20Fedora-informational)](#requirements)
[![Docs](https://img.shields.io/badge/docs-selector0073.github.io%2FVarden-2ea44f)](https://selector0073.github.io/Varden/)
[![LNTU](https://img.shields.io/badge/LNTU-University-3b3c93)](https://lutsk-ntu.com.ua)

</div>

---

## Overview

Varden splits into two halves that talk to each other over a single encrypted channel.

| | Component | What it is |
|---|---|---|
| **Server** | `arbiter/` | A **Nim** service that runs on your VPS. Owns the system, executes commands, collects metrics, and delivers notifications. |
| **Client** | `client/` | A **Rust** terminal UI (`aurora-client`) that connects to the arbiter and drives it. |
| **Transport** | `librats/` | A prebuilt peer-to-peer networking library (static archive) both halves link against. |

The arbiter installs as a set of native systemd units under `/opt/arbiter` - no
containers, no Dockerfiles, no image registry. Everything is a process the OS
already knows how to supervise.

**What the arbiter manages**

- Nginx site and reverse-proxy configuration
- systemd services: create, start, stop, restart, enable
- TLS certificates
- Firewall and fail2ban
- SSH hardening
- Resource metrics, with email notifications queued through SQLite

---

## Requirements

**To build**

| Tool | Version | Needed for |
|---|---|---|
| [Nim](https://nim-lang.org) + `nimble` | ≥ 2.4.0 | Building the arbiter |
| [Rust](https://rustup.rs) (`cargo`) | ≥ 1.88 (edition 2024) | Building the client |
| C/C++ toolchain | - | Linking `librats.a` |
| `make` | - | The build targets below |

**To run the arbiter**

- Debian- or Fedora-based Linux, with `root` (the installer and the service run as root)
- `systemd`

**To run the client**

- Any terminal - Linux, macOS, or Windows
- No root required

`librats/` ships a **prebuilt static archive** (`librats/librats.a`) and its headers,
not its sources. It is linked, never rebuilt.

---

## Quick start

The whole project is driven by the `Makefile`. Run `make help` at any time to list the targets.

```bash
git clone https://github.com/Selector0073/Varden.git
cd Varden
```

### 1. Run the client

```bash
make app-run
```

This compiles the Rust workspace and launches the TUI. Press `q` to quit.

To produce a distributable binary instead:

```bash
make release-app        # → release-app/aurora-client
```

The released client is self-contained: `librats.a` is linked statically, so the
folder can be copied to another machine and run as-is.

### 2. Run the arbiter

Build the server binaries:

```bash
make release-arbiter     # → release-arbiter/ (connector, mailer, metric, …)
```

Then install on the **target VPS**, as root:

```bash
cd release-arbiter
sudo bash init.sh
```

The installer copies the binaries to `/opt/arbiter`, writes the systemd units,
and offers an interactive menu of optional hardening steps - SSH port change,
fail2ban, nginx, firewall, TLS.

The arbiter listens on **port 7717** by default. Override it with `ARBITER_PORT`:

```bash
sudo ARBITER_PORT=7717 bash init.sh
```

---

## Connecting

Point a server profile in the client at your arbiter's address and port:

```
name   my-vps
host   203.0.113.10     # or a hostname
port   7717
```

On the **Servers** page, `c` connects and `d` disconnects. A profile is only kept
once the arbiter has actually answered the handshake - reaching the endpoint is
what proves it works, not passing the form's syntax check.

To check reachability without opening the TUI:

```bash
./release-app/aurora-client --probe 203.0.113.10:7717
```

```
server:  arbiter
peer:    833f14c2...c026dc
address: 203.0.113.10:7717
commands: 34
conf.read: 47 bytes
```

`commands` is the arbiter's advertised command count; `conf.read` confirms a real
round trip, not just a TCP connect.

---

## Development

### Tests

```bash
make arbiter-test     # Nim: service, mailer, transport round trips, FFI probe
make app-test         # Rust: clippy across the workspace
```

`make arbiter-test` compiles each test binary into `release-arbiter/` rather than
beside its source - installers copy that directory wholesale, so an executable
left in `src/` would end up on a production host.

To run the Rust test suite directly, including the live interop test against a
running arbiter:

```bash
cd client
cargo test --workspace
VARDEN_TEST_PORT=7717 cargo test -p varden-net --test interop
```

### Documentation

```bash
make docs-run         # live preview at http://127.0.0.1:8000
make docs-build       # static build
```

Docs are MkDocs + Poetry and need Python ≥ 3.14.

### Cleaning

```bash
make cleaner          # remove both release directories
make clean-arbiter
make clean-app
```

---

## Project layout

```
Varden/
├── arbiter/            Nim server
│   ├── arbiter/src/    connector, mailer, metric, failure_reporter, updater
│   │   └── wire/       librats FFI, node lifecycle, thread-safe queue
│   └── scripts/        init.sh installer, systemd unit setup
├── client/             Rust workspace
│   ├── src/            aurora-client TUI (app, ui, validators, session)
│   └── varden-net/     librats FFI + protocol codec (isolated `unsafe`)
├── librats/            prebuilt networking archive + headers
├── docs/               MkDocs site
└── Makefile            build entry point
```

A note on the split: the client binary carries `#![forbid(unsafe_code)]`, which is
crate-wide and cannot be relaxed from a child module. All `unsafe` therefore lives
in `varden-net`, behind a safe API.

---

## Communication protocol

Every message is a JSON envelope on the single librats channel `varden`:

```json
{ "type": "request", "ts": 1735000000, "body": { "id": 1, "command": "conf.read", "params": {} } }
```

The handshake is librats' own: Noise XX over an authenticated, encrypted channel,
with a self-certifying peer id per node. Both ends enable JSON messaging before
the reactor starts.

Because both components speak the same documented protocol, either can be
replaced without touching the other. See
[docs/connection.md](docs/docs/connection.md) for the full message reference.

---

## Contributing

Issues and pull requests are welcome.

> Direct commits to `main` are **not allowed** - please open a PR.

Before submitting, make sure both suites pass:

```bash
make arbiter-test && make app-test
```

---

## Project status

Under active development. 

---

## License

MIT - see [LICENSE](LICENSE).

<div align="center">
<sub>Built at <a href="https://lntu.edu.ua/en">Lutsk National Technical University</a></sub>
</div>
