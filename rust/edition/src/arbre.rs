//! Atteindre un objet dans le document, et ne recopier que le chemin qui y mène.

use objekat_modele::montre::montre_ses_enfants;
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::HashSet;
use std::sync::Arc;

/// Les groupes qui portent `id`, du premier niveau jusqu'à lui compris ; vide s'il n'existe pas.
pub fn chemin(doc: &Document, id: Id) -> Vec<&Objet> {
    fn dans<'a>(liste: &'a [Arc<Objet>], id: Id, out: &mut Vec<&'a Objet>) -> bool {
        liste.iter().any(|o| {
            out.push(o);
            let la = o.id == id || dans(o.enfants(), id, out);
            if !la {
                out.pop();
            }
            la
        })
    }
    let mut out = vec![];
    dans(&doc.items, id, &mut out);
    out
}

/// Change l'objet `id`. Rien n'est recopié de ce qui n'est pas sur son chemin.
pub fn modifier<R>(doc: &mut Document, id: Id, f: impl FnOnce(&mut Objet) -> R) -> Option<R> {
    let rangs = {
        let mut liste: &[Arc<Objet>] = &doc.items;
        let mut rangs = vec![];
        for o in chemin(doc, id) {
            rangs.push(liste.iter().position(|a| std::ptr::eq(&**a, o))?);
            liste = o.enfants();
        }
        rangs
    };
    let (premier, suite) = rangs.split_first()?;
    let mut o = Arc::make_mut(&mut doc.items[*premier]);
    for rang in suite {
        let Genre::Groupe(g) = &mut o.kind else { unreachable!("le chemin ne passe que par des groupes") };
        o = Arc::make_mut(&mut g.children[*rang]);
    }
    Some(f(o))
}

/// Change chacun de ces objets, une fois même s'il est cité deux fois ; ceux qui n'existent pas sont passés.
pub fn chaque(doc: &Document, ids: &[Id], mut f: impl FnMut(&mut Objet)) -> Document {
    let mut doc = doc.clone();
    if let [id] = ids {
        modifier(&mut doc, *id, f);
        return doc;
    }
    let pris: HashSet<Id> = ids.iter().copied().collect();
    for o in doc.items.iter_mut() {
        Objet::changer(o, &|o| pris.contains(&o.id), &mut f);
    }
    doc
}

/// Chaque objet d'une liste remplacé par ce que `f` en fait ; celui qui n'a pas changé reste partagé.
pub fn refaire(liste: &mut [Arc<Objet>], mut f: impl FnMut(&Objet) -> Objet) {
    for o in liste {
        let neuf = f(o);
        if neuf != **o {
            *o = Arc::new(neuf);
        }
    }
}

/// Le contenu d'un groupe porté de `delta` : ses objets, ses commentaires, et la mesure 1 de son tempo. Ses bords ne bougent pas.
pub fn decaler_le_contenu(o: &mut Objet, delta: f64) {
    let Genre::Groupe(g) = &mut o.kind else { return };
    if delta == 0.0 {
        return;
    }
    for e in g.children.iter_mut() {
        let e = Arc::make_mut(e);
        e.start_time += delta;
        decaler_le_contenu(e, delta);
    }
    o.comments.iter_mut().for_each(|c| c.start_time += delta);
    if let Some(t) = &mut o.own_tempo {
        Arc::make_mut(t).origin += delta;
    }
}

/// Un seul groupe déplié par ligne (I-GRP-04) : celui que le geste vient d'ouvrir ou d'apporter, sinon le premier.
pub fn un_groupe_ouvert_par_ligne(doc: &mut Document, avant: &Document) {
    fn de_trop(liste: &[Arc<Objet>], avant: &Document, out: &mut Vec<Id>) {
        let mut ouverts: Vec<(&Objet, Option<bool>)> = vec![];
        for o in liste.iter().filter(|o| o.est_groupe()) {
            de_trop(o.enfants(), avant, out);
            if !montre_ses_enfants(o) {
                continue;
            }
            let Some(rival) = ouverts.iter_mut().find(|(r, _)| r.lane == o.lane) else {
                ouverts.push((o, None));
                continue;
            };
            // On ne regarde le document d'avant que s'il y a à choisir.
            let neuf = |o: &Objet| avant.trouver(o.id).is_none_or(|o| !montre_ses_enfants(o));
            let tient = *rival.1.get_or_insert_with(|| neuf(rival.0));
            if !tient && neuf(o) {
                out.push(rival.0.id);
                *rival = (o, Some(true));
            } else {
                out.push(o.id);
            }
        }
    }
    let mut fermes = vec![];
    de_trop(&doc.items, avant, &mut fermes);
    for id in fermes {
        modifier(doc, id, |o| {
            if let Genre::Groupe(g) = &mut o.kind {
                g.is_expanded = false;
            }
        });
    }
}
