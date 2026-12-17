use ratatui::{
    Frame,
    layout::{Constraint, Direction, Layout, Rect},
    style::{Color, Modifier, Style},
    text::Line,
    widgets::Paragraph,
};

use crate::app::{App, Page};

pub(super) fn render_page(frame: &mut Frame, app: &mut App, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(3), Constraint::Min(1)])
        .split(area);
    let (subtitle, title) = match app.page {
        Page::Overview => (
            "Here is what is happening across your infrastructure.",
            "Infrastructure overview",
        ),
        Page::Servers => (
            "Server data is unavailable until the Arbiter gRPC API is connected.",
            "Servers",
        ),
        Page::Services => (
            "Managed by the remote systemd agent. Press a to add.",
            "Services",
        ),
        Page::Activity => (
            "A timeline of changes across your infrastructure.",
            "Activity",
        ),
        Page::Metrics => (
            "Select a server or service and press Enter to view its metrics.",
            "Metrics",
        ),
    };
    frame.render_widget(
        Paragraph::new(vec![
            Line::styled(
                title,
                Style::default()
                    .fg(Color::White)
                    .add_modifier(Modifier::BOLD),
            ),
            Line::styled(subtitle, Style::default().fg(Color::Gray)),
        ]),
        chunks[0],
    );

    match app.page {
        Page::Overview => overview::render_overview(frame, app, chunks[1]),
        Page::Servers => servers::render_servers(frame, app, chunks[1]),
        Page::Services => services::render_services(frame, app, chunks[1]),
        Page::Activity => activity::render_activity(frame, chunks[1]),
        Page::Metrics => metrics::render_metrics(frame, app, chunks[1]),
    }
}

mod activity;
mod metrics;
mod overview;
mod servers;
mod services;