//! Un disque s'en va, ou revient (M-PRJ-13). Ce qu'il porte se tait et reste dans le projet ; plus rien n'est ouvert dessous. Rien de
//! cela n'est un geste : ni annulation, ni projet modifié.

use crate::commands::{Answer, done};
use crate::language::{Text, say};
use crate::session::Session;
use objekat_api::{Command, Event, Param, Params, Registry, Undo};
use objekat_systeme::disque_de;
use objekat_systeme::disques::{self, est_ferme, est_monte, ouverts_sous};
use serde_json::{Value, json};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Le système attend notre réponse au plus ça ; nous, que nos fichiers se ferment.
const REPONSE: Duration = Duration::from_secs(2);
const FERMETURE: Duration = Duration::from_millis(1500);
/// Un disque encore là après ça n'a pas été éjecté.
const PARTI: Duration = Duration::from_secs(5);

enum Avis {
    Part(PathBuf, Sender<Option<String>>),
    Bouge,
}

/// Un disque dont on n'ouvre plus rien.
struct Ferme {
    volume: PathBuf,
    /// Des sons lus par un lien, hors de lui en apparence.
    detours: Vec<PathBuf>,
    depuis: Instant,
    /// On l'a vu absent.
    parti: bool,
    /// Lâché pendant que le projet montré s'en servait.
    lache: bool,
}

#[derive(Default)]
pub struct Disques {
    avis: Option<Receiver<Avis>>,
    de_la: Option<Sender<Avis>>,
    fermes: Vec<Ferme>,
    derniere: Arc<Mutex<Value>>,
}

struct Oreille {
    vers: Sender<Avis>,
    reveil: Sender<Event>,
}

impl disques::Ecoute for Oreille {
    fn part(&self, volume: PathBuf) -> Option<String> {
        let (repond, reponse) = channel();
        self.vers.send(Avis::Part(volume, repond)).ok()?;
        self.reveil.send(Event::Woken).ok()?;
        reponse.recv_timeout(REPONSE).ok()?
    }

    fn bouge(&self) {
        let _ = self.vers.send(Avis::Bouge);
        let _ = self.reveil.send(Event::Woken);
    }
}

impl Disques {
    pub fn suivre(&mut self, reveil: Sender<Event>) {
        let (vers, avis) = channel();
        (self.avis, self.de_la) = (Some(avis), Some(vers.clone()));
        disques::suivre(Oreille { vers, reveil });
    }

    /// Un autre projet est là : il n'a rien lâché.
    pub fn oublier(&mut self) {
        self.fermes.iter_mut().for_each(|f| f.lache = false);
    }

    fn appliquer(&self) {
        disques::fermer(self.fermes.iter().flat_map(|f| f.detours.iter().chain([&f.volume]).cloned()).collect());
    }
}

/// Ce que le système a dit depuis la dernière fois.
pub fn entendre(s: &mut Session) {
    while let Some(avis) = s.disques.avis.as_ref().and_then(|a| a.try_recv().ok()) {
        match avis {
            Avis::Part(volume, reponse) => part(s, &volume, reponse),
            Avis::Bouge => bouge(s),
        }
    }
}

/// Les sons du projet montré qui sont sur ce disque, même par un lien.
fn dessus(s: &Session, volume: &Path) -> Vec<PathBuf> {
    let sons = s.project.sons();
    let ici = |c: &Path| c.starts_with(volume) || c.canonicalize().is_ok_and(|c| c.starts_with(volume));
    sons.into_keys().map(PathBuf::from).filter(|c| !est_ferme(c) && c.exists() && ici(c)).collect()
}

fn part(s: &mut Session, volume: &Path, reponse: Sender<Option<String>>) {
    let debut = Instant::now();
    let sons = dessus(s, volume);
    let dire = move |decision: &str, raison: Option<&str>, volume: &Path| json!({"volume": volume, "decision": decision, "reason": raison, "ms": debut.elapsed().as_millis() as u64});
    if sons.is_empty() {
        *s.disques.derniere.lock().unwrap() = dire("nothing_to_do", None, volume);
        let _ = reponse.send(None);
        return;
    }
    if s.export.is_some() {
        let raison = say(s.language, Text::EjectExport, &[]);
        *s.disques.derniere.lock().unwrap() = dire("refused", Some(&raison), volume);
        let _ = reponse.send(Some(format!("OBJEKAT : {raison}")));
        return;
    }
    let detours = sons.into_iter().filter(|c| !c.starts_with(volume)).collect();
    s.disques.fermes.retain(|f| f.volume != volume);
    s.disques.fermes.push(Ferme { volume: volume.into(), detours, depuis: debut, parti: false, lache: true });
    relire(s);
    // Le lecteur lâche les fichiers sur son propre fil : on l'attend ailleurs, le projet reste libre.
    let (derniere, volume) = (s.disques.derniere.clone(), volume.to_owned());
    let suite = s.disques.de_la.clone().zip(s.events.clone());
    std::thread::spawn(move || {
        while ouverts_sous(&volume) > 0 && debut.elapsed() < FERMETURE {
            std::thread::sleep(Duration::from_millis(5));
        }
        *derniere.lock().unwrap() = dire("released", None, &volume);
        let _ = reponse.send(None);
        std::thread::sleep(PARTI);
        if let Some((vers, reveil)) = suite {
            let _ = vers.send(Avis::Bouge);
            let _ = reveil.send(Event::Woken);
        }
    });
}

/// La lecture reprend le projet avec les seuls fichiers qu'on peut ouvrir.
fn relire(s: &mut Session) {
    s.disques.appliquer();
    s.each_project(|p| p.chercher_les_absents());
    s.ecoute.donne = None;
    s.moved_on_here();
}

fn bouge(s: &mut Session) {
    for f in &mut s.disques.fermes {
        f.parti |= !est_monte(&f.volume);
    }
    let avant: Vec<_> = s.project.absents.keys().cloned().collect();
    s.each_project(|p| p.chercher_les_absents());
    // Ceux qui sont partis sans prévenir, ou qui manquaient déjà à l'ouverture.
    let manquent: BTreeSet<PathBuf> =
        s.project.absents.iter().filter(|(_, disque)| **disque).filter_map(|(c, _)| disque_de(Path::new(c))).collect();
    let neufs: Vec<PathBuf> = manquent.into_iter().filter(|v| !est_ferme(v)).collect();
    let rendu = avant.iter().any(|c| !s.project.absents.contains_key(c));
    if !neufs.is_empty() {
        let lache = |v: &PathBuf| s.project.absents.keys().any(|c| Path::new(c).starts_with(v) && !avant.contains(c));
        let fermes = neufs.into_iter().map(|volume| {
            let lache = lache(&volume);
            Ferme { volume, detours: vec![], depuis: Instant::now(), parti: true, lache }
        });
        let fermes: Vec<_> = fermes.collect();
        s.disques.fermes.extend(fermes);
        relire(s);
    } else if rendu {
        relire(s); // le disque était absent à l'ouverture, et personne ne l'avait fermé
    }
    rendre(s);
}

/// Un disque revenu, ou qui n'est jamais parti.
fn est_la(f: &Ferme) -> bool {
    (f.parti || f.depuis.elapsed() >= PARTI) && est_monte(&f.volume)
}

/// Ce qui est revenu se rouvre ; pendant la lecture, à l'arrêt.
pub fn rendre(s: &mut Session) {
    if s.disques.fermes.is_empty() || s.ecoute.joue {
        return;
    }
    let avant = s.disques.fermes.len();
    s.disques.fermes.retain(|f| !est_la(f));
    if s.disques.fermes.len() != avant {
        relire(s);
    }
}

pub fn all() -> Vec<Command<Session>> {
    vec![Command {
        name: "debug.volume_eject_state",
        summary: "DEBUG, read-only. What the eject bookkeeping holds for `volume` (its mount point, e.g. `/Volumes/NAME`): `released` (ids of the objects OBJEKAT let go of), `pending_restore` (paths of a volume that is back, waiting for the transport to stop), `open_files` (files this process holds open under the volume right now), `last_approval` (the last eject asked: `volume`, `decision` = `nothing_to_do` | `refused` | `released`, `reason`, `ms`; null before the first).",
        params: &[Param {
            name: "volume",
            kind: "string",
            required: true,
            doc: "Mount point of the volume, e.g. /Volumes/NAME.",
        }],
        undo: Undo::None,
        run: etat,
    }]
}

fn etat(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let volume = Path::new(p.str("volume")?);
    let (mut laches, mut attendent) = (vec![], BTreeSet::new());
    if let Some(f) = s.disques.fermes.iter().find(|f| f.volume == volume) {
        let (revenu, lache) = (est_la(f), f.lache);
        let dessous = |c: &str| Path::new(c).starts_with(volume) || f.detours.iter().any(|d| d == Path::new(c));
        s.project.doc.parcourir(&mut |o| {
            if let Some(c) = o.clip().filter(|c| dessous(&c.file_path)) {
                laches.extend(lache.then(|| o.id.to_string()));
                attendent.extend(revenu.then(|| c.file_path.clone()));
            }
        });
    }
    let derniere = s.disques.derniere.lock().unwrap().clone();
    done(json!({"volume": volume, "released": laches, "pending_restore": attendent, "open_files": ouverts_sous(volume),
        "last_approval": derniere}))
}
