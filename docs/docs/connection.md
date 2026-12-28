# Connection between the client and the arbiter

Both sides speak the same protocol over [librats](../librats/) (the bundled
`librats/` copy, C ABI from `librats/include/librats/bindings/rats.h`), so the
Rust client and the Nim arbiter can run on different machines, on different
networks.

| | Client | Arbiter |
|---|---|---|
| role | dials the arbiter | accepts clients |
| implementation | `client/src/net/` | `arbiter/arbiter/src/wire.nim` |
| protocol string | `varden/<major>.<minor>` | same |
| transport | UDP with TCP fallback | same |

The protocol string is bound into the handshake, so a client and an arbiter
that disagree about it cannot connect at all — that is the version check.

## Connecting

A client needs the arbiter's `host` and `port`, which is exactly what a server
profile stores, and the arbiter listens on the port declared by
`connector.service` (librats' own UDP/TCP port, chosen with `PORT` when
`arbiter/scripts/init.sh` is run; 7717 by default).

The only handshake is librats' own: Noise XX, an authenticated and encrypted
channel, and a self-certifying peer id per node (64 hex characters) as its
application-level identity. Both ends enable `json` and `ping`; the client
also enables `reconnect_lost` so it re-dials a dropped arbiter.

The client knows it is connected when librats reports the peer, and marks the
arbiter's identity at once with the `varden` message below.

## Implementations

Both ends speak this protocol, so either can be replaced without touching the
other:

- **Arbiter (Nim)** — `arbiter/arbiter/src/wire_proto.nim` defines the
  envelopes, `wire/node.nim` owns the librats node, and
  `service.nim` answers `hello`/`request`.
- **Client (Rust)** — the `varden-net` crate. `src/ffi.rs` binds the librats C
  ABI, `src/protocol.rs` mirrors `wire_proto.nim`, and `src/transport.rs`
  exposes a blocking `Client`. The TUI's `src/session.rs` wraps it.
  `aurora-client --probe HOST:PORT` connects, prints the advertised command
  list, and exits — a headless way to check interop.

## Messages

Every message is a [librats JSON message](https://github.com/librats/librats):
a *type* plus a JSON object. The sender id is authenticated by the transport,
never taken from the payload.

Request, client → arbiter:

```json
{
  "id": "1f0c9a4e",
  "command": "create_systemd",
  "timeout_ms": 30000,
  "params": {
    "name": "blog",
    "user": "worker",
    "working_dir": "/opt/blog",
    "exec_start": "/opt/blog/blog",
    "restart_sec": 5,
    "is_max_memory": 0
  }
}
```

Response, arbiter → client, sent when the command finishes:

```json
{"id": "1f0c9a4e", "ok": true, "duration_ms": 12, "result": 0}
{"id": "1f0c9a4e", "ok": false, "duration_ms": 12, "error": "unknown command 'bogus'"}
```

- `id` is chosen by the client and echoed unchanged.
- `timeout_ms` is optional (default 30000, at most 600000): the arbiter refuses
  a command that has not finished by then.
- `result` is the command's own return value, if it has one.
- `error` is set exactly when `ok` is false.

Event, arbiter → client, unprompted (no `id`):

```json
{"level": "error", "message": "...", "module": "systemd/create_systemd",
 "log": "", "id": 7, "created_on": 1766000000}
```

`level` is `info`, `warning` or `error`; `id` is the queue id and `created_on`
the Unix time of the notification. These are the same notifications the
arbiter's mailer stores in its `queue` table.

## Commands

The command name is a proc exported by the arbiter modules listed in
[`arbiter/arbiter/src/connector.nim`](../../arbiter/arbiter/src/connector.nim);
`params` maps that proc's parameter names to values. Values are converted to
the parameter's Nim type, so anything the arbiter cannot run — an unknown
command, a missing parameter, a value of the wrong type — is refused before the
proc is called.

Ask for the catalog at any time:

```json
{"command": "list_commands"}
```

answers

```json
{"id": "...", "ok": true, "result": {"commands": [
  {"name": "create_systemd",
   "module": "systemd",
   "doc": "...",
   "params": [
     {"name": "name", "type": "string", "required": true},
     {"name": "restart_sec", "type": "int32", "required": true},
     {"name": "access_log", "type": "string", "required": false, "default": ""}
   ]}
]}}
```

Return values keep the proc's own shape:

| Nim return | JSON `result` |
|---|---|
| `void` | absent |
| `int`, `int32`, `int64`, … | a number |
| `bool` | `true` / `false` |
| `string` | a string |
| `seq[string]` | an array of strings |
| `JsonNode` | that JSON value, verbatim |

Datetimes are sent as ISO-8601 UTC strings (`2026-12-18T12:00:00Z`) and
durations as seconds.

## Lifecycle

The arbiter runs one long-lived `connector` process that accepts clients and
executes their commands. The mailer runs separately, and at startup it verifies
that clients can reach this host: it binds the same protocol and listens on the
configured port for a moment, then any stored notifications it could not deliver
are sent to the connected clients as events.

Which side each release directory has to contain is documented in the
`Makefile` (`make help`).
