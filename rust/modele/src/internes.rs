//! Les effets d'Objekat : leurs réglages, dans l'ordre où l'app les compte. Le projet les garde par leurs noms de toujours
//! (`TracktionInternal`) ; le document fait foi de leurs valeurs.

use crate::etat::Etat;
use crate::objet::Plugin;

pub const FORMAT: &str = "TracktionInternal";

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Unite {
    Nue,
    Hertz,
    Decibels,
    /// Sur une échelle de 1 à 11.
    Taille,
    Pourcent,
    /// Un niveau, multiplié d'abord.
    Niveau(f32),
    Interrupteur,
    Dosage,
    DemiTons,
    Ratio,
    Millisecondes,
    Pan,
    Muet,
    /// Un gain de −24 à 24 dB, « -INF » dès −96.
    Etage,
}

#[derive(Debug, PartialEq)]
pub struct Reglage {
    pub nom: &'static str,
    /// Le nom dont une courbe se sert. Vide : réglé par son état seulement, jamais montré.
    pub id: &'static str,
    /// Le nom de son attribut.
    pub propriete: &'static str,
    pub bas: f32,
    pub haut: f32,
    pub defaut: f32,
    pub unite: Unite,
}

#[derive(Debug, PartialEq)]
pub struct Interne {
    pub id: &'static str,
    /// Comme le catalogue le nomme ; vide : jamais proposé.
    pub nom: &'static str,
    pub reglages: &'static [Reglage],
    /// Son calcul est dans le graphe : il n'a pas d'instance.
    pub dans_le_graphe: bool,
}

use Unite::*;

const fn r(
    nom: &'static str,
    id: &'static str,
    propriete: &'static str,
    (bas, haut, defaut): (f32, f32, f32),
    unite: Unite,
) -> Reglage {
    Reglage { nom, id, propriete, bas, haut, defaut, unite }
}
const fn cache(propriete: &'static str, plage: (f32, f32, f32)) -> Reglage {
    r("", "", propriete, plage, Nue)
}

const DB: (f32, f32, f32) = (-20.0, 20.0, 0.0);
const Q: (f32, f32, f32) = (0.1, 4.0, 0.5);

static EGALISEUR: [Reglage; 13] = [
    r("Low-shelf freq", "Low-pass freq", "loFreq", (20.0, 20000.0, 80.0), Hertz),
    r("Low-shelf gain", "Low-pass gain", "loGain", DB, Decibels),
    r("Low-shelf Q", "Low-pass Q", "loQ", Q, Nue),
    r("Mid freq 1", "Mid freq 1", "midFreq1", (20.0, 20000.0, 3000.0), Hertz),
    r("Mid gain 1", "Mid gain 1", "midGain1", DB, Decibels),
    r("Mid Q 1", "Mid Q 1", "midQ1", Q, Nue),
    r("Mid freq 2", "Mid freq 2", "midFreq2", (20.0, 20000.0, 5000.0), Hertz),
    r("Mid gain 2", "Mid gain 2", "midGain2", DB, Decibels),
    r("Mid Q 2", "Mid Q 2", "midQ2", Q, Nue),
    r("High-shelf freq", "High-pass freq", "hiFreq", (20.0, 20000.0, 17000.0), Hertz),
    r("High-shelf gain", "High-pass gain", "hiGain", DB, Decibels),
    r("High-shelf Q", "High-pass Q", "hiQ", Q, Nue),
    cache("phaseInvert", (0.0, 1.0, 0.0)),
];
static REVERBE: [Reglage; 6] = [
    r("Room Size", "room size", "roomSize", (0.0, 1.0, 0.3), Taille),
    r("Damping", "damping", "damp", (0.0, 1.0, 0.5), Pourcent),
    r("Wet Level", "wet level", "wet", (0.0, 1.0, 1.0 / 3.0), Niveau(3.0)),
    r("Dry Level", "dry level", "dry", (0.0, 1.0, 0.5), Niveau(2.0)),
    r("Width", "width", "width", (0.0, 1.0, 1.0), Pourcent),
    r("Freeze", "mode", "mode", (0.0, 1.0, 0.0), Interrupteur),
];
/// −6 dB.
const SEUIL: f32 = 0.501_187_2;
static COMPRESSEUR: [Reglage; 6] = [
    r("Threshold", "threshold", "threshold", (0.01, 1.0, SEUIL), Niveau(1.0)),
    r("Ratio", "ratio", "ratio", (0.0, 0.95, 0.5), Ratio),
    r("Attack", "attack", "attack", (0.3, 200.0, 100.0), Millisecondes),
    r("Release", "release", "release", (10.0, 300.0, 100.0), Millisecondes),
    r("Output gain", "output gain", "outputDb", (-10.0, 24.0, 0.0), Decibels),
    r("Sidechain gain", "input gain", "inputDb", (-24.0, 24.0, 0.0), Decibels),
];
static ETAGE: [Reglage; 3] = [
    r("Gain", "gain", "gainDb", (-24.0, 24.0, 0.0), Etage),
    r("Pan", "pan", "pan", (-1.0, 1.0, 0.0), Pan),
    r("Mute", "mute", "muted", (0.0, 1.0, 0.0), Muet),
];
static CHORUS: [Reglage; 4] = [
    cache("depthMs", (0.0, 1000.0, 3.0)),
    cache("speedHz", (0.0, 1000.0, 1.0)),
    cache("width", (0.0, 100.0, 0.5)),
    cache("mixProportion", (0.0, 1.0, 0.5)),
];
static DELAI: [Reglage; 3] = [
    r("Feedback", "feedback", "feedback", (-30.0, 0.0, -6.0), Decibels),
    r("Mix proportion", "mix proportion", "mix", (0.0, 1.0, 0.3), Dosage),
    cache("length", (1.0, 60000.0, 150.0)),
];
static PHASER: [Reglage; 3] =
    [cache("depth", (0.0, 100.0, 5.0)), cache("rate", (0.0, 1000.0, 0.4)), cache("feedback", (-10.0, 10.0, 0.7))];
static FILTRE: [Reglage; 2] =
    [r("Frequency", "frequency", "frequency", (10.0, 22000.0, 4000.0), Hertz), cache("mode", (0.0, 1.0, 0.0))];
static HAUTEUR: [Reglage; 1] = [r("Semitones", "semitones up", "semitonesUp", (-24.0, 24.0, 0.0), DemiTons)];
static RETARD: [Reglage; 1] = [cache("time", (0.0, 5.0, 0.0))];
static GAIN: [Reglage; 1] = [cache("gainDb", (-200.0, 200.0, 0.0))];
static BATTUE: [Reglage; 1] = [cache("what", (0.0, 1.0, 0.0))];
static ECRETEUR: [Reglage; 1] = [cache("ceilingDb", (-200.0, 200.0, 0.0))];

const fn i(id: &'static str, nom: &'static str, reglages: &'static [Reglage]) -> Interne {
    Interne { id, nom, reglages, dans_le_graphe: false }
}

/// Dans l'ordre du catalogue, puis ceux qu'on n'y montre pas : les étages de gain et les plugins de mesure des essais.
pub static TOUS: [Interne; 15] = [
    i("4bandEq", "Equalizer", &EGALISEUR),
    i("reverb", "Reverb", &REVERBE),
    Interne { dans_le_graphe: true, ..i("compressor", "Compressor", &COMPRESSEUR) },
    i("chorus", "Chorus", &CHORUS),
    i("delay", "Delay", &DELAI),
    i("phaser", "Phaser", &PHASER),
    i("lowpass", "Low Pass", &FILTRE),
    i("pitchShifter", "Pitch Shift", &HAUTEUR),
    Interne { dans_le_graphe: true, ..i("objGainStage", "", &ETAGE) },
    Interne { dans_le_graphe: true, ..i("objGainPanMute", "", &ETAGE) },
    i("latencyTester", "", &RETARD),
    i("gainTester", "", &GAIN),
    i("clipTester", "", &ECRETEUR),
    i("beatProbe", "", &BATTUE),
    i("objKeyProbe", "", &[]),
];

pub fn trouver(identifiant: &str) -> Option<&'static Interne> {
    TOUS.iter().find(|i| i.id == identifiant)
}

pub fn de(p: &Plugin) -> Option<&'static Interne> {
    (p.format_name == FORMAT && !p.est_contenant()).then(|| trouver(&p.identifier))?
}

impl Interne {
    /// Ceux qu'on voit : leur rang est leur numéro dans l'API.
    pub fn montres(&self) -> impl Iterator<Item = &'static Reglage> + use<> {
        self.reglages.iter().filter(|r| !r.id.is_empty())
    }

    /// Chaque réglage à sa valeur, dans l'ordre.
    pub fn valeurs(&self, etat: Option<&Etat>) -> Vec<f32> {
        self.reglages.iter().map(|r| r.valeur(etat)).collect()
    }
}

impl Reglage {
    /// Ce que l'état dit ; sinon le réglage de départ.
    pub fn valeur(&self, etat: Option<&Etat>) -> f32 {
        // Passe-bas ou passe-haut : un mot, pas un nombre.
        if self.propriete == "mode" && self.id.is_empty() {
            return f32::from(etat.and_then(|e| e.get("mode")).is_some_and(|m| !m.is_empty() && m != "lowpass"));
        }
        etat.and_then(|e| e.nombre(self.propriete)).unwrap_or(self.defaut).clamp(self.bas, self.haut)
    }

    pub fn texte(&self, v: f32) -> String {
        let entier = |v: f32| f64::from(v).round_ties_even() as i64;
        match self.unite {
            Nue => format!("{v:.3}"),
            Hertz => format!("{} Hz", entier(v)),
            Decibels => decibels(v, 2, -100.0),
            Etage => decibels(v, 1, -96.0),
            Taille => format!("{}", 1 + (10.0 * v) as i32),
            Pourcent => format!("{}%", (100.0 * v) as i32),
            Niveau(fois) => decibels(en_decibels(fois * v), 2, -100.0),
            Interrupteur => if v >= 0.5 { "On" } else { "Off" }.into(),
            Dosage => format!("{}% wet", entier(v * 100.0)),
            DemiTons if v.abs() < 0.01 => "(Original pitch)".into(),
            DemiTons => format!("{v:+.2} semitones"),
            Ratio if v > 0.001 => format!("{:.2} : 1", 1.0 / v),
            Ratio => "INF : 1".into(),
            Millisecondes => format!("{v:.1} ms"),
            Pan if v.abs() < 0.001 => "Centre".into(),
            Pan => format!("{v:+.3} {}", if v < 0.0 { "Left" } else { "Right" }),
            Muet => if v >= 0.5 { "Muted" } else { "On" }.into(),
        }
    }
}

pub fn en_decibels(gain: f32) -> f32 {
    if gain > 0.0 { (gain.log10() * 20.0).max(-100.0) } else { -100.0 }
}

/// Comme les plugins l'écrivent : signe, décimales, et « -INF » au plancher.
pub fn decibels(v: f32, decimales: usize, plancher: f32) -> String {
    if v <= plancher { "-INF dB".into() } else { format!("{}{v:.decimales$} dB", if v >= 0.0 { "+" } else { "" }) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_setting_reads_its_state_and_says_its_value() {
        let mut e = Etat::interne("lowpass");
        let f = trouver("lowpass").unwrap();
        assert_eq!(f.valeurs(Some(&e)), [4000.0, 0.0]);
        e.poser("frequency", "99999");
        e.poser("mode", "highpass");
        assert_eq!(f.valeurs(Some(&e)), [22000.0, 1.0]);
        assert_eq!(f.montres().count(), 1);
        let dit = |id, k: usize, v| trouver(id).unwrap().reglages[k].texte(v);
        assert_eq!(dit("4bandEq", 0, 80.4), "80 Hz");
        assert_eq!(dit("4bandEq", 1, -3.0), "-3.00 dB");
        assert_eq!(dit("4bandEq", 2, 0.5), "0.500");
        assert_eq!(dit("compressor", 0, SEUIL), "-6.00 dB");
        assert_eq!(dit("compressor", 1, 0.5), "2.00 : 1");
        assert_eq!(dit("objGainStage", 1, -0.25), "-0.250 Left");
        assert_eq!(dit("reverb", 2, 0.0), "-INF dB");
        assert_eq!(dit("pitchShifter", 0, 2.0), "+2.00 semitones");
    }
}
