//! Déplacer, rogner, couper, ouvrir un crossfade. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::contenu::absent;
use crate::gestes::{mauvais, refus};
use crate::objets::{borne, existants, impossible, objet};
use crate::projet::id;
use crate::session::Session;
use crate::temps::avec_la_suite;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::copie::Choix;
use objekat_edition::coupe::{self, Cote};
use objekat_edition::croises::{self, Approche, Blocage, Demande, Tenu, Zone};
use objekat_edition::eclate::{self, Rangement};
use objekat_edition::{Atelier, arbre, objets, place};
use objekat_modele::{Id, Objet};
use objekat_systeme::son::Entete;
use serde_json::{Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "object.move",
            summary: "Moves an object: a new lane and/or a new start. An INFINITE BUS has neither start nor end, so only its lane moves, and it moves by the band's own rule: an empty row takes it, an occupied one refuses it, even by another infinite bus (invalid_state) — the same answer the drag gives. Nor can anything else be set down on the row of an infinite bus. A ROOT object cannot start before 0 (clamped); a CHILD of a group can — the wall at 0 is the group's.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Object to move." },
                Param { name: "lane", kind: "int", required: false, doc: "New lane." },
                Param { name: "start", kind: "number", required: false, doc: "New start, in seconds." },
                Param { name: "snap", kind: "bool", required: false, doc: "Apply snapping (default false: exact positioning)." },
            ],
            undo: Undo::Bus,
            run: deplacer,
        },
        Command {
            name: "object.set_duration",
            summary: "Changes an object's length (right-hand edge).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object." },
                Param { name: "duration", kind: "number", required: true, doc: "New length, in seconds." },
            ],
            undo: Undo::Bus,
            run: finir,
        },
        Command {
            name: "object.trim",
            summary: "Trims a clip: a new start AND a new length in one gesture (non-destructive, the source content does not move). The start is floored at 0 at any depth; an object whose start is already before 0 may have that head cropped, never extended further left.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object." },
                Param { name: "start", kind: "number", required: true, doc: "New start, in seconds." },
                Param { name: "duration", kind: "number", required: true, doc: "New length, in seconds." },
            ],
            undo: Undo::Bus,
            run: rogner,
        },
        Command {
            name: "object.explode",
            summary: "Cuts a plain audio clip at several instants and gathers the pieces into a fresh group, one sub-lane per piece — ONE undo for the whole thing. Refuses a group, a MIDI clip, a missing file, a looping object, cuts that are not strictly increasing and inside the object, or a piece shorter than 5 ms.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The clip to explode." },
                Param {
                    name: "cuts",
                    kind: "array<number>",
                    required: true,
                    doc: "Absolute instants to cut at, strictly increasing, each strictly inside the object.",
                },
                Param {
                    name: "lanes",
                    kind: "array<int>",
                    required: true,
                    doc: "cuts.count + 1 values: the sub-lane (0-based, relative to the new group) each piece lands on.",
                },
                Param {
                    name: "names",
                    kind: "array<string>",
                    required: false,
                    doc: "One name per SUB-LANE (size = the highest value in 'lanes' + 1) — a piece takes the name of the lane it lands on.",
                },
                Param {
                    name: "group_name",
                    kind: "string",
                    required: false,
                    doc: "The new group's own label; absent = the composed name.",
                },
                Param {
                    name: "group_lanes",
                    kind: "bool",
                    required: false,
                    doc: "true = each sub-lane's pieces are gathered into a collapsed group of their own (named by 'names'): the new group then holds one block per sub-lane. Default false.",
                },
                Param {
                    name: "fade_ms",
                    kind: "number",
                    required: false,
                    doc: "A crossfade of this length (ms) on each internal cut, capped per cut at a third of the shorter neighbour: the pieces overlap by that length around the cut and carry a linear fade-out / fade-in, so the group sums to the original. Default 0 = bare edges. Ignored for a reversed clip.",
                },
            ],
            undo: Undo::Handled,
            run: eclater,
        },
        Command {
            name: "object.split_at",
            summary: "Cuts the given objects at an instant.",
            params: &[
                Param { name: "seconds", kind: "number", required: true, doc: "Instant to cut at." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Objects to cut; default = current selection." },
                Param {
                    name: "keep",
                    kind: "string",
                    required: false,
                    doc: "The side KEPT: 'left' or 'right'. Absent = a plain division, both halves stay.",
                },
                Param {
                    name: "window_only",
                    kind: "bool",
                    required: false,
                    doc: "true = the Cut TOOL's rule for a group: only its window is cut, its children stay whole in each half (the right half gets independent copies). Default false = the deep cut that distributes the children, as before.",
                },
                Param {
                    name: "mapping_on_cut",
                    kind: "string",
                    required: false,
                    doc: "What becomes of the MAPPINGS aimed at an object this cut leaves in two pieces: 'left' (they stay on the left piece), 'right' (they move to the right one), 'both' (they stay AND an independent copy aims at the right piece) or 'remove'. Absent = the session's policy (`mapping.set_cut_policy`, default 'left' — the interface would ask). A cut that keeps one side asks nothing: the mappings follow the survivor. The answer says what was done (`mapping_*`).",
                },
                Param {
                    name: "copied_plugins",
                    kind: "string",
                    required: false,
                    doc: "What the copies do with the PLUGINS: 'link' (an FX link shared with the original), 'copy' (their own, with the same settings; an FX link already there stays shared) or 'none' (no plugin, no FX link; the gain stages stay). Absent = 'link' — the interface would ask.",
                },
            ],
            undo: Undo::Handled,
            run: couper,
        },
        Command {
            name: "crossfade.open",
            summary: "Opens the seam between two adjacent objects of one lane into a crossfade `width` seconds wide, or resizes the one already there. Opening is free because the trim is non-destructive: it re-exposes the matter the edges hid, it does not fabricate any. Symmetric when both sides have material, lopsided when only one has, refused when neither has. `width` = 0 shuts it back to a butt joint.",
            params: &[
                Param { name: "left", kind: "uuid", required: false, doc: "Left-hand object." },
                Param { name: "right", kind: "uuid", required: false, doc: "Right-hand object." },
                Param {
                    name: "at",
                    kind: "number",
                    required: false,
                    doc: "Failing a pair: the time, in seconds, of the seam to take.",
                },
                Param { name: "lane", kind: "int", required: false, doc: "With `at`: the lane (default 0)." },
                Param {
                    name: "container",
                    kind: "uuid",
                    required: false,
                    doc: "With `at`: search inside this group (default: the top level).",
                },
                Param { name: "width", kind: "number", required: true, doc: "Width of the zone, in seconds." },
                Param {
                    name: "start",
                    kind: "number",
                    required: false,
                    doc: "Where the zone should BEGIN. Default: centred on the join, which is what opening a shut seam wants. Same width plus a new start = moving the seam; a new width with one edge kept = widening from the other. A wish, not an order: it is clamped like the width.",
                },
                Param {
                    name: "cross_gap",
                    kind: "string",
                    required: false,
                    doc: "'left' or 'right': the two objects no longer touch, and THAT one's facing edge travels across the gap to reach the other before any zone opens — one movement, as under the hand. Without it a gap is refused: there is no seam to open.",
                },
                Param {
                    name: "pin",
                    kind: "string",
                    required: false,
                    doc: "'start' or 'end': that edge of the zone described by `start` and `width` is HELD, and the width is clamped rather than the edge slid. Without it a width the held side cannot give is taken out of the other edge — right for opening a seam, wrong for a hand holding one.",
                },
            ],
            undo: Undo::Bus,
            run: ouvrir,
        },
        Command {
            name: "crossfade.close",
            summary: "Shuts a crossfade back to a butt joint, both edges coming back onto the middle of the zone. The matter the zone had re-exposed goes back behind the edges, where a trim always leaves it.",
            params: &[
                Param { name: "left", kind: "uuid", required: false, doc: "Left-hand object." },
                Param { name: "right", kind: "uuid", required: false, doc: "Right-hand object." },
                Param { name: "at", kind: "number", required: false, doc: "Failing a pair: the seam's time." },
                Param { name: "lane", kind: "int", required: false, doc: "With `at`: the lane (default 0)." },
                Param { name: "container", kind: "uuid", required: false, doc: "With `at`: search inside this group." },
            ],
            undo: Undo::Bus,
            run: fermer,
        },
        Command {
            name: "crossfade.list",
            summary: "Every crossfade in the project, at every depth. Derived from the geometry — a crossfade is the common zone itself, nothing records one.",
            params: &[],
            undo: Undo::None,
            run: lister,
        },
        Command {
            name: "crossfade.select",
            summary: "Selects a crossfade the way a click on its body does: plain = it alone; `toggle` (⌘) = in or out of the crossfades selected, the objects staying; `extend` (⇧) = every crossfade shown in the rectangle the selected ones and this one span. Answers `crossfade.selection`.",
            params: &[
                Param { name: "left", kind: "uuid", required: false, doc: "Left-hand object." },
                Param { name: "right", kind: "uuid", required: false, doc: "Right-hand object." },
                Param { name: "at", kind: "number", required: false, doc: "Failing a pair: the seam's time." },
                Param { name: "lane", kind: "int", required: false, doc: "With `at`: the lane (default 0)." },
                Param { name: "container", kind: "uuid", required: false, doc: "With `at`: search inside this group." },
                Param { name: "toggle", kind: "bool", required: false, doc: "⌘ (default false)." },
                Param { name: "extend", kind: "bool", required: false, doc: "⇧ (default false)." },
            ],
            undo: Undo::None,
            run: selectionner,
        },
        Command {
            name: "crossfade.selection",
            summary: "The crossfades selected (the pairs that are still crossfades), and the objects selected with them.",
            params: &[],
            undo: Undo::None,
            run: selection,
        },
        Command {
            name: "crossfade.delete_selected",
            summary: "What ⌫ does to selected crossfades: each one closes, and the objects selected with them are deleted, in ONE undo.",
            params: &[],
            undo: Undo::Handled,
            run: supprimer,
        },
    ]
}

/// Un geste à l'atelier : un pas d'annulation, ou rien s'il est refusé.
pub fn atelier<T>(s: &mut Session, geste: impl FnOnce(&mut Atelier) -> Result<T, Error>) -> Result<T, Error> {
    let (mots, mut ids, mut rendu, solo) = (&s.words, id, None, &mut s.solo);
    s.project.faire(|d| {
        let mut a = Atelier::new(d, &mut ids, mots);
        rendu = Some(geste(&mut a)?);
        solo.heriter(&a.morceaux);
        Ok::<_, Error>(a.finir())
    })?;
    rendu.ok_or_else(|| impossible("the gesture did not run"))
}

pub fn textes(ids: &[Id]) -> Vec<String> {
    ids.iter().map(Id::to_string).collect()
}

// Éclater

fn eclater(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    fn liste<T>(p: &Params, cle: &str, quoi: &str, lire: impl Fn(&Value) -> Option<T>) -> Result<Vec<T>, Error> {
        let lus: Option<_> = p.array(cle)?.iter().map(lire).collect();
        lus.ok_or_else(|| mauvais(format!("'{cle}': a list of {quoi} was expected")))
    }
    let coupes = liste(p, "cuts", "numbers", Value::as_f64)?;
    let lignes = liste(p, "lanes", "ints", |v| v.as_i64().or_else(|| v.as_f64().map(|n| n as i64)))?;
    let noms = p.0.contains_key("names").then(|| liste(p, "names", "strings", |v| v.as_str().map(str::to_owned))).transpose()?;
    let nom = p.opt_str("group_name")?.map(str::to_owned);
    let par_ligne = p.opt_bool("group_lanes")?.unwrap_or(false);
    let fondu = match p.0.get("fade_ms") {
        None => 0.0,
        Some(v) => v.as_f64().filter(|v| *v >= 0.0).ok_or_else(|| mauvais("'fade_ms': a number >= 0 was expected"))?,
    };
    let o = s.project.doc.trouver(id).ok_or_else(|| Error::new(Code::NotFound, "unknown object"))?;
    let clip = o.clip().ok_or_else(|| mauvais("'id' must be a plain audio clip (not a group or a MIDI clip)"))?;
    if absent(&s.project, o).is_some() {
        return Err(impossible("the object's file is missing"));
    }
    let frequence = Entete::lire(std::path::Path::new(&clip.file_path)).ok().map(|e| e.frequence);
    let rangement = Rangement { lignes, noms, nom, par_ligne, fondu: fondu / 1000.0 };
    let r = atelier(s, |a| eclate::eclater(a, id, &coupes, &rangement, frequence).map_err(refus))?;
    s.project.selection.prendre(&[r.groupe]);
    let morceaux: Vec<Value> = r
        .morceaux
        .iter()
        .map(|m| {
            let (entree, sortie) = (m.entree * 1000.0, m.sortie * 1000.0);
            json!({"id": m.id.to_string(), "start": m.debut, "duration": m.duree, "child_lane": m.ligne, "fade_in_ms": entree,
                "fade_out_ms": sortie, "fade_applied_ms": entree.max(sortie)})
        })
        .collect();
    done(json!({"group": r.groupe.to_string(), "lane_groups": textes(&r.lignes), "pieces": morceaux}))
}

// Déplacer, rogner

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    objet(s, id)?;
    let (ligne, debut) = (p.opt_int("lane")?, p.opt_num("start")?);
    if ligne.is_none() && debut.is_none() {
        return Err(mauvais("'lane' or 'start' required"));
    }
    let aimant = p.opt_bool("snap")?.unwrap_or(false);
    atelier(s, |a| place::deplacer(a, id, ligne, debut, aimant).map_err(refus))?;
    let o = objet(s, id)?;
    done(json!({"id": id.to_string(), "lane": o.lane, "start": o.start_time}))
}

/// Une longueur qui se donne à un objet.
fn longueur(p: &Params) -> Result<f64, Error> {
    Some(p.num("duration")?).filter(|d| *d > 0.0).ok_or_else(|| mauvais("length is zero or negative"))
}

/// Un geste sur les bords d'un objet ; ses crossfades suivent.
fn sur_ses_bords(s: &mut Session, id: Id, geste: impl FnOnce(&mut Atelier)) -> Result<(), Error> {
    atelier(s, |a| {
        croises::en_suivant(a, &[id], geste);
        Ok(())
    })
}

fn finir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    objet(s, id)?;
    let duree = longueur(p)?;
    sur_ses_bords(s, id, |a| a.finir_a(id, duree))?;
    let garde = objet(s, id)?.duration;
    let mut reponse = json!({"id": id.to_string(), "duration": garde});
    borne(&mut reponse, "duration", Some(duree), garde, 0.0);
    done(reponse)
}

fn rogner(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let avant = objet(s, id)?.start_time;
    let demande = p.num("start")?;
    let (debut, duree) = (place::plancher_du_bord(avant, demande), longueur(p)?);
    sur_ses_bords(s, id, |a| a.rogner(id, debut, duree))?;
    let o = objet(s, id)?;
    let mut reponse = json!({"id": id.to_string(), "start": o.start_time, "duration": o.duration});
    borne(&mut reponse, "start", Some(demande), o.start_time, 0.0);
    borne(&mut reponse, "duration", Some(duree), o.duration, 0.0);
    done(reponse)
}

// Couper

/// Un mot parmi ceux-là, s'il est donné.
pub fn choix<T: Copy>(p: &Params, cle: &str, tous: &[(&str, T)], faute: &str) -> Result<Option<T>, Error> {
    if !p.0.contains_key(cle) {
        return Ok(None);
    }
    let mot = p.str(cle)?;
    tous.iter().find(|(m, _)| *m == mot).map(|(_, v)| Some(*v)).ok_or_else(|| mauvais(faute))
}

pub fn plugins_des_copies(p: &Params) -> Result<Choix, Error> {
    let tous = [("link", Choix::Lier), ("copy", Choix::Copier), ("none", Choix::Rien)];
    Ok(choix(p, "copied_plugins", &tous, "'copied_plugins': link, copy or none was expected")?.unwrap_or_default())
}

/// Les correspondances MIDI et OSC viennent avec leur lot ; le mot est déjà vérifié.
pub fn verifier_la_suite(p: &Params) -> Result<(), Error> {
    let suite = [("left", ()), ("right", ()), ("both", ()), ("remove", ())];
    choix(p, "mapping_on_cut", &suite, "'mapping_on_cut': left, right, both or remove was expected").map(|_| ())
}

fn couper(s: &mut Session, _: &R, p: &Params) -> Answer {
    let t = p.num("seconds")?;
    let ids = if p.0.contains_key("ids") { existants(s, p, "ids")? } else { s.project.selection.effectifs(&s.project.doc) };
    if ids.is_empty() {
        return Err(impossible("no object to cut"));
    }
    let cotes = [("left", Cote::Gauche), ("right", Cote::Droite)];
    let garder = choix(p, "keep", &cotes, "'keep': 'left' or 'right' was expected")?;
    let fenetre = p.opt_bool("window_only")?.unwrap_or(false);
    verifier_la_suite(p)?;
    let plugins = plugins_des_copies(p)?;
    let coupe = atelier(s, |a| {
        a.choix = plugins;
        Ok(coupe::couper(a, &ids, t, garder, fenetre))
    })?;
    s.project.selection.suivre(&coupe.suivent);
    avec_la_suite(json!({
        "ids": textes(&coupe.morceaux),
        "count": coupe.morceaux.len(),
        "selection": textes(&s.project.selection.objets(&s.project.doc)),
    }))
}

// Crossfades

/// La paire visée : nommée, ou celle dont le bord commun est le plus près d'un instant.
fn paire(s: &Session, p: &Params) -> Result<(Id, Id), Error> {
    let connu = |id: Id, quoi: &str| {
        let la = s.project.doc.trouver(id).is_some();
        la.then_some(id).ok_or_else(|| Error::new(Code::NotFound, format!("unknown {quoi}: {id}")))
    };
    if p.0.contains_key("left") || p.0.contains_key("right") {
        let (gauche, droite) = (identifiant(p, "left")?, identifiant(p, "right")?);
        return Ok((connu(gauche, "object")?, connu(droite, "object")?));
    }
    if !p.0.contains_key("at") {
        return Err(mauvais("name the pair with 'left' and 'right', or point at a seam with 'at' and 'lane'"));
    }
    let (t, ligne) = (p.num("at")?, p.opt_int("lane")?.unwrap_or(0));
    let groupe = opt_identifiant(p, "container")?.map(|g| connu(g, "container")).transpose()?;
    croises::jointure(&s.project.doc, t, ligne, groupe).ok_or_else(|| {
        let message = format!("no seam on lane {ligne} near {t:?} s — two objects must MEET there, a gap is not a seam");
        Error::new(Code::NotFound, message)
    })
}

fn blocage(s: &Session, paire: (Id, Id), b: Blocage) -> Error {
    match b {
        Blocage::PasVoisins => deux_groupes(s, paire)
            .unwrap_or_else(|| mauvais("the two objects are not neighbours: a crossfade lives between siblings of one lane")),
        Blocage::Ecart => impossible("the two objects do not meet: there is no seam to open"),
        Blocage::ImageEtSon => {
            mauvais("a picture crossfades only with a picture (or a group): a sound has no opacity to fade against it")
        }
        Blocage::Hublot => impossible("a looping container refuses it: its window is a porthole onto a pattern, not an edge"),
        Blocage::SansMatiere => impossible("no material left on either side: the seam cannot open"),
        Blocage::TropLarge => impossible("too wide for what the two objects can give"),
    }
}

/// Deux images dans deux groupes : ce sont les groupes qu'il faut croiser, et le refus les nomme.
fn deux_groupes(s: &Session, (g, d): (Id, Id)) -> Option<Error> {
    let doc = &s.project.doc;
    let chemins = (arbre::chemin(doc, g), arbre::chemin(doc, d));
    let rang = |c: &[&Objet], n: usize| c.iter().rev().nth(n).map(|o| o.id);
    let images = chemins.0.last()?.est_image() && chemins.1.last()?.est_image();
    let (gg, gd) = (*chemins.0.iter().rev().nth(1)?, *chemins.1.iter().rev().nth(1)?);
    if !images || gg.id == gd.id {
        return None;
    }
    let voisins = gg.lane == gd.lane && rang(&chemins.0, 2) == rang(&chemins.1, 2);
    let nom = |o: &Objet| s.words.nom_montre(o, doc.record_inputs.as_ref());
    let (ng, nd) = (nom(gg), nom(gd));
    let suite =
        if voisins { " — crossfade the two groups instead (they are neighbours; their sound fades with them)" } else { "" };
    let message = format!(
        "the two pictures sit in two different groups, '{ng}' and '{nd}': a crossfade lives between siblings of one lane{suite}"
    );
    Some(mauvais(message).with(json!({
        "left_group": gg.id.to_string(),
        "right_group": gd.id.to_string(),
        "left_group_name": ng,
        "right_group_name": nd,
        "groups_are_neighbours": voisins,
    })))
}

fn decrire(z: &Zone) -> Value {
    json!({
        "left": z.gauche.to_string(),
        "right": z.droite.to_string(),
        "container": z.groupe.map(|g| g.to_string()),
        "lane": z.ligne,
        "start": z.debut,
        "end": z.fin,
        "width": z.fin - z.debut,
    })
}

fn ouvrir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let paire = paire(s, p)?;
    let largeur = p.num("width")?;
    if largeur < 0.0 {
        return Err(mauvais("'width' cannot be negative"));
    }
    let debut = p.opt_num("start")?;
    let (x, y) = (objet(s, paire.0)?, objet(s, paire.1)?);
    let (g, d) = if x.start_time <= y.start_time { (x, y) } else { (y, x) };
    let ecart = (d.start_time - (g.start_time + g.duration)).max(0.0);
    let approches = [("left", Approche::Gauche(ecart)), ("right", Approche::Droite(ecart))];
    let approche = choix(p, "cross_gap", &approches, "'cross_gap' is 'left' or 'right'")?;
    let tenu = match (p.0.contains_key("pin"), debut) {
        (false, _) => None,
        (true, None) => return Err(mauvais("'pin' needs 'start'")),
        (true, Some(t)) => {
            let bords = [("start", Tenu::Debut(t)), ("end", Tenu::Fin(t + largeur))];
            choix(p, "pin", &bords, "'pin' is 'start' or 'end'")?
        }
    };
    let demande = Demande { largeur, debut, tenu, approche };
    croiser(s, paire, |a| croises::ouvrir(a, paire.0, paire.1, demande))?;
    let zone = croises::zone(&s.project.doc, paire.0, paire.1);
    done(json!({"requested_width": largeur, "zone": zone.as_ref().map(decrire)}))
}

fn croiser(s: &mut Session, paire: (Id, Id), geste: impl FnOnce(&mut Atelier) -> Result<(), Blocage>) -> Result<(), Error> {
    let mut refuse = None;
    let fait = atelier(s, |a| {
        geste(a).map_err(|b| {
            refuse = Some(b);
            impossible("refused")
        })
    });
    fait.map_err(|e| refuse.map_or(e, |b| blocage(s, paire, b)))
}

fn fermer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let paire = paire(s, p)?;
    croiser(s, paire, |a| croises::fermer(a, paire.0, paire.1))?;
    done(json!({"left": paire.0.to_string(), "right": paire.1.to_string()}))
}

fn lister(s: &mut Session, _: &R, _: &Params) -> Answer {
    let zones: Vec<Value> = croises::zones(&s.project.doc).iter().map(decrire).collect();
    done(json!({"count": zones.len(), "crossfades": zones}))
}

fn selectionner(s: &mut Session, r: &R, p: &Params) -> Answer {
    let (a, b) = paire(s, p)?;
    let Some(z) = croises::zone(&s.project.doc, a, b) else {
        return Err(Error::new(Code::NotFound, "no crossfade between these two"));
    };
    let (basculer, etendre) = (p.opt_bool("toggle")?.unwrap_or(false), p.opt_bool("extend")?.unwrap_or(false));
    s.project.selection.prendre_un_croise(&s.project.doc, (z.gauche, z.droite), basculer, etendre);
    selection(s, r, p)
}

fn selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let croises: Vec<Value> =
        sel.croises(doc).iter().map(|(g, d)| json!({"left": g.to_string(), "right": d.to_string()})).collect();
    done(json!({"count": croises.len(), "crossfades": croises, "object_ids": textes(&sel.objets(doc))}))
}

fn supprimer(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (paires, ids) = (s.project.selection.croises(&s.project.doc), s.project.selection.effectifs(&s.project.doc));
    if paires.is_empty() {
        return Err(impossible("no crossfade selected"));
    }
    atelier(s, |a| {
        for (g, d) in paires.iter().filter(|(g, d)| !ids.contains(g) && !ids.contains(d)) {
            // Celui qu'un autre vient de changer peut ne plus en être un : rien à fermer.
            _ = croises::fermer(a, *g, *d);
        }
        a.doc = objets::enlever(&a.doc, &ids);
        Ok(())
    })?;
    s.project.selection.prendre(&[]);
    done(json!({"closed": paires.len()}))
}
