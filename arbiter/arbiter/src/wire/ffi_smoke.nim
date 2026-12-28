## Smoke test for the librats binding: start a node, print what it bound.
##
## nim c -r --passC:"-I../../../librats/include" \
##         --passL:"-L../../../librats -lrats -lstdc++ -lpthread -ldl" \
##         arbiter/arbiter/src/wire/ffi_smoke.nim

import std/[json, os, times]
import ./ffi
import ./node

let rats = newWireNode("varden/smoke", getTempDir() / "varden-wire-smoke", 0)
let bound_port = rats.start()
echo "abi=", ratsAbi()
echo "version=", $ratsVersionString(), " describe=", $ratsGitDescribe()
echo "id=", rats.localId()
echo "port=", bound_port, " transports=", rats.transports()

rats.on("ping", proc(msg: WireMessage) =
    echo "got ", msg.kind, " from ", msg.sender, " payload=", $msg.payload)

sleep(50)
rats.close()
echo "closed"
