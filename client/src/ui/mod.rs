use ratatui::{
    Frame,
    layout::{Constraint, Direction, Layout, Rect},
    style::{Color, Modifier, Style},
    text::{Line, Span},
    widgets::{Block, Borders, Clear, Paragraph},
};

use crate::app::{App, MetricTarget, Page};

mod components;
mod forms;
mod pages;

const MIN_TERMINAL_WIDTH: u16 = 76;
const MIN_TERMINAL_HEIGHT: u16 = 22;

pub(crate) fn draw(frame: &mut Frame, app: &mut App) {
    let area = frame.area();
    app.list_area = None;
    app.popup_actions_area = None;
    app.form_fields_area = None;
    app.form_save_area = None;
    app.form_area = None;
    // Stop before laying out the panels when the terminal cannot fit their minimum sizes.
    if area.width < MIN_TERMINAL_WIDTH || area.height < MIN_TERMINAL_HEIGHT {
        frame.render_widget(
            Paragraph::new("Terminal too small. Resize to at least 76 x 22.")
                .style(Style::default().fg(Color::Gray))
                .alignment(ratatui::layout::Alignment::Center),
            area,
        );
        return;
    }

    let root = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(1), Constraint::Length(1)])
        .split(area);
    let body = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Length(22), Constraint::Min(40)])
        .split(root[0]);
    render_sidebar(frame, app, body[0]);
    render_page(frame, app, body[1]);
    render_footer(frame, root[1], app);
    // A form is the topmost modal, so render it instead of the action popup when both exist.
    if app.form.is_some() {
        // Borrow the form for reading and its layout slots for writing as separate App fields.
        // This lets the renderer reuse the existing form value without cloning it every frame.
        let App {
            form,
            profiles,
            form_area,
            form_fields_area,
            form_save_area,
            ..
        } = app;
        // Re-check the optional field after splitting App into disjoint field borrows.
        if let Some(form) = form.as_ref() {
            forms::render(
                frame,
                area,
                form,
                profiles,
                form_area,
                form_fields_area,
                form_save_area,
            );
        }
    // Only show the action popup when there is no form modal.
    } else if app.popup_target.is_some() {
        // Borrow the selected target and update the popup hit area independently; no target clone
        // is needed just to render the same popup again on the next frame.
        let App {
            popup_target,
            popup_selected,
            popup_actions_area,
            ..
        } = app;
        // Re-check the optional target after splitting the App field borrows.
        if let Some(target) = popup_target.as_ref() {
            render_action_popup(frame, area, target, *popup_selected, popup_actions_area);
        }
    }
}

fn render_action_popup(
    frame: &mut Frame,
    area: Rect,
    target: &MetricTarget,
    selected: usize,
    actions_area: &mut Option<Rect>,
) {
    let width = 46.min(area.width.saturating_sub(4));
    let height = 8.min(area.height.saturating_sub(4));
    let popup = Rect::new(
        area.x + (area.width - width) / 2,
        area.y + (area.height - height) / 2,
        width,
        height,
    );
    let block = Block::default()
        .title(format!("{}: {}", target.kind, target.name))
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Cyan));
    let inner = block.inner(popup);
    *actions_area = Some(Rect::new(
        inner.x,
        inner.y.saturating_add(2),
        inner.width,
        2,
    ));

    let action = |index: usize, label: &'static str| {
        let marker = if selected == index { "> " } else { "  " };
        let style = if selected == index {
            Style::default()
                .fg(Color::Cyan)
                .add_modifier(Modifier::BOLD)
        } else {
            Style::default().fg(Color::White)
        };
        Line::styled(format!("{marker}{label}"), style)
    };
    let content = Paragraph::new(vec![
        Line::raw("Choose an action"),
        Line::raw(""),
        action(0, "View metrics"),
        action(1, "Close"),
    ])
    .block(block);

    frame.render_widget(Clear, popup);
    frame.render_widget(content, popup);
}

fn render_sidebar(frame: &mut Frame, app: &mut App, area: Rect) {
    app.nav_area = area;
    let mut lines = vec![Line::styled("WORKSPACE", Style::default().fg(Color::Gray))];
    for page in Page::ALL {
        let active = page == app.page;
        let marker = if active { "> " } else { "  " };
        let style = if active {
            Style::default()
                .fg(Color::Cyan)
                .add_modifier(Modifier::BOLD)
        } else {
            Style::default().fg(Color::White)
        };
        lines.push(Line::from(vec![
            Span::styled(format!("{marker}{}", page.title()), style),
            Span::styled(
                format!("  {}", page.shortcut()),
                Style::default().fg(Color::Gray),
            ),
        ]));
    }
    lines.push(Line::raw(""));
    lines.push(Line::styled("CONNECTION", Style::default().fg(Color::Gray)));
    lines.push(Line::raw(format!(
        "* {} servers available",
        app.profiles.len()
    )));
    lines.push(Line::styled(
        "Agent data unavailable",
        Style::default().fg(Color::Gray),
    ));
    frame.render_widget(Paragraph::new(lines), area);
}

fn render_page(frame: &mut Frame, app: &mut App, area: Rect) {
    pages::render_page(frame, app, area);
}

fn render_footer(frame: &mut Frame, area: Rect, app: &App) {
    let mut text = if app.show_help {
        "1-5 navigate | Up/Down select | Enter actions | ? close help | q quit".to_string()
    } else {
        let add = if matches!(app.page, Page::Servers | Page::Services) {
            "   a add"
        } else {
            ""
        };
        format!("1-5 navigate   Up/Down select   Enter actions{add}   ? help   q quit")
    };
    if let Some(notice) = &app.notice {
        text.push_str("   |   ");
        text.push_str(notice);
    }
    frame.render_widget(
        Paragraph::new(text).style(Style::default().fg(Color::Gray)),
        area,
    );
}
