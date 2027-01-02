//! Insérer, refermer et dupliquer du temps (M-EDI-16 à 20, I-EDI-09 et 10).

use crate::arbre::{chemin, decaler_le_contenu, modifier};
use crate::bords::{DUREE_MIN, serrer_les_fondus};
use crate::copie::{Atelier, Choix, Paires, viser_les_copies};
use crate::notes::{self, Montre};
use crate::recouvre::{self, MIETTE, creuser};
use crate::trous::*;
use crate::zone::{self, Morceau, Portee, Zone, contenu, copier, morceaux, parts_des_notes, poser};
use crate::{Refus, coupe, croises, place, tempo};
use objekat_modele::courbes::Commentaire;
use objekat_modele::montre::montre_ses_enfants;
use objekat_modele::{Document, Id, Objet, tempo::Cadre};
use std::collections::HashSet;
use std::ops::Range;
use std::sync::Arc;

/// Un passage plus court n'en est pas un.
const COURT: f64 = 0.001;

/// Un geste sur le temps, et les cartes de tempo qui en suivent déjà la matière : ce qui les suit ne se recale pas (M-TMP-12).
struct Geste<'g, 'a> {
    a: &'g mut Atelier<'a>,
    /// Aucun : la carte du projet.
    suivent: Vec<Option<Id>>,
}

/// Ce qu'une insertion a fait.
#[derive(Debug, Default)]
pub struct Bilan {
    pub coupes: usize,
    pub decales: usize,
    /// Groupes et aux restés entiers.
    pub reunis: Vec<Id>,
    change: bool,
}

/// Ce que l'insertion doit savoir de plus que le lieu et la longueur.
#[derive(Clone, Copy, Debug, Default)]
struct Options {
    /// Groupes et aux traversés restent entiers, et s'allongent.
    reunir: bool,
    /// On duplique la zone qui commence là et finit au point d'insertion.
    debut_de_zone: Option<f64>,
    /// Le conteneur s'allonge même si l'insertion est à sa fin.
    place_a_la_fin: bool,
}

// Ce que les lignes prises contiennent

/// Les objets que le geste coupe ou déplace, et les infinis, dont seules les courbes suivent.
fn unites<'d>(doc: &'d Document, portee: &Portee) -> (Vec<&'d Objet>, Vec<Id>) {
    fn dans<'d>(p: &Portee, liste: &'d [Arc<Objet>], parent: Option<Id>, out: &mut (Vec<&'d Objet>, Vec<Id>)) {
        for o in liste {
            let pris = p.a(parent, o);
            if pris && !o.est_bus_infini() {
                out.0.push(o);
                continue;
            }
            if pris {
                out.1.push(o.id);
            }
            if montre_ses_enfants(o) {
                dans(p, o.enfants(), Some(o.id), out);
            } else if pris {
                out.0.extend(o.enfants().iter().filter(|e| !e.est_bus_infini()).map(|e| &**e));
            }
        }
    }
    let mut out = (vec![], vec![]);
    dans(portee, portee.enfants(doc), portee.dans, &mut out);
    out
}

/// Le geste peut se faire à l'intérieur au lieu de le couper : ni boucle, ni consolidé, ni infini (I-EDI-10).
fn peut_rester_entier(o: &Objet) -> bool {
    !o.est_bus_infini() && (o.est_aux() || (o.est_groupe() && o.definition_id.is_none() && !o.est_hublot()))
}

/// Du temps ouvert à `t` s'ouvre dans cet objet ; d'une zone dupliquée, il peut aussi s'ouvrir à sa fin.
fn s_ouvre_dedans(o: &Objet, t: f64, debut_de_zone: Option<f64>) -> bool {
    let (debut, fin) = (o.start_time, o.start_time + o.duration);
    debut < t - MIETTE && (fin > t + MIETTE || debut_de_zone.is_some_and(|z| debut <= z + MIETTE && fin >= t - MIETTE))
}

fn filtrer(objets: Vec<&Objet>, ok: impl Fn(&Objet) -> bool) -> Vec<Id> {
    objets.into_iter().filter(|o| ok(o)).map(|o| o.id).collect()
}

/// Groupes et aux que l'insertion couperait : c'est à eux que la question Réunir se pose.
fn a_reunir_a(doc: &Document, portee: &Portee, t: f64, debut_de_zone: Option<f64>) -> Vec<Id> {
    filtrer(unites(doc, portee).0, |o| peut_rester_entier(o) && s_ouvre_dedans(o, t, debut_de_zone))
}

fn a_reunir_sur(doc: &Document, portee: &Portee, trou: &Range<f64>) -> Vec<Id> {
    let traverse = |o: &Objet| o.start_time < trou.start - MIETTE && o.start_time + o.duration > trou.end + MIETTE;
    filtrer(unites(doc, portee).0, |o| peut_rester_entier(o) && traverse(o))
}

/// Ceux que ce geste sur la zone couperait.
pub fn a_reunir(doc: &Document, zone: &Zone, quoi: Quoi) -> Vec<Id> {
    let portee = Portee::des_lignes(doc, &zone.lignes);
    match quoi {
        Quoi::Inserer => a_reunir_a(doc, &portee, zone.debut, None),
        Quoi::Refermer => a_reunir_sur(doc, &portee, &zone.temps()),
        Quoi::Dupliquer => a_reunir_a(doc, &portee, zone.fin, Some(zone.debut)),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Quoi {
    Inserer,
    Refermer,
    Dupliquer,
}

/// Refusé dans un groupe en boucle (M-EDI-20).
pub fn permis(doc: &Document, portee: &Portee) -> Result<(), Refus> {
    let boucle = portee.dans.and_then(|g| doc.trouver(g)).is_some_and(|g| g.est_hublot());
    if boucle { Err(Refus::TempsDansUneBoucle) } else { Ok(()) }
}

/// Change les commentaires de ces lignes. Ceux d'un infini fermé suivent sa ligne. `sauf_timeline` : ceux-là suivent déjà la règle.
fn changer_les_notes(doc: &mut Document, portee: &Portee, sauf_timeline: bool, f: impl Fn(&mut Commentaire) -> bool) -> bool {
    fn porteurs(p: &Portee, liste: &[Arc<Objet>], parent: Option<Id>, out: &mut Vec<(Id, bool)>) {
        for g in liste.iter().filter(|g| g.est_groupe()) {
            let pris = p.a(parent, g);
            if pris && !g.est_bus_infini() {
                continue;
            }
            out.push((g.id, pris && !montre_ses_enfants(g)));
            porteurs(p, g.enfants(), Some(g.id), out);
        }
    }
    let mut groupes = vec![];
    porteurs(portee, portee.enfants(doc), portee.dans, &mut groupes);
    let tete = (portee.dans, false);
    let mut change = false;
    for (qui, tous) in [tete].into_iter().chain(groupes.into_iter().map(|(g, t)| (Some(g), t))) {
        if qui.is_none() && sauf_timeline {
            continue;
        }
        let avant = match qui {
            None => &doc.comments,
            Some(g) => match doc.trouver(g) {
                Some(g) if !g.comments.rien() => &g.comments,
                _ => continue,
            },
        };
        let mut apres = avant.clone();
        apres.iter_mut().for_each(|c| {
            if (tous || portee.rangees.contains(&(qui, c.lane))) && !f(c) {
                c.duration = f64::NAN; // à ôter
            }
        });
        apres.garder(|c| !c.duration.is_nan());
        if apres != *avant {
            change = true;
            notes::dans_la_liste(doc, qui, |l| *l = apres);
        }
    }
    change
}

/// Les courbes et les marqueurs d'un infini : le seul temps qu'il ait à lui.
fn changer_un_infini(
    doc: &mut Document,
    id: Id,
    f: impl FnOnce(&mut Objet, f64, f64), // l'origine de ses courbes, celle de ses marqueurs
) -> bool {
    let Some(avant) = doc.trouver(id) else { return false };
    let mut o = avant.clone();
    f(&mut o, avant.origine_des_courbes(), avant.start_time);
    let change = o != *avant;
    if change {
        modifier(doc, id, |b| *b = o);
    }
    change
}

fn decaler_la_plage(p: &Range<f64>, origine: f64) -> Range<f64> {
    p.start - origine..p.end - origine
}

fn fermer_un_infini(doc: &mut Document, id: Id, trou: &Range<f64>) -> bool {
    changer_un_infini(doc, id, |o, courbes, marqueurs| {
        fermer_les_courbes(&mut o.automation, &decaler_la_plage(trou, courbes));
        fermer_les_marqueurs(&mut o.markers, &decaler_la_plage(trou, marqueurs));
    })
}

fn ouvrir_un_infini(doc: &mut Document, id: Id, t: f64, longueur: f64) -> bool {
    changer_un_infini(doc, id, |o, courbes, marqueurs| {
        ouvrir_les_courbes(&mut o.automation, t - courbes, longueur);
        ouvrir_les_marqueurs(&mut o.markers, t - marqueurs, longueur);
    })
}

/// La fenêtre d'un groupe ou d'un aux perd ce passage.
fn retrecir(doc: &mut Document, id: Id, trou: &Range<f64>) {
    let Some(o) = doc.trouver(id) else { return };
    if o.est_bus_infini() {
        fermer_un_infini(doc, id, trou);
        return;
    }
    let (s, e) = (o.start_time, o.start_time + o.duration);
    let (debut, duree) = (sans(s, trou), (sans(e, trou) - sans(s, trou)).max(DUREE_MIN));
    if (debut - s).abs() <= 1e-9 && (duree - o.duration).abs() <= 1e-9 {
        return;
    }
    modifier(doc, id, |o| {
        let dedans = decaler_la_plage(trou, s);
        fermer_les_courbes(&mut o.automation, &dedans);
        fermer_les_marqueurs(&mut o.markers, &dedans);
        for borne in [&mut o.loop_range_start, &mut o.loop_range_end].into_iter().flatten() {
            *borne = sans(s + *borne, trou) - debut;
        }
        (o.start_time, o.duration) = (debut, duree);
        serrer_les_fondus(o);
    });
}

/// La fenêtre d'un groupe ou d'un aux gagne du temps à `t`. `fin_comprise` : aussi si c'est juste à sa fin.
fn agrandir(doc: &mut Document, id: Id, t: f64, longueur: f64, fin_comprise: bool) {
    if doc.trouver(id).is_some_and(|o| o.est_bus_infini()) {
        ouvrir_un_infini(doc, id, t, longueur);
        return;
    }
    modifier(doc, id, |o| {
        let (s, e) = (o.start_time, o.start_time + o.duration);
        if s >= t {
            o.start_time += longueur;
            return;
        }
        let ici = t - s;
        ouvrir_les_courbes(&mut o.automation, ici, longueur);
        ouvrir_les_marqueurs(&mut o.markers, ici, longueur);
        o.loop_range_start.iter_mut().filter(|a| **a >= ici).for_each(|a| *a += longueur);
        o.loop_range_end.iter_mut().filter(|b| **b > ici).for_each(|b| *b += longueur);
        if e > t || (fin_comprise && e >= t - MIETTE) {
            o.duration += longueur;
        }
    });
}

/// La carte d'un groupe qui a la sienne reçoit du temps : celui de l'endroit, ou celui de la zone qu'on duplique (M-TMP-12).
fn ouvrir_son_tempo(doc: &mut Document, id: Id, t: f64, longueur: f64, debut_de_zone: Option<f64>) {
    let Some(c) = doc.trouver(id).and_then(|g| g.own_tempo.as_deref()) else { return };
    let mut neuf = c.clone();
    if t <= c.origin + 1e-9 {
        neuf.origin += longueur;
    } else {
        let q = c.noire(t);
        neuf.map = match debut_de_zone {
            Some(z) if z >= c.origin - 1e-9 => c.map.dupliquer(c.noire(z).max(0.0)..q),
            _ => c.map.inserer(longueur * c.map.bpm(q) / 60.0, q),
        };
    }
    modifier(doc, id, |g| g.own_tempo = Some(Arc::new(neuf)));
}

fn fermer_son_tempo(doc: &mut Document, id: Id, trou: &Range<f64>) {
    let Some(c) = doc.trouver(id).and_then(|g| g.own_tempo.as_deref()) else { return };
    let mut neuf = c.clone();
    if trou.end <= c.origin {
        neuf.origin -= trou.end - trou.start;
    } else {
        neuf.map = c.map.retirer(c.noire(trou.start).max(0.0)..c.noire(trou.end));
        neuf.origin = c.origin.min(trou.start);
    }
    modifier(doc, id, |g| g.own_tempo = Some(Arc::new(neuf)));
}

/// Le groupe dont l'objet suit la carte ; aucun, c'est celle du projet.
fn porteur(doc: &Document, id: Id) -> Option<Id> {
    chemin(doc, id).iter().rev().skip(1).find(|g| g.own_tempo.is_some()).map(|g| g.id)
}

/// Un tempo varie quelque part : ce qui se déplace peut avoir à se recaler.
fn tempo_varie(doc: &Document) -> bool {
    let mut varie = doc.carte().bpm_constant().is_none();
    doc.parcourir(&mut |o| varie |= o.own_tempo.as_deref().is_some_and(|c| c.map.bpm_constant().is_none()));
    varie
}

impl Geste<'_, '_> {
    /// Porte ces objets `delta` plus loin, leur contenu avec eux.
    fn decaler(&mut self, ids: &[Id], delta: f64) {
        if ids.is_empty() {
            return;
        }
        let avant: Vec<(Id, Cadre, f64)> = if tempo_varie(&self.a.doc) {
            let doc = &self.a.doc;
            let libres = ids.iter().filter(|id| !self.suivent.contains(&porteur(doc, **id)));
            libres.filter_map(|id| Some((*id, tempo::cadre_de(doc, *id), doc.trouver(*id)?.start_time))).collect()
        } else {
            vec![]
        };
        let recales: Vec<Id> = avant.iter().map(|a| a.0).collect();
        let paires = croises::autour(&self.a.doc, &recales);
        let pris: HashSet<Id> = ids.iter().copied().collect();
        for o in self.a.doc.items.iter_mut() {
            Objet::changer(o, &|o| pris.contains(&o.id), &mut |o| {
                o.start_time += delta;
                decaler_le_contenu(o, delta);
            });
        }
        for (id, cadre, debut) in avant {
            place::reposer(self.a, id, &cadre, debut);
        }
        paires.into_iter().for_each(|(g, d)| croises::refaire(&mut self.a.doc, g, d));
    }

    fn en_suivant<R>(&mut self, qui: Option<Id>, f: impl FnOnce(&mut Self) -> R) -> R {
        let carte = qui.filter(|g| self.a.doc.trouver(*g).is_some_and(|g| g.own_tempo.is_some()));
        self.suivent.extend(carte.map(Some));
        let r = f(self);
        if carte.is_some() {
            self.suivent.pop();
        }
        r
    }

    // Refermer

    /// Ôte ce passage de ces lignes et ramène la suite. Rend faux si rien ne change.
    fn refermer(&mut self, portee: &Portee, trou: &Range<f64>, reunir: bool, regle: bool) -> bool {
        let longueur = trou.end - trou.start;
        if longueur <= COURT || portee.rangees.is_empty() || permis(&self.a.doc, portee).is_err() {
            return false;
        }
        let couvert = portee.dans.filter(|_| portee.couvre(&self.a.doc));
        let reunis = if reunir { a_reunir_sur(&self.a.doc, portee, trou) } else { vec![] };
        let mut change = zone::vider_les_lignes(self.a, portee, trou, &reunis) | !reunis.is_empty();
        for id in unites(&self.a.doc, portee).1 {
            change |= self.refermer_un_infini(id, trou, &reunis);
        }
        reunis.iter().for_each(|id| self.refermer_dedans(*id, trou));
        change |= changer_les_notes(&mut self.a.doc, portee, regle, |c| fermer_un_commentaire(c, trou));
        let suite = filtrer(unites(&self.a.doc, portee).0, |o| o.start_time >= trou.end - MIETTE);
        if !change && suite.is_empty() {
            return false;
        }
        self.en_suivant(couvert, |g| g.decaler(&suite, -longueur));
        if let Some(g) = couvert {
            retrecir(&mut self.a.doc, g, trou);
            fermer_son_tempo(&mut self.a.doc, g, trou);
        }
        true
    }

    /// Un infini fermé : ses courbes, et son contenu, qui n'a pas de ligne à l'écran.
    fn refermer_un_infini(&mut self, id: Id, trou: &Range<f64>, reunis: &[Id]) -> bool {
        let change = fermer_un_infini(&mut self.a.doc, id, trou);
        let Some(g) = self.a.doc.trouver(id).filter(|g| g.est_groupe() && !montre_ses_enfants(g)) else { return change };
        let (de, jusqu) = (trou.start, trou.end);
        let touche = |o: &&Arc<Objet>| {
            !o.est_bus_infini()
                && !reunis.contains(&o.id)
                && o.start_time < jusqu - MIETTE
                && o.start_time + o.duration > de + MIETTE
        };
        let touches: Vec<_> = g.enfants().iter().filter(touche).cloned().collect();
        if touches.is_empty() {
            return change;
        }
        let traverse = |o: &&Arc<Objet>| {
            (o.est_groupe() || o.est_aux()) && o.start_time < de - MIETTE && o.start_time + o.duration > jusqu + MIETTE
        };
        let a_couper: Vec<Id> = touches.iter().filter(traverse).map(|o| o.id).collect();
        coupe::couper(self.a, &a_couper, de, None, false);
        creuser(self.a, id, de, jusqu);
        true
    }

    /// Le passage disparaît à l'intérieur : le groupe ou l'aux reste entier, et raccourcit.
    fn refermer_dedans(&mut self, id: Id, trou: &Range<f64>) {
        if self.a.doc.trouver(id).is_some_and(|o| o.est_aux()) {
            return retrecir(&mut self.a.doc, id, trou);
        }
        creuser(self.a, id, trou.start, trou.end);
        self.ramener_le_contenu(id, trou);
    }

    fn ramener_le_contenu(&mut self, id: Id, trou: &Range<f64>) {
        let Some(g) = self.a.doc.trouver(id) else { return };
        let enfants = g.enfants().to_vec();
        self.en_suivant(Some(id), |s| {
            let mut suite = vec![];
            for e in enfants {
                let traverse = e.start_time < trou.start + MIETTE && e.start_time + e.duration > trou.end - MIETTE;
                if e.est_bus_infini() {
                    fermer_un_infini(&mut s.a.doc, e.id, trou);
                } else if e.start_time >= trou.end - MIETTE {
                    suite.push(e.id);
                } else if e.est_groupe() && traverse {
                    s.ramener_le_contenu(e.id, trou);
                } else if e.est_aux() && traverse {
                    retrecir(&mut s.a.doc, e.id, trou);
                }
            }
            s.decaler(&suite, -(trou.end - trou.start));
        });
        notes::dans_la_liste(&mut self.a.doc, Some(id), |l| fermer_les_commentaires(l, trou));
        retrecir(&mut self.a.doc, id, trou);
        fermer_son_tempo(&mut self.a.doc, id, trou);
    }

    // Insérer

    fn inserer(&mut self, portee: &Portee, t: f64, longueur: f64, options: Options, regle: bool) -> Bilan {
        let mut bilan = Bilan::default();
        if longueur <= COURT || portee.rangees.is_empty() {
            return bilan;
        }
        let couvert = portee.dans.filter(|_| portee.couvre(&self.a.doc));
        let reunis = if options.reunir { a_reunir_a(&self.a.doc, portee, t, options.debut_de_zone) } else { vec![] };
        let mut a_couper =
            filtrer(unites(&self.a.doc, portee).0, |o| o.start_time < t - MIETTE && o.start_time + o.duration > t + MIETTE);
        a_couper.retain(|id| !reunis.contains(id));
        bilan.coupes = coupe::couper(self.a, &a_couper, t, None, false).morceaux.len() / 2;
        let (objets, infinis) = unites(&self.a.doc, portee);
        let suite = filtrer(objets, |o| o.start_time >= t - MIETTE);
        self.en_suivant(couvert, |g| g.decaler(&suite, longueur));
        bilan.decales = suite.len();
        bilan.change = bilan.coupes > 0 || bilan.decales > 0;
        bilan.change |= changer_les_notes(&mut self.a.doc, portee, regle, |c| {
            if c.start_time >= t {
                c.start_time += longueur;
            }
            true
        });
        for id in reunis {
            self.inserer_dedans(id, t, longueur, options.debut_de_zone, &mut bilan.reunis);
        }
        bilan.change |= !bilan.reunis.is_empty();
        for id in infinis {
            bilan.change |= ouvrir_un_infini(&mut self.a.doc, id, t, longueur);
        }
        if let Some(g) = couvert {
            let a_sa_fin = (options.debut_de_zone.is_some() || options.place_a_la_fin)
                && self.a.doc.trouver(g).is_some_and(|g| !g.est_bus_infini() && (g.start_time + g.duration - t).abs() <= MIETTE);
            bilan.change |= a_sa_fin;
            if bilan.change {
                agrandir(&mut self.a.doc, g, t, longueur, a_sa_fin);
                ouvrir_son_tempo(&mut self.a.doc, g, t, longueur, options.debut_de_zone);
            }
        }
        bilan
    }

    /// Le temps s'ouvre à l'intérieur : le groupe ou l'aux reste entier, et s'allonge.
    fn inserer_dedans(&mut self, id: Id, t: f64, longueur: f64, debut_de_zone: Option<f64>, reunis: &mut Vec<Id>) {
        reunis.push(id);
        let Some(g) = self.a.doc.trouver(id) else { return };
        if g.est_groupe() {
            let enfants = g.enfants().to_vec();
            self.en_suivant(Some(id), |s| s.ecarter(&enfants, t, longueur, debut_de_zone, reunis));
            notes::dans_la_liste(&mut self.a.doc, Some(id), |l| ouvrir_les_commentaires(l, t, longueur));
        }
        agrandir(&mut self.a.doc, id, t, longueur, debut_de_zone.is_some());
        ouvrir_son_tempo(&mut self.a.doc, id, t, longueur, debut_de_zone);
    }

    fn ecarter(&mut self, enfants: &[Arc<Objet>], t: f64, longueur: f64, debut_de_zone: Option<f64>, reunis: &mut Vec<Id>) {
        let mut suite = vec![];
        for e in enfants {
            if e.est_bus_infini() {
                ouvrir_un_infini(&mut self.a.doc, e.id, t, longueur);
                self.ecarter(e.enfants(), t, longueur, debut_de_zone, reunis);
            } else if e.start_time >= t - MIETTE {
                suite.push(e.id);
            } else if peut_rester_entier(e) && s_ouvre_dedans(e, t, debut_de_zone) {
                self.inserer_dedans(e.id, t, longueur, debut_de_zone, reunis);
            } else if e.start_time + e.duration > t + MIETTE {
                let morceaux = coupe::couper(self.a, &[e.id], t, None, false).morceaux;
                suite.extend(morceaux.into_iter().filter(|id| *id != e.id));
            }
        }
        self.decaler(&suite, longueur);
    }
}

// Les gestes

/// Le temps du projet suit : ses marqueurs, ses commentaires et sa carte (M-EDI-18, M-TMP-12).
fn suivre_la_regle(doc: &mut Document, f: impl Fn(&mut Document)) -> bool {
    let avant = (doc.marker_lanes.clone(), doc.comments.clone(), doc.carte());
    f(doc);
    avant != (doc.marker_lanes.clone(), doc.comments.clone(), doc.carte())
}

/// La zone prend le temps lui-même : tracée dans la règle, et au premier niveau.
pub fn prend_le_temps(doc: &Document, zone: &Zone) -> bool {
    zone.regle && Portee::des_lignes(doc, &zone.lignes).dans.is_none()
}

/// Efface la zone et referme. Rend faux si rien ne change.
pub fn refermer(a: &mut Atelier, zone: &Zone, reunir: bool) -> Result<bool, Refus> {
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    permis(&a.doc, &portee)?;
    let (trou, regle) = (zone.temps(), zone.regle && portee.dans.is_none());
    let (suivent, avant) = (if regle { vec![None] } else { vec![] }, a.doc.clone());
    let change = Geste { a, suivent }.refermer(&portee, &trou, reunir, regle);
    recouvre::demeler(a, &avant);
    let suivi = regle
        && zone.longueur() > COURT
        && suivre_la_regle(&mut a.doc, |doc| {
            doc.marker_lanes.iter_mut().for_each(|l| fermer_les_marqueurs(&mut l.markers, &trou));
            fermer_les_commentaires(&mut doc.comments, &trou);
            let carte = doc.carte();
            doc.regler_carte(carte.retirer(carte.noire(trou.start)..carte.noire(trou.end)));
        });
    Ok(change || suivi)
}

fn ouvrir(a: &mut Atelier, portee: &Portee, zone: &Zone, options: Options) -> Bilan {
    let (t, longueur, regle) = (zone.debut, zone.longueur(), zone.regle && portee.dans.is_none());
    let (suivent, avant) = (if regle { vec![None] } else { vec![] }, a.doc.clone());
    let mut bilan = Geste { a, suivent }.inserer(portee, t, longueur, options, regle);
    recouvre::demeler(a, &avant);
    bilan.change |= regle
        && longueur > COURT
        && suivre_la_regle(&mut a.doc, |doc| {
            doc.marker_lanes.iter_mut().for_each(|l| ouvrir_les_marqueurs(&mut l.markers, t, longueur));
            ouvrir_les_commentaires(&mut doc.comments, t, longueur);
            let carte = doc.carte();
            let q = carte.noire(t);
            doc.regler_carte(match options.debut_de_zone {
                Some(z) => carte.dupliquer(carte.noire(z)..q),
                None => carte.inserer(longueur * carte.bpm(q) / 60.0, q),
            });
        });
    bilan
}

/// Ouvre un blanc de la longueur de la zone, à son début. Rien si rien ne bouge.
pub fn inserer(a: &mut Atelier, zone: &Zone, reunir: bool) -> Result<Option<Bilan>, Refus> {
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    permis(&a.doc, &portee)?;
    let bilan = ouvrir(a, &portee, zone, Options { reunir, ..Options::default() });
    Ok(bilan.change.then_some(bilan))
}

/// Ce qu'une copie a posé : à sélectionner.
#[derive(Debug, Default)]
pub struct Pose {
    pub objets: Vec<Id>,
    pub notes: Vec<Id>,
    /// Où finit ce qui est posé.
    pub fin: f64,
}

/// Copie la zone juste après elle-même, par-dessus ce qui suit. `entiers` : les groupes où la copie se fait à l'intérieur.
fn copier_la_zone(a: &mut Atelier, portee: &Portee, zone: &Zone, entiers: &[Id]) -> Pose {
    let (temps, longueur) = (zone.temps(), zone.longueur());
    let (modeles, groupes) = morceaux(a, portee, &temps, entiers);
    let prises = portee.notes(&a.doc, &temps, &groupes);
    let prises = parts_des_notes(a, prises, &temps, longueur);
    let fermes: Vec<Id> = unites(&a.doc, portee).1;
    let ferme = |id: &Id| a.doc.trouver(*id).is_some_and(|g| g.est_groupe() && !montre_ses_enfants(g));
    let fermes: Vec<Id> = fermes.into_iter().filter(ferme).collect();
    let mut dedans = vec![];
    for g in fermes {
        dedans.extend(copier_dedans(a, g, &temps, entiers, entiers, true));
    }
    dedans.iter().for_each(|id| recouvre::regler(a, *id));
    let arrivants = copier(a, modeles, longueur);
    let mut objets = poser(a, arrivants);
    let notes = notes::poser(&mut a.doc, prises, a.ids);
    objets.extend(dedans);
    Pose { objets, notes, fin: zone.fin + longueur }
}

/// Copie ce passage du contenu d'un groupe resté entier, dans la place qui vient de s'y ouvrir.
fn copier_dedans(a: &mut Atelier, id: Id, temps: &Range<f64>, entiers: &[Id], sauf: &[Id], ferme: bool) -> Vec<Id> {
    let Some(g) = a.doc.trouver(id).filter(|g| g.est_groupe()).cloned() else { return vec![] };
    let longueur = temps.end - temps.start;
    let de = if g.est_bus_infini() { temps.start } else { temps.start.max(g.start_time) };
    if temps.end - de <= MIETTE {
        return vec![];
    }
    let (passage, cadre) = (de..temps.end, tempo::cadre_dans(&a.doc, id));
    let (mut poses, mut modeles, mut vers) = (vec![], vec![], Paires::new());
    for e in g.enfants().iter().filter(|e| !sauf.contains(&e.id)) {
        if entiers.contains(&e.id) {
            poses.extend(copier_dedans(a, e.id, temps, entiers, &[], false));
        } else if !e.est_bus_infini() {
            modeles.extend(contenu(a, std::slice::from_ref(e), &passage, &cadre, &mut vers));
        }
    }
    let modeles = modeles.into_iter().map(|e| {
        let mut objet = Arc::unwrap_or_clone(e);
        viser_les_copies(&mut objet, &vers);
        Morceau { objet, parent: Some(id), cadre: cadre.clone() }
    });
    let modeles = modeles.collect();
    for n in copier(a, modeles, longueur) {
        poses.push(n.objet.id);
        crate::objets::ranger(&mut a.doc, n.parent, n.objet.clone());
        place::reposer(a, n.objet.id, &n.cadre, n.avant);
    }
    let mut notes = g.comments.clone();
    notes.garder(|c| c.start_time >= de && c.start_time < temps.end);
    let notes: Vec<_> = a.commentaires(&notes, longueur).iter().map(|c| (Some(id), c.clone())).collect();
    if ferme {
        notes::poser(&mut a.doc, notes, a.ids);
    } else {
        notes::dans_la_liste(&mut a.doc, Some(id), |l| l.extend(notes.into_iter().map(|(_, c)| c)));
    }
    poses
}

/// Duplique le temps de la zone : elle se répète juste après elle-même et pousse la suite. Rien si rien ne change.
pub fn dupliquer_la_zone(a: &mut Atelier, zone: &Zone, reunir: bool) -> Result<Option<Pose>, Refus> {
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    permis(&a.doc, &portee)?;
    let suite = Zone { debut: zone.fin, fin: zone.fin + zone.longueur(), ..zone.clone() };
    let options = Options { reunir, debut_de_zone: Some(zone.debut), place_a_la_fin: false };
    let bilan = sans_choix(a, |a| ouvrir(a, &portee, &suite, options));
    let reunis = &bilan.reunis;
    let doc = &a.doc;
    let hauts: Vec<Id> = zone::sans_descendants(doc, reunis);
    let avant = doc.clone();
    let mut pose = copier_la_zone(a, &portee, zone, &hauts);
    for g in hauts {
        pose.objets.extend(copier_dedans(a, g, &zone.temps(), reunis, &[], false));
    }
    recouvre::demeler(a, &avant);
    let vide = !bilan.change && pose.objets.is_empty() && pose.notes.is_empty();
    Ok((!vide).then_some(pose))
}

/// Ce qu'un geste coupe garde ses plugins ; le choix ne vaut que pour les copies demandées (I-LIE-10).
fn sans_choix<R>(a: &mut Atelier, f: impl FnOnce(&mut Atelier) -> R) -> R {
    let choix = std::mem::replace(&mut a.choix, Choix::Lier);
    let r = f(a);
    a.choix = choix;
    r
}

/// Répète la zone juste après elle-même, en recouvrant ce qui suit (I-EDI-08).
pub fn repeter_la_zone(a: &mut Atelier, zone: &Zone) -> Pose {
    let portee = Portee::des_lignes(&a.doc, &zone.lignes);
    copier_la_zone(a, &portee, zone, &[])
}

/// Des objets et des commentaires visibles, et le temps qu'ils tiennent.
struct Lot {
    modeles: Vec<Morceau>,
    notes: Vec<Montre>,
    lignes: std::collections::BTreeSet<i64>,
    debut: f64,
    fin: f64,
}

fn lot(doc: &Document, ids: &[Id], notes: &[Id], infinis: bool) -> Option<Lot> {
    let montres = objekat_modele::montre::lignes(doc);
    let pris = montres.iter().filter(|l| ids.contains(&l.objet.id) && (infinis || !l.objet.est_bus_infini()));
    let mut lignes = std::collections::BTreeSet::new();
    let mut modeles = vec![];
    for l in pris {
        lignes.insert(l.affichee);
        let cadre = tempo::cadre_de(doc, l.objet.id);
        modeles.push(Morceau { objet: l.objet.clone(), parent: l.parent.map(|g| g.id), cadre });
    }
    let groupes: HashSet<Id> = modeles.iter().map(|m| m.objet.id).collect();
    let mut notees = notes::libres(doc, notes::montres(doc), &groupes);
    notees.retain(|m| m.note.id.is_some_and(|id| notes.contains(&id)));
    lignes.extend(notees.iter().map(|m| m.affichee));
    let objets = modeles.iter().map(|m| (m.objet.start_time, m.objet.start_time + m.objet.duration));
    let bornes = objets.chain(notees.iter().map(|m| (m.note.start_time, m.note.start_time + m.note.duration)));
    let (debut, fin) = bornes.reduce(|a, b| (a.0.min(b.0), a.1.max(b.1)))?;
    Some(Lot { modeles, notes: notees, lignes, debut, fin })
}

/// Répète ces objets et ces commentaires juste après eux-mêmes, en recouvrant ce qui suit (I-EDI-08).
pub fn repeter(a: &mut Atelier, ids: &[Id], notes: &[Id]) -> Option<Pose> {
    let lot = lot(&a.doc, ids, notes, true)?;
    let longueur = lot.fin - lot.debut;
    let prises: Vec<_> = lot
        .notes
        .into_iter()
        .map(|m| {
            let c = Commentaire { id: Some((a.ids)()), start_time: m.note.start_time + longueur, ..m.note };
            (m.parent, c)
        })
        .collect();
    let arrivants = copier(a, lot.modeles, longueur);
    let objets = poser(a, arrivants);
    let notes = notes::poser(&mut a.doc, prises, a.ids);
    Some(Pose { objets, notes, fin: lot.fin + longueur })
}

/// La place que ces objets prendraient, répétés : la question Réunir se pose à sa borne.
fn suite_du_lot(doc: &Document, ids: &[Id], notes: &[Id]) -> Option<Zone> {
    let lot = lot(doc, ids, notes, false)?;
    let longueur = lot.fin - lot.debut;
    (longueur > COURT).then_some(Zone { debut: lot.fin, fin: lot.fin + longueur, lignes: lot.lignes, regle: false })
}

pub fn a_reunir_apres(doc: &Document, ids: &[Id], notes: &[Id]) -> Vec<Id> {
    suite_du_lot(doc, ids, notes).map_or(vec![], |z| a_reunir(doc, &z, Quoi::Inserer))
}

/// Répète ces objets juste après eux-mêmes, et pousse ce qui suit sur leurs lignes.
pub fn dupliquer(a: &mut Atelier, ids: &[Id], notes: &[Id], reunir: bool) -> Result<Option<Pose>, Refus> {
    let seuls_infinis = lot(&a.doc, ids, notes, false).is_none();
    let Some(suite) = suite_du_lot(&a.doc, ids, notes) else {
        return Ok(if seuls_infinis { repeter(a, ids, notes) } else { None });
    };
    let portee = Portee::des_lignes(&a.doc, &suite.lignes);
    permis(&a.doc, &portee)?;
    let options = Options { reunir, debut_de_zone: None, place_a_la_fin: true };
    sans_choix(a, |a| ouvrir(a, &portee, &suite, options));
    Ok(repeter(a, ids, notes))
}

/// Jette la moitié de l'objet et referme le trou, sur sa ligne (⌥ de l'outil Coupe). Rend ce qui a disparu.
pub fn couper_et_refermer(a: &mut Atelier, id: Id, t: f64, garder: coupe::Cote) -> Result<Option<Range<f64>>, Refus> {
    let o = a.doc.trouver(id).ok_or(Refus::ObjetInconnu(id))?;
    let (debut, fin) = (o.start_time, o.start_time + o.duration);
    let trou = if garder == coupe::Cote::Gauche { t..fin } else { debut..t };
    if trou.end <= trou.start + COURT {
        return Ok(None);
    }
    let portee = Portee::des_lignes(&a.doc, &zone::sur_sa_ligne(&a.doc, &[id]));
    let avant = a.doc.clone();
    Geste { a, suivent: vec![] }.refermer(&portee, &trou, false, false);
    recouvre::demeler(a, &avant);
    Ok(Some(trou))
}

/// Efface ces objets et ces commentaires, et referme le temps de chacun, du dernier au premier. Rien si rien ne change.
pub fn enlever_et_refermer(a: &mut Atelier, ids: &[Id], notes: &[Id]) -> Option<Option<Id>> {
    let lot = lot(&a.doc, ids, notes, true)?;
    let portee = Portee::des_lignes(&a.doc, &lot.lignes);
    let objets = lot.modeles.iter().filter(|m| !m.objet.est_bus_infini());
    let mut reste: Vec<(Option<Id>, Option<Id>)> = objets.map(|m| (Some(m.objet.id), None)).collect();
    reste.extend(lot.notes.iter().map(|m| (None, m.note.id)));
    let (mut change, avant) = (false, a.doc.clone());
    loop {
        // Chacun a pu glisser, ou partir avec un autre.
        let toutes = objekat_modele::montre::commentaires(&a.doc);
        let passage = |(o, c): &(Option<Id>, Option<Id>)| match (o, c) {
            (Some(id), _) => a.doc.trouver(*id).map(|o| (o.start_time, o.start_time + o.duration)),
            (_, c) => toutes.iter().find(|(_, n)| n.id == *c).map(|(_, n)| (n.start_time, n.start_time + n.duration)),
        };
        let vivants = reste.iter().enumerate().filter_map(|(i, r)| Some((i, passage(r)?)));
        let dernier = vivants.reduce(|a, b| if b.1.0 > a.1.0 { b } else { a });
        let Some((i, (debut, fin))) = dernier else { break };
        reste.remove(i);
        change |= Geste { a: &mut *a, suivent: vec![] }.refermer(&portee, &(debut..fin), false, false);
    }
    recouvre::demeler(a, &avant);
    change.then_some(portee.dans)
}
