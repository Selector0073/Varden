/// A saved arbiter endpoint.
///
/// `host` and `port` are exactly what `Session::open` dials: the arbiter's
/// librats address, carried by the `varden-net` crate.
#[derive(Clone)]
pub struct ServerProfile {
    pub name: String,
    pub host: String,
    pub port: u16,
}

#[derive(Clone)]
// In-memory view model for Arbiter responses; nothing populates it yet.
pub struct ServiceProfile {
    pub name: String,
    pub server: String,
    pub domain: String,
    pub status: String,
}
