//! Annuler et refaire (M-EDI-26 à 28). Un pas est le document d'avant : il ne coûte que ce que le geste a changé, le reste est partagé.

use crate::arbre::un_groupe_ouvert_par_ligne;
use objekat_modele::json::Liste;
use objekat_modele::{Document, Genre, Objet};
use std::collections::VecDeque;
use std::mem::take;
use std::sync::Arc;

pub const PAS: usize = 50;

/// Le passage que la lecture répète (M-AUD-06) : ⌘Z ne la rend que si un geste sur le temps l'a déplacée.
pub type Boucle = Option<(f64, f64)>;
/// Elle, et si la lecture la suit.
pub type Suivie = (Boucle, bool);

#[derive(Clone)]
struct Pas {
    doc: Document,
    /// Celle d'avant le geste, s'il l'a déplacée.
    boucle: Option<Suivie>,
}

#[derive(Default)]
pub struct Historique {
    faits: VecDeque<Pas>,
    refaits: Vec<Pas>,
    /// Le geste en cours, tant que la même main continue.
    geste: Option<Geste>,
    /// Plusieurs commandes pour un seul pas (`batch`).
    lot: Option<Lot>,
    /// Les pas posés depuis [`Self::commencer`], et ce qu'ils ont empêché de refaire.
    poses: usize,
    ecartes: Vec<Pas>,
}

struct Geste {
    cle: String,
    depart: Document,
    /// Son pas est posé : il a changé quelque chose.
    pose: bool,
    /// Ce qui pouvait être refait avant lui, rendu s'il revient à son départ.
    refaits: Vec<Pas>,
}

struct Lot {
    depart: Document,
    refaits: Vec<Pas>,
    pose: bool,
}

impl Historique {
    pub fn peut_annuler(&self) -> bool {
        !self.faits.is_empty()
    }

    pub fn peut_refaire(&self) -> bool {
        !self.refaits.is_empty()
    }

    pub fn profondeur(&self) -> usize {
        self.faits.len()
    }

    fn poser(&mut self, depart: &Document) {
        if let Some(lot) = &mut self.lot
            && std::mem::replace(&mut lot.pose, true)
        {
            return;
        }
        if self.faits.len() == PAS {
            self.faits.pop_front();
        }
        self.faits.push_back(Pas { doc: depart.clone(), boucle: None });
        self.poses += 1;
        self.ecartes.append(&mut self.refaits);
    }

    fn retirer(&mut self) {
        self.faits.pop_back();
        self.poses = self.poses.saturating_sub(1);
    }

    /// Ce qui suit pourra être repris en entier par [`Self::reprendre`].
    pub fn commencer(&mut self) {
        self.poses = 0;
        self.ecartes.clear();
    }

    /// Comme si rien ne s'était passé depuis [`Self::commencer`], où le document était `avant`.
    pub fn reprendre(&mut self, doc: &mut Document, boucle: &mut Suivie, avant: Document) {
        self.geste = None;
        for _ in 0..take(&mut self.poses) {
            if let Some(b) = self.faits.pop_back().and_then(|p| p.boucle) {
                *boucle = b;
            }
        }
        self.refaits.append(&mut self.ecartes);
        *doc = restaurer(doc, avant);
    }

    /// Un geste fini. Rend faux, et ne pose aucun pas, s'il ne change rien.
    pub fn faire(&mut self, doc: &mut Document, mut nouveau: Document) -> bool {
        self.geste = None;
        un_groupe_ouvert_par_ligne(&mut nouveau, doc);
        if meme(doc, &nouveau) {
            *doc = nouveau; // le dernier réglage touché a pu changer
            return false;
        }
        self.poser(doc);
        *doc = nouveau;
        true
    }

    /// Un geste sur le temps, qui a pu déplacer aussi la boucle : il compte même s'il n'a déplacé qu'elle.
    pub fn faire_avec_la_boucle(&mut self, doc: &mut Document, nouveau: Document, boucle: &mut Suivie, neuve: Suivie) -> bool {
        let seule = meme(doc, &nouveau) && *boucle != neuve;
        if seule {
            self.poser(doc);
        }
        let change = self.faire(doc, nouveau) || seule;
        self.retenir_la_boucle(std::mem::replace(boucle, neuve), neuve);
        change
    }

    /// Le dernier pas a déplacé la boucle ; plusieurs valeurs d'un même geste ne retiennent que la première.
    pub fn retenir_la_boucle(&mut self, avant: Suivie, apres: Suivie) {
        let pose = self.geste.as_ref().is_none_or(|g| g.pose);
        if let Some(pas) = self.faits.back_mut().filter(|p| pose && avant != apres && p.boucle.is_none()) {
            pas.boucle = Some(avant);
        }
    }

    /// La valeur suivante d'un geste qui continue. `f` part toujours du document de son début : rien ne s'accumule, et il n'a qu'un pas.
    pub fn suivre<E>(
        &mut self,
        cle: &str,
        doc: &mut Document,
        f: impl FnOnce(&Document) -> Result<Document, E>,
    ) -> Result<bool, E> {
        if self.geste.as_ref().is_none_or(|g| g.cle != cle) {
            self.geste = Some(Geste { cle: cle.into(), depart: doc.clone(), pose: false, refaits: vec![] });
        }
        let mut geste = self.geste.take().expect("posé juste au-dessus");
        let mut nouveau = f(&geste.depart)?;
        un_groupe_ouvert_par_ligne(&mut nouveau, &geste.depart);
        let revenu = meme(&geste.depart, &nouveau);
        if !revenu && !geste.pose {
            geste.refaits = self.refaits.clone();
            self.poser(&geste.depart);
        } else if revenu && geste.pose && self.lot.is_none() {
            self.retirer();
            self.refaits = take(&mut geste.refaits);
        }
        geste.pose = !revenu;
        self.geste = Some(geste);
        let change = !meme(doc, &nouveau);
        *doc = nouveau;
        Ok(change)
    }

    /// Un réglage hors de l'annulation a touché le document : le geste en cours ne peut plus repartir de son début.
    pub fn finir(&mut self) {
        self.geste = None;
    }

    /// Ce qui suit, jusqu'à [`Self::fermer`], ne fait qu'un pas.
    pub fn ouvrir(&mut self, doc: &Document) {
        self.geste = None;
        self.lot = Some(Lot { depart: doc.clone(), refaits: self.refaits.clone(), pose: false });
    }

    pub fn fermer(&mut self, doc: &Document) {
        self.geste = None;
        if let Some(lot) = self.lot.take().filter(|l| l.pose && meme(&l.depart, doc)) {
            self.retirer();
            self.refaits = lot.refaits;
        }
    }

    pub fn annuler(&mut self, doc: &mut Document, boucle: &mut Suivie) -> bool {
        let pas = self.faits.pop_back();
        self.aller(doc, boucle, pas, |h, p| h.refaits.push(p))
    }

    pub fn refaire(&mut self, doc: &mut Document, boucle: &mut Suivie) -> bool {
        let pas = self.refaits.pop();
        self.aller(doc, boucle, pas, |h, p| h.faits.push_back(p))
    }

    fn aller(&mut self, doc: &mut Document, boucle: &mut Suivie, pas: Option<Pas>, ranger: impl FnOnce(&mut Self, Pas)) -> bool {
        self.geste = None;
        let Some(pas) = pas else { return false };
        let la = restaurer(doc, pas.doc);
        let boucle = pas.boucle.map(|b| std::mem::replace(boucle, b));
        ranger(self, Pas { doc: std::mem::replace(doc, la), boucle });
        if let Some(lot) = &mut self.lot {
            (lot.depart, lot.pose) = (doc.clone(), false);
        }
        true
    }
}

/// Les deux documents disent le même projet, à ce qui ne s'annule pas près. Ce qui est partagé n'est pas lu.
pub fn meme(a: &Document, b: &Document) -> bool {
    memes_objets(&a.items, &b.items)
        && a.stems == b.stems
        && a.marker_lanes == b.marker_lanes
        && a.comments == b.comments
        && a.object_definitions == b.object_definitions
        && a.fx_links == b.fx_links
        && a.input_chains == b.input_chains
        && a.extensions == b.extensions
        && a.carte() == b.carte()
}

/// À ceci près : le dernier réglage touché, qui n'est pas un geste.
fn memes_objets(a: &Liste<Arc<Objet>>, b: &Liste<Arc<Objet>>) -> bool {
    fn memes(a: &Arc<Objet>, b: &Arc<Objet>) -> bool {
        if a == b {
            return true;
        }
        if a.id != b.id || (!a.est_groupe() && a.automation_touch == b.automation_touch) {
            return false;
        }
        let mut sans = Objet { automation_touch: b.automation_touch.clone(), ..(**a).clone() };
        if let (Genre::Groupe(g), Genre::Groupe(h)) = (&mut sans.kind, &b.kind) {
            if !memes_objets(&g.children, &h.children) {
                return false;
            }
            g.children = h.children.clone();
        }
        sans == **b
    }
    a.len() == b.len() && a.bruts().eq(b.bruts()) && a.iter().zip(b.iter()).all(|(a, b)| memes(a, b))
}

/// Les clés que [`restaurer`] ramène ; les autres sont des réglages, qui restent ce qu'ils sont (M-EDI-27).
const ANNULABLES: [&str; 12] = [
    "items",
    "stems",
    "markerLanes",
    "comments",
    "objectDefinitions",
    "fxLinks",
    "inputChains",
    "extensions",
    "tempo",
    "timeSigNumerator",
    "timeSigDenominator",
    "tempoMap",
];

fn restaurer(ici: &Document, pas: Document) -> Document {
    let mut doc = ici.clone();
    doc.reste.reprendre(&pas.reste, &ANNULABLES);
    Document {
        items: pas.items,
        stems: pas.stems,
        marker_lanes: pas.marker_lanes,
        comments: pas.comments,
        object_definitions: pas.object_definitions,
        fx_links: pas.fx_links,
        input_chains: pas.input_chains,
        extensions: pas.extensions,
        tempo: pas.tempo,
        time_sig_numerator: pas.time_sig_numerator,
        time_sig_denominator: pas.time_sig_denominator,
        tempo_map: pas.tempo_map,
        ..doc
    }
}
