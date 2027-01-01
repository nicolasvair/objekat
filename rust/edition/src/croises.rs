//! Deux objets en crossfade : côte à côte sur une ligne, et chacun fondu sur toute la part commune (M-EDI-20).

use crate::reglages::{fondre_l_entree, fondre_la_sortie};
use objekat_modele::courbes::FormeFondu;
use objekat_modele::{Id, Objet};
use std::sync::Arc;

/// L'écart toléré entre un fondu et la part commune.
pub const ECART: f64 = 1e-4;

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
