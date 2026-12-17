use crate::ui::components::panel;
use ratatui::{
    Frame,
    layout::Rect,
    style::{Color, Style},
    widgets::Paragraph,
};

// Current problem: Arbiter can deliver/queue notifications but has no event-history read API.
// Add a server-side listing operation and gRPC response before replacing this placeholder.
pub(super) fn render_activity(frame: &mut Frame, area: Rect) {
    let lines = "Activity history is not available yet. Events will appear here when the agent API provides them.";
    frame.render_widget(
        Paragraph::new(lines)
            .style(Style::default().fg(Color::Gray))
            .block(panel("ACTIVITY (NOT IMPLEMENTED)")),
        area,
    );
}