//! Ce qui est sélectionné. Ce n'est pas dans le document : un objet qui n'y est plus n'est plus montré, et revient avec lui (refaire).

use crate::courbes::Pris;
use crate::reperes::{self, Marque};
use crate::{arbre, croises, notes};
use objekat_modele::{Document, Id, Objet, montre};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::Arc;

#[derive(Default)]
pub struct Selection {
    objets: HashSet<Id>,
    /// Marqueurs, régions et commentaires, dans l'ordre où ils ont été pris. Avec des objets, seulement des commentaires.
    marques: Vec<Marque>,
    /// Celle d'où part un ⇧+clic.
    ancre: Option<Marque>,
    /// Une ligne de la bande des marqueurs, seule.
    rangee: Option<Id>,
    /// Gauche, droite.
    croises: BTreeSet<(Id, Id)>,
    /// Des points d'automation. Sous une zone, ce sont ceux qu'elle couvre, et cette liste ne compte pas.
    pub points: Vec<Pris>,
}

/// Ce qu'un clic sur une marque change autour de la sélection.
#[derive(Debug, Default, PartialEq)]
pub struct Clic {
    /// La zone de temps est lâchée.
    pub sans_zone: bool,
    /// Le point d'insertion aussi : le clic était sur la bande.
    pub sans_ligne: bool,
    /// Où va le curseur.
    pub curseur: Option<f64>,
}

impl Selection {
    /// Remplace les objets sélectionnés ; des objets prennent la place des commentaires et des crossfades.
    pub fn prendre(&mut self, ids: &[Id]) {
        self.objets = ids.iter().copied().collect();
        self.croises.clear();
        if !ids.is_empty() {
            self.poser_les_marques(vec![]);
            self.rangee = None;
        }
    }

    fn poser_les_marques(&mut self, marques: Vec<Marque>) {
        self.marques = marques;
        if self.marques.is_empty() {
            self.ancre = None;
        } else {
            self.rangee = None;
        }
    }

    /// Des objets et des commentaires pris du même geste.
    pub fn prendre_ensemble(&mut self, ids: &[Id], commentaires: Vec<Id>) {
        self.prendre(ids);
        self.poser_les_marques(commentaires.into_iter().map(Marque::Commentaire).collect());
    }

    pub fn lacher_toutes_les_marques(&mut self) {
        self.poser_les_marques(vec![]);
    }

    /// Ces marques ne sont plus là.
    pub fn lacher_les_marques(&mut self, parties: &[Marque]) {
        self.marques.retain(|m| !parties.contains(m));
        if self.ancre.is_some_and(|a| parties.contains(&a)) || self.marques.is_empty() {
            self.ancre = self.marques.last().copied();
        }
    }

    /// Un marqueur a changé de ligne : c'est toujours lui.
    pub fn suivre_la_marque(&mut self, de: Marque, vers: Marque) {
        self.marques.iter_mut().chain(&mut self.ancre).filter(|m| **m == de).for_each(|m| *m = vers);
    }

    /// Une ligne de la bande, et plus rien d'autre.
    pub fn prendre_une_rangee(&mut self, rangee: Option<Id>) {
        if rangee.is_some() {
            self.vider();
        }
        self.rangee = rangee;
    }

    pub fn rangee(&self, doc: &Document) -> Option<Id> {
        self.rangee.filter(|id| reperes::rangee(doc, *id).is_some())
    }

    /// Une zone qu'on trace ne laisse pas de ligne de la bande sélectionnée.
    pub fn lacher_la_rangee(&mut self) {
        self.rangee = None;
    }

    /// Un clic sur une marque : seule ; `basculer` (⌘), dedans ou dehors ; `etendre` (⇧), tout ce qu'il y a entre l'ancre et elle.
    pub fn cliquer(&mut self, doc: &Document, sur: Marque, basculer: bool, etendre: bool) -> Clic {
        if basculer {
            if self.marques(doc).contains(&sur) {
                self.lacher_les_marques(&[sur]);
                return Clic::default();
            }
            self.ajouter_une_marque(sur);
            self.ancre = Some(sur);
            return Clic { sans_zone: true, ..Clic::default() };
        }
        if etendre {
            if let Marque::Commentaire(id) = sur
                && !self.objets(doc).is_empty()
                && let Some(curseur) = self.etendre_au_commentaire(doc, id)
            {
                self.ancre = Some(sur);
                return Clic { curseur, ..Clic::default() };
            }
            match self.ancre(doc).and_then(|a| reperes::entre(doc, a, sur)) {
                Some(prises) => {
                    let ancre = self.ancre;
                    *self = Self { marques: prises, ancre, ..Self::default() };
                }
                None => {
                    self.ajouter_une_marque(sur);
                    self.ancre = self.ancre.or(Some(sur));
                }
            }
            return Clic { sans_zone: true, ..Clic::default() };
        }
        *self = Self { marques: vec![sur], ancre: Some(sur), ..Self::default() };
        let bande = matches!(sur, Marque::Bande { .. });
        let curseur = reperes::marqueur(doc, sur).filter(|_| bande).map(|m| m.time.max(0.0));
        Clic { sans_zone: true, sans_ligne: bande, curseur }
    }

    /// Seul un commentaire peut se joindre à des objets.
    fn ajouter_une_marque(&mut self, marque: Marque) {
        if !matches!(marque, Marque::Commentaire(_)) {
            self.objets.clear();
        }
        self.croises.clear();
        self.points.clear();
        self.rangee = None;
        if !self.marques.contains(&marque) {
            self.marques.push(marque);
        }
    }

    /// ⇧ sur un commentaire quand des objets sont pris : tout ce que couvre le rectangle, de la sélection à lui. Rend où va le curseur ;
    /// rien si on ne voit pas le commentaire.
    fn etendre_au_commentaire(&mut self, doc: &Document, id: Id) -> Option<Option<f64>> {
        #[derive(Clone, Copy)]
        struct Boite {
            id: Id,
            note: bool,
            debut: f64,
            fin: f64,
            ligne: i64,
        }
        let objets = montre::lignes(doc).into_iter().map(|l| {
            let o = l.objet;
            Boite { id: o.id, note: false, debut: o.start_time, fin: o.start_time + o.duration, ligne: l.affichee }
        });
        let notes = notes::montres(doc).into_iter().filter_map(|m| {
            let (debut, fin) = (m.note.start_time, m.note.start_time + m.note.duration);
            Some(Boite { id: m.note.id?, note: true, debut, fin, ligne: m.affichee })
        });
        let boites: Vec<Boite> = objets.chain(notes).collect();
        let cible = *boites.iter().find(|b| b.note && b.id == id)?;
        let prise = |b: &&Boite| {
            if b.note { self.marques.contains(&Marque::Commentaire(b.id)) } else { self.objets.contains(&b.id) }
        };
        let prises: Vec<&Boite> = boites.iter().filter(prise).collect();
        if prises.is_empty() {
            self.objets.clear();
            self.poser_les_marques(vec![Marque::Commentaire(id)]);
            return Some(Some(cible.debut.max(0.0)));
        }
        let avant = prises.iter().map(|b| b.debut).fold(f64::INFINITY, f64::min);
        let (de, a) = (avant.min(cible.debut), prises.iter().map(|b| b.fin).fold(cible.fin, f64::max));
        let haut = prises.iter().map(|b| b.ligne).fold(cible.ligne, i64::min);
        let bas = prises.iter().map(|b| b.ligne).fold(cible.ligne, i64::max);
        let touche = |b: &&Boite| b.debut < a && b.fin > de && (haut..=bas).contains(&b.ligne);
        let touches: HashMap<Id, Boite> = boites.iter().filter(touche).map(|b| (b.id, *b)).collect();
        // Un voisin que le rectangle n'atteint que par leur crossfade n'était pas visé.
        let mut partis = HashSet::new();
        for z in croises::zones(doc) {
            let (Some(g), Some(d)) = (touches.get(&z.gauche), touches.get(&z.droite)) else { continue };
            let commun = |b: &Boite| b.debut.max(de) >= z.debut - 1e-6 && b.fin.min(a) <= z.fin + 1e-6;
            match (commun(g), commun(d)) {
                (true, false) => _ = partis.insert(g.id),
                (false, true) => _ = partis.insert(d.id),
                _ => {}
            }
        }
        let restent = boites.iter().filter(touche).filter(|b| !partis.contains(&b.id));
        let (notes, objets): (Vec<&Boite>, Vec<&Boite>) = restent.partition(|b| b.note);
        self.objets = objets.iter().map(|b| b.id).collect();
        self.poser_les_marques(notes.iter().map(|b| Marque::Commentaire(b.id)).collect());
        Some((cible.debut < avant).then_some(cible.debut.max(0.0)))
    }

    pub fn lacher(&mut self, ids: &[Id]) {
        self.objets.retain(|id| !ids.contains(id));
    }

    /// Après une coupe : le morceau qui prend la place d'un objet sélectionné.
    pub fn suivre(&mut self, paires: &[(Id, Id)]) {
        for (de, vers) in paires {
            if self.objets.remove(de) {
                self.objets.insert(*vers);
            }
        }
    }

    /// Un clic sur un crossfade. `basculer` (⌘) : dedans ou dehors ; `etendre` (⇧) : tous ceux du rectangle qu'ils couvrent.
    pub fn prendre_un_croise(&mut self, doc: &Document, paire: (Id, Id), basculer: bool, etendre: bool) {
        let mut pris: BTreeSet<(Id, Id)> = self.croises(doc).into_iter().collect();
        if (!basculer && !etendre) || (pris.is_empty() && self.objets(doc).is_empty()) {
            *self = Self { croises: [paire].into(), ..Self::default() };
            return;
        }
        self.poser_les_marques(vec![]);
        self.points.clear();
        self.rangee = None;
        if pris.is_empty() {
            self.croises = [paire].into();
        } else if basculer {
            if !pris.remove(&paire) {
                pris.insert(paire);
            }
            self.croises = pris;
        } else {
            pris.insert(paire);
            pris.extend(dans_le_rectangle(doc, &pris));
            self.croises = pris;
        }
    }

    /// Les crossfades sélectionnés qui en sont encore.
    pub fn croises(&self, doc: &Document) -> Vec<(Id, Id)> {
        let vivant = |(g, d): &&(Id, Id)| doc.trouver(*g).zip(doc.trouver(*d)).is_some_and(|(g, d)| croises::se_croisent(g, d));
        self.croises.iter().filter(vivant).copied().collect()
    }

    pub fn lacher_les_croises(&mut self) {
        self.croises.clear();
    }

    pub fn vider(&mut self) {
        *self = Self::default();
    }

    /// ⌘A : le contenu du groupe où l'on est, commentaires compris ; sinon le premier niveau. Vrai si c'était dans un groupe.
    /// Sans objet sélectionné, `ligne` (celle du dernier clic) dit où l'on est.
    pub fn tout_prendre(&mut self, doc: &Document, ligne: Option<i64>) -> bool {
        let vivants = self.objets(doc);
        let parent = |id: &Id| arbre::chemin(doc, *id).iter().rev().nth(1).map(|g| g.id);
        let cadre = vivants.first().and_then(parent).filter(|g| vivants.iter().all(|id| parent(id) == Some(*g)));
        let clic = ligne.filter(|_| vivants.is_empty());
        let cadre = cadre.or_else(|| montre::place_a_la_ligne(&montre::lignes(doc), doc, clic?, |_| false).0);
        let (objets, commentaires) = match cadre.and_then(|g| doc.trouver(g)) {
            Some(g) => (g.enfants(), &g.comments),
            None => (&doc.items[..], &doc.comments),
        };
        self.croises.clear();
        self.objets = objets.iter().map(|o| o.id).collect();
        self.poser_les_marques(commentaires.iter().filter_map(|c| c.id).map(Marque::Commentaire).collect());
        self.rangee = None;
        cadre.is_some()
    }

    /// Les objets sélectionnés, dans l'ordre du projet.
    pub fn objets(&self, doc: &Document) -> Vec<Id> {
        let mut out = vec![];
        if !self.objets.is_empty() {
            doc.parcourir(&mut |o| out.extend(self.objets.contains(&o.id).then_some(o.id)));
        }
        out
    }

    /// Sans ceux dont un groupe qui les porte est déjà sélectionné : un geste ne les prend pas deux fois.
    pub fn effectifs(&self, doc: &Document) -> Vec<Id> {
        fn dans(liste: &[Arc<Objet>], pris: &HashSet<Id>, out: &mut Vec<Id>) {
            for o in liste {
                if pris.contains(&o.id) { out.push(o.id) } else { dans(o.enfants(), pris, out) }
            }
        }
        let mut out = vec![];
        if !self.objets.is_empty() {
            dans(&doc.items, &self.objets, &mut out);
        }
        out
    }

    /// Les marques sélectionnées, dans l'ordre où elles ont été prises.
    pub fn marques(&self, doc: &Document) -> Vec<Marque> {
        let la = reperes::vivantes(doc, &self.marques);
        self.marques.iter().copied().filter(|m| la.contains(m)).collect()
    }

    pub fn commentaires(&self, doc: &Document) -> Vec<Id> {
        let note = |m| if let Marque::Commentaire(id) = m { Some(id) } else { None };
        self.marques(doc).into_iter().filter_map(note).collect()
    }

    /// Celle d'où part un ⇧+clic ; partie, c'est la dernière prise.
    pub fn ancre(&self, doc: &Document) -> Option<Marque> {
        let ancre = self.ancre?;
        let la = reperes::vivantes(doc, &[ancre]).contains(&ancre);
        if la { Some(ancre) } else { self.marques(doc).last().copied() }
    }
}

/// Les crossfades montrés dans le rectangle que ceux-ci couvrent, lignes et temps.
fn dans_le_rectangle(doc: &Document, pris: &BTreeSet<(Id, Id)>) -> Vec<(Id, Id)> {
    let lignes: HashMap<Id, i64> = montre::lignes(doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
    let montres: Vec<_> = croises::zones(doc).into_iter().filter_map(|z| Some((*lignes.get(&z.gauche)?, z))).collect();
    let la = montres.iter().filter(|(_, z)| pris.contains(&(z.gauche, z.droite)));
    let (mut haut, mut bas, mut debut, mut fin) = (i64::MAX, i64::MIN, f64::INFINITY, f64::NEG_INFINITY);
    for (l, z) in la {
        (haut, bas, debut, fin) = (haut.min(*l), bas.max(*l), debut.min(z.debut), fin.max(z.fin));
    }
    let dedans = |(l, z): &&(i64, croises::Zone)| (haut..=bas).contains(l) && z.fin > debut && z.debut < fin;
    montres.iter().filter(dedans).map(|(_, z)| (z.gauche, z.droite)).collect()
}
