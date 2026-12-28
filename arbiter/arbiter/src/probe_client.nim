## Drive whatever arbiter is already listening: connect, introduce, run one
## command, print the result.
##
##     nim c -r --hints:off --warnings:off probe_client.nim <port> [command]
##
## Unlike ``service_test.nim`` this starts nothing -- it is the manual check that a
## *released* ``connector`` binary answers on a port, so the release path is
## exercised rather than a locally linked test double.

import std/[json, os, strutils, times]

import wire/node
import wire_proto

proc log(msg: string) =
    echo msg
    flushFile(stdout)


proc waitTick(node: WireNode) =
    ## Sleep briefly, then deliver whatever librats queued. Delivery happens only
    ## inside `pump`, on this thread, so every wait goes through here.
    sleep(25)
    node.pump()


proc run(): int =
    ## The whole probe. ``main`` is a thin wrapper so that every ref this body
    ## creates -- the node, its handler closures, the JSON answer -- is released
    ## at *this* frame's exit, while the runtime is still fully alive. Letting
    ## them unwind from ``main`` instead walks them after the ORC cycle-root
    ## table is torn down and segfaults in ``unregisterCycle``.
    if paramCount() < 1:
        log "usage: probe_client <port> [command]"
        return 2
    let port = parseInt(paramStr(1))
    let command = if paramCount() >= 2: paramStr(2) else: "conf.read"

    let dataDir = "/tmp/varden-probe-" & $getCurrentProcessId()
    block:
        let client = newWireNode(PROTOCOL, dataDir, 0)
        discard client.start()
        if not client.connect("127.0.0.1", port):
            log "FAIL: could not dial 127.0.0.1:" & $port
            client.close()
            return 1

        var deadline = epochTime() + 10.0
        while epochTime() < deadline and client.peerCount() == 0:
            waitTick(client)
        if client.peerCount() == 0:
            log "FAIL: no peer after dialling port " & $port
            client.close()
            return 1
        log "connected to port " & $port

        var
            welcomed = false
            done = false
            answer: JsonNode = nil
            catalog = 0

        client.on(MSG_RESPONSE, proc (msg: WireMessage): bool =
            if msg.payload.hasKey("welcome"):
                welcomed = true
                catalog = msg.payload{"commands"}.len
            elif msg.payload.hasKey("id"):
                done = true
                answer = msg.payload
            true)

        let peer = client.peerIds()[0]
        discard client.send(peer, MSG_HELLO, %*{"name": "probe", "version": "0.0.1"})

        deadline = epochTime() + 10.0
        while epochTime() < deadline and not welcomed:
            waitTick(client)
        if not welcomed:
            log "FAIL: no welcome -- the server did not accept the hello"
            client.close()
            return 1
        log "welcomed; server advertises " & $catalog & " commands"

        let reqId = "probe-" & $getTime().toUnix
        discard client.send(peer, MSG_REQUEST,
                            %*{"id": reqId, "command": command, "params": %*{}})

        deadline = epochTime() + 10.0
        while epochTime() < deadline and not done:
            waitTick(client)
        client.close()

        if not done:
            log "FAIL: no answer to " & command
            return 1
        log command & " -> " & answer.pretty()
        if not answer{"ok"}.getBool:
            log "FAILED: " & answer{"error"}.getStr
            return 1
    log "OK"
    0


# Deliberately no `quit(main())`: `quit` unwinds without running the frames'
# epilogues, which is what detonates the cycle collector. Returning from `main`
# and letting the C runtime exit is the path that works.
when isMainModule:
    if run() != 0:
        quit(1)

