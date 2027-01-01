//! Copier, couper, coller (I-EDI-07), dans le même projet ou un autre (M-PRJ-18).

use crate::arbre::chemin;
use crate::copie::{Atelier, Choix, Paires, viser_les_copies};
use crate::notes::{self, montres};
use crate::reglages::liens_utiles;
use crate::zone::{Arrivant, Portee, Zone, acceptent, morceaux, parts_des_notes, poser_en};
use crate::{Ids, Refus, midi, tempo};
use objekat_modele::courbes::{Cible, Commentaire, Parametre};
use objekat_modele::document::Grille;
use objekat_modele::json::Liste;
use objekat_modele::midi::Sequence;
use objekat_modele::montre::{Ligne, Mots, ligne_de_base_chez, lignes, place_a_la_ligne};
use objekat_modele::objet::{Accord, Consolide, Lien, Plugin, Prise};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::Arc;

/// Ce qui a été copié. Il ne dépend plus du projet d'où il vient : ce qui y est partagé l'accompagne.
#[derive(Debug)]
pub struct Presse {
    objets: Vec<Pris>,
    /// Ceux qu'aucun groupe copié n'emporte ; leur ligne est celle de l'écran.
    notes: Vec<Commentaire>,
    debut: f64,
    ligne: i64,
    /// Une zone : sa longueur et ses lignes.
    zone: Option<(f64, BTreeSet<i64>)>,
    liens: Vec<Lien>,
    sequences: Vec<Sequence>,
    definitions: Vec<Consolide>,
    /// L'accord du projet a une référence.
    accorde: bool,
}

#[derive(Debug)]
struct Pris {
    objet: Objet,
    affichee: i64,
    cadre: Cadre,
}

/// Où l'on colle.
#[derive(Clone, Copy, Debug, Default)]
pub struct Point {
    pub temps: f64,
    /// La première ligne ; aucune : celles d'origine.
    pub ligne: Option<i64>,
    /// Le presse-papiers vient d'un autre projet.
    pub d_ailleurs: bool,
}

#[derive(Debug, Default)]
pub struct Colle {
    pub objets: Vec<Id>,
    pub notes: Vec<Id>,
    pub fin: f64,
    pub zone: Option<Zone>,
    /// Les envois retirés : leur aux n'était pas copié.
    pub envois_perdus: usize,
}

impl Presse {
    pub fn objets(&self) -> usize {
        self.objets.len()
    }

    pub fn notes(&self) -> usize {
        self.notes.len()
    }

    /// Ces objets et ces commentaires, s'il y en a de visibles.
    pub fn copier(doc: &Document, ids: &[Id], notes: &[Id]) -> Option<Self> {
        let pris: HashSet<Id> = ids.iter().copied().collect();
        let objets: Vec<Pris> = lignes(doc)
            .iter()
            .filter(|l| pris.contains(&l.objet.id))
            .map(|l| Pris { objet: l.objet.clone(), affichee: l.affichee, cadre: tempo::cadre_de(doc, l.objet.id) })
            .collect();
        let groupes = objets.iter().map(|p| p.objet.id).collect();
        let mut libres = notes::libres(doc, montres(doc), &groupes);
        libres.retain(|m| m.note.id.is_some_and(|id| notes.contains(&id)));
        let notes: Vec<Commentaire> = libres.into_iter().map(|m| Commentaire { lane: m.affichee, ..m.note }).collect();
        let debuts = objets.iter().map(|p| p.objet.start_time).chain(notes.iter().map(|c| c.start_time));
        let debut = debuts.reduce(f64::min)?;
        let ligne = objets.iter().map(|p| p.affichee).chain(notes.iter().map(|c| c.lane)).min()?;
        Some(Self::avec_ses_registres(doc, objets, notes, debut, ligne, None))
    }

    /// Ce que la zone contient, coupé à ses bornes ; le projet n'est pas touché.
    pub fn copier_la_zone(doc: &Document, zone: &Zone, ids: Ids, mots: &Mots) -> Option<Self> {
        let (temps, portee) = (zone.temps(), Portee::des_lignes(doc, &zone.lignes));
        let affichees: HashMap<Id, i64> = lignes(doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
        let mut a = Atelier::new(doc, ids, mots);
        a.choix = Choix::Garder;
        let (pris, groupes) = morceaux(&mut a, &portee, &temps, &[]);
        let mut notes = vec![];
        for m in portee.notes(doc, &temps, &groupes) {
            let affichee = m.affichee;
            notes.extend(
                parts_des_notes(&mut a, vec![m], &temps, 0.0).into_iter().map(|(_, c)| Commentaire { lane: affichee, ..c }),
            );
        }
        if pris.is_empty() && notes.is_empty() {
            return None;
        }
        let pris = pris.into_iter().map(|m| {
            let affichee = affichees.get(&m.objet.id).copied().unwrap_or(0);
            let mut objet = m.objet;
            partout(&mut objet, &mut |o| (o.automation_open, o.piano_roll_open) = (false, false));
            Pris { objet, affichee, cadre: m.cadre }
        });
        let ligne = zone.lignes.first().copied().unwrap_or(0);
        let lignes = Some((zone.longueur(), zone.lignes.clone()));
        Some(Self::avec_ses_registres(doc, pris.collect(), notes, zone.debut, ligne, lignes))
    }

    fn avec_ses_registres(
        doc: &Document,
        objets: Vec<Pris>,
        notes: Vec<Commentaire>,
        debut: f64,
        ligne: i64,
        zone: Option<(f64, BTreeSet<i64>)>,
    ) -> Self {
        let (mut sequences, mut definitions, mut accorde) = (HashSet::new(), HashSet::new(), false);
        for p in &objets {
            p.objet.parcourir(&mut |o| {
                sequences.extend(o.midi_sequence.as_ref().map(|s| s.id));
                definitions.extend(o.definition_id);
                accorde |= o.mpe && o.tuning_role == Some(Accord::Suit);
            });
        }
        // Un consolidé en contient d'autres.
        let mut suite: Vec<Id> = definitions.iter().copied().collect();
        while let Some(id) = suite.pop() {
            let d = doc.object_definitions.iter().find(|d| d.id == id);
            suite.extend(
                d.into_iter().flat_map(|d| d.depends_on.iter()).map(|d| d.definition_id).filter(|d| definitions.insert(*d)),
            );
        }
        accorde = accorde && a_une_reference(doc);
        let liens = liens_utiles(objets.iter().map(|p| &p.objet), &[]);
        Self {
            liens: doc.fx_links.iter().filter(|l| liens.contains(&l.id)).cloned().collect(),
            sequences: doc.midi_sequences.iter().filter(|s| sequences.contains(&s.id)).cloned().collect(),
            definitions: doc.object_definitions.iter().filter(|d| definitions.contains(&d.id)).cloned().collect(),
            accorde,
            objets,
            notes,
            debut,
            ligne,
            zone,
        }
    }

    /// Ce que le projet a oublié depuis la copie, et que la copie nomme encore.
    fn rappeler(&self, doc: &mut Document) {
        fn manquants<T: Clone>(la: &mut Liste<T>, d_ici: &[T], id: impl Fn(&T) -> Id) {
            let connus: HashSet<Id> = la.iter().map(&id).collect();
            la.extend(d_ici.iter().filter(|x| !connus.contains(&id(x))).cloned());
        }
        manquants(&mut doc.fx_links, &self.liens, |l| l.id);
        manquants(&mut doc.midi_sequences, &self.sequences, |s| s.id);
        manquants(&mut doc.object_definitions, &self.definitions, |d| d.id);
    }
}

/// Un clip visible ou non donne leur accord aux autres.
fn a_une_reference(doc: &Document) -> bool {
    let mut oui = false;
    doc.parcourir(&mut |o| oui |= o.tuning_role == Some(Accord::Reference));
    oui
}

/// Où va chaque ligne d'un lot : tout entre dans le groupe ouvert où tombe sa première, ou dans un groupe ouvert plus profond.
struct Places<'d> {
    doc: &'d Document,
    lignes: Vec<Ligne<'d>>,
    /// Le groupe de la première ligne, et sa ligne à l'écran.
    hote: Option<(&'d Objet, i64)>,
    vues: HashMap<i64, (Option<Id>, i64)>,
}

impl<'d> Places<'d> {
    fn nouvelles(doc: &'d Document, premiere: i64) -> Self {
        let mut lignes = lignes(doc);
        lignes.retain(|l| l.ouvre > 0);
        let hote = place_a_la_ligne(&lignes, doc, premiere, |_| false).0;
        let hote = hote.and_then(|g| lignes.iter().find(|l| l.objet.id == g)).map(|l| (l.objet, l.affichee));
        Self { doc, lignes, hote, vues: HashMap::new() }
    }

    fn de(&mut self, affichee: i64) -> (Option<Id>, i64) {
        if let Some(p) = self.vues.get(&affichee) {
            return *p;
        }
        let la = place_a_la_ligne(&self.lignes, self.doc, affichee, |_| false);
        let p = match self.hote {
            Some((g, tete)) if la.0.is_none_or(|v| chemin(self.doc, v).iter().all(|o| o.id != g.id)) => {
                (Some(g.id), ligne_de_base_chez(g.enfants(), (affichee - tete - 1).max(0)))
            }
            _ => la,
        };
        self.vues.insert(affichee, p);
        p
    }
}

/// Colle. Ce qui est dessous laisse la place ; refusé en entier si une place refuse un objet.
pub fn coller(a: &mut Atelier, presse: &Presse, ou: Point) -> Result<Colle, Refus> {
    if ou.d_ailleurs && presse.accorde {
        return Err(Refus::CollerAccord);
    }
    let descend = ou.ligne.map_or(0, |l| l - presse.ligne);
    let debuts = presse.objets.iter().map(|p| p.objet.start_time).chain(presse.notes.iter().map(|c| c.start_time));
    let dt = debuts.map(|d| -d).fold(ou.temps - presse.debut, f64::max); // rien ne se colle avant zéro
    let (places, places_des_notes): (Vec<_>, Vec<_>) = {
        let mut places = Places::nouvelles(&a.doc, presse.ligne + descend);
        let objets = presse.objets.iter().map(|p| places.de(p.affichee + descend)).collect();
        (objets, presse.notes.iter().map(|c| places.de((c.lane + descend).max(0))).collect())
    };
    // Un infini collé sur la ligne d'un autre redevient borné : sa ligne ne le refuse pas.
    let poses = presse.objets.iter().zip(&places).filter(|(p, l)| l.0.is_some() || !p.objet.est_bus_infini());
    acceptent(&a.doc, poses.map(|(p, l)| (&p.objet, *l)))?;

    let mut copies = Paires::new();
    let mut arrivants: Vec<Arrivant> = vec![];
    if ou.d_ailleurs {
        // Un FX link ne se partage pas entre deux projets : chaque plugin se copie, quel que soit le choix.
        a.choix = Choix::Copier;
    } else {
        presse.rappeler(&mut a.doc);
    }
    for (p, (parent, lane)) in presse.objets.iter().zip(places) {
        let mut objet = if ou.d_ailleurs {
            let mut o = p.objet.clone();
            detacher(&mut o, &presse.sequences, a.ids);
            let mut copie = a.copier(&o, dt, &mut copies);
            garder_la_vue(&mut copie, &o);
            copie
        } else {
            a.copier(&p.objet, dt, &mut copies)
        };
        objet.lane = lane;
        arrivants.push(Arrivant { objet, parent, cadre: p.cadre.clone(), avant: p.objet.start_time });
    }
    let mut douane = ou.d_ailleurs.then(|| Douane::nouvelle(presse, &copies));
    for n in &mut arrivants {
        viser_les_copies(&mut n.objet, &copies);
        match &mut douane {
            Some(d) => d.passer(&mut n.objet, a.ids),
            None => oublier_les_stems_partis(&mut n.objet, &a.doc),
        }
    }
    let mut envois_perdus = 0;
    if let Some(d) = douane {
        a.doc.fx_links.extend(d.liens);
        a.doc.object_definitions.extend(d.definitions);
        envois_perdus = d.envois_perdus;
    } else {
        a.nettoyer_les_envois();
    }

    let fins = presse.objets.iter().map(|p| p.objet.start_time + p.objet.duration);
    let fins = fins.chain(presse.notes.iter().map(|c| c.start_time + c.duration));
    let fin = fins.map(|f| f + dt).fold(ou.temps, f64::max);
    let posees = presse.notes.iter().zip(places_des_notes).map(|(c, (parent, lane))| {
        (parent, Commentaire { id: Some((a.ids)()), start_time: c.start_time + dt, lane, ..c.clone() })
    });
    let posees: Vec<_> = posees.collect();
    // D'un projet à l'autre, les notes gardent leurs mesures, quelle que soit la grille.
    let mesures = ou.d_ailleurs || a.doc.grid_mode == Grille::Bpm;
    let objets = poser_en(a, arrivants, mesures);
    let notes = notes::poser(&mut a.doc, posees, a.ids);
    let zone = presse.zone.as_ref().map(|(longueur, lignes)| Zone {
        debut: ou.temps,
        fin: ou.temps + longueur,
        lignes: lignes.iter().map(|l| l + descend).collect(),
        regle: false,
    });
    Ok(Colle { objets, notes, fin: zone.as_ref().map_or(fin, |z| z.fin), zone, envois_perdus })
}

fn partout(o: &mut Objet, f: &mut dyn FnMut(&mut Objet)) {
    f(o);
    if let Genre::Groupe(g) = &mut o.kind {
        g.children.iter_mut().for_each(|e| partout(Arc::make_mut(e), f));
    }
}

/// Une prise emporte les notes de sa séquence, et l'accord ne suit plus personne (M-MID-44).
fn detacher(o: &mut Objet, sequences: &[Sequence], ids: Ids) {
    partout(o, &mut |o| {
        midi::quitter_la_sequence(o, sequences, &mut *ids);
        if o.tuning_role.take().is_some()
            && let Genre::Midi(m) = &mut o.kind
        {
            m.notes.iter_mut().for_each(|n| n.tuning_detached = false);
        }
    });
}

/// D'un projet à l'autre, un objet arrive ouvert s'il l'était, et un contenu de consolidé garde le tempo où il a été compté.
fn garder_la_vue(copie: &mut Objet, o: &Objet) {
    (copie.automation_open, copie.piano_roll_open) = (o.automation_open, o.piano_roll_open);
    copie.counted_in = o.counted_in.clone();
    if let Genre::Groupe(g) = &mut copie.kind {
        g.children.iter_mut().zip(o.enfants()).for_each(|(c, e)| garder_la_vue(Arc::make_mut(c), e));
    }
}

fn oublier_les_stems_partis(o: &mut Objet, doc: &Document) {
    if o.stem_id.is_some_and(|s| doc.stems.iter().all(|t| t.id != s)) {
        partout(o, &mut |o| o.stem_id = None);
    }
}

/// Ce qu'un objet laisse, et ce qu'il renouvelle, en entrant dans un autre projet.
struct Douane<'a> {
    presse: &'a Presse,
    copies: &'a Paires,
    arrives: HashSet<Id>,
    /// Le FX link neuf de chaque ancien, et ses définitions.
    bacs: HashMap<Id, (Id, Paires)>,
    liens: Vec<Lien>,
    consolides: Paires,
    definitions: Vec<Consolide>,
    envois_perdus: usize,
}

impl<'a> Douane<'a> {
    fn nouvelle(presse: &'a Presse, copies: &'a Paires) -> Self {
        Self {
            presse,
            copies,
            arrives: copies.values().copied().collect(),
            bacs: HashMap::new(),
            liens: vec![],
            consolides: Paires::new(),
            definitions: vec![],
            envois_perdus: 0,
        }
    }

    fn passer(&mut self, o: &mut Objet, ids: Ids) {
        partout(o, &mut |o| self.un(o, &mut *ids));
    }

    fn un(&mut self, o: &mut Objet, ids: Ids) {
        // Le stem, les entrées : ceux de l'autre projet.
        (o.stem_id, o.record_input, o.record_midi_input, o.record_take_mode) = (None, None, None, Prise::Muette);
        o.definition_id = o.definition_id.map(|d| self.consolide(d, &mut *ids));
        let mut perdus = HashSet::new();
        let arrives = &self.arrives;
        for s in o.sends.iter().filter(|s| !arrives.contains(&s.aux_id)) {
            self.envois_perdus += 1;
            Plugin::parcourir(&s.plugins, &mut |p| _ = perdus.insert(p.id));
        }
        o.sends.garder(|s| arrives.contains(&s.aux_id));
        let reste = |c: &Cible| match c.parametre() {
            Parametre::Envoi(aux) => arrives.contains(&aux),
            Parametre::Plugin(p, _) => !perdus.contains(&p),
            _ => true,
        };
        o.automation.garder(|c| reste(&c.param));
        o.automation_touch.garder(reste);
        o.chaines_mut().for_each(|c| self.chaine(c, &mut *ids));
    }

    fn chaine(&mut self, chaine: &mut Liste<Plugin>, ids: Ids) {
        chaine.garder(|p| p.send_marker.as_ref().is_none_or(|m| self.arrives.contains(&m.aux_id)));
        let mut i = 0;
        while i < chaine.len() {
            let p = &mut chaine[i];
            p.sidechain.take_if(|c| !self.arrives.contains(&c.source_id));
            if let Some(b) = &mut p.fx_block {
                if let Some((lien, definitions)) = self.bac(b.link_id, &mut *ids) {
                    b.link_id = lien;
                    self.relier(&mut b.plugins, &definitions);
                } else {
                    // Son FX link n'est pas dans la copie : ses plugins restent, seuls.
                    let mut seuls = b.plugins.to_vec();
                    self.relier(&mut seuls, &Paires::new());
                    let n = seuls.len();
                    chaine.splice(i..=i, seuls);
                    i += n;
                    continue;
                }
            } else {
                for s in p.series_mut() {
                    self.chaine(s, &mut *ids);
                }
            }
            i += 1;
        }
    }

    fn relier(&self, plugins: &mut [Plugin], definitions: &Paires) {
        for p in plugins {
            let suivre = |l: Option<Id>| l.and_then(|l| definitions.get(&l).copied());
            (p.link_group_id, p.detached_link_group_id) = (suivre(p.link_group_id), suivre(p.detached_link_group_id));
            p.sidechain.take_if(|c| !self.arrives.contains(&c.source_id));
            p.series_mut().iter_mut().for_each(|s| self.relier(s, definitions));
        }
    }

    /// Un FX link neuf par ancien : les objets collés ensemble le partagent.
    fn bac(&mut self, ancien: Id, ids: Ids) -> Option<(Id, Paires)> {
        if let Some(b) = self.bacs.get(&ancien) {
            return Some(b.clone());
        }
        let mut lien = self.presse.liens.iter().find(|l| l.id == ancien)?.clone();
        let mut definitions = Paires::new();
        self.definir(&mut lien.plugins, &mut definitions, &mut *ids);
        lien.id = ids();
        lien.name_source_id = lien.name_source_id.and_then(|o| self.copies.get(&o).copied());
        let neuf = (lien.id, definitions);
        self.liens.push(lien);
        self.bacs.insert(ancien, neuf.clone());
        Some(neuf)
    }

    fn definir(&self, plugins: &mut [Plugin], definitions: &mut Paires, ids: Ids) {
        for p in plugins {
            let neuf = ids();
            definitions.insert(std::mem::replace(&mut p.id, neuf), neuf);
            if let Some(c) = &mut p.sidechain {
                c.source_id = *self.copies.get(&c.source_id).unwrap_or(&c.source_id);
            }
            p.sidechain.take_if(|c| !self.arrives.contains(&c.source_id));
            p.series_mut().iter_mut().for_each(|s| self.definir(s, definitions, &mut *ids));
        }
    }

    fn consolide(&mut self, ancien: Id, ids: Ids) -> Id {
        if let Some(d) = self.consolides.get(&ancien) {
            return *d;
        }
        let neuf = ids();
        self.consolides.insert(ancien, neuf);
        if let Some(d) = self.presse.definitions.iter().find(|d| d.id == ancien) {
            let mut d = Consolide { id: neuf, ..d.clone() };
            d.depends_on.iter_mut().for_each(|d| d.definition_id = self.consolide(d.definition_id, &mut *ids));
            self.definitions.push(d);
        }
        neuf
    }
}
