//! Lire le contenu du projet : objets, stems, marqueurs, commentaires. Noms, textes et champs sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant};
use crate::plugins;
use crate::projet::Projet;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::bus::{self, Sortie};
use objekat_modele::courbes::{Commentaire, Marqueur};
use objekat_modele::montre::{self, Ligne};
use objekat_modele::{Genre, Id, Objet, Plugin, Stem};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::Path;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "object.list",
            summary: "Every object, flattened: id, type, lane, position, length, name, parent.",
            params: &[],
            undo: Undo::None,
            run: list,
        },
        Command {
            name: "object.get",
            summary: "Detail of an object: position, bounds, mix, fades, plugins, sends.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "Target object." }],
            undo: Undo::None,
            run: get,
        },
        Command {
            name: "object.list_markers",
            summary: "The markers an object carries. `time` is in the OBJECT's frame (what is stored); `absolute_time` is the same instant read on the timeline — both are given so that no caller has to do the sum, container nesting included.",
            params: &[Param { name: "object", kind: "uuid", required: true, doc: "The object." }],
            undo: Undo::None,
            run: marqueurs,
        },
        Command {
            name: "stem.list",
            summary: "Every stem: id, name, format, colour, mute, routing, plugins.",
            params: &[],
            undo: Undo::None,
            run: stems,
        },
        Command {
            name: "marker_lane.list",
            summary: "Every row of the band and everything on it, markers and regions together, in reading order. Times are ABSOLUTE here.",
            params: &[],
            undo: Undo::None,
            run: rangees,
        },
        Command {
            name: "comment.list",
            summary: "Every comment of the project: the timeline's and those carried by the groups (`parent` names the group, null for the timeline). `start` is ABSOLUTE in both (`abs_start` is the same number); `start_in_group` is the offset from the carrying group's own start, null on the timeline.",
            params: &[],
            undo: Undo::None,
            run: commentaires,
        },
    ]
}

type R = Registry<Session>;

fn list(s: &mut Session, _: &R, _: &Params) -> Answer {
    let objets: Vec<Value> = montre::lignes(&s.project.doc).iter().map(|l| objet(s, l)).collect();
    done(json!({"objects": objets}))
}

fn inconnu(id: Id) -> Error {
    Error::new(Code::NotFound, format!("unknown object: {id}"))
}

/// `absent` ou `volumeOffline`.
pub fn raison(disque: bool) -> &'static str {
    if disque { "volumeOffline" } else { "absent" }
}

pub fn absent(p: &Projet, o: &Objet) -> Option<bool> {
    p.absents.get(&o.clip()?.file_path).copied()
}

pub fn genre(o: &Objet) -> &'static str {
    match &o.kind {
        Genre::Clip(_) => "clip",
        Genre::Groupe(_) => "group",
        Genre::Aux(_) => "aux",
        Genre::Midi(_) => "midi",
        Genre::Inconnu(_) => "unknown",
    }
}

fn objet(s: &Session, l: &Ligne) -> Value {
    let (o, doc) = (l.objet, &s.project.doc);
    let genre = genre(o);
    let manque = absent(&s.project, o);
    let mut v = json!({
        "id": o.id.to_string(),
        "kind": genre,
        "name": s.words.nom_montre(o, doc.record_inputs.as_ref()),
        "lane": o.lane,
        "display_lane": l.affichee,
        "expanded_span": l.ouvre,
        "automation_open": o.automation_open,
        "content_open": o.piano_roll_open || montre::est_deplie(o),
        "depth": l.profondeur,
        "start": o.start_time,
        "duration": o.duration,
        "volume_db": o.volume,
        "pan": o.pan,
        "muted": o.is_muted,
        "parent": l.parent.map(|p| p.id.to_string()),
        "color_hex": o.color_hex.map(|c| c.to_string()),
        "color_index": o.color_index,
        "missing": manque.is_some(),
        "missing_reason": manque.map(raison),
    });
    if let Some(id) = o.definition_id {
        v["definition"] = id.to_string().into();
        v["outside_content"] = o.hors_du_contenu().into();
    }
    if let Some(id) = o.stem_id {
        v["stem"] = id.to_string().into();
    }
    if let Some(c) = o.clip() {
        v["file"] = c.file_path.as_str().into();
    }
    v
}

fn get(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let doc = &s.project.doc;
    let lignes = montre::lignes(doc);
    let ligne = lignes.iter().find(|l| l.objet.id == id).ok_or_else(|| inconnu(id))?;
    let o = ligne.objet;
    let mut v = objet(s, ligne);
    let clip = o.clip();
    let son = clip.filter(|_| !o.est_image()).and_then(|c| objekat_son::fichiers::fiche(Path::new(&c.file_path)).ok());
    let mut dessous = false;
    o.enfants().iter().for_each(|e| e.parcourir(&mut |e| dessous |= absent(&s.project, e).is_some()));
    let envois = o.sends.iter().map(
        |e| json!({"aux": e.aux_id.to_string(), "level_db": e.level_db, "enabled": e.enabled, "plugins": chaine(&e.plugins)}),
    );
    let suite = json!({
        "fade_in": o.fade_in,
        "fade_out": o.fade_out,
        "fade_in_curve": o.fade_in_curve.0.shape.mot(),
        "fade_out_curve": o.fade_out_curve.0.shape.mot(),
        "fade_in_bend": o.fade_in_curve.0.amount,
        "fade_out_bend": o.fade_out_curve.0.amount,
        "infinite": o.est_bus_infini(),
        "group_type": objekat_edition::groupes::genre(doc, id).map(|g| g.mot()),
        "loop": o.loop_enabled,
        "loop_start": o.loop_range_start,
        "loop_end": o.loop_range_end,
        "missing_descendant": dessous,
        "channel_mode": o.channel_mode.mot(),
        "engine_channel_mode": clip.map(|_| o.channel_mode.mot()),
        "channels": son.map(|f| f.canaux),
        "source_sample_rate": son.map(|f| f.frequence),
        "source_bit_depth": son.map(|f| f.bits).filter(|b| *b > 0),
        "source_format": son.map(|f| if f.bits == 0 { "compressed" } else if f.flottant != 0 { "pcm_float" } else { "pcm_int" }),
        "source_offset": clip.map_or(0.0, |c| c.source_offset),
        "file_duration": clip.map_or(0.0, |c| c.file_duration),
        "speed": clip.map_or(1.0, |c| c.speed_ratio),
        "reversed": clip.is_some_and(|c| c.is_reversed),
        "plugins": chaine(&o.plugins),
        "instruments": chaine(o.instruments()),
        "sends": envois.collect::<Vec<_>>(),
        "plugins_on_sends": o.sends.iter().map(|e| e.plugins.len()).sum::<usize>(),
    });
    ajouter(&mut v, suite);
    if let Genre::Midi(m) = &o.kind {
        let hote = montre::hote_de_l_instrument(doc, o);
        let etat = if !o.instruments().is_empty() {
            "own"
        } else if hote.is_some() {
            "hosted"
        } else {
            "none"
        };
        ajouter(
            &mut v,
            json!({
                "midi_notes": m.notes.len(),
                "midi_length_beats": m.length_beats,
                "instrument_state": etat,
                "instrument_host": hote.map(|h| h.id.to_string()),
            }),
        );
        if let Some(r) = &o.midi_sequence {
            v["midi_sequence"] = json!({"id": r.id.to_string(), "offset_beats": r.offset_beats});
        }
    }
    let rien = Default::default();
    for quoi in ["plugins", "instruments"] {
        plugins::completer(s, &mut v[quoi], None, &rien);
    }
    v["sends"].as_array_mut().into_iter().flatten().for_each(|e| plugins::completer(s, &mut e["plugins"], None, &rien));
    done(v)
}

fn ajouter(v: &mut Value, suite: Value) {
    if let (Value::Object(v), Value::Object(mut suite)) = (v, suite) {
        v.append(&mut suite);
    }
}

fn chaine(c: &[Plugin]) -> Vec<Value> {
    c.iter().map(plugin).collect()
}

pub fn plugin(p: &Plugin) -> Value {
    let mut v = json!({
        "id": p.id.to_string(),
        "name": p.name,
        "manufacturer": p.manufacturer,
        "identifier": p.identifier,
        "format": p.format_name,
        "enabled": p.is_enabled,
        "linked": p.link_group_id.is_some(),
        "color_index": p.color_index,
    });
    let definition = p.link_group_id.or(p.detached_link_group_id).map(|i| i.to_string());
    if let Some(r) = &p.rack {
        let n = r.voices.len();
        let gains = r.wet_db.iter().flatten().copied().chain(std::iter::repeat(0.0)).take(n);
        let muets = r.voice_mutes.iter().flatten().copied().chain(std::iter::repeat(false)).take(n);
        ajouter(
            &mut v,
            json!({
                "is_rack": true,
                "voices": r.voices.iter().map(|c| chaine(c)).collect::<Vec<_>>(),
                "wet_db": gains.collect::<Vec<f32>>(),
                "voice_mutes": muets.collect::<Vec<_>>(),
                "definition": definition,
            }),
        );
    }
    if let Some(r) = &p.send_marker {
        ajouter(&mut v, json!({"is_send_marker": true, "send_marker": {"aux": r.aux_id.to_string()}}));
    }
    if let Some(c) = &p.channel_pick {
        ajouter(&mut v, json!({"is_channel_pick": true, "channel_pick": {"mode": c.mode.mot(), "definition": definition}}));
    }
    if let Some(b) = &p.fx_block {
        let bac =
            json!({"is_fx_block": true, "link": b.link_id.to_string(), "detached": b.is_detached, "plugins": chaine(&b.plugins)});
        ajouter(&mut v, bac);
    }
    if let Some(id) = p.link_group_id {
        v["link_group"] = id.to_string().into();
    }
    if !p.est_contenant() {
        v["gain_stage"] = p.visage_gain().into();
        let (entree, sortie, compensation) = (p.input_trim_db, p.output_trim_db, p.compensation_db);
        if [entree, sortie, compensation].iter().any(|g| *g != 0.0) {
            v["trims"] = json!({"input_db": entree, "output_db": sortie, "compensation_db": compensation});
        }
    }
    v
}

fn stems(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let main = doc.stems.first().map(|s| s.id);
    let montrer = |stem: &Stem| {
        let est_main = Some(stem.id) == main;
        let sortie = Sortie::de(stem, est_main);
        json!({
            "id": stem.id.to_string(),
            "name": stem.name,
            "is_main": est_main,
            "format": stem.format.mot(),
            "color_index": stem.color_index,
            "color_hex": crate::stems::couleur(stem.color_hex),
            "muted": stem.muted,
            "route_to_main": stem.route_to_main,
            "output": sortie.mot(),
            "output_absent": s.ecoute.paire_absente(sortie),
            "latency": stem.latency.unwrap_or(bus::LATENCE),
            "own_latency": matches!(sortie, Sortie::Paire(_)),
            "plugin_count": stem.plugins.iter().filter(|p| p.channel_pick.is_none()).count(),
        })
    };
    let stems: Vec<Value> = doc.stems.iter().map(montrer).collect();
    done(json!({"stems": stems, "main": main.map(|i| i.to_string())}))
}

fn marqueur(m: &Marqueur) -> Value {
    json!({
        "id": m.id.map(|i| i.to_string()),
        "time": m.time,
        "duration": m.duration,
        "is_region": m.est_region(),
        "name": m.name,
        "color_index": m.color_index,
    })
}

fn tries(m: &[Marqueur]) -> Vec<&Marqueur> {
    let mut out: Vec<_> = m.iter().collect();
    out.sort_by(|a, b| a.time.total_cmp(&b.time));
    out
}

fn rangees(s: &mut Session, _: &R, _: &Params) -> Answer {
    let prise = s.project.selection.rangee(&s.project.doc);
    let rangees = s.project.doc.marker_lanes.iter().map(|r| {
        json!({
            "id": r.id.map(|i| i.to_string()),
            "name": r.name,
            "color_index": r.color_index,
            "visible": r.is_visible,
            "selected": prise.is_some() && r.id == prise,
            "count": r.markers.len(),
            "markers": tries(&r.markers).into_iter().map(marqueur).collect::<Vec<_>>(),
        })
    });
    let rangees: Vec<Value> = rangees.collect();
    done(json!({"count": rangees.len(), "selected": prise.map(|i| i.to_string()), "lanes": rangees}))
}

fn marqueurs(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "object")?;
    let o = s.project.doc.trouver(id).ok_or_else(|| inconnu(id))?;
    let (debut, fin) = if o.est_bus_infini() { (-o.start_time, f64::INFINITY) } else { (0.0, o.duration.max(0.0)) };
    let marqueurs = tries(&o.markers).into_iter().map(|m| {
        let mut v = marqueur(m);
        v["absolute_time"] = (o.start_time + m.time).into();
        v["audible"] = (m.time >= debut - 1e-9 && m.time <= fin + 1e-9).into();
        v
    });
    let marqueurs: Vec<Value> = marqueurs.collect();
    done(json!({"object": id.to_string(), "origin": o.start_time, "count": marqueurs.len(), "markers": marqueurs}))
}

fn commentaires(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let ouvertes: HashMap<Id, i64> = montre::lignes(doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
    let montrer = |(groupe, c): (Option<&Objet>, &Commentaire)| {
        let fin = c.start_time + c.duration;
        let masque = groupe.is_some_and(|g| {
            !g.est_bus_infini() && (fin <= g.start_time + 1e-9 || c.start_time >= g.start_time + g.duration - 1e-9)
        });
        json!({
            "id": c.id.map(|i| i.to_string()),
            "start": c.start_time,
            "duration": c.duration,
            "end": fin,
            "abs_start": c.start_time,
            "abs_end": fin,
            "start_in_group": groupe.map(|g| c.start_time - g.start_time),
            "parent": groupe.map(|g| g.id.to_string()),
            "lane": c.lane,
            "display_lane": montre::ligne_du_commentaire(doc, &ouvertes, groupe, c),
            "masked": masque,
            "text": c.text,
            "color_index": c.color_index,
        })
    };
    let tous: Vec<Value> = montre::commentaires(doc).into_iter().map(montrer).collect();
    done(json!({"count": tous.len(), "comments": tous}))
}
