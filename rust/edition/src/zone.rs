//! Une zone : un passage et des lignes. La vider, la grouper, en tirer les copies (M-EDI-15 à 17, I-EDI-05).

use crate::arbre::{chemin, modifier};
use crate::bords::{self, face_neuve, serrer_les_fondus};
use crate::copie::{Atelier, Paires, viser_les_copies};
use crate::coupe::{boucler_la_droite, couper_un, fendre, remplir};
use crate::notes::{self, Montre, montres};
use crate::recouvre::{MIETTE, creuser};
use crate::{Refus, croises, midi, objets, recouvre, tempo};
use objekat_modele::courbes::Commentaire;
use objekat_modele::montre::{lignes, montre_ses_enfants};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::ops::Range;
use std::sync::Arc;

/// Un bord d'objet plus près que cela d'une coupe y est déjà.
pub const PRES: f64 = 0.001;

/// La zone de temps : ce passage, sur ces lignes affichées.
#[derive(Clone, Debug, PartialEq)]
pub struct Zone {
    pub debut: f64,
    pub fin: f64,
    pub lignes: BTreeSet<i64>,
    /// Tracée dans la règle : c'est le temps lui-même (M-EDI-18).
    pub regle: bool,
}

impl Zone {
    pub fn temps(&self) -> Range<f64> {
        self.debut..self.fin
    }

    pub fn longueur(&self) -> f64 {
        self.fin - self.debut
    }
}

/// Les lignes qu'un geste prend, chacune chez son parent, et le conteneur où il reste : le plus haut qu'elles touchent (M-EDI-16).
#[derive(Clone, Debug)]
pub struct Portee {
    pub dans: Option<Id>,
    pub rangees: HashSet<(Option<Id>, i64)>,
}

impl Portee {
    pub fn des_lignes(doc: &Document, prises: &BTreeSet<i64>) -> Self {
        let lignes = lignes(doc);
        let notes = montres(doc);
        let objets = lignes.iter().filter(|l| prises.contains(&l.affichee));
        let objets = objets.map(|l| (l.profondeur, l.parent.map(|g| g.id), l.objet.lane));
        let notes = notes.iter().filter(|m| prises.contains(&m.affichee)).map(|m| (m.profondeur, m.parent, m.note.lane));
        let tout: Vec<_> = objets.chain(notes).collect();
        Self {
            dans: tout.iter().min_by_key(|t| t.0).and_then(|t| t.1),
            rangees: tout.into_iter().map(|(_, parent, ligne)| (parent, ligne)).collect(),
        }
    }

    pub(crate) fn a(&self, parent: Option<Id>, o: &Objet) -> bool {
        self.rangees.contains(&(parent, o.lane))
    }

    pub(crate) fn enfants<'d>(&self, doc: &'d Document) -> &'d [Arc<Objet>] {
        self.dans.map_or(&doc.items, |g| doc.trouver(g).map_or(&[], |g| g.enfants()))
    }

    /// Tout ce que montre le conteneur est pris ; un infini n'en empêche pas.
    pub(crate) fn couvre(&self, doc: &Document) -> bool {
        fn dans(p: &Portee, liste: &[Arc<Objet>], parent: Option<Id>) -> bool {
            liste
                .iter()
                .all(|o| p.a(parent, o) || (o.est_bus_infini() && (!montre_ses_enfants(o) || dans(p, o.enfants(), Some(o.id)))))
        }
        dans(self, self.enfants(doc), self.dans)
    }

    /// Les objets visibles de ces lignes qui ont une part dans ce passage, du plus haut au plus profond, sans ceux qu'un groupe de la liste
    /// contient.
    pub fn touches(&self, doc: &Document, temps: &Range<f64>) -> Vec<Id> {
        let mut pris: Vec<_> = lignes(doc)
            .into_iter()
            .filter(|l| a_une_part(l.objet, temps) && !l.objet.est_bus_infini() && self.a(l.parent.map(|g| g.id), l.objet))
            .map(|l| (l.profondeur, l.objet.id))
            .collect();
        pris.sort_by_key(|p| p.0);
        let ids: Vec<Id> = pris.into_iter().map(|p| p.1).collect();
        sans_descendants(doc, &ids)
    }

    pub fn notes(&self, doc: &Document, temps: &Range<f64>, sauf: &HashSet<Id>) -> Vec<Montre> {
        let mut notes = montres(doc);
        notes.retain(|m| self.rangees.contains(&(m.parent, m.note.lane)) && notes::recouvre(&m.note, temps.start, temps.end));
        notes::libres(doc, notes, sauf)
    }
}

fn a_une_part(o: &Objet, temps: &Range<f64>) -> bool {
    (o.start_time + o.duration).min(temps.end) - o.start_time.max(temps.start) >= MIETTE
}

/// Sans ceux qu'un groupe de la liste contient.
pub(crate) fn sans_descendants(doc: &Document, ids: &[Id]) -> Vec<Id> {
    fn dans(liste: &[Arc<Objet>], pris: &HashSet<Id>, libres: &mut HashSet<Id>) {
        for o in liste {
            if pris.contains(&o.id) {
                libres.insert(o.id);
            } else {
                dans(o.enfants(), pris, libres);
            }
        }
    }
    let mut libres = HashSet::new();
    dans(&doc.items, &ids.iter().copied().collect(), &mut libres);
    ids.iter().filter(|id| libres.contains(id)).copied().collect()
}

// Vider

/// Ôte ce passage de ces lignes, sans rien refermer. Un infini n'est jamais touché (M-EDI-15). Rend faux s'il n'y avait rien.
pub(crate) fn vider_les_lignes(a: &mut Atelier, portee: &Portee, temps: &Range<f64>, sauf: &[Id]) -> bool {
    let mut touches = portee.touches(&a.doc, temps);
    touches.retain(|id| !sauf.contains(id));
    let mut paires = croises::autour(&a.doc, &touches);
    for id in &touches {
        if let Some(droite) = percer(a, *id, temps) {
            paires.iter_mut().filter(|p| p.0 == *id).for_each(|p| p.0 = droite);
        }
    }
    for id in &touches {
        percer_les_notes(a, *id, temps);
    }
    paires.into_iter().for_each(|(g, d)| croises::refaire(&mut a.doc, g, d));
    !touches.is_empty()
}

/// Ôte ce passage d'un objet. S'il en reste des deux côtés, rend le morceau droit.
fn percer(a: &mut Atelier, id: Id, temps: &Range<f64>) -> Option<Id> {
    let o = a.doc.trouver(id)?;
    let (debut, fin, hublot) = (o.start_time, o.start_time + o.duration, o.est_hublot());
    let (de, jusqu) = (temps.start, temps.end);
    let (tete, queue) = (debut >= de - MIETTE, fin <= jusqu + MIETTE);
    if tete && queue {
        a.oter(id);
        return None;
    }
    if tete {
        // La matière retirée emporte sa part du fondu (M-EDI-13).
        a.avec(id, |o, cadre, sequences, ids| {
            o.fade_in = (o.fade_in - (jusqu - debut)).max(0.0);
            bords::avancer(o, jusqu, fin - jusqu, cadre, sequences, ids);
            serrer_les_fondus(o);
        });
        if !hublot {
            creuser(a, id, debut, jusqu);
        }
        return None;
    }
    let droite = if queue { None } else { couper_un(a, id, jusqu, false) };
    modifier(&mut a.doc, id, |o| {
        let sortie = if droite.is_some() { 0.0 } else { (o.fade_out - (o.start_time + o.duration - de)).max(0.0) };
        bords::cadrer(o, debut, de - debut);
        o.fade_out = sortie;
        serrer_les_fondus(o);
    });
    if !hublot {
        creuser(a, id, de, if droite.is_some() { jusqu } else { fin });
    }
    droite
}

/// Les commentaires d'un groupe percé le sont aussi, à toute profondeur.
fn percer_les_notes(a: &mut Atelier, id: Id, temps: &Range<f64>) {
    let Some(g) = a.doc.trouver(id).filter(|g| g.est_groupe() && !g.est_hublot()) else { return };
    let pris: Vec<Id> = g.comments.iter().filter_map(|c| c.id).collect();
    let touche = |e: &&Arc<Objet>| e.est_groupe() && e.start_time < temps.end && e.start_time + e.duration > temps.start;
    let dedans: Vec<Id> = g.enfants().iter().filter(touche).map(|e| e.id).collect();
    percer_ces_notes(a, pris.into_iter().map(|c| (Some(id), c)), temps);
    dedans.into_iter().for_each(|e| percer_les_notes(a, e, temps));
}

pub(crate) fn percer_ces_notes(a: &mut Atelier, pris: impl Iterator<Item = (Option<Id>, Id)>, temps: &Range<f64>) {
    for (parent, c) in pris {
        notes::dans_la_liste(&mut a.doc, parent, |l| notes::percer(l, c, temps.start, temps.end, a.ids));
    }
}

/// Efface ce que contient la zone. Rend faux si elle est vide.
pub fn effacer(a: &mut Atelier, zone: &Zone) -> bool {
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    let temps = zone.temps();
    let groupes = portee.touches(&a.doc, &temps).into_iter().collect();
    let notes = portee.notes(&a.doc, &temps, &groupes);
    let vide = vider_les_lignes(a, &portee, &temps, &[]);
    percer_ces_notes(a, notes.iter().filter_map(|m| Some((m.parent, m.note.id?))), &temps);
    vide || !notes.is_empty()
}

// Copier

/// Ce qu'une zone emporte d'un objet : il garde son identifiant et ses plugins, la copie les renouvelle.
pub(crate) struct Morceau {
    pub objet: Objet,
    pub parent: Option<Id>,
    /// Le tempo qu'il suivait, et son début.
    pub cadre: Cadre,
}

/// Les morceaux de ces lignes dans ce passage, et les groupes qu'ils emportent. `sauf` : des groupes traités à part.
pub(crate) fn morceaux(a: &mut Atelier, portee: &Portee, temps: &Range<f64>, sauf: &[Id]) -> (Vec<Morceau>, HashSet<Id>) {
    let touches = portee.touches(&a.doc, temps);
    let rang: Vec<Id> = lignes(&a.doc).iter().map(|l| l.objet.id).filter(|id| touches.contains(id)).collect();
    let (mut out, mut groupes) = (vec![], HashSet::new());
    for id in rang {
        let (o, parent) = {
            let chemin = chemin(&a.doc, id);
            let Some(o) = chemin.last() else { continue };
            ((*o).clone(), chemin.iter().rev().nth(1).map(|g| g.id))
        };
        if o.est_groupe() {
            groupes.insert(id);
        }
        if !sauf.contains(&id) {
            let cadre = tempo::cadre_de(&a.doc, id);
            out.push(Morceau { objet: morceau(a, &o, temps, &cadre), parent, cadre });
        }
    }
    (out, groupes)
}

fn morceau(a: &mut Atelier, o: &Objet, temps: &Range<f64>, cadre: &Cadre) -> Objet {
    let (debut, fin) = (o.start_time, o.start_time + o.duration);
    let (de, jusqu) = (debut.max(temps.start), fin.min(temps.end));
    let mut r = o.clone();
    bords::cadrer(&mut r, de, jusqu - de);
    if de > debut {
        face_neuve(&mut r.fade_in, &mut r.fade_in_curve);
    }
    if jusqu < fin {
        face_neuve(&mut r.fade_out, &mut r.fade_out_curve);
    }
    serrer_les_fondus(&mut r);
    if o.est_midi() {
        midi::morceau(&mut r, debut, de - debut, Some(jusqu - debut), cadre, &a.doc.midi_sequences, a.ids);
    }
    if o.est_groupe() {
        let mut copies = Paires::new();
        if !boucler_la_droite(a, o, &mut r, de, cadre, &mut copies) {
            let dedans = o.own_tempo.as_deref().unwrap_or(cadre);
            remplir(&mut r, contenu(a, o.enfants(), &(de..jusqu), dedans, &mut copies));
            r.comments.garder(|c| c.start_time >= temps.start && c.start_time < temps.end);
        }
        if let Genre::Groupe(g) = &mut r.kind {
            g.children.iter_mut().for_each(|e| viser_les_copies(Arc::make_mut(e), &copies));
        }
    }
    r
}

/// Ce qu'un passage garde du contenu d'un groupe.
pub(crate) fn contenu(
    a: &mut Atelier,
    enfants: &[Arc<Objet>],
    temps: &Range<f64>,
    cadre: &Cadre,
    copies: &mut Paires,
) -> Vec<Arc<Objet>> {
    let mut out = vec![];
    for e in enfants {
        let Some(apres) = fendre(a, e, temps.start, cadre, copies).1 else { continue };
        out.extend(fendre(a, &apres, temps.end, cadre, &mut Paires::new()).0);
    }
    out
}

/// La part d'un commentaire dans la zone, prête à être posée `delta` plus loin.
pub(crate) fn parts_des_notes(
    a: &mut Atelier,
    notes: Vec<Montre>,
    temps: &Range<f64>,
    delta: f64,
) -> Vec<(Option<Id>, Commentaire)> {
    let mut out = vec![];
    for m in notes {
        let (de, jusqu) = (m.note.start_time.max(temps.start), (m.note.start_time + m.note.duration).min(temps.end));
        if jusqu - de >= notes::COURT {
            let c = Commentaire { id: Some((a.ids)()), start_time: de + delta, duration: jusqu - de, ..m.note };
            out.push((m.parent, c));
        }
    }
    out
}

// Couper aux bornes

/// Coupe aux deux bornes ce qui les traverse, la fenêtre seule pour un groupe ; rend ce qui est dedans, ou rien si rien n'est coupé.
pub fn couper_aux_bornes(a: &mut Atelier, zone: &Zone) -> Option<Vec<Id>> {
    let mut coupe = false;
    for t in [zone.fin, zone.debut] {
        let traverse = |o: &Objet| !o.est_bus_infini() && o.start_time < t - PRES && o.start_time + o.duration > t + PRES;
        let ids = sur_ces_lignes(&a.doc, &zone.lignes, traverse);
        let ids = sans_descendants(&a.doc, &ids);
        coupe |= !crate::coupe::couper(a, &ids, t, None, true).morceaux.is_empty();
    }
    let dedans = |o: &Objet| o.start_time > zone.debut - PRES && o.start_time + o.duration < zone.fin + PRES;
    coupe.then(|| sur_ces_lignes(&a.doc, &zone.lignes, dedans))
}

pub fn sur_ces_lignes(doc: &Document, prises: &BTreeSet<i64>, ok: impl Fn(&Objet) -> bool) -> Vec<Id> {
    lignes(doc).iter().filter(|l| prises.contains(&l.affichee) && ok(l.objet)).map(|l| l.objet.id).collect()
}

/// Les lignes affichées de ces objets.
pub fn sur_sa_ligne(doc: &Document, ids: &[Id]) -> BTreeSet<i64> {
    lignes(doc).iter().filter(|l| ids.contains(&l.objet.id)).map(|l| l.affichee).collect()
}

// Grouper

/// Où va le groupe d'une zone : le groupe ouvert le plus profond qui montre toutes ses lignes, et la ligne qu'il y prend s'il est vide.
pub fn conteneur(doc: &Document, prises: &BTreeSet<i64>) -> (Option<Id>, i64) {
    let premiere = prises.first().copied().unwrap_or(0);
    let lignes = lignes(doc);
    let montre = |l: &&objekat_modele::montre::Ligne| {
        montre_ses_enfants(l.objet) && prises.iter().all(|p| (l.affichee + 1..=l.affichee + l.ouvre).contains(p))
    };
    match lignes.iter().filter(montre).max_by_key(|l| l.affichee) {
        Some(l) => (Some(l.objet.id), (premiere - l.affichee - 1).max(0)),
        None => (None, objekat_modele::montre::ligne_de_base(doc, premiere)),
    }
}

/// Les frères d'un même conteneur que la zone prend.
pub fn freres_pris(doc: &Document, zone: &Zone, dans: Option<Id>) -> Vec<Id> {
    lignes(doc)
        .iter()
        .filter(|l| l.parent.map(|g| g.id) == dans && zone.lignes.contains(&l.affichee) && !l.objet.est_bus_infini())
        .filter(|l| a_une_part(l.objet, &zone.temps()))
        .map(|l| l.objet.id)
        .collect()
}

/// Groupe ce que contient la zone ; ce qui la traverse est coupé. Le groupe en prend les bornes, même vide. Rien si, vide, il recouvrirait
/// un objet.
pub fn grouper(a: &mut Atelier, zone: &Zone, stem: Option<Id>) -> Option<Id> {
    let (dans, vide) = conteneur(&a.doc, &zone.lignes);
    let temps = zone.temps();
    if freres_pris(&a.doc, zone, dans).is_empty() {
        let freres = dans.map_or(&a.doc.items[..], |g| a.doc.trouver(g).map_or(&[], |g| g.enfants()));
        let pris = |o: &Arc<Objet>| {
            o.est_bus_infini() || (o.start_time < temps.end - 1e-9 && o.start_time + o.duration > temps.start + 1e-9)
        };
        if freres.iter().any(|o| o.lane == vide && pris(o)) {
            return None;
        }
    }
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    for t in [temps.start, temps.end] {
        let notes = portee.notes(&a.doc, &temps, &HashSet::new());
        for (parent, id) in notes.iter().filter(|m| m.parent == dans).filter_map(|m| Some((m.parent, m.note.id?))) {
            notes::dans_la_liste(&mut a.doc, parent, |l| notes::couper(l, id, t, a.ids));
        }
        let pris = freres_pris(&a.doc, zone, dans);
        crate::coupe::couper(a, &pris, t, None, false);
    }
    let mut pris = freres_pris(&a.doc, zone, dans);
    pris.retain(|id| a.doc.trouver(*id).is_some_and(|o| o.start_time >= temps.start && o.start_time + o.duration <= temps.end));
    let notes: Vec<Id> = portee
        .notes(&a.doc, &temps, &HashSet::new())
        .into_iter()
        .filter(|m| m.parent == dans && m.note.start_time >= temps.start - 1e-9)
        .filter(|m| m.note.start_time + m.note.duration <= temps.end + 1e-9)
        .filter_map(|m| m.note.id)
        .collect();
    Some(crate::groupes::rassembler(a, dans, &pris, &notes, stem, Some((temps.start, temps.end)), vide))
}

// Poser des copies

/// Une copie qui arrive : sa ligne est celle de son parent.
pub(crate) struct Arrivant {
    pub objet: Objet,
    pub parent: Option<Id>,
    pub cadre: Cadre,
    /// Le début de son modèle.
    pub avant: f64,
}

/// Copie ces objets `delta` plus loin ; ce qu'ils s'envoient entre eux vise les copies (M-EDI-25).
pub(crate) fn copier(a: &mut Atelier, modeles: Vec<Morceau>, delta: f64) -> Vec<Arrivant> {
    let mut copies = Paires::new();
    let mut out: Vec<Arrivant> = vec![];
    for m in modeles {
        let objet = a.copier(&m.objet, delta, &mut copies);
        out.push(Arrivant { objet, parent: m.parent, cadre: m.cadre, avant: m.objet.start_time });
    }
    out.iter_mut().for_each(|n| viser_les_copies(&mut n.objet, &copies));
    out
}

/// Pose ces copies ; elles prennent le tempo de l'endroit, et ce qu'elles recouvrent leur laisse la place.
pub(crate) fn poser(a: &mut Atelier, arrivants: Vec<Arrivant>) -> Vec<Id> {
    let ids: Vec<Id> = arrivants.iter().map(|n| n.objet.id).collect();
    let suites: Vec<(Id, Cadre, f64)> = arrivants.iter().map(|n| (n.objet.id, n.cadre.clone(), n.avant)).collect();
    for n in arrivants {
        objets::ranger(&mut a.doc, n.parent, n.objet);
    }
    for (id, cadre, avant) in &suites {
        crate::groupes::donner_une_ligne(&mut a.doc, *id);
        crate::place::reposer(a, *id, cadre, *avant);
    }
    ids.iter().for_each(|id| recouvre::regler(a, *id));
    ids
}

// Glisser

/// Ce qu'une zone glissée a posé.
#[derive(Debug)]
pub struct Glisse {
    pub objets: Vec<Id>,
    pub notes: Vec<Id>,
    pub zone: Zone,
}

/// Où mène une ligne affichée, sans entrer dans ces groupes.
fn a_la_ligne(doc: &Document, affichee: i64, sauf: &HashSet<Id>) -> (Option<Id>, i64) {
    let affichee = affichee.max(0);
    let lignes = lignes(doc);
    let montrent = lignes.iter().filter(|l| montre_ses_enfants(l.objet) && !sauf.contains(&l.objet.id));
    let la = montrent.filter(|l| (l.affichee + 1..=l.affichee + l.ouvre).contains(&affichee)).max_by_key(|l| l.affichee);
    la.map_or_else(
        || (None, objekat_modele::montre::ligne_de_base(doc, affichee)),
        |l| (Some(l.objet.id), affichee - l.affichee - 1),
    )
}

/// Ces places acceptent ces objets.
fn acceptent<'o>(doc: &Document, places: impl Iterator<Item = (&'o Objet, (Option<Id>, i64))>) -> Result<(), Refus> {
    for (o, (groupe, ligne)) in places {
        match groupe {
            Some(g) if chemin(doc, g).iter().any(|g| !g.instruments().rien()) => {
                objets::faute_sous_un_instrument(o).map_or(Ok(()), |f| Err(Refus::GroupeInstrument(f)))?;
            }
            None if doc.items.iter().any(|b| b.est_bus_infini() && b.lane == ligne) => return Err(Refus::LigneInfinie),
            _ => {}
        }
    }
    Ok(())
}

/// Le chemin permis : ce qui commence après zéro n'y passe pas.
fn voyage(debuts: impl Iterator<Item = f64>, dt: f64) -> f64 {
    debuts.filter(|d| *d >= -1e-9).map(|d| -d).fold(dt, f64::max)
}

/// Porte le contenu de la zone `dt` plus loin et `dl` lignes plus bas ; `copier` : l'original reste. Rien si elle est vide.
pub fn glisser(a: &mut Atelier, zone: &Zone, dt: f64, dl: i64, copier: bool) -> Result<Option<Glisse>, Refus> {
    let dt = if a.doc.time_locked { 0.0 } else { dt };
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    let pose = if copier { copier_ailleurs(a, &portee, zone, dt, dl)? } else { porter_ailleurs(a, &portee, zone, dt, dl)? };
    Ok(pose.map(|(objets, notes, dt, dl)| {
        let lignes = zone.lignes.iter().map(|l| l + dl).collect();
        Glisse { objets, notes, zone: Zone { debut: zone.debut + dt, fin: zone.fin + dt, lignes, regle: false } }
    }))
}

type Porte = Option<(Vec<Id>, Vec<Id>, f64, i64)>;

fn copier_ailleurs(a: &mut Atelier, portee: &Portee, zone: &Zone, dt: f64, dl: i64) -> Result<Porte, Refus> {
    let temps = zone.temps();
    let (modeles, groupes) = morceaux(a, portee, &temps, &[]);
    let mut notes = portee.notes(&a.doc, &temps, &groupes);
    let affichees: HashMap<Id, i64> = lignes(&a.doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
    let ligne = |m: &Morceau| affichees.get(&m.objet.id).copied().unwrap_or(0);
    let Some(haut) = modeles.iter().map(ligne).chain(notes.iter().map(|m| m.affichee)).min() else { return Ok(None) };
    let dl = dl.max(-haut);
    let places: Vec<_> = modeles.iter().map(|m| a_la_ligne(&a.doc, ligne(m) + dl, &HashSet::new())).collect();
    acceptent(&a.doc, modeles.iter().map(|m| &m.objet).zip(places.iter().copied()))?;
    let debuts = modeles.iter().map(|m| m.objet.start_time).chain(notes.iter().map(|m| m.note.start_time.max(temps.start)));
    let dt = voyage(debuts, dt);
    notes.iter_mut().for_each(|m| suivre_la_ligne(&a.doc, m, dl));
    let notes = parts_des_notes(a, notes, &temps, dt);
    let mut arrivants = self::copier(a, modeles, dt);
    for (n, (parent, lane)) in arrivants.iter_mut().zip(places) {
        (n.parent, n.objet.lane) = (parent, lane);
    }
    let objets = poser(a, arrivants);
    let notes = notes::poser(&mut a.doc, notes, a.ids);
    Ok(Some((objets, notes, dt, dl)))
}

fn suivre_la_ligne(doc: &Document, m: &mut Montre, dl: i64) {
    if dl != 0 {
        (m.parent, m.note.lane) = a_la_ligne(doc, m.affichee + dl, &HashSet::new());
    }
}

fn porter_ailleurs(a: &mut Atelier, portee: &Portee, zone: &Zone, dt: f64, dl: i64) -> Result<Porte, Refus> {
    let temps = zone.temps();
    let personne = HashSet::new();
    for t in [temps.start, temps.end] {
        for (parent, id) in portee.notes(&a.doc, &temps, &personne).into_iter().filter_map(|m| Some((m.parent, m.note.id?))) {
            notes::dans_la_liste(&mut a.doc, parent, |l| notes::couper(l, id, t, a.ids));
        }
    }
    let mut coupes = HashSet::new();
    for t in [temps.start, temps.end] {
        // Un aux ne se coupe pas avec son groupe : le tour suivant le trouve encore à cheval.
        loop {
            let traverse = |o: &Objet| !o.est_bus_infini() && o.start_time < t - MIETTE && o.start_time + o.duration > t + MIETTE;
            let ids = sur_ces_lignes(&a.doc, &zone.lignes, |o| traverse(o) && !coupes.contains(&(o.id, t.to_bits())));
            if ids.is_empty() {
                break;
            }
            for id in sans_descendants(&a.doc, &ids) {
                coupes.insert((id, t.to_bits()));
                couper_un(a, id, t, false);
            }
        }
    }
    let dedans = |o: &Objet| {
        !o.est_bus_infini() && o.start_time >= temps.start - MIETTE && o.start_time + o.duration <= temps.end + MIETTE
    };
    let ids = sans_descendants(&a.doc, &sur_ces_lignes(&a.doc, &zone.lignes, dedans));
    let groupes = ids.iter().copied().filter(|id| a.doc.trouver(*id).is_some_and(|o| o.est_groupe())).collect();
    let mut notes = portee.notes(&a.doc, &temps, &groupes);
    notes.retain(|m| m.note.start_time >= temps.start);
    let affichees: HashMap<Id, i64> = lignes(&a.doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
    let pris: Vec<(Cadre, Objet)> =
        ids.iter().filter_map(|id| Some((tempo::cadre_de(&a.doc, *id), a.doc.trouver(*id)?.clone()))).collect();
    let ligne = |o: &Objet| affichees.get(&o.id).copied().unwrap_or(0);
    let hauts = pris.iter().map(|(_, o)| ligne(o)).chain(notes.iter().map(|m| m.affichee));
    let Some(haut) = hauts.min() else { return Ok(None) };
    let dl = dl.max(-haut);
    let sauf: HashSet<Id> = ids.iter().copied().collect();
    let places: Vec<_> = pris.iter().map(|(_, o)| a_la_ligne(&a.doc, ligne(o) + dl, &sauf)).collect();
    acceptent(&a.doc, pris.iter().map(|(_, o)| o).zip(places.iter().copied()))?;
    let dt = voyage(pris.iter().map(|(_, o)| o.start_time).chain(notes.iter().map(|m| m.note.start_time)), dt);
    let avant: Vec<(Option<Id>, Id)> = notes.iter().filter_map(|m| Some((m.parent, m.note.id?))).collect();
    notes.iter_mut().for_each(|m| suivre_la_ligne(&a.doc, m, dl));
    croises::en_suivant(a, &ids, |a| {
        for id in &ids {
            a.dans_sa_liste(*id, |liste, _| liste.garder(|o| o.id != *id));
        }
        for ((_, o), (parent, lane)) in pris.iter().zip(places) {
            objets::ranger(&mut a.doc, parent, Objet { lane, ..o.clone() });
            crate::place::porter(a, o.id, dt);
        }
        for (cadre, o) in &pris {
            crate::place::reposer(a, o.id, cadre, o.start_time);
        }
        ids.iter().for_each(|id| recouvre::regler(a, *id));
    });
    for (parent, id) in avant {
        notes::dans_la_liste(&mut a.doc, parent, |l| l.garder(|c| c.id != Some(id)));
    }
    let notes = notes.into_iter().map(|m| (m.parent, Commentaire { start_time: m.note.start_time + dt, ..m.note })).collect();
    let notes = notes::poser(&mut a.doc, notes, a.ids);
    Ok(Some((ids, notes, dt, dl)))
}
