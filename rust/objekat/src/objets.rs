//! Ajouter, enlever, sélectionner et régler les objets. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::gestes::{mauvais, refus};
use crate::places::atelier;
use crate::projet::id;
use crate::session::Session;
use crate::temps;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::objets::{self, Place};
use objekat_edition::reglages::{self, GAIN, Teinte};
use objekat_edition::{Atelier, recouvre, reperes};
use objekat_modele::courbes::{Forme, FormeFondu};
use objekat_modele::objet::{Canaux, Clip, Couleur, MotClip};
use objekat_modele::{Document, Genre, Id, Objet, montre};
use objekat_systeme::son::Entete;
use serde_json::{Map, Value, json};
use std::path::Path;

type R = Registry<Session>;

/// Ce qui s'importe comme une vidéo (`video.import`), et ce qui se reconnaît comme une vidéo refusée.
const VIDEOS: [&str; 21] = [
    "mp4", "mov", "mkv", "webm", "avi", "flv", "wmv", "mpg", "mpeg", "ts", "m2ts", "mts", "vob", "m4v", "3gp", "3g2", "ogv",
    "mxf", "dv", "rm", "divx",
];

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "selection.all",
            summary: "Selects everything (contextual: the current group's children if there is one).",
            params: &[],
            undo: Undo::None,
            run: tout_selectionner,
        },
        Command {
            name: "selection.clear",
            summary: "Empties the selection (objects and time selection).",
            params: &[],
            undo: Undo::None,
            run: ne_rien_selectionner,
        },
        Command {
            name: "selection.set",
            summary: "Replaces the selection with the given identifiers.",
            params: &[Param { name: "ids", kind: "array<uuid>", required: true, doc: "Object identifiers." }],
            undo: Undo::None,
            run: selectionner,
        },
        Command { name: "selection.get", summary: "Current selection.", params: &[], undo: Undo::None, run: selection },
        Command {
            name: "selection.delete",
            summary: "⌫ (⌥⌫ with `option`) on the selection, as the keyboard does it: objects and comments together in ONE undo step; under the Volume / Pan / Send tool the tool's reset on the objects and nothing deleted; with `option` the objects are rippled away and the selected comments go with them. Answers the object and comment counts before and after.",
            params: &[Param {
                name: "option", kind: "bool", required: false, doc: "⌥⌫: ripple the objects (default false)."
            }],
            undo: Undo::Handled,
            run: supprimer_la_selection,
        },
        Command {
            name: "object.add",
            summary: "Adds an audio clip from a file.",
            params: &[
                Param { name: "path", kind: "string", required: true, doc: "Path to the audio file." },
                Param { name: "lane", kind: "int", required: false, doc: "Target display lane (default 0)." },
                Param { name: "start", kind: "number", required: false, doc: "Start, in seconds (default 0)." },
                Param {
                    name: "duration",
                    kind: "number",
                    required: false,
                    doc: "Length to lay down; default = the file's length.",
                },
                Param {
                    name: "group",
                    kind: "uuid",
                    required: false,
                    doc: "Lay the clip INSIDE this group (any depth, folded or not) instead of at the root. 'lane' then names the SUB-lane in the group (the child's own `lane`, not a display row; default = a new sub-lane after the last one) and 'start' is absolute, unclamped — a child may start before 0.",
                },
                Param {
                    name: "name",
                    kind: "string",
                    required: false,
                    doc: "The object's name (its label); default = the file's name. Set before the clip is laid down, so it costs no second undo step (a script that places a file and wants it named in ONE `batch` cannot use the id of an earlier sub-command).",
                },
            ],
            undo: Undo::Bus,
            run: ajouter,
        },
        Command {
            name: "object.remove",
            summary: "Deletes the given objects (default: the current selection).",
            params: &[Param { name: "ids", kind: "array<uuid>", required: false, doc: "Objects to delete." }],
            undo: Undo::Bus,
            run: enlever,
        },
        Command {
            name: "object.set_gain",
            summary: "Sets the gain (dB) of the given objects, absolute or relative.",
            params: &[
                Param { name: "db", kind: "number", required: true, doc: "Value, in dB (-96…40), kept to the tenth of a dB." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
                Param {
                    name: "relative",
                    kind: "bool",
                    required: false,
                    doc: "true = adds `db` to the current gain (default false).",
                },
            ],
            undo: Undo::Bus,
            run: gain,
        },
        Command {
            name: "object.rename",
            summary: "Renames an object (its instances follow).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object." },
                Param { name: "name", kind: "string", required: true, doc: "New name; empty = default name." },
            ],
            undo: Undo::Handled,
            run: renommer,
        },
        Command {
            name: "object.rename_many",
            summary: "Renames several objects at once, the hand's ⌘R on a multiple selection without its alert: all take `name`, numbered in the order they play (« name 1 », « name 2 »…). One undo point. Answers the ids in the order they were numbered.",
            params: &[
                Param { name: "ids", kind: "array", required: true, doc: "The objects." },
                Param { name: "name", kind: "string", required: true, doc: "The common name (empty = nothing renamed)." },
            ],
            undo: Undo::Handled,
            run: renommer_tous,
        },
        Command {
            name: "object.set_fade",
            summary: "Sets the fade in and/or fade out (seconds).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object." },
                Param { name: "in", kind: "number", required: false, doc: "Fade in." },
                Param { name: "out", kind: "number", required: false, doc: "Fade out." },
            ],
            undo: Undo::Bus,
            run: fondus,
        },
        Command {
            name: "object.set_fade_curve",
            summary: "Sets the SHAPE of the fades: a FAMILY — linear | convex | concave | sCurve | sCurveInverse — and a BEND, 0…1, saying how far the curve leaves the straight line (0 = straight whatever the family, 1 = the full shape). Independent of the fades' length — a shape set on an object with no fade shows up the moment one is pulled.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object." },
                Param { name: "in", kind: "string", required: false, doc: "Fade-in family." },
                Param { name: "out", kind: "string", required: false, doc: "Fade-out family." },
                Param {
                    name: "in_bend",
                    kind: "number",
                    required: false,
                    doc: "Fade-in bend 0…1 (default 1 with a family, else unchanged).",
                },
                Param {
                    name: "out_bend",
                    kind: "number",
                    required: false,
                    doc: "Fade-out bend 0…1 (default 1 with a family, else unchanged).",
                },
            ],
            undo: Undo::Bus,
            run: formes,
        },
        Command {
            name: "object.set_reversed",
            summary: "Plays an audio clip backwards.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target clip." },
                Param { name: "reversed", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
            ],
            undo: Undo::Bus,
            run: inverser,
        },
        Command {
            name: "object.set_channel_mode",
            summary: "Which channel(s) of a STEREO audio clip (exactly two channels) are heard, non-destructively: lr (as is, the default) | l (left channel on both sides) | r (right channel on both sides) | c (mono sum (L+R)/2 on both sides). Refuses anything that is not a stereo audio clip (mono, multichannel, group, aux, MIDI, consolidated instance, unreadable file) with invalid_state. One undo point, none if nothing changes.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target clip." },
                Param { name: "mode", kind: "string", required: true, doc: "lr | l | r | c." },
            ],
            undo: Undo::Handled,
            run: canaux,
        },
        Command {
            name: "object.set_pan",
            summary: "Pan (-1 left … +1 right).",
            params: &[
                Param { name: "pan", kind: "number", required: true, doc: "Position -1…1, written as given (no detent)." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
            ],
            undo: Undo::Bus,
            run: panoramique,
        },
        Command {
            name: "object.adjust_pan",
            summary: "Moves the pan BY a delta rather than setting it — the path the continuous gestures take (the Pan tool, the inspector's box, the ±0.1 arrows, the wheel). Every object's result clicks onto the nearest tenth, however many are held: the detent is unconditional and answers neither to the snap nor to ⌘ — only to ⇧, the fine adjustment (`fine: true`), which lifts it down to the percent. Absolute setting, and exact: object.set_pan.",
            params: &[
                Param { name: "by", kind: "number", required: true, doc: "Travel, added to the current pan." },
                Param {
                    name: "fine",
                    kind: "bool",
                    required: false,
                    doc: "⇧ held: the detent is a hundredth, not a tenth (default false).",
                },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
            ],
            undo: Undo::Bus,
            run: deplacer_le_panoramique,
        },
        Command {
            name: "object.set_mute",
            summary: "Mutes or unmutes objects.",
            params: &[
                Param { name: "muted", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
            ],
            undo: Undo::Bus,
            run: muet,
        },
        Command {
            name: "object.set_color",
            summary: "Gives objects a custom colour — a FREE colour (`color_hex`, \"#RRGGBB\") or one of the 16 old pastels (`color_index`, independent of the stem) — or takes it away: with neither (or both null) the object goes back to its stem's colour. An object holds ONE of the two: setting either clears the other. `color_hex` wins if both are given. The colour is NOT added to the menu's list of added colours (that is the hand's \"+\"). One undo point for the whole batch, however many ids. The colour of a consolidated object is shared by every placement of its definition, so those follow (`count` is the ids asked, not the placements painted). Note that a coloured clip is drawn as a rich SwiftUI view, not in the batched Canvas (`perf.census.regimes.rich_reasons.color`).",
            params: &[
                Param {
                    name: "color_hex",
                    kind: "string",
                    required: false,
                    doc: "A free colour, \"#RRGGBB\" (the \"#\" is optional). Absent / null = see color_index.",
                },
                Param {
                    name: "color_index",
                    kind: "int",
                    required: false,
                    doc: "A hue from the old pastel palette (0…15). Absent / null (and no color_hex) = no custom colour.",
                },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
            ],
            undo: Undo::Handled,
            run: couleur,
        },
        Command {
            name: "object.set_source_offset",
            summary: "Slips the content of a clip inside its window.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target clip." },
                Param { name: "offset", kind: "number", required: true, doc: "Offset into the source file, in seconds." },
            ],
            undo: Undo::Bus,
            run: caler,
        },
    ]
}

// Lire les paramètres

/// Une liste d'identifiants ; un seul, écrit sans liste, passe aussi.
pub fn identifiants(p: &Params, cle: &str) -> Result<Vec<Id>, Error> {
    if p.0.get(cle).is_some_and(Value::is_string) {
        return Ok(vec![identifiant(p, cle)?]);
    }
    let lus = p.array(cle)?.iter().map(|v| v.as_str().and_then(Id::parse)).collect::<Option<_>>();
    lus.ok_or_else(|| mauvais(format!("parameter '{cle}': a list of UUIDs was expected")))
}

pub fn existants(s: &Session, p: &Params, cle: &str) -> Result<Vec<Id>, Error> {
    let ids = identifiants(p, cle)?;
    let inconnu = ids.iter().find(|id| s.project.doc.trouver(**id).is_none());
    inconnu.map_or(Ok(()), |id| Err(refus(objekat_edition::Refus::ObjetInconnu(*id))))?;
    Ok(ids)
}

/// Les objets visés : ceux qu'on nomme, sinon la sélection.
pub fn cibles(s: &Session, p: &Params) -> Result<Vec<Id>, Error> {
    let ids = if p.0.contains_key("ids") { existants(s, p, "ids")? } else { s.project.selection.effectifs(&s.project.doc) };
    if ids.is_empty() { Err(impossible("no target object")) } else { Ok(ids) }
}

pub fn impossible(pourquoi: &str) -> Error {
    Error::new(Code::InvalidState, pourquoi)
}

pub fn objet(s: &Session, id: Id) -> Result<&Objet, Error> {
    s.project.doc.trouver(id).ok_or_else(|| refus(objekat_edition::Refus::ObjetInconnu(id)))
}

/// Dit ce qui a été borné : demandé, gardé, et ce que l'arrondi explique (M-APP-06).
pub fn borne(reponse: &mut Value, nom: &str, demande: Option<f64>, garde: f64, arrondi: f64) {
    if demande.is_some_and(|d| (d - garde).abs() > arrondi + 1e-5 * garde.abs().max(1.0)) {
        reponse["limited"][nom] = garde.into();
    }
}

// Sélection

pub fn selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let textes = |ids: Vec<Id>| ids.iter().map(Id::to_string).collect::<Vec<_>>();
    let ids = textes(sel.objets(doc));
    let mut reponse = json!({
        "count": ids.len(),
        "inspector_ids": ids,
        "ids": ids,
        "comment_ids": textes(sel.commentaires(doc)),
        "effective_ids": textes(sel.effectifs(doc)),
        // Ce que la main pose : avec l'interface, au lot 5.
        "inspector_requests": 0,
        "inspected_id": null,
        "selected_note_ids": [],
        "focused_midi_clip": null,
    });
    let reperes = &s.project.reperes;
    if let Some(ligne) = reperes.ligne {
        reponse["caret"] = json!({"lane": ligne, "time": reperes.curseur});
    }
    if let Some(z) = &reperes.zone {
        reponse["time_selection"] = json!({"start": z.debut, "end": z.fin, "lanes": z.lignes});
    }
    done(reponse)
}

fn tout_selectionner(s: &mut Session, r: &R, p: &Params) -> Answer {
    if s.project.selection.tout_prendre(&s.project.doc, s.project.reperes.ligne) {
        s.project.reperes.zone = None;
    }
    selection(s, r, p)
}

fn ne_rien_selectionner(s: &mut Session, r: &R, p: &Params) -> Answer {
    s.project.tout_lacher();
    selection(s, r, p)
}

fn selectionner(s: &mut Session, r: &R, p: &Params) -> Answer {
    let ids = existants(s, p, "ids")?;
    s.project.selection.prendre(&ids);
    selection(s, r, p)
}

// Ajouter, enlever

fn ajouter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let texte = p.str("path")?;
    let chemin = Path::new(texte);
    let Ok(disque) = chemin.metadata() else {
        return Err(Error::new(Code::NotFound, format!("file not found: {texte}")));
    };
    let fin = chemin.extension().unwrap_or_default().to_string_lossy().to_lowercase();
    if VIDEOS.contains(&&*fin) {
        return Err(mauvais(format!("{} is a video: use video.import", montre::nom_de_fichier(texte))));
    }
    // Les autres formats demandent un décodeur : lot 3.
    let entete = Entete::lire(chemin)
        .map_err(|e| mauvais(format!("cannot read {} ({e}): WAV, AIFF or FLAC", montre::nom_de_fichier(texte))))?;
    let duree = p.opt_num("duration")?.unwrap_or(entete.duree());
    if duree <= 0.0 {
        return Err(mauvais("length is zero or negative"));
    }
    let debut = p.opt_num("start")?.unwrap_or(0.0);
    let (groupe, ligne) = (opt_identifiant(p, "group")?, p.opt_int("lane")?);
    let (place, debut) = match groupe {
        Some(g) => (Place::Groupe(g, ligne), debut),
        None => (Place::Montree(ligne.unwrap_or(0)), debut.max(0.0)),
    };
    let clip = Clip {
        mot: MotClip::Clip,
        file_path: texte.into(),
        source_offset: 0.0,
        file_duration: entete.duree(),
        speed_ratio: 1.0,
        is_reversed: false,
        reste: Default::default(),
    };
    let neuf = id();
    let mut o = Objet::nouveau(neuf, debut, duree, Genre::Clip(clip));
    o.file_size = i64::try_from(disque.len()).ok();
    o.label = p.opt_str("name")?.filter(|n| !n.is_empty()).map(str::to_owned);
    let (mots, mut ids, solo) = (&s.words, id, &mut s.solo);
    s.project.faire(|d| {
        let pose = objets::poser(d, o, place).map_err(refus)?;
        let mut a = Atelier::new(&pose, &mut ids, mots);
        recouvre::regler(&mut a, neuf);
        solo.heriter(&a.morceaux);
        Ok::<_, Error>(a.finir())
    })?;
    let o = objet(s, neuf)?;
    let parent = objekat_edition::arbre::chemin(&s.project.doc, neuf).iter().rev().nth(1).map(|g| g.id.to_string());
    done(json!({"id": neuf.to_string(), "lane": o.lane, "start": o.start_time, "duration": o.duration, "parent": parent}))
}

fn enlever(s: &mut Session, _: &R, p: &Params) -> Answer {
    if p.0.contains_key("ids") {
        let ids = existants(s, p, "ids")?;
        s.project.selection.prendre(&ids);
    }
    let ids = s.project.selection.effectifs(&s.project.doc);
    if ids.is_empty() {
        return Err(impossible("no object to delete"));
    }
    regler(s, |d| objets::enlever(d, &ids))?;
    s.project.selection.prendre(&[]);
    done(json!({"removed": ids.len()}))
}

fn supprimer_la_selection(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let (ids, commentaires) = (sel.effectifs(doc), sel.commentaires(doc));
    let marques = sel.marques(doc);
    if ids.is_empty() && marques.is_empty() {
        return Err(impossible("nothing selected"));
    }
    let option = p.opt_bool("option")?.unwrap_or(false);
    let compte = |d: &Document| (montre::lignes(d).len(), montre::commentaires(d).len());
    let avant = compte(doc);
    match s.project.reperes.zone.clone().filter(|_| !commentaires.is_empty()) {
        // Des commentaires sélectionnés ne prennent pas ⌫ à la zone qu'on vient de tracer.
        Some(zone) if option => temps::refermer_la_zone(s, &zone)?,
        Some(zone) => temps::vider_la_zone(s, &zone)?,
        None if marques.len() > commentaires.len() => {
            regler(s, |d| reperes::enlever(d, &marques))?;
            s.project.selection.lacher_les_marques(&marques);
        }
        None if option => refermer_la_selection(s, &ids, &commentaires)?,
        None => {
            regler(s, |d| objets::enlever_les_commentaires(&objets::enlever(d, &ids), &commentaires))?;
            s.project.selection.vider();
        }
    }
    let apres = compte(&s.project.doc);
    done(json!({"objects_before": avant.0, "objects_after": apres.0, "comments_before": avant.1, "comments_after": apres.1}))
}

/// ⌥⌫ : le temps des objets se referme, et celui des commentaires que rien n'emporte.
fn refermer_la_selection(s: &mut Session, ids: &[Id], commentaires: &[Id]) -> Result<(), Error> {
    let change = atelier(s, |a| {
        let ferme = objekat_edition::temps::enlever_et_refermer(a, ids, commentaires).is_some();
        if !ids.is_empty() {
            a.doc = objets::enlever_les_commentaires(&a.doc, commentaires);
        }
        Ok(ferme || !ids.is_empty())
    })?;
    if change {
        s.project.selection.vider();
    }
    Ok(())
}

/// Un geste qui ne peut pas être refusé.
fn regler(s: &mut Session, geste: impl FnOnce(&Document) -> Document) -> Result<(), Error> {
    s.project.faire(|d| Ok(geste(d)))
}

// Gain, panoramique, muet, couleur

fn gain(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (db, relatif) = (p.num("db")?, p.opt_bool("relative")?.unwrap_or(false));
    let ids = if p.0.contains_key("ids") {
        let ids = existants(s, p, "ids")?;
        s.project.selection.prendre(&ids);
        ids
    } else {
        s.project.selection.objets(&s.project.doc)
    };
    if ids.is_empty() {
        return Err(impossible("no target object"));
    }
    regler(s, |d| reglages::gain(d, &ids, db as f32, relatif))?;
    let gains: Map<String, Value> =
        ids.iter().filter_map(|id| Some((id.to_string(), s.project.doc.trouver(*id)?.volume.into()))).collect();
    let mut reponse = json!({"count": gains.len(), "gains": gains});
    let garde = db.clamp(f64::from(*GAIN.start()), f64::from(*GAIN.end()));
    borne(&mut reponse, "db", (!relatif).then_some(db), garde, 0.051);
    done(reponse)
}

fn panoramique(s: &mut Session, _: &R, p: &Params) -> Answer {
    let demande = p.num("pan")?;
    let pan = (demande as f32).clamp(-1.0, 1.0);
    let ids = cibles(s, p)?;
    regler(s, |d| reglages::panoramique(d, &ids, pan))?;
    let mut reponse = json!({"count": ids.len(), "pan": pan});
    borne(&mut reponse, "pan", Some(demande), pan.into(), 0.0);
    done(reponse)
}

fn deplacer_le_panoramique(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, fin) = (p.num("by")? as f32, p.opt_bool("fine")?.unwrap_or(false));
    let ids = cibles(s, p)?;
    regler(s, |d| reglages::deplacer_le_panoramique(d, &ids, de, fin))?;
    let pans: Vec<f32> = ids.iter().filter_map(|id| Some(s.project.doc.trouver(*id)?.pan)).collect();
    done(json!({"count": ids.len(), "pans": pans}))
}

fn muet(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (ids, voulu) = (cibles(s, p)?, p.opt_bool("muted")?);
    regler(s, |d| reglages::muet(d, &ids, voulu))?;
    let muets: Map<String, Value> =
        ids.iter().filter_map(|id| Some((id.to_string(), s.project.doc.trouver(*id)?.is_muted.into()))).collect();
    done(json!({"count": ids.len(), "muted": muets}))
}

fn couleur(s: &mut Session, _: &R, p: &Params) -> Answer {
    let ids = cibles(s, p)?;
    let donne = |cle: &str| p.0.get(cle).filter(|v| !v.is_null());
    let teinte = if let Some(v) = donne("color_hex") {
        let lue = v.as_str().and_then(Couleur::parse).ok_or_else(|| mauvais("'color_hex': \"#RRGGBB\""))?;
        Some(Teinte::Libre(lue))
    } else if donne("color_index").is_some() {
        let n = p.int("color_index")?;
        if !(0..16).contains(&n) {
            return Err(mauvais("'color_index': 0\u{2026}15"));
        }
        Some(Teinte::Pastel(n))
    } else {
        None
    };
    regler(s, |d| reglages::couleur(d, &ids, teinte))?;
    let (libre, pastel) = match teinte {
        Some(Teinte::Libre(c)) => (Some(c.to_string()), None),
        Some(Teinte::Pastel(n)) => (None, Some(n)),
        None => (None, None),
    };
    done(json!({"count": ids.len(), "color_hex": libre, "color_index": pastel}))
}

// Noms

fn renommer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    objet(s, id)?;
    let (nom, mots) = (p.str("name")?, &s.words);
    s.project.faire(|d| reglages::renommer(d, id, nom, mots).map_err(refus))?;
    done(json!({"id": id.to_string(), "name": nom_montre(s, id)}))
}

fn renommer_tous(s: &mut Session, _: &R, p: &Params) -> Answer {
    let ids = existants(s, p, "ids")?;
    let (nom, mots) = (p.str("name")?, &s.words);
    let mut ordre = vec![];
    s.project.faire(|d| {
        let (doc, faits) = reglages::renommer_tous(d, &ids, nom, mots).map_err(refus)?;
        ordre = faits;
        Ok::<_, Error>(doc)
    })?;
    let noms: Vec<String> = ordre.iter().map(|id| nom_montre(s, *id)).collect();
    done(json!({"ids": ordre.iter().map(Id::to_string).collect::<Vec<_>>(), "names": noms}))
}

fn nom_montre(s: &Session, id: Id) -> String {
    let doc = &s.project.doc;
    doc.trouver(id).map_or(String::new(), |o| s.words.nom_montre(o, doc.record_inputs.as_ref()))
}

// Fondus

fn fondus(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    objet(s, id)?;
    let (entree, sortie) = (p.opt_num("in")?, p.opt_num("out")?);
    if entree.or(sortie).is_none() {
        return Err(mauvais("'in' or 'out' required"));
    }
    s.project.faire(|d| reglages::fondus(d, id, entree, sortie).map_err(refus))?;
    let o = objet(s, id)?;
    let mut reponse = formes_de(o);
    (reponse["fade_in"], reponse["fade_out"]) = (o.fade_in.into(), o.fade_out.into());
    borne(&mut reponse, "in", entree, o.fade_in, 0.0);
    borne(&mut reponse, "out", sortie, o.fade_out, 0.0);
    done(reponse)
}

fn formes_de(o: &Objet) -> Value {
    let (entree, sortie) = (&o.fade_in_curve.0, &o.fade_out_curve.0);
    json!({
        "id": o.id.to_string(),
        "fade_in_curve": entree.shape.mot(),
        "fade_out_curve": sortie.shape.mot(),
        "fade_in_bend": entree.amount,
        "fade_out_bend": sortie.amount,
    })
}

fn formes(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let o = objet(s, id)?;
    // Une famille seule veut dire la forme entière ; une courbure seule courbe la famille déjà là.
    let lue = |cle: &str, avant: &FormeFondu| -> Result<Option<FormeFondu>, Error> {
        let courbure = format!("{cle}_bend");
        let (famille, a) = (p.0.contains_key(cle), p.0.contains_key(&courbure));
        if !famille && !a {
            return Ok(None);
        }
        let mut f = avant.clone();
        if famille {
            f.0.shape = mot(p, cle, Forme::TOUS, Forme::mot)?;
        }
        f.0.amount = if a {
            p.num(&courbure)?
        } else if famille {
            1.0
        } else {
            f.0.amount
        };
        if !(0.0..=1.0).contains(&f.0.amount) {
            return Err(mauvais(format!("'{courbure}': expected 0\u{2026}1")));
        }
        Ok(Some(f))
    };
    let (entree, sortie) = (lue("in", &o.fade_in_curve)?, lue("out", &o.fade_out_curve)?);
    if entree.as_ref().or(sortie.as_ref()).is_none() {
        return Err(mauvais("'in' or 'out' required"));
    }
    s.project.faire(|d| reglages::formes(d, id, entree, sortie).map_err(refus))?;
    done(formes_de(objet(s, id)?))
}

/// Un choix écrit en toutes lettres.
fn mot<T: Copy>(p: &Params, cle: &str, tous: &[T], ecrit: fn(T) -> &'static str) -> Result<T, Error> {
    let lu = p.str(cle)?;
    tous.iter().copied().find(|v| ecrit(*v) == lu).ok_or_else(|| {
        let tous: Vec<&str> = tous.iter().map(|v| ecrit(*v)).collect();
        mauvais(format!("'{cle}': expected one of {}", tous.join(", ")))
    })
}

// Ce qu'un clip lit

fn inverser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let clip = s.project.doc.trouver(id).and_then(Objet::clip);
    let inverse = p.opt_bool("reversed")?.unwrap_or(clip.is_some_and(|c| !c.is_reversed));
    s.project.faire(|d| reglages::inverser(d, id, inverse).map_err(refus))?;
    done(json!({"id": id.to_string(), "reversed": inverse}))
}

fn canaux(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let o = objet(s, id)?;
    let voulu = mot(p, "mode", Canaux::TOUS, Canaux::mot)?;
    // Revenir au stéréo est toujours permis à un clip ; choisir demande deux canaux, et le refus dit ce qui manque.
    let pourquoi = match o.clip() {
        None => Some("not an audio clip".to_owned()),
        Some(_) if voulu == Canaux::Stereo => None,
        Some(_) if o.definition_id.is_some() => Some("a consolidated instance has no channel choice of its own".into()),
        Some(c) => match Entete::lire(Path::new(&c.file_path)) {
            Err(_) => Some("the source file cannot be read".into()),
            Ok(e) if e.canaux == 2 => None,
            Ok(e) => Some(format!("not a stereo clip ({} channel{})", e.canaux, if e.canaux == 1 { "" } else { "s" })),
        },
    };
    if let Some(pourquoi) = pourquoi {
        return Err(impossible(&pourquoi));
    }
    s.project.faire(|d| reglages::canaux(d, id, voulu).map_err(refus))?;
    done(json!({"id": id.to_string(), "channel_mode": objet(s, id)?.channel_mode.mot()}))
}

fn caler(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    if s.project.doc.trouver(id).and_then(Objet::clip).is_none() {
        return Err(refus(objekat_edition::Refus::ClipInconnu(id)));
    }
    let demande = p.num("offset")?;
    s.project.faire(|d| reglages::caler(d, id, demande).map_err(refus))?;
    let garde = objet(s, id)?.clip().map_or(0.0, |c| c.source_offset);
    let mut reponse = json!({"id": id.to_string(), "source_offset": garde});
    borne(&mut reponse, "offset", Some(demande), garde, 0.0);
    done(reponse)
}
