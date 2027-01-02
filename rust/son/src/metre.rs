//! Les vu-mètres des bus. Un niveau est daté à l'horloge où il s'entend : ce qui est calculé d'avance ne se voit pas avant d'être sorti.

use moteur::api::Meter;
use objekat_modele::Id;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// Écrit par les fils du moteur, lu par un seul autre ; aucun n'attend.
pub struct Metre(*mut Meter);

unsafe impl Send for Metre {}
unsafe impl Sync for Metre {}

impl Metre {
    fn neuf() -> Arc<Self> {
        let m = moteur::api::op_meter_create();
        unsafe { moteur::api::op_meter_on(m, 1) };
        Arc::new(Self(m))
    }

    pub(crate) fn adresse(&self) -> *const Meter {
        self.0
    }
}

impl Drop for Metre {
    fn drop(&mut self) {
        unsafe { moteur::api::op_meter_destroy(self.0) };
    }
}

/// Un par bus, le même d'un état du projet au suivant.
#[derive(Clone, Default)]
pub struct Metres(Arc<Mutex<HashMap<Id, Arc<Metre>>>>);

impl Metres {
    pub fn prendre(&self, bus: Id) -> Arc<Metre> {
        self.0.lock().unwrap().entry(bus).or_insert_with(Metre::neuf).clone()
    }

    /// Oublie ceux que plus aucun état du projet n'écrit.
    pub fn balayer(&self) {
        self.0.lock().unwrap().retain(|_, m| Arc::strong_count(m) > 1);
    }

    /// Le plus fort de ce qui s'est entendu jusqu'à `ici` depuis la dernière lecture, et au plus `portee` échantillons avant.
    pub fn lire(&self, bus: Id, ici: i64, portee: i64) -> f32 {
        self.0.lock().unwrap().get(&bus).map_or(0.0, |m| unsafe { moteur::api::op_meter_read(m.0, ici, portee) })
    }
}
