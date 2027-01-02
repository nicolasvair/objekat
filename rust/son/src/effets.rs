//! Une chaîne du projet, telle que le moteur la joue. Un plugin sans instance (absent, pas encore ouvert) laisse passer le son.

use crate::instance::Ouverte;
use crate::lieu::Lieu;
use crate::metre::Prise;
use crate::plan::{Construction, Courbe, courbe};
use objekat_modele::Id;
use objekat_modele::courbes::Parametre;
use objekat_modele::etat::Etat;
use objekat_modele::internes::{self, Interne, Reglage};
use objekat_modele::objet::{Plugin, Somme};
use std::sync::Arc;

#[derive(Clone, PartialEq)]
pub enum Sorte {
    /// dB, pan, muet.
    Gain([f32; 3]),
    /// Seuil, ratio, attaque et relâche en ms, sortie et entrée en dB.
    Compresseur([f32; 6]),
    /// Un seul canal des deux côtés : 1 gauche, 2 droite, 3 la somme.
    Canal(i32),
    /// Un envoi part d'ici.
    Repere(i32),
    /// Chaque voie finit par son gain.
    Parallele(Vec<Vec<Effet>>),
    Plugin(Box<Branche>),
}

/// Un plugin à sa place : ce qui l'entoure. Ses courbes vont de 0 à 1 par le rang du réglage ; [`SEC`] et [`MOUILLE`] sont les siens.
#[derive(Clone, PartialEq)]
pub struct Branche {
    pub quoi: Ouverte,
    pub instrument: bool,
    pub entree_db: f32,
    pub sortie_db: f32,
    pub sec: f32,
    pub mouille: f32,
    /// Ce que lit un plugin mono : 1 gauche, 2 droite, 3 la somme.
    pub repli: i32,
    pub lieu: Lieu,
}

pub const SEC: i32 = -1;
pub const MOUILLE: i32 = -2;

#[derive(Clone, PartialEq)]
pub struct Effet {
    pub sorte: Sorte,
    pub courbes: Vec<Courbe>,
    /// Zéro, ou le numéro de la clé qu'il lit : celui de l'envoi qui la lui porte.
    pub cle: i32,
    /// Le plugin, le bloc ou le choix de canal qu'il est dans la chaîne. Aucun : un gain autour d'eux, un envoi, le canal d'un fichier.
    pub id: Option<Id>,
    pub ecoute: Ecoute,
}

/// Ce qu'on peut mesurer ici, et de quel plugin. Un compresseur d'Objekat joue avec ses gains en trois effets : le premier voit ce qui entre, le
/// dernier ce qui sort.
#[derive(Clone, Default)]
pub struct Ecoute {
    pub(crate) entree: Option<Id>,
    pub(crate) sortie: Option<Id>,
    /// Le niveau seul.
    pub(crate) vu: Option<Id>,
    /// La compensation, déjà dans ce qui sort.
    pub(crate) compense: f32,
    /// Posées par qui fait jouer le plan.
    pub(crate) prises: [Option<Arc<Prise>>; 2],
}

/// Ce qu'on en lit ne s'entend pas.
impl PartialEq for Ecoute {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

impl Ecoute {
    fn autour(id: Id, p: &Plugin) -> Self {
        let compense = 10f32.powf(p.compensation_db / 20.0);
        Self { entree: Some(id), sortie: Some(id), vu: Some(id), compense, prises: Default::default() }
    }
}

/// Branche chaque plugin sur ce qui le mesure.
pub(crate) fn ecouter(effets: &mut [Effet], prise: &impl Fn(Id) -> Arc<Prise>) {
    for e in effets {
        if let Sorte::Parallele(voies) = &mut e.sorte {
            voies.iter_mut().for_each(|v| ecouter(v, prise));
        }
        let q = &mut e.ecoute;
        q.prises = [q.entree, q.sortie.or(q.vu)].map(|id| id.map(prise));
    }
}

/// Ce plugin, ou ce bloc, joue quelque part là-dedans.
pub fn a_sa_place<'a>(effets: impl IntoIterator<Item = &'a Effet>, id: Id) -> bool {
    effets
        .into_iter()
        .any(|e| e.id == Some(id) || matches!(&e.sorte, Sorte::Parallele(voies) if voies.iter().any(|v| a_sa_place(v, id))))
}

/// Le retard que prend le son dans cette chaîne : des branches, celui de la plus lente.
pub fn latence(effets: &[Effet]) -> i32 {
    let un = |e: &Effet| match &e.sorte {
        Sorte::Plugin(b) => b.quoi.fiche.latence,
        Sorte::Parallele(voies) => voies.iter().map(|v| latence(v)).max().unwrap_or(0),
        _ => 0,
    };
    effets.iter().map(un).sum()
}

impl From<Sorte> for Effet {
    fn from(sorte: Sorte) -> Self {
        Self { sorte, courbes: vec![], cle: 0, id: None, ecoute: Default::default() }
    }
}

fn gain(db: f32) -> Effet {
    Sorte::Gain([db, 0.0, 0.0]).into()
}

fn rang(s: Somme) -> i32 {
    match s {
        Somme::Gauche => 1,
        Somme::Droite => 2,
        Somme::Somme => 3,
    }
}

/// Celles d'un plugin externe : le nom d'un réglage est son rang.
fn courbes_externes(c: &Construction, id: Id) -> Vec<Courbe> {
    let Some(o) = c.objet else { return vec![] };
    let siennes = o.automation.iter().filter_map(|q| match q.param.parametre() {
        Parametre::Plugin(p, nom) if p == id => Some(nom),
        _ => None,
    });
    let une = |nom: &str| {
        let rang = match nom {
            "dry level" => SEC,
            "wet level" => MOUILLE,
            _ => nom.parse().unwrap_or(0),
        };
        courbe(c, |p| p == Parametre::Plugin(id, nom), (0.0, 1.0), (0.0, 1.0), rang)
    };
    siennes.filter_map(une).collect()
}

fn courbes(c: &Construction, id: Id, i: &Interne) -> Vec<Courbe> {
    let une =
        |(rang, r): (usize, &Reglage)| courbe(c, |p| p == Parametre::Plugin(id, r.id), (0.0, 1.0), (r.bas, r.haut), rang as i32);
    i.montres().enumerate().filter_map(une).collect()
}

/// La chaîne d'un objet derrière ses instruments. Joués ensemble, chacun commence sa branche (`instrumentSlots`, M-MID-48) ; une branche
/// sans instrument reste muette.
pub(crate) fn poser_l_objet(c: &mut Construction, vers: &mut Vec<Effet>, tetes: &[Plugin], chaine: &[Plugin]) {
    let branches = chaine.iter().any(Plugin::est_le_bloc_des_instruments);
    if !branches {
        poser(c, vers, tetes, true);
    }
    serie(c, vers, chaine, false, if branches { tetes } else { &[] });
}

/// Pose une série à la suite de `vers`. Un bac est déplié à sa place, éteint d'un coup par son propre interrupteur.
pub(crate) fn poser(c: &mut Construction, vers: &mut Vec<Effet>, chaine: &[Plugin], instrument: bool) {
    serie(c, vers, chaine, instrument, &[]);
}

fn serie(c: &mut Construction, vers: &mut Vec<Effet>, chaine: &[Plugin], instrument: bool, tetes: &[Plugin]) {
    // Un canal vient d'être choisi : le plugin qui suit n'a rien à replier.
    let mut choisi = false;
    for p in chaine {
        if let Some(choix) = &p.channel_pick {
            if p.is_enabled {
                vers.push(Effet { id: Some(p.id), ..Sorte::Canal(rang(choix.mode)).into() });
                choisi = true;
            }
            continue;
        }
        if let Some(r) = &p.send_marker {
            let rang = c.repere(r.aux_id);
            vers.push(Sorte::Repere(rang).into());
            continue;
        }
        let choisi = std::mem::take(&mut choisi);
        if let Some(r) = &p.rack {
            let mut tetes = tetes.chunks(1);
            let voies = r.voices.iter().enumerate().map(|(i, voie)| {
                let mut v = vec![];
                if r.instrument_slots.as_ref().is_some_and(|s| s.get(i) == Some(&true)) {
                    poser(c, &mut v, tetes.next().unwrap_or_default(), true);
                }
                poser(c, &mut v, voie, instrument);
                let muette = r.voice_mutes.as_ref().is_some_and(|m| m.get(i) == Some(&true));
                let niveau = r.wet_db.as_ref().and_then(|w| w.get(i)).copied().unwrap_or(0.0);
                v.push(gain(if muette { -96.0 } else { niveau }));
                v
            });
            let voies = voies.collect();
            vers.push(Effet { id: Some(p.id), ..Sorte::Parallele(voies).into() });
        } else if let Some(b) = &p.fx_block {
            let allume = if b.is_detached { b.local.as_ref().is_none_or(|l| l.is_enabled) } else { c.bac_allume(b.link_id) };
            if allume {
                poser(c, vers, &b.plugins, instrument);
            }
        } else if c.a_jouer(p.id) && p.is_enabled {
            simple(c, vers, p, instrument, choisi);
        }
    }
}

/// Les effets qui lisent une clé, ceux des branches avant leur bloc.
pub(crate) fn avec_cle(effets: &mut [Effet], f: &mut impl FnMut(&mut i32)) {
    for e in effets {
        if let Sorte::Parallele(voies) = &mut e.sorte {
            voies.iter_mut().for_each(|v| avec_cle(v, f));
        }
        if e.cle > 0 {
            f(&mut e.cle);
        }
    }
}

/// Ce qu'annonce la queue de chaque instrument, ceux des branches compris.
pub(crate) fn queues(effets: &[Effet], dire: &mut impl FnMut(f64)) {
    for e in effets {
        match &e.sorte {
            Sorte::Plugin(b) if b.instrument => dire(b.quoi.fiche.queue),
            Sorte::Parallele(voies) => voies.iter().for_each(|v| queues(v, dire)),
            _ => {}
        }
    }
}

fn simple(c: &mut Construction, vers: &mut Vec<Effet>, p: &Plugin, instrument: bool, choisi: bool) {
    let interne = internes::de(p);
    let Some(i) = interne.filter(|i| i.dans_le_graphe) else {
        let Some(quoi) = c.ouverte(p, instrument) else { return c.laisses.push(p.id) };
        let etat = if interne.is_some() { None } else { Etat::de(p) };
        let nombre = |cle, defaut: f32| etat.as_ref().and_then(|e| e.nombre(cle)).unwrap_or(defaut);
        let branche = Branche {
            quoi,
            instrument,
            entree_db: p.input_trim_db,
            sortie_db: p.output_trim_db + p.compensation_db,
            sec: nombre("dry", 0.0),
            mouille: nombre("wet", 1.0),
            repli: if choisi { 1 } else { p.mono_fold.map_or(3, rang) },
            lieu: c.lieu.clone(),
        };
        let courbes = interne.map_or_else(|| courbes_externes(c, p.id), |i| courbes(c, p.id, i));
        let cle = c.cle(p);
        let ecoute = Ecoute::autour(p.id, p);
        return vers.push(Effet { sorte: Sorte::Plugin(Box::new(branche)), courbes, cle, id: Some(p.id), ecoute });
    };
    let v = i.valeurs(Etat::de(p).as_ref());
    let courbes = courbes(c, p.id, i);
    if let Ok(reglages) = <[f32; 6]>::try_from(&v[..]) {
        let (avant, apres) = (p.input_trim_db, p.output_trim_db + p.compensation_db);
        let ici = vers.len();
        vers.extend((avant != 0.0).then(|| gain(avant)));
        vers.push(Effet { courbes, cle: c.cle(p), id: Some(p.id), ..Sorte::Compresseur(reglages).into() });
        vers.extend((apres != 0.0).then(|| gain(apres)));
        let dernier = vers.len() - 1;
        vers[dernier].ecoute = Ecoute { entree: None, ..Ecoute::autour(p.id, p) };
        vers[ici].ecoute.entree = Some(p.id);
    } else {
        let muet = f32::from(v[2] != 0.0);
        let ecoute = Ecoute { vu: Some(p.id), ..Default::default() };
        vers.push(Effet { courbes, id: Some(p.id), ecoute, ..Sorte::Gain([v[0], v[1], muet]).into() });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::plan::{Contexte, Plan};
    use objekat_modele::Document;
    use serde_json::json;

    /// M-MID-48. Des étages de gain tiennent lieu d'instruments : on voit où chacun se pose.
    #[test]
    fn instruments_played_together_each_start_their_own_branch() {
        let id = |k: u8| Id([k; 16]).to_string();
        let gain = |k: u8, db: f32| {
            json!({"id": id(k), "name": "G", "manufacturer": "", "identifier": "objGainStage", "formatName": "TracktionInternal",
                "isEnabled": true, "stateXML": format!("<PLUGIN type=\"objGainStage\" gainDb=\"{db}\"/>")})
        };
        let bloc = json!({"id": id(9), "name": "//", "manufacturer": "", "identifier": "", "formatName": "", "isEnabled": true,
            "rack": {"voices": [[gain(3, -3.0)], [], []], "wetDb": [0, 0, -5], "instrumentSlots": [true, false, true]}});
        let clip = json!({"id": id(1), "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0, "plugins": [bloc],
            "instruments": [gain(4, -4.0), gain(5, -6.0)], "kind": {"type": "midiClip", "notes": [], "lengthBeats": 4}});
        let main = json!({"id": id(100), "name": "Main", "colorIndex": 0, "format": "stereo", "muted": false, "plugins": []});
        let p = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [main], "items": [clip]});
        let doc = Document::lire(p.to_string().as_bytes()).unwrap();
        let plan = Plan::de(&doc, &Default::default(), &Contexte::default()).unwrap();
        let gains = |v: &Vec<Effet>| -> Vec<f32> {
            v.iter().map(|e| if let Sorte::Gain(g) = e.sorte { g[0] } else { panic!("a gain only") }).collect()
        };
        let e = plan.noeuds.iter().map(|n| &n.effets).find(|e| !e.is_empty()).unwrap();
        let [Effet { sorte: Sorte::Parallele(voies), .. }] = &e[..] else { panic!("one block, no instrument before it") };
        assert_eq!(voies.iter().map(gains).collect::<Vec<_>>(), [vec![-4.0, -3.0, 0.0], vec![0.0], vec![-6.0, -5.0]]);
    }
}
