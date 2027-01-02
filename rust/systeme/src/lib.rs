//! Ce qui change d'un système à l'autre : le dossier de l'app, l'adresse de l'API (M-APP-13), l'arrêt demandé, la langue,
//! le dossier suivi et les disques (M-PRJ-01, 11).
//!
//! Aucune dépendance : les quelques fonctions du système que `std` n'offre pas sont déclarées dans `os.rs`.

mod address;
pub mod disques;
mod folder;
mod os;
mod signal;
mod suivi;

pub use address::{Endpoint, Stream};
pub use folder::app_folder;
pub use os::{random, ui_languages};
pub use signal::on_stop;
pub use suivi::{Ancre, Ou, disque_absent, disque_de, meme_fichier};
