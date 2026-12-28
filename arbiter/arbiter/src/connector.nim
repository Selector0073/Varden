## The arbiter's long-running process: it accepts the client's connection and
## runs the commands it asks for.
##
## ``connector.service`` starts this with no arguments and ``Restart=always``, so
## it must stay in the foreground and exit cleanly on SIGTERM. Everything it
## serves is declared in ``commands.nim``; the transport is ``wire/node.nim`` and
## the protocol is ``service.nim``. What lives here is only process lifecycle --
## where the keypair goes, which port to bind, when to stop.
##
#* list of functions that the client should have access to
#
#   arbiter_updater   is_need_update, update
#   common            get_processes, add_process, remove_process
#   conf              add_conf, read_conf, update_conf
#   systemd           create/read/update/delete_systemd, run_systemctl,
#                     reload/reenable/restart/disable/enable_systemd,
#                     view_logs_systemd, view_status_systemd
#   nginx             create/read/update/delete_nginx, test/reload/restart/
#                     start/stop_nginx, enable_site, disable_site,
#                     is_site_enabled, view_logs, view_status
#   metric            get_data
#
# ``commands.nim`` is the executable form of that list: it maps each name to its
# call, validates the arguments, and turns the result into JSON.

import std/[json, options, os, posix, strutils, times]

import commands
import service
import wire/node
import wire_proto

## Keypair location. The unit runs as root with WorkingDirectory=/root, so this
## resolves under /root/.config/varden. ``CONFIG_DIR`` is a ``let`` (it reads the
## environment), which is why this is one too.
let DATA_DIR* = CONFIG_DIR / "rats"


proc log(msg: string) =
    ## One line per event to stdout, which systemd collects into the journal.
    echo now().format("yyyy-MM-dd HH:mm:ss"), " connector: ", msg
    flushFile(stdout)


var running = true


proc onTerminate(sig: cint) {.noconv.} =
    ## SIGTERM from systemd (or a rebuild) lands here. The node is stopped from
    ## the main loop rather than from the signal handler -- ``rats_stop`` joins
    ## librats' reactor threads, which is not signal-handler work.
    log("signal " & $int(sig) & " received, shutting down")
    running = false


proc main(): int =


    var node: WireNode = nil
    try:
        node = newWireNode(PROTOCOL, DATA_DIR, arbiter_port())
    except CatchableError as e:
        log("cannot create the network node: " & e.msg)
        return 1

    let arbiter = newArbiterService(node)
    arbiter.onConnect = proc (peerId: string) {.gcsafe.} =
        log("client " & peerId & " connected")

    # Handlers before start: a client that connects in the gap would otherwise
    # have its first message dropped.
    arbiter.attach()

    var bound: int
    try:
        bound = node.start()
    except CatchableError as e:
        log("cannot start the network node: " & e.msg)
        node.close()
        return 1
    if bound <= 0:
        log("the network node did not bind a port")
        node.close()
        return 1

    log("listening on port " & $bound & " (" & PROTOCOL & ")")
    log("keypair in " & DATA_DIR)
    log($commands.commandNames().len & " commands available")

    discard signal(SIGTERM, onTerminate)
    discard signal(SIGINT, onTerminate)

    # librats accepts on its own reactor threads but only *queues* there; the
    # actual work happens in `pump`, on this thread, because Nim's collector is
    # not thread-safe. So this loop is the event loop, not just a keep-alive.
    while running:
        node.pump()
        sleep(20)

    log("stopping")
    node.close()
    log("stopped")
    0


quit(main())
