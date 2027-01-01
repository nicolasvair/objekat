//! Ce qui change d'un système à l'autre : le dossier de l'app, l'adresse de l'API (M-APP-13), l'arrêt demandé, la langue.
//!
//! Aucune dépendance : les quelques fonctions du système que `std` n'offre pas sont déclarées dans `os.rs`.

mod address;
mod folder;
mod os;
mod signal;

pub use address::{Endpoint, Stream};
pub use folder::app_folder;
pub use os::{random, ui_languages};
pub use signal::on_stop;
