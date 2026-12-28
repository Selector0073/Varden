use crate::{app::App, ui::components::panel};
use ratatui::{
    Frame,
    layout::{Constraint, Rect},
    style::{Color, Modifier, Style},
    widgets::{Block, Borders, Paragraph, Row, Table},
};

// Current problem: this page has no remote data and must not present mock samples as live.
// Once the collector INSERT works, `metric.get` can supply these rows -- but it returns every
// retained point with no time-range or limit argument, so the page needs paging first.
pub(super) fn render_metrics(frame: &mut Frame, app: &mut App, area: Rect) {
    if app.metric_target.is_none() {
        let block = panel("SELECT A SERVER OR SERVICE");
        let inner = block.inner(area);
        app.list_area = Some(inner);
        app.list_start_y = inner.y.saturating_add(1);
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
            rows.push(Row::new([server.name.as_str(), "Server"]).style(style));
        }
        let service_offset = app.profiles.len();
        for (index, service) in app.services.iter().enumerate() {
            let style = if service_offset + index == app.selected {
                Style::default()
                    .fg(Color::Cyan)
                    .add_modifier(Modifier::BOLD)
            } else {
                Style::default()
            };
            rows.push(Row::new([service.name.as_str(), "Service"]).style(style));
        }
        frame.render_widget(
            Table::new(
                rows,
                [Constraint::Percentage(70), Constraint::Percentage(30)],
            )
            .header(Row::new(["NAME", "TYPE"]).style(Style::default().fg(Color::Cyan)))
            .block(block),
            area,
        );
        return;
    }
    let target_name = app
        .metric_target
        .as_ref()
        .map(|target| format!("{} METRICS", target.name.to_uppercase()))
        .unwrap_or_else(|| "RESOURCE USAGE".to_string());
    frame.render_widget(
        Paragraph::new(
            "Live metrics are not available until the agent metrics API is implemented.",
        )
        .style(Style::default().fg(Color::Gray))
        .block(Block::default().title(target_name).borders(Borders::ALL)),
        area,
    );
}
