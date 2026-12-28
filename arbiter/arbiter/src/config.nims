# Build flags for the arbiter: point the compiler at the bundled librats.
# `librats/` ships a prebuilt static archive (`librats/librats.a`) rather than
# its sources, so the arbiter cannot build it -- it links it. The one header
# librats generates at build time (`librats/util/features.h`, which records
# that this copy was built with the bittorrent option) is regenerated here,
# which is why nothing else has to know how the archive was configured.
#
# Each release directory also gets a copy of the archive next to the binary
# (see the Makefile), so the Nim and Rust sides link the same library.

import std/[os, strutils]

const
    repoRoot {.strdefine.} = ""

    # Must match how `librats/librats.a` was built: it decides the value of
    # RATS_BITTORRENT in features.h, which rats.h guards declarations with.
    ratsBittorrent {.booldefine.} = true

proc findRepoRoot(): string =
    if repoRoot.len > 0:
        return repoRoot.absolutePath
    var dir = currentSourcePath().parentDir
    while dir.len > 1:
        if fileExists(dir / "librats" / "include" / "librats" / "bindings" / "rats.h"):
            return dir
        dir = dir.parentDir
    raise newException(IOError,
        "config.nims: cannot find librats/ above " & currentSourcePath())

let
    libRoot = findRepoRoot() / "librats"
    libArchive = libRoot / "librats.a"

    # The generated half of the public headers goes in a build cache, not in the
    # repository: it is derived from `librats/include` plus one #define, and a
    # directory at the repo root would look like a release artefact. `getCacheDir`
    # puts it somewhere the OS already knows is disposable.
    libInclude = getCacheDir() / "varden-librats" / "include"

    features = if ratsBittorrent: "#define RATS_BITTORRENT 1\n" else: ""

if not fileExists(libArchive):
    raise newException(IOError,
        "config.nims: " & libArchive & " is missing; run this from the repository")

# The generated half of the public headers: just features.h, next to a mirror of
# the shipped headers so one -I covers both.
if not dirExists(libInclude / "librats" / "util") or
        not fileExists(libInclude / "librats" / "util" / "features.h") or
        readFile(libInclude / "librats" / "util" / "features.h") != features:
    # NimScript has no copyDir(): mirror the shipped headers one file at a time.
    for header in walkDirRec(libRoot / "include"):
        let mirror = libInclude / header.relativePath(libRoot / "include")
        if not dirExists(mirror.parentDir):
            mkDir(mirror.parentDir)
        if not fileExists(mirror) or readFile(mirror) != readFile(header):
            writeFile(mirror, readFile(header))
    writeFile(libInclude / "librats" / "util" / "features.h", features)
    echo "config.nims: generated " & libInclude / "librats" / "util" / "features.h"

switch("passC", "-I" & libInclude)

# The hand-written shim header lives beside the bindings it serves. A build from
# `src/` (the arbiter, the tests) and a build from `src/wire/` (the transport
# probes) both have to see it, so add its directory explicitly rather than
# relying on the source directory of whichever module includes it.
switch("passC", "-I" & currentSourcePath().parentDir / "wire")

switch("passL", "-L" & libRoot & " -l:librats.a -lstdc++ -lpthread -ldl")

# librats calls back from its own reactor threads. Nim's default allocator keeps
# per-thread state that has to be initialised per thread, and nothing can
# initialise it on a thread librats creates: the first allocation there used to
# crash. Building against the C allocator removes that whole class of problem, and
# the callbacks additionally run their allocating part in a `{.thread.}` section.
switch("define", "useMalloc")
switch("threads", "on")
