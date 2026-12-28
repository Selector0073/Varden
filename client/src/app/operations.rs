use serde_json::json;

use super::App;
use crate::{backend::ServerProfile, session::Session, validators::FormState};

impl App {
    /// Dial `profile` and keep the session when the arbiter welcomes us.
    ///
    /// The transport is synchronous, so this blocks for as long as the handshake
    /// takes (bounded by `Session::open`); either a session is stored or
    /// `notice` explains why not. Nothing is invented on failure.
    pub(crate) fn connect(&mut self, profile: &ServerProfile) {
        match Session::from_profile(profile) {
            Ok(session) => {
                self.notice = Some(format!(
                    "connected to {} at {} ({} commands)",
                    session.server(),
                    session.address(),
                    session.commands().len()
                ));
                self.session = Some(session);
            }
            Err(err) => {
                self.notice = Some(err);
                self.session = None;
            }
        }
    }

    /// Connect to the profile currently selected on the Servers page.
    pub(crate) fn connect_selected(&mut self) {
        match self.profiles.get(self.selected) {
            Some(profile) => {
                let profile = profile.clone();
                self.connect(&profile);
            }
            None => {
                self.notice = Some("No server to connect to -- add one with 'a'".to_owned());
            }
        }
    }

    /// Drop the session. Closing the `Session` stops its librats node.
    pub(crate) fn disconnect(&mut self) {
        if self.session.take().is_some() {
            self.notice = Some("disconnected".to_owned());
        }
    }

    /// Register a server by actually proving the arbiter answers.
    ///
    /// A profile is only kept once its arbiter has welcomed this client, so the
    /// saved list contains reachable servers rather than typed-in hopes.
    pub(crate) fn start_server_registration(
        &mut self,
        profile: ServerProfile,
        mut form: FormState,
    ) {
        match Session::from_profile(&profile) {
            Ok(session) => {
                self.notice = Some(format!(
                    "registered {} -- {} answered with {} commands",
                    profile.name,
                    session.server(),
                    session.commands().len()
                ));
                self.session = Some(session);
                self.profiles.push(profile);
            }
            Err(err) => {
                // The arbiter was not reachable, so the form stays open with the
                // reason and no profile is stored.
                form.error = Some(format!(
                    "{}:{} did not answer -- {err}",
                    profile.host, profile.port
                ));
                self.form = Some(form);
            }
        }
    }

    /// Create a systemd unit through `systemd.create_systemd`.
    ///
    /// The parameters mirror the Nim proc named in `connector.nim`; `form` holds
    /// the values the user entered, already validated by `validators::service`.
    pub(crate) fn start_service_creation(&mut self, server: ServerProfile, mut form: FormState) {
        let Some(session) = self.session.as_mut() else {
            form.error = Some(format!(
                "no arbiter session -- connect to {}:{} first",
                server.host, server.port
            ));
            self.form = Some(form);
            return;
        };

        // Field order is defined by `validators::service::validate`; the
        // parameter names are the ones `systemd.create_systemd` declares in
        // `arbiter/arbiter/src/connector.nim`.
        let params = json!({
            "name": form.fields[1].trim(),
            "user": form.fields[2].trim(),
            "working_dir": form.fields[3].trim(),
            "exec_start": form.fields[4].trim(),
            "restart_sec": form.fields[5].parse::<i64>().unwrap_or(0),
            "is_max_memory": form.fields[6].parse::<i64>().unwrap_or(0),
        });

        match session.command_with("systemd.create_systemd", params) {
            Ok(_) => {
                self.notice = Some(format!(
                    "{} created on {}",
                    form.fields[1].trim(),
                    session.address()
                ));
                self.form = None;
            }
            Err(err) => {
                form.error = Some(err);
                self.form = Some(form);
            }
        }
    }
}
