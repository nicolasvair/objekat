//! Groupes, boucle, infini, vitesse. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::gestes::{mauvais, refus, refus_motive};
use crate::language::Text;
use crate::objets::{borne, existants, identifiants, impossible, objet};
use crate::places::{atelier, textes};
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::allure;
use objekat_edition::objets::{Place, poser};
use objekat_edition::{Refus, arbre, groupes, midi, recouvre, reunir, tempo};
use objekat_modele::midi::Note;
use objekat_modele::objet::{Accord, GenreGroupe, Midi, MotMidi};
use objekat_modele::{Genre, Id, Objet, montre};
use serde_json::{Value, json};
use std::collections::HashSet;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "group.create",
            summary: "Groups objects (default: the current selection). A subgroup if every member shares the same parent, a root group if none has one; `invalid_state` for objects of different groups.",
            params: &[
                Param {
                    name: "ids",
                    kind: "array<uuid>",
                    required: false,
                    doc: "Objects to group; default = current selection.",
                },
                Param {
                    name: "stem",
                    kind: "uuid",
                    required: false,
                    doc: "The new group's stem. Required when the objects are on several stems; the error lists them.",
                },
            ],
            undo: Undo::Handled,
            run: grouper,
        },
        Command {
            name: "group.disband",
            summary: "Ungroups: the children move up to the group's own level, cropped to its frame; those wholly outside it are deleted. `released` = the direct children that remain.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "Group to ungroup." }],
            undo: Undo::Handled,
            run: dissoudre,
        },
        Command {
            name: "group.heal",
            summary: "Joins objects that follow each other into ONE (\"Réunir\"). `ids`: two or more objects of one kind (groups, MIDI clips, finite auxes, audio clips), same parent and lane. A GAP between them is allowed and stays a silence (refused if another object lies in it); an overlap is refused, except for MIDI clips, whose notes mix; audio clips join only when they are one source, continuous and touching. The result keeps the LEFT one's id, name, settings, instrument, plugins and sends; its window is the union; the fade-in is the left's, the fade-out the last one's, none at a junction. Curves are joined; one only the right one carried is kept, held at the left one's setting until then. Notes masked behind the two outer edges stay masked, a note a cut went through is whole again. Two groups: their children are cropped to their piece at the junction, then what touches there with the same settings is joined too (a window-only cut is restored exactly). Refused with `invalid_state`: fewer than two objects, different parents, lanes or kinds, a looping object, an infinite bus, a consolidated group, an ARA source, a render under way. ONE undo point. Answers `merged` (the surviving ids), `absorbed` (the pieces gone), `removed_children` (children that vanished: glued or cropped away) and `glued` (how many pairs of children became one).",
            params: &[Param { name: "ids", kind: "array<uuid>", required: true, doc: "The objects to join." }],
            undo: Undo::Handled,
            run: reunir,
        },
        Command {
            name: "group.expand",
            summary: "Opens or closes a group (showing its content inline).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target group." },
                Param { name: "expanded", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
            ],
            undo: Undo::None,
            run: ouvrir,
        },
        Command {
            name: "group.set_type",
            summary: "Turns a group to `audio` or `midi`. Its input of the other type is removed, its effects stay. `invalid_state` with `details.reason`: to midi, its content forbids it (a sound, an aux, a consolidated object, another instrument, at any depth); to audio, it still carries an instrument (`instrumentLeft`), several branches of them (`branchesLeft`), or sits in a MIDI group (`insideMIDIGroup`).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target group." },
                Param { name: "type", kind: "string", required: true, doc: "'audio' or 'midi'." },
            ],
            undo: Undo::Handled,
            run: changer_de_genre,
        },
        Command {
            name: "group.reparent",
            summary: "Moves objects into a group, at their current position.",
            params: &[
                Param { name: "ids", kind: "array<uuid>", required: true, doc: "Objects to move in." },
                Param { name: "group", kind: "uuid", required: true, doc: "Receiving group." },
                Param {
                    name: "child_lane",
                    kind: "int",
                    required: false,
                    doc: "Sub-lane to land on inside the group (default 0).",
                },
            ],
            undo: Undo::Bus,
            run: faire_entrer,
        },
        Command {
            name: "group.eject",
            summary: "Moves children out of their group, up to the root level.",
            params: &[
                Param { name: "ids", kind: "array<uuid>", required: true, doc: "Children to move out." },
                Param { name: "lane", kind: "int", required: false, doc: "Root lane to land on (default: the group's lane)." },
            ],
            undo: Undo::Bus,
            run: faire_sortir,
        },
        Command {
            name: "object.set_speed",
            summary: "Varispeed of an audio clip (0.0625…16). Speeding up shortens the clip.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target clip." },
                Param { name: "ratio", kind: "number", required: true, doc: "Speed ratio (1 = normal)." },
            ],
            undo: Undo::Bus,
            run: regler_la_vitesse,
        },
        Command {
            name: "object.set_loop",
            summary: "Loops the content of an audio clip, group or MIDI clip beyond its window. On first turning it on, the IN/OUT bounds are set to the current size (see object.set_loop_range to adjust them afterwards).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object." },
                Param { name: "enabled", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
            ],
            undo: Undo::Bus,
            run: boucler,
        },
        Command {
            name: "object.set_loop_range",
            summary: "Moves the IN/OUT bounds of the repeating pattern (the loop must already be on, via object.set_loop). Seconds LOCAL to the object (0 = its own start, the same reference as its length); for an audio clip only, they may go beyond [0, duration] (a sampler-style loop point, inside the source file).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object (loop already on)." },
                Param { name: "start", kind: "number", required: true, doc: "IN bound, in seconds local to the object." },
                Param { name: "end", kind: "number", required: true, doc: "OUT bound, in seconds local to the object." },
            ],
            undo: Undo::Bus,
            run: regler_la_boucle,
        },
        Command {
            name: "object.toggle_infinite",
            summary: "Clicks the synoptic's « Infinite » box of an aux or a group. When it is part of a selection that can all be infinite, the whole of it answers: a mixed one becomes all infinite.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "The aux or group whose synoptic it is." }],
            undo: Undo::Handled,
            run: basculer_l_infini,
        },
        Command {
            name: "object.set_infinite",
            summary: "Turns the INFINITE on or off for an aux or a group: a bus with no start and no end, running the length of the project. Top level only. Turning it on gives the bus a row of ITS OWN, inserted just below — a full-width band would cover whatever shared its row — so the lane in the answer is not always the one it set off from.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target object (an aux or a group)." },
                Param { name: "on", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
            ],
            undo: Undo::Handled,
            run: regler_l_infini,
        },
        Command {
            name: "midi.create_clip",
            summary: "Creates an empty MIDI clip over a time window and a lane.",
            params: &[
                Param { name: "start", kind: "number", required: true, doc: "Start, in seconds." },
                Param { name: "end", kind: "number", required: true, doc: "End, in seconds." },
                Param { name: "lane", kind: "int", required: false, doc: "Display lane (default 0)." },
            ],
            undo: Undo::Handled,
            run: creer_un_clip_midi,
        },
        Command {
            name: "midi.add_note",
            summary: "Adds a note to a MIDI clip.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target MIDI clip." },
                Param { name: "pitch", kind: "int", required: true, doc: "Pitch 0…127 (60 = middle C)." },
                Param { name: "start_beat", kind: "number", required: true, doc: "Start, in beats from the clip." },
                Param { name: "length_beats", kind: "number", required: true, doc: "Length, in beats." },
                Param { name: "velocity", kind: "int", required: false, doc: "Velocity 0…127 (default 100)." },
            ],
            undo: Undo::Handled,
            run: ajouter_une_note,
        },
        Command {
            name: "midi.list_notes",
            summary: "The notes of a MIDI clip, and its MPE box. A note's own curves are given when it has some: `bend`, `pressure`, `timbre`, as `midi.set_note_curve` takes them. `tuning_role`: free, reference or follows; in a clip that follows, `tuning_lift` is what the reference adds to the note's bend (semitones, the first time it plays) and `tuning_detached` whether its height was set by hand.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "Target MIDI clip." }],
            undo: Undo::None,
            run: lister_les_notes,
        },
        Command {
            name: "midi.update_note",
            summary: "Changes a note: pitch, start, length and/or velocity.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target MIDI clip." },
                Param { name: "note_id", kind: "uuid", required: true, doc: "Target note." },
                Param { name: "pitch", kind: "int", required: false, doc: "New pitch 0…127." },
                Param { name: "start_beat", kind: "number", required: false, doc: "New start, in beats." },
                Param { name: "length_beats", kind: "number", required: false, doc: "New length, in beats." },
                Param { name: "velocity", kind: "int", required: false, doc: "New velocity 0…127." },
            ],
            undo: Undo::Bus,
            run: changer_une_note,
        },
        Command {
            name: "midi.delete_notes",
            summary: "Deletes notes from a MIDI clip (a single undo).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target MIDI clip." },
                Param { name: "note_ids", kind: "array<uuid>", required: true, doc: "Notes to delete." },
            ],
            undo: Undo::Handled,
            run: retirer_les_notes,
        },
    ]
}

fn groupe(s: &Session, id: Id) -> Result<&Objet, Error> {
    tempo::groupe(&s.project.doc, id).map_err(refus)
}

// Grouper, dissoudre, ouvrir

fn grouper(s: &mut Session, _: &R, p: &Params) -> Answer {
    let ids = if p.0.contains_key("ids") { existants(s, p, "ids")? } else { s.project.selection.effectifs(&s.project.doc) };
    if ids.is_empty() {
        return Err(impossible("no object to group"));
    }
    let stem = stem_du_groupe(s, p, &ids)?;
    let notes = s.project.selection.commentaires(&s.project.doc);
    let neuf = atelier(s, |a| groupes::grouper(a, &ids, &notes, stem).map_err(refus))?;
    s.project.selection.prendre(&[neuf]);
    done(json!({"id": neuf.to_string(), "members": ids.len()}))
}

/// Le stem d'un groupe fait de ces objets.
pub fn stem_du_groupe(s: &mut Session, p: &Params, ids: &[Id]) -> Result<Option<Id>, Error> {
    let stems = groupes::stems_de(&s.project.doc, ids);
    Ok(if stems.len() > 1 { Some(choisir_le_stem(s, p, &stems)?) } else { stems.first().copied() })
}

/// Un groupe n'a qu'un stem : quand ses objets en ont plusieurs, la question est posée (M-APP-10).
fn choisir_le_stem(s: &mut Session, p: &Params, stems: &[Id]) -> Result<Id, Error> {
    let voulu = opt_identifiant(p, "stem").ok().flatten();
    if let Some(id) = voulu.filter(|id| stems.contains(id)) {
        return Ok(id);
    }
    match s.dialog_policy {
        "assume_yes" => {
            s.answered(Text::StemTitle, Text::StemInfo, "", &nom_du_stem(s, stems[0]));
            Ok(stems[0])
        }
        "assume_no" => {
            s.answered(Text::StemTitle, Text::StemInfo, "", "cancel");
            Err(impossible("no group created"))
        }
        _ => {
            s.answered(Text::StemTitle, Text::StemInfo, "", "refused");
            let noms: Vec<String> = stems.iter().map(|id| format!("{id} ({})", nom_du_stem(s, *id))).collect();
            Err(impossible(&format!(
                "this command needs an answer, nothing was done: the objects are on several stems: pass stem, one of {}",
                noms.join(", ")
            )))
        }
    }
}

fn nom_du_stem(s: &Session, id: Id) -> String {
    let rang = s.project.doc.stems.iter().position(|s| s.id == id);
    rang.map_or_else(String::new, |i| if i == 0 { "Main".into() } else { s.project.doc.stems[i].name.clone() })
}

fn dissoudre(s: &mut Session, _: &R, p: &Params) -> Answer {
    let g = identifiant(p, "id")?;
    groupe(s, g)?;
    let dans = arbre::chemin(&s.project.doc, g).iter().rev().nth(1).map(|g| g.id);
    let freres = |s: &Session| {
        let doc = &s.project.doc;
        dans.and_then(|g| doc.trouver(g)).map_or(doc.items.len(), |g| g.enfants().len())
    };
    let avant = freres(s);
    atelier(s, |a| groupes::dissoudre(a, g).map_err(refus))?;
    done(json!({"released": freres(s) + 1 - avant}))
}

fn ouvrir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let avant = montre::est_deplie(groupe(s, id)?);
    if p.opt_bool("expanded")?.unwrap_or(!avant) != avant {
        s.project.regler(|d| groupes::ouvrir(d, id));
    }
    done(json!({"id": id.to_string(), "expanded": montre::est_deplie(objet(s, id)?)}))
}

fn changer_de_genre(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let avant = groupes::genre(&s.project.doc, id).ok_or_else(|| refus(Refus::GroupeInconnu(id)))?;
    let mot = p.str("type")?;
    let voulu = GenreGroupe::TOUS.iter().copied().find(|g| g.mot() == mot);
    let voulu = voulu.ok_or_else(|| mauvais("type: 'audio' or 'midi'"))?;
    if voulu != avant {
        atelier(s, |a| {
            a.doc = groupes::changer_de_genre(&a.doc, id, voulu).map_err(refus_motive)?;
            Ok(())
        })?;
    }
    done(json!({"id": id.to_string(), "type": voulu.mot()}))
}

// Entrer, sortir

fn faire_entrer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (ids, g) = (existants(s, p, "ids")?, identifiant(p, "group")?);
    groupe(s, g)?;
    if ids.is_empty() {
        return Err(mauvais("'ids' cannot be empty"));
    }
    let ligne = p.opt_int("child_lane")?.unwrap_or(0).max(0);
    let du_premier = s.project.doc.items.iter().any(|o| o.id == ids[0]);
    atelier(s, |a| groupes::faire_entrer(a, &ids, g, ligne).map_err(refus_motive))?;
    if du_premier {
        s.project.selection.lacher(&ids);
    }
    done(json!({"group": g.to_string(), "moved": ids.len()}))
}

fn faire_sortir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let ids = identifiants(p, "ids")?;
    let premier = *ids.first().ok_or_else(|| mauvais("'ids' cannot be empty"))?;
    let doc = &s.project.doc;
    let Some(&g) = arbre::chemin(doc, premier).iter().rev().nth(1) else {
        return Err(impossible(&format!("object already at root level: {premier}")));
    };
    let (g, ligne) = (g.id, p.opt_int("lane")?.unwrap_or(g.lane).max(0));
    let enfants: Vec<Id> = groupe(s, g)?.enfants().iter().map(|e| e.id).filter(|id| ids.contains(id) && *id != premier).collect();
    let sortent: Vec<Id> = std::iter::once(premier).chain(enfants).collect();
    atelier(s, |a| groupes::faire_sortir(a, &sortent, ligne).map_err(refus))?;
    done(json!({"from_group": g.to_string(), "ejected": ids.len()}))
}

// Vitesse, boucle

fn regler_la_vitesse(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    if s.project.doc.trouver(id).and_then(Objet::clip).is_none() {
        return Err(refus(Refus::ClipInconnu(id)));
    }
    let demande = p.num("ratio")?;
    atelier(s, |a| allure::regler_la_vitesse(a, id, demande).map_err(refus))?;
    let o = objet(s, id)?;
    let garde = o.clip().map_or(1.0, |c| c.speed_ratio);
    let mut reponse = json!({"id": id.to_string(), "speed": garde, "duration": o.duration});
    borne(&mut reponse, "ratio", Some(demande), garde, 0.0);
    done(reponse)
}

fn en_boucle(s: &Session, id: Id) -> Result<bool, Error> {
    let o = s.project.doc.trouver(id).filter(|o| allure::peut_boucler(o));
    o.map(|o| o.loop_enabled).ok_or_else(|| refus(Refus::SansBoucle(id)))
}

fn boucler(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let avant = en_boucle(s, id)?;
    let oui = p.opt_bool("enabled")?.unwrap_or(!avant);
    s.project.faire(|d| allure::boucler(d, id, oui).map_err(refus))?;
    done(json!({"id": id.to_string(), "loop": oui}))
}

fn regler_la_boucle(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    if !en_boucle(s, id)? {
        return Err(impossible("loop not turned on \u{2014} object.set_loop first"));
    }
    let (debut, fin) = (p.num("start")?, p.num("end")?);
    if fin <= debut {
        return Err(mauvais("'end' must come after 'start'"));
    }
    s.project.faire(|d| Ok::<_, Error>(allure::regler_la_boucle(d, id, debut, fin)))?;
    done(json!({"id": id.to_string(), "loop_start": debut, "loop_end": fin}))
}

// Infini

fn regler_l_infini(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let o = objet(s, id)?;
    if !(o.est_aux() || o.est_groupe()) {
        return Err(impossible("only an aux or a group can be infinite"));
    }
    if !groupes::peut_etre_infini(&s.project.doc, id) {
        return Err(impossible("an infinite bus is top level only"));
    }
    let oui = p.opt_bool("on")?.unwrap_or(!o.is_infinite);
    atelier(s, |a| groupes::regler_l_infini(a, &[id], oui).map_err(refus))?;
    let o = objet(s, id)?;
    done(json!({"id": id.to_string(), "infinite": o.est_bus_infini(), "lane": o.lane}))
}

/// La case du synoptique : avec elle, toute la sélection si elle peut l'être ; mêlée, elle le devient toute (I-GRP-09).
fn basculer_l_infini(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let doc = &s.project.doc;
    if !groupes::peut_etre_infini(doc, id) {
        return Err(impossible("only a top-level aux or group can be infinite"));
    }
    let pris = s.project.selection.objets(doc);
    let ensemble = pris.contains(&id) && pris.iter().all(|id| groupes::peut_etre_infini(doc, *id));
    let ids = if ensemble { pris } else { vec![id] };
    let oui = !ids.iter().filter_map(|id| doc.trouver(*id)).all(|o| o.is_infinite);
    atelier(s, |a| groupes::regler_l_infini(a, &ids, oui).map_err(refus))?;
    done(json!({"id": id.to_string(), "infinite": objet(s, id)?.is_infinite}))
}

// Un clip MIDI vide, et ses notes : avancés du lot 8 pour les essais de ce lot

fn creer_un_clip_midi(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (debut, fin) = (p.num("start")?.max(0.0), p.num("end")?);
    if fin <= debut {
        return Err(mauvais("'end' must come after 'start'"));
    }
    let ligne = p.opt_int("lane")?.unwrap_or(0).max(0);
    let neuf = id();
    atelier(s, |a| {
        let clip = Midi { mot: MotMidi::Midi, notes: vec![].into(), length_beats: 1.0, reste: Default::default() };
        let o = Objet::nouveau(neuf, debut, fin - debut, Genre::Midi(clip));
        a.doc = poser(&a.doc, o, Place::Montree(ligne)).map_err(refus)?;
        a.avec(neuf, |o, cadre, _, _| {
            if let Genre::Midi(m) = &mut o.kind {
                m.length_beats = cadre.noires(debut, fin).max(1.0);
            }
        });
        recouvre::regler(a, neuf);
        Ok(())
    })?;
    s.project.selection.prendre(&[neuf]);
    done(json!({"id": neuf.to_string(), "length_beats": clip_midi(s, neuf)?.length_beats}))
}

fn clip_midi(s: &Session, id: Id) -> Result<&Midi, Error> {
    match s.project.doc.trouver(id).map(|o| &o.kind) {
        Some(Genre::Midi(m)) => Ok(m),
        _ => Err(refus(Refus::MidiInconnu(id))),
    }
}

fn ajouter_une_note(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    clip_midi(s, id)?;
    let (hauteur, debut, longueur) = (p.int("pitch")?, p.num("start_beat")?, p.num("length_beats")?);
    let force = p.opt_int("velocity")?;
    let neuve = atelier(s, |a| midi::ajouter_une_note(a, id, hauteur, debut, longueur, force.unwrap_or(100)).map_err(refus))?;
    la_note(s, id, neuve, [Some(hauteur as f64), Some(debut), Some(longueur), force.map(|f| f as f64)])
}

/// Une note telle qu'elle est maintenant, et ce qui a été borné : hauteur, début, longueur, force.
fn la_note(s: &Session, id: Id, note: Id, demande: [Option<f64>; 4]) -> Answer {
    let n = clip_midi(s, id)?.notes.iter().find(|n| n.id == Some(note)).ok_or_else(|| impossible("note lost"))?;
    let mut reponse = json!({"id": id.to_string(), "note": dire_la_note(n)});
    let garde = [n.pitch as f64, n.start_beat, n.length_beats, n.velocity as f64];
    for ((quoi, demande), garde) in ["pitch", "start_beat", "length_beats", "velocity"].iter().zip(demande).zip(garde) {
        borne(&mut reponse, quoi, demande, garde, 0.0);
    }
    done(reponse)
}

fn dire_la_note(n: &Note) -> Value {
    let mut v = json!({"id": n.id.map(|i| i.to_string()), "pitch": n.pitch, "start_beat": n.start_beat,
        "length_beats": n.length_beats, "velocity": n.velocity, "disabled": n.disabled});
    for (quoi, courbe) in [("bend", &n.bend), ("pressure", &n.pressure), ("timbre", &n.timbre)] {
        if !courbe.is_empty() {
            v[quoi] = courbe.as_chunks::<3>().0.iter().map(|p| json!(p)).collect();
        }
    }
    v
}

fn lister_les_notes(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let (m, o, doc) = (clip_midi(s, id)?, objet(s, id)?, &s.project.doc);
    let suit = o.tuning_role == Some(Accord::Suit);
    let mut notes: Vec<Value> = m.notes.iter().map(dire_la_note).collect();
    if suit {
        let leve = objekat_son::notes::soulevements(doc, o, &tempo::cadre_du_projet(doc), &tempo::cadre_de(doc, id));
        for ((v, n), leve) in notes.iter_mut().zip(m.notes.iter()).zip(leve) {
            (v["tuning_lift"], v["tuning_detached"]) = (leve.into(), n.tuning_detached.into());
        }
    }
    let role = match o.tuning_role {
        Some(Accord::Suit) => "follows",
        Some(Accord::Reference) => "reference",
        None => "free",
    };
    done(json!({"id": id.to_string(), "length_beats": m.length_beats, "mpe": o.mpe, "tuning_role": role,
        "count": notes.len(), "notes": notes}))
}

fn connues(s: &Session, id: Id, notes: &[Id]) -> Result<(), Error> {
    let m = clip_midi(s, id)?;
    let inconnue = notes.iter().find(|i| !m.notes.iter().any(|n| n.id == Some(**i)));
    inconnue.map_or(Ok(()), |i| Err(Error::new(Code::NotFound, format!("unknown note: {i}"))))
}

fn changer_une_note(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    clip_midi(s, id)?;
    let note = identifiant(p, "note_id")?;
    connues(s, id, &[note])?;
    let (hauteur, debut) = (p.opt_int("pitch")?, p.opt_num("start_beat")?);
    let (longueur, force) = (p.opt_num("length_beats")?, p.opt_int("velocity")?);
    let demande = [hauteur.map(|h| h as f64), debut, longueur, force.map(|f| f as f64)];
    if demande.iter().all(Option::is_none) {
        return Err(mauvais("at least one of pitch / start_beat / length_beats / velocity"));
    }
    atelier(s, |a| {
        midi::changer_les_notes(a, id, |notes| {
            for n in notes.iter_mut().filter(|n| n.id == Some(note)) {
                n.pitch = hauteur.unwrap_or(n.pitch);
                n.start_beat = debut.unwrap_or(n.start_beat);
                n.length_beats = longueur.unwrap_or(n.length_beats);
                n.velocity = force.unwrap_or(n.velocity);
            }
        });
        Ok(())
    })?;
    la_note(s, id, note, demande)
}

fn retirer_les_notes(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    clip_midi(s, id)?;
    let voulues = identifiants(p, "note_ids")?;
    connues(s, id, &voulues)?;
    let voulues: HashSet<Id> = voulues.into_iter().collect();
    atelier(s, |a| {
        midi::changer_les_notes(a, id, |notes| notes.garder(|n| !n.id.is_some_and(|i| voulues.contains(&i))));
        Ok(())
    })?;
    done(json!({"id": id.to_string(), "removed": voulues.len()}))
}

// Réunir

fn reunir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let ids = existants(s, p, "ids")?;
    let suites = reunir::suites(&s.project.doc, &ids, None).map_err(refus)?;
    reunir_les_suites(s, &suites)
}

pub fn reunir_les_suites(s: &mut Session, suites: &[Vec<Id>]) -> Answer {
    let r = atelier(s, |a| reunir::reunir(a, suites).map_err(refus))?;
    s.project.selection.prendre(&r.restent);
    done(
        json!({"merged": textes(&r.restent), "absorbed": textes(&r.absorbes), "removed_children": textes(&r.partis), "glued": r.colles}),
    )
}
