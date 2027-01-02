//! Objekat. Lot 1 du portage : sans fenêtre, lire et écrire un projet par l'API (docs/portage/lot-1.md).

mod arguments;
mod cables;
mod cartes;
mod chaines;
mod clavier;
mod commands;
mod commentaires;
mod contenu;
mod courbes;
mod disques;
mod ecoute;
mod envois;
mod etages;
mod export;
mod fichiers;
mod gestes;
mod groupes;
mod inspection;
mod instruments;
mod lacher;
mod language;
mod largeurs;
mod liens;
mod marques;
mod mesures;
mod modifies;
mod objets;
mod onglets;
mod places;
mod plugins;
mod presse;
mod projet;
mod reglages;
mod server;
mod session;
mod solo;
mod stems;
mod temoins;
mod temps;
mod verrous;

use arguments::Arguments;
use objekat_api::{Event, Host, Registry};
use session::Session;
use std::path::Path;
use std::process::ExitCode;
use std::sync::Mutex;
use std::sync::mpsc::channel;

/// Ce que les plugins et la carte ont pour se fermer.
const DELAI_D_ARRET: std::time::Duration = std::time::Duration::from_secs(5);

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
        if let Err(why) = session.adopt(session.read(&path, false)) {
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
    session.address = endpoint.path().display().to_string();
    let stop = events.clone();
    if let Err(e) = objekat_systeme::on_stop(move || drop(stop.send(Event::Stop))) {
        eprintln!("signals: {e}");
    }
    session.disques.suivre(events.clone());
    let reveil = Mutex::new(events.clone());
    session.plugins.prevenir(move || drop(reveil.lock().map(|r| r.send(Event::Woken))));
    // Les plugins et les vraies cartes ont besoin du fil principal : le modèle passe sur un autre.
    objekat_son::fil::avec_le_fil_principal(move || {
        if arguments.flag("no-audio") {
            // Elle l'emporte sur la carte simulée.
        } else if arguments.flag("virtual-audio") || arguments.value("virtual-audio").is_some() {
            session.ecoute.simuler(arguments.value("virtual-audio").unwrap_or_default(), events);
        } else {
            session.ecoute.brancher(&reglages::audio(), events);
        }
        session.moved_on();
        objekat_api::run(&mut session, &Registry::new(commands::all()), &inbox);
        endpoint.remove_file();
        // Un plugin peut tenir le fil principal sans fin (une alerte à lui) : on finit quand même.
        std::thread::spawn(|| {
            std::thread::sleep(DELAI_D_ARRET);
            std::process::exit(0);
        });
    });
    ExitCode::SUCCESS
}
