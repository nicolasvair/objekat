//! Les FX links (M-PLG-16 à 24) : une définition dans le projet, et chez chaque membre un bac qui en porte les instances. On change la
//! définition, puis les membres attachés la suivent ; une instance qui y répond encore reste la même, rien ne se recharge.

use crate::Ids;
use crate::chaines::{self, Endroit, bac, changer, entree, feuilles, poser, serie, simplifier};
use crate::copie::{Paires, contenant, definir, joindre, se_lie};
use crate::etages::{Chaine, Hote, Serie, chaine, membres, partout, sur_la_chaine};
use crate::reglages::{liens_du_projet, nom_libre};
use objekat_modele::anciens::un_choix_par_cable;
use objekat_modele::json::Liste;
use objekat_modele::objet::{Bac, Lien, Plugin, SortieBac};
use objekat_modele::{Document, Id};
use std::collections::HashSet;

pub fn lien(doc: &Document, id: Id) -> Option<&Lien> {
    doc.fx_links.iter().find(|l| l.id == id)
}

/// Un bac, et qui le porte.
#[derive(Clone, Copy)]
pub struct Membre<'a> {
    pub hote: Id,
    pub stem: bool,
    pub entree: &'a Plugin,
    pub bac: &'a Bac,
}

/// Les bacs du projet, dans son ordre : les objets, puis les stems.
pub fn bacs(doc: &Document) -> Vec<Membre<'_>> {
    let mut out = vec![];
    let mut voir = |hote, stem, c| {
        Plugin::parcourir(c, &mut |p: &Plugin| out.extend(p.fx_block.as_ref().map(|bac| Membre { hote, stem, entree: p, bac })));
    };
    doc.parcourir(&mut |o| voir(o.id, false, &o.plugins));
    doc.stems.iter().for_each(|s| voir(s.id, true, &s.plugins));
    out
}

pub fn membres_de(doc: &Document, lien: Id) -> Vec<Membre<'_>> {
    let mut l = bacs(doc);
    l.retain(|m| m.bac.link_id == lien);
    l
}

/// Le bac de cet hôte qui suit ce lien.
fn chez(c: &[Plugin], lien: Id) -> Option<&Plugin> {
    let mut la = None;
    Plugin::parcourir(c, &mut |p| la = la.or(p.fx_block.as_ref().is_some_and(|b| b.link_id == lien).then_some(p)));
    la
}

/// De quelle entrée de la définition une instance est-elle, attachée ou non.
fn de_quoi(p: &Plugin) -> Option<Id> {
    p.link_group_id.or(p.detached_link_group_id)
}

fn sur_tout(c: &mut [Plugin], f: &mut dyn FnMut(&mut Plugin)) {
    for p in c {
        p.series_mut().iter_mut().for_each(|s| sur_tout(s, f));
        f(p);
    }
}

fn sur_le_bac(c: &mut Chaine, id: Id, f: &mut dyn FnMut(&mut Bac)) {
    for p in c.iter_mut() {
        match &mut p.fx_block {
            Some(b) if p.id == id => f(b),
            _ => p.series_mut().iter_mut().for_each(|s| sur_le_bac(s, id, f)),
        }
    }
}

/// Met ces entrées à la place du bac.
fn remplacer(c: &mut Chaine, id: Id, par: &[Plugin]) {
    if let Some(i) = c.iter().position(|p| p.id == id) {
        c.splice(i..=i, par.iter().cloned());
        return;
    }
    c.iter_mut().flat_map(|p| p.series_mut()).for_each(|s| remplacer(s, id, par));
}

// Suivre la définition

/// Les instances d'une définition chez un membre attaché, dans son ordre et sa forme. `deja` : celles qu'il a, réemployées avec leur
/// identifiant et leurs réglages ; elles prennent ses interrupteurs, ses gains et ses choix.
fn instances(defs: &[Plugin], deja: &[Plugin], ids: Ids) -> Liste<Plugin> {
    let un = |d: &Plugin| {
        let la = deja.iter().find(|p| p.rack.is_some() == d.rack.is_some() && de_quoi(p) == Some(d.id));
        let mut p = la.cloned().unwrap_or_else(|| Plugin { id: ids(), ..d.clone() });
        if let (Some(r), Some(sien)) = (&mut p.rack, &d.rack) {
            r.voices = sien.voices.iter().map(|v| instances(v, deja, &mut *ids)).collect();
            r.wet_db.clone_from(&sien.wet_db);
            r.voice_mutes.clone_from(&sien.voice_mutes);
        }
        p.is_enabled = d.is_enabled;
        p.sidechain.clone_from(&d.sidechain);
        p.channel_pick.clone_from(&d.channel_pick);
        (p.link_group_id, p.detached_link_group_id) = (Some(d.id), None);
        p
    };
    defs.iter().map(un).collect::<Vec<_>>().into()
}

fn a_plat(c: &[Plugin]) -> Vec<Plugin> {
    let mut out = vec![];
    Plugin::parcourir(c, &mut |p| out.push(p.clone()));
    out
}

/// Une définition sans réglages prend ceux d'un membre : une instance neuve naît d'elle.
fn completer(doc: &mut Document, lien: Id) {
    let Some(l) = self::lien(doc, lien) else { return };
    let vides: HashSet<Id> = feuilles(&l.plugins).iter().filter(|d| d.state_xml.is_none()).map(|d| d.id).collect();
    if vides.is_empty() {
        return;
    }
    let mut etats = std::collections::HashMap::new();
    for m in membres_de(doc, lien).iter().filter(|m| !m.bac.is_detached) {
        for p in feuilles(&m.bac.plugins) {
            if let (Some(d), Some(e)) = (p.link_group_id.filter(|d| vides.contains(d)), &p.state_xml) {
                etats.entry(d).or_insert_with(|| e.clone());
            }
        }
    }
    if !etats.is_empty() {
        for l in doc.fx_links.iter_mut().filter(|l| l.id == lien) {
            sur_tout(&mut l.plugins, &mut |d| d.state_xml = d.state_xml.take().or_else(|| etats.get(&d.id).cloned()));
        }
    }
}

/// Agit sur cette entrée d'une définition, sans rien dire aux membres.
pub fn sur_la_definition(doc: &mut Document, d: Id, f: &mut dyn FnMut(&mut Plugin)) {
    for l in doc.fx_links.iter_mut().filter(|l| entree(&l.plugins, d).is_some()) {
        sur_tout(&mut l.plugins, &mut |p| {
            if p.id == d {
                f(p);
            }
        });
    }
}

/// Change la définition ; les membres attachés suivent.
fn redefinir(doc: &mut Document, lien: Id, ids: Ids, f: impl FnOnce(&mut Chaine, Ids)) {
    completer(doc, lien);
    let Some(l) = doc.fx_links.iter_mut().find(|l| l.id == lien) else { return };
    f(&mut l.plugins, &mut *ids);
    un_choix_par_cable(&mut l.plugins);
    let defs = l.plugins.clone();
    let porte = |p: &Plugin| p.fx_block.as_ref().is_some_and(|b| b.link_id == lien && !b.is_detached);
    partout(doc, &porte, &mut |c| {
        membres(c, lien, &mut |c| *c = instances(&defs, &a_plat(c), &mut *ids));
    });
}

/// La même chose, d'un document à l'autre.
pub fn changer_la_definition(doc: &Document, lien: Id, ids: Ids, f: impl FnOnce(&mut Chaine, Ids)) -> Document {
    let mut doc = doc.clone();
    redefinir(&mut doc, lien, ids, f);
    doc
}

/// Change le lien lui-même : son nom, sa couleur, son interrupteur.
pub fn regler(doc: &Document, lien: Id, f: impl FnOnce(&mut Lien)) -> Document {
    let mut doc = doc.clone();
    if let Some(l) = doc.fx_links.iter_mut().find(|l| l.id == lien) {
        f(l);
    }
    doc
}

/// Un nom donné à la main : il ne suit plus personne.
pub fn nommer(doc: &Document, lien: Id, nom: &str) -> Document {
    let nom = nom.trim();
    regler(doc, lien, |l| {
        if !nom.is_empty() && l.name != nom {
            (l.name, l.user_named) = (nom.into(), true);
        }
    })
}

/// Un plugin de plus dans la définition. Il ne vient qu'avec ses réglages : ni sa clé, ni ses gains. Rend son nom dans la définition.
pub fn ajouter(doc: &Document, lien: Id, (s, rang): (Serie, Option<usize>), p: &Plugin, ids: Ids) -> Option<(Document, Id)> {
    serie(&self::lien(doc, lien)?.plugins, s)?;
    let d = Plugin {
        id: ids(),
        link_group_id: None,
        detached_link_group_id: None,
        sidechain: None,
        input_trim_db: 0.0,
        output_trim_db: 0.0,
        compensation_db: 0.0,
        ..p.clone()
    };
    let id = d.id;
    let neuf = changer_la_definition(doc, lien, ids, |c, _| poser(c, Some((s, rang.unwrap_or(usize::MAX))), vec![d]));
    Some((neuf, id))
}

/// Des copies de ces plugins dans la définition, à partir de ce rang.
pub fn copier_dedans(doc: &Document, lien: Id, (s, rang): (Serie, usize), quoi: &[Plugin], ids: Ids) -> Option<Document> {
    let mut neuf = None;
    for (k, p) in quoi.iter().enumerate() {
        let sans_couleur = chaines::copie(p, &mut *ids);
        let rang = Some(rang.saturating_add(k));
        neuf = Some(ajouter(neuf.as_ref().unwrap_or(doc), lien, (s, rang), &sans_couleur, &mut *ids)?.0);
    }
    neuf
}

/// Retire ces plugins de la définition.
pub fn retirer(doc: &Document, lien: Id, noms: &HashSet<Id>, ids: Ids) -> Option<Document> {
    let l = self::lien(doc, lien)?;
    let la = feuilles(&l.plugins).iter().any(|p| noms.contains(&p.id));
    la.then(|| changer_la_definition(doc, lien, ids, |c, _| chaines::retirer(c, noms)))
}

/// Change de place une entrée de la définition. `rang` est compté avant qu'elle parte. Rien si elle y est déjà.
pub fn deplacer(doc: &Document, lien: Id, d: Id, (s, rang): (Serie, usize), ids: Ids) -> Option<Document> {
    let c = &self::lien(doc, lien)?.plugins;
    let (source, avant) = chaines::situer(c, d)?;
    let p = entree(c, d)?.clone();
    serie(c, s)?;
    if s != Serie::Racine && serie(std::slice::from_ref(&p), s).is_some() {
        return None; // dans elle-même
    }
    let rang = if source == s && avant < rang { rang - 1 } else { rang };
    (source != s || rang != avant).then(|| {
        changer_la_definition(doc, lien, ids, |c, _| {
            oter(c, d);
            poser(c, Some((s, rang)), vec![p]);
        })
    })
}

fn oter(c: &mut Chaine, id: Id) {
    c.garder(|p| p.id != id);
    c.iter_mut().flat_map(|p| p.series_mut()).for_each(|s| oter(s, id));
}

// Naître

/// D'où un FX link tient son nom : on le lui donne, ou c'est celui d'un objet ou d'un stem, qu'il suivra. Aucun des deux : celui-ci, numéroté.
pub struct Nom<'a> {
    pub donne: Option<&'a str>,
    pub source: Option<(Id, String)>,
    pub sinon: &'a str,
}

fn nommer_un_neuf(doc: &Document, n: &Nom) -> (String, Option<Id>, bool) {
    if let Some(nom) = n.donne.map(str::trim).filter(|n| !n.is_empty()) {
        return (nom.into(), None, true);
    }
    if let Some((id, nom)) = n.source.as_ref().filter(|(_, n)| !n.trim().is_empty()) {
        let utiles = liens_du_projet(doc);
        let pris = doc.fx_links.iter().filter(|l| utiles.contains(&l.id)).map(|l| l.name.clone()).collect();
        return (nom_libre(nom, &pris), Some(*id), false);
    }
    let pris = |nom: &String| doc.fx_links.iter().any(|l| l.name == *nom);
    let nom = (doc.fx_links.len() + 1..).map(|k| format!("{} {k}", n.sinon)).find(|n| !pris(n));
    (nom.unwrap_or_default(), None, false)
}

fn naitre(doc: &mut Document, n: &Nom, plugins: Liste<Plugin>, id: Id) -> String {
    let (name, name_source_id, user_named) = nommer_un_neuf(doc, n);
    doc.fx_links.push(Lien {
        id,
        name: name.clone(),
        color_index: id.0[0] as i64 % 16, // au hasard
        plugins,
        is_enabled: true,
        name_source_id,
        user_named,
        gain_db: 0.0,
        pan: 0.0,
        muted: false,
        reste: Default::default(),
    });
    name
}

fn entree_de_bac(id: Id, nom: &str, bac: Bac) -> Plugin {
    Plugin { fx_block: Some(Box::new(bac)), ..contenant(id, nom) }
}

/// Met ces entrées d'une même série dans un FX link neuf ; le bac prend la place de la première. Ce qui est entre elles reste dehors, sauf un
/// choix de canal. Rend le lien.
pub fn creer(doc: &Document, h: Hote, noms: &[Id], nom: &Nom, ids: Ids) -> Option<(Document, Id)> {
    let c = chaine(doc, h).filter(|_| h.envoi.is_none())?;
    let mut ou = None;
    for id in noms {
        let (s, _) = chaines::situer(c, *id)?;
        let libre = entree(c, *id).is_some_and(se_lie) && chaines::bac_de(c, *id).is_none();
        if !libre || ou.is_some_and(|o| o != s) {
            return None;
        }
        ou = Some(s);
    }
    let voulus: HashSet<Id> = noms.iter().copied().collect();
    let l = serie(c, ou?)?;
    // Entre deux de ces plugins voisins, le choix de canal vient avec le second.
    let (mut pris, mut choix, mut suivi): (Vec<&Plugin>, _, _) = (vec![], None, false);
    for p in l {
        if voulus.contains(&p.id) {
            pris.extend(choix.take());
            pris.push(p);
            suivi = true;
        } else if !p.est_un_repere() {
            (choix, suivi) = (None, false);
        } else if suivi && p.channel_pick.is_some() {
            choix = choix.or(Some(p));
        }
    }
    let mut definitions = Paires::new();
    let defs: Vec<Plugin> = pris.iter().map(|p| definir(p, &mut definitions, &mut *ids)).collect();
    let mut siennes: Vec<Plugin> = pris.iter().map(|p| (*p).clone()).collect();
    siennes.iter_mut().for_each(|p| joindre(p, &definitions));

    let (lien, entree, tete) = (ids(), ids(), pris.first()?.id);
    let suite: HashSet<Id> = pris[1..].iter().map(|p| p.id).collect();
    let mut neuf = doc.clone();
    let nom = naitre(&mut neuf, nom, defs.into(), lien);
    let bac = Bac { link_id: lien, is_detached: false, plugins: siennes.into(), local: None, reste: Default::default() };
    let bloc = entree_de_bac(entree, &nom, bac);
    let neuf = changer(&neuf, h, ids, |c, _| {
        suite.iter().for_each(|id| oter(c, *id));
        remplacer(c, tete, std::slice::from_ref(&bloc));
    });
    Some((neuf, lien))
}

/// Un FX link sans plugin, et son bac à cet endroit.
pub fn creer_vide(doc: &Document, h: Hote, ou: (Serie, usize), nom: &Nom, ids: Ids) -> Option<(Document, Id)> {
    if matches!(ou.0, Serie::Bac(_)) {
        return None;
    }
    let (mut neuf, lien) = (doc.clone(), ids());
    naitre(&mut neuf, nom, Liste::VIDE, lien);
    attacher(&neuf, lien, h, Some(ou), ids).map(|(d, _)| (d, lien))
}

/// Les suites de plugins qui peuvent devenir un FX link.
pub fn suites(c: &[Plugin]) -> Vec<Vec<Id>> {
    let l = c.split(|p| !se_lie(p)).filter(|s| !s.is_empty());
    l.map(|s| s.iter().map(|p| p.id).collect()).collect()
}

/// De plusieurs objets : le premier qui a des plugins donne la définition, les autres la reçoivent au bout de leur chaîne.
pub fn creer_de(doc: &Document, objets: &[Id], nom: &Nom, ids: Ids) -> Option<(Document, Id)> {
    let source = objets.iter().find_map(|id| Some((*id, suites(&doc.trouver(*id)?.plugins).into_iter().next()?)));
    let (source, suite) = source?;
    let la = |id| Hote { id, envoi: None };
    let (mut neuf, lien) = creer(doc, la(source), &suite, nom, &mut *ids)?;
    for id in objets.iter().filter(|id| **id != source) {
        neuf = attacher(&neuf, lien, la(*id), None, &mut *ids).map_or(neuf, |(d, _)| d);
    }
    Some((neuf, lien))
}

// Entrer, sortir

/// Donne un bac à cet hôte. Il en a déjà un : le même ; détaché, il revient.
pub fn attacher(doc: &Document, lien: Id, h: Hote, ou: Endroit, ids: Ids) -> Option<(Document, Id)> {
    let c = chaine(doc, h).filter(|_| h.envoi.is_none())?;
    let nom = self::lien(doc, lien)?.name.clone();
    if let Some(p) = chez(c, lien) {
        let id = p.id;
        return Some((rattacher(doc, h, id, ids).unwrap_or_else(|| doc.clone()), id));
    }
    let mut neuf = doc.clone();
    completer(&mut neuf, lien);
    let plugins = instances(&self::lien(&neuf, lien)?.plugins, &[], &mut *ids);
    let bloc =
        entree_de_bac(ids(), &nom, Bac { link_id: lien, is_detached: false, plugins, local: None, reste: Default::default() });
    let id = bloc.id;
    let neuf = changer(&neuf, h, ids, |c, _| poser(c, ou, vec![bloc.clone()]));
    Some((neuf, id))
}

/// Le bac sort du lien sur place : ses plugins et son interrupteur sont à lui, et il peut revenir.
pub fn detacher(doc: &Document, h: Hote, bloc: Id) -> Option<Document> {
    let b = bac(chaine(doc, h)?, bloc)?.fx_block.as_ref().filter(|b| !b.is_detached)?;
    let (lien, allume) = (b.link_id, lien(doc, b.link_id)?.is_enabled);
    let mut neuf = doc.clone();
    completer(&mut neuf, lien);
    sur_la_chaine(&mut neuf, h, |c| {
        sur_le_bac(c, bloc, &mut |b| {
            (b.is_detached, b.local) = (true, Some(sortie(allume)));
            sur_tout(&mut b.plugins, &mut |p| {
                p.detached_link_group_id = p.link_group_id.take().or(p.detached_link_group_id);
            });
        });
    });
    Some(neuf)
}

fn sortie(allume: bool) -> SortieBac {
    SortieBac { is_enabled: allume, gain_db: 0.0, pan: 0.0, muted: false, reste: Default::default() }
}

/// Un bac détaché revient : même ordre, mêmes plugins, mêmes réglages que la définition. S'il est le seul membre, c'est elle qui prend les
/// siens.
pub fn rattacher(doc: &Document, h: Hote, bloc: Id, ids: Ids) -> Option<Document> {
    let b = bac(chaine(doc, h)?, bloc)?.fx_block.as_ref().filter(|b| b.is_detached)?;
    let lien = b.link_id;
    self::lien(doc, lien)?;
    let seul = !membres_de(doc, lien).iter().any(|m| !m.bac.is_detached);
    let mut neuf = doc.clone();
    completer(&mut neuf, lien);
    let defs = self::lien(&neuf, lien)?.plugins.clone();
    let mut siennes = instances(&defs, &a_plat(&b.plugins), ids);
    if seul {
        let siens: Vec<&Plugin> = feuilles(&siennes);
        for l in neuf.fx_links.iter_mut().filter(|l| l.id == lien) {
            sur_tout(&mut l.plugins, &mut |d| {
                let e = siens.iter().find(|p| p.link_group_id == Some(d.id)).and_then(|p| p.state_xml.clone());
                d.state_xml = e.or_else(|| d.state_xml.take());
            });
        }
    } else {
        let dits = feuilles(&defs);
        sur_tout(&mut siennes, &mut |p| {
            let e = dits.iter().find(|d| p.link_group_id == Some(d.id)).and_then(|d| d.state_xml.clone());
            p.state_xml = e.or_else(|| p.state_xml.take());
        });
    }
    sur_la_chaine(&mut neuf, h, |c| {
        sur_le_bac(c, bloc, &mut |b| {
            (b.is_detached, b.local) = (false, None);
            b.plugins.clone_from(&siennes);
        });
    });
    Some(neuf)
}

/// Allumé : par son lien, ou par lui-même s'il en est détaché.
pub fn allume(doc: &Document, b: &Bac) -> bool {
    if b.is_detached { b.local.as_ref().is_none_or(|l| l.is_enabled) } else { lien(doc, b.link_id).is_none_or(|l| l.is_enabled) }
}

pub fn allumer_le_detache(doc: &Document, h: Hote, bloc: Id, oui: bool) -> Option<Document> {
    bac(chaine(doc, h)?, bloc)?.fx_block.as_ref().filter(|b| b.is_detached)?;
    let mut neuf = doc.clone();
    sur_la_chaine(&mut neuf, h, |c| {
        sur_le_bac(c, bloc, &mut |b| b.local.get_or_insert_with(|| sortie(oui)).is_enabled = oui);
    });
    Some(neuf)
}

/// L'hôte quitte le lien pour de bon et garde ses plugins, à leur place, comme ils s'entendent.
pub fn relacher(doc: &Document, h: Hote, bloc: Id, ids: Ids) -> Option<Document> {
    let b = bac(chaine(doc, h)?, bloc)?.fx_block.as_ref()?;
    let oui = allume(doc, b);
    let mut siennes = b.plugins.to_vec();
    sur_tout(&mut siennes, &mut |p| {
        p.is_enabled &= oui || p.rack.is_some();
        (p.link_group_id, p.detached_link_group_id) = (None, None);
    });
    Some(changer(doc, h, ids, |c, _| remplacer(c, bloc, &siennes)))
}

/// Le bac s'en va avec ses plugins.
pub fn oter_le_bac(doc: &Document, h: Hote, bloc: Id, ids: Ids) -> Option<Document> {
    let b = bac(chaine(doc, h)?, bloc)?.fx_block.as_ref()?;
    let mut neuf = doc.clone();
    if !b.is_detached {
        completer(&mut neuf, b.link_id);
    }
    Some(changer(&neuf, h, ids, |c, _| remplacer(c, bloc, &[])))
}

/// Le lien n'est plus : chaque membre garde ses plugins, ou (`avec`) les perd.
pub fn supprimer(doc: &Document, lien: Id, avec: bool, ids: Ids) -> Document {
    let mut neuf = doc.clone();
    for m in membres_de(doc, lien) {
        let h = Hote { id: m.hote, envoi: None };
        let suivant =
            if avec { oter_le_bac(&neuf, h, m.entree.id, &mut *ids) } else { relacher(&neuf, h, m.entree.id, &mut *ids) };
        neuf = suivant.unwrap_or(neuf);
    }
    neuf.fx_links.garder(|l| l.id != lien);
    neuf
}

// Porter

/// D'un hôte à un autre, qui n'a pas ce lien. Attaché, le but le rejoint et la source le quitte ; détaché, il part tel quel.
pub fn porter_le_bac(
    doc: &Document,
    (de, vers): (Hote, Hote),
    bloc: Id,
    copier: bool,
    ou: Endroit,
    ids: Ids,
) -> Option<Document> {
    let p = bac(chaine(doc, de)?, bloc)?;
    let b = p.fx_block.as_ref()?;
    let dans_un_bac = matches!(ou, Some((Serie::Bac(_), _)));
    if de == vers || dans_un_bac || vers.envoi.is_some() || chez(chaine(doc, vers)?, b.link_id).is_some() {
        return None;
    }
    lien(doc, b.link_id)?;
    if !b.is_detached || copier {
        let (neuf, _) = attacher(doc, b.link_id, vers, ou, &mut *ids)?;
        return if copier { Some(neuf) } else { oter_le_bac(&neuf, de, bloc, ids) };
    }
    let mut p = p.clone();
    sur_tout(std::slice::from_mut(&mut p), &mut |p| (p.id, p.link_group_id) = (ids(), None));
    let neuf = changer(doc, vers, &mut *ids, |c, ids| {
        poser(c, ou, vec![p.clone()]);
        simplifier(c, ids);
    });
    oter_le_bac(&neuf, de, bloc, ids)
}

/// Les plugins de la chaîne `h` entrent dans un bac attaché de cette même chaîne : les mêmes, rien ne se recharge.
pub fn adopter(doc: &Document, h: Hote, noms: &[Id], (s, rang): (Serie, usize), ids: Ids) -> Option<Document> {
    let c = chaine(doc, h)?;
    let (lien, sa_serie) = chaines::serie_de_la_definition(c, s)?;
    let voulus: HashSet<Id> = noms.iter().copied().collect();
    let pris: Vec<&Plugin> = feuilles(c).into_iter().filter(|p| voulus.contains(&p.id)).collect();
    if pris.is_empty() || pris.len() != voulus.len() || pris.iter().any(|p| chaines::bac_de(c, p.id).is_some()) {
        return None;
    }
    let mut definitions = Paires::new();
    let defs: Vec<Plugin> = pris.iter().map(|p| definir(p, &mut definitions, &mut *ids)).collect();
    let siennes: Vec<Plugin> =
        pris.iter().map(|p| Plugin { link_group_id: definitions.get(&p.id).copied(), ..(*p).clone() }).collect();
    let mut neuf = changer(doc, h, &mut *ids, |c, _| {
        chaines::retirer(c, &voulus);
        poser(c, Some((s, rang)), siennes.clone());
    });
    redefinir(&mut neuf, lien, ids, |c, _| poser(c, Some((sa_serie, rang)), defs));
    Some(neuf)
}

/// Des instances d'un bac attaché en sortent, et redeviennent les plugins de cette chaîne ; les autres membres les perdent.
pub fn sortir(doc: &Document, h: Hote, noms: &[Id], ou: (Serie, usize), ids: Ids) -> Option<Document> {
    let c = chaine(doc, h)?;
    let mut lien = None;
    let mut partis = HashSet::new();
    for id in noms {
        let (l, d) = chaines::definition(c, *id)?;
        if lien.replace(l).is_some_and(|avant| avant != l) {
            return None;
        }
        partis.insert(d);
    }
    let voulus: HashSet<Id> = noms.iter().copied().collect();
    let pris: Vec<Plugin> = (feuilles(c).into_iter().filter(|p| voulus.contains(&p.id)))
        .map(|p| Plugin { link_group_id: None, detached_link_group_id: None, ..p.clone() })
        .collect();
    let mut neuf = doc.clone();
    completer(&mut neuf, lien?);
    let mut neuf = changer(&neuf, h, &mut *ids, |c, ids| {
        chaines::retirer(c, &voulus);
        poser(c, Some(ou), pris.clone());
        simplifier(c, ids);
    });
    redefinir(&mut neuf, lien?, ids, |c, _| partis.iter().for_each(|d| oter(c, *d)));
    Some(neuf)
}

#[cfg(test)]
pub(crate) mod essais {
    use super::*;
    use objekat_modele::json::Brut;
    use objekat_modele::objet::Objet;
    use serde_json::json;

    pub fn n(k: u16) -> Id {
        let mut id = [0; 16];
        (id[0], id[1]) = (k as u8, (k >> 8) as u8);
        Id(id)
    }

    pub fn ids(debut: u16) -> impl FnMut() -> Id {
        let mut k = debut;
        move || {
            k += 1;
            n(k)
        }
    }

    /// Trois aux (1 à 3), et trois plugins (11 à 13) chez le premier.
    pub fn projet() -> Document {
        let main =
            json!({"id": n(100).to_string(), "name": "Main", "colorIndex": 0, "format": "stereo", "muted": false, "plugins": []});
        let t = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [main], "items": []});
        let mut doc = Document::lire(t.to_string().as_bytes()).unwrap();
        for k in 1..=3 {
            let o = json!({"id": n(k).to_string(), "startTime": k, "duration": 1, "lane": 0, "volume": 0, "pan": 0,
                "kind": {"type": "aux"}});
            let mut o: Objet = objekat_modele::json::lire(&o.to_string()).unwrap();
            if k == 1 {
                let p = |k| Plugin { state_xml: Some(Brut::de(&format!("e{k}"))), ..Plugin::nouveau(n(k), "P", "", "", "x") };
                o.plugins = vec![p(11), p(12), p(13)].into();
            }
            doc.items.push(o.into());
        }
        doc
    }

    pub fn h(k: u16) -> Hote {
        Hote { id: n(k), envoi: None }
    }

    pub const NOM: Nom = Nom { donne: None, source: None, sinon: "FX link" };

    fn etats(c: &[Plugin]) -> Vec<String> {
        feuilles(c).iter().map(|p| p.state_xml.as_ref().and_then(Brut::lire::<String>).unwrap_or_default()).collect()
    }

    fn chaine_de(doc: &Document, k: u16) -> &Chaine {
        chaine(doc, h(k)).unwrap()
    }

    /// Chaque membre attaché a la forme de sa définition, et chaque identifiant ne sert qu'une fois.
    fn sain(doc: &Document) {
        fn forme(c: &[Plugin], nom: fn(&Plugin) -> Option<Id>) -> String {
            let un = |p: &Plugin| {
                let voies: Vec<String> = p.series().iter().map(|s| forme(s, nom)).collect();
                format!("{:?}{}{voies:?}", nom(p), p.is_enabled)
            };
            c.iter().map(un).collect()
        }
        for l in doc.fx_links.iter() {
            for m in membres_de(doc, l.id).iter().filter(|m| !m.bac.is_detached) {
                assert_eq!(forme(&m.bac.plugins, |p| p.link_group_id), forme(&l.plugins, |p| Some(p.id)));
            }
        }
        let mut vus = HashSet::new();
        doc.parcourir(&mut |o| Plugin::parcourir(&o.plugins, &mut |p| assert!(vus.insert(p.id), "{} twice", p.id)));
        doc.fx_links.iter().for_each(|l| Plugin::parcourir(&l.plugins, &mut |p| assert!(vus.insert(p.id))));
    }

    #[test]
    fn a_link_lives_from_its_first_member_to_its_last() {
        let (doc, ids) = (projet(), &mut ids(1000));
        assert!(creer(&doc, h(1), &[n(11), n(99)], &NOM, ids).is_none());
        let (doc, lien) = creer(&doc, h(1), &[n(13), n(11)], &NOM, ids).unwrap();
        // Le bac prend la place du premier, avec les mêmes instances.
        let c = chaine_de(&doc, 1);
        assert_eq!((c.len(), c[1].id), (2, n(12)));
        assert_eq!(c[0].fx_block.as_ref().unwrap().plugins.iter().map(|p| p.id).collect::<Vec<_>>(), [n(11), n(13)]);
        assert_eq!(self::lien(&doc, lien).unwrap().name, "FX link 1");
        sain(&doc);

        let (doc, bloc) = attacher(&doc, lien, h(2), None, ids).unwrap();
        assert_eq!(
            (attacher(&doc, lien, h(2), None, ids).unwrap().1, etats(chaine_de(&doc, 2))),
            (bloc, vec!["e11".into(), "e13".into()])
        );
        // Un plugin de la chaîne entre dans le bac de l'autre membre aussi, et garde son instance ici.
        let ici = chaine_de(&doc, 1)[0].id;
        let doc = adopter(&doc, h(1), &[n(12)], (Serie::Bac(ici), 1), ids).unwrap();
        sain(&doc);
        assert_eq!(etats(chaine_de(&doc, 2)), ["e11", "e12", "e13"]);
        assert!(entree(chaine_de(&doc, 1), n(12)).is_some());

        // Détaché, il ne suit plus ; rattaché, il reprend l'ordre et les réglages.
        let detache = detacher(&doc, h(2), bloc).unwrap();
        let d = self::lien(&detache, lien).unwrap().plugins[2].id;
        let detache = deplacer(&detache, lien, d, (Serie::Racine, 0), ids).unwrap();
        sain(&detache);
        assert_eq!(etats(chaine_de(&detache, 2)), ["e11", "e12", "e13"]);
        let revenu = rattacher(&detache, h(2), bloc, ids).unwrap();
        sain(&revenu);
        assert_eq!(etats(chaine_de(&revenu, 2)), ["e13", "e11", "e12"]);
        assert!(rattacher(&revenu, h(2), bloc, ids).is_none());

        // Éteint puis relâché : ses plugins restent, éteints.
        let eteint = regler(&revenu, lien, |l| l.is_enabled = false);
        let libre = relacher(&eteint, h(2), bloc, ids).unwrap();
        assert!(chaine_de(&libre, 2).iter().all(|p| !p.is_enabled && p.link_group_id.is_none()));
        let fini = supprimer(&revenu, lien, true, ids);
        assert!(fini.fx_links.rien() && (1..=3).all(|k| chaine_de(&fini, k).rien()));
        assert_eq!(etats(chaine_de(&supprimer(&revenu, lien, false, ids), 2)).len(), 3);
    }

    #[test]
    fn any_run_of_gestures_keeps_members_and_definitions_alike() {
        for graine in 0..60u64 {
            let (mut doc, ids) = (projet(), &mut ids(2000));
            let mut alea = graine * 7919 + 1;
            let mut au_hasard = |borne: usize| {
                alea = alea.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
                (alea >> 33) as usize % borne.max(1)
            };
            for _ in 0..80 {
                let (k, k2) = (1 + au_hasard(3) as u16, 1 + au_hasard(3) as u16);
                let c = chaine_de(&doc, k).clone();
                let un = |l: Vec<Id>, r: usize| l.get(r % l.len().max(1)).copied().unwrap_or(n(9999));
                let f = un(feuilles(&c).iter().map(|p| p.id).collect(), au_hasard(50));
                let b = un(c.iter().filter(|p| p.fx_block.is_some()).map(|p| p.id).collect(), au_hasard(50));
                let liens: Vec<Id> = doc.fx_links.iter().map(|l| l.id).collect();
                let l = un(liens, au_hasard(50));
                let (rang, oui) = (au_hasard(4), au_hasard(2) == 0);
                let d = chaines::definition(&c, f).map_or(f, |d| d.1);
                let serie = if oui { Serie::Racine } else { Serie::Bac(b) };
                let neuf = match au_hasard(15) {
                    0 => creer(&doc, h(k), &[f], &NOM, ids).map(|d| d.0),
                    1 => attacher(&doc, l, h(k), Some((Serie::Racine, rang)), ids).map(|d| d.0),
                    2 => detacher(&doc, h(k), b),
                    3 => rattacher(&doc, h(k), b, ids),
                    4 => relacher(&doc, h(k), b, ids),
                    5 => oter_le_bac(&doc, h(k), b, ids),
                    6 => porter_le_bac(&doc, (h(k), h(k2)), b, oui, Some((Serie::Racine, rang)), ids),
                    7 => adopter(&doc, h(k), &[f], (Serie::Bac(b), rang), ids),
                    8 => sortir(&doc, h(k), &[f], (Serie::Racine, rang), ids),
                    9 => deplacer(&doc, l, d, (serie_de(&doc, l, oui), rang), ids),
                    10 => retirer(&doc, l, &HashSet::from([d]), ids).filter(|_| oui),
                    11 => ajouter(&doc, l, (serie_de(&doc, l, oui), Some(rang)), &Plugin::nouveau(n(1), "P", "", "", "x"), ids)
                        .map(|d| d.0),
                    12 => allumer_le_detache(&doc, h(k), b, oui),
                    13 => chaines::definition(&c, f).map(|(l, d)| {
                        let voulu = [d];
                        changer_la_definition(&doc, l, ids, |c, ids| chaines::brancher(c, Serie::Racine, 0, &voulu, ids))
                    }),
                    _ => Some(changer(&doc, h(k), ids, |c, _| {
                        poser(
                            c,
                            oui.then_some((serie, rang)),
                            vec![Plugin::nouveau(n(3000 + au_hasard(60000) as u16), "P", "", "", "x")],
                        );
                    })),
                };
                doc = neuf.unwrap_or(doc);
                sain(&doc);
            }
        }
    }

    /// Une série de la définition : sa racine, ou une branche.
    fn serie_de(doc: &Document, l: Id, racine: bool) -> Serie {
        let bloc = self::lien(doc, l).and_then(|l| l.plugins.iter().find(|p| p.rack.is_some()));
        bloc.filter(|_| !racine).map_or(Serie::Racine, |b| Serie::Voie(b.id, 0))
    }
}
