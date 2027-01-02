//! Ce qui change à l'ouverture, et rien d'autre : conversions d'un ancien format, réparations (docs/portage/lot-1.md, point 3).
//!
//! Un consolidé resté OUVERT dans le fichier est gardé ouvert : le refermer demande la longueur de son, donc un disque (lot 3).

use crate::branches;
use crate::courbes::{Cible, Commentaire, Courbe, Parametre};
use crate::document::FORMAT;
use crate::json::{Brut, Liste};
use crate::objet::{Bac, Depart, Envoi, Genre, GenreGroupe, Lien, Objet, Plugin, SortieBac};
use crate::{Document, Id, Stem};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

#[derive(Debug, Default, PartialEq)]
pub struct Rapport {
    /// Les objets dont un envoi peut sonner autrement depuis le format 57.
    pub envois_changes: Vec<Id>,
    /// Les commentaires dont le groupe a disparu.
    pub commentaires_orphelins: usize,
}

/// `neuf` rend un identifiant jamais vu.
pub fn convertir(doc: &mut Document, neuf: &mut dyn FnMut() -> Id) -> Rapport {
    let version = doc.version;
    doc.version = version.max(FORMAT);

    for stem in &mut *doc.stems {
        stem_57(stem, version, neuf);
        delier(&mut stem.plugins);
        retirer_reperes(&mut stem.plugins, &|_| true);
        un_choix_par_cable(&mut stem.plugins);
    }
    if doc.stems.rien() {
        doc.stems.push(Stem::main(neuf()));
    }
    for rangee in &mut *doc.marker_lanes {
        nommer(&mut rangee.id, neuf);
        rangee.markers.iter_mut().for_each(|m| nommer(&mut m.id, neuf));
    }
    doc.midi_sequences.iter_mut().flat_map(|s| s.notes.iter_mut()).for_each(|n| nommer(&mut n.id, neuf));
    doc.comments.iter_mut().for_each(|c| nommer(&mut c.id, neuf));

    let definitions: HashSet<Id> = doc.object_definitions.iter().map(|d| d.id).collect();
    let definitions_sures = doc.object_definitions.bruts().next().is_none();
    let aux = Vivants::de(&doc.items);
    pour_tous(&mut doc.items, &mut |o| {
        completer(o, neuf);
        o.chaines_mut().for_each(delier);
        aux.retirer_les_morts(o);
        ranger_les_reperes(o);
        un_choix_par_cable(&mut o.plugins);
        retirer_choix(&mut o.instruments_clip);
        retirer_choix(&mut o.instruments_groupe);
        if o.est_groupe() && definitions_sures && o.definition_id.is_some_and(|d| !definitions.contains(&d)) {
            o.definition_id = None; // resté ouvert, et plus rien à refermer : un simple groupe
        }
    });
    let orphelins = commentaires_43(doc);
    Rapport { envois_changes: if version < 57 { envois_changes(&doc.items) } else { vec![] }, commentaires_orphelins: orphelins }
}

/// Chaque objet, les enfants d'abord.
pub fn pour_tous(objets: &mut Liste<Arc<Objet>>, f: &mut dyn FnMut(&mut Objet)) {
    for o in &mut **objets {
        let o = Arc::make_mut(o);
        if let Genre::Groupe(g) = &mut o.kind {
            pour_tous(&mut g.children, f);
        }
        f(o);
    }
}

fn nommer(id: &mut Option<Id>, neuf: &mut dyn FnMut() -> Id) {
    if id.is_none() {
        *id = Some(neuf());
    }
}

/// Ce que le lecteur Swift décide en lisant un objet.
fn completer(o: &mut Objet, neuf: &mut dyn FnMut() -> Id) {
    // L'instrument d'un groupe et celui d'un clip n'ont pas la même clé ; un vieux fichier peut avoir l'une pour l'autre.
    let (bon, autre) = if o.est_groupe() {
        (&mut o.instruments_groupe, &mut o.instruments_clip)
    } else {
        (&mut o.instruments_clip, &mut o.instruments_groupe)
    };
    if !autre.rien() && bon.rien() {
        std::mem::swap(bon, autre);
    }
    if o.record_input.is_some() {
        o.record_midi_input = None; // une seule source, et la carte gagne
    }
    genre_de_groupe(o);
    branches::ranger(o, neuf);
    for m in &mut *o.markers {
        nommer(&mut m.id, neuf);
        m.duration = 0.0; // un marqueur d'objet n'est pas une région
    }
    o.comments.iter_mut().for_each(|c| nommer(&mut c.id, neuf));
    if let Genre::Midi(midi) = &mut o.kind {
        midi.notes.iter_mut().for_each(|n| nommer(&mut n.id, neuf));
    }
    EffetsSansId(neuf).nommer(&mut o.video_effects);
    for envoi in &mut *o.sends {
        let avant_fader = envoi.reste.get("tap").is_some_and(|b| &*b.0 == "\"preFader\"");
        if avant_fader {
            envoi.reste.oublier("tap"); // d'avant le format 57
        }
        let repere = o.plugins.iter().any(|p| p.send_marker.as_ref().is_some_and(|m| m.aux_id == envoi.aux_id));
        envoi.follows_mix.get_or_insert(!avant_fader && envoi.tap != Depart::Entree && !repere);
        if envoi.enabled {
            envoi.refusal = None;
        }
        chaine_d_envoi(&mut envoi.plugins);
    }
}

/// Format 62 : un groupe est audio ou MIDI (M-MID-50). Les enfants sont déjà passés.
fn genre_de_groupe(o: &mut Objet) {
    if !o.est_groupe() {
        return;
    }
    match o.group_type {
        Some(_) if o.instruments().rien() => {}
        Some(_) => o.group_type = Some(GenreGroupe::Midi),
        None if !o.instruments().rien() => o.devenir_midi(),
        None if o.record_midi_input.is_none() => o.group_type = Some(GenreGroupe::Audio),
        None if o.enfants().iter().all(|e| e.faute_sous_du_midi().is_none()) => o.devenir_midi(),
        None => (o.record_midi_input, o.group_type) = (None, Some(GenreGroupe::Audio)),
    }
}

struct EffetsSansId<'a>(&'a mut dyn FnMut() -> Id);

impl EffetsSansId<'_> {
    fn nommer(&mut self, chaine: &mut [crate::image::EffetImage]) {
        for e in chaine {
            nommer(&mut e.id, self.0);
            e.rack.iter_mut().flat_map(|r| r.voices.iter_mut()).for_each(|v| self.nommer(v));
        }
    }
}

/// Un envoi ne porte que de vrais plugins, sans lien.
fn chaine_d_envoi(chaine: &mut Liste<Plugin>) {
    chaine.garder(|p| !p.est_contenant());
    for p in &mut **chaine {
        p.link_group_id = None;
        p.detached_link_group_id = None;
    }
}

// Étages de gain

/// Les valeurs d'un étage de gain ; au-delà de ±24 dB, ramenées au bord.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Gain {
    pub db: f32,
    pub pan: f32,
    pub muet: bool,
}

pub const GAIN_MAX: f32 = 24.0;

impl Gain {
    fn borne(self) -> Self {
        Self { db: self.db.clamp(-GAIN_MAX, GAIN_MAX), pan: self.pan.clamp(-1.0, 1.0), muet: self.muet }
    }

    /// L'état tel que le fichier le garde.
    pub fn etat(self, identifiant: &str) -> String {
        let v = self.borne();
        format!("<PLUGIN type=\"{identifiant}\" gainDb=\"{}\" pan=\"{}\" muted=\"{}\"/>", v.db, v.pan, v.muet as u8)
    }

    /// `avec_pan` : l'étage gain, pan et mute ; sinon le gain seul.
    pub fn etage(self, id: Id, avec_pan: bool, lien: Option<Id>) -> Plugin {
        let (identifiant, nom) = if avec_pan { ("objGainPanMute", "Gain · Pan") } else { ("objGainStage", "Gain") };
        let etat = self.etat(identifiant);
        Plugin {
            id,
            name: nom.into(),
            manufacturer: "OBJEKAT".into(),
            identifier: identifiant.into(),
            format_name: "TracktionInternal".into(),
            is_enabled: true,
            color_index: Some(id.0[0] as i64 % 16), // au hasard, comme tout plugin neuf
            state_xml: Some(Brut::de(&etat)),
            link_group_id: lien,
            detached_link_group_id: None,
            rack: None,
            fx_block: None,
            sidechain: None,
            send_marker: None,
            mono_fold: None,
            channel_pick: None,
            input_trim_db: 0.0,
            output_trim_db: 0.0,
            compensation_db: 0.0,
            reste: Default::default(),
        }
    }

    pub fn lu(p: &Plugin) -> Option<Self> {
        p.visage_gain()?;
        let etat: String = p.state_xml.as_ref().and_then(Brut::lire).unwrap_or_default();
        let balise = etat.split_once("<PLUGIN").map_or("", |(_, r)| r.split('>').next().unwrap_or(""));
        let attribut = |nom: &str| balise.split_once(&format!(" {nom}=\"")).and_then(|(_, r)| r.split('"').next());
        let nombre = |nom| attribut(nom).and_then(|v| v.parse().ok()).unwrap_or(0.0);
        Some(Self {
            db: nombre("gainDb"),
            pan: nombre("pan"),
            muet: attribut("muted").is_some_and(|m| m == "1" || m.eq_ignore_ascii_case("true")),
        })
    }
}

/// Format 57 : un stem n'a plus de gain, et la palette a perdu une couleur.
fn stem_57(stem: &mut Stem, version: i64, neuf: &mut dyn FnMut() -> Id) {
    if let Some(db) = stem.gain_db.take() {
        if !db.is_finite() || db <= -96.0 {
            stem.plugins.push(Gain { muet: true, ..Default::default() }.etage(neuf(), true, None));
        } else {
            let mut reste = db;
            while reste.abs() > 0.0001 {
                let pas = reste.clamp(-GAIN_MAX, GAIN_MAX);
                stem.plugins.push(Gain { db: pas, ..Default::default() }.etage(neuf(), false, None));
                reste -= pas;
            }
        }
    }
    if version < 57 {
        match stem.color_index.rem_euclid(10) {
            7 => (stem.color_index, stem.color_hex) = (0, Some(0x00_98_73)),
            c => stem.color_index = if c > 7 { c - 1 } else { c },
        }
    }
}

/// Format 32 : hors d'un bac, un plugin n'a plus de lien.
fn delier(chaine: &mut Liste<Plugin>) {
    for p in &mut **chaine {
        if p.fx_block.is_some() {
            continue;
        }
        if p.rack.is_some() {
            p.series_mut().iter_mut().for_each(delier);
        } else {
            p.link_group_id = None;
            p.detached_link_group_id = None;
        }
    }
}

// Envois et repères

/// Les aux du projet. Un objet qu'on ne comprend pas peut en être un : ce qu'il nomme compte comme vivant.
struct Vivants {
    aux: HashSet<Id>,
    illisibles: Vec<Brut>,
}

impl Vivants {
    fn de(objets: &Liste<Arc<Objet>>) -> Self {
        fn voir(liste: &Liste<Arc<Objet>>, v: &mut Vivants) {
            v.illisibles.extend(liste.bruts().cloned());
            for o in liste {
                match &o.kind {
                    Genre::Aux(_) | Genre::Inconnu(_) => drop(v.aux.insert(o.id)),
                    Genre::Groupe(g) => voir(&g.children, v),
                    _ => {}
                }
            }
        }
        let mut v = Self { aux: HashSet::new(), illisibles: vec![] };
        voir(objets, &mut v);
        v
    }

    fn mort(&self, id: Id) -> bool {
        !self.aux.contains(&id) && !self.illisibles.iter().any(|t| t.cite(id))
    }

    fn retirer_les_morts(&self, o: &mut Objet) {
        retirer_les_envois(o, &|aux| self.mort(aux));
    }
}

/// Retire les envois vers ces aux, avec leurs plugins, leurs repères et leurs courbes (M-MIX-23).
pub fn retirer_les_envois(o: &mut Objet, part: &dyn Fn(Id) -> bool) {
    let mut plugins = HashSet::new();
    for s in o.sends.iter().filter(|s| part(s.aux_id)) {
        plugins.extend(s.plugins.iter().map(|p| p.id));
    }
    let partis: Vec<Id> = o.sends.iter().map(|s| s.aux_id).filter(|a| part(*a)).collect();
    if !partis.is_empty() {
        o.sends.garder(|s| !partis.contains(&s.aux_id));
        retirer_reperes(&mut o.plugins, &|a| partis.contains(&a));
    }
    let vit = |c: &Cible| match c.parametre() {
        Parametre::Envoi(aux) => !part(aux),
        Parametre::Plugin(id, _) => !plugins.contains(&id),
        _ => true,
    };
    o.automation.garder(|c| vit(&c.param));
    o.automation_touch.garder(vit);
}

/// Après la suppression d'un aux : les envois vers ceux qui ne sont plus là partent, avec leurs plugins, leurs repères et leurs courbes
/// (M-MIX-23).
pub fn oublier_les_aux_partis(doc: &mut Document) {
    let v = Vivants::de(&doc.items);
    let vise = |c: &Cible| matches!(c.parametre(), Parametre::Envoi(aux) if v.mort(aux));
    let voulu = |o: &Objet| {
        o.sends.iter().any(|s| v.mort(s.aux_id))
            || o.automation.iter().any(|c| vise(&c.param))
            || o.automation_touch.iter().any(vise)
    };
    for o in doc.items.iter_mut() {
        Objet::changer(o, &voulu, &mut |o| v.retirer_les_morts(o));
    }
}

/// Retire à toute profondeur les repères des aux que `part` désigne.
pub fn retirer_reperes(chaine: &mut Liste<Plugin>, part: &dyn Fn(Id) -> bool) {
    chaine.garder(|p| !p.send_marker.as_ref().is_some_and(|m| part(m.aux_id)));
    chaine.iter_mut().flat_map(|p| p.series_mut()).for_each(|s| retirer_reperes(s, part));
}

/// Un repère par envoi, au premier niveau : ni double, ni orphelin. Un repère rangé dans un bloc en sort, juste derrière.
fn ranger_les_reperes(o: &mut Objet) {
    fn sortir(series: &mut [Liste<Plugin>], sortis: &mut Vec<Plugin>) {
        for s in series {
            sortis.extend(s.iter().filter(|p| p.send_marker.is_some()).cloned());
            s.garder(|p| p.send_marker.is_none());
            s.iter_mut().for_each(|p| sortir(p.series_mut(), sortis));
        }
    }
    let mut i = 0;
    while i < o.plugins.len() {
        let mut sortis = vec![];
        sortir(o.plugins[i].series_mut(), &mut sortis);
        i += 1;
        for p in sortis {
            o.plugins.insert(i, p);
            i += 1;
        }
    }
    let connus: HashSet<Id> =
        o.plugins.iter().filter_map(|p| Some(p.send_marker.as_ref()?.aux_id)).filter(|a| o.envoie_a(*a)).collect();
    let mut gardes = HashSet::new();
    o.plugins.garder(|p| p.send_marker.as_ref().is_none_or(|m| connus.contains(&m.aux_id) && gardes.insert(m.aux_id)));
    for s in o.sends.iter_mut().filter(|s| gardes.contains(&s.aux_id)) {
        s.tap = Depart::Fin;
    }
}

/// Entre deux cartes : un choix de canal au plus, et devant les repères.
fn un_choix_par_cable(chaine: &mut Liste<Plugin>) {
    let marque = |p: &Plugin| p.send_marker.is_some() || p.channel_pick.is_some();
    let mut deja = false;
    chaine.garder(|p| {
        if p.channel_pick.is_some() {
            !std::mem::replace(&mut deja, true)
        } else {
            deja &= marque(p);
            true
        }
    });
    for i in 1..chaine.len() {
        let mut j = i;
        while j > 0 && chaine[j].channel_pick.is_some() && chaine[j - 1].send_marker.is_some() {
            chaine.swap(j, j - 1);
            j -= 1;
        }
    }
    chaine.iter_mut().flat_map(|p| p.series_mut()).for_each(un_choix_par_cable);
}

fn retirer_choix(chaine: &mut Liste<Plugin>) {
    chaine.garder(|p| p.channel_pick.is_none());
    chaine.iter_mut().flat_map(|p| p.series_mut()).for_each(retirer_choix);
}

/// Format 43 : un commentaire de groupe vit dans son groupe, en temps absolu.
fn commentaires_43(doc: &mut Document) -> usize {
    if doc.comments.iter().all(|c| c.parent_id.is_none()) {
        return 0;
    }
    let mut attente: HashMap<Id, Vec<Commentaire>> = HashMap::new();
    for c in doc.comments.iter().filter(|c| c.parent_id.is_some()) {
        attente.entry(c.parent_id.unwrap()).or_default().push(Commentaire { parent_id: None, ..c.clone() });
    }
    doc.comments.garder(|c| c.parent_id.is_none());
    pour_tous(&mut doc.items, &mut |o| {
        for mut c in attente.remove(&o.id).unwrap_or_default() {
            c.start_time += o.start_time;
            o.comments.push(c);
        }
    });
    attente.values().map(Vec::len).sum()
}

/// Format 57 : les envois suivent le volume, le pan, les fondus et les bords des groupes qui portent leur objet.
fn envois_changes(objets: &[Arc<Objet>]) -> Vec<Id> {
    const SILENCE: f32 = -60.0;
    fn mixe(o: &Objet) -> bool {
        o.volume != 0.0 || o.pan != 0.0 || o.a_des_points(Parametre::Volume) || o.a_des_points(Parametre::Pan)
    }
    fn sort(g: &Objet, o: &Objet) -> bool {
        !g.is_infinite
            && (o.is_infinite
                || o.start_time < g.start_time - 1e-6
                || o.start_time + o.duration > g.start_time + g.duration + 1e-6)
    }
    fn voir<'a>(o: &'a Objet, dessus: &mut Vec<(&'a Objet, HashSet<Id>)>, out: &mut Vec<Id>) {
        let change = |s: &Envoi| {
            let suit = s.follows_mix == Some(true);
            s.enabled
                && (s.level_db > SILENCE || o.a_des_points(Parametre::Envoi(s.aux_id)))
                && ((suit && !s.plugins.rien() && mixe(o))
                    || dessus.iter().any(|(g, porte)| {
                        !porte.contains(&s.aux_id)
                            && ((suit && mixe(g)) || g.fade_in > 0.0 || g.fade_out > 0.0 || g.loop_enabled || sort(g, o))
                    }))
        };
        if o.sends.iter().any(change) {
            out.push(o.id);
        }
        if o.est_groupe() {
            let mut porte = HashSet::new();
            o.parcourir(&mut |x| {
                porte.insert(x.id);
            });
            dessus.push((o, porte));
            o.enfants().iter().for_each(|e| voir(e, dessus, out));
            dessus.pop();
        }
    }
    let mut out = vec![];
    // Sans aucun envoi, rien à regarder.
    let mut envoie = false;
    objets.iter().for_each(|o| o.parcourir(&mut |o| envoie |= !o.sends.is_empty()));
    if envoie {
        objets.iter().for_each(|o| voir(o, &mut vec![], &mut out));
    }
    out
}

// Format 25 : trims de chaîne et sortie des FX links, devenus des étages de gain

/// Ce qu'a fait [`trims_25`].
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Trims {
    pub trims: usize,
    pub sorties: usize,
    pub courbes: usize,
    pub bornes: usize,
}

enum Bacs {
    /// Un projet : la définition de chaque lien a reçu son étage.
    Projet(HashMap<Id, Plugin>),
    /// Le fichier d'un consolidé, sans registre : chaque bac porte une copie figée des réglages.
    Fige(HashMap<Id, Id>),
}

/// Un projet n'en a plus besoin (rien ne s'ouvre avant le format 25) ; le fichier d'un vieux consolidé, si : [`trims_25_objet`].
pub fn trims_25(doc: &mut Document, neuf: &mut dyn FnMut() -> Id) -> Trims {
    let mut r = Trims::default();
    let mut definitions = HashMap::new();
    for lien in &mut *doc.fx_links {
        let Lien { gain_db, pan, muted, .. } = *lien;
        let gain = Gain { db: gain_db, pan, muet: muted };
        if gain == Gain::default() {
            continue;
        }
        r.borner(gain);
        r.sorties += 1;
        let etage = gain.etage(neuf(), true, None);
        lien.plugins.push(etage.clone());
        (lien.gain_db, lien.pan, lien.muted) = (0.0, 0.0, false);
        definitions.insert(lien.id, etage);
    }
    let mut bacs = Bacs::Projet(definitions);
    pour_tous(&mut doc.items, &mut |o| trims_25_un(o, &mut bacs, neuf, &mut r));
    for stem in &mut *doc.stems {
        bacs_25(&mut stem.plugins, &mut bacs, neuf, &mut r);
        let (entree, sortie) = (std::mem::take(&mut stem.chain_in_gain_db), std::mem::take(&mut stem.chain_out_gain_db));
        if let Some(e) = r.trim(entree, false, neuf) {
            stem.plugins.en_tete(e);
        }
        stem.plugins.extend(r.trim(sortie, false, neuf));
    }
    r
}

pub fn trims_25_objet(o: &mut Objet, neuf: &mut dyn FnMut() -> Id) -> Trims {
    let (mut r, mut bacs) = (Trims::default(), Bacs::Fige(HashMap::new()));
    if let Genre::Groupe(g) = &mut o.kind {
        pour_tous(&mut g.children, &mut |o| trims_25_un(o, &mut bacs, neuf, &mut r));
    }
    trims_25_un(o, &mut bacs, neuf, &mut r);
    r
}

impl Trims {
    fn borner(&mut self, g: Gain) {
        self.bornes += (g.db != g.borne().db) as usize + (g.pan != g.borne().pan) as usize;
    }

    fn trim(&mut self, db: f32, courbe: bool, neuf: &mut dyn FnMut() -> Id) -> Option<Plugin> {
        let gain = Gain { db, ..Default::default() };
        (db != 0.0 || courbe).then(|| {
            self.borner(gain);
            self.trims += 1;
            gain.etage(neuf(), false, None)
        })
    }
}

fn trims_25_un(o: &mut Objet, bacs: &mut Bacs, neuf: &mut dyn FnMut() -> Id, r: &mut Trims) {
    bacs_25(&mut o.plugins, bacs, neuf, r);
    let (entree, sortie) = (std::mem::take(&mut o.chain_in_gain_db), std::mem::take(&mut o.chain_out_gain_db));
    let entree = r.trim(entree, o.a_des_points(Parametre::EntreeChaine), neuf);
    let sortie = r.trim(sortie, o.a_des_points(Parametre::SortieChaine), neuf);
    let vise = |p: &Option<Plugin>| p.as_ref().map(|p| Cible::nouvelle(Parametre::Plugin(p.id, "gain")));
    let (vers_entree, vers_sortie) = (vise(&entree), vise(&sortie));
    if let Some(e) = entree {
        o.plugins.en_tete(e);
    }
    o.plugins.extend(sortie);

    // La courbe du trim passe sur le gain de l'étage, en valeur de 0 à 1.
    let nouvelle = |c: &Cible| match c.parametre() {
        Parametre::EntreeChaine => Some(vers_entree.clone()),
        Parametre::SortieChaine => Some(vers_sortie.clone()),
        _ => None,
    };
    o.automation.garder(|c: &Courbe| nouvelle(&c.param).is_none_or(|n| n.is_some() && !c.points.rien()));
    for c in &mut *o.automation {
        let Some(Some(cible)) = nouvelle(&c.param) else { continue };
        c.param = cible;
        r.courbes += 1;
        for p in &mut *c.points {
            r.bornes += !(-GAIN_MAX..=GAIN_MAX).contains(&p.v) as usize;
            p.v = (p.v.clamp(-GAIN_MAX, GAIN_MAX) + GAIN_MAX) / (2.0 * GAIN_MAX);
        }
    }
    o.automation_touch.garder(|c| nouvelle(c).is_none_or(|n| n.is_some()));
    for c in &mut *o.automation_touch {
        if let Some(Some(cible)) = nouvelle(c) {
            *c = cible;
        }
    }
}

fn bacs_25(chaine: &mut Liste<Plugin>, bacs: &mut Bacs, neuf: &mut dyn FnMut() -> Id, r: &mut Trims) {
    for p in &mut **chaine {
        if let Some(rack) = &mut p.rack {
            rack.voices.iter_mut().for_each(|v| bacs_25(v, bacs, neuf, r));
            continue;
        }
        let Some(bac) = &mut p.fx_block else { continue };
        let Bac { link_id, is_detached, plugins, local, .. } = &mut **bac;
        let fige = local.as_ref().map(|l| (l.is_enabled, Gain { db: l.gain_db, pan: l.pan, muet: l.muted }));
        let fige = fige.filter(|(_, g)| *g != Gain::default());
        let allume = |is_enabled| SortieBac { is_enabled, gain_db: 0.0, pan: 0.0, muted: false, reste: Default::default() };
        match (bacs as &mut Bacs, fige) {
            (_, Some((actif, gain))) if *is_detached => {
                r.borner(gain);
                r.sorties += 1;
                plugins.push(gain.etage(neuf(), true, None));
                *local = (!actif).then(|| allume(false));
            }
            (Bacs::Fige(connus), Some((actif, gain))) => {
                let definition = *connus.entry(*link_id).or_insert_with(|| {
                    r.borner(gain);
                    r.sorties += 1;
                    neuf()
                });
                plugins.push(gain.etage(neuf(), true, Some(definition)));
                *local = Some(allume(actif));
            }
            (Bacs::Projet(definitions), _) if !*is_detached => {
                if let Some(d) = definitions.get(link_id) {
                    plugins.push(Plugin { id: neuf(), link_group_id: Some(d.id), ..d.clone() });
                }
            }
            _ => {}
        }
    }
}
