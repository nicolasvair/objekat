//! Les étages de gain (M-MIX-07) : posés dans la chaîne d'un objet, d'un stem ou d'un envoi, et réglés. Dans un bac attaché, c'est la
//! définition du FX link qui le prend, et chaque membre en porte une instance.

use crate::Ids;
use crate::arbre::modifier;
use crate::envois::{self, CAPACITE};
use objekat_modele::anciens::Gain;
use objekat_modele::json::{Brut, Liste};
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id, Objet};

/// La chaîne visée : d'un objet ou d'un stem, ou celle de son envoi vers cet aux.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Hote {
    pub id: Id,
    pub envoi: Option<Id>,
}

/// Où, dans cette chaîne.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Serie {
    Racine,
    /// Une branche d'un bloc parallèle.
    Voie(Id, usize),
    Bac(Id),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Faute {
    HoteInconnu,
    SerieInconnue,
    Pleine,
}

pub type Chaine = Liste<Plugin>;

pub fn chaine(doc: &Document, h: Hote) -> Option<&Chaine> {
    match h.envoi {
        Some(aux) => Some(&envois::envoi(doc.trouver(h.id)?, aux)?.plugins),
        None => doc.stems.iter().find(|s| s.id == h.id).map(|s| &s.plugins).or_else(|| doc.trouver(h.id).map(|o| &o.plugins)),
    }
}

pub(crate) fn sur_la_chaine(doc: &mut Document, h: Hote, mut f: impl FnMut(&mut Chaine)) {
    if h.envoi.is_none()
        && let Some(s) = doc.stems.iter_mut().find(|s| s.id == h.id)
    {
        return f(&mut s.plugins);
    }
    modifier(doc, h.id, |o| match h.envoi {
        Some(aux) => o.sends.iter_mut().filter(|e| e.aux_id == aux).take(1).for_each(|e| f(&mut e.plugins)),
        None => f(&mut o.plugins),
    });
}

/// La place dans le document d'un rang compté comme à l'écran : ni repères d'envoi, ni choix de canal.
pub(crate) fn inserer(c: &mut Chaine, rang: Option<usize>, p: Plugin) {
    let mut vus = c.iter().enumerate().filter(|(_, p)| !p.est_un_repere());
    let la = rang.and_then(|r| vus.nth(r)).map_or(c.len(), |(i, _)| i);
    c.insert(la, p);
}

/// Agit sur la n-ième série du conteneur que `voulu` reconnaît, où qu'il soit.
pub(crate) fn dans(c: &mut Chaine, voulu: &dyn Fn(&Plugin) -> bool, n: usize, f: &mut dyn FnMut(&mut Chaine)) -> bool {
    c.iter_mut().any(|p| {
        if voulu(p) {
            return p.series_mut().get_mut(n).map(&mut *f).is_some();
        }
        p.series_mut().iter_mut().any(|s| dans(s, voulu, n, f))
    })
}

/// Agit sur chaque bac attaché de ce lien.
fn membres(c: &mut Chaine, lien: Id, f: &mut dyn FnMut(&mut Chaine)) {
    for p in c.iter_mut() {
        match &mut p.fx_block {
            Some(b) if b.link_id == lien && !b.is_detached => f(&mut b.plugins),
            _ => p.series_mut().iter_mut().for_each(|s| membres(s, lien, f)),
        }
    }
}

/// Dans un bac attaché : son lien, et le bloc de la définition dont celui-ci est l'instance.
fn du_lien(c: &[Plugin], s: Serie) -> Option<(Id, Option<Id>)> {
    c.iter().find_map(|p| {
        let bac = p.fx_block.as_ref().filter(|b| !b.is_detached);
        let ici = bac.and_then(|b| match s {
            Serie::Racine => None,
            Serie::Bac(id) => (p.id == id).then_some((b.link_id, None)),
            Serie::Voie(id, _) => {
                let mut bloc = None;
                Plugin::parcourir(&b.plugins, &mut |q| bloc = bloc.or(q.link_group_id.filter(|_| q.id == id)));
                Some((b.link_id, Some(bloc?)))
            }
        });
        ici.or_else(|| p.series().iter().find_map(|v| du_lien(v, s)))
    })
}

pub(crate) fn existe(c: &[Plugin], s: Serie) -> bool {
    let mut la = s == Serie::Racine;
    Plugin::parcourir(c, &mut |p| {
        la |= match s {
            Serie::Racine => true,
            Serie::Voie(id, n) => p.id == id && p.rack.as_ref().is_some_and(|r| n < r.voices.len()),
            Serie::Bac(id) => p.id == id && p.fx_block.is_some(),
        }
    });
    la
}

/// Pose un étage neuf. Rend celui que cet hôte porte désormais.
pub fn poser(
    doc: &Document,
    h: Hote,
    s: Serie,
    rang: Option<usize>,
    (avec_pan, valeurs): (bool, Gain),
    ids: Ids,
) -> Result<(Document, Id), Faute> {
    let c = chaine(doc, h).ok_or(Faute::HoteInconnu)?;
    if !existe(c, s) {
        return Err(Faute::SerieInconnue);
    }
    let etage = valeurs.etage(ids(), avec_pan, None);
    let mut neuf = doc.clone();
    let (bloc, n) = match s {
        Serie::Racine => (None, 0),
        Serie::Voie(id, n) => (Some(id), n),
        Serie::Bac(id) => (Some(id), 0),
    };
    let Some((lien, de)) = du_lien(c, s) else {
        if h.envoi.is_some() && c.len() >= CAPACITE {
            return Err(Faute::Pleine);
        }
        let id = etage.id;
        sur_la_chaine(&mut neuf, h, |c| match bloc {
            None => inserer(c, rang, etage.clone()),
            Some(b) => _ = dans(c, &|p| p.id == b, n, &mut |c| inserer(c, rang, etage.clone())),
        });
        return Ok((neuf, id));
    };

    // La définition d'abord, puis une instance pour chaque bac attaché, à la même place.
    let definition = etage.id;
    let mut pose = false;
    for l in neuf.fx_links.iter_mut().filter(|l| l.id == lien) {
        pose = match de {
            None => {
                inserer(&mut l.plugins, rang, etage.clone());
                true
            }
            Some(b) => dans(&mut l.plugins, &|p| p.id == b, n, &mut |c| inserer(c, rang, etage.clone())),
        };
    }
    if !pose {
        return Err(Faute::Pleine);
    }
    let mut instance = |c: &mut Chaine| {
        let p = Plugin { id: ids(), link_group_id: Some(definition), ..etage.clone() };
        match de {
            None => inserer(c, rang, p),
            Some(b) => _ = dans(c, &|q| q.link_group_id == Some(b), n, &mut |c| inserer(c, rang, p.clone())),
        }
    };
    partout(&mut neuf, &|p| p.fx_block.as_ref().is_some_and(|b| b.link_id == lien), &mut |c| membres(c, lien, &mut instance));
    let mut ici = None;
    Plugin::parcourir(chaine(&neuf, h).ok_or(Faute::HoteInconnu)?, &mut |p| {
        ici = ici.or((p.link_group_id == Some(definition)).then_some(p.id));
    });
    ici.map(|id| (neuf, id)).ok_or(Faute::Pleine)
}

/// Pose un plugin au bout d'une chaîne.
pub fn ajouter(doc: &Document, h: Hote, p: Plugin) -> Option<Document> {
    chaine(doc, h)?;
    let mut neuf = doc.clone();
    sur_la_chaine(&mut neuf, h, |c| c.push(p.clone()));
    Some(neuf)
}

/// Agit sur les chaînes du projet qui portent ce que `voulu` reconnaît ; les autres ne sont pas recopiées.
fn partout(doc: &mut Document, voulu: &dyn Fn(&Plugin) -> bool, f: &mut dyn FnMut(&mut Chaine)) {
    let porte = |c: &Chaine| {
        let mut la = false;
        Plugin::parcourir(c, &mut |p| la |= voulu(p));
        la
    };
    let objet = |o: &Objet| porte(&o.plugins) || o.sends.iter().any(|e| porte(&e.plugins));
    for o in doc.items.iter_mut() {
        Objet::changer(o, &objet, &mut |o| {
            f(&mut o.plugins);
            o.sends.iter_mut().for_each(|e| f(&mut e.plugins));
        });
    }
    doc.stems.iter_mut().filter(|s| porte(&s.plugins)).for_each(|s| f(&mut s.plugins));
}

/// Un plugin du projet, et la chaîne qui le porte.
pub fn trouver(doc: &Document, id: Id) -> Option<(Hote, &Plugin)> {
    fn dans(c: &[Plugin], id: Id) -> Option<&Plugin> {
        c.iter().find_map(|p| if p.id == id { Some(p) } else { p.series().iter().find_map(|s| dans(s, id)) })
    }
    fn chez(o: &Objet, id: Id) -> Option<(Hote, &Plugin)> {
        let sienne = dans(&o.plugins, id).map(|p| (Hote { id: o.id, envoi: None }, p));
        let envois = || o.sends.iter().find_map(|e| Some((Hote { id: o.id, envoi: Some(e.aux_id) }, dans(&e.plugins, id)?)));
        sienne.or_else(envois).or_else(|| o.enfants().iter().find_map(|o| chez(o, id)))
    }
    let objets = doc.items.iter().find_map(|o| chez(o, id));
    objets.or_else(|| doc.stems.iter().find_map(|s| Some((Hote { id: s.id, envoi: None }, dans(&s.plugins, id)?))))
}

/// Règle un étage, et avec lui tous ceux qui lui sont liés.
pub fn regler(doc: &Document, id: Id, v: Gain) -> Document {
    let lien = trouver(doc, id).and_then(|(_, p)| p.link_group_id);
    let vise =
        |p: &Plugin| p.visage_gain().is_some() && (p.id == id || lien.is_some_and(|l| p.link_group_id == Some(l) || p.id == l));
    fn ecrire(c: &mut Chaine, vise: &dyn Fn(&Plugin) -> bool, v: Gain) {
        for p in c.iter_mut() {
            if vise(p) {
                let etat = v.etat(&p.identifier);
                p.state_xml = Some(Brut::de(&etat));
            }
            p.series_mut().iter_mut().for_each(|s| ecrire(s, vise, v));
        }
    }
    let mut neuf = doc.clone();
    partout(&mut neuf, &vise, &mut |c| ecrire(c, &vise, v));
    if lien.is_some() {
        neuf.fx_links.iter_mut().for_each(|l| ecrire(&mut l.plugins, &vise, v));
    }
    neuf
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn ids() -> impl FnMut() -> Id {
        let mut n = 0;
        move || {
            n += 1;
            Id([n; 16])
        }
    }

    /// Deux objets, chacun un membre du même bac, dont la définition porte un bloc parallèle de deux branches.
    fn projet() -> Document {
        let u = |n: u8| Id([n; 16]).to_string();
        let plugin = |n: u8, lien: Option<u8>| {
            json!({"id": u(n), "name": "P", "manufacturer": "", "identifier": "x", "formatName": "", "isEnabled": true,
                "linkGroupID": lien.map(u)})
        };
        let bloc = |n: u8, lien| {
            let mut p = plugin(n, lien);
            p["rack"] = json!({"voices": [[], []]});
            p
        };
        let objet = |o: u8, b: u8, r: u8| {
            let mut bac = plugin(b, None);
            bac["fxBlock"] = json!({"linkID": u(200), "plugins": [bloc(r, Some(201))]});
            json!({"id": u(o), "startTime": 0, "duration": 1, "lane": o, "volume": 0, "pan": 0, "stemID": u(100), "sends": [],
                "kind": {"type": "aux"}, "plugins": [bac]})
        };
        let main = json!({"id": u(100), "name": "Main", "colorIndex": 0, "format": "stereo", "muted": false, "plugins": []});
        let lien = json!({"id": u(200), "name": "L", "plugins": [bloc(201, None)]});
        let p = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [main], "fxLinks": [lien],
            "items": [objet(101, 111, 121), objet(102, 112, 122)]});
        Document::lire(p.to_string().as_bytes()).unwrap()
    }

    #[test]
    fn a_stage_in_an_attached_bin_reaches_every_member_and_is_set_everywhere() {
        let (doc, n) = (projet(), |n: u8| Id([n; 16]));
        let hote = Hote { id: n(101), envoi: None };
        let v = Gain { db: -6.0, pan: 0.0, muet: false };
        let (doc, id) = poser(&doc, hote, Serie::Voie(n(121), 1), None, (false, v), &mut ids()).unwrap();
        let definition = trouver(&doc, id).unwrap().1.link_group_id;
        assert_eq!(doc.fx_links[0].plugins[0].series()[1].first().map(|p| p.id), definition);
        let lues = |doc: &Document| -> Vec<f32> {
            let mut out = vec![];
            for o in doc.items.iter() {
                Plugin::parcourir(&o.plugins, &mut |p| out.extend(Gain::lu(p).map(|g| g.db)));
            }
            Plugin::parcourir(&doc.fx_links[0].plugins, &mut |p| out.extend(Gain::lu(p).map(|g| g.db)));
            out
        };
        assert_eq!(lues(&doc), [-6.0; 3]);
        assert_eq!(lues(&regler(&doc, id, Gain { db: 3.0, ..v })), [3.0; 3]);
    }

    #[test]
    fn an_unknown_place_is_refused_and_a_root_stage_goes_where_asked() {
        let (doc, n) = (projet(), |n: u8| Id([n; 16]));
        let pose = |h, s, r| poser(&doc, Hote { id: n(h), envoi: None }, s, r, (true, Gain::default()), &mut ids());
        assert_eq!(pose(9, Serie::Racine, None).unwrap_err(), Faute::HoteInconnu);
        assert_eq!(pose(101, Serie::Voie(n(121), 2), None).unwrap_err(), Faute::SerieInconnue);
        let (neuf, id) = pose(101, Serie::Racine, Some(0)).unwrap();
        assert_eq!(neuf.trouver(n(101)).unwrap().plugins[0].id, id);
        assert_eq!(trouver(&neuf, id).unwrap().0.id, n(101));
    }
}
