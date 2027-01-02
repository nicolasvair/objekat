//! Lâcher ce que la main porte : sur une ligne, dans un groupe, entre deux lignes (M-EDI-01, M-GRP-05, M-GRP-14).

use crate::arbre::{chemin, modifier};
use crate::copie::{Atelier, Paires, viser_les_copies};
use crate::notes::{self, Montre};
use crate::{Ids, Refus, bords, croises, groupes, objets, place, recouvre, tempo, zone};
use objekat_modele::courbes::Commentaire;
use objekat_modele::json::Liste;
use objekat_modele::montre::{self, Ligne, montre_ses_enfants};
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::sync::Arc;

/// Ce que la main porte, et jusqu'où.
#[derive(Debug, Default)]
pub struct Porte<'a> {
    /// D'un même conteneur ; celui que la main tient d'abord.
    pub objets: &'a [Id],
    /// Des commentaires affichés ; s'ils sont seuls, celui que la main tient d'abord.
    pub notes: &'a [Montre],
    pub dt: f64,
    /// En lignes affichées.
    pub dl: i64,
    pub copier: bool,
    /// Entre deux lignes : avant cette ligne affichée. `dl` ne compte plus.
    pub avant: Option<i64>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Ou {
    /// Sur lui-même : rien à faire.
    Nulle,
    /// Il n'y avait que des commentaires.
    Notes,
    DansSaSource(i64),
    Entre(Id, i64),
    Sort(i64),
    Racine(i64),
}

/// Ce que fait une insertion entre deux lignes.
#[derive(Clone, Debug, PartialEq)]
pub struct Insertion {
    pub dans: Option<Id>,
    pub montree: i64,
    /// La ligne sous l'intervalle, avant le geste, puis la première du bloc posé.
    pub dessous: i64,
    pub ligne: i64,
    pub nombre: i64,
    /// Objets et commentaires qui changent de ligne pour faire la place.
    changements: Vec<(Id, i64)>,
}

#[derive(Debug)]
pub struct Lache {
    pub ou: Ou,
    /// La ligne affichée où le bloc est lâché.
    pub montree: i64,
    pub insertion: Option<Insertion>,
    /// Ce qui est posé : les objets, ou leurs copies.
    pub objets: Vec<Id>,
    pub notes: Vec<Id>,
}

/// Le projet tel que la main le voyait.
pub(crate) struct Vue<'d> {
    pub doc: &'d Document,
    pub lignes: Vec<Ligne<'d>>,
    pub source: Option<Id>,
}

impl<'d> Vue<'d> {
    fn freres(&self, dans: Option<Id>) -> &'d [Arc<Objet>] {
        dans.map_or(&self.doc.items, |g| self.doc.trouver(g).map_or(&[], |g| g.enfants()))
    }

    fn notes(&self, dans: Option<Id>) -> &'d [Commentaire] {
        dans.map_or(&self.doc.comments, |g| self.doc.trouver(g).map_or(&[], |g| &g.comments))
    }

    /// Les groupes ouverts qui montrent cette ligne, le plus profond à la fin ; et s'ils sont de ce qu'on porte.
    fn groupes(&self, montree: i64, p: &Porte) -> Vec<(&Ligne<'d>, bool)> {
        let ici = |l: &&Ligne| (l.affichee + 1..=l.affichee + l.ouvre).contains(&montree) && montre_ses_enfants(l.objet);
        let porte = |l: &Ligne| chemin(self.doc, l.objet.id).iter().any(|g| p.objets.contains(&g.id));
        self.lignes.iter().filter(ici).map(|l| (l, porte(l))).collect()
    }

    fn ou(&self, montree: i64, p: &Porte) -> Ou {
        let groupes = self.groupes(montree, p);
        // Une copie qui vient du premier niveau y reste.
        let cible = groupes.iter().rev().find(|(_, porte)| !porte).filter(|_| !p.copier || self.source.is_some());
        let Some((g, _)) = cible else {
            if groupes.iter().any(|(_, porte)| *porte) {
                return Ou::Nulle;
            }
            let ligne = montre::ligne_de_base(self.doc, montree.max(0));
            return if self.source.is_some() { Ou::Sort(ligne) } else { Ou::Racine(ligne) };
        };
        let ligne = montre::ligne_de_base_chez(g.objet.enfants(), montree - g.affichee - 1);
        if self.source == Some(g.objet.id) { Ou::DansSaSource(ligne) } else { Ou::Entre(g.objet.id, ligne) }
    }

    /// La ligne de chaque chose portée, chez elle.
    fn portees(&self, p: &Porte) -> HashMap<Id, i64> {
        let objets = p.objets.iter().filter_map(|id| Some((*id, self.doc.trouver(*id)?.lane)));
        let notes =
            p.notes.iter().filter_map(|m| Some((m.note.id?, if m.parent == self.source { m.note.lane } else { m.affichee })));
        objets.chain(notes).collect()
    }

    /// Insérer avant la ligne affichée `montree` ; rien s'il n'y a personne à pousser, ou si ce n'est pas le haut d'une ligne.
    fn insertion(&self, montree: i64, p: &Porte) -> Option<Insertion> {
        let portees = self.portees(p);
        let nombre = portees.values().collect::<BTreeSet<_>>().len() as i64;
        self.inserer(montree, p, &portees, nombre)
    }

    /// La même chose pour `nombre` lignes ; ce qui vient d'ailleurs que du projet n'a personne dans `portees`.
    pub(crate) fn inserer(&self, montree: i64, p: &Porte, portees: &HashMap<Id, i64>, nombre: i64) -> Option<Insertion> {
        if montree < 0 || nombre == 0 {
            return None;
        }
        let groupes = self.groupes(montree, p);
        if groupes.iter().any(|(_, porte)| *porte) {
            return None;
        }
        let cible = groupes.last().map(|(g, _)| (g.objet.id, g.affichee + 1));
        if cible.is_some() && p.copier && self.source.is_none() && !portees.is_empty() {
            return None;
        }
        let (dans, haut) = cible.map_or((None, 0), |(g, haut)| (Some(g), haut));
        let freres = self.freres(dans);
        let dessous = montre::ligne_de_base_chez(freres, montree - haut);
        if haut + montre::ligne_montree_chez(freres, dessous) != montree {
            return None;
        }
        let part = |id: Id| !p.copier && portees.contains_key(&id);
        let habitants = |dans: Option<Id>| {
            let notes = self.notes(dans).iter().filter_map(|c| Some((c.id?, c.lane)));
            self.freres(dans).iter().map(|o| (o.id, o.lane)).chain(notes)
        };
        if !habitants(dans).any(|(id, ligne)| !part(id) && ligne >= dessous) {
            return None;
        }
        // Les lignes que le geste vide se referment.
        let mut vides: BTreeMap<i64, bool> = BTreeMap::new();
        if !p.copier {
            habitants(self.source).for_each(|(id, ligne)| *vides.entry(ligne).or_insert(true) &= part(id));
        }
        let vides: Vec<i64> = vides.into_iter().filter_map(|(ligne, vide)| vide.then_some(ligne)).collect();
        let fermee = |ligne: i64| ligne - vides.iter().filter(|v| **v < ligne).count() as i64;
        let meme = !p.copier && self.source == dans;
        let ligne = if meme { fermee(dessous) } else { dessous };
        let pousser = |l: i64| if l >= ligne { l + nombre } else { l };
        let mut changements = vec![];
        let mut changer = |id: Id, de: i64, a: i64| changements.extend((de != a).then_some((id, a)));
        if !p.copier {
            for (id, l) in habitants(self.source).filter(|(id, _)| !part(*id)) {
                changer(id, l, if meme { pousser(fermee(l)) } else { fermee(l) });
            }
        }
        if !meme {
            habitants(dans).filter(|(id, _)| !part(*id)).for_each(|(id, l)| changer(id, l, pousser(l)));
        }
        Some(Insertion { dans, montree, dessous, ligne, nombre, changements })
    }

    /// Ni deux choses sur la ligne d'un infini (M-GRP-14), ni un son dans un groupe instrument (M-MID-07).
    fn verifier(&self, ou: Ou, lignes: &[(Id, i64)], p: &Porte, insere: bool) -> Result<(), Refus> {
        let portes = || p.objets.iter().filter_map(|id| self.doc.trouver(*id));
        if let Ou::Entre(g, _) = ou {
            return objets::accepte(self.doc, g, portes());
        }
        let en_temps_seul = matches!(ou, Ou::Racine(_)) && !p.copier && portes().zip(lignes).all(|(o, (_, l))| o.lane == *l);
        let au_premier = matches!(ou, Ou::Racine(_) | Ou::Sort(_));
        if au_premier && !insere && !en_temps_seul && occupe(self.doc, lignes, p.copier) {
            Err(Refus::LigneInfinie)
        } else {
            Ok(())
        }
    }
}

/// Un infini n'a que lui sur sa ligne ; une copie d'infini en prendra une à elle.
fn occupe(doc: &Document, lignes: &[(Id, i64)], copier: bool) -> bool {
    lignes.iter().any(|(id, ligne)| {
        let infini = doc.trouver(*id).is_some_and(Objet::est_bus_infini);
        let reste = |o: &&Arc<Objet>| o.lane == *ligne && (copier || lignes.iter().all(|(id, _)| *id != o.id));
        !(infini && copier) && doc.items.iter().filter(reste).any(|o| infini || o.est_bus_infini())
    })
}

/// Lâche ce que la main porte. Refusé, rien ne change.
pub fn lacher(a: &mut Atelier, p: &Porte) -> Result<Lache, Refus> {
    let doc = a.doc.clone();
    let tenu = p.objets.first().copied();
    let source = match tenu {
        Some(id) => chemin(&doc, id).iter().rev().nth(1).map(|g| g.id),
        None => p.notes.first().and_then(|m| m.parent),
    };
    let vue = Vue { doc: &doc, lignes: montre::lignes(&doc), source };
    let insertion = p.avant.and_then(|l| vue.insertion(l, p));
    let depart = tenu.and_then(|id| vue.lignes.iter().find(|l| l.objet.id == id)).map(|l| l.affichee);
    let depart = depart.or(p.notes.first().map(|m| m.affichee)).unwrap_or(0);
    let montree = insertion.as_ref().map_or(depart + p.dl, |i| i.montree);
    let mut r = Lache { ou: Ou::Notes, montree, insertion, objets: vec![], notes: vec![] };

    let rangs: HashMap<Id, i64> = {
        let portees = vue.portees(p);
        let rang: BTreeSet<i64> = portees.values().copied().collect();
        let rang: HashMap<i64, i64> = rang.into_iter().zip(0..).collect();
        portees.into_iter().map(|(id, l)| (id, rang[&l])).collect()
    };
    // Les places des commentaires se lisent avant que les lignes ne bougent.
    let places: Vec<(Option<Id>, i64)> = p
        .notes
        .iter()
        .map(|m| match &r.insertion {
            Some(i) => (i.dans, i.ligne + m.note.id.and_then(|id| rangs.get(&id)).unwrap_or(&0)),
            None if p.dl == 0 => (m.parent, m.note.lane),
            None => montre::place_a_la_ligne(&vue.lignes, &doc, m.affichee + p.dl, |_| false),
        })
        .collect();
    let debuts = p.objets.iter().filter_map(|id| doc.trouver(*id)).filter(|o| !o.est_bus_infini()).map(|o| o.start_time);
    let dt = zone::voyage(debuts.chain(p.notes.iter().map(|m| m.note.start_time)), p.dt);
    let dt = if doc.time_locked { 0.0 } else { dt };

    if let Some(tenue) = tenu.and_then(|id| doc.trouver(id)).map(|o| o.lane) {
        r.ou = match &r.insertion {
            None => vue.ou(montree, p),
            Some(i) => {
                let ligne = i.ligne + tenu.and_then(|id| rangs.get(&id)).unwrap_or(&0);
                match (i.dans, source) {
                    (dans, source) if dans.is_some() && dans == source => Ou::DansSaSource(ligne),
                    (Some(g), _) => Ou::Entre(g, ligne),
                    (None, Some(_)) => Ou::Sort(ligne),
                    (None, None) => Ou::Racine(ligne),
                }
            }
        };
        let (dans, base) = match r.ou {
            Ou::Nulle | Ou::Notes => return Ok(r),
            Ou::DansSaSource(l) => (source, l),
            Ou::Entre(g, l) => (Some(g), l),
            Ou::Sort(l) | Ou::Racine(l) => (None, l),
        };
        let ligne = |o: &Objet| match &r.insertion {
            Some(i) => i.ligne + rangs.get(&o.id).unwrap_or(&0),
            None => (base + o.lane - tenue).max(0),
        };
        let lignes: Vec<(Id, i64)> = p.objets.iter().filter_map(|id| doc.trouver(*id)).map(|o| (o.id, ligne(o))).collect();
        vue.verifier(r.ou, &lignes, p, r.insertion.is_some())?;
        faire_la_place(a, source, r.insertion.as_ref());
        r.objets = if p.copier {
            poser_des_copies(a, &doc, &lignes, (source, dans), dt)
        } else {
            groupes::transporter(a, &lignes, dans, dt);
            p.objets.to_vec()
        };
    } else if !p.notes.is_empty() {
        faire_la_place(a, source, r.insertion.as_ref());
    }
    if dt.abs() > 1e-9 || p.dl != 0 || r.insertion.is_some() {
        r.notes = porter_les_notes(a, p.notes.iter().zip(places), dt, p.copier);
    }
    Ok(r)
}

/// D'un seul passage par liste : tout ce qui est dessous peut bouger.
pub(crate) fn faire_la_place(a: &mut Atelier, source: Option<Id>, insertion: Option<&Insertion>) {
    let Some(i) = insertion else { return };
    let lignes: HashMap<Id, i64> = i.changements.iter().copied().collect();
    let pousser = |items: &mut Liste<Arc<Objet>>, notes: &mut Liste<Commentaire>| {
        for o in items.iter_mut() {
            if let Some(l) = lignes.get(&o.id) {
                Arc::make_mut(o).lane = *l;
            }
        }
        for c in notes.iter_mut() {
            c.lane = c.id.and_then(|id| lignes.get(&id)).copied().unwrap_or(c.lane);
        }
    };
    for liste in HashSet::from([source, i.dans]) {
        let Some(g) = liste else {
            pousser(&mut a.doc.items, &mut a.doc.comments);
            continue;
        };
        modifier(&mut a.doc, g, |o| {
            if let Genre::Groupe(g) = &mut o.kind {
                pousser(&mut g.children, &mut o.comments);
            }
        });
    }
}

/// Une copie de chacun, groupes fermés. Ce qu'ils s'envoient entre eux vise les copies (M-EDI-25).
fn poser_des_copies(
    a: &mut Atelier,
    doc: &Document,
    lignes: &[(Id, i64)],
    (source, dans): (Option<Id>, Option<Id>),
    dt: f64,
) -> Vec<Id> {
    let mut copies = Paires::new();
    let mut arrivants = vec![];
    for (id, ligne) in lignes {
        let Some(o) = doc.trouver(*id) else { continue };
        let mut objet = a.copier(o, place::voyage(o, source.is_some() && dans.is_none(), dt), &mut copies);
        objet.lane = *ligne;
        if let Genre::Groupe(g) = &mut objet.kind {
            g.is_expanded = false;
        }
        arrivants.push(zone::Arrivant { objet, parent: dans, cadre: tempo::cadre_de(doc, *id), avant: o.start_time });
    }
    arrivants.iter_mut().for_each(|n| viser_les_copies(&mut n.objet, &copies));
    zone::poser(a, arrivants)
}

fn porter_les_notes<'n>(
    a: &mut Atelier,
    notes: impl Iterator<Item = (&'n Montre, (Option<Id>, i64))>,
    dt: f64,
    copier: bool,
) -> Vec<Id> {
    let mut poses = vec![];
    for (m, (parent, lane)) in notes {
        let Some(avant) = m.note.id else { continue };
        // Un groupe recouvert par ce qu'on vient de poser n'est plus là : le commentaire reste où il était, sinon au premier niveau.
        let ferme = |g: Option<Id>| g.is_some_and(|g| a.doc.trouver(g).is_none());
        let (parent, lane) = match (ferme(parent), ferme(m.parent)) {
            (false, _) => (parent, lane),
            (true, _) if copier => continue,
            (true, false) => (m.parent, m.note.lane),
            (true, true) => (None, montre::ligne_de_base(&a.doc, m.affichee)),
        };
        let id = if copier { (a.ids)() } else { avant };
        let neuve = Commentaire {
            id: Some(id),
            start_time: place::plancher(m.note.start_time, m.note.start_time + dt),
            lane,
            ..m.note.clone()
        };
        // Son groupe, recouvert au milieu, a pu le laisser à son morceau droit : il part d'où il est maintenant.
        if !copier && let Some(ici) = notes::trouver(&a.doc, avant).map(|t| t.0).filter(|ici| *ici != parent) {
            notes::dans_la_liste(&mut a.doc, ici, |l| l.garder(|c| c.id != Some(avant)));
        }
        notes::dans_la_liste(&mut a.doc, parent, |l| match l.iter_mut().find(|c| c.id == Some(id)) {
            Some(c) => *c = neuve,
            None => l.push(neuve),
        });
        poses.push((parent, id));
    }
    notes::regler(&mut a.doc, &poses, a.ids);
    poses.into_iter().map(|(_, id)| id).collect()
}

// Un bloc tenu par un infini

/// Ce qu'a fait un bloc porté par un infini.
#[derive(Debug, Default)]
pub struct Bloc {
    /// Faux : refusé, ou rien à faire.
    pub bouge: bool,
    pub montrees: i64,
    pub lignes: i64,
    pub objets: Vec<Id>,
    pub notes: Vec<Id>,
}

/// Porte `dl` lignes affichées plus bas cet infini et ce qui est pris avec lui au premier niveau. Jamais dans le temps ; refusé en entier.
pub fn porter_un_bloc(a: &mut Atelier, tenu: Id, pris: &[Id], commentaires: &[Id], dl: i64, copier: bool) -> Bloc {
    let doc = a.doc.clone();
    let bloc: Vec<&Arc<Objet>> = doc.items.iter().filter(|o| o.id == tenu || pris.contains(&o.id)).collect();
    let Some(infini) = doc.trouver(tenu) else { return Bloc::default() };
    let montree = |ligne: i64| montre::ligne_montree_chez(&doc.items, ligne);
    let haut = bloc.iter().map(|o| o.lane).min().unwrap_or(0);
    let montrees = dl.max(-montree(haut));
    let lignes = (montre::ligne_de_base(&doc, montree(infini.lane) + montrees) - infini.lane).max(-haut);
    let mut r = Bloc { montrees, lignes, ..Bloc::default() };
    let places: Vec<(Id, i64)> = bloc.iter().map(|o| (o.id, o.lane + lignes)).collect();
    if lignes == 0 || places.is_empty() || occupe(&doc, &places, copier) {
        return r;
    }
    r.bouge = true;
    if copier {
        r.objets = poser_des_copies(a, &doc, &places, (None, None), 0.0);
    } else {
        groupes::transporter(a, &places, None, 0.0);
        r.objets = places.iter().map(|(id, _)| *id).collect();
    }
    recouvre::demeler(a, &doc);
    let libres = doc.comments.iter().filter(|c| c.id.is_some_and(|id| commentaires.contains(&id)));
    let libres: Vec<Montre> = libres.map(|c| Montre { note: c.clone(), parent: None, profondeur: 0, affichee: 0 }).collect();
    let places: Vec<_> = libres.iter().map(|m| (None, (m.note.lane + lignes).max(0))).collect();
    r.notes = porter_les_notes(a, libres.iter().zip(places), 0.0, copier);
    r
}

// Un bord

/// Lâche le bord gauche ou droit de ces objets et de ces commentaires, `dt` plus loin : le plus serré retient les autres. Rend le chemin fait.
pub fn lacher_un_bord(a: &mut Atelier, ids: &[Id], commentaires: &[Id], gauche: bool, dt: f64) -> f64 {
    let objets: Vec<(Id, f64, f64)> =
        ids.iter().filter_map(|id| a.doc.trouver(*id)).map(|o| (o.id, o.start_time, o.duration)).collect();
    let notes: Vec<(Option<Id>, Id, f64, f64)> = montre::commentaires(&a.doc)
        .iter()
        .filter_map(|(g, c)| Some((g.map(|g| g.id), c.id.filter(|id| commentaires.contains(id))?, c.start_time, c.duration)))
        .collect();
    let reserves = ids.iter().filter_map(|id| a.doc.trouver(*id)).map(|o| (o.start_time, croises::reserve(o)));
    let mur = |debut: f64| if debut < -1e-9 { 0.0 } else { -debut };
    let (bas, haut) = if gauche {
        let bas = reserves.map(|(debut, (avant, _))| mur(debut).max(-avant)).chain(notes.iter().map(|n| mur(n.2)));
        let courts = objets.iter().map(|o| o.2 - bords::DUREE_MIN).chain(notes.iter().map(|n| n.3 - notes::COURT));
        (bas.fold(f64::NEG_INFINITY, f64::max), courts.fold(f64::INFINITY, f64::min))
    } else {
        let courts = objets.iter().map(|o| bords::DUREE_MIN - o.2).chain(notes.iter().map(|n| notes::COURT - n.3));
        (courts.fold(f64::NEG_INFINITY, f64::max), reserves.map(|(_, (_, apres))| apres).fold(f64::INFINITY, f64::min))
    };
    let d = dt.min(haut).max(bas);
    if d.abs() < 1e-9 {
        return 0.0;
    }
    let avant = a.doc.clone();
    croises::en_suivant(a, ids, |a| {
        for (id, debut, duree) in &objets {
            if gauche { a.rogner(*id, debut + d, duree - d) } else { a.finir_a(*id, duree + d) }
        }
    });
    objets.iter().for_each(|(id, ..)| recouvre::regler(a, *id));
    recouvre::demeler(a, &avant);
    let mut poses = vec![];
    for (parent, id, debut, duree) in notes {
        notes::dans_la_liste(&mut a.doc, parent, |l| {
            if let Some(c) = l.iter_mut().find(|c| c.id == Some(id)) {
                (c.start_time, c.duration) = if gauche { (debut + d, duree - d) } else { (debut, duree + d) };
            }
        });
        poses.push((parent, id));
    }
    let ids: Ids = a.ids;
    notes::regler(&mut a.doc, &poses, ids);
    d
}
