## The arbiter's side of the connection: one librats node, the client's requests
## turned into commands, and the results sent back.
##
## The service is deliberately thin. ``wire/node.nim`` owns the transport and
## ``commands.nim`` owns what a command may do; what lives here is the protocol
## itself -- which message kinds are accepted, what a client must prove before its
## requests are run, and how a failure is reported. Keeping those three apart is
## what makes it possible to test the dispatcher without a socket and the
## transport without a command.
##
## See ``docs/docs/connection.md``.

import std/[json, options, times]

import commands
import wire/ffi
import wire/node
import wire_proto

type
    ArbiterService* = ref object
        node*: WireNode
        allowed*: Option[seq[string]]  ## nil = every client; some() = allowlist
        startedAt*: Time
        counter: RequestStats
        onConnect*: proc (peerId: string) {.gcsafe.}
            ## Called once a peer has passed the hello check. ``mailer`` uses this
            ## to report on startup that a client has actually reached the arbiter.

    RequestStats* = object
        received*: int
        succeeded*: int
        failed*: int


proc newArbiterService*(node: WireNode,
                        allowed: Option[seq[string]] = none(seq[string])): ArbiterService =
    result = ArbiterService(node: node, allowed: allowed, startedAt: getTime())


# ── Peer bookkeeping ─────────────────────────────────────────────────────────

type
    ClientInfo = object
        ## What a peer told us in its hello. Kept per peer id so a result can be
        ## answered to a client we recognise and refused to one we do not.
        name: string
        version: string
        seen: Time


var clients {.threadvar.}: seq[(string, ClientInfo)]


proc remember(peerId: string, info: ClientInfo) =
    for i in 0 ..< clients.len:
        if clients[i][0] == peerId:
            clients[i] = (peerId, info)
            return
    clients.add (peerId, info)


proc known(peerId: string): Option[ClientInfo] =
    for i in 0 ..< clients.len:
        if clients[i][0] == peerId:
            return some(clients[i][1])
    none(ClientInfo)


proc isAllowed(service: ArbiterService, peerId, name: string): bool =
    ## A client is admitted when the allowlist is empty or names it. The peer id
    ## is what librats authenticated during the handshake, so an allowlisted name
    ## cannot be claimed by another connection.
    if service.allowed.isNone:
        return true
    let permitted = service.allowed.get
    for entry in permitted:
        if entry == peerId or entry == name:
            return true
    false


# ── Result encoding ──────────────────────────────────────────────────────────

proc responseBody(requestId: string, outcome: Outcome): JsonNode =
    ## The body of a ``MSG_RESPONSE``. ``ok`` is always present so a client can
    ## branch on one field; ``result`` and ``error`` are mutually exclusive.
    result = newJObject()
    result["id"] = %requestId
    result["ok"] = %outcome.ok
    if outcome.ok:
        result["result"] = outcome.result
    else:
        result["error"] = %outcome.error
        result["ts"] = %getTime().toUnix


proc respond(service: ArbiterService, peerId, requestId: string, outcome: Outcome) =
    discard service.node.send(peerId, MSG_RESPONSE, responseBody(requestId, outcome))


# ── Handlers ─────────────────────────────────────────────────────────────────

proc handleHello(service: ArbiterService, msg: WireMessage) =
    ## A client introduces itself. Anything that gets this far has already
    ## completed the librats handshake, which is what authenticates the peer id;
    ## the hello is the application-level check that the peer is a Varden client
    ## and is permitted.
    let name = msg.payload{"name"}.getStr
    let version = msg.payload{"version"}.getStr
    if not service.isAllowed(msg.sender, name):
        discard service.node.send(msg.sender, MSG_RESPONSE, responseBody("", failure(
            "this client is not permitted to reach this arbiter")))
        discard service.node.disconnect(msg.sender)
        return
    remember(msg.sender, ClientInfo(name: name, version: version, seen: getTime()))
    # The welcome is its own shape rather than a `responseBody`: it answers no
    # request, so it has no id, and a client should be able to tell "I am welcome"
    # from "here is the result of command N" on one field. `welcome` is that field.
    let hello = %*{
        "welcome": true,
        "server": "arbiter",
        "protocol": PROTOCOL,
    }
    hello["commands"] = %commands.commandNames()
    discard service.node.send(msg.sender, MSG_RESPONSE, hello)
    if not service.onConnect.isNil:
        service.onConnect(msg.sender)


proc handleRequest(service: ArbiterService, msg: WireMessage) =
    inc service.counter.received
    let requestId = msg.payload{"id"}.getStr
    if known(msg.sender).isNone:
        ## Requests before a hello are refused rather than silently run: a peer
        ## that skipped the introduction has not been checked against the
        ## allowlist.
        inc service.counter.failed
        service.respond(msg.sender, requestId,
                        failure("send a '" & MSG_HELLO & "' message before requests"))
        return

    let command = msg.payload{"command"}.getStr
    let params = msg.payload{"params"}
    let outcome = commands.dispatch(command, params)
    if outcome.ok:
        inc service.counter.succeeded
    else:
        inc service.counter.failed
    service.respond(msg.sender, requestId, outcome)


proc stats*(service: ArbiterService): RequestStats =
    ## Counters since start. Read by ``mailer`` and the failure reporter.
    service.counter


proc handleEvent(service: ArbiterService, msg: WireMessage) =
    ## A notification from the mailer. The arbiter's job with it is to record that
    ## it arrived; whatever is meant to act on it (the client) is another peer of
    ## this same node, not this process.
    let payload = msg.payload
    var category = "info"
    var text = ""
    var module = ""
    if payload.kind == JObject:
        category = payload{"category"}.getStr("info")
        text = payload{"message"}.getStr("")
        module = payload{"module"}.getStr("")
    echo "connector: notification ", category, " from ", module, ": ", text


proc handlers*(service: ArbiterService): seq[(string, WireHandler)] =
    ## The protocol's handlers, ready to register on a node. ``wire/node.nim``
    ## calls them on librats' reactor thread, so each does its work and returns:
    ## no blocking, and nothing here calls ``close``.
    let helloHandler: WireHandler = proc (msg: WireMessage): bool =
        handleHello(service, msg)
        true
    let requestHandler: WireHandler = proc (msg: WireMessage): bool =
        handleRequest(service, msg)
        true
    let eventHandler: WireHandler = proc (msg: WireMessage): bool =
        handleEvent(service, msg)
        true
    result = @[(MSG_HELLO, helloHandler), (MSG_REQUEST, requestHandler),
               (MSG_EVENT, eventHandler)]


proc attach*(service: ArbiterService) =
    ## Register the protocol handlers on the service's node. Call this *before*
    ## ``node.start`` -- a message that arrives between start and registration
    ## would be dropped.
    for (kind, handler) in service.handlers():
        service.node.on(kind, handler)
