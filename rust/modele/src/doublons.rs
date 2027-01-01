//! Les identifiants de plugins portés deux fois. Détectés et dits ; la réparation arrive au lot 4 (L1-8).

use crate::montre::Mots;
use crate::objet::{Objet, Plugin};
use crate::{Document, Id};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

#[derive(Clone, Debug, PartialEq)]
pub struct Site {
    pub hote: Id,
    pub est_stem: bool,
    pub nom_hote: String,
    pub plugin: String,
    /// Le FX link du bac qui le porte, et son nom s'il est connu.
    pub lien: Option<(Id, Option<String>)>,
    pub chemin: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Doublon {
    pub id: Id,
    /// Dans l'ordre du fichier : le premier garde son identifiant.
    pub sites: Vec<Site>,
}

/// Chaque entrée de chaîne du projet, avec son hôte et son chemin JSON.
fn visiter<'a>(doc: &'a Document, f: &mut Visite<'a, '_>) {
    for (i, o) in doc.items.iter().enumerate() {
        objet(o, &|| format!("items[{i}]"), f);
    }
    for (i, s) in doc.stems.iter().enumerate() {
        chaine(&s.plugins, Hote::Stem(s), None, &|| format!("stems[{i}].plugins"), f);
    }
}

#[derive(Clone, Copy)]
enum Hote<'a> {
    Objet(&'a Objet),
    Stem(&'a crate::Stem),
}

type Visite<'a, 'f> = dyn FnMut(&'a Plugin, Hote<'a>, Option<Id>, &dyn Fn() -> String) + 'f;

fn objet<'a>(o: &'a Arc<Objet>, ici: &dyn Fn() -> String, f: &mut Visite<'a, '_>) {
    let h = Hote::Objet(o);
    chaine(&o.plugins, h, None, &|| ici() + ".plugins", f);
    chaine(o.instruments(), h, None, &|| ici() + ".instruments", f);
    if let Some(ara) = &o.ara_source {
        f(&ara.plugin, h, None, &|| ici() + ".araSource.plugin");
    }
    for (j, s) in o.sends.iter().enumerate() {
        chaine(&s.plugins, h, None, &|| format!("{}.sends[{j}].plugins", ici()), f);
    }
    for (j, e) in o.enfants().iter().enumerate() {
        objet(e, &|| format!("{}.kind.children[{j}]", ici()), f);
    }
}

fn chaine<'a>(c: &'a [Plugin], h: Hote<'a>, lien: Option<Id>, ici: &dyn Fn() -> String, f: &mut Visite<'a, '_>) {
    for (k, p) in c.iter().enumerate() {
        let la = || format!("{}[{k}]", ici());
        let lien = p.fx_block.as_ref().map(|b| b.link_id).or(lien);
        f(p, h, lien, &la);
        if let Some(r) = &p.rack {
            for (v, voie) in r.voices.iter().enumerate() {
                chaine(voie, h, lien, &|| format!("{}.rack.voices[{v}]", la()), f);
            }
        } else if let Some(b) = &p.fx_block {
            chaine(&b.plugins, h, lien, &|| la() + ".fxBlock.plugins", f);
        }
    }
}

pub fn chercher(doc: &Document, mots: &Mots) -> Vec<Doublon> {
    let (mut vus, mut doubles) = (HashSet::new(), HashSet::new());
    visiter(doc, &mut |p, _, _, _| {
        if !vus.insert(p.id) {
            doubles.insert(p.id);
        }
    });
    if doubles.is_empty() {
        return vec![];
    }
    let noms: HashMap<Id, &str> = doc.fx_links.iter().map(|l| (l.id, l.name.as_str())).collect();
    let mut out: Vec<Doublon> = vec![];
    visiter(doc, &mut |p, hote, lien, ici| {
        if !doubles.contains(&p.id) {
            return;
        }
        let (id, est_stem, nom_hote) = match hote {
            Hote::Objet(o) => (o.id, false, mots.nom(o)),
            Hote::Stem(s) => (s.id, true, s.name.clone()),
        };
        let lien = lien.map(|l| (l, noms.get(&l).map(|n| n.to_string())));
        let site = Site { hote: id, est_stem, nom_hote, plugin: p.name.clone(), lien, chemin: ici() };
        match out.iter_mut().find(|d| d.id == p.id) {
            Some(d) => d.sites.push(site),
            None => out.push(Doublon { id: p.id, sites: vec![site] }),
        }
    });
    out
}

/// De quoi réparer le fichier à la main. Le texte de `PluginIDReport.swift`.
pub fn rapport(fichier: &str, doublons: &[Doublon]) -> String {
    let net = |s: &str| -> String {
        s.chars().map(|c| if c < ' ' || matches!(c, '\u{85}' | '\u{2028}' | '\u{2029}') { ' ' } else { c }).collect()
    };
    let entrees: usize = doublons.iter().map(|d| d.sites.len()).sum();
    let mut liste = String::new();
    for (n, d) in doublons.iter().enumerate() {
        liste += &format!("{}. id {}  -  plugin \"{}\"\n", n + 1, d.id, net(d.sites.first().map_or("", |s| &s.plugin)));
        for (i, s) in d.sites.iter().enumerate() {
            let lien = s.lien.as_ref().and_then(|l| l.1.as_ref()).map_or(String::new(), |l| format!(", fx link \"{}\"", net(l)));
            let (marque, genre) = (if i == 0 { "KEEP" } else { "FIX " }, if s.est_stem { "stem" } else { "object" });
            liste += &format!("   {marque}  {genre} \"{}\" ({}){lien}\n         path: {}\n", net(&s.nom_hote), s.hote, s.chemin);
        }
    }
    include_str!("doublons.txt")
        .replace("\r\n", "\n")
        .replace("{file}", &net(fichier))
        .replace("{copies}", &(entrees - doublons.len()).to_string())
        .replace("{ids}", &doublons.len().to_string())
        .replace("{entries}", &entrees.to_string())
        .replace("{list}\n", &liste)
}
