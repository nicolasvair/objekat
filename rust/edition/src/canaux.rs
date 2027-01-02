//! Les canaux d'une chaîne : combien de fils arrivent devant chaque carte, et ce qu'on a choisi d'y garder (M-LIE-01 à 08). Un câble est
//! le fil qui entre dans la carte d'un rang visible de sa série ; le dernier rang est la sortie.

use crate::Ids;
use crate::chaines::{entree, serie, serie_de, serie_de_la_definition, situer, sur_la_serie};
use crate::etages::{Chaine, Hote, Serie, chaine, sur_les_lies};
use crate::liens;
use objekat_modele::objet::{Canaux, ChoixCanal, Objet, Plugin, Somme};
use objekat_modele::{Document, Id};
use std::collections::{HashMap, HashSet};

/// Les entrées et les sorties d'un plugin.
pub type Largeur = (i32, i32);

/// Ce que le document ne dit pas.
pub struct Mesures<'a> {
    /// Celle d'un plugin externe ouvert ; les autres laissent passer la largeur qui vient.
    pub plugin: &'a dyn Fn(Id) -> Option<Largeur>,
    /// Les canaux d'un fichier ; aucun s'il ne se lit pas.
    pub fichier: &'a dyn Fn(&str) -> Option<i32>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Choix {
    Stereo,
    Un(Somme),
}

pub const TOUS: [Choix; 4] = [Choix::Stereo, Choix::Un(Somme::Gauche), Choix::Un(Somme::Droite), Choix::Un(Somme::Somme)];

impl Choix {
    pub fn mot(self) -> &'static str {
        match self {
            Self::Stereo => "stereo",
            Self::Un(s) => s.mot(),
        }
    }

    pub fn lire(mot: &str) -> Option<Self> {
        TOUS.into_iter().find(|c| c.mot() == mot)
    }

    fn canaux(self) -> Canaux {
        match self {
            Self::Stereo => Canaux::Stereo,
            Self::Un(Somme::Gauche) => Canaux::Gauche,
            Self::Un(Somme::Droite) => Canaux::Droite,
            Self::Un(Somme::Somme) => Canaux::Centre,
        }
    }

    fn de(c: Canaux) -> Self {
        TOUS.into_iter().find(|x| x.canaux() == c).unwrap_or(Self::Stereo)
    }
}

/// Un câble, et ce qu'on peut y choisir.
#[derive(Clone, Debug, PartialEq)]
pub struct Cable {
    pub serie: Serie,
    pub rang: usize,
    /// Ce qui arrive là, avant le choix qui y est écrit.
    pub largeur: i32,
    pub choix: Choix,
    /// Écrit : sur le câble, au fichier, ou chez le plugin.
    pub explicite: bool,
    pub offerts: &'static [Choix],
    /// L'entrée de la chaîne qui porte le choix.
    pub repere: Option<Id>,
    /// La tête d'un clip stéréo : le choix est celui du fichier.
    pub fichier: bool,
    /// Le câble est déjà mono : le choix est gardé, sans effet.
    pub inerte: bool,
    /// La carte où il entre.
    pub entrant: Option<Id>,
    pub une_entree: bool,
}

fn visible(p: &&Plugin) -> bool {
    !p.est_un_repere()
}

/// La place dans le document de ce qui sépare deux cartes : avant la carte de ce rang.
fn entre_deux(c: &[Plugin], rang: usize) -> std::ops::Range<usize> {
    let mut cartes = c.iter().enumerate().filter(|(_, p)| visible(p)).map(|(k, _)| k);
    let de = if rang == 0 { Some(0) } else { cartes.nth(rang - 1).map(|k| k + 1) };
    let de = de.unwrap_or(c.len());
    de..cartes.next().filter(|k| *k >= de).unwrap_or(c.len())
}

fn choix_ecrit(c: &[Plugin], rang: usize) -> Option<&Plugin> {
    c[entre_deux(c, rang)].iter().find(|p| p.channel_pick.is_some())
}

/// Écrit un choix sur ce câble, ou l'efface ; un choix déjà là garde son identifiant.
fn ecrire(c: &mut Chaine, rang: usize, choix: Choix, neuf: Id) {
    let trou = entre_deux(c, rang);
    let la = trou.clone().find(|k| c[*k].channel_pick.is_some());
    match (choix, la) {
        (Choix::Stereo, Some(k)) => _ = c.remove(k),
        (Choix::Stereo, None) => {}
        (Choix::Un(mode), Some(k)) => c[k].channel_pick.iter_mut().for_each(|p| p.mode = mode),
        (Choix::Un(mode), None) => {
            let choix = Some(Box::new(ChoixCanal { mode, reste: Default::default() }));
            c.insert(trou.start, Plugin { channel_pick: choix, color_index: Some(0), ..Plugin::nouveau(neuf, "", "", "", "") });
        }
    }
}

/// Le choix que porte le fichier de cet objet ; aucun : il n'en a pas à faire.
fn choix_du_fichier(o: Option<&Objet>, m: &Mesures) -> Option<Canaux> {
    let o = o.filter(|o| o.definition_id.is_none())?;
    (!o.est_image() && (m.fichier)(&o.clip()?.file_path) == Some(2)).then_some(o.channel_mode)
}

/// Combien de canaux sortent d'un plugin où il en entre `n`.
fn apres((entrees, sorties): Largeur, n: i32) -> i32 {
    let large = entrees.max(sorties).max(1);
    match entrees {
        _ if n <= 1 => large,
        1 => sorties.max(1),
        _ => n.max(large),
    }
}

/// Suit le fil d'une série, et note ce qui arrive devant chaque carte.
fn parcourir(
    doc: &Document,
    m: &Mesures,
    c: &[Plugin],
    (ici, mut n): (Serie, i32),
    eteint: bool,
    vers: &mut HashMap<(Serie, usize), i32>,
) -> i32 {
    let mut rang = 0;
    let mut choisi = false;
    for p in c {
        if p.channel_pick.is_some() {
            vers.entry((ici, rang)).or_insert(n);
            if !eteint && !choisi {
                n = n.min(1);
            }
            choisi = true;
            continue;
        }
        if p.send_marker.is_some() {
            continue;
        }
        vers.entry((ici, rang)).or_insert(n);
        (rang, choisi) = (rang + 1, false);
        if let Some(b) = &p.fx_block {
            let eteint = eteint || !liens::allume(doc, b);
            n = parcourir(doc, m, &b.plugins, (Serie::Bac(p.id), n), eteint, vers);
        } else if p.rack.is_some() {
            let voies = p.series().iter().enumerate();
            n = voies.map(|(k, v)| parcourir(doc, m, v, (serie_de(p, k), n), eteint, vers)).max().unwrap_or(n);
        } else if let Some(l) = (m.plugin)(p.id).filter(|(entrees, _)| !eteint && p.is_enabled && *entrees > 0) {
            n = apres(l, n);
        }
    }
    vers.entry((ici, rang)).or_insert(n);
    n
}

/// Les câbles d'une chaîne, série par série. Un envoi n'en a pas ; aucun hôte : rien.
pub fn cables(doc: &Document, h: Hote, m: &Mesures) -> Option<Vec<Cable>> {
    let c = chaine(doc, h)?;
    if h.envoi.is_some() {
        return Some(vec![]);
    }
    let o = doc.trouver(h.id);
    let fichier = choix_du_fichier(o, m);
    let source = o.and_then(Objet::clip).and_then(|c| (m.fichier)(&c.file_path)).filter(|n| *n >= 1).map_or(2, |n| n.min(2));
    let entre = if fichier.is_some_and(|c| c != Canaux::Stereo) { 1 } else { source };
    let mut largeurs = HashMap::new();
    parcourir(doc, m, c, (Serie::Racine, entre), false, &mut largeurs);

    fn voir(
        c: &[Plugin],
        ici: Serie,
        m: &Mesures,
        (fichier, source): (Option<Canaux>, i32),
        l: &HashMap<(Serie, usize), i32>,
        out: &mut Vec<Cable>,
    ) {
        let cartes: Vec<&Plugin> = c.iter().filter(visible).collect();
        for rang in 0..=cartes.len() {
            let (carte, repere) = (cartes.get(rang).copied(), choix_ecrit(c, rang));
            let tete = fichier.filter(|_| rang == 0 && ici == Serie::Racine);
            let largeur = if tete.is_some() { source } else { l.get(&(ici, rang)).copied().unwrap_or(2) };
            let simple = carte.filter(|p| !p.est_contenant());
            let une_entree = simple.is_some_and(|p| (m.plugin)(p.id).is_some_and(|(n, _)| n == 1));
            let mono = largeur <= 1;
            let (mut choix, mut explicite, mut inerte) = (Choix::Stereo, false, false);
            if let Some(c) = tete.filter(|c| *c != Canaux::Stereo) {
                (choix, explicite) = (Choix::de(c), true);
            } else if let Some(p) = repere.and_then(|p| p.channel_pick.as_ref()) {
                (choix, explicite, inerte) = (Choix::Un(p.mode), true, mono);
            } else if let Some(p) = simple.filter(|_| une_entree && !mono) {
                (choix, explicite) = (Choix::Un(p.mono_fold.unwrap_or(Somme::Somme)), p.mono_fold.is_some());
            }
            let offerts: &[Choix] = match () {
                _ if tete.is_some() => &TOUS,
                _ if mono => &[],
                _ if une_entree => &TOUS[1..],
                _ => &TOUS,
            };
            out.push(Cable {
                serie: ici,
                rang,
                largeur,
                choix,
                explicite,
                offerts,
                repere: repere.map(|p| p.id),
                fichier: tete.is_some(),
                inerte,
                entrant: carte.map(|p| p.id),
                une_entree,
            });
        }
        for p in c {
            p.series().iter().enumerate().for_each(|(k, s)| voir(s, serie_de(p, k), m, (None, 2), l, out));
        }
    }
    let mut out = vec![];
    voir(c, Serie::Racine, m, (fichier, source), &largeurs, &mut out);
    Some(out)
}

/// La largeur qui entre dans ce plugin, choix compris.
pub fn largeur_a_l_entree(doc: &Document, h: Hote, id: Id, m: &Mesures) -> Option<i32> {
    let c = cables(doc, h, m)?.into_iter().find(|c| c.entrant == Some(id))?;
    let choisi = c.explicite && !c.inerte && c.choix != Choix::Stereo && (c.repere.is_some() || c.fichier);
    Some(if choisi { c.largeur.min(1) } else { c.largeur })
}

/// Ce que dit le câble qui entre dans ce plugin.
pub fn choix_devant(c: &[Plugin], id: Id) -> Option<Somme> {
    let (s, rang) = situer(c, id)?;
    choix_ecrit(serie(c, s)?, rang)?.channel_pick.as_ref().map(|p| p.mode)
}

/// Pourquoi un choix ne s'écrit pas.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Faute {
    HoteInconnu,
    Envoi,
    SerieInconnue,
    HorsSerie,
    Mono,
    PasOffert,
    PasUnPlugin,
}

impl Faute {
    pub fn mot(self) -> &'static str {
        match self {
            Self::HoteInconnu => "not_found",
            Self::Envoi => "send_chain",
            Self::SerieInconnue => "no_such_series",
            Self::HorsSerie => "out_of_range",
            Self::Mono => "mono_cable",
            Self::PasOffert => "not_offered",
            Self::PasUnPlugin => "not_leaf",
        }
    }
}

/// Le projet changé, et combien de chaînes le sont ; rien : c'était déjà ainsi.
pub type Ecrit = Result<Option<(Document, usize)>, Faute>;

pub fn choisir(doc: &Document, h: Hote, (s, rang): (Serie, usize), choix: Choix, m: &Mesures, ids: Ids) -> Ecrit {
    let c = chaine(doc, h).ok_or(Faute::HoteInconnu)?;
    if h.envoi.is_some() {
        return Err(Faute::Envoi);
    }
    let la = serie(c, s).ok_or(Faute::SerieInconnue)?;
    if rang > la.iter().filter(visible).count() {
        return Err(Faute::HorsSerie);
    }
    let cable = cables(doc, h, m).and_then(|l| l.into_iter().find(|c| (c.serie, c.rang) == (s, rang)));
    let cable = cable.ok_or(Faute::SerieInconnue)?;
    if cable.offerts.is_empty() {
        return Err(Faute::Mono);
    }
    if !cable.offerts.contains(&choix) {
        return Err(Faute::PasOffert);
    }
    // Un plugin à une entrée qui gardait son propre choix le rend au câble.
    let rend = cable.entrant.filter(|_| choix != Choix::Stereo && cable.une_entree);
    let rend = rend.filter(|id| entree(c, *id).is_some_and(|p| p.mono_fold.is_some()));
    let ecrit = choix_ecrit(la, rang).and_then(|p| p.channel_pick.as_ref()).map_or(Choix::Stereo, |p| Choix::Un(p.mode));
    let avant = if cable.fichier { Choix::de(doc.trouver(h.id).map_or(Canaux::Stereo, |o| o.channel_mode)) } else { ecrit };
    if avant == choix && rend.is_none() {
        return Ok(None);
    }

    let (mut neuf, oublier) = (doc.clone(), |p: &mut Plugin| p.mono_fold = None);
    if cable.fichier {
        crate::arbre::modifier(&mut neuf, h.id, |o| o.channel_mode = choix.canaux());
        rend.into_iter().for_each(|id| neuf.changer_les_plugins(&|p| p.id == id, &mut |p| oublier(p)));
        return Ok(Some((neuf, 1)));
    }
    let id = ids();
    let Some((lien, sa_serie)) = serie_de_la_definition(c, s) else {
        rend.into_iter().for_each(|id| neuf.changer_les_plugins(&|p| p.id == id, &mut |p| oublier(p)));
        let neuf = crate::chaines::changer(&neuf, h, ids, |c, _| sur_la_serie(c, s, &mut |c| ecrire(c, rang, choix, id)));
        return Ok(Some((neuf, 1)));
    };
    // Dans un bac attaché, le câble est celui de la définition : chaque membre suit.
    let definition = rend.and_then(|id| entree(c, id)?.link_group_id);
    if let Some(d) = definition {
        neuf.changer_les_plugins(&|p| p.link_group_id == Some(d), &mut |p| oublier(p));
        liens::sur_la_definition(&mut neuf, d, &mut |p| oublier(p));
    }
    let neuf = liens::changer_la_definition(&neuf, lien, ids, |c, _| {
        sur_la_serie(c, sa_serie, &mut |c| ecrire(c, rang, choix, id));
    });
    let hotes: HashSet<Id> = liens::membres_de(&neuf, lien).iter().filter(|m| !m.bac.is_detached).map(|m| m.hote).collect();
    Ok(Some((neuf, hotes.len().max(1))))
}

/// Ce que lit un plugin à une entrée. Derrière un câble stéréo, le choix s'écrit sur le câble ; sinon chez lui et ceux qui lui sont liés.
pub fn replier(doc: &Document, h: Hote, id: Id, vers: Somme, m: &Mesures, ids: Ids) -> Ecrit {
    let c = chaine(doc, h).ok_or(Faute::HoteInconnu)?;
    let p = entree(c, id).filter(|p| !p.est_contenant()).ok_or(Faute::PasUnPlugin)?;
    if let (None, Some(ou)) = (h.envoi, situer(c, id)) {
        let cable = cables(doc, h, m).unwrap_or_default().into_iter().find(|c| (c.serie, c.rang) == ou);
        if cable.is_some_and(|c| c.une_entree && c.largeur >= 2) {
            return choisir(doc, h, ou, Choix::Un(vers), m, ids);
        }
    }
    let (mut n, lien) = (0, p.link_group_id);
    doc.parcourir_les_plugins(&mut |p, _| {
        let sien = p.id == id || (lien.is_some() && p.link_group_id == lien);
        n += usize::from(sien && p.mono_fold != Some(vers));
    });
    let mut neuf = doc.clone();
    sur_les_lies(&mut neuf, id, &mut |p| p.mono_fold = Some(vers));
    let change = n > 0 || neuf.fx_links != doc.fx_links;
    Ok(change.then_some((neuf, n)))
}

/// Les choix qui s'en vont avec ces plugins : ceux qui laissaient un câble stéréo entrer dans un plugin mono. Vrai : celui du fichier aussi.
pub fn emportes(doc: &Document, h: Hote, noms: &HashSet<Id>, m: &Mesures) -> (HashSet<Id>, bool) {
    let mono = |id: &Id| (m.plugin)(*id).is_some_and(|(n, sorties)| n == 1 && sorties <= 1);
    if !noms.iter().any(mono) {
        return Default::default();
    }
    let siens = |c: &Cable| c.explicite && c.entrant.is_some_and(|id| noms.contains(&id) && mono(&id));
    let l: Vec<Cable> = cables(doc, h, m).unwrap_or_default().into_iter().filter(siens).collect();
    (l.iter().filter(|c| !c.fichier).filter_map(|c| c.repere).collect(), l.iter().any(|c| c.fichier))
}

/// Les mêmes, dans la définition d'un FX link, lus chez ses membres.
pub fn emportes_de_la_definition(doc: &Document, lien: Id, noms: &HashSet<Id>, m: &Mesures) -> HashSet<Id> {
    let Some(l) = liens::lien(doc, lien) else { return HashSet::new() };
    let (mut out, mut vus) = (HashSet::new(), HashSet::new());
    for membre in liens::membres_de(doc, lien).iter().filter(|m| !m.bac.is_detached) {
        let mut siens: HashMap<Id, Id> = HashMap::new();
        Plugin::parcourir(&membre.bac.plugins, &mut |p| {
            let d = p.link_group_id.filter(|d| noms.contains(d) && !vus.contains(d) && !p.est_contenant());
            siens.extend(d.map(|d| (p.id, d)));
        });
        let h = Hote { id: membre.hote, envoi: None };
        for (id, d) in siens {
            if emportes(doc, h, &HashSet::from([id]), m).0.is_empty() {
                continue;
            }
            vus.insert(d);
            let choix = situer(&l.plugins, d).and_then(|(s, rang)| choix_ecrit(serie(&l.plugins, s)?, rang));
            out.extend(choix.map(|p| p.id));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::etages::trouver;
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

    const H: Hote = Hote { id: Id([1; 16]), envoi: None };

    /// Un clip, et sa chaîne : 11 à 19 une entrée et une sortie, 21 à 29 une entrée et deux sorties, 31 à 39 stéréo.
    fn projet(chaine: serde_json::Value) -> Document {
        let main =
            json!({"id": n(100).to_string(), "name": "Main", "colorIndex": 0, "format": "stereo", "muted": false, "plugins": []});
        let clip = json!({"id": n(1).to_string(), "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0,
            "plugins": chaine, "kind": {"type": "clip", "filePath": "/a.wav"}});
        let t = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [main], "items": [clip]});
        Document::lire(t.to_string().as_bytes()).unwrap()
    }

    fn p(k: u8) -> serde_json::Value {
        json!({"id": n(k).to_string(), "name": "P", "manufacturer": "", "identifier": "x", "formatName": "VST3", "isEnabled": true})
    }

    fn mesures<T>(canaux: i32, f: impl FnOnce(&Mesures) -> T) -> T {
        let plugin = |id: Id| Some([(1, 1), (1, 2), (2, 2)][usize::from(id.0[0] / 10).checked_sub(1)?.min(2)]);
        f(&Mesures { plugin: &plugin, fichier: &|_| Some(canaux) })
    }

    fn largeurs(doc: &Document, canaux: i32) -> Vec<(i32, &'static str, bool)> {
        mesures(canaux, |m| cables(doc, H, m).unwrap()).iter().map(|c| (c.largeur, c.choix.mot(), c.explicite)).collect()
    }

    fn choisi(doc: &Document, ou: (Serie, usize), c: Choix) -> Ecrit {
        mesures(2, |m| choisir(doc, H, ou, c, m, &mut ids()))
    }

    #[test]
    fn the_width_follows_what_is_crossed() {
        let doc = projet(json!([p(31), p(11), p(21), p(31)]));
        assert_eq!(largeurs(&doc, 2)[1..], [(2, "sum", false), (1, "stereo", false), (2, "stereo", false), (2, "stereo", false)]);
        let voies = json!({"id": n(9).to_string(), "name": "//", "manufacturer": "", "identifier": "", "formatName": "", "isEnabled": true,
            "rack": {"voices": [[p(11)], []]}});
        let doc = projet(json!([p(11), voies]));
        // La somme des branches est aussi large que la plus large.
        let l = largeurs(&doc, 1);
        assert_eq!(l.iter().map(|c| c.0).collect::<Vec<_>>(), [1, 1, 1, 1, 1, 1]);
    }

    #[test]
    fn a_choice_is_written_once_and_taken_away() {
        let doc = projet(json!([p(31), p(32)]));
        let un = Choix::Un(Somme::Droite);
        let (apres, n1) = choisi(&doc, (Serie::Racine, 1), un).unwrap().unwrap();
        assert_eq!((n1, &largeurs(&apres, 2)[1..]), (1, &[(2, "right", true), (2, "stereo", false)][..]));
        assert_eq!(choisi(&apres, (Serie::Racine, 1), un), Ok(None));
        assert_eq!(choisi(&projet(json!([p(11)])), (Serie::Racine, 1), un), Err(Faute::Mono));
        assert_eq!(choisi(&apres, (Serie::Racine, 3), un), Err(Faute::HorsSerie));
        assert_eq!(choisi(&apres, (Serie::Racine, 1), Choix::Stereo).unwrap().unwrap().0, doc);
    }

    #[test]
    fn the_head_of_a_clip_is_its_file() {
        let doc = projet(json!([p(31)]));
        let (apres, _) = choisi(&doc, (Serie::Racine, 0), Choix::Un(Somme::Gauche)).unwrap().unwrap();
        let o = apres.trouver(n(1)).unwrap();
        assert_eq!((o.channel_mode, o.plugins.len()), (Canaux::Gauche, 1));
        assert_eq!(largeurs(&apres, 2), [(2, "left", true), (2, "stereo", false)]);
    }

    /// Les branches des instruments restent en tête, un choix posé au premier câble passe derrière.
    #[test]
    fn a_choice_at_the_head_stays_behind_the_instruments() {
        let bloc = json!({"id": n(9).to_string(), "name": "//", "manufacturer": "", "identifier": "", "formatName": "", "isEnabled": true,
            "rack": {"voices": [[], []], "wetDb": [0, 0], "instrumentSlots": [true, true]}});
        let clip = json!({"id": n(1).to_string(), "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0, "plugins": [bloc, p(31)],
            "instruments": [p(41), p(42)], "kind": {"type": "midiClip", "notes": [], "lengthBeats": 4}});
        let t = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [], "items": [clip]});
        let doc = Document::lire(t.to_string().as_bytes()).unwrap();
        let (apres, _) = choisi(&doc, (Serie::Racine, 0), Choix::Un(Somme::Gauche)).unwrap().unwrap();
        let c = chaine(&apres, H).unwrap();
        assert!(c[0].est_le_bloc_des_instruments() && c[1].channel_pick.is_some() && c[2].id == n(31));
    }

    #[test]
    fn a_one_input_plugin_hands_its_own_choice_to_the_cable_and_leaves_with_it() {
        let mut mono = p(11);
        mono["monoFold"] = "left".into();
        let doc = projet(json!([p(31), mono]));
        assert_eq!(choisi(&doc, (Serie::Racine, 1), Choix::Stereo), Err(Faute::PasOffert));
        let (apres, _) = mesures(2, |m| replier(&doc, H, n(11), Somme::Droite, m, &mut ids())).unwrap().unwrap();
        assert_eq!(trouver(&apres, n(11)).unwrap().1.mono_fold, None);
        assert_eq!(choix_devant(chaine(&apres, H).unwrap(), n(11)), Some(Somme::Droite));
        let parti = |k| mesures(2, |m| emportes(&apres, H, &HashSet::from([n(k)]), m));
        assert_eq!((parti(11), parti(31)), ((HashSet::from([n(200)]), false), Default::default()));
        assert_eq!(mesures(2, |m| largeur_a_l_entree(&apres, H, n(11), m)), Some(1));
    }
}
