//! Les identifiants de plugins portés deux fois. Détectés et dits ; refaits si on le demande.

use crate::courbes::Cible;
use crate::json::{Brut, Liste};
use crate::montre::Mots;
use crate::objet::{Genre, Objet, Plugin};
use crate::{Document, Id};
use serde_json::Value;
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

/// Le premier garde l'identifiant, les suivants en reçoivent un neuf, que suivent les courbes et les réglages liés de leur hôte. Rend combien.
pub fn reparer(doc: &mut Document, ids: &mut dyn FnMut() -> Id) -> usize {
    let mut r = Reparation { vus: HashSet::new(), ids, refaits: 0, hotes: HashMap::new() };
    doc.items.iter_mut().for_each(|o| r.objet(Arc::make_mut(o)));
    for s in doc.stems.iter_mut() {
        let (id, mut ici) = (s.id, Ici::default());
        r.chaine(&mut s.plugins, &mut ici);
        r.hotes.insert(id, ici.neufs);
    }
    let Reparation { refaits, hotes, .. } = r;
    if let Some(mut l) = doc.control_mappings.as_ref().and_then(|m| serde_json::from_str::<Value>(&m.0).ok()) {
        for m in l.as_array_mut().into_iter().flatten() {
            let Some(cible) = m.get_mut("target") else { continue };
            let Some(hote) = ["objectID", "stemID"].iter().find_map(|k| Id::parse(cible.get(k)?.as_str()?)) else { continue };
            let suivre = |k: &mut Value| {
                let neuf = k.as_str().and_then(Id::parse).and_then(|k| hotes.get(&hote)?.get(&k));
                neuf.into_iter().for_each(|n| *k = n.to_string().into());
            };
            cible.get_mut("pluginKey").map(suivre);
            cible.get_mut("param").and_then(|p| p.get_mut("pluginKey")).map(suivre);
        }
        doc.control_mappings = Some(Brut(l.to_string().into()));
    }
    refaits
}

struct Reparation<'a> {
    vus: HashSet<Id>,
    ids: &'a mut dyn FnMut() -> Id,
    refaits: usize,
    /// Chez qui n'a pas gardé l'original, ce qui le remplace.
    hotes: HashMap<Id, HashMap<Id, Id>>,
}

/// Ce qui s'est passé chez un hôte.
#[derive(Default)]
struct Ici {
    gardes: HashSet<Id>,
    neufs: HashMap<Id, Id>,
}

impl Reparation<'_> {
    fn objet(&mut self, o: &mut Objet) {
        let mut ici = Ici::default();
        self.chaine(&mut o.plugins, &mut ici);
        let groupe = o.est_groupe();
        self.chaine(if groupe { &mut o.instruments_groupe } else { &mut o.instruments_clip }, &mut ici);
        if let Some(ara) = &mut o.ara_source {
            self.un(&mut ara.plugin, &mut ici);
        }
        o.sends.iter_mut().for_each(|s| self.chaine(&mut s.plugins, &mut ici));
        let suivre = |c: &mut Cible| {
            if let Some(n) = c.plugin_key.and_then(|k| ici.neufs.get(&k)) {
                c.plugin_key = Some(*n);
            }
        };
        if !ici.neufs.is_empty() {
            o.automation.iter_mut().for_each(|c| suivre(&mut c.param));
            o.automation_touch.iter_mut().for_each(suivre);
        }
        self.hotes.insert(o.id, ici.neufs);
        if let Genre::Groupe(g) = &mut o.kind {
            g.children.iter_mut().for_each(|e| self.objet(Arc::make_mut(e)));
        }
    }

    fn chaine(&mut self, c: &mut Liste<Plugin>, ici: &mut Ici) {
        if !c.rien() {
            c.iter_mut().for_each(|p| self.un(p, ici));
        }
    }

    fn un(&mut self, p: &mut Plugin, ici: &mut Ici) {
        if self.vus.insert(p.id) {
            ici.gardes.insert(p.id);
        } else {
            let neuf = (self.ids)();
            self.vus.insert(neuf);
            self.refaits += 1;
            if !ici.gardes.contains(&p.id) {
                ici.neufs.entry(p.id).or_insert(neuf);
            }
            p.id = neuf;
        }
        p.series_mut().iter_mut().for_each(|s| self.chaine(s, ici));
    }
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

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn the_first_keeps_its_id_and_the_others_take_their_curves_along() {
        let u = |n: u8| Id([n; 16]).to_string();
        let plugin =
            |n: u8| json!({"id": u(n), "name": "P", "manufacturer": "", "identifier": "x", "formatName": "", "isEnabled": true});
        let cible = json!({"type": "plugin", "pluginKey": u(9), "paramID": "0"});
        let objet = |n: u8, l: &[u8]| {
            json!({"id": u(n), "startTime": 0, "duration": 1, "lane": n, "volume": 0, "pan": 0, "kind": {"type": "aux"},
                "plugins": l.iter().map(|k| plugin(*k)).collect::<Vec<_>>(),
                "automation": [{"param": cible, "points": [{"t": 0, "v": 0}]}], "automationTouch": [cible]})
        };
        let lie = |o: u8| json!({"id": u(o + 50), "target": {"type": "param", "objectID": u(o), "param": cible}});
        let main =
            json!({"id": u(100), "name": "Main", "colorIndex": 0, "format": "stereo", "muted": false, "plugins": [plugin(9)]});
        let p = json!({"version": 62, "tempo": 120, "gridMode": "BPM", "stems": [main],
            "items": [objet(1, &[9, 9]), objet(2, &[9])], "controlMappings": [lie(1), lie(2)]});
        let mut doc = Document::lire(p.to_string().as_bytes()).unwrap();
        let mut k = 200;
        let refaits = reparer(&mut doc, &mut || {
            k += 1;
            Id([k; 16])
        });
        assert_eq!((refaits, chercher(&doc, &Mots::de("en"))), (3, vec![]));
        // L'hôte qui a gardé l'original garde ses courbes ; l'autre suit son plugin neuf.
        let suivi = |i: usize| {
            let o = &doc.items[i];
            (o.automation[0].param.plugin_key, o.automation_touch[0].plugin_key)
        };
        let neuf = doc.items[1].plugins[0].id;
        assert_eq!([suivi(0), suivi(1)], [(Some(Id([9; 16])), Some(Id([9; 16]))), (Some(neuf), Some(neuf))]);
        let l: Value = serde_json::from_str(&doc.control_mappings.unwrap().0).unwrap();
        assert_eq!(
            (&l[0]["target"]["param"]["pluginKey"], &l[1]["target"]["param"]["pluginKey"]),
            (&json!(u(9)), &json!(neuf.to_string()))
        );
    }
}
