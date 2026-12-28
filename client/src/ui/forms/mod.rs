use crate::{
    backend::ServerProfile,
    validators::{FormKind, FormState},
};
use ratatui::{Frame, layout::Rect};

mod server;
mod service;

pub(super) fn render(
    frame: &mut Frame,
    area: Rect,
    form: &FormState,
    profiles: &[ServerProfile],
    form_area: &mut Option<Rect>,
    form_fields_area: &mut Option<Rect>,
    form_save_area: &mut Option<Rect>,
) {
    match form.kind {
        FormKind::Server => server::render_server_form(
            frame,
            area,
            form,
            form_area,
            form_fields_area,
            form_save_area,
        ),
        FormKind::Service => service::render_service_form(
            frame,
            area,
            form,
            profiles,
            form_area,
            form_fields_area,
            form_save_area,
        ),
    }
}
