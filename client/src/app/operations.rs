use super::App;
use crate::{backend::ServerProfile, validators::FormState};

impl App {
    // Placeholder: keep the validated endpoint only for this attempted form submission.
    pub(crate) fn start_server_registration(
        &mut self,
        profile: ServerProfile,
        mut form: FormState,
    ) {
        form.error = Some(format!(
            "Arbiter gRPC is not connected yet ({}:{}). No server was registered.",
            profile.wireguard_address, profile.grpc_port
        ));
        self.form = Some(form);
    }

    // Frontend placeholder: replace this message with the generated Arbiter RPC once its .proto
    // schema and supported service-creation method are published.
    // The matching existing Nim operation is systemd.create_systemd(name, user, working_dir,
    // exec_start, restart_sec, is_max_memmory) -> int; zero means success. Its memory value is MiB.
    pub(crate) fn start_service_creation(&mut self, server: ServerProfile, mut form: FormState) {
        // TODO(gRPC): once the Arbiter .proto contract is published, map the validated form to
        // its generated request and send it through a reusable gRPC channel to this private
        // WireGuard address. Assume wg0 is already configured; do not bootstrap SSH or mTLS here.
        form.error = Some(format!(
            "gRPC is not connected yet ({}:{}). No command was sent.",
            server.wireguard_address, server.grpc_port
        ));
        self.form = Some(form);
    }
}