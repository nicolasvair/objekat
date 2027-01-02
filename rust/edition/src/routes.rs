//! Les envois et les clés de sidechain : qui atteint qui, ce qui fermerait une boucle, et dans quel ordre calculer (M-MIX-17 à 22, 28, 29).
//!
//! Une boucle se juge entre les éléments d'un même niveau (M-MIX-20) : ceux du projet, ou ceux d'un groupe. Un stem passe après ce qu'il
//! contient, un aux après les sons de son stem et de ce qui y mène, le lecteur d'une clé ou d'un envoi après sa source. Les envois et les
//! clés sont admis un par un, dans l'ordre du projet ; celui qui fermerait une boucle est refusé.

use crate::arbre::modifier;
use objekat_modele::courbes::Parametre;
use objekat_modele::json::Liste;
use objekat_modele::objet::{Envoi, Plugin};
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

/// Un envoi à ce niveau ne s'entend pas.
pub const SILENCE: f32 = -60.0;

/// Pourquoi un envoi ou une clé ne passe pas ; le mot est celui du fichier et de l'API.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Raison {
    SourceInconnue,
    HoteInconnu,
    Lui,
    /// La source contient celui qui la lirait.
    Contient,
    SourceAux,
    SourceMain,
    Boucle,
    PasUnAux,
    SourceStem,
    AutreStem,
    /// D'un aux vers un groupe de son niveau.
    AuxDescend,
}

impl Raison {
    pub fn mot(self) -> &'static str {
        match self {
            Self::SourceInconnue => "unknownSource",
            Self::HoteInconnu => "unknownHost",
            Self::Lui => "selfSource",
            Self::Contient => "ancestorSource",
            Self::SourceAux => "auxSource",
            Self::SourceMain => "mainSource",
            Self::Boucle => "cycle",
            Self::PasUnAux => "hostNotAux",
            Self::SourceStem => "stemSource",
            Self::AutreStem => "outOfStem",
            Self::AuxDescend => "auxDescends",
        }
    }

    pub fn lire(mot: &str) -> Option<Self> {
        let toutes = [
            Self::SourceInconnue,
            Self::HoteInconnu,
            Self::Lui,
            Self::Contient,
            Self::SourceAux,
            Self::SourceMain,
            Self::Boucle,
            Self::PasUnAux,
            Self::SourceStem,
            Self::AutreStem,
            Self::AuxDescend,
        ];
        toutes.into_iter().find(|r| r.mot() == mot)
    }

    fn est_une_boucle(self) -> bool {
        matches!(self, Self::Boucle | Self::Contient | Self::AuxDescend)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sorte {
    Son,
    Groupe,
    Aux,
    Stem,
    Main,
}

/// `parent` et `stem` : des rangs dans [`Monde::noeuds`]. Seul un élément de premier niveau a un stem ; sans stem, c'est le Main.
struct Noeud {
    id: Id,
    sorte: Sorte,
    parent: Option<usize>,
    stem: Option<usize>,
}

/// Un envoi, ou la clé d'un plugin.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Route {
    pub source: Id,
    /// L'aux qui reçoit, ou l'objet ou le stem qui porte le plugin.
    pub hote: Id,
    /// Le plugin qui lit la clé ; aucun : c'est un envoi.
    pub plugin: Option<Id>,
}

/// La même avant et après un geste : une clé qui change de source reste celle de son plugin.
pub type Lien = (Id, Id);

impl Route {
    pub fn lien(&self) -> Lien {
        (self.plugin.unwrap_or(self.source), self.hote)
    }
}

/// Un élément du projet tel qu'un test ou [`Monde::de`] le décrit.
pub struct Element {
    pub id: Id,
    pub sorte: Sorte,
    pub parent: Option<Id>,
    pub stem: Option<Id>,
}

/// Le projet vu par les envois.
pub struct Monde {
    noeuds: Vec<Noeud>,
    rang: HashMap<Id, usize>,
}

/// « `unite` après `apres` », au même niveau.
#[derive(Clone, Copy)]
struct Arete {
    unite: usize,
    apres: usize,
    poids: i64,
}

/// Ce que les envois et les clés du projet imposent, chacun admis ou refusé.
pub struct Plan<'m> {
    monde: &'m Monde,
    aretes: Vec<Arete>,
    pub refus: BTreeMap<usize, Raison>,
}

/// L'ordre de calcul, pour le moteur : qui attend combien d'autres.
#[derive(Debug, Default)]
pub struct Rangs {
    /// Ceux qui attendent au moins un autre, et tout stem qui donne ou lit une clé.
    pub unites: HashMap<Id, i64>,
    /// Par route : le rang de ce qui la lit, s'il n'est pas nul.
    pub lecteurs: BTreeMap<usize, i64>,
    /// Les sources de clé : −1 pour un objet, le rang du stem sinon.
    pub prises: HashMap<Id, i64>,
}

impl Monde {
    pub fn de(doc: &Document) -> Self {
        fn voir(liste: &[Arc<Objet>], parent: Option<usize>, out: &mut Vec<(Noeud, Option<Id>)>) {
            for o in liste {
                let sorte = match o.kind {
                    Genre::Groupe(_) => Sorte::Groupe,
                    Genre::Aux(_) => Sorte::Aux,
                    _ => Sorte::Son,
                };
                let ici = out.len();
                out.push((Noeud { id: o.id, sorte, parent, stem: None }, o.stem_id.filter(|_| parent.is_none())));
                voir(o.enfants(), Some(ici), out);
            }
        }
        let mut vus = vec![];
        voir(&doc.items, None, &mut vus);
        let stem = |(i, id)| {
            let sorte = if i == 0 { Sorte::Main } else { Sorte::Stem };
            (Noeud { id, sorte, parent: None, stem: None }, None)
        };
        vus.extend(doc.stems.iter().map(|s| s.id).enumerate().map(stem));
        Self::finir(vus)
    }

    /// Tous ses éléments, dans l'ordre du projet, les stems à la fin.
    pub fn elements(&self) -> impl Iterator<Item = (Id, Sorte)> + '_ {
        self.noeuds.iter().map(|n| (n.id, n.sorte))
    }

    pub fn decrit(elements: &[Element]) -> Self {
        let rang: HashMap<Id, usize> = elements.iter().enumerate().map(|(i, e)| (e.id, i)).collect();
        let noeud = |e: &Element| {
            (Noeud { id: e.id, sorte: e.sorte, parent: e.parent.and_then(|p| rang.get(&p).copied()), stem: None }, e.stem)
        };
        Self::finir(elements.iter().map(noeud).collect())
    }

    fn finir(vus: Vec<(Noeud, Option<Id>)>) -> Self {
        let mut rang = HashMap::with_capacity(vus.len());
        for (i, (n, _)) in vus.iter().enumerate() {
            rang.entry(n.id).or_insert(i);
        }
        let est_un_stem: HashSet<usize> = (0..vus.len()).filter(|i| vus[*i].0.sorte == Sorte::Stem).collect();
        let stem = |id: Id| rang.get(&id).copied().filter(|i| est_un_stem.contains(i));
        let noeuds = vus.into_iter().map(|(n, s)| Noeud { stem: s.and_then(stem), ..n }).collect();
        Self { noeuds, rang }
    }

    fn rang(&self, id: Id) -> Option<usize> {
        self.rang.get(&id).copied()
    }

    /// Du premier niveau jusqu'à lui.
    fn chemin(&self, i: usize) -> Vec<usize> {
        let mut out: Vec<usize> = std::iter::successors(Some(i), |i| self.noeuds[*i].parent).collect();
        out.reverse();
        out
    }

    fn tout_en_haut(&self, i: usize) -> usize {
        std::iter::successors(Some(i), |i| self.noeuds[*i].parent).last().unwrap_or(i)
    }

    /// Le stem où il sort ; aucun : le Main.
    fn stem(&self, i: usize) -> Option<usize> {
        self.noeuds[self.tout_en_haut(i)].stem
    }

    fn contient(&self, dehors: usize, dedans: usize) -> bool {
        std::iter::successors(self.noeuds[dedans].parent, |i| self.noeuds[*i].parent).any(|i| i == dehors)
    }

    /// Un aux n'envoie pas dans un groupe de son niveau, qui passe avant lui (M-MIX-19).
    fn descend(&self, de: usize, vers: usize) -> bool {
        let chez = self.noeuds[vers].parent;
        match self.noeuds[de].parent {
            Some(p) => chez != Some(p) && self.contient(p, vers),
            None => chez.is_some() && self.stem(vers) == self.stem(de),
        }
    }

    /// Pourquoi cet envoi n'est pas possible, les boucles avec d'autres mises à part (M-MIX-17, 18).
    pub fn refus_d_envoi(&self, de: Id, vers: Id) -> Option<Raison> {
        let Some(s) = self.rang(de) else { return Some(Raison::SourceInconnue) };
        let Some(a) = self.rang(vers) else { return Some(Raison::HoteInconnu) };
        if self.noeuds[a].sorte != Sorte::Aux {
            return Some(Raison::PasUnAux);
        }
        match self.noeuds[s].sorte {
            _ if s == a => Some(Raison::Lui),
            Sorte::Main => Some(Raison::SourceMain),
            Sorte::Stem => Some(Raison::SourceStem),
            _ if self.contient(s, a) => Some(Raison::Contient),
            _ if self.stem(a).is_some_and(|stem| Some(stem) != self.stem(s)) => Some(Raison::AutreStem),
            Sorte::Aux if self.descend(s, a) => Some(Raison::AuxDescend),
            _ => None,
        }
    }

    /// M-MIX-28
    fn refus_de_cle(&self, r: &Route) -> Option<Raison> {
        let Some(s) = self.rang(r.source) else { return Some(Raison::SourceInconnue) };
        let Some(h) = self.rang(r.hote) else { return Some(Raison::HoteInconnu) };
        let bus = matches!(self.noeuds[h].sorte, Sorte::Stem | Sorte::Main);
        match self.noeuds[s].sorte {
            _ if s == h => Some(Raison::Lui),
            Sorte::Main => Some(Raison::SourceMain),
            Sorte::Aux => Some(Raison::SourceAux),
            Sorte::Stem if !bus && self.stem(h) == Some(s) => Some(Raison::Contient),
            _ if !bus && self.contient(s, h) => Some(Raison::Contient),
            _ => None,
        }
    }

    fn refus(&self, r: &Route) -> Option<Raison> {
        if r.plugin.is_some() { self.refus_de_cle(r) } else { self.refus_d_envoi(r.source, r.hote) }
    }

    /// 0 : du même niveau ; 1 : ailleurs dans le même stem ; 2 : un aux du Main, vu d'un autre stem. L'ordre où on propose les aux.
    pub fn distance(&self, de: Id, vers: Id) -> u8 {
        let (Some(s), Some(a)) = (self.rang(de), self.rang(vers)) else { return 2 };
        if self.stem(s) != self.stem(a) { 2 } else { u8::from(self.noeuds[s].parent != self.noeuds[a].parent) }
    }

    /// Déjà dans cet ordre sans qu'aucune route le demande.
    fn suit_deja(&self, u: usize, v: usize) -> bool {
        let (a, b) = (&self.noeuds[u], &self.noeuds[v]);
        let son = matches!(b.sorte, Sorte::Son | Sorte::Groupe);
        match a.sorte {
            _ if u == v => true,
            Sorte::Stem => b.parent.is_none() && b.stem == Some(u),
            Sorte::Aux if a.parent.is_some() => b.parent == a.parent && son,
            Sorte::Aux if b.parent.is_some() => false,
            Sorte::Aux if a.stem.is_some() => b.stem == a.stem && son,
            Sorte::Aux => son || b.sorte == Sorte::Stem || b.stem.is_some(),
            _ => false,
        }
    }

    /// L'ordre qu'une route demande, entre les deux éléments du plus petit niveau qui les contient ; aucun s'il va de soi.
    fn arete(&self, r: &Route) -> Option<Arete> {
        let (s, h) = (self.rang(r.source)?, self.rang(r.hote)?);
        let (unite, apres) = match (self.noeuds[h].sorte, self.noeuds[s].sorte) {
            (Sorte::Main, _) => return None,
            (Sorte::Stem, Sorte::Stem) => (h, s),
            (Sorte::Stem, _) if self.stem(s) == Some(h) => return None,
            (Sorte::Stem, _) => (h, self.tout_en_haut(s)),
            (_, Sorte::Stem) => (self.tout_en_haut(h), s),
            _ => {
                let (vers, de) = (self.chemin(h), self.chemin(s));
                let (v, d) = vers.iter().zip(&de).find(|(a, b)| a != b)?;
                (*v, *d)
            }
        };
        // Entre deux aux du même niveau, le moteur a son propre fil : pas d'attente.
        let poids = i64::from(self.noeuds[unite].sorte != Sorte::Aux || self.noeuds[apres].sorte != Sorte::Aux);
        Some(Arete { unite, apres, poids })
    }

    /// Admet les routes une par une, dans cet ordre.
    pub fn plan(&self, routes: &[Route]) -> Plan<'_> {
        let mut plan = Plan { monde: self, aretes: vec![], refus: BTreeMap::new() };
        for (i, r) in routes.iter().enumerate() {
            if let Some(raison) = plan.essayer(r) {
                plan.refus.insert(i, raison);
            } else {
                plan.admettre(r);
            }
        }
        plan
    }
}

impl Plan<'_> {
    /// Ce que vaudrait une route de plus.
    pub fn essayer(&self, r: &Route) -> Option<Raison> {
        self.monde.refus(r).or_else(|| {
            let a = self.monde.arete(r)?;
            let boucle = !self.monde.suit_deja(a.unite, a.apres) && self.passe_apres(a.apres, a.unite);
            boucle.then_some(Raison::Boucle)
        })
    }

    /// Une route de plus, qu'on sait possible.
    pub fn admettre(&mut self, r: &Route) {
        self.aretes.extend(self.monde.arete(r).filter(|a| !self.monde.suit_deja(a.unite, a.apres)));
    }

    /// `u` attend-il `v`, directement ou non ?
    fn passe_apres(&self, u: usize, v: usize) -> bool {
        let (mut vus, mut pile) = (HashSet::new(), vec![u]);
        while let Some(u) = pile.pop() {
            if self.monde.suit_deja(u, v) {
                return true;
            }
            if vus.insert(u) {
                pile.extend(self.aretes.iter().filter(|a| self.monde.suit_deja(u, a.unite)).map(|a| a.apres));
            }
        }
        false
    }

    pub fn rangs(&self, routes: &[Route]) -> Rangs {
        fn rang(p: &Plan, u: usize, connus: &mut HashMap<usize, i64>) -> i64 {
            if let Some(r) = connus.get(&u) {
                return *r;
            }
            let mut r = 0;
            for a in p.aretes.iter().filter(|a| p.monde.suit_deja(u, a.unite)) {
                r = r.max(rang(p, a.apres, connus) + a.poids);
            }
            connus.insert(u, r);
            r
        }
        let (monde, mut connus, mut out) = (self.monde, HashMap::new(), Rangs::default());
        for (i, n) in monde.noeuds.iter().enumerate() {
            let attend = matches!(n.sorte, Sorte::Aux | Sorte::Stem) || self.aretes.iter().any(|a| a.unite == i);
            let r = if attend { rang(self, i, &mut connus) } else { 0 };
            if r > 0 && n.sorte != Sorte::Stem {
                out.unites.insert(n.id, r);
            }
        }
        for (i, r) in routes.iter().enumerate().filter(|(i, r)| r.plugin.is_some() && !self.refus.contains_key(i)) {
            let (Some(s), Some(h)) = (monde.rang(r.source), monde.rang(r.hote)) else { continue };
            for x in [s, h].into_iter().filter(|x| monde.noeuds[*x].sorte == Sorte::Stem) {
                out.unites.insert(monde.noeuds[x].id, rang(self, x, &mut connus));
            }
            let prise = if monde.noeuds[s].sorte == Sorte::Stem { rang(self, s, &mut connus) } else { -1 };
            out.prises.insert(r.source, prise);
            let lecteur = rang(self, h, &mut connus);
            if lecteur > 0 {
                out.lecteurs.insert(i, lecteur);
            }
        }
        out
    }
}

// Lire le projet

/// L'envoi est en marche, et s'entend ou suit une courbe (M-MIX-16).
pub fn est_vivant(o: &Objet, e: &Envoi) -> bool {
    e.enabled && (e.level_db > SILENCE || o.a_des_points(Parametre::Envoi(e.aux_id)))
}

/// Les envois vivants et les clés du projet, dans l'ordre où ils sont admis.
pub fn routes(doc: &Document) -> Vec<Route> {
    fn cles<'a>(hote: Id, chaines: impl Iterator<Item = &'a Liste<Plugin>>, out: &mut Vec<Route>) {
        chaines.for_each(|c| {
            Plugin::parcourir(c, &mut |p| {
                if let Some(k) = p.sidechain.as_ref().filter(|_| !p.est_contenant()) {
                    out.push(Route { source: k.source_id, hote, plugin: Some(p.id) });
                }
            });
        });
    }
    let mut out = vec![];
    doc.parcourir(&mut |o| {
        cles(o.id, [&o.plugins, o.instruments()].into_iter().chain(o.sends.iter().map(|s| &s.plugins)), &mut out);
        let vivants = o.sends.iter().filter(|e| est_vivant(o, e));
        out.extend(vivants.map(|e| Route { source: o.id, hote: e.aux_id, plugin: None }));
    });
    doc.stems.iter().for_each(|s| cles(s.id, std::iter::once(&s.plugins), &mut out));
    out
}

/// Ce que le projet garde, mais sans son : des envois, de qui vers quel aux, et les clés de ces plugins.
pub fn refuses(doc: &Document) -> (HashSet<(Id, Id)>, HashSet<Id>) {
    let routes = routes(doc);
    if routes.is_empty() {
        return Default::default();
    }
    let monde = Monde::de(doc);
    let (mut envois, mut cles) = (HashSet::new(), HashSet::new());
    for i in monde.plan(&routes).refus.into_keys() {
        let r = &routes[i];
        match r.plugin {
            Some(p) => _ = cles.insert(p),
            None => _ = envois.insert((r.source, r.hote)),
        }
    }
    (envois, cles)
}

// Ce qu'un geste fait aux envois et aux clés

/// Les envois et les clés qu'un geste rend impossibles, et qui demandent : les couper, ou y renoncer (M-MIX-21, 22).
pub struct Question {
    /// Une boucle, ou seulement des envois hors de portée.
    pub boucle: bool,
    pub coupes: Vec<(Route, Raison)>,
}

/// Ce qu'il reste à faire après un geste.
#[derive(Default)]
pub struct Bilan {
    pub question: Option<Question>,
    /// À couper si la réponse est oui, ou si rien n'est demandé : ces envois s'éteignent, ces clés s'en vont.
    pub coupes: Vec<(Route, Raison)>,
}

/// `avant` : le projet d'avant le geste ; sans lui, rien n'est demandé (un projet qu'on ouvre).
pub fn juger(avant: Option<&Document>, doc: &Document) -> Bilan {
    let mut la = routes(doc);
    if la.is_empty() {
        return Bilan::default();
    }
    let monde = Monde::de(doc);
    let refuses = |routes: &[Route]| -> Vec<(Route, Raison)> {
        // Un bout qui n'existe plus a été supprimé exprès : rien à demander.
        let parti = |r: &Raison| matches!(r, Raison::HoteInconnu | Raison::SourceInconnue);
        monde.plan(routes).refus.into_iter().filter(|(_, r)| !parti(r)).map(|(i, r)| (routes[i], r)).collect()
    };
    let mut refus = refuses(&la);
    if refus.is_empty() {
        return Bilan::default();
    }
    let Some(avant) = avant else {
        refus.retain(|(r, _)| r.plugin.is_none());
        return Bilan { question: None, coupes: refus };
    };
    let anciennes = routes(avant);
    let alors = Monde::de(avant).plan(&anciennes).refus;
    let liens = |refusees: bool| -> HashSet<Lien> {
        let garde = |(i, _): &(usize, &Route)| alors.contains_key(i) == refusees;
        anciennes.iter().enumerate().filter(garde).map(|(_, r)| r.lien()).collect()
    };
    let (actifs, deja) = (liens(false), liens(true));
    // Le lien en cause est celui que le geste apporte : il passe après ceux qui étaient là.
    la.sort_by_key(|r| !actifs.contains(&r.lien()));
    refus = refuses(&la);
    let neuf = |r: &Route| !deja.contains(&r.lien());
    let boucle = |(r, raison): &(Route, Raison)| neuf(r) && raison.est_une_boucle();
    let perdu = |(r, _): &(Route, Raison)| neuf(r) && r.plugin.is_none() && actifs.contains(&r.lien());
    let demande: Vec<_> = refus.iter().filter(|c| boucle(c) || perdu(c)).copied().collect();
    let question = (!demande.is_empty()).then(|| Question { boucle: demande.iter().any(boucle), coupes: demande.clone() });
    refus.retain(|c| c.0.plugin.is_none() || boucle(c));
    Bilan { question, coupes: refus }
}

/// Un envoi coupé reste, éteint, avec sa raison ; une clé coupée s'en va.
pub fn couper(doc: &mut Document, coupes: &[(Route, Raison)]) {
    for (r, raison) in coupes {
        match r.plugin {
            Some(p) => enlever_la_cle(doc, r.hote, p),
            None => {
                modifier(doc, r.source, |o| {
                    for e in o.sends.iter_mut().filter(|e| e.aux_id == r.hote) {
                        (e.enabled, e.refusal) = (false, Some(raison.mot().into()));
                    }
                });
            }
        }
    }
}

/// Sur une instance d'un FX link, la clé est celle de sa définition : elle part de toutes les autres.
fn enlever_la_cle(doc: &mut Document, hote: Id, plugin: Id) {
    /// Le FX link, et la définition dans ce bac, dont ce plugin est une instance.
    fn origine(chaine: &[Plugin], id: Id) -> Option<(Id, Id)> {
        chaine.iter().find_map(|p| {
            let ici = p.fx_block.as_ref().filter(|b| !b.is_detached).and_then(|b| {
                let mut definition = None;
                Plugin::parcourir(&b.plugins, &mut |q| definition = definition.or(q.link_group_id.filter(|_| q.id == id)));
                Some((b.link_id, definition?))
            });
            ici.or_else(|| p.series().iter().find_map(|s| origine(s, id)))
        })
    }
    fn partout(chaine: &mut Liste<Plugin>, f: &mut dyn FnMut(&mut Plugin)) {
        for p in chaine.iter_mut() {
            f(p);
            p.series_mut().iter_mut().for_each(|s| partout(s, f));
        }
    }
    let chaine = match doc.stems.iter().find(|s| s.id == hote) {
        Some(s) => Some(&s.plugins),
        None => doc.trouver(hote).map(|o| &o.plugins),
    };
    let lie = chaine.and_then(|c| origine(c, plugin)).filter(|(lien, definition)| {
        let mut la = false;
        let bac = doc.fx_links.iter().find(|l| l.id == *lien);
        bac.iter().for_each(|l| Plugin::parcourir(&l.plugins, &mut |p| la |= p.id == *definition));
        la
    });
    let Some((lien, definition)) = lie else {
        let mut lacher = |p: &mut Plugin| drop(p.sidechain.take_if(|_| p.id == plugin));
        if let Some(s) = doc.stems.iter_mut().find(|s| s.id == hote) {
            return partout(&mut s.plugins, &mut lacher);
        }
        modifier(doc, hote, |o| o.chaines_mut().for_each(|c| partout(c, &mut lacher)));
        return;
    };
    for l in doc.fx_links.iter_mut().filter(|l| l.id == lien) {
        partout(&mut l.plugins, &mut |p| drop(p.sidechain.take_if(|_| p.id == definition)));
    }
    let mut instances = |p: &mut Plugin| {
        if let Some(b) = p.fx_block.as_mut().filter(|b| b.link_id == lien && !b.is_detached) {
            partout(&mut b.plugins, &mut |q| drop(q.sidechain.take_if(|_| q.link_group_id == Some(definition))));
        }
    };
    doc.stems.iter_mut().for_each(|s| partout(&mut s.plugins, &mut instances));
    let porte = |o: &Objet| {
        let mut la = false;
        Plugin::parcourir(&o.plugins, &mut |p| la |= p.fx_block.as_ref().is_some_and(|b| b.link_id == lien));
        la
    };
    for o in doc.items.iter_mut() {
        Objet::changer(o, &porte, &mut |o| partout(&mut o.plugins, &mut instances));
    }
}
