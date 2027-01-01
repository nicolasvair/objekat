//! Les bords d'un objet et ses fondus.

use objekat_modele::Objet;

/// La plus courte durée d'un objet qu'un geste règle.
pub const DUREE_MIN: f64 = 0.01;

/// Le bord droit d'un clip va à `duree` : sa matière est cachée, pas perdue, et ses fondus gardent leur taille tant qu'ils tiennent (M-EDI-03).
pub fn finir_a(o: &mut Objet, duree: f64) {
    let duree = duree.max(DUREE_MIN);
    if duree < o.fade_in {
        (o.fade_in, o.fade_out) = (duree, 0.0);
    } else if duree < o.fade_in + o.fade_out {
        o.fade_out = duree - o.fade_in;
    }
    let lecture = o.lecture();
    o.duration = duree;
    if let Some(l) = lecture {
        o.prendre_la_matiere(&l, 0.0);
    }
}
