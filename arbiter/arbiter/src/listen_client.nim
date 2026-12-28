## Attach to a running arbiter and print every notification it sends.
##
##     nim c --hints:off --warnings:off listen_client.nim
##     ./listen_client 7717 [seconds]
##
## Used to prove the shipped `mailer` binary delivers to a real client over the
## network rather than only in-process.

import std/[json, os, strutils, times]

import conf
import wire_proto
import wire/node


proc main(): int =
    let args = commandLineParams()
    if args.len < 1:
        echo "usage: listen_client <port> [seconds]"
        return 2
    let port = parseInt(args[0])
    let budget = if args.len > 1: parseFloat(args[1]) else: 20.0

    let client = newWireNode(PROTOCOL, "/tmp/varden-listen-client", 0)
    discard client.start()

    var got: seq[JsonNode] = @[]
    client.on(MSG_EVENT, proc (msg: WireMessage): bool =
        got.add msg.payload
        echo "notification ", got.len, ": ", msg.payload.pretty()
        true)

    if not client.connect("127.0.0.1", port):
        echo "connect refused"
        client.close()
        return 1

    let deadline = epochTime() + budget
    while epochTime() < deadline:
        sleep(50)
        client.pump()

    echo "received ", got.len, " notification(s)"
    client.close()
    if got.len == 0: 1 else: 0


quit(main())
