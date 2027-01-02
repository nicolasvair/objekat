//! Les gestes de la souris, sans souris : ce que font les glisser au moment où la main lâche. Noms, textes et réponses de l'app Swift.

use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::gestes::{mauvais, refus_motive};
use crate::objets::{existants, identifiants, impossible};
use crate::places::{atelier, textes};
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::aimant::Aimant;
use objekat_edition::lacher::{self, Insertion, Ou, Porte};
use objekat_edition::notes::{Montre, montres};
use objekat_edition::place::{Cibles, aimanter};
use objekat_edition::tempo;
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Id, Objet, montre};
use serde_json::{Value, json};
use std::collections::HashSet;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "debug.move_infinite_block",
            summary: "DEBUG. The RELEASE of the drag of an infinite bus, with no mouse: the bus `id` and everything selected at the top level go `dl` DISPLAY rows down, never in time. `moved: false` = refused (an infinite bus would cover matter) or nothing to do: nothing touched, no undo point. `alt: true` = the ⌥ copy. Not present in Release builds.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The infinite bus held." },
                Param { name: "dl", kind: "int", required: true, doc: "Vertical travel, in DISPLAY rows." },
                Param { name: "alt", kind: "bool", required: false, doc: "⌥ held: a copy (default false)." },
            ],
            undo: Undo::Handled,
            run: porter_un_bloc,
        },
        Command {
            name: "debug.move_drop",
            summary: "DEBUG. The RELEASE of a move, with no mouse: the very function the drag handler calls when the hand lets go (`EditViewModel.commitMoveDrop`), fed with the grabbed object's CURRENT display row, a time travel `dt` (seconds, no snap) and a vertical travel `dl` in DISPLAY rows — what `previewOffset` draws. `alt: true` = the ⌥ copy. `ids` = the other moved objects (they must share the grabbed one's parent, as in the gesture). Answers the decision taken: `cancel` (a drop onto the moved objects' own subtree: nothing touched, no undo), `reparent` (+ `group`, `lane` of ITS frame), `move_in_source` (+ `lane`), `eject` (+ `lane` of the root), `root` (+ `lane`), and the `row` the release read. ONE undo point per call (none on `cancel`). COMMENTS travel by the same gesture: `comment` = the grabbed one (instead of `id`, for comments alone) and `comments` = every comment carried (`comment` is carried too); they move by the same `dt` / `dl`, each into the frame its target row belongs to (`dl == 0` leaves them in their frame), or, with `insert_row`, onto the rows the block opens. The answer then carries `comment_ids` (the copies' ids under `alt`) and `decision` is `none` for comments alone. `insert_row` = release in the GAP before that display row (the insertion between two lanes: the lanes below go down, the lanes the selection empties close up, nothing is overwritten); `dl` is then ignored. The answer carries `insert`: `{group|null, lane, lane_before, count, boundary}`, or null when the insertion does not apply (nobody below, inside a piano roll, the moved group's own band…) and the normal drop was done instead. Not present in Release builds.",
            params: &[
                Param {
                    name: "id",
                    kind: "uuid",
                    required: false,
                    doc: "The grabbed object (required unless `comment` is given).",
                },
                Param {
                    name: "comment",
                    kind: "uuid",
                    required: false,
                    doc: "The grabbed comment, for a move of comments alone.",
                },
                Param {
                    name: "comments",
                    kind: "array<uuid>",
                    required: false,
                    doc: "The comments carried (with the objects, or alone).",
                },
                Param {
                    name: "dl",
                    kind: "int",
                    required: false,
                    doc: "Vertical travel, in DISPLAY rows (not needed with `insert_row`).",
                },
                Param { name: "dt", kind: "double", required: false, doc: "Time travel in seconds (default 0)." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Other moved objects, same parent as `id`." },
                Param { name: "alt", kind: "bool", required: false, doc: "⌥ copy instead of a move." },
                Param {
                    name: "insert_row",
                    kind: "int",
                    required: false,
                    doc: "Insert BEFORE this display row (the gap between two lanes) instead of dropping on a lane; `dl` is then ignored.",
                },
            ],
            undo: Undo::Handled,
            run: lacher,
        },
        Command {
            name: "debug.snap_time",
            summary: "Where the grid brings an instant, marks left aside, and the lines around it, at a zoom. The bars are those `object` follows, or those of the content of display row `lane`, else the project's.",
            params: &[
                Param { name: "time", kind: "number", required: true, doc: "The instant, in seconds." },
                Param { name: "zoom", kind: "number", required: true, doc: "Pixels per second." },
                Param { name: "object", kind: "uuid", required: false, doc: "Whose bars." },
                Param { name: "lane", kind: "int", required: false, doc: "Whose row." },
            ],
            undo: Undo::None,
            run: aimanter_un_instant,
        },
        Command {
            name: "debug.move_snap",
            summary: "DEBUG. The SNAP of a plain move, with no mouse: the very function the drag handler calls on every frame (`EditViewModel.snapObjectMove`), fed with the grabbed object's CURRENT start and a raw travel `raw_dt` (seconds, what the hand asks for). `ids` = the other moved objects (they follow and are not targets). Answers the snapped travel `dt` (before the floor at 0), `start` = where the grabbed object's start would land, `use_end` (its END won), `guide` = `{time, on_target}` or null. Nothing is moved, no undo. Not present in Release builds.",
            params: &[
                Param { name: "id", kind: "uuid", required: false, doc: "The grabbed object." },
                Param {
                    name: "comment",
                    kind: "uuid",
                    required: false,
                    doc: "The grabbed COMMENT instead (its two edges are the references).",
                },
                Param { name: "raw_dt", kind: "double", required: true, doc: "Raw time travel in seconds." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Other moved objects." },
                Param {
                    name: "comments",
                    kind: "array<uuid>",
                    required: false,
                    doc: "Other moved comments (they follow and are not targets).",
                },
            ],
            undo: Undo::None,
            run: aimanter_un_objet,
        },
        Command {
            name: "debug.trim_drop",
            summary: "DEBUG. The release of an object's EDGE handle with no mouse: the selection the handler would take (the object, made the selection if it was not one; the selected comments come with it — Q-I4), the same limits (content room, floor at 0, minimum lengths, the comments' own floor: the tightest holds the whole gesture), the same commit (`commitEdgeTrim`: ONE undo point, the objects AND the selected comments cropped by the same delta). `edge` `start` (left trim, `dt` = the edge's travel) or `end` (right resize, `dt` = the change of length). No snap. Answers `dt` (the delta applied), `ids`, `comment_ids`. Not present in Release builds.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object whose handle is held." },
                Param { name: "edge", kind: "string", required: true, doc: "`start` or `end`." },
                Param { name: "dt", kind: "double", required: true, doc: "The edge's travel in seconds." },
            ],
            undo: Undo::Handled,
            run: lacher_un_bord,
        },
    ]
}

fn introuvable(quoi: &str, id: Id) -> Error {
    Error::new(Code::NotFound, format!("{quoi}: {id}"))
}

fn parent(doc: &Document, id: Id) -> Option<Id> {
    objekat_edition::arbre::chemin(doc, id).iter().rev().nth(1).map(|g| g.id)
}

fn lacher(s: &mut Session, _: &R, p: &Params) -> Answer {
    let doc = &s.project.doc;
    let mut notes: Vec<Montre> = vec![];
    let mut voulues: Vec<Id> = opt_identifiant(p, "comment")?.into_iter().collect();
    if p.0.contains_key("comments") {
        voulues.extend(identifiants(p, "comments")?);
    }
    let montrees = if voulues.is_empty() { vec![] } else { montres(doc) };
    for id in voulues {
        let vue = montrees.iter().find(|m| m.note.id == Some(id));
        let vue = vue.ok_or_else(|| introuvable("unknown comment (or not on screen)", id))?;
        if notes.iter().all(|m| m.note.id != Some(id)) {
            notes.push(vue.clone());
        }
    }
    let tenu = opt_identifiant(p, "id")?;
    if tenu.is_none() && notes.is_empty() {
        return Err(mauvais("give `id` (an object) or `comment`/`comments`"));
    }
    let mut objets = vec![];
    if let Some(id) = tenu {
        if montre::lignes(doc).iter().all(|l| l.objet.id != id) {
            return Err(introuvable("not on screen (folded ancestor?)", id));
        }
        objets.push(id);
        if p.0.contains_key("ids") {
            let source = parent(doc, id);
            for autre in existants(s, p, "ids")? {
                if parent(doc, autre) == source && !objets.contains(&autre) {
                    objets.push(autre);
                }
            }
        }
    }
    let du_premier = tenu.is_some_and(|id| parent(doc, id).is_none());
    let insere = p.0.get("insert_row").is_some_and(|v| !v.is_null());
    let porte = Porte {
        objets: &objets,
        notes: &notes,
        dt: p.opt_num("dt")?.unwrap_or(0.0),
        dl: p.opt_int("dl")?.unwrap_or(0),
        copier: p.opt_bool("alt")?.unwrap_or(false),
        avant: if insere { Some(p.int("insert_row")?) } else { None },
    };
    let r = atelier(s, |a| lacher::lacher(a, &porte).map_err(refus_motive))?;
    let pose = r.ou != Ou::Nulle && (!r.objets.is_empty() || !r.notes.is_empty());
    if porte.copier && pose {
        s.project.selection.prendre_ensemble(&r.objets, r.notes.clone());
    } else if matches!(r.ou, Ou::Entre(..)) && du_premier {
        // Comme `group.reparent` : du premier niveau à un groupe, on lâche ce qu'on y met.
        s.project.selection.lacher(&r.objets);
    }
    let mut v = json!({"row": r.montree});
    if insere {
        v["insert"] = r.insertion.as_ref().map_or(Value::Null, insertion);
    }
    if !notes.is_empty() {
        v["comment_ids"] = textes(&r.notes).into();
    }
    let (mot, ligne) = match r.ou {
        Ou::Nulle => ("cancel", None),
        Ou::Notes => ("none", None),
        Ou::DansSaSource(l) => ("move_in_source", Some(l)),
        Ou::Entre(_, l) => ("reparent", Some(l)),
        Ou::Sort(l) => ("eject", Some(l)),
        Ou::Racine(l) => ("root", Some(l)),
    };
    v["decision"] = mot.into();
    if let Some(l) = ligne {
        v["lane"] = l.into();
    }
    if let Ou::Entre(g, _) = r.ou {
        v["group"] = g.to_string().into();
    }
    done(v)
}

pub fn insertion(i: &Insertion) -> Value {
    json!({"group": i.dans.map(|g| g.to_string()), "lane": i.ligne, "lane_before": i.dessous, "count": i.nombre, "boundary": i.montree})
}

fn porter_un_bloc(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let copier = p.opt_bool("alt")?.unwrap_or(false);
    let doc = &s.project.doc;
    if !doc.trouver(id).is_some_and(Objet::est_bus_infini) {
        return Err(impossible(&format!("not an infinite bus: {id}")));
    }
    let (dl, pris, notes) = (p.int("dl")?, s.project.selection.effectifs(doc), s.project.selection.commentaires(doc));
    let r = atelier(s, |a| Ok(lacher::porter_un_bloc(a, id, &pris, &notes, dl, copier)))?;
    if r.bouge && copier {
        s.project.selection.prendre_ensemble(&r.objets, r.notes);
    }
    done(json!({"moved": r.bouge, "display": r.montrees, "base": r.lignes}))
}

fn lacher_un_bord(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let doc = &s.project.doc;
    doc.trouver(id).ok_or_else(|| introuvable("unknown object", id))?;
    let gauche = match p.str("edge")? {
        "start" => true,
        "end" => false,
        _ => return Err(mauvais("'edge': 'start' or 'end' was expected")),
    };
    let dt = p.num("dt")?;
    if !s.project.selection.objets(doc).contains(&id) {
        s.project.selection.prendre(&[id]);
    }
    let (mut ids, notes) = (s.project.selection.effectifs(doc), s.project.selection.commentaires(doc));
    if !ids.contains(&id) {
        ids.push(id);
    }
    let fait = atelier(s, |a| Ok(lacher::lacher_un_bord(a, &ids, &notes, gauche, dt)))?;
    done(json!({"dt": fait, "ids": textes(&ids), "comment_ids": textes(&notes)}))
}

fn aimanter_un_objet(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (doc, demande) = (&s.project.doc, p.num("raw_dt"));
    let mut portes: HashSet<Id> = HashSet::new();
    let (debut, duree, cadre) = if let Some(id) = opt_identifiant(p, "comment")? {
        let notes = montres(doc);
        let vue = notes.iter().find(|m| m.note.id == Some(id));
        let c = &vue.ok_or_else(|| introuvable("unknown comment (or not on screen)", id))?.note;
        portes.insert(id);
        if p.0.contains_key("comments") {
            portes.extend(identifiants(p, "comments")?);
        }
        (c.start_time, c.duration, tempo::cadre_du_projet(doc))
    } else {
        let id = identifiant(p, "id")?;
        let o = doc.trouver(id).ok_or_else(|| introuvable("unknown object", id))?;
        portes.insert(id);
        (o.start_time, o.duration, tempo::cadre_de(doc, id))
    };
    if p.0.contains_key("ids") {
        portes.extend(existants(s, p, "ids")?);
    }
    let voulu = debut + demande?;
    let (arrive, guide, cible, par_la_fin) = if doc.snap_enabled {
        let r = &s.project.reperes;
        let curseur = (r.ligne.is_some() && r.zone.is_none()).then_some(r.curseur);
        let la = aimanter(doc, cadre, &Cibles::montrees(doc, &portes).avec_le_curseur(curseur), voulu, Some(duree));
        (la.debut, la.guide, la.sur_une_cible, la.par_la_fin)
    } else {
        (voulu, voulu, false, false)
    };
    done(json!({"dt": arrive - debut, "start": debut + (arrive - debut), "use_end": par_la_fin,
        "guide": {"time": guide, "on_target": cible}}))
}

/// Ce que suit le contenu d'une ligne affichée ; les courbes d'un groupe ont ses mesures aussi.
fn cadre_a_la_ligne(doc: &Document, ligne: i64) -> Cadre {
    let lignes = montre::lignes(doc);
    let courbes = |l: &&montre::Ligne| l.objet.automation_open && (l.affichee + 1..=l.affichee + l.ouvre).contains(&ligne);
    if let Some(c) = lignes.iter().rev().filter(courbes).find_map(|l| l.objet.own_tempo.as_deref()) {
        return c.clone();
    }
    let groupe = montre::place_a_la_ligne(&lignes, doc, ligne, |_| false).0;
    groupe.map_or_else(|| tempo::cadre_du_projet(doc), |g| tempo::cadre_dans(doc, g))
}

fn aimanter_un_instant(s: &mut Session, _: &R, p: &Params) -> Answer {
    let doc = &s.project.doc;
    let cadre = match (opt_identifiant(p, "object")?, p.opt_int("lane")?) {
        (Some(id), _) => tempo::cadre_de(doc, id),
        (None, Some(ligne)) => cadre_a_la_ligne(doc, ligne),
        _ => tempo::cadre_du_projet(doc),
    };
    let aimant = Aimant::nouveau(doc.grid_mode, cadre, p.num("zoom")?);
    let t = p.num("time")?;
    let (bas, haut) = aimant.case(t);
    done(json!({"time": aimant.plus_proche(t), "lower": bas, "upper": haut}))
}
