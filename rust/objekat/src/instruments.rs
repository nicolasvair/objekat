//! Les instruments d'un clip MIDI ou d'un groupe. Noms, textes et réponses sont ceux de l'app Swift (`Commands+Plugins.swift`).

use crate::chaines::dire;
use crate::commands::{Answer, done, identifiant};
use crate::gestes::refus_motive;
use crate::objets::impossible;
use crate::plugins::{choisir, installer, nouveau};
use crate::projet::id as neuf_id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::{Refus, chaines};
use objekat_modele::{Id, Objet, branches};
use serde_json::{Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "instrument.set",
            summary: "Sets the virtual instrument of a MIDI clip or of a GROUP (it plays the notes of the empty MIDI clips below it, a recorded take included), or of a MIDI input's chain (its `host_id`, @see input.host). With several branches, `branch` says which; without it, the first empty one, else the first. Replaces the instrument there, the branch keeps its effects.",
            params: const {
                &[
                    p("id", "uuid", true, "Target MIDI clip, group or MIDI input host."),
                    p("branch", "int", false, "Branch (0 = first) of several instruments."),
                    p("identifier", "string", false, "Exact identifier."),
                    p("name", "string", false, "Name, failing an identifier."),
                    p("format", "string", false, "Format to settle ties."),
                ]
            },
            undo: Undo::Handled,
            run: poser,
        },
        Command {
            name: "instrument.add",
            summary: "Adds an instrument BESIDE those of a MIDI clip or a group: all of them receive its notes and each goes through a branch of its own, at 0 dB, an ordinary parallel block at the head of the chain (`plugin.set_voice`, `plugin.move` … act on it): `instrument.list` names it. The first one is `instrument.set`. Answers `instruments` (in order).",
            params: const {
                &[
                    p("id", "uuid", true, "Target MIDI clip or group."),
                    p("identifier", "string", false, "Exact identifier."),
                    p("name", "string", false, "Name, failing an identifier."),
                    p("format", "string", false, "Format to settle ties."),
                ]
            },
            undo: Undo::Handled,
            run: ajouter,
        },
        Command {
            name: "instrument.toggle",
            summary: "Enables or bypasses ONE instrument of a MIDI clip or a group (the others of a parallel set keep playing). Answers `enabled`.",
            params: const { &[p("id", "uuid", true, "Target MIDI clip or group."), p("plugin", "uuid", true, "The instrument.")] },
            undo: Undo::Handled,
            run: allumer,
        },
        Command {
            name: "instrument.list",
            summary: "The instruments of a MIDI clip, a group or a MIDI input's chain, in order (several play in parallel). `branches`: the instrument of each branch, null where the slot is empty; `block`: their parallel block, null with one branch.",
            params: const { &[p("id", "uuid", true, "Target MIDI clip, group or MIDI input host.")] },
            undo: Undo::None,
            run: lister,
        },
        Command {
            name: "instrument.remove",
            summary: "Removes the virtual instrument from a MIDI clip, a group or a MIDI input's chain (its `host_id`). `plugin` removes only that one of several instruments played in parallel; without it, all go. Their branches stay, empty (the branch itself goes with `plugin.set_voice`).",
            params: const {
                &[
                    p("id", "uuid", true, "Target MIDI clip, group or MIDI input host."),
                    p("plugin", "uuid", false, "One instrument of several."),
                ]
            },
            undo: Undo::Handled,
            run: retirer,
        },
    ]
}

fn inconnu(message: String) -> Error {
    Error::new(Code::NotFound, message)
}

/// L'objet qui peut jouer des notes.
fn le_joueur<'a>(s: &'a Session, id: Id, quoi: &str) -> Result<&'a Objet, Error> {
    let o = s.project.doc.trouver(id).filter(|o| o.est_midi() || o.est_groupe());
    o.ok_or_else(|| inconnu(format!("unknown {quoi}: {id}")))
}

const PARTOUT: &str = "MIDI clip, group or MIDI input host";

fn permis(s: &Session, id: Id) -> Result<(), Error> {
    chaines::refus_d_instrument(&s.project.doc, id, None).map_or(Ok(()), |f| Err(refus_motive(Refus::GroupeInstrument(f))))
}

fn sien(s: &Session, id: Id, plugin: Id) -> Result<(), Error> {
    let la = s.project.doc.trouver(id).is_some_and(|o| o.instruments().iter().any(|p| p.id == plugin));
    if la { Ok(()) } else { Err(inconnu(format!("no such instrument on it: {plugin}"))) }
}

fn poser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    le_joueur(s, id, PARTOUT)?;
    let (t, branche) = (choisir(s, p)?, p.opt_int("branch")?);
    let n = branches::par_branche(le_joueur(s, id, PARTOUT)?).len();
    let dite = branche.map(|b| {
        let la = usize::try_from(b).ok().filter(|b| *b < n);
        la.ok_or_else(|| Error::new(Code::BadParams, format!("no such branch: {b} (of {n})")))
    });
    let branche = dite.transpose()?;
    permis(s, id)?;
    let i = nouveau(&t);
    let pose = i.id;
    let doc = chaines::poser_l_instrument(&s.project.doc, id, i, branche, &mut neuf_id);
    installer(s, &t, pose, doc)?;
    let o = le_joueur(s, id, PARTOUT)?;
    let v = dire(s, o.instruments().iter().filter(|p| p.id == pose));
    done(json!({"id": id.to_string(), "instrument": v[0]}))
}

fn ajouter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, quoi) = (identifiant(p, "id")?, "MIDI clip or group");
    le_joueur(s, id, quoi)?;
    let t = choisir(s, p)?;
    permis(s, id)?;
    let i = nouveau(&t);
    let pose = i.id;
    let doc = chaines::ajouter_l_instrument(&s.project.doc, id, i, &mut neuf_id);
    installer(s, &t, pose, doc).map_err(|_| impossible("the instrument was not added (refused here)"))?;
    done(json!({"id": id.to_string(), "instruments": dire(s, le_joueur(s, id, quoi)?.instruments().iter())}))
}

fn allumer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, plugin) = (identifiant(p, "id")?, identifiant(p, "plugin")?);
    sien(s, id, plugin)?;
    let etat = |s: &Session| {
        let o = s.project.doc.trouver(id);
        o.and_then(|o| o.instruments().iter().find(|p| p.id == plugin)).is_some_and(|p| p.is_enabled)
    };
    if s.plugins.absent(plugin).is_none() {
        let oui = !etat(s);
        s.project.faire(|d| {
            let mut d = d.clone();
            d.changer_les_plugins(&|p| p.id == plugin, &mut |p| p.is_enabled = oui);
            Ok::<_, Error>(d)
        })?;
    }
    done(json!({"plugin": plugin.to_string(), "enabled": etat(s)}))
}

fn lister(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let o = s.project.doc.trouver(id);
    let branches: Vec<Value> =
        o.map(branches::par_branche).into_iter().flatten().map(|p| p.map(|p| p.id.to_string()).into()).collect();
    done(json!({
        "id": id.to_string(),
        "block": o.and_then(Objet::bloc_des_instruments).map(|b| b.id.to_string()),
        "branches": branches,
        "instruments": dire(s, o.into_iter().flat_map(|o| o.instruments().iter())),
    }))
}

fn retirer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let tous: Vec<Id> = le_joueur(s, id, PARTOUT)?.instruments().iter().map(|p| p.id).collect();
    if tous.is_empty() {
        return Err(impossible("no instrument to remove"));
    }
    let ceux = if p.0.contains_key("plugin") {
        let un = identifiant(p, "plugin")?;
        sien(s, id, un)?;
        vec![un]
    } else {
        tous
    };
    s.project.faire(|d| Ok::<_, Error>(chaines::oter_les_instruments(d, id, &ceux, &mut neuf_id)))?;
    done(json!({"id": id.to_string()}))
}
