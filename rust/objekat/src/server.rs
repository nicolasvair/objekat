use objekat_api::{Event, Request, converse};
use objekat_systeme::{Endpoint, app_folder};
use std::path::Path;
use std::sync::Arc;
use std::sync::mpsc::{Sender, channel};
use std::thread::{Builder, sleep};
use std::time::Duration;

/// Ouvre l'adresse et sert chaque client sur son fil ; les requêtes partent toutes vers `events`, donc vers le fil du modèle.
pub fn start(wanted: Option<&str>, events: Sender<Event>) -> Result<Arc<Endpoint>, String> {
    let endpoint = Arc::new(Endpoint::open(&app_folder(), wanted.map(Path::new))?);
    eprintln!("[API] command server listening on {}", endpoint.path().display());
    let shared = endpoint.clone();
    Builder::new().name("api".into()).spawn(move || accept(shared, events)).map_err(|e| e.to_string())?;
    Ok(endpoint)
}

fn accept(endpoint: Arc<Endpoint>, events: Sender<Event>) {
    loop {
        let Ok(mut stream) = endpoint.accept() else {
            sleep(Duration::from_millis(100)); // trop de fichiers ouverts : attendre, sans tourner à vide
            continue;
        };
        let (endpoint, events) = (endpoint.clone(), events.clone());
        let client = move || {
            if endpoint.greet(&mut stream).is_err() {
                return;
            }
            let _ = converse(stream, |body| {
                let (reply, answer) = channel();
                events.send(Event::Request(Request { body, reply })).ok()?;
                answer.recv().ok()
            });
        };
        if let Err(e) = Builder::new().name("client".into()).spawn(client) {
            eprintln!("[API] client refused: {e}");
        }
    }
}
