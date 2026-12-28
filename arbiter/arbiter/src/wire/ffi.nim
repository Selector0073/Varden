## Nim bindings for the C ABI of the bundled librats (``librats/include/librats/
## bindings/rats.h``), the peer network the client and the arbiter talk over.
##
## Every type here mirrors the C one field for field, so a ``RatsConfig`` can be
## handed to ``rats_create`` without any translation. A zero-initialised config
## is the library default, exactly as in C.
##
## ``nodecl`` throughout: the C prototypes come from the header itself, so Nim
## only has to know the spelling. The procs are exported under the C names the
## header uses (``ratsStart`` is ``rats_start`` on the wire) to keep a stack
## trace readable.
##
## The library is a C++ static archive, shipped in ``librats/`` and copied next to
## each binary (see the ``Makefile``). Callbacks run on a librats reactor thread:
## keep them short and do not call ``ratsStop``/``ratsDestroy`` from inside one.

{.compile: "rats_shim.cpp".}

import std/strutils


const
    ## Library flags the prebuilt archive in ``librats/`` was built with.
    LIBRATS_RATS_BITTORRENT* = true

    ## The ABI the archive reports; ``ratsAbi()`` must agree at runtime.
    LIBRATS_REQUIRED_ABI* = (3'u32 shl 16) or (0'u32 shl 8) or 8'u32

    ## Transport bits, ``RatsConfig.transports``.
    RATS_TRANSPORT_MASK_TCP* = 0x1'u32
    RATS_TRANSPORT_MASK_UDP* = 0x2'u32

    ## ``transport_fallback_ms`` value that never races the second transport.
    RATS_FALLBACK_NEVER* = 0xFFFF_FFFF'u32


type
    RatsError* {.pure, size: sizeof(cint).} = enum
        ratsOk = 0
        ratsErrInvalidArg = 1
        ratsErrNotStarted = 2
        ratsErrAlreadyStarted = 3
        ratsErrNotEnabled = 4
        ratsErrNoSuchPeer = 5
        ratsErrNotFound = 6
        ratsErrDeclined = 7
        ratsErrBind = 8
        ratsErrInternal = 9

    RatsTransport* {.pure, size: sizeof(cint).} = enum
        ratsTransportUdp = 0
        ratsTransportTcp = 1
        ratsTransportRelay = 2

    RatsLogLevel* {.pure, size: sizeof(cint).} = enum
        ratsLogDebug = 0
        ratsLogInfo = 1
        ratsLogWarn = 2
        ratsLogError = 3

    RatsNode {.incompleteStruct, importc: "struct rats_node", header: "<librats/bindings/rats.h>".} = object

    RatsT* = ptr RatsNode

    RatsConfig* {.importc: "rats_config_t", header: "<librats/bindings/rats.h>".} = object
        protocol*: cstring
        data_dir*: cstring
        security*: cint
        listen_port*: uint16
        bind_address*: cstring
        dial_only*: cint
        max_peers*: csize_t
        transports*: uint32
        preferred_transport*: cint
        transport_fallback_ms*: uint32
        send_queue_limit*: csize_t
        path_sample_ms*: uint32
        congestion_control*: cint
        udp_receive_window*: csize_t
        udp_receive_budget*: csize_t
        disable_udp_offload*: cint
        udp_idle_timeout_ms*: uint32
        reactor_threads*: csize_t
        disable_network_monitor*: cint

    RatsPeerCb* = proc(user: pointer, peer_id: cstring) {.cdecl.}
    RatsDisconnectCb* = proc(user: pointer, peer_id: cstring, reason: cint) {.cdecl.}
    RatsDialFailedCb* = proc(user: pointer, address: cstring) {.cdecl.}
    RatsJsonCb* = proc(user: pointer, peer_id: cstring, json: cstring) {.cdecl.}
    RatsMessageCb* = proc(user: pointer, peer_id: cstring, data: pointer,
                          len: csize_t) {.cdecl.}


{.push cdecl, nodecl.}

proc ratsVersionString*(): cstring {.importc: "rats_version_string".}
proc ratsGitDescribe*(): cstring {.importc: "rats_git_describe".}
proc ratsAbi*(): uint32 {.importc: "rats_abi".}

proc ratsSetLogLevel*(level: RatsLogLevel) {.importc: "rats_set_log_level".}
proc ratsSetLogFile*(path: cstring) {.importc: "rats_set_log_file".}

proc ratsCreate*(config: ptr RatsConfig): RatsT {.importc: "rats_create".}
proc ratsDestroy*(node: RatsT) {.importc: "rats_destroy".}
proc ratsStart*(node: RatsT): RatsError {.importc: "rats_start".}
proc ratsStop*(node: RatsT) {.importc: "rats_stop".}
proc ratsErrorStr*(err: RatsError): cstring {.
    importc: "rats_error_str", header: "<librats/bindings/rats.h>".}

proc ratsLocalId*(node: RatsT): cstring {.importc: "rats_local_id".}
proc ratsListenPort*(node: RatsT): uint16 {.importc: "rats_listen_port".}
proc ratsTransports*(node: RatsT): uint32 {.importc: "rats_transports".}
proc ratsPeerCount*(node: RatsT): csize_t {.importc: "rats_peer_count".}
proc ratsPeerIds*(node: RatsT, count: ptr csize_t): cstringArray {.importc: "rats_peer_ids".}
proc ratsStringsFree*(strings: cstringArray, count: csize_t) {.importc: "rats_strings_free".}

proc ratsConnect*(node: RatsT, host: cstring, port: uint16): RatsError {.importc: "rats_connect".}
proc ratsDisconnect*(node: RatsT, peer_id: cstring): RatsError {.importc: "rats_disconnect".}

proc ratsOnPeerConnected*(node: RatsT, cb: RatsPeerCb, user: pointer): RatsError {.
    importc: "varden_rats_on_peer_connected", header: "librats_shim.h".}
proc ratsOnPeerDisconnected*(node: RatsT, cb: RatsDisconnectCb, user: pointer): RatsError {.
    importc: "varden_rats_on_peer_disconnected", header: "librats_shim.h".}
proc ratsOnDialFailed*(node: RatsT, cb: RatsDialFailedCb, user: pointer): RatsError {.importc: "varden_rats_on_dial_failed", header: "librats_shim.h".}

proc ratsEnableJson*(node: RatsT): RatsError {.importc: "rats_enable_json".}
proc ratsOnJson*(node: RatsT, kind: cstring, cb: RatsJsonCb, user: pointer): RatsError {.
    importc: "varden_rats_on_json", header: "librats_shim.h".}
proc ratsSendJson*(node: RatsT, peer_id: cstring, kind: cstring, json: cstring): RatsError {.importc: "rats_send_json".}
proc ratsBroadcastJson*(node: RatsT, kind: cstring, json: cstring): RatsError {.importc: "rats_broadcast_json".}

# Plain channel messaging. The JSON layer above is built on this, and it is the
# fallback when a peer is on an older build.
proc ratsOn*(node: RatsT, channel: cstring, cb: RatsMessageCb, user: pointer): RatsError {.
    importc: "varden_rats_on", header: "librats_shim.h".}
proc ratsSend*(node: RatsT, peer_id: cstring, channel: cstring, data: pointer,
               len: csize_t, lifetime_ms: uint32): RatsError {.importc: "rats_send".}

proc ratsEnableReconnect*(node: RatsT): RatsError {.importc: "rats_enable_reconnect".}
proc ratsAddReconnect*(node: RatsT, host: cstring, port: uint16): RatsError {.importc: "rats_add_reconnect".}

{.pop.}

## ``rats_enable_reconnect_lost()``, imported through the C shim in
## ``rats_shim.cpp``: rats.h gives it a default argument that a C call cannot
## leave out, so the shim always passes both. Needs ``LIBRATS_RATS_BITTORRENT``
## to match the archive it links against.
proc ratsEnableReconnectLost*(node: RatsT, lost_for_ms: uint32): RatsError {.
    importc: "varden_rats_enable_reconnect_lost", header: "librats_shim.h".}


## The name behind an error code, e.g. ``"RATS_ERR_BIND"``.
proc ratsErrName*(err: RatsError): string =
    $ratsErrorStr(err)


## The transports a running node actually has, e.g. ``"udp+tcp"``.
proc ratsTransportNames*(mask: uint32): string =
    var names: seq[string]
    if (mask and RATS_TRANSPORT_MASK_UDP) != 0:
        names.add "udp"
    if (mask and RATS_TRANSPORT_MASK_TCP) != 0:
        names.add "tcp"
    if names.len == 0:
        return "none"
    names.join("+")


static:
    doAssert sizeof(RatsError) == sizeof(cint)
    doAssert sizeof(RatsConfig.listen_port) == 2
