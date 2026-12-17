use crate::{app::App, ui::components::panel};
use ratatui::{
    Frame,
    layout::{Constraint, Rect},
    style::{Color, Modifier, Style},
    widgets::{Cell, Row, Table},
};

pub(super) fn render_servers(frame: &mut Frame, app: &mut App, area: Rect) {
    let block = panel("SERVERS");
    let inner = block.inner(area);
    app.list_area = Some(inner);
    app.list_start_y = inner.y.saturating_add(1);
    if app.profiles.is_empty() {
        frame.render_widget(
            ratatui::widgets::Paragraph::new(
                "Server data is unavailable until the Arbiter gRPC API is connected.",
            )
            .style(Style::default().fg(Color::Gray))
            .block(block),
            area,
        );
        return;
    }
    let mut rows = Vec::new();
    for (index, server) in app.profiles.iter().enumerate() {
        let selected = index == app.selected;
        let style = if selected {
            Style::default()
                .fg(Color::Cyan)
                .add_modifier(Modifier::BOLD)
        } else {
            Style::default()
        };
        rows.push(
            Row::new(vec![
                Cell::from(server.name.as_str()),
                Cell::from("-"),
                Cell::from("-"),
                Cell::from("Available"),
            ])
            .style(style),
        );
    }
    let table = Table::new(
        rows,
        [
            Constraint::Length(18),
            Constraint::Length(7),
            Constraint::Length(7),
            Constraint::Min(12),
        ],
    )
    .header(Row::new(["SERVER", "CPU", "RAM", "STATUS"]).style(Style::default().fg(Color::Cyan)))
    .block(block);
    frame.render_widget(table, area);
}