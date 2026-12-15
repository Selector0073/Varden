import std/httpclient
import std/json
import std/strutils
import std/strformat
import std/os
import std/uri
import std/osproc

import conf
import mailer

const USERNAME {.strdefine.} = "Selector0073"
const REPO {.strdefine.} = "Varden"
const
    DOWNLOAD_FILE = "arbiter.tar.gz"
    OUTPUT_FILE = "latest.tar.gz"



proc download_latest(): string =
    let url = &"https://github.com/{USERNAME}/{REPO}/releases/latest/download/{DOWNLOAD_FILE}"
    let destPath = "latest" / DOWNLOAD_FILE
    let tmpPath = destPath & ".part"

    createDir("latest")

    let client = newHttpClient(maxRedirects = 10, timeout = 60000)
    defer: client.close()

    try:
        client.downloadFile(url, tmpPath)
        moveFile(tmpPath, destPath)
    except HttpRequestError as e:
        if fileExists(tmpPath): removeFile(tmpPath)
        send_msg("error", "Cant download latest version from github", "arbiter_updater.nim/download_latest", e.msg)
        raise newException(IOError, &"Cant download {url}: {e.msg}")
    except CatchableError as e:
        if fileExists(tmpPath): removeFile(tmpPath)
        send_msg("error", "Unexpected error during download", "arbiter_updater.nim/download_latest", e.msg)
        raise

    result = destPath



proc get_latest_version(): string =
    let client = newHttpClient()
    defer: client.close()
    client.headers = newHttpHeaders({
        "User-Agent": "nim-mindustry-version-check",
        "Accept": "application/vnd.github+json"
    })

    let body = client.getContent(
        fmt"https://api.github.com/repos/{USERNAME}/{REPO}/releases/latest")
    result = parseJson(body)["tag_name"].getStr()



proc is_need_update*(): bool =
    if get_latest_version() == read_conf("version"):
        return false
    else:
        return true



proc sh(workDir: string, args: varargs[string]): tuple[output: string, exitCode: int] =
    execCmdEx(quoteShellCommand(@args), workingDir = workDir)



proc fail(msg: string) {.noreturn.} =
    send_msg("error", msg, "arbiter_updater.nim/unpack_update")
    raise newException(IOError, msg)



proc atomicCopy(src, dst: string) =
    let tmp = dst & ".new"
    copyFileWithPermissions(src, tmp)
    moveFile(tmp, dst)



proc unpack_update() =
    let
        root = getCurrentDir()
        latest = root / "latest"
        archive = latest / OUTPUT_FILE
        backup = root / "update_backup"

    let (xout, c) = sh(latest, "tar", "-xzf", archive, "--no-same-owner", "-C", latest)
    if c != 0: fail("Unpacking error:\n" & xout)

    var files: seq[string]
    for rel in walkDirRec(latest, yieldFilter = {pcFile}, relative = true):
        if rel != OUTPUT_FILE:
            files.add rel

    removeDir(backup)
    createDir(backup)

    var done: seq[tuple[rel: string, hadOld: bool]]
    try:
        for rel in files:
            let
                src = latest / rel
                dst = root / rel
            createDir(parentDir(dst))
            let hadOld = fileExists(dst)
            if hadOld:
                createDir(parentDir(backup / rel))
                copyFileWithPermissions(dst, backup / rel)
            atomicCopy(src, dst)
            done.add (rel, hadOld)
    except CatchableError as e:
        for d in done:
            try:
                if d.hadOld: atomicCopy(backup / d.rel, root / d.rel)
                else: removeFile(root / d.rel)
            except CatchableError: discard
        fail("Update error, backup performed: " & e.msg)

    removeDir(backup)



proc update*() =
    if is_need_update():
        let newVersion = get_latest_version()

        let downloaded = download_latest()

        moveFile(downloaded, "latest" / OUTPUT_FILE)

        unpack_update()

        update_conf("version", newVersion)

        removeDir("latest")

        echo &"Updated to {newVersion}"
    else:
        echo "Already up to date"



when isMainModule:
    try:
        update()
    except CatchableError as e:
        stderr.writeLine "Update failed: " & e.msg
        quit(1)
