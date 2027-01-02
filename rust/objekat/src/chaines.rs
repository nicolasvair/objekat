//! Éditer une chaîne : retirer, déplacer, copier, lâcher, mettre en parallèle, et les cartes qu'on a prises. Noms, textes et réponses sont
//! ceux de l'app Swift (`Commands+Plugins.swift`).

use crate::commands::{Answer, done, identifiant};
use crate::contenu;
use crate::etages::{hote, nom};
use crate::language::{Text, say};
use crate::largeurs::avec_les_mesures;
use crate::objets::{identifiants, impossible};
use crate::places::textes;
use crate::plugins::{SEULS, completer};
use crate::projet::id as neuf_id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Step, Undo};
use objekat_edition::arbre::modifier;
use objekat_edition::canaux;
use objekat_edition::chaines::{self, Depart, Endroit, Issue};
use objekat_edition::envois::CAPACITE;
use objekat_edition::etages::{self, Chaine, Hote, Serie};
use objekat_edition::liens;
use objekat_modele::objet::{Canaux, Plugin};
use objekat_modele::{Document, Id};
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "plugin.remove",
            summary: "Removes a plugin from a host's chain.",
            params: const { &[p("host", "uuid", true, "Carrying object or stem."), p("plugin", "uuid", true, "Plugin to remove.")] },
            undo: Undo::Handled,
            run: retirer,
        },
        Command {
            name: "plugin.toggle",
            summary: "Enables or bypasses a plugin (a toggle, without recompiling the chain). Refused on a gain stage (`invalid_state`, reason `gain_stage_no_bypass`).",
            params: const { &[p("host", "uuid", true, "Carrying object or stem."), p("plugin", "uuid", true, "Target plugin.")] },
            undo: Undo::Handled,
            run: allumer,
        },
        Command {
            name: "plugin.move",
            summary: "Moves a plugin from one host to another (the plugin's state follows).",
            params: const {
                &[
                    p("from", "uuid", true, "Source host."),
                    p("plugin", "uuid", false, "Plugin to move."),
                    p(
                        "plugins",
                        "uuid[]",
                        false,
                        "Several plugins at once (one undo step, the source chain's order kept). Replaces 'plugin'.",
                    ),
                    p("to", "uuid", true, "Receiving host."),
                ]
            },
            undo: Undo::Handled,
            run: deplacer,
        },
        Command {
            name: "plugin.copy",
            summary: "Copies a plugin to another host (an independent instance).",
            params: const {
                &[
                    p("from", "uuid", true, "Source host."),
                    p("plugin", "uuid", false, "Plugin to copy."),
                    p("plugins", "uuid[]", false, "Several plugins at once. Replaces 'plugin'."),
                    p("to", "uuid", true, "Receiving host."),
                ]
            },
            undo: Undo::Handled,
            run: copier,
        },
        Command {
            name: "plugin.drop",
            summary: "Drops a plugin, the whole selection or an FX link's block onto a host, exactly as a drag released over a timeline object or a bus's strip does.",
            params: const {
                &[
                    p("from", "uuid", true, "Source host."),
                    p("plugin", "uuid", false, "Dragged plugin — or an FX link's block id (what the bin's header carries)."),
                    p("plugins", "uuid[]", false, "Several plugins at once. Replaces 'plugin'."),
                    p("to", "uuid", true, "Host the drag is released over."),
                    p(
                        "mode",
                        "string",
                        false,
                        "move (default, no modifier) | copy (⌥) | move_command / copy_command (⌘ held on top: must change nothing).",
                    ),
                ]
            },
            undo: Undo::Handled,
            run: lacher,
        },
        Command {
            name: "plugin.drop_at",
            summary: "Drops a plugin, the selection or an FX link's block at a precise place of a host's chain: its root series, an FX link's block or a parallel branch. `dry_run` answers what the drop would do (outcome, refusal reason) and changes nothing.",
            params: const {
                &[
                    p("from", "uuid", true, "Source host."),
                    p("plugin", "uuid", false, "Dragged plugin — or an FX link's block id."),
                    p("plugins", "uuid[]", false, "Several plugins at once. Replaces 'plugin'."),
                    p("host", "uuid", true, "Host whose chain receives the drop."),
                    p(
                        "series",
                        "string|object",
                        false,
                        "Where: \"root\" (default), {\"block\": <FX link block id>} (into the bin; without 'at' it lands at its end, like a drop on the header) or {\"voice\": <parallel block id>, \"index\": <branch>}. Absent = the host as a whole (the end of its root series).",
                    ),
                    p("at", "int", false, "Index in that series where the first card lands (default: the end)."),
                    p(
                        "mode",
                        "string",
                        false,
                        "move (default, no modifier) | copy (⌥) | move_command / copy_command (⌘ held on top: must change nothing).",
                    ),
                    p("dry_run", "bool", false, "Only resolve: return the outcome, change nothing (default false)."),
                ]
            },
            undo: Undo::Handled,
            run: lacher_a,
        },
        Command {
            name: "plugin.branch",
            summary: "Creates a parallel branch in a host's chain, as the signal view does: from the '+' at `at` of `series` (a drag down-right) or from the card `plugin` (its menu). The host's current card selection extends it to the selected run (a '+': the element under it and the selected ones that follow; a card: the selected run round it). An empty series gets an EMPTY branch. One undo point.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the chain."),
                    p("plugin", "uuid", false, "The card whose menu is used. Excludes 'series' / 'at'."),
                    p(
                        "series",
                        "string|object",
                        false,
                        "The '+''s series: \"root\" (default) or {\"voice\": <parallel block id>, \"index\": <branch>}, or {\"block\": <FX link block id>}: inside an attached bin the branch is made in its definition (every member).",
                    ),
                    p("at", "int", false, "The '+''s index in that series, markers not counted (default: the tail '+')."),
                ]
            },
            undo: Undo::Handled,
            run: brancher,
        },
        Command {
            name: "plugin.set_voice",
            summary: "Sets the gain and/or the mute of a branch of a parallel block, or removes the branch (fewer than two left: the block is inlined). Inside an FX link the bin's definition is changed, for every attached member. One undo point.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the chain."),
                    p("block", "uuid", true, "The parallel block (its carrier's id in this host's chain)."),
                    p("voice", "int", true, "The branch index."),
                    p("gain_db", "double", false, "The branch gain, dB."),
                    p("muted", "bool", false, "The branch mute."),
                    p("remove", "bool", false, "Remove the branch."),
                ]
            },
            undo: Undo::Handled,
            run: regler_la_voie,
        },
        Command {
            name: "plugin.select",
            summary: "Selects cards in a host's chain (and gives that chain the keyboard).",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the chain."),
                    p(
                        "plugins",
                        "uuid[]",
                        false,
                        "Cards to select. Absent or empty: selects nothing, but the chain still takes the keyboard.",
                    ),
                    p(
                        "mode",
                        "string",
                        false,
                        "replace (default) · add · toggle. 'add' and 'toggle' only build on a selection already on THIS host.",
                    ),
                ]
            },
            undo: Undo::None,
            run: prendre,
        },
        Command {
            name: "plugin.selection",
            summary: "The cards selected, in the chain's reading order.",
            params: &[],
            undo: Undo::None,
            run: selection,
        },
        Command {
            name: "plugin.deselect",
            summary: "Clears the card selection and gives the keyboard back to the timeline.",
            params: &[],
            undo: Undo::None,
            run: rendre,
        },
        Command {
            name: "plugin.remove_selected",
            summary: "Removes every selected card (one undo step for the whole batch).",
            params: &[],
            undo: Undo::Handled,
            run: retirer_la_selection,
        },
        Command {
            name: "plugin.toggle_selected",
            summary: "Bypasses or re-enables every selected card. Mixed states go to OFF: if a single one is still on, they all go off. ONE undo step. Gain stages have no bypass: they are passed over (`invalid_state`, reason `gain_stage_no_bypass`, when only stages are selected).",
            params: &[],
            undo: Undo::Handled,
            run: allumer_la_selection,
        },
        Command {
            name: "plugin.duplicate_selected",
            summary: "Duplicates the selection in place, just after the LAST selected card and in its own series. The copies become the selection.",
            params: &[],
            undo: Undo::Handled,
            run: dupliquer_la_selection,
        },
        Command {
            name: "plugin.copy_selected",
            summary: "Puts the selection on the plugin clipboard (with its live state).",
            params: &[],
            undo: Undo::None,
            run: copier_la_selection,
        },
        Command {
            name: "plugin.paste",
            summary: "Pastes the plugin clipboard into a chain, after the last selected card of that chain or at its end.",
            params: const { &[p("host", "uuid", false, "Receiving chain. Default: the selection's host.")] },
            undo: Undo::Handled,
            run: coller,
        },
    ]
}

fn inconnu(message: String) -> Error {
    Error::new(Code::NotFound, message)
}

fn mal_dit(message: impl Into<String>) -> Error {
    Error::new(Code::BadParams, message)
}

pub fn la_chaine(s: &Session, h: Hote) -> Result<&Chaine, Error> {
    etages::chaine(&s.project.doc, h).ok_or_else(|| inconnu(format!("unknown host: {}", nom(h))))
}

/// Un plugin de cette chaîne.
pub fn le_sien(s: &Session, h: Hote, id: Id) -> Result<&Plugin, Error> {
    let c = la_chaine(s, h)?;
    chaines::feuilles(c).into_iter().find(|p| p.id == id).ok_or_else(|| inconnu(format!("unknown plugin: {id}")))
}

pub fn sans_interrupteur(id: Id) -> Error {
    impossible(&format!("plugin {id} is a gain stage: it has no bypass")).with(json!({"reason": "gain_stage_no_bypass"}))
}

/// Un envoi n'en tient pas plus que [`CAPACITE`].
pub fn de_la_place(s: &Session, h: Hote, neufs: usize) -> Result<(), Error> {
    if h.envoi.is_some() && la_chaine(s, h)?.len() + neufs > CAPACITE {
        let m = format!("the send's chain is full ({CAPACITE} plugins)");
        return Err(impossible(&m).with(json!({"reason": chaines::PLEINE})));
    }
    Ok(())
}

fn faire(s: &mut Session, neuf: Document) -> Result<(), Error> {
    s.project.faire(|_| Ok::<_, Error>(neuf))
}

/// Ceux qu'un geste nomme : `plugins`, sinon `plugin`.
fn nommes(p: &Params) -> Result<Vec<Id>, Error> {
    let ids = if p.0.contains_key("plugins") { identifiants(p, "plugins")? } else { vec![identifiant(p, "plugin")?] };
    if ids.is_empty() { Err(mal_dit("'plugins' is empty")) } else { Ok(ids) }
}

pub fn dire(s: &Session, l: impl IntoIterator<Item = impl std::borrow::Borrow<Plugin>>) -> Value {
    let mut v: Value = l.into_iter().map(|p| contenu::plugin(p.borrow())).collect::<Vec<_>>().into();
    completer(s, &mut v, None, &HashMap::new());
    v
}

fn retirer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (h, id) = (hote(s, identifiant(p, "host")?), identifiant(p, "plugin")?);
    le_sien(s, h, id)?;
    oter(s, h, &[id])?;
    done(json!({"host": nom(h), "remaining": la_chaine(s, h)?.len()}))
}

/// Les instances d'un bac attaché s'en vont de sa définition, donc de tous ses membres.
fn oter(s: &mut Session, h: Hote, ids: &[Id]) -> Result<(), Error> {
    let (par_lien, mut siens) = partager(la_chaine(s, h)?, ids);
    let mut neuf = s.project.doc.clone();
    // Un plugin mono part avec le canal qu'on lui avait choisi : derrière lui, le câble redevient stéréo.
    let (choix, du_fichier) = avec_les_mesures(s, |m| canaux::emportes(&s.project.doc, h, &siens, m));
    siens.extend(choix);
    if du_fichier {
        modifier(&mut neuf, h.id, |o| o.channel_mode = Canaux::Stereo);
    }
    for (lien, mut defs) in par_lien {
        defs.extend(avec_les_mesures(s, |m| canaux::emportes_de_la_definition(&neuf, lien, &defs, m)));
        neuf = liens::retirer(&neuf, lien, &defs, &mut neuf_id).unwrap_or(neuf);
    }
    if !siens.is_empty() {
        neuf = chaines::changer(&neuf, h, &mut neuf_id, |c, ids| {
            chaines::retirer(c, &siens);
            chaines::simplifier(c, ids);
        });
    }
    faire(s, neuf)
}

/// Ce qui appartient à la définition d'un FX link, et ce qui n'est qu'à cette chaîne.
fn partager(c: &Chaine, ids: &[Id]) -> (HashMap<Id, HashSet<Id>>, HashSet<Id>) {
    let (mut par_lien, mut siens): (HashMap<Id, HashSet<Id>>, _) = (HashMap::new(), HashSet::new());
    for id in ids {
        match chaines::definition(c, *id) {
            Some((lien, d)) => _ = par_lien.entry(lien).or_default().insert(d),
            None => _ = siens.insert(*id),
        }
    }
    (par_lien, siens)
}

fn allumer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (h, id) = (hote(s, identifiant(p, "host")?), identifiant(p, "plugin")?);
    let plugin = le_sien(s, h, id)?;
    if plugin.visage_gain().is_some() {
        return Err(sans_interrupteur(id));
    }
    let oui = !plugin.is_enabled;
    if s.plugins.absent(id).is_none() {
        commuter(s, h, &[id], oui)?;
    }
    done(json!({"plugin": id.to_string(), "enabled": oui}))
}

fn commuter(s: &mut Session, h: Hote, ids: &[Id], oui: bool) -> Result<(), Error> {
    let (par_lien, siens) = partager(la_chaine(s, h)?, ids);
    let mut neuf = s.project.doc.clone();
    for (lien, defs) in par_lien {
        neuf = liens::changer_la_definition(&neuf, lien, &mut neuf_id, |c, _| chaines::allumer(c, &defs, oui));
    }
    faire(s, chaines::changer(&neuf, h, &mut neuf_id, |c, _| chaines::allumer(c, &siens, oui)))
}

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    porter(s, p, false)
}

fn copier(s: &mut Session, _: &R, p: &Params) -> Answer {
    porter(s, p, true)
}

fn porter(s: &mut Session, p: &Params, copier: bool) -> Answer {
    let (de, vers) = (hote(s, identifiant(p, "from")?), hote(s, identifiant(p, "to")?));
    let ids = nommes(p)?;
    for id in &ids {
        le_sien(s, de, *id)?;
    }
    la_chaine(s, vers)?;
    de_la_place(s, vers, if de == vers { 0 } else { ids.len() })?;
    let poses = transferer(s, (de, vers), &ids, copier, None)?;
    done(json!({"from": nom(de), "to": nom(vers), "plugins": textes(&poses), "count": poses.len()}))
}

fn transferer(s: &mut Session, hotes: (Hote, Hote), ids: &[Id], copier: bool, ou: Endroit) -> Result<Vec<Id>, Error> {
    let fait = chaines::transferer(&s.project.doc, hotes, ids, copier, ou, &mut neuf_id);
    let Some((neuf, poses)) = fait else { return Ok(vec![]) };
    faire(s, neuf)?;
    Ok(poses)
}

// Lâcher

/// Un lâcher prend aussi un bac entier, ou un instrument.
fn pris_en_main(s: &Session, de: Hote, p: &Params) -> Result<Vec<Id>, Error> {
    let ids = nommes(p)?;
    let (doc, c) = (&s.project.doc, la_chaine(s, de)?);
    for id in &ids {
        if chaines::bac(c, *id).is_none() && !chaines::est_un_instrument(doc, de, *id) {
            le_sien(s, de, *id)?;
        }
    }
    Ok(ids)
}

/// Vrai : ⌥. ⌘ ne change rien (`move_command`, `copy_command`).
fn avec_option(p: &Params) -> Result<bool, Error> {
    match p.opt_str("mode")?.unwrap_or("move") {
        "move" | "move_command" => Ok(false),
        "copy" | "copy_command" => Ok(true),
        _ => Err(mal_dit("mode must be move, copy, move_command or copy_command")),
    }
}

/// `series` et `at` d'un lâcher ou d'un « + ».
fn l_endroit(c: &[Plugin], p: &Params, sinon: Option<Serie>) -> Result<Endroit, Error> {
    let forme = || mal_dit("series: \"root\", {\"block\": id} or {\"voice\": id, \"index\": n}");
    let lu =
        |v: &Value, quoi: &str| v.as_str().and_then(Id::parse).ok_or_else(|| mal_dit(format!("series.{quoi}: invalid UUID")));
    let serie = match p.0.get("series") {
        None => match sinon {
            Some(s) => s,
            None if p.0.contains_key("at") => return Err(mal_dit("'at' needs a 'series'")),
            None => return Ok(None),
        },
        Some(Value::String(r)) if r == "root" => Serie::Racine,
        Some(Value::Object(o)) if o.get("block").is_some_and(Value::is_string) => {
            let id = lu(&o["block"], "block")?;
            chaines::bac(c, id).ok_or_else(|| inconnu(format!("unknown block: {id}")))?;
            Serie::Bac(id)
        }
        Some(Value::Object(o)) if o.get("voice").is_some_and(Value::is_string) => {
            let id = lu(&o["voice"], "voice")?;
            let n = o.get("index").and_then(Value::as_i64).ok_or_else(|| mal_dit("series.index (the branch) required"))?;
            let la = usize::try_from(n).ok().map(|n| Serie::Voie(id, n)).filter(|s| chaines::serie(c, *s).is_some());
            la.ok_or_else(|| inconnu(format!("unknown branch {n} of block {id}")))?
        }
        Some(_) => return Err(forme()),
    };
    let n = chaines::serie(c, serie).unwrap_or_default().iter().filter(|p| p.channel_pick.is_none()).count();
    let rang = p.opt_int("at")?.map_or(Some(n), |i| usize::try_from(i).ok().filter(|i| *i <= n));
    Ok(Some((serie, rang.ok_or_else(|| mal_dit(format!("'at' out of range 0…{n}")))?)))
}

/// Ce qu'un groupe MIDI interdit, en clair.
fn faute_dite(faute: &str) -> Text {
    match faute {
        "audioChild" => Text::InstrumentSound,
        "auxChild" => Text::InstrumentAux,
        "childWithInstrument" => Text::InstrumentBelow,
        "consolidatedChild" => Text::InstrumentConsolidated,
        _ => Text::InstrumentAbove,
    }
}

fn dire_l_issue(s: &Session, i: &Issue) -> Value {
    let pourquoi = match i {
        Issue::Refuser(p) => Some((*p).to_owned()),
        Issue::Instrument(faute) => Some(say(s.language, faute_dite(faute), &[])),
        _ => None,
    };
    json!({"outcome": i.mot(), "refused": pourquoi.is_some(), "reason": pourquoi})
}

fn lacher(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, vers) = (hote(s, identifiant(p, "from")?), hote(s, identifiant(p, "to")?));
    let (ids, copie) = (pris_en_main(s, de, p)?, avec_option(p)?);
    let issue = chaines::issue(&s.project.doc, (de, vers), &ids, None, copie);
    let mut reponse = dire_l_issue(s, &issue);
    reponse["placed"] = executer(s, issue, (de, vers), &ids, None)?.into();
    reponse["to"] = nom(vers).into();
    avec_la_selection(s, &mut reponse);
    done(reponse)
}

fn lacher_a(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, vers) = (hote(s, identifiant(p, "from")?), hote(s, identifiant(p, "host")?));
    la_chaine(s, vers)?;
    let (ids, copie) = (pris_en_main(s, de, p)?, avec_option(p)?);
    let ou = l_endroit(la_chaine(s, vers)?, p, None)?;
    let issue = chaines::issue(&s.project.doc, (de, vers), &ids, ou.map(|(s, _)| s), copie);
    let mut reponse = dire_l_issue(s, &issue);
    if reponse["reason"].is_null() {
        reponse.as_object_mut().map(|o| o.remove("reason"));
    }
    if p.opt_bool("dry_run")?.unwrap_or(false) {
        (reponse["placed"], reponse["dry_run"]) = (false.into(), true.into());
        return done(reponse);
    }
    reponse["placed"] = executer(s, issue, (de, vers), &ids, ou)?.into();
    avec_la_selection(s, &mut reponse);
    done(reponse)
}

fn avec_la_selection(s: &Session, reponse: &mut Value) {
    reponse["selection"] = textes(&choisis(s).iter().map(|p| p.id).collect::<Vec<_>>()).into();
    reponse["selection_host"] = s.cards.host.map(nom).into();
}

/// Fait ce que l'issue dit. Vrai : quelque chose est posé.
fn executer(s: &mut Session, issue: Issue, (de, vers): (Hote, Hote), ids: &[Id], ou: Endroit) -> Result<bool, Error> {
    let copie = match issue {
        Issue::Refuser(_) | Issue::Instrument(_) => return Ok(false),
        Issue::DeplacerLeBac | Issue::CopierLeBac => {
            return porter_le_bac(s, (de, vers), ids[0], issue == Issue::CopierLeBac, ou);
        }
        Issue::Adopter(_) => return entrer(s, (de, vers), ids, ou),
        Issue::CopierDedans(lien) => return copier_dedans(s, (de, vers), ids, lien, ou),
        Issue::Sortir(_) => {
            let neuf = ou.and_then(|la| liens::sortir(&s.project.doc, vers, ids, la, &mut neuf_id));
            return neuf.map_or(Ok(false), |n| faire(s, n).map(|()| true));
        }
        Issue::Deplacer => false,
        Issue::Copier => true,
    };
    let doc = &s.project.doc;
    if chaines::est_un_instrument(doc, de, ids[0]) {
        let neuf = chaines::porter_l_instrument(doc, (de.id, vers.id), ids[0], copie, &mut neuf_id);
        return neuf.map_or(Ok(false), |n| faire(s, n).map(|()| true));
    }
    if let (true, Some(la)) = (de == vers, ou) {
        if copie {
            return Ok(!transferer(s, (de, vers), &ids[..1], true, ou)?.is_empty());
        }
        let (c, id) = (la_chaine(s, vers)?, ids[0]);
        let neuf = match (chaines::definition(c, id), chaines::serie_de_la_definition(c, la.0)) {
            (Some((lien, d)), Some((_, serie))) => liens::deplacer(doc, lien, d, (serie, la.1), &mut neuf_id),
            _ => chaines::deplacer(doc, vers, id, la, &mut neuf_id),
        };
        return neuf.map_or(Ok(false), |n| faire(s, n).map(|()| true));
    }
    let (source, tous) = (s.cards.host == Some(de), s.cards.ids == ids.iter().copied().collect());
    let poses = transferer(s, (de, vers), ids, copie, ou)?;
    if !copie && !poses.is_empty() && source {
        // Les cartes ont changé de nom : ce qui était pris les suit, ou ne désigne plus rien.
        if tous { s.cards.take(vers, poses.iter().copied().collect()) } else { s.cards.clear() }
    }
    Ok(!poses.is_empty())
}

fn porter_le_bac(s: &mut Session, (de, vers): (Hote, Hote), bloc: Id, copier: bool, ou: Endroit) -> Result<bool, Error> {
    let doc = &s.project.doc;
    let neuf = match ou {
        Some(la) if de == vers => chaines::deplacer(doc, vers, bloc, la, &mut neuf_id),
        _ => liens::porter_le_bac(doc, (de, vers), bloc, copier, ou, &mut neuf_id),
    };
    let Some(neuf) = neuf else { return Ok(false) };
    faire(s, neuf)?;
    if !copier && de != vers && s.cards.host == Some(de) {
        s.cards.clear();
    }
    Ok(true)
}

/// Des plugins entrent dans un bac de `vers` ; d'un autre hôte, ils y sont d'abord portés.
fn entrer(s: &mut Session, (de, vers): (Hote, Hote), ids: &[Id], ou: Endroit) -> Result<bool, Error> {
    let Some(la) = ou else { return Ok(false) };
    let doc = &s.project.doc;
    let porte = (de != vers).then(|| chaines::transferer(doc, (de, vers), ids, false, None, &mut neuf_id));
    let Some((portes, poses)) = porte.unwrap_or_else(|| Some((doc.clone(), ids.to_vec()))) else { return Ok(false) };
    let neuf = liens::adopter(&portes, vers, &poses, la, &mut neuf_id);
    let Some(neuf) = neuf else { return Ok(false) };
    faire(s, neuf)?;
    if de != vers {
        s.cards.take(vers, poses.into_iter().collect());
    }
    Ok(true)
}

fn copier_dedans(s: &mut Session, (de, vers): (Hote, Hote), ids: &[Id], lien: Id, ou: Endroit) -> Result<bool, Error> {
    let (Some((serie, rang)), source) = (ou, la_chaine(s, de)?) else { return Ok(false) };
    let Some((_, la)) = chaines::serie_de_la_definition(la_chaine(s, vers)?, serie) else { return Ok(false) };
    let quoi: Vec<Plugin> = ids.iter().filter_map(|id| chaines::entree(source, *id).cloned()).collect();
    let neuf = liens::copier_dedans(&s.project.doc, lien, (la, rang), &quoi, &mut neuf_id);
    neuf.map_or(Ok(false), |n| faire(s, n).map(|()| true))
}

// Mettre en parallèle

fn brancher(s: &mut Session, _: &R, p: &Params) -> Answer {
    let h = hote(s, identifiant(p, "host")?);
    let c = la_chaine(s, h)?;
    let (serie, rang, depart) = if p.0.contains_key("plugin") {
        if p.0.contains_key("series") || p.0.contains_key("at") {
            return Err(mal_dit("'plugin' excludes 'series' and 'at'"));
        }
        let id = identifiant(p, "plugin")?;
        let la = chaines::situer(c, id).ok_or_else(|| inconnu(format!("no such card on this host: {id}")))?;
        (la.0, la.1, Depart::Carte(id))
    } else {
        let (serie, rang) = l_endroit(c, p, Some(Serie::Racine))?.unwrap_or((Serie::Racine, 0));
        (serie, rang, Depart::Plus(rang))
    };
    let rien = HashSet::new();
    let pris = if s.cards.host == Some(h) { &s.cards.ids } else { &rien };
    let course = chaines::course(chaines::serie(c, serie).unwrap_or_default(), depart, pris);
    if h.envoi.is_some() {
        return Err(impossible(SEULS).with(json!({"reason": chaines::FEUILLES_SEULES})));
    }
    let course = course.ok_or_else(|| impossible("refused: a bin's instance or series is never branched on its own"))?;
    let neuf = match chaines::serie_de_la_definition(c, serie) {
        None => chaines::changer(&s.project.doc, h, &mut neuf_id, |c, ids| chaines::brancher(c, serie, rang, &course, ids)),
        Some((lien, la)) => {
            let course: Vec<Id> = course.iter().filter_map(|id| Some(chaines::definition(c, *id)?.1)).collect();
            liens::changer_la_definition(&s.project.doc, lien, &mut neuf_id, |c, ids| {
                chaines::brancher(c, la, rang, &course, ids);
            })
        }
    };
    faire(s, neuf)?;
    let c = la_chaine(s, h)?;
    let bloc = course.first().and_then(|tete| match chaines::situer(c, *tete) {
        _ if course.len() == 1 && chaines::entree(c, *tete).is_some_and(|p| p.rack.is_some()) => Some(*tete),
        Some((Serie::Voie(b, _), _)) => Some(b),
        _ => None,
    });
    done(json!({"host": nom(h), "branched": textes(&course), "empty_branch": course.is_empty(),
        "block": bloc.map(|b| b.to_string()), "plugins": dire(s, c.iter())}))
}

fn regler_la_voie(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (h, bloc, n) = (hote(s, identifiant(p, "host")?), identifiant(p, "block")?, p.int("voice")?);
    let c = la_chaine(s, h)?;
    let n = usize::try_from(n).ok().filter(|n| chaines::serie(c, Serie::Voie(bloc, *n)).is_some());
    let n = n.ok_or_else(|| inconnu("no such parallel block or branch on this host".into()))?;
    let la = chaines::definition(c, bloc);
    let doc = &s.project.doc;
    let neuf = if p.opt_bool("remove")?.unwrap_or(false) {
        if chaines::entree(c, bloc).is_some_and(Plugin::est_le_bloc_des_instruments) {
            chaines::oter_la_branche(doc, h.id, bloc, n, &mut neuf_id)
        } else {
            match la {
                Some((lien, d)) => {
                    liens::changer_la_definition(doc, lien, &mut neuf_id, |c, ids| chaines::retirer_la_voie(c, d, n, ids))
                }
                None => chaines::changer(doc, h, &mut neuf_id, |c, ids| chaines::retirer_la_voie(c, bloc, n, ids)),
            }
        }
    } else {
        let (db, muet) = (p.opt_num("gain_db")?.map(|g| g as f32), p.opt_bool("muted")?);
        if db.is_none() && muet.is_none() {
            return Err(mal_dit("give gain_db, muted or remove"));
        }
        match la {
            Some((lien, d)) => {
                liens::changer_la_definition(doc, lien, &mut neuf_id, |c, _| chaines::regler_la_voie(c, d, n, db, muet))
            }
            None => chaines::changer(doc, h, &mut neuf_id, |c, _| chaines::regler_la_voie(c, bloc, n, db, muet)),
        }
    };
    faire(s, neuf)?;
    done(json!({"host": nom(h), "plugins": dire(s, la_chaine(s, h)?.iter())}))
}

// Les cartes prises

/// Les cartes prises, dans l'ordre de leur chaîne.
fn choisis(s: &Session) -> Vec<&Plugin> {
    let c = s.cards.host.and_then(|h| etages::chaine(&s.project.doc, h));
    c.map(|c| chaines::feuilles(c)).into_iter().flatten().filter(|p| s.cards.ids.contains(&p.id)).collect()
}

fn prendre(s: &mut Session, _: &R, p: &Params) -> Answer {
    let h = hote(s, identifiant(p, "host")?);
    la_chaine(s, h)?;
    let ids = if p.0.contains_key("plugins") { identifiants(p, "plugins")? } else { vec![] };
    for id in &ids {
        le_sien(s, h, *id)?;
    }
    let ids: HashSet<Id> = ids.into_iter().collect();
    let tenus = if s.cards.host == Some(h) { s.cards.ids.clone() } else { HashSet::new() };
    let pris = match p.opt_str("mode")?.unwrap_or("replace") {
        "replace" => ids,
        "add" => &tenus | &ids,
        "toggle" => &tenus ^ &ids,
        m => return Err(mal_dit(format!("unknown mode '{m}' (replace · add · toggle)"))),
    };
    choisir(s, h, pris);
    let l: Vec<Id> = choisis(s).iter().map(|p| p.id).collect();
    done(json!({"host": nom(h), "plugins": textes(&l), "count": s.cards.ids.len()}))
}

/// Les cartes et les envois ne tiennent pas le clavier ensemble.
fn choisir(s: &mut Session, h: Hote, ids: HashSet<Id>) {
    s.sends.clear();
    s.cards.take(h, ids);
}

fn selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let l = choisis(s);
    done(json!({"host": s.cards.host.map(nom), "plugins": dire(s, l.iter().copied()), "count": l.len(),
        "has_keyboard": s.cards.host.is_some(), "clipboard": s.cards.copied.len()}))
}

fn rendre(s: &mut Session, _: &R, _: &Params) -> Answer {
    s.sends.clear();
    s.cards.clear();
    done(json!({"host": null, "count": 0}))
}

fn retirer_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let h = s.cards.host;
    let n = effacer(s)?;
    let reste = h.and_then(|h| etages::chaine(&s.project.doc, h)).map_or(0, |c| c.len());
    done(json!({"removed": n, "remaining": reste}))
}

/// ⌫ sur les cartes. Rend combien s'en vont.
pub fn effacer(s: &mut Session) -> Result<usize, Error> {
    let ids: Vec<Id> = choisis(s).iter().map(|p| p.id).collect();
    if let (Some(h), false) = (s.cards.host, ids.is_empty()) {
        oter(s, h, &ids)?;
        s.sends.clear();
        s.cards.clear();
    }
    Ok(ids.len())
}

fn allumer_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let pris = choisis(s);
    let (Some(h), Some(tete)) = (s.cards.host, pris.first()) else { return Err(impossible("no card selected")) };
    let l: Vec<&&Plugin> = pris.iter().filter(|p| p.visage_gain().is_none()).collect();
    if l.is_empty() {
        return Err(sans_interrupteur(tete.id));
    }
    let oui = !l.iter().any(|p| p.is_enabled);
    let ids: Vec<Id> = l.iter().map(|p| p.id).collect();
    commuter(s, h, &ids, oui)?;
    done(json!({"enabled": oui, "count": s.cards.ids.len()}))
}

/// Juste après cette carte, dans sa série ; hors du bac si elle est dans un bac.
fn apres(c: &[Plugin], id: Id) -> Endroit {
    let id = chaines::bac_de(c, id).map_or(id, |b| b.id);
    chaines::situer(c, id).map(|(s, rang)| (s, rang + 1))
}

fn poser_des_cartes(s: &mut Session, h: Hote, ou: Endroit, l: Vec<Plugin>) -> Answer {
    let ids: Vec<Id> = l.iter().map(|p| p.id).collect();
    let neuf = chaines::changer(&s.project.doc, h, &mut neuf_id, |c, _| chaines::poser(c, ou, l.clone()));
    faire(s, neuf)?;
    choisir(s, h, ids.iter().copied().collect());
    done(json!({"host": nom(h), "plugins": textes(&ids), "count": ids.len()}))
}

fn dupliquer_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    let rien = || impossible("no card selected");
    let h = s.cards.host.ok_or_else(rien)?;
    if etages::chaine(&s.project.doc, h).is_some() {
        de_la_place(s, h, s.cards.ids.len())?;
    }
    let pris = choisis(s);
    let ou = apres(la_chaine(s, h)?, pris.last().ok_or_else(rien)?.id);
    let l = pris.iter().map(|p| chaines::copie(p, &mut neuf_id)).collect();
    let Ok(Step::Done(mut v)) = poser_des_cartes(s, h, ou, l) else { return Err(rien()) };
    v.as_object_mut().map(|o| o.remove("host"));
    done(v)
}

fn copier_la_selection(s: &mut Session, _: &R, _: &Params) -> Answer {
    match garder(s) {
        0 => Err(impossible("no card selected")),
        n => done(json!({"clipboard": n})),
    }
}

/// ⌘C sur les cartes, avec leurs réglages du moment. Rend combien ; aucune : ce qui était copié le reste.
pub fn garder(s: &mut Session) -> usize {
    s.capture();
    let copies: Vec<Plugin> = choisis(s).iter().map(|p| chaines::copie(p, &mut neuf_id)).collect();
    let n = copies.len();
    if n > 0 {
        (s.cards.copied, s.cards.origin, s.sends.last) = (copies, Some(s.tab()), false);
    }
    n
}

pub fn coller(s: &mut Session, _: &R, p: &Params) -> Answer {
    let dit = if p.0.contains_key("host") { Some(hote(s, identifiant(p, "host")?)) } else { s.cards.host };
    let h = dit.ok_or_else(|| mal_dit("no host: name 'host'"))?;
    la_chaine(s, h)?;
    if s.cards.copied.is_empty() {
        return Err(impossible("plugin clipboard empty"));
    }
    de_la_place(s, h, s.cards.copied.len())?;
    let ailleurs = s.cards.origin != Some(s.tab());
    let l = s.cards.copied.iter().map(|p| {
        let mut p = chaines::copie(p, &mut neuf_id);
        if ailleurs {
            p.sidechain = None; // sa clé nomme un objet d'un autre projet
        }
        p
    });
    let l = l.collect();
    let dernier = if s.cards.host == Some(h) { choisis(s).last().map(|p| p.id) } else { None };
    let ou = dernier.and_then(|id| apres(la_chaine(s, h).ok()?, id));
    poser_des_cartes(s, h, ou, l)
}
