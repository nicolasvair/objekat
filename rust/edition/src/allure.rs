//! La vitesse d'un clip, et la boucle d'un objet (M-GRP-07 à 11, M-GRP-27, 28).

use crate::bords::{DUREE_MIN, finir_a};
use crate::copie::Atelier;
use crate::{Refus, arbre, croises};
use objekat_modele::courbes::Parametre;
use objekat_modele::objet::Longueur;
use objekat_modele::{Document, Genre, Id, Objet};

/// Quatre octaves de part et d'autre.
pub const VITESSES: std::ops::RangeInclusive<f64> = 0.0625..=16.0;

/// Un clip en boucle, un groupe ou un clip MIDI ; pas un aux, ni un infini, qui n'a pas de fenêtre.
pub fn peut_boucler(o: &Objet) -> bool {
    o.clip().is_some() || o.est_midi() || (o.est_groupe() && !o.is_infinite)
}

/// Allume la boucle, sur l'objet entier la première fois, ou l'éteint.
pub fn boucler(doc: &Document, id: Id, oui: bool) -> Result<Document, Refus> {
    let o = doc.trouver(id).filter(|o| peut_boucler(o)).ok_or(Refus::SansBoucle(id))?;
    if oui && o.ara_source.is_some() {
        return Err(Refus::AraEnBoucle);
    }
    let mut ara = false;
    o.parcourir(&mut |o| ara |= o.ara_source.is_some());
    if oui && ara {
        return Err(Refus::AraSousUneBoucle);
    }
    let mut doc = doc.clone();
    arbre::modifier(&mut doc, id, |o| {
        let jouait = std::mem::replace(&mut o.loop_enabled, oui);
        if oui && o.loop_range_start.is_none() {
            (o.loop_range_start, o.loop_range_end) = (Some(0.0), Some(o.duration));
        }
        if jouait && !oui {
            revenir_au_fichier(o);
        }
    });
    Ok(doc)
}

/// Un clip qui ne boucle plus rend ce que la boucle seule remplissait, au-delà de son fichier.
fn revenir_au_fichier(o: &mut Objet) {
    let Some(l) = o.lecture() else { return };
    let matiere = l.vitesse.instant(if l.inverse { l.entree() } else { l.fichier - l.entree() });
    if matiere > DUREE_MIN && o.duration > matiere + 1e-9 {
        finir_a(o, matiere);
    }
    if let Genre::Clip(c) = &mut o.kind {
        c.source_offset = c.source_offset.max(0.0);
    }
}

/// Les bornes du motif d'une boucle allumée, en secondes depuis le début de l'objet.
pub fn regler_la_boucle(doc: &Document, id: Id, debut: f64, fin: f64) -> Document {
    arbre::chaque(doc, &[id], |o| (o.loop_range_start, o.loop_range_end) = (Some(debut), Some(fin)))
}

/// Jusqu'où il peut s'allonger : au suivant de sa ligne. Celui avec qui il se croise est déjà atteint.
pub(crate) fn place(doc: &Document, o: &Objet) -> f64 {
    let chemin = arbre::chemin(doc, o.id);
    let freres = chemin.iter().rev().nth(1).map_or(&doc.items[..], |g| g.enfants());
    let suivant = freres.iter().filter(|f| f.id != o.id && f.lane == o.lane && f.start_time > o.start_time);
    let suivant = suivant.map(|f| f.start_time).fold(f64::INFINITY, f64::min);
    let croise = if croises::partenaires(freres, o).1.is_some() { o.duration } else { 0.0 };
    (suivant - o.start_time).max(DUREE_MIN).max(croise)
}

/// La vitesse d'un clip. Son début ne bouge pas, sa longueur change, et s'arrête au suivant (M-GRP-28) ; fondus, courbes et marqueurs suivent
/// la matière. Sous une courbe de vitesse, rien : c'est elle qui s'entend.
pub fn regler_la_vitesse(a: &mut Atelier, id: Id, voulue: f64) -> Result<(), Refus> {
    let o = a.doc.trouver(id).filter(|o| o.clip().is_some()).ok_or(Refus::ClipInconnu(id))?;
    let vitesse = voulue.clamp(*VITESSES.start(), *VITESSES.end());
    if o.ara_source.is_some() && (vitesse - 1.0).abs() > 1e-9 {
        return Err(Refus::AraVitesse);
    }
    if o.a_des_points(Parametre::Vitesse) {
        return Ok(());
    }
    let place = place(&a.doc, o);
    croises::en_suivant(a, &[id], |a| arbre::modifier(&mut a.doc, id, |o| accelerer(o, vitesse, place)));
    Ok(())
}

fn accelerer(o: &mut Objet, vitesse: f64, place: f64) {
    let Some(c) = o.clip() else { return };
    let (avant, decalage, fichier, inverse) = (c.speed_ratio, c.source_offset, c.file_duration, c.is_reversed);
    let lu = o.duration * avant;
    // Ce qu'une vitesse plus lente lui avait fait céder revient, si rien ne l'a touché depuis.
    let tenu = o.held_length.as_deref().filter(|t| {
        (o.duration - t.duration).abs() < 1e-6 && (avant - t.speed).abs() < 1e-9 && (decalage - t.source_offset).abs() < 1e-6
    });
    let mut duree = tenu.map_or(lu, |t| t.span) / vitesse;
    if fichier > 0.0 && !o.loop_enabled {
        let reste = if inverse { decalage + lu } else { (fichier - decalage).max(0.0) };
        duree = duree.min(reste / vitesse);
    }
    let entiere = duree;
    duree = duree.min(place).max(DUREE_MIN);
    // Ses fondus en secondes de la source ; celui qu'on n'a pas touché reprend sa longueur d'avant.
    let fondu = |ici: f64, pose: Option<(f64, f64)>| match pose {
        Some((pose, garde)) if (ici - pose).abs() < 1e-6 => garde,
        _ => ici * avant,
    };
    let entree = fondu(o.fade_in, tenu.map(|t| (t.laid_fade_in, t.fade_in)));
    let sortie = fondu(o.fade_out, tenu.map(|t| (t.laid_fade_out, t.fade_out)));
    o.duration = duree;
    o.fade_in = (entree / vitesse).min(duree);
    o.fade_out = (sortie / vitesse).min(duree - o.fade_in);
    // Le bord gauche garde ce qu'il joue : à l'envers, c'est la fin de la plage lue.
    let recule = decalage + lu - duree * vitesse;
    let neuf = match (inverse, o.loop_enabled) {
        (false, _) => decalage,
        (true, true) => recule,
        (true, false) => recule.max(0.0),
    };
    if let Genre::Clip(c) = &mut o.kind {
        (c.speed_ratio, c.source_offset) = (vitesse, neuf);
    }
    let cede = duree < entiere - 1e-6;
    o.held_length = cede.then(|| {
        Box::new(Longueur {
            span: entiere * vitesse,
            fade_in: entree,
            fade_out: sortie,
            duration: duree,
            speed: vitesse,
            source_offset: neuf,
            laid_fade_in: o.fade_in,
            laid_fade_out: o.fade_out,
            reste: Default::default(),
        })
    });
    let k = avant / vitesse;
    if k != 1.0 {
        o.automation.iter_mut().flat_map(|c| c.points.iter_mut()).for_each(|p| p.t *= k);
        o.markers.iter_mut().for_each(|m| (m.time, m.duration) = (m.time * k, m.duration * k));
        for borne in [&mut o.loop_range_start, &mut o.loop_range_end].into_iter().flatten() {
            *borne *= k;
        }
    }
}
