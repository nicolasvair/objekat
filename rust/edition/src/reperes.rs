//! Les marqueurs : ceux de la bande, rangés par lignes, et ceux d'un objet. Aucun ne change le son.

use crate::{arbre, objets};
use objekat_modele::courbes::{Marqueur, Rangee};
use objekat_modele::json::Liste;
use objekat_modele::{Document, Id, montre};
use std::collections::HashSet;

/// M-EXP-09 : une région plus courte n'est pas un passage qu'on entend.
const REGION_MIN: f64 = 1.0;
/// Les couleurs d'une ligne neuve tournent sur la palette.
const PALETTE: usize = 16;

/// Ce qui se pose sur le temps sans être un objet : ce que ⌫ et ⌘R visent.
#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum Marque {
    Bande { rangee: Id, id: Id },
    Objet { objet: Id, id: Id },
    Commentaire(Id),
}

/// Une durée permise dans la bande : zéro fait un marqueur, le reste une région.
pub fn duree(voulue: f64) -> f64 {
    if voulue > 1e-9 { voulue.max(REGION_MIN) } else { 0.0 }
}

pub fn rangee(doc: &Document, id: Id) -> Option<&Rangee> {
    doc.marker_lanes.iter().find(|r| r.id == Some(id))
}

/// Où tombe un marqueur posé sans dire la ligne : la première visible, sinon la première.
pub fn rangee_par_defaut(doc: &Document) -> Option<Id> {
    let rangees = &doc.marker_lanes;
    rangees.iter().find(|r| r.is_visible).or(rangees.first()).and_then(|r| r.id)
}

pub fn ajouter_une_rangee(doc: &Document, id: Id, name: String, couleur: Option<i64>) -> Document {
    let mut doc = doc.clone();
    let color_index = couleur.unwrap_or((doc.marker_lanes.len() % PALETTE) as i64);
    let rangee = Rangee { id: Some(id), name, color_index, is_visible: true, markers: Liste::VIDE, reste: Default::default() };
    doc.marker_lanes.push(rangee);
    doc
}

/// Rien si cette ligne n'existe pas.
pub fn changer_la_rangee(doc: &Document, id: Id, f: impl FnOnce(&mut Rangee)) -> Option<Document> {
    let mut doc = doc.clone();
    f(doc.marker_lanes.iter_mut().find(|r| r.id == Some(id))?);
    Some(doc)
}

pub fn enlever_la_rangee(doc: &Document, id: Id) -> Document {
    let mut doc = doc.clone();
    doc.marker_lanes.garder(|r| r.id != Some(id));
    doc
}

fn liste(doc: &Document, marque: Marque) -> Option<(&Liste<Marqueur>, Id)> {
    match marque {
        Marque::Bande { rangee: r, id } => Some((&rangee(doc, r)?.markers, id)),
        Marque::Objet { objet, id } => Some((&doc.trouver(objet)?.markers, id)),
        Marque::Commentaire(_) => None,
    }
}

pub fn marqueur(doc: &Document, marque: Marque) -> Option<&Marqueur> {
    let (liste, id) = liste(doc, marque)?;
    liste.iter().find(|m| m.id == Some(id))
}

/// Change la liste de la ligne, ou de l'objet, qui porte cette marque.
fn dans_la_liste(doc: &mut Document, marque: Marque, f: impl FnOnce(&mut Liste<Marqueur>)) -> Option<()> {
    match marque {
        Marque::Bande { rangee, .. } => f(&mut doc.marker_lanes.iter_mut().find(|r| r.id == Some(rangee))?.markers),
        Marque::Objet { objet, .. } => arbre::modifier(doc, objet, |o| f(&mut o.markers))?,
        Marque::Commentaire(_) => return None,
    }
    Some(())
}

/// Pose un marqueur là où `marque` le dit. Dans la bande, son temps est absolu ; dans un objet, il part de son début, et peut être avant.
pub fn poser(doc: &Document, marque: Marque, time: f64, duration: f64, name: String) -> Option<Document> {
    poser_tel_quel(doc, marque, Marqueur { id: None, time, duration, name, color_index: None, reste: Default::default() })
}

fn poser_tel_quel(doc: &Document, marque: Marque, mut m: Marqueur) -> Option<Document> {
    let (Marque::Bande { id, .. } | Marque::Objet { id, .. }) = marque else { return None };
    m.id = Some(id);
    recadrer(marque, &mut m);
    let mut doc = doc.clone();
    dans_la_liste(&mut doc, marque, |l| l.push(m))?;
    Some(doc)
}

fn recadrer(marque: Marque, m: &mut Marqueur) {
    if matches!(marque, Marque::Bande { .. }) {
        m.time = m.time.max(0.0);
    }
}

/// Rien si ce marqueur n'existe pas.
pub fn changer(doc: &Document, marque: Marque, f: impl FnOnce(&mut Marqueur)) -> Option<Document> {
    marqueur(doc, marque)?;
    let mut doc = doc.clone();
    dans_la_liste(&mut doc, marque, |l| {
        let (Marque::Bande { id, .. } | Marque::Objet { id, .. }) = marque else { return };
        if let Some(m) = l.iter_mut().find(|m| m.id == Some(id)) {
            f(m);
            recadrer(marque, m);
        }
    })?;
    Some(doc)
}

/// Le même marqueur sur une autre ligne de la bande : son temps ne change pas.
pub fn changer_de_rangee(doc: &Document, de: Id, id: Id, vers: Id) -> Option<Document> {
    let (ici, la) = (Marque::Bande { rangee: de, id }, Marque::Bande { rangee: vers, id });
    let m = marqueur(doc, ici)?.clone();
    if de == vers {
        return Some(doc.clone());
    }
    poser_tel_quel(&enlever(doc, &[ici]), la, m)
}

/// Enlève toutes ces marques, commentaires compris, d'un même geste.
pub fn enlever(doc: &Document, marques: &[Marque]) -> Document {
    let notes: Vec<Id> = marques.iter().filter_map(|m| if let Marque::Commentaire(id) = m { Some(*id) } else { None }).collect();
    let mut doc = if notes.is_empty() { doc.clone() } else { objets::enlever_les_commentaires(doc, &notes) };
    for marque in marques {
        if let Marque::Bande { id, .. } | Marque::Objet { id, .. } = *marque {
            dans_la_liste(&mut doc, *marque, |l| l.garder(|m| m.id != Some(id)));
        }
    }
    doc
}

/// Celles de ces marques qui existent encore.
pub fn vivantes(doc: &Document, parmi: &[Marque]) -> HashSet<Marque> {
    let mut la: HashSet<Marque> = parmi.iter().copied().filter(|m| marqueur(doc, *m).is_some()).collect();
    if parmi.iter().any(|m| matches!(m, Marque::Commentaire(_))) {
        la.extend(montre::commentaires(doc).iter().filter_map(|(_, c)| c.id).map(Marque::Commentaire));
    }
    la
}

/// Les marqueurs de la bande entre ces deux-là, en temps et en lignes visibles ; rien si l'un des deux n'y est pas.
pub fn entre(doc: &Document, ancre: Marque, sur: Marque) -> Option<Vec<Marque>> {
    let (Marque::Bande { rangee: de, .. }, Marque::Bande { rangee: vers, .. }) = (ancre, sur) else { return None };
    let (a, b) = (marqueur(doc, ancre)?, marqueur(doc, sur)?);
    let visibles: Vec<&Rangee> = doc.marker_lanes.iter().filter(|r| r.is_visible).collect();
    let rang = |id| visibles.iter().position(|r| r.id == Some(id));
    let (de, vers) = (rang(de)?, rang(vers)?);
    let (debut, fin) = (a.time.min(b.time), (a.time + a.duration).max(b.time + b.duration));
    let mut prises = vec![];
    for r in &visibles[de.min(vers)..=de.max(vers)] {
        let mut dedans: Vec<&Marqueur> =
            r.markers.iter().filter(|m| m.time <= fin + 1e-9 && m.time + m.duration >= debut - 1e-9).collect();
        dedans.sort_by(|a, b| a.time.total_cmp(&b.time));
        prises.extend(dedans.iter().filter_map(|m| Some(Marque::Bande { rangee: r.id?, id: m.id? })));
    }
    Some(prises)
}
