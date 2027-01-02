//! Les FX links dont les membres attachés ne jouent pas le même état (`FXLinkDivergence.swift`). L'état est décodé jusqu'à ce que le plugin
//! joue : deux instances qui s'entendent pareil n'écrivent pas les mêmes octets. Ce qu'on ne sait pas lire n'est pas comparé.

use crate::chaines::feuilles;
use crate::liens::bacs;
use objekat_modele::etat::Etat;
use objekat_modele::json::Brut;
use objekat_modele::objet::{Objet, Plugin};
use objekat_modele::{Document, Id};
use std::collections::{BTreeMap, HashMap};
use std::fmt::Write;

/// Un plugin de la définition dont les membres ne sont pas tous d'accord.
#[derive(Clone, Debug, PartialEq)]
pub struct Divergence {
    pub lien: Id,
    pub nom: String,
    pub definition: Id,
    pub plugin: String,
    /// Dans l'ordre du projet.
    pub membres: Vec<Membre>,
    /// La définition joue ce que jouent le plus de membres.
    pub en_majorite: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Membre {
    pub hote: Id,
    pub nom: String,
    pub bac: Id,
    pub instance: Id,
    /// Comme la définition.
    pub pareil: bool,
    /// Zéro : l'état du plus grand nombre.
    pub classe: usize,
}

/// L'état qu'une réparation donne à tous.
#[derive(Clone, Copy, PartialEq)]
pub enum Reference {
    Definition,
    Majorite,
}

/// `nommer` dit le nom d'un objet.
pub fn chercher(doc: &Document, nommer: &dyn Fn(&Objet) -> String) -> Vec<Divergence> {
    let bacs = bacs(doc);
    let mut out = vec![];
    for l in doc.fx_links.iter() {
        let siens: Vec<_> = bacs.iter().filter(|m| m.bac.link_id == l.id && !m.bac.is_detached).collect();
        for d in feuilles(&l.plugins) {
            let instances = siens.iter().flat_map(|m| {
                feuilles(&m.bac.plugins).into_iter().filter(|p| p.link_group_id == Some(d.id)).map(move |p| (*m, p))
            });
            let instances: Vec<_> = instances.collect();
            // Le même texte : le même état, sans le décoder.
            if instances.iter().all(|(_, p)| p.state_xml == d.state_xml) {
                continue;
            }
            let Some(dit) = Joue::de(d) else { continue };
            let lus: Vec<_> = instances.into_iter().filter_map(|(m, p)| Some((m, p, Joue::de(p)?))).collect();
            let mut classes: Vec<(&Joue, usize)> = vec![];
            let rangs: Vec<usize> = (lus.iter())
                .map(|(_, _, j)| {
                    let k = classes.iter().position(|(c, _)| c.pareil(j)).unwrap_or_else(|| {
                        classes.push((j, 0));
                        classes.len() - 1
                    });
                    classes[k].1 += 1;
                    k
                })
                .collect();
            let la_sienne = classes.iter().position(|(c, _)| c.pareil(&dit));
            let mut ordre: Vec<usize> = (0..classes.len()).collect();
            ordre.sort_by_key(|k| (std::cmp::Reverse(classes[*k].1), Some(*k) != la_sienne, *k));
            let classe = |k: usize| ordre.iter().position(|o| *o == k).unwrap_or(0);
            let nom = |id, stem: bool| {
                if stem {
                    return doc.stems.iter().find(|s| s.id == id).map_or(String::new(), |s| s.name.clone());
                }
                doc.trouver(id).map_or(String::new(), nommer)
            };
            let membres: Vec<Membre> = (lus.iter().zip(&rangs))
                .map(|((m, p, j), k)| Membre {
                    hote: m.hote,
                    nom: nom(m.hote, m.stem),
                    bac: m.entree.id,
                    instance: p.id,
                    pareil: j.pareil(&dit),
                    classe: classe(*k),
                })
                .collect();
            if classes.len() > 1 || membres.iter().any(|m| !m.pareil) {
                let en_majorite = la_sienne.is_some_and(|k| classe(k) == 0);
                out.push(Divergence {
                    lien: l.id,
                    nom: l.name.clone(),
                    definition: d.id,
                    plugin: d.name.clone(),
                    membres,
                    en_majorite,
                });
            }
        }
    }
    out
}

/// Donne l'état de la référence à ceux qui en diffèrent. Rend aussi les instances et les définitions changées.
pub fn reparer(doc: &Document, l: &[Divergence], reference: Reference) -> (Document, Vec<Id>, Vec<Id>) {
    let mut etats: HashMap<Id, Option<Brut>> = HashMap::new();
    doc.parcourir_les_plugins(&mut |p, _| _ = etats.insert(p.id, p.state_xml.clone()));
    doc.fx_links.iter().flat_map(|l| feuilles(&l.plugins)).for_each(|d| _ = etats.insert(d.id, d.state_xml.clone()));
    let lire = |id: Id| Etat::lire(&etats.get(&id)?.as_ref()?.lire::<String>()?);

    let (mut poses, mut instances, mut definitions) = (HashMap::new(), vec![], vec![]);
    for d in l {
        let majorite = reference == Reference::Majorite;
        let source = if majorite { d.membres.iter().find(|m| m.classe == 0).map(|m| m.instance) } else { Some(d.definition) };
        let Some(voulu) = source.and_then(lire) else { continue };
        let mut poser = |id: Id, vers: &mut Vec<Id>| {
            let mut e = lire(id).unwrap_or_else(|| voulu.clone());
            // Seulement ses réglages : ce qu'il est reste à lui.
            for cle in ["state", "programNum"] {
                if let (Some(v), Some(_)) = (voulu.get(cle), e.get(cle)) {
                    e.poser(cle, v);
                }
            }
            poses.insert(id, e.brut());
            vers.push(id);
        };
        if majorite && !d.en_majorite {
            poser(d.definition, &mut definitions);
        }
        for m in d.membres.iter().filter(|m| if majorite { m.classe != 0 } else { !m.pareil }) {
            poser(m.instance, &mut instances);
        }
    }
    let mut neuf = doc.clone();
    let mut changer = |p: &mut Plugin| p.state_xml = poses.get(&p.id).cloned().or_else(|| p.state_xml.take());
    neuf.changer_les_plugins(&|p| poses.contains_key(&p.id), &mut changer);
    for d in &definitions {
        crate::liens::sur_la_definition(&mut neuf, *d, &mut changer);
    }
    (neuf, instances, definitions)
}

/// Le texte de `FXLinkDivergence.report`.
pub fn rapport(fichier: &str, l: &[Divergence]) -> String {
    let net =
        |s: &str| s.chars().map(|c| if c < ' ' || "\u{85}\u{2028}\u{2029}".contains(c) { ' ' } else { c }).collect::<String>();
    let mut liste = String::new();
    for (n, d) in l.iter().enumerate() {
        let differents = d.membres.iter().filter(|m| !m.pareil).count();
        let ou = if d.en_majorite {
            "the definition holds the majority's state."
        } else {
            "the definition is NOT the majority's state."
        };
        let _ = write!(
            liste,
            "{}. fx link \"{}\" ({}), plugin \"{}\" (definition {})\n   {differents} of {} members differ from the definition; {ou}\n",
            n + 1,
            net(&d.nom),
            d.lien,
            net(&d.plugin),
            d.definition,
            d.membres.len(),
        );
        for m in &d.membres {
            let mot = if m.pareil { "same " } else { "DIFF " };
            let _ =
                writeln!(liste, "   {mot} state #{}  \"{}\" ({}), instance {}", m.classe + 1, net(&m.nom), m.hote, m.instance);
        }
    }
    format!(
        "OBJEKAT - FX link members that do not sound alike
=================================================

File: {}

Every member of an FX link is meant to hold the bin's state. In the bins below, some ATTACHED
members decode to another state than the bin's definition (compared on what the plugin plays:
Pro-Q 4 bands, PHA-979 records, the Audio Unit's parameters; other plugins are not compared).

{liste}
To repair: reopen the project in OBJEKAT and answer \"Repair\" (the definition's state; tick the box
to take the state most members share instead). One undo puts everything back. State #1 is the
state most members share.
",
        net(fichier)
    )
    .replace("\r\n", "\n")
}

// Décoder

/// Ce qu'un plugin joue.
#[derive(Debug)]
enum Joue {
    Bandes(Vec<f32>),
    Fiches(BTreeMap<String, Vec<f64>>),
    Reglages(BTreeMap<u32, f32>),
}

impl Joue {
    fn de(p: &Plugin) -> Option<Self> {
        let octets = Etat::de(p)?.octets();
        let lire = |cle| plist(&octets, cle);
        match p.identifier.rsplit('/').next()? {
            "aumf,FQ4p,FabF" => {
                let b = lire("FabFilterPluginState")?.get(12..12 + 576 * 4)?;
                Some(Self::Bandes(b.as_chunks().0.iter().map(|c| f32::from_le_bytes(*c)).collect()))
            }
            "aufx,1565,Vxng" => fiches(lire("VoxPluginState")?).map(Self::Fiches),
            _ => reglages(lire("data")?).filter(|r| !r.is_empty()).map(Self::Reglages),
        }
    }

    /// À l'arrondi près : ces nombres viennent d'instances différentes.
    fn pareil(&self, autre: &Self) -> bool {
        match (self, autre) {
            (Self::Bandes(a), Self::Bandes(b)) => a.iter().zip(b).all(|(a, b)| (a - b).abs() <= 1e-6),
            (Self::Fiches(a), Self::Fiches(b)) => {
                let un =
                    |(a, b): (&Vec<f64>, &Vec<f64>)| a.len() == b.len() && a.iter().zip(b).all(|(a, b)| (a - b).abs() <= 1e-6);
                a.keys().eq(b.keys()) && a.values().zip(b.values()).all(un)
            }
            (Self::Reglages(a), Self::Reglages(b)) => {
                a.keys().eq(b.keys()) && a.values().zip(b.values()).all(|(a, b)| (a - b).abs() <= 1e-5)
            }
            _ => false,
        }
    }
}

/// Les octets rangés sous `cle` dans le dictionnaire d'un plist binaire.
fn plist<'a>(b: &'a [u8], cle: &str) -> Option<&'a [u8]> {
    let fin = b.len().checked_sub(32)?;
    let nombre = |ou: usize, n: usize| {
        let o = b.get(ou..ou.checked_add(n)?)?;
        (n <= 8).then(|| o.iter().fold(0u64, |v, o| v << 8 | u64::from(*o)) as usize)
    };
    if !b.starts_with(b"bplist") {
        return None;
    }
    let (pas, renvoi) = (b[fin + 6] as usize, b[fin + 7] as usize);
    let (racine, table) = (nombre(fin + 16, 8)?, nombre(fin + 24, 8)?);
    // Le genre, la taille et le début de cet objet.
    let objet = |n: usize| {
        let ou = nombre(table.checked_add(n.checked_mul(pas)?)?, pas)?;
        let marque = *b.get(ou)?;
        if marque & 15 < 15 {
            return Some((marque >> 4, usize::from(marque & 15), ou + 1));
        }
        let large = 1usize << (b.get(ou + 1)? & 15).min(4);
        Some((marque >> 4, nombre(ou + 2, large)?, ou + 2 + large))
    };
    let octets =
        |(genre, n, ou): (u8, usize, usize), voulu: u8| (genre == voulu).then(|| b.get(ou..ou.checked_add(n)?)).flatten();
    let (genre, n, ou) = objet(racine)?;
    if genre != 13 {
        return None;
    }
    (0..n.min(b.len())).find_map(|k| {
        let la = nombre(ou + k * renvoi, renvoi)?;
        (octets(objet(la)?, 5)? == cle.as_bytes()).then(|| octets(objet(nombre(ou + (n + k) * renvoi, renvoi)?)?, 4)).flatten()
    })
}

/// Les réglages d'un Audio Unit : (portée, élément, combien), puis autant de (numéro, valeur), gros bout d'abord.
fn reglages(mut b: &[u8]) -> Option<BTreeMap<u32, f32>> {
    let mot = |b: &[u8]| u32::from_be_bytes([b[0], b[1], b[2], b[3]]);
    let mut out = BTreeMap::new();
    while b.len() >= 12 {
        let n = (mot(&b[8..]) as usize).checked_mul(8)?;
        let (ici, suite) = b[12..].split_at_checked(n)?;
        out.extend(ici.as_chunks::<8>().0.iter().map(|c| (mot(c), f32::from_bits(mot(&c[4..])))));
        b = suite;
    }
    Some(out)
}

/// Les fiches de PHA-979 : compressées, chacune nommée `audio.modMain.…`, puis quatre mots dont le dernier les compte, puis autant de (1, f64).
fn fiches(b: &[u8]) -> Option<BTreeMap<String, Vec<f64>>> {
    const CLE: &[u8] = b"audio.modMain.";
    let z = b.windows(2).position(|o| o[0] == 0x78 && [0x01, 0x5E, 0x9C, 0xDA].contains(&o[1]))?;
    let corps = miniz_oxide::inflate::decompress_to_vec_with_limit(&b[z + 2..], 1 << 24).ok()?;
    let mut noms: Vec<(usize, usize)> = vec![];
    let mut i = 0;
    while i + CLE.len() < corps.len() {
        if !corps[i..].starts_with(CLE) {
            i += 1;
            continue;
        }
        let debut = i + CLE.len();
        let du_nom = |c: &&u8| c.is_ascii_alphanumeric() || b"_.-".contains(c);
        let fin = debut + corps[debut..].iter().take_while(du_nom).count();
        if fin > debut {
            noms.push((i, fin));
        }
        i = fin;
    }
    let mut out = BTreeMap::new();
    for (k, (debut, fin)) in noms.iter().enumerate() {
        let nom = String::from_utf8_lossy(&corps[debut + CLE.len()..*fin]).into_owned();
        if nom == "instance-name" || nom == "preset-name" {
            continue;
        }
        let la = &corps[*fin..noms.get(k + 1).map_or(corps.len(), |n| n.0)];
        let valeurs = la.get(12..16).map_or(vec![], |n| {
            let n = u32::from_le_bytes([n[0], n[1], n[2], n[3]]) as usize;
            let un = |c: &[u8; 12]| f64::from_le_bytes(std::array::from_fn(|i| c[4 + i]));
            la[16..].as_chunks::<12>().0.iter().take(n).take_while(|c| c[..4] == [1, 0, 0, 0]).map(un).collect()
        });
        out.insert(nom, valeurs);
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::liens::essais::{NOM, h, ids, n, projet};
    use crate::liens::{attacher, creer};

    /// Un plist binaire d'une seule entrée.
    fn en_plist(cle: &str, octets: &[u8]) -> Vec<u8> {
        let mut b = b"bplist00".to_vec();
        let mut table = vec![b.len()];
        b.extend([0xD1, 1, 2]);
        table.push(b.len());
        b.extend([0x5F, 0x10, cle.len() as u8]);
        b.extend(cle.bytes());
        table.push(b.len());
        b.extend([0x4F, 0x11]);
        b.extend((octets.len() as u16).to_be_bytes());
        b.extend(octets);
        let fin = b.len() as u64;
        table.iter().for_each(|o| b.extend((*o as u16).to_be_bytes()));
        b.extend([0, 0, 0, 0, 0, 0, 2, 1]);
        [3, 0, fin].iter().for_each(|v: &u64| b.extend(v.to_be_bytes()));
        b
    }

    fn au(valeur: f32, bruit: u8) -> Brut {
        let mut data = vec![];
        [0u32, 0, 2, 7, valeur.to_bits(), 9, 0.5f32.to_bits()].iter().for_each(|m| data.extend(m.to_be_bytes()));
        let mut e = Etat::default();
        let mut octets = en_plist("data", &data);
        octets.splice(8..8, []);
        octets[6] = b'0' + bruit; // deux instances n'écrivent pas les mêmes octets
        e.poser_octets(&octets);
        e.poser("uid", bruit.to_string());
        e.brut()
    }

    #[test]
    fn members_are_compared_on_what_they_play_and_repaired() {
        let ids = &mut ids(1000);
        let (doc, lien) = creer(&projet(), h(1), &[n(11)], &NOM, ids).unwrap();
        let doc = attacher(&doc, lien, h(2), None, ids).unwrap().0;
        let mut doc = attacher(&doc, lien, h(3), None, ids).unwrap().0;
        let poser = |doc: &mut Document, valeurs: [f32; 4]| {
            let mut k = 0;
            doc.changer_les_plugins(&|p| p.link_group_id.is_some(), &mut |p| {
                k += 1;
                p.state_xml = Some(au(valeurs[k], k as u8));
            });
            let d = doc.fx_links[0].plugins[0].id;
            crate::liens::sur_la_definition(doc, d, &mut |p| p.state_xml = Some(au(valeurs[0], 0)));
        };
        let chercher = |doc: &Document| chercher(doc, &|o| o.id.to_string());
        poser(&mut doc, [0.25, 0.25, 0.250_001, 0.25]);
        assert_eq!(chercher(&doc), []);
        poser(&mut doc, [0.25, 0.75, 0.25, 0.75]);
        let l = chercher(&doc);
        assert_eq!(l.len(), 1);
        assert_eq!(l[0].membres.iter().map(|m| (m.pareil, m.classe)).collect::<Vec<_>>(), [(false, 0), (true, 1), (false, 0)]);
        assert!(
            !l[0].en_majorite && rapport("f", &l).contains("2 of 3 members differ from the definition; the definition is NOT")
        );
        for (reference, instances, definitions) in [(Reference::Definition, 2, 0), (Reference::Majorite, 1, 1)] {
            let (repare, i, d) = reparer(&doc, &l, reference);
            assert_eq!((i.len(), d.len(), chercher(&repare)), (instances, definitions, vec![]));
            // Ce que chacun est reste à lui.
            let mut qui = vec![];
            repare.parcourir_les_plugins(&mut |p, _| {
                qui.extend(p.link_group_id.and_then(|_| Etat::de(p)?.get("uid").map(str::to_owned)));
            });
            assert_eq!(qui, ["1", "2", "3"]);
        }
    }

    #[test]
    fn compressed_records_are_read_and_damaged_ones_are_not() {
        let mut corps = b"xx".to_vec();
        for (nom, v) in [("DelayL", 0.25f64), ("instance-name", 3.0)] {
            corps.extend(b"audio.modMain.");
            corps.extend(nom.bytes());
            [0u32, 0, 0, 1, 1].iter().for_each(|m| corps.extend(m.to_le_bytes()));
            corps.extend(v.to_le_bytes());
        }
        // Un bloc rangé tel quel.
        let mut z = vec![9, 9, 0x78, 0x01, 1];
        z.extend((corps.len() as u16).to_le_bytes());
        z.extend((!(corps.len() as u16)).to_le_bytes());
        z.extend(&corps);
        assert_eq!(fiches(&z), Some(BTreeMap::from([("DelayL".to_owned(), vec![0.25])])));
        assert_eq!(fiches(&z[..20]), None);
        let bon = en_plist("data", &[1, 2, 3]);
        assert_eq!((plist(&bon, "data"), plist(&bon, "autre")), (Some(&[1, 2, 3][..]), None));
        // Aucun octet abîmé ne fait tomber la lecture.
        for i in 0..bon.len() {
            for v in [0, 0x7F, 0xFF] {
                let mut b = bon.clone();
                b[i] = v;
                plist(&b, "data");
            }
            plist(&bon[..i], "data");
        }
    }
}
