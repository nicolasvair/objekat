//! Objekat. Lot 0 du portage : sans fenêtre, un projet vide, l'API (docs/portage/lot-0.md).

mod arguments;
mod commands;
mod language;
mod server;
mod session;

use arguments::Arguments;
use objekat_api::{Event, Registry};
use session::Session;
use std::process::ExitCode;
use std::sync::mpsc::channel;

fn main() -> ExitCode {
    let arguments = Arguments::new(std::env::args().skip(1));
    // Codes de sortie : command_api.md. 2 = on ne peut pas servir ce qui est demandé.
    let refuse = |why: String| {
        eprintln!("{why}");
        ExitCode::from(2)
    };
    if let Some(name) = arguments.not_ported() {
        return refuse(format!("--{name}: not available in this version yet"));
    }
    if !arguments.flag("headless") {
        return refuse("no window in this version yet: launch with --headless --api".into());
    }
    if !arguments.flag("api") {
        return refuse("[headless] neither --api nor --exec: nothing to drive, stopping.".into());
    }

    let (events, inbox) = channel();
    let endpoint = match server::start(arguments.value("socket"), events.clone()) {
        Ok(endpoint) => endpoint,
        Err(why) => return refuse(format!("[API] could not start: {why}")),
    };
    if let Err(e) = objekat_systeme::on_stop(move || drop(events.send(Event::Stop))) {
        eprintln!("signals: {e}");
    }
    let mut session = Session::new(language::current(&arguments), !arguments.flag("no-recent"), endpoint.path());
    objekat_api::run(&mut session, &Registry::new(commands::all()), &inbox);
    endpoint.remove_file();
    ExitCode::SUCCESS
}
