use ratatui::{
    layout::Rect,
    style::{Color, Style},
    text::Line,
    widgets::{Block, Borders},
};

pub(super) fn panel(title: &'static str) -> Block<'static> {
    Block::default()
        .title(title)
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::DarkGray))
}

pub(super) fn field_line(index: usize, label: &str, value: &str, active: usize) -> Line<'static> {
    let marker = if index == active { ">" } else { " " };
    let style = if index == active {
        Style::default()
            .fg(Color::Cyan)
            .add_modifier(ratatui::style::Modifier::BOLD)
    } else {
        Style::default().fg(Color::White)
    };
    Line::styled(format!("{marker} {label}: {value}"), style)
}

pub(super) fn centered_popup(area: Rect, width: u16, height: u16) -> Rect {
    Rect::new(
        area.x + (area.width - width) / 2,
        area.y + (area.height - height) / 2,
        width,
        height,
    )
}

pub(super) fn wrapped_rows(error: Option<&str>, width: u16) -> usize {
    error.map_or(0, |text| {
        text.chars()
            .count()
            .div_ceil(width.saturating_sub(6).max(1) as usize)
    })
}
