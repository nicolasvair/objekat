//! Objekat. Lot 1 du portage : sans fenêtre, lire et écrire un projet par l'API (docs/portage/lot-1.md).

mod arguments;
mod cables;
mod clavier;
mod commands;
mod commentaires;
mod contenu;
mod courbes;
mod ecoute;
mod envois;
mod etages;
mod export;
mod gestes;
mod groupes;
mod lacher;
mod language;
mod marques;
mod objets;
mod onglets;
mod places;
mod presse;
mod projet;
mod server;
mod session;
mod solo;
mod stems;
mod temps;

use arguments::Arguments;
use objekat_api::{Event, Host, Registry};
use session::Session;
use std::path::Path;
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

    let mut session = Session::new(language::current(&arguments), !arguments.flag("no-recent"), Path::new(""));
    if let Some(given) = arguments.value("project") {
        let path = match (given.strip_prefix("~/"), std::env::home_dir()) {
            (Some(rest), Some(home)) => home.join(rest),
            _ => std::path::absolute(given).unwrap_or_else(|_| given.into()),
        };
        if let Err(why) = session.adopt(session.read(&path)) {
            return refuse(format!("[headless] FAILED to open: {} ({why})", path.display()));
        }
        eprintln!("[headless] project opened: {}", path.display());
    }

    let (events, inbox) = channel();
    let endpoint = match server::start(arguments.value("socket"), events.clone()) {
        Ok(endpoint) => endpoint,
        Err(why) => return refuse(format!("[API] could not start: {why}")),
    };
    session.events = Some(events.clone());
    let simulated = arguments.flag("virtual-audio") || arguments.value("virtual-audio").is_some();
    if simulated && !arguments.flag("no-audio") {
        let wanted = arguments.value("virtual-audio").unwrap_or_default();
        session.ecoute.simuler(objekat_son::simulee::Reglage::lire(wanted), Some(events.clone()));
        session.moved_on();
    }
    session.address = endpoint.path().display().to_string();
    if let Err(e) = objekat_systeme::on_stop(move || drop(events.send(Event::Stop))) {
        eprintln!("signals: {e}");
    }
    objekat_api::run(&mut session, &Registry::new(commands::all()), &inbox);
    endpoint.remove_file();
    ExitCode::SUCCESS
}
