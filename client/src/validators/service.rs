use crate::app::App;

use super::{FormState, restore_error};

pub(super) fn submit(app: &mut App, form: FormState) {
    let result = validate(app, &form);
    match result {
        Ok(()) => {
            let server_index = form.fields[0]
                .parse::<usize>()
                .expect("validated server index");
            let server = app.profiles[server_index].clone();
            app.start_service_creation(server, form);
        }
        Err(error) => restore_error(app, form, error),
    }
}

/// Validates the service form fields in this order:
///
/// - `fields[0]` — index of a registered server profile in `app.profiles`.
/// - `fields[1]` — service name; non-empty, ASCII, no control/forbidden
///   characters, not `.` or `..`, and not already listed for that server.
/// - `fields[2]` — run-as user; must not be empty (the username syntax is not
///   validated by this frontend yet).
/// - `fields[3]` — working directory; must not be empty and must start with `/`.
/// - `fields[4]` — systemd start command; must not be empty (command syntax is
///   not checked here).
/// - `fields[5]` — restart delay in seconds; must parse as `u32` and fit Nim's
///   signed 32-bit API parameter. Zero is currently accepted.
/// - `fields[6]` — memory limit in MiB; must parse as `u32` and fit Nim's
///   signed 32-bit API parameter. Zero means no limit.
///
/// The name rules mirror `common.has_forbidden_chars`; duplicate detection only
/// checks the local service list. This validates the form but does not call
/// `systemd.create_systemd`; that happens in `App::start_service_creation` once an
/// arbiter session is open.
fn validate(app: &App, form: &FormState) -> Result<(), String> {
    let server_index = form.fields[0].parse::<usize>().unwrap_or(usize::MAX);
    let service_name = form.fields[1].trim();
    let user = form.fields[2].trim();
    let working_dir = form.fields[3].trim();
    let command = form.fields[4].trim();
    let restart_sec = form.fields[5].parse::<u32>().ok();
    let memory_max_mb = form.fields[6].parse::<u32>().ok();

    if server_index >= app.profiles.len() {
        return Err("Select a registered server".into());
    }
    if service_name.is_empty() || user.is_empty() || working_dir.is_empty() || command.is_empty() {
        return Err("Fill in the service name, user, directory, and command".into());
    }
    // Keep this in sync with common.has_forbidden_chars in Arbiter's current Nim API.
    if service_name.chars().any(|ch| {
        !ch.is_ascii()
            || ch.is_control()
            || "|,;/\\:[]{}()<>\"'`~!?*$%^&+=# \t\n\r\x0b\x0c".contains(ch)
    }) || matches!(service_name, "." | "..")
    {
        return Err("Service name contains characters Arbiter rejects".into());
    }
    if !working_dir.starts_with('/') {
        return Err("Working directory must be an absolute path".into());
    }
    restart_sec
        .filter(|value| *value <= i32::MAX as u32)
        .ok_or_else(|| "Restart delay must fit Arbiter's 32-bit API field".to_string())?;
    memory_max_mb
        .filter(|value| *value <= i32::MAX as u32)
        .ok_or_else(|| "Memory limit must fit Arbiter's 32-bit MiB field".to_string())?;
    let server = &app.profiles[server_index];
    if app
        .services
        .iter()
        .any(|service| service.name == service_name && service.server == server.name)
    {
        return Err("A service with this name is already listed for that server".into());
    }

    Ok(())
}
