//! Où un objet va quand on le déplace : zéro, lignes prises, aimant (M-EDI-01, M-GRP-14, I-TMP-10).

use crate::aimant::Aimant;
use crate::arbre::{decaler_le_contenu, modifier};
use crate::copie::Atelier;
use crate::{Refus, croises, tempo};
use objekat_modele::document::Grille;
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Id, Objet, montre};
use std::collections::{HashMap, HashSet};

/// Un instant si près de zéro n'est pas avant lui.
const ZERO: f64 = 1e-9;

/// Un objet ne passe pas avant zéro, sauf s'il y est déjà.
pub fn plancher(avant: f64, voulu: f64) -> f64 {
    if avant < -ZERO { voulu } else { voulu.max(0.0) }
}

/// Un bord gauche ne remonte pas plus loin que zéro, ou que là où il est déjà.
pub fn plancher_du_bord(avant: f64, voulu: f64) -> f64 {
    voulu.max(avant.min(0.0))
}

// L'aimant

/// À combien de points une cible attire.
const PORTEE: f64 = 5.0;

/// Ce qui attire, en plus de la grille.
#[derive(Debug, Default)]
pub struct Cibles {
    /// Les bords des objets et des commentaires : ils gagnent toujours.
    bords: Vec<f64>,
    /// Les marqueurs : seulement s'ils sont plus près que la grille.
    marques: Vec<f64>,
}

impl Cibles {
    /// Le curseur attire comme un marqueur.
    pub fn avec_le_curseur(mut self, t: Option<f64>) -> Self {
        self.marques.extend(t.filter(|t| *t >= 0.0));
        self
    }

    /// Ce qu'on voit du projet, sans `sauf` ni ce qu'ils contiennent.
    pub fn montrees(doc: &Document, sauf: &HashSet<Id>) -> Self {
        let mut c = Self::default();
        let mut marquer = |id: Option<Id>, debut: f64, duree: f64| {
            if id.is_none_or(|id| !sauf.contains(&id)) {
                c.marques.push(debut);
                c.marques.extend((duree > ZERO).then_some(debut + duree));
            }
        };
        for m in doc.marker_lanes.iter().filter(|l| l.is_visible).flat_map(|l| l.markers.iter()) {
            marquer(m.id, m.time, m.duration);
        }
        let mut exclus = sauf.clone();
        let mut fenetres: HashMap<Id, (f64, f64)> = HashMap::new();
        for l in montre::lignes(doc) {
            let (o, fin) = (l.objet, l.objet.start_time + l.objet.duration);
            let parent = l.parent.map(|p| p.id);
            let (bas, haut) = parent.and_then(|p| fenetres.get(&p)).copied().unwrap_or((f64::NEG_INFINITY, f64::INFINITY));
            if o.est_groupe() {
                let (a, b) = (bas.max(o.start_time), haut.min(fin));
                fenetres.insert(o.id, if o.est_bus_infini() { (bas, haut) } else { (a, b.max(a)) });
            }
            if parent.is_some_and(|p| exclus.contains(&p)) {
                exclus.insert(o.id);
            }
            if exclus.contains(&o.id) {
                continue;
            }
            if !o.est_bus_infini() {
                c.bords.extend([o.start_time, fin].into_iter().filter(|t| (bas..=haut).contains(t)));
            }
            let dedans = |t: f64| o.est_bus_infini() || (t >= -ZERO && t <= o.duration.max(0.0) + ZERO);
            let marques = o.markers.iter().filter(|m| dedans(m.time) && m.id.is_none_or(|id| !sauf.contains(&id)));
            c.marques.extend(marques.map(|m| o.start_time + m.time));
        }
        for (parent, k) in montre::commentaires(doc) {
            let montre = parent.is_none_or(|p| fenetres.contains_key(&p.id) && montre::montre_ses_enfants(p));
            if montre && k.id.is_none_or(|id| !sauf.contains(&id)) {
                c.bords.extend([k.start_time, k.start_time + k.duration]);
            }
        }
        c.bords.retain(|t| *t >= -ZERO);
        c.marques.retain(|t| *t >= -ZERO);
        c
    }

    fn prendre(&self, t: f64, portee: f64, grille: f64) -> Option<f64> {
        let pas = (grille - t).abs() - 1e-9;
        let marques = self.marques.iter().filter(|m| (*m - t).abs() < pas);
        let pres = self.bords.iter().chain(marques).copied().filter(|c| (c - t).abs() < portee);
        pres.reduce(|a, b| if (b - t).abs() < (a - t).abs() { b } else { a })
    }

    fn a(&self, t: f64, ecart: f64) -> bool {
        self.bords.iter().chain(&self.marques).any(|c| (c - t).abs() < ecart)
    }
}

/// Où l'aimant mène.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Arrivee {
    pub debut: f64,
    /// L'instant à montrer, et s'il est celui d'une cible.
    pub guide: f64,
    pub sur_une_cible: bool,
    /// C'est la fin de l'objet qui s'est posée.
    pub par_la_fin: bool,
}

/// Aimante un objet qui commencerait à `debut` : son début, puis sa fin, puis la grille de `cadre`.
pub fn aimanter(doc: &Document, cadre: Cadre, cibles: &Cibles, debut: f64, duree: Option<f64>) -> Arrivee {
    let zoom = doc.zoom();
    let grille = Aimant::nouveau(doc.grid_mode, cadre, zoom).plus_proche(debut);
    let arrivee = |debut, guide, sur_une_cible, par_la_fin| Arrivee { debut, guide, sur_une_cible, par_la_fin };
    let portee = PORTEE / zoom;
    // La fin se compare au même chemin vers la grille que le début.
    let chemin = (grille - debut).abs();
    if let Some(t) = cibles.prendre(debut, portee, grille) {
        return arrivee(t, t, true, false);
    }
    if let Some((t, duree)) = duree.and_then(|d| Some((cibles.prendre(debut + d, portee, debut + d + chemin)?, d))) {
        return arrivee(t - duree, t, true, true);
    }
    arrivee(grille, grille, cibles.a(grille, 0.5 / zoom.max(1e-9)), false)
}

// Déplacer

/// Déplace un objet : sa ligne, celle du modèle, et son début. Ses crossfades suivent ; ce qu'il recouvre n'est pas réglé ici.
pub fn deplacer(a: &mut Atelier, id: Id, ligne: Option<i64>, debut: Option<f64>, aimant: bool) -> Result<(), Refus> {
    let o = a.doc.trouver(id).ok_or(Refus::ObjetInconnu(id))?;
    let (avant, ligne) = (o.start_time, ligne.map(|l| l.max(0)).filter(|l| *l != o.lane));
    let racine = a.doc.items.iter().any(|o| o.id == id);
    if a.doc.time_locked && debut.is_some_and(|d| (d - avant).abs() > ZERO) {
        return Err(Refus::TempsVerrouille);
    }
    if let (Some(ligne), true) = (ligne, racine) {
        let prise = |o: &Objet| o.id != id && o.lane == ligne;
        if o.est_bus_infini() {
            if a.doc.items.iter().any(|o| prise(o)) {
                return Err(Refus::LigneOccupee(ligne));
            }
        } else if a.doc.items.iter().any(|o| prise(o) && o.est_bus_infini()) {
            return Err(Refus::LigneInfinie);
        }
    }
    if o.est_bus_infini() && ligne.is_some() {
        modifier(&mut a.doc, id, |o| o.lane = ligne.unwrap_or(o.lane));
        return Ok(());
    }
    croises::en_suivant(a, &[id], |a| {
        let cadre = tempo::cadre_de(&a.doc, id);
        if let Some(ligne) = ligne {
            modifier(&mut a.doc, id, |o| o.lane = ligne);
        }
        let mut voulu = debut.unwrap_or(avant);
        if aimant {
            voulu = aimanter(&a.doc, cadre.clone(), &Cibles::montrees(&a.doc, &HashSet::new()), voulu, None).debut;
        }
        porter(a, id, plancher(avant, voulu) - avant);
        reposer(a, id, &cadre, avant);
    });
    Ok(())
}

/// De combien un objet avance quand la main le porte de `dt` : un infini reste, et un objet qui `arrive` au premier niveau s'arrête à zéro.
pub(crate) fn voyage(o: &Objet, arrive: bool, dt: f64) -> f64 {
    match (o.est_bus_infini(), arrive) {
        (true, _) => 0.0,
        (_, true) => (o.start_time + dt).max(0.0) - o.start_time,
        _ => dt,
    }
}

/// L'objet et son contenu `delta` plus loin, en secondes.
pub(crate) fn porter(a: &mut Atelier, id: Id, delta: f64) {
    if delta != 0.0 {
        modifier(&mut a.doc, id, |o| {
            o.start_time += delta;
            decaler_le_contenu(o, delta);
        });
    }
}

/// Un objet qui vient de bouger dans un tempo qui varie, ou de changer de tempo : il garde sa place dans la musique, ou ses instants, selon
/// la grille. `de`, `avant` : ce qu'il suivait, et son début d'alors.
pub(crate) fn reposer(a: &mut Atelier, id: Id, de: &Cadre, avant: f64) {
    let mesures = a.doc.grid_mode == Grille::Bpm;
    reposer_en(a, id, de, avant, mesures);
}

/// La même chose ; `mesures` : il garde sa place dans la musique.
pub(crate) fn reposer_en(a: &mut Atelier, id: Id, de: &Cadre, avant: f64, mesures: bool) {
    let (vers, Some(o)) = (tempo::cadre_de(&a.doc, id), a.doc.trouver(id)) else { return };
    let deplace = o.start_time - avant;
    if o.est_bus_infini() || de.meme_tempo(&vers) || (*de == vers && deplace.abs() <= ZERO) {
        return;
    }
    let neuf = if mesures {
        let ecart = vers.noire(o.start_time) - de.noire(avant);
        tempo::replacer(o, &|t| vers.seconde(de.noire(t - deplace) + ecart))
    } else {
        tempo::recompter(o, de, &vers, deplace, &a.doc.midi_sequences, a.ids)
    };
    if neuf != *o {
        modifier(&mut a.doc, id, |o| *o = neuf);
    }
}
