// The librats entry points Nim cannot call directly.
//
//  1. Every registration below takes a callback whose Nim-side type is spelled
//     differently from the header's typedef (Nim passes `char*` where librats
//     says `const char*`, and an `int` where it says an enum). The layouts match,
//     so these adaptors exist purely to cast.
//  2. `rats_on_json()` also has its callback typedef *below* the function in
//     rats.h, so C has no prototype for it where Nim's call is generated.
//  3. `rats_enable_reconnect_lost()` is given `lost_for_ms = 60000` by C++ only;
//     C has no default arguments, so the shim always passes both.
//
// All of them call the real functions: nothing is reimplemented here.

#include <librats/bindings/rats.h>

#include "librats_shim.h"

extern "C" int varden_rats_on(rats_t node, const char* channel, void* cb, void* user) {
    return (int)rats_on(node, channel, (rats_message_cb)cb, user);
}

extern "C" int varden_rats_on_json(rats_t node, const char* type, void* cb, void* user) {
    return rats_on_json(node, type, reinterpret_cast<rats_json_cb>(cb), user);
}

extern "C" int varden_rats_on_peer_connected(rats_t node, void* cb, void* user) {
    return rats_on_peer_connected(node, reinterpret_cast<rats_peer_cb>(cb), user);
}

extern "C" int varden_rats_on_peer_disconnected(rats_t node, void* cb, void* user) {
    return rats_on_peer_disconnected(node, reinterpret_cast<rats_disconnect_cb>(cb), user);
}

extern "C" int varden_rats_on_dial_failed(rats_t node, void* cb, void* user) {
    return rats_on_dial_failed(node, reinterpret_cast<rats_dial_failed_cb>(cb), user);
}

extern "C" int varden_rats_enable_reconnect_lost(rats_t node, unsigned int lost_for_ms) {
    return rats_enable_reconnect_lost(node, lost_for_ms);
}
