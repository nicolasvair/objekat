//! Les réglages audio verrouillés au projet (M-AUD-08), et la règle qui dit quoi faire ensuite. Rien ici ne touche une carte.

use objekat_modele::json::Brut;
use objekat_son::cartes::Entree;
use serde_json::{Map, Value, json};
use std::collections::HashMap;

/// La catégorie « Autre » du menu audio (M-AUD-12).
#[derive(Clone, Debug, PartialEq)]
pub struct Autre {
    pub complexe: bool,
    /// Celle de ce qui s'écoute en direct ; 0 : celle de la carte. Sans effet avant les entrées (lot 8).
    pub entrees: i64,
    /// L'isolation des plugins (M-AUD-14), gardée telle quelle : elle vient avec eux, au lot 4.
    pub isolation: String,
    pub isoles: Vec<String>,
}

impl Default for Autre {
    fn default() -> Self {
        Self { complexe: false, entrees: 0, isolation: "off".into(), isoles: vec![] }
    }
}

impl Autre {
    pub fn lire(v: &Value) -> Self {
        let connue = v["isolation"].as_str().filter(|m| ["off", "all", "unmonitored", "chosen"].contains(m));
        Self {
            complexe: v["complexLatency"].as_bool().unwrap_or(false),
            entrees: v["inputLatency"].as_i64().unwrap_or(0),
            isolation: connue.unwrap_or("off").into(),
            isoles: v["isolated"].as_array().into_iter().flatten().filter_map(|i| Some(i.as_str()?.into())).collect(),
        }
    }

    fn ecrire(&self) -> Value {
        let mut v = json!({"complexLatency": self.complexe, "inputLatency": self.entrees});
        if self.isolation != "off" {
            v["isolation"] = self.isolation.as_str().into();
        }
        if !self.isoles.is_empty() {
            v["isolated"] = self.isoles.clone().into();
        }
        v
    }

    pub fn dire(&self) -> Value {
        json!({"complex_latency": self.complexe, "input_latency": self.entrees, "isolation": self.isolation, "isolated": self.isoles})
    }
}

/// L'entrée verrouillée : sans identifiant, celles de la carte de sortie.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct EntreeVoulue {
    pub uid: Option<String>,
    pub nom: Option<String>,
}

impl EntreeVoulue {
    pub fn appelee(&self) -> String {
        self.nom.clone().or_else(|| self.uid.clone()).unwrap_or_default()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reglage {
    Sortie,
    Entree,
    Frequence,
    Bloc,
    Autre,
}

impl Reglage {
    pub fn lire(mot: &str) -> Option<Self> {
        Some(match mot {
            "output" => Self::Sortie,
            "input" => Self::Entree,
            "rate" => Self::Frequence,
            "buffer" => Self::Bloc,
            "other" => Self::Autre,
            _ => return None,
        })
    }
}

/// Ce que le projet montré garde pour lui. Rien : c'est le réglage de la machine.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Verrous {
    pub sortie: Option<String>,
    pub entree: Option<EntreeVoulue>,
    pub frequence: Option<f64>,
    pub bloc: Option<usize>,
    pub autre: Option<Autre>,
}

impl Verrous {
    pub fn lire(brut: Option<&Brut>) -> Self {
        let Some(v) = brut.and_then(|b| serde_json::from_str::<Value>(&b.0).ok()) else { return Self::default() };
        let mot = |v: &Value| v.as_str().map(String::from);
        Self {
            sortie: mot(&v["output"]),
            entree: v["input"].as_object().map(|_| EntreeVoulue { uid: mot(&v["input"]["uid"]), nom: mot(&v["input"]["name"]) }),
            frequence: v["sampleRate"].as_f64(),
            bloc: v["bufferSize"].as_f64().map(|n| n.max(0.0) as usize),
            autre: v["other"].as_object().map(|_| Autre::lire(&v["other"])),
        }
    }

    pub fn ecrire(&self) -> Option<Brut> {
        let mut o = Map::new();
        if let Some(s) = &self.sortie {
            o.insert("output".into(), s.as_str().into());
        }
        if let Some(e) = &self.entree {
            let champs = [("uid", &e.uid), ("name", &e.nom)].into_iter();
            let champs = champs.filter_map(|(k, v)| Some((k.to_owned(), v.as_deref()?.into())));
            o.insert("input".into(), Value::Object(champs.collect()));
        }
        if let Some(f) = self.frequence {
            // Entière, comme l'écrit l'app Swift.
            o.insert("sampleRate".into(), if f.fract() == 0.0 { (f as i64).into() } else { f.into() });
        }
        if let Some(b) = self.bloc {
            o.insert("bufferSize".into(), b.into());
        }
        if let Some(a) = &self.autre {
            o.insert("other".into(), a.ecrire());
        }
        (!o.is_empty()).then(|| Brut(Value::Object(o).to_string().into()))
    }

    pub fn aucun(&self) -> bool {
        *self == Self::default()
    }

    pub fn tient(&self, r: Reglage) -> bool {
        match r {
            Reglage::Sortie => self.sortie.is_some(),
            Reglage::Entree => self.entree.is_some(),
            Reglage::Frequence => self.frequence.is_some(),
            Reglage::Bloc => self.bloc.is_some(),
            Reglage::Autre => self.autre.is_some(),
        }
    }

    pub fn ouvrir(&mut self, r: Reglage) {
        match r {
            Reglage::Sortie => self.sortie = None,
            Reglage::Entree => self.entree = None,
            Reglage::Frequence => self.frequence = None,
            Reglage::Bloc => self.bloc = None,
            Reglage::Autre => self.autre = None,
        }
    }

    /// Ferme le verrou sur ce qui est en place. Faux : aucune carte ouverte, rien à verrouiller.
    pub fn fermer(&mut self, r: Reglage, c: &Cartes) -> bool {
        if r == Reglage::Autre {
            self.autre = Some(c.autre.clone());
            return true;
        }
        let Some(carte) = &c.sortie else { return false };
        match r {
            Reglage::Sortie => self.sortie = Some(carte.clone()),
            Reglage::Entree => {
                let nom = c.entrees.iter().find(|e| Some(&e.uid) == c.entree.as_ref()).map(|e| e.nom.clone());
                self.entree = Some(EntreeVoulue { uid: c.entree.clone(), nom });
            }
            Reglage::Frequence => self.frequence = Some(c.frequence),
            Reglage::Bloc => self.bloc = Some(c.bloc),
            Reglage::Autre => {}
        }
        true
    }

    /// La sortie verrouillée, quand elle n'est pas branchée.
    pub fn sortie_attendue<'a>(&'a self, c: &Cartes) -> Option<&'a String> {
        self.sortie.as_ref().filter(|s| !c.sorties.contains(s))
    }

    pub fn entree_attendue(&self, c: &Cartes) -> Option<&EntreeVoulue> {
        self.entree.as_ref().filter(|e| e.uid.as_ref().is_some_and(|u| !c.entrees.iter().any(|x| x.uid == *u)))
    }

    /// Une fréquence ou un bloc que la carte ouverte n'offre pas : elle garde les siens.
    pub fn manquants(&self, c: &Cartes) -> Vec<&'static str> {
        let la = c.sortie.is_some();
        let bloc = la && self.bloc.is_some_and(|b| !c.blocs.contains(&b));
        let frequence = la && self.frequence.is_some_and(|f| !c.frequences.contains(&f));
        [("buffer", bloc), ("rate", frequence)].into_iter().filter_map(|(m, manque)| manque.then_some(m)).collect()
    }
}

/// Les cartes à un moment : ce qui est branché, et ce qui est ouvert.
#[derive(Clone, Debug, Default)]
pub struct Cartes {
    pub sorties: Vec<String>,
    pub entrees: Vec<Entree>,
    /// Celle que le système prendrait.
    pub du_systeme: Option<String>,
    /// La carte ouverte.
    pub sortie: Option<String>,
    /// La carte d'entrée choisie ; aucune : celle de la sortie.
    pub entree: Option<String>,
    pub frequence: f64,
    pub bloc: usize,
    pub frequences: Vec<f64>,
    pub blocs: Vec<usize>,
    pub autre: Autre,
}

/// Les réglages de la machine, retenus pendant qu'un projet impose les siens : rendus là où il n'y a pas de verrou (M-AUD-09).
#[derive(Clone, Debug, Default)]
pub struct Memoire {
    pub sortie: Option<String>,
    pub entree: Option<String>,
    pub bloc: Option<usize>,
    pub autre: Autre,
    /// Où tournait chaque carte avant qu'un projet lui impose sa fréquence.
    pub frequences: HashMap<String, f64>,
}

impl Memoire {
    /// Ce qui est en place et n'est à aucun projet est à la machine.
    pub fn apprendre(&mut self, c: &Cartes, v: &Verrous) {
        if v.autre.is_none() {
            self.autre = c.autre.clone();
        }
        let Some(carte) = &c.sortie else { return };
        if v.sortie.is_none() {
            self.sortie = Some(carte.clone());
            // Sur une carte verrouillée, le bloc est venu avec elle : personne ne l'a choisi.
            if v.bloc.is_none() {
                self.bloc = Some(c.bloc);
            }
        }
        // L'entrée qui est pour l'instant la carte de sortie se lit « la même » : elle reste choisie pour les autres sorties.
        let en_sortie = c.entree.is_none() && c.entrees.iter().any(|e| Some(&e.uid) == self.entree.as_ref() && e.la_sortie);
        if v.entree.is_none() && !en_sortie {
            self.entree = c.entree.clone();
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Pas {
    /// La carte verrouillée n'est pas là : rien d'autre n'est pris à sa place.
    Fermer,
    Sortie(String),
    Frequence(f64),
    Bloc(usize),
    Entree(Option<String>),
    Autre(Autre),
}

/// La prochaine chose à faire pour que le projet montré ait ses réglages. À redemander après chacune : ce qu'une carte offre ne se sait
/// qu'une fois ouverte.
pub fn suivant(v: &Verrous, m: &Memoire, c: &Cartes) -> Option<Pas> {
    let autre = v.autre.as_ref().unwrap_or(&m.autre);
    if c.autre != *autre {
        return Some(Pas::Autre(autre.clone()));
    }
    if v.sortie_attendue(c).is_some() {
        return c.sortie.is_some().then_some(Pas::Fermer);
    }
    // Rien de verrouillé, et la carte de la machine partie : celle qui est ouverte continue (M-AUD-04).
    let retenue = m.sortie.as_ref().filter(|s| c.sorties.contains(s));
    let voulue = v.sortie.as_ref().or(retenue).or(c.sortie.as_ref()).or(c.du_systeme.as_ref()).or(c.sorties.first())?;
    if c.sortie.as_ref() != Some(voulue) {
        return Some(Pas::Sortie(voulue.clone()));
    }
    let possible = |f: &f64| c.frequence != *f && c.frequences.contains(f);
    if let Some(f) = v.frequence.or_else(|| m.frequences.get(voulue).copied()).filter(possible) {
        return Some(Pas::Frequence(f));
    }
    if let Some(b) = v.bloc.or(m.bloc).filter(|b| c.bloc != *b && c.blocs.contains(b)) {
        return Some(Pas::Bloc(b));
    }
    let change = |vers: Option<String>| (c.entree != vers).then_some(Pas::Entree(vers));
    if let Some(partie) = v.entree_attendue(c) {
        return if c.entree == partie.uid { None } else { change(None) }; // toujours choisie : elle est attendue
    }
    let entree = v.entree.as_ref().map_or(m.entree.as_ref(), |e| e.uid.as_ref());
    let la = entree.and_then(|u| c.entrees.iter().find(|e| e.uid == *u));
    change(la.filter(|e| !e.la_sortie).map(|e| e.uid.clone()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cartes(sortie: Option<&str>) -> Cartes {
        let entree = |u: &str, la_sortie| Entree { uid: u.into(), nom: u.into(), canaux: 2, la_sortie };
        Cartes {
            sorties: vec!["A".into(), "B".into()],
            entrees: vec![entree("A", sortie == Some("A")), entree("Mic", false)],
            du_systeme: Some("A".into()),
            sortie: sortie.map(String::from),
            frequence: 48_000.0,
            bloc: 256,
            frequences: vec![44_100.0, 48_000.0],
            blocs: vec![64, 256],
            ..Cartes::default()
        }
    }

    #[test]
    fn the_file_keeps_what_is_locked_and_nothing_else() {
        let mut v = Verrous::default();
        assert_eq!(v.ecrire(), None);
        for r in [Reglage::Sortie, Reglage::Entree, Reglage::Frequence, Reglage::Bloc] {
            assert!(!v.fermer(r, &cartes(None)) && v.fermer(r, &cartes(Some("B"))));
        }
        let brut = v.ecrire().unwrap();
        let lu: Value = serde_json::from_str(&brut.0).unwrap();
        assert_eq!(lu, json!({"output": "B", "input": {}, "sampleRate": 48_000, "bufferSize": 256}));
        assert_eq!(Verrous::lire(Some(&brut)), v);
        v.fermer(Reglage::Autre, &Cartes { autre: Autre { complexe: true, ..Autre::default() }, ..cartes(None) });
        assert_eq!(Verrous::lire(v.ecrire().as_ref()), v);
        assert!(Verrous::lire(Some(&Brut("[3]".into()))).aucun());
    }

    #[test]
    fn a_locked_card_that_is_gone_is_waited_for() {
        let v = Verrous { sortie: Some("C".into()), ..Verrous::default() };
        let m = Memoire { sortie: Some("A".into()), ..Memoire::default() };
        assert_eq!(suivant(&v, &m, &cartes(Some("A"))), Some(Pas::Fermer));
        assert_eq!(suivant(&v, &m, &cartes(None)), None);
        assert_eq!(suivant(&Verrous::default(), &m, &cartes(None)), Some(Pas::Sortie("A".into())));
    }

    #[test]
    fn the_machine_gets_its_own_settings_back() {
        let mut m = Memoire::default();
        m.apprendre(&cartes(Some("A")), &Verrous::default());
        m.frequences.insert("A".into(), 48_000.0);
        let la = Cartes { frequence: 44_100.0, bloc: 64, ..cartes(Some("A")) };
        assert_eq!(suivant(&Verrous::default(), &m, &la), Some(Pas::Frequence(48_000.0)));
        assert_eq!(suivant(&Verrous::default(), &m, &Cartes { bloc: 64, ..cartes(Some("A")) }), Some(Pas::Bloc(256)));
        assert_eq!(suivant(&Verrous::default(), &m, &cartes(Some("A"))), None);
        // Une fréquence que la carte n'offre pas ne se demande pas : elle se dit.
        let v = Verrous { frequence: Some(192_000.0), ..Verrous::default() };
        assert_eq!((suivant(&v, &m, &cartes(Some("A"))), v.manquants(&cartes(Some("A")))), (None, vec!["rate"]));
    }

    #[test]
    fn an_input_that_is_the_output_card_stays_chosen() {
        let m = Memoire { entree: Some("A".into()), ..Memoire::default() };
        assert_eq!(suivant(&Verrous::default(), &m, &cartes(Some("A"))), None);
        assert_eq!(suivant(&Verrous::default(), &m, &cartes(Some("B"))), Some(Pas::Entree(Some("A".into()))));
        let v = Verrous { entree: Some(EntreeVoulue { uid: Some("Gone".into()), nom: None }), ..Verrous::default() };
        assert_eq!(suivant(&v, &m, &cartes(Some("B"))), None);
    }
}
