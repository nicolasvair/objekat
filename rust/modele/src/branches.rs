//! Les branches des instruments joués ensemble (M-MID-48, 49) : un bloc parallèle ordinaire, en tête de chaîne, marqué par
//! `instrumentSlots`. Les instruments restent dans leur liste, dans l'ordre des voies qui en portent un. Une seule branche : pas de bloc.

use crate::Id;
use crate::json::Liste;
use crate::objet::{Objet, Plugin, Rack};

impl Plugin {
    pub fn est_le_bloc_des_instruments(&self) -> bool {
        self.rack.as_ref().is_some_and(|r| r.instrument_slots.is_some())
    }
}

impl Objet {
    pub fn bloc_des_instruments(&self) -> Option<&Plugin> {
        self.plugins.iter().find(|p| p.est_le_bloc_des_instruments())
    }
}

/// Un seul bloc, en tête, une voie par branche et un instrument par voie qui en annonce un. Plusieurs instruments sans bloc (avant le
/// format 62) : des voies nues, la même somme. Rien à faire : rien n'est touché.
pub fn ranger(o: &mut Objet, neuf: &mut dyn FnMut() -> Id) {
    let nombre = o.instruments().len();
    let marque = {
        let mut m = false;
        Plugin::parcourir(&o.plugins, &mut |p| m |= p.est_le_bloc_des_instruments());
        m
    };
    let en_prend = o.est_midi() || o.est_groupe();
    if !marque && (nombre < 2 || !en_prend) {
        return;
    }
    let place = o.plugins.iter().position(|p| en_prend && p.est_le_bloc_des_instruments());
    let bloc = place.map(|i| o.plugins.remove(i)).or_else(|| (en_prend && nombre >= 2).then(|| bloc(neuf(), nombre)));
    o.plugins.iter_mut().for_each(demarquer);
    let Some(mut bloc) = bloc else { return };
    if let Some(rack) = &mut bloc.rack {
        regler(rack, nombre);
    }
    o.plugins.insert(0, bloc);
}

/// Autant de voies annoncées que d'instruments.
fn regler(rack: &mut Rack, nombre: usize) {
    rack.voices.iter_mut().flat_map(|v| v.iter_mut()).for_each(demarquer);
    let n = rack.voices.len();
    let mut voies = rack.instrument_slots.take().unwrap_or_default();
    voies.resize(n, false);
    let pris = |v: &[bool]| v.iter().filter(|x| **x).count();
    while pris(&voies) > nombre
        && let Some(i) = voies.iter().rposition(|x| *x)
    {
        voies[i] = false;
    }
    while pris(&voies) < nombre {
        match voies.iter().position(|x| !*x) {
            Some(i) => voies[i] = true,
            None => {
                let n = rack.voices.len();
                if let Some(g) = &mut rack.wet_db {
                    g.resize(n, 0.0);
                    g.push(0.0);
                }
                if let Some(m) = &mut rack.voice_mutes {
                    m.resize(n, false);
                    m.push(false);
                }
                rack.voices.push(Liste::VIDE);
                voies.push(true);
            }
        }
    }
    rack.instrument_slots = Some(voies);
}

/// Le même, en bloc parallèle ordinaire.
fn demarquer(p: &mut Plugin) {
    if let Some(r) = &mut p.rack {
        r.instrument_slots = None;
    }
    p.series_mut().iter_mut().flat_map(|s| s.iter_mut()).for_each(demarquer);
}

fn bloc(id: Id, n: usize) -> Plugin {
    let texte = format!(
        r#"{{"id":"{id}","name":"//","manufacturer":"","identifier":"","formatName":"","isEnabled":true,"colorIndex":{},"rack":{{"voices":[{}],"wetDb":[{}],"instrumentSlots":[{}]}}}}"#,
        id.0[0] % 16, // au hasard, comme tout plugin neuf
        vec!["[]"; n].join(","),
        vec!["0"; n].join(","),
        vec!["true"; n].join(","),
    );
    crate::json::lire(&texte).expect("un bloc neuf se lit")
}
