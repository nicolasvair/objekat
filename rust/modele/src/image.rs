//! Effets image : lus et gardés. Seul ce dont le document a besoin est nommé ; les réglages arrivent au lot 10.

use crate::json::Liste;
use crate::{Id, objet};

objet! {
    pub struct EffetImage {
        id: Option<Id> = "id" sauf(None);
        kind: String = "kind" requis;
        is_enabled: bool = "isEnabled" toujours(true);
        rack: Option<Box<RackImage>> = "rack" sauf(None);
        lut: Option<Box<Lut>> = "lut" sauf(None);
    }
}

objet! {
    pub struct RackImage {
        voices: Vec<Liste<EffetImage>> = "voices" requis;
    }
}

objet! {
    pub struct Lut {
        path: Option<String> = "path" sauf(None);
    }
}

impl EffetImage {
    /// Les clés gardées sans être nommées ici ; le test de couverture les compare au source Swift.
    pub const GARDEES: &'static [&'static str] = &["values", "curves", "moshReset", "proportions", "hydra"];

    /// Les effets eux-mêmes, sans les blocs parallèles qui les portent.
    pub fn feuilles<'a>(chaine: &'a [EffetImage], f: &mut impl FnMut(&'a EffetImage)) {
        for e in chaine {
            match &e.rack {
                Some(rack) => rack.voices.iter().for_each(|v| Self::feuilles(v, f)),
                None => f(e),
            }
        }
    }

    pub fn changer_tables(chaine: &mut [EffetImage], f: &dyn Fn(&str) -> String) {
        for e in chaine {
            if let Some(rack) = &mut e.rack {
                rack.voices.iter_mut().for_each(|v| Self::changer_tables(v, f));
            }
            if let Some(chemin) = e.lut.as_mut().and_then(|l| l.path.as_mut()) {
                *chemin = f(chemin);
            }
        }
    }
}
