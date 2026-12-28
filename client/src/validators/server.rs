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
/// - `fields[1]` — arbiter host; must use the accepted ASCII hostname/address
///   characters and start with an alphanumeric character or `[`.
/// - `fields[2]` — arbiter librats port; must parse as a non-zero `u16` (1–65535).
/// - The host/port pair must not already exist in the profiles loaded in memory.
///
/// This checks syntax only: it does not verify DNS, and it does not prove the
/// arbiter is reachable. A profile is only stored once `Session::open` has
/// completed a real handshake, which is what proves reachability.
fn validate(app: &App, form: &FormState) -> Result<ServerProfile, String> {
    let name = form.fields[0].trim();
    let host = form.fields[1].trim();
    let port = form.fields[2].parse::<u16>().ok().filter(|port| *port > 0);

    if name.is_empty() || host.is_empty() {
        return Err("Fill in all server fields".into());
    }
    // TODO: Replace this character allowlist with structural IP/hostname validation. It currently
    // rejects obvious illegal characters but can accept malformed bracket/colon combinations.
    if !host
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || ".:-_[]".contains(c))
        || !host
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphanumeric() || c == '[')
    {
        return Err("Host must be a hostname or IP address".into());
    }
    let port = port.ok_or_else(|| "Port must be between 1 and 65535".to_string())?;
    let profile = ServerProfile {
        name: name.into(),
        host: host.into(),
        port,
    };
    if app
        .profiles
        .iter()
        .any(|item| item.host == profile.host && item.port == profile.port)
    {
        return Err("This host and port are already registered".into());
    }
    Ok(profile)
}
