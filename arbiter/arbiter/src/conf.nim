import std/strformat
import std/os
import std/strutils

const APP_NAME {.strdefine.} = "varden"


## The config file's path.
##
## ``HOME`` is read per call rather than cached in a module-level ``let``: the
## module is imported before an embedder (a test, an installer) has had a chance
## to set ``HOME``, and a stale copy silently points the writer and the reader at
## different files.
proc configPath(): string =
    getEnv("HOME") / ".config" / APP_NAME / "config.toml"


## Appends a new ``key=value`` directive to the config file.
##
## Arguments:
##   - ``param``: directive key.
##   - ``value``: directive value.
proc add_conf*(param, value: string) =
    let f = open(configPath(), fmAppend)
    defer: f.close()
    f.writeLine(fmt"{param}={value}")



## Reads directives from the config file.
##
## Arguments:
##   - ``param``: ``"all"`` to read the whole file, or a directive key.
##
## Returns the requested content, or an empty string when not found.
proc read_conf*(param = "all"): string =
    if param == "all":
        return readFile(configPath())
    else:
        for line in lines(configPath()):
            if line.contains(param):
                return line.split('=', maxsplit = 1)[1]
        return ""



## Replaces the value of an existing directive in the config file.
##
## Arguments:
##   - ``param``:     directive key to match.
##   - ``new_value``: new value for the matched directive(s).
proc update_conf*(param, new_value: string) =
    let filePath = configPath()
    var linesSeq = readFile(filePath).splitLines()

    for i in 0 ..< linesSeq.len:
        if linesSeq[i].startsWith(fmt"{param}="):
            if new_value == "":
                linesSeq[i] = ""
            else:
                linesSeq[i] = fmt"{param}={new_value}"

    writeFile(filePath, linesSeq.join("\n") & "\n")
