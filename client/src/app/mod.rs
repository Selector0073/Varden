use ratatui::layout::Rect;

mod input;
mod operations;

use crate::{
    backend::{ServerProfile, ServiceProfile},
    validators::FormState,
};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Page {
    Overview,
    Servers,
    Services,
    Activity,
    Metrics,
}

impl Page {
    pub(crate) const ALL: [Page; 5] = [
        Page::Overview,
        Page::Servers,
        Page::Services,
        Page::Activity,
        Page::Metrics,
    ];

    pub(crate) fn title(self) -> &'static str {
        match self {
            Page::Overview => "Overview",
            Page::Servers => "Servers",
            Page::Services => "Services",
            Page::Activity => "Activity",
            Page::Metrics => "Metrics",
        }
    }

    pub(crate) fn shortcut(self) -> char {
        match self {
            Page::Overview => '1',
            Page::Servers => '2',
            Page::Services => '3',
            Page::Activity => '4',
            Page::Metrics => '5',
        }
    }
}

pub(crate) struct App {
    pub(crate) page: Page,
    pub(crate) selected: usize,
    pub(crate) show_help: bool,
    pub(crate) nav_area: Rect,
    pub(crate) list_area: Option<Rect>,
    pub(crate) list_start_y: u16,
    pub(crate) popup_target: Option<MetricTarget>,
    pub(crate) popup_selected: usize,
    pub(crate) popup_actions_area: Option<Rect>,
    pub(crate) metric_target: Option<MetricTarget>,
    pub(crate) profiles: Vec<ServerProfile>,
    // Populated from Arbiter when its gRPC API is connected.
    pub(crate) services: Vec<ServiceProfile>,
    pub(crate) form: Option<FormState>,
    pub(crate) form_fields_area: Option<Rect>,
    pub(crate) form_save_area: Option<Rect>,
    pub(crate) form_area: Option<Rect>,
    pub(crate) notice: Option<String>,
}

impl Default for App {
    fn default() -> Self {
        Self {
            page: Page::Overview,
            selected: 0,
            show_help: false,
            nav_area: Rect::default(),
            list_area: None,
            list_start_y: 0,
            popup_target: None,
            popup_selected: 0,
            popup_actions_area: None,
            metric_target: None,
            // Placeholder until the client can load server profiles from Arbiter over gRPC.
            profiles: Vec::new(),
            // Placeholder until the client can load services from Arbiter over gRPC.
            services: Vec::new(),
            form: None,
            form_fields_area: None,
            form_save_area: None,
            form_area: None,
            notice: None,
        }
    }
}

#[derive(Clone)]
pub(crate) struct MetricTarget {
    pub(crate) kind: &'static str,
    pub(crate) name: String,
}

fn service_target(service: &ServiceProfile) -> MetricTarget {
    MetricTarget {
        kind: "Service",
        name: service.name.clone(),
    }
}