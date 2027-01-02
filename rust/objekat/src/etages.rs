//! Les étages de gain (`plugin.add_gain_stage`, `plugin.gain_stage`, `plugin.set_param`). Noms, textes et réponses sont ceux de l'app
//! Swift (`Commands+GainStage.swift`). Les autres plugins : lot 4.

use crate::commands::{Answer, done, identifiant};
use crate::contenu;
use crate::objets::borne;
use crate::projet::id as neuf;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::envois;
use objekat_edition::etages::{self, Faute, Hote, Serie};
use objekat_modele::Id;
use objekat_modele::anciens::{GAIN_MAX, Gain};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "plugin.add_gain_stage",
            summary: "Lays a GAIN STAGE into a chain — the \"+\" drag's gesture: `face` \"gain\" (a gain alone) or \"gain_pan_mute\" (gain + pan + mute). `series`: \"root\" (default), `{voice: {block, index}}` (a parallel block's branch), `{block}` (an FX link's block: in an ATTACHED block the stage joins the bin's definition and every member gets a linked instance) or `{send: aux}` (the mini-chain of `host`'s send towards `aux`). `index`: the place in that series (the view's index: send markers do not count at the root; default the end). Born at `gain_db` (±24 dB), `pan` (-1…1), `muted`. No bypass, no editor. One undo point. Refused: `chainFull` (invalid_state, `details.reason`), an unknown series (not_found), a value out of range (bad_params). Answers `{host, plugin}` (+ `definition` in an attached bin).",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the chain (the SENDER for `{send}`)."),
                    p("face", "string", true, "\"gain\" or \"gain_pan_mute\"."),
                    p("series", "string|object", false, "\"root\" | {voice:{block,index}} | {block} | {send: aux}."),
                    p("index", "int", false, "Place in the series (default: the end)."),
                    p("gain_db", "number", false, "Starting gain, -24…24 dB (default 0)."),
                    p("pan", "number", false, "Starting pan, -1…1 (default 0)."),
                    p("muted", "bool", false, "Starting mute (default false)."),
                ]
            },
            undo: Undo::Handled,
            run: poser,
        },
        Command {
            name: "plugin.gain_stage",
            summary: "A gain stage as a person reads it: `{plugin, host, face, gain_db, pan, muted}`, read from the live instance (the model's stored state before it is compiled). Writes go through `plugin.set_param` (index 0 gain dB, 1 pan, 2 mute 0/1). `invalid_state` when the plugin is not a gain stage.",
            params: const { &[p("plugin", "uuid", true, "The stage.")] },
            undo: Undo::None,
            run: lire,
        },
        Command {
            name: "plugin.set_param",
            summary: "Writes a parameter of a live instance (by index). On a gain stage (0 gain dB, 1 pan, 2 mute) the write takes one undo point.",
            params: const {
                &[
                    p("plugin", "uuid", true, "Target plugin."),
                    p("index", "int", true, "Parameter index (see plugin.get_params)."),
                    p("value", "number", true, "New value, within [min, max]."),
                ]
            },
            undo: Undo::Handled,
            run: regler,
        },
    ]
}

fn inconnu(message: String) -> Error {
    Error::new(Code::NotFound, message)
}

/// Le nom d'une chaîne : l'objet ou le stem, ou un identifiant tiré du couple émetteur et aux, le même dans les deux apps.
fn nom(h: Hote) -> String {
    let Some(aux) = h.envoi else { return h.id.to_string() };
    let h = Sha256::digest(format!("objekat.sendchain|{}|{aux}", h.id));
    let mut b: [u8; 16] = std::array::from_fn(|i| h[i]);
    (b[6], b[8]) = (b[6] & 0x0F | 0x50, b[8] & 0x3F | 0x80);
    Id(b).to_string()
}

/// L'objet, le stem, ou la chaîne d'envoi que cet identifiant nomme.
fn hote(s: &Session, id: Id) -> Hote {
    let (doc, seul) = (&s.project.doc, Hote { id, envoi: None });
    if doc.trouver(id).is_some() || doc.stems.iter().any(|s| s.id == id) {
        return seul;
    }
    let mut trouve = None;
    for o in doc.items.iter() {
        o.parcourir(&mut |o| {
            let siens = o.sends.iter().map(|e| Hote { id: o.id, envoi: Some(e.aux_id) });
            trouve = trouve.or_else(|| siens.into_iter().find(|h| nom(*h) == id.to_string()));
        });
    }
    trouve.unwrap_or(seul)
}

/// `series` : où poser, et l'envoi dont c'est la chaîne.
fn la_serie(s: &Session, hote: Id, p: &Params) -> Result<(Serie, Option<Id>), Error> {
    let non = |m: &str| Error::new(Code::BadParams, m);
    let o = match p.0.get("series") {
        None | Some(Value::Null) => return Ok((Serie::Racine, None)),
        Some(Value::String(r)) if r == "root" => return Ok((Serie::Racine, None)),
        Some(Value::Object(o)) => o,
        Some(_) => return Err(non("series must be \"root\", {voice:{block,index}}, {block} or {send}")),
    };
    let id = |v: Option<&Value>, quoi: &str| {
        v.and_then(Value::as_str).and_then(Id::parse).ok_or_else(|| non(&format!("series.{quoi}: a uuid expected")))
    };
    let rang = |v: Option<&Value>, quoi: &str| {
        let n = v.and_then(Value::as_i64).ok_or_else(|| non(&format!("series.{quoi}: an int expected")))?;
        Ok::<_, Error>(usize::try_from(n).unwrap_or(usize::MAX))
    };
    Ok(match o.get("voice") {
        Some(Value::Object(v)) => {
            let n = rang(v.get("index"), "voice.index")?;
            (Serie::Voie(id(v.get("block"), "voice.block")?, n), None)
        }
        Some(v @ Value::String(_)) => {
            let n = rang(o.get("index"), "index")?;
            (Serie::Voie(id(Some(v), "voice")?, n), None)
        }
        _ if o.contains_key("block") => (Serie::Bac(id(o.get("block"), "block")?), None),
        _ if o.contains_key("send") => {
            let aux = id(o.get("send"), "send")?;
            let la = s.project.doc.trouver(hote).is_some_and(|o| envois::envoi(o, aux).is_some());
            if !la {
                return Err(inconnu(format!("no send from {hote} to {aux}")));
            }
            (Serie::Racine, Some(aux))
        }
        _ => return Err(non("series must be \"root\", {voice:{block,index}}, {block} or {send}")),
    })
}

fn poser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let h = hote(s, identifiant(p, "host")?);
    let avec_pan = match p.str("face")? {
        "gain" => false,
        "gain_pan_mute" => true,
        _ => return Err(Error::new(Code::BadParams, "face must be \"gain\" or \"gain_pan_mute\"")),
    };
    let (db, pan) = (p.opt_num("gain_db")?, p.opt_num("pan")?);
    let v = Gain {
        db: (db.unwrap_or(0.0) as f32).clamp(-GAIN_MAX, GAIN_MAX),
        pan: (pan.unwrap_or(0.0) as f32).clamp(-1.0, 1.0),
        muet: p.opt_bool("muted")?.unwrap_or(false),
    };
    let (serie, envoi) = la_serie(s, h.id, p)?;
    let h = Hote { envoi: envoi.or(h.envoi), ..h };
    let rang = p.opt_int("index")?.map(|i| usize::try_from(i).unwrap_or(0));
    let pourquoi = |raison: &str| json!({"reason": raison});
    let (doc, id) = etages::poser(&s.project.doc, h, serie, rang, (avec_pan, v), &mut neuf).map_err(|f| match f {
        Faute::HoteInconnu => inconnu(format!("unknown host: {}", nom(h))),
        Faute::SerieInconnue => inconnu("unknown series in this chain".into()).with(pourquoi("unknownSeries")),
        Faute::Pleine => Error::new(Code::InvalidState, "the chain is full").with(pourquoi("chainFull")),
    })?;
    s.project.faire(|_| Ok::<_, Error>(doc))?;
    let doc = &s.project.doc;
    let (_, pose) =
        etages::trouver(doc, id).ok_or_else(|| Error::new(Code::EngineError, "the stage vanished after being laid"))?;
    let mut reponse = json!({"host": nom(h), "plugin": contenu::plugin(pose)});
    if let Some(d) = pose.link_group_id {
        reponse["definition"] = d.to_string().into();
    }
    borne(&mut reponse, "gain_db", db, v.db.into(), 0.0);
    borne(&mut reponse, "pan", pan, v.pan.into(), 0.0);
    done(reponse)
}

fn lire(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "plugin")?;
    let (hote, e) = etages::trouver(&s.project.doc, id).ok_or_else(|| inconnu(format!("unknown plugin: {id}")))?;
    let (Some(visage), Some(v)) = (e.visage_gain(), Gain::lu(e)) else {
        return Err(Error::new(Code::InvalidState, format!("plugin {id} is not a gain stage"))
            .with(json!({"reason": "not_a_gain_stage"})));
    };
    done(json!({"plugin": id.to_string(), "host": nom(hote), "face": visage, "gain_db": v.db, "pan": v.pan, "muted": v.muet}))
}

/// Seul un étage de gain a des réglages ici : les autres plugins sont fermés jusqu'au lot 4.
fn regler(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, rang, demande) = (identifiant(p, "plugin")?, p.int("index")?, p.num("value")?);
    let etage = etages::trouver(&s.project.doc, id).and_then(|(_, e)| Gain::lu(e));
    let sait = if etage.is_some() { 3 } else { 0 };
    let (Some(mut v), 0..3) = (etage, rang) else {
        return Err(inconnu(format!("unknown parameter {rang} ({sait} available)")));
    };
    let (de, a) = [(-GAIN_MAX, GAIN_MAX), (-1.0, 1.0), (0.0, 1.0)][rang as usize];
    let garde = (demande as f32).clamp(de, a);
    match rang {
        0 => v.db = garde,
        1 => v.pan = garde,
        _ => v.muet = garde >= 0.5,
    }
    s.project.faire(|d| Ok::<_, Error>(etages::regler(d, id, v)))?;
    let mut reponse = json!({"plugin": id.to_string(), "index": rang, "value": garde});
    borne(&mut reponse, "value", Some(demande), garde.into(), 1e-4);
    done(reponse)
}
