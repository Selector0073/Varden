#[derive(Clone)]
pub struct ServerProfile {
    pub name: String,
    pub wireguard_address: String,
    pub grpc_port: u16,
}

#[derive(Clone)]
// In-memory view model for future Arbiter responses; no remote source is connected yet.
pub struct ServiceProfile {
    pub name: String,
    pub server: String,
    pub domain: String,
    pub status: String,
}

// TODO(gRPC transport): the WireGuard address and gRPC port are from the agreed architecture,
// not from the current Arbiter API docs. When the protobuf contract is available, create the generated
// client here and dial `http://{wireguard_address}:{grpc_port}`. The client should assume the
// WireGuard interface is already configured and connected; no SSH bootstrap or mTLS is used here.