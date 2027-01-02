//! Les FX links (`edition/liens.rs`). Noms, textes et réponses sont ceux de l'app Swift (`Commands+FXLink.swift`).

use crate::chaines::{dire, la_chaine};
use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::etages::{hote, nom};
use crate::largeurs::avec_les_mesures;
use crate::objets::{identifiants, impossible};
use crate::places::textes;
use crate::plugins::{choisir, installer, nouveau};
use crate::projet::id as neuf_id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::divergences::{self, Divergence, Reference};
use objekat_edition::etages::{Chaine, Hote, Serie};
use objekat_edition::liens::{self, Nom};
use objekat_edition::{canaux, chaines, etages};
use objekat_modele::objet::{Lien, Plugin, Rack};
use objekat_modele::{Document, Id};
use serde_json::{Value, json};
use std::collections::HashSet;

type R = Registry<Session>;
/// Combien de couleurs pour les plugins et les bacs.
const COULEURS: i64 = 16;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    const LIEN: Param = p("link", "uuid", true, "The link.");
    const DEFINITION: Param = p("plugin", "uuid", true, "The definition plugin.");
    const HOTE: Param = p("host", "uuid", true, "The host.");
    const BLOC: Param = p("block", "uuid", false, "The host's block.");
    const OU_LIEN: Param = p("link", "uuid", false, "Or the bin it belongs to.");
    vec![
        Command {
            name: "fxlink.list",
            summary: "Every FX link of the project: definition, output section and members.",
            params: &[],
            undo: Undo::None,
            run: lister,
        },
        Command {
            name: "fxlink.get",
            summary: "One FX link: definition, output section and members.",
            params: const { &[LIEN] },
            undo: Undo::None,
            run: |s, _, p| repondre(s, le_lien(s, p)?),
        },
        Command {
            name: "fxlink.create",
            summary: "Creates an FX link. With `host` + `plugins`: those plugins of one host's chain become the bin's definition and the host's own instances its block. With `objects`: the first of them (timeline order) that has plugins gives the definition (the first run of plain plugins of its chain) and the others receive a block of it at the end of their chain.",
            params: const {
                &[
                    p("host", "uuid", false, "Carrying object or stem."),
                    p("plugins", "array<uuid>", false, "Plain plugins of that chain, in ONE series."),
                    p("objects", "array<uuid>", false, "Alternative to host+plugins: several timeline objects."),
                    p(
                        "name",
                        "string",
                        false,
                        "Name, kept as typed and never followed again (default: the host's name, made unique, which follows its renaming).",
                    ),
                ]
            },
            undo: Undo::Handled,
            run: creer,
        },
        Command {
            name: "fxlink.delete",
            summary: "Dissolves an FX link: every member keeps its plugins, inline and independent (the bin's volume/pan/mute are not carried over; a bypass is).",
            params: const { &[LIEN] },
            undo: Undo::Handled,
            run: |s, _, p| supprimer(s, p, false),
        },
        Command {
            name: "fxlink.remove_everywhere",
            summary: "Removes an FX link from every member: each block goes WITH its plugins, and the link is gone (the ✕ menu's « Remove everywhere », without its confirmation).",
            params: const { &[LIEN] },
            undo: Undo::Handled,
            run: |s, _, p| supprimer(s, p, true),
        },
        Command {
            name: "fxlink.rename",
            summary: "Renames an FX link (by hand: it stops following its object's name).",
            params: const { &[LIEN, p("name", "string", true, "New name.")] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (lien, nom) = (le_lien(s, p)?, p.str("name")?.to_owned());
                changer(s, lien, |d| liens::nommer(d, lien, &nom))
            },
        },
        Command {
            name: "fxlink.set_color",
            summary: "Sets the colour of an FX link (an index into the plugin palette).",
            params: const { &[LIEN, p("color_index", "int", true, "Palette index.")] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (lien, k) = (le_lien(s, p)?, p.int("color_index")?);
                if !(0..COULEURS).contains(&k) {
                    return Err(Error::new(Code::BadParams, "color_index out of range"));
                }
                changer(s, lien, |d| liens::regler(d, lien, |l| l.color_index = k))
            },
        },
        Command {
            name: "fxlink.add_plugin",
            summary: "Adds a plugin to the bin's definition: every attached member gets an instance. Either from the catalogue (identifier/name/format, like plugin.add) or as a COPY of a plugin of some host (`from_host` + `from_plugin`, its live state included; the source is left as it is). Answers the DEFINITION id.",
            params: const {
                &[
                    LIEN,
                    p("identifier", "string", false, "Exact catalogue identifier."),
                    p("name", "string", false, "Failing an identifier: a name."),
                    p("format", "string", false, "Format to settle ties."),
                    p("from_host", "uuid", false, "Host of the plugin to copy."),
                    p("from_plugin", "uuid", false, "The plugin to copy."),
                    p("index", "int", false, "Place in the definition (default: end)."),
                ]
            },
            undo: Undo::Handled,
            run: ajouter,
        },
        Command {
            name: "fxlink.remove_plugin",
            summary: "Removes a plugin (by DEFINITION id) from the bin: every member loses it.",
            params: const { &[LIEN, DEFINITION] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (lien, d) = (le_lien(s, p)?, identifiant(p, "plugin")?);
                let mut defs = HashSet::from([d]);
                defs.extend(avec_les_mesures(s, |m| canaux::emportes_de_la_definition(&s.project.doc, lien, &defs, m)));
                let neuf = liens::retirer(&s.project.doc, lien, &defs, &mut neuf_id);
                let neuf = neuf.ok_or_else(|| inconnu("unknown definition plugin".into()))?;
                changer(s, lien, |_| neuf)
            },
        },
        Command {
            name: "fxlink.move_plugin",
            summary: "Reorders the bin's definition: every member follows.",
            params: const { &[LIEN, DEFINITION, p("index", "int", true, "Its place once taken out of the list.")] },
            undo: Undo::Handled,
            run: deplacer,
        },
        Command {
            name: "fxlink.set_plugin_enabled",
            summary: "Enables or bypasses ONE plugin of the bin (by definition id), for every member.",
            params: const { &[LIEN, DEFINITION, p("enabled", "bool", true, "On or off.")] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (lien, d) = (le_lien(s, p)?, identifiant(p, "plugin")?);
                let l = liens::lien(&s.project.doc, lien).map(|l| chaines::feuilles(&l.plugins)).unwrap_or_default();
                let la = l.iter().find(|p| p.id == d).ok_or_else(|| inconnu("unknown definition plugin".into()))?;
                if la.visage_gain().is_some() {
                    return Err(crate::chaines::sans_interrupteur(d));
                }
                let oui = p.bool("enabled")?;
                changer(s, lien, |doc| {
                    liens::changer_la_definition(doc, lien, &mut neuf_id, |c, _| chaines::allumer(c, &HashSet::from([d]), oui))
                })
            },
        },
        Command {
            name: "fxlink.set_enabled",
            summary: "The bin's COMMON on/off: off bypasses every attached member's block.",
            params: const { &[LIEN, p("enabled", "bool", true, "On or off.")] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (lien, oui) = (le_lien(s, p)?, p.bool("enabled")?);
                changer(s, lien, |d| liens::regler(d, lien, |l| l.is_enabled = oui))
            },
        },
        Command {
            name: "fxlink.attach",
            summary: "Gives a host (object or bus) a block of the bin, at the end of its chain (or at `index`). A host holding a DETACHED block of it gets it reattached.",
            params: const {
                &[
                    LIEN,
                    p("host", "uuid", true, "Receiving object or stem."),
                    p("index", "int", false, "Place in the host's chain (default: end)."),
                ]
            },
            undo: Undo::Handled,
            run: attacher,
        },
        Command {
            name: "fxlink.detach",
            summary: "Takes a host's block out of the bin, in place: the host keeps an INDEPENDENT copy of the chain as it is now, with its own output section.",
            params: const { &[HOTE, BLOC, OU_LIEN] },
            undo: Undo::Handled,
            run: |s, _, p| sur_un_bac(s, p, "that block is already detached", liens::detacher),
        },
        Command {
            name: "fxlink.reattach",
            summary: "Puts a detached block back on its bin: the host realigns on the definition (order, membership, output) and adopts the group's settings.",
            params: const { &[HOTE, BLOC, OU_LIEN] },
            undo: Undo::Handled,
            run: |s, _, p| sur_un_bac(s, p, "that block is not detached", |d, h, b| liens::rattacher(d, h, b, &mut neuf_id)),
        },
        Command {
            name: "fxlink.release",
            summary: "The host leaves the bin for good and KEEPS its plugins, inline and independent.",
            params: const { &[HOTE, BLOC, OU_LIEN] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (h, b) = le_bac(s, p)?;
                let neuf = liens::relacher(&s.project.doc, h, b, &mut neuf_id);
                faire(s, neuf)?;
                sa_chaine(s, h)
            },
        },
        Command {
            name: "fxlink.remove_block",
            summary: "The host drops the block AND its instances (the bin and the other members stay).",
            params: const { &[HOTE, BLOC, OU_LIEN] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (h, b) = le_bac(s, p)?;
                let neuf = liens::oter_le_bac(&s.project.doc, h, b, &mut neuf_id);
                faire(s, neuf)?;
                done(json!({"host": nom(h)}))
            },
        },
        Command {
            name: "fxlink.move_block",
            summary: "Moves a host's block within its chain (root series): `index` is its place counted BEFORE the move, like the synoptic's drop position.",
            params: const { &[HOTE, BLOC, OU_LIEN, p("index", "int", true, "Target place in the root chain.")] },
            undo: Undo::Handled,
            run: |s, _, p| {
                let (h, b) = le_bac(s, p)?;
                let rang = p.int("index")?.max(0) as usize;
                let neuf = chaines::deplacer(&s.project.doc, h, b, (Serie::Racine, rang), &mut neuf_id);
                faire(s, neuf)?;
                sa_chaine(s, h)
            },
        },
        Command {
            name: "fxlink.set_local_output",
            summary: "The common on/off of a DETACHED block (its own copy of the bin's rules). A bin has no output section since format 25: `gain_db` / `pan` / `muted` are refused (a level on a bin is a gain stage among its plugins, `plugin.add_gain_stage`).",
            params: const { &[HOTE, BLOC, OU_LIEN, p("enabled", "bool", true, "Common on/off of the copy.")] },
            undo: Undo::Handled,
            run: |s, _, p| {
                if ["gain_db", "pan", "muted"].iter().any(|k| p.0.contains_key(*k)) {
                    let m = "a bin has no output section since format 25: use a gain stage";
                    return Err(Error::new(Code::BadParams, m));
                }
                let oui = p.bool("enabled")?;
                let non = "only a detached block has an on/off of its own";
                sur_un_bac(s, p, non, |d, h, b| liens::allumer_le_detache(d, h, b, oui))
            },
        },
        Command {
            name: "synoptic.cards",
            summary: "How the signal view draws each plugin card of a host, in reading order: own on/off, whether it sits in an FX link's block, and whether it is drawn greyed (its bin is off).",
            params: const { &[p("host", "uuid", true, "The object or bus.")] },
            undo: Undo::None,
            run: cartes,
        },
        Command {
            name: "fxlink.sync",
            summary: "Repairs a bin whose members have drifted apart (a session saved before the engine kept linked instances in agreement at rest, chunk included): the state of this instance stands, and is laid on the other members of its group whatever the engine believed it had already synchronised. `pushed` lists the instances overwritten (empty if they already agreed). Not undoable, like any change of a plugin's state made outside the model; the project is marked modified.",
            params: const { &[p("plugin", "uuid", true, "The instance whose state is to prevail.")] },
            undo: Undo::None,
            run: |s, _, p| {
                let id = identifiant(p, "plugin")?;
                let poses = s.spread(id);
                done(json!({"plugin": id.to_string(), "pushed": textes(&poses)}))
            },
        },
        Command {
            name: "fxlink.divergences",
            summary: "The FX link bins whose ATTACHED members do not decode to one state, read off the LIVE instances (F4). States are compared on what the plugin plays — Pro-Q 4's 576 floats, PHA-979's records, an Audio Unit's \"data\" parameters — never on raw chunks (instance names make sound members differ); a plugin none of these reads is not compared. One entry per definition plugin with members off the definition: each member says whether it `matches_definition` and its `state_class` (0 = the state most members share). What the FILE held at the last load is in `project.load_status`'s `last_load.fx_link_divergences`.",
            params: const {
                &[p(
                    "live",
                    "bool",
                    false,
                    "false = read the model's stored states instead of the live instances (default true).",
                )]
            },
            undo: Undo::None,
            run: |s, _, p| {
                if p.opt_bool("live")?.unwrap_or(true) {
                    s.capture();
                }
                let l = divergences::chercher(&s.project.doc, &|o| s.words.nom_montre(o, s.project.doc.record_inputs.as_ref()));
                done(json!({"count": l.len(), "divergences": l.iter().map(dire_une_divergence).collect::<Vec<_>>()}))
            },
        },
        Command {
            name: "fxlink.repair_divergences",
            summary: "Repairs the bins `fxlink.divergences` reports (all of them, or one `link`): every member that differs receives the reference state on its live instance and in the model. `reference` \"definition\" (default) lays the definition's state; \"majority\" lays the state most attached members share, and the definition takes it too when it was outside it. ONE undo step (`edit.undo` gives the members their former states back); nothing at all — no undo point — when everything already agrees. Never done by a load on its own: the alert asks a hand, a script calls this.",
            params: const {
                &[
                    p("reference", "string", false, "\"definition\" (default) or \"majority\"."),
                    p("link", "uuid", false, "Only this bin."),
                ]
            },
            undo: Undo::Handled,
            run: reparer,
        },
        Command {
            name: "plugin.link_overlay",
            summary: "What the timeline's link overlay (halo + star) would show while this plugin's editor is open: the source object, the objects joined to it and the colour (palette index) of the link — the BIN's for a plugin in an FX link's block, the plugin's own (and the object alone) for any other plugin.",
            params: const { &[p("plugin", "uuid", true, "Any plugin instance of an object.")] },
            undo: Undo::None,
            run: halo,
        },
        Command {
            name: "debug.fxlink_create_empty",
            summary: "DEBUG. The door of the plugin browser's \"New FX link\": a bin with NO plugin, its block laid on `host` at `index` of the main chain (end by default), or inside `block` (an FX link's block — refused: a bin does not hold a bin). ONE undo point. Answers the link (as `fxlink.get`). Not a product command: it exists so a scenario can drive the exact function the hand calls.",
            params: const {
                &[
                    p("host", "uuid", true, "Carrying object or stem."),
                    p("index", "int", false, "Place in the main chain (default: end)."),
                    p("block", "uuid", false, "An FX link block of the host: aim INSIDE it (refused)."),
                ]
            },
            undo: Undo::Handled,
            run: creer_vide,
        },
    ]
}

fn inconnu(message: String) -> Error {
    Error::new(Code::NotFound, message)
}

fn faire(s: &mut Session, neuf: Option<Document>) -> Result<(), Error> {
    neuf.map_or(Ok(()), |n| s.project.faire(|_| Ok::<_, Error>(n)))
}

fn le_lien(s: &Session, p: &Params) -> Result<Id, Error> {
    let id = identifiant(p, "link")?;
    liens::lien(&s.project.doc, id).map(|l| l.id).ok_or_else(|| inconnu(format!("unknown FX link: {id}")))
}

/// Le bac de cet hôte, nommé par `block` ou par son lien.
fn le_bac(s: &Session, p: &Params) -> Result<(Hote, Id), Error> {
    let h = hote(s, identifiant(p, "host")?);
    let c = la_chaine(s, h)?;
    if let Some(id) = opt_identifiant(p, "block")? {
        let la = chaines::bac(c, id).ok_or_else(|| inconnu(format!("unknown block: {id}")))?;
        return Ok((h, la.id));
    }
    let lien = identifiant(p, "link")?;
    let mut la = None;
    Plugin::parcourir(c, &mut |p| la = la.or(p.fx_block.as_ref().filter(|b| b.link_id == lien).map(|_| p.id)));
    la.map(|b| (h, b)).ok_or_else(|| inconnu(format!("host {} holds no block of link {lien}", nom(h))))
}

/// Fait ce geste, et rend le lien tel qu'il est devenu.
fn changer(s: &mut Session, lien: Id, f: impl FnOnce(&Document) -> Document) -> Answer {
    let neuf = f(&s.project.doc);
    faire(s, Some(neuf))?;
    repondre(s, lien)
}

fn sur_un_bac(s: &mut Session, p: &Params, non: &str, f: impl FnOnce(&Document, Hote, Id) -> Option<Document>) -> Answer {
    let (h, b) = le_bac(s, p)?;
    let neuf = f(&s.project.doc, h, b).ok_or_else(|| impossible(non))?;
    faire(s, Some(neuf))?;
    done(json!({"block": b.to_string()}))
}

fn sa_chaine(s: &Session, h: Hote) -> Answer {
    done(json!({"host": nom(h), "plugins": dire(s, la_chaine(s, h)?.iter())}))
}

// Dire un lien

fn les_voies(o: &mut Value, r: Option<&Rack>, un: fn(&Plugin) -> Value) {
    let Some(r) = r else { return };
    let (mut gains, mut muets) = (r.wet_db.clone().unwrap_or_default(), r.voice_mutes.clone().unwrap_or_default());
    gains.resize(r.voices.len(), 0.0);
    muets.resize(r.voices.len(), false);
    o["is_rack"] = true.into();
    o["voices"] = r.voices.iter().map(|v| v.iter().map(un).collect::<Vec<_>>()).collect::<Vec<_>>().into();
    (o["wet_db"], o["voice_mutes"]) = (gains.into(), muets.into());
}

fn dire_la_definition(d: &Plugin) -> Value {
    let mut o = json!({"id": d.id.to_string(), "name": d.name, "manufacturer": d.manufacturer, "identifier": d.identifier,
        "format": d.format_name, "enabled": d.is_enabled, "channel_pick": d.channel_pick.as_ref().map(|c| c.mode.mot())});
    les_voies(&mut o, d.rack.as_deref(), dire_la_definition);
    o
}

fn dire_l_instance(p: &Plugin) -> Value {
    let mut o = json!({"id": p.id.to_string(), "name": p.name, "enabled": p.is_enabled,
        "definition": p.link_group_id.or(p.detached_link_group_id).map(|d| d.to_string()),
        "channel_pick": p.channel_pick.as_ref().map(|c| c.mode.mot())});
    les_voies(&mut o, p.rack.as_deref(), dire_l_instance);
    o
}

fn dire_le_lien(doc: &Document, l: &Lien) -> Value {
    let membre = |m: &liens::Membre| {
        let mut o = json!({"host": m.hote.to_string(), "is_stem": m.stem, "block": m.entree.id.to_string(),
            "detached": m.bac.is_detached, "instances": m.bac.plugins.iter().map(dire_l_instance).collect::<Vec<_>>()});
        if let Some(sien) = m.bac.local.as_ref().filter(|_| m.bac.is_detached) {
            o["local"] = json!({"enabled": sien.is_enabled});
        }
        o
    };
    json!({"id": l.id.to_string(), "name": l.name, "user_named": l.user_named,
        "name_source": l.name_source_id.map(|i| i.to_string()), "color_index": l.color_index, "enabled": l.is_enabled,
        "plugins": l.plugins.iter().map(dire_la_definition).collect::<Vec<_>>(),
        "members": liens::membres_de(doc, l.id).iter().map(membre).collect::<Vec<_>>()})
}

fn repondre(s: &Session, lien: Id) -> Answer {
    done(le_dire(s, lien))
}

fn le_dire(s: &Session, lien: Id) -> Value {
    liens::lien(&s.project.doc, lien).map_or(Value::Null, |l| dire_le_lien(&s.project.doc, l))
}

/// Un lien que plus rien ne porte n'est plus du projet : il n'attend qu'une annulation.
fn lister(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let portes: HashSet<Id> = liens::bacs(doc).iter().map(|m| m.bac.link_id).collect();
    let l: Vec<Value> = doc.fx_links.iter().filter(|l| portes.contains(&l.id)).map(|l| dire_le_lien(doc, l)).collect();
    done(json!({"count": l.len(), "links": l}))
}

// Les gestes

/// Un plugin d'envoi n'est jamais lié.
fn hors_envoi(h: Hote) -> Result<(), Error> {
    if h.envoi.is_some() {
        let m = "a plugin on a send is never linked: use plugin.copy";
        return Err(impossible(m).with(json!({"reason": "send_plugins_never_linked"})));
    }
    Ok(())
}

/// Le nom d'où part celui d'un FX link neuf.
fn nom_de(s: &Session, id: Id) -> Option<(Id, String)> {
    let doc = &s.project.doc;
    let objet = doc.trouver(id).map(|o| s.words.nom_montre(o, doc.record_inputs.as_ref()));
    objet.or_else(|| doc.stems.iter().find(|b| b.id == id).map(|b| b.name.clone())).map(|n| (id, n))
}

const SANS_NOM: &str = "FX link";

fn creer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let donne = p.opt_str("name")?;
    let doc = &s.project.doc;
    let fait = if p.0.contains_key("objects") {
        let mut l: Vec<_> = identifiants(p, "objects")?.iter().filter_map(|id| doc.trouver(*id)).collect();
        l.sort_by(|a, b| a.start_time.total_cmp(&b.start_time).then(a.lane.cmp(&b.lane)));
        let l: Vec<Id> = l.iter().map(|o| o.id).collect();
        let source = l.first().and_then(|id| nom_de(s, *id));
        liens::creer_de(doc, &l, &Nom { donne, source, sinon: SANS_NOM }, &mut neuf_id)
    } else {
        let h = hote(s, identifiant(p, "host")?);
        la_chaine(s, h)?;
        hors_envoi(h)?;
        let nom = Nom { donne, source: nom_de(s, h.id), sinon: SANS_NOM };
        liens::creer(doc, h, &identifiants(p, "plugins")?, &nom, &mut neuf_id)
    };
    let (neuf, lien) = fait.ok_or_else(|| {
        impossible("no FX link could be made of that (plugins must be plain, in one series, and not already in a bin)")
    })?;
    changer(s, lien, |_| neuf)
}

fn creer_vide(s: &mut Session, _: &R, p: &Params) -> Answer {
    let h = hote(s, identifiant(p, "host")?);
    la_chaine(s, h)?;
    let ou = match opt_identifiant(p, "block")? {
        Some(b) => (Serie::Bac(b), 0),
        None => (Serie::Racine, p.opt_int("index")?.map_or(usize::MAX, |i| i.max(0) as usize)),
    };
    let nom = Nom { donne: None, source: nom_de(s, h.id), sinon: SANS_NOM };
    let fait = liens::creer_vide(&s.project.doc, h, ou, &nom, &mut neuf_id);
    let (neuf, lien) = fait.ok_or_else(|| impossible("no empty FX link could be made there"))?;
    faire(s, Some(neuf))?;
    done(json!({"id": lien.to_string(), "name": liens::lien(&s.project.doc, lien).map(|l| l.name.as_str())}))
}

fn supprimer(s: &mut Session, p: &Params, avec: bool) -> Answer {
    let lien = le_lien(s, p)?;
    let neuf = liens::supprimer(&s.project.doc, lien, avec, &mut neuf_id);
    faire(s, Some(neuf))?;
    done(json!({(if avec { "removed" } else { "deleted" }): lien.to_string()}))
}

fn ajouter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let lien = le_lien(s, p)?;
    let rang = p.opt_int("index")?.map(|i| i.max(0) as usize);
    let (plugin, sorte) = if p.0.contains_key("from_plugin") {
        let (h, id) = (hote(s, identifiant(p, "from_host")?), identifiant(p, "from_plugin")?);
        (crate::chaines::le_sien(s, h, id)?.clone(), None)
    } else {
        let t = choisir(s, p)?;
        (nouveau(&t), Some(t))
    };
    let pas_la = || Error::new(Code::EngineError, "the engine could not instantiate that plugin");
    let fait = liens::ajouter(&s.project.doc, lien, (Serie::Racine, rang), &plugin, &mut neuf_id);
    let (neuf, d) = fait.ok_or_else(pas_la)?;
    // Un seul membre suffit à savoir s'il s'ouvre.
    let mut une = None;
    neuf.parcourir_les_plugins(&mut |p, _| une = une.or((p.link_group_id == Some(d)).then_some(p.id)));
    match (sorte, une) {
        (Some(t), Some(une)) => {
            installer(s, &t, une, neuf).map_err(|e| if e.code == Code::EngineError { pas_la() } else { e })?
        }
        _ => faire(s, Some(neuf))?,
    }
    done(json!({"link": le_dire(s, lien), "definition": d.to_string()}))
}

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (lien, d) = (le_lien(s, p)?, identifiant(p, "plugin")?);
    let c: &Chaine = &liens::lien(&s.project.doc, lien).expect("found just above").plugins;
    let Some((Serie::Racine, de)) = chaines::situer(c, d) else {
        return Err(inconnu("unknown definition plugin (or one inside a parallel block)".into()));
    };
    let dernier = c.iter().filter(|p| !p.est_un_repere()).count() - 1;
    let vers = (p.int("index")?.max(0) as usize).min(dernier);
    let rang = if vers > de { vers + 1 } else { vers };
    let neuf = liens::deplacer(&s.project.doc, lien, d, (Serie::Racine, rang), &mut neuf_id);
    faire(s, neuf)?;
    repondre(s, lien)
}

fn attacher(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (lien, h) = (le_lien(s, p)?, hote(s, identifiant(p, "host")?));
    la_chaine(s, h)?;
    hors_envoi(h)?;
    let ou = p.opt_int("index")?.map(|i| (Serie::Racine, i.max(0) as usize));
    let fait = liens::attacher(&s.project.doc, lien, h, ou, &mut neuf_id);
    let (neuf, bloc) = fait.ok_or_else(|| impossible("the host could not be attached to that link"))?;
    faire(s, Some(neuf))?;
    done(json!({"block": bloc.to_string(), "link": le_dire(s, lien)}))
}

// Divergences

pub fn dire_une_divergence(d: &Divergence) -> Value {
    let membre = |m: &divergences::Membre| {
        json!({"host": m.hote.to_string(), "host_name": m.nom, "block": m.bac.to_string(), "instance": m.instance.to_string(),
            "matches_definition": m.pareil, "state_class": m.classe})
    };
    json!({"link": d.lien.to_string(), "link_name": d.nom, "definition": d.definition.to_string(), "plugin_name": d.plugin,
        "definition_in_majority": d.en_majorite, "divergent_count": d.membres.iter().filter(|m| !m.pareil).count(),
        "members": d.membres.iter().map(membre).collect::<Vec<_>>()})
}

fn reparer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let mot = p.opt_str("reference")?.unwrap_or("definition");
    let reference = match mot {
        "definition" => Reference::Definition,
        "majority" => Reference::Majorite,
        _ => return Err(Error::new(Code::BadParams, "reference must be \"definition\" or \"majority\"")),
    };
    let seul = opt_identifiant(p, "link")?;
    let doc = &s.project.doc;
    let mut l = divergences::chercher(doc, &|o| s.words.nom(o));
    l.retain(|d| seul.is_none_or(|s| s == d.lien));
    let (neuf, instances, definitions) = divergences::reparer(doc, &l, reference);
    faire(s, Some(neuf))?;
    done(json!({"reference": mot, "bins": l.len(), "instances": textes(&instances), "definitions": textes(&definitions)}))
}

// À l'écran

fn cartes(s: &mut Session, _: &R, p: &Params) -> Answer {
    let h = hote(s, identifiant(p, "host")?);
    let c = la_chaine(s, h)?;
    let l = chaines::feuilles(c).into_iter().map(|p| {
        let bac = chaines::bac_de(c, p.id).and_then(|b| b.fx_block.as_ref());
        json!({"id": p.id.to_string(), "name": p.name, "enabled": p.is_enabled, "in_fx_block": bac.is_some(),
            "greyed": bac.is_some_and(|b| !liens::allume(&s.project.doc, b))})
    });
    done(json!({"host": nom(h), "cards": l.collect::<Vec<_>>()}))
}

fn halo(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, doc) = (identifiant(p, "plugin")?, &s.project.doc);
    let mut la: Option<(Hote, &Plugin)> = None;
    doc.parcourir(&mut |o| {
        let racines = [&o.plugins, o.instruments()].into_iter().chain(o.sends.iter().map(|e| &e.plugins));
        let siens = racines.flat_map(|c| chaines::feuilles(c));
        la = la.or(siens.into_iter().find(|p| p.id == id).map(|p| (Hote { id: o.id, envoi: None }, p)));
    });
    let (h, plugin) = la.ok_or_else(|| inconnu(format!("no object holds plugin {id}")))?;
    let bac = etages::chaine(doc, h).and_then(|c| chaines::bac_de(c, id)).and_then(|b| b.fx_block.as_ref());
    let (mut membres, mut couleur) = (vec![h.id], plugin.color_index.unwrap_or(0));
    if let Some(b) = bac {
        couleur = liens::lien(doc, b.link_id).map_or(couleur, |l| l.color_index);
        for m in liens::membres_de(doc, b.link_id).iter().filter(|m| !b.is_detached && !m.bac.is_detached) {
            if !membres.contains(&m.hote) {
                membres.push(m.hote);
            }
        }
    }
    done(json!({"plugin": id.to_string(), "source": h.id.to_string(), "members": textes(&membres), "color_index": couleur,
        "fx_link": bac.map(|b| b.link_id.to_string())}))
}
