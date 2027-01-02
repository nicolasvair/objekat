//! Les bords d'un objet et ses fondus (M-EDI-03, M-EDI-13).

use crate::copie::Atelier;
use crate::{Ids, midi, tempo};
use objekat_modele::courbes::FormeFondu;
use objekat_modele::midi::Sequence;
use objekat_modele::tempo::Cadre;
use objekat_modele::{Genre, Id, Objet};
use std::sync::Arc;

/// La plus courte durée d'un objet qu'un geste règle.
pub const DUREE_MIN: f64 = 0.01;

/// Le bord droit d'un clip va à `duree` : sa matière est cachée, pas perdue, et ses fondus gardent leur taille tant qu'ils tiennent (M-EDI-03).
pub fn finir_a(o: &mut Objet, duree: f64) {
    let duree = duree.max(DUREE_MIN);
    finir_les_fondus(o, duree);
    let lecture = o.lecture();
    o.duration = duree;
    if let Some(l) = lecture {
        o.prendre_la_matiere(&l, 0.0);
    }
}

/// Les fondus d'un objet qui va finir à `duree` : celui d'entrée tient d'abord.
pub(crate) fn finir_les_fondus(o: &mut Objet, duree: f64) {
    if duree < o.fade_in {
        (o.fade_in, o.fade_out) = (duree, 0.0);
    } else if duree < o.fade_in + o.fade_out {
        o.fade_out = duree - o.fade_in;
    }
}

/// La fenêtre de l'objet va de `debut`, `duree` de long. Sa matière, ses courbes et ses marqueurs restent où ils sont dans le temps ; ses
/// fondus ne sont pas touchés.
pub fn cadrer(o: &mut Objet, debut: f64, duree: f64) {
    let (lecture, delta) = (o.lecture(), debut - o.start_time);
    (o.start_time, o.duration) = (debut, duree);
    if delta != 0.0 {
        o.automation.iter_mut().for_each(|c| c.decaler(delta));
        o.markers.iter_mut().for_each(|m| m.time -= delta);
    }
    if let Some(l) = lecture {
        o.prendre_la_matiere(&l, delta);
    }
}

/// Le bord gauche va à `debut`. Le fondu du bord droit tient d'abord.
fn commencer_a(o: &mut Objet, debut: f64, duree: f64, cadre: &Cadre, sequences: &[Sequence], ids: Ids) {
    let duree = duree.max(DUREE_MIN);
    if duree < o.fade_out {
        (o.fade_in, o.fade_out) = (0.0, duree);
    } else if duree < o.fade_in + o.fade_out {
        o.fade_in = duree - o.fade_out;
    }
    avancer(o, debut, duree, true, cadre, sequences, ids);
}

/// La même chose sans toucher aux fondus ; notes et motif gardent leurs instants. `relire` : une prise en boucle montre ce que sa séquence
/// a là ; sinon, comme à une coupe, elle garde ce qui lui reste.
pub(crate) fn avancer(o: &mut Objet, debut: f64, duree: f64, relire: bool, cadre: &Cadre, sequences: &[Sequence], ids: Ids) {
    let avant = o.start_time;
    let delta = debut - avant;
    let hublot = if delta.abs() > 1e-12 { o.hublot(debut, true) } else { None };
    cadrer(o, debut, duree);
    if let Some(h) = hublot {
        decaler_le_motif(o, h.deplace, cadre, sequences, ids);
        (o.loop_range_start, o.loop_range_end) = (Some(h.debut), Some(h.fin));
    }
    if o.est_midi() && !(relire && midi::regarder(o, cadre.noires(avant, avant + delta), cadre, sequences, ids)) {
        midi::morceau(o, avant, delta, None, cadre, sequences, ids);
    }
}

/// Le contenu d'un groupe en boucle porté de `delta` ; ses notes gardent leurs instants.
pub(crate) fn decaler_le_motif(o: &mut Objet, delta: f64, cadre: &Cadre, sequences: &[Sequence], ids: Ids) {
    if delta == 0.0 {
        return;
    }
    crate::arbre::decaler_le_contenu(o, delta);
    let suit = o.own_tempo.is_none();
    if let (true, Genre::Groupe(g)) = (suit, &mut o.kind) {
        g.children.iter_mut().for_each(|e| *e = Arc::new(tempo::recompter(e, cadre, cadre, delta, sequences, ids)));
    }
}

/// Un bord qu'on vient d'ouvrir n'a pas de fondu, ni sa forme (M-EDI-12).
pub fn face_neuve(fondu: &mut f64, forme: &mut FormeFondu) {
    (*fondu, *forme) = (0.0, FormeFondu::droite());
}

/// Ramène les fondus dans un objet qu'on vient de raccourcir.
pub fn serrer_les_fondus(o: &mut Objet) {
    o.fade_out = o.fade_out.min(o.duration).max(0.0);
    o.fade_in = o.fade_in.min(o.duration - o.fade_out).max(0.0);
}

impl Atelier<'_> {
    /// Le bord droit de l'objet va à `duree` de son début.
    pub fn finir_a(&mut self, id: Id, duree: f64) {
        self.avec(id, |o, cadre, sequences, ids| {
            finir_a(o, duree);
            midi::regarder(o, 0.0, cadre, sequences, ids);
        });
    }

    /// Sa fenêtre va de `debut`, `duree` de long ; son contenu ne bouge pas.
    pub fn rogner(&mut self, id: Id, debut: f64, duree: f64) {
        self.avec(id, |o, cadre, sequences, ids| commencer_a(o, debut, duree, cadre, sequences, ids));
    }
}
