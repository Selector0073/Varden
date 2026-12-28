#![forbid(unsafe_code)]

mod app;
mod backend;
mod session;
mod ui;
mod validators;

use std::{error::Error, io, time::Duration};

use crossterm::{
    event::{self, Event, KeyEventKind},
    execute,
    terminal::{EnterAlternateScreen, LeaveAlternateScreen, disable_raw_mode, enable_raw_mode},
};
use ratatui::{Terminal, backend::CrosstermBackend};

use app::App;
use ui::draw;

type AppResult<T> = Result<T, Box<dyn Error>>;

fn main() -> AppResult<()> {
    // A headless check that the shipped binary really reaches an arbiter. It runs
    // before any terminal setup so it can be used from a script or a test.
    if let Some(target) = probe_target() {
        return probe(&target);
    }

    enable_raw_mode()?;
    let mut stdout = io::stdout();
    if let Err(error) = execute!(
        stdout,
        EnterAlternateScreen,
        crossterm::event::EnableMouseCapture
    ) {
        let _ = disable_raw_mode();
        return Err(error.into());
    }

    let backend = CrosstermBackend::new(stdout);
    let mut terminal = match Terminal::new(backend) {
        Ok(terminal) => terminal,
        Err(error) => {
            let _ = execute!(
                io::stdout(),
                LeaveAlternateScreen,
                crossterm::event::DisableMouseCapture
            );
            let _ = disable_raw_mode();
            return Err(error.into());
        }
    };
    let result = run_app(&mut terminal);

    let restore = restore_terminal(&mut terminal);
    result?;
    restore?;
    Ok(())
}

fn restore_terminal(terminal: &mut Terminal<CrosstermBackend<io::Stdout>>) -> AppResult<()> {
    let screen_result = execute!(
        terminal.backend_mut(),
        LeaveAlternateScreen,
        crossterm::event::DisableMouseCapture
    );
    let raw_mode_result = disable_raw_mode();
    terminal.show_cursor()?;
    screen_result?;
    raw_mode_result?;
    Ok(())
}

fn run_app(terminal: &mut Terminal<CrosstermBackend<io::Stdout>>) -> AppResult<()> {
    let mut app = App::default();
    loop {
        terminal.draw(|frame| draw(frame, &mut app))?;
        if event::poll(Duration::from_millis(200))? {
            match event::read()? {
                Event::Key(key) if key.kind == KeyEventKind::Press => {
                    if app.handle_key(key.code, key.modifiers) {
                        break;
                    }
                }
                Event::Mouse(mouse) => app.handle_mouse(mouse),
                _ => {}
            }
        }
    }
    Ok(())
}
/// The `--probe HOST:PORT` target, if that flag was passed.
fn probe_target() -> Option<String> {
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--probe" => return args.next(),
            other if other.starts_with("--probe=") => {
                return Some(other["--probe=".len()..].to_owned());
            }
            _ => {}
        }
    }
    None
}

/// Connect, print what the arbiter advertised, and exit.
///
/// This exercises the same `session::Session` the TUI uses, so a passing probe is
/// evidence the shipped binary speaks the protocol -- not just that the library
/// compiles.
fn probe(target: &str) -> AppResult<()> {
    let (host, port) = target
        .rsplit_once(':')
        .ok_or_else(|| format!("expected HOST:PORT, got {target:?}"))?;
    let port: u16 = port
        .parse()
        .map_err(|_| format!("bad port in {target:?}"))?;

    let mut session = session::Session::open(host, port)?;
    println!("server:  {}", session.server());
    println!("peer:    {}", session.peer_id());
    println!("address: {}", session.address());
    println!("commands: {}", session.commands().len());
    for name in session.commands() {
        println!("  {name}");
    }
    let config = session.config()?;
    println!("conf.read: {} bytes", config.len());
    Ok(())
}
