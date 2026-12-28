use crate::app::App;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum FormKind {
    Server,
    Service,
}

#[derive(Clone)]
pub(crate) struct FormState {
    pub(crate) kind: FormKind,
    pub(crate) fields: Vec<String>,
    pub(crate) active: usize,
    pub(crate) error: Option<String>,
}

impl FormState {
    pub(crate) fn server() -> Self {
        Self {
            kind: FormKind::Server,
            fields: vec![String::new(), "10.8.0.1".into(), "8443".into()],
            active: 0,
            error: None,
        }
    }

    pub(crate) fn service() -> Self {
        Self {
            kind: FormKind::Service,
            fields: vec![
                "0".into(),
                String::new(),
                "root".into(),
                "/opt/app".into(),
                String::new(),
                "5".into(),
                "512".into(),
            ],
            active: 0,
            error: None,
        }
    }
}

mod server;
pub(crate) mod service;

pub(crate) fn submit_form(app: &mut App) {
    let Some(form) = app.form.take() else { return };
    match form.kind {
        FormKind::Server => server::submit(app, form),
        FormKind::Service => service::submit(app, form),
    }
}

pub(super) fn restore_error(app: &mut App, mut form: FormState, error: String) {
    form.error = Some(error);
    app.form = Some(form);
}
