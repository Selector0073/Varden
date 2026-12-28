## The command catalog the client may invoke, and the dispatcher that runs it.
##
## ``connector.nim`` lists the functions the client is allowed to reach; this
## module is the executing side of that list. A request arrives as
##
##     {"type":"rpc","body":{"id":"...","command":"nginx.reload","params":{...}}}
##
## and leaves as
##
##     {"type":"result","body":{"id":"...","ok":true,"result":{...}}}
##
## Every command is a closed entry in ``dispatch``: the client cannot name a proc
## that is not registered here, and each parameter is read from JSON with an
## explicit type, so a malformed request is rejected before any privileged call
## runs. Nothing takes a shell string -- arguments reach systemd/nginx as argv or
## as validated names (``common.has_forbidden_chars``) -- because the arbiter runs
## as root and a request arrives over the network.

import std/[json, options]

import common
import conf
import arbiter_updater
import metric
import nginx
import systemd


type
    DispatchError* = object of CatchableError
        ## Raised for a request the arbiter refuses before or instead of running
        ## the command. The message is shown to the client, so it is phrased for
        ## an operator, not as an internal detail.

    CommandSpec* = object
        name*: string            ## dotted name the client sends, e.g. "nginx.reload"
        summary*: string         ## one line, for `client introspection`

    Outcome* = object
        ## What the dispatcher produced, independent of the wire encoding.
        ok*: bool
        result*: JsonNode        ## value of a successful command
        error*: string           ## why a failed command failed

# ── Parameter helpers ────────────────────────────────────────────────────────

proc required(params: JsonNode, key: string): JsonNode =
    if params.isNil or params.kind != JObject:
        raise newException(DispatchError, "missing params object")
    if not params.hasKey(key):
        raise newException(DispatchError, "missing parameter '" & key & "'")
    result = params[key]


proc strParam(params: JsonNode, key: string): string =
    let node = required(params, key)
    if node.kind != JString:
        raise newException(DispatchError, "parameter '" & key & "' must be a string")
    result = node.getStr


proc optStrParam(params: JsonNode, key, fallback: string): string =
    if params.isNil or params.kind != JObject or not params.hasKey(key):
        return fallback
    let node = params[key]
    if node.kind != JString:
        raise newException(DispatchError, "parameter '" & key & "' must be a string")
    result = node.getStr


proc intParam(params: JsonNode, key: string): int =
    let node = required(params, key)
    if node.kind notin {JInt, JFloat}:
        raise newException(DispatchError, "parameter '" & key & "' must be a number")
    result = node.getInt


proc optIntParam(params: JsonNode, key: string, fallback: int): int =
    if params.isNil or params.kind != JObject or not params.hasKey(key):
        return fallback
    let node = params[key]
    if node.kind notin {JInt, JFloat}:
        raise newException(DispatchError, "parameter '" & key & "' must be a number")
    result = node.getInt


proc requireName(name, what: string) =
    ## Reject anything unsafe to interpolate into a unit name or a path. The
    ## checks mirror the ones each module already applies; doing it here too means
    ## a bad name is refused before it reaches a privileged call.
    if has_forbidden_chars(name):
        raise newException(DispatchError, what & " '" & name & "' is not a valid name")


proc outcome*(value: JsonNode): Outcome =
    Outcome(ok: true, result: value)


proc failure*(reason: string): Outcome =
    Outcome(ok: false, error: reason)


# ── Result shaping ───────────────────────────────────────────────────────────

proc okNode(pairs: varargs[(string, JsonNode)]): JsonNode =
    result = newJObject()
    for (key, value) in pairs:
        result[key] = value


proc jstr(s: string): JsonNode = %s
proc jint(i: int): JsonNode = %i
proc jbool(b: bool): JsonNode = %b


# ── The catalog ──────────────────────────────────────────────────────────────
#
# One proc per command. Each takes the request's ``params`` object and returns an
# ``Outcome``. Raising ``DispatchError`` is the way to refuse; anything else that
# escapes is reported as an internal error and never takes the arbiter down.

type CommandProc = proc (params: JsonNode): Outcome 

type Entry = object
    spec: CommandSpec
    run: CommandProc


# arbiter_updater ─────────────────────────────────────────────────────────────

proc cmdIsNeedUpdate(params: JsonNode): Outcome  =
    try:
        outcome(jbool(is_need_update()))
    except CatchableError as e: failure(e.msg)


proc cmdUpdate(params: JsonNode): Outcome  =
    try:
        update()
        outcome(okNode({"updated": jbool(true)}))
    except CatchableError as e: failure(e.msg)


# common ──────────────────────────────────────────────────────────────────────

proc cmdGetProcesses(params: JsonNode): Outcome  =
    try:
        outcome(%get_processes())
    except CatchableError as e: failure(e.msg)


proc cmdAddProcess(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "process")
        add_process(name)
        outcome(okNode({"name": jstr(name)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdRemoveProcess(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "process")
        remove_process(name)
        outcome(okNode({"name": jstr(name)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


# conf ────────────────────────────────────────────────────────────────────────

proc cmdAddConf(params: JsonNode): Outcome  =
    try:
        add_conf(strParam(params, "param"), strParam(params, "value"))
        outcome(newJObject())
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdReadConf(params: JsonNode): Outcome  =
    try:
        outcome(okNode({"content": jstr(read_conf(optStrParam(params, "param", "all")))}))
    except CatchableError as e: failure(e.msg)


proc cmdUpdateConf(params: JsonNode): Outcome  =
    try:
        update_conf(strParam(params, "param"), strParam(params, "value"))
        outcome(newJObject())
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


# systemd ─────────────────────────────────────────────────────────────────────

proc cmdCreateSystemd(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "unit")
        let code = create_systemd(
            name,
            optStrParam(params, "user", "worker"),
            strParam(params, "working_dir"),
            strParam(params, "exec_start"),
            int32(optIntParam(params, "restart_sec", 5)),
            int32(optIntParam(params, "is_max_memory", 0)))
        outcome(okNode({"code": jint(code)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdReadSystemd(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "unit")
        outcome(okNode({"content": jstr(read_systemd(name, optStrParam(params, "param", "all")))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdUpdateSystemd(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "unit")
        let code = update_systemd(name, strParam(params, "param"), strParam(params, "value"))
        outcome(okNode({"code": jint(code)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdDeleteSystemd(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "unit")
        outcome(okNode({"code": jint(delete_systemd(name))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdSystemdUnitOp(operation: string, params: JsonNode): Outcome
                      =
    ## ``reload`` takes no unit; every other unit operation names one. Keeping
    ## them in one helper is what stops the ten nearly identical commands from
    ## drifting apart in how they validate names and report codes.
    try:
        if operation == "reload":
            return outcome(okNode({"code": jint(reload_systemd())}))
        let name = strParam(params, "name")
        requireName(name, "unit")
        let code = case operation
            of "enable": enable_systemd(name)
            of "disable": disable_systemd(name)
            of "reenable": reenable_systemd(name)
            of "restart": restart_systemd(name)
            else:
                raise newException(DispatchError, "unknown unit operation " & operation)
        outcome(okNode({"code": jint(code)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdReloadSystemd(params: JsonNode): Outcome  =
    cmdSystemdUnitOp("reload", params)

proc cmdEnableSystemd(params: JsonNode): Outcome  =
    cmdSystemdUnitOp("enable", params)

proc cmdDisableSystemd(params: JsonNode): Outcome  =
    cmdSystemdUnitOp("disable", params)

proc cmdReenableSystemd(params: JsonNode): Outcome  =
    cmdSystemdUnitOp("reenable", params)

proc cmdRestartSystemd(params: JsonNode): Outcome  =
    cmdSystemdUnitOp("restart", params)


proc cmdViewLogsSystemd(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "unit")
        outcome(okNode({"logs": jstr(view_logs_systemd(name, int32(optIntParam(params, "amount", 100))))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdViewStatusSystemd(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "name")
        requireName(name, "unit")
        outcome(okNode({"status": jstr(view_status_systemd(name))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


# nginx ───────────────────────────────────────────────────────────────────────

proc cmdCreateNginx(params: JsonNode): Outcome =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        let code = create_nginx(
            domain,
            optStrParam(params, "ssl", ""),
            int32(optIntParam(params, "port", 80)),
            client_max_body_mb = int32(optIntParam(params, "client_max_body_mb", 0)),
            connect_timeout = int32(optIntParam(params, "connect_timeout", 0)),
            send_timeout = int32(optIntParam(params, "send_timeout", 0)),
            read_timeout = int32(optIntParam(params, "read_timeout", 0)),
            keepalive_timeout = int32(optIntParam(params, "keepalive_timeout", 0)),
            hsts_max_age = int32(optIntParam(params, "hsts_max_age", 0)),
            gzip_min_length = int32(optIntParam(params, "gzip_min_length", 0)),
            proxy_buffering_off = int32(optIntParam(params, "proxy_buffering_off", 0)),
            access_log = optStrParam(params, "access_log", ""),
            error_log = optStrParam(params, "error_log", ""),
            auth_basic_file = optStrParam(params, "auth_basic_file", ""))
        outcome(okNode({"code": jint(code)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdReadNginx(params: JsonNode): Outcome  =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        outcome(okNode({"content": jstr(read_nginx(domain, optStrParam(params, "param", "all")))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdUpdateNginx(params: JsonNode): Outcome  =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        let code = update_nginx(domain, strParam(params, "param"), strParam(params, "value"))
        outcome(okNode({"code": jint(code)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdDeleteNginx(params: JsonNode): Outcome  =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        outcome(okNode({"code": jint(delete_nginx(domain))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdTestNginx(params: JsonNode): Outcome  =
    try:
        let (output, code) = test_nginx()
        outcome(okNode({"output": jstr(output), "code": jint(code)}))
    except CatchableError as e: failure(e.msg)


proc cmdNginxOp(operation: string, params: JsonNode): Outcome  =
    try:
        let code = case operation
            of "reload": reload_nginx()
            of "restart": restart_nginx()
            of "start": start_nginx()
            of "stop": stop_nginx()
            else:
                raise newException(DispatchError, "unknown nginx operation " & operation)
        outcome(okNode({"code": jint(code)}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdReloadNginx(params: JsonNode): Outcome  =
    cmdNginxOp("reload", params)

proc cmdRestartNginx(params: JsonNode): Outcome  =
    cmdNginxOp("restart", params)

proc cmdStartNginx(params: JsonNode): Outcome  =
    cmdNginxOp("start", params)

proc cmdStopNginx(params: JsonNode): Outcome  =
    cmdNginxOp("stop", params)


proc cmdEnableSite(params: JsonNode): Outcome  =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        outcome(okNode({"code": jint(enable_site(domain))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdDisableSite(params: JsonNode): Outcome  =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        outcome(okNode({"code": jint(disable_site(domain))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdIsSiteEnabled(params: JsonNode): Outcome  =
    try:
        let domain = strParam(params, "domain")
        requireName(domain, "domain")
        outcome(okNode({"enabled": jbool(is_site_enabled(domain))}))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


proc cmdViewLogs(params: JsonNode): Outcome  =
    try:
        outcome(okNode({"logs": jstr(view_logs(optStrParam(params, "kind", "error"),
                                               int32(optIntParam(params, "amount", 100))))}))
    except CatchableError as e: failure(e.msg)


proc cmdViewStatus(params: JsonNode): Outcome  =
    try:
        outcome(okNode({"status": jstr(view_status())}))
    except CatchableError as e: failure(e.msg)


# metric ──────────────────────────────────────────────────────────────────────

proc cmdGetData(params: JsonNode): Outcome  =
    try:
        let name = strParam(params, "process")
        requireName(name, "process")
        outcome(get_data(name))
    except DispatchError as e: failure(e.msg)
    except CatchableError as e: failure(e.msg)


# ── Registry ─────────────────────────────────────────────────────────────────

let catalog*: seq[Entry] = @[
    Entry(spec: CommandSpec(name: "updater.is_need_update",
        summary: "Is a newer arbiter release available"), run: cmdIsNeedUpdate),
    Entry(spec: CommandSpec(name: "updater.update",
        summary: "Download and install the latest release"), run: cmdUpdate),

    Entry(spec: CommandSpec(name: "process.list",
        summary: "List the processes the arbiter watches"), run: cmdGetProcesses),
    Entry(spec: CommandSpec(name: "process.add",
        summary: "Start watching a process (name)"), run: cmdAddProcess),
    Entry(spec: CommandSpec(name: "process.remove",
        summary: "Stop watching a process (name)"), run: cmdRemoveProcess),

    Entry(spec: CommandSpec(name: "conf.add",
        summary: "Append a directive (param, value)"), run: cmdAddConf),
    Entry(spec: CommandSpec(name: "conf.read",
        summary: "Read the config, or one directive (param)"), run: cmdReadConf),
    Entry(spec: CommandSpec(name: "conf.update",
        summary: "Replace a directive's value (param, value)"), run: cmdUpdateConf),

    Entry(spec: CommandSpec(name: "systemd.create",
        summary: "Write a unit (name, working_dir, exec_start, user, restart_sec)"),
        run: cmdCreateSystemd),
    Entry(spec: CommandSpec(name: "systemd.read",
        summary: "Read a unit (name, param)"), run: cmdReadSystemd),
    Entry(spec: CommandSpec(name: "systemd.update",
        summary: "Set one unit directive (name, param, value)"), run: cmdUpdateSystemd),
    Entry(spec: CommandSpec(name: "systemd.delete",
        summary: "Remove a unit (name)"), run: cmdDeleteSystemd),
    Entry(spec: CommandSpec(name: "systemd.reload",
        summary: "daemon-reload"), run: cmdReloadSystemd),
    Entry(spec: CommandSpec(name: "systemd.enable",
        summary: "Enable a unit (name)"), run: cmdEnableSystemd),
    Entry(spec: CommandSpec(name: "systemd.disable",
        summary: "Disable a unit (name)"), run: cmdDisableSystemd),
    Entry(spec: CommandSpec(name: "systemd.reenable",
        summary: "Reenable a unit (name)"), run: cmdReenableSystemd),
    Entry(spec: CommandSpec(name: "systemd.restart",
        summary: "Restart a unit (name)"), run: cmdRestartSystemd),
    Entry(spec: CommandSpec(name: "systemd.logs",
        summary: "Journal tail for a unit (name, amount)"), run: cmdViewLogsSystemd),
    Entry(spec: CommandSpec(name: "systemd.status",
        summary: "Unit status (name)"), run: cmdViewStatusSystemd),

    Entry(spec: CommandSpec(name: "nginx.create",
        summary: "Write a site (domain, port, upstreams, ssl)"), run: cmdCreateNginx),
    Entry(spec: CommandSpec(name: "nginx.read",
        summary: "Read a site (domain, param)"), run: cmdReadNginx),
    Entry(spec: CommandSpec(name: "nginx.update",
        summary: "Set one site directive (domain, param, value)"), run: cmdUpdateNginx),
    Entry(spec: CommandSpec(name: "nginx.delete",
        summary: "Remove a site (domain)"), run: cmdDeleteNginx),
    Entry(spec: CommandSpec(name: "nginx.test",
        summary: "nginx -t"), run: cmdTestNginx),
    Entry(spec: CommandSpec(name: "nginx.reload",
        summary: "Reload nginx"), run: cmdReloadNginx),
    Entry(spec: CommandSpec(name: "nginx.restart",
        summary: "Restart nginx"), run: cmdRestartNginx),
    Entry(spec: CommandSpec(name: "nginx.start",
        summary: "Start nginx"), run: cmdStartNginx),
    Entry(spec: CommandSpec(name: "nginx.stop",
        summary: "Stop nginx"), run: cmdStopNginx),
    Entry(spec: CommandSpec(name: "nginx.enable_site",
        summary: "Symlink a site into sites-enabled (domain)"), run: cmdEnableSite),
    Entry(spec: CommandSpec(name: "nginx.disable_site",
        summary: "Unlink a site from sites-enabled (domain)"), run: cmdDisableSite),
    Entry(spec: CommandSpec(name: "nginx.is_site_enabled",
        summary: "Is a site enabled (domain)"), run: cmdIsSiteEnabled),
    Entry(spec: CommandSpec(name: "nginx.logs",
        summary: "Read an nginx log (kind, amount)"), run: cmdViewLogs),
    Entry(spec: CommandSpec(name: "nginx.status",
        summary: "nginx service status"), run: cmdViewStatus),

    Entry(spec: CommandSpec(name: "metric.get",
        summary: "Recent samples for a process (process)"), run: cmdGetData),
]


proc commandNames*(): seq[string] =
    ## Every command the client may send, in catalog order.
    for entry in catalog:
        result.add entry.spec.name


proc describeCommands*(): JsonNode =
    ## The catalog as JSON, so a client can render help without hard-coding it.
    result = newJArray()
    for entry in catalog:
        result.add okNode({"name": jstr(entry.spec.name), "summary": jstr(entry.spec.summary)})


proc findCommand(command: string): Option[Entry] =
    for entry in catalog:
        if entry.spec.name == command:
            return some(entry)
    none(Entry)


proc dispatch*(command: string, params: JsonNode): Outcome =
    ## Run ``command``. Never raises: a refusal or a failure is an ``Outcome``.
    if command.len == 0:
        return failure("missing command")
    let entry = findCommand(command)
    if entry.isNone:
        return failure("unknown command '" & command & "'")
    entry.get.run(params)
