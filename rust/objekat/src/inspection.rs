//! Ce que le moteur joue, comparé à ce que dit le projet ; et les fenêtres de plugins verrouillées. Noms, textes et réponses sont ceux de
//! l'app Swift (`ChainAudit.swift`, `SendMarkerAudit.swift`).

use crate::chaines::la_chaine;
use crate::commands::{Answer, done, identifiant};
use crate::etages::hote;
use crate::largeurs::cote;
use crate::mesures::{ce_qui_joue, sa_chaine};
use crate::objets::identifiants;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_modele::document::Place;
use objekat_modele::image::EffetImage;
use objekat_modele::json::Brut;
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id, Objet};
use objekat_son::effets::{Effet, Sorte};
use serde_json::{Value, json};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    vec![
        Command {
            name: "debug.engine_chain",
            summary: "DEBUG. The engine's REAL chain of a host (object, stem or Main), nested, as the compile laid it: `chain` = [{index, role, type, enabled, instance, key?, mode?, branches?}] in list order. `role` is fader, windowFade, send, `pick` (a channel choice written on a cable: `mode` left / right / sum), `fold_in` / `fold_out` (the halves of a one-input plugin's fold, `mode` left / right / sum), fx (any plugin with a model key), gain (a branch's end gain), parallel (its `branches` are lists of the same shape), channel_mode (the audio file's own choice) or other. What a scenario reads to prove WHERE the compile put a pick against the plugin it feeds. Reads only; call it after `wait_idle`.",
            params: const { &[p("id", "uuid", true, "The host: an object, a stem or the Main.")] },
            undo: Undo::None,
            run: chaine_jouee,
        },
        Command {
            name: "debug.chain_audit",
            summary: "DIAGNOSTIC: compares a host's chain in the MODEL with the one the ENGINE laid — keyed plugins and parallel blocks, branch by branch. `differences` empty = in step; otherwise one sentence each (an orphan node, a branch too many, a plugin in another series, a key laid twice). Every compile writes the same lines to the diagnostic journal (`AUDIT chaîne`).",
            params: const { &[p("host", "uuid", true, "Carrying object or stem.")] },
            undo: Undo::None,
            run: comparer,
        },
        Command {
            name: "debug.send_marker_audit",
            summary: "DEBUG. The audit of send markers (docs/plan_sends_rework.md, INC 2): reads the model and answers `violations` [{host, path, rule}] — `orphan` (a marker with no send), `duplicate` (two markers for one aux), `nested` (inside a parallel block or a bin), `on_stem`, `in_instruments`, and `phantom` (an entry with no plugin identity that is neither a block nor a marker: what a marker becomes when a copy rebuilds it as a plugin) — plus `markers` (how many, top level) and `ok`. The scenario asserts `ok` after every phase. Reads only.",
            params: &[],
            undo: Undo::None,
            run: reperes,
        },
        Command {
            name: "plugin.editor_locks",
            summary: "The LOCKED editor windows: `editor` (the id of the plugin, ARA source or image effect), `kind` (plugin, ara, image; null = it no longer exists and is not saved), `host`, `x`, `y` (top-left corner, macOS screen coordinates) and `open` (it reopens with the project).",
            params: &[],
            undo: Undo::None,
            run: verrous,
        },
        Command {
            name: "plugin.editor_lock",
            summary: "Locks or unlocks an editor window, as its padlock does: Esc and f + H pass over it and it keeps its place. Opens no window. Outside the undo. Answers like plugin.editor_locks.",
            params: const {
                &[
                    p("editor", "uuid", true, "The plugin, ARA source plugin or image effect."),
                    p("locked", "bool", true, "Lock or unlock."),
                    p("x", "double", false, "Left edge; needed to lock when the window is not open."),
                    p("y", "double", false, "TOP edge (y up); likewise."),
                    p("open", "bool", false, "Whether it reopens with the project, when no window is open (default true)."),
                ]
            },
            undo: Undo::None,
            run: verrouiller,
        },
        Command {
            name: "plugin.isolation",
            summary: "What the isolated plugins are doing: `mode`, `hosts` (process ids), `falls` (hosts lost), `not_answering` (`request`, `name`, `seconds`), and by plugin id `isolated`, `opening`, `off`, `alive`, `silent_blocks`, `latency`. `stop`: switches off the plugin of that `request`. `restart`: another chance to one that is off.",
            params: const {
                &[
                    p("stop", "int", false, "A `request` of `not_answering`."),
                    p("restart", "uuid", false, "A plugin that is off."),
                ]
            },
            undo: Undo::None,
            run: isolation,
        },
        Command {
            name: "debug.isolation_menu",
            summary: "The « Isolate » line of a plugin card's right click, `menu`: null when there is none (another mode, a built-in), else `name`, `on`, `refusal`.",
            params: const {
                &[p("host", "uuid", true, "The object, stem or input that carries it."), p("plugin", "uuid", true, "The plugin.")]
            },
            undo: Undo::None,
            run: menu_d_isolation,
        },
        Command {
            name: "debug.escape",
            summary: "Presses a BARE Esc as the timeline would once the chords and the modes in progress have had their say: deselects, back to the arrow tool, every solo off, recording zones disarmed — and, only when NO solo was on and a plugin window is open, closes every plugin editor INSTEAD of deselecting (the next Esc deselects). Answers `had_solo` (before the press) and `closed_editors`.",
            params: const {
                &[
                    p(
                        "windows_open",
                        "bool",
                        false,
                        "Pretend a plugin window is open or not (headless opens none); absent = the real state.",
                    ),
                    p(
                        "open_editors",
                        "array",
                        false,
                        "Pretend the editors of these plugins (uuids) are the ones open: the locked ones do not count. Ignored with `windows_open`.",
                    ),
                ]
            },
            undo: Undo::None,
            run: echap,
        },
    ]
}

// La chaîne jouée

fn chaine_jouee(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "id")?;
    let plan = ce_qui_joue(s);
    let c = sa_chaine(&plan, hote(s, id).id);
    let c = c.ok_or_else(|| Error::new(Code::NotFound, format!("no engine chain for {id}")))?;
    let mut noms = HashMap::new();
    s.project.doc.parcourir_les_plugins(&mut |p, _| _ = noms.insert(p.id, p.identifier.as_str()));
    done(json!({"chain": dire(c, &noms)}))
}

fn dire(c: &[Effet], noms: &HashMap<Id, &str>) -> Vec<Value> {
    let mut out: Vec<Value> = vec![];
    for e in c {
        let mut un = |role: &str, sorte: &str, cle: Option<Id>, plus: Value| {
            let mut v = json!({"index": out.len(), "role": role, "type": sorte, "enabled": true, "instance": instance(e)});
            if let Some(id) = cle {
                v["key"] = id.to_string().into();
            }
            plus.as_object().into_iter().flatten().for_each(|(k, x)| v[k] = x.clone());
            out.push(v);
        };
        let nom = |id: Option<Id>| id.and_then(|id| noms.get(&id).copied()).unwrap_or_default();
        match &e.sorte {
            Sorte::Canal(k) => {
                un(if e.id.is_some() { "pick" } else { "channel_mode" }, "pick", e.id, json!({"mode": cote(*k)}));
            }
            Sorte::Parallele(voies) => {
                un("parallel", "rack", e.id, json!({"branches": voies.iter().map(|v| dire(v, noms)).collect::<Vec<_>>()}));
            }
            Sorte::Repere(_) => un("send", "mark", None, Value::Null),
            Sorte::Plugin(b) => {
                let (entrees, sorties) = (b.quoi.fiche.entrees, b.quoi.fiche.sorties);
                let pli = json!({"mode": cote(b.repli)});
                // Un choix de canal juste avant : rien à replier.
                let choisi =
                    matches!(c.iter().take_while(|x| !std::ptr::eq(*x, e)).last(), Some(x) if matches!(x.sorte, Sorte::Canal(_)));
                if b.quoi.quoi.interne.is_none() && entrees == 1 && !choisi {
                    un("fold_in", "fold", None, pli.clone());
                }
                un("fx", nom(e.id), e.id, Value::Null);
                if b.quoi.quoi.interne.is_none() && entrees == 1 && sorties <= 1 {
                    un("fold_out", "fold", None, pli);
                }
            }
            Sorte::Gain(_) | Sorte::Compresseur(_) if e.id.is_some() => un("fx", nom(e.id), e.id, Value::Null),
            Sorte::Gain(_) | Sorte::Compresseur(_) => un("gain", "gain", None, Value::Null),
        }
    }
    out
}

/// La même tant que le plugin n'est pas rouvert. Un effet sans instance est son identifiant.
fn instance(e: &Effet) -> String {
    match (&e.sorte, e.id) {
        (Sorte::Plugin(b), _) => format!("{:p}", Arc::as_ptr(&b.quoi.quoi)),
        (_, Some(id)) => id.to_string(),
        _ => format!("{e:p}"),
    }
}

/// Une chaîne réduite à ses plugins et à ses branches.
#[derive(Clone, Debug, PartialEq)]
enum Maillon {
    Seul(Id),
    Branches(Id, Vec<Vec<Maillon>>),
}

impl Maillon {
    fn id(&self) -> Id {
        let (Self::Seul(id) | Self::Branches(id, _)) = self;
        *id
    }

    fn sorte(&self) -> &'static str {
        if matches!(self, Self::Seul(_)) { "plugin" } else { "parallel block" }
    }
}

fn du_projet(c: &[Plugin], tetes: &[Plugin], absent: &dyn Fn(Id) -> bool) -> Vec<Maillon> {
    let mut out = vec![];
    for p in c.iter().filter(|p| p.send_marker.is_none() && p.channel_pick.is_none()) {
        if let Some(r) = &p.rack {
            let mut tetes = tetes.chunks(1);
            let voie = |(i, v): (usize, &_)| {
                let a_lui = r.instrument_slots.as_ref().is_some_and(|s| s.get(i) == Some(&true));
                let tete = if a_lui { tetes.next().unwrap_or_default() } else { &[] };
                [du_projet(tete, &[], absent), du_projet(v, &[], absent)].concat()
            };
            out.push(Maillon::Branches(p.id, r.voices.iter().map(|v| &v[..]).enumerate().map(voie).collect()));
        } else if let Some(b) = &p.fx_block {
            out.extend(du_projet(&b.plugins, tetes, absent));
        } else if !absent(p.id) {
            out.push(Maillon::Seul(p.id));
        }
    }
    out
}

fn du_moteur(c: &[Effet]) -> Vec<Maillon> {
    let un = |e: &Effet| {
        let id = e.id?;
        match &e.sorte {
            Sorte::Canal(_) => None,
            Sorte::Parallele(voies) => Some(Maillon::Branches(id, voies.iter().map(|v| du_moteur(v)).collect())),
            _ => Some(Maillon::Seul(id)),
        }
    };
    c.iter().filter_map(un).collect()
}

fn court(id: Id) -> String {
    id.to_string()[..8].into()
}

fn compter(c: &[Maillon], n: &mut BTreeMap<String, (Id, usize)>) {
    for m in c {
        n.entry(m.id().to_string()).or_insert((m.id(), 0)).1 += 1;
        if let Maillon::Branches(_, voies) = m {
            voies.iter().for_each(|v| compter(v, n));
        }
    }
}

/// Ce qui diffère du projet au moteur, une phrase chacun.
fn ecarts(projet: &[Maillon], moteur: &[Maillon]) -> Vec<String> {
    let (mut des_deux, mut out) = ([BTreeMap::new(), BTreeMap::new()], vec![]);
    compter(projet, &mut des_deux[0]);
    compter(moteur, &mut des_deux[1]);
    let [p, m] = des_deux;
    out.extend(p.values().filter(|v| v.1 > 1).map(|(id, n)| format!("model: key {} appears {n} times", court(*id))));
    ecarts_de_serie(projet, moteur, "root", &mut out);
    let seuls = m.iter().filter(|(k, _)| !p.contains_key(*k));
    out.extend(seuls.map(|(_, (id, _))| format!("engine: orphan node {} (not in the model)", court(*id))));
    out.extend(m.values().filter(|v| v.1 > 1).map(|(id, n)| format!("engine: key {} laid {n} times", court(*id))));
    out
}

fn ecarts_de_serie(p: &[Maillon], m: &[Maillon], ou: &str, out: &mut Vec<String>) {
    if !p.iter().map(Maillon::id).eq(m.iter().map(Maillon::id)) {
        let noms = |c: &[Maillon]| c.iter().map(|m| court(m.id())).collect::<Vec<_>>().join(" ");
        return out.push(format!("{ou}: model [{}] ≠ engine [{}]", noms(p), noms(m)));
    }
    for (a, b) in p.iter().zip(m) {
        let ici = court(a.id());
        match (a, b) {
            (Maillon::Branches(_, x), Maillon::Branches(_, y)) => {
                if x.len() != y.len() {
                    out.push(format!("{ou}/{ici}: model {} branches ≠ engine {}", x.len(), y.len()));
                }
                let paires = x.iter().zip(y).enumerate();
                paires.for_each(|(i, (x, y))| ecarts_de_serie(x, y, &format!("{ou}/{ici}#{}", i + 1), out));
            }
            (Maillon::Seul(_), Maillon::Seul(_)) => {}
            _ => out.push(format!("{ou}: {ici} is a {} in the model, a {} in the engine", a.sorte(), b.sorte())),
        }
    }
}

fn comparer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "host")?;
    let (h, plan) = (hote(s, id), ce_qui_joue(s));
    let (chaine, jouee) = la_chaine(s, h)
        .ok()
        .zip(sa_chaine(&plan, h.id))
        .ok_or_else(|| Error::new(Code::NotFound, format!("no chain to compare for {id}")))?;
    let tetes = s.project.doc.trouver(h.id).map_or(&[][..], |o| o.instruments());
    // Un plugin que cette machine n'a pas n'est que dans le projet, exprès (M-PLG-12).
    let absent = |id| s.plugins.absent(id).is_some();
    let branches = chaine.iter().any(Plugin::est_le_bloc_des_instruments);
    let projet = if branches {
        du_projet(chaine, tetes, &absent)
    } else {
        [du_projet(tetes, &[], &absent), du_projet(chaine, &[], &absent)].concat()
    };
    done(json!({"host": id.to_string(), "differences": ecarts(&projet, &du_moteur(jouee))}))
}

// Les repères d'envoi

#[derive(Default)]
struct Releve {
    fautes: Vec<(Id, String, &'static str)>,
    reperes: usize,
}

/// Une entrée qui n'est ni un plugin, ni un bloc, ni un repère : ce que laisse une copie qui a perdu un repère.
fn fantome(p: &Plugin) -> bool {
    p.identifier.is_empty() && p.format_name.is_empty() && !p.est_contenant()
}

fn porte_un_choix(p: &Plugin) -> bool {
    p.channel_pick.is_some() || p.series().iter().any(|s| s.iter().any(porte_un_choix))
}

impl Releve {
    /// `connus` : les aux où l'objet envoie ; aucun pour un stem.
    fn serie(&mut self, c: &[Plugin], h: Id, ou: &str, tete: bool, connus: Option<&HashSet<Id>>, vus: &mut HashSet<Id>) {
        let (mut choix, mut repere) = (false, false);
        for (i, p) in c.iter().enumerate() {
            let ici = format!("{ou}[{i}]");
            let mut faute = |regle| self.fautes.push((h, ici.clone(), regle));
            if p.channel_pick.is_some() {
                if choix || repere {
                    faute("pick_order");
                }
                choix = true;
                continue;
            }
            if let Some(m) = &p.send_marker {
                repere = true;
                match connus {
                    None => faute("on_stem"),
                    Some(_) if !tete => faute("nested"),
                    Some(l) if !l.contains(&m.aux_id) => faute("orphan"),
                    Some(_) if !vus.insert(m.aux_id) => faute("duplicate"),
                    Some(_) => {}
                }
                self.reperes += usize::from(tete && connus.is_some());
                continue;
            }
            (choix, repere) = (false, false);
            if fantome(p) {
                faute("phantom");
            }
            if let Some(r) = &p.rack {
                for (v, voie) in r.voices.iter().enumerate() {
                    self.serie(voie, h, &format!("{ici}.rack.voices[{v}]"), false, connus, vus);
                }
            } else if let Some(b) = &p.fx_block {
                self.serie(&b.plugins, h, &format!("{ici}.fxBlock.plugins"), false, connus, vus);
            }
        }
    }

    fn objet(&mut self, o: &Objet) {
        let connus: HashSet<Id> = o.sends.iter().map(|e| e.aux_id).collect();
        self.serie(&o.plugins, o.id, "plugins", true, Some(&connus), &mut HashSet::new());
        for (i, p) in o.instruments().iter().enumerate() {
            let regle = match p {
                p if p.send_marker.is_some() => "in_instruments",
                p if porte_un_choix(p) => "pick_in_instruments",
                p if fantome(p) => "phantom",
                _ => continue,
            };
            self.fautes.push((o.id, format!("instruments[{i}]"), regle));
        }
        for (j, e) in o.sends.iter().enumerate() {
            for (k, p) in e.plugins.iter().enumerate() {
                let regle = match p {
                    p if p.send_marker.is_some() => Some("in_send_plugins"),
                    p if porte_un_choix(p) => Some("pick_in_send_chain"),
                    p if p.est_contenant() => Some("send_chain_not_leaf"),
                    p if fantome(p) => Some("phantom"),
                    _ => None,
                };
                let lie = p.link_group_id.is_some() || p.detached_link_group_id.is_some();
                for regle in regle.into_iter().chain(lie.then_some("send_plugin_linked")) {
                    self.fautes.push((o.id, format!("sends[{j}].plugins[{k}]"), regle));
                }
            }
        }
    }
}

fn reperes(s: &mut Session, _: &R, _: &Params) -> Answer {
    let doc = &s.project.doc;
    let mut r = Releve::default();
    doc.parcourir(&mut |o| r.objet(o));
    doc.stems.iter().for_each(|t| r.serie(&t.plugins, t.id, "plugins", true, None, &mut HashSet::new()));
    let plugins: usize = doc.items.iter().flat_map(|o| o.sends.iter()).map(|e| e.plugins.len()).sum();
    let lies: Vec<String> =
        r.fautes.iter().filter(|f| f.2 == "send_plugin_linked").map(|(h, ou, _)| format!("{h}:{ou}")).collect();
    let fautes: Vec<Value> = r.fautes.iter().map(|(h, ou, r)| json!({"host": h.to_string(), "path": ou, "rule": r})).collect();
    done(
        json!({"ok": fautes.is_empty(), "markers": r.reperes, "send_plugins": plugins, "linked_send_plugins": lies, "violations": fautes}),
    )
}

// Les fenêtres verrouillées

/// Tout ce qui peut avoir une fenêtre à lui : de quelle sorte, et chez qui.
fn fenetres(doc: &Document) -> HashMap<Id, (&'static str, Id)> {
    let mut out = HashMap::new();
    let plugins = |c: &[Plugin], h: Id, out: &mut HashMap<_, _>| {
        Plugin::parcourir(c, &mut |p| {
            if !p.est_contenant() && p.send_marker.is_none() && p.channel_pick.is_none() {
                out.insert(p.id, ("plugin", h));
            }
        });
    };
    doc.parcourir(&mut |o| {
        let chaines = [&o.plugins[..], o.instruments()].into_iter().chain(o.sends.iter().map(|e| &e.plugins[..]));
        chaines.for_each(|c| plugins(c, o.id, &mut out));
        if let Some(a) = &o.ara_source {
            out.insert(a.plugin.id, ("ara", o.id));
        }
        EffetImage::feuilles(&o.video_effects, &mut |e| _ = e.id.map(|id| out.insert(id, ("image", o.id))));
    });
    doc.stems.iter().for_each(|t| plugins(&t.plugins, t.id, &mut out));
    if let Some(c) = &doc.input_chains {
        c.audio.values().for_each(|c| plugins(&c.plugins, c.host_id, &mut out));
        for c in c.midi.values() {
            plugins(&c.plugins, c.host_id, &mut out);
            c.instrument.iter().for_each(|i| plugins(std::slice::from_ref(&**i), c.host_id, &mut out));
        }
    }
    out
}

fn dire_les_verrous(s: &Session) -> Answer {
    let doc = &s.project.doc;
    let la = fenetres(doc);
    let un = |(cle, v): (&String, &Brut)| {
        let v: Place = v.lire()?;
        let quoi = Id::parse(cle).and_then(|id| la.get(&id));
        Some(
            json!({"editor": cle, "kind": quoi.map(|q| q.0), "host": quoi.map(|q| q.1.to_string()), "x": v.x, "y": v.y, "open": v.open}),
        )
    };
    done(json!({"locks": doc.editor_locks.iter().filter_map(un).collect::<Vec<_>>()}))
}

fn verrous(s: &mut Session, _: &R, _: &Params) -> Answer {
    dire_les_verrous(s)
}

fn verrouiller(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, oui) = (identifiant(p, "editor")?, p.bool("locked")?);
    let cle = id.to_string();
    if !oui {
        if s.project.doc.editor_locks.contains_key(&cle) {
            s.project.regler(|d| _ = d.editor_locks.remove(&cle));
        }
        return dire_les_verrous(s);
    }
    if !fenetres(&s.project.doc).contains_key(&id) {
        return Err(Error::new(Code::NotFound, format!("unknown editor: {id}")));
    }
    let coin = p.opt_num("x")?.zip(p.opt_num("y")?);
    let (x, y) = coin.ok_or_else(|| Error::new(Code::BadParams, "x and y are needed: the window is not open"))?;
    let place = Place { x, y, open: p.opt_bool("open")?.unwrap_or(true), reste: Default::default() };
    s.project.regler(|d| _ = d.editor_locks.insert(cle, Brut::de(&place)));
    dire_les_verrous(s)
}

/// Un solo est la première chose qu'Échap quitte ; sans lui, elle ferme les fenêtres de plugins et garde la sélection, ou la vide.
fn echap(s: &mut Session, _: &R, p: &Params) -> Answer {
    let avait = !s.solo.rien();
    let ouvertes = match p.opt_bool("windows_open")? {
        None if p.0.contains_key("open_editors") => {
            let verrous = &s.project.doc.editor_locks;
            identifiants(p, "open_editors")?.iter().any(|id| !verrous.contains_key(&id.to_string()))
        }
        dit => dit.unwrap_or(false),
    };
    let ferme = ouvertes && !avait;
    if !ferme {
        s.project.selection.vider();
    }
    s.solo = Default::default();
    done(json!({"had_solo": avait, "closed_editors": ferme}))
}

// L'isolation : elle vient à l'étape G

fn isolation(s: &mut Session, _: &R, p: &Params) -> Answer {
    p.opt_int("stop")?;
    if let Some(id) = crate::commands::opt_identifiant(p, "restart")? {
        return Err(Error::new(Code::InvalidState, format!("{id} is not off")));
    }
    done(
        json!({"mode": s.ecoute.autre.isolation, "hosts": [], "falls": 0, "not_answering": [], "isolated": [], "opening": [], "off": [],
        "alive": {}, "silent_blocks": {}, "latency": {}}),
    )
}

fn menu_d_isolation(_: &mut Session, _: &R, p: &Params) -> Answer {
    identifiant(p, "host")?;
    identifiant(p, "plugin")?;
    done(json!({"menu": null}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_differs_from_the_project_to_the_engine_is_said() {
        let id = |n| Id([n; 16]);
        let seul = |n| Maillon::Seul(id(n));
        let bloc = |v: &[&[Maillon]]| Maillon::Branches(id(9), v.iter().map(|v| v.to_vec()).collect());
        let projet = [seul(1), bloc(&[&[seul(2)], &[]])];
        assert_eq!(ecarts(&projet, &projet), Vec::<String>::new());
        assert_eq!(
            ecarts(&projet, &[seul(1), bloc(&[&[seul(2), seul(3)]])]),
            [
                "root/09090909: model 2 branches ≠ engine 1",
                "root/09090909#1: model [02020202] ≠ engine [02020202 03030303]",
                "engine: orphan node 03030303 (not in the model)"
            ]
        );
        assert_eq!(ecarts(&[seul(1), seul(1)], &[seul(1)])[0], "model: key 01010101 appears 2 times");
        assert_eq!(ecarts(&[seul(9)], &[bloc(&[])]), ["root: 09090909 is a plugin in the model, a parallel block in the engine"]);
    }
}
