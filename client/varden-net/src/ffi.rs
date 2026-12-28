//! Raw bindings to the bundled `librats` static archive.
//!
//! `librats/` ships only `include/` and a prebuilt `librats.a` -- no sources --
//! so this binds its C ABI rather than reimplementing the transport. The
//! declarations below mirror `librats/include/librats/bindings/rats.h`; keep
//! them in step with it if the bundled archive is ever replaced.
//!
//! Everything here is `unsafe` and callback-shaped: this module exists so that
//! `transport.rs` is the only place that has to think about the C side.

// The mirrored C declarations are documented in `rats.h`; repeating them here
// would be noise. The prose that matters is on the helpers below.
#![allow(missing_docs)]

use std::ffi::{CStr, c_char, c_int, c_void};
use std::fmt;
use std::ptr;

/// Opaque node handle (`struct rats_node*`).
#[repr(C)]
pub struct RatsNode {
    _private: [u8; 0],
}

pub type RatsT = *mut RatsNode;

/// `rats_error_t`. Only the values the client can actually provoke are named.
pub type RatsError = c_int;
pub const RATS_OK: RatsError = 0;

/// `rats_json_cb`: runs on a librats reactor thread.
pub type RatsJsonCb = extern "C" fn(user: *mut c_void, peer_id: *const c_char, json: *const c_char);

/// `rats_on_peer_connected` callback.
pub type RatsPeerCb = extern "C" fn(user: *mut c_void, peer_id: *const c_char);

/// `rats_disconnect_cb`.
pub type RatsDisconnectCb = extern "C" fn(user: *mut c_void, peer_id: *const c_char, reason: c_int);

/// `rats_config_t`.
///
/// Every field's zero value is the library default, so the struct is
/// zero-initialised and only what the client cares about is set. The field
/// order here MUST match the header exactly: this is `repr(C)` and the library
/// reads it by offset.
#[repr(C)]
pub struct RatsConfig {
    /// App id bound into the handshake; peers with a different one cannot connect.
    pub protocol: *const c_char,
    /// Persistent state dir; NULL means a fresh identity every run.
    pub data_dir: *const c_char,
    /// `rats_security_t`; 0 is `RATS_SECURITY_NOISE`.
    pub security: c_int,

    pub listen_port: u16,
    pub bind_address: *const c_char,
    pub dial_only: c_int,
    pub max_peers: usize,

    pub transports: u32,
    pub preferred_transport: c_int,
    pub transport_fallback_ms: u32,

    pub send_queue_limit: usize,
    pub path_sample_ms: u32,

    pub congestion_control: c_int,
    pub udp_receive_window: usize,
    pub udp_receive_budget: usize,
    pub disable_udp_offload: c_int,
    pub udp_idle_timeout_ms: u32,

    pub reactor_threads: usize,
    pub disable_network_monitor: c_int,
}

impl Default for RatsConfig {
    fn default() -> Self {
        // SAFETY: `rats_config_t` is documented as zero-initialisable, and every
        // field of this struct is a plain integer, float or pointer, all of
        // which accept an all-zero bit pattern.
        unsafe { std::mem::zeroed() }
    }
}

unsafe extern "C" {
    pub fn rats_create(config: *const RatsConfig) -> RatsT;
    pub fn rats_destroy(node: RatsT);
    /// Enables JSON messaging. Must be called before `rats_start`.
    pub fn rats_enable_json(node: RatsT) -> RatsError;
    pub fn rats_start(node: RatsT) -> RatsError;
    pub fn rats_stop(node: RatsT);

    pub fn rats_connect(node: RatsT, host: *const c_char, port: u16) -> RatsError;
    pub fn rats_disconnect(node: RatsT, peer_id: *const c_char) -> RatsError;
    pub fn rats_peer_count(node: RatsT) -> usize;
    pub fn rats_peer_ids(node: RatsT, count: *mut usize) -> *mut *mut c_char;
    pub fn rats_strings_free(strings: *mut *mut c_char, count: usize);

    pub fn rats_on_json(
        node: RatsT,
        type_name: *const c_char,
        cb: RatsJsonCb,
        user: *mut c_void,
    ) -> RatsError;
    pub fn rats_on_peer_connected(node: RatsT, cb: RatsPeerCb, user: *mut c_void) -> RatsError;
    pub fn rats_on_peer_disconnected(
        node: RatsT,
        cb: RatsDisconnectCb,
        user: *mut c_void,
    ) -> RatsError;

    pub fn rats_send_json(
        node: RatsT,
        peer_id: *const c_char,
        type_name: *const c_char,
        json: *const c_char,
    ) -> RatsError;

    pub fn rats_close_reason_str(reason: c_int) -> *const c_char;
}

/// A `rats_error_t` together with the library's own name for it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RatsErr(pub RatsError);

impl fmt::Display for RatsErr {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "librats error {}", self.0)
    }
}

impl std::error::Error for RatsErr {}

/// Convert a `rats_error_t` into a `Result`, naming the failure.
pub fn check(code: RatsError) -> Result<(), RatsErr> {
    if code == RATS_OK {
        Ok(())
    } else {
        Err(RatsErr(code))
    }
}

/// Borrow a NUL-terminated C string as a `&str`, or `None` when null/invalid.
///
/// # Safety
/// `ptr` must be null or point at a NUL-terminated string valid for the call.
/// librats hands callbacks borrowed strings that live only for the call, so the
/// result must be copied out before returning.
pub unsafe fn cstr(ptr: *const c_char) -> Option<&'static str> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: the caller guarantees a valid NUL-terminated string; the
    // lifetime is a lie scoped by this module's contract, which is why every
    // call site copies immediately.
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

/// The connected peers' ids, copied into owned `String`s.
///
/// # Safety
/// `node` must be a live handle from `rats_create`.
pub unsafe fn peer_ids(node: RatsT) -> Vec<String> {
    let mut count: usize = 0;
    // SAFETY: `node` is a live handle and `&mut count` is a valid out-pointer.
    let array = unsafe { rats_peer_ids(node, &mut count) };
    if array.is_null() || count == 0 {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        // SAFETY: the library returned an array of `count` pointers.
        let item = unsafe { *array.add(i) };
        // SAFETY: each entry is either null or a valid C string.
        if let Some(id) = unsafe { cstr(item) } {
            out.push(id.to_owned());
        }
    }
    // SAFETY: the array came from `rats_peer_ids` and is freed exactly once here.
    unsafe { rats_strings_free(array, count) };
    out
}

/// Name of a `rats_close_reason_t`, for logs.
///
/// # Safety
/// Calls into librats; safe for any reason code, but kept `unsafe` so this
/// module's contract stays uniform.
pub unsafe fn close_reason(reason: c_int) -> String {
    // SAFETY: documented never to return NULL.
    unsafe { cstr(rats_close_reason_str(reason)) }
        .unwrap_or("unknown")
        .to_owned()
}

/// A `*mut c_void` that can be handed to librats as the callback `user` pointer.
///
/// The client registers a single `Arc<ClientState>` this way, so callbacks can
/// reach it without a global.
pub fn user_ptr<T>(value: &T) -> *mut c_void {
    (value as *const T as *mut T).cast::<c_void>()
}

/// Null pointer constant, for readability at call sites.
pub const NULL: *mut c_void = ptr::null_mut();
