//! Ce qui est sélectionné. Ce n'est pas dans le document : un objet qui n'y est plus n'est plus montré, et revient avec lui (refaire).

use crate::arbre;
use objekat_modele::{Document, Id, Objet, montre};
use std::collections::HashSet;
use std::sync::Arc;

#[derive(Default)]
pub struct Selection {
    objets: HashSet<Id>,
    /// Dans l'ordre où ils ont été pris.
    commentaires: Vec<Id>,
}

impl Selection {
    /// Remplace les objets sélectionnés ; des objets prennent la place des commentaires.
    pub fn prendre(&mut self, ids: &[Id]) {
        self.objets = ids.iter().copied().collect();
        if !ids.is_empty() {
            self.commentaires.clear();
        }
    }

    pub fn vider(&mut self) {
        *self = Self::default();
    }

    /// ⌘A : le contenu du groupe où l'on est, commentaires compris ; sinon le premier niveau.
    pub fn tout_prendre(&mut self, doc: &Document) {
        let vivants = self.objets(doc);
        let parent = |id: &Id| arbre::chemin(doc, *id).iter().rev().nth(1).map(|g| g.id);
        let cadre = vivants.first().and_then(parent).filter(|g| vivants.iter().all(|id| parent(id) == Some(*g)));
        let (objets, commentaires) = match cadre.and_then(|g| doc.trouver(g)) {
            Some(g) => (g.enfants(), &g.comments),
            None => (&doc.items[..], &doc.comments),
        };
        self.objets = objets.iter().map(|o| o.id).collect();
        self.commentaires = commentaires.iter().filter_map(|c| c.id).collect();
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
