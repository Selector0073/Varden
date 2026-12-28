## The librats node the arbiter processes talk over: start it, and route the JSON
## messages librats delivers to handlers registered per message type.
##
## See ``wire_proto.nim`` for the protocol and ``docs/docs/connection.md`` for the
## messages themselves.
##
## Threading: librats runs its reactors on its own threads, so every callback here
## arrives off the thread that created the node. That has two consequences worth
## keeping in mind when editing this file:
##
##   * the C entry point must not allocate on the Nim heap. Nim's default
##     allocator keeps per-thread state that nothing has initialised on a foreign
##     thread, and the first allocation there crashes. Anything that allocates --
##     ``$cstring``, ``parseJson``, building a message -- happens inside a
##     ``{.thread.}`` section, so the allocation runs on a thread the allocator
##     knows about. The builds also set ``-d:useMalloc`` so the allocator is the C
##     one everywhere.
##   * handlers run on the reactor thread. Keep them short, and do not call
##     ``close`` from inside one: librats waits for its reactors to stop there.

import std/[json, os, sequtils, tables]
import ./ffi
import ./queue
import ../wire_proto

type
    ## One librats JSON message as it arrives: ``sender`` is the peer id of the
    ## sender, authenticated by the transport, and ``payload`` is the ``body`` of
    ## the envelope.
    WireMessage* = object
        sender*: string
        kind*: string
        payload*: JsonNode

    ## Takes a message and reports whether it handled it.
    WireHandler* = proc(msg: WireMessage): bool

    ## A handler that does not report whether it took the message.
    WireAction* = proc(msg: WireMessage)

    WireNode* = ref object
        handle: RatsT
        handlers*: Table[string, seq[WireHandler]]
        peers*: seq[string]
        nodeId: int
        drainer: queue.Drainer
        ## Called on the main thread when a peer connects.
        onPeer*: proc(peer_id: string)
        ## Called on the main thread when a peer drops; ``reason`` is the number
        ## of the disconnect reason.
        onGone*: proc(peer_id: string, reason: int)
        ## Called on the main thread when an outbound dial fails.
        onDialFailed*: proc(address: string)


# ── Main-thread event handling ───────────────────────────────────────────────
#
# librats delivers on its own reactor threads, and Nim's ORC collector is not
# thread-safe: a callback that builds a Nim string or parses JSON there races the
# main thread's collector and corrupts the cycle-root table. The corruption shows
# up much later as a segfault in `unregisterCycle` at process teardown.
#
# So `wire/queue.nim` does the reactor-thread half in plain C memory, and these
# handlers -- which do allocate -- only ever run from `node.pump()` on the main
# thread.

proc handlePeer(node: WireNode, id: string) =
    if id notin node.peers:
        node.peers.add id
    if not node.onPeer.isNil:
        node.onPeer(id)


proc handleGone(node: WireNode, id: string, reason: int) =
    node.peers.keepItIf(it != id)
    if not node.onGone.isNil:
        node.onGone(id, reason)


proc handleDial(node: WireNode, address: string) =
    if not node.onDialFailed.isNil:
        node.onDialFailed(address)


proc handleJson(node: WireNode, sender, raw: string) =
    ## Unwrap the envelope, then hand it to the handlers registered for its type.
    let envelope = try: parseJson(raw) except CatchableError: return
    if envelope.kind != JObject:
        return
    let kind = envelope{"type"}.getStr
    if kind.len == 0:
        return
    let body = envelope{"body"}
    if body.isNil:
        return
    let msg = WireMessage(sender: sender, kind: kind, payload: body)
    for handler in node.handlers.getOrDefault(kind):
        discard handler(msg)


proc pump*(node: WireNode, maxEvents = 0) =
    ## Deliver everything queued by the reactor threads. Call this from the main
    ## loop -- it is the only place messages, peer events and handler closures are
    ## touched. ``maxEvents = 0`` means "no limit".
    if node.isNil:
        return
    node.drainer.poll(maxEvents)


# ── Lifecycle ────────────────────────────────────────────────────────────────

proc defaultConfig*(protocol, data_dir: string, listen_port: int,
                    dial_only = false): RatsConfig =
    ## A config with every field at its library default except the ones a Varden
    ## node always sets. ``listen_port == 0`` means "any free port".
    result = RatsConfig()
    result.protocol = protocol.cstring
    result.data_dir = data_dir.cstring
    result.security = 0                       # RATS_SECURITY_COMPATIBLE
    result.listen_port = uint16(listen_port)
    result.transports = RATS_TRANSPORT_MASK_UDP or RATS_TRANSPORT_MASK_TCP
    result.preferred_transport = ord(ratsTransportUdp)
    result.transport_fallback_ms = 250
    result.dial_only = (if dial_only: 1 else: 0)


proc newWireNode*(protocol, data_dir: string, listen_port: int): WireNode =
    ## Create a node (not started). ``data_dir`` is where librats keeps its
    ## keypair; it is created when missing.
    createDir(data_dir)
    result = WireNode(handlers: initTable[string, seq[WireHandler]](),
                      peers: @[],
                      nodeId: queue.nextNodeId())
    # The callback half runs on librats' threads and must not see a half-built
    # node, so the drainer is installed before the node is ever handed to C.
    block:
        var node = result
        result.drainer = queue.newDrainer(queue.EventHandlers(
            onPeer: proc(peer: string) = handlePeer(node, peer),
            onGone: proc(peer: string, reason: int) = handleGone(node, peer, reason),
            onDial: proc(address: string) = handleDial(node, address),
            onJson: proc(sender, raw: string) = handleJson(node, sender, raw)),
            node.nodeId)
    var config = defaultConfig(protocol, data_dir, listen_port)
    result.handle = ratsCreate(addr config)
    if result.handle.isNil:
        raise newException(IOError, "librats: rats_create() returned NULL for '" &
            protocol & "'")


proc start*(node: WireNode): int =
    ## Start the node and enable JSON messaging. Returns the bound port.
    ##
    ## JSON mode and the peer callbacks are armed *before* ``rats_start``: librats
    ## refuses ``rats_enable_json`` once the reactor runs, and registering the
    ## callbacks first means no peer or message can slip past unhandled.
    doAssert not node.handle.isNil, "librats: node not created"

    let json_rc = ratsEnableJson(node.handle)
    if json_rc != ratsOk:
        raise newException(IOError, "librats: JSON support unavailable: " &
            json_rc.ratsErrName)

    # `user` is nil throughout: the callbacks queue into the process-wide inbox
    # and never dereference a Nim object on a foreign thread.
    queue.install(node.handle, node.nodeId)

    let rc = ratsStart(node.handle)
    if rc != ratsOk:
        raise newException(IOError, "librats: start failed: " & rc.ratsErrName)

    int(ratsListenPort(node.handle))


proc on*(node: WireNode, kind: string, handler: WireHandler) =
    ## Register ``handler`` for messages of ``kind``. Additive: every handler for
    ## a kind runs, in registration order.
    node.handlers.mgetOrPut(kind, @[]).add handler


proc on*(node: WireNode, kind: string, handler: WireAction) =
    ## Register a handler that does not report whether it took the message.
    node.on(kind, proc(msg: WireMessage): bool = handler(msg); true)


proc close*(node: WireNode) =
    ## Stop the node and free it. Do not call this from a handler: librats waits
    ## for its reactor threads here.
    ##
    ## The handler tables are emptied first. They are `Table[string,
    ## seq[WireHandler]]` -- closures that close over the caller's refs -- and if
    ## they outlive this call the ORC cycle collector walks them during process
    ## teardown, after librats' threads and this node are gone, and crashes in
    ## ``unregisterCycle``. Clearing them here releases the closures while the
    ## process is still coherent.
    if node.isNil or node.handle.isNil:
        return
    node.handlers.clear()
    node.peers.setLen(0)
    node.onPeer = nil
    node.onGone = nil
    node.onDialFailed = nil
    ratsStop(node.handle)
    ratsDestroy(node.handle)
    node.handle = nil


# ── Sending ──────────────────────────────────────────────────────────────────

proc send*(node: WireNode, peer_id, kind: string, body: JsonNode): bool =
    ## Send ``body`` to one peer as message ``kind``.
    ##
    ## Everything travels on the single channel ``MSG_CHANNEL``; ``kind`` lives in
    ## the envelope, not in the channel name. librats registers its JSON handler
    ## per type, so using the type as the channel would mean registering one
    ## handler per message kind up front -- and a peer could not send a type the
    ## receiver never declared. One channel plus a type field keeps the receiver
    ## open to every kind the protocol defines.
    if node.isNil or node.handle.isNil:
        return false
    # Both cstrings must outlive the call: `text` is a Nim string, and librats
    # reads it on its own thread until it has queued the bytes. Letting the
    # compiler pass a temporary here sent garbage -- the peer id came out
    # corrupted and the message looped back to this node.
    let
        text = $envelope(kind, body)
        peer = peer_id
        chan = MSG_CHANNEL
    ratsSendJson(node.handle, peer.cstring, chan.cstring, text.cstring) == ratsOk


proc broadcast*(node: WireNode, kind: string, body: JsonNode): bool =
    ## Send ``body`` to every connected peer as message ``kind``. Same single
    ## channel as ``send``, for the same reason.
    if node.isNil or node.handle.isNil:
        return false
    let
        text = $envelope(kind, body)
        chan = MSG_CHANNEL
    ratsBroadcastJson(node.handle, chan.cstring, text.cstring) == ratsOk


proc localId*(node: WireNode): string =
    if node.isNil or node.handle.isNil:
        return ""
    let id = ratsLocalId(node.handle)
    if id.isNil: "" else: $id


proc disconnect*(node: WireNode, peer_id: string): bool =
    ## Drop an established peer. The gone callback still fires.
    if node.isNil or node.handle.isNil:
        return false
    ratsDisconnect(node.handle, peer_id.cstring) == ratsOk


proc handleOf*(node: WireNode): RatsT =
    ## The raw librats handle, for tests that need the binding directly.
    if node.isNil: nil else: node.handle


proc transports*(node: WireNode): string =
    ## The transports the node actually runs, e.g. ``"udp+tcp"``.
    if node.isNil or node.handle.isNil:
        return "none"
    ratsTransportNames(ratsTransports(node.handle))


proc peerCount*(node: WireNode): int =
    if node.isNil or node.handle.isNil: 0 else: int(ratsPeerCount(node.handle))


proc peerIds*(node: WireNode): seq[string] =
    ## The peers currently connected, as peer ids.
    if node.isNil or node.handle.isNil:
        return @[]
    var count: csize_t = 0
    let list = ratsPeerIds(node.handle, addr count)
    if list.isNil:
        return @[]
    defer: ratsStringsFree(list, count)
    for index in 0 ..< int(count):
        result.add $list[index]


proc connect*(node: WireNode, host: string, port: int): bool =
    ## Dial a peer. Returns false when the address was refused outright; the
    ## connection itself is reported through ``onPeer``.
    if node.isNil or node.handle.isNil:
        return false
    ratsConnect(node.handle, host.cstring, uint16(port)) == ratsOk
