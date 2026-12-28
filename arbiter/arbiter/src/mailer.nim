## The arbiter's notification queue: everything the arbiter wants the app to see
## goes through here.
##
## Messages are queued in SQLite first and delivered to whichever client is
## connected; a message that cannot be delivered stays queued and is retried on
## the next run. ``mailer.timer`` fires this every ``interval_min`` minutes, and
## ``send_msg`` flushes immediately when it can, so a client that is connected
## gets its notifications without waiting for the timer.
##
## Delivery format: every notification is sent as a ``MSG_EVENT`` on the single
## protocol channel, so the client parses it with the same code path as any other
## message (see ``docs/docs/connection.md``).
##
##     {"type": "event", "ts": 1730000000,
##      "body": {"event": "notification", "id": 7, "category": "error",
##               "module": "connector.nim", "message": "...", "log": "...",
##               "created_on": 1730000000}}

import std/[json, options, os, strutils, times]

import db_connector/db_sqlite

import wire_proto
import wire/node

const DB_NAME = "db.db"


type
    Category = enum
        categInfo = "info"
        categWarning = "warning"
        categError = "error"

    Message* = object
        id: int64
        category: Category
        message: string
        module: string
        log: string
        created_on: DateTime



const CREATE_TABLE_SQL = sql"""
    CREATE TABLE IF NOT EXISTS queue (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        category   TEXT    NOT NULL CHECK (category IN ('info', 'warning', 'error')),
        message    TEXT    NOT NULL,
        module     TEXT    NOT NULL,
        log        TEXT    NOT NULL,
        created_on INTEGER NOT NULL
    );"""



proc open_db*(): DbConn =
    ## ``CONFIG_DIR`` is resolved per call, not at import: an embedder may set
    ## ``HOME`` after this module is loaded, and a cached path would have the
    ## writer and the reader working on different files.
    createDir(CONFIG_DIR)
    result = open(CONFIG_DIR / DB_NAME, "", "", "")
    result.exec(CREATE_TABLE_SQL)



proc add_to_queue(msg: Message) =
    let db = open_db()
    defer: db.close()
    db.exec(sql"INSERT INTO queue (category, message, module, log, created_on) VALUES (?, ?, ?, ?, ?);",
            $msg.category, msg.message, msg.module, msg.log, $msg.created_on.toTime.toUnix)



proc remove_from_queue(id: int64) =
    let db = open_db()
    defer: db.close()
    db.exec(sql"DELETE FROM queue WHERE id = ?;", $id)



proc parse_message(row: Row): Message =
    result.id = parseBiggestInt(row[0])
    result.category = parseEnum[Category](row[1])
    result.message = row[2]
    result.module = row[3]
    result.log = row[4]
    result.created_on = fromUnix(parseBiggestInt(row[5])).utc()



proc get_queue_element(): Option[Message] =
    let db = open_db()
    defer: db.close()

    let rows = db.getAllRows(sql"""
        SELECT *
        FROM queue
        ORDER BY id ASC
        LIMIT 1;
        """)

    if rows.len == 0:
        return none(Message)

    return some(parse_message(rows[0]))



proc queued_count*(): int =
    ## How many notifications are waiting. For the timer and for diagnostics.
    let db = open_db()
    defer: db.close()
    let rows = db.getAllRows(sql"SELECT COUNT(*) FROM queue;")
    if rows.len == 0:
        return 0
    parseInt(rows[0][0])



## The JSON the client receives for one queued notification.
##
## Keys are flat and named after the fields the app displays; ``created_on`` is
## Unix seconds so the client formats it in local time. The full JSON text is sent
## verbatim rather than templated by hand, because a message carrying quotes or
## newlines (a log excerpt, an error from nginx) must not break the frame.
proc to_json(msg: Message): JsonNode =
    %*{
        "event": "notification",
        "id": msg.id,
        "category": $msg.category,
        "module": msg.module,
        "message": msg.message,
        "log": msg.log,
        "created_on": msg.created_on.toTime.toUnix,
    }



## Sends one notification to the app.
##
## Returns ``true`` only when a client was connected and the send was accepted, so
## the caller knows whether to drop it from the queue. A ``false`` here is normal
## -- the client is a TUI that is not always running -- and is why the queue
## exists.
proc send_to_app(node: WireNode, msg: Message): bool =
    if node.isNil:
        return false
    if node.peerCount() == 0:
        return false
    let body = to_json(msg)
    for peer in node.peerIds():
        if node.send(peer, MSG_EVENT, body):
            return true
    false



## Delivers everything queued, oldest first.
##
## Stops at the first message that cannot be delivered, so ordering is preserved:
## a notification that arrives after a failed one is not allowed to overtake it.
proc flush_queue*(node: WireNode): bool =
    while true:
        let item = get_queue_element()
        if item.isNone:
            return true
        let msg = item.get
        if not send_to_app(node, msg):
            return false
        remove_from_queue(msg.id)



## Checks that the mailer can actually reach a client, and says so in the log.
##
## Called once at startup. It does not raise: a mailer that cannot find the
## connector still needs to queue messages, so a failure here is reported and the
## timer keeps running.
proc check_client_connectivity*(node: WireNode, timeoutMs = 3000): bool =
    ## The mailer is a short-lived timer pass (`Type=oneshot` on `mailer.timer`),
    ## so it cannot wait for a client to dial it: it has no stable address and is
    ## gone moments later. It dials the arbiter's own connector instead, which is
    ## always up, and a handshake with it proves the wire works.
    ##
    ## Returns true only once a peer is actually established -- `connect` alone
    ## only queues the dial.
    let port = arbiter_port()
    if node.isNil:
        echo "mailer: no wire node; notifications will be queued only"
        return false
    if node.peerCount() > 0:
        return true
    if not node.connect("127.0.0.1", port):
        echo "mailer: could not dial the arbiter on port ", port,
             "; ", queued_count(), " notification(s) queued"
        return false

    let deadline = epochTime() + (timeoutMs.float / 1000.0)
    while epochTime() < deadline and node.peerCount() == 0:
        sleep(25)
        node.pump()

    if node.peerCount() > 0:
        echo "mailer: connected to the arbiter on port ", port
        return true

    echo "mailer: the arbiter on port ", port, " did not answer; ",
         queued_count(), " notification(s) queued"
    false



## Queues a notification message for later delivery.
##
## Arguments:
##   - ``category_input``: one of ``\"info\"``, ``\"warning\"`` or ``\"error\"``.
##   - ``message_input``:  human-readable notification text.
##   - ``module_input``:   source module that raised the notification.
##   - ``log_input``:      optional diagnostics/log payload (default empty).
##   - ``node``:           the wire node to deliver through, if one is running.
proc send_msg*(category_input, message_input, module_input: string,
               log_input = "", node: WireNode = nil) =
    let msg = Message(
        category: parseEnum[Category](category_input),
        message: message_input,
        module: module_input,
        log: log_input,
        created_on: now().utc()
    )

    # Try the queue first: if anything is already waiting, order matters more
    # than latency, and this message belongs behind it.
    if flush_queue(node) and send_to_app(node, msg):
        return

    add_to_queue(msg)



when isMainModule:
    ## One pass of the timer: deliver whatever is queued, then report.
    ##
    ## ``--no-wire`` skips librats entirely and only reports the backlog. The
    ## timer runs this as root against a connector that may be down, and a
    ## mailer that cannot bind must still not lose the queue -- messages are in
    ## SQLite before this process starts.
    var wire: WireNode = nil
    if not (paramCount() > 0 and paramStr(1) == "--no-wire"):
        wire = newWireNode(PROTOCOL, CONFIG_DIR / "mailer", 0)
        discard wire.start()
    try:
        discard check_client_connectivity(wire)
        let delivered = flush_queue(wire)
        echo "mailer: flush ", (if delivered: "complete" else: "stopped"),
             "; ", queued_count(), " notification(s) remaining"
    finally:
        if not wire.isNil:
            wire.close()
