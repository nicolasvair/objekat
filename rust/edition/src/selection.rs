//! Ce qui est sélectionné. Ce n'est pas dans le document : un objet qui n'y est plus n'est plus montré, et revient avec lui (refaire).

use crate::{arbre, croises};
use objekat_modele::{Document, Id, Objet, montre};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::Arc;

#[derive(Default)]
pub struct Selection {
    objets: HashSet<Id>,
    /// Dans l'ordre où ils ont été pris.
    commentaires: Vec<Id>,
    /// Gauche, droite.
    croises: BTreeSet<(Id, Id)>,
}

impl Selection {
    /// Remplace les objets sélectionnés ; des objets prennent la place des commentaires et des crossfades.
    pub fn prendre(&mut self, ids: &[Id]) {
        self.objets = ids.iter().copied().collect();
        self.croises.clear();
        if !ids.is_empty() {
            self.commentaires.clear();
        }
    }

    /// Des objets et des commentaires pris du même geste.
    pub fn prendre_ensemble(&mut self, ids: &[Id], commentaires: Vec<Id>) {
        self.prendre(ids);
        self.commentaires = commentaires;
    }

    pub fn lacher_les_commentaires(&mut self) {
        self.commentaires.clear();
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
        self.commentaires.clear();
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
        self.commentaires = commentaires.iter().filter_map(|c| c.id).collect();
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

    pub fn commentaires(&self, doc: &Document) -> Vec<Id> {
        if self.commentaires.is_empty() {
            return vec![];
        }
        let la: HashSet<Id> = montre::commentaires(doc).iter().filter_map(|(_, c)| c.id).collect();
        self.commentaires.iter().copied().filter(|id| la.contains(id)).collect()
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
