//! Les plugins : chercher ceux de la machine, en poser, lire et régler leurs paramètres. Noms, textes et réponses sont ceux de l'app Swift
//! (`Commands+Plugins.swift`).

use crate::commands::{Answer, done, identifiant};
use crate::contenu;
use crate::etages::{hote, nom, regler_l_etage};
use crate::objets::{borne, impossible};
use crate::projet::id as neuf;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Event, Param, Params, Progress, Registry, Step, Task, Undo};
use objekat_edition::chaines::{FEUILLES_SEULES, PLEINE};
use objekat_edition::envois::CAPACITE;
use objekat_edition::etages::{self, Hote};
use objekat_edition::reglages;
use objekat_edition::routes::{self, Monde};
use objekat_modele::courbes::Parametre;
use objekat_modele::etat::{Etat, base64};
use objekat_modele::internes::{self, en_decibels};
use objekat_modele::objet::{Plugin, Somme};
use objekat_modele::{Document, Id};
use objekat_son::catalogue::{self, Type};
use objekat_son::plan::valeur_d_une_courbe;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

type R = Registry<Session>;

/// Ce qu'un envoi refuse.
pub const SEULS: &str = "a send takes plain plugins only (no instrument, parallel block, FX link or send)";

/// Ce qu'on attend une ouverture, quand c'est une main qui pose.
const PATIENCE: Duration = Duration::from_secs(3);

/// Les plugins qu'on peut poser : ceux d'Objekat, puis ce que la dernière recherche a trouvé.
#[derive(Default)]
pub struct Catalogue {
    externes: Option<Vec<Type>>,
    recherche: Option<Recherche>,
}

struct Recherche {
    job: u64,
    suivi: Arc<Mutex<Suivi>>,
}

#[derive(Default)]
struct Suivi {
    dits: usize,
    total: usize,
    dernier: Option<String>,
    fini: Option<Vec<Type>>,
}

fn fichier() -> PathBuf {
    objekat_systeme::app_folder().join("plugins.json")
}

/// L'app et les essais n'ont pas le même catalogue ; un essai n'écrit rien chez la personne.
fn garder(l: &[Type]) {
    let ligne = |t: &Type| json!({"name": t.nom, "manufacturer": t.fabricant, "identifier": t.identifiant, "format": t.format, "instrument": t.instrument, "ara": t.ara});
    let texte = json!({"version": 1, "plugins": l.iter().map(ligne).collect::<Vec<_>>()}).to_string();
    let _ = std::fs::create_dir_all(objekat_systeme::app_folder());
    if let Err(e) = crate::projet::write_atomically(&fichier(), texte.as_bytes()) {
        eprintln!("plugins.json: {e}");
    }
}

fn relire() -> Vec<Type> {
    let lu: Value = std::fs::read(fichier()).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    let mot = |v: &Value, k: &str| v[k].as_str().unwrap_or_default().to_owned();
    let un = |v: &Value| Type {
        nom: mot(v, "name"),
        fabricant: mot(v, "manufacturer"),
        identifiant: mot(v, "identifier"),
        format: mot(v, "format"),
        instrument: v["instrument"] == true,
        ara: v["ara"] == true,
    };
    lu["plugins"].as_array().map(|l| l.iter().map(un).collect()).unwrap_or_default()
}

impl Catalogue {
    /// Lu la première fois qu'on en a besoin.
    fn tous(&mut self) -> impl Iterator<Item = Type> + '_ {
        let externes = self.externes.get_or_insert_with(relire);
        catalogue::internes().chain(externes.iter().cloned())
    }

    pub fn cherche(&self) -> bool {
        self.recherche.is_some()
    }

    fn oublier(&mut self, t: &Type) {
        if let Some(l) = &mut self.externes {
            l.retain(|e| (&e.identifiant, &e.format) != (&t.identifiant, &t.format));
        }
    }
}

/// La recherche a fini : le catalogue est le sien, et les absents sont redemandés.
pub fn finir(s: &mut Session) {
    let suivi = s.catalogue.recherche.as_ref().map(|r| r.suivi.clone());
    let Some(suivi) = suivi else { return };
    let mut suivi = suivi.lock().unwrap_or_else(|e| e.into_inner());
    let Some(l) = suivi.fini.take() else { return };
    let job = s.catalogue.recherche.take().expect("vue juste au-dessus").job;
    garder(&l);
    let dit = json!({"plugin_count": l.len() + catalogue::internes().count(), "scanned": suivi.total,
        "progress": {"told": suivi.dits, "ordered": true, "last_name": suivi.dernier}});
    s.catalogue.externes = Some(l);
    s.jobs.finish(job, Ok(dit));
    s.plugins.reessayer();
    s.suivre_les_plugins();
}

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    const PLUGIN: Param = p("plugin", "uuid", true, "Target plugin.");
    vec![
        Command {
            name: "plugin.scan",
            summary: "Starts the scan of the installed plugins. Returns a job_id.",
            params: &[],
            undo: Undo::None,
            run: chercher,
        },
        Command {
            name: "plugin.list_available",
            summary: "Catalogue of the scanned plugins (run plugin.scan if it is empty).",
            params: const {
                &[
                    p("filter", "string", false, "Keep only the names/manufacturers holding this text."),
                    p("instruments_only", "bool", false, "Keep only the instruments (default false)."),
                ]
            },
            undo: Undo::None,
            run: disponibles,
        },
        Command {
            name: "plugin.list",
            summary: "FX chain of a host (a timeline object OR a stem).",
            params: const { &[p("host", "uuid", true, "Object or stem carrying the chain.")] },
            undo: Undo::None,
            run: lister,
        },
        Command {
            name: "plugin.add",
            summary: "Adds a plugin at the end of a host's chain.",
            params: const {
                &[
                    p("host", "uuid", true, "Receiving object or stem."),
                    p("identifier", "string", false, "Exact identifier (see plugin.list_available)."),
                    p("name", "string", false, "Failing an identifier: the first plugin whose name matches."),
                    p("format", "string", false, "Format to settle ties (AudioUnit, VST3, TracktionInternal…)."),
                ]
            },
            undo: Undo::Handled,
            run: poser,
        },
        Command {
            name: "plugin.get_params",
            summary: "Automatable parameters of a live instance (read from the engine).",
            params: const { &[PLUGIN] },
            undo: Undo::None,
            run: |s, _, p| {
                let id = identifiant(p, "plugin")?;
                let l: Vec<Value> = boutons(s, id, true).iter().enumerate().map(|(i, b)| b.dire(i)).collect();
                done(json!({"plugin": id.to_string(), "count": l.len(), "params": l}))
            },
        },
        Command {
            name: "plugin.set_param",
            summary: "Writes a parameter of a live instance (by index). On a gain stage (0 gain dB, 1 pan, 2 mute) the write takes one undo point.",
            params: const {
                &[
                    PLUGIN,
                    p("index", "int", true, "Parameter index (see plugin.get_params)."),
                    p("value", "number", true, "New value, within [min, max]."),
                ]
            },
            undo: Undo::None,
            run: regler,
        },
        Command {
            name: "plugin.get_state",
            summary: "The LIVE binary state (chunk, standard base64) of an external plugin instance, read off the engine — what a save or an undo snapshot would freeze, and the only place a setting the host cannot see (a Pro-Q 4 band's \"Spectral\" switch) exists at all. The way to check two members of an FX link agree: their chunks are equal. `invalid_state` for a built-in plugin or an instance not loaded yet.",
            params: const {
                &[
                    p("plugin", "uuid", true, "Target plugin instance."),
                    p("include_chunk", "bool", false, "false to answer only the size (default true)."),
                ]
            },
            undo: Undo::None,
            run: etat,
        },
    ]
}

fn inconnu(message: String) -> Error {
    Error::new(Code::NotFound, message)
}

fn chercher(s: &mut Session, _: &R, _: &Params) -> Answer {
    if s.catalogue.cherche() {
        return Err(impossible("a scan is already running"));
    }
    let job = s.jobs.begin("plugin.scan");
    let suivi: Arc<Mutex<Suivi>> = Arc::default();
    s.catalogue.recherche = Some(Recherche { job, suivi: suivi.clone() });
    let reveil = s.events.clone();
    std::thread::spawn(move || {
        let tenir = || suivi.lock().unwrap_or_else(|e| e.into_inner());
        let l = catalogue::chercher(|nom, _, total| {
            let mut t = tenir();
            (t.dits, t.total, t.dernier) = (t.dits + 1, total, Some(nom.into()));
        });
        tenir().fini = Some(l);
        reveil.map(|r| r.send(Event::Woken));
    });
    done(json!({"job_id": format!("job-{job}")}))
}

fn disponibles(s: &mut Session, _: &R, p: &Params) -> Answer {
    let filtre = p.opt_str("filter")?.map(str::to_lowercase);
    let instruments = p.opt_bool("instruments_only")?.unwrap_or(false);
    let garde = |t: &Type| {
        let dit = |f: &String| t.nom.to_lowercase().contains(f) || t.fabricant.to_lowercase().contains(f);
        (t.instrument || !instruments) && filtre.as_ref().is_none_or(dit)
    };
    let un = |t: Type| {
        json!({"name": t.nom, "manufacturer": t.fabricant, "identifier": t.identifiant, "format": t.format,
            "is_instrument": t.instrument, "ara": t.ara})
    };
    let l: Vec<Value> = s.catalogue.tous().filter(garde).map(un).collect();
    done(json!({"count": l.len(), "plugins": l, "scanning": s.catalogue.cherche()}))
}

/// La chaîne que cet hôte porte, et ses instruments si c'est un objet.
fn chaine(doc: &Document, h: Hote) -> Option<(&[Plugin], Option<&[Plugin]>)> {
    let o = doc.trouver(h.id);
    match h.envoi {
        Some(aux) => o?.sends.iter().find(|e| e.aux_id == aux).map(|e| (&e.plugins[..], None)),
        None => match o {
            Some(o) => Some((&o.plugins, Some(o.instruments()))),
            None => doc.stems.iter().find(|s| s.id == h.id).map(|s| (&s.plugins[..], None)),
        },
    }
}

/// Ce qu'une liste de plugins dit en plus : la clé de chacun, et si elle compte ; s'il manque sur cette machine.
pub fn completer(s: &Session, v: &mut Value, cles: Option<&HashMap<Id, Option<&'static str>>>, source: &HashMap<Id, Id>) {
    match v {
        Value::Array(l) => l.iter_mut().for_each(|v| completer(s, v, cles, source)),
        Value::Object(o) if o.contains_key("identifier") => {
            let id = o.get("id").and_then(Value::as_str).and_then(Id::parse);
            if let Some(id) = id.filter(|_| o.contains_key("gain_stage")) {
                if s.plugins.absent(id).is_some() {
                    o.insert("absent".into(), true.into());
                }
                if let Some(cles) = cles {
                    let cle = source.get(&id).map(|de| {
                        let refus = cles.get(&id).copied().flatten();
                        json!({"source": de.to_string(), "active": refus.is_none(), "reason": refus})
                    });
                    o.insert("sidechain".into(), cle.into());
                }
            }
            for dedans in ["voices", "plugins"] {
                if let Some(v) = o.get_mut(dedans) {
                    completer(s, v, cles, source);
                }
            }
        }
        _ => {}
    }
}

fn lister(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "host")?;
    let (doc, h) = (&s.project.doc, hote(s, id));
    let (plugins, instruments) = chaine(doc, h).ok_or_else(|| inconnu(format!("unknown host: {id}")))?;
    let (monde, routes) = (Monde::de(doc), routes::routes(doc));
    let plan = monde.plan(&routes);
    let (mut refus, mut source) = (HashMap::new(), HashMap::new());
    for (i, r) in routes.iter().enumerate() {
        if let Some(plugin) = r.plugin {
            source.insert(plugin, r.source);
            refus.insert(plugin, plan.refus.get(&i).map(|r| r.mot()));
        }
    }
    let dire = |l: &[Plugin]| {
        let mut v: Value = l.iter().map(contenu::plugin).collect::<Vec<_>>().into();
        completer(s, &mut v, Some(&refus), &source);
        v
    };
    let mut reponse =
        json!({"host": id.to_string(), "is_stem": doc.stems.iter().any(|b| b.id == h.id), "plugins": dire(plugins)});
    if let Some(aux) = h.envoi {
        reponse["is_send_chain"] = true.into();
        (reponse["sender"], reponse["aux"]) = (h.id.to_string().into(), aux.to_string().into());
    }
    if let Some(l) = instruments {
        reponse["instruments"] = dire(l);
    }
    done(reponse)
}

/// Une entrée du catalogue, par son identifiant exact, sinon par son nom. Un Audio Unit se nomme aussi comme les vieux catalogues :
/// `AudioUnit:Effects/aufx,lpas,appl`.
pub fn choisir(s: &mut Session, p: &Params) -> Result<Type, Error> {
    let format = p.opt_str("format")?;
    let tous: Vec<Type> = s.catalogue.tous().filter(|t| format.is_none_or(|f| t.format == f)).collect();
    if let Some(id) = p.opt_str("identifier")? {
        let court = id.strip_prefix("AudioUnit:").and_then(|i| i.rsplit('/').next());
        let la = tous.into_iter().find(|t| t.identifiant == id || court == Some(&t.identifiant));
        return la.ok_or_else(|| inconnu(format!("plugin not in the catalogue: '{id}' (run plugin.scan?)")));
    }
    let nom = p.opt_str("name")?.ok_or_else(|| Error::new(Code::BadParams, "'identifier' or 'name' required"))?;
    let voulu = nom.to_lowercase();
    let exact = tous.iter().find(|t| t.nom.to_lowercase() == voulu);
    let la = exact.or_else(|| tous.iter().find(|t| t.nom.to_lowercase().contains(&voulu))).cloned();
    la.ok_or_else(|| inconnu(format!("no plugin named '{nom}' in the catalogue ({} entries)", s.catalogue.tous().count())))
}

fn poser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "host")?;
    let h = hote(s, id);
    if s.project.doc.trouver(h.id).is_some_and(|o| o.est_image()) {
        return Err(impossible("a video's picture makes no sound: it has no plugin chain"));
    }
    let n = chaine(&s.project.doc, h).ok_or_else(|| inconnu(format!("unknown host: {id}")))?.0.len();
    let t = choisir(s, p)?;
    if h.envoi.is_some() {
        let pourquoi = |m: String, raison: &str| Err(impossible(&m).with(json!({"reason": raison})));
        if t.instrument || t.ara {
            return pourquoi(SEULS.into(), FEUILLES_SEULES);
        }
        if n >= CAPACITE {
            return pourquoi(format!("the send's chain is full ({CAPACITE} plugins)"), PLEINE);
        }
    }
    let plugin = nouveau(&t);
    let pose = plugin.id;
    let doc = etages::ajouter(&s.project.doc, h, plugin).ok_or_else(|| inconnu(format!("unknown host: {id}")))?;
    installer(s, &t, pose, doc)?;
    let (_, pose) = etages::trouver(&s.project.doc, pose).ok_or_else(|| ne_s_ouvre_pas(&t))?;
    done(json!({"host": nom(h), "plugin": contenu::plugin(pose)}))
}

fn ne_s_ouvre_pas(t: &Type) -> Error {
    Error::new(Code::EngineError, format!("the engine could not instantiate '{}'", t.nom))
}

/// Un plugin neuf, tel qu'une main le pose.
pub fn nouveau(t: &Type) -> Plugin {
    let mut plugin = Plugin::nouveau(neuf(), &t.nom, &t.fabricant, &t.format, &t.identifiant);
    plugin.mono_fold = Some(Somme::Somme); // ce que lit une entrée mono
    if t.format == internes::FORMAT {
        plugin.state_xml = Some(Etat::interne(&t.identifiant).brut()); // les externes le reçoivent de leur instance
    }
    plugin
}

/// `doc` est le projet avec ce plugin en plus. S'il ne s'ouvre pas, rien n'a changé.
pub fn installer(s: &mut Session, t: &Type, pose: Id, doc: Document) -> Result<(), Error> {
    if t.ara {
        return Err(impossible(&format!("'{}' is an ARA plugin: not available in this version yet", t.nom)));
    }
    if t.format == internes::FORMAT {
        internes::trouver(&t.identifiant).ok_or_else(|| ne_s_ouvre_pas(t))?;
        return s.project.faire(|_| Ok::<_, Error>(doc));
    }
    let avant = s.project.doc.clone();
    let lien = etages::trouver(&doc, pose).and_then(|(_, p)| p.link_group_id);
    let mut poses = vec![pose];
    doc.parcourir_les_plugins(&mut |p, _| poses.extend((lien.is_some() && p.link_group_id == lien).then_some(p.id)));
    s.plugins.ouvrir_en_stereo(poses);
    s.project.faire(|_| Ok::<_, Error>(doc))?;
    s.suivre_les_plugins();
    s.plugins.attendre(pose, PATIENCE);
    if s.plugins.absent(pose).is_none() {
        return Ok(());
    }
    s.catalogue.oublier(t);
    // Dans un lot, ce qui précède reste.
    if s.edit.is_some() {
        s.project.reprendre(avant)
    } else {
        s.project.doc = avant
    }
    Err(ne_s_ouvre_pas(t))
}

/// Un réglage tel que l'app le montre.
struct Bouton {
    nom: String,
    id: String,
    valeur: f32,
    bas: f32,
    haut: f32,
    texte: String,
    points: usize,
    ou: Ou,
}

/// Où sa valeur se range : dans l'état que garde le document, ou dans le plugin lui-même.
enum Ou {
    Etat(&'static str),
    Plugin(i32),
}

impl Bouton {
    fn dire(&self, i: usize) -> Value {
        json!({"index": i, "name": self.nom, "value": self.valeur, "min": self.bas, "max": self.haut, "display": self.texte,
            "curve_points": self.points, "param_id": self.id})
    }
}

/// Les réglages d'un plugin du projet. Aucun s'il n'est pas chargé.
fn boutons(s: &Session, id: Id, textes: bool) -> Vec<Bouton> {
    let doc = &s.project.doc;
    let Some((h, p)) = le_plugin(doc, id) else { return vec![] };
    let objet = doc.trouver(h);
    let points = |parametre: &str| {
        let sa = |c: &&_| {
            let c: &objekat_modele::courbes::Courbe = c;
            c.param.parametre() == Parametre::Plugin(id, parametre)
        };
        objet.and_then(|o| o.automation.iter().find(sa)).map(|c| &c.points).filter(|p| !p.is_empty())
    };
    let nombre = |id: &str| points(id).map_or(0, |p| p.len());
    // Sous une courbe, un réglage se lit où est la tête ; celui d'un plugin externe s'y trouve déjà.
    let tete = s.ecoute.position() - objet.filter(|o| !o.is_infinite).map_or(0.0, |o| o.start_time);
    let ici = |id: &str, v: f32, (bas, haut)| points(id).map_or(v, |p| valeur_d_une_courbe(p, tete).clamp(bas, haut));
    let etat = Etat::de(p);
    if let Some(i) = internes::de(p) {
        let un = |r: &'static internes::Reglage| {
            let v = ici(r.id, r.valeur(etat.as_ref()), (r.bas, r.haut));
            Bouton {
                nom: r.nom.into(),
                id: r.id.into(),
                valeur: v,
                bas: r.bas,
                haut: r.haut,
                texte: r.texte(v),
                points: nombre(r.id),
                ou: Ou::Etat(r.propriete),
            }
        };
        return i.montres().map(un).collect();
    }
    let Some(la) = s.plugins.tenu(id) else { return vec![] };
    // Le dosage est à Objekat, pas au plugin.
    let dosage = |nom: &str, id: &str, propriete, defaut| {
        let v = etat.as_ref().and_then(|e| e.nombre(propriete)).unwrap_or(defaut);
        let v = ici(id, v, (0.0, 1.0));
        let texte = internes::decibels(en_decibels(v), 1, -100.0);
        Bouton {
            nom: nom.into(),
            id: id.into(),
            valeur: v,
            bas: 0.0,
            haut: 1.0,
            texte,
            points: nombre(id),
            ou: Ou::Etat(propriete),
        }
    };
    let mut l = vec![dosage("Dry Level", "dry level", "dry", 0.0), dosage("Wet Level", "wet level", "wet", 1.0)];
    let mut vus: HashMap<String, usize> = HashMap::new();
    for r in la.reglages(textes) {
        let nom = if r.nom.is_empty() { "Unnamed".to_owned() } else { r.nom };
        let n = vus.entry(nom.clone()).or_default();
        *n += 1;
        let id = r.rang.to_string();
        l.push(Bouton {
            nom: if *n > 1 { format!("{nom} ({n})") } else { nom },
            points: nombre(&id),
            id,
            valeur: r.valeur,
            bas: 0.0,
            haut: 1.0,
            texte: r.texte,
            ou: Ou::Plugin(r.rang),
        });
    }
    l
}

/// Un plugin, instruments compris, et l'objet ou le stem qui le porte.
pub fn le_plugin(doc: &Document, id: Id) -> Option<(Id, &Plugin)> {
    if let Some((h, p)) = etages::trouver(doc, id) {
        return Some((h.id, p));
    }
    let mut la = None;
    doc.parcourir(&mut |o| {
        Plugin::parcourir(o.instruments(), &mut |p| la = la.or((p.id == id && !p.est_contenant()).then_some((o.id, p))));
    });
    la
}

fn regler(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, rang, demande) = (identifiant(p, "plugin")?, p.int("index")?, p.num("value")?);
    let l = boutons(s, id, false);
    let la = usize::try_from(rang).ok().and_then(|i| l.get(i));
    let b = la.ok_or_else(|| inconnu(format!("unknown parameter {rang} ({} available)", l.len())))?;
    let (garde, nom) = ((demande as f32).clamp(b.bas, b.haut), b.id.clone());
    match b.ou {
        _ if etages::trouver(&s.project.doc, id).is_some_and(|(_, e)| e.visage_gain().is_some()) => {
            regler_l_etage(s, id, rang as usize, garde)?;
        }
        Ou::Plugin(k) => {
            s.plugins.poser(id, k, garde);
            s.project.modifie = true;
        }
        Ou::Etat(propriete) => {
            // Le dosage d'un plugin externe s'écrit dans son état : d'abord, le dernier.
            s.capture();
            s.project.regler(|d| {
                etages::sur_les_lies(d, id, &mut |p| {
                    let mut e = Etat::de(p).unwrap_or_else(|| Etat::interne(&p.identifier));
                    e.poser(propriete, garde.to_string());
                    p.state_xml = Some(e.brut());
                });
            });
        }
    }
    if let Some(h) = le_plugin(&s.project.doc, id).map(|(h, _)| h) {
        reglages::toucher_un_plugin(&mut s.project.doc, h, id, &nom);
    }
    let mut reponse = json!({"plugin": id.to_string(), "index": rang, "value": garde});
    borne(&mut reponse, "value", Some(demande), garde.into(), 1e-4);
    done(reponse)
}

fn etat(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, entier) = (identifiant(p, "plugin")?, p.opt_bool("include_chunk")?.unwrap_or(true));
    let octets = s.plugins.tenu(id).filter(|i| i.interne.is_none()).map(|i| i.octets()).filter(|o| !o.is_empty());
    let octets = octets.ok_or_else(|| {
        impossible(&format!("no readable state for {id} (built-in, not loaded yet, or the unit refuses its state)"))
    })?;
    let mut reponse = json!({"plugin": id.to_string(), "size": octets.len()});
    if entier {
        reponse["state"] = base64(&octets).into();
    }
    done(reponse)
}

/// La réponse d'une ouverture, rendue quand tous les plugins du projet sont là, ou ne le seront pas.
struct Ouverture(Option<Value>);

impl Task<Session> for Ouverture {
    fn advance(&mut self, s: &mut Session, _: &R, _: Instant) -> Progress {
        if s.plugins.a_ouvrir() > 0 {
            return Progress::Until(None);
        }
        Progress::Done(Ok(self.0.take().unwrap_or_default()))
    }
}

pub fn quand_ils_sont_la(s: &mut Session, reponse: Value) -> Answer {
    s.suivre_les_plugins();
    if s.plugins.a_ouvrir() == 0 { done(reponse) } else { Ok(Step::Wait(Box::new(Ouverture(Some(reponse))))) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objekat_modele::json::Brut;
    use objekat_modele::objet::Plugin;
    use std::path::Path;

    fn ask(s: &mut Session, name: &str, params: Value) -> Result<Value, Error> {
        match Registry::new(crate::commands::all()).execute(s, name, &Params::of(&json!({"params": params})))? {
            Step::Done(v) => Ok(v),
            Step::Wait(_) => panic!("{name} answers at once"),
        }
    }

    fn with_a_stem() -> (Session, String) {
        let mut s = Session::new("en", false, Path::new(""));
        let id = ask(&mut s, "stem.add", json!({"name": "a"})).unwrap()["id"].as_str().unwrap().to_owned();
        (s, id)
    }

    #[test]
    fn a_built_in_effect_is_laid_set_and_undone() {
        let (s, host) = &mut with_a_stem();
        let e = ask(s, "plugin.add", json!({"host": host, "identifier": "nope"})).unwrap_err();
        assert_eq!((e.code, e.message.as_str()), (Code::NotFound, "plugin not in the catalogue: 'nope' (run plugin.scan?)"));
        let v = ask(s, "plugin.add", json!({"host": host, "identifier": "reverb", "format": internes::FORMAT})).unwrap();
        let id = v["plugin"]["id"].as_str().unwrap().to_owned();
        assert_eq!(
            etages::trouver(&s.project.doc, Id::parse(&id).unwrap()).and_then(|(_, p)| Etat::de(p)),
            Some(Etat::interne("reverb"))
        );
        let before = ask(s, "plugin.get_params", json!({"plugin": id})).unwrap();
        ask(s, "plugin.set_param", json!({"plugin": id, "index": 0, "value": 0.75})).unwrap();
        let after = ask(s, "plugin.get_params", json!({"plugin": id})).unwrap();
        assert_eq!((&after["params"][0]["value"], &after["params"][1]), (&json!(0.75), &before["params"][1]));
        assert_eq!(ask(s, "plugin.get_state", json!({"plugin": id})).unwrap_err().code, Code::InvalidState);
        ask(s, "edit.undo", json!({})).unwrap();
        while s.project.doc.stems.iter().any(|b| b.id.to_string() == *host && !b.plugins.is_empty()) {
            ask(s, "edit.undo", json!({})).unwrap();
        }
    }

    /// M-PLG : un plugin absent de la machine garde sa place et ses réglages, et n'est remplacé par rien.
    #[test]
    fn a_missing_plugin_is_said_and_kept_as_it_was() {
        let (s, host) = &mut with_a_stem();
        let mut p = Plugin::nouveau(neuf(), "Gone", "Nobody", "VST3", "/nowhere/Gone.vst3");
        let id = p.id;
        p.state_xml = Some(Etat::lire("<PLUGIN type=\"vst\" state=\"abc\" custom=\"kept\"/>").unwrap().brut());
        let kept: Option<Brut> = p.state_xml.clone();
        let stem = s.project.doc.stems.iter().position(|b| b.id.to_string() == *host).unwrap();
        s.project.doc.stems[stem].plugins = vec![p].into();
        s.suivre_les_plugins();
        assert!(!s.plugins.attendre(id, PATIENCE));
        assert!(s.plugins.absent(id).is_some());
        let v = ask(s, "plugin.list", json!({"host": host})).unwrap();
        assert_eq!((&v["plugins"][0]["absent"], &v["plugins"][0]["name"]), (&json!(true), &json!("Gone")));
        assert_eq!(ask(s, "plugin.get_params", json!({"plugin": id.to_string()})).unwrap()["count"], 0);
        s.capture();
        assert_eq!(s.project.doc.stems[stem].plugins[0].state_xml, kept);
    }
}
