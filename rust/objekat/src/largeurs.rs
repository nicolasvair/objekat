//! Mono ou stéréo : la largeur d'un plugin, ce qu'un câble laisse passer, et la clé qu'un plugin écoute. Noms, textes et réponses sont ceux de
//! l'app Swift (`Commands+Plugins.swift`).

use crate::chaines::{la_chaine, le_sien};
use crate::commands::{Answer, done, identifiant, opt_identifiant};
use crate::etages::hote;
use crate::mesures::{ce_qui_joue, sa_chaine};
use crate::objets::impossible;
use crate::projet::id as neuf_id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::canaux::{self, Cable, Choix, Ecrit, Faute, Mesures};
use objekat_edition::etages::{self, Hote, Serie};
use objekat_edition::routes::{self, Monde, Route, Sorte};
use objekat_modele::internes;
use objekat_modele::objet::{Cle, Plugin, Somme};
use objekat_modele::{Document, Id};
use objekat_son::effets::{Effet, Sorte as Quoi};
use objekat_son::instance::Largeur;
use objekat_son::plugins::Refus;
use serde_json::{Value, json};
use std::path::Path;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "plugin.channel_layouts",
            summary: "The width of a plugin's MAIN bus, and which of the three variants it can take: `mono` (1 in, 1 out), `mono_stereo` (1 in, 2 out), `stereo` (2 in, 2 out). `external` false (a built-in or in-house plugin) or `loaded` false (the instance is still loading — wait and ask again) means no variants. `current` is the variant now in force (null for a bus outside the three, a surround plugin). Each variant carries `supported`; `exact` false means that answer is best-effort (a VST3 once the playback context is allocated): a refusal met when applying is remembered and shows as `supported: false` afterwards. `linked` is how many OTHER instances change together with this one (an FX link's mirrors): a variant is `supported` only if EVERY member takes it. `playing` is the transport's state (the change is applied during playback, with a brief cut); `recording` true = the change would be refused now (a recording is never stopped). Reads only. Instruments (a MIDI object's virtual instrument) are not supported: only leaf plugins of a chain.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the plugin."),
                    p("plugin", "uuid", true, "Leaf plugin of the chain."),
                ]
            },
            undo: Undo::None,
            run: largeurs,
        },
        Command {
            name: "plugin.set_channel_layout",
            summary: "Puts a plugin's main bus in a variant: `mono` (1 in, 1 out), `mono_stereo` (1 in, 2 out) or `stereo` (2 in, 2 out). The plugin's state is kept, its sidechain wires are laid again, and the new width is saved with the plugin (its state carries it) and undone with it. Applies to EVERY active member of the plugin's link group, or to none (`instances` says how many changed). One undo step. `bad_params`: unknown variant, a built-in plugin, or a variant the plugin does not accept (`details.reason`: `not_external`, `bad_variant`, `unsupported`, `refused`). `invalid_state`: a RECORDING is running (it is never stopped, `details.reason` `recording`) or the instance is still loading (`not_loaded`). While the transport PLAYS the change is applied at once with a brief audio cut (the transport stops, the bus changes, playback resumes at the same position). Already in that variant: `changed` false, no undo step. Answers `{ok, changed, instances, variant, inputs, outputs}`.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the plugin."),
                    p("plugin", "uuid", true, "Leaf plugin of the chain."),
                    p("variant", "string", true, "mono | mono_stereo | stereo."),
                ]
            },
            undo: Undo::Handled,
            run: elargir,
        },
        Command {
            name: "plugin.set_mono_fold",
            summary: "What a STEREO signal is folded into for a plugin with ONE main input: `left` (the left channel only), `right`, or `sum` = (L + R) / 2 (the default of a plugin inserted since format 28). Whichever is chosen, the plugin's output replaces the pair (a 1 → 1 plugin's mono result goes to both sides, the channel not taken is cut). A plugin saved before format 28 has no choice (`mono_fold_chosen` false in `plugin.channel_layouts`) and plays `sum`. Saved with the plugin, carried by copies, undone. ALIAS of `chain.set_cable` since format 31: for a loaded one-input plugin of an object or a bus, fed by a cable that is still stereo, the choice is written as a PICK on the cable that enters it (the plugin's own key is cleared; an FX link's bin is carried). Anywhere else (a send's mini-chain, a plugin not loaded, a cable already mono) it writes the plugin's own record as before, to its whole link group and the FX link's definition, with no audible effect while the plugin is not mono-in or the signal is mono. One undo step; none when nothing changes. Answers `{ok, changed, instances, fold}`.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the plugin."),
                    p("plugin", "uuid", true, "Leaf plugin of the chain."),
                    p("fold", "string", true, "left | right | sum."),
                ]
            },
            undo: Undo::Handled,
            run: replier,
        },
        Command {
            name: "chain.cables",
            summary: "The CABLES of a host's chain (an object or a stem / the Main; a send's mini-chain has none and answers an empty list): every cable point of every series, in series order — the root first, then each branch and each FX bin as met. A cable point `index` i is the wire that ENTERS the card of visible index i of its series (the last index is the tail). Each carries `series` (`root`, `voice-<block id>-<n>` or `block-<block id>`), `index`, `width_in` (the channels arriving there, before the choice written there), `choice` (`stereo` | `left` | `right` | `sum` — the pick of that cable, else the inherited fold of the one-input plugin it enters, else stereo), `explicit` (a choice is WRITTEN: a pick, the file's channel mode or the plugin's own key), `offered` (what a hand may choose; empty on a mono cable, left / right / sum into a one-input plugin), `pick` (the pick's id or null), `file_level` (the head of a stereo clip: the choice is the file's own channel mode), `inert` (a pick on a cable already mono: kept, no effect), `entering` (the plugin id or null) and `into_one_input`. `engine_mode` appears when the engine holds the pick (`left` | `right` | `sum`). Reads only.",
            params: const { &[p("host", "uuid", true, "Object, stem or the Main.")] },
            undo: Undo::None,
            run: cables,
        },
        Command {
            name: "chain.set_cable",
            summary: "Writes a channel CHOICE on one cable of a host's chain (session format 31): `stereo` takes the cable's pick away, `left` / `right` / `sum` put one there (a pick already there keeps its id). `series` names the series (`root` by default; see `chain.cables`), `index` the cable point. A cable that enters a ONE-input plugin hands that plugin's own fold over to the pick; the head cable of a stereo audio clip is the file's own channel mode (`channelMode`, never a pick); a cable inside an ATTACHED FX bin is the bin's (every member follows). One undo step, none when nothing changes. `bad_params`: unknown choice, series or index, or a choice the cable does not offer (`details.reason` `bad_choice`, `no_such_series`, `out_of_range`, `not_offered`: stereo into a one-input plugin). `invalid_state`: a mono cable has nothing to choose (`mono_cable`), a send's mini-chain takes no choice (`send_chain`). Answers `{ok, changed, instances, choice}`.",
            params: const {
                &[
                    p("host", "uuid", true, "Object, stem or the Main."),
                    p("series", "string", false, "`root` (default), `voice-<block id>-<n>` or `block-<block id>`."),
                    p("index", "int", true, "The cable point: the wire entering the card of visible index i."),
                    p("choice", "string", true, "stereo | left | right | sum."),
                ]
            },
            undo: Undo::Handled,
            run: choisir,
        },
        Command {
            name: "plugin.sidechain_sources",
            summary: "The sources a plugin's sidechain input can be keyed by (the audio bridge): `can_sidechain` says whether the LIVE instance has a sidechain input at all (an AU still loading says false — wait and ask again); `current` is the source now keyed (or null); `sources` lists what is allowed (`{id, kind, name}`, kind object / group / stem), `refused` what is not, with the reason (`ancestorSource`, `selfSource`, `cycle`, `auxSource`…). The Main is never a source and is not listed. Reads only. Instruments (a MIDI object's virtual instrument) are not supported yet: only leaf plugins of a chain.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the plugin."),
                    p("plugin", "uuid", true, "Leaf plugin of the chain (instruments: not yet)."),
                ]
            },
            undo: Undo::None,
            run: sources,
        },
        Command {
            name: "plugin.set_sidechain",
            summary: "Keys a plugin's sidechain input by an object or a stem (tapped after its fader and its window — what is heard of it), or clears it (`source` null or absent). Refused (`bad_params`, the reason in `details.reason`) when the rules say no: the source contains the host (`ancestorSource`), is the host (`selfSource`), would close a loop (`cycle`), is an aux or the Main, or does not exist. `invalid_state`: the live plugin has no sidechain input (or is still loading). One undo step; undoing it does not rebuild the object. Answers `{ok, active, reason}`.",
            params: const {
                &[
                    p("host", "uuid", true, "Object or stem carrying the plugin."),
                    p("plugin", "uuid", true, "Leaf plugin of the chain, or an instrument of the host."),
                    p("source", "uuid", false, "The keying object or stem; null clears."),
                ]
            },
            undo: Undo::Handled,
            run: poser_la_cle,
        },
        Command {
            name: "debug.plugin_buses",
            summary: "DEBUG. Sidechain probe: what a live instance really exposes. The engine's view (`can_sidechain`, `te_input_channels` / `te_output_channels` as the graph builder reads them, `sidechain_source`, `wires`) and, for an AU/VST3, every bus as JUCE negotiated it (`input_buses` / `output_buses`: name, channels, enabled, enabled_by_default, main, layout; `total_input_channels`). A plugin whose sidechain is usable shows a second input bus ENABLED with channels > 0. `loaded` false = an external instance still loading — ask again. Reads only.",
            params: const { &[p("plugin", "uuid", true, "Target plugin (leaf, instrument or bus-chain plugin).")] },
            undo: Undo::None,
            run: bus,
        },
    ]
}

const VARIANTES: [(&str, Largeur); 3] = [("mono", (1, 1)), ("mono_stereo", (1, 2)), ("stereo", (2, 2))];

fn inconnu(message: String) -> Error {
    Error::new(Code::NotFound, message)
}

fn refus(code: Code, message: String, raison: &str) -> Error {
    Error::new(code, message).with(json!({"reason": raison}))
}

/// Ce que le document ne dit pas de ses largeurs.
pub fn avec_les_mesures<T>(s: &Session, f: impl FnOnce(&Mesures) -> T) -> T {
    let fichier = |chemin: &str| objekat_son::fichiers::fiche(Path::new(chemin)).ok().map(|f| f.canaux);
    f(&Mesures { plugin: &|id| s.plugins.largeur(id), fichier: &fichier })
}

/// Lui, et les autres instances de son FX link.
fn lies(doc: &Document, p: &Plugin) -> Vec<Id> {
    let (moi, lien) = (p.id, p.link_group_id);
    let mut out = vec![moi];
    doc.parcourir_les_plugins(&mut |p, _| out.extend((lien.is_some() && p.link_group_id == lien && p.id != moi).then_some(p.id)));
    out
}

// La largeur d'un plugin

fn largeurs(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id_hote, id) = (identifiant(p, "host")?, identifiant(p, "plugin")?);
    let h = hote(s, id_hote);
    let plugin = le_sien(s, h, id)?.clone();
    let externe = internes::de(&plugin).is_none();
    if externe && s.plugins.absent(id).is_some() {
        return Err(impossible(&format!("plugin {id} has no engine instance yet")));
    }
    let largeur = s.plugins.largeur(id);
    let du_cable = la_chaine(s, h).ok().and_then(|c| canaux::choix_devant(c, id));
    let mut out = json!({"host": id_hote.to_string(), "plugin": id.to_string(), "playing": s.ecoute.joue, "recording": false,
        "external": externe, "loaded": !externe || largeur.is_some(), "variants": [], "linked": 0,
        "mono_fold": du_cable.or(plugin.mono_fold).unwrap_or(Somme::Somme).mot(),
        "mono_fold_chosen": du_cable.or(plugin.mono_fold).is_some(), "mono_fold_from_cable": du_cable.is_some(),
        "fold_in": null, "fold_out": null});
    let Some((entrees, sorties)) = largeur else { return done(out) };
    if entrees == 1 {
        let plan = ce_qui_joue(s);
        let joue = plan.noeuds.iter().find_map(|n| trouver(&n.effets, id));
        if let Some(Quoi::Plugin(b)) = joue.map(|(e, _)| &e.sorte) {
            let pli = json!({"active": true, "mode": cote(b.repli)});
            out["fold_in"] = if joue.is_some_and(|(_, choisi)| choisi) { Value::Null } else { pli.clone() };
            out["fold_out"] = if sorties <= 1 { pli } else { Value::Null };
        }
    }
    let tous = lies(&s.project.doc, &plugin);
    let prets = tous.iter().all(|id| s.plugins.largeur(*id).is_some());
    let une = |s: &mut Session, (mot, l): (&str, Largeur)| {
        let prise = prets && tous.iter().all(|id| s.plugins.accepte(*id, l));
        json!({"id": mot, "inputs": l.0, "outputs": l.1, "supported": prise, "current": l == (entrees, sorties)})
    };
    out["variants"] = VARIANTES.map(|v| une(s, v)).to_vec().into();
    out["current"] = VARIANTES.iter().find(|(_, l)| *l == (entrees, sorties)).map(|v| v.0).into();
    (out["inputs"], out["outputs"]) = (entrees.into(), sorties.max(1).into());
    (out["format"], out["exact"]) = (plugin.format_name.as_str().into(), (plugin.format_name == "AudioUnit").into());
    out["linked"] = (tous.len() - 1).into();
    done(out)
}

/// Un plugin qui joue, et si un choix de canal le précède.
fn trouver(c: &[Effet], id: Id) -> Option<(&Effet, bool)> {
    let mut choisi = false;
    for e in c {
        match &e.sorte {
            Quoi::Canal(_) => choisi = true,
            Quoi::Repere(_) => {}
            Quoi::Parallele(voies) => {
                if let Some(la) = voies.iter().find_map(|v| trouver(v, id)) {
                    return Some(la);
                }
                choisi = false;
            }
            _ if e.id == Some(id) => return Some((e, choisi)),
            _ => choisi = false,
        }
    }
    None
}

/// Le canal qu'on garde, tel que le moteur le numérote.
pub fn cote(k: i32) -> &'static str {
    ["left", "left", "right", "sum"][k.clamp(0, 3) as usize]
}

fn elargir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "plugin")?;
    let plugin = le_sien(s, hote(s, identifiant(p, "host")?), id)?.clone();
    let mot = p.str("variant")?;
    let l = VARIANTES.iter().find(|v| v.0 == mot).map(|v| v.1);
    let l =
        l.ok_or_else(|| refus(Code::BadParams, format!("unknown variant '{mot}' (mono | mono_stereo | stereo)"), "bad_variant"))?;
    let non = |r: Refus| match r {
        Refus::PasExterne => {
            let m = format!("plugin {id} is a built-in plugin: it has no channel layout to choose");
            refus(Code::BadParams, m, "not_external")
        }
        Refus::PasOuvert => refus(Code::InvalidState, format!("plugin {id} is still loading"), "not_loaded"),
        Refus::PasSoutenue => refus(Code::BadParams, format!("plugin {id} does not accept '{mot}'"), "unsupported"),
        Refus::Refusee => refus(Code::BadParams, format!("plugin {id} does not accept '{mot}'"), "refused"),
    };
    if internes::de(&plugin).is_some() {
        return Err(non(Refus::PasExterne));
    }
    // Tous ceux qui lui sont liés, ou aucun.
    let tous = lies(&s.project.doc, &plugin);
    if tous.iter().any(|id| s.plugins.largeur(*id).is_none()) {
        return Err(non(Refus::PasOuvert));
    }
    if !tous.iter().all(|id| s.plugins.accepte(*id, l)) {
        return Err(non(Refus::PasSoutenue));
    }
    let avant: Vec<Largeur> = tous.iter().filter_map(|id| s.plugins.largeur(*id)).collect();
    let mut n = 0;
    for (i, autre) in tous.iter().enumerate() {
        match s.plugins.elargir(*autre, l) {
            Ok(change) => n += usize::from(change),
            Err(r) => {
                for (id, l) in tous.iter().zip(avant).take(i) {
                    let _ = s.plugins.elargir(*id, l);
                }
                return Err(non(r));
            }
        }
    }
    if n > 0 {
        let mut neuf = s.project.doc.clone();
        s.plugins.capturer_de(&mut neuf, Some(id));
        s.project.faire(|_| Ok::<_, Error>(neuf))?;
    }
    done(json!({"ok": true, "changed": n > 0, "instances": n, "variant": mot, "inputs": l.0, "outputs": l.1}))
}

// Les câbles

/// Garde ce qui vient d'être écrit ; rend combien de chaînes ont changé.
fn ecrire(s: &mut Session, e: Ecrit) -> Result<usize, Faute> {
    let Some((neuf, n)) = e? else { return Ok(0) };
    let _ = s.project.faire(|_| Ok::<_, Error>(neuf));
    Ok(n)
}

fn replier(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (h, id) = (hote(s, identifiant(p, "host")?), identifiant(p, "plugin")?);
    le_sien(s, h, id)?;
    let mot = p.str("fold")?;
    let Some(Choix::Un(vers)) = Choix::lire(mot) else {
        return Err(refus(Code::BadParams, format!("unknown fold '{mot}' (left | right | sum)"), "bad_fold"));
    };
    let e = avec_les_mesures(s, |m| canaux::replier(&s.project.doc, h, id, vers, m, &mut neuf_id));
    let n = ecrire(s, e).map_err(|f| refus(Code::BadParams, format!("plugin {id} takes no fold ({})", f.mot()), f.mot()))?;
    done(json!({"ok": true, "changed": n > 0, "instances": n, "fold": mot}))
}

fn nom_de_serie(s: Serie) -> String {
    match s {
        Serie::Racine => "root".into(),
        Serie::Voie(b, n) => format!("voice-{b}-{n}"),
        Serie::Bac(b) => format!("block-{b}"),
    }
}

fn serie(mot: &str) -> Option<Serie> {
    if let Some(b) = mot.strip_prefix("block-") {
        return Id::parse(b).map(Serie::Bac);
    }
    let Some(v) = mot.strip_prefix("voice-") else { return (mot == "root").then_some(Serie::Racine) };
    let (b, n) = v.rsplit_once('-')?;
    Some(Serie::Voie(Id::parse(b)?, n.parse().ok()?))
}

fn cables(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "host")?;
    let h = hote(s, id);
    let l = avec_les_mesures(s, |m| canaux::cables(&s.project.doc, h, m));
    let l = l.ok_or_else(|| inconnu(format!("unknown host: {id}")))?;
    let plan = l.iter().any(|c| c.repere.is_some()).then(|| ce_qui_joue(s));
    let joues = plan.as_ref().and_then(|p| sa_chaine(p, h.id)).unwrap_or_default();
    let un = |c: &Cable| {
        let mut v = json!({"series": nom_de_serie(c.serie), "index": c.rang, "width_in": c.largeur, "choice": c.choix.mot(),
            "explicit": c.explicite, "offered": c.offerts.iter().map(|c| c.mot()).collect::<Vec<_>>(),
            "pick": c.repere.map(|r| r.to_string()), "file_level": c.fichier, "inert": c.inerte,
            "entering": c.entrant.map(|e| e.to_string()), "into_one_input": c.une_entree});
        if let Some(k) = c.repere.and_then(|r| choix_joue(joues, r)) {
            v["engine_mode"] = cote(k).into();
        }
        v
    };
    done(json!({"host": id.to_string(), "cables": l.iter().map(un).collect::<Vec<_>>()}))
}

fn choix_joue(c: &[Effet], id: Id) -> Option<i32> {
    c.iter().find_map(|e| match &e.sorte {
        Quoi::Canal(k) if e.id == Some(id) => Some(*k),
        Quoi::Parallele(voies) => voies.iter().find_map(|v| choix_joue(v, id)),
        _ => None,
    })
}

fn choisir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "host")?;
    let (ou, rang, mot) = (p.opt_str("series")?.unwrap_or("root"), p.int("index")?, p.str("choice")?);
    let choix = Choix::lire(mot)
        .ok_or_else(|| refus(Code::BadParams, format!("unknown choice '{mot}' (stereo | left | right | sum)"), "bad_choice"))?;
    let la = serie(ou).ok_or_else(|| refus(Code::BadParams, format!("unknown series '{ou}'"), "no_such_series"))?;
    let (h, rang) = (hote(s, id), usize::try_from(rang).unwrap_or(usize::MAX));
    let e = avec_les_mesures(s, |m| canaux::choisir(&s.project.doc, h, (la, rang), choix, m, &mut neuf_id));
    let n = ecrire(s, e).map_err(|f| {
        let (code, m) = match f {
            Faute::HoteInconnu => (Code::NotFound, format!("unknown host: {id}")),
            Faute::Mono => (Code::InvalidState, "the cable is mono: nothing to choose".into()),
            Faute::Envoi => (Code::InvalidState, "a send's mini-chain takes no channel choice".into()),
            f => (Code::BadParams, format!("cable choice refused: {}", f.mot())),
        };
        refus(code, m, f.mot())
    })?;
    done(json!({"ok": true, "changed": n > 0, "instances": n, "choice": mot}))
}

// La clé d'un plugin

/// Un plugin de cette chaîne, ou un instrument de l'objet.
pub fn avec_une_cle(s: &Session, h: Hote, id: Id) -> Result<&Plugin, Error> {
    let instruments = s.project.doc.trouver(h.id).filter(|_| h.envoi.is_none()).map_or(&[][..], |o| o.instruments());
    instruments.iter().find(|p| p.id == id).map_or_else(|| le_sien(s, h, id), Ok)
}

fn lit_une_cle(s: &Session, p: &Plugin) -> bool {
    internes::de(p).map_or_else(|| s.plugins.lit_une_cle(p.id), |i| ["compressor", "objKeyProbe"].contains(&i.id))
}

/// Ce que chaque élément du projet vaudrait comme source, à la place de celle qu'il a. L'hôte n'y est pas.
fn candidats(doc: &Document, hote: Id, plugin: Id) -> Vec<(Id, Sorte, Option<routes::Raison>)> {
    let monde = Monde::de(doc);
    let mut l = routes::routes(doc);
    l.retain(|r| r.plugin != Some(plugin));
    let plan = monde.plan(&l);
    let juger = |source| plan.essayer(&Route { source, hote, plugin: Some(plugin) });
    monde.elements().filter(|(id, _)| *id != hote).map(|(id, sorte)| (id, sorte, juger(id))).collect()
}

fn sources(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id_hote, id) = (identifiant(p, "host")?, identifiant(p, "plugin")?);
    let h = hote(s, id_hote);
    let (plugin, doc) = (avec_une_cle(s, h, id)?, &s.project.doc);
    let nommer = |id: Id| match doc.trouver(id) {
        Some(o) => s.words.nom_montre(o, doc.record_inputs.as_ref()),
        None => doc.stems.iter().find(|s| s.id == id).map(|s| s.name.clone()).unwrap_or_default(),
    };
    let (mut permises, mut refusees): (Vec<Value>, Vec<Value>) = (vec![], vec![]);
    for (id, sorte, raison) in candidats(doc, h.id, id) {
        let sorte = match sorte {
            Sorte::Son => "object",
            Sorte::Groupe => "group",
            Sorte::Aux => "aux",
            Sorte::Stem => "stem",
            Sorte::Main => continue,
        };
        let mut v = json!({"id": id.to_string(), "kind": sorte, "name": nommer(id)});
        match raison {
            None => permises.push(v),
            Some(r) => {
                v["reason"] = r.mot().into();
                refusees.push(v);
            }
        }
    }
    done(json!({"host": id_hote.to_string(), "plugin": id.to_string(), "can_sidechain": lit_une_cle(s, plugin),
        "current": plugin.sidechain.as_ref().map(|c| c.source_id.to_string()), "sources": permises, "refused": refusees}))
}

fn poser_la_cle(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (h, id) = (hote(s, identifiant(p, "host")?), identifiant(p, "plugin")?);
    let plugin = avec_une_cle(s, h, id)?;
    let source = if p.0.get("source").is_some_and(Value::is_null) { None } else { opt_identifiant(p, "source")? };
    if let Some(de) = source {
        let la = candidats(&s.project.doc, h.id, id).into_iter().find(|c| c.0 == de).map(|c| c.2);
        let sinon = if de == h.id { routes::Raison::Lui } else { routes::Raison::SourceInconnue };
        if let Some(r) = la.unwrap_or(Some(sinon)) {
            return Err(refus(Code::BadParams, format!("sidechain source refused: {}", r.mot()), r.mot()));
        }
        if !lit_une_cle(s, plugin) {
            return Err(impossible(&format!("plugin {id} has no sidechain input (or is still loading)")));
        }
    }
    let mut neuf = s.project.doc.clone();
    etages::sur_les_lies(&mut neuf, id, &mut |p| {
        p.sidechain = source.map(|source_id| Box::new(Cle { source_id, reste: Default::default() }));
    });
    s.project.faire(|_| Ok::<_, Error>(neuf))?;
    let l = routes::routes(&s.project.doc);
    let refus = Monde::de(&s.project.doc).plan(&l).refus.into_iter().find(|(i, _)| l[*i].plugin == Some(id));
    let raison = refus.map(|(_, r)| r.mot());
    done(json!({"ok": true, "active": source.is_some() && raison.is_none(), "reason": raison}))
}

fn bus(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "plugin")?;
    let absente = || inconnu(format!("no live instance for plugin {id}"));
    let (h, plugin) = crate::plugins::le_plugin(&s.project.doc, id).ok_or_else(absente)?;
    if s.plugins.absent(id).is_some() {
        return Err(absente());
    }
    let interne = internes::de(plugin);
    let mut out = json!({"plugin": id.to_string(), "name": plugin.name, "type": interne.map_or("vst", |i| i.id),
        "host": h.to_string(), "format": plugin.format_name, "can_sidechain": lit_une_cle(s, plugin),
        "loaded": interne.is_some() || s.plugins.largeur(id).is_some(), "input_buses": null, "output_buses": null});
    if let Some(i) = s.plugins.tenu(id).filter(|i| i.interne.is_none()) {
        let un = |b: objekat_son::instance::Bus| {
            json!({"index": b.rang, "name": b.nom, "channels": b.canaux, "enabled": b.allume, "enabled_by_default": b.allume_d_usine,
                "main": b.rang == 0, "layout": b.forme})
        };
        for (cle, total, entrees) in
            [("input_buses", "total_input_channels", true), ("output_buses", "total_output_channels", false)]
        {
            let l = i.les_bus(entrees);
            out[total] = l.iter().map(|b| b.canaux).sum::<i32>().into();
            out[cle] = l.into_iter().map(un).collect::<Vec<_>>().into();
        }
    }
    if let Some(i) = interne.filter(|i| !i.dans_le_graphe) {
        // Un effet interne est stéréo ; la sonde de clé a un deuxième bus.
        let un = |n: usize, nom: &str| json!({"index": n, "name": nom, "channels": 2, "enabled": true, "enabled_by_default": true, "main": n == 0, "layout": "Stereo"});
        let noms = if i.id == "objKeyProbe" { &["in", "key"][..] } else { &["in"] };
        out["total_input_channels"] = (2 * noms.len()).into();
        out["total_output_channels"] = 2.into();
        out["input_buses"] = noms.iter().enumerate().map(|(n, nom)| un(n, nom)).collect::<Vec<_>>().into();
        out["output_buses"] = json!([un(0, "out")]);
    }
    let joue = objekat_son::effets::a_sa_place(ce_qui_joue(s).noeuds.iter().flat_map(|n| &n.effets), id);
    out["enabled"] = joue.into();
    done(out)
}
