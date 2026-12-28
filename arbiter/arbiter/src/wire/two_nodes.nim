## Two nodes on this host, one dialling the other, exchanging JSON both ways.
##
## This is the transport-only test: it proves the binding can start a node, accept
## a peer, deliver a typed JSON message and reply, before any arbiter logic sits on
## top. Run it with ``make -C arbiter test-wire`` or:
##
##     nim c -r --hints:off arbiter/arbiter/src/wire/two_nodes.nim

import std/[json, os, times]
import ./node
import ../wire_proto

const
    Type = MSG_EVENT
    DirA = "/tmp/varden-wire-test/a"
    DirB = "/tmp/varden-wire-test/b"


proc main(): int =
    removeDir("/tmp/varden-wire-test")

    let server = newWireNode("varden-test", DirA, 0)
    let port = server.start()
    defer: server.close()

    var gotRequest = false
    var replyPayload: JsonNode

    server.on(Type, proc(msg: WireMessage) =
        gotRequest = true
        let reply = %*{"reply": "pong"}
        discard server.send(msg.sender, Type, reply))

    let client = newWireNode("varden-test", DirB, 0)
    discard client.start()
    defer: client.close()

    var gotReply = false
    client.on(Type, proc(msg: WireMessage) =
        gotReply = true
        replyPayload = msg.payload)

    doAssert client.connect("127.0.0.1", port), "dial refused"

    # Both sides are event driven: wait for the handshake, then for the reply.
    let deadline = epochTime() + 15.0
    while epochTime() < deadline and not gotReply:
        if not gotRequest and client.peerCount() == 1 and server.peerCount() == 1:
            discard client.send(client.peerIds()[0], Type, %*{"hello": "ping", "n": 1})
        # Both nodes deliver only inside `pump`, on this thread.
        sleep(20)
        server.pump()
        client.pump()

    echo "server peers=", server.peerCount(), " client peers=", client.peerCount()
    if gotReply:
        echo "request delivered=", gotRequest, " reply delivered=", gotReply,
             " payload=", $replyPayload
    else:
        echo "request delivered=", gotRequest, " reply delivered=", gotReply

    if not gotRequest:
        echo "FAIL: the request never arrived"
        return 1
    if not gotReply:
        echo "FAIL: the reply never arrived"
        return 1

    echo "OK: JSON round trip over librats"
    0


quit(main())
