//! Ce qu'on mesure d'un plugin : ses gains et leur compensation, son niveau, ce qui lui arrive, sa latence. Noms, textes et réponses sont
//! ceux de l'app Swift (`Commands+PluginExpert.swift`, `LatencyTip.swift`).

use crate::chaines::{la_chaine, le_sien};
use crate::commands::{Answer, done, identifiant};
use crate::ecoute::entendu;
use crate::etages::hote;
use crate::language::{Text, say};
use crate::largeurs::{avec_les_mesures, avec_une_cle};
use crate::objets::{borne, identifiants, impossible};
use crate::plugins::le_plugin;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::bus::{LATENCE, Sortie};
use objekat_edition::etages;
use objekat_edition::{canaux, chaines, liens};
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id};
use objekat_son::effets::{self, Effet};
use objekat_son::metre::Demandes;
use objekat_son::plan::{Contexte, Nom, Plan};
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

type R = Registry<Session>;

/// Ce que l'app lit des plugins en ce moment.
#[derive(Default)]
pub struct Regards {
    /// Par qui le demande : les plugins de cet hôte.
    vus: HashMap<String, (Id, HashSet<Id>)>,
    sonies: HashSet<Id>,
    arrivees: HashSet<Id>,
    /// Les derniers niveaux lus : les lire les vide.
    lus: HashMap<Id, (Instant, f64)>,
}

impl Regards {
    pub fn demandes(&self) -> Demandes {
        let vus = self.vus.values().flat_map(|(_, l)| l.iter().copied()).collect();
        Demandes { vus, sonies: self.sonies.clone(), arrivees: self.arrivees.clone() }
    }
}

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "plugin.trims",
            summary: "A plugin's input and output trims and its compensation (the gain match's, after the output trim), in dB.",
            params: const { &[p("plugin", "uuid", true, "A live plugin.")] },
            undo: Undo::None,
            run: gains,
        },
        Command {
            name: "plugin.set_trims",
            summary: "Sets a plugin's trims and compensation (dB, clamped to ±24; an absent one is kept), on it and on every instance actively linked to it. One undo point.",
            params: const {
                &[
                    p("plugin", "uuid", true, "A live plugin."),
                    p("input", "number", false, "Input trim, dB."),
                    p("output", "number", false, "Output trim, dB."),
                    p("compensation", "number", false, "Compensation, dB (after the output trim)."),
                ]
            },
            undo: Undo::Handled,
            run: regler_les_gains,
        },
        Command {
            name: "plugin.nudge_trims",
            summary: "The coupled gesture: +delta dB on the input trim, -delta on the output (cut so neither leaves ±24); the compensation stays. One undo point.",
            params: const { &[p("plugin", "uuid", true, "A live plugin."), p("delta", "number", true, "dB.")] },
            undo: Undo::Handled,
            run: pousser_les_gains,
        },
        Command {
            name: "plugin.measure_loudness",
            summary: "Switches the K-weighted measurement of a plugin's input and output on or off (the gain match reads it).",
            params: const { &[p("plugin", "uuid", true, "A live plugin."), p("on", "bool", true, "true = measure.")] },
            undo: Undo::None,
            run: mesurer,
        },
        Command {
            name: "plugin.loudness",
            summary: "What the measurement read over the last `seconds` (default 5) of moments the plugin REALLY processed (never while bypassed, by OBJEKAT or by its own bypass parameter): K-weighted LUFS entering the plugin (before its input trim) and leaving it (after its output trim, before the compensation), gated at -70 LUFS. `total` = 100 ms blocks ever measured; `plugin_bypassed` = its own bypass parameter is on (re-read by this call).",
            params: const { &[p("plugin", "uuid", true, "A live plugin."), p("seconds", "number", false, "Window, 0.1..12 s.")] },
            undo: Undo::None,
            run: sonie,
        },
        Command {
            name: "plugin.gain_match",
            summary: "Sets the plugin's COMPENSATION (only: the trims stay) so that what leaves it is as loud (K-weighted) as what enters it, over the last 5 s played. Needs the transport running and the measurement on. One undo point.",
            params: const { &[p("plugin", "uuid", true, "A live plugin.")] },
            undo: Undo::Handled,
            run: compenser,
        },
        Command {
            name: "plugin.meter",
            summary: "Registers (or, with `plugins` omitted/empty, withdraws) the plugins a VIEW wants metered: what the open synoptic does on its own. Nothing is measured for a plugin nobody registered (its `plugin.level` reads 0). `owner` names the registrant (default \"api\"); the engine measures the UNION of every owner's list. The plugins are measured at their OUTPUT (RMS), with no node added to the graph.",
            params: const {
                &[
                    p("host", "uuid", true, "Carrying object, stem, Main or send mini-chain."),
                    p("plugins", "array<uuid>", false, "Plugin ids to meter; omitted or [] = withdraw this owner."),
                    p("owner", "string", false, "Registrant name (default \"api\")."),
                ]
            },
            undo: Undo::None,
            run: regarder,
        },
        Command {
            name: "plugin.level",
            summary: "The instantaneous OUTPUT level of a plugin (RMS, the synoptic's VU), read only. `level` is the 0..1 value the card draws, mapped from -60..+6 dBFS (`VUScale`; 0 dBFS is not the end of the bar) (`db` is that value turned back into dB; -60 means silence or floor). 0 when the plugin is not registered (`plugin.meter`), is bypassed/disabled, or the transport is stopped; an export in progress never feeds it. A read EMPTIES the engine's peak-hold: the answer is the maximum since the previous read (two reads within 15 ms return the same value).",
            params: const {
                &[
                    p("host", "uuid", true, "Carrying object, stem, Main or send mini-chain."),
                    p("plugin", "uuid", true, "Target plugin (or the host's instrument)."),
                ]
            },
            undo: Undo::None,
            run: niveau,
        },
        Command {
            name: "debug.plugin_input",
            summary: "DIAGNOSTIC: what really ARRIVES at an external plugin during LIVE playback (never a render): `start` switches the watch on (and resets it), `read` answers {blocks, channels_min, channels_max, peak_l, peak_r, max_diff, probe_installed, model_width_in}, `stop` switches it off. A mono signal widened by the graph reads max_diff 0 (L == R); a real stereo, a silent or a LATE right side reads max_diff > 0. `model_width_in` is the width the signal view draws on the cable into the plugin (1 = mono): channels_max 2 with max_diff > 0 while it says 1 is the reported bug (« a mono chain fed stereo after a parallel branch », 2026-12-12).",
            params: const {
                &[
                    p("host", "uuid", true, "Carrying object or stem."),
                    p("plugin", "uuid", true, "Target external plugin."),
                    p("action", "string", true, "start | read | stop"),
                ]
            },
            undo: Undo::None,
            run: arrivee,
        },
        Command {
            name: "plugin.latency",
            summary: "What hovering a plugin's card says of its latency, in samples: `plugins` (`name`, `samples`, null when it is not there, `off`), one row, or the selection's when the plugin is part of it; `plugins_total` (the longest path), `buffer`, `min` (the buffer is the card's), `total`, `text`.",
            params: const {
                &[p("host", "uuid", true, "The object, stem or input that carries it."), p("plugin", "uuid", true, "The plugin.")]
            },
            undo: Undo::None,
            run: latence_d_un_plugin,
        },
        Command {
            name: "stem.latency",
            summary: "What hovering a stem says of its latency, in samples: `plugins` (crossed to the card, the Main's too when it goes there), `buffer`, `min` (the buffer is the card's), `total`, `text`. `latency: null` = not in what plays yet.",
            params: const { &[p("stem", "uuid", true, "The stem, or the Main.")] },
            undo: Undo::None,
            run: latence_d_un_stem,
        },
    ]
}

/// Le projet tel qu'il se joue, avec les instances ouvertes.
pub fn ce_qui_joue(s: &mut Session) -> Plan {
    let jouees = s.plugins.jouees();
    let (doc, contexte) = entendu(s.project.doc.clone(), &s.solo);
    let complexe = s.ecoute.autre.complexe;
    let contexte = Contexte { complexe, instances: Some(Box::new(move |p, _| jouees.get(&p.id).cloned())), ..contexte };
    Plan::de(&doc, &s.ecoute.sons, &contexte).unwrap_or_default()
}

/// La chaîne jouée d'un objet ou d'un stem. Rien : il ne joue pas.
pub fn sa_chaine(plan: &Plan, id: Id) -> Option<&[Effet]> {
    let n = plan.noeuds.iter().find(|n| matches!(n.nom, Nom::Objet(i) | Nom::Stem(i) if i == id))?;
    Some(&n.effets)
}

// Les gains

const PLAGE: f32 = 24.0;
/// Ce que la compensation écoute, et le moins qu'il lui faut de dixièmes de seconde.
const FENETRE: f64 = 5.0;
const ASSEZ: usize = 10;

fn lui(doc: &Document, id: Id) -> Result<&Plugin, Error> {
    le_plugin(doc, id).map(|(_, p)| p).ok_or_else(|| Error::new(Code::NotFound, "unknown plugin"))
}

fn borner(db: f32) -> f32 {
    let v = (db.clamp(-PLAGE, PLAGE) * 100.0).round() / 100.0;
    if v.is_nan() { 0.0 } else { v + 0.0 }
}

fn dire_les_gains(s: &Session, id: Id) -> Result<Value, Error> {
    let p = lui(&s.project.doc, id)?;
    let (i, o, c) = (p.input_trim_db, p.output_trim_db, p.compensation_db);
    Ok(json!({"plugin": id.to_string(), "input_db": i, "output_db": o, "compensation_db": c}))
}

fn gains(s: &mut Session, _: &R, p: &Params) -> Answer {
    done(dire_les_gains(s, identifiant(p, "plugin")?)?)
}

/// Sur lui et les instances qui lui sont liées, en un pas. La définition d'un FX link ne porte pas de gains.
fn poser(s: &mut Session, id: Id, [entree, sortie, compense]: [f32; 3]) -> Result<(), Error> {
    let lien = lui(&s.project.doc, id)?.link_group_id;
    let mut neuf = s.project.doc.clone();
    neuf.changer_les_plugins(&|p| p.id == id || (lien.is_some() && p.link_group_id == lien), &mut |p| {
        (p.input_trim_db, p.output_trim_db, p.compensation_db) = (borner(entree), borner(sortie), borner(compense));
    });
    s.project.faire(|_| Ok::<_, Error>(neuf))
}

fn regler_les_gains(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "plugin")?;
    let la = lui(&s.project.doc, id)?;
    let avant = [la.input_trim_db, la.output_trim_db, la.compensation_db];
    let noms = ["input", "output", "compensation"];
    let mut voulus = avant;
    for (v, nom) in voulus.iter_mut().zip(noms) {
        *v = p.opt_num(nom)?.map_or(*v, |db| db as f32);
    }
    poser(s, id, voulus)?;
    let mut out = dire_les_gains(s, id)?;
    for (nom, voulu) in noms.into_iter().zip(voulus) {
        let demande = p.opt_num(nom)?;
        borne(&mut out, nom, demande, borner(voulu).into(), 0.0);
    }
    done(out)
}

/// Ce que l'un gagne, l'autre le perd : le premier au bout de sa plage arrête les deux.
fn couples(entree: f32, sortie: f32, delta: f32) -> (f32, f32) {
    let d = delta.max(-PLAGE - entree).max(sortie - PLAGE).min(PLAGE - entree).min(sortie + PLAGE);
    (entree + d, sortie - d)
}

fn pousser_les_gains(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, delta) = (identifiant(p, "plugin")?, p.num("delta")? as f32);
    let la = lui(&s.project.doc, id)?;
    let ((i, o), c) = (couples(la.input_trim_db, la.output_trim_db, delta), la.compensation_db);
    poser(s, id, [i, o, c])?;
    done(dire_les_gains(s, id)?)
}

// Ce qui s'entend

/// Met au lecteur ce qu'on veut lire.
fn redemander(s: &Session) {
    if let Some(o) = &s.ecoute.ouverte {
        o.lecteur.mesures_des_plugins().demander(&s.ecoute.regards.demandes());
    }
}

fn mesurer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, oui) = (identifiant(p, "plugin")?, p.bool("on")?);
    lui(&s.project.doc, id)?;
    if oui {
        s.ecoute.regards.sonies.insert(id)
    } else {
        s.ecoute.regards.sonies.remove(&id)
    };
    redemander(s);
    done(json!({"on": oui}))
}

fn sonie(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "plugin")?;
    lui(&s.project.doc, id)?;
    let secondes = p.opt_num("seconds")?.unwrap_or(FENETRE);
    let lui_meme = s.plugins.tenu(id).is_some_and(|i| i.contourne());
    let lue = s.ecoute.ouverte.as_ref().and_then(|o| {
        o.lecteur.mesures_des_plugins().contourner(id, lui_meme);
        o.lecteur.mesures_des_plugins().sonie(id, secondes)
    });
    let fini = |v: f64| if v.is_finite() { v.into() } else { Value::Null };
    done(lue.map_or_else(
        || json!({"blocks": 0, "total": 0, "input_lufs": null, "output_lufs": null, "plugin_bypassed": lui_meme}),
        |r| {
            json!({"blocks": r.pas, "total": r.total, "input_lufs": fini(r.entree), "output_lufs": fini(r.sortie),
                "plugin_bypassed": lui_meme})
        },
    ))
}

fn compenser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "plugin")?;
    let la = lui(&s.project.doc, id)?;
    let (entree, sortie) = (la.input_trim_db, la.output_trim_db);
    if !s.ecoute.joue {
        return Err(impossible("the gain match reads what is played: start the transport"));
    }
    let lue = s.ecoute.ouverte.as_ref().and_then(|o| o.lecteur.mesures_des_plugins().sonie(id, FENETRE));
    let pas = lue.map_or(0, |r| r.pas);
    let assez = lue.filter(|r| r.pas >= ASSEZ && r.entree.is_finite() && r.sortie.is_finite());
    let r = assez.ok_or_else(|| impossible(&format!("not enough signal above the gate ({pas} of {ASSEZ} blocks of 100 ms)")))?;
    poser(s, id, [entree, sortie, (r.entree - r.sortie) as f32])?;
    done(dire_les_gains(s, id)?)
}

fn regarder(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "host")?;
    la_chaine(s, hote(s, id))?;
    let qui = p.opt_str("owner")?.unwrap_or("api").to_string();
    let l = if p.0.contains_key("plugins") { identifiants(p, "plugins") } else { Ok(vec![]) };
    let l = l.map_err(|_| Error::new(Code::BadParams, "plugins: an array of uuids expected"))?;
    let noms: Vec<String> = l.iter().map(Id::to_string).collect();
    let vus = &mut s.ecoute.regards.vus;
    vus.remove(&qui);
    if !l.is_empty() {
        vus.insert(qui.clone(), (id, l.into_iter().collect()));
    }
    redemander(s);
    done(json!({"host": id.to_string(), "owner": qui, "plugins": noms}))
}

fn niveau(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id_hote, id) = (identifiant(p, "host")?, identifiant(p, "plugin")?);
    avec_une_cle(s, hote(s, id_hote), id)?;
    let e = &mut s.ecoute;
    let vu = e.joue && e.regards.vus.values().any(|(h, l)| *h == id_hote && l.contains(&id));
    let neuf = e.regards.lus.get(&id).filter(|(t, _)| t.elapsed() < Duration::from_millis(15)).map(|l| l.1);
    let niveau = match (&e.ouverte, neuf) {
        (Some(_), Some(v)) if vu => v,
        (Some(o), None) if vu => {
            let db = 20.0 * f64::from(o.lecteur.crete_d_un_plugin(id)).log10();
            let v = ((db + 60.0) / 66.0).clamp(0.0, 1.0);
            e.regards.lus.insert(id, (Instant::now(), v));
            v
        }
        _ => 0.0,
    };
    done(json!({"plugin": id.to_string(), "level": niveau, "db": niveau * 66.0 - 60.0}))
}

fn arrivee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (h, id) = (hote(s, identifiant(p, "host")?), identifiant(p, "plugin")?);
    if !la_chaine(s, h).is_ok_and(|c| chaines::feuilles(c).iter().any(|p| p.id == id)) {
        return Err(Error::new(Code::NotFound, format!("unknown plugin on this host: {id}")));
    }
    let guet = match p.str("action")? {
        "start" => Some(true),
        "stop" => Some(false),
        "read" => None,
        _ => return Err(Error::new(Code::BadParams, "start | read | stop")),
    };
    if let Some(oui) = guet {
        if oui {
            s.ecoute.regards.arrivees.insert(id)
        } else {
            s.ecoute.regards.arrivees.remove(&id)
        };
        redemander(s);
    }
    let mut out = json!({"plugin": id.to_string()});
    if let Some(o) = &s.ecoute.ouverte {
        let m = o.lecteur.mesures_des_plugins();
        if guet == Some(true) {
            m.recommencer_le_guet(id);
        }
        if let Some(a) = m.arrive(id) {
            let deux = if a.blocs > 0 { 2 } else { 0 };
            out = json!({"plugin": id.to_string(), "blocks": a.blocs, "channels_min": deux, "channels_max": deux, "peak_l": a.gauche,
                "peak_r": a.droite, "max_diff": a.ecart, "probe_installed": true});
        }
    }
    if let Some(n) = avec_les_mesures(s, |m| canaux::largeur_a_l_entree(&s.project.doc, h, id, m)) {
        out["model_width_in"] = n.into();
    }
    done(out)
}

// La latence

/// Ce que dit le survol d'une carte ou d'un stem.
struct Bulle {
    /// Nom, échantillons s'il est ouvert, éteint. Aucune : les plugins se disent d'un seul chiffre.
    lignes: Vec<(String, Option<i32>, bool)>,
    plugins: i32,
    tampon: i64,
    mini: bool,
    frequence: f64,
}

impl Bulle {
    fn de(s: &Session, lignes: Vec<(String, Option<i32>, bool)>, plugins: i32, h: Id) -> Self {
        let Some(o) = &s.ecoute.ouverte else { return Self { lignes, plugins, tampon: 0, mini: false, frequence: 0.0 } };
        let tampon = s.ecoute.latence_jouee(choisie(s, h));
        let r = &o.lecteur.reglage;
        Self { lignes, plugins, tampon, mini: tampon == r.bloc as i64, frequence: r.frequence }
    }

    fn total(&self) -> i64 {
        i64::from(self.plugins) + self.tampon
    }

    fn texte(&self, langue: &str) -> String {
        let taille = |n: i64| {
            let ms = n as f64 / self.frequence * 1000.0;
            if self.frequence > 0.0 { format!("{n} — {ms:.1} ms") } else { n.to_string() }
        };
        let dit = |t: Text, l: &[&str]| say(langue, t, l);
        let valeur = |(_, n, eteint): &(String, Option<i32>, bool)| {
            if *eteint { dit(Text::LatencyOff, &[]) } else { n.map_or("—".into(), |n| taille(n.into())) }
        };
        let seule = self.lignes.len() == 1;
        let une = |l: &(String, Option<i32>, bool)| {
            if seule { dit(Text::LatencyPlugin, &[&valeur(l)]) } else { dit(Text::LatencyRow, &[&l.0, &valeur(l)]) }
        };
        let mut lignes: Vec<String> = self.lignes.iter().map(une).collect();
        if lignes.is_empty() {
            lignes.push(dit(Text::LatencyPlugins, &[&taille(self.plugins.into())]));
        }
        let tampon = taille(self.tampon);
        let tampon = match self.tampon {
            ..=0 => dit(Text::NoCardAvailable, &[]),
            _ if self.mini => dit(Text::LatencyMin, &[&tampon]),
            _ => tampon,
        };
        lignes.push(dit(Text::LatencyBuffer, &[&tampon]));
        lignes.push(dit(Text::LatencyTotal, &[&taille(self.total())]));
        lignes.join("\n")
    }
}

/// La latence du bus par où sort cette chaîne (S-AUD-07). Ce qui s'écoute en direct vient au lot 8.
fn choisie(s: &Session, h: Id) -> i64 {
    fn dedans(o: &objekat_modele::Objet, id: Id) -> bool {
        o.id == id || o.enfants().iter().any(|e| dedans(e, id))
    }
    let doc = &s.project.doc;
    if !s.ecoute.autre.complexe {
        return LATENCE;
    }
    let stem = doc.items.iter().find(|o| dedans(o, h)).map_or(Some(h), |o| o.stem_id);
    let le_main = doc.stems.first();
    let stem = doc.stems.iter().enumerate().find(|(_, t)| Some(t.id) == stem);
    let bus = stem.filter(|(i, t)| matches!(Sortie::de(t, *i == 0), Sortie::Paire(_))).map(|(_, t)| t).or(le_main);
    bus.and_then(|b| b.latency).unwrap_or(LATENCE)
}

fn latence_d_un_plugin(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id_hote, id) = (identifiant(p, "host")?, identifiant(p, "plugin")?);
    let (h, doc) = (hote(s, id_hote), &s.project.doc);
    let h = etages::trouver(doc, id).map_or(h, |(la, _)| if la.id == h.id { la } else { h });
    let lui = avec_une_cle(s, h, id).ok().filter(|p| p.visage_gain().is_none());
    let lui = lui.ok_or_else(|| Error::new(Code::NotFound, format!("no plugin {id} there")))?;
    let chaine = la_chaine(s, h)?;
    let choisis = s.cards.host == Some(h) && s.cards.ids.contains(&id);
    let montres: Vec<&Plugin> = if choisis {
        chaines::feuilles(chaine).into_iter().filter(|p| s.cards.ids.contains(&p.id) && p.visage_gain().is_none()).collect()
    } else {
        vec![lui]
    };
    let (ids, mut joues): (HashSet<Id>, _) = (montres.iter().map(|p| p.id).collect(), HashSet::new());
    let mut plugins = le_plus_long(s, chaine, &ids, &mut joues);
    if joues.is_empty() && le_sien(s, h, id).is_err() {
        plugins = le_plus_long(s, std::slice::from_ref(lui), &ids, &mut joues);
    }
    let lignes = montres.iter().map(|p| (p.name.clone(), s.plugins.latence(p.id), !joues.contains(&p.id))).collect();
    let b = Bulle::de(s, lignes, plugins, h.id);
    let lignes: Vec<Value> = b.lignes.iter().map(|(n, v, e)| json!({"name": n, "samples": v, "off": e})).collect();
    done(json!({"plugins": lignes, "plugins_total": b.plugins, "buffer": b.tampon, "min": b.mini, "total": b.total(),
        "text": b.texte(s.language)}))
}

/// Ce que ces plugins retardent : des branches, la plus lente. Ceux qui jouent vont dans `joues`.
fn le_plus_long(s: &Session, c: &[Plugin], ids: &HashSet<Id>, joues: &mut HashSet<Id>) -> i32 {
    let mut total = 0;
    for p in c {
        if p.fx_block.as_ref().is_some_and(|b| !liens::allume(&s.project.doc, b)) {
            continue;
        }
        total += if p.est_contenant() {
            p.series().iter().map(|v| le_plus_long(s, v, ids, joues)).max().unwrap_or(0)
        } else if ids.contains(&p.id) && p.is_enabled {
            joues.insert(p.id);
            s.plugins.latence(p.id).unwrap_or(0)
        } else {
            0
        };
    }
    total
}

fn latence_d_un_stem(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "stem")?;
    let plan = ce_qui_joue(s);
    let stems = &s.project.doc.stems;
    let la = stems.iter().position(|t| t.id == id).zip(sa_chaine(&plan, id));
    let Some((i, siens)) = la else { return done(json!({"latency": null})) };
    let vers_le_main = Sortie::de(&stems[i], i == 0) == Sortie::Main;
    let main = stems.first().filter(|_| vers_le_main).and_then(|m| sa_chaine(&plan, m.id)).unwrap_or_default();
    let b = Bulle::de(s, vec![], effets::latence(siens) + effets::latence(main), id);
    done(
        json!({"latency": {"plugins": b.plugins, "buffer": b.tampon, "min": b.mini, "total": b.total(), "text": b.texte(s.language)}}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_coupled_gesture_stops_both_trims_at_the_first_end() {
        assert_eq!(couples(0.0, 0.0, 6.0), (6.0, -6.0));
        assert_eq!(couples(20.0, 0.0, 10.0), (24.0, -4.0));
        assert_eq!(couples(0.0, -22.0, 10.0), (2.0, -24.0));
        assert_eq!(couples(0.0, 23.0, -5.0), (-1.0, 24.0));
        assert_eq!((borner(30.0), borner(-1.234), borner(f32::NAN)), (24.0, -1.23, 0.0));
    }

    #[test]
    fn a_latency_reads_in_samples_and_milliseconds() {
        let l = |eteint| vec![("EQ".to_string(), Some(480), eteint)];
        let b = Bulle { lignes: l(false), plugins: 480, tampon: 512, mini: false, frequence: 48_000.0 };
        let dit = "Plugin latency: 480 — 10.0 ms\nBuffer latency: 512 — 10.7 ms\nTotal latency: 992 — 20.7 ms";
        assert_eq!(b.texte("en"), dit);
        let b = Bulle { lignes: l(true), plugins: 0, tampon: 0, mini: false, frequence: 0.0 };
        assert_eq!(
            b.texte("fr"),
            "Latence plugin : 0 (éteint)\nLatence buffer : Aucune carte son disponible\nLatence totale : 0"
        );
    }
}
