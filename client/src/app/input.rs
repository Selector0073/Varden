use super::{App, MetricTarget, Page, service_target};
use crate::validators::{self, FormKind, FormState};
use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use ratatui::layout::Position;

impl App {
    pub(crate) fn handle_key(&mut self, code: KeyCode, modifiers: KeyModifiers) -> bool {
        if self.form.is_some() {
            self.handle_form_key(code);
            return false;
        }
        if code == KeyCode::Char('q')
            || (code == KeyCode::Char('c') && modifiers.contains(KeyModifiers::CONTROL))
        {
            return true;
        }

        if self.popup_target.is_some() {
            match code {
                KeyCode::Esc => self.popup_target = None,
                KeyCode::Up | KeyCode::Char('k') => self.popup_selected = 0,
                KeyCode::Down | KeyCode::Char('j') => self.popup_selected = 1,
                KeyCode::Enter => self.activate_popup(),
                _ => {}
            }
            return false;
        }

        match code {
            KeyCode::Esc if self.page == Page::Metrics && self.metric_target.is_some() => {
                self.metric_target = None;
                self.selected = 0;
            }
            KeyCode::Esc => return true,
            KeyCode::Char('?') => self.show_help = !self.show_help,
            KeyCode::Char('a') if self.page == Page::Servers => {
                self.notice = None;
                self.form = Some(FormState::server());
            }
            KeyCode::Char('a') if self.page == Page::Services => {
                self.notice = None;
                if self.profiles.is_empty() {
                    self.notice = Some("Add a server profile first".into());
                } else {
                    self.form = Some(FormState::service());
                }
            }
            KeyCode::Char('c') if self.page == Page::Servers => self.connect_selected(),
            KeyCode::Char('d') if self.page == Page::Servers && self.session.is_some() => {
                self.disconnect();
            }
            KeyCode::Char(c @ '1'..='5') => {
                self.page = Page::ALL[(c as usize) - ('1' as usize)];
                self.selected = 0;
                if c == '5' {
                    self.metric_target = None;
                }
            }
            KeyCode::Up | KeyCode::Char('k') => self.move_selection(-1),
            KeyCode::Down | KeyCode::Char('j') => self.move_selection(1),
            KeyCode::Enter => self.open_selected_popup(),
            _ => {}
        }
        false
    }

    fn handle_form_key(&mut self, code: KeyCode) {
        if code == KeyCode::Esc {
            self.form = None;
            return;
        }
        if matches!(code, KeyCode::Tab | KeyCode::Enter) {
            let done = self
                .form
                .as_ref()
                .is_some_and(|form| form.active + 1 == form.fields.len());
            if done {
                validators::submit_form(self);
            } else if let Some(form) = self.form.as_mut() {
                form.active += 1;
                form.error = None;
            }
            return;
        }
        let profile_count = self.profiles.len();
        let Some(form) = self.form.as_mut() else {
            return;
        };
        match code {
            KeyCode::BackTab => {
                form.active = form.active.saturating_sub(1);
                form.error = None;
            }
            KeyCode::Backspace => {
                if !(form.kind == FormKind::Service && form.active == 0) {
                    form.fields[form.active].pop();
                }
            }
            KeyCode::Left | KeyCode::Right
                if form.kind == FormKind::Service && form.active == 0 =>
            {
                let len = profile_count;
                if len > 0 {
                    let current = form.fields[0].parse::<usize>().unwrap_or(0).min(len - 1);
                    let next = if code == KeyCode::Right {
                        (current + 1) % len
                    } else {
                        (current + len - 1) % len
                    };
                    form.fields[0] = next.to_string();
                }
            }
            KeyCode::Char(c)
                if !c.is_control() && !(form.kind == FormKind::Service && form.active == 0) =>
            {
                form.fields[form.active].push(c);
            }
            _ => {}
        }
    }

    fn open_selected_popup(&mut self) {
        self.popup_target = match self.page {
            Page::Servers if self.selected < self.profiles.len() => {
                let profile = &self.profiles[self.selected];
                Some(MetricTarget {
                    kind: "Server",
                    name: profile.name.clone(),
                })
            }
            Page::Services if self.selected < self.services.len() => {
                Some(service_target(&self.services[self.selected]))
            }
            Page::Metrics => {
                let server_count = self.profiles.len();
                if self.selected < server_count {
                    let profile = &self.profiles[self.selected];
                    self.metric_target = Some(MetricTarget {
                        kind: "Server",
                        name: profile.name.clone(),
                    });
                } else if let Some(service) = self.services.get(self.selected - server_count) {
                    self.metric_target = Some(service_target(service));
                }
                None
            }
            _ => None,
        };
        self.popup_selected = 0;
    }

    fn activate_popup(&mut self) {
        if self.popup_selected == 0
            && let Some(target) = self.popup_target.take()
        {
            self.metric_target = Some(target);
            self.page = Page::Metrics;
            self.selected = 0;
            return;
        }
        self.popup_target = None;
    }

    fn move_selection(&mut self, delta: isize) {
        let count = match self.page {
            Page::Servers => self.profiles.len(),
            Page::Services => self.services.len(),
            Page::Metrics => self.profiles.len() + self.services.len(),
            _ => return,
        };
        if count == 0 {
            self.selected = 0;
            return;
        }
        self.selected = (self.selected as isize + delta).clamp(0, count as isize - 1) as usize;
    }

    pub(crate) fn handle_mouse(&mut self, event: crossterm::event::MouseEvent) {
        if self.form.is_some() {
            if let MouseEventKind::Down(MouseButton::Left) = event.kind {
                let position = Position::new(event.column, event.row);
                if self.form_area.is_some_and(|area| !area.contains(position)) {
                    self.form = None;
                } else if self
                    .form_save_area
                    .is_some_and(|area| area.contains(position))
                {
                    validators::submit_form(self);
                } else if let Some(area) = self.form_fields_area
                    && area.contains(position)
                    && let Some(form) = self.form.as_mut()
                {
                    form.active = (event.row - area.y) as usize;
                }
            }
            if self.form.is_some() {
                return;
            }
        }
        if self.popup_target.is_some() {
            if let MouseEventKind::Down(MouseButton::Left) = event.kind {
                let position = Position::new(event.column, event.row);
                if let Some(actions) = self.popup_actions_area {
                    if actions.contains(position) {
                        self.popup_selected = (event.row - actions.y) as usize;
                        self.activate_popup();
                    } else {
                        self.popup_target = None;
                    }
                }
            }
            return;
        }

        match event.kind {
            MouseEventKind::ScrollUp => self.move_selection(-1),
            MouseEventKind::ScrollDown => self.move_selection(1),
            MouseEventKind::Down(MouseButton::Left) => {
                let position = Position::new(event.column, event.row);
                if self.nav_area.contains(position) && event.row > self.nav_area.y {
                    let row = event.row.saturating_sub(self.nav_area.y + 1) as usize;
                    if row < Page::ALL.len() {
                        self.page = Page::ALL[row];
                        self.selected = 0;
                        if self.page == Page::Metrics {
                            self.metric_target = None;
                        }
                    }
                } else if let Some(area) = self.list_area
                    && area.contains(position)
                    && event.row >= self.list_start_y
                {
                    let row = (event.row - self.list_start_y) as usize;
                    let count = if self.page == Page::Servers {
                        self.profiles.len()
                    } else {
                        self.services.len()
                    };
                    if row < count {
                        self.selected = row;
                        self.open_selected_popup();
                    }
                }
            }
            _ => {}
        }
    }
}
