//! `export.run` et `job.*` : rendre le projet dans un fichier, à côté du reste. Version simple (docs/portage/lot-3.md, L3-1) :
//! le Main, en WAV ou en FLAC.

use crate::commands::{Answer, done};
use crate::ecoute::entendu;
use crate::gestes::mauvais;
use crate::language::{Text, say};
use crate::objets::impossible;
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Event, Param, Params, Progress, Registry, Step, Task, Undo};
use objekat_edition::solo::Solo;
use objekat_modele::objet::Genre;
use objekat_modele::{Document, Objet};
use objekat_son::fichiers::Format;
use objekat_son::plan::Plan;
use objekat_son::rendu::{self, Demande, Echec};
use objekat_son::sons::Sons;
use serde_json::{Value, json};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

type R = Registry<Session>;

const RATES: [f64; 4] = [44100.0, 48000.0, 88200.0, 96000.0];

const fn opt(name: &'static str, kind: &'static str, doc: &'static str) -> Param {
    Param { name, kind, required: false, doc }
}

const JOB: Param = Param { name: "id", kind: "string", required: true, doc: "Job identifier." };

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "export.run",
            summary: "Renders the mix to a file (asynchronous). Returns a job_id. This version writes WAV and FLAC only.",
            params: const {
                &[
                    opt("overwrite", "bool", "Required (true) when the file already exists; without it nothing is written."),
                    opt(
                        "allow_missing",
                        "bool",
                        "Required (true) when a sound of the exported range cannot be found (it is silent in the file). Without it nothing is written.",
                    ),
                    opt(
                        "path",
                        "string",
                        "Destination file. The extension is imposed by the format. Default: <project folder>/<project name>.",
                    ),
                    opt("format", "string", "wav or flac (mp3, the default, mp4 and mov are not available in this version yet)."),
                    opt("sample_rate", "number", "44100 (default), 48000, 88200 or 96000."),
                    opt("bit_depth", "int", "16 or 24 (default)."),
                    opt("dithering", "bool", "Dither noise on render (default true)."),
                    opt(
                        "range",
                        "string",
                        "project (default) = all the content; inout = the range between the project's IN/OUT markers.",
                    ),
                    opt("scope", "string", "An alias of `range` (same values). Giving both with different values is refused."),
                    opt(
                        "start",
                        "number|string",
                        "Start. A number = seconds; a string = 'm:ss,cc' (1:30,5) or 'bar:beat:tick' (3:1:0). With `end`, imposes the range and overrides `range`.",
                    ),
                    opt("end", "number|string", "End. See `start`."),
                    opt("set_markers", "bool", "Move the project's IN/OUT markers onto `start`/`end` too (default false)."),
                    opt("background", "bool", "No effect in this version: a render never holds the app."),
                ]
            },
            undo: Undo::None,
            run,
        },
        Command {
            name: "job.status",
            summary: "State of an asynchronous job.",
            params: const { &[JOB] },
            undo: Undo::None,
            run: |s, _, p| done(s.jobs.json(p.str("id")?)?),
        },
        Command {
            name: "job.wait",
            summary: "Waits for an asynchronous job to finish.",
            params: const { &[JOB, opt("timeout_ms", "int", "Waiting budget (default 60000).")] },
            undo: Undo::None,
            run: wait,
        },
        Command {
            name: "job.list",
            summary: "Every job this session knows about.",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| done(json!({"jobs": s.jobs.all()})),
        },
    ]
}

struct Wait {
    id: String,
    timeout: i64,
    end: Option<Instant>,
}

fn wait(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, timeout) = (p.str("id")?.to_owned(), p.opt_int("timeout_ms")?.unwrap_or(60_000).max(0));
    s.jobs.json(&id)?;
    let end = Instant::now().checked_add(Duration::from_millis(timeout as u64));
    Ok(Step::Wait(Box::new(Wait { id, timeout, end })))
}

impl Task<Session> for Wait {
    fn advance(&mut self, s: &mut Session, _: &R, now: Instant) -> Progress {
        match s.jobs.json(&self.id) {
            Ok(job) if job["state"] == "running" => {
                if self.end.is_none_or(|end| now < end) {
                    return Progress::Until(self.end);
                }
                let message = format!("job {} still running after {} ms", self.id, self.timeout);
                Progress::Done(Err(Error::new(Code::Timeout, message).with(job)))
            }
            fini => Progress::Done(fini),
        }
    }
}

// Le rendu

/// Celui qui tourne. Le lâcher l'arrête, et attend qu'il ait rendu la main.
pub struct Export {
    job: u64,
    arret: Arc<AtomicBool>,
    fini: Arc<AtomicBool>,
    fil: Option<JoinHandle<Value>>,
}

impl Drop for Export {
    fn drop(&mut self) {
        self.arret.store(true, Relaxed);
        self.fil.take().map(JoinHandle::join);
    }
}

/// Si le rendu a dit qu'il finissait, son résultat. Autre chose peut nous avoir réveillés : on ne l'attend pas.
pub fn finish(s: &mut Session) {
    let Some(mut export) = s.export.take_if(|e| e.fini.load(Relaxed)) else { return };
    let rendu = export.fil.take().map(JoinHandle::join);
    let echec = Err(Error::new(Code::EngineError, "the render stopped unexpectedly"));
    s.jobs.finish(export.job, rendu.and_then(Result::ok).map_or(echec, Ok));
}

/// Jusqu'où il y a du son. Un bus infini n'a pas de fin à lui : seuls comptent les objets qu'il contient (M-EXP-14).
fn fin_du_contenu(items: &[Arc<Objet>]) -> f64 {
    let fin = |o: &Arc<Objet>| if o.est_bus_infini() { fin_du_contenu(o.enfants()) } else { o.start_time + o.duration };
    items.iter().map(fin).fold(0.0, f64::max)
}

/// Un instant : des secondes, « m:ss,cc », ou « mesure:temps:tick ».
fn instant(p: &Params, cle: &str, doc: &Document) -> Result<f64, Error> {
    let v = p.0.get(cle).unwrap_or(&Value::Null);
    if let Some(t) = v.as_f64() {
        return Ok(t);
    }
    let texte =
        v.as_str().ok_or_else(|| mauvais(format!("parameter '{cle}': a number of seconds or a time string was expected")))?;
    let lu = if texte.matches(':').count() == 2 { doc.carte().lire_timecode(texte) } else { secondes(texte) };
    lu.filter(|t| *t >= 0.0).ok_or_else(|| {
        mauvais(format!("parameter '{cle}': unreadable time ('{texte}'). Expected: seconds, 'm:ss,cc' or 'bar:beat:tick'"))
    })
}

fn secondes(texte: &str) -> Option<f64> {
    let texte = texte.replace(',', ".");
    texte.trim().split(':').try_fold(0.0, |t, x| Some(t * 60.0 + x.parse::<f64>().ok()?))
}

fn etendue(s: &mut Session, p: &Params) -> Result<(f64, f64, bool), Error> {
    let (a, b) = (p.opt_str("scope")?, p.opt_str("range")?);
    if a.zip(b).is_some_and(|(a, b)| !a.eq_ignore_ascii_case(b)) {
        return Err(mauvais("'scope' and 'range' name the same thing and disagree"));
    }
    let voulu = a.or(b).unwrap_or("project").to_lowercase();
    if voulu == "regions" {
        return Err(impossible("exporting regions is not available in this version yet"));
    }
    match (p.0.contains_key("start"), p.0.contains_key("end")) {
        (true, true) => {
            let (de, a) = (instant(p, "start", &s.project.doc)?, instant(p, "end", &s.project.doc)?);
            if a <= de {
                return Err(mauvais("'end' must be beyond 'start'"));
            }
            if p.opt_bool("set_markers")?.unwrap_or(false) {
                s.project.reperes.boucle = Some((de, a.max(de + 0.05)));
            }
            return Ok((de, a, false));
        }
        (false, false) => {}
        _ => return Err(mauvais("'start' and 'end' come as a pair")),
    }
    match voulu.as_str() {
        "project" => {
            let fin = fin_du_contenu(&s.project.doc.items);
            if fin > 0.0 { Ok((0.0, fin, true)) } else { Err(impossible("the project holds no object")) }
        }
        "inout" => match s.project.reperes.boucle {
            Some((de, a)) if a > de => Ok((de, a, false)),
            _ => Err(impossible("no IN/OUT range set — give 'start' and 'end' (with set_markers to place them)")),
        },
        _ => Err(mauvais("'range' expected: project, inout or regions")),
    }
}

fn destination(s: &Session, p: &Params, extension: &str) -> Result<PathBuf, Error> {
    let (dossier, nom) = if let Some(donne) = p.opt_str("path")? {
        let chemin = match (donne.strip_prefix("~/"), std::env::home_dir()) {
            (Some(reste), Some(maison)) => maison.join(reste),
            _ => std::path::absolute(donne).map_err(|e| mauvais(e.to_string()))?,
        };
        let nom = chemin.file_stem().unwrap_or_default().to_string_lossy().into_owned();
        (chemin.parent().map(Path::to_owned).unwrap_or_default(), nom)
    } else {
        let fichier = s.project.chemin.as_deref().ok_or_else(|| impossible("project not saved: give 'path'"))?;
        (fichier.parent().map(Path::to_owned).unwrap_or_default(), s.project.nom.clone())
    };
    let nom = if nom.is_empty() { say(s.language, Text::ExportName, &[]) } else { nom };
    Ok(dossier.join(format!("{nom}.{extension}")))
}

/// Une question que le paramètre `cle` règle d'avance (`app.set_dialog_policy` sinon).
fn demander(s: &mut Session, p: &Params, cle: &str, titre: String, info: String) -> Result<(), Error> {
    let refuse = || Error::new(Code::EngineError, "export refused — see `app.dialogs` for the reason");
    let (reponse, rendu) = match (p.opt_bool(cle)?, s.dialog_policy) {
        (Some(oui), _) => return if oui { Ok(()) } else { Err(refuse()) },
        (None, "ask") => {
            let message = format!("this command needs an answer, nothing was done: pass {cle}: true to accept");
            ("refused", Err(impossible(&message).with(json!({"question": titre}))))
        }
        (None, "assume_yes") => ("yes", Ok(())),
        _ => ("no", Err(refuse())),
    };
    s.record_said(titre, info, reponse);
    rendu
}

/// Les sons introuvables qu'on entendrait dans `[de, a]`, par nom de fichier.
fn sons_absents(s: &Session, de: f64, a: f64) -> Vec<String> {
    fn voir(s: &Session, liste: &[Arc<Objet>], (de, a): (f64, f64), boucle: bool, out: &mut Vec<String>) {
        for o in liste {
            let (d, f) =
                if o.est_bus_infini() || boucle { (de, a) } else { (de.max(o.start_time), a.min(o.start_time + o.duration)) };
            if f <= d {
                continue;
            }
            match &o.kind {
                Genre::Clip(c) if s.project.absents.contains_key(&c.file_path) => {
                    let nom = c.file_path.rsplit('/').next().unwrap_or_default().to_owned();
                    if !out.contains(&nom) {
                        out.push(nom);
                    }
                }
                Genre::Groupe(_) => voir(s, o.enfants(), (d, f), boucle || o.loop_enabled, out),
                _ => {}
            }
        }
    }
    let mut out = vec![];
    voir(s, &s.project.doc.items, (de, a), false, &mut out);
    out
}

fn run(s: &mut Session, _: &R, p: &Params) -> Answer {
    if s.export.is_some() {
        return Err(impossible("an export is already running"));
    }
    let (format, mot) = match p.opt_str("format")?.unwrap_or("mp3").to_lowercase().as_str() {
        "wav" => (Format::Wav, "wav"),
        "flac" => (Format::Flac, "flac"),
        f @ ("mp3" | "mp4" | "mov") => return Err(impossible(&format!("{f} is not available in this version yet: wav or flac"))),
        f => return Err(mauvais(format!("unknown format: '{f}' (expected: wav, mp3, flac, mp4, mov)"))),
    };
    let frequence = p.opt_num("sample_rate")?.unwrap_or(44100.0);
    if !RATES.contains(&frequence) {
        let connues = RATES.map(|r| r.to_string()).join(", ");
        return Err(mauvais(format!("sample rate not supported in {mot}: {} Hz (expected: {connues})", frequence as i64)));
    }
    let bits = p.opt_int("bit_depth")?.unwrap_or(24);
    if bits != 16 && bits != 24 {
        return Err(mauvais("expected bit depth: 16 or 24"));
    }
    let tramage = p.opt_bool("dithering")?.unwrap_or(true);
    let a_part = p.opt_bool("background")?.unwrap_or(false);
    let (de, a, queues) = etendue(s, p)?;
    let vers = destination(s, p, mot)?;

    let dossier = vers.parent().unwrap_or(&vers).to_owned();
    let nom_de = |c: &Path| c.file_name().unwrap_or_default().to_string_lossy().into_owned();
    if !fs::metadata(&dossier).is_ok_and(|m| m.is_dir() && !m.permissions().readonly()) {
        s.notify(Text::ExportFolderTitle, say(s.language, Text::ExportFolderInfo, &[&nom_de(&dossier)]));
        return Err(Error::new(Code::EngineError, "export refused — see `app.dialogs` for the reason"));
    }
    s.project.chercher_les_absents();
    let absents = sons_absents(s, de, a);
    if !absents.is_empty() {
        let titre = if absents.len() == 1 { Text::ExportMissingOne } else { Text::ExportMissingMany };
        let montres =
            absents.iter().take(8).cloned().chain((absents.len() > 8).then(|| "…".into())).collect::<Vec<_>>().join("\n");
        let (titre, info) =
            (say(s.language, titre, &[&absents.len().to_string()]), say(s.language, Text::ExportMissingInfo, &[&montres]));
        demander(s, p, "allow_missing", titre, info)?;
    }
    if vers.exists() {
        let titre = say(s.language, Text::ExportReplaceTitle, &[&nom_de(&vers)]);
        let info = say(s.language, Text::ExportReplaceInfo, &[&nom_de(&dossier)]);
        demander(s, p, "overwrite", titre, info)?;
    }

    s.capture();
    let demande = Demande { de, a, frequence, format, bits: bits as i32, tramage, queues };
    let job = s.jobs.begin("export.run");
    let (arret, fini) = (Arc::new(AtomicBool::new(false)), Arc::new(AtomicBool::new(false)));
    let fil = {
        let (doc, vers, arret, events) = (s.project.doc.clone(), vers.clone(), arret.clone(), s.events.clone());
        let dit = fini.clone();
        let solo = if s.exports_keep_solo { s.solo.clone() } else { Solo::default() };
        let fiche = json!({"running": false, "destination": vers, "format": mot, "sample_rate": frequence as i64,
            "project_name": s.project.nom, "background": a_part});
        std::thread::spawn(move || {
            let fin = Fini(events, dit);
            let rendu = rendre(doc, &solo, &vers, &demande, &arret, fiche);
            drop(fin);
            rendu
        })
    };
    s.export = Some(Export { job, arret, fini, fil: Some(fil) });
    done(json!({"job_id": format!("job-{job}"), "destination": vers}))
}

/// Réveille le fil du modèle, même si le rendu s'est arrêté sur une faute.
struct Fini(Option<std::sync::mpsc::Sender<Event>>, Arc<AtomicBool>);

impl Drop for Fini {
    fn drop(&mut self) {
        self.1.store(true, Relaxed);
        self.0.take().map(|e| e.send(Event::Woken));
    }
}

/// Dans un fichier provisoire à côté, mis en place une fois fini : un export raté n'abîme pas celui qu'il remplaçait.
fn rendre(doc: Document, solo: &Solo, vers: &Path, demande: &Demande, arret: &AtomicBool, mut fiche: Value) -> Value {
    let sons = Sons::default();
    let (doc, mut contexte) = entendu(doc, solo);
    contexte.instances = Some(objekat_son::plugins::a_un_rendu(demande.frequence, rendu::BLOC));
    let plan = Plan::de(&doc, &sons, &contexte);
    let provisoire = vers.with_file_name(format!(".objekat-export-{}", id()));
    let bilan = match plan {
        None => Err("the project has no Main".to_owned()),
        Some(plan) => {
            if !plan.laisses.is_empty() {
                fiche["skipped_plugins"] = json!(plan.laisses.iter().map(|i| i.to_string()).collect::<Vec<_>>());
            }
            if !plan.illisibles.is_empty() {
                fiche["unreadable_sounds"] = json!(plan.illisibles);
            }
            rendu::exporter(Arc::new(plan), &provisoire, demande, arret)
                .map_err(|e: Echec| e.message().to_owned())
                .and_then(|()| fs::rename(&provisoire, vers).map_err(|e| e.to_string()))
        }
    };
    let _ = fs::remove_file(&provisoire);
    fiche["phase"] = json!(if bilan.is_ok() { "finished" } else { "failed" });
    fiche["progress"] = json!(u8::from(bilan.is_ok()));
    if let Err(pourquoi) = bilan {
        fiche["error"] = json!(pourquoi);
    }
    fiche
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times_are_read_like_the_export_panel() {
        for (texte, voulu) in [("90,5", Some(90.5)), ("1:30,5", Some(90.5)), ("1:0:1", Some(3601.0)), ("", None), ("a:1", None)] {
            assert_eq!(secondes(texte), voulu, "{texte}");
        }
    }
}
