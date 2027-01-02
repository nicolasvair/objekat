//! Poser un objet, en enlever.

use crate::arbre::{chemin, modifier};
use crate::{Refus, croises};
use objekat_modele::json::Liste;
use objekat_modele::{Document, Genre, Id, Objet, anciens, montre};
use std::collections::HashSet;
use std::sync::Arc;

/// Où un objet se pose.
#[derive(Clone, Copy, Debug)]
pub enum Place {
    /// Une ligne montrée : le groupe ouvert qui la montre le reçoit, sinon le premier niveau.
    Montree(i64),
    /// Dans ce groupe, ouvert ou non, à cette ligne ; sans ligne, sous tout ce qu'il contient.
    Groupe(Id, Option<i64>),
}

/// Pose `o` à son heure. Ce qu'il recouvre se règle après : [`crate::recouvre::regler`].
pub fn poser(doc: &Document, mut o: Objet, place: Place) -> Result<Document, Refus> {
    let groupe = match place {
        Place::Montree(ligne) => {
            let ligne = ligne.max(0);
            let (groupe, chez_lui) = montre::place_a_la_ligne(&montre::lignes(doc), doc, ligne, |_| false);
            o.lane = chez_lui;
            groupe
        }
        Place::Groupe(g, ligne) => {
            let groupe = doc.trouver(g).filter(|g| g.est_groupe()).ok_or(Refus::GroupeInconnu(g))?;
            let dessous = || groupe.enfants().iter().map(|e| e.lane + 1).max().unwrap_or(0);
            o.lane = ligne.unwrap_or_else(dessous).max(0);
            Some(g)
        }
    };
    let mut doc = doc.clone();
    let Some(g) = groupe else {
        if doc.items.iter().any(|b| b.est_bus_infini() && b.lane == o.lane) {
            return Err(Refus::LigneInfinie);
        }
        ranger(&mut doc, None, o);
        return Ok(doc);
    };
    accepte(&doc, g, std::iter::once(&o))?;
    ranger(&mut doc, Some(g), o);
    Ok(doc)
}

/// Un groupe instrument, ou ce qu'il contient, ne prend que des notes (M-MID-07).
pub(crate) fn accepte<'o>(doc: &Document, groupe: Id, mut objets: impl Iterator<Item = &'o Objet>) -> Result<(), Refus> {
    if chemin(doc, groupe).iter().all(|g| g.instruments().rien()) {
        return Ok(());
    }
    objets.find_map(faute_sous_un_instrument).map_or(Ok(()), |f| Err(Refus::GroupeInstrument(f)))
}

/// Ajoute l'objet à ce groupe, dont il prend le stem, ou au premier niveau. Rien n'est vérifié ici.
pub(crate) fn ranger(doc: &mut Document, groupe: Option<Id>, mut o: Objet) {
    let Some(g) = groupe else {
        let stem = o.stem_id;
        donner_le_stem(&mut o, stem);
        return doc.items.push(Arc::new(o));
    };
    modifier(doc, g, |g| {
        donner_le_stem(&mut o, g.stem_id);
        if let Genre::Groupe(k) = &mut g.kind {
            k.children.push(Arc::new(o));
        }
    });
}

/// Un groupe n'a qu'un stem, celui de tout ce qu'il contient.
pub(crate) fn donner_le_stem(o: &mut Objet, stem: Option<Id>) {
    o.stem_id = stem;
    if let Genre::Groupe(g) = &mut o.kind {
        let autre = |e: &&mut Arc<Objet>| e.stem_id != stem || e.est_groupe();
        g.children.iter_mut().filter(autre).for_each(|e| donner_le_stem(Arc::make_mut(e), stem));
    }
}

/// Ce qui, dans `o`, ne peut pas vivre sous un groupe qui porte un instrument : l'instrument couvre tout autre son.
pub(crate) fn faute_sous_un_instrument(o: &Objet) -> Option<&'static str> {
    match &o.kind {
        _ if o.definition_id.is_some() => Some("consolidatedChild"),
        Genre::Clip(_) => Some("audioChild"),
        Genre::Aux(_) => Some("auxChild"),
        _ if !o.instruments().rien() => Some("childWithInstrument"),
        _ => o.enfants().iter().find_map(|e| faute_sous_un_instrument(e)),
    }
}

/// Enlève ces objets et leur contenu, et les envois vers un aux parti. Celui qui se croisait avec l'un d'eux perd le fondu de ce bord.
pub fn enlever(doc: &Document, ids: &[Id]) -> Document {
    fn dans(liste: &Liste<Arc<Objet>>, pris: &HashSet<Id>) -> Option<Liste<Arc<Objet>>> {
        let mut neuve = None;
        let (mut entrees, mut sorties) = (vec![], vec![]);
        for o in liste.iter().filter(|o| pris.contains(&o.id)) {
            let (gauche, droite) = croises::partenaires(liste, o);
            sorties.extend(gauche);
            entrees.extend(droite);
            neuve.get_or_insert_with(|| liste.clone());
        }
        for (i, o) in liste.iter().enumerate().filter(|(_, o)| !pris.contains(&o.id)) {
            if let Some(enfants) = dans_le_groupe(o, pris)
                && let Genre::Groupe(g) = &mut Arc::make_mut(&mut neuve.get_or_insert_with(|| liste.clone())[i]).kind
            {
                g.children = enfants;
            }
        }
        let mut neuve = neuve?;
        for o in neuve.iter_mut() {
            if entrees.contains(&o.id) {
                croises::liberer_l_entree(Arc::make_mut(o));
            }
            if sorties.contains(&o.id) {
                croises::liberer_la_sortie(Arc::make_mut(o));
            }
        }
        neuve.garder(|o| !pris.contains(&o.id));
        Some(neuve)
    }
    fn dans_le_groupe(o: &Objet, pris: &HashSet<Id>) -> Option<Liste<Arc<Objet>>> {
        if let Genre::Groupe(g) = &o.kind { dans(&g.children, pris) } else { None }
    }
    let mut doc = doc.clone();
    let mut aux = false;
    for o in ids.iter().filter_map(|id| doc.trouver(*id)) {
        o.parcourir(&mut |o| aux |= o.est_aux());
    }
    if let Some(items) = dans(&doc.items, &ids.iter().copied().collect()) {
        doc.items = items;
    }
    if aux {
        anciens::oublier_les_aux_partis(&mut doc);
    }
    doc
}

/// Enlève ces commentaires, où qu'ils soient.
pub fn enlever_les_commentaires(doc: &Document, ids: &[Id]) -> Document {
    let pris = |c: &objekat_modele::courbes::Commentaire| c.id.is_some_and(|id| ids.contains(&id));
    let mut doc = doc.clone();
    doc.comments.garder(|c| !pris(c));
    for o in doc.items.iter_mut() {
        Objet::changer(o, &|o| o.comments.iter().any(pris), &mut |o| o.comments.garder(|c| !pris(c)));
    }
    doc
}
