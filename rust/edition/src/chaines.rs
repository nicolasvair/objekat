//! Les gestes sur une chaîne : retirer, déplacer, copier, allumer, mettre en parallèle. Les bacs attachés se changent par leur
//! définition : voir [`definition`].

use crate::Ids;
use crate::copie::se_lie;
use crate::envois::CAPACITE;
use crate::etages::{Chaine, Hote, Serie, chaine, dans, existe, inserer, sur_la_chaine};
use objekat_modele::anciens::{Gain, un_choix_par_cable};
use objekat_modele::branches;
use objekat_modele::json::Liste;
use objekat_modele::objet::{Plugin, Rack};
use objekat_modele::{Document, Id, Objet};
use std::collections::HashSet;

/// Les plugins d'une chaîne, dans l'ordre où on les lit.
pub fn feuilles(c: &[Plugin]) -> Vec<&Plugin> {
    let mut out = vec![];
    Plugin::parcourir(c, &mut |p| out.extend((!p.est_contenant()).then_some(p)));
    out
}

/// La série qui tient `id`, et son rang compté comme à l'écran.
pub fn situer(c: &[Plugin], id: Id) -> Option<(Serie, usize)> {
    fn chez(c: &[Plugin], ici: Serie, id: Id) -> Option<(Serie, usize)> {
        c.iter().enumerate().find_map(|(i, p)| {
            if p.id == id {
                return Some((ici, c[..i].iter().filter(|p| !p.est_un_repere()).count()));
            }
            p.series().iter().enumerate().find_map(|(n, s)| chez(s, serie_de(p, n), id))
        })
    }
    chez(c, Serie::Racine, id)
}

pub(crate) fn serie_de(p: &Plugin, n: usize) -> Serie {
    if p.rack.is_some() { Serie::Voie(p.id, n) } else { Serie::Bac(p.id) }
}

pub fn serie(c: &[Plugin], s: Serie) -> Option<&[Plugin]> {
    let (id, n) = match s {
        Serie::Racine => return Some(c),
        Serie::Voie(id, n) => (id, n),
        Serie::Bac(id) => (id, 0),
    };
    entree(c, id).filter(|_| existe(c, s)).map(|p| &p.series()[n][..])
}

/// Une entrée, de quelque sorte qu'elle soit.
pub fn entree(c: &[Plugin], id: Id) -> Option<&Plugin> {
    c.iter().find_map(|p| if p.id == id { Some(p) } else { p.series().iter().find_map(|s| entree(s, id)) })
}

fn sur_l_entree(c: &mut Chaine, id: Id, f: &mut dyn FnMut(&mut Plugin)) -> bool {
    c.iter_mut().any(|p| {
        if p.id == id {
            f(p);
            return true;
        }
        p.series_mut().iter_mut().any(|s| sur_l_entree(s, id, f))
    })
}

pub(crate) fn sur_la_serie(c: &mut Chaine, s: Serie, f: &mut dyn FnMut(&mut Chaine)) {
    match s {
        Serie::Racine => f(c),
        Serie::Voie(id, n) => _ = dans(c, &|p| p.id == id && p.rack.is_some(), n, f),
        Serie::Bac(id) => _ = dans(c, &|p| p.id == id && p.fx_block.is_some(), 0, f),
    }
}

/// Le bac qui tient `id`, à n'importe quelle profondeur.
pub fn bac_de(c: &[Plugin], id: Id) -> Option<&Plugin> {
    c.iter().find_map(|p| match &p.fx_block {
        Some(b) => entree(&b.plugins, id).map(|_| p),
        None => p.series().iter().find_map(|s| bac_de(s, id)),
    })
}

/// Le bac de ce nom.
pub fn bac(c: &[Plugin], id: Id) -> Option<&Plugin> {
    entree(c, id).filter(|p| p.fx_block.is_some())
}

/// D'une entrée d'un bac attaché : le FX link, et ce dont elle est l'instance.
pub fn definition(c: &[Plugin], id: Id) -> Option<(Id, Id)> {
    let b = bac_de(c, id)?.fx_block.as_ref().filter(|b| !b.is_detached)?;
    Some((b.link_id, entree(&b.plugins, id)?.link_group_id?))
}

/// D'une série d'un bac attaché : le FX link, et la même série dans sa définition.
pub fn serie_de_la_definition(c: &[Plugin], s: Serie) -> Option<(Id, Serie)> {
    match s {
        Serie::Racine => None,
        Serie::Voie(id, n) => definition(c, id).map(|(l, d)| (l, Serie::Voie(d, n))),
        Serie::Bac(id) => bac(c, id)?.fx_block.as_ref().filter(|b| !b.is_detached).map(|b| (b.link_id, Serie::Racine)),
    }
}

// Changer une chaîne

/// Change une chaîne, puis la remet en ordre : un choix de canal par câble, les branches des instruments en tête, et pour un envoi des
/// plugins seuls, jamais liés.
pub fn changer(doc: &Document, h: Hote, ids: Ids, mut f: impl FnMut(&mut Chaine, Ids)) -> Document {
    let mut doc = doc.clone();
    sur_la_chaine(&mut doc, h, |c| f(c, &mut *ids));
    ranger(&mut doc, h, ids);
    doc
}

fn ranger(doc: &mut Document, h: Hote, ids: Ids) {
    if h.envoi.is_some() {
        return sur_la_chaine(doc, h, |c| {
            c.garder(|p| !p.est_contenant());
            c.iter_mut().for_each(|p| (p.link_group_id, p.detached_link_group_id) = (None, None));
        });
    }
    sur_la_chaine(doc, h, un_choix_par_cable);
    crate::arbre::modifier(doc, h.id, |o| branches::ranger(o, ids));
}

pub fn retirer(c: &mut Chaine, noms: &HashSet<Id>) {
    c.garder(|p| (p.est_contenant() && p.channel_pick.is_none()) || !noms.contains(&p.id));
    c.iter_mut().flat_map(|p| p.series_mut()).for_each(|s| retirer(s, noms));
}

fn a_la_taille<T: Clone>(l: &mut Option<Vec<T>>, n: usize, rien: T) -> &mut Vec<T> {
    let l = l.get_or_insert_default();
    l.resize(n, rien);
    l
}

/// Un bloc à une seule voie redevient une suite (M-PLG-03) ; une voie vide reste.
pub fn simplifier(c: &mut Chaine, ids: Ids) {
    let mut out = vec![];
    for mut p in std::mem::take(&mut **c) {
        let Some(r) = &mut p.rack else {
            out.push(p);
            continue;
        };
        let n = r.voices.len();
        a_la_taille(&mut r.wet_db, n, 0.0);
        a_la_taille(&mut r.voice_mutes, n, false);
        r.voices.iter_mut().for_each(|v| simplifier(v, &mut *ids));
        if n < 2 { out.extend(derniere_voie(r, &mut *ids)) } else { out.push(p) }
    }
    **c = out;
}

/// Ce que laisse un bloc réduit à une voie : son contenu, et un étage pour son gain et son mute (M-PLG-13).
fn derniere_voie(r: &mut Rack, ids: Ids) -> Vec<Plugin> {
    let Some(voie) = r.voices.first_mut() else { return vec![] };
    let mut l = std::mem::take(&mut **voie);
    let premier = |l: &Option<Vec<f32>>| l.as_ref().and_then(|l| l.first().copied()).unwrap_or(0.0);
    let v = Gain { db: premier(&r.wet_db), pan: 0.0, muet: r.voice_mutes.iter().flatten().next() == Some(&true) };
    if v.db != 0.0 || v.muet {
        l.push(v.etage(ids(), v.muet, None));
    }
    l
}

pub fn allumer(c: &mut Chaine, noms: &HashSet<Id>, oui: bool) {
    c.iter_mut().filter(|p| noms.contains(&p.id)).for_each(|p| p.is_enabled = oui);
    c.iter_mut().flat_map(|p| p.series_mut()).for_each(|s| allumer(s, noms, oui));
}

pub fn regler_la_voie(c: &mut Chaine, bloc: Id, n: usize, db: Option<f32>, muet: Option<bool>) {
    sur_l_entree(c, bloc, &mut |p| {
        let Some(r) = &mut p.rack else { return };
        let voies = r.voices.len();
        if let Some(db) = db {
            a_la_taille(&mut r.wet_db, voies, 0.0)[n] = db;
        }
        if let Some(m) = muet {
            a_la_taille(&mut r.voice_mutes, voies, false)[n] = m;
        }
    });
}

pub fn retirer_la_voie(c: &mut Chaine, bloc: Id, n: usize, ids: Ids) {
    for i in 0..c.len() {
        let p = &mut c[i];
        if p.id != bloc {
            p.series_mut().iter_mut().for_each(|s| retirer_la_voie(s, bloc, n, &mut *ids));
            continue;
        }
        let Some(r) = p.rack.as_mut().filter(|r| n < r.voices.len()) else { return };
        let voies = r.voices.len();
        a_la_taille(&mut r.wet_db, voies, 0.0).remove(n);
        a_la_taille(&mut r.voice_mutes, voies, false).remove(n);
        r.voices.remove(n);
        if let Some(s) = r.instrument_slots.as_mut().filter(|s| n < s.len()) {
            s.remove(n);
        }
        if r.voices.len() < 2 {
            let reste = derniere_voie(r, ids);
            c.splice(i..=i, reste);
        }
        return;
    }
}

// Mettre en parallèle

fn bloc(voies: Vec<Liste<Plugin>>, ids: Ids) -> Plugin {
    let n = voies.len();
    let rack =
        Rack { voices: voies, wet_db: Some(vec![0.0; n]), voice_mutes: None, instrument_slots: None, reste: Default::default() };
    Plugin { rack: Some(Box::new(rack)), ..Plugin::nouveau(ids(), "//", "", "", "") }
}

/// D'où part une branche : un « + » à ce rang, ou une carte.
#[derive(Clone, Copy, Debug)]
pub enum Depart {
    Plus(usize),
    Carte(Id),
}

/// Les entrées qu'une branche neuve prend dans cette série : celle qu'on vise et, si elle est choisie, ses voisines choisies. Ni un envoi
/// ni les branches des instruments ne se franchissent.
pub fn course(s: &[Plugin], de: Depart, choisis: &HashSet<Id>) -> Option<Vec<Id>> {
    let l: Vec<&Plugin> = s.iter().filter(|p| p.channel_pick.is_none()).collect();
    let barre = |i: usize| l[i].send_marker.is_some() || l[i].est_le_bloc_des_instruments();
    let pris = |i: usize| {
        let dedans = if l[i].est_contenant() { feuilles(std::slice::from_ref(l[i])) } else { vec![] };
        choisis.contains(&l[i].id) || (!dedans.is_empty() && dedans.iter().all(|p| choisis.contains(&p.id)))
    };
    let suit = |i: &usize| !barre(*i) && pris(*i);
    let (i, haut, bas) = match de {
        Depart::Plus(rang) => {
            let vus: Vec<usize> = (0..l.len()).filter(|i| !barre(*i)).collect();
            let Some(dernier) = vus.last() else { return Some(vec![]) };
            vus.get(rang).map_or((*dernier, true, false), |i| (*i, false, true))
        }
        Depart::Carte(id) => ((0..l.len()).find(|i| l[*i].id == id && !barre(*i))?, true, true),
    };
    let (mut a, mut b) = (i, i);
    if pris(i) {
        if haut {
            a -= (0..i).rev().take_while(suit).count();
        }
        if bas {
            b += (i + 1..l.len()).take_while(suit).count();
        }
    }
    Some(l[a..=b].iter().map(|p| p.id).collect())
}

/// Met cette course en parallèle avec une branche vide. Rien : un bloc de deux branches vides, à ce rang ; un bloc : une branche de plus.
pub fn brancher(c: &mut Chaine, s: Serie, rang: usize, course: &[Id], ids: Ids) {
    let Some(tete) = course.first() else {
        let vide = bloc(vec![Liste::VIDE, Liste::VIDE], ids);
        return sur_la_serie(c, s, &mut |c| inserer(c, Some(rang), vide.clone()));
    };
    if let (1, Some(p)) = (course.len(), entree(c, *tete))
        && p.rack.is_some()
    {
        sur_l_entree(c, *tete, &mut |p| {
            let Some(r) = &mut p.rack else { return };
            r.voices.push(Liste::VIDE);
            a_la_taille(&mut r.wet_db, r.voices.len(), 0.0);
        });
        return;
    }
    sur_la_serie(c, s, &mut |c| {
        let la = |id: &Id| c.iter().position(|p| p.id == *id);
        let (Some(a), Some(b)) = (la(tete), course.last().and_then(la)) else { return };
        let voie: Vec<Plugin> = c.drain(a..=b).collect();
        c.insert(a, bloc(vec![voie.into(), Liste::VIDE], &mut *ids));
    });
}

// Porter et copier

/// Une copie indépendante : elle ne suit plus personne, et prend sa couleur.
pub fn copie(p: &Plugin, ids: Ids) -> Plugin {
    let id = ids();
    let color_index = Some(id.0[0] as i64 % 16);
    Plugin { id, link_group_id: None, detached_link_group_id: None, color_index, ..p.clone() }
}

/// Où poser : une série, et le rang du premier ; sinon au bout de la chaîne.
pub type Endroit = Option<(Serie, usize)>;

pub fn poser(c: &mut Chaine, ou: Endroit, quoi: Vec<Plugin>) {
    match ou {
        None => c.extend(quoi),
        Some((s, rang)) => sur_la_serie(c, s, &mut |c| {
            for (i, p) in quoi.iter().enumerate() {
                inserer(c, Some(rang + i), p.clone());
            }
        }),
    }
}

/// D'un hôte à l'autre, dans l'ordre de la chaîne de départ. Rend ceux qui sont posés ; un plugin d'un bac attaché ne part pas, il se copie.
pub fn transferer(
    doc: &Document,
    (de, vers): (Hote, Hote),
    noms: &[Id],
    copier: bool,
    ou: Endroit,
    ids: Ids,
) -> Option<(Document, Vec<Id>)> {
    let c = chaine(doc, de)?;
    chaine(doc, vers)?;
    if !copier && de == vers {
        return None;
    }
    let voulus: HashSet<Id> = noms.iter().copied().collect();
    let part = |p: &&Plugin| voulus.contains(&p.id) && (copier || definition(c, p.id).is_none());
    let pris: Vec<&Plugin> = feuilles(c).into_iter().filter(part).collect();
    let partis: HashSet<Id> = pris.iter().map(|p| p.id).collect();
    let portes: Vec<Plugin> =
        pris.into_iter().map(|p| if copier { copie(p, &mut *ids) } else { Plugin { id: ids(), ..p.clone() } }).collect();
    if portes.is_empty() {
        return None;
    }
    let poses = portes.iter().map(|p| p.id).collect();
    let mut neuf = doc.clone();
    if !copier {
        neuf = changer(&neuf, de, &mut *ids, |c, ids| {
            retirer(c, &partis);
            simplifier(c, ids);
        });
    }
    let neuf = changer(&neuf, vers, ids, |c, ids| {
        poser(c, ou, portes.clone());
        if ou.is_some() {
            simplifier(c, ids);
        }
    });
    Some((neuf, poses))
}

/// Change de place une entrée de cette chaîne : la même, rien ne se recharge. Rien si elle y est déjà, ou si l'endroit est à un bac attaché.
pub fn deplacer(doc: &Document, h: Hote, id: Id, (s, rang): (Serie, usize), ids: Ids) -> Option<Document> {
    let c = chaine(doc, h)?;
    let (source, avant) = situer(c, id)?;
    let p = entree(c, id)?;
    // Ni dans un bac attaché, ni dans elle-même.
    if serie_de_la_definition(c, s).is_some() || !existe(c, s) || (s != Serie::Racine && existe(std::slice::from_ref(p), s)) {
        return None;
    }
    let rang = if source == s && avant < rang { rang - 1 } else { rang };
    if source == s && rang == avant {
        return None;
    }
    let p = p.clone();
    Some(changer(doc, h, ids, |c, ids| {
        sur_la_serie(c, source, &mut |c| c.garder(|p| p.id != id));
        sur_la_serie(c, s, &mut |c| inserer(c, Some(rang), p.clone()));
        simplifier(c, ids);
    }))
}

// Lâcher

/// Ce que ferait un lâcher.
#[derive(Clone, Debug, PartialEq)]
pub enum Issue {
    Deplacer,
    Copier,
    DeplacerLeBac,
    CopierLeBac,
    /// Entrer dans ce FX link, ou y mettre une copie.
    Adopter(Id),
    CopierDedans(Id),
    /// En sortir, pour tous ses membres.
    Sortir(Id),
    Refuser(&'static str),
    /// Ce qu'un groupe interdit à un instrument.
    Instrument(&'static str),
}

impl Issue {
    pub fn mot(&self) -> &'static str {
        match self {
            Self::Deplacer => "move",
            Self::Copier => "copy",
            Self::DeplacerLeBac => "move_block",
            Self::CopierLeBac => "copy_block",
            Self::Adopter(_) => "adopt_into_bin",
            Self::CopierDedans(_) => "copy_into_bin",
            Self::Sortir(_) => "extract_from_bin",
            Self::Refuser(_) | Self::Instrument(_) => "refuse",
        }
    }
}

pub const FEUILLES_SEULES: &str = "send_chain_leaves_only";
pub const PLEINE: &str = "chainFull";

pub fn est_un_instrument(doc: &Document, h: Hote, id: Id) -> bool {
    h.envoi.is_none() && doc.trouver(h.id).is_some_and(|o| o.instruments().iter().any(|p| p.id == id))
}

/// Pourquoi cet objet ne prend pas d'instrument. `venu` : celui qu'on y porte, et d'où ; l'arbre est jugé comme il sera.
pub fn refus_d_instrument(doc: &Document, objet: Id, venu: Option<(Id, Id)>) -> Option<&'static str> {
    let mut apres = None;
    if let Some((instrument, de)) = venu {
        let mut d = doc.clone();
        crate::arbre::modifier(&mut d, de, |o| branches::oter(o, instrument));
        apres = Some(d);
    }
    let chemin = crate::arbre::chemin(apres.as_ref().unwrap_or(doc), objet);
    let (o, dessus) = chemin.split_last()?;
    let sous_du_midi = dessus.iter().any(|g| g.est_groupe_midi());
    if o.est_groupe() {
        return match o {
            _ if sous_du_midi => Some("insideInstrumentGroup"),
            _ if o.definition_id.is_some() => Some("consolidatedChild"),
            _ => o.enfants().iter().find_map(|e| e.faute_sous_du_midi()),
        };
    }
    (o.est_midi() && sous_du_midi).then_some("childWithInstrument")
}

/// Ce que ferait `noms`, pris dans `de` et lâchés sur `vers`, à cet endroit s'il est dit. `copie` : ⌥.
pub fn issue(doc: &Document, (de, vers): (Hote, Hote), noms: &[Id], ou: Option<Serie>, copie: bool) -> Issue {
    use Issue::*;
    let meme = de == vers;
    let (Some(cible), Some(tete)) = (chaine(doc, vers), noms.first()) else { return Refuser("unknown target host") };
    let instrument = est_un_instrument(doc, de, *tete);
    if vers.envoi.is_some() && (instrument || !matches!(ou, None | Some(Serie::Racine))) {
        return Refuser(FEUILLES_SEULES);
    }
    let bouger = if copie { Copier } else { Deplacer };
    if instrument {
        if ou.is_some() {
            return Refuser("an instrument only goes to an object's instrument slot");
        }
        if meme {
            return Refuser("source and target are the same object");
        }
        if !doc.trouver(vers.id).is_some_and(|o| o.est_midi() || o.est_groupe()) {
            return Refuser("the target has no instrument slot");
        }
        let venu = (!copie).then_some((*tete, de.id));
        return refus_d_instrument(doc, vers.id, venu).map_or(bouger, Instrument);
    }
    let Some(source) = chaine(doc, de) else { return Refuser("unknown source host") };
    // Le FX link dont la définition prendrait ce qu'on lâche ; et si c'est dans un bac, détaché ou non.
    let lien = ou.and_then(|s| serie_de_la_definition(cible, s)).map(|(l, _)| l);
    let dans_un_bac = lien.is_some() || matches!(ou, Some(Serie::Bac(_)));
    if ou.is_some_and(|s| !existe(cible, s)) {
        return Refuser("unknown block at the drop site");
    }

    if let Some(b) = bac(source, *tete).and_then(|p| p.fx_block.as_ref()) {
        let le_tient = |c: &Chaine| {
            let mut la = false;
            Plugin::parcourir(c, &mut |p| la |= p.fx_block.as_ref().is_some_and(|f| f.link_id == b.link_id));
            la
        };
        return match () {
            _ if vers.envoi.is_some() => Refuser(FEUILLES_SEULES),
            _ if noms.len() > 1 => Refuser("a block travels alone"),
            _ if dans_un_bac => Refuser("a bin does not hold a bin"),
            _ if meme && copie => Refuser("this host already holds the FX link"),
            _ if meme && ou.is_none() => Refuser("source and target are the same host"),
            _ if meme => DeplacerLeBac,
            _ if le_tient(cible) => Refuser("the target already holds this FX link"),
            _ if !doc.fx_links.iter().any(|l| l.id == b.link_id) => Refuser("the FX link is no longer in the registry"),
            _ if copie => CopierLeBac,
            _ => DeplacerLeBac,
        };
    }

    let portes: Vec<&Plugin> = noms.iter().filter_map(|id| entree(source, *id).filter(|p| !p.est_contenant())).collect();
    if portes.len() != noms.len() {
        return Refuser("unknown plugin");
    }
    let plein = vers.envoi.is_some() && cible.len() + noms.len() > CAPACITE;
    let liens: Vec<Id> = noms.iter().filter_map(|id| definition(source, *id)).map(|(l, _)| l).collect();
    if let Some(sien) = liens.first() {
        return match lien {
            _ if vers.envoi.is_some() && !copie => Refuser("an FX link's plugin does not move to a send (⌥ copies it)"),
            _ if vers.envoi.is_some() => {
                if plein {
                    Refuser(PLEINE)
                } else {
                    Copier
                }
            }
            _ if liens.len() < noms.len() => Refuser("a drag cannot mix an FX link's plugins with plain ones"),
            _ if liens.iter().any(|l| l != sien) => Refuser("the plugins belong to different FX links"),
            Some(la) if copie => CopierDedans(la),
            Some(la) if la == *sien && meme => Deplacer,
            Some(_) => Refuser("a plugin does not move from one FX link to another"),
            None if copie => Copier,
            None if !meme => Refuser("an FX link's plugin does not move to another host (⌥ copies it)"),
            None if ou.is_none() => Refuser("source and target are the same host"),
            None => Sortir(*sien),
        };
    }
    match lien {
        Some(la) if copie => CopierDedans(la),
        Some(la) if portes.iter().all(|p| se_lie(p) && bac_de(source, p.id).is_none()) => Adopter(la),
        Some(_) => Refuser("a linked plugin, or one already in a block, cannot join an FX link"),
        None if meme && !copie => {
            if ou.is_some() {
                Deplacer
            } else {
                Refuser("source and target are the same host")
            }
        }
        None if plein => Refuser(PLEINE),
        None => bouger,
    }
}

// Les instruments

fn neuf_d_objet(doc: &Document, id: Id, ids: Ids, f: impl FnOnce(&mut Objet, Ids)) -> Document {
    let mut doc = doc.clone();
    crate::arbre::modifier(&mut doc, id, |o| {
        f(o, &mut *ids);
        branches::ranger(o, ids);
    });
    doc
}

/// Pose un instrument : dans cette branche, sinon la première vide, sinon à la place du premier.
pub fn poser_l_instrument(doc: &Document, objet: Id, i: Plugin, branche: Option<usize>, ids: Ids) -> Document {
    neuf_d_objet(doc, objet, ids, |o, _| branches::poser(o, i, branche))
}

/// Un instrument de plus, sur sa branche.
pub fn ajouter_l_instrument(doc: &Document, objet: Id, i: Plugin, ids: Ids) -> Document {
    neuf_d_objet(doc, objet, ids, |o, _| branches::ajouter(o, i))
}

/// Retire ces instruments ; leurs branches restent (M-MID-49).
pub fn oter_les_instruments(doc: &Document, objet: Id, noms: &[Id], ids: Ids) -> Document {
    neuf_d_objet(doc, objet, ids, |o, _| noms.iter().for_each(|i| branches::oter(o, *i)))
}

/// Une branche s'en va, et son instrument avec elle.
pub fn oter_la_branche(doc: &Document, objet: Id, bloc: Id, n: usize, ids: Ids) -> Document {
    neuf_d_objet(doc, objet, ids, |o, ids| {
        let celui = branches::par_branche(o).get(n).copied().flatten().map(|p| p.id);
        celui.into_iter().for_each(|i| branches::oter(o, i));
        retirer_la_voie(&mut o.plugins, bloc, n, ids);
    })
}

/// D'un objet à l'autre. Il garde sa couleur ; déplacé, aussi son lien.
pub fn porter_l_instrument(doc: &Document, (de, vers): (Id, Id), i: Id, copier: bool, ids: Ids) -> Option<Document> {
    let p = doc.trouver(de)?.instruments().iter().find(|p| p.id == i)?;
    let mut p = Plugin { id: ids(), ..p.clone() };
    if copier {
        (p.link_group_id, p.detached_link_group_id) = (None, None);
    }
    let doc = if copier { doc.clone() } else { oter_les_instruments(doc, de, &[i], &mut *ids) };
    Some(poser_l_instrument(&doc, vers, p, None, ids))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn n(k: u8) -> Id {
        Id([k; 16])
    }

    fn ids() -> impl FnMut() -> Id {
        let mut k = 199;
        move || {
            k += 1;
            n(k)
        }
    }

    fn p(k: u8) -> Plugin {
        Plugin::nouveau(n(k), "P", "", "", "x")
    }

    /// Un clip MIDI (1) et un aux (2), la même chaîne de trois plugins.
    fn projet() -> Document {
        let main =
            json!({"id": n(100).to_string(), "name": "Main", "colorIndex": 0, "format": "stereo", "muted": false, "plugins": []});
        let t = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [main], "items": []});
        let mut doc = Document::lire(t.to_string().as_bytes()).unwrap();
        let objet = |k: u8, genre: serde_json::Value| -> Objet {
            let o =
                json!({"id": n(k).to_string(), "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0, "kind": genre});
            objekat_modele::json::lire(&o.to_string()).unwrap()
        };
        let notes = objet(1, json!({"type": "midiClip", "notes": [], "lengthBeats": 4}));
        let aux = objet(2, json!({"type": "aux"}));
        for (mut o, k) in [(notes, 10), (aux, 20)] {
            o.plugins = vec![p(k + 1), p(k + 2), p(k + 3)].into();
            doc.items.push(o.into());
        }
        doc
    }

    fn h(k: u8) -> Hote {
        Hote { id: n(k), envoi: None }
    }

    /// « 11 (12|) 13 » : les voies d'un bloc entre parenthèses ; « g » un étage de gain.
    fn mots(c: &[Plugin]) -> String {
        let un = |p: &Plugin| match &p.rack {
            Some(r) => format!("({})", r.voices.iter().map(|v| mots(v)).collect::<Vec<_>>().join("|")),
            None if p.visage_gain().is_some() => "g".into(),
            None => p.id.0[0].to_string(),
        };
        c.iter().map(un).collect::<Vec<_>>().join(" ")
    }

    fn lue(doc: &Document, k: u8) -> String {
        mots(chaine(doc, h(k)).unwrap())
    }

    fn en_parallele(doc: &Document, de: Depart, choisis: &[u8]) -> Document {
        let c = chaine(doc, h(1)).unwrap();
        let course = course(c, de, &choisis.iter().map(|k| n(*k)).collect()).unwrap();
        changer(doc, h(1), &mut ids(), |c, ids| brancher(c, Serie::Racine, 1, &course, ids))
    }

    #[test]
    fn a_card_moves_in_its_own_chain_and_keeps_its_name() {
        let doc = projet();
        let va = |id, rang| deplacer(&doc, h(1), n(id), (Serie::Racine, rang), &mut ids()).map(|d| lue(&d, 1));
        assert_eq!(va(11, 3).as_deref(), Some("12 13 11"));
        assert_eq!(va(13, 0).as_deref(), Some("13 11 12"));
        assert_eq!((va(11, 0), va(11, 1)), (None, None), "it is already there");
    }

    #[test]
    fn a_branch_takes_the_cards_chosen_next_to_the_one_aimed_at() {
        let doc = projet();
        assert_eq!(lue(&en_parallele(&doc, Depart::Carte(n(12)), &[]), 1), "11 (12|) 13");
        assert_eq!(lue(&en_parallele(&doc, Depart::Carte(n(12)), &[11, 12]), 1), "(11 12|) 13");
        assert_eq!(lue(&en_parallele(&doc, Depart::Plus(1), &[11, 12, 13]), 1), "11 (12 13|)");
        assert_eq!(lue(&en_parallele(&doc, Depart::Plus(9), &[]), 1), "11 12 (13|)");
    }

    /// M-PLG-03, M-PLG-13.
    #[test]
    fn a_block_left_with_one_branch_is_a_plain_series_that_sounds_the_same() {
        let doc = en_parallele(&projet(), Depart::Carte(n(12)), &[]);
        let bloc = chaine(&doc, h(1)).unwrap()[1].id;
        let (v, mut neuf) = (Serie::Voie(bloc, 1), ids());
        let doc = deplacer(&doc, h(1), n(11), (v, 0), &mut neuf).unwrap();
        assert_eq!(lue(&doc, 1), "(12|11) 13");
        let doc = changer(&doc, h(1), &mut neuf, |c, _| regler_la_voie(c, bloc, 1, Some(-6.0), Some(true)));
        let sans = |voie| lue(&changer(&doc, h(1), &mut ids(), |c, ids| retirer_la_voie(c, bloc, voie, ids)), 1);
        assert_eq!((sans(1).as_str(), sans(0).as_str()), ("12 13", "11 g 13"));
        assert_eq!(deplacer(&doc, h(1), bloc, (v, 0), &mut ids()), None, "never into itself");
    }

    #[test]
    fn a_move_takes_new_names_and_empties_the_source() {
        let doc = projet();
        let va = |copier, ou| transferer(&doc, (h(1), h(2)), &[n(13), n(11)], copier, ou, &mut ids()).unwrap();
        let (d, poses) = va(false, Some((Serie::Racine, 1)));
        assert_eq!((lue(&d, 1).as_str(), lue(&d, 2).as_str()), ("12", "21 200 201 22 23"));
        assert_eq!(poses, [n(200), n(201)]);
        assert_eq!(lue(&va(true, None).0, 1), "11 12 13");
        assert!(transferer(&doc, (h(1), h(1)), &[n(11)], false, None, &mut ids()).is_none());
    }

    /// Le membre d’un bac attaché ne le quitte pas.
    #[test]
    fn what_cannot_leave_an_attached_block_stays_in_it() {
        let (mut neuf, nom) = (ids(), crate::liens::Nom { donne: Some("x"), source: None, sinon: "FX" });
        let (doc, _) = crate::liens::creer(&projet(), h(1), &[n(11)], &nom, &mut neuf).unwrap();
        let (apres, poses) = transferer(&doc, (h(1), h(2)), &[n(11), n(12)], false, None, &mut neuf).unwrap();
        let c = chaine(&apres, h(1)).unwrap();
        assert_eq!((poses.len(), entree(c, n(11)).is_some(), entree(c, n(12)).is_some()), (1, true, false));
    }

    #[test]
    fn what_a_drop_would_do() {
        let doc = poser_l_instrument(&projet(), n(1), p(50), None, &mut ids());
        let i = |de, vers, l: &[u8], ou, copie| {
            issue(&doc, (h(de), h(vers)), &l.iter().map(|k| n(*k)).collect::<Vec<_>>(), ou, copie)
        };
        let racine = Some(Serie::Racine);
        assert_eq!(i(1, 1, &[11], racine, false), Issue::Deplacer);
        assert_eq!(i(1, 1, &[11], None, false), Issue::Refuser("source and target are the same host"));
        assert_eq!(i(1, 2, &[11, 12], None, true), Issue::Copier);
        assert_eq!(i(1, 9, &[11], None, false), Issue::Refuser("unknown target host"));
        assert_eq!(i(1, 2, &[50], None, false), Issue::Refuser("the target has no instrument slot"));
        assert_eq!(i(1, 2, &[11], Some(Serie::Voie(n(9), 0)), false), Issue::Refuser("unknown block at the drop site"));
    }

    /// M-MID-48, 49.
    #[test]
    fn instruments_keep_their_branches() {
        let (doc, mut neuf) = (projet(), ids());
        let doc = poser_l_instrument(&doc, n(1), p(50), None, &mut neuf);
        assert_eq!(lue(&doc, 1), "11 12 13");
        let doc = ajouter_l_instrument(&doc, n(1), p(51), &mut neuf);
        assert_eq!(lue(&doc, 1), "(|) 11 12 13");
        let bloc = chaine(&doc, h(1)).unwrap()[0].id;
        let doc = deplacer(&doc, h(1), n(11), (Serie::Voie(bloc, 0), 0), &mut neuf).unwrap();
        let qui = |d: &Document| -> Vec<Option<u8>> {
            branches::par_branche(d.trouver(n(1)).unwrap()).iter().map(|p| p.map(|p| p.id.0[0])).collect()
        };
        let vide = oter_les_instruments(&doc, n(1), &[n(50)], &mut neuf);
        assert_eq!((lue(&vide, 1).as_str(), qui(&vide)), ("(11|) 12 13", vec![None, Some(51)]));
        let pose = poser_l_instrument(&vide, n(1), p(52), None, &mut neuf);
        assert_eq!(qui(&pose), [Some(52), Some(51)], "the first empty one");
        let doc = oter_la_branche(&pose, n(1), bloc, 0, &mut neuf);
        assert_eq!((lue(&doc, 1).as_str(), qui(&doc)), ("12 13", vec![Some(51)]));
    }
}
