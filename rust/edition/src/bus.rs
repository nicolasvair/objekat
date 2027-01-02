//! Les stems : leur liste, ce qui y va, par où ils sortent (M-MIX-01 à 07).

use crate::Refus;
use crate::arbre::{chaque, chemin};
use crate::reglages::suivre_les_noms;
use objekat_modele::document::{Largeur, Stem};
use objekat_modele::{Document, Id, Objet};
use std::sync::Arc;

/// Les neuf teintes ; la première est celle du Main.
pub const TEINTES: [i64; 9] = [0x0070EC, 0x6C2DFC, 0xE50080, 0xB09300, 0x50A600, 0x0093B5, 0xEB0E00, 0xC200E3, 0xE27000];
/// Le plus qu'une carte puisse avoir.
pub const PAIRES: i64 = 32;

/// Par où un stem sort. Une paire se compte de zéro.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sortie {
    Main,
    Paire(i64),
    /// Calculé, entendu nulle part.
    Aucune,
}

impl Sortie {
    pub fn de(stem: &Stem, est_main: bool) -> Self {
        match stem.output_pair {
            paire if est_main => Self::Paire(paire.unwrap_or(0)),
            _ if stem.route_to_main => Self::Main,
            Some(k) => Self::Paire(k),
            None => Self::Aucune,
        }
    }

    /// `main`, `none`, ou la paire comme la carte l'écrit : `3-4`.
    pub fn mot(self) -> String {
        match self {
            Self::Main => "main".into(),
            Self::Aucune => "none".into(),
            Self::Paire(k) => format!("{}-{}", 2 * k + 1, 2 * k + 2),
        }
    }

    pub fn lire(mot: &str) -> Option<Self> {
        match mot {
            "main" => Some(Self::Main),
            "none" => Some(Self::Aucune),
            _ => {
                let (a, b) = mot.split_once('-')?;
                let (a, b): (i64, i64) = (a.parse().ok()?, b.parse().ok()?);
                ((1..2 * PAIRES).contains(&a) && a % 2 == 1 && b == a + 1).then_some(Self::Paire(a / 2))
            }
        }
    }
}

pub fn rang(doc: &Document, id: Id) -> Option<usize> {
    doc.stems.iter().position(|s| s.id == id)
}

pub fn ajouter(doc: &Document, id: Id, nom: &str, teinte: i64, format: Largeur) -> Document {
    let mut doc = doc.clone();
    doc.stems.push(Stem { name: nom.into(), color_index: teinte, format, ..Stem::main(id) });
    doc
}

/// Ses objets reviennent au Main, qui ne s'enlève pas.
pub fn enlever(doc: &Document, id: Id) -> Document {
    if rang(doc, id).is_none_or(|i| i == 0) {
        return doc.clone();
    }
    let mut siens = vec![];
    doc.parcourir(&mut |o| siens.extend((o.stem_id == Some(id)).then_some(o.id)));
    let mut doc = if siens.is_empty() { doc.clone() } else { chaque(doc, &siens, |o| o.stem_id = None) };
    doc.stems.garder(|s| s.id != id);
    renumeroter(&mut doc);
    doc
}

/// `vers` : son nouveau rang ; le Main garde le sien.
pub fn deplacer(doc: &Document, id: Id, vers: usize) -> Document {
    let mut doc = doc.clone();
    if let Some(de) = rang(&doc, id).filter(|de| *de > 0 && vers > 0 && vers < doc.stems.len()) {
        let stem = doc.stems.remove(de);
        doc.stems.insert(vers, stem);
        renumeroter(&mut doc);
    }
    doc
}

/// Un stem que personne n'a nommé s'appelle par son rang (M-MIX-04).
fn renumeroter(doc: &mut Document) {
    let par_defaut =
        |nom: &str| nom.strip_prefix("Stem ").is_some_and(|n| !n.is_empty() && n.bytes().all(|c| c.is_ascii_digit()));
    let mut neufs = vec![];
    for (i, s) in doc.stems.iter_mut().enumerate().skip(1).filter(|(_, s)| par_defaut(&s.name)) {
        let nom = format!("Stem {}", i + 1);
        if s.name != nom {
            s.name.clone_from(&nom);
            neufs.push((s.id, nom));
        }
    }
    suivre_les_noms(doc, &neufs);
}

/// Un nom vide donne « Stem ». Les FX links faits de lui suivent.
pub fn renommer(doc: &Document, id: Id, nom: &str) -> Document {
    let mut doc = doc.clone();
    let nom = if nom.is_empty() { "Stem" } else { nom };
    if let Some(s) = doc.stems.iter_mut().find(|s| s.id == id).filter(|s| s.name != nom) {
        s.name = nom.into();
        suivre_les_noms(&mut doc, &[(id, nom.into())]);
    }
    doc
}

#[derive(Clone, Copy, Debug)]
pub enum Teinte {
    Rang(i64),
    Libre(i64),
}

/// Une couleur libre qui est une des neuf teintes redevient cette teinte.
pub fn colorer(doc: &Document, id: Id, teinte: Teinte) -> Document {
    regler(doc, id, |s| match teinte {
        Teinte::Rang(n) => (s.color_index, s.color_hex) = (n, None),
        Teinte::Libre(c) => match TEINTES.iter().position(|t| *t == c & 0xFF_FFFF) {
            Some(n) => (s.color_index, s.color_hex) = (n as i64, None),
            None => s.color_hex = Some(c & 0xFF_FFFF),
        },
    })
}

pub fn muet(doc: &Document, id: Id, muet: bool) -> Document {
    regler(doc, id, |s| s.muted = muet)
}

/// Un stem rendu au Main oublie sa paire ; le Main ne garde pas la première, qui est la sienne.
pub fn sortir(doc: &Document, id: Id, par: Sortie) -> Document {
    let est_main = rang(doc, id) == Some(0);
    regler(doc, id, |s| {
        let paire = if let Sortie::Paire(k) = par { Some(k) } else { None };
        if est_main {
            s.output_pair = paire.filter(|k| *k > 0);
        } else if Sortie::de(s, false) != par {
            (s.route_to_main, s.output_pair) = (par == Sortie::Main, paire);
        }
    })
}

/// La latence d'un bus tant qu'on n'en choisit pas une autre : elle n'est pas écrite (M-AUD-11).
pub const LATENCE: i64 = 512;
pub const LATENCE_MAXIMALE: i64 = 2048;

/// Celle de la carte (0), ou une taille.
pub fn est_une_latence(n: i64) -> bool {
    n == 0 || (16..=LATENCE_MAXIMALE).contains(&n) && n.count_ones() == 1
}

pub fn latence(doc: &Document, id: Id, images: i64) -> Document {
    regler(doc, id, |s| s.latency = Some(images).filter(|n| *n != LATENCE))
}

fn regler(doc: &Document, id: Id, f: impl FnOnce(&mut Stem)) -> Document {
    let mut doc = doc.clone();
    if let Some(s) = doc.stems.iter_mut().find(|s| s.id == id) {
        f(s);
    }
    doc
}

/// Ces objets, et tout ce qu'ils contiennent, vont à ce stem (M-MIX-05). Un enfant suit son groupe, une image n'a pas de stem.
pub fn affecter(doc: &Document, ids: &[Id], stem: Id) -> Result<Document, Refus> {
    let enfant = |id: &Id| {
        let c = chemin(doc, *id);
        c.len() > 1 && !c.iter().any(|o| o.id != *id && ids.contains(&o.id))
    };
    if ids.iter().any(enfant) {
        return Err(Refus::StemDUnEnfant);
    }
    if ids.iter().filter_map(|id| doc.trouver(*id)).any(Objet::est_image) {
        return Err(Refus::StemDUneImage);
    }
    let voulu = Some(stem).filter(|id| rang(doc, *id) != Some(0));
    let mut doc = doc.clone();
    for o in doc.items.iter_mut().filter(|o| ids.contains(&o.id)) {
        // Un stem perdu se lit comme le Main, mais ce n'est pas le même mot dans le fichier.
        if o.stem_id != voulu {
            crate::objets::donner_le_stem(Arc::make_mut(o), voulu);
        }
    }
    Ok(doc)
}
