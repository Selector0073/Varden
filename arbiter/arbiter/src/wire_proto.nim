## Declarations shared by the client and the arbiter: the protocol they speak
## and the message types they exchange.
##
## The Rust side mirrors this file in ``client/src/net/protocol.rs``; the wire
## format itself is written down in ``docs/docs/connection.md``.

import std/os
import std/json
import std/strutils
import std/times

const
    APP_NAME {.strdefine.} = "varden"

    ## Protocol string bound into the librats handshake. A client and an arbiter
    ## that disagree about it cannot connect, so it carries the major version.
    PROTOCOL* {.strdefine.} = "varden/1.0"

    ## The port a client dials by default. ``connector.service`` is installed
    ## with this value unless the installer was given another one.
    DEFAULT_PORT* = 7717

    ## The one librats JSON type/channel this protocol uses. librats registers a
    ## JSON handler per type, so a channel named after the message kind would
    ## require every kind to be declared up front by both sides. Instead all
    ## traffic shares this channel and the envelope's ``type`` field selects the
    ## message kind -- see ``docs/docs/connection.md``.
    MSG_CHANNEL* = "varden"

    ## librats JSON message types (values of the envelope ``type`` field).
    MSG_HELLO* = "hello"         ## client -> arbiter: introduce this client
    MSG_REQUEST* = "rpc"         ## client -> arbiter: one command
    MSG_RESPONSE* = "result"     ## arbiter -> client: the outcome of a command
    MSG_EVENT* = "event"         ## arbiter -> client: an unsolicited notification

    ## Bounds on a single request.
    MIN_TIMEOUT_MS* = 1_000
    MAX_TIMEOUT_MS* = 600_000
    DEFAULT_TIMEOUT_MS* = 30_000

    ## Bounds on the queue the mailer flushes.
    MIN_BATCH* = 1
    MAX_BATCH* = 200


let CONFIG_DIR* = getEnv("HOME") / ".config" / APP_NAME


## The envelope every message travels in. ``rats_send_json`` takes a type and a
## JSON payload, and the payload has to carry its own type too: librats exposes a
## single JSON handler per node, so a receiver routes on the ``type`` field and
## cannot see the type that was passed at the call.
##
##     {"type": "varden/rpc", "ts": 1730000000, "body": { ... }}
##
## ``ts`` is the sender's Unix time in seconds, so the receiving side can tell a
## stale request from a fresh one.
proc envelope*(kind: string, body: JsonNode, ts = getTime().toUnix): JsonNode =
    %*{"type": kind, "ts": ts, "body": body}


## Pull the payload out of an envelope, or nil when ``raw`` is not one of ours.
proc unwrap*(raw: JsonNode, kind: string): JsonNode =
    if raw.isNil or raw.kind != JObject:
        return nil
    if raw{"type"}.getStr != kind:
        return nil
    let body = raw{"body"}
    if body.isNil:
        return nil
    body


## The port from the ``ARBITER_PORT`` environment variable, falling back to
## ``DEFAULT_PORT``. Used by the arbiter processes, whose port is fixed by
## the systemd unit rather than by a client.
proc arbiter_port*(): int =
    let raw = getEnv("ARBITER_PORT")
    if raw.len == 0:
        return DEFAULT_PORT
    try:
        let port = parseInt(raw.strip())
        if port > 0 and port <= 65535:
            return port
    except ValueError:
        discard
    DEFAULT_PORT
