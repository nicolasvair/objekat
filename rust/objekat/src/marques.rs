//! Les marqueurs : la bande, ses lignes, et ceux d'un objet. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant};
use crate::gestes::mauvais;
use crate::language::{Text, say};
use crate::objets::{impossible, objet};
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::place::{Cibles, aimanter};
use objekat_edition::reperes::{self, Marque};
use objekat_edition::tempo;
use objekat_modele::courbes::Marqueur;
use objekat_modele::{Document, Id};
use serde_json::{Value, json};
use std::collections::HashSet;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "marker_lane.create",
            summary: "Adds a row to the marker band. A row is a named layer one can show or hide, holding markers AND regions: several readings of one project can then coexist without fighting for the same strip of screen.",
            params: &[
                Param { name: "name", kind: "string", required: false, doc: "Its name. Default: numbered." },
                Param {
                    name: "color_index",
                    kind: "int",
                    required: false,
                    doc: "A hue from the object palette (0…15). Default: the next one along.",
                },
            ],
            undo: Undo::Handled,
            run: creer_une_rangee,
        },
        Command {
            name: "marker_lane.select",
            summary: "Selects a row of the band, as a click on its label does — or lets go of it when `lane` is absent or null. EXCLUSIVE with every other selection of the timeline (objects, marks, range, notes, points: they are let go of), and transient (not in the undo, not in the file). ⌘R (`debug.rename_shortcut`) then renames it. A hidden row cannot be selected (`invalid_state`). Answers `{selected: id | null}`.",
            params: &[Param {
                name: "lane",
                kind: "uuid",
                required: false,
                doc: "The row. Absent or null = let go of the selection.",
            }],
            undo: Undo::None,
            run: prendre_une_rangee,
        },
        Command {
            name: "marker_lane.rename",
            summary: "Renames a row.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "The row." },
                Param { name: "name", kind: "string", required: true, doc: "Its new name." },
            ],
            undo: Undo::Handled,
            run: nommer_une_rangee,
        },
        Command {
            name: "marker_lane.set_visible",
            summary: "Shows or hides a row. NOT a deletion: the content stays, only the band's height changes.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "The row." },
                Param { name: "visible", kind: "bool", required: true, doc: "true = shown." },
            ],
            undo: Undo::Handled,
            run: montrer_une_rangee,
        },
        Command {
            name: "marker_lane.set_color",
            summary: "The row's hue — and therefore the DEFAULT of every mark on it. A mark given a colour of its own keeps it: that is what asking for one means.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "The row." },
                Param { name: "color_index", kind: "int", required: true, doc: "A hue from the object palette (0…15)." },
            ],
            undo: Undo::Handled,
            run: colorer_une_rangee,
        },
        Command {
            name: "marker_lane.remove",
            summary: "Deletes a row AND everything on it. To give its pixels back without losing its content, `marker_lane.set_visible` is the one.",
            params: &[Param { name: "lane", kind: "uuid", required: true, doc: "The row." }],
            undo: Undo::Handled,
            run: enlever_une_rangee,
        },
        Command {
            name: "marker.add",
            summary: "Lays a marker on a row — a region as soon as `duration` is greater than zero. Time ABSOLUTE, in seconds. With no `lane`, it lands on the first visible row, and one is created if the band is empty.",
            params: &[
                Param { name: "at", kind: "number", required: true, doc: "Where, in seconds." },
                Param { name: "lane", kind: "uuid", required: false, doc: "Which row." },
                Param {
                    name: "duration",
                    kind: "number",
                    required: false,
                    doc: "Its length in seconds. 0 or absent = a point, not a region; a region is never shorter than 1 s (raised to it).",
                },
                Param { name: "name", kind: "string", required: false, doc: "Its name." },
            ],
            undo: Undo::Handled,
            run: poser,
        },
        Command {
            name: "marker.move",
            summary: "Moves a marker, and resizes it when it is a region. Time ABSOLUTE. With `snap`, both bounds go through the timeline's own snap — the door the band's drag uses, the mark left out of its own targets.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "Its row." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param { name: "at", kind: "number", required: true, doc: "Its new time, in seconds." },
                Param {
                    name: "duration",
                    kind: "number",
                    required: false,
                    doc: "Its new length. Absent = left alone. 0 turns a region back into a point. A positive length under 1 s is raised to 1 s.",
                },
                Param { name: "snap", kind: "bool", required: false, doc: "Apply snapping (default false: exact positioning)." },
            ],
            undo: Undo::Handled,
            run: deplacer,
        },
        Command {
            name: "marker.set_color",
            summary: "A marker's or a region's own hue. WITHOUT `color_index` it goes back to taking its row's, which is the default — an absent parameter is the way to say 'inherit again', since null and absent are one thing here.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "Its row." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param {
                    name: "color_index",
                    kind: "int",
                    required: false,
                    doc: "A hue from the object palette (0…15). Absent = the row's.",
                },
            ],
            undo: Undo::Handled,
            run: colorer,
        },
        Command {
            name: "marker.set_lane",
            summary: "Moves a marker or a region to another row of the band, KEEPING ITS IDENTITY — the same id, hence the same selection and the same handle for a script holding it. Its time does not change: a row is a layer of reading, not a place on the timeline.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "Its row now." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param { name: "to", kind: "uuid", required: true, doc: "The row it goes to." },
            ],
            undo: Undo::Handled,
            run: changer_de_rangee,
        },
        Command {
            name: "marker.rename",
            summary: "Renames a marker or a region.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "Its row." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param { name: "name", kind: "string", required: true, doc: "Its new name." },
            ],
            undo: Undo::Handled,
            run: nommer,
        },
        Command {
            name: "marker.remove",
            summary: "Deletes a marker or a region.",
            params: &[
                Param { name: "lane", kind: "uuid", required: true, doc: "Its row." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
            ],
            undo: Undo::Handled,
            run: enlever,
        },
        Command {
            name: "marker.select",
            summary: "Picks marks the way the hand's clicks do (the same code: `handleMarkBandClick`). `items` are markers/regions of the band ({lane, marker}), markers carried by an object ({object, marker}) and comments ({comment}). `mode` replace (default): the first is a plain click — the selection becomes it alone, and for a mark of the band the CURSOR goes to its start — and the others are ⌘-clicks; an empty list is a click on nothing, which lets go of everything. `toggle`: each item is a ⌘-click (in or out). `extend`: each item is a ⇧-click (the marks of the band between the anchor and it, in time and in rows, replace the selection). Answers with the selection.",
            params: &[
                Param {
                    name: "items",
                    kind: "array",
                    required: false,
                    doc: "The marks to click, in order. Absent or empty = a click on nothing.",
                },
                Param { name: "mode", kind: "string", required: false, doc: "replace (default) | toggle | extend." },
            ],
            undo: Undo::None,
            run: cliquer,
        },
        Command {
            name: "marker.selection",
            summary: "The marks selected — markers and regions of the band, markers carried by objects, comments — in the order they were picked, the ⇧ anchor, and the cursor. The selection is exclusive with the objects' (`selection.get` answers empty while marks are selected).",
            params: &[],
            undo: Undo::None,
            run: selection,
        },
        Command {
            name: "marker.remove_selected",
            summary: "Deletes every selected mark — ⌫'s own code. ONE undo step for the whole lot, whatever their kinds.",
            params: &[],
            undo: Undo::Handled,
            run: enlever_la_selection,
        },
        Command {
            name: "object.add_marker",
            summary: "Lays a marker inside an object (a point: a region only exists in the marker band). Give `at` for an ABSOLUTE time (the one a hand would point at) or `rel` for a time in the object's own frame; it is stored relative either way, which is what makes the object free to move afterwards. It then survives a cut, a trim, a reverse, a varispeed and a ripple, exactly as an automation curve does.",
            params: &[
                Param { name: "object", kind: "uuid", required: true, doc: "The object carrying it." },
                Param { name: "at", kind: "number", required: false, doc: "Absolute time, in seconds." },
                Param { name: "rel", kind: "number", required: false, doc: "Failing `at`: time from the start of the object." },
                Param { name: "name", kind: "string", required: false, doc: "Its name." },
            ],
            undo: Undo::Handled,
            run: poser_sur_un_objet,
        },
        Command {
            name: "object.rename_marker",
            summary: "Renames a marker carried by an object.",
            params: &[
                Param { name: "object", kind: "uuid", required: true, doc: "The object." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param { name: "name", kind: "string", required: true, doc: "Its new name." },
            ],
            undo: Undo::Handled,
            run: nommer_sur_un_objet,
        },
        Command {
            name: "object.move_marker",
            summary: "Moves a marker carried by an object. Give `at` for an ABSOLUTE time (the one a hand would point at) or `rel` for a time in the object's own frame; it is stored relative either way. With `snap` the instant goes through the timeline's own snap — the door the drag uses, the mark left out of its own targets. A negative `rel` is legal: that is a mark behind an edge, kept and not drawn. The HAND clamps to the object's window, this door does not.",
            params: &[
                Param { name: "object", kind: "uuid", required: true, doc: "The object carrying it." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param { name: "at", kind: "number", required: false, doc: "Absolute time, in seconds." },
                Param { name: "rel", kind: "number", required: false, doc: "Failing `at`: time from the start of the object." },
                Param { name: "snap", kind: "bool", required: false, doc: "Apply snapping (default false: exact positioning)." },
            ],
            undo: Undo::Handled,
            run: deplacer_sur_un_objet,
        },
        Command {
            name: "object.set_marker_color",
            summary: "The hue of a marker carried by an object. WITHOUT `color_index` it goes back to white, which is the default here: a mark laid on matter has no row to take a colour from, and white reads against any waveform.",
            params: &[
                Param { name: "object", kind: "uuid", required: true, doc: "The object." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
                Param {
                    name: "color_index",
                    kind: "int",
                    required: false,
                    doc: "A hue from the object palette (0…15). Absent = white.",
                },
            ],
            undo: Undo::Handled,
            run: colorer_sur_un_objet,
        },
        Command {
            name: "object.remove_marker",
            summary: "Deletes a marker carried by an object.",
            params: &[
                Param { name: "object", kind: "uuid", required: true, doc: "The object." },
                Param { name: "marker", kind: "uuid", required: true, doc: "The marker." },
            ],
            undo: Undo::Handled,
            run: enlever_d_un_objet,
        },
    ]
}

/// Un geste qui vise quelque chose : `absent` s'il n'est plus là.
pub fn changer(
    s: &mut Session,
    geste: impl FnOnce(&Document) -> Option<Document>,
    absent: impl FnOnce() -> Error,
) -> Result<(), Error> {
    s.project.faire(|d| geste(d).ok_or_else(absent))
}

pub fn teinte(p: &Params) -> Result<Option<i64>, Error> {
    p.opt_int("color_index")
}

// Les lignes de la bande

fn ligne_inconnue(id: Id) -> Error {
    Error::new(Code::NotFound, format!("unknown marker lane: {id}"))
}

fn creer_une_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (nom, couleur, neuf) = (p.opt_str("name")?, teinte(p)?, id());
    let numero = (s.project.doc.marker_lanes.len() + 1).to_string();
    let nom = nom.map_or_else(|| say(s.language, Text::MarkerRow, &[&numero]), str::to_owned);
    changer(s, |d| Some(reperes::ajouter_une_rangee(d, neuf, nom, couleur)), || ligne_inconnue(neuf))?;
    done(json!({"lane": neuf.to_string()}))
}

fn prendre_une_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let pris = if p.0.get("lane").is_none_or(Value::is_null) { None } else { Some(identifiant(p, "lane")?) };
    if let Some(id) = pris {
        if !reperes::rangee(&s.project.doc, id).ok_or_else(|| ligne_inconnue(id))?.is_visible {
            return Err(impossible(&format!("hidden row: {id}")));
        }
        s.project.tout_lacher();
    }
    s.project.selection.prendre_une_rangee(pris);
    done(json!({"selected": pris.map(|i| i.to_string())}))
}

fn nommer_une_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, nom) = (identifiant(p, "lane")?, p.str("name")?);
    changer(s, |d| reperes::changer_la_rangee(d, id, |r| r.name = nom.into()), || ligne_inconnue(id))?;
    done(json!({"lane": id.to_string()}))
}

fn montrer_une_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, visible) = (identifiant(p, "lane")?, p.bool("visible")?);
    changer(s, |d| reperes::changer_la_rangee(d, id, |r| r.is_visible = visible), || ligne_inconnue(id))?;
    done(json!({"lane": id.to_string(), "visible": visible}))
}

fn colorer_une_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, couleur) = (identifiant(p, "lane")?, p.int("color_index")?);
    changer(s, |d| reperes::changer_la_rangee(d, id, |r| r.color_index = couleur), || ligne_inconnue(id))?;
    done(json!({"lane": id.to_string(), "color_index": couleur}))
}

fn enlever_une_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "lane")?;
    let portes = reperes::rangee(&s.project.doc, id).ok_or_else(|| ligne_inconnue(id))?.markers.iter();
    let portes: Vec<Marque> = portes.filter_map(|m| Some(Marque::Bande { rangee: id, id: m.id? })).collect();
    changer(s, |d| Some(reperes::enlever_la_rangee(d, id)), || ligne_inconnue(id))?;
    s.project.selection.lacher_les_marques(&portes);
    done(json!({"removed": id.to_string()}))
}

// Un marqueur, dans la bande ou sur un objet

/// Le porteur et le marqueur, comme la réponse les redit.
fn nommes(m: Marque) -> Value {
    match m {
        Marque::Bande { rangee, id } => json!({"lane": rangee.to_string(), "marker": id.to_string()}),
        Marque::Objet { objet, id } => json!({"object": objet.to_string(), "marker": id.to_string()}),
        Marque::Commentaire(id) => json!({"comment": id.to_string()}),
    }
}

fn de_la_bande(p: &Params) -> Result<Marque, Error> {
    Ok(Marque::Bande { rangee: identifiant(p, "lane")?, id: identifiant(p, "marker")? })
}

fn d_un_objet(p: &Params) -> Result<Marque, Error> {
    Ok(Marque::Objet { objet: identifiant(p, "object")?, id: identifiant(p, "marker")? })
}

fn absente(m: Marque) -> Error {
    let ou = if matches!(m, Marque::Objet { .. }) { "object" } else { "row" };
    Error::new(Code::NotFound, format!("no such marker on that {ou}"))
}

fn regler(s: &mut Session, m: Marque, f: impl FnOnce(&mut Marqueur)) -> Result<(), Error> {
    changer(s, |d| reperes::changer(d, m, f), || absente(m))
}

fn nommer_la_marque(s: &mut Session, p: &Params, m: Marque) -> Answer {
    let nom = p.str("name")?;
    regler(s, m, |m| m.name = nom.into())?;
    done(nommes(m))
}

fn colorer_la_marque(s: &mut Session, p: &Params, m: Marque) -> Answer {
    let couleur = teinte(p)?;
    regler(s, m, |m| m.color_index = couleur)?;
    let mut reponse = nommes(m);
    reponse["color_index"] = couleur.into();
    done(reponse)
}

fn enlever_la_marque(s: &mut Session, m: Marque, id: Id) -> Answer {
    changer(s, |d| reperes::marqueur(d, m).map(|_| reperes::enlever(d, &[m])), || absente(m))?;
    s.project.selection.lacher_les_marques(&[m]);
    done(json!({"removed": id.to_string()}))
}

/// L'aimant de la timeline, même coupé : ce marqueur ne s'attire pas lui-même.
fn aimante(d: &Document, sauf: Id, t: f64) -> f64 {
    aimanter(d, tempo::cadre_du_projet(d), &Cibles::montrees(d, &HashSet::from([sauf])), t, None).debut
}

fn poser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let voulue = p.0.contains_key("lane").then(|| identifiant(p, "lane")).transpose()?;
    if let Some(id) = voulue.filter(|id| reperes::rangee(&s.project.doc, *id).is_none()) {
        return Err(ligne_inconnue(id));
    }
    let (t, duree) = (p.num("at")?, reperes::duree(p.opt_num("duration")?.unwrap_or(0.0)));
    let (nom, neuf) = (p.opt_str("name")?.unwrap_or_default().to_owned(), id());
    // Dans une bande vide, sa première ligne naît du même geste.
    let (ligne, neuve) = match voulue.or_else(|| reperes::rangee_par_defaut(&s.project.doc)) {
        Some(ligne) => (ligne, None),
        None => (id(), Some(say(s.language, Text::MarkerRowDefault, &[]))),
    };
    let marque = Marque::Bande { rangee: ligne, id: neuf };
    let geste = |d: &Document| match neuve {
        Some(nom_de_la_ligne) => {
            reperes::poser(&reperes::ajouter_une_rangee(d, ligne, nom_de_la_ligne, None), marque, t, duree, nom)
        }
        None => reperes::poser(d, marque, t, duree, nom),
    };
    changer(s, geste, || ligne_inconnue(ligne))?;
    done(nommes(marque))
}

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (marque, marqueur) = (de_la_bande(p)?, identifiant(p, "marker")?);
    let (mut t, mut duree) = (p.num("at")?, p.opt_num("duration")?);
    if p.opt_bool("snap")?.unwrap_or(false) {
        // Une région s'aimante des deux bouts.
        let (d, fin) = (&s.project.doc, duree.map(|d| t + d));
        t = aimante(d, marqueur, t);
        duree = fin.map(|fin| (aimante(d, marqueur, fin) - t).max(0.0));
    }
    regler(s, marque, |m| {
        m.time = t;
        m.duration = duree.map_or(m.duration, reperes::duree);
    })?;
    let mut reponse = nommes(marque);
    if let Some(m) = reperes::marqueur(&s.project.doc, marque) {
        (reponse["at"], reponse["duration"]) = (m.time.into(), m.duration.into());
    }
    done(reponse)
}

fn colorer(s: &mut Session, _: &R, p: &Params) -> Answer {
    colorer_la_marque(s, p, de_la_bande(p)?)
}

fn nommer(s: &mut Session, _: &R, p: &Params) -> Answer {
    nommer_la_marque(s, p, de_la_bande(p)?)
}

fn enlever(s: &mut Session, _: &R, p: &Params) -> Answer {
    enlever_la_marque(s, de_la_bande(p)?, identifiant(p, "marker")?)
}

fn changer_de_rangee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, id, vers) = (identifiant(p, "lane")?, identifiant(p, "marker")?, identifiant(p, "to")?);
    reperes::rangee(&s.project.doc, vers).ok_or_else(|| ligne_inconnue(vers))?;
    let (ici, la) = (Marque::Bande { rangee: de, id }, Marque::Bande { rangee: vers, id });
    changer(s, |d| reperes::changer_de_rangee(d, de, id, vers), || absente(ici))?;
    s.project.selection.suivre_la_marque(ici, la);
    done(nommes(la))
}

/// Un objet ne porte que des marqueurs (M-EXP-09).
fn sans_duree(p: &Params) -> Result<(), Error> {
    if p.0.contains_key("duration") {
        return Err(mauvais("an object carries markers only: a region lives in the marker band (marker.add)"));
    }
    Ok(())
}

/// L'instant demandé, compté du début de l'objet.
fn instant(p: &Params, origine: f64) -> Result<f64, Error> {
    if let Some(t) = p.opt_num("at")? {
        return Ok(t - origine);
    }
    p.opt_num("rel")?.ok_or_else(|| mauvais("give 'at' (absolute) or 'rel' (from the object's start)"))
}

fn poser_sur_un_objet(s: &mut Session, _: &R, p: &Params) -> Answer {
    let porteur = identifiant(p, "object")?;
    let origine = objet(s, porteur)?.start_time;
    sans_duree(p)?;
    let (nom, t) = (p.opt_str("name")?.unwrap_or_default().to_owned(), instant(p, origine)?);
    let marque = Marque::Objet { objet: porteur, id: id() };
    changer(s, |d| reperes::poser(d, marque, t, 0.0, nom), || absente(marque))?;
    done(nommes(marque))
}

fn nommer_sur_un_objet(s: &mut Session, _: &R, p: &Params) -> Answer {
    nommer_la_marque(s, p, d_un_objet(p)?)
}

fn deplacer_sur_un_objet(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (marque, marqueur) = (d_un_objet(p)?, identifiant(p, "marker")?);
    let origine = objet(s, identifiant(p, "object")?)?.start_time;
    sans_duree(p)?;
    let mut t = instant(p, origine)?;
    if p.opt_bool("snap")?.unwrap_or(false) {
        t = aimante(&s.project.doc, marqueur, origine + t) - origine;
    }
    regler(s, marque, |m| m.time = t)?;
    let mut reponse = nommes(marque);
    (reponse["rel"], reponse["absolute_time"]) = (t.into(), (origine + t).into());
    done(reponse)
}

fn colorer_sur_un_objet(s: &mut Session, _: &R, p: &Params) -> Answer {
    colorer_la_marque(s, p, d_un_objet(p)?)
}

fn enlever_d_un_objet(s: &mut Session, _: &R, p: &Params) -> Answer {
    enlever_la_marque(s, d_un_objet(p)?, identifiant(p, "marker")?)
}

// Plusieurs à la fois

fn decrite(m: Marque) -> Value {
    let mut v = nommes(m);
    v["kind"] = match m {
        Marque::Bande { .. } => "lane_marker",
        Marque::Objet { .. } => "object_marker",
        Marque::Commentaire(_) => "comment",
    }
    .into();
    v
}

fn selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let marques: Vec<Value> = sel.marques(doc).into_iter().map(decrite).collect();
    done(json!({
        "count": marques.len(),
        "items": marques,
        "anchor": sel.ancre(doc).map(decrite),
        "cursor": s.project.reperes.curseur,
    }))
}

fn visee(doc: &Document, v: &Value) -> Result<Marque, Error> {
    let v =
        v.as_object().ok_or_else(|| mauvais("items: each entry is an object ({lane, marker} | {object, marker} | {comment})"))?;
    let lu = |cle: &str| {
        let lu = v.get(cle).and_then(Value::as_str).and_then(Id::parse);
        lu.ok_or_else(|| mauvais(format!("items: '{cle}' must be a UUID")))
    };
    let marque = if v.contains_key("comment") {
        Marque::Commentaire(lu("comment")?)
    } else if v.contains_key("object") {
        Marque::Objet { objet: lu("object")?, id: lu("marker")? }
    } else {
        Marque::Bande { rangee: lu("lane")?, id: lu("marker")? }
    };
    if reperes::vivantes(doc, &[marque]).contains(&marque) {
        Ok(marque)
    } else {
        Err(Error::new(Code::NotFound, format!("items: no such mark: {}", decrite(marque))))
    }
}

fn cliquer(s: &mut Session, r: &R, p: &Params) -> Answer {
    let mode = p.opt_str("mode")?.unwrap_or("replace");
    if !["replace", "toggle", "extend"].contains(&mode) {
        return Err(mauvais("mode: replace | toggle | extend"));
    }
    let mut marques: Vec<Marque> = vec![];
    if p.0.contains_key("items") {
        for v in p.array("items")? {
            let m = visee(&s.project.doc, v)?;
            if !marques.contains(&m) {
                marques.push(m);
            }
        }
    }
    let (doc, sel, reperes) = (&s.project.doc, &mut s.project.selection, &mut s.project.reperes);
    if mode == "replace" && marques.is_empty() {
        sel.lacher_toutes_les_marques();
    }
    for (i, m) in marques.into_iter().enumerate() {
        let clic = sel.cliquer(doc, m, mode == "toggle" || (mode == "replace" && i > 0), mode == "extend");
        if clic.sans_zone {
            reperes.zone = None;
        }
        if clic.sans_ligne {
            reperes.ligne = None;
        }
        reperes.curseur = clic.curseur.unwrap_or(reperes.curseur);
    }
    selection(s, r, p)
}

fn enlever_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let marques = s.project.selection.marques(&s.project.doc);
    if marques.is_empty() {
        return Err(impossible("no mark selected"));
    }
    changer(s, |d| Some(reperes::enlever(d, &marques)), || impossible("no mark selected"))?;
    s.project.selection.lacher_les_marques(&marques);
    done(json!({"removed": marques.len(), "remaining": 0}))
}
