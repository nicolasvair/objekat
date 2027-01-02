//! Réunir des objets qui se suivent en un seul (M-EDI-21 à 23).

use crate::bords::face_neuve;
use crate::copie::{Atelier, Paires, viser};
use crate::coupe::{couper_les_courbes, couper_les_marqueurs};
use crate::{Refus, midi, tempo};
use objekat_modele::courbes::{Cible, Commentaire, Courbe, Marqueur, Parametre, Point};
use objekat_modele::image::EffetImage;
use objekat_modele::json::{Liste, Table};
use objekat_modele::objet::{Accord, Envoi, Plugin};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet, anciens};
use std::collections::{BTreeMap, HashSet};
use std::ops::Range;
use std::sync::Arc;

/// Deux bords plus proches se touchent : moins d'un échantillon.
const PRES: f64 = 1e-5;
/// Deux endroits d'un fichier plus proches se suivent.
const PRES_SOURCE: f64 = 1e-6;
/// Le saut entre deux courbes réunies : deux points n'ont pas le même instant.
const SAUT: f64 = 0.001;

/// Ce qu'une réunion a fait.
#[derive(Debug, Default)]
pub struct Reunis {
    /// Les objets qui restent : le plus à gauche de chaque suite.
    pub restent: Vec<Id>,
    pub absorbes: Vec<Id>,
    /// Ce qui a disparu dans les groupes, collé à son voisin ou hors de la fenêtre.
    pub partis: Vec<Id>,
    pub colles: usize,
}

fn fin(o: &Objet) -> f64 {
    o.start_time + o.duration
}

// Ce qui peut être réuni

/// Les suites à réunir, chacune de gauche à droite. `zone` : seules comptent les jointures qu'elle couvre, et un objet seul n'empêche rien.
pub fn suites(doc: &Document, ids: &[Id], zone: Option<&Range<f64>>) -> Result<Vec<Vec<Id>>, Refus> {
    type Rangee<'d> = (Vec<&'d Objet>, Vec<&'d Objet>); // pris, et tous
    fn voir<'d>(liste: &'d [Arc<Objet>], pris: &HashSet<Id>, out: &mut Vec<Rangee<'d>>, parents: &mut usize) {
        let mut rangees: BTreeMap<i64, Rangee> = BTreeMap::new();
        for o in liste {
            let r = rangees.entry(o.lane).or_default();
            r.1.push(o);
            if pris.contains(&o.id) {
                r.0.push(o);
            }
            voir(o.enfants(), pris, out, parents);
        }
        let avant = out.len();
        out.extend(rangees.into_values().filter(|r| !r.0.is_empty()));
        *parents += usize::from(out.len() > avant);
    }
    let (mut rangees, mut parents) = (vec![], 0);
    voir(&doc.items, &ids.iter().copied().collect(), &mut rangees, &mut parents);
    if rangees.iter().map(|r| r.0.len()).sum::<usize>() < 2 {
        return Err(Refus::ReunirDeux);
    }
    if zone.is_none() {
        if rangees.iter().any(|r| r.0.iter().any(|o| a_part(o))) {
            return Err(Refus::ReunirImpossible);
        }
        if parents > 1 {
            return Err(Refus::ReunirParents);
        }
    }
    let (mut suites, mut seuls, mut pourquoi) = (vec![], false, None);
    for (mut pris, tous) in rangees {
        pris.sort_by(|a, b| a.start_time.total_cmp(&b.start_time));
        let mut suite = vec![pris[0]];
        let mut jointure = fin(pris[0]);
        let mut finies = vec![];
        for o in &pris[1..] {
            match ne_suit_pas(suite[suite.len() - 1], o, jointure, zone, &tous) {
                None => {
                    suite.push(o);
                    jointure = jointure.max(fin(o));
                }
                Some(r) => {
                    pourquoi.get_or_insert(r);
                    finies.push(std::mem::replace(&mut suite, vec![o]));
                    jointure = fin(o);
                }
            }
        }
        finies.push(suite);
        seuls |= finies.iter().any(|s| s.len() < 2);
        suites.extend(finies.into_iter().filter(|s| s.len() > 1));
    }
    if suites.is_empty() {
        return Err(pourquoi.unwrap_or(if parents > 1 { Refus::ReunirParents } else { Refus::ReunirPasASuivre }));
    }
    if zone.is_none() && seuls {
        return Err(pourquoi.unwrap_or(Refus::ReunirPasASuivre));
    }
    // Refuser maintenant plutôt qu'à mi-chemin.
    let bloque = |g: &Objet, t: f64| g.enfants().iter().any(|e| ne_se_rogne_pas(e, t));
    if suites.iter().any(|s| s.windows(2).any(|p| bloque(p[0], fin(p[0])) || bloque(p[1], p[1].start_time))) {
        return Err(Refus::ReunirImpossible);
    }
    suites.sort_by(|a, b| a[0].lane.cmp(&b[0].lane).then(a[0].start_time.total_cmp(&b[0].start_time)));
    Ok(suites.into_iter().map(|s| s.into_iter().map(|o| o.id).collect()).collect())
}

/// Ce que rien ne réunit (M-EDI-23).
fn a_part(o: &Objet) -> bool {
    o.est_bus_infini()
        || o.ara_source.is_some()
        || if o.est_groupe() { o.definition_id.is_some() || o.est_hublot() } else { o.loop_enabled }
}

/// Pourquoi `d` ne peut pas suivre `g`. `jointure` : où finit ce qui est déjà réuni.
fn ne_suit_pas(g: &Objet, d: &Objet, jointure: f64, zone: Option<&Range<f64>>, rangee: &[&Objet]) -> Option<Refus> {
    if a_part(g) || a_part(d) {
        return Some(Refus::ReunirImpossible);
    }
    if zone.is_some_and(|z| z.start >= jointure.min(d.start_time) || jointure.max(d.start_time) >= z.end) {
        return Some(Refus::ReunirPasASuivre);
    }
    match (&g.kind, &d.kind) {
        (Genre::Groupe(_), Genre::Groupe(_)) if g.est_groupe_midi() != d.est_groupe_midi() => return Some(Refus::ReunirGenres),
        (Genre::Groupe(_), Genre::Groupe(_)) | (Genre::Aux(_), Genre::Aux(_)) | (Genre::Midi(_), Genre::Midi(_)) => {}
        (Genre::Clip(_), Genre::Clip(_)) if g.est_image() == d.est_image() => {
            if d_une_traite(g, d).is_none() {
                return Some(Refus::ReunirSons);
            }
        }
        _ => return Some(Refus::ReunirGenres),
    }
    if d.start_time < jointure - PRES && !g.est_midi() {
        return Some(Refus::ReunirPasASuivre);
    }
    let entre = |o: &&&Objet| {
        o.id != g.id && o.id != d.id && !o.est_bus_infini() && o.start_time < d.start_time - PRES && fin(o) > jointure + PRES
    };
    rangee.iter().find(entre).map(|_| Refus::ReunirObstacle)
}

/// Il passe sur la jointure et ne peut pas y être rogné.
fn ne_se_rogne_pas(o: &Objet, t: f64) -> bool {
    if o.est_bus_infini() || o.start_time >= t - PRES || fin(o) <= t + PRES {
        return false;
    }
    !rognable(o) || o.enfants().iter().any(|e| ne_se_rogne_pas(e, t))
}

fn rognable(o: &Objet) -> bool {
    match &o.kind {
        Genre::Groupe(_) => !o.est_hublot() && o.definition_id.is_none(),
        Genre::Aux(_) => true,
        Genre::Inconnu(_) => false,
        _ => !o.loop_enabled && o.ara_source.is_none(),
    }
}

/// Où commence, dans le fichier, le clip que feraient `g` puis `d` ; rien si ce n'est pas la même matière, lue d'une traite.
fn d_une_traite(g: &Objet, d: &Objet) -> Option<f64> {
    let (a, b) = (g.clip()?, d.clip()?);
    let pareils = a.file_path == b.file_path
        && a.is_reversed == b.is_reversed
        && (a.speed_ratio - b.speed_ratio).abs() < 1e-9
        && (a.file_duration - b.file_duration).abs() < 1e-6
        && g.lane == d.lane
        && g.definition_id == d.definition_id
        && !g.a_des_points(Parametre::Vitesse)
        && !d.a_des_points(Parametre::Vitesse)
        && (fin(g) - d.start_time).abs() <= PRES;
    // À l'envers, c'est le droit qui lit le début du fichier.
    let (premier, suivant, duree) = if a.is_reversed { (b, a, d.duration) } else { (a, b, g.duration) };
    let suite = (suivant.source_offset - (premier.source_offset + duree * a.speed_ratio)).abs() <= PRES_SOURCE;
    (pareils && suite).then_some(premier.source_offset)
}

// Réunir

/// Réunit chaque suite en un objet : celui de gauche, avec ses réglages (M-EDI-22).
pub fn reunir(a: &mut Atelier, suites: &[Vec<Id>]) -> Result<Reunis, Refus> {
    let mut out = Reunis::default();
    let mut vers = Paires::new();
    let mut refus = None;
    for suite in suites {
        let objets: Vec<Objet> = suite.iter().filter_map(|id| a.doc.trouver(*id).cloned()).collect();
        let [premier, suivants @ ..] = objets.as_slice() else { continue };
        let cadre = tempo::cadre_de(&a.doc, premier.id);
        let mut r = Reunion { a: &mut *a, vers: Paires::new(), partis: vec![], colles: 0 };
        let fait = suivants.iter().try_fold(premier.clone(), |g, d| r.deux(&g, d, &cadre));
        let Reunion { vers: ici, partis, colles, .. } = r;
        let reuni = match fait {
            Ok(o) => o,
            Err(pourquoi) => {
                refus.get_or_insert(pourquoi);
                continue;
            }
        };
        out.restent.push(reuni.id);
        out.absorbes.extend(&suite[1..]);
        out.partis.extend(partis);
        out.colles += colles;
        vers.extend(ici);
        let pris: HashSet<Id> = suite.iter().copied().collect();
        a.dans_sa_liste(suite[0], |liste, _| {
            liste.garder(|o| !pris.contains(&o.id));
            liste.push(Arc::new(reuni));
        });
    }
    if out.restent.is_empty() {
        return Err(refus.unwrap_or(Refus::ReunirPasASuivre));
    }
    // Ce qui visait un objet absorbé vise celui qui reste.
    for o in a.doc.items.iter_mut() {
        Objet::changer(o, &|o| vise(o, &vers), &mut |o| viser_le_reste(o, &vers));
    }
    a.nettoyer_les_envois();
    Ok(out)
}

fn vise(o: &Objet, vers: &Paires) -> bool {
    let cle = |chaine: &[Plugin]| {
        let mut la = false;
        Plugin::parcourir(chaine, &mut |p| la |= p.sidechain.as_ref().is_some_and(|c| vers.contains_key(&c.source_id)));
        la
    };
    let cible = |c: &Cible| c.aux_id.is_some_and(|a| vers.contains_key(&a));
    o.sends.iter().any(|s| vers.contains_key(&s.aux_id) || cle(&s.plugins))
        || cle(&o.plugins)
        || cle(o.instruments())
        || o.automation.iter().any(|c| cible(&c.param))
        || o.automation_touch.iter().any(cible)
}

/// Qui envoyait aux deux moitiés d'un aux garde un seul envoi.
fn viser_le_reste(o: &mut Objet, vers: &Paires) {
    let mut pris: HashSet<Id> = o.sends.iter().map(|s| s.aux_id).filter(|a| !vers.contains_key(a)).collect();
    let de_trop: Vec<Id> = o.sends.iter().map(|s| s.aux_id).filter(|a| vers.get(a).is_some_and(|n| !pris.insert(*n))).collect();
    anciens::retirer_les_envois(o, &|a| de_trop.contains(&a));
    viser(o, vers);
}

struct Reunion<'x, 'a> {
    a: &'x mut Atelier<'a>,
    /// Objet de droite → celui de gauche dont il fait maintenant partie.
    vers: Paires,
    partis: Vec<Id>,
    colles: usize,
}

impl Reunion<'_, '_> {
    /// `cadre` : ce que suivent les deux objets.
    fn deux(&mut self, g: &Objet, d: &Objet, cadre: &Cadre) -> Result<Objet, Refus> {
        let r = match (&g.kind, &d.kind) {
            (Genre::Groupe(_), Genre::Groupe(_)) => return self.groupes(g, d, cadre),
            (Genre::Midi(_), Genre::Midi(_)) => self.midi(g, d, self.courbes(g, d), cadre)?,
            (Genre::Aux(_), Genre::Aux(_)) => etendre(g, d, self.courbes(g, d)),
            _ => {
                let debut = d_une_traite(g, d).ok_or(Refus::ReunirSons)?;
                lire_depuis(etendre(g, d, self.courbes(g, d)), debut)
            }
        };
        self.vers.insert(d.id, g.id);
        Ok(r)
    }

    fn groupes(&mut self, g: &Objet, d: &Objet, cadre: &Cadre) -> Result<Objet, Refus> {
        let (bout, jointure) = (fin(g), d.start_time);
        let bord_a_bord = (jointure - bout).abs() <= PRES;
        let (ici, la) = (g.own_tempo.as_deref().unwrap_or(cadre), d.own_tempo.as_deref().unwrap_or(cadre));
        // Le contenu de chacun, rogné à la jointure et là seulement.
        let (mut gauche, mut droite) = (vec![], vec![]);
        let t = if bord_a_bord { jointure } else { bout };
        for e in g.enfants() {
            gauche.extend(self.rogner(e, t, true, ici)?);
        }
        for e in d.enfants() {
            // La carte de gauche vaut pour tout : rien ne bouge, les notes sont recomptées (M-TMP-16).
            if let Some(e) = self.rogner(e, jointure, false, la)? {
                let seq = &self.a.doc.midi_sequences;
                droite.push(if ici == la { e } else { Arc::new(tempo::recompter(&e, la, ici, 0.0, seq, self.a.ids)) });
            }
        }
        // Les aux d'abord : ce qui suit compare des envois.
        let mut reste: Vec<Option<Arc<Objet>>> = droite.into_iter().map(Some).collect();
        for passe in 0..3 {
            for o in reste.iter_mut() {
                let Some(e) = o else { continue };
                let quand = if e.est_aux() {
                    0
                } else if e.est_groupe() {
                    1
                } else {
                    2
                };
                if quand != passe || !self.coller(&mut gauche, e, jointure, bord_a_bord, ici) {
                    continue;
                }
                self.partis.push(e.id);
                self.colles += 1;
                *o = None;
            }
        }
        gauche.extend(reste.into_iter().flatten());
        let mut r = etendre(g, d, self.courbes(g, d));
        r.comments = commentaires(&g.comments, &d.comments, jointure);
        let ouvert = [g, d].iter().any(|g| matches!(&g.kind, Genre::Groupe(k) if k.is_expanded));
        if let Genre::Groupe(k) = &mut r.kind {
            (*k.children, k.is_expanded) = (gauche, ouvert);
        }
        Ok(r)
    }

    /// Colle `d` à l'objet de gauche dont il est la suite, si rien ne doit s'entendre.
    fn coller(&mut self, gauche: &mut [Arc<Objet>], d: &Objet, jointure: f64, bord_a_bord: bool, cadre: &Cadre) -> bool {
        if d.est_bus_infini() {
            // Un aux infini n'a pas de bord : son jumeau est le même bus.
            let jumeau = |g: &&Arc<Objet>| g.est_aux() && g.est_bus_infini() && g.lane == d.lane && self.meme_mix(g, d);
            let Some(id) = gauche.iter().find(jumeau).filter(|_| d.est_aux()).map(|g| g.id) else { return false };
            self.vers.insert(d.id, id);
            return true;
        }
        if !bord_a_bord || (d.start_time - jointure).abs() > PRES {
            return false;
        }
        for g in gauche.iter_mut().filter(|g| g.lane == d.lane && !g.est_bus_infini() && (fin(g) - jointure).abs() <= PRES) {
            if !self.meme_mix(g, d) {
                continue;
            }
            let colle = match (&g.kind, &d.kind) {
                (Genre::Clip(_), Genre::Clip(_)) => {
                    d_une_traite(g, d).and_then(|debut| Some(lire_depuis(etendre(g, d, self.memes_courbes(g, d)?), debut)))
                }
                (Genre::Midi(_), Genre::Midi(_)) if g.mpe == d.mpe && g.tuning_role == d.tuning_role => {
                    self.memes_courbes(g, d).and_then(|c| self.midi(g, d, c, cadre).ok())
                }
                (Genre::Aux(_), Genre::Aux(_)) => self.memes_courbes(g, d).map(|c| etendre(g, d, c)),
                (Genre::Groupe(_), Genre::Groupe(_))
                    if g.label == d.label && g.definition_id.is_none() && !g.est_hublot() && !d.est_hublot() =>
                {
                    let avant = (self.vers.clone(), self.partis.len(), self.colles);
                    let fait = self.groupes(g, d, cadre).ok();
                    if fait.is_none() {
                        self.partis.truncate(avant.1);
                        (self.vers, self.colles) = (avant.0, avant.2);
                    }
                    fait
                }
                _ => None,
            };
            if let Some(o) = colle {
                self.vers.insert(d.id, g.id);
                *g = Arc::new(o);
                return true;
            }
        }
        false
    }

    /// Ce qui reste de l'objet d'un côté de `t` : le même, plus court. Rien s'il est tout entier de l'autre.
    fn rogner(&mut self, o: &Arc<Objet>, t: f64, a_gauche: bool, cadre: &Cadre) -> Result<Option<Arc<Objet>>, Refus> {
        let depasse = if a_gauche { fin(o) > t + PRES } else { o.start_time < t - PRES };
        if o.est_bus_infini() || !depasse {
            return Ok(Some(o.clone()));
        }
        if if a_gauche { o.start_time >= t - PRES } else { fin(o) <= t + PRES } {
            self.partis.push(o.id);
            return Ok(None);
        }
        if !rognable(o) {
            return Err(Refus::ReunirImpossible);
        }
        let s = t - o.start_time;
        let (ag, ad) = couper_les_courbes(&o.automation, s);
        let (mg, md) = couper_les_marqueurs(&o.markers, s, self.a);
        let mut n = (**o).clone();
        if a_gauche {
            (n.automation, n.markers, n.duration) = (ag, mg, s);
            n.fade_in = n.fade_in.min(s);
            face_neuve(&mut n.fade_out, &mut n.fade_out_curve);
        } else {
            (n.automation, n.markers, n.start_time, n.duration) = (ad, md, t, o.duration - s);
            n.fade_out = n.fade_out.min(n.duration);
            face_neuve(&mut n.fade_in, &mut n.fade_in_curve);
        }
        n.comments.garder(|c| (c.start_time < t) == a_gauche);
        let (de, jusqu) = if a_gauche { (0.0, Some(s)) } else { (s, None) };
        if let Some(l) = o.lecture() {
            n.prendre_la_matiere(&l, de);
        }
        if o.est_midi() {
            midi::morceau(&mut n, o.start_time, de, jusqu, cadre, &self.a.doc.midi_sequences, self.a.ids);
        }
        Ok(Some(Arc::new(n)))
    }

    fn midi(&mut self, g: &Objet, d: &Objet, courbes: Liste<Courbe>, cadre: &Cadre) -> Result<Objet, Refus> {
        // Deux rôles dans un clip : la référence le reste, sinon il n'en a plus.
        let role = if g.tuning_role == d.tuning_role {
            g.tuning_role
        } else {
            [g.tuning_role, d.tuning_role].into_iter().flatten().find(|r| *r == Accord::Reference)
        };
        let (mut g, mut d) = (g.clone(), d.clone());
        for o in [&mut g, &mut d] {
            if o.tuning_role != role && o.tuning_role.is_some() {
                if o.mpe && a_une_reference(&self.a.doc) {
                    return Err(Refus::ReunirAccord);
                }
                midi::quitter_la_sequence(o, &self.a.doc.midi_sequences, self.a.ids);
                if let Genre::Midi(m) = &mut o.kind {
                    m.notes.iter_mut().for_each(|n| n.tuning_detached = false);
                }
            }
        }
        let mut r = etendre(&g, &d, courbes);
        r.tuning_role = role;
        midi::mettre_bout_a_bout(&mut r, g, d, cadre, &self.a.doc.midi_sequences, self.a.ids);
        Ok(r)
    }

    /// Les courbes de deux morceaux collés sans rien en entendre : les deux pilotent les mêmes choses, ou rien.
    fn memes_courbes(&self, g: &Objet, d: &Objet) -> Option<Liste<Courbe>> {
        let plugins: Paires = feuilles(d).zip(feuilles(g)).map(|(d, g)| (d.id, g.id)).collect();
        let mut droite = vec![];
        for c in d.automation.iter().filter(|c| !c.points.is_empty()) {
            droite.push((transposer(&c.param, &plugins, &self.vers)?, c));
        }
        let mut r = g.automation.clone();
        r.garder(|c| !c.points.is_empty());
        if r.len() != droite.len() {
            return None;
        }
        for c in r.iter_mut() {
            let (_, suite) = droite.iter().find(|(p, _)| *p == c.param)?;
            *c.points = enchainer(c, suite, g.duration, d.start_time - g.start_time);
        }
        Some(r)
    }

    /// Les courbes de `g` puis `d`. Celle que `g` a seul tient sa dernière valeur ; celle que `d` a seul part du réglage de `g`. Une courbe
    /// dont la cible n'est pas sur `g` s'en va.
    fn courbes(&self, g: &Objet, d: &Objet) -> Liste<Courbe> {
        let plugins = memes_plugins(d, g);
        let ecart = d.start_time - g.start_time;
        let mut droite: Vec<(Cible, &Courbe)> = vec![];
        for c in d.automation.iter().filter(|c| !c.points.is_empty()) {
            let Some(cible) = transposer(&c.param, &plugins, &self.vers) else { continue };
            let la = match cible.parametre() {
                Parametre::Envoi(aux) => g.sends.iter().any(|s| *self.vers.get(&s.aux_id).unwrap_or(&s.aux_id) == aux),
                Parametre::EffetImage(..) => g.resout(&cible),
                _ => true,
            };
            if la && !droite.iter().any(|(p, _)| *p == cible) {
                droite.push((cible, c));
            }
        }
        let mut r = g.automation.clone();
        for c in r.iter_mut().filter(|c| !c.points.is_empty()) {
            if let Some(i) = droite.iter().position(|(p, _)| *p == c.param) {
                *c.points = enchainer(c, droite.remove(i).1, g.duration, ecart);
            } else if c.points.iter().any(|p| p.t > g.duration) {
                *c = c.couper(g.duration).0;
            }
        }
        for (param, c) in droite {
            let depart = c.couper(0.0).1.points.first().map_or(0.0, |p| p.v);
            let v = reglage(g, &param).unwrap_or(depart);
            let mut neuve = Courbe { param, points: vec![point(0.0, v)].into(), reste: c.reste.clone() };
            *neuve.points = enchainer(&neuve, c, g.duration, ecart);
            match r.iter().position(|c| c.param == neuve.param) {
                Some(i) => r[i].points = neuve.points,
                None => r.push(neuve),
            }
        }
        r
    }

    // Ce qui sonne pareil

    /// Les deux sonneraient l'un à côté de l'autre comme réunis.
    fn meme_mix(&self, a: &Objet, b: &Objet) -> bool {
        a.volume == b.volume
            && a.pan == b.pan
            && a.is_muted == b.is_muted
            && a.stem_id == b.stem_id
            && a.channel_mode == b.channel_mode
            && a.definition_id == b.definition_id
            && a.base_bpm == b.base_bpm
            && a.is_infinite == b.is_infinite
            && !a.loop_enabled
            && !b.loop_enabled
            && a.ara_source.is_none()
            && b.ara_source.is_none()
            && self.memes_chaines(&a.plugins, &b.plugins, false)
            && self.memes_chaines(a.instruments(), b.instruments(), false)
            && memes(&a.sends, &b.sends, |a, b| self.meme_envoi(a, b))
    }

    fn meme_envoi(&self, a: &Envoi, b: &Envoi) -> bool {
        a.aux_id == self.visee(b.aux_id)
            && a.level_db == b.level_db
            && a.enabled == b.enabled
            && a.tap == b.tap
            && a.follows_mix == b.follows_mix
            && self.memes_chaines(&a.plugins, &b.plugins, false)
    }

    fn visee(&self, id: Id) -> Id {
        *self.vers.get(&id).unwrap_or(&id)
    }

    /// `sans_etat` : dans un bac attaché, l'état est celui du FX link.
    fn memes_chaines(&self, a: &Liste<Plugin>, b: &Liste<Plugin>, sans_etat: bool) -> bool {
        memes(a, b, |a, b| self.meme_plugin(a, b, sans_etat))
    }

    fn meme_plugin(&self, a: &Plugin, b: &Plugin, sans_etat: bool) -> bool {
        if let (Some(a), Some(b)) = (&a.send_marker, &b.send_marker) {
            return a.aux_id == self.visee(b.aux_id);
        }
        if let (Some(x), Some(y)) = (&a.channel_pick, &b.channel_pick) {
            return x.mode == y.mode && a.link_group_id == b.link_group_id;
        }
        if let (Some(x), Some(y)) = (&a.fx_block, &b.fx_block) {
            return x.link_id == y.link_id
                && x.is_detached == y.is_detached
                && x.local == y.local
                && a.is_enabled == b.is_enabled
                && self.memes_chaines(&x.plugins, &y.plugins, !x.is_detached);
        }
        if let (Some(x), Some(y)) = (&a.rack, &b.rack) {
            return x.wet_db == y.wet_db
                && x.voice_mutes == y.voice_mutes
                && x.instrument_slots == y.instrument_slots
                && x.voices.len() == y.voices.len()
                && x.voices.iter().zip(&y.voices).all(|(a, b)| self.memes_chaines(a, b, sans_etat));
        }
        let cle = |p: &Plugin| p.sidechain.as_ref().map(|c| c.source_id);
        let trims = |p: &Plugin| (p.input_trim_db, p.output_trim_db, p.compensation_db);
        !a.est_contenant()
            && !b.est_contenant()
            && a.identifier == b.identifier
            && a.format_name == b.format_name
            && a.name == b.name
            && a.manufacturer == b.manufacturer
            && a.is_enabled == b.is_enabled
            && a.link_group_id == b.link_group_id
            && a.detached_link_group_id == b.detached_link_group_id
            && a.mono_fold == b.mono_fold
            && trims(a) == trims(b)
            && cle(a) == cle(b).map(|id| self.visee(id))
            && (sans_etat || a.state_xml == b.state_xml || etat(a) == etat(b))
    }
}

/// Une entrée illisible n'est l'égale de rien : on ne sait pas ce qu'elle fait.
fn memes<T>(a: &Liste<T>, b: &Liste<T>, pareils: impl Fn(&T, &T) -> bool) -> bool {
    a.len() == b.len() && a.bruts().chain(b.bruts()).next().is_none() && a.iter().zip(b.iter()).all(|(a, b)| pareils(a, b))
}

/// L'état d'un plugin sans les identifiants que le moteur y écrit.
fn etat(p: &Plugin) -> Option<String> {
    let texte: String = p.state_xml.as_ref()?.lire()?;
    let mut out = String::with_capacity(texte.len());
    let mut reste = texte.as_str();
    while let Some(i) = reste.find("id=\"") {
        let (avant, apres) = (&reste[..i], &reste[i + 4..]);
        let fin = apres.find('"').filter(|_| avant.ends_with(|c: char| c.is_ascii_whitespace()));
        out.push_str(if fin.is_some() { &avant[..avant.len() - 1] } else { &reste[..i + 4] });
        reste = fin.map_or(apres, |f| &apres[f + 1..]);
    }
    out.push_str(reste);
    Some(out).filter(|e| !e.is_empty())
}

fn a_une_reference(doc: &Document) -> bool {
    let mut la = false;
    doc.parcourir(&mut |o| la |= o.tuning_role == Some(Accord::Reference));
    la
}

// Bout à bout

/// `g` étendu sur `d` : la fenêtre est leur union, aucun fondu à la jointure.
fn etendre(g: &Objet, d: &Objet, courbes: Liste<Courbe>) -> Objet {
    let mut r = Objet { automation: courbes, ..g.clone() };
    let ecart = d.start_time - g.start_time;
    // Des notes peuvent se recouvrir : celui qui finit le dernier donne la fin et son fondu.
    if ecart + d.duration >= g.duration {
        r.duration = ecart + d.duration;
        (r.fade_out, r.fade_out_curve) = (d.fade_out, d.fade_out_curve.clone());
    }
    r.fade_in = r.fade_in.min(r.duration);
    r.fade_out = r.fade_out.min(r.duration);
    // Un marqueur caché derrière le bord qui s'en va ne reparaît pas.
    r.markers.garder(|m| m.time <= g.duration + 1e-6);
    let mut suite = d.markers.clone();
    suite.garder(|m| m.time + m.duration >= -1e-6);
    marqueurs(&mut r.markers, suite, ecart);
    r
}

fn lire_depuis(mut o: Objet, debut: f64) -> Objet {
    if let Genre::Clip(c) = &mut o.kind {
        c.source_offset = debut;
    }
    o
}

/// Une région coupée en deux se referme.
fn marqueurs(gauche: &mut Liste<Marqueur>, mut droite: Liste<Marqueur>, ecart: f64) {
    droite.iter_mut().for_each(|m| m.time += ecart);
    for g in gauche.iter_mut().filter(|m| m.est_region() && (m.time + m.duration - ecart).abs() <= 1e-6) {
        let suite =
            |d: &Marqueur| d.est_region() && (d.time - ecart).abs() <= 1e-6 && d.name == g.name && d.color_index == g.color_index;
        if let Some(i) = droite.iter().position(suite) {
            g.duration += droite.remove(i).duration;
        }
    }
    gauche.extend(droite.iter().cloned());
}

/// Le commentaire que les deux moitiés ont au même endroit n'en est qu'un, dans la version de celle qui le montre.
pub fn commentaires(gauche: &Liste<Commentaire>, droite: &Liste<Commentaire>, jointure: f64) -> Liste<Commentaire> {
    let mut reste: Vec<Commentaire> = droite.iter().cloned().collect();
    let mut r = gauche.clone();
    for c in r.iter_mut() {
        let jumeau = |d: &Commentaire| {
            d.lane == c.lane && (d.start_time - c.start_time).abs() < 1e-6 && (d.duration - c.duration).abs() < 1e-6
        };
        let Some(d) = reste.iter().position(jumeau).map(|i| reste.remove(i)) else { continue };
        if c.start_time >= jointure {
            *c = Commentaire { id: c.id, ..d };
        }
    }
    r.extend(reste);
    r
}

fn point(t: f64, v: f32) -> Point {
    Point { t, v, c: 0.0, reste: Default::default() }
}

/// Une courbe de `g` (`longueur` de long) puis de `d`, posée `ecart` plus loin, chacune comme on l'entendait. Si elles ne se rejoignent pas,
/// la gauche tient sa dernière valeur.
pub fn enchainer(g: &Courbe, d: &Courbe, longueur: f64, ecart: f64) -> Vec<Point> {
    let bout = longueur.min(ecart);
    let (tete, apres) = g.couper(bout);
    let mut suite = d.couper(0.0).1;
    suite.decaler(-ecart);
    let Some(vd) = suite.points.first().map(|p| p.v) else { return tete.points.to_vec() };
    let vg = apres.points.first().map_or(vd, |p| p.v);
    let mut r: Vec<Point> = tete.points.iter().filter(|p| p.t < ecart - 1e-9).cloned().collect();
    if ecart - longueur > PRES || (vg - vd).abs() > 1e-4 {
        r.retain(|p| p.t < ecart - SAUT);
        r.push(point(ecart - SAUT, vg));
    }
    r.extend(suite.points.iter().cloned());
    r
}

/// La même cible sur l'objet de gauche ; rien si son plugin n'y est pas.
fn transposer(c: &Cible, plugins: &Paires, vers: &Paires) -> Option<Cible> {
    let mut r = c.clone();
    match c.parametre() {
        Parametre::Plugin(id, _) => r.plugin_key = Some(*plugins.get(&id)?),
        Parametre::Envoi(aux) => r.aux_id = Some(*vers.get(&aux).unwrap_or(&aux)),
        _ => {}
    }
    Some(r)
}

fn feuilles_de(chaine: &[Plugin]) -> Vec<&Plugin> {
    let mut out = vec![];
    Plugin::parcourir(chaine, &mut |p| out.extend((!p.est_contenant()).then_some(p)));
    out
}

fn racines(o: &Objet) -> [Vec<&Plugin>; 3] {
    let envois = o.sends.iter().flat_map(|s| feuilles_de(&s.plugins)).collect();
    [feuilles_de(&o.plugins), feuilles_de(o.instruments()), envois]
}

fn feuilles(o: &Objet) -> impl Iterator<Item = &Plugin> {
    racines(o).into_iter().flatten()
}

/// Les plugins de `de` → ceux de `vers`, quand les chaînes diffèrent : le premier de même identité, pris une fois.
fn memes_plugins(de: &Objet, vers: &Objet) -> Paires {
    let mut r = Paires::new();
    for (de, mut libres) in racines(de).into_iter().zip(racines(vers)) {
        for p in de {
            if let Some(i) = libres.iter().position(|q| q.identifier == p.identifier && q.format_name == p.format_name) {
                r.insert(p.id, libres.remove(i).id);
            }
        }
    }
    r
}

/// Le réglage fixe d'un paramètre. Celui d'un plugin n'est pas dans le document.
fn reglage(o: &Objet, c: &Cible) -> Option<f32> {
    match c.parametre() {
        Parametre::Volume => Some(o.volume),
        Parametre::Pan => Some(o.pan),
        Parametre::Vitesse => o.clip().map(|c| (12.0 * c.speed_ratio.max(1e-9).log2()) as f32),
        Parametre::Envoi(aux) => o.sends.iter().find(|s| s.aux_id == aux).map(|s| s.level_db),
        Parametre::EffetImage(id, cle) => {
            let mut v = None;
            EffetImage::feuilles(&o.video_effects, &mut |e| {
                if e.id == Some(id) {
                    v = e.reste.get("values").and_then(|b| b.lire::<Table<f64>>()?.get(cle).copied());
                }
            });
            v.map(|v| v as f32)
        }
        _ => None,
    }
}
