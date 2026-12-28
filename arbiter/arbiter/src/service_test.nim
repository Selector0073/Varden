## End-to-end check of the arbiter side: a real socket, a real hello, a real
## command, and a real result.
##
## The command used is ``conf.read`` because it is the one catalog entry that
## reads a file this test controls, so a success here proves the whole path --
## librats delivery, envelope routing, the hello gate, the dispatcher, and the
## result encoding -- without touching systemd or nginx on the build host.
##
##     nim c -r --hints:off --warnings:off service_test.nim
##
## Exit code 0 means every assertion held.

import std/[json, os, strutils, times]

import service
import wire/node
import wire_proto

const
    DATA_DIR = "/tmp/varden-service-test"
    ## conf.nim fixes this with a compile-time define, so a test cannot rename it
    ## through the environment -- write where the module actually reads.
    APP = "varden"


var
    failures = 0
    checks = 0


proc waitTick(client, arbiter: WireNode) =
    ## One turn of the main loop: give librats a moment, then drain what its
    ## reactor threads queued -- on BOTH nodes. Nothing is delivered until `pump`
    ## runs, and each node only drains its own events, so pumping just the client
    ## leaves the arbiter stone deaf.
    sleep(25)
    arbiter.pump()
    client.pump()


proc check(what: string, condition: bool) =
    inc checks
    if condition:
        echo "  ok   ", what
    else:
        echo "  FAIL ", what
        inc failures


proc configPathForTest(): string =
    getEnv("HOME") / ".config" / APP / "config.toml"


proc home_for_test(): string =
    ## ``conf`` reads ``$HOME/.config/varden/config.toml``; point HOME at a
    ## scratch directory so the test never touches the real config.
    result = DATA_DIR / "home"
    createDir(result / ".config" / APP)


proc main(): int =
    removeDir(DATA_DIR)
    let home = home_for_test()
    putEnv("HOME", home)

    # The config file conf.read() will return.
    let configPath = home / ".config" / APP / "config.toml"
    writeFile(configPath, "interval_min=5\nport=7717\n")

    # ── Arbiter ──────────────────────────────────────────────────────────────
    let arbiterNode = newWireNode(PROTOCOL, DATA_DIR / "arbiter", 0)
    let arbiter = newArbiterService(arbiterNode)
    arbiter.attach()                       # handlers before start, by contract
    let port = arbiterNode.start()
    check("arbiter bound a port", port > 0)

    # ── Client ───────────────────────────────────────────────────────────────
    let client = newWireNode(PROTOCOL, DATA_DIR / "client", 0)
    discard client.start()
    check("client dialled the arbiter", client.connect("127.0.0.1", port))

    var deadline = epochTime() + 10.0
    while epochTime() < deadline and client.peerCount() == 0:
        waitTick(client, arbiterNode)
    check("client sees one peer", client.peerCount() == 1)
    if client.peerCount() == 0:
        echo "no connection; aborting"
        client.close()
        arbiterNode.close()
        return 1

    # ── Results come back asynchronously ─────────────────────────────────────
    var
        gotWelcome = false
        gotResult = false
        welcome: JsonNode = nil
        resultBody: JsonNode = nil
        refusal = ""

    client.on(MSG_RESPONSE, proc (msg: WireMessage): bool =
        # A welcome also carries "ok", so discriminate on "welcome" first and use
        # the presence of "id" for results; otherwise the hello reply is filed as
        # the answer to a request. `hasKey` is the safe test: indexing a missing
        # key yields nil, and calling getBool on that segfaults.
        if msg.payload.hasKey("welcome") and msg.payload{"welcome"}.getBool:
            gotWelcome = true
            welcome = msg.payload
        elif msg.payload.hasKey("id"):
            gotResult = true
            resultBody = msg.payload
        else:
            refusal = msg.payload{"error"}.getStr
        true)

    # ── A request before hello must be refused, not run ──────────────────────
    let earlyId = "early-1"
    var earlySent = newJObject()
    earlySent["id"] = %earlyId
    earlySent["command"] = %"conf.read"
    earlySent["params"] = %*{"param": "interval_min"}
    discard client.send(client.peerIds()[0], MSG_REQUEST, earlySent)

    deadline = epochTime() + 5.0
    while epochTime() < deadline and not gotResult:
        waitTick(client, arbiterNode)
    check("request before hello is answered", gotResult)
    check("request before hello is refused",
          gotResult and not resultBody{"ok"}.getBool)
    check("refusal names the hello message",
          gotResult and resultBody{"error"}.getStr.contains(MSG_HELLO))

    # ── Hello, then the same request must run ────────────────────────────────
    gotResult = false
    resultBody = nil
    var hello = newJObject()
    hello["name"] = %"service-test"
    hello["version"] = %"0.0.1"
    discard client.send(client.peerIds()[0], MSG_HELLO, hello)

    deadline = epochTime() + 5.0
    while epochTime() < deadline and not gotWelcome:
        waitTick(client, arbiterNode)
    check("hello is accepted", gotWelcome)
    check("welcome lists the catalog",
          gotWelcome and welcome{"commands"}.kind == JArray and
          welcome{"commands"}.len > 20)

    let reqId = "req-1"
    var request = newJObject()
    request["id"] = %reqId
    request["command"] = %"conf.read"
    request["params"] = %*{"param": "interval_min"}
    discard client.send(client.peerIds()[0], MSG_REQUEST, request)

    deadline = epochTime() + 5.0
    while epochTime() < deadline and not gotResult:
        waitTick(client, arbiterNode)
    check("command is answered", gotResult)
    check("command succeeded", gotResult and resultBody{"ok"}.getBool)
    if gotResult and not resultBody{"ok"}.getBool:
        echo "    (error was: ", resultBody{"error"}.getStr, ")"
        echo "    (HOME=", getEnv("HOME"), " config=", configPathForTest(), ")"
    check("result is correlated by id",
          gotResult and resultBody{"id"}.getStr == reqId)
    check("result carries the file's value",
          gotResult and resultBody{"result"}{"content"}.getStr.strip == "5")

    # ── An unknown command is a failure, not a crash ─────────────────────────
    gotResult = false
    resultBody = nil
    var bogus = newJObject()
    bogus["id"] = %"req-bogus"
    bogus["command"] = %"nginx.definitely_not_a_command"
    bogus["params"] = %*{}
    discard client.send(client.peerIds()[0], MSG_REQUEST, bogus)

    deadline = epochTime() + 5.0
    while epochTime() < deadline and not gotResult:
        waitTick(client, arbiterNode)
    check("unknown command is answered", gotResult)
    check("unknown command is reported as a failure",
          gotResult and not resultBody{"ok"}.getBool and
          resultBody{"error"}.getStr.contains("unknown command"))

    # ── A command with bad params is refused before it runs ──────────────────
    gotResult = false
    resultBody = nil
    var badParams = newJObject()
    badParams["id"] = %"req-badparams"
    badParams["command"] = %"systemd.status"
    badParams["params"] = %*{"name": "../etc/passwd"}
    discard client.send(client.peerIds()[0], MSG_REQUEST, badParams)

    deadline = epochTime() + 5.0
    while epochTime() < deadline and not gotResult:
        waitTick(client, arbiterNode)
    check("unsafe name is rejected", gotResult and not resultBody{"ok"}.getBool)
    check("rejection explains the name",
          gotResult and resultBody{"error"}.getStr.contains("not a valid name"))

    # ── Missing params are reported clearly ─────────────────────────────────
    gotResult = false
    resultBody = nil
    var missing = newJObject()
    missing["id"] = %"req-missing"
    missing["command"] = %"systemd.status"
    missing["params"] = %*{}
    discard client.send(client.peerIds()[0], MSG_REQUEST, missing)

    deadline = epochTime() + 5.0
    while epochTime() < deadline and not gotResult:
        waitTick(client, arbiterNode)
    check("missing param is rejected", gotResult and not resultBody{"ok"}.getBool)
    check("missing param is named",
          gotResult and resultBody{"error"}.getStr.contains("'name'"))

    check("arbiter counted requests", arbiter.stats().received >= 4)
    check("arbiter counted failures", arbiter.stats().failed >= 3)

    client.close()
    arbiterNode.close()

    echo ""
    if failures == 0:
        echo "OK: ", checks, " checks passed"
        return 0
    echo "FAILED: ", failures, " of ", checks, " checks"
    1


quit(main())
