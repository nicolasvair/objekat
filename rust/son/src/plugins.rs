//! Les plugins du projet montré. L'instance fait foi de ses réglages : le document ne les reçoit que quand il en a besoin
//! ([`Registre::capturer`]), et ne les rend à l'instance que quand il en a changé lui-même (une annulation). Un geste sur un objet ne recrée
//! jamais ses plugins.

use crate::fil;
use crate::hote::FicheDePlugin;
use crate::instance::{self, Demande, ETAT, FORME, Instance, Lu, Ouverte, REGLE};
use crate::plan::Instances;
use objekat_modele::etat::Etat;
use objekat_modele::internes;
use objekat_modele::json::Brut;
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id};
use std::cell::RefCell;
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::Arc;
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::{Duration, Instant};

/// Une instance qui n'est plus dans le projet attend d'y revenir (⌘Z, un onglet, un couper-coller) avant de se fermer.
pub const RESERVE: Duration = Duration::from_secs(20);

struct Tenu {
    quoi: Arc<Instance>,
    /// Ce qu'elle dit d'elle-même : relue quand sa latence change.
    fiche: FicheDePlugin,
    forme: bool,
    format: String,
    identifiant: String,
    /// L'état que le document et l'instance ont en commun.
    etat: Option<Brut>,
    /// Le document n'a pas encore son dernier état ; `main` : parce que quelqu'un l'a changé.
    sale: bool,
    main: bool,
    /// La description de celui qui vient d'être posé : son premier état part d'elle.
    neuf: Option<Etat>,
    /// Un effet d'Objekat que le document a réglé depuis le dernier geste.
    regle: bool,
}

impl Tenu {
    fn est(&self, p: &Plugin) -> bool {
        self.format == p.format_name && self.identifiant == p.identifier
    }

    fn ecouter(&mut self) {
        let n = self.quoi.nouvelles();
        self.sale |= n & ETAT != 0;
        self.main |= n & REGLE != 0;
        self.forme |= n & FORME != 0;
    }

    /// Vrai si sa latence, sa largeur ou sa queue ne sont plus les mêmes.
    fn relire(&mut self) -> bool {
        self.forme = false;
        let avant = std::mem::replace(&mut self.fiche, self.quoi.fiche());
        avant != self.fiche
    }
}

struct Ouvert {
    id: Id,
    demande: Demande,
    /// Ce qu'on lui a donné.
    etat: Option<Brut>,
    resultat: Result<(Instance, FicheDePlugin, Etat), String>,
}

pub struct Registre {
    tenus: HashMap<Id, Tenu>,
    /// Ceux qui restent à ouvrir, dans l'ordre du projet.
    attente: VecDeque<(Id, Demande, Option<Brut>)>,
    /// Celui que le fil principal ouvre ; faux : plus personne ne l'attend.
    en_cours: Option<(Id, bool)>,
    absents: HashMap<Id, String>,
    /// Les absents sont à redemander.
    redemander: bool,
    reserve: Vec<(Instant, Id, Tenu)>,
    frequence: f64,
    bloc: usize,
    boite: (Sender<Ouvert>, Receiver<Ouvert>),
    reveil: Option<Arc<dyn Fn() + Send + Sync>>,
    /// Ce que la lecture joue, tant que rien n'a changé.
    jouees: Option<Arc<Jouees>>,
    /// Au dernier [`Self::capturer`] : combien avaient gardé leur état, combien ont été relus.
    pub lus: (usize, usize),
    /// Tout relire à chaque fois, pour comparer.
    pub tout_relire: bool,
}

/// Les instances ouvertes, telles que la lecture les prend.
pub type Jouees = HashMap<Id, Ouverte>;

impl Default for Registre {
    fn default() -> Self {
        Self {
            tenus: HashMap::new(),
            attente: VecDeque::new(),
            en_cours: None,
            absents: HashMap::new(),
            redemander: false,
            reserve: vec![],
            frequence: 48_000.0,
            bloc: 512,
            boite: channel(),
            reveil: None,
            jouees: None,
            lus: (0, 0),
            tout_relire: false,
        }
    }
}

fn externe(p: &Plugin) -> bool {
    !p.est_contenant() && !p.est_un_repere() && p.format_name != internes::FORMAT
}

impl Registre {
    /// `f` : quelque chose s'est ouvert ou doit se fermer. Appelé d'un autre fil ; y répondre par [`Self::avancer`].
    pub fn prevenir(&mut self, f: impl Fn() + Send + Sync + 'static) {
        let f: Arc<dyn Fn() + Send + Sync> = Arc::new(f);
        instance::ecouter_les_formes(f.clone());
        self.reveil = Some(f);
    }

    /// À quoi jouer. Plus personne ne joue les instances à cet instant.
    pub fn regler(&mut self, frequence: f64, bloc: usize) {
        if (frequence, bloc) == (self.frequence, self.bloc) {
            return;
        }
        (self.frequence, self.bloc) = (frequence, bloc);
        let reserve = self.reserve.iter_mut().map(|(_, _, t)| t);
        for t in self.tenus.values_mut().chain(reserve) {
            t.quoi.preparer(frequence, bloc);
            t.relire();
        }
        self.jouees = None;
        self.attente.iter_mut().for_each(|(_, d, _)| (d.frequence, d.bloc) = (frequence, bloc));
    }

    /// Les instances suivent le projet : celles qui manquent s'ouvrent, celles qui n'y sont plus attendent un peu, et un état que le document
    /// a changé est posé.
    pub fn suivre(&mut self, doc: &Document) {
        crate::instance::tempo(doc.carte().points()[0].bpm);
        self.redemander = false;
        let mut formes = false;
        let mut voulus: HashSet<Id> = HashSet::new();
        let mut neufs: Vec<(&Plugin, bool)> = vec![];
        doc.parcourir_les_plugins(&mut |p, instrument| {
            // Deux plugins du même identifiant : le premier garde l'instance.
            let joue = externe(p) || internes::de(p).is_some_and(|i| !i.dans_le_graphe);
            if !joue || !voulus.insert(p.id) {
                return;
            }
            match self.tenus.get_mut(&p.id).filter(|t| t.est(p)) {
                None => neufs.push((p, instrument)),
                Some(t) if t.etat == p.state_xml => {}
                Some(t) => {
                    t.etat.clone_from(&p.state_xml);
                    (t.sale, t.main, t.regle) = (false, false, true);
                    match t.quoi.interne {
                        Some(i) => t.quoi.regler(&i.valeurs(Etat::de(p).as_ref())),
                        None => _ = Etat::de(p).map(|e| t.quoi.reprendre(&e)),
                    }
                    t.quoi.nouvelles();
                    formes |= t.relire();
                }
            }
        });
        let partis: Vec<Id> = self.tenus.keys().filter(|id| !voulus.contains(id)).copied().collect();
        if formes || !partis.is_empty() {
            self.jouees = None;
        }
        let fin = Instant::now() + RESERVE;
        let externes = partis.iter().filter_map(|id| Some((fin, *id, self.tenus.remove(id)?)));
        let avant = self.reserve.len();
        self.reserve.extend(externes.filter(|(_, _, t)| t.quoi.interne.is_none()));
        if self.reserve.len() > avant {
            self.revenir_dans(RESERVE);
        }
        self.attente.retain(|(id, ..)| voulus.contains(id));
        self.absents.retain(|id, _| voulus.contains(id));
        self.en_cours = self.en_cours.map(|(id, _)| (id, voulus.contains(&id)));
        for (p, instrument) in neufs {
            self.demander(p, instrument);
        }
        self.avancer();
    }

    fn demander(&mut self, p: &Plugin, instrument: bool) {
        let etat = p.state_xml.clone();
        if let Some(i) = internes::de(p) {
            let Some(quoi) = Instance::interne(i, Etat::de(p).as_ref(), self.frequence) else { return };
            self.tenir(p.id, p, Arc::new(quoi), etat);
            return;
        }
        let deja = self.absents.contains_key(&p.id)
            || self.en_cours.is_some_and(|(id, _)| id == p.id)
            || self.attente.iter().any(|(id, ..)| *id == p.id);
        if deja {
            return;
        }
        // La même, sinon une autre dans le même état.
        let la =
            |meme: bool| self.reserve.iter().position(|(_, id, t)| t.est(p) && if meme { *id == p.id } else { t.etat == etat });
        if let Some(k) = la(true).or_else(|| la(false)) {
            let (_, _, mut t) = self.reserve.remove(k);
            if t.etat != etat {
                let _ = Etat::de(p).map(|e| t.quoi.reprendre(&e));
                t.etat = etat;
            }
            t.forme = true;
            self.tenus.insert(p.id, t);
            self.jouees = None;
            return;
        }
        let demande = Demande {
            format: p.format_name.clone(),
            identifiant: p.identifier.clone(),
            nom: p.name.clone(),
            instrument,
            etat: Etat::de(p),
            frequence: self.frequence,
            bloc: self.bloc,
            hors_temps: false,
        };
        self.attente.push_back((p.id, demande, etat));
    }

    fn tenir(&mut self, id: Id, p: &Plugin, quoi: Arc<Instance>, etat: Option<Brut>) {
        let (format, identifiant) = (p.format_name.clone(), p.identifier.clone());
        let fiche = quoi.fiche();
        self.tenus.insert(
            id,
            Tenu { quoi, fiche, forme: false, format, identifiant, etat, sale: false, main: false, neuf: None, regle: true },
        );
        self.jouees = None;
    }

    /// Range ce qui s'est ouvert, ouvre le suivant, ferme ce qui a assez attendu.
    pub fn avancer(&mut self) {
        loop {
            while let Ok(o) = self.boite.1.try_recv() {
                self.ranger(o);
            }
            if self.en_cours.is_some() || !self.lancer() {
                break;
            }
        }
        for t in self.tenus.values_mut().filter(|t| t.quoi.interne.is_none()) {
            t.ecouter();
            if t.forme && t.relire() {
                self.jouees = None;
            }
        }
        let ici = Instant::now();
        self.reserve.retain(|(fin, ..)| *fin > ici);
    }

    fn revenir_dans(&self, attente: Duration) {
        if let Some(f) = self.reveil.clone() {
            std::thread::spawn(move || {
                std::thread::sleep(attente);
                f();
            });
        }
    }

    /// Une ouverture à la fois : le fil principal reste à l'écran entre deux.
    fn lancer(&mut self) -> bool {
        let Some((id, demande, etat)) = self.attente.pop_front() else { return false };
        self.en_cours = Some((id, true));
        let (vers, reveil) = (self.boite.0.clone(), self.reveil.clone());
        fil::poster(move || {
            let resultat = Instance::externe(&demande).map(|(i, e)| {
                i.nouvelles(); // ce qu'il dit en s'ouvrant n'est un geste de personne
                let fiche = i.fiche();
                (i, fiche, e)
            });
            let _ = vers.send(Ouvert { id, demande, etat, resultat });
            reveil.iter().for_each(|f| f());
        });
        true
    }

    fn ranger(&mut self, o: Ouvert) {
        let attendu = self.en_cours.take_if(|(id, _)| *id == o.id).is_some_and(|(_, voulu)| voulu);
        match o.resultat {
            Err(pourquoi) if attendu => _ = self.absents.insert(o.id, pourquoi),
            Err(_) => {}
            Ok((i, mut fiche, e)) if attendu => {
                let quoi = Arc::new(i);
                let Demande { format, identifiant, frequence, bloc, .. } = o.demande;
                if (frequence, bloc) != (self.frequence, self.bloc) {
                    quoi.preparer(self.frequence, self.bloc);
                    fiche = quoi.fiche();
                }
                let (sale, neuf) = (o.etat.is_none(), o.etat.is_none().then_some(e));
                let t =
                    Tenu { quoi, fiche, forme: false, format, identifiant, etat: o.etat, sale, main: false, neuf, regle: false };
                self.tenus.insert(o.id, t);
                self.jouees = None;
            }
            Ok(_) => {} // plus personne ne le veut
        }
    }

    /// Attend que celui-ci soit ouvert, ou ne le soit pas. Vrai : il l'est.
    pub fn attendre(&mut self, id: Id, au_plus: Duration) -> bool {
        let fin = Instant::now() + au_plus;
        while self.attend(id) {
            let Ok(o) = self.boite.1.recv_timeout(fin.saturating_duration_since(Instant::now())) else { break };
            self.ranger(o);
            self.avancer();
        }
        self.tenus.contains_key(&id)
    }

    pub fn attend(&self, id: Id) -> bool {
        self.en_cours.is_some_and(|(e, _)| e == id) || self.attente.iter().any(|(e, ..)| *e == id)
    }

    /// Combien restent à ouvrir.
    pub fn a_ouvrir(&self) -> usize {
        self.attente.len() + usize::from(self.en_cours.is_some_and(|(_, voulu)| voulu))
    }

    /// Il n'est pas sur cette machine, ou ne s'ouvre pas : le projet le garde tel quel, et le son passe sans lui.
    pub fn absent(&self, id: Id) -> Option<&str> {
        self.absents.get(&id).map(String::as_str)
    }

    /// Des plugins ont pu être installés : ceux qui manquaient sont redemandés au prochain [`Self::suivre`].
    pub fn reessayer(&mut self) {
        self.redemander = !self.absents.is_empty();
        self.absents.clear();
    }

    /// Quelqu'un a changé son état sans le dire.
    pub fn a_change(&mut self, id: Id) {
        self.tenus.get_mut(&id).into_iter().for_each(|t| t.sale = true);
    }

    pub fn a_redemander(&self) -> bool {
        self.redemander
    }

    pub fn tenu(&self, id: Id) -> Option<&Arc<Instance>> {
        self.tenus.get(&id).map(|t| &t.quoi)
    }

    /// Ce que la lecture peut jouer. La même adresse tant que rien ne s'est ouvert, fermé, ni n'a changé de latence.
    pub fn jouees(&mut self) -> Arc<Jouees> {
        let un = |(id, t): (&Id, &Tenu)| (*id, Ouverte { quoi: t.quoi.clone(), fiche: t.fiche });
        self.jouees.get_or_insert_with(|| Arc::new(self.tenus.iter().map(un).collect())).clone()
    }

    /// Met dans le document l'état de ceux qui en ont changé. Rend vrai si quelqu'un y a touché depuis la dernière fois.
    pub fn capturer(&mut self, doc: &mut Document) -> bool {
        let (mut a_lire, mut touche) = (vec![], false);
        let (tout, mut relus) = (self.tout_relire, 0);
        for (id, t) in &mut self.tenus {
            if t.quoi.interne.is_some() {
                relus += usize::from(std::mem::take(&mut t.regle) || tout);
                continue;
            }
            t.ecouter();
            t.sale |= tout;
            touche |= t.main;
            if std::mem::take(&mut t.sale) {
                a_lire.push((*id, t.quoi.clone()));
            }
            t.main = false;
        }
        relus += a_lire.len();
        self.lus = (self.tenus.len() - relus, relus);
        if a_lire.is_empty() {
            return touche;
        }
        let lus: HashMap<Id, Lu> = fil::sur(|| a_lire.into_iter().map(|(id, i)| (id, i.lire())).collect());
        let voulus = |p: &Plugin| lus.contains_key(&p.id);
        doc.changer_les_plugins(&voulus, &mut |p| {
            let Some(t) = self.tenus.get_mut(&p.id).filter(|t| t.est(p)) else { return };
            let avant = Etat::de(p);
            let mut e = avant.clone().or_else(|| t.neuf.clone()).unwrap_or_default();
            lus[&p.id].noter(&mut e, &p.identifier);
            if avant.as_ref() != Some(&e) {
                p.state_xml = Some(e.brut());
            }
            t.etat.clone_from(&p.state_xml);
        });
        self.tenus.values_mut().for_each(|t| t.neuf = None);
        touche
    }
}

/// Un rendu a ses propres instances, dans l'état que dit le document : il ne prend rien à la lecture, et ne s'entend pas d'elle.
pub fn a_un_rendu(frequence: f64, bloc: usize) -> Instances {
    let ouvertes: RefCell<HashMap<Id, Option<Ouverte>>> = RefCell::default();
    Box::new(move |p, instrument| {
        let ouvrir = || {
            let etat = Etat::de(p);
            let i = match internes::de(p) {
                Some(i) => Instance::interne(i, etat.as_ref(), frequence)?,
                None => {
                    let demande = Demande {
                        format: p.format_name.clone(),
                        identifiant: p.identifier.clone(),
                        nom: p.name.clone(),
                        instrument,
                        etat,
                        frequence,
                        bloc,
                        hors_temps: true,
                    };
                    fil::sur(|| Instance::externe(&demande)).ok()?.0
                }
            };
            Some(Ouverte::de(Arc::new(i)))
        };
        ouvertes.borrow_mut().entry(p.id).or_insert_with(ouvrir).clone()
    })
}
