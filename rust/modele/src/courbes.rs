//! Courbes d'automation, fondus, marqueurs et commentaires.

use crate::json::{Curseur, Json, Liste};
use crate::{Id, mots, objet};

objet! {
    /// Ce qu'une courbe pilote. Le mot `type` est gardé tel quel : un type inconnu reste une courbe, sans effet.
    pub struct Cible {
        mot: String = "type" requis;
        aux_id: Option<Id> = "auxID" sauf(None);
        plugin_key: Option<Id> = "pluginKey" sauf(None);
        param_id: Option<String> = "paramID" sauf(None);
        effect_id: Option<Id> = "effectID" sauf(None);
        key: Option<String> = "key" sauf(None);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Parametre<'a> {
    Volume,
    Pan,
    Vitesse,
    /// Les anciens trims d'avant le format 25.
    EntreeChaine,
    SortieChaine,
    Envoi(Id),
    Plugin(Id, &'a str),
    EffetImage(Id, &'a str),
    Inconnu(&'a str),
}

impl Cible {
    pub fn nouvelle(p: Parametre) -> Self {
        let (mut aux_id, mut plugin_key, mut param_id, mut effect_id, mut key) = (None, None, None, None, None);
        let mot = match p {
            Parametre::Volume => "volume",
            Parametre::Pan => "pan",
            Parametre::Vitesse => "speed",
            Parametre::EntreeChaine => "chainInGain",
            Parametre::SortieChaine => "chainOutGain",
            Parametre::Envoi(aux) => {
                aux_id = Some(aux);
                "send"
            }
            Parametre::Plugin(id, parametre) => {
                plugin_key = Some(id);
                param_id = Some(parametre.to_owned());
                "plugin"
            }
            Parametre::EffetImage(id, cle) => {
                effect_id = Some(id);
                key = Some(cle.to_owned());
                "videoEffect"
            }
            Parametre::Inconnu(mot) => mot,
        };
        Self { mot: mot.into(), aux_id, plugin_key, param_id, effect_id, key, reste: Default::default() }
    }

    pub fn parametre(&self) -> Parametre<'_> {
        let inconnu = Parametre::Inconnu(&self.mot);
        match self.mot.as_str() {
            "volume" => Parametre::Volume,
            "pan" => Parametre::Pan,
            "speed" => Parametre::Vitesse,
            "chainInGain" => Parametre::EntreeChaine,
            "chainOutGain" => Parametre::SortieChaine,
            "send" => self.aux_id.map_or(inconnu, Parametre::Envoi),
            "plugin" => self.plugin_key.zip(self.param_id.as_deref()).map_or(inconnu, |(k, p)| Parametre::Plugin(k, p)),
            "videoEffect" => self.effect_id.zip(self.key.as_deref()).map_or(inconnu, |(e, k)| Parametre::EffetImage(e, k)),
            _ => inconnu,
        }
    }
}

objet! {
    pub struct Courbe {
        param: Cible = "param" requis;
        points: Liste<Point> = "points" toujours(Liste::VIDE);
    }
}

objet! {
    /// `t` en secondes depuis le début de l'objet.
    pub struct Point {
        t: f64 = "t" requis;
        v: f32 = "v" requis;
        c: f32 = "c" toujours(0.0);
    }
}

impl Courbe {
    /// La même sur une matière jouée à l'envers : la courbure d'un point est celle du segment qu'il ouvre, elle recule donc d'un point et
    /// change de signe.
    pub fn retourner(&mut self, duree: f64) {
        self.points.sort_by(|a, b| a.t.total_cmp(&b.t));
        self.points.reverse();
        for i in 0..self.points.len() {
            let c = self.points.get(i + 1).map_or(0.0, |avant| -avant.c);
            let p = &mut self.points[i];
            (p.t, p.c) = (duree - p.t, c);
        }
    }
}

mots! {
    pub enum Forme { Lineaire = "linear", Convexe = "convex", Concave = "concave", S = "sCurve", SInverse = "sCurveInverse" }
}

objet! {
    pub struct Fondu {
        shape: Forme = "shape" requis;
        amount: f64 = "amount" toujours(1.0);
    }
}

/// La forme d'un fondu. Écrite autrefois comme un simple mot (`"convex"`), alors à pleine courbure.
#[derive(Clone, Debug)]
pub struct FormeFondu(pub Fondu);

/// Toutes les droites se valent, quelle que soit leur courbure : aucune n'est écrite.
impl PartialEq for FormeFondu {
    fn eq(&self, autre: &Self) -> bool {
        (self.est_droite() && autre.est_droite()) || self.0 == autre.0
    }
}

impl FormeFondu {
    pub fn droite() -> Self {
        Self(Fondu { shape: Forme::Lineaire, amount: 0.0, reste: Default::default() })
    }

    pub fn est_droite(&self) -> bool {
        (self.0.shape == Forme::Lineaire || self.0.amount <= 0.0) && self.0.reste.is_empty()
    }
}

impl Json for FormeFondu {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let mut f = if c.est_une_chaine() {
            Fondu { shape: Forme::lire(c)?, amount: 1.0, reste: Default::default() }
        } else {
            Fondu::lire(c)?
        };
        f.amount = f.amount.clamp(0.0, 1.0);
        Some(Self(f))
    }
    fn ecrire(&self, texte: &mut String) {
        self.0.ecrire(texte);
    }
}

objet! {
    /// `time` : depuis le début de l'objet, ou absolu dans une rangée de marqueurs.
    pub struct Marqueur {
        id: Option<Id> = "id" sauf(None);
        time: f64 = "time" requis;
        duration: f64 = "duration" sauf(0.0);
        name: String = "name" sauf(String::new());
        color_index: Option<i64> = "colorIndex" sauf(None);
    }
}

impl Marqueur {
    pub fn est_region(&self) -> bool {
        self.duration > 1e-9
    }
}

objet! {
    pub struct Rangee {
        id: Option<Id> = "id" sauf(None);
        name: String = "name" toujours(String::new());
        color_index: i64 = "colorIndex" toujours(0);
        is_visible: bool = "isVisible" toujours(true);
        markers: Liste<Marqueur> = "markers" toujours(Liste::VIDE);
    }
}

objet! {
    /// `start_time` est absolu, dans un groupe aussi ; `lane` est une ligne de base du cadre qui le porte.
    pub struct Commentaire {
        id: Option<Id> = "id" sauf(None);
        start_time: f64 = "startTime" requis;
        duration: f64 = "duration" requis;
        lane: i64 = "lane" toujours(0);
        text: String = "text" toujours(String::new());
        color_index: Option<i64> = "colorIndex" sauf(None);
        /// Avant le format 43 : le groupe qui le porte, et `start_time` relatif à lui.
        parent_id: Option<Id> = "parentID" ancien(None);
    }
}
