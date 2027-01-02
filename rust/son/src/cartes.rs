//! Les cartes son vues de l'app : la machine qui les porte, et celle qui est ouverte. Deux sortes, les vraies et les simulées.

use crate::lecture::Sortie;

/// Ce qu'une carte ouverte dit d'elle.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Fiche {
    pub nom: String,
    pub genre: String,
    pub frequence: f64,
    pub bloc: usize,
    /// Les sorties ouvertes.
    pub sorties: usize,
    /// Le nom de chacune de ses sorties, ouverte ou non.
    pub canaux: Vec<String>,
    pub frequences: Vec<f64>,
    pub blocs: Vec<usize>,
    pub latence: usize,
    pub marche: bool,
}

/// Une carte d'où prendre des entrées.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Entree {
    pub uid: String,
    pub nom: String,
    pub canaux: usize,
    /// C'est aussi la carte de sortie.
    pub la_sortie: bool,
}

/// Ce qu'on demande à une carte en l'ouvrant. Rien : ce qu'elle a déjà.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Demande {
    pub frequence: Option<f64>,
    pub bloc: Option<usize>,
}

pub trait Machine: Send {
    fn sorties(&self) -> Vec<String>;
    /// Celle que le système prendrait.
    fn du_systeme(&self) -> Option<String>;
    /// `sortie` : la carte ouverte, pour dire laquelle est la même.
    fn entrees(&self, sortie: Option<&str>) -> Vec<Entree>;
    /// Ouverte, mais muette jusqu'à [`Carte::jouer`].
    fn ouvrir(&self, nom: &str, demande: Demande) -> Result<Box<dyn Carte>, String>;
}

/// Une carte ouverte, jusqu'à ce qu'on la lâche.
pub trait Carte: Send {
    fn fiche(&self) -> Fiche;
    fn jouer(&mut self, sortie: Sortie);
}

// ---- la fréquence de la carte

/// Les fréquences où l'app sait travailler.
const UTILES: std::ops::RangeInclusive<f64> = 22_050.0..=192_000.0;
const PREFEREES: [f64; 2] = [48_000.0, 44_100.0];

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Sorte {
    /// La carte garde la sienne.
    Adoptee,
    /// Elle était inutilisable : une autre a été prise.
    Remplacee,
    /// Inutilisable, et rien de mieux.
    Gardee,
    #[default]
    Inconnue,
}

fn voisines(a: f64, b: f64) -> bool {
    (a - b).abs() <= 1.0 // une fréquence relue à 48000,4 est bien 48000
}

/// Que faire de la fréquence où la carte tourne déjà ? La garder : la changer vaut pour toutes les applications (M-AUD-03).
pub fn frequence_a_prendre(sienne: f64, offertes: &[f64]) -> (Sorte, f64) {
    if UTILES.contains(&sienne) && (offertes.is_empty() || offertes.iter().any(|f| voisines(*f, sienne))) {
        return (Sorte::Adoptee, sienne);
    }
    let utiles = || offertes.iter().copied().filter(|f| UTILES.contains(f));
    let preferee = PREFEREES.into_iter().find_map(|p| utiles().find(|f| voisines(*f, p)));
    // À égale distance, la plus basse.
    let proche = || utiles().min_by(|a, b| (a - PREFEREES[0]).abs().total_cmp(&(b - PREFEREES[0]).abs()).then(a.total_cmp(b)));
    if let Some(f) = preferee.or_else(proche) {
        return (Sorte::Remplacee, f);
    }
    let reste = if sienne > 0.0 { Some(sienne) } else { offertes.first().copied() };
    reste.map_or((Sorte::Inconnue, 0.0), |f| (Sorte::Gardee, f))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_rate_of_the_card_is_kept_when_it_can_be() {
        let f = frequence_a_prendre;
        assert_eq!(f(44_100.0, &[44_100.0, 48_000.0]), (Sorte::Adoptee, 44_100.0));
        assert_eq!(f(48_000.4, &[48_000.0]), (Sorte::Adoptee, 48_000.4));
        assert_eq!(f(96_000.0, &[]), (Sorte::Adoptee, 96_000.0));
        assert_eq!(f(8_000.0, &[8_000.0, 44_100.0, 48_000.0]), (Sorte::Remplacee, 48_000.0));
        assert_eq!(f(16_000.0, &[16_000.0, 44_100.0]), (Sorte::Remplacee, 44_100.0));
        assert_eq!(f(384_000.0, &[88_200.0, 176_400.0, 384_000.0]), (Sorte::Remplacee, 88_200.0));
        assert_eq!(f(0.0, &[32_000.0, 64_000.0]), (Sorte::Remplacee, 32_000.0));
        assert_eq!(f(8_000.0, &[8_000.0, 16_000.0]), (Sorte::Gardee, 8_000.0));
        assert_eq!(f(0.0, &[]), (Sorte::Inconnue, 0.0));
    }
}
