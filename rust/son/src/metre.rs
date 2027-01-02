//! Les vu-mètres, ceux des bus et ceux des plugins. Un niveau est daté à l'horloge où il s'entend : ce qui est calculé d'avance ne se voit pas avant d'être sorti.

use crate::oreille::{Arrive, Oreille, Sonie};
use moteur::api::Meter;
use objekat_modele::Id;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

/// Écrit par les fils du moteur, lu par un seul autre ; aucun n'attend.
pub struct Metre(*mut Meter);

unsafe impl Send for Metre {}
unsafe impl Sync for Metre {}

impl Metre {
    fn neuf(oui: bool) -> Arc<Self> {
        let m = Arc::new(Self(moteur::api::op_meter_create()));
        m.allumer(oui);
        m
    }

    fn allumer(&self, oui: bool) {
        unsafe { moteur::api::op_meter_on(self.0, i32::from(oui)) };
    }

    fn lire(&self, ici: i64, portee: i64) -> f32 {
        unsafe { moteur::api::op_meter_read(self.0, ici, portee) }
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

/// Ce qu'on lit d'un plugin qui joue. Éteint, il ne coûte rien.
pub struct Prise {
    pub(crate) vu: Arc<Metre>,
    pub(crate) oreille: Oreille,
}

/// Ce que l'app veut lire des plugins. Le reste ne se mesure pas.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Demandes {
    pub vus: HashSet<Id>,
    /// La sonie de ce qui entre et sort.
    pub sonies: HashSet<Id>,
    /// Ce qui arrive.
    pub arrivees: HashSet<Id>,
}

#[derive(Default)]
struct Tout {
    bus: HashMap<Id, Arc<Metre>>,
    plugins: HashMap<Id, Arc<Prise>>,
    demandes: Demandes,
    frequence: f64,
}

/// Un par bus et un par plugin, les mêmes d'un état du projet au suivant.
#[derive(Clone, Default)]
pub struct Metres(Arc<Mutex<Tout>>);

impl Metres {
    pub fn a(frequence: f64) -> Self {
        Self(Arc::new(Mutex::new(Tout { frequence, ..Default::default() })))
    }

    pub fn prendre(&self, bus: Id) -> Arc<Metre> {
        self.0.lock().unwrap().bus.entry(bus).or_insert_with(|| Metre::neuf(true)).clone()
    }

    pub fn prise(&self, plugin: Id) -> Arc<Prise> {
        let Tout { plugins, demandes, frequence, .. } = &mut *self.0.lock().unwrap();
        let neuve = || {
            let p = Prise { vu: Metre::neuf(false), oreille: Oreille::neuve(*frequence) };
            demandes.poser(plugin, &p);
            Arc::new(p)
        };
        plugins.entry(plugin).or_insert_with(neuve).clone()
    }

    /// Désormais on lit ceux-là, et seulement ceux-là.
    pub fn demander(&self, d: &Demandes) {
        let mut t = self.0.lock().unwrap();
        t.plugins.iter().for_each(|(id, p)| d.poser(*id, p));
        t.demandes.clone_from(d);
    }

    /// Oublie ceux que plus aucun état du projet n'écrit. Un plugin éteint garde ce qu'on a mesuré de lui.
    pub fn balayer(&self) {
        let mut t = self.0.lock().unwrap();
        t.bus.retain(|_, m| Arc::strong_count(m) > 1);
        t.plugins.retain(|_, p| Arc::strong_count(p) > 1 || p.oreille.sert());
    }

    /// Le plus fort de ce qui s'est entendu jusqu'à `ici` depuis la dernière lecture, et au plus `portee` échantillons avant.
    pub fn lire(&self, bus: Id, ici: i64, portee: i64) -> f32 {
        self.0.lock().unwrap().bus.get(&bus).map_or(0.0, |m| m.lire(ici, portee))
    }

    pub fn lire_un_plugin(&self, id: Id, ici: i64, portee: i64) -> f32 {
        self.0.lock().unwrap().plugins.get(&id).map_or(0.0, |p| p.vu.lire(ici, portee))
    }

    /// Ce qui s'est entendu avant un départ n'en est pas.
    pub fn vider(&self, ici: i64) {
        let t = self.0.lock().unwrap();
        t.bus.values().for_each(|m| _ = m.lire(ici, 0));
        t.plugins.values().for_each(|p| _ = p.vu.lire(ici, 0));
    }

    fn sur<T>(&self, id: Id, f: impl FnOnce(&Oreille) -> T) -> Option<T> {
        self.0.lock().unwrap().plugins.get(&id).map(|p| f(&p.oreille))
    }

    pub fn sonie(&self, id: Id, secondes: f64) -> Option<Sonie> {
        self.sur(id, |o| o.sonie(secondes)).flatten()
    }

    pub fn arrive(&self, id: Id) -> Option<Arrive> {
        self.sur(id, Oreille::arrive)
    }

    pub fn recommencer_le_guet(&self, id: Id) {
        self.sur(id, Oreille::recommencer_le_guet);
    }

    /// Son propre interrupteur le contourne : rien ne s'en mesure.
    pub fn contourner(&self, id: Id, oui: bool) {
        self.sur(id, |o| o.contourner(oui));
    }
}

impl Demandes {
    fn poser(&self, id: Id, p: &Prise) {
        p.vu.allumer(self.vus.contains(&id));
        p.oreille.mesurer(self.sonies.contains(&id));
        p.oreille.guetter(self.arrivees.contains(&id));
    }
}
