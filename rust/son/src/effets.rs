//! Une chaîne du projet, telle que le moteur la joue. Un plugin n'a pas encore de son (lot 4) : il laisse passer.

use crate::plan::{Construction, Courbe, courbe};
use objekat_modele::courbes::Parametre;
use objekat_modele::objet::{Plugin, Somme};
use objekat_modele::{Id, json};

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
}

#[derive(Clone, PartialEq)]
pub struct Effet {
    pub sorte: Sorte,
    pub courbes: Vec<Courbe>,
}

impl From<Sorte> for Effet {
    fn from(sorte: Sorte) -> Self {
        Self { sorte, courbes: vec![] }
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

/// Un nombre de l'état enregistré d'un effet interne : un attribut de sa première balise.
struct Etat(String);

impl Etat {
    fn de(p: &Plugin) -> Self {
        Self(p.state_xml.as_ref().and_then(|b| json::lire::<String>(&b.0)).unwrap_or_default())
    }

    fn nombre(&self, nom: &str, defaut: f32) -> f32 {
        let balise = self
            .0
            .split_once('<')
            .and_then(|(_, s)| if s.starts_with('?') { s.split_once('<').map(|(_, s)| s) } else { Some(s) });
        let Some(balise) = balise else { return defaut };
        let mut reste = balise.trim_start_matches(|c: char| !c.is_whitespace() && c != '>' && c != '/');
        loop {
            reste = reste.trim_start();
            let Some((cle, suite)) = reste.split_once('=').filter(|(c, _)| !c.contains(['>', '/'])) else { return defaut };
            let suite = suite.trim_start();
            let Some(guillemet) = suite.chars().next().filter(|c| matches!(c, '"' | '\'')) else { return defaut };
            let Some((valeur, suite)) = suite[1..].split_once(guillemet) else { return defaut };
            if cle.trim_end() == nom {
                return valeur.trim().parse::<f64>().map_or(0.0, |v| v as f32);
            }
            reste = suite;
        }
    }
}

/// Un réglage pilotable : son nom dans une courbe, sa plage, son rang pour le moteur.
type Bouton = (&'static str, f32, f32, i32);
const DU_GAIN: [Bouton; 3] = [("gain", -24.0, 24.0, 0), ("pan", -1.0, 1.0, 1), ("mute", 0.0, 1.0, 2)];
const DU_COMPRESSEUR: [Bouton; 6] = [
    ("threshold", 0.01, 1.0, 0),
    ("ratio", 0.0, 0.95, 1),
    ("attack", 0.3, 200.0, 2),
    ("release", 10.0, 300.0, 3),
    ("output gain", -10.0, 24.0, 4),
    ("input gain", -24.0, 24.0, 5),
];

fn courbes(c: &Construction, id: Id, boutons: &[Bouton]) -> Vec<Courbe> {
    let une = |&(nom, de, a, rang): &Bouton| courbe(c, |p| p == Parametre::Plugin(id, nom), (0.0, 1.0), (de, a), rang);
    boutons.iter().filter_map(une).collect()
}

/// −6 dB, le seuil d'un compresseur neuf.
const SEUIL: f32 = 0.501_187_2;

/// Pose une série à la suite de `vers`. Un bac est déplié à sa place, éteint d'un coup par son propre interrupteur.
pub(crate) fn poser(c: &mut Construction, vers: &mut Vec<Effet>, chaine: &[Plugin]) {
    for p in chaine {
        if let Some(choix) = &p.channel_pick {
            if p.is_enabled {
                vers.push(Sorte::Canal(rang(choix.mode)).into());
            }
        } else if let Some(r) = &p.send_marker {
            let rang = c.repere(r.aux_id);
            vers.push(Sorte::Repere(rang).into());
        } else if let Some(r) = &p.rack {
            let voies = r.voices.iter().enumerate().map(|(i, voie)| {
                let mut v = vec![];
                poser(c, &mut v, voie);
                let muette = r.voice_mutes.as_ref().is_some_and(|m| m.get(i) == Some(&true));
                let niveau = r.wet_db.as_ref().and_then(|w| w.get(i)).copied().unwrap_or(0.0);
                v.push(gain(if muette { -96.0 } else { niveau }));
                v
            });
            let voies = voies.collect();
            vers.push(Sorte::Parallele(voies).into());
        } else if let Some(b) = &p.fx_block {
            let allume = if b.is_detached { b.local.as_ref().is_none_or(|l| l.is_enabled) } else { c.bac_allume(b.link_id) };
            if allume {
                poser(c, vers, &b.plugins);
            }
        } else if c.a_jouer(p.id) && p.is_enabled {
            simple(c, vers, p);
        }
    }
}

fn simple(c: &mut Construction, vers: &mut Vec<Effet>, p: &Plugin) {
    match p.identifier.as_str() {
        _ if matches!(p.format_name.as_str(), "AudioUnit" | "VST3") => c.laisses.push(p.id),
        "objGainStage" | "objGainPanMute" => {
            let e = Etat::de(p);
            let muet = f32::from(e.nombre("muted", 0.0) != 0.0);
            let sorte = Sorte::Gain([e.nombre("gainDb", 0.0), e.nombre("pan", 0.0), muet]);
            vers.push(Effet { sorte, courbes: courbes(c, p.id, &DU_GAIN) });
        }
        "compressor" => {
            let e = Etat::de(p);
            let (avant, apres) = (p.input_trim_db, p.output_trim_db + p.compensation_db);
            let n = |nom, defaut| e.nombre(nom, defaut);
            let reglages = [
                n("threshold", SEUIL),
                n("ratio", 0.5),
                n("attack", 100.0),
                n("release", 100.0),
                n("outputDb", 0.0),
                n("inputDb", 0.0),
            ];
            vers.extend((avant != 0.0).then(|| gain(avant)));
            vers.push(Effet { sorte: Sorte::Compresseur(reglages), courbes: courbes(c, p.id, &DU_COMPRESSEUR) });
            vers.extend((apres != 0.0).then(|| gain(apres)));
        }
        _ => c.laisses.push(p.id),
    }
}

#[cfg(test)]
mod tests {
    use super::Etat;

    #[test]
    fn a_state_attribute_is_read() {
        let e =
            Etat("<?xml version=\"1.0\"?>\n<PLUGIN type=\"objGainStage\" name='a=b > c' gainDb=\"-6.5\" muted=\"1\"/>".into());
        assert_eq!((e.nombre("gainDb", 0.0), e.nombre("muted", 0.0), e.nombre("pan", 0.25)), (-6.5, 1.0, 0.25));
        assert_eq!(Etat("<P/>".into()).nombre("gainDb", 3.0), 3.0);
        assert_eq!(Etat(String::new()).nombre("gainDb", 3.0), 3.0);
    }
}
