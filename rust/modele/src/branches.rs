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

/// Chaque branche porte-t-elle un instrument ?
fn voies(o: &Objet) -> Vec<bool> {
    let bloc = o.bloc_des_instruments().and_then(|p| p.rack.as_ref()?.instrument_slots.clone());
    bloc.unwrap_or_else(|| vec![true; o.instruments().len()])
}

/// L'instrument de chaque branche.
pub fn par_branche(o: &Objet) -> Vec<Option<&Plugin>> {
    let mut l = o.instruments().iter();
    voies(o).into_iter().map(|pris| if pris { l.next() } else { None }).collect()
}

fn sur_le_bloc(o: &mut Objet, f: impl FnOnce(&mut Rack)) {
    let bloc = o.plugins.iter_mut().find(|p| p.est_le_bloc_des_instruments());
    bloc.and_then(|p| p.rack.as_deref_mut()).map(f);
}

fn changer(o: &mut Objet, f: impl FnOnce(&mut Liste<Plugin>)) {
    f(if o.est_groupe() { &mut o.instruments_groupe } else { &mut o.instruments_clip });
    if !o.instruments().is_empty() {
        o.devenir_midi();
    }
}

/// Un instrument de plus, dans une branche à lui. Le premier n'en fait pas ; [`ranger`] ensuite.
pub fn ajouter(o: &mut Objet, i: Plugin) {
    sur_le_bloc(o, |r| {
        une_voie_de_plus(r);
        r.instrument_slots.iter_mut().for_each(|s| s.push(true));
    });
    changer(o, |l| l.push(i));
}

/// Dans cette branche, sinon la première vide, sinon la première : ce qu'elle tenait s'en va, ses effets restent.
pub fn poser(o: &mut Objet, i: Plugin, branche: Option<usize>) {
    let voies = voies(o);
    let la = branche.or_else(|| voies.iter().position(|v| !v)).unwrap_or(0);
    let Some(pris) = voies.get(la) else { return ajouter(o, i) };
    let rang = voies[..la].iter().filter(|v| **v).count();
    changer(o, |l| if *pris { l[rang] = i } else { l.insert(rang, i) });
    sur_le_bloc(o, |r| r.instrument_slots.iter_mut().for_each(|s| s[la] = true));
}

/// L'instrument s'en va ; sa branche reste, vide.
pub fn oter(o: &mut Objet, id: Id) {
    let Some(rang) = o.instruments().iter().position(|p| p.id == id) else { return };
    let la = voies(o).iter().enumerate().filter(|(_, v)| **v).nth(rang).map(|(i, _)| i);
    sur_le_bloc(o, |r| {
        if let (Some(s), Some(la)) = (&mut r.instrument_slots, la) {
            s[la] = false;
        }
    });
    changer(o, |l| l.garder(|p| p.id != id));
}

fn une_voie_de_plus(rack: &mut Rack) {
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
                une_voie_de_plus(rack);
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
