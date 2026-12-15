use crate::{app::App, backend::ServerProfile};

use super::{FormState, restore_error};

pub(super) fn submit(app: &mut App, form: FormState) {
    let result = validate(app, &form);
    match result {
        Ok(profile) => app.start_server_registration(profile, form),
        Err(error) => restore_error(app, form, error),
    }
}

/// Validates the server form fields in this order:
///
/// - `fields[0]` — display name; must not be empty after trimming.
/// - `fields[1]` — planned WireGuard hostname/IP; must use the accepted ASCII
///   hostname/address characters and start with an alphanumeric character or `[`.
/// - `fields[2]` — planned gRPC port; must parse as a non-zero `u16` (1–65535).
/// - The address/port pair must not already exist in the profiles currently loaded in memory.
///
/// TODO(gRPC): profiles are currently unavailable, so duplicate checks cannot compare against
/// Arbiter's registered servers yet. This also does not verify DNS, WireGuard connectivity, or
/// whether a gRPC server is listening at the endpoint.
fn validate(app: &App, form: &FormState) -> Result<ServerProfile, String> {
    let name = form.fields[0].trim();
    let wireguard_address = form.fields[1].trim();
    let grpc_port = form.fields[2].parse::<u16>().ok().filter(|port| *port > 0);

    if name.is_empty() || wireguard_address.is_empty() {
        return Err("Fill in all server fields".into());
    }
    // TODO: Replace this character allowlist with structural IP/hostname validation. It currently
    // rejects obvious illegal characters but can accept malformed bracket/colon combinations.
    if !wireguard_address
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || ".:-_[]".contains(c))
        || !wireguard_address
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphanumeric() || c == '[')
    {
        return Err("WireGuard address must be a hostname or IP address".into());
    }
    let grpc_port =
        grpc_port.ok_or_else(|| "Connector port must be between 1 and 65535".to_string())?;

    // The pin is the server's Ed25519 public key in hex. It is the only thing
    // that distinguishes the real arbiter from an impostor on the tunnel, so a
    // malformed one is rejected here rather than at handshake time, where it
    // would surface as an indistinguishable authentication failure.
    let server_pin = form.fields[3].trim().to_string();
    if server_pin.len() != varden_client::connector_crypto::PUB_KEY_LEN * 2
        || varden_client::connector_crypto::from_hex(&server_pin).is_err()
    {
        return Err(format!(
            "Server pin must be {} hex characters",
            varden_client::connector_crypto::PUB_KEY_LEN * 2
        ));
    }

    let profile = ServerProfile {
        name: name.into(),
        wireguard_address: wireguard_address.into(),
        grpc_port,
        server_pin,
    };
    if app.profiles.iter().any(|item| {
        item.wireguard_address == profile.wireguard_address && item.grpc_port == profile.grpc_port
    }) {
        return Err("This WireGuard address and gRPC port are already registered".into());
    }
    Ok(profile)
}
