# Package

version       = "0.1.0"
author        = "Varden"
description   = "arbiter nim part"
license       = "MIT"
srcDir        = "src"
bin           = @["arbiter_updater", "connector", "mailer", "metric", "failure_reporter"]


# Dependencies

requires "nim >= 2.4.0"
requires "db_connector >= 0.1.0"


# Note: the connector's crypto layer links OpenSSL's libcrypto, which is set up
# once in src/config.nims so that every build path (nim c, nimble build,
# nimble release) links identically.


task release, "Compile all project binaries and pack into release-arbiter":
    let root = thisDir() & "/../.."
    let releaseDir = root & "/release-arbiter"

    mkDir releaseDir
    withDir thisDir():
        for b in bin:
            # -d:ssl is not optional for the updater: without it `newHttpClient`
            # refuses every https:// URL, and the GitHub release check is the
            # updater's entire purpose. It compiles either way, so the omission
            # only shows up at runtime as "SSL support is not available".
            exec "nim c -d:release -d:ssl --opt:speed --outdir:" & releaseDir &
                " " & srcDir & "/" & b & ".nim"
