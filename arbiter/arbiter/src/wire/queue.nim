## What arrives from librats, parked until the main thread can handle it.
##
## librats delivers on its own reactor threads. Nim's ORC collector is not
## thread-safe, so a callback that allocates refcounted objects -- `$cstring`,
## `parseJson`, appending to a `seq[string]` -- races the main thread's collector
## and corrupts the cycle-root table. That corruption surfaces much later, as a
## segfault inside `unregisterCycle` during teardown, which is why it looked like
## an exit-handler bug for so long.
##
## So the callbacks here touch no Nim heap. They `malloc` a POD node holding the
## raw bytes and push it onto a lock-free stack with one CAS. Keeping the bytes in
## C memory is what makes that safe: the buffer never participates in ORC. The
## main thread drains the stack in `poll()` and does every allocation there.
##
## The queue is a module-level global because the callbacks are `cdecl` and get
## only a `user` pointer -- one node per process is all Varden ever runs.

import std/[atomics, locks]

import ffi
import ../wire_proto


const
    EVENT_PEER* = 0
    EVENT_GONE* = 1
    EVENT_DIAL* = 2
    EVENT_JSON* = 3


type
    PendingObj {.pure, final.} = object
        next: ptr PendingObj
        kind: int
        code: int
        ## Which node this event belongs to: the callbacks queue for the whole
        ## process, but two nodes in one process must not steal each other's
        ## traffic, so the owner is recorded here and checked at drain time.
        id: int
        ## Raw payload. `payload` is only set for EVENT_JSON.
        peer: cstring
        payload: cstring

    Pending* = ptr PendingObj


# ── The lock-free stack ──────────────────────────────────────────────────────

var inbox: Atomic[pointer]


proc push(item: Pending) {.inline.} =
    ## Called from the reactor threads: one CAS, no allocation.
    var head = inbox.load(moAcquire)
    var expected: pointer
    while true:
        item.next = cast[ptr PendingObj](head)
        expected = head
        if inbox.compareExchange(expected, cast[pointer](item), moRelease):
            break
        head = expected


proc takeAll(): Pending =
    ## Called from the main thread. Takes the whole stack at once and reverses it,
    ## so events come out in the order they were pushed.
    var
        head = inbox.load(moAcquire)
        expected: pointer
    while true:
        expected = head
        if inbox.compareExchange(expected, nil, moAcquireRelease):
            break
        head = expected

    var
        item = cast[Pending](head)
        ordered: Pending = nil
    while item != nil:
        let nxt = cast[Pending](item.next)
        item.next = cast[ptr PendingObj](ordered)
        ordered = item
        item = nxt
    ordered


proc dupe(s: cstring): cstring =
    ## Copy out of librats' buffer before returning from a callback: the pointer
    ## it hands us dies with the call.
    if s.isNil:
        return nil
    let n = csize_t(s.len)
    result = cast[cstring](alloc0(n + 1))
    if n > 0:
        copyMem(result, s, n)


proc post(kind: int, peer: cstring, payload: cstring = nil, code = 0,
          owner = 0) =
    ## Copy, then queue. Never touches the Nim heap.
    let item = cast[Pending](alloc0(sizeof(PendingObj)))
    item.kind = kind
    item.code = code
    item.id = owner
    item.peer = dupe(peer)
    if payload != nil:
        item.payload = dupe(payload)
    push(item)


proc freeItem(item: Pending) =
    if item.isNil:
        return
    if item.peer != nil:
        dealloc(cast[pointer](item.peer))
    if item.payload != nil:
        dealloc(cast[pointer](item.payload))
    dealloc(cast[pointer](item))


# ── The librats-facing callbacks (reactor threads) ───────────────────────────

# `user` is the owning node's id, encoded as a pointer by `install`. Decoding it
# costs nothing and dereferences nothing, so it stays safe on a foreign thread.
proc ownerOf(user: pointer): int {.inline.} = cast[int](user)


proc onPeerCb(user: pointer, peer_id: cstring) {.cdecl.} =
    if peer_id.isNil:
        return
    post(EVENT_PEER, peer_id, owner = ownerOf(user))


proc onGoneCb(user: pointer, peer_id: cstring, reason: cint) {.cdecl.} =
    if peer_id.isNil:
        return
    post(EVENT_GONE, peer_id, code = int(reason), owner = ownerOf(user))


proc onDialCb(user: pointer, address: cstring) {.cdecl.} =
    if address.isNil:
        return
    post(EVENT_DIAL, address, owner = ownerOf(user))


proc onJsonCb(user: pointer, peer_id: cstring, raw: cstring) {.cdecl.} =
    if peer_id.isNil or raw.isNil:
        return
    post(EVENT_JSON, peer_id, raw, owner = ownerOf(user))


var
    lastNodeId = 0
    nodeIdLock: Lock

# Distinct per-node ids are handed out once per `newWireNode`, at setup time on the
# main thread, so a plain guarded counter is enough; it is never read on a reactor
# thread except through the `user` pointer already encoded there.
proc nextNodeId*(): int =
    # The lock is zero-initialised, which `initLock` makes explicit and safe to
    # rely on regardless of the platform's default.
    once:
        initLock nodeIdLock
    withLock nodeIdLock:
        inc lastNodeId
        result = lastNodeId


proc install*(handle: RatsT, owner = 0) =
    ## Arm every callback. Must run before `rats_start`: librats resolves its
    ## callback slots at start, and a peer that connects in the gap would be lost.
    ## ``owner`` identifies this node so its events are not handed to another
    ## node's drainer.
    let user = cast[pointer](owner)
    discard ratsOnJson(handle, MSG_CHANNEL.cstring, onJsonCb, user)
    discard ratsOnPeerConnected(handle, onPeerCb, user)
    discard ratsOnPeerDisconnected(handle, onGoneCb, user)
    discard ratsOnDialFailed(handle, onDialCb, user)


# ── The main-thread half ─────────────────────────────────────────────────────

type
    EventHandlers* = object
        ## Installed once, before any drain. Every one runs on the main thread.
        onPeer*: proc(peer: string)
        onGone*: proc(peer: string, reason: int)
        onDial*: proc(address: string)
        onJson*: proc(sender: string, raw: string)
        onWarn*: proc(msg: string)

    Drainer* = object
        handlers: EventHandlers
        ## This drainer's node. Events tagged for a different node are re-queued,
        ## never delivered here.
        owner: int
        live*: bool


proc newDrainer*(handlers: EventHandlers, owner: int): Drainer =
    result.handlers = handlers
    result.owner = owner
    result.live = true


proc poll*(d: var Drainer, maxEvents = 0) =
    ## Drain what is queued, then return. Called from the main thread's loop; every
    ## Nim allocation for a message happens here. ``maxEvents = 0`` means "no
    ## limit" -- the bound exists so a flood cannot starve the caller's own work.
    var
        item = takeAll()
        seen = 0
        foreign: Pending = nil
    while item != nil:
        if maxEvents > 0 and seen >= maxEvents:
            # Put the rest back untouched.
            push(item)
            break
        let nxt = cast[Pending](item.next)
        if item.id != d.owner:
            # Belongs to another node in this process. Hold it aside and re-queue
            # it afterwards so that node's drainer still sees it.
            item.next = cast[ptr PendingObj](foreign)
            foreign = item
            item = nxt
            continue
        inc seen
        let
            peer = if item.peer == nil: "" else: $item.peer
            payload = if item.payload == nil: "" else: $item.payload
            code = item.code
            kind = item.kind
        freeItem(item)
        case kind
        of EVENT_PEER:
            if d.handlers.onPeer != nil:
                d.handlers.onPeer(peer)
        of EVENT_GONE:
            if d.handlers.onGone != nil:
                d.handlers.onGone(peer, code)
        of EVENT_DIAL:
            if d.handlers.onDial != nil:
                d.handlers.onDial(peer)
        of EVENT_JSON:
            if d.handlers.onJson != nil:
                d.handlers.onJson(peer, payload)
        else:
            if d.handlers.onWarn != nil:
                d.handlers.onWarn("unknown event " & $kind)
        item = nxt

    # Return the other nodes' events to the shared inbox.
    while foreign != nil:
        let nxt = cast[Pending](foreign.next)
        push(foreign)
        foreign = nxt


proc pending*(): int =
    ## How many events are waiting. For tests and for a shutdown that wants to
    ## prove it is not dropping anything.
    var
        n = 0
        item = takeAll()
    while item != nil:
        let nxt = cast[Pending](item.next)
        freeItem(item)
        inc n
        item = nxt
    n
