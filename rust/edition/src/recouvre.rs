//! Deux objets d'une ligne ne se recouvrent pas : celui qu'on pose gagne (M-EDI-09, M-EDI-10).

use crate::arbre::{chemin, modifier};
use crate::bords::{face_neuve, serrer_les_fondus};
use crate::copie::{Atelier, Choix};
use crate::coupe::couper_un;
use crate::croises::ARRONDI;
use crate::{bords, croises, midi, tempo};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet};
use std::sync::Arc;

/// Un reste plus court disparaît.
pub const RESTE_MIN: f64 = 0.01;
/// Ce qui ne se voit ni ne s'entend (`SliverFloor`).
pub(crate) const MIETTE: f64 = 1e-6;

enum Reste {
    Rien,
    /// De là à là.
    Un(f64, f64),
    /// Des deux côtés de celui qu'on pose.
    Deux,
}

fn reste(o: &Objet, de: f64, a: f64) -> Reste {
    let (debut, fin) = (o.start_time, o.start_time + o.duration);
    let gauche = de > debut && (de - debut) >= RESTE_MIN;
    let droite = a < fin && (fin - a) >= RESTE_MIN;
    match (gauche, droite) {
        (true, true) => Reste::Deux,
        (true, false) => Reste::Un(debut, de),
        (false, true) => Reste::Un(a, fin),
        (false, false) => Reste::Rien,
    }
}

/// Règle ce que l'objet `id` recouvre parmi ses frères. Un crossfade n'est pas un recouvrement ; un bus infini ne recouvre rien.
pub fn regler(a: &mut Atelier, id: Id) {
    let chemin = chemin(&a.doc, id);
    let Some(pose) = chemin.last().copied().cloned() else { return };
    let freres = chemin.iter().rev().nth(1).map_or(&a.doc.items[..], |g| g.enfants());
    if pose.est_bus_infini() {
        return;
    }
    let (de, jusqu) = (pose.start_time, pose.start_time + pose.duration);
    let dessous: Vec<Arc<Objet>> = freres
        .iter()
        .filter(|o| o.id != id && o.lane == pose.lane && !o.est_bus_infini())
        .filter(|o| jusqu > o.start_time + ARRONDI && de + ARRONDI < o.start_time + o.duration)
        .filter(|o| !croises::se_croisent(o, &pose) && !croises::se_croisent(&pose, o))
        .cloned()
        .collect();
    if dessous.is_empty() {
        return;
    }
    let ids: Vec<Id> = dessous.iter().map(|o| o.id).collect();
    let paires = croises::autour(&a.doc, &ids);
    let mut perces = vec![];
    let choix = std::mem::replace(&mut a.choix, Choix::Lier);
    // Les sons d'abord : l'ordre des objets du projet est celui de l'app Swift.
    let (sons, autres): (Vec<_>, Vec<_>) = dessous.into_iter().partition(|o| o.clip().is_some());
    for o in sons {
        match reste(&o, de, jusqu) {
            Reste::Rien => a.oter(o.id),
            // Percé, et le morceau de gauche est trop court : celui de droite est un objet neuf, comme après toute coupe.
            Reste::Un(..) if de > o.start_time && jusqu < o.start_time + o.duration && de - o.start_time < RESTE_MIN => {
                let droite = morceau_droit(a, &o, jusqu);
                a.dans_sa_liste(o.id, |liste, _| liste.push(Arc::new(droite)));
                a.oter(o.id);
            }
            Reste::Un(debut, fin) => {
                // Recouvert en son milieu, à un reste trop court près : le bord est celui d'une coupe, sans fondu (M-CRB-14).
                let coupe = de > o.start_time && jusqu < o.start_time + o.duration;
                modifier(&mut a.doc, o.id, |o| {
                    if coupe {
                        face_neuve(&mut o.fade_out, &mut o.fade_out_curve);
                    }
                    recadrer(o, debut, fin);
                });
            }
            Reste::Deux => perces.push((o.id, trouer(a, &o, de, jusqu))),
        }
    }
    for o in autres {
        match reste(&o, de, jusqu) {
            Reste::Rien => a.oter(o.id),
            Reste::Un(debut, fin) if fin < o.start_time + o.duration => a.finir_a(o.id, fin - debut),
            Reste::Un(debut, fin) => a.rogner(o.id, debut, fin - debut),
            Reste::Deux => {
                let Some(droite) = couper_un(a, o.id, jusqu, false) else {
                    a.finir_a(o.id, de - o.start_time);
                    continue;
                };
                perces.push((o.id, droite));
                if !o.est_hublot() {
                    creuser(a, o.id, de, jusqu);
                }
                modifier(&mut a.doc, o.id, |g| {
                    (g.duration, g.fade_out) = (de - o.start_time, 0.0);
                    serrer_les_fondus(g);
                });
            }
        }
    }
    recroiser(a, paires, &perces);
    a.choix = choix;
}

/// Après avoir coupé des objets, leurs crossfades suivent, d'un morceau droit quand il y en a un. Celui qui n'en est plus un est un
/// recouvrement comme un autre (M-CRB-16) : l'objet de droite gagne, et le sien aussi s'il est coupé lui-même.
pub(crate) fn recroiser(a: &mut Atelier, paires: Vec<(Id, Id)>, coupes: &[(Id, Id)]) {
    let droit = |id: Id| coupes.iter().find(|c| c.0 == id).map(|c| c.1);
    for (g, d) in paires {
        croises::refaire(&mut a.doc, droit(g).unwrap_or(g), d);
        regler(a, d);
        droit(d).into_iter().for_each(|d| regler(a, d));
    }
}

/// Après un geste qui déplace ou allonge plus que ce qu'on pose : rien ne recouvre plus rien (M-EDI-09). Celui que le geste a changé gagne ;
/// s'il a changé les deux, c'est celui de droite. Ce qui se recouvrait déjà reste comme il était.
pub(crate) fn demeler(a: &mut Atelier, avant: &Document) {
    // Un objet gagnant peut en découvrir un autre ; trois tours suffisent, le dernier ne trouve rien.
    for _ in 0..3 {
        let mut paires = vec![];
        superposes(&a.doc.items, &avant.items, &mut paires);
        if paires.is_empty() {
            return;
        }
        for (g, d) in paires {
            let fenetre = |doc: &Document, id: Id| doc.trouver(id).map(|o| (o.start_time, o.duration, o.lane));
            let Some((x, y)) = a.doc.trouver(g).zip(a.doc.trouver(d)) else { continue };
            if croises::se_croisent(x, y) {
                continue;
            }
            let deja = avant.trouver(g).zip(avant.trouver(d));
            if deja.is_some_and(|(x, y)| croises::se_croisent(x, y)) {
                croises::refaire(&mut a.doc, g, d);
            } else if deja.is_some_and(|(x, y)| croises::se_croisent(y, x)) {
                croises::refaire(&mut a.doc, d, g); // l'un a sauté par-dessus l'autre
            } else if deja.is_some_and(|(x, y)| commun(x, y) >= MIETTE && x.lane == y.lane) {
                continue;
            }
            let change = |id: Id| fenetre(&a.doc, id) != fenetre(avant, id);
            regler(a, if change(g) && !change(d) { g } else { d });
        }
    }
}

fn commun(x: &Objet, y: &Objet) -> f64 {
    (x.start_time + x.duration).min(y.start_time + y.duration) - x.start_time.max(y.start_time)
}

/// Les objets l'un sur l'autre, à toute profondeur, dans les listes qui ne sont plus celles d'`avant`.
fn superposes(liste: &[Arc<Objet>], avant: &[Arc<Objet>], out: &mut Vec<(Id, Id)>) {
    let mut rangee: Vec<&Arc<Objet>> = liste.iter().filter(|o| !o.est_bus_infini()).collect();
    rangee.sort_by(|a, b| a.lane.cmp(&b.lane).then(a.start_time.total_cmp(&b.start_time)));
    for (i, g) in rangee.iter().enumerate() {
        let suite = rangee[i + 1..].iter().take_while(|d| d.lane == g.lane && g.start_time + g.duration - d.start_time >= MIETTE);
        out.extend(suite.filter(|d| commun(g, d) >= MIETTE && !croises::se_croisent(g, d)).map(|d| (g.id, d.id)));
    }
    for g in liste.iter().filter(|o| !o.enfants().is_empty()) {
        let ancien = avant.iter().find(|a| a.id == g.id);
        if ancien.is_none_or(|a| !Arc::ptr_eq(a, g)) {
            superposes(g.enfants(), ancien.map_or(&[], |a| a.enfants()), out);
        }
    }
}

/// Un son ne montre plus que `de`..`a` ; sa matière ne bouge pas.
fn recadrer(o: &mut Objet, de: f64, a: f64) {
    bords::cadrer(o, de, a - de);
    serrer_les_fondus(o);
}

/// Un son recouvert en son milieu : le morceau droit est un nouvel objet.
fn trouer(a: &mut Atelier, o: &Objet, de: f64, jusqu: f64) -> Id {
    let droite = morceau_droit(a, o, jusqu);
    let neuf = droite.id;
    modifier(&mut a.doc, o.id, |o| {
        face_neuve(&mut o.fade_out, &mut o.fade_out_curve);
        recadrer(o, o.start_time, de);
    });
    a.dans_sa_liste(o.id, |liste, _| liste.push(Arc::new(droite)));
    neuf
}

fn morceau_droit(a: &mut Atelier, o: &Objet, de: f64) -> Objet {
    let mut r = a.deriver(o);
    let fin = o.start_time + o.duration;
    bords::cadrer(&mut r, de, fin - de);
    face_neuve(&mut r.fade_in, &mut r.fade_in_curve);
    serrer_les_fondus(&mut r);
    r
}

/// Vide `de`..`jusqu` du contenu d'un groupe, à toute profondeur. Sa fenêtre ne change pas.
pub(crate) fn creuser(a: &mut Atelier, groupe: Id, de: f64, jusqu: f64) {
    let Some(g) = a.doc.trouver(groupe) else { return };
    let enfants = g.enfants().to_vec();
    let cadre = tempo::cadre_dans(&a.doc, groupe);
    let mut out = vec![];
    for e in enfants {
        let (debut, fin) = (e.start_time, e.start_time + e.duration);
        if fin.min(jusqu) - debut.max(de) < MIETTE {
            out.push(e);
            continue;
        }
        let (tete, queue) = (debut >= de - MIETTE, fin <= jusqu + MIETTE);
        if tete && queue {
            a.oter(e.id);
            continue;
        }
        if e.est_groupe() {
            creuser(a, e.id, de, jusqu);
        }
        let mut o = a.doc.trouver(e.id).unwrap_or(&e).clone();
        let simple = o.clip().is_some() || o.est_midi();
        if !tete && !queue && simple {
            let (g, d) = troue(a, &o, de, jusqu, &cadre);
            out.extend([Arc::new(g), Arc::new(d)]);
            continue;
        }
        if !tete && queue {
            garder_la_tete(a, &mut o, de, &cadre);
        } else if tete && !queue {
            bords::cadrer(&mut o, jusqu, fin - jusqu);
            if simple {
                o.fade_in = 0.0;
                serrer_les_fondus(&mut o);
            }
            if o.est_midi() {
                midi::morceau(&mut o, debut, jusqu - debut, None, &cadre, &a.doc.midi_sequences, a.ids);
            }
        }
        out.push(Arc::new(o));
    }
    modifier(&mut a.doc, groupe, |g| {
        if let Genre::Groupe(g) = &mut g.kind {
            *g.children = out;
        }
    });
}

fn garder_la_tete(a: &mut Atelier, o: &mut Objet, fin: f64, cadre: &Cadre) {
    let (debut, duree) = (o.start_time, fin - o.start_time);
    bords::cadrer(o, debut, duree);
    if o.clip().is_some() || o.est_midi() {
        o.fade_out = 0.0;
        serrer_les_fondus(o);
    }
    if o.est_midi() {
        midi::morceau(o, debut, 0.0, Some(duree), cadre, &a.doc.midi_sequences, a.ids);
    }
}

/// Un enfant percé : les deux côtés, chacun avec ses courbes et ses marqueurs.
fn troue(a: &mut Atelier, o: &Objet, de: f64, jusqu: f64, cadre: &Cadre) -> (Objet, Objet) {
    let (mut g, mut d) = crate::coupe::moities(a, o, de, cadre);
    // Le droit commence plus loin que la coupe.
    let fin = o.start_time + o.duration;
    let avant = d.start_time;
    bords::cadrer(&mut d, jusqu, fin - jusqu);
    if d.est_midi() {
        midi::morceau(&mut d, avant, jusqu - avant, None, cadre, &a.doc.midi_sequences, a.ids);
    }
    serrer_les_fondus(&mut g);
    serrer_les_fondus(&mut d);
    (g, d)
}
