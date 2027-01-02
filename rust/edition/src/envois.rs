//! Les envois d'un objet : niveau, place dans sa chaîne, cible, copie (M-MIX-08 à 16, 23 à 27).

use crate::Ids;
use crate::arbre::chemin;
use crate::reglages::toucher;
use crate::routes::{Monde, SILENCE, est_vivant};
use objekat_modele::anciens::{retirer_les_envois, retirer_reperes};
use objekat_modele::courbes::{Cible, Courbe, Parametre, Point};
use objekat_modele::json::Liste;
use objekat_modele::montre;
use objekat_modele::objet::{Depart, Envoi, Plugin, Repere};
use objekat_modele::{Document, Id, Objet};
use std::collections::HashMap;

pub const NIVEAU: std::ops::RangeInclusive<f32> = SILENCE..=6.0;
/// Ce que la chaîne d'un envoi peut tenir.
pub const CAPACITE: usize = 20;

// La place de l'envoi sur le chemin du son

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Place {
    /// Avant la chaîne.
    Entree,
    /// Devant la n-ième entrée de la chaîne, repères et choix de canal non comptés.
    Chaine(usize),
    Fin,
}

impl Place {
    pub fn mot(self) -> &'static str {
        match self {
            Self::Entree => "input",
            Self::Chaine(_) => "chain",
            Self::Fin => "end",
        }
    }
}

fn est_un_repere(p: &Plugin) -> bool {
    p.send_marker.is_some() || p.channel_pick.is_some()
}

fn repere_de(aux: Id) -> impl Fn(&Plugin) -> bool {
    move |p| p.send_marker.as_ref().is_some_and(|m| m.aux_id == aux)
}

fn compte(chaine: &[Plugin]) -> usize {
    chaine.iter().filter(|p| !est_un_repere(p)).count()
}

/// Le rang d'une entrée du premier niveau.
pub fn rang(chaine: &[Plugin], id: Id) -> Option<usize> {
    chaine.iter().filter(|p| !est_un_repere(p)).position(|p| p.id == id)
}

pub fn envoi(o: &Objet, aux: Id) -> Option<&Envoi> {
    o.sends.iter().find(|e| e.aux_id == aux)
}

/// Le repère l'emporte sur ce que l'envoi dit de lui-même.
pub fn place(o: &Objet, aux: Id) -> Option<Place> {
    let e = envoi(o, aux)?;
    Some(match o.plugins.iter().position(repere_de(aux)) {
        Some(i) => Place::Chaine(compte(&o.plugins[..i])),
        None if e.tap == Depart::Entree => Place::Entree,
        None => Place::Fin,
    })
}

/// Les deux entrées autour du repère de cet envoi.
pub fn voisins(o: &Objet, aux: Id) -> (Option<Id>, Option<Id>) {
    let Some(i) = o.plugins.iter().position(repere_de(aux)) else { return (None, None) };
    let vrai = |p: &&Plugin| !est_un_repere(p);
    (o.plugins[..i].iter().rfind(vrai).map(|p| p.id), o.plugins[i + 1..].iter().find(vrai).map(|p| p.id))
}

/// Un rang trop grand est ramené au bout. Déjà là, rien ne change.
pub fn placer(o: &mut Objet, aux: Id, voulue: Place, ids: Ids) {
    let voulue = match voulue {
        Place::Chaine(i) => Place::Chaine(i.min(compte(&o.plugins))),
        v => v,
    };
    if place(o, aux).is_none_or(|p| p == voulue) {
        return;
    }
    retirer_reperes(&mut o.plugins, &|a| a == aux);
    let tap = if voulue == Place::Entree { Depart::Entree } else { Depart::Fin };
    o.sends.iter_mut().filter(|e| e.aux_id == aux).for_each(|e| e.tap = tap);
    if let Place::Chaine(i) = voulue {
        let la = o.plugins.iter().enumerate().filter(|(_, p)| !est_un_repere(p)).nth(i).map_or(o.plugins.len(), |(k, _)| k);
        o.plugins.insert(la, repere(ids(), aux));
    }
}

fn repere(id: Id, aux: Id) -> Plugin {
    Plugin {
        color_index: Some(0),
        send_marker: Some(Box::new(Repere { aux_id: aux, reste: Default::default() })),
        ..crate::copie::contenant(id, "")
    }
}

// Niveau, marche, cible

fn neuf(aux: Id, db: f32) -> Envoi {
    Envoi {
        aux_id: aux,
        level_db: db,
        enabled: true,
        tap: Depart::Fin,
        follows_mix: Some(true),
        plugins: Liste::VIDE,
        refusal: None,
        reste: Default::default(),
    }
}

/// Allumer un envoi oublie pourquoi il s'était éteint.
fn marche(e: &mut Envoi, oui: bool) {
    e.enabled = oui;
    e.refusal.take_if(|_| oui);
}

pub fn niveau_de(o: &Objet, aux: Id) -> f32 {
    envoi(o, aux).map_or(SILENCE, |e| e.level_db)
}

/// Crée l'envoi s'il faut. Au plus bas il s'éteint, au-dessus il s'allume.
pub fn niveau(o: &mut Objet, aux: Id, db: f32) {
    if o.est_image() {
        return;
    }
    let db = db.clamp(*NIVEAU.start(), *NIVEAU.end());
    if let Some(e) = o.sends.iter_mut().find(|e| e.aux_id == aux) {
        e.level_db = db;
        marche(e, db > SILENCE);
    } else if db > SILENCE {
        o.sends.push(neuf(aux, db));
    }
    toucher(o, Parametre::Envoi(aux));
}

/// Son niveau ne change pas ; un envoi neuf est au plus bas.
pub fn allumer(o: &mut Objet, aux: Id, oui: bool) {
    if o.est_image() {
        return;
    }
    if let Some(e) = o.sends.iter_mut().find(|e| e.aux_id == aux) {
        marche(e, oui);
    } else if oui {
        o.sends.push(neuf(aux, SILENCE));
    }
}

pub fn suivre_le_mixage(o: &mut Objet, aux: Id, oui: bool) {
    o.sends.iter_mut().filter(|e| e.aux_id == aux).for_each(|e| e.follows_mix = Some(oui));
}

/// L'envoi, ses plugins, son repère et ses courbes.
pub fn enlever(o: &mut Objet, aux: &[Id]) {
    retirer_les_envois(o, &|a| aux.contains(&a));
}

/// Le même envoi, vers un autre aux.
pub fn reviser(o: &mut Objet, de: Id, vers: Id) {
    fn reperes(chaine: &mut Liste<Plugin>, de: Id, vers: Id) {
        for p in chaine.iter_mut() {
            p.send_marker.iter_mut().filter(|m| m.aux_id == de).for_each(|m| m.aux_id = vers);
            p.series_mut().iter_mut().for_each(|s| reperes(s, de, vers));
        }
    }
    o.sends.iter_mut().filter(|e| e.aux_id == de).for_each(|e| e.aux_id = vers);
    reperes(&mut o.plugins, de, vers);
    let cibles = o.automation.iter_mut().map(|c| &mut c.param).chain(o.automation_touch.iter_mut());
    cibles.filter(|c| c.parametre() == Parametre::Envoi(de)).for_each(|c| c.aux_id = Some(vers));
}

// Copier, coller

pub struct Copie {
    envoi: Envoi,
    place: Place,
    courbe: Option<Liste<Point>>,
}

/// Les envois de `o` vers ces aux, dans l'ordre où il les porte.
pub fn copier(o: &Objet, aux: &[Id]) -> Vec<Copie> {
    let pris = o.sends.iter().filter(|e| aux.contains(&e.aux_id));
    pris.map(|e| {
        let courbe = o.automation.iter().find(|c| c.param.parametre() == Parametre::Envoi(e.aux_id));
        Copie {
            envoi: e.clone(),
            place: place(o, e.aux_id).unwrap_or(Place::Fin),
            courbe: courbe.map(|c| c.points.clone()).filter(|p| !p.is_empty()),
        }
    })
    .collect()
}

impl Copie {
    pub fn aux(&self) -> Id {
        self.envoi.aux_id
    }

    /// Un envoi déjà là est remplacé, à son rang. `d_ailleurs` : venu d'un autre projet, ses clés n'y mènent à rien.
    pub fn coller(&self, o: &mut Objet, d_ailleurs: bool, ids: Ids) {
        let aux = self.aux();
        let rang = o.sends.iter().position(|e| e.aux_id == aux);
        enlever(o, &[aux]);
        let mut e = Envoi { tap: Depart::Fin, ..self.envoi.clone() };
        for p in e.plugins.iter_mut() {
            (p.id, p.link_group_id, p.detached_link_group_id) = (ids(), None, None);
            p.sidechain.take_if(|_| d_ailleurs);
        }
        let rang = rang.unwrap_or(o.sends.len()).min(o.sends.len());
        o.sends.insert(rang, e);
        placer(o, aux, self.place, ids);
        if let Some(points) = &self.courbe {
            let param = Cible::nouvelle(Parametre::Envoi(aux));
            o.automation.push(Courbe { param: param.clone(), points: points.clone(), reste: Default::default() });
            o.automation_touch.push(param);
        }
    }

    pub fn tient(&self) -> bool {
        self.envoi.plugins.len() <= CAPACITE
    }
}

// Quels aux un objet peut atteindre

/// La ligne d'un objet comptée depuis le haut du projet, groupes compris.
pub fn ligne_entiere(doc: &Document, id: Id) -> i64 {
    chemin(doc, id).iter().map(|o| o.lane).sum()
}

/// Les aux du projet, dans l'ordre du fichier.
pub fn les_aux(doc: &Document) -> Vec<&Objet> {
    let mut out = vec![];
    doc.parcourir(&mut |o| out.extend(o.est_aux().then_some(o)));
    out
}

/// Ils se touchent dans le temps ; un bus infini touche tout.
pub fn ensemble(a: &Objet, b: &Objet) -> bool {
    a.est_bus_infini()
        || b.est_bus_infini()
        || (a.start_time < b.start_time + b.duration && a.start_time + a.duration > b.start_time)
}

fn atteint(monde: &Monde, de: &Objet, aux: &Objet) -> bool {
    aux.id != de.id && ensemble(aux, de) && monde.refus_d_envoi(de.id, aux.id).is_none()
}

/// Les aux proposés à un objet, du plus proche au plus loin, puis de haut en bas.
pub fn proposes<'d>(doc: &'d Document, monde: &Monde, de: &Objet) -> Vec<&'d Objet> {
    let mut aux = if de.est_image() { vec![] } else { les_aux(doc) };
    aux.retain(|a| atteint(monde, de, a));
    if aux.len() > 1 {
        let lignes: HashMap<Id, i64> = montre::lignes(doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
        aux.sort_by(|a, b| {
            let cle =
                |o: &Objet| (monde.distance(de.id, o.id), lignes.get(&o.id).copied().unwrap_or_else(|| ligne_entiere(doc, o.id)));
            cle(a).cmp(&cle(b)).then(a.start_time.total_cmp(&b.start_time))
        });
    }
    aux
}

/// Ceux de ces objets qui peuvent envoyer à cet aux : d'abord celui qui commence le premier.
pub fn envoyeurs<'d>(doc: &'d Document, monde: &Monde, ids: &[Id], aux: Id) -> Vec<&'d Objet> {
    let Some(aux) = doc.trouver(aux).filter(|a| a.est_aux()) else { return vec![] };
    let mut objets: Vec<&Objet> = ids.iter().filter_map(|id| doc.trouver(*id)).filter(|o| atteint(monde, o, aux)).collect();
    objets.sort_by(|a, b| a.start_time.total_cmp(&b.start_time).then(a.lane.cmp(&b.lane)).then(a.id.cmp(&b.id)));
    objets
}

/// Son niveau suit une courbe : la main n'y touche pas (M-MIX-26).
pub fn suit_une_courbe(o: &Objet, aux: Id) -> bool {
    o.a_des_points(Parametre::Envoi(aux))
}

pub fn vivant(o: &Objet, aux: Id) -> bool {
    envoi(o, aux).is_some_and(|e| est_vivant(o, e))
}

// L'identité d'une chaîne d'envoi

/// L'hôte sous lequel les commandes de plugins désignent la chaîne de cet envoi : toujours le même pour ces deux objets.
pub fn hote(de: Id, aux: Id) -> Id {
    let mut b: [u8; 16] = sha256(format!("objekat.sendchain|{de}|{aux}").as_bytes())[..16].try_into().expect("seize octets");
    b[6] = b[6] & 0x0f | 0x50; // version 5 : tiré d'un nom
    b[8] = b[8] & 0x3f | 0x80;
    Id(b)
}

/// FIPS 180-4. Une vingtaine de lignes plutôt qu'une dépendance.
fn sha256(donnees: &[u8]) -> [u8; 32] {
    /// Les 32 premiers bits après la virgule des racines des premiers nombres premiers.
    fn constantes() -> ([u32; 8], [u32; 64]) {
        let premiers = (2u64..).filter(|n| (2..*n).take_while(|d| d * d <= *n).all(|d| n % d != 0));
        // La plus grande r telle que r^degre <= n · 2^(32·degre), sans virgule.
        let racine = |n: u64, degre: u32| {
            let (mut bas, mut haut) = (0u128, 1u128 << 36);
            while haut - bas > 1 {
                let r = (bas + haut) / 2;
                // r² ou r³ contre n décalé ; r³ tient : 36 × 3 = 108 bits.
                if r.pow(degre) <= (n as u128) << (32 * degre) { bas = r } else { haut = r }
            }
            bas as u32
        };
        let (mut h, mut k) = ([0; 8], [0; 64]);
        for (i, n) in premiers.take(64).enumerate() {
            if i < 8 {
                h[i] = racine(n, 2);
            }
            k[i] = racine(n, 3);
        }
        (h, k)
    }
    static CONSTANTES: std::sync::LazyLock<([u32; 8], [u32; 64])> = std::sync::LazyLock::new(constantes);
    let (mut h, k) = (CONSTANTES.0, &CONSTANTES.1);
    let mut m = donnees.to_vec();
    m.push(0x80);
    m.resize((m.len() + 8).next_multiple_of(64) - 8, 0);
    m.extend((donnees.len() as u64 * 8).to_be_bytes());
    for bloc in m.as_chunks::<64>().0 {
        let mut w = [0u32; 64];
        for (i, o) in bloc.as_chunks::<4>().0.iter().enumerate() {
            w[i] = u32::from_be_bytes([o[0], o[1], o[2], o[3]]);
        }
        for i in 16..64 {
            let (a, b) = (w[i - 15], w[i - 2]);
            let s0 = a.rotate_right(7) ^ a.rotate_right(18) ^ a >> 3;
            let s1 = b.rotate_right(17) ^ b.rotate_right(19) ^ b >> 10;
            w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
        }
        let mut v = h;
        for i in 0..64 {
            let [a, b, c, d, e, f, g, x] = v;
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let t1 = x.wrapping_add(s1).wrapping_add(e & f ^ !e & g).wrapping_add(k[i]).wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            v = [t1.wrapping_add(s0).wrapping_add(a & b ^ a & c ^ b & c), a, b, c, d.wrapping_add(t1), e, f, g];
        }
        h.iter_mut().zip(v).for_each(|(h, v)| *h = h.wrapping_add(v));
    }
    let mut out = [0; 32];
    out.as_chunks_mut::<4>().0.iter_mut().zip(h).for_each(|(o, h)| o.copy_from_slice(&h.to_be_bytes()));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_says_what_the_standard_says() {
        let hex = |d: &[u8]| sha256(d).iter().map(|b| format!("{b:02x}")).collect::<String>();
        assert_eq!(hex(b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        let long = b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
        assert_eq!(hex(long), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
    }
}
