//! L'horloge de la carte, et la timeline qu'elle joue (`map.rs` du moteur) : arrêts, départs et boucles y sont des segments.

use moteur::api::{Map, Seg};

/// Un seul fil pose des segments ; tous la lisent.
pub struct Horloge(*mut Map);

unsafe impl Send for Horloge {}
unsafe impl Sync for Horloge {}

impl Horloge {
    /// Son premier segment vaut pour tout ce qui précède zéro.
    pub fn de(mut depart: Seg) -> Self {
        let h = Self(moteur::api::op_map_create());
        depart.clock = -(1 << 40);
        h.poser(&depart);
        h
    }

    pub fn poser(&self, s: &Seg) {
        unsafe { moteur::api::op_map_push(self.0, s) };
    }

    /// Où est la timeline quand la carte en est à `clock`, et si elle avance.
    pub fn lire(&self, clock: i64) -> (i64, bool) {
        let mut marche = 0;
        let t = unsafe { moteur::api::op_map_time(self.0, clock, &mut marche) };
        (t, marche != 0)
    }

    pub(crate) fn adresse(&self) -> *const Map {
        self.0
    }
}

impl Drop for Horloge {
    fn drop(&mut self) {
        unsafe { moteur::api::op_map_destroy(self.0) };
    }
}
