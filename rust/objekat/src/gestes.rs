//! Les commandes qui changent le projet : tempo, annuler et refaire. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::contenu;
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::aimant::Aimant;
use objekat_edition::{Atelier, Refus, recouvre, tempo};
use objekat_modele::montre::{self, Mots};
use objekat_modele::tempo::{BPM_MAX, BPM_MIN, Carte, Mesure, Point};
use objekat_modele::{Document, Genre, Id};
use serde_json::{Map, Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "project.set_tempo",
            summary: "Sets the project's tempo (BPM), exactly as the transport's BPM field does: clamped to [20, 300] and rounded as the field rounds it, UNDOABLE (one step, none when the value does not change). In 'bpm' grid mode (@see project.set_grid_mode) the positions are stretched by the ratio; in 'time' mode nothing moves in seconds, the notes included. Answers the tempo that was applied and the grid mode.",
            params: &[Param { name: "bpm", kind: "number", required: true, doc: "The new tempo, in beats per minute." }],
            undo: Undo::Handled,
            run: regler_le_tempo,
        },
        Command {
            name: "project.set_time_signature",
            summary: "Sets the project's time signature, that of its first marker. A bar lasts what the fraction says (6/8 = three crotchets, its beats quavers): the grid is redrawn, no object moves. Undoable. Answers the signature and the length of a bar and of a beat, in seconds.",
            params: &[
                Param { name: "numerator", kind: "integer", required: true, doc: "1 to 64." },
                Param { name: "denominator", kind: "integer", required: true, doc: "1, 2, 4, 8, 16 or 32." },
            ],
            undo: Undo::Handled,
            run: regler_la_mesure,
        },
        Command {
            name: "project.tempo_map",
            summary: "Where the beats of the project fall: `points` ({at, bpm}) and `signatures` ({at, numerator, denominator}), `at` in crotchets from the project's start; `varies`; and, for each instant of `times` (seconds), its crotchet, its tempo and its `bar:beat:tick`.",
            params: &[Param { name: "times", kind: "array<number>", required: false, doc: "Instants to read, in seconds." }],
            undo: Undo::None,
            run: carte_du_projet,
        },
        Command {
            name: "project.set_tempo_map",
            summary: "Replaces the project's tempo points, its time signatures, or both. Between two points the tempo goes in a straight line in time; two points at one place = a jump. In 'bpm' grid mode everything keeps its musical place, in 'time' mode nothing moves and the notes are counted again; a signature moves nothing. Tempi are clamped to [20, 300]. One undo step, none when nothing changes. Answers like project.tempo_map.",
            params: &[
                Param { name: "points", kind: "array<object>", required: false, doc: "[{at, bpm}], `at` in crotchets." },
                Param { name: "signatures", kind: "array<object>", required: false, doc: "[{at, numerator, denominator}]." },
                Param {
                    name: "continuing",
                    kind: "bool",
                    required: false,
                    doc: "The next value of the same gesture: no new undo step. Default false.",
                },
            ],
            undo: Undo::Handled,
            run: regler_la_carte,
        },
        Command {
            name: "project.set_tempo_passage",
            summary: "Gives a passage a tempo, a signature, or both; what held before resumes at its end (the menu's 'Tempo of passage' and 'Time signature of passage'). One undo step. Answers like project.tempo_map, for the group if one is given.",
            params: &[
                Param { name: "from", kind: "number", required: true, doc: "Its start, in crotchets." },
                Param { name: "to", kind: "number", required: true, doc: "Its end, in crotchets." },
                Param { name: "bpm", kind: "number", required: false, doc: "Clamped to [20, 300]." },
                Param { name: "numerator", kind: "int", required: false, doc: "With 'denominator'." },
                Param { name: "denominator", kind: "int", required: false, doc: "With 'numerator'." },
                Param {
                    name: "group",
                    kind: "uuid",
                    required: false,
                    doc: "A group that has its own tempo, instead of the project.",
                },
            ],
            undo: Undo::Handled,
            run: regler_un_passage,
        },
        Command {
            name: "group.tempo",
            summary: "The tempo map the content of a group follows: like project.tempo_map, plus `own` (false: it is that of the nearest group above that has one, or the project's) and `origin`, the instant of its bar 1 (seconds). `times` are instants of the timeline.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target group." },
                Param { name: "times", kind: "array<number>", required: false, doc: "Instants to read, in seconds." },
            ],
            undo: Undo::None,
            run: tempo_du_groupe,
        },
        Command {
            name: "group.set_own_tempo",
            summary: "Gives a group a tempo of its own (a copy of the map it followed, its bar 1 at its start: nothing moves), or takes it away: in 'bpm' grid mode its content is laid again by the map above, in 'time' mode nothing moves. `invalid_state` on an infinite group or an open consolidated object. Answers like group.tempo.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target group." },
                Param { name: "on", kind: "bool", required: true, doc: "Its own tempo, or not." },
            ],
            undo: Undo::Handled,
            run: donner_ou_retirer,
        },
        Command {
            name: "group.set_tempo_map",
            summary: "Replaces the points, the signatures, or both, of a group that has its own tempo, as project.set_tempo_map does the project's: its content follows, its start does not move. `at` in crotchets from the group's bar 1.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target group." },
                Param { name: "points", kind: "array<object>", required: false, doc: "[{at, bpm}]." },
                Param { name: "signatures", kind: "array<object>", required: false, doc: "[{at, numerator, denominator}]." },
                Param {
                    name: "continuing",
                    kind: "bool",
                    required: false,
                    doc: "The next value of the same gesture: no new undo step. Default false.",
                },
            ],
            undo: Undo::Handled,
            run: regler_la_carte_du_groupe,
        },
        Command {
            name: "edit.undo",
            summary: "Undoes the last gesture, through the door of ⌘Z. An open consolidated object stays open; the step that opened it closes it. While its closing is being rendered: stops that.",
            params: &[],
            undo: Undo::Handled,
            run: annuler,
        },
        Command {
            name: "edit.redo",
            summary: "Redoes the undone gesture, through the door of ⇧⌘Z.",
            params: &[],
            undo: Undo::Handled,
            run: refaire,
        },
        Command {
            name: "debug.empty_gesture",
            summary: "DEBUG. A gesture of the hand that changes nothing: takes an undo point and leaves the project as it is.",
            params: &[],
            undo: Undo::Handled,
            run: |s, _, _| done(json!({"undo_depth": s.project.historique.profondeur()})),
        },
        Command {
            name: "perf.census",
            summary: "Project census: objects by type, tracks, plugins, sends, notes.",
            params: &[],
            undo: Undo::None,
            run: recenser,
        },
    ]
}

pub fn mauvais(message: impl Into<String>) -> Error {
    Error::new(Code::BadParams, message)
}

/// Le même, avec la raison dans la phrase : ce que l'app Swift répond quand le geste lui-même ne sait pas refuser.
pub fn refus_motive(r: Refus) -> Error {
    match r {
        Refus::GroupeInstrument(raison) => {
            Error::new(Code::InvalidState, format!("{r}: {raison}")).with(json!({"reason": raison}))
        }
        r => refus(r),
    }
}

pub fn refus(r: Refus) -> Error {
    let code = match &r {
        r if r.introuvable() => Code::NotFound,
        r if r.mal_demande() => Code::BadParams,
        _ => Code::InvalidState,
    };
    let e = Error::new(code, r.to_string());
    if let Some(raison) = r.raison() { e.with(json!({"reason": raison})) } else { e }
}

// Annuler, refaire

/// Ce que le projet contient. Ce que l'écran a dessiné viendra avec lui (lot 5).
fn recenser(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let lignes = montre::lignes(doc);
    let mut genres = json!({"clip": 0, "group": 0, "aux": 0, "midi": 0});
    let (mut blocs, mut envois, mut d_envoi, mut notes, mut instances, mut profond) = (0, 0, 0, 0, 0, 0);
    let mut plugins = doc.stems.iter().flat_map(|s| s.plugins.iter()).filter(|p| !p.est_un_repere()).count();
    for l in &lignes {
        let o = l.objet;
        let n = &mut genres[contenu::genre(o)];
        *n = (n.as_u64().unwrap_or(0) + 1).into();
        profond = profond.max(l.profondeur);
        envois += o.sends.len();
        d_envoi += o.sends.iter().map(|e| e.plugins.len()).sum::<usize>();
        notes += if let Genre::Midi(m) = &o.kind { m.notes.len() } else { 0 };
        instances += usize::from(o.definition_id.is_some());
        let siens = || o.plugins.iter().chain(o.instruments().iter()).filter(|p| !p.est_un_repere());
        let racks = siens().filter(|p| p.rack.is_some()).count();
        (blocs, plugins) = (blocs + racks, plugins + siens().count() - racks);
    }
    done(json!({"objects": genres, "objects_total": lignes.len(), "max_group_depth": profond, "stems": doc.stems.len(),
        "object_definitions": doc.object_definitions.len(), "object_instances": instances, "plugins": plugins, "racks": blocs,
        "sends": envois, "plugins_on_sends": d_envoi, "midi_notes": notes, "undo_depth": s.project.historique.profondeur()}))
}

fn annuler(s: &mut Session, _: &R, _: &Params) -> Answer {
    s.capture();
    if s.project.annuler() { remis(s) } else { Err(Error::new(Code::InvalidState, "nothing to undo")) }
}

fn refaire(s: &mut Session, _: &R, _: &Params) -> Answer {
    s.capture();
    if s.project.refaire() { remis(s) } else { Err(Error::new(Code::InvalidState, "nothing to redo")) }
}

fn remis(s: &mut Session) -> Answer {
    crate::cables::eteindre_les_impossibles(s);
    ou_en_est(s)
}

fn ou_en_est(s: &Session) -> Answer {
    let h = &s.project.historique;
    done(json!({"can_undo": h.peut_annuler(), "can_redo": h.peut_refaire()}))
}

// Le tempo du projet

fn regler_le_tempo(s: &mut Session, _: &R, p: &Params) -> Answer {
    let demande = p.num("bpm")?;
    if demande <= 0.0 {
        return Err(mauvais("bpm must be a positive number"));
    }
    let carte = s.project.doc.carte();
    let Some(avant) = carte.bpm_constant() else {
        let message = "the tempo follows a curve: set its points with project.set_tempo_map";
        return Err(Error::new(Code::InvalidState, message));
    };
    // Ce que le champ du transport garde d'un tempo.
    let bpm = (demande.clamp(BPM_MIN, BPM_MAX) * 1e4).round() / 1e4;
    if bpm != avant {
        let points = carte.points().iter().map(|p| Point::new(p.at, bpm)).collect();
        s.project.changer_le_tempo(|p| p.faire(|d| Ok(tempo::changer_la_carte(d, carte.avec_points(points), &mut id))))?;
    }
    let mut reponse =
        json!({"tempo": bpm, "previous": avant, "changed": bpm != avant, "grid_mode": s.project.doc.grid_mode.mot()});
    if (demande - bpm).abs() > 0.01 + 1e-5 * bpm {
        reponse["limited"] = json!({"bpm": bpm}); // M-APP-06
    }
    done(reponse)
}

fn regler_la_mesure(s: &mut Session, _: &R, p: &Params) -> Answer {
    let premiere = mesure(0.0, p.int("numerator")? as f64, p.int("denominator")? as f64)?;
    let (n, d) = (premiere.numerator, premiere.denominator);
    let carte = s.project.doc.carte();
    let mut mesures = carte.mesures().to_vec();
    if (mesures[0].numerator, mesures[0].denominator) != (n, d) {
        mesures[0] = premiere;
        s.project.faire(|doc| Ok(tempo::changer_la_carte(doc, carte.avec_mesures(mesures), &mut id)))?;
    }
    let doc = &s.project.doc;
    let temps = 60.0 / carte.points()[0].bpm * 4.0 / d as f64;
    let aimant = Aimant::nouveau(doc.grid_mode, tempo::cadre_du_projet(doc), doc.zoom());
    done(
        json!({"numerator": n, "denominator": d, "beat_seconds": temps, "bar_seconds": temps * n as f64, "grid": aimant.pas(0.0)}),
    )
}

fn carte_du_projet(s: &mut Session, _: &R, p: &Params) -> Answer {
    done(decrire(&s.project.doc.carte(), &instants(p)?))
}

fn regler_la_carte(s: &mut Session, _: &R, p: &Params) -> Answer {
    let carte = carte_donnee(p, &s.project.doc.carte())?;
    poser(s, p, None, carte)?;
    done(decrire(&s.project.doc.carte(), &[]))
}

fn regler_un_passage(s: &mut Session, _: &R, p: &Params) -> Answer {
    let groupe = opt_identifiant(p, "group")?;
    let carte = carte_de(&s.project.doc, groupe)?;
    let (de, a) = (p.num("from")?, p.num("to")?);
    if de < 0.0 || a <= de {
        return Err(mauvais("'from' must be >= 0 and 'to' after it"));
    }
    let signature = p.opt_int("numerator")?.zip(p.opt_int("denominator")?);
    if let Some((n, d)) = signature.filter(|(n, d)| mesure(0.0, *n as f64, *d as f64).is_err()) {
        return Err(mauvais(format!("not a time signature: {n}/{d}")));
    }
    let bpm = p.opt_num("bpm")?.map(|b| b.clamp(BPM_MIN, BPM_MAX));
    poser(s, p, groupe, carte.passage(de..a, bpm, signature))?;
    done(decrire(&carte_de(&s.project.doc, groupe)?, &[]))
}

/// La carte du projet, ou celle qu'un groupe a pour lui.
fn carte_de(doc: &Document, groupe: Option<Id>) -> Result<Carte, Error> {
    let Some(id) = groupe else { return Ok(doc.carte()) };
    let propre = doc.trouver(id).and_then(|g| g.own_tempo.as_deref());
    propre.map(|c| c.map.clone()).ok_or_else(|| refus(Refus::PasDeTempoPropre))
}

/// Pose une carte. `continuing` : la valeur suivante du même geste.
fn poser(s: &mut Session, p: &Params, groupe: Option<Id>, carte: Carte) -> Result<(), Error> {
    let suite = p.opt_bool("continuing")?.unwrap_or(false);
    let mots = &s.words;
    let cle = groupe.map_or("tempo".into(), |g| format!("tempo {g}"));
    let geste = |d: &Document| match groupe {
        Some(g) => {
            tempo::changer_la_carte_du_groupe(d, g, carte, &mut id).map(|d| regler_ce_qu_il_recouvre(d, g, mots)).map_err(refus)
        }
        None => Ok(tempo::changer_la_carte(d, carte, &mut id)),
    };
    s.project.changer_le_tempo(|p| p.suivre(&cle, suite, geste))
}

/// Un groupe dont la longueur a changé avec son tempo couvre peut-être son voisin.
fn regler_ce_qu_il_recouvre(doc: Document, groupe: Id, mots: &Mots) -> Document {
    let mut ids = id;
    let mut a = Atelier::new(&doc, &mut ids, mots);
    recouvre::regler(&mut a, groupe);
    a.finir()
}

// Le tempo d'un groupe

fn tempo_du_groupe(s: &mut Session, _: &R, p: &Params) -> Answer {
    let g = identifiant(p, "id")?;
    tempo::groupe(&s.project.doc, g).map_err(refus)?;
    reponse_du_groupe(s, g, &instants(p)?)
}

fn donner_ou_retirer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let g = identifiant(p, "id")?;
    tempo::groupe_reglable(&s.project.doc, g).map_err(refus)?;
    let oui = p.bool("on")?;
    let mots = &s.words;
    s.project.faire(|d| {
        let pose = if oui { tempo::donner_son_tempo(d, g) } else { tempo::retirer_son_tempo(d, g, &mut id) };
        pose.map(|d| regler_ce_qu_il_recouvre(d, g, mots)).map_err(refus)
    })?;
    reponse_du_groupe(s, g, &[])
}

fn regler_la_carte_du_groupe(s: &mut Session, _: &R, p: &Params) -> Answer {
    let g = identifiant(p, "id")?;
    tempo::groupe_reglable(&s.project.doc, g).map_err(refus)?;
    let carte = carte_donnee(p, &carte_de(&s.project.doc, Some(g))?)?;
    poser(s, p, Some(g), carte)?;
    reponse_du_groupe(s, g, &[])
}

fn reponse_du_groupe(s: &Session, id: Id, instants: &[f64]) -> Answer {
    let doc = &s.project.doc;
    let cadre = tempo::cadre_dans(doc, id);
    let depuis: Vec<f64> = instants.iter().map(|t| t - cadre.origin).collect();
    let mut reponse = decrire(&cadre.map, &depuis);
    reponse["own"] = doc.trouver(id).is_some_and(|g| g.own_tempo.is_some()).into();
    reponse["origin"] = cadre.origin.into();
    done(reponse)
}

// Une carte dans l'API

fn instants(p: &Params) -> Result<Vec<f64>, Error> {
    Ok(if p.0.contains_key("times") { p.array("times")?.iter().filter_map(Value::as_f64).collect() } else { vec![] })
}

fn decrire(carte: &Carte, instants: &[f64]) -> Value {
    let points: Vec<Value> = carte.points().iter().map(|p| json!({"at": p.at, "bpm": p.bpm})).collect();
    let mesures: Vec<Value> =
        carte.mesures().iter().map(|m| json!({"at": m.at, "numerator": m.numerator, "denominator": m.denominator})).collect();
    let mut reponse = json!({"points": points, "signatures": mesures, "varies": !carte.est_simple()});
    if !instants.is_empty() {
        let lu = |t: &f64| json!({"time": t, "crotchet": carte.noire(*t), "bpm": carte.bpm_a(*t), "bar": carte.timecode(*t)});
        reponse["times"] = instants.iter().map(lu).collect();
    }
    reponse
}

fn mesure(at: f64, n: f64, d: f64) -> Result<Mesure, Error> {
    if (1.0..=64.0).contains(&n) && n.fract() == 0.0 && [1.0, 2.0, 4.0, 8.0, 16.0, 32.0].contains(&d) {
        return Ok(Mesure::new(at, n as i64, d as i64));
    }
    Err(mauvais("numerator: 1 to 64; denominator: 1, 2, 4, 8, 16 or 32"))
}

/// `points` et `signatures` ; ce qui n'est pas donné reste celui d'`avant`.
fn carte_donnee(p: &Params, avant: &Carte) -> Result<Carte, Error> {
    let liste = |cle: &str| -> Result<Option<Vec<&Map<String, Value>>>, Error> {
        if !p.0.contains_key(cle) {
            return Ok(None);
        }
        let objets = p.array(cle)?.iter().map(Value::as_object).collect::<Option<_>>();
        objets.ok_or_else(|| mauvais(format!("{cle}: a list of objects"))).map(Some)
    };
    let nombre = |o: &Map<String, Value>, cle: &str| {
        o.get(cle).and_then(Value::as_f64).ok_or_else(|| mauvais(format!("{cle} must be a number")))
    };
    let mut carte = avant.clone();
    if let Some(points) = liste("points")? {
        let points: Vec<Point> =
            points.iter().map(|o| Ok(Point::new(nombre(o, "at")?, nombre(o, "bpm")?))).collect::<Result<_, Error>>()?;
        if points.is_empty() {
            return Err(mauvais("points: at least one"));
        }
        carte = carte.avec_points(points);
    }
    if let Some(mesures) = liste("signatures")? {
        let lue = |o: &&Map<String, Value>| mesure(nombre(o, "at")?, nombre(o, "numerator")?, nombre(o, "denominator")?);
        carte = carte.avec_mesures(mesures.iter().map(lue).collect::<Result<_, Error>>()?);
    }
    Ok(carte)
}
