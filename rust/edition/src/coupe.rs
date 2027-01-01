//! Couper (M-EDI-11 à 15).

use crate::arbre::chemin;
use crate::bords::face_neuve;
use crate::copie::{Atelier, Paires, viser_les_copies};
use crate::{croises, midi, reglages, tempo};
use objekat_modele::courbes::{Courbe, Marqueur};
use objekat_modele::json::Liste;
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::HashSet;
use std::sync::Arc;

/// Dans un groupe, une coupe si près d'un bord n'en est pas une.
const MARGE: f64 = 0.01;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Cote {
    Gauche,
    Droite,
}

/// Ce qu'une coupe a donné.
#[derive(Debug, Default)]
pub struct Coupe {
    pub morceaux: Vec<Id>,
    /// Le morceau droit prend la place de l'objet dans la sélection.
    pub suivent: Vec<(Id, Id)>,
}

/// Coupe ces objets à `t`, et ne garde qu'un côté si on le demande. `fenetre` : d'un groupe, seule la fenêtre est coupée, et chaque moitié
/// garde tout le contenu.
pub fn couper(a: &mut Atelier, ids: &[Id], t: f64, garder: Option<Cote>, fenetre: bool) -> Coupe {
    let mut ids: Vec<Id> = ids.iter().copied().filter(|id| a.doc.trouver(*id).is_some_and(|o| !o.est_bus_infini())).collect();
    if fenetre {
        ids = sans_descendants(&a.doc, &ids);
    }
    let mut paires = croises::autour(&a.doc, &ids);
    let mut r = Coupe::default();
    for id in ids {
        let Some(avant) = a.doc.trouver(id).cloned() else { continue };
        let Some(neuf) = couper_un(a, id, t, fenetre) else { continue };
        paires.iter_mut().filter(|p| p.0 == id).for_each(|p| p.0 = neuf);
        let (gauche, droite) = (t - avant.start_time, avant.start_time + avant.duration - t);
        let plus_court = match garder {
            None => {
                r.morceaux.extend([id, neuf]);
                droite < gauche - 1e-9
            }
            Some(Cote::Gauche) => {
                a.oter(neuf);
                // La matière retirée emporte sa part du fondu (M-EDI-13).
                let fondu = (gauche - (avant.duration - avant.fade_out)).max(0.0);
                if fondu > 0.0 {
                    a.avec(id, |o, _, _, _| {
                        reglages::fondre_la_sortie(o, fondu);
                        o.fade_out_curve = avant.fade_out_curve.clone();
                    });
                }
                r.morceaux.push(id);
                false
            }
            Some(Cote::Droite) => {
                a.oter(id);
                r.morceaux.push(neuf);
                true
            }
        };
        if plus_court {
            r.suivent.push((id, neuf));
        }
    }
    paires.into_iter().for_each(|(g, d)| croises::refaire(&mut a.doc, g, d));
    r
}

/// Sans ceux qu'un groupe de la liste contient.
fn sans_descendants(doc: &Document, ids: &[Id]) -> Vec<Id> {
    let pris: HashSet<Id> = ids.iter().copied().collect();
    let libre = |id: &&Id| chemin(doc, **id).iter().rev().skip(1).all(|g| !pris.contains(&g.id));
    ids.iter().filter(libre).copied().collect()
}

/// Coupe un objet à l'instant `t` ; rend le morceau droit, ou rien si `t` n'est pas dedans. Le gauche garde l'identifiant.
pub fn couper_un(a: &mut Atelier, id: Id, t: f64, fenetre: bool) -> Option<Id> {
    let (o, dedans) = {
        let chemin = chemin(&a.doc, id);
        ((*chemin.last()?).clone(), chemin.len() > 1)
    };
    let (s, marge) = (t - o.start_time, if o.est_groupe() || (o.clip().is_some() && !dedans) { 0.0 } else { MARGE });
    if s <= marge || s >= o.duration - marge {
        return None;
    }
    let cadre = tempo::cadre_de(&a.doc, id);
    if !o.est_groupe() {
        let (gauche, droite) = moities(a, &o, t, &cadre);
        let neuf = droite.id;
        a.dans_sa_liste(id, |liste, i| {
            liste[i] = Arc::new(gauche);
            let rang = if dedans { i + 1 } else { liste.len() };
            liste.insert(rang, Arc::new(droite));
        });
        if o.est_aux() {
            a.doubler_les_envois(id, neuf);
        }
        return Some(neuf);
    }
    let mut copies = Paires::new();
    let (mut gauche, mut droite) = moities(a, &o, t, &cadre);
    gauche = a.chaines_neuves(&gauche);
    if !boucler_la_droite(a, &o, &mut droite, t, &cadre, &mut copies) {
        if fenetre {
            remplir(&mut droite, o.enfants().iter().map(|e| Arc::new(a.copier(e, 0.0, &mut copies))).collect());
            droite.comments = a.commentaires(&o.comments, 0.0);
        } else {
            repartir(a, &o, &mut gauche, &mut droite, t, &cadre, &mut copies);
        }
    }
    if let Genre::Groupe(g) = &mut droite.kind {
        g.children.iter_mut().for_each(|e| viser_les_copies(Arc::make_mut(e), &copies));
    }
    let neuf = droite.id;
    a.dans_sa_liste(id, |liste, _| {
        liste.garder(|o| o.id != id);
        liste.extend([Arc::new(gauche), Arc::new(droite)]);
    });
    Some(neuf)
}

/// Les deux côtés d'un objet coupé à l'instant `t`, sans le contenu d'un groupe. Les faces ouvertes n'ont pas de fondu (M-EDI-12).
pub fn moities(a: &mut Atelier, o: &Objet, t: f64, cadre: &Cadre) -> (Objet, Objet) {
    let s = t - o.start_time;
    let (ag, ad) = couper_les_courbes(&o.automation, s);
    let (mg, md) = couper_les_marqueurs(&o.markers, s, a);
    let mut gauche = Objet { automation: ag, markers: mg, duration: s, ..o.clone() };
    face_neuve(&mut gauche.fade_out, &mut gauche.fade_out_curve);
    gauche.fade_in = gauche.fade_in.min(s);
    let droite = Objet { automation: ad, markers: md, start_time: t, duration: o.duration - s, ..o.clone() };
    let mut droite = a.deriver(&droite);
    face_neuve(&mut droite.fade_in, &mut droite.fade_in_curve);
    droite.fade_out = droite.fade_out.min(droite.duration);
    if let Some(l) = o.lecture() {
        gauche.prendre_la_matiere(&l, 0.0);
        droite.prendre_la_matiere(&l, s);
    }
    if o.est_midi() {
        let sequences = &a.doc.midi_sequences;
        midi::morceau(&mut gauche, o.start_time, 0.0, Some(s), cadre, sequences, a.ids);
        midi::morceau(&mut droite, o.start_time, s, None, cadre, sequences, a.ids);
    }
    (gauche, droite)
}

fn couper_les_courbes(courbes: &Liste<Courbe>, s: f64) -> (Liste<Courbe>, Liste<Courbe>) {
    let (mut g, mut d) = (courbes.clone(), courbes.clone());
    for (i, c) in courbes.iter().enumerate().filter(|(_, c)| !c.points.is_empty()) {
        (g[i], d[i]) = c.couper(s);
    }
    (g, d)
}

/// Une région que la coupe traverse est coupée avec l'objet.
fn couper_les_marqueurs(marqueurs: &Liste<Marqueur>, s: f64, a: &mut Atelier) -> (Liste<Marqueur>, Liste<Marqueur>) {
    let (mut g, mut d) = (marqueurs.clone(), marqueurs.clone());
    g.garder(|m| m.time < s);
    d.garder(|m| m.time >= s || (m.est_region() && m.time + m.duration > s));
    for m in g.iter_mut().filter(|m| m.est_region()) {
        m.duration = m.duration.min(s - m.time);
    }
    for m in d.iter_mut() {
        if m.time < s {
            (m.id, m.duration) = (Some((a.ids)()), m.time + m.duration - s);
        }
        m.time = (m.time - s).max(0.0);
    }
    (g, d)
}

fn remplir(groupe: &mut Objet, enfants: Vec<Arc<Objet>>) {
    if let Genre::Groupe(g) = &mut groupe.kind {
        *g.children = enfants;
    }
}

/// Le contenu d'un groupe coupé va de chaque côté ; ce que la coupe traverse est coupé.
fn repartir(a: &mut Atelier, o: &Objet, gauche: &mut Objet, droite: &mut Objet, t: f64, cadre: &Cadre, copies: &mut Paires) {
    let cadre = o.own_tempo.as_deref().unwrap_or(cadre);
    let (mut g, mut d) = (vec![], vec![]);
    for e in o.enfants() {
        let (eg, ed) = fendre(a, e, t, cadre, copies);
        g.extend(eg);
        d.extend(ed);
    }
    remplir(gauche, g);
    remplir(droite, d);
    gauche.comments.garder(|c| c.start_time < t);
    droite.comments.garder(|c| c.start_time >= t);
}

type Moitie = Option<Arc<Objet>>;

/// Ce que l'instant `t` laisse d'un objet de chaque côté. Un aux ne se coupe pas : il va où il dure le plus.
fn fendre(a: &mut Atelier, o: &Arc<Objet>, t: f64, cadre: &Cadre, copies: &mut Paires) -> (Moitie, Moitie) {
    let (gauche, droite) = (t - o.start_time, o.start_time + o.duration - t);
    if droite <= 0.0 || (o.est_aux() && gauche > 0.0 && gauche >= droite) {
        return (Some(o.clone()), None);
    }
    if gauche <= 0.0 || o.est_aux() {
        return (None, Some(o.clone()));
    }
    let (mut g, mut d) = moities(a, o, t, cadre);
    if o.est_groupe() && !boucler_la_droite(a, o, &mut d, t, cadre, copies) {
        repartir(a, o, &mut g, &mut d, t, cadre, copies);
    }
    copies.insert(o.id, d.id);
    (Some(Arc::new(g)), Some(Arc::new(d)))
}

/// Un groupe en boucle est une fenêtre sur un motif : rien n'y est coupé, le droit en reçoit une copie calée sur son tour (M-GRP-08).
fn boucler_la_droite(a: &mut Atelier, o: &Objet, droite: &mut Objet, t: f64, cadre: &Cadre, copies: &mut Paires) -> bool {
    let Some(h) = o.hublot(t, false) else { return false };
    let enfants: Vec<Objet> = o.enfants().iter().map(|e| a.copier(e, h.deplace, copies)).collect();
    let suit = o.own_tempo.is_none() && h.deplace != 0.0;
    let enfants = enfants.into_iter().map(|e| {
        let e = if suit { tempo::recompter(&e, cadre, cadre, h.deplace, &a.doc.midi_sequences, a.ids) } else { e };
        Arc::new(e)
    });
    remplir(droite, enfants.collect());
    droite.comments = a.commentaires(&o.comments, h.deplace);
    if let Some(c) = &mut droite.own_tempo {
        Arc::make_mut(c).origin += h.deplace;
    }
    (droite.loop_range_start, droite.loop_range_end) = (Some(h.debut), Some(h.fin));
    true
}
