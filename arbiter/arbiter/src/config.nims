# Main
switch("define", "APP_NAME=varden")

# GitHub
switch("define", "USERNAME=Selector0073")
switch("define", "REPO=Varden")

# OpenSSL
#
# The connector's crypto layer binds OpenSSL's EVP API directly
# (see connector_libcrypto.nim) rather than going through the stdlib's
# TLS-oriented wrapper, which does not expose raw X25519/Ed25519/AES-GCM.  That
# means libcrypto has to be on the link line for any binary that pulls in the
# connector modules.
#
# It lives in config.nims next to the sources so that `nim c`, `nimble build`
# and `nimble release` all pick it up, and so that compiling a single file by
# hand during development links the same way as the release build.
switch("passL", "-lcrypto")

# Updater
#
# `arbiter_updater` fetches release metadata over HTTPS via std/httpclient, and
# without this Nim compiles a client that refuses every request with "SSL
# support is not available".  The failure only shows up at run time, in one
# command, so it is easy to miss during integration testing.
switch("define", "ssl")
