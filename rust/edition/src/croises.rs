//! Deux objets en crossfade : côte à côte sur une ligne, et chacun fondu sur toute la part commune (M-CRB-16). Rien d'autre ne le dit.

use crate::arbre::{chemin, modifier};
use crate::copie::Atelier;
use crate::recouvre::RESTE_MIN;
use crate::reglages::{fondre_l_entree, fondre_la_sortie};
use objekat_modele::courbes::FormeFondu;
use objekat_modele::{Document, Id, Objet};
use std::sync::Arc;

/// L'écart toléré entre un fondu et la part commune.
pub const ECART: f64 = 1e-4;
/// Un crossfade ouvert au plus large reste un crossfade.
pub(crate) const ARRONDI: f64 = 1e-9;

/// `gauche` et `droite` forment un crossfade, dans cet ordre.
pub fn se_croisent(gauche: &Objet, droite: &Objet) -> bool {
    let (fin_g, fin_d) = (gauche.start_time + gauche.duration, droite.start_time + droite.duration);
    let commun = fin_g - droite.start_time;
    gauche.lane == droite.lane
        && droite.start_time > gauche.start_time
        && fin_d > fin_g
        && commun > ECART
        && (gauche.fade_out - commun).abs() <= ECART
        && (droite.fade_in - commun).abs() <= ECART
}

/// Ceux avec qui `o` se croise parmi ses frères : à sa gauche, à sa droite.
pub fn partenaires(freres: &[Arc<Objet>], o: &Objet) -> (Option<Id>, Option<Id>) {
    let gauche = freres.iter().find(|f| se_croisent(f, o)).map(|f| f.id);
    (gauche, freres.iter().find(|f| se_croisent(o, f)).map(|f| f.id))
}

/// Le bord qui passait le relais n'a plus de fondu : ni longueur, ni forme.
pub fn liberer_l_entree(o: &mut Objet) {
    fondre_l_entree(o, 0.0);
    o.fade_in_curve = FormeFondu::droite();
}

pub fn liberer_la_sortie(o: &mut Objet) {
    fondre_la_sortie(o, 0.0);
    o.fade_out_curve = FormeFondu::droite();
}

// Suivre un geste

fn parent(doc: &Document, id: Id) -> Option<&Objet> {
    chemin(doc, id).iter().rev().nth(1).copied()
}

fn freres(doc: &Document, id: Id) -> &[Arc<Objet>] {
    parent(doc, id).map_or(&doc.items, |g| g.enfants())
}

/// Les crossfades où sont ces objets, à relever avant un geste qui bouge leurs bords.
pub fn autour(doc: &Document, ids: &[Id]) -> Vec<(Id, Id)> {
    let mut out = vec![];
    for o in ids.iter().filter_map(|id| doc.trouver(*id)) {
        let (gauche, droite) = partenaires(freres(doc, o.id), o);
        for paire in [droite.map(|d| (o.id, d)), gauche.map(|g| (g, o.id))].into_iter().flatten() {
            if !out.contains(&paire) {
                out.push(paire);
            }
        }
    }
    out
}

/// Après le geste : les fondus prennent la largeur de la part commune, ou s'en vont s'il n'y en a plus.
pub fn refaire(doc: &mut Document, gauche: Id, droite: Id) {
    let commun = doc.trouver(gauche).zip(doc.trouver(droite)).and_then(|(g, d)| {
        let (fin_g, fin_d) = (g.start_time + g.duration, d.start_time + d.duration);
        let commun = fin_g - d.start_time;
        let freres = parent(doc, gauche).map(|p| p.id) == parent(doc, droite).map(|p| p.id);
        let tient = g.lane == d.lane
            && freres
            && commun > ECART
            && d.start_time > g.start_time
            && fin_d > fin_g
            && commun <= g.duration - g.fade_in.max(RESTE_MIN) + ARRONDI
            && commun <= d.duration - d.fade_out.max(RESTE_MIN) + ARRONDI;
        tient.then_some(commun)
    });
    let Some(commun) = commun else {
        modifier(doc, gauche, liberer_la_sortie);
        modifier(doc, droite, liberer_l_entree);
        return;
    };
    modifier(doc, gauche, |o| fondre_la_sortie(o, commun));
    modifier(doc, droite, |o| fondre_l_entree(o, commun));
}

/// Un geste sur les bords de ces objets ; leurs crossfades suivent.
pub fn en_suivant<R>(a: &mut Atelier, ids: &[Id], geste: impl FnOnce(&mut Atelier) -> R) -> R {
    let paires = autour(&a.doc, ids);
    let r = geste(a);
    paires.into_iter().for_each(|(g, d)| refaire(&mut a.doc, g, d));
    r
}

// Les crossfades du projet

#[derive(Clone, Debug, PartialEq)]
pub struct Zone {
    pub gauche: Id,
    pub droite: Id,
    pub groupe: Option<Id>,
    pub ligne: i64,
    pub debut: f64,
    pub fin: f64,
}

/// Une ligne dans l'ordre du temps.
fn rangee(freres: &[Arc<Objet>], ligne: i64) -> Vec<&Objet> {
    let mut r: Vec<&Objet> = freres.iter().filter(|o| o.lane == ligne).map(|o| &**o).collect();
    r.sort_by(|a, b| a.start_time.total_cmp(&b.start_time));
    r
}

fn zone_de(g: &Objet, d: &Objet, groupe: Option<Id>) -> Option<Zone> {
    let fin = g.start_time + g.duration;
    se_croisent(g, d).then_some(Zone { gauche: g.id, droite: d.id, groupe, ligne: g.lane, debut: d.start_time, fin })
}

/// Tous, à toute profondeur, ligne par ligne.
pub fn zones(doc: &Document) -> Vec<Zone> {
    fn dans(liste: &[Arc<Objet>], groupe: Option<Id>, out: &mut Vec<Zone>) {
        let mut lignes: Vec<i64> = liste.iter().map(|o| o.lane).collect();
        lignes.sort_unstable();
        lignes.dedup();
        for ligne in lignes {
            out.extend(rangee(liste, ligne).windows(2).filter_map(|v| zone_de(v[0], v[1], groupe)));
        }
        liste.iter().filter(|o| o.est_groupe()).for_each(|g| dans(g.enfants(), Some(g.id), out));
    }
    let mut out = vec![];
    dans(&doc.items, None, &mut out);
    out
}

/// Le crossfade de ces deux-là, donnés dans un ordre ou dans l'autre.
pub fn zone(doc: &Document, a: Id, b: Id) -> Option<Zone> {
    let (a, b) = (doc.trouver(a)?, doc.trouver(b)?);
    let (g, d) = if a.start_time <= b.start_time { (a, b) } else { (b, a) };
    zone_de(g, d, parent(doc, g.id).map(|p| p.id))
}

/// Les deux objets dont le bord commun est le plus proche de `t`, sur cette ligne de ce groupe.
pub fn jointure(doc: &Document, t: f64, ligne: i64, groupe: Option<Id>) -> Option<(Id, Id)> {
    let freres = groupe.and_then(|g| doc.trouver(g)).filter(|g| g.est_groupe()).map_or(&doc.items[..], |g| g.enfants());
    let rangee = rangee(freres, ligne);
    let paires = rangee.windows(2).filter_map(|v| {
        let (debut, fin) = (v[1].start_time, v[0].start_time + v[0].duration);
        (fin >= debut - ECART).then(|| ((debut - t).max(t - fin).max(0.0), (v[0].id, v[1].id)))
    });
    paires.reduce(|a, b| if b.0 < a.0 { b } else { a }).map(|(_, p)| p)
}

// Ouvrir, fermer

/// Pourquoi une jointure ne s'ouvre pas.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Blocage {
    PasVoisins,
    Ecart,
    ImageEtSon,
    Hublot,
    SansMatiere,
    TropLarge,
}

/// Le bord de la zone qui ne bouge pas.
#[derive(Clone, Copy, Debug)]
pub enum Tenu {
    Debut(f64),
    Fin(f64),
}

/// Un bord traverse d'abord l'écart qui les sépare.
#[derive(Clone, Copy, Debug)]
pub enum Approche {
    Gauche(f64),
    Droite(f64),
}

/// Ce qu'on demande ; ce qu'on obtient est borné par ce que les deux objets ont à donner.
#[derive(Clone, Copy, Debug, Default)]
pub struct Demande {
    pub largeur: f64,
    pub debut: Option<f64>,
    pub tenu: Option<Tenu>,
    pub approche: Option<Approche>,
}

/// Ce que le fichier d'un clip a encore derrière chaque bord, en secondes de timeline.
/// De combien chaque bord d'un objet peut s'ouvrir avant que sa matière ne manque.
pub(crate) fn reserve(o: &Objet) -> (f64, f64) {
    let Some(l) = o.lecture().filter(|l| l.fichier > 0.0 && !o.loop_enabled) else { return (f64::INFINITY, f64::INFINITY) };
    let joue = l.vitesse.source(l.duree);
    let (avant, apres) = (l.decalage.max(0.0), (l.fichier - l.decalage - joue).max(0.0));
    let (avant, apres) = if l.inverse { (apres, avant) } else { (avant, apres) };
    ((-l.vitesse.instant(-avant)).max(0.0), (l.vitesse.instant(joue + apres) - l.duree).max(0.0))
}

/// Ouvre la jointure de ces deux objets, ou change la largeur de leur crossfade. 0 le ferme, bord à bord.
pub fn ouvrir(a: &mut Atelier, un: Id, deux: Id, demande: Demande) -> Result<(), Blocage> {
    let (x, y) = a.doc.trouver(un).zip(a.doc.trouver(deux)).ok_or(Blocage::PasVoisins)?;
    if x.lane != y.lane || parent(&a.doc, un).map(|p| p.id) != parent(&a.doc, deux).map(|p| p.id) {
        return Err(Blocage::PasVoisins);
    }
    if !x.est_groupe() && !y.est_groupe() && x.est_image() != y.est_image() {
        return Err(Blocage::ImageEtSon);
    }
    let (g, d) = if x.start_time > y.start_time { (y, x) } else { (x, y) };
    if g.est_hublot() || d.est_hublot() {
        return Err(Blocage::Hublot);
    }
    let (mut fin_g, mut debut_d, fin_d) = (g.start_time + g.duration, d.start_time, d.start_time + d.duration);
    let (mut reste_g, mut reste_d) = (reserve(g).1, reserve(d).0);
    match demande.approche {
        Some(Approche::Gauche(e)) if e > 0.0 => (fin_g, reste_g) = (fin_g + e, reste_g - e),
        Some(Approche::Droite(e)) if e > 0.0 => (debut_d, reste_d) = (debut_d - e, reste_d - e),
        _ => {}
    }
    if fin_g < debut_d - ECART {
        return Err(Blocage::Ecart);
    }
    // Chacun garde pour lui son autre fondu, et de quoi exister.
    let (garde_g, garde_d) = (g.fade_in.max(RESTE_MIN), d.fade_out.max(RESTE_MIN));
    let matiere = (fin_g - debut_d).max(0.0) + reste_g + reste_d;
    let plancher = (debut_d - reste_d).max(g.start_time + garde_g);
    let plafond = (fin_g + reste_g).min(fin_d - garde_d);
    let largeur_max = matiere
        .min(fin_d - debut_d - garde_d + reste_d)
        .min(fin_g - g.start_time - garde_g + reste_g)
        .min(fin_d - garde_d - g.start_time - garde_g);
    let blocage = if matiere <= ECART { Blocage::SansMatiere } else { Blocage::TropLarge };
    if largeur_max <= ECART && demande.largeur > ECART {
        return Err(blocage);
    }
    let tenu_max = match demande.tenu {
        Some(Tenu::Debut(t)) => largeur_max.min(plafond - t),
        Some(Tenu::Fin(t)) => largeur_max.min(t - plancher),
        None => largeur_max,
    };
    let largeur = demande.largeur.max(0.0).min(tenu_max.max(0.0));
    let voulu = match demande.tenu {
        Some(Tenu::Debut(t)) => t,
        Some(Tenu::Fin(t)) => t - largeur,
        None => demande.debut.unwrap_or((fin_g + debut_d) / 2.0 - largeur / 2.0),
    };
    let haut = plafond - largeur;
    if plancher > haut + 1e-9 {
        return Err(blocage);
    }
    let debut = voulu.max(plancher).min(haut);
    let (g, d, debut_g) = (g.id, d.id, g.start_time);
    a.rogner(d, debut, fin_d - debut);
    a.rogner(g, debut_g, debut + largeur - debut_g);
    modifier(&mut a.doc, g, |o| fondre_la_sortie(o, largeur));
    modifier(&mut a.doc, d, |o| fondre_l_entree(o, largeur));
    Ok(())
}

/// Referme un crossfade sur son milieu : bord à bord, sans fondu.
pub fn fermer(a: &mut Atelier, un: Id, deux: Id) -> Result<(), Blocage> {
    ouvrir(a, un, deux, Demande::default())?;
    let debut = |id: Id| a.doc.trouver(id).map_or(0.0, |o| o.start_time);
    let (g, d) = if debut(un) <= debut(deux) { (un, deux) } else { (deux, un) };
    modifier(&mut a.doc, g, |o| o.fade_out_curve = FormeFondu::droite());
    modifier(&mut a.doc, d, |o| o.fade_in_curve = FormeFondu::droite());
    Ok(())
}
