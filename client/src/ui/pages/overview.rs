use super::activity::render_activity;
use crate::app::App;
use crate::ui::components::panel;
use ratatui::{
    Frame,
    layout::{Constraint, Direction, Layout, Rect},
    style::{Color, Modifier, Style},
    text::Line,
    widgets::{Paragraph, Row, Table},
};

// TODO: replace unavailable placeholders with Arbiter server, service, and alert data once the
// catalog has commands that report them.
pub(super) fn render_overview(frame: &mut Frame, _app: &App, area: Rect) {
    let rows = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(5), Constraint::Min(10)])
        .split(area);
    let cards = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([
            Constraint::Percentage(34),
            Constraint::Percentage(33),
            Constraint::Percentage(33),
        ])
        .split(rows[0]);
    let stats = [
        ("SERVERS", "Unavailable", Color::Green),
        ("SERVICES", "Unavailable", Color::Cyan),
        ("ALERTS", "Unavailable", Color::Yellow),
    ];
    for (area, (label, value, color)) in cards.iter().zip(stats) {
        frame.render_widget(
            Paragraph::new(vec![
                Line::styled(label, Style::default().fg(Color::Gray)),
                Line::styled(
                    value,
                    Style::default().fg(color).add_modifier(Modifier::BOLD),
                ),
            ])
            .block(panel("")),
            *area,
        );
    }
    let recent = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Percentage(57), Constraint::Percentage(43)])
        .split(rows[1]);
    let server_rows = [Row::new([
        "Server data is unavailable until an arbiter session is open.",
        "",
        "",
    ])];
    frame.render_widget(
        Table::new(
            server_rows,
            [
                Constraint::Percentage(48),
                Constraint::Percentage(32),
                Constraint::Percentage(20),
            ],
        )
        .header(Row::new(["SERVER", "ADDRESS", "STATUS"]).style(Style::default().fg(Color::Cyan)))
        .block(panel("SERVERS")),
        recent[0],
    );
    render_activity(frame, recent[1]);
}
