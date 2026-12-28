import std/strformat
import std/os
import std/strutils
import std/osproc

import common
import mailer

const SYSTEMD_DIR = "/etc/systemd/system"


## Creates a systemd unit file for the given service.
##
## Arguments:
##   - ``name``:        service (unit) name, used in the file name.
##   - ``user``:        system user the service should run under.
##   - ``working_dir``: directory the service is started from.
##   - ``exec_start``:  full command line executed by the service.
##   - ``restart_sec``: seconds to wait before restarting on failure.
##   - ``is_max_memory``: memory limit in MiB (0 disables the limit).
##
## Returns ``0`` on success, ``1`` on failure (invalid name or write error).
## On failure it also sends an ``error`` notification via ``send_msg``.
proc create_systemd*(name, user, working_dir, exec_start: string, restart_sec, is_max_memory: int32): int =
    if has_forbidden_chars(name):
        send_msg("error", "You tried to create a service with an invalid name", "systemd/create_systemd")
        return 1

    let memory_max =
        if is_max_memory > 0: fmt"MemoryMax={is_max_memory}M"
        else: ""

    let config = fmt"""
[Unit]
Description=A customer service {name}
After=network.target
StartLimitIntervalSec=60
StartLimitBurst=5
OnFailure=failure-reporter@%n.service

[Service]
Type=simple
User={user}
WorkingDirectory={working_dir}
ExecStart={exec_start}
Restart=on-failure
RestartSec={restart_sec}
{memory_max}

[Install]
WantedBy=multi-user.target
"""

    try:
        writeFile(fmt"{SYSTEMD_DIR}/{name}.service", config)
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to create systemd service", "systemd/create_systemd", e.msg)
        return 1



## Reads a systemd unit file.
##
## Arguments:
##   - ``name``:  service (unit) name.
##   - ``param``: ``"all"`` to read the whole file, or the directive key.
##
## Returns the requested content, or an empty string when the file is
## missing / the directive is not found (an ``error`` notification is sent).
proc read_systemd*(name: string, param = "all"): string =
    let filePath = fmt"{SYSTEMD_DIR}/{name}.service"
    if not fileExists(filePath):
        send_msg("error", "Systemd service file not found", "systemd/read_systemd", filePath)
        return ""

    if param == "all":
        try:
            return readFile(filePath)
        except CatchableError as e:
            send_msg("error", "Failed to read systemd service", "systemd/read_systemd", e.msg)
            return ""

    result = ""
    for line in lines(filePath):
        if line.contains(param):
            result = line.split('=', maxsplit = 1)[1]
            break

    if result.len == 0:
        send_msg("error", fmt"Directive '{param}' not found in service", "systemd/read_systemd", filePath)
    return result



## Updates a single directive of an existing systemd unit file.
##
## Arguments:
##   - ``name``:      service (unit) name.
##   - ``param``:     directive key to match.
##   - ``new_value``: new value for the matched directive(s).
##
## Returns ``0`` on success, ``1`` on failure (file missing / write error),
## sending an ``error`` notification via ``send_msg`` on failure.
proc update_systemd*(name, param, new_value: string): int =
    let filePath = fmt"{SYSTEMD_DIR}/{name}.service"
    if not fileExists(filePath):
        send_msg("error", "Systemd service file not found", "systemd/update_systemd", filePath)
        return 1

    try:
        var linesSeq = readFile(filePath).splitLines()
        for i in 0 ..< linesSeq.len:
            if linesSeq[i].contains(param):
                linesSeq[i] = fmt"{param}={new_value}"
        writeFile(filePath, linesSeq.join("\n") & "\n")
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to update systemd service", "systemd/update_systemd", e.msg)
        return 1



## Removes a systemd unit file.
##
## Arguments:
##   - ``name``: service (unit) name.
##
## Returns ``0`` on success, ``1`` on failure, sending an ``error``
## notification via ``send_msg`` when the file can not be removed.
proc delete_systemd*(name: string): int =
    let filePath = fmt"{SYSTEMD_DIR}/{name}.service"
    if not fileExists(filePath):
        return 0
    try:
        removeFile(filePath)
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to delete systemd service", "systemd/delete_systemd", e.msg)
        return 1



proc run_systemctl(name: string, args: openArray[string]): int =
    if name.len > 0 and has_forbidden_chars(name):
        send_msg("error", "You tried to control a service with an invalid name", "systemd/run_systemctl")
        return 1

    let cmd =
        if name.len > 0: "systemctl " & args.join(" ") & " " & name & ".service"
        else: "systemctl " & args.join(" ")
    let exitCode = execCmd(cmd)
    if exitCode != 0:
        send_msg("error", fmt"systemctl {args[0]} failed for {name}", "systemd/run_systemctl", $exitCode)
    return exitCode



## Reloads the systemd daemon configuration.
##
## Returns ``0`` on success, or the non-zero command exit code, sending an
## ``error`` notification on failure.
proc reload_systemd*(): int =
    run_systemctl("", ["daemon-reload"])



## Re-enables and starts a systemd service.
##
## Arguments:
##   - ``name``: service (unit) name.
##
## Returns ``0`` on success, or the non-zero command exit code, sending an
## ``error`` notification on failure.
proc reenable_systemd*(name: string): int =
    run_systemctl(name, ["reenable", "--now"])



## Restarts a running systemd service.
##
## Arguments:
##   - ``name``: service (unit) name.
##
## Returns ``0`` on success, or the non-zero command exit code, sending an
## ``error`` notification on failure.
proc restart_systemd*(name: string): int =
    run_systemctl(name, ["restart"])



## Disables and stops a systemd service.
##
## Arguments:
##   - ``name``: service (unit) name.
##
## Returns ``0`` on success, or the non-zero command exit code, sending an
## ``error`` notification on failure.
proc disable_systemd*(name: string): int =
    run_systemctl(name, ["disable", "--now"])



## Enables and starts a systemd service.
##
## Arguments:
##   - ``name``: service (unit) name.
##
## Returns ``0`` on success, or the non-zero command exit code, sending an
## ``error`` notification on failure.
proc enable_systemd*(name: string): int =
    run_systemctl(name, ["enable", "--now"])



## Returns the most recent ``amount`` log lines of a service.
##
## Arguments:
##   - ``name``:   service (unit) name.
##   - ``amount``: number of recent log lines to return.
##
## Returns the stripped log output (empty string when the command raises).
proc view_logs_systemd*(name: string, amount: int32): string =
    if has_forbidden_chars(name):
        send_msg("error", "You tried to read logs of a service with an invalid name", "systemd/view_logs_systemd")
        return ""
    try:
        let (output, _) = execCmdEx(fmt"journalctl -u {name}.service -n {amount}")
        return output.strip()
    except CatchableError as e:
        send_msg("error", "Failed to read service logs", "systemd/view_logs_systemd", e.msg)
        return ""



## Returns the current activation state of a service.
##
## Arguments:
##   - ``name``: service (unit) name.
##
## Returns the stripped state (e.g. ``active``, ``failed``) or an empty
## string when the command raises.
proc view_status_systemd*(name: string): string =
    if has_forbidden_chars(name):
        send_msg("error", "You tried to read the state of a service with an invalid name", "systemd/view_status_systemd")
        return ""
    try:
        let (output, _) = execCmdEx(fmt"systemctl show -p ActiveState --value {name}.service")
        return output.strip()
    except CatchableError as e:
        send_msg("error", "Failed to read service state", "systemd/view_status_systemd", e.msg)
        return ""
