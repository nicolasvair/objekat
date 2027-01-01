//! L'API de commandes : une requête JSON par ligne, une réponse JSON par ligne. Contrat : `command_api.md`.
//!
//! Un seul fil touche au modèle : celui qui appelle [`run`]. Chaque client a le sien ([`converse`]), qui lit, décode et
//! écrit ; une grosse réponse ne retient donc pas le modèle.

mod error;
mod jobs;
mod lines;
mod params;
mod registry;
mod run;
mod runtime;

pub use error::{Code, Error};
pub use jobs::Jobs;
pub use lines::converse;
pub use params::Params;
pub use registry::{Command, Host, Param, Progress, Registry, Step, Task, Undo};
pub use run::{Event, Request, run};
