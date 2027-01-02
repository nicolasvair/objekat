//! Les aux et les envois. Noms, textes et réponses sont ceux de l'app Swift (`Commands+Aux.swift`).

use crate::cables::raison;
use crate::commands::{Answer, done, identifiant};
use crate::gestes::{mauvais, refus_motive};
use crate::language::{Text, say};
use crate::objets::{borne, existants, identifiants, impossible, objet};
use crate::places::{atelier, textes};
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::arbre::{chemin, modifier};
use objekat_edition::envois::{self, Place};
use objekat_edition::objets::{self, Place as Ou};
use objekat_edition::recouvre;
use objekat_edition::routes::{self, Monde, Plan, Raison, Route, SILENCE};
use objekat_modele::objet::{Aux, Envoi, MotAux};
use objekat_modele::{Document, Genre, Id, Objet};
use serde_json::{Value, json};
use std::collections::HashSet;
use std::time::Instant;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "aux.create",
            summary: "Creates an aux over a time window and a lane.",
            params: &[
                Param { name: "start", kind: "number", required: true, doc: "Start, in seconds." },
                Param { name: "end", kind: "number", required: true, doc: "End, in seconds." },
                Param { name: "lane", kind: "int", required: false, doc: "Display lane (default 0)." },
            ],
            undo: Undo::Handled,
            run: creer_un_aux,
        },
        Command {
            name: "aux.list",
            summary: "Every aux in the project, with its active senders.",
            params: &[],
            undo: Undo::None,
            run: lister_les_aux,
        },
        Command {
            name: "send.list",
            summary: "Sends leaving an object: level, on/off, and what the bridge actually lays.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "Sending object." }],
            undo: Undo::None,
            run: lister,
        },
        Command {
            name: "send.candidates",
            summary: "Every aux in the project as seen from a sender: the plan's verdict (`refusal` null = a send would be accepted; else why: outOfStem, hostNotAux, ancestorSource, auxDescends (an aux sender into a group of its own level), cycle…; `send.list` can also say chainFull: the sender's plugin list is full), whether it overlaps the sender in time, its group path and stem.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "Sending object." }],
            undo: Undo::None,
            run: candidats,
        },
        Command {
            name: "send.remove",
            summary: "Deletes a send entry (and the automation lane aimed at it). There was no other way to take an entry out of the model.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
            ],
            undo: Undo::Bus,
            run: enlever,
        },
        Command {
            name: "send.set_position",
            summary: "Moves a send to another place on its sender's signal path: `input` (before the chain), `chain` (between two plugins of the trunk: `index` = before the i-th top-level plugin, or `before_plugin` / `after_plugin` = a top-level plugin id), or `end` (the end of the chain, the default). `follows_mix`: the volume and the pan of the object and of the groups above it act on the send, or not. The send must exist (`send.create` makes one). `index` past the chain is clamped.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
                Param {
                    name: "position",
                    kind: "string",
                    required: false,
                    doc: "input | chain | end. Omit with before_plugin / after_plugin, or with follows_mix alone.",
                },
                Param {
                    name: "follows_mix",
                    kind: "bool",
                    required: false,
                    doc: "The send follows the volume and the pan (default true on a new send).",
                },
                Param {
                    name: "index",
                    kind: "int",
                    required: false,
                    doc: "chain: before the top-level plugin i (count = at the end).",
                },
                Param { name: "before_plugin", kind: "uuid", required: false, doc: "chain: just before this top-level plugin." },
                Param { name: "after_plugin", kind: "uuid", required: false, doc: "chain: just after this top-level plugin." },
            ],
            undo: Undo::Bus,
            run: placer,
        },
        Command {
            name: "send.retarget",
            summary: "Re-aims an existing send at another aux (the card's \"Change target...\"): same level, switch, position (marker included), automation lane and touch order. Refused, with the reason, when the sender has no send to `aux`, when `to` is not an aux, when `to` already has a send from this object (one per pair) or when the scope / the plan refuses it.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "aux", kind: "uuid", required: true, doc: "The aux the send goes to now." },
                Param { name: "to", kind: "uuid", required: true, doc: "The aux it must go to instead." },
            ],
            undo: Undo::Bus,
            run: reviser,
        },
        Command {
            name: "send.create",
            summary: "Creates a send towards an aux at -inf (silent; raise it with `send.set_level`), already at the requested position (default end). Refused like the hand refuses it (scope, loops, stem): the answer carries the reason. One send per (object, aux): an existing one is moved, not duplicated.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
                Param { name: "position", kind: "string", required: false, doc: "input | chain | end (default end)." },
                Param {
                    name: "follows_mix",
                    kind: "bool",
                    required: false,
                    doc: "The send follows the volume and the pan (default true on a new send).",
                },
                Param { name: "index", kind: "int", required: false, doc: "chain: before the top-level plugin i." },
                Param { name: "before_plugin", kind: "uuid", required: false, doc: "chain: just before this top-level plugin." },
                Param { name: "after_plugin", kind: "uuid", required: false, doc: "chain: just after this top-level plugin." },
            ],
            undo: Undo::Bus,
            run: creer,
        },
        Command {
            name: "send.set_level",
            summary: "Sets (or creates) the level of a send towards an aux.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
                Param { name: "db", kind: "number", required: true, doc: "Level, in dB." },
            ],
            undo: Undo::Bus,
            run: niveau,
        },
        Command {
            name: "send.adjust_level",
            summary: "Moves the send level BY a delta over the SELECTION — the path the hand's gestures take (the Send tool's knob, the wheel, the inspector's box). A send whose level carries an automation CURVE is left alone: the curve is what is heard, and a knob that answered would be changing nothing (see `automated` in send.list). Absolute setting, and exact even under a curve, since it is the machine's door: send.set_level.",
            params: &[
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
                Param { name: "db", kind: "number", required: true, doc: "Travel in dB, added to each current level." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Sending objects; default = current selection." },
            ],
            undo: Undo::Bus,
            run: deplacer_le_niveau,
        },
        Command {
            name: "send.enable",
            summary: "Turns a send on or off (without losing its level). One that cannot run is not turned on.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
                Param { name: "enabled", kind: "bool", required: true, doc: "true = send active." },
            ],
            undo: Undo::Bus,
            run: allumer,
        },
        Command {
            name: "send.select",
            summary: "Selects send cards of an object (and gives the cards the keyboard: ⌫ ⌘C ⌘V). Exclusive with the plugin cards' selection. `mode`: replace (default) | add | toggle | range (from the cards already held to the first of `auxes`, in the sender's order of sends). Absent or empty `auxes`: selects nothing but the cards still take the keyboard.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Sending object." },
                Param { name: "auxes", kind: "uuid[]", required: false, doc: "The sends to select, by aux." },
                Param { name: "mode", kind: "string", required: false, doc: "replace | add | toggle | range." },
            ],
            undo: Undo::None,
            run: prendre,
        },
        Command {
            name: "send.selection",
            summary: "The send cards selected (in their sender's order of sends), whether they hold the keyboard, and what the send clipboard holds.",
            params: &[],
            undo: Undo::None,
            run: selection,
        },
        Command {
            name: "send.deselect",
            summary: "Clears the send card selection and gives the keyboard back to the timeline.",
            params: &[],
            undo: Undo::None,
            run: lacher,
        },
        Command {
            name: "send.remove_selected",
            summary: "⌫ on the selected send cards: deletes them in ONE undo step (entry, marker, level curve, plugins) and gives the keyboard back. `invalid_state` when none is selected.",
            params: &[],
            undo: Undo::Handled,
            run: enlever_la_selection,
        },
        Command {
            name: "send.reset_level",
            summary: "The Send tool's DOUBLE CLICK on a knob column: the send of `id` towards `aux` goes back to -inf (`sendResetDb`), and so does that send of every other selected object (the drag's reach; `id` joins the selection if it was not in it). A send under a curve resets nothing. ONE undo step. `changed` = whether anything moved.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object grabbed." },
                Param { name: "aux", kind: "uuid", required: true, doc: "Receiving aux." },
            ],
            undo: Undo::Handled,
            run: remettre,
        },
        Command {
            name: "send.reset_selected",
            summary: "⌫ with the Send tool: EVERY send of the selected objects goes back to -inf (the objects stay; a send under a curve is left alone). ONE undo step, none when nothing moved. `reset` = how many sends moved.",
            params: &[],
            undo: Undo::Handled,
            run: tout_remettre,
        },
        Command {
            name: "send.copy",
            summary: "⌘C on the selected send cards: level, switch, position, the mini-chain's plugins (deep copy, live states) and the level's curve go on the send clipboard.",
            params: &[],
            undo: Undo::None,
            run: copier,
        },
        Command {
            name: "send.paste",
            summary: "⌘V of the send clipboard onto `ids` (default: the objects selected). Each send is laid towards its aux; one that already goes there is OVERWRITTEN (level, switch, position, plugins with fresh ids, level curve). A target the plan refuses, an aux the project does not hold and an aux or picture target are ignored. ONE undo step. `laid` = how many sends were laid over all the targets; 0 is a no-op (no undo point).",
            params: &[Param {
                name: "ids",
                kind: "uuid[]",
                required: false,
                doc: "Objects to paste onto (default: the selection.)",
            }],
            undo: Undo::Handled,
            run: coller,
        },
        Command {
            name: "debug.selection_send_scope",
            summary: "DEBUG. For the LIVE selection, puts the scope the app reads (one index of the project) next to the rule applied object by object, and answers every disagreement in `mismatches` (empty = agreement, `ok: true`). Changes nothing.",
            params: &[Param {
                name: "parent_sample",
                kind: "int",
                required: false,
                doc: "How many objects to compare parent lookups on (default 400).",
            }],
            undo: Undo::None,
            run: verifier_la_portee,
        },
    ]
}

// Désigner

/// L'objet qui envoie et l'aux qui reçoit.
fn paire(s: &Session, p: &Params) -> Result<(Id, Id), Error> {
    let (de, aux) = (identifiant(p, "id")?, identifiant(p, "aux")?);
    objet(s, de)?;
    if s.project.doc.trouver(aux).is_none_or(|a| !a.est_aux()) {
        return Err(Error::new(Code::NotFound, format!("unknown aux: {aux}")));
    }
    Ok((de, aux))
}

/// Un envoi qui existe, même si son aux n'est plus là.
fn existant(s: &Session, de: Id, aux: Id) -> Result<&Envoi, Error> {
    let e = envois::envoi(objet(s, de)?, aux);
    e.ok_or_else(|| Error::new(Code::NotFound, format!("no send from {de} to {aux}")))
}

fn position(p: &Params, o: &Objet, sinon: Option<Place>) -> Result<Place, Error> {
    let plugin = |cle: &str| {
        let Some(mot) = p.opt_str(cle)? else { return Ok(None) };
        let id = Id::parse(mot).ok_or_else(|| mauvais(format!("parameter '{cle}': invalid UUID ('{mot}')")))?;
        let absent = || Error::new(Code::NotFound, format!("'{cle}': {mot} is not a top-level plugin of this object's chain"));
        envois::rang(&o.plugins, id).map(Some).ok_or_else(absent)
    };
    let (avant, apres) = (plugin("before_plugin")?, plugin("after_plugin")?);
    if avant.is_some() && apres.is_some() {
        return Err(mauvais("give either before_plugin or after_plugin, not both"));
    }
    let mot = p.opt_str("position")?;
    let entre = avant.or(apres.map(|i| i + 1));
    if entre.is_some() && mot.is_some_and(|m| m != "chain") {
        return Err(mauvais("before_plugin / after_plugin mean position 'chain'"));
    }
    if let Some(i) = entre {
        return Ok(Place::Chaine(i));
    }
    let Some(mot) = mot else {
        return sinon.ok_or_else(|| mauvais("parameter 'position' required (input, chain, end)"));
    };
    let rang = p.opt_int("index")?;
    match (mot, rang) {
        ("input", _) => Ok(Place::Entree),
        ("end" | "pre_fader" | "post_fader", _) => Ok(Place::Fin),
        ("chain", Some(i)) => Ok(Place::Chaine(i.max(0) as usize)),
        ("chain", None) => Err(mauvais("position 'chain' needs 'index', 'before_plugin' or 'after_plugin'")),
        _ => Err(mauvais(format!("unknown position '{mot}' (input, chain, end)"))),
    }
}

/// `pre_fader` et `post_fader` sont les mots d'avant le format 57.
fn suit(p: &Params) -> Result<Option<bool>, Error> {
    if let Some(oui) = p.opt_bool("follows_mix")? {
        return Ok(Some(oui));
    }
    Ok(match p.opt_str("position")? {
        Some("pre_fader") => Some(false),
        Some("post_fader") => Some(true),
        _ => None,
    })
}

// Ce qui passe, ce qui ne passe pas

/// Le projet vu par ses envois, une fois pour une commande.
struct Vue {
    monde: Monde,
    routes: Vec<Route>,
}

impl Vue {
    fn de(doc: &Document) -> Self {
        Self { monde: Monde::de(doc), routes: routes::routes(doc) }
    }

    fn plan(&self) -> Plan<'_> {
        self.monde.plan(&self.routes)
    }

    fn refus(&self, plan: &Plan, de: Id, aux: Id) -> Option<Raison> {
        let la = |r: &Route| r.plugin.is_none() && r.source == de && r.hote == aux;
        let du_plan = || self.routes.iter().position(la).and_then(|i| plan.refus.get(&i).copied());
        self.monde.refus_d_envoi(de, aux).or_else(du_plan)
    }

    /// Pourquoi créer ou rallumer cet envoi ne se peut pas.
    fn refus_de_creer(&self, plan: &Plan, o: &Objet, aux: Id) -> Option<Raison> {
        let neuf = || plan.essayer(&Route { source: o.id, hote: aux, plugin: None });
        self.monde.refus_d_envoi(o.id, aux).or_else(|| if envois::vivant(o, aux) { None } else { neuf() })
    }
}

/// `off`, `active`, ou `refused` et sa raison : celle d'aujourd'hui, ou celle qui a éteint l'envoi.
fn etat(vue: &Vue, plan: &Plan, o: &Objet, e: &Envoi) -> (&'static str, Option<Raison>) {
    let pourquoi = if routes::est_vivant(o, e) {
        vue.refus(plan, o.id, e.aux_id)
    } else {
        match e.refusal.as_deref().and_then(Raison::lire) {
            None => return ("off", None),
            r => r,
        }
    };
    (if pourquoi.is_some() { "refused" } else { "active" }, pourquoi)
}

fn passe(s: &Session, de: Id, aux: Id) -> bool {
    let vue = Vue::de(&s.project.doc);
    let o = s.project.doc.trouver(de);
    o.and_then(|o| Some(etat(&vue, &vue.plan(), o, envois::envoi(o, aux)?).0)) == Some("active")
}

fn refuse(r: Raison) -> Error {
    impossible(&format!("send refused: {}", r.mot()))
}

fn ou(o: &Objet, e: &Envoi) -> Value {
    let place = envois::place(o, e.aux_id).unwrap_or(Place::Fin);
    let (rang, apres, avant) = match place {
        Place::Chaine(i) => {
            let (apres, avant) = envois::voisins(o, e.aux_id);
            (Some(i), apres, avant)
        }
        _ => (None, None, None),
    };
    json!({
        "position": place.mot(),
        "follows_mix": e.follows_mix.unwrap_or(true),
        "index": rang,
        "after_plugin": apres.map(|i| i.to_string()),
        "before_plugin": avant.map(|i| i.to_string()),
    })
}

fn avec(mut v: Value, autres: Value) -> Value {
    if let (Value::Object(v), Value::Object(mut a)) = (&mut v, autres) {
        v.append(&mut a);
    }
    v
}

/// L'envoi tel qu'il est maintenant, et où il part.
fn relu(s: &Session, de: Id, aux: Id, autres: Value) -> Answer {
    let e = existant(s, de, aux)?;
    done(avec(avec(json!({"id": de.to_string(), "aux": aux.to_string()}), ou(objet(s, de)?, e)), autres))
}

/// Change un objet : un pas.
fn regler(s: &mut Session, de: Id, geste: impl FnOnce(&mut Objet)) -> Result<(), Error> {
    s.project.faire(|d| {
        let mut d = d.clone();
        modifier(&mut d, de, geste);
        Ok(d)
    })
}

// Les aux

fn creer_un_aux(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (debut, fin) = (p.num("start")?.max(0.0), p.num("end")?);
    if fin <= debut {
        return Err(mauvais("'end' must come after 'start'"));
    }
    let ligne = p.opt_int("lane")?.unwrap_or(0).max(0);
    let neuf = id();
    atelier(s, |a| {
        let genre = Genre::Aux(Aux { mot: MotAux::Aux, reste: Default::default() });
        a.doc =
            objets::poser(&a.doc, Objet::nouveau(neuf, debut, fin - debut, genre), Ou::Montree(ligne)).map_err(refus_motive)?;
        recouvre::regler(a, neuf);
        Ok(())
    })?;
    s.project.selection.prendre(&[neuf]);
    s.project.reperes.zone = None;
    done(json!({"id": neuf.to_string(), "start": debut, "end": fin}))
}

fn lister_les_aux(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let (vue, aux) = (Vue::de(doc), envois::les_aux(doc));
    let plan = vue.plan();
    // Un seul passage, quel que soit le nombre d'aux.
    let mut envoyeurs: Vec<(Id, &Objet)> = vec![];
    doc.parcourir(&mut |o| {
        let audibles = o.sends.iter().filter(|e| e.level_db > SILENCE);
        envoyeurs.extend(audibles.filter(|e| vue.refus(&plan, o.id, e.aux_id).is_none()).map(|e| (e.aux_id, o)));
    });
    envoyeurs.sort_by(|a, b| a.1.start_time.total_cmp(&b.1.start_time));
    let montrer = |a: &&Objet| {
        json!({
            "id": a.id.to_string(),
            "name": s.words.nom(a),
            "start": a.start_time,
            "duration": a.duration,
            "lane": envois::ligne_entiere(doc, a.id),
            "senders": envoyeurs.iter().filter(|(x, _)| *x == a.id).map(|(_, o)| o.id.to_string()).collect::<Vec<_>>(),
        })
    };
    done(json!({"auxes": aux.iter().map(montrer).collect::<Vec<_>>(), "count": aux.len()}))
}

// Les envois d'un objet

fn lister(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let (doc, o) = (&s.project.doc, objet(s, id)?);
    let vue = Vue::de(doc);
    let plan = vue.plan();
    let montrer = |e: &Envoi| {
        let (etat, pourquoi) = etat(&vue, &plan, o, e);
        let plugins = e.plugins.iter().map(|p| json!({"id": p.id.to_string(), "name": p.name, "enabled": p.is_enabled}));
        let dit = json!({
            "aux": e.aux_id.to_string(),
            "level_db": e.level_db,
            "enabled": e.enabled,
            "routed": etat == "active",
            "status": etat,
            "refusal": pourquoi.map(Raison::mot),
            "automated": envois::suit_une_courbe(o, e.aux_id),
            "chain_host": envois::hote(id, e.aux_id).to_string(),
            "plugins": plugins.collect::<Vec<_>>(),
        });
        avec(dit, ou(o, e))
    };
    let aux = envois::les_aux(doc);
    let atteints: Vec<Id> = aux.iter().map(|a| a.id).filter(|a| vue.monde.refus_d_envoi(id, *a).is_none()).collect();
    let proposes: Vec<Id> = envois::proposes(doc, &vue.monde, o).iter().map(|a| a.id).collect();
    done(json!({
        "id": id.to_string(),
        "sends": o.sends.iter().map(montrer).collect::<Vec<_>>(),
        "reachable_auxes": textes(&atteints),
        "available_auxes": textes(&proposes),
    }))
}

fn candidats(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let (doc, o) = (&s.project.doc, objet(s, id)?);
    let vue = Vue::de(doc);
    let plan = vue.plan();
    let montrer = |a: &&Objet| {
        let groupes = chemin(doc, a.id);
        let (_, groupes) = groupes.split_last().expect("un aux du projet a un chemin");
        let stem = a.stem_id.and_then(|id| doc.stems.iter().skip(1).find(|s| s.id == id));
        json!({
            "aux": a.id.to_string(),
            "name": s.words.nom(a),
            "group_path": groupes.iter().map(|g| s.words.nom(g)).collect::<Vec<_>>(),
            "stem": stem.map_or("Main", |s| &s.name),
            "overlaps": envois::ensemble(a, o),
            "refusal": plan.essayer(&Route { source: id, hote: a.id, plugin: None }).map(Raison::mot),
        })
    };
    done(json!({"id": id.to_string(), "candidates": envois::les_aux(doc).iter().map(montrer).collect::<Vec<_>>()}))
}

fn enlever(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux) = (identifiant(p, "id")?, identifiant(p, "aux")?);
    existant(s, de, aux)?;
    regler(s, de, |o| envois::enlever(o, &[aux]))?;
    done(json!({"id": de.to_string(), "aux": aux.to_string(), "removed": true}))
}

fn placer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux) = paire(s, p)?;
    existant(s, de, aux)?;
    let (o, suit) = (objet(s, de)?, suit(p)?);
    let place = position(p, o, suit.and(envois::place(o, aux)))?;
    regler(s, de, |o| {
        envois::placer(o, aux, place, &mut id);
        suit.into_iter().for_each(|oui| envois::suivre_le_mixage(o, aux, oui));
    })?;
    relu(s, de, aux, json!({}))
}

fn reviser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux, vers) = (identifiant(p, "id")?, identifiant(p, "aux")?, identifiant(p, "to")?);
    let (doc, o) = (&s.project.doc, objet(s, de)?);
    let langue = s.language;
    let non = |code: Code, pourquoi: String| Err(Error::new(code, format!("send retarget refused: {pourquoi}")));
    if envois::envoi(o, aux).is_none() {
        return non(Code::NotFound, say(langue, Text::RetargetNoSend, &[]));
    }
    if aux == vers {
        return non(Code::InvalidState, say(langue, Text::RetargetSame, &[]));
    }
    if doc.trouver(vers).is_none_or(|a| !a.est_aux()) {
        return non(Code::InvalidState, raison(langue, Raison::PasUnAux));
    }
    if envois::envoi(o, vers).is_some() {
        return non(Code::InvalidState, say(langue, Text::RetargetExists, &[]));
    }
    let vue = Vue::de(doc);
    if let Some(r) = vue.plan().essayer(&Route { source: de, hote: vers, plugin: None }) {
        return non(Code::InvalidState, raison(langue, r));
    }
    regler(s, de, |o| envois::reviser(o, aux, vers))?;
    if s.sends.sender == Some(de) && s.sends.auxes.remove(&aux) {
        s.sends.auxes.insert(vers);
    }
    let niveau = existant(s, de, vers)?.level_db;
    relu(s, de, vers, json!({"was": aux.to_string(), "level_db": niveau}))
}

fn creer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux) = paire(s, p)?;
    let o = objet(s, de)?;
    let (place, suit) = (position(p, o, Some(Place::Fin))?, suit(p)?);
    let vue = Vue::de(&s.project.doc);
    if let Some(r) = vue.refus_de_creer(&vue.plan(), o, aux) {
        return Err(refuse(r));
    }
    if o.est_image() && envois::envoi(o, aux).is_none() {
        return Err(impossible("this object cannot hold a send"));
    }
    regler(s, de, |o| {
        if envois::envoi(o, aux).is_none() {
            envois::allumer(o, aux, true);
        }
        envois::placer(o, aux, place, &mut id);
        suit.into_iter().for_each(|oui| envois::suivre_le_mixage(o, aux, oui));
    })?;
    let niveau = existant(s, de, aux)?.level_db;
    relu(s, de, aux, json!({"level_db": niveau}))
}

fn niveau(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux) = paire(s, p)?;
    let db = p.num("db")?;
    regler(s, de, |o| envois::niveau(o, aux, db as f32))?;
    let garde = envois::niveau_de(objet(s, de)?, aux);
    let mut r = json!({"id": de.to_string(), "aux": aux.to_string(), "level_db": garde, "routed": passe(s, de, aux)});
    borne(&mut r, "db", Some(db), garde.into(), 0.0);
    done(r)
}

fn allumer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux) = paire(s, p)?;
    let (oui, o) = (p.bool("enabled")?, objet(s, de)?);
    if oui && !envois::envoi(o, aux).is_some_and(|e| e.enabled) {
        let vue = Vue::de(&s.project.doc);
        if let Some(r) = vue.refus_de_creer(&vue.plan(), o, aux) {
            return Err(refuse(r));
        }
    }
    regler(s, de, |o| envois::allumer(o, aux, oui))?;
    let allume = envois::envoi(objet(s, de)?, aux).is_some_and(|e| e.enabled);
    done(json!({"id": de.to_string(), "aux": aux.to_string(), "enabled": allume, "routed": passe(s, de, aux)}))
}

// Les envois de la sélection

/// Les objets sélectionnés qui atteignent cet aux, et que la main peut régler : aucune courbe ne tient leur niveau.
fn reglables(s: &Session, aux: Id) -> (Vec<Id>, Vec<Id>) {
    let doc = &s.project.doc;
    let pris = s.project.selection.objets(doc);
    let tous = envois::envoyeurs(doc, &Monde::de(doc), &pris, aux);
    let (tenus, libres): (Vec<&Objet>, Vec<&Objet>) = tous.into_iter().partition(|o| envois::suit_une_courbe(o, aux));
    let ids = |l: Vec<&Objet>| l.iter().map(|o| o.id).collect();
    (ids(libres), ids(tenus))
}

fn deplacer_le_niveau(s: &mut Session, _: &R, p: &Params) -> Answer {
    let aux = identifiant(p, "aux")?;
    if s.project.doc.trouver(aux).is_none_or(|a| !a.est_aux()) {
        return Err(mauvais(format!("not an aux: {aux}")));
    }
    if p.0.contains_key("ids") {
        let ids = existants(s, p, "ids")?;
        s.project.selection.prendre(&ids);
    }
    let (libres, tenus) = reglables(s, aux);
    let de = p.num("db")? as f32;
    s.project.faire(|d| {
        let (mut neuf, vue) = (d.clone(), Vue::de(d));
        let mut plan = vue.plan();
        for id in &libres {
            let Some(o) = d.trouver(*id) else { continue };
            if vue.refus_de_creer(&plan, o, aux).is_some() {
                continue;
            }
            modifier(&mut neuf, *id, |o| envois::niveau(o, aux, envois::niveau_de(o, aux) + de));
            // Un envoi qui vient de naître compte pour les suivants.
            if !envois::vivant(o, aux) && neuf.trouver(*id).is_some_and(|o| envois::vivant(o, aux)) {
                plan.admettre(&Route { source: *id, hote: aux, plugin: None });
            }
        }
        Ok::<_, Error>(neuf)
    })?;
    done(json!({"aux": aux.to_string(), "count": libres.len(), "moved": textes(&libres), "locked": textes(&tenus)}))
}

/// Au plus bas, pour de bon : ni niveau, ni marche.
fn a_remettre(o: &Objet, e: &Envoi) -> bool {
    (e.level_db > SILENCE || e.enabled) && !envois::suit_une_courbe(o, e.aux_id)
}

fn remettre(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, aux) = paire(s, p)?;
    if !s.project.selection.objets(&s.project.doc).contains(&de) {
        s.project.selection.prendre(&[de]);
    }
    let doc = &s.project.doc;
    let (mut ids, _) = reglables(s, aux);
    ids.retain(|id| doc.trouver(*id).is_some_and(|o| envois::envoi(o, aux).is_some_and(|e| a_remettre(o, e))));
    if envois::suit_une_courbe(objet(s, de)?, aux) {
        ids.clear();
    }
    let jobs: Vec<(Id, Id)> = ids.iter().map(|id| (*id, aux)).collect();
    done(json!({"changed": taire(s, &jobs)? > 0}))
}

fn tout_remettre(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let mut jobs = vec![];
    for o in s.project.selection.objets(doc).iter().filter_map(|id| doc.trouver(*id)).filter(|o| !o.est_image()) {
        jobs.extend(o.sends.iter().filter(|e| a_remettre(o, e)).map(|e| (o.id, e.aux_id)));
    }
    done(json!({"reset": taire(s, &jobs)?}))
}

fn taire(s: &mut Session, jobs: &[(Id, Id)]) -> Result<usize, Error> {
    s.project.faire(|d| {
        let mut d = d.clone();
        for (de, aux) in jobs {
            modifier(&mut d, *de, |o| envois::niveau(o, *aux, SILENCE));
        }
        Ok::<_, Error>(d)
    })?;
    Ok(jobs.len())
}

// Les envois choisis dans l'inspecteur

/// Dans l'ordre où l'objet les porte.
fn choisis(s: &Session) -> Option<(&Objet, Vec<Id>)> {
    let o = s.project.doc.trouver(s.sends.sender?)?;
    Some((o, o.sends.iter().map(|e| e.aux_id).filter(|a| s.sends.auxes.contains(a)).collect()))
}

fn prendre(s: &mut Session, _: &R, p: &Params) -> Answer {
    let de = identifiant(p, "id")?;
    let ordre: Vec<Id> = objet(s, de)?.sends.iter().map(|e| e.aux_id).collect();
    let aux = if p.0.contains_key("auxes") { identifiants(p, "auxes")? } else { vec![] };
    for a in &aux {
        existant(s, de, *a)?;
    }
    let tenus = if s.sends.sender == Some(de) { s.sends.auxes.clone() } else { HashSet::new() };
    let pris: HashSet<Id> = aux.iter().copied().collect();
    let pris = match p.opt_str("mode")?.unwrap_or("replace") {
        "replace" => pris,
        "add" => &tenus | &pris,
        "toggle" => &tenus ^ &pris,
        "range" => {
            let clic = *aux.first().ok_or_else(|| mauvais("'range' needs the aux clicked in `auxes`"))?;
            if tenus.is_empty() {
                HashSet::from([clic])
            } else {
                let marques = || (0..ordre.len()).filter(|i| ordre[*i] == clic || tenus.contains(&ordre[*i]));
                let (de, a) = (marques().min().unwrap_or(0), marques().max().unwrap_or(0));
                ordre[de..=a].iter().copied().collect()
            }
        }
        _ => return Err(mauvais("unknown mode (replace · add · toggle · range)")),
    };
    s.cards.clear();
    (s.sends.sender, s.sends.auxes) = (Some(de), pris);
    let aux = choisis(s).map_or(vec![], |c| c.1);
    done(json!({"id": de.to_string(), "auxes": textes(&aux), "count": aux.len()}))
}

fn selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let aux = choisis(s).map_or(vec![], |c| c.1);
    done(json!({
        "id": s.sends.sender.map(|i| i.to_string()),
        "auxes": textes(&aux),
        "count": aux.len(),
        "has_keyboard": s.sends.sender.is_some(),
        "clipboard": s.sends.copied.len(),
        "clipboard_live": s.sends.last,
    }))
}

fn lacher(s: &mut Session, _: &R, _: &Params) -> Answer {
    s.sends.clear();
    done(json!({"id": null, "count": 0}))
}

/// Ceux qui sont choisis, ou l'erreur qui dit qu'il n'y en a pas.
fn pris(s: &Session) -> Result<(&Objet, Vec<Id>), Error> {
    choisis(s).filter(|(_, aux)| !aux.is_empty()).ok_or_else(|| impossible("no send card selected"))
}

fn enlever_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (o, aux) = pris(s)?;
    let de = o.id;
    regler(s, de, |o| envois::enlever(o, &aux))?;
    s.sends.clear();
    done(json!({"removed": aux.len()}))
}

pub fn copier(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (o, aux) = pris(s)?;
    let copies = envois::copier(o, &aux);
    (s.sends.copied, s.sends.origin, s.sends.last) = (copies, Some(s.tab()), true);
    done(json!({"copied": s.sends.copied.len(), "clipboard": s.sends.copied.len()}))
}

pub fn coller(s: &mut Session, _: &R, p: &Params) -> Answer {
    if s.sends.copied.is_empty() {
        return Err(impossible("the send clipboard is empty"));
    }
    let doc = &s.project.doc;
    let cibles = if p.0.contains_key("ids") {
        existants(s, p, "ids")?
    } else {
        let pris: HashSet<Id> = s.project.selection.objets(doc).into_iter().collect();
        let mut ids = vec![];
        doc.parcourir(&mut |o| ids.extend(pris.contains(&o.id).then_some(o.id)));
        ids
    };
    let (vue, ailleurs) = (Vue::de(doc), s.sends.origin != Some(s.tab()));
    let plan = vue.plan();
    let mut jobs = vec![];
    for o in cibles.iter().filter_map(|id| doc.trouver(*id)).filter(|o| !o.est_image()) {
        let va = |c: &&envois::Copie| c.tient() && vue.refus_de_creer(&plan, o, c.aux()).is_none();
        jobs.extend(s.sends.copied.iter().filter(va).map(|c| (o.id, c)));
    }
    s.project.faire(|d| {
        let mut d = d.clone();
        for (id_de, copie) in &jobs {
            modifier(&mut d, *id_de, |o| copie.coller(o, ailleurs, &mut id));
        }
        Ok::<_, Error>(d)
    })?;
    let poses = jobs.len();
    if poses == 0 {
        s.notify(Text::RefusalTitle, say(s.language, Text::SendPaste, &[]));
    }
    done(json!({"laid": poses}))
}

// Se relire

fn verifier_la_portee(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let pris: Vec<&Objet> = s.project.selection.objets(doc).iter().filter_map(|id| doc.trouver(*id)).collect();
    let aux = envois::les_aux(doc);
    let depart = Instant::now();
    let monde = Monde::de(doc);
    let vus: HashSet<(Id, Id)> = pris
        .iter()
        .filter(|o| !o.est_image())
        .flat_map(|o| envois::proposes(doc, &monde, o).into_iter().map(|a| (o.id, a.id)))
        .collect();
    let neuf = depart.elapsed();
    let depart = Instant::now();
    let mut faux = vec![];
    for o in pris.iter().filter(|o| !o.est_image()) {
        for a in aux.iter().filter(|a| envois::ensemble(a, o) && atteint(doc, o, a) != vus.contains(&(o.id, a.id))) {
            faux.push(format!("{} -> {}", o.id, a.id));
        }
    }
    let reference = depart.elapsed();
    let mut tous = 0;
    doc.parcourir(&mut |_| tous += 1);
    done(json!({
        "ok": faux.is_empty(),
        "mismatch_count": faux.len(),
        "mismatches": faux.iter().take(20).collect::<Vec<_>>(),
        "selected": pris.len(),
        "auxes_in_scope": vus.iter().map(|(_, a)| a).collect::<HashSet<_>>().len(),
        "aux_total": aux.len(),
        "objects_total": tous,
        "new_ms": neuf.as_secs_f64() * 1e3,
        "reference_ms": reference.as_secs_f64() * 1e3,
    }))
}

/// La règle lue sur les deux chemins, sans passer par [`Monde`] (M-MIX-17 à 19).
fn atteint(doc: &Document, de: &Objet, aux: &Objet) -> bool {
    let (c, d) = (chemin(doc, de.id), chemin(doc, aux.id));
    let stem = |c: &[&Objet]| c[0].stem_id.filter(|id| doc.stems.iter().skip(1).any(|s| s.id == *id));
    let commun = c.iter().zip(&d).take_while(|(a, b)| a.id == b.id).count();
    let contient = commun == c.len();
    let descend = de.est_aux() && commun + 1 == c.len() && d.len() > c.len() && stem(&c) == stem(&d);
    de.id != aux.id && !contient && !descend && stem(&d).is_none_or(|s| stem(&c) == Some(s))
}
