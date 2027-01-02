//! Les plugins du projet montré. L'instance fait foi de ses réglages : le document ne les reçoit que quand il en a besoin
//! ([`Registre::capturer`]), et ne les rend à l'instance que quand il en a changé lui-même (une annulation). Un geste sur un objet ne recrée
//! jamais ses plugins.

use crate::fil;
use crate::hote::FicheDePlugin;
use crate::instance::{self, Demande, ETAT, FORME, Instance, Largeur, Lu, Ouverte, REGLE};
use crate::plan::Instances;
use objekat_modele::etat::Etat;
use objekat_modele::internes;
use objekat_modele::json::{Brut, Liste};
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
    instrument: bool,
    /// Ses bus à d'autres largeurs, demandés une fois.
    largeurs: HashMap<Largeur, Option<Vec<u8>>>,
    /// L'état que le document et l'instance ont en commun.
    etat: Option<Brut>,
    /// Le document n'a pas encore son dernier état.
    sale: bool,
    /// Zéro, ou le rang du dernier geste de quelqu'un : le plus haut d'un FX link donne son état aux autres.
    main: u64,
    /// Son FX link, et l'état qu'il y a partagé en dernier.
    groupe: Option<Id>,
    accord: Option<Brut>,
    /// La description de celui qui vient d'être posé : son premier état part d'elle.
    neuf: Option<Etat>,
    /// Un effet d'Objekat que le document a réglé depuis le dernier geste.
    regle: bool,
}

impl Tenu {
    fn nouveau(quoi: Arc<Instance>, fiche: FicheDePlugin, (format, identifiant): (String, String), etat: Option<Brut>) -> Self {
        Self {
            quoi,
            fiche,
            forme: false,
            format,
            identifiant,
            instrument: false,
            largeurs: HashMap::new(),
            accord: etat.clone(),
            etat,
            sale: false,
            main: 0,
            groupe: None,
            neuf: None,
            regle: false,
        }
    }

    fn est(&self, p: &Plugin) -> bool {
        self.format == p.format_name && self.identifiant == p.identifier
    }

    fn ecouter(&mut self, gestes: &mut u64) {
        let n = self.quoi.nouvelles();
        self.sale |= n & ETAT != 0;
        self.forme |= n & FORME != 0;
        if n & REGLE != 0 {
            *gestes += 1;
            self.main = *gestes;
        }
    }

    /// On vient de lui poser quelque chose : ce qu'il en dit n'est un geste de personne.
    fn on_l_a_pose(&mut self) {
        self.forme |= self.quoi.nouvelles() & FORME != 0;
    }

    fn octets(&self) -> Vec<u8> {
        octets(&self.etat)
    }

    /// Ce qu'il faut pour en ouvrir une autre comme elle.
    fn demande(&self, etat: Etat, frequence: f64, bloc: usize) -> Demande {
        Demande {
            format: self.format.clone(),
            identifiant: self.identifiant.clone(),
            nom: etat.get("name").unwrap_or_default().to_owned(),
            instrument: self.instrument,
            etat: Some(etat),
            frequence,
            bloc,
            hors_temps: false,
            en_stereo: false,
        }
    }

    /// Cette autre prend sa place. Le son change : la lecture la redemande.
    fn remplacer(&mut self, neuve: Instance) {
        neuve.nouvelles(); // ce qu'elle dit en s'ouvrant n'est un geste de personne
        self.fiche = neuve.fiche();
        self.quoi = Arc::new(neuve);
        self.largeurs.clear();
        self.forme = false;
    }

    /// Le document lui rend un autre état. Ses entrées et sorties ne changent qu'en la rouvrant.
    fn reprendre(&mut self, e: &Etat, frequence: f64, bloc: usize) {
        let voulue = e.largeur().filter(|l| !self.instrument && !l.is_empty());
        let avant = self.etat.as_ref().and_then(|e| Etat::lire(&e.lire::<String>()?)?.largeur());
        if let Some(l) = voulue.filter(|l| avant.as_ref() != Some(l) && self.quoi.bus() != *l) {
            let mut e = e.clone();
            e.poser_largeur(&l);
            let demande = self.demande(e, frequence, bloc);
            if let Ok((neuve, _)) = fil::sur(|| Instance::externe(&demande)) {
                return self.remplacer(neuve);
            }
        }
        self.quoi.reprendre(e);
    }

    /// Vrai si sa latence, sa largeur ou sa queue ne sont plus les mêmes.
    fn relire(&mut self) -> bool {
        self.forme = false;
        let avant = std::mem::replace(&mut self.fiche, self.quoi.fiche());
        avant != self.fiche
    }
}

fn octets(e: &Option<Brut>) -> Vec<u8> {
    let lu = e.as_ref().and_then(|e| Etat::lire(&e.lire::<String>()?));
    lu.map_or(vec![], |e| e.octets())
}

/// Pourquoi une largeur n'est pas prise.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refus {
    PasExterne,
    PasOuvert,
    PasSoutenue,
    /// Il disait l'accepter, et s'ouvre autrement.
    Refusee,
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
    gestes: u64,
    /// Le FX link de ceux qui restent à ouvrir.
    groupes: HashMap<Id, Id>,
    /// Ce que chaque plugin a donné aux autres de son FX link : des états, des réglages.
    pub donnes: HashMap<Id, usize>,
    pub reglages_donnes: usize,
    /// Qui a donné le sien en dernier, par FX link.
    pub meneurs: HashMap<Id, Id>,
    /// Un état vu une fois, qu'on attend de revoir pareil.
    instables: HashMap<Id, Vec<u8>>,
    /// Ceux qu'une main vient de poser : à ouvrir en stéréo s'ils l'acceptent.
    en_stereo: HashSet<Id>,
    /// Les largeurs acceptées en paroles seulement.
    refus: HashSet<(Id, Largeur)>,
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
            gestes: 0,
            groupes: HashMap::new(),
            donnes: HashMap::new(),
            reglages_donnes: 0,
            meneurs: HashMap::new(),
            instables: HashMap::new(),
            en_stereo: HashSet::new(),
            refus: HashSet::new(),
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
            let mut tenu = self.tenus.get_mut(&p.id).filter(|t| t.est(p));
            if let Some(t) = tenu.as_mut().filter(|t| t.groupe != p.link_group_id) {
                (t.groupe, t.main) = (p.link_group_id, 0);
            }
            match tenu {
                None => neufs.push((p, instrument)),
                Some(t) if t.etat == p.state_xml => {}
                Some(t) => {
                    let avant = (t.quoi.serie, t.fiche);
                    match t.quoi.interne {
                        Some(i) => t.quoi.regler(&i.valeurs(Etat::de(p).as_ref())),
                        None => _ = Etat::de(p).map(|e| t.reprendre(&e, self.frequence, self.bloc)),
                    }
                    t.etat.clone_from(&p.state_xml);
                    t.accord.clone_from(&p.state_xml);
                    (t.sale, t.main, t.regle) = (false, 0, true);
                    t.on_l_a_pose();
                    t.relire();
                    formes |= avant != (t.quoi.serie, t.fiche);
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
        self.groupes = neufs.iter().filter_map(|(p, _)| Some((p.id, p.link_group_id?))).collect();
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
                let _ = Etat::de(p).map(|e| t.reprendre(&e, self.frequence, self.bloc));
                t.etat = etat;
                t.on_l_a_pose();
            }
            t.accord.clone_from(&t.etat);
            (t.groupe, t.main, t.forme) = (p.link_group_id, 0, true);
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
            en_stereo: !instrument && self.en_stereo.remove(&p.id),
        };
        self.attente.push_back((p.id, demande, etat));
    }

    fn tenir(&mut self, id: Id, p: &Plugin, quoi: Arc<Instance>, etat: Option<Brut>) {
        let (format, identifiant) = (p.format_name.clone(), p.identifier.clone());
        let fiche = quoi.fiche();
        let t = Tenu::nouveau(quoi, fiche, (format, identifiant), etat);
        self.tenus.insert(id, Tenu { regle: true, groupe: p.link_group_id, ..t });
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
            t.ecouter(&mut self.gestes);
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
                let Demande { format, identifiant, instrument, frequence, bloc, .. } = o.demande;
                if (frequence, bloc) != (self.frequence, self.bloc) {
                    quoi.preparer(self.frequence, self.bloc);
                    fiche = quoi.fiche();
                }
                let (sale, neuf) = (o.etat.is_none(), o.etat.is_none().then_some(e));
                let t = Tenu::nouveau(quoi, fiche, (format, identifiant), o.etat);
                let groupe = self.groupes.get(&o.id).copied();
                self.tenus.insert(o.id, Tenu { sale, neuf, groupe, instrument, ..t });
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
        if let Some(t) = self.tenus.get_mut(&id) {
            t.on_l_a_pose();
            t.sale = true;
        }
    }

    pub fn a_redemander(&self) -> bool {
        self.redemander
    }

    pub fn tenu(&self, id: Id) -> Option<&Arc<Instance>> {
        self.tenus.get(&id).map(|t| &t.quoi)
    }

    /// Les prochains de ces plugins qui s'ouvriront le feront en stéréo, s'ils l'acceptent (M-LIE-08).
    pub fn ouvrir_en_stereo(&mut self, ids: impl IntoIterator<Item = Id>) {
        self.en_stereo = ids.into_iter().collect();
    }

    /// Les entrées et les sorties d'un plugin externe ouvert.
    pub fn largeur(&self, id: Id) -> Option<Largeur> {
        let t = self.tenus.get(&id).filter(|t| t.quoi.interne.is_none())?;
        Some((t.fiche.entrees_principales, t.fiche.sorties_principales))
    }

    /// Le retard qu'il prend, s'il est ouvert.
    pub fn latence(&self, id: Id) -> Option<i32> {
        self.tenus.get(&id).map(|t| t.fiche.latence)
    }

    /// Un plugin externe ouvert a de quoi lire une clé.
    pub fn lit_une_cle(&self, id: Id) -> bool {
        let externe = self.tenus.get(&id).filter(|t| t.quoi.interne.is_none());
        externe.is_some_and(|t| t.fiche.entrees > 2 || t.fiche.entrees > t.fiche.sorties)
    }

    /// Il accepte cette largeur. Il a déjà la sienne.
    pub fn accepte(&mut self, id: Id, l: Largeur) -> bool {
        self.largeur(id) == Some(l) || (!self.refus.contains(&(id, l)) && self.bus_a(id, l).is_some())
    }

    fn bus_a(&mut self, id: Id, l: Largeur) -> Option<Vec<u8>> {
        let t = self.tenus.get_mut(&id).filter(|t| t.quoi.interne.is_none())?;
        t.largeurs.entry(l).or_insert_with(|| t.quoi.variante(l)).clone()
    }

    /// Le rouvre à cette largeur, dans le même état. Vrai s'il a changé. S'il ne la prend pas, il reste comme il était, et on ne le lui
    /// redemande plus.
    pub fn elargir(&mut self, id: Id, l: Largeur) -> Result<bool, Refus> {
        let t = self.tenus.get(&id).ok_or(Refus::PasOuvert)?;
        if t.quoi.interne.is_some() {
            return Err(Refus::PasExterne);
        }
        if self.largeur(id) == Some(l) {
            return Ok(false);
        }
        if self.refus.contains(&(id, l)) {
            return Err(Refus::Refusee);
        }
        let bus = self.bus_a(id, l).ok_or(Refus::PasSoutenue)?;
        let (frequence, bloc) = (self.frequence, self.bloc);
        let t = self.tenus.get_mut(&id).expect("vu juste au-dessus");
        t.ecouter(&mut self.gestes);
        let connu = t.etat.as_ref().and_then(|e| Etat::lire(&e.lire::<String>()?)).or_else(|| t.neuf.clone());
        let connu = connu.unwrap_or_default();
        let demande = t.demande(connu.clone(), frequence, bloc);
        let Some(neuve) = fil::sur(|| t.quoi.a_cette_largeur(&demande, &connu, &bus, l)) else {
            self.refus.insert((id, l));
            return Err(Refus::Refusee);
        };
        t.remplacer(neuve);
        t.sale = true;
        self.jouees = None;
        Ok(true)
    }

    /// Ce que la lecture peut jouer. La même adresse tant que rien ne s'est ouvert, fermé, ni n'a changé de latence.
    pub fn jouees(&mut self) -> Arc<Jouees> {
        let un = |(id, t): (&Id, &Tenu)| (*id, Ouverte { quoi: t.quoi.clone(), fiche: t.fiche });
        self.jouees.get_or_insert_with(|| Arc::new(self.tenus.iter().map(un).collect())).clone()
    }

    /// Met dans le document l'état de ceux qui en ont changé. Dans un FX link, le dernier que quelqu'un a touché donne le sien aux autres et à
    /// la définition. Rend vrai si quelqu'un y a touché depuis la dernière fois.
    pub fn capturer(&mut self, doc: &mut Document) -> bool {
        self.capturer_de(doc, None).0
    }

    /// `impose` : celui-ci donne son état aux autres de son FX link, qu'on y ait touché ou non. Rend aussi qui l'a reçu.
    pub fn capturer_de(&mut self, doc: &mut Document, impose: Option<Id>) -> (bool, Vec<Id>) {
        let (mut a_lire, mut touche) = (vec![], false);
        let (tout, mut relus) = (self.tout_relire, 0);
        let mut meneurs: HashMap<Id, (u64, Id)> = HashMap::new();
        for (id, t) in &mut self.tenus {
            if t.quoi.interne.is_some() {
                relus += usize::from(std::mem::take(&mut t.regle) || tout);
                continue;
            }
            t.ecouter(&mut self.gestes);
            let rang =
                if impose == Some(*id) || self.instables.contains_key(id) { u64::MAX } else { std::mem::take(&mut t.main) };
            t.sale |= tout || rang > 0;
            touche |= rang > 0 && rang < u64::MAX;
            if let Some(g) = t.groupe.filter(|_| rang > 0) {
                let m = meneurs.entry(g).or_insert((rang, *id));
                *m = (*m).max((rang, *id));
            }
            if std::mem::take(&mut t.sale) {
                a_lire.push((*id, t.quoi.clone()));
            }
        }
        relus += a_lire.len();
        self.lus = (self.tenus.len() - relus, relus);
        if a_lire.is_empty() {
            return (touche, vec![]);
        }
        let mut lus: HashMap<Id, Lu> = fil::sur(|| a_lire.into_iter().map(|(id, i)| (id, i.lire())).collect());

        // Ceux d'un FX link dont le meneur a changé, et qui n'ont pas son état.
        meneurs.retain(|_, (rang, id)| {
            let (Some(t), Some(l)) = (self.tenus.get(id), lus.get(id)) else { return false };
            !l.octets().is_empty() && (*rang == u64::MAX || l.octets() != t.octets())
        });
        self.meneurs.extend(meneurs.iter().map(|(g, (_, m))| (*g, *m)));
        let mut a_poser = vec![];
        for (id, t) in self.tenus.iter().filter(|_| !meneurs.is_empty()) {
            let Some((_, m)) = t.groupe.and_then(|g| meneurs.get(&g)).filter(|(_, m)| m != id) else { continue };
            let (lui, voulu) = (&self.tenus[m], lus[m].octets());
            let pareil = lus.get(id).map_or_else(|| t.octets() == voulu, |l| l.octets() == voulu);
            if !pareil && (&lui.format, &lui.identifiant) == (&t.format, &t.identifiant) {
                a_poser.push((*id, *m, t.quoi.clone()));
            }
        }
        if !a_poser.is_empty() {
            let etat = |m: &Id| {
                let mut e = Etat::default();
                lus[m].noter(&mut e, "");
                e
            };
            let etats: HashMap<Id, Etat> = a_poser.iter().map(|(_, m, _)| (*m, etat(m))).collect();
            let poser = |(id, m, i): &(Id, Id, Arc<Instance>)| {
                i.reprendre(&etats[m]);
                (*id, i.lire())
            };
            let relus: Vec<(Id, Lu)> = fil::sur(|| a_poser.iter().map(poser).collect());
            lus.extend(relus);
        }
        let mut donneurs = HashSet::new();
        for (id, m, _) in &a_poser {
            donneurs.insert(*m);
            self.instables.remove(id);
            self.tenus.get_mut(id).into_iter().for_each(Tenu::on_l_a_pose);
        }

        meneurs.values().for_each(|(_, m)| _ = self.instables.remove(m));
        donneurs.into_iter().for_each(|m| *self.donnes.entry(m).or_default() += 1);
        let menes: HashSet<Id> = meneurs.values().map(|(_, m)| *m).collect();
        let mut definitions: HashMap<Id, (bool, Brut)> = HashMap::new();
        doc.changer_les_plugins(&|p| lus.contains_key(&p.id), &mut |p| {
            let Some(t) = self.tenus.get_mut(&p.id).filter(|t| t.est(p)) else { return };
            let avant = Etat::de(p);
            let mut e = avant.clone().or_else(|| t.neuf.clone()).unwrap_or_default();
            lus[&p.id].noter(&mut e, &p.identifier);
            if avant.as_ref() != Some(&e) {
                p.state_xml = Some(e.brut());
            }
            t.etat.clone_from(&p.state_xml);
            if t.accord.is_none() || t.groupe.is_some_and(|g| meneurs.contains_key(&g)) {
                t.accord.clone_from(&t.etat);
            }
            if let (Some(d), Some(e)) = (p.link_group_id, &p.state_xml) {
                let mene = menes.contains(&p.id);
                if mene || !definitions.contains_key(&d) {
                    definitions.insert(d, (mene, e.clone()));
                }
            }
        });
        // La définition suit le meneur ; neuve, elle prend le premier état qui vient.
        for l in doc.fx_links.iter_mut().filter(|_| !definitions.is_empty()) {
            suivre_les_membres(&mut l.plugins, &definitions);
        }
        self.tenus.values_mut().for_each(|t| t.neuf = None);
        (touche, a_poser.into_iter().map(|(id, ..)| id).collect())
    }

    /// Règle un plugin externe, et ceux qui lui sont liés.
    pub fn poser(&mut self, id: Id, rang: i32, valeur: f32) {
        let Some(t) = self.tenus.get_mut(&id) else { return };
        t.ecouter(&mut self.gestes);
        t.quoi.poser(rang, valeur);
        self.gestes += 1;
        (t.main, t.sale) = (self.gestes, true);
        t.on_l_a_pose();
        let (groupe, format, identifiant) = (t.groupe, t.format.clone(), t.identifiant.clone());
        let pareil = |t: &Tenu| groupe.is_some() && t.groupe == groupe && t.format == format && t.identifiant == identifiant;
        for (_, t) in self.tenus.iter_mut().filter(|(k, t)| **k != id && pareil(t)) {
            t.ecouter(&mut self.gestes);
            t.quoi.poser(rang, valeur);
            (t.sale, t.main) = (true, 0);
            t.on_l_a_pose();
            self.reglages_donnes += 1;
        }
    }

    /// Un état changé sans que le plugin l'ait dit : vrai s'il est resté le même depuis la dernière fois qu'on l'a demandé, et diffère de celui
    /// qu'il partageait. Rien : il n'en diffère pas.
    pub fn stable(&mut self, id: Id) -> Option<bool> {
        let t = self.tenus.get(&id).filter(|t| t.groupe.is_some() && t.quoi.interne.is_none())?;
        let ici = t.quoi.octets();
        if ici.is_empty() || ici == octets(&t.accord) {
            self.instables.remove(&id);
            return None;
        }
        Some(self.instables.insert(id, ici.clone()).is_some_and(|avant| avant == ici))
    }

    /// Pour les essais : la taille de l'état de référence de chaque plugin lié, et ceux qu'on attend de revoir.
    pub fn references(&self) -> (HashMap<Id, usize>, Vec<Id>) {
        let lies = self.tenus.iter().filter(|(_, t)| t.groupe.is_some() && t.quoi.interne.is_none());
        (lies.map(|(id, t)| (*id, octets(&t.accord).len())).collect(), self.instables.keys().copied().collect())
    }
}

fn suivre_les_membres(c: &mut Liste<Plugin>, etats: &HashMap<Id, (bool, Brut)>) {
    for d in c.iter_mut() {
        if let Some((_, e)) = etats.get(&d.id).filter(|(mene, _)| *mene || d.state_xml.is_none()) {
            d.state_xml = Some(e.clone());
        }
        d.series_mut().iter_mut().for_each(|s| suivre_les_membres(s, etats));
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
                        en_stereo: false,
                    };
                    fil::sur(|| Instance::externe(&demande)).ok()?.0
                }
            };
            Some(Ouverte::de(Arc::new(i)))
        };
        ouvertes.borrow_mut().entry(p.id).or_insert_with(ouvrir).clone()
    })
}
