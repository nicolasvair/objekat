//! De quoi vérifier les plugins sans oreille ni fenêtre. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant};
use crate::etages::hote;
use crate::objets::impossible;
use crate::plugins::{installer, nouveau};
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::etages;
use objekat_modele::etat::{Etat, depuis_base64};
use objekat_modele::{doublons as doubles, internes};
use objekat_son::catalogue::Type;
use serde_json::{Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "debug.plugin_id_audit",
            summary: "DEBUG. The plugin-id uniqueness audit: `duplicates` lists every plugin id held more than once in the live project (leaves, rack carriers, FX link blocks and their instances, instruments, bus chains) with the hosts holding it; `count` is their number. `engine_foreign_refusals` counts the compiles that refused to move a key another host's chain holds. A sound project answers 0 and 0 — the load repairs a file that does not (`project.load_status` `last_load.repaired_plugin_ids`).",
            params: &[],
            undo: Undo::None,
            run: doublons,
        },
        Command {
            name: "debug.plugin_inject_state",
            summary: "DEBUG. Lays a binary chunk (standard base64, as `plugin.get_state` returns it) on a live external plugin instance with NO link sync and NO baseline: a change of state that nothing announced, like the one a native GUI makes. The resting-state sync of an FX link is what is meant to catch it (`debug.link_state_tick`).",
            params: const { &[p("plugin", "uuid", true, "Target plugin instance."), p("state", "string", true, "The chunk, base64.")] },
            undo: Undo::None,
            run: injecter,
        },
        Command {
            name: "debug.add_test_plugin",
            summary: "DEBUG. Adds a MEASURING plugin to a host's chain through the normal model path: `objKeyProbe` (its output left = the direct signal, its right = the sidechain key, so an export shows whether the key is aligned), `latencyTester` (declares and applies a delay, `latency_ms`), `gainTester` (a fixed gain, `gain_db`: the identifiable plugin of the send-position proof) or `clipTester` (a hard clip at `ceiling_db`: a NON-LINEAR plugin, which tells \"before the level\" from \"after it\") or `beatProbe` (writes what a plugin is told of the tempo, constant over each block: left = bpm / 1000, right = the position in crotchets / 1000; with `what` at 1, left = the crotchet its bar opens at / 1000, right = (numerator × 100 + denominator) / 10000). The host may be a send's mini-chain (`chain_host` of `send.list`). Answers `{plugin}`.",
            params: const {
                &[
                    p("host", "uuid", true, "Receiving object, stem or send chain host."),
                    p("type", "string", true, "`objKeyProbe`, `latencyTester`, `gainTester`, `clipTester` or `beatProbe`."),
                    p("latency_ms", "number", false, "latencyTester only: the delay."),
                    p("gain_db", "number", false, "gainTester only: the gain, in dB."),
                    p("ceiling_db", "number", false, "clipTester only: the ceiling, in dBFS."),
                    p("what", "number", false, "beatProbe only: 0 the tempo and the position, 1 the bar."),
                ]
            },
            undo: Undo::Handled,
            run: poser_un_temoin,
        },
        Command {
            name: "debug.set_plugin_property",
            summary: "DEBUG. Sets a numeric property on a live plugin's state (the latency tester's `time`, in seconds).",
            params: const {
                &[
                    p("plugin", "uuid", true, "Target plugin."),
                    p("property", "string", true, "Property name."),
                    p("value", "number", true, "Numeric value."),
                ]
            },
            undo: Undo::None,
            run: propriete,
        },
        Command {
            name: "perf.undo_state_cache",
            summary: "The undo snapshot's plugin-state cache (audit perf, item 2): `hits` / `misses` of the LAST snapshot (a miss = a plugin state really re-read), and `enabled`. Pass `enabled` to switch it (false = every snapshot re-reads every plugin, the old behaviour). Also `OBJDisableUndoStateCache` in the user defaults, read at launch.",
            params: const { &[p("enabled", "bool", false, "Switch the cache on or off.")] },
            undo: Undo::None,
            run: lus,
        },
    ]
}

fn doublons(s: &mut Session, _: &R, _: &Params) -> Answer {
    let l: Vec<Value> = doubles::chercher(&s.project.doc, &s.words)
        .iter()
        .map(|d| json!({"id": d.id.to_string(), "hosts": d.sites.iter().map(|s| s.hote.to_string()).collect::<Vec<_>>()}))
        .collect();
    done(json!({"count": l.len(), "duplicates": l, "engine_foreign_refusals": 0}))
}

fn injecter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, texte) = (identifiant(p, "plugin")?, p.str("state")?);
    let tenu = s.plugins.tenu(id).filter(|i| i.interne.is_none());
    let (Some(i), Some(octets)) = (tenu, depuis_base64(texte).filter(|o| !o.is_empty())) else {
        return Err(impossible(&format!("cannot inject into {id} (unknown, built-in, or not loaded yet)")));
    };
    let mut e = Etat::default();
    e.poser_octets(&octets);
    i.reprendre(&e);
    s.plugins.a_change(id);
    done(json!({"plugin": id.to_string()}))
}

fn poser_un_temoin(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, sorte) = (identifiant(p, "host")?, p.str("type")?);
    let reglage = match sorte {
        "objKeyProbe" => None,
        "latencyTester" => p.opt_num("latency_ms")?.map(|ms| ("time", ms / 1000.0)),
        "gainTester" => p.opt_num("gain_db")?.map(|db| ("gainDb", db)),
        "clipTester" => p.opt_num("ceiling_db")?.map(|db| ("ceilingDb", db)),
        "beatProbe" => p.opt_num("what")?.map(|w| ("what", w)),
        _ => {
            let m = "type must be objKeyProbe, latencyTester, gainTester, clipTester or beatProbe";
            return Err(Error::new(Code::BadParams, m));
        }
    };
    let h = hote(s, id);
    crate::chaines::la_chaine(s, h)?;
    crate::chaines::de_la_place(s, h, 1)?;
    let t = Type {
        nom: sorte.into(),
        fabricant: "Tracktion".into(),
        identifiant: sorte.into(),
        format: internes::FORMAT.into(),
        instrument: false,
        ara: false,
    };
    let mut plugin = nouveau(&t);
    if let Some((cle, v)) = reglage {
        let mut e = Etat::interne(sorte);
        e.poser(cle, v.to_string());
        plugin.state_xml = Some(e.brut());
    }
    let pose = plugin.id;
    let doc = etages::ajouter(&s.project.doc, h, plugin);
    let doc = doc.ok_or_else(|| Error::new(Code::NotFound, format!("unknown host: {id}")))?;
    installer(s, &t, pose, doc)?;
    done(json!({"plugin": pose.to_string()}))
}

fn propriete(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, cle, v) = (identifiant(p, "plugin")?, p.str("property")?, p.num("value")?);
    if s.plugins.tenu(id).is_none() && etages::trouver(&s.project.doc, id).is_none() {
        return Err(Error::new(Code::NotFound, format!("no live instance for plugin {id}")));
    }
    s.project.regler(|d| {
        d.changer_les_plugins(&|p| p.id == id, &mut |p| {
            let mut e = Etat::de(p).unwrap_or_else(|| Etat::interne(&p.identifier));
            e.poser(cle, v.to_string());
            p.state_xml = Some(e.brut());
        });
    });
    done(json!({"plugin": id.to_string()}))
}

fn lus(s: &mut Session, _: &R, p: &Params) -> Answer {
    if let Some(oui) = p.opt_bool("enabled")? {
        s.plugins.tout_relire = !oui;
    }
    let (gardes, relus) = s.plugins.lus;
    done(json!({"enabled": !s.plugins.tout_relire, "hits": gardes, "misses": relus}))
}
