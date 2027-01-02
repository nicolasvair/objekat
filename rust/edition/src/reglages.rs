//! Les réglages d'un objet : nom, fondus, gain, panoramique, muet, couleur, canaux, sens, place dans la source.

use crate::Refus;
use crate::arbre::{chaque, modifier};
use objekat_modele::courbes::{Cible, FormeFondu, Parametre};
use objekat_modele::document::Stem;
use objekat_modele::montre::Mots;
use objekat_modele::objet::{Canaux, Couleur, Plugin};
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::HashSet;

pub const GAIN: std::ops::RangeInclusive<f32> = -96.0..=40.0;
/// Combien de réglages un objet se rappelle avoir vu toucher.
const MEMOIRE: usize = 8;

/// Le dernier réglage touché passe en tête : c'est lui que la bande d'automation propose. Ce n'est pas un pas d'annulation.
pub(crate) fn toucher(o: &mut Objet, p: Parametre) {
    if o.automation_touch.first().is_some_and(|c| c.parametre() == p) {
        return;
    }
    o.automation_touch.garder(|c| c.parametre() != p);
    o.automation_touch.en_tete(Cible::nouvelle(p));
    o.automation_touch.truncate(MEMOIRE);
}

/// La même chose d'un réglage de plugin. Un stem n'a pas de courbes.
pub fn toucher_un_plugin(doc: &mut Document, hote: Id, plugin: Id, reglage: &str) {
    let p = Parametre::Plugin(plugin, reglage);
    if doc.trouver(hote).is_some_and(|o| o.automation_touch.first().is_none_or(|c| c.parametre() != p)) {
        *doc = chaque(doc, &[hote], |o| toucher(o, p));
    }
}

// Gain, panoramique, muet, couleur

/// Un gain se garde au dixième de dB.
pub fn gain_garde(db: f32) -> f32 {
    ((db * 10.0).round() / 10.0).clamp(*GAIN.start(), *GAIN.end())
}

/// `relatif` : ajoute `db` au gain de chacun.
pub fn gain(doc: &Document, ids: &[Id], db: f32, relatif: bool) -> Document {
    chaque(doc, ids, |o| {
        o.volume = gain_garde(if relatif { o.volume + db } else { db });
        toucher(o, Parametre::Volume);
    })
}

pub fn panoramique(doc: &Document, ids: &[Id], pan: f32) -> Document {
    chaque(doc, ids, |o| {
        o.pan = pan.clamp(-1.0, 1.0);
        toucher(o, Parametre::Pan);
    })
}

/// Ajoute au panoramique de chacun ; le résultat tombe sur le dixième, ou sur le centième si `fin`.
pub fn deplacer_le_panoramique(doc: &Document, ids: &[Id], de: f32, fin: bool) -> Document {
    let cran = if fin { 100.0 } else { 10.0 };
    chaque(doc, ids, |o| {
        o.pan = (((o.pan + de).clamp(-1.0, 1.0) * cran).round() / cran).clamp(-1.0, 1.0);
        toucher(o, Parametre::Pan);
    })
}

/// Sans `muet` : chacun bascule.
pub fn muet(doc: &Document, ids: &[Id], muet: Option<bool>) -> Document {
    chaque(doc, ids, |o| {
        o.is_muted = muet.unwrap_or(!o.is_muted);
        o.reste.oublier("isMuted");
    })
}

/// La couleur d'un objet : libre, ou un numéro des anciens pastels. Jamais les deux.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Teinte {
    Libre(Couleur),
    Pastel(i64),
}

/// Sans teinte, l'objet reprend la couleur de son stem. Toutes les instances d'un consolidé suivent.
pub fn couleur(doc: &Document, ids: &[Id], teinte: Option<Teinte>) -> Document {
    chaque(doc, &avec_leurs_copies(doc, ids), |o| {
        (o.color_hex, o.color_index) = match teinte {
            Some(Teinte::Libre(c)) => (Some(c), None),
            Some(Teinte::Pastel(n)) => (None, Some(n)),
            None => (None, None),
        };
        ["colorHex", "colorIndex"].iter().for_each(|cle| o.reste.oublier(cle));
    })
}

/// Ces objets, et toutes les instances des consolidés qu'ils posent.
fn avec_leurs_copies(doc: &Document, ids: &[Id]) -> Vec<Id> {
    let pris: HashSet<Id> = ids.iter().copied().collect();
    let mut definitions = HashSet::new();
    doc.parcourir(&mut |o| {
        if let (true, Some(d)) = (pris.contains(&o.id), o.definition_id) {
            definitions.insert(d);
        }
    });
    if definitions.is_empty() {
        return ids.to_vec();
    }
    let mut out = vec![];
    doc.parcourir(&mut |o| {
        if pris.contains(&o.id) || o.definition_id.is_some_and(|d| definitions.contains(&d)) {
            out.push(o.id);
        }
    });
    out
}

// Fondus

/// Le fondu réglé gagne ; l'autre garde ce qui tient encore.
pub fn fondre_l_entree(o: &mut Objet, duree: f64) {
    o.fade_in = duree.min(o.duration).max(0.0);
    o.fade_out = o.fade_out.min(o.duration - o.fade_in).max(0.0);
    ["fadeIn", "fadeOut"].iter().for_each(|cle| o.reste.oublier(cle));
}

pub fn fondre_la_sortie(o: &mut Objet, duree: f64) {
    o.fade_out = duree.min(o.duration).max(0.0);
    o.fade_in = o.fade_in.min(o.duration - o.fade_out).max(0.0);
    ["fadeIn", "fadeOut"].iter().for_each(|cle| o.reste.oublier(cle));
}

/// L'entrée d'abord : le résultat ne dépend pas de l'ordre où on les donne.
pub fn fondus(doc: &Document, id: Id, entree: Option<f64>, sortie: Option<f64>) -> Result<Document, Refus> {
    un(doc, id, |o| {
        entree.into_iter().for_each(|d| fondre_l_entree(o, d));
        sortie.into_iter().for_each(|d| fondre_la_sortie(o, d));
    })
}

pub fn formes(doc: &Document, id: Id, entree: Option<FormeFondu>, sortie: Option<FormeFondu>) -> Result<Document, Refus> {
    un(doc, id, |o| {
        if let Some(f) = entree {
            o.fade_in_curve = f;
            o.reste.oublier("fadeInCurve");
        }
        if let Some(f) = sortie {
            o.fade_out_curve = f;
            o.reste.oublier("fadeOutCurve");
        }
    })
}

// Ce qu'un clip lit

pub fn canaux(doc: &Document, id: Id, canaux: Canaux) -> Result<Document, Refus> {
    un(doc, id, |o| {
        if !o.est_image() {
            o.channel_mode = canaux;
            o.reste.oublier("channelMode");
        }
    })
}

/// Fait glisser le contenu sous la fenêtre, sans sortir du fichier.
pub fn caler(doc: &Document, id: Id, decalage: f64) -> Result<Document, Refus> {
    un(doc, id, |o| {
        let Some((de, a)) = o.lecture().map(|l| l.course()) else { return };
        if let Genre::Clip(c) = &mut o.kind {
            c.source_offset = decalage.max(de).min(a);
            c.reste.oublier("sourceOffset");
        }
    })
}

/// Joue un clip à l'envers, ou le remet à l'endroit. Ses courbes et ses marqueurs tournent avec la matière ; sous une boucle, chaque tour
/// s'inverse sur place et ils ne bougent pas.
pub fn inverser(doc: &Document, id: Id, inverse: bool) -> Result<Document, Refus> {
    let clip = doc.trouver(id).filter(|o| o.clip().is_some()).ok_or(Refus::ClipInconnu(id))?;
    if inverse && clip.ara_source.is_some() {
        return Err(Refus::AraInverse);
    }
    un(doc, id, |o| {
        let sur_place = o.lecture().and_then(|l| l.inverser_sur_place());
        let Genre::Clip(c) = &mut o.kind else { return };
        if c.is_reversed == inverse {
            return;
        }
        c.is_reversed = inverse;
        c.reste.oublier("isReversed");
        if let Some(l) = sur_place {
            c.source_offset = l.decalage;
            (o.loop_range_start, o.loop_range_end) = l.boucle.unzip();
            return;
        }
        if let (Some(a), Some(b)) = (o.loop_range_start, o.loop_range_end) {
            (o.loop_range_start, o.loop_range_end) = (Some(o.duration - b), Some(o.duration - a));
        }
        o.automation.iter_mut().for_each(|c| c.retourner(o.duration));
        o.markers.iter_mut().for_each(|m| m.time = o.duration - m.time - m.duration);
    })
}

// Noms

/// Un nom vide rend à l'objet son nom par défaut. Les instances d'un consolidé, sa définition et les FX links faits de lui suivent.
pub fn renommer(doc: &Document, id: Id, nom: &str, mots: &Mots) -> Result<Document, Refus> {
    let definition = doc.trouver(id).ok_or(Refus::ObjetInconnu(id))?.definition_id;
    let cibles = avec_leurs_copies(doc, &[id]);
    let nom = Some(nom.to_owned()).filter(|n| !n.is_empty());
    let mut doc = chaque(doc, &cibles, |o| {
        o.label = nom.clone();
        o.reste.oublier("label");
    });
    if let (Some(d), Some(nom)) = (definition, nom)
        && let Some(d) = doc.object_definitions.iter_mut().find(|c| c.id == d)
    {
        d.name = nom;
    }
    let montre = doc.trouver(id).map(|o| mots.nom_montre(o, doc.record_inputs.as_ref())).unwrap_or_default();
    let renommes: Vec<(Id, String)> = cibles.iter().map(|id| (*id, montre.clone())).collect();
    suivre_les_noms(&mut doc, &renommes);
    Ok(doc)
}

/// « nom 1 », « nom 2 »… dans l'ordre où ils jouent. Rend les objets dans cet ordre ; un nom vide ne change rien.
pub fn renommer_tous(doc: &Document, ids: &[Id], nom: &str, mots: &Mots) -> Result<(Document, Vec<Id>), Refus> {
    let objets: Result<Vec<&Objet>, Refus> = ids.iter().map(|id| doc.trouver(*id).ok_or(Refus::ObjetInconnu(*id))).collect();
    let (mut objets, nom) = (objets?, nom.trim());
    if nom.is_empty() {
        return Ok((doc.clone(), vec![]));
    }
    objets.sort_by(|a, b| a.start_time.total_cmp(&b.start_time).then(a.lane.cmp(&b.lane)));
    let ordre: Vec<Id> = objets.iter().map(|o| o.id).collect();
    let mut doc = doc.clone();
    for (i, id) in ordre.iter().enumerate() {
        doc = renommer(&doc, *id, &format!("{nom} {}", i + 1), mots)?;
    }
    Ok((doc, ordre))
}

/// Les FX links nés de ce qui change de nom, et que personne n'a nommés, prennent le nouveau ; un numéro les distingue des autres.
pub(crate) fn suivre_les_noms(doc: &mut Document, renommes: &[(Id, String)]) {
    let neuf = |l: &objekat_modele::objet::Lien| {
        let source = l.name_source_id.filter(|_| !l.user_named)?;
        renommes.iter().find(|(id, nom)| *id == source && !nom.trim().is_empty()).map(|(_, nom)| nom.trim())
    };
    if !doc.fx_links.iter().any(|l| neuf(l).is_some()) {
        return;
    }
    let utiles = liens_du_projet(doc);
    let mut pris: HashSet<String> =
        doc.fx_links.iter().filter(|l| utiles.contains(&l.id) && neuf(l).is_none()).map(|l| l.name.clone()).collect();
    for l in doc.fx_links.iter_mut() {
        let Some(nom) = neuf(l) else { continue };
        let nom = nom_libre(nom, &pris);
        if utiles.contains(&l.id) {
            pris.insert(nom.clone());
        }
        l.name = nom;
    }
}

/// Les FX links que quelque chose porte encore.
pub fn liens_du_projet(doc: &Document) -> HashSet<Id> {
    liens_utiles(doc.items.iter().map(|o| &**o), &doc.stems)
}

pub(crate) fn liens_utiles<'o>(objets: impl Iterator<Item = &'o Objet>, stems: &[Stem]) -> HashSet<Id> {
    let mut utiles = HashSet::new();
    let mut voir = |p: &Plugin| utiles.extend(p.fx_block.as_ref().map(|b| b.link_id));
    objets.for_each(|o| {
        o.parcourir(&mut |o| {
            let chaines =
                [&o.plugins, &o.instruments_clip, &o.instruments_groupe].into_iter().chain(o.sends.iter().map(|s| &s.plugins));
            chaines.for_each(|c| Plugin::parcourir(c, &mut |p| voir(p)));
        });
    });
    stems.iter().for_each(|s| Plugin::parcourir(&s.plugins, &mut |p| voir(p)));
    utiles
}

/// `nom`, ou `nom 2`, `nom 3`… s'il est pris.
pub fn nom_libre(nom: &str, pris: &HashSet<String>) -> String {
    let suivants = (2..).map(|n| format!("{nom} {n}"));
    std::iter::once(nom.to_owned()).chain(suivants).find(|n| !pris.contains(n)).unwrap_or_default()
}

fn un(doc: &Document, id: Id, f: impl FnOnce(&mut Objet)) -> Result<Document, Refus> {
    let mut doc = doc.clone();
    modifier(&mut doc, id, f).ok_or(Refus::ObjetInconnu(id))?;
    Ok(doc)
}
