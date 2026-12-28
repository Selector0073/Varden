use ratatui::{
    Frame,
    layout::Rect,
    style::{Color, Modifier, Style},
    text::Line,
    widgets::{Block, Borders, Clear, Paragraph, Wrap},
};

use crate::ui::components::{centered_popup, field_line, wrapped_rows};
use crate::validators::FormState;

pub(super) fn render_server_form(
    frame: &mut Frame,
    area: Rect,
    form: &FormState,
    form_area: &mut Option<Rect>,
    form_fields_area: &mut Option<Rect>,
    form_save_area: &mut Option<Rect>,
) {
    let labels = ["Name", "Arbiter host", "Arbiter port"];
    let width = 60.min(area.width.saturating_sub(4));
    // Keep the modal compact so every input remains visible at the minimum terminal height.
    // Long architecture notes made Paragraph wrap and pushed the fields below the popup.
    let info_rows = 3;
    let error_rows = wrapped_rows(form.error.as_deref(), width);
    let height = (info_rows + labels.len() + 2 + error_rows + 2)
        .min(area.height.saturating_sub(2) as usize) as u16;
    let popup = centered_popup(area, width, height);
    *form_area = Some(popup);

    let block = Block::default()
        .title("Add server profile")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Cyan));
    let inner = block.inner(popup);
    let fields_y = inner.y.saturating_add(info_rows as u16);
    *form_fields_area = Some(Rect::new(
        inner.x,
        fields_y,
        inner.width,
        labels.len() as u16,
    ));
    *form_save_area = Some(Rect::new(
        inner.x,
        fields_y.saturating_add(labels.len() as u16 + 1),
        inner.width,
        1,
    ));

    let mut lines = vec![
        Line::styled(
            "Tab/Enter: next field   Backspace: edit   Esc: cancel",
            Style::default().fg(Color::Gray),
        ),
        Line::styled(
            "A server is registered once its arbiter answers the handshake.",
            Style::default().fg(Color::Gray),
        ),
        Line::raw(""),
    ];
    for (index, (label, value)) in labels.iter().zip(&form.fields).enumerate() {
        lines.push(field_line(index, label, value, form.active));
    }
    lines.push(Line::raw(""));
    lines.push(Line::styled(
        "[ Submit ]",
        Style::default()
            .fg(Color::Green)
            .add_modifier(Modifier::BOLD),
    ));
    if let Some(error) = &form.error {
        lines.push(Line::styled(
            error.as_str(),
            Style::default().fg(Color::Red),
        ));
    }

    frame.render_widget(Clear, popup);
    frame.render_widget(
        Paragraph::new(lines).wrap(Wrap { trim: true }).block(block),
        popup,
    );
}
