## Does the mailer actually deliver notifications to a connected client?
##
## Builds nothing itself; it runs the real `mailer.send_msg` against a real wire
## node and asserts that a client receives well-formed JSON -- including a message
## containing quotes and newlines, which is the case a hand-built frame would
## break.
##
##     nim c -r --hints:off --warnings:off mailer_test.nim

import std/[json, os, strutils, times]

import db_connector/db_sqlite
import conf
import mailer
import wire_proto
import wire/node

const HOME_DIR = "/tmp/varden-mailer-test"


var
    failures = 0
    checks = 0


proc check(what: string, condition: bool) =
    inc checks
    if condition:
        echo "  ok   ", what
    else:
        inc failures
        echo "  FAIL ", what


proc waitTick(nodes: varargs[WireNode]) =
    ## Both nodes deliver only inside `pump`, on this thread, so every wait has to
    ## drain every node -- pumping one leaves the other deaf.
    sleep(25)
    for node in nodes:
        node.pump()


proc main(): int =
    removeDir(HOME_DIR)
    putEnv("HOME", HOME_DIR)
    createDir(CONFIG_DIR)
    # write_conf() only appends, so the file has to exist first.
    writeFile(CONFIG_DIR / "config.toml", "")
    # The queue lives in SQLite and outlives a process, so a leftover row from an
    # earlier run would arrive ahead of this run's first message and be mistaken
    # for it. Start from an empty queue.
    block:
        let fresh = open_db()
        fresh.exec(sql"DELETE FROM queue;")
        fresh.close()

    # ── A client that the mailer can deliver to ──────────────────────────────
    # `server` is the mailer's own node and owns the listener; `client` dials it.
    let server = newWireNode(PROTOCOL, HOME_DIR / "server", 0)
    let port = server.start()
    let client = newWireNode(PROTOCOL, HOME_DIR / "client", 0)
    discard client.start()

    var received: seq[JsonNode] = @[]
    client.on(MSG_EVENT, proc (msg: WireMessage): bool =
        received.add msg.payload
        true)

    check("client dialled the mailer's node", client.connect("127.0.0.1", port))
    var deadline = epochTime() + 10.0
    while epochTime() < deadline and server.peerCount() == 0:
        waitTick(client, server)
    check("mailer sees one client", server.peerCount() == 1)
    if server.peerCount() == 0:
        echo "no connection; aborting"
        client.close()
        server.close()
        return 1

    # ── The startup connectivity check ───────────────────────────────────────
    putEnv("ARBITER_PORT", $port)
    check("connectivity check succeeds with a client attached",
          check_client_connectivity(server))

    # ── One plain notification ───────────────────────────────────────────────
    send_msg("info", "arbiter started", "connector.nim", node = server)
    deadline = epochTime() + 5.0
    while epochTime() < deadline and received.len == 0:
        waitTick(client, server)

    check("a notification arrives", received.len == 1)
    if received.len > 0:
        let n = received[0]
        check("it is JSON an object", n.kind == JObject)
        check("it is tagged as a notification", n{"event"}.getStr == "notification")
        check("it carries the category", n{"category"}.getStr == "info")
        check("it carries the source module", n{"module"}.getStr == "connector.nim")
        check("it carries the text", n{"message"}.getStr == "arbiter started")
        check("it carries a timestamp", n{"created_on"}.getInt > 0)
    check("nothing is left queued", mailer.queued_count() == 0)

    # ── A message that would break a hand-built frame ────────────────────────
    let nasty = "line one\nline \"two\" with quotes\\and a backslash\t{brace}"
    send_msg("error", nasty, "nginx.nim", log_input = "stdout:\nfailed \"hard\"",
             node = server)
    deadline = epochTime() + 5.0
    while epochTime() < deadline and received.len < 2:
        waitTick(client, server)

    check("the tricky notification arrives", received.len == 2)
    if received.len == 2:
        check("its text survives intact", received[1]{"message"}.getStr == nasty)
        check("its log survives intact",
              received[1]{"log"}.getStr == "stdout:\nfailed \"hard\"")
        check("it is categorised as an error",
              received[1]{"category"}.getStr == "error")

    # ── With no client, messages must queue rather than vanish ──────────────
    let lonely = newWireNode(PROTOCOL, HOME_DIR / "lonely", 0)
    let lonelyPort = lonely.start()
    send_msg("warning", "nobody is listening", "metric.nim", node = lonely)
    check("with no client the message is queued", mailer.queued_count() == 1)

    # ... and the queue drains once a client attaches.
    # `lonely` owns the listener (it is the mailer's node); `late` dials it.
    let late = newWireNode(PROTOCOL, HOME_DIR / "late", 0)
    discard late.start()
    var backlog: seq[JsonNode] = @[]
    late.on(MSG_EVENT, proc (msg: WireMessage): bool =
        backlog.add msg.payload
        true)
    check("a late client connects", late.connect("127.0.0.1", lonelyPort))
    deadline = epochTime() + 10.0
    while epochTime() < deadline and lonely.peerCount() == 0:
        waitTick(late, lonely)
    check("the mailer sees the late client", lonely.peerCount() == 1)
    discard flush_queue(lonely)
    deadline = epochTime() + 5.0
    while epochTime() < deadline and backlog.len == 0:
        waitTick(late, lonely)
    check("the queued backlog is delivered", backlog.len == 1)
    check("the queue is empty afterwards", mailer.queued_count() == 0)

    client.close()
    server.close()
    late.close()
    lonely.close()

    echo ""
    if failures > 0:
        echo "FAILED: ", failures, " of ", checks, " checks"
        return 1
    echo "OK: ", checks, " checks passed"
    0


quit(main())
