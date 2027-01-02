//! Entendre le projet montré : le transport, et la carte. Noms, textes et réponses sont ceux de l'app Swift.
//! Sans carte, le transport avance comme un texte qu'on lit sans voix. Les choisir et les perdre : `cartes.rs`.

use crate::cartes::{Garde, libre};
use crate::commands::{Answer, done};
use crate::gestes::mauvais;
use crate::language::{Text, say};
use crate::objets::impossible;
use crate::session::Session;
use crate::verrous::{self, Autre};
use objekat_api::{Code, Command, Error, Event, Param, Params, Registry, Undo};
use objekat_edition::bus::{self, Sortie};
use objekat_edition::solo::{self, Solo};
use objekat_edition::{Boucle, routes};
use objekat_modele::objet::Genre;
use objekat_modele::{Document, Id};
use objekat_son::cartes::{Carte, Fiche, Machine};
use objekat_son::fichiers::{Ecrivain, Format};
use objekat_son::lecture::{Charge, Lecteur, latence_jouee};
use objekat_son::plan::{Contexte, Nom, Plan};
use objekat_son::plugins::Jouees;
use objekat_son::simulee::Simulees;
use objekat_son::sons::Sons;
use serde_json::{Value, json};
use std::collections::{BTreeSet, HashSet};
use std::path::Path;
use std::sync::Arc;
use std::sync::mpsc::Sender;

type R = Registry<Session>;

/// La carte, et ce qui la nourrit. Elle part la première : plus personne n'appelle le lecteur quand il s'en va.
pub struct Ouverte {
    pub carte: Box<dyn Carte>,
    /// Telle qu'elle s'est ouverte.
    pub fiche: Fiche,
    pub lecteur: Lecteur,
}

/// Une lecture pour toute l'app : celle de l'onglet montré.
#[derive(Default)]
pub struct Ecoute {
    pub sons: Sons,
    pub regards: crate::mesures::Regards,
    /// Aucune : `--no-audio`.
    pub machine: Option<Box<dyn Machine>>,
    /// La même, quand elle est simulée.
    pub simulee: Option<Simulees>,
    pub ouverte: Option<Ouverte>,
    pub garde: Garde,
    pub charge: Arc<Charge>,
    /// Où dire que quelque chose s'est passé sur un autre fil.
    pub reveil: Option<Sender<Event>>,
    pub joue: bool,
    /// Où la tête a été mise, quand aucune carte ne la fait avancer.
    pub tete: f64,
    /// Où la lecture s'est mise en pause.
    pause: Option<f64>,
    /// Le projet que le lecteur a reçu, avec « Latence complexe » ou sans, et les plugins ouverts à ce moment-là.
    pub donne: Option<(Document, Solo, bool, Arc<Jouees>)>,
    pub boucle: Boucle,
    pub autre: Autre,
}

/// Le document tel qu'on l'entend : un solo est posé sur la copie, jamais dans le projet.
pub fn entendu(mut doc: Document, solo: &Solo) -> (Document, Contexte) {
    let (refuses, cles_refusees) = routes::refuses(&doc);
    let mut c = Contexte { refuses, cles_refusees, ..Default::default() };
    if !solo.rien() {
        let e = solo::Ecoute::de(&doc, solo, &c.refuses);
        e.poser(&mut doc, &mut c.refuses);
        (c.sous_solo, c.sans_direct, c.cles_coupees) = (e.actif, e.sans_direct, e.sous_un_muet);
    }
    (doc, c)
}

/// Deux états qui s'entendent pareil : mêmes objets en mémoire, mêmes bus, même carte de tempo.
pub fn meme_son(a: &Document, b: &Document) -> bool {
    a.items.len() == b.items.len()
        && a.items.iter().zip(b.items.iter()).all(|(x, y)| Arc::ptr_eq(x, y))
        && a.stems == b.stems
        && a.fx_links == b.fx_links
        && a.carte() == b.carte()
}

impl Ecoute {
    /// Le dernier état du projet s'entend.
    pub fn a_jour(&self) -> bool {
        self.ouverte.as_ref().is_none_or(|o| o.lecteur.a_jour())
    }

    /// Donne au lecteur ce qui a changé, si quelque chose a changé.
    pub fn suivre(&mut self, doc: &Document, solo: &Solo, jouees: &Arc<Jouees>, voulue: Boucle) {
        let Some(o) = &mut self.ouverte else { return };
        let pareil = |(d, s, c, j): &(Document, Solo, bool, Arc<Jouees>)| {
            s == solo && *c == self.autre.complexe && Arc::ptr_eq(j, jouees) && meme_son(d, doc)
        };
        if !self.donne.as_ref().is_some_and(pareil) {
            let jouees = jouees.clone();
            let (doc, solo, complexe) = (doc.clone(), solo.clone(), self.autre.complexe);
            self.donne = Some((doc.clone(), solo.clone(), complexe, jouees.clone()));
            o.lecteur.suivre(move || {
                let (doc, contexte) = entendu(doc, &solo);
                (doc, Contexte { complexe, instances: Some(Box::new(move |p, _| jouees.get(&p.id).cloned())), ..contexte })
            });
        }
        if self.joue && self.boucle != voulue {
            self.boucler(voulue);
        }
    }

    /// La boucle ne décide que du prochain retour : la tête ne bouge jamais (S-AUD-01, S-AUD-02).
    fn boucler(&mut self, voulue: Boucle) {
        self.boucle = voulue;
        if let Some(o) = &mut self.ouverte {
            o.lecteur.boucler(voulue);
        }
    }

    pub fn position(&self) -> f64 {
        self.ouverte.as_ref().map_or(self.tete, |o| o.lecteur.position())
    }

    /// Mener la tête en `t`, sans que la boucle l'en écarte.
    fn aller(&mut self, t: f64, voulue: Boucle) {
        self.tete = t;
        if self.boucle.is_some() {
            self.boucler(None);
        }
        if let Some(o) = &mut self.ouverte {
            o.lecteur.aller(t);
        }
        if self.joue && voulue.is_some() {
            self.boucler(voulue);
        }
    }

    fn partir(&mut self, t: f64, voulue: Boucle) {
        self.pause = None;
        self.aller(t, voulue);
        self.joue = true;
        if let Some(o) = &mut self.ouverte {
            o.lecteur.jouer();
        }
        self.boucler(voulue);
    }

    /// La tête reste où elle en était.
    fn taire(&mut self) {
        self.joue = false;
        if let Some(o) = &mut self.ouverte {
            o.lecteur.arreter();
        }
        if self.boucle.is_some() {
            self.boucler(None);
        }
    }

    pub fn arreter(&mut self) {
        self.taire();
        self.pause = None;
    }

    /// Ce que l'affichage montre : la tête en lecture ou en pause, sinon le curseur.
    fn montree(&self, curseur: f64) -> f64 {
        if self.joue { self.position() } else { self.pause.unwrap_or(curseur) }
    }

    /// La carte n'a pas la paire choisie (S-AUD-09). Sans carte, rien ne manque.
    pub fn paire_absente(&self, sortie: Sortie) -> bool {
        let Sortie::Paire(k) = sortie else { return false };
        k > 0 && self.ouverte.as_ref().is_some_and(|o| k >= (o.fiche.sorties / 2) as i64)
    }

    /// Ce que devient une latence choisie, jamais moins que celle de la carte (M-AUD-13).
    pub fn latence_jouee(&self, voulue: i64) -> i64 {
        self.ouverte.as_ref().map_or(voulue, |o| latence_jouee(voulue as usize, o.lecteur.reglage.bloc) as i64)
    }

    /// Le vu-mètre d'un bus : 0 à -60 dB, 1 à plein niveau.
    pub fn niveau(&self, bus: Id) -> f64 {
        let crete = self.ouverte.as_ref().map_or(0.0, |o| o.lecteur.crete(bus));
        ((20.0 * f64::from(crete).log10() + 60.0) / 60.0).clamp(0.0, 1.0)
    }

    /// L'état de la boucle chez le lecteur, pour les essais.
    pub fn etat_de_la_boucle(&self) -> Value {
        let (sr, (a, b), tete) = self.ouverte.as_ref().map_or((48_000.0, (0, 0), (self.tete * 48_000.0) as i64), |o| {
            (o.lecteur.reglage.frequence, o.lecteur.boucle(), o.lecteur.tete())
        });
        let un = |oui: bool| f64::from(u8::from(oui));
        let en_boucle = b > a;
        json!({"transportLooping": un(en_boucle), "transportPlaying": un(self.joue), "hasPlayHead": 1.0, "isLooping": un(en_boucle),
            "isRollingIntoLoop": un(en_boucle && tete < a), "transportLoopStart": a as f64 / sr, "transportLoopEnd": b as f64 / sr,
            "loopStartSamples": a, "loopEndSamples": b, "headSamples": tete, "headSeconds": tete as f64 / sr, "sampleRate": sr})
    }
}

pub fn all() -> Vec<Command<Session>> {
    const SECONDES: Param = Param { name: "seconds", kind: "number", required: true, doc: "Position, in seconds." };
    vec![
        Command {
            name: "transport.play",
            summary: "Starts playback at the playhead (or at `seconds` if given).",
            params: &[Param {
                name: "seconds",
                kind: "number",
                required: false,
                doc: "Starting position; default = current playhead.",
            }],
            undo: Undo::None,
            run: jouer,
        },
        Command { name: "transport.stop", summary: "Stops playback.", params: &[], undo: Undo::None, run: arreter },
        Command {
            name: "transport.seek",
            summary: "Moves the cursor and the playhead.",
            params: &[SECONDES],
            undo: Undo::None,
            run: aller,
        },
        Command { name: "transport.state", summary: "Current playback state.", params: &[], undo: Undo::None, run: etat },
        Command {
            name: "debug.transport_pause",
            summary: "DEBUG. ⌥space: pauses playback where it is, or resumes it exactly there.",
            params: &[],
            undo: Undo::None,
            run: pause,
        },
        Command {
            name: "debug.jump_playhead",
            summary: "DEBUG. The ⌥-click in the ruler: the cursor AND the playhead go to `seconds`; playing, playback carries on from there.",
            params: &[SECONDES],
            undo: Undo::None,
            run: sauter,
        },
        Command {
            name: "debug.engine_loop",
            summary: "DEBUG, read-only. The ENGINE's own state of the loop: `transportLooping`, `isLooping`, `isRollingIntoLoop`, `loopStartSamples` / `loopEndSamples`, `headSamples` / `headSeconds` (the audible head), `sampleRate`, `transportPlaying`, `hasPlayHead`.",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| done(s.ecoute.etat_de_la_boucle()),
        },
        Command {
            name: "debug.engine_layout",
            summary: "DEBUG. The tree of clips the engine PLAYS: `entries` = [{id, kind (clip / midi / container), parent (the group's id, null at the root), start, end (seconds), track}]. Reads only.",
            params: &[],
            undo: Undo::None,
            run: disposition,
        },
        Command {
            name: "perf.audio_probe",
            summary: "DIAGNOSTIC. 'reset' keeps what comes out of the card from the next start on, 'dump' writes it to 'path' (32-bit float, stereo, no header), 'stats' tells how the playback holds: late and missed blocks, cost of a block, edits joined.",
            params: &[
                Param { name: "action", kind: "string", required: true, doc: "reset | dump | stats" },
                Param { name: "path", kind: "string", required: false, doc: "For 'dump'." },
                Param {
                    name: "pair",
                    kind: "int",
                    required: false,
                    doc: "For 'reset': the pair of outputs kept, 1 (the default) = 1-2.",
                },
            ],
            undo: Undo::None,
            run: sonder,
        },
        Command {
            name: "audio.set_complex_latency",
            summary: "« Complex latency »: off (the default), what is heard live is computed at the card's buffer and all the rest at 512, or the card's if it is larger. On, the inputs (`input_latency`), the Main and each stem that leaves by the card (`stem.set_latency`) have their own. The sound goes down and comes back; the place of a take and the sound of an export never change. Not remembered: only a choice in the menu is. Refused during a recording, or when the project has it locked (`audio.lock`, `other`). With no argument: only the answer.",
            params: &[
                Param { name: "on", kind: "bool", required: false, doc: "The option. Absent = as it is." },
                Param {
                    name: "input_latency",
                    kind: "int",
                    required: false,
                    doc: "Of what is heard live, in samples: 0 (the card's), or a power of two up to 2048.",
                },
            ],
            undo: Undo::None,
            run: latence_complexe,
        },
        Command {
            name: "audio.outputs",
            summary: "The outputs of the card, by pair: `{pair, names, present}`, and the pairs the project goes to that the card does not have (`present: false`).",
            params: &[],
            undo: Undo::None,
            run: paires,
        },
        Command {
            name: "audio.virtual.status",
            summary: "The virtual sound card (`--virtual-audio`): its configuration, and `announced_input_latency` / `announced_output_latency`, what the device tells the host (the configured latency PLUS one buffer each); their sum is `loopback_delay`. `{ \"active\": false }` on a normal launch.",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| done(etat_simule(s)),
        },
        Command {
            name: "audio.virtual.capture",
            summary: "TEST HOOK: keeps what the virtual card PLAYS (`on: true`, for `seconds` at most), then writes it to `path` (`on: false`; stereo, 32-bit float). The only proof of what is heard while playing: an export renders again.",
            params: &[
                Param { name: "on", kind: "bool", required: true, doc: "Start, or stop and write." },
                Param { name: "seconds", kind: "number", required: false, doc: "The longest it keeps. Default 30, at most 120." },
                Param {
                    name: "pair",
                    kind: "int",
                    required: false,
                    doc: "The pair of outputs to keep: 1 (the default) = 1-2, 2 = 3-4…",
                },
                Param { name: "path", kind: "string", required: false, doc: "The file to write, on `on: false`." },
            ],
            undo: Undo::None,
            run: capturer,
        },
    ]
}

/// La boucle telle que la main la veut.
fn voulue(s: &Session) -> Boucle {
    let r = &s.project.reperes;
    r.boucle.filter(|_| r.en_boucle)
}

/// Un geste pose le curseur ; la tête l'y suit, sauf si elle joue.
pub fn amener(s: &mut Session, t: f64) {
    s.project.reperes.curseur = t;
    if !s.ecoute.joue {
        s.ecoute.aller(t, None);
    }
}

fn mener(s: &mut Session, t: f64) -> f64 {
    let (t, voulue) = (t.max(0.0), voulue(s));
    s.project.reperes.curseur = t;
    s.ecoute.aller(t, voulue);
    t
}

fn jouer(s: &mut Session, _: &R, p: &Params) -> Answer {
    if let Some(t) = p.opt_num("seconds")? {
        mener(s, t);
    }
    // La carte verrouillée au projet n'est pas là : rien ne joue, et on dit pourquoi (M-AUD-08).
    if let Some(nom) = &s.ecoute.garde.attendue {
        return Err(impossible(&say(s.language, Text::PlayRefused, &[nom])));
    }
    let (t, voulue) = (s.project.reperes.curseur, voulue(s));
    s.ecoute.partir(t, voulue);
    done(json!({"playing": true, "position": t}))
}

fn arreter(s: &mut Session, _: &R, _: &Params) -> Answer {
    s.ecoute.arreter();
    done(json!({"playing": false, "position": s.project.reperes.curseur}))
}

fn aller(s: &mut Session, _: &R, p: &Params) -> Answer {
    let voulu = p.num("seconds")?;
    s.ecoute.pause = None;
    let t = mener(s, voulu);
    let mut reponse = json!({"position": t});
    if (voulu - t).abs() > 0.01 {
        reponse["limited"] = json!({"seconds": t}); // M-APP-06
    }
    done(reponse)
}

fn sauter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let t = mener(s, p.num("seconds")?);
    s.ecoute.pause = s.ecoute.pause.map(|_| t); // une pause en reste une
    done(json!({"playing": s.ecoute.joue}))
}

fn pause(s: &mut Session, _: &R, _: &Params) -> Answer {
    if s.ecoute.joue {
        let t = s.ecoute.position();
        s.ecoute.taire();
        s.ecoute.pause = Some(t);
    } else {
        let (t, voulue) = (s.ecoute.pause.unwrap_or(s.project.reperes.curseur), voulue(s));
        s.ecoute.partir(t, voulue);
    }
    done(json!({"playing": s.ecoute.joue, "paused_at": s.ecoute.pause}))
}

fn etat(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (r, e) = (&s.project.reperes, &s.ecoute);
    let montree = e.montree(r.curseur);
    let mut reponse = json!({"playing": e.joue, "position": e.position(), "playhead": montree, "displayed": montree,
        "paused_at": e.pause, "cursor": r.curseur, "tempo": s.project.doc.carte().points()[0].bpm, "loop_enabled": r.en_boucle});
    if let Some((a, b)) = r.boucle {
        reponse["loop_region"] = json!([a, b]);
    }
    done(reponse)
}

/// Ce que le moteur joue, et où.
fn disposition(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let (_, contexte) = entendu(doc.clone(), &Solo::default());
    let plan = Plan::de(doc, &s.ecoute.sons, &contexte).unwrap_or_default();
    let joues: HashSet<Id> =
        plan.noeuds.iter().filter_map(|n| if let Nom::Objet(id) = n.nom { Some(id) } else { None }).collect();
    let mut entrees = vec![];
    fn voir(liste: &[Arc<objekat_modele::objet::Objet>], parent: Option<Id>, joues: &HashSet<Id>, vers: &mut Vec<Value>) {
        for o in liste {
            let genre = match &o.kind {
                Genre::Clip(_) if joues.contains(&o.id) => "clip",
                Genre::Midi(_) => "midi",
                Genre::Groupe(_) => "container",
                _ => continue,
            };
            let (de, a) = if o.is_infinite { (-1e5, 1e5) } else { (o.start_time, o.start_time + o.duration) };
            vers.push(json!({"id": o.id.to_string(), "kind": genre, "parent": parent.map(|p| p.to_string()), "start": de, "end": a, "track": 0}));
            voir(o.enfants(), Some(o.id), joues, vers);
        }
    }
    voir(&doc.items, None, &joues, &mut entrees);
    s.ecoute.sons.balayer();
    done(json!({"entries": entrees}))
}

fn ouverte(s: &Session) -> Result<&Ouverte, Error> {
    s.ecoute.ouverte.as_ref().ok_or_else(|| impossible("no output card is open"))
}

fn sonder(s: &mut Session, _: &R, p: &Params) -> Answer {
    let action = p.str("action")?;
    match action {
        "reset" => {
            let paire = p.opt_int("pair")?.unwrap_or(1).max(1) as usize - 1;
            ouverte(s)?.lecteur.enregistrer(paire, 60.0);
            done(json!({"ok": true}))
        }
        "dump" => {
            let [g, d] = ouverte(s)?.lecteur.bande();
            let octets: Vec<u8> = g.iter().zip(&d).flat_map(|(g, d)| [g.to_le_bytes(), d.to_le_bytes()].concat()).collect();
            done(json!({"ok": std::fs::write(p.str("path")?, octets).is_ok()}))
        }
        "stats" => {
            let Ok(o) = ouverte(s) else { return done(json!({"engine": "rust", "probe_installed": false, "ready": false})) };
            let (l, m) = (&o.lecteur, o.lecteur.mesures());
            done(json!({"engine": "rust", "probe_installed": true, "ready": m.blocs > 0, "head": l.tete(), "clock": m.horloge,
                "sampleRate": l.reglage.frequence, "block": l.reglage.bloc, "session_block": l.bloc_de_seance,
                "output_pairs": l.reglage.paires, "from": m.depart, "kept": m.garde, "blocks": m.blocs, "late_callbacks": m.retards,
                "odd_blocks": m.travers, "missed": m.manques, "edits": m.editions, "resets": m.sauts, "complex_latency": s.ecoute.autre.complexe, "preroll": m.amorce, "prepare_ms": m.prepare, "serve_ms": m.cout,
                "worst_serve_ms": m.pire}))
        }
        _ => Err(Error::new(Code::BadParams, "reset | dump | stats")),
    }
}

fn latence_complexe(s: &mut Session, _: &R, p: &Params) -> Answer {
    let mut a = s.ecoute.autre.clone();
    a.complexe = p.opt_bool("on")?.unwrap_or(a.complexe);
    if let Some(n) = p.opt_int("input_latency")? {
        if !bus::est_une_latence(n) {
            return Err(mauvais(format!("input_latency {n}: 0, or a power of two from 16 to {}", bus::LATENCE_MAXIMALE)));
        }
        a.entrees = n;
    }
    if a != s.ecoute.autre {
        libre(s, verrous::Reglage::Autre)?;
        s.ecoute.autre = a.clone();
    }
    let mut reponse = a.dire();
    reponse["input_latency_played"] = s.ecoute.latence_jouee(if a.complexe { a.entrees } else { 0 }).into();
    done(reponse)
}

fn paires(s: &mut Session, _: &R, _: &Params) -> Answer {
    let canaux = s.ecoute.ouverte.as_ref().map_or(&[][..], |o| &o.fiche.canaux);
    let n = s.ecoute.ouverte.as_ref().map_or(0, |o| o.fiche.sorties / 2);
    let la = |k: usize| json!({"pair": Sortie::Paire(k as i64).mot(), "names": canaux.get(2 * k..2 * k + 2), "present": true});
    let sorties = s.project.doc.stems.iter().enumerate().map(|(i, b)| Sortie::de(b, i == 0));
    let absentes: BTreeSet<i64> = sorties
        .filter(|q| s.ecoute.paire_absente(*q))
        .filter_map(|q| if let Sortie::Paire(k) = q { Some(k) } else { None })
        .collect();
    let absentes = absentes.into_iter().map(|k| json!({"pair": Sortie::Paire(k).mot(), "names": [], "present": false}));
    done(json!({"pairs": (0..n).map(la).chain(absentes).collect::<Vec<_>>(), "open": n}))
}

pub fn etat_simule(s: &Session) -> Value {
    let Some(r) = s.ecoute.simulee.as_ref().map(Simulees::reglage) else { return json!({"active": false}) };
    // Comme une vraie, la carte annonce un bloc de plus que ce qu'elle retient.
    let (frequence, bloc) = s.ecoute.ouverte.as_ref().map_or((r.frequence, r.bloc), |o| (o.fiche.frequence, o.fiche.bloc));
    json!({"active": true, "open": s.ecoute.ouverte.is_some(), "inputs": r.entrees, "outputs": r.sorties,
        "second_card_inputs": r.entrees2, "sample_rate": frequence, "block_size": bloc, "input_latency": r.latence_entree,
        "output_latency": r.latence_sortie, "split_inputs": r.entrees_a_part, "hfp": r.hfp,
        "announced_input_latency": 0, "announced_output_latency": r.latence_sortie + bloc,
        "loopback_delay": 2 * bloc + r.latence_entree + r.latence_sortie})
}

fn capturer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let commencer = p.bool("on")?;
    let chemin = if commencer { None } else { Some(p.str("path")?) };
    let Some(salle) = &s.ecoute.simulee else {
        return Err(impossible("the virtual card is not active (launch with --virtual-audio)"));
    };
    let frequence = ouverte(s)?.fiche.frequence;
    match chemin {
        None => {
            let paire = p.opt_int("pair")?.unwrap_or(1).max(1) as usize - 1;
            if !salle.capturer(paire, p.opt_num("seconds")?.unwrap_or(30.0).clamp(1.0, 120.0)) {
                return Err(impossible("already capturing"));
            }
        }
        Some(chemin) => {
            let [mut g, mut d] = salle.relire().ok_or_else(|| impossible("nothing is being captured"))?;
            let _ = std::fs::remove_file(chemin);
            let fichier = Ecrivain::ouvrir(Path::new(chemin), Format::Wav, frequence, 32, 0);
            if !fichier.is_some_and(|mut f| f.ecrire(&mut g, &mut d)) {
                return Err(impossible("the file cannot be written"));
            }
        }
    }
    done(etat_simule(s))
}
