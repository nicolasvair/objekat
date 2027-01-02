//! La zone de temps, le curseur, la boucle de lecture, et les gestes sur le temps. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant};
use crate::gestes::{mauvais, refus};
use crate::groupes::{reunir_les_suites, stem_du_groupe};
use crate::language::Text;
use crate::objets::{existants, impossible, selection};
use crate::places::{atelier, choix, plugins_des_copies, textes, verifier_la_suite};
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Command, Error, Param, Params, Registry, Undo};
use objekat_edition::coupe::{self, Cote};
use objekat_edition::place::{Cibles, aimanter};
use objekat_edition::temps::{self, Pose, Quoi};
use objekat_edition::zone::{self, PRES, Portee, Zone};
use objekat_edition::{Atelier, Boucle, notes, reunir, tempo, trous};
use objekat_modele::{Document, Id, montre};
use serde_json::{Value, json};
use std::collections::{BTreeSet, HashSet};

type R = Registry<Session>;

pub const SUR_COUPE: Param = Param {
    name: "mapping_on_cut",
    kind: "string",
    required: false,
    doc: "What becomes of the MAPPINGS aimed at an object this cut leaves in two pieces: 'left' (they stay on the left piece), 'right' (they move to the right one), 'both' (they stay AND an independent copy aims at the right piece) or 'remove'. Absent = the session's policy (`mapping.set_cut_policy`, default 'left' — the interface would ask). A cut that keeps one side asks nothing: the mappings follow the survivor. The answer says what was done (`mapping_*`).",
};
pub const PLUGINS: Param = Param {
    name: "copied_plugins",
    kind: "string",
    required: false,
    doc: "What the copies do with the PLUGINS: 'link' (an FX link shared with the original), 'copy' (their own, with the same settings; an FX link already there stays shared) or 'none' (no plugin, no FX link; the gain stages stay). Absent = 'link' — the interface would ask.",
};
const REUNIR: Param = Param {
    name: "join_groups",
    kind: "bool",
    required: false,
    doc: "true = the groups the zone would cut are JOINED (not cut: the gesture happens inside them, their window grows or shrinks, no FX link); false = cut as before. Absent = the interface asks; headless, journalled and answered false.",
};
const STEM: Param = Param {
    name: "stem",
    kind: "uuid",
    required: false,
    doc: "The new group's stem. Required when the objects are on several stems; the error lists them.",
};

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "timesel.set",
            summary: "Sets the time selection (range × display lanes).",
            params: &[
                Param { name: "start", kind: "number", required: true, doc: "Start, in seconds." },
                Param { name: "end", kind: "number", required: true, doc: "End, in seconds." },
                Param { name: "lanes", kind: "array<int>", required: false, doc: "Display lanes covered (default [0])." },
                Param {
                    name: "lane_count",
                    kind: "int",
                    required: false,
                    doc: "When 'lanes' is absent: how many lanes from 'lane'.",
                },
                Param { name: "lane", kind: "int", required: false, doc: "First lane when using 'lane_count' (default 0)." },
                Param {
                    name: "all_lanes",
                    kind: "bool",
                    required: false,
                    doc: "Every OBJECT lane the timeline has (automation rows left out) — what a drag in the time ruler traces. Wins over 'lanes'.",
                },
                Param {
                    name: "from_ruler",
                    kind: "bool",
                    required: false,
                    doc: "Writes the selection AS the ruler drag does (time or BPM half of the ruler): every object lane, and the ruler origin set — so a `timesel.ripple_delete` also carries the marker band's marks — and the selected marks (markers, regions, comments) are let go of. Implies 'all_lanes'.",
                },
                Param {
                    name: "select_objects",
                    kind: "bool",
                    required: false,
                    doc: "Also what the hand's RELEASE does — the objects AND the comments the range encloses are selected (`selection.get` → `ids`, `comment_ids`); with 'from_ruler' it is the ruler's release, without it the canvas's rubber band. ('from_ruler' alone already lets go of the selected marks, as the hand does.)",
                },
            ],
            undo: Undo::None,
            run: poser_la_zone,
        },
        Command {
            name: "timesel.clear",
            summary: "Clears the time selection (the objects stay selected).",
            params: &[],
            undo: Undo::None,
            run: oter_la_zone,
        },
        Command {
            name: "timesel.snap_probe",
            summary: "Asks the SNAP what a time selection carried by the hand would land on, and touches nothing (no move, no undo, no selection change). `dt` is the travel the hand asks for; the answer is the travel the drag would APPLY (`dt`), where the guide line would stand (`guide_time`), whether it landed on a real mark (`on_target`, the yellow guide), which edge decided (`edge`: start | end) and whether the wall at zero stopped it (`clamped`), plus the range's bounds after the travel (`start`, `end`). Precedence: a real mark (an edge, a marker, a region's bound — the grid is NOT one) within 8 px of the range's START, or of its END (nearer wins, a tie goes to the start = the caret); else the grid, on the range's bounds. The edges of the object grabbed are never a reference. The range itself stops at zero, whatever objects lie later. Without `copy` the scraps a cut leaves at the two bounds (and the objects the range crosses) are kept out of the targets, as the drag does; with `copy` (⌥) the originals stay in place and ARE targets.",
            params: &[
                Param { name: "dt", kind: "number", required: true, doc: "The travel the hand asks for, in seconds." },
                Param {
                    name: "copy",
                    kind: "bool",
                    required: false,
                    doc: "⌥: the range is COPIED, the originals stay and are targets (default false).",
                },
                Param {
                    name: "snap",
                    kind: "bool",
                    required: false,
                    doc: "Snap on or off for the probe (default true; ⌘ is neutralised).",
                },
            ],
            undo: Undo::None,
            run: sonder,
        },
        Command {
            name: "timesel.step_lane",
            summary: "Slides the TIME SELECTION one displayed row up or down, keeping its span of time and its height — the traced passage travels, the matter does not: nothing changes lane and nothing sounds different (it is what the bare ↑ / ↓ arrows do). With OBJECTS selected and no range traced, the frame they fill is adopted and travels instead, the objects being deselected. An empty row is a row like any other here. At the two ends — row 0, and the last row the timeline draws — nothing moves and the selection is kept.",
            params: &[Param { name: "by", kind: "int", required: true, doc: "-1 = one row up, +1 = one row down." }],
            undo: Undo::None,
            run: descendre_la_zone,
        },
        Command {
            name: "caret.set",
            summary: "Lays the INSERTION CARET on a display row — what a plain click in an empty part of the timeline does: the selections are let go of, and it is from there that a paste lands and that the bare arrows then walk. 'time' moves the cursor with it, the cursor being the caret's instant.",
            params: &[
                Param { name: "lane", kind: "int", required: true, doc: "Display row." },
                Param {
                    name: "time",
                    kind: "number",
                    required: false,
                    doc: "Instant, in seconds (default: the cursor where it is).",
                },
            ],
            undo: Undo::None,
            run: poser_le_curseur,
        },
        Command {
            name: "caret.step_lane",
            summary: "Moves the INSERTION CARET one displayed row up or down — what the bare ↑ / ↓ arrows do when NOTHING is selected, a click alone having laid a point of insertion. Nothing is modified and no undo is pushed. An empty row is a row like any other, and at the two ends — row 0, and the last row the timeline draws — the caret stays where it is. With a range traced or objects selected the arrows belong to `timesel.step_lane`, which is the state this command refuses.",
            params: &[Param { name: "by", kind: "int", required: true, doc: "-1 = one row up, +1 = one row down." }],
            undo: Undo::None,
            run: descendre_le_curseur,
        },
        Command {
            name: "debug.timesel_translate",
            summary: "DEBUG. Carries the time selection by hand: what straddles its edges is cut, the objects and comments inside move (`alt`: copies, the originals stay), and the zone follows. Nothing that starts after 0 goes before it. Locked time keeps every instant.",
            params: &[
                Param { name: "dt", kind: "double", required: false, doc: "Time travel in seconds (default 0)." },
                Param { name: "dl", kind: "int", required: false, doc: "Vertical travel in DISPLAY rows (default 0)." },
                Param { name: "alt", kind: "bool", required: false, doc: "⌥ copy instead of a move." },
            ],
            undo: Undo::Handled,
            run: glisser,
        },
        Command {
            name: "debug.transport_loop",
            summary: "DEBUG. Sets the playback loop's region and its mode, as the ruler does. Never saved, never undone.",
            params: &[
                Param { name: "start", kind: "number", required: false, doc: "Region start, seconds." },
                Param { name: "end", kind: "number", required: false, doc: "Region end, seconds." },
                Param { name: "enabled", kind: "bool", required: false, doc: "Loop mode (default true)." },
                Param {
                    name: "dragging",
                    kind: "bool",
                    required: false,
                    doc: "true: the region moves as a marker being dragged; false: the drag ends after this call.",
                },
            ],
            undo: Undo::None,
            run: regler_la_boucle,
        },
        Command {
            name: "debug.loop_from_selection",
            summary: "DEBUG. ⌘L: the loop becomes the time selection, or the span of what is selected, and goes on. Nothing selected = nothing happens. Answers like debug.transport_loop.",
            params: &[],
            undo: Undo::None,
            run: boucler_la_selection,
        },
        Command { name: "transport.state", summary: "Current playback state.", params: &[], undo: Undo::None, run: lecture },
        Command {
            name: "timesel.delete",
            summary: "Deletes the content of the time selection (without going through the clipboard). A hole pierced inside an object that mappings are aimed at asks, or takes `mapping_on_cut`.",
            params: &[SUR_COUPE],
            undo: Undo::Handled,
            run: effacer,
        },
        Command {
            name: "timesel.ripple_delete",
            summary: "Deletes the time selection AND closes the gap: what follows slides back, on the SELECTED lanes only, bounded by the container (a group ripples alone, the outside does not move; the container's window shrinks only if every one of its lanes was selected). A selection traced in the RULER (`timesel.set from_ruler`) also ripples the marker band and the playback loop: marks after the range slide back, points inside it go, regions and the loop lose the overlap (`markers_follow`). An object that mappings are aimed at and the passage cuts in two asks, or takes `mapping_on_cut`.",
            params: &[SUR_COUPE, REUNIR],
            undo: Undo::Handled,
            run: refermer,
        },
        Command {
            name: "timesel.insert_time",
            summary: "Opens a blank the length of the time selection at its START: what straddles that instant is cut there (a group in depth), and what stands after it slides forward, on the SELECTED lanes only, bounded by the container (the container's window grows only if every one of its lanes was selected). Infinite buses are neither cut nor moved: their curves take the blank and their finite children slide. A selection traced in the RULER (`timesel.set from_ruler`) also opens the blank in the marker band, the timeline's comments and the playback loop (`markers_follow`). One undo step; afterwards the selection is the blank, the caret at its start and nothing else selected. `invalid_state` if there is no selection, if it is refused (a consolidated object open for editing, a looping container) or if nothing moved.",
            params: &[REUNIR],
            undo: Undo::Handled,
            run: inserer,
        },
        Command {
            name: "timesel.duplicate_time",
            summary: "Duplicate time (⌥⌘D): the zone is copied right after itself and everything after it is pushed further by its length — insert time at the zone's end, then ⌘D into the blank, one undo step. The copy is left selected (the ruler's if the zone was). Without a zone, the selected objects (or `ids`) are duplicated and what follows them on their rows is pushed. `invalid_state` if there is nothing selected, if it is refused or if nothing changed.",
            params: &[
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Objects to duplicate instead of the zone." },
                REUNIR,
                PLUGINS,
            ],
            undo: Undo::Handled,
            run: dupliquer_le_temps,
        },
        Command {
            name: "timesel.group",
            summary: "Groups the content of the time selection (objects that straddle it are cut).",
            params: &[STEM],
            undo: Undo::Handled,
            run: grouper,
        },
        Command {
            name: "timesel.heal",
            summary: "Joins the objects the time selection straddles: those the range crosses on its lanes whose JUNCTION (the whole gap between two, if there is one) the range covers, by the rules of `group.heal`. What has no partner there is left alone. Refused with `invalid_state` if nothing there can be joined.",
            params: &[],
            undo: Undo::Handled,
            run: reunir_la_zone,
        },
        Command {
            name: "object.duplicate",
            summary: "Duplicates the given objects (default: the current selection, which may hold comments — alone, or together with objects, as ⌘D does). Answers `comment_ids` beside the objects.",
            params: &[Param { name: "ids", kind: "array<uuid>", required: false, doc: "Objects to duplicate." }, PLUGINS],
            undo: Undo::Bus,
            run: dupliquer,
        },
        Command {
            name: "object.split_at_caret",
            summary: "The Cut tool's Return (C + ⏎): cuts at the two edges of the time selection when there is one, else at the caret, the selected objects or failing that those of the caret's row. Refused when nothing there can be cut.",
            params: &[PLUGINS],
            undo: Undo::Handled,
            run: couper_au_curseur,
        },
        Command {
            name: "object.ripple_cut",
            summary: "Cuts an object at an instant, throws the unwanted half away AND closes the gap it leaves: the ⌥ of the cut by dragging. Acts on the given object's lane only, bounded by the container — inside a group, only objects of that group slide, and only on that lane.",
            params: &[
                Param {
                    name: "id",
                    kind: "uuid",
                    required: true,
                    doc: "The object grabbed; its half gives the hole its length.",
                },
                Param { name: "seconds", kind: "number", required: true, doc: "Instant to cut at." },
                Param { name: "keep", kind: "string", required: false, doc: "The side KEPT: 'left' (default) or 'right'." },
                SUR_COUPE,
            ],
            undo: Undo::Handled,
            run: couper_et_refermer,
        },
        Command {
            name: "object.ripple_delete",
            summary: "Deletes the given objects (default: the selection) AND closes the time they took: the ⌥⌫ with no time selection. Acts on the lanes of those objects only, bounded by the container — inside a group, only objects of that group slide, and only on those lanes.",
            params: &[Param { name: "ids", kind: "array<uuid>", required: false, doc: "Objects to ripple away." }, SUR_COUPE],
            undo: Undo::Handled,
            run: enlever_et_refermer,
        },
    ]
}

// La zone et le curseur

fn poser_la_zone(s: &mut Session, r: &R, p: &Params) -> Answer {
    let (debut, fin) = (p.num("start")?.max(0.0), p.num("end")?);
    if fin <= debut {
        return Err(mauvais("'end' must come after 'start'"));
    }
    let regle = p.opt_bool("from_ruler")?.unwrap_or(false);
    let lignes: BTreeSet<i64> = if regle || p.opt_bool("all_lanes")?.unwrap_or(false) {
        montre::lignes_d_objets(&s.project.doc)
    } else if p.0.contains_key("lanes") {
        let lue = |v: &Value| v.as_i64().map(|l| l.max(0));
        let lues = p.array("lanes")?.iter().map(lue).collect::<Option<_>>();
        lues.ok_or_else(|| mauvais("'lanes': a list of integers was expected"))?
    } else {
        let premiere = p.opt_int("lane")?.unwrap_or(0).max(0);
        (premiere..premiere.saturating_add(p.opt_int("lane_count")?.unwrap_or(1).clamp(1, 10_000))).collect()
    };
    if lignes.is_empty() {
        return Err(mauvais("no lane"));
    }
    let zone = Zone { debut, fin, lignes, regle };
    let (doc, sel) = (&s.project.doc, &mut s.project.selection);
    sel.lacher_la_rangee();
    sel.points.clear();
    if regle {
        sel.lacher_toutes_les_marques();
    }
    if p.opt_bool("select_objects")?.unwrap_or(false) {
        let dedans = |de: f64, duree: f64| de >= debut && de + duree <= fin;
        let objets = zone::sur_ces_lignes(doc, &zone.lignes, |o| dedans(o.start_time, o.duration));
        let notes = notes::montres(doc).into_iter().filter(|m| zone.lignes.contains(&m.affichee));
        let notes = notes.filter(|m| dedans(m.note.start_time, m.note.duration)).filter_map(|m| m.note.id).collect();
        sel.prendre_ensemble(&objets, notes);
    }
    s.project.reperes.zone = Some(zone);
    selection(s, r, p)
}

fn oter_la_zone(s: &mut Session, r: &R, p: &Params) -> Answer {
    s.project.selection.points = s.project.points_pris(); // ce qu'elle prenait le reste
    s.project.reperes.zone = None;
    selection(s, r, p)
}

pub fn la_zone(s: &Session) -> Result<Zone, Error> {
    s.project.reperes.zone.clone().ok_or_else(|| impossible("no time selection"))
}

/// Le cadre des objets et des commentaires sélectionnés.
fn cadre_de_la_selection(s: &Session) -> Option<Zone> {
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let (ids, pris) = (sel.objets(doc), sel.commentaires(doc));
    let lignes = montre::lignes(doc);
    let objets = lignes.iter().filter(|l| ids.contains(&l.objet.id));
    let objets = objets.map(|l| (l.affichee, l.objet.start_time, l.objet.start_time + l.objet.duration));
    let notes = if pris.is_empty() { vec![] } else { notes::montres(doc) };
    let notes = notes.iter().filter(|m| m.note.id.is_some_and(|id| pris.contains(&id)));
    let notes = notes.map(|m| (m.affichee, m.note.start_time, m.note.start_time + m.note.duration));
    let (haut, bas, debut, fin) = objets
        .chain(notes)
        .map(|(l, a, b)| (l, l, a, b))
        .reduce(|x, y| (x.0.min(y.0), x.1.max(y.1), x.2.min(y.2), x.3.max(y.3)))?;
    Some(Zone { debut, fin, lignes: (haut..=bas).collect(), regle: false })
}

/// De combien de lignes un passage de `haut` à `bas` peut descendre ou monter.
fn pas_permis(doc: &Document, haut: i64, bas: i64, voulu: i64) -> i64 {
    if voulu < 0 { voulu.max(-haut) } else { voulu.min((montre::derniere_ligne(doc) - bas).max(0)) }
}

fn avec_le_pas(s: &mut Session, r: &R, p: &Params, bouge: bool) -> Answer {
    let mut reponse = selection(s, r, p)?;
    if let objekat_api::Step::Done(v) = &mut reponse {
        v["moved"] = bouge.into();
    }
    Ok(reponse)
}

fn descendre_la_zone(s: &mut Session, r: &R, p: &Params) -> Answer {
    let posee = s.project.reperes.zone.clone();
    let adoptee = posee.is_none();
    let Some(zone) = posee.or_else(|| cadre_de_la_selection(s)) else {
        return Err(impossible("no time selection and no object selected"));
    };
    let (haut, bas) = (*zone.lignes.first().unwrap_or(&0), *zone.lignes.last().unwrap_or(&0));
    let pas = pas_permis(&s.project.doc, haut, bas, p.int("by")?);
    if pas != 0 {
        if adoptee {
            s.project.selection.vider();
        }
        let lignes = zone.lignes.iter().map(|l| l + pas).collect();
        s.project.reperes.ligne = Some(haut + pas);
        s.project.reperes.zone = Some(Zone { lignes, regle: false, ..zone });
    }
    avec_le_pas(s, r, p, pas != 0)
}

fn poser_le_curseur(s: &mut Session, r: &R, p: &Params) -> Answer {
    let ligne = p.int("lane")?.max(0);
    if let Some(t) = p.opt_num("time")? {
        s.project.reperes.curseur = t.max(0.0);
    }
    s.project.tout_lacher();
    s.project.reperes.ligne = Some(ligne);
    selection(s, r, p)
}

fn descendre_le_curseur(s: &mut Session, r: &R, p: &Params) -> Answer {
    let ligne = s.project.reperes.ligne.ok_or_else(|| impossible("no caret laid"))?;
    if s.project.reperes.zone.is_some() || !s.project.selection.objets(&s.project.doc).is_empty() {
        return Err(impossible("a selection holds the arrows: see timesel.step_lane"));
    }
    let pas = pas_permis(&s.project.doc, ligne, ligne, p.int("by")?);
    s.project.reperes.ligne = Some(ligne + pas);
    avec_le_pas(s, r, p, pas != 0)
}

fn sonder(s: &mut Session, _: &R, p: &Params) -> Answer {
    let zone = la_zone(s)?;
    let doc = &s.project.doc;
    let demande = p.num("dt")?;
    let mut sauf = HashSet::new();
    if !p.opt_bool("copy")?.unwrap_or(false) {
        // Ce qu'elle emporte, et ce qu'une coupe à ses bornes laisserait contre elle.
        for l in montre::lignes(doc) {
            let (de, a) = (l.objet.start_time, l.objet.start_time + l.objet.duration);
            let touche = (de < zone.fin && a > zone.debut) || (a - zone.debut).abs() < 1e-6 || (de - zone.fin).abs() < 1e-6;
            if l.parent.is_some_and(|g| sauf.contains(&g.id)) || (zone.lignes.contains(&l.affichee) && touche) {
                sauf.insert(l.objet.id);
            }
        }
    }
    let (mut dt, mut guide, mut cible, mut bord) = (demande, zone.debut + demande, false, "start");
    if p.opt_bool("snap")?.unwrap_or(true) {
        let cibles = Cibles::montrees(doc, &sauf);
        let la = aimanter(doc, tempo::cadre_du_projet(doc), &cibles, zone.debut + demande, Some(zone.longueur()));
        (dt, guide, cible) = (la.debut - zone.debut, la.guide, la.sur_une_cible);
        bord = if la.par_la_fin { "end" } else { "start" };
    }
    let mur = dt < -zone.debut;
    if mur {
        (dt, guide, cible, bord) = (-zone.debut, 0.0, false, "start");
    }
    done(json!({"dt": dt, "guide_time": guide, "on_target": cible, "edge": bord, "clamped": mur,
        "start": zone.debut + dt, "end": zone.fin + dt}))
}

// La boucle de lecture

fn regler_la_boucle(s: &mut Session, _: &R, p: &Params) -> Answer {
    p.opt_bool("dragging")?;
    if p.0.contains_key("start") || p.0.contains_key("end") {
        let (a, b) = (p.num("start")?, p.num("end")?);
        if b <= a {
            return Err(mauvais("'end' must come after 'start'"));
        }
        s.project.reperes.boucle = Some((a, b));
    }
    s.project.reperes.en_boucle = p.opt_bool("enabled")?.unwrap_or(true);
    la_boucle(s)
}

fn boucler_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let zone = s.project.reperes.zone.clone().or_else(|| cadre_de_la_selection(s));
    if let Some(z) = zone.filter(|z| z.fin > z.debut) {
        (s.project.reperes.boucle, s.project.reperes.en_boucle) = (Some((z.debut, z.fin)), true);
    }
    la_boucle(s)
}

fn bornes(b: Boucle) -> Value {
    b.map_or(Value::Null, |(a, b)| json!([a, b]))
}

fn la_boucle(s: &Session) -> Answer {
    done(json!({"enabled": s.project.reperes.en_boucle, "region": bornes(s.project.reperes.boucle)}))
}

/// À l'arrêt, tout est au curseur ; la lecture vient au lot 4.
fn lecture(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (r, doc) = (&s.project.reperes, &s.project.doc);
    let t = r.curseur;
    let mut reponse = json!({"playing": false, "position": t, "playhead": t, "displayed": t, "paused_at": null, "cursor": t,
        "tempo": doc.carte().points()[0].bpm, "loop_enabled": r.en_boucle});
    if r.boucle.is_some() {
        reponse["loop_region"] = bornes(r.boucle);
    }
    done(reponse)
}

// Effacer, refermer, insérer

/// Ce que deviennent les correspondances MIDI et OSC : rien encore, elles viennent avec leur lot.
pub fn avec_la_suite(mut reponse: Value) -> Answer {
    reponse["mapping_cut_choice"] = Value::Null;
    for cle in ["mapping_retargeted", "mapping_added", "mapping_removed", "mapping_unresolved"] {
        reponse[cle] = json!([]);
    }
    done(reponse)
}

fn compte(doc: &Document) -> (usize, usize) {
    (montre::lignes(doc).len(), montre::commentaires(doc).len())
}

fn effacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let zone = la_zone(s)?;
    verifier_la_suite(p)?;
    let avant = compte(&s.project.doc);
    vider_la_zone(s, &zone)?;
    let apres = compte(&s.project.doc);
    avec_la_suite(
        json!({"objects_before": avant.0, "objects_after": apres.0, "comments_before": avant.1, "comments_after": apres.1}),
    )
}

/// Efface ce que la zone contient ; rien ne change si elle est vide.
pub fn vider_la_zone(s: &mut Session, zone: &Zone) -> Result<(), Error> {
    if atelier(s, |a| Ok(zone::effacer(a, zone)))? {
        s.project.selection.prendre(&[]);
        s.project.reperes.zone = None;
    }
    Ok(())
}

/// Réunir ou couper les groupes et les aux que le geste traverse (I-EDI-10).
fn reunir(s: &mut Session, p: &Params, pris: Vec<Id>) -> Result<bool, Error> {
    let voulu = p.opt_bool("join_groups")?;
    if pris.is_empty() {
        return Ok(false);
    }
    if let Some(oui) = voulu {
        return Ok(oui);
    }
    let doc = &s.project.doc;
    let noms: Vec<String> = pris.iter().filter_map(|id| Some(s.words.nom(doc.trouver(*id)?))).collect();
    let sans_reponse = s.dialog_policy == "ask";
    let reponse = if sans_reponse { "refused" } else { "keep_cut" };
    s.answered(Text::JoinTitle, Text::JoinInfo, &noms.join(", "), reponse);
    if sans_reponse {
        let message = "this command needs an answer, nothing was done: pass join_groups: true or false";
        return Err(impossible(message).with(json!({"kind": "time_join", "objects": textes(&pris)})));
    }
    Ok(false)
}

fn refermer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let zone = la_zone(s)?;
    verifier_la_suite(p)?;
    let doc = &s.project.doc;
    let (avant, dans) = (compte(doc).0, Portee::des_lignes(doc, &zone.lignes).dans);
    let pris = temps::a_reunir(doc, &zone, Quoi::Refermer);
    let reunir = reunir(s, p, pris)?;
    fermer_la_zone(s, &zone, reunir)?;
    avec_la_suite(json!({
        "objects_before": avant,
        "objects_after": compte(&s.project.doc).0,
        "markers_follow": zone.regle && dans.is_none(),
        "closed": zone.longueur(),
        "container": dans.map(|g| g.to_string()),
    }))
}

fn fermer_la_zone(s: &mut Session, zone: &Zone, reunir: bool) -> Result<(), Error> {
    let boucle = s.project.reperes.boucle;
    let neuve = if temps::prend_le_temps(&s.project.doc, zone) {
        boucle.and_then(|b| trous::fermer_un_passage(b, &zone.temps()))
    } else {
        boucle
    };
    if sur_le_temps(s, neuve, |a| temps::refermer(a, zone, reunir).map_err(refus))?.0 {
        s.project.reperes.en_boucle &= neuve.is_some() || boucle.is_none();
        s.project.selection.prendre(&[]);
        s.project.reperes.zone = None;
    }
    Ok(())
}

/// ⌥⌫ sur une zone, sans la question.
pub fn refermer_la_zone(s: &mut Session, zone: &Zone) -> Result<(), Error> {
    let pris = temps::a_reunir(&s.project.doc, zone, Quoi::Refermer);
    let reunir = reunir(s, &Params::default(), pris)?;
    fermer_la_zone(s, zone, reunir)
}

/// Un geste qui peut déplacer aussi la boucle : un seul pas. Rend faux si rien n'a changé.
fn sur_le_temps<T>(
    s: &mut Session,
    boucle: Boucle,
    geste: impl FnOnce(&mut Atelier) -> Result<T, Error>,
) -> Result<(bool, T), Error> {
    let mut ids = id;
    let mut a = Atelier::new(&s.project.doc, &mut ids, &s.words);
    let rendu = geste(&mut a)?;
    let nouveau = a.finir();
    Ok((s.project.changer_le_temps(nouveau, boucle), rendu))
}

fn ouvrir_la_boucle(s: &Session, zone: &Zone, t: f64) -> Boucle {
    let suit = temps::prend_le_temps(&s.project.doc, zone);
    s.project.reperes.boucle.map(|b| if suit { trous::ouvrir_un_passage(b, t, zone.longueur()) } else { b })
}

fn inserer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let zone = la_zone(s)?;
    let doc = &s.project.doc;
    let portee = Portee::des_lignes(doc, &zone.lignes);
    temps::permis(doc, &portee).map_err(refus)?;
    let pris = temps::a_reunir(doc, &zone, Quoi::Inserer);
    let reunir = reunir(s, p, pris)?;
    let boucle = ouvrir_la_boucle(s, &zone, zone.debut);
    let (change, bilan) = sur_le_temps(s, boucle, |a| temps::inserer(a, &zone, reunir).map_err(refus))?;
    if !change {
        return Err(impossible("nothing to insert time into"));
    }
    s.project.selection.prendre(&[]);
    s.project.reperes.curseur = zone.debut;
    let bilan = bilan.unwrap_or_default();
    done(json!({
        "inserted": zone.longueur(),
        "cut_count": bilan.coupes,
        "shifted_count": bilan.decales,
        "markers_follow": zone.regle && portee.dans.is_none(),
        "joined": textes(&bilan.reunis),
        "container": portee.dans.map(|g| g.to_string()),
    }))
}

// Dupliquer

/// La copie est sélectionnée ; celle d'une zone, sans ses commentaires : ⌫ efface alors la zone.
fn prendre_la_copie(s: &mut Session, pose: Pose) {
    let notes = if s.project.reperes.zone.is_some() { vec![] } else { pose.notes };
    s.project.selection.prendre_ensemble(&pose.objets, notes);
}

/// La zone avance sur sa copie.
fn avancer_la_zone(s: &mut Session, zone: Zone) {
    let longueur = zone.longueur();
    s.project.reperes.zone = Some(Zone { debut: zone.fin, fin: zone.fin + longueur, ..zone });
}

fn dupliquer_le_temps(s: &mut Session, _: &R, p: &Params) -> Answer {
    let plugins = plugins_des_copies(p)?;
    if p.0.contains_key("ids") {
        let ids = existants(s, p, "ids")?;
        s.project.reperes.zone = None;
        s.project.selection.prendre(&ids);
    }
    let rien = || impossible("nothing to duplicate");
    let doc = &s.project.doc;
    let Some(zone) = s.project.reperes.zone.clone() else {
        let (ids, notes) = (s.project.selection.effectifs(doc), s.project.selection.commentaires(doc));
        let pris = temps::a_reunir_apres(doc, &ids, &notes);
        let reunir = reunir(s, p, pris)?;
        let pose = atelier(s, |a| {
            a.choix = plugins;
            temps::dupliquer(a, &ids, &notes, reunir).map_err(refus)
        })?;
        prendre_la_copie(s, pose.ok_or_else(rien)?);
        return done(json!({"ids": textes(&s.project.selection.objets(&s.project.doc))}));
    };
    temps::permis(doc, &Portee::des_lignes(doc, &zone.lignes)).map_err(refus)?;
    let pris = temps::a_reunir(doc, &zone, Quoi::Dupliquer);
    let reunir = reunir(s, p, pris)?;
    let boucle = ouvrir_la_boucle(s, &zone, zone.fin);
    let (change, pose) = sur_le_temps(s, boucle, |a| {
        a.choix = plugins;
        temps::dupliquer_la_zone(a, &zone, reunir).map_err(refus)
    })?;
    if !change {
        return Err(rien());
    }
    prendre_la_copie(s, pose.unwrap_or_default());
    s.project.reperes.curseur = zone.fin;
    let longueur = zone.longueur();
    avancer_la_zone(s, zone);
    done(json!({"duplicated": longueur}))
}

fn dupliquer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let plugins = plugins_des_copies(p)?;
    if p.0.contains_key("ids") {
        let ids = existants(s, p, "ids")?;
        s.project.selection.prendre(&ids);
    }
    let (doc, sel, zone) = (&s.project.doc, &s.project.selection, s.project.reperes.zone.clone());
    let (ids, notes) = (sel.effectifs(doc), sel.commentaires(doc));
    if ids.is_empty() && notes.is_empty() && zone.is_none() {
        return Err(impossible("no object to duplicate"));
    }
    let pose = atelier(s, |a| {
        a.choix = plugins;
        Ok(match &zone {
            Some(z) => Some(temps::repeter_la_zone(a, z)),
            None => temps::repeter(a, &ids, &notes),
        })
    })?;
    if let Some(pose) = pose.filter(|p| !p.objets.is_empty() || !p.notes.is_empty()) {
        s.project.reperes.curseur = pose.fin;
        prendre_la_copie(s, pose);
        if let Some(z) = zone {
            avancer_la_zone(s, Zone { regle: false, ..z });
        }
    }
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let ids = sel.objets(doc);
    done(json!({"ids": textes(&ids), "count": ids.len(), "comment_ids": textes(&sel.commentaires(doc))}))
}

// Couper au curseur, refermer derrière un objet

fn couper_au_curseur(s: &mut Session, _: &R, p: &Params) -> Answer {
    let plugins = plugins_des_copies(p)?;
    let rien = || impossible("no object to cut at the caret or at the edges of the time selection");
    if let Some(zone) = s.project.reperes.zone.clone() {
        let dedans = atelier(s, |a| {
            a.choix = plugins;
            zone::couper_aux_bornes(a, &zone).ok_or_else(rien)
        })?;
        s.project.selection.prendre(&dedans);
    } else {
        let (t, doc) = (s.project.reperes.curseur, &s.project.doc);
        let pris = s.project.selection.effectifs(doc);
        let vise = |l: &montre::Ligne| {
            if pris.is_empty() { Some(l.affichee) == s.project.reperes.ligne } else { pris.contains(&l.objet.id) }
        };
        let a_cheval =
            |o: &objekat_modele::Objet| !o.est_bus_infini() && o.start_time < t - PRES && o.start_time + o.duration > t + PRES;
        let ids: Vec<Id> = montre::lignes(doc).iter().filter(|l| vise(l) && a_cheval(l.objet)).map(|l| l.objet.id).collect();
        if ids.is_empty() {
            return Err(rien());
        }
        let coupe = atelier(s, |a| {
            a.choix = plugins;
            Ok(coupe::couper(a, &ids, t, None, true))
        })?;
        s.project.selection.suivre(&coupe.suivent);
    }
    done(json!({"selection": textes(&s.project.selection.objets(&s.project.doc))}))
}

fn couper_et_refermer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    if s.project.doc.trouver(id).is_none() {
        return Err(Error::new(objekat_api::Code::NotFound, "unknown object"));
    }
    let t = p.num("seconds")?;
    let cotes = [("left", Cote::Gauche), ("right", Cote::Droite)];
    let garder = choix(p, "keep", &cotes, "'keep': 'left' or 'right' was expected")?.unwrap_or(Cote::Gauche);
    verifier_la_suite(p)?;
    let avant = compte(&s.project.doc).0;
    let trou = atelier(s, |a| {
        let trou = temps::couper_et_refermer(a, id, t, garder).map_err(refus)?;
        trou.ok_or_else(|| impossible("the cut leaves no half to remove"))
    })?;
    s.project.reperes.zone = None;
    avec_la_suite(json!({
        "objects_before": avant,
        "objects_after": compte(&s.project.doc).0,
        "removed_from": trou.start,
        "removed_to": trou.end,
    }))
}

fn enlever_et_refermer(s: &mut Session, _: &R, p: &Params) -> Answer {
    if p.0.contains_key("ids") {
        let ids = existants(s, p, "ids")?;
        s.project.selection.prendre(&ids);
    }
    let doc = &s.project.doc;
    let ids = s.project.selection.effectifs(doc);
    if ids.is_empty() {
        return Err(impossible("no object selected"));
    }
    let montres = zone::sur_sa_ligne(doc, &ids);
    if montres.is_empty() {
        let message = "no selected object is on screen: a ripple acts in the scope it can see, so unfold the group first";
        return Err(impossible(message));
    }
    verifier_la_suite(p)?;
    let (avant, notes) = (compte(doc).0, s.project.selection.commentaires(doc));
    let dans =
        atelier(s, |a| temps::enlever_et_refermer(a, &ids, &notes).ok_or_else(|| impossible("the ripple would change nothing")))?;
    s.project.selection.prendre(&[]);
    avec_la_suite(json!({
        "objects_before": avant,
        "objects_after": compte(&s.project.doc).0,
        "container": dans.map(|g| g.to_string()),
    }))
}

// Grouper, glisser

fn grouper(s: &mut Session, _: &R, p: &Params) -> Answer {
    let zone = la_zone(s)?;
    let doc = &s.project.doc;
    let stem = match zone::conteneur(doc, &zone.lignes).0 {
        Some(_) => None,
        None => stem_du_groupe(s, p, &zone::freres_pris(doc, &zone, None))?,
    };
    let neuf = atelier(s, |a| zone::grouper(a, &zone, stem).ok_or_else(|| impossible("no group created")))?;
    s.project.selection.prendre(&[neuf]);
    s.project.reperes.zone = None;
    done(json!({"id": neuf.to_string()}))
}

fn reunir_la_zone(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (zone, doc) = (la_zone(s)?, &s.project.doc);
    let ids = Portee::des_lignes(doc, &zone.lignes).touches(doc, &zone.temps());
    let suites = reunir::suites(doc, &ids, Some(&zone.temps())).map_err(refus)?;
    reunir_les_suites(s, &suites)
}

fn glisser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let zone = la_zone(s)?;
    let (dt, dl) = (p.opt_num("dt")?.unwrap_or(0.0), p.opt_int("dl")?.unwrap_or(0));
    let copier = p.opt_bool("alt")?.unwrap_or(false);
    let ids = |s: &Session| montre::commentaires(&s.project.doc).iter().filter_map(|(_, c)| c.id).collect::<Vec<_>>();
    let avant = ids(s);
    let pose = atelier(s, |a| {
        let pose = zone::glisser(a, &zone, dt, dl, copier).map_err(refus)?;
        pose.ok_or_else(|| impossible("the zone takes nothing"))
    })?;
    s.project.selection.prendre(&pose.objets);
    s.project.reperes.zone = Some(pose.zone);
    let notes = if copier { ids(s).into_iter().filter(|c| !avant.contains(c)).collect() } else { pose.notes };
    done(json!({"ids": textes(&pose.objets), "comment_ids": textes(&notes)}))
}
