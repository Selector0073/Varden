#pragma once

// Entry points Nim reaches through rats_shim.cpp. The callbacks arrive as plain
// pointers: the functions that carry them are private to Nim's generated
// translation unit, so naming their type would be a guess, and every callback
// has the same representation anyway.
//
// Two adaptations, neither of which changes a layout:
//   * rats_on_json() in rats.h has its callback typedef below the function, so C
//     has no prototype where Nim's generated call appears.
//   * rats_enable_reconnect_lost() is given `lost_for_ms = 60000` by C++ only.
//
// wire/ffi.nim imports this header; rats_shim.cpp is compiled into the binary.

typedef struct rats_node* rats_t;

#ifdef __cplusplus
extern "C" {
#endif

int varden_rats_on_json(rats_t node, const char* type, void* cb, void* user);

int varden_rats_on(rats_t node, const char* channel, void* cb, void* user);

int varden_rats_on_peer_connected(rats_t node, void* cb, void* user);

int varden_rats_on_peer_disconnected(rats_t node, void* cb, void* user);

int varden_rats_on_dial_failed(rats_t node, void* cb, void* user);

int varden_rats_enable_reconnect_lost(rats_t node, unsigned int lost_for_ms);

#ifdef __cplusplus
}
#endif
