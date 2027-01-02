//! Les commentaires d'une zone : les couper, les percer, les poser.

use crate::Ids;
use crate::arbre::{chemin, modifier};
use crate::place::plancher;
use objekat_modele::courbes::Commentaire;
use objekat_modele::json::Liste;
use objekat_modele::{Document, Id, montre};
use std::collections::{HashMap, HashSet};

/// Un reste plus court disparaît.
pub const COURT: f64 = 0.05;

/// Un commentaire visible et sa place.
#[derive(Clone, Debug)]
pub struct Montre {
    pub note: Commentaire,
    pub parent: Option<Id>,
    /// Profondeur des objets à côté de lui.
    pub profondeur: usize,
    pub affichee: i64,
}

pub fn montres(doc: &Document) -> Vec<Montre> {
    let tous = montre::commentaires(doc);
    if tous.is_empty() {
        return vec![];
    }
    let lignes = montre::lignes(doc);
    let ouvertes: HashMap<Id, i64> = lignes.iter().map(|l| (l.objet.id, l.affichee)).collect();
    let profondeurs: HashMap<Id, usize> = lignes.iter().map(|l| (l.objet.id, l.profondeur)).collect();
    tous.into_iter()
        .filter_map(|(parent, c)| {
            let affichee = montre::ligne_du_commentaire(doc, &ouvertes, parent, c)?;
            let profondeur = parent.map_or(0, |g| profondeurs.get(&g.id).map_or(0, |p| p + 1));
            Some(Montre { note: c.clone(), parent: parent.map(|g| g.id), profondeur, affichee })
        })
        .collect()
}

/// Sans ceux que l'un de ces groupes emporte.
pub fn libres(doc: &Document, notes: Vec<Montre>, groupes: &HashSet<Id>) -> Vec<Montre> {
    let porte = |m: &Montre| m.parent.is_some_and(|p| chemin(doc, p).iter().any(|g| groupes.contains(&g.id)));
    notes.into_iter().filter(|m| !porte(m)).collect()
}

pub fn recouvre(c: &Commentaire, de: f64, a: f64) -> bool {
    c.start_time < a && c.start_time + c.duration > de
}

/// Change la liste qui porte les commentaires de `parent`.
pub fn dans_la_liste<R>(doc: &mut Document, parent: Option<Id>, f: impl FnOnce(&mut Liste<Commentaire>) -> R) -> Option<R> {
    match parent {
        None => Some(f(&mut doc.comments)),
        Some(g) => modifier(doc, g, |g| f(&mut g.comments)),
    }
}

/// Retire `de`..`a` de ce commentaire : il part, il raccourcit, ou il se fait deux.
pub fn percer(liste: &mut Liste<Commentaire>, id: Id, de: f64, a: f64, ids: Ids) {
    let Some(i) = liste.iter().position(|c| c.id == Some(id)) else { return };
    let c = liste[i].clone();
    let fin = c.start_time + c.duration;
    if a <= de || !recouvre(&c, de, a) {
        return;
    }
    let (gauche, droite) = (de - c.start_time, fin - a);
    let suite = |id| Commentaire { id, start_time: a, duration: droite, ..c.clone() };
    match (gauche >= COURT, droite >= COURT) {
        (false, false) => liste.garder(|c| c.id != Some(id)),
        (true, false) => liste[i].duration = gauche,
        (false, true) => liste[i] = suite(c.id),
        (true, true) => {
            liste[i].duration = gauche;
            liste.push(suite(Some(ids())));
        }
    }
}

/// Coupe ce commentaire à `t`, s'il reste de quoi lire de chaque côté.
pub fn couper(liste: &mut Liste<Commentaire>, id: Id, t: f64, ids: Ids) {
    let Some(c) = liste.iter_mut().find(|c| c.id == Some(id)) else { return };
    let (gauche, droite) = (t - c.start_time, c.start_time + c.duration - t);
    if gauche < COURT || droite < COURT {
        return;
    }
    c.duration = gauche;
    let suite = Commentaire { id: Some(ids()), start_time: t, duration: droite, ..c.clone() };
    liste.push(suite);
}

/// Pose ces commentaires ; ce qu'ils recouvrent leur laisse la place. Rend leurs identifiants.
pub fn poser(doc: &mut Document, notes: Vec<(Option<Id>, Commentaire)>, ids: Ids) -> Vec<Id> {
    let poses: Vec<(Option<Id>, Id)> = notes.iter().filter_map(|(p, c)| Some((*p, c.id?))).collect();
    for (parent, c) in notes {
        dans_la_liste(doc, parent, |l| l.push(c));
    }
    regler(doc, &poses, ids);
    poses.into_iter().map(|(_, id)| id).collect()
}

/// Ce que ces commentaires recouvrent sur leur ligne leur laisse la place ; entre eux, rien ne bouge.
pub fn regler(doc: &mut Document, poses: &[(Option<Id>, Id)], ids: Ids) {
    let nouveaux: HashSet<Id> = poses.iter().map(|(_, id)| *id).collect();
    for (parent, id) in poses {
        dans_la_liste(doc, *parent, |l| {
            let Some(c) = l.iter().find(|c| c.id == Some(*id)).cloned() else { return };
            let (de, a) = (c.start_time, c.start_time + c.duration);
            let dessous = |v: &&Commentaire| {
                v.lane == c.lane && v.id.is_some_and(|i| !nouveaux.contains(&i)) && recouvre(v, de + 1e-9, a - 1e-9)
            };
            let dessous: Vec<Id> = l.iter().filter(dessous).filter_map(|v| v.id).collect();
            dessous.into_iter().for_each(|v| percer(l, v, de, a, &mut *ids));
        });
    }
}

// Un commentaire à la fois

/// Un commentaire, et le groupe qui le porte.
pub fn trouver(doc: &Document, id: Id) -> Option<(Option<Id>, &Commentaire)> {
    montre::commentaires(doc).into_iter().find(|(_, c)| c.id == Some(id)).map(|(g, c)| (g.map(|g| g.id), c))
}

/// Un groupe qui peut porter un commentaire ; sinon il va sur la timeline.
fn porteur(doc: &Document, parent: Option<Id>) -> Option<Id> {
    parent.filter(|g| doc.trouver(*g).is_some_and(|o| o.est_groupe()))
}

/// Écrit un commentaire sur un passage. Rien si le passage est vide.
pub fn ecrire(
    doc: &Document,
    parent: Option<Id>,
    (de, a): (f64, f64),
    lane: i64,
    text: String,
    ids: Ids,
) -> Option<(Document, Id)> {
    let (start_time, fin) = (de.min(a).max(0.0), de.max(a));
    if fin - start_time <= 1e-9 {
        return None; // vide, ou tout entier avant zéro
    }
    let id = ids();
    let note = Commentaire {
        id: Some(id),
        start_time,
        duration: fin - start_time,
        lane: lane.max(0),
        text,
        color_index: None,
        parent_id: None,
        reste: Default::default(),
    };
    let mut doc = doc.clone();
    let parent = porteur(&doc, parent);
    poser(&mut doc, vec![(parent, note)], ids);
    Some((doc, id))
}

/// Rien si ce commentaire n'existe pas.
pub fn changer(doc: &Document, id: Id, f: impl FnOnce(&mut Commentaire)) -> Option<Document> {
    let parent = trouver(doc, id)?.0;
    let mut doc = doc.clone();
    dans_la_liste(&mut doc, parent, |l| l.iter_mut().find(|c| c.id == Some(id)).map(f))??;
    Some(doc)
}

/// Où va un commentaire ; ce qui n'est pas dit ne change pas.
#[derive(Default)]
pub struct Voulu {
    pub debut: f64,
    pub duree: Option<f64>,
    pub ligne: Option<i64>,
    /// Un groupe, ou la timeline.
    pub parent: Option<Option<Id>>,
}

/// Déplace un commentaire, d'un groupe à l'autre s'il le faut ; il garde son identifiant, et ce qu'il recouvre lui laisse la place.
pub fn deplacer(doc: &Document, id: Id, voulu: Voulu, ids: Ids) -> Option<Document> {
    let (avant, c) = trouver(doc, id)?;
    let (mut c, mut doc) = (c.clone(), doc.clone());
    let parent = voulu.parent.map_or(avant, |p| porteur(&doc, p));
    c.start_time = plancher(c.start_time, voulu.debut);
    c.duration = voulu.duree.map_or(c.duration, |d| d.max(1e-3));
    c.lane = voulu.ligne.map_or(c.lane, |l| l.max(0));
    if parent == avant {
        dans_la_liste(&mut doc, parent, |l| l.iter_mut().filter(|n| n.id == Some(id)).for_each(|n| *n = c.clone()));
    } else {
        dans_la_liste(&mut doc, avant, |l| l.garder(|n| n.id != Some(id)));
        dans_la_liste(&mut doc, parent, |l| l.push(c));
    }
    regler(&mut doc, &[(parent, id)], ids);
    Some(doc)
}

/// Rogne ces commentaires du même bord et du même temps, celui que le plus serré permet. Rend ce temps ; rien si l'un n'existe pas.
pub fn rogner(doc: &Document, pris: &[Id], par_le_debut: bool, dt: f64, ids: Ids) -> Option<(Document, f64)> {
    let notes: Vec<(Option<Id>, Commentaire)> =
        pris.iter().map(|id| trouver(doc, *id).map(|(p, c)| (p, c.clone()))).collect::<Option<_>>()?;
    let (mut bas, mut haut) = (f64::NEG_INFINITY, f64::INFINITY);
    for (_, c) in &notes {
        if par_le_debut {
            bas = bas.max(if c.start_time < -1e-9 { 0.0 } else { -c.start_time });
            haut = haut.min(c.duration - COURT);
        } else {
            bas = bas.max(COURT - c.duration);
        }
    }
    let dt = if notes.is_empty() { 0.0 } else { bas.max(haut.min(dt)) };
    let mut doc = doc.clone();
    if dt.abs() < 1e-9 {
        return Some((doc, dt));
    }
    let mut poses = vec![];
    for (parent, c) in notes {
        let id = c.id?;
        dans_la_liste(&mut doc, parent, |l| {
            for n in l.iter_mut().filter(|n| n.id == Some(id)) {
                (n.start_time, n.duration) =
                    if par_le_debut { (c.start_time + dt, c.duration - dt) } else { (c.start_time, c.duration + dt) };
            }
        });
        poses.push((parent, id));
    }
    regler(&mut doc, &poses, ids);
    Some((doc, dt))
}
