//! Éclater un clip : le couper en plusieurs endroits et ranger les morceaux dans un groupe neuf.

use crate::bords::face_neuve;
use crate::copie::Atelier;
use crate::coupe::couper_un;
use crate::{Refus, arbre, croises, objets, recouvre};
use objekat_modele::{Document, Id, Objet};
use std::collections::BTreeMap;
use std::sync::Arc;

/// Un morceau plus court est refusé.
const COURT: f64 = 0.005;

#[derive(Clone, Debug)]
pub struct Morceau {
    pub id: Id,
    pub debut: f64,
    pub duree: f64,
    pub ligne: i64,
    pub entree: f64,
    pub sortie: f64,
}

#[derive(Debug)]
pub struct Eclat {
    pub groupe: Id,
    pub morceaux: Vec<Morceau>,
    /// Avec `par_ligne` : le groupe de chaque ligne.
    pub lignes: Vec<Id>,
}

/// Comment ranger les morceaux.
#[derive(Clone, Debug, Default)]
pub struct Rangement {
    /// La ligne de chaque morceau.
    pub lignes: Vec<i64>,
    /// Un nom par ligne.
    pub noms: Option<Vec<String>>,
    pub nom: Option<String>,
    /// Un groupe fermé par ligne.
    pub par_ligne: bool,
    /// Secondes de fondu croisé à chaque coupe.
    pub fondu: f64,
}

/// Les coupes demandées vont dans l'objet, dans l'ordre, et laissent des morceaux assez longs.
pub fn verifier(doc: &Document, id: Id, coupes: &[f64], r: &Rangement) -> Result<(), Refus> {
    let o = doc.trouver(id).ok_or(Refus::ObjetInconnu(id))?;
    if o.loop_enabled {
        return Err(Refus::EclaterBoucle);
    }
    if r.lignes.len() != coupes.len() + 1 {
        return Err(Refus::EclaterLignes);
    }
    let fin = o.start_time + o.duration;
    let mut avant = o.start_time;
    for c in coupes {
        if *c <= avant + COURT || *c >= fin - 1e-9 {
            return Err(Refus::EclaterCoupes);
        }
        avant = *c;
    }
    if coupes.is_empty() {
        return Err(Refus::EclaterCoupes);
    }
    if fin - avant < COURT {
        return Err(Refus::EclaterCourt);
    }
    let n = r.lignes.iter().max().map_or(0, |l| l + 1);
    if r.noms.as_ref().is_some_and(|noms| noms.len() as i64 != n) || r.lignes.iter().any(|l| *l < 0) {
        return Err(Refus::EclaterLignes);
    }
    Ok(())
}

/// `frequence` : celle du fichier. Une coupe tombe sur un échantillon, pour que les deux morceaux lisent le même.
pub fn eclater(a: &mut Atelier, id: Id, coupes: &[f64], r: &Rangement, frequence: Option<f64>) -> Result<Eclat, Refus> {
    verifier(&a.doc, id, coupes, r)?;
    let Some(avant) = a.doc.trouver(id).cloned() else { return Err(Refus::ObjetInconnu(id)) };
    let parent = arbre::chemin(&a.doc, id).iter().rev().nth(1).map(|g| g.id);
    let (debut, fin) = (avant.start_time, avant.start_time + avant.duration);
    let paires = croises::autour(&a.doc, &[id]);
    let mut ids = vec![id];
    let mut passe = debut;
    for c in coupes {
        let pile = frequence.map_or(*c, |f| (c * f).round() / f);
        passe = if pile > passe + COURT && pile < fin - 1e-9 { pile } else { *c };
        ids.push(couper_un(a, ids[ids.len() - 1], passe, false).ok_or(Refus::EclaterCoupes)?);
    }
    let mut pris: Vec<Objet> = ids.iter().filter_map(|id| a.doc.trouver(*id).cloned()).collect();
    ids.iter().for_each(|id| a.oter(*id));
    let nom = |ligne: i64| r.noms.as_ref().and_then(|n| n.get(ligne as usize)).cloned();
    for (o, ligne) in pris.iter_mut().zip(&r.lignes) {
        o.lane = *ligne;
        if !r.par_ligne && r.noms.is_some() {
            o.label = nom(*ligne);
        }
    }
    let inverse = avant.clip().is_some_and(|c| c.is_reversed);
    if r.fondu > 0.0 && !inverse {
        croiser(&mut pris, r.fondu);
    }
    let fondu = |f: f64, touche: bool| if touche { f } else { 0.0 };
    let n = pris.len();
    let croise = |i: usize| i > 0 && i < n && pris[i].start_time < pris[i - 1].start_time + pris[i - 1].duration - 1e-9;
    let morceaux = pris.iter().enumerate().map(|(i, o)| Morceau {
        id: o.id,
        debut: o.start_time,
        duree: o.duration,
        ligne: o.lane,
        entree: fondu(o.fade_in, croise(i)),
        sortie: fondu(o.fade_out, croise(i + 1)),
    });
    let morceaux = morceaux.collect();
    let mut enfants: Vec<Arc<Objet>> = vec![];
    let mut lignes = vec![];
    if r.par_ligne {
        let mut par_ligne: BTreeMap<i64, Vec<Arc<Objet>>> = BTreeMap::new();
        for o in pris {
            par_ligne.entry(o.lane).or_default().push(Arc::new(Objet { lane: 0, ..o }));
        }
        for (ligne, dedans) in par_ligne {
            let de = dedans.iter().map(|o| o.start_time).fold(f64::INFINITY, f64::min);
            let jusqu = dedans.iter().map(|o| o.start_time + o.duration).fold(f64::NEG_INFINITY, f64::max);
            let mut g = Objet::groupe((a.ids)(), de, jusqu - de, dedans);
            (g.lane, g.stem_id, g.label) = (ligne, avant.stem_id, nom(ligne));
            lignes.push(g.id);
            enfants.push(Arc::new(g));
        }
    } else {
        enfants.extend(pris.into_iter().map(Arc::new));
    }
    let mut g = Objet::groupe((a.ids)(), debut, avant.duration, enfants);
    (g.lane, g.stem_id, g.label) = (avant.lane, avant.stem_id, r.nom.clone());
    let groupe = g.id;
    objets::ranger(&mut a.doc, parent, g);
    // Un crossfade ne traverse pas le bord d'un groupe : il se referme, comme quand on groupe un seul de ses côtés (M-CRB-16).
    for (g, d) in &paires {
        croises::refaire(&mut a.doc, if *g == id { ids[ids.len() - 1] } else { *g }, *d);
        recouvre::regler(a, groupe);
    }
    Ok(Eclat { groupe, morceaux, lignes })
}

/// Chaque coupe devient un fondu croisé, au plus le tiers du plus court des deux.
fn croiser(morceaux: &mut [Objet], demande: f64) {
    let durees: Vec<f64> = morceaux.iter().map(|o| o.duration).collect();
    for k in 1..morceaux.len() {
        let (avant, apres) = morceaux.split_at_mut(k);
        let (g, d) = (&mut avant[k - 1], &mut apres[0]);
        let Some((decalage, vitesse)) = d.clip().map(|c| (c.source_offset, c.speed_ratio.max(0.0001))) else { continue };
        let f = demande.min(durees[k - 1].min(durees[k]) / 3.0).max(0.0);
        let f = f.min(2.0 * decalage / vitesse); // rien avant le début du fichier
        if f <= 0.0 {
            continue;
        }
        let h = f / 2.0;
        face_neuve(&mut g.fade_out, &mut g.fade_out_curve);
        face_neuve(&mut d.fade_in, &mut d.fade_in_curve);
        (g.duration, g.fade_out, d.fade_in) = (g.duration + h, f, f);
        let lu = d.lecture();
        (d.start_time, d.duration) = (d.start_time - h, d.duration + h);
        d.automation.iter_mut().for_each(|c| c.decaler(-h));
        d.markers.iter_mut().for_each(|m| m.time += h);
        if let Some(l) = lu {
            d.prendre_la_matiere(&l, -h);
        }
    }
}
