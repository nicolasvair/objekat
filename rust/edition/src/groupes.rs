//! Grouper, dissoudre, entrer dans un groupe, en sortir (M-GRP-01 à 06), et l'infini (M-GRP-12 à 14).

use crate::arbre::{chemin, modifier, un_groupe_ouvert_par_ligne};
use crate::bords::decaler_le_motif;
use crate::copie::Atelier;
use crate::objets::{accepte, enlever, ranger};
use crate::recouvre::MIETTE;
use crate::reglages::{fondre_l_entree, fondre_la_sortie};
use crate::{Refus, croises, place, recouvre, tempo};
use objekat_modele::courbes::Commentaire;
use objekat_modele::objet::GenreGroupe;
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::HashMap;
use std::sync::Arc;

/// Sans ceux qu'un autre de la liste contient déjà, dans l'ordre du projet.
fn les_plus_hauts(doc: &Document, ids: &[Id]) -> Vec<Id> {
    fn dans(liste: &[Arc<Objet>], ids: &[Id], out: &mut Vec<Id>) {
        for o in liste {
            if ids.contains(&o.id) { out.push(o.id) } else { dans(o.enfants(), ids, out) }
        }
    }
    let mut out = vec![];
    dans(&doc.items, ids, &mut out);
    out
}

fn parent(doc: &Document, id: Id) -> Option<Id> {
    chemin(doc, id).iter().rev().nth(1).map(|g| g.id)
}

fn freres(doc: &Document, parent: Option<Id>) -> &[Arc<Objet>] {
    parent.map_or(&doc.items, |g| doc.trouver(g).map_or(&[], |g| g.enfants()))
}

// Grouper

/// Les stems de ces objets, dans l'ordre du projet ; le Main est le premier de tous. Un groupe n'en a qu'un : à choisir s'ils sont plusieurs.
pub fn stems_de(doc: &Document, ids: &[Id]) -> Vec<Id> {
    let Some(main) = doc.stems.first().map(|s| s.id) else { return vec![] };
    let ids = les_plus_hauts(doc, ids);
    if ids.iter().any(|id| parent(doc, *id).is_some()) {
        return vec![]; // dans un groupe, c'est celui du groupe
    }
    let pris: Vec<Id> = ids.iter().filter_map(|id| doc.trouver(*id)).map(|o| o.stem_id.unwrap_or(main)).collect();
    doc.stems.iter().map(|s| s.id).filter(|id| pris.contains(id)).collect()
}

/// La ligne la plus proche, dessous puis dessus, où rien n'est sous `debut`..`fin` (I-GRP-01).
fn ligne_libre(freres: &[Arc<Objet>], sauf: &[Id], pres_de: i64, debut: f64, fin: f64) -> i64 {
    let prise = |ligne: i64| {
        freres
            .iter()
            .filter(|o| o.lane == ligne && !sauf.contains(&o.id))
            .any(|o| o.est_bus_infini() || (o.start_time < fin - 1e-9 && o.start_time + o.duration > debut + 1e-9))
    };
    (0..).flat_map(|d| [pres_de + d, pres_de - d]).find(|l| *l >= 0 && !prise(*l)).unwrap_or(pres_de)
}

/// Met ces objets dans un groupe neuf, là où ils sont ; les commentaires sélectionnés au même endroit y entrent aussi. `stem` : celui du
/// groupe, au premier niveau.
pub fn grouper(a: &mut Atelier, ids: &[Id], notes: &[Id], stem: Option<Id>) -> Result<Id, Refus> {
    let ids = les_plus_hauts(&a.doc, ids);
    let dans = ids.first().and_then(|id| parent(&a.doc, *id));
    if ids.iter().any(|id| parent(&a.doc, *id) != dans) {
        return Err(Refus::ParentsDifferents);
    }
    let lignes: Vec<(f64, i64)> =
        freres(&a.doc, dans).iter().filter(|o| ids.contains(&o.id)).map(|o| (o.start_time, o.lane)).collect();
    let Some(premier) = lignes.iter().copied().reduce(|a, b| if b.0 < a.0 { b } else { a }) else {
        return Err(Refus::ParentsDifferents);
    };
    let pres_de = if dans.is_some() { lignes.iter().map(|l| l.1).min().unwrap_or(0) } else { premier.1 };
    Ok(rassembler(a, dans, &ids, notes, stem, None, pres_de))
}

/// Met ces frères dans un groupe neuf, sur la ligne libre la plus proche de `pres_de`. `bornes` : les siennes, sinon celles de ce qu'il prend.
pub(crate) fn rassembler(
    a: &mut Atelier,
    dans: Option<Id>,
    ids: &[Id],
    notes: &[Id],
    stem: Option<Id>,
    bornes: Option<(f64, f64)>,
    pres_de: i64,
) -> Id {
    let freres = freres(&a.doc, dans);
    let mut pris: Vec<Objet> = freres.iter().filter(|o| ids.contains(&o.id)).map(|o| (**o).clone()).collect();
    if dans.is_none() && bornes.is_some() {
        pris.sort_by_key(|o| ids.iter().position(|id| *id == o.id)); // l'ordre de l'écran, comme l'app Swift
    }
    let mut lignes: Vec<i64> = pris.iter().map(|o| o.lane).collect();
    lignes.sort_unstable();
    lignes.dedup();
    let (debut, fin) = bornes.unwrap_or_else(|| {
        let debut = pris.iter().map(|o| o.start_time).fold(f64::INFINITY, f64::min);
        (debut, pris.iter().map(|o| o.start_time + o.duration).fold(f64::NEG_INFINITY, f64::max))
    });
    let pres_de = if bornes.is_some() { lignes.first().copied().unwrap_or(pres_de) } else { pres_de };
    let ligne = ligne_libre(freres, ids, pres_de, debut, fin);
    let stem = stem.filter(|s| a.doc.stems.first().is_none_or(|main| main.id != *s));
    let neuf = (a.ids)();
    croises::en_suivant(a, ids, |a| {
        retirer(a, ids);
        let rang = |l: i64| lignes.partition_point(|x| *x < l) as i64;
        let enfants: Vec<_> = pris.into_iter().map(|o| Arc::new(Objet { lane: rang(o.lane), ..o })).collect();
        let mut g = Objet::groupe(neuf, debut, fin - debut, enfants);
        (g.lane, g.stem_id) = (ligne, stem);
        // Un commentaire prend la ligne de l'objet à côté duquel il était, ou la plus proche dessous.
        g.comments = prendre_les_commentaires(&mut a.doc, dans, notes)
            .into_iter()
            .map(|c| Commentaire { lane: rang(c.lane).min(lignes.len() as i64 - 1).max(0), ..c })
            .collect::<Vec<_>>()
            .into();
        ranger(&mut a.doc, dans, g);
    });
    neuf
}

fn retirer(a: &mut Atelier, ids: &[Id]) {
    for id in ids {
        a.dans_sa_liste(*id, |liste, _| liste.garder(|o| o.id != *id));
    }
}

/// Retire ces commentaires du groupe `dans`, ou de la timeline, et les rend ; ceux d'ailleurs restent où ils sont.
fn prendre_les_commentaires(doc: &mut Document, dans: Option<Id>, ids: &[Id]) -> Vec<Commentaire> {
    if ids.is_empty() {
        return vec![];
    }
    let pris = |c: &Commentaire| c.id.is_some_and(|id| ids.contains(&id));
    let source = dans.map_or(Some(&doc.comments), |g| doc.trouver(g).map(|g| &g.comments));
    let mut out: Vec<Commentaire> = source.into_iter().flat_map(|l| l.iter()).filter(|c| pris(c)).cloned().collect();
    out.sort_by_key(|c| ids.iter().position(|id| Some(*id) == c.id));
    if !out.is_empty() {
        match dans {
            None => doc.comments.garder(|c| !pris(c)),
            Some(g) => _ = modifier(doc, g, |g| g.comments.garder(|c| !pris(c))),
        }
    }
    out
}

// Dissoudre

/// Rend ses enfants à leur place exacte, rognés à sa fenêtre (I-GRP-03). Ce que le groupe portait lui-même est perdu (M-GRP-06).
pub fn dissoudre(a: &mut Atelier, id: Id) -> Result<(), Refus> {
    tempo::groupe(&a.doc, id)?;
    rogner_a_la_fenetre(a, id);
    let g = a.doc.trouver(id).ok_or(Refus::GroupeInconnu(id))?.clone();
    // Son tempo part avec lui, et rien ne bouge : les notes sont recomptées (M-TMP-16).
    let (dedans, dessus) = (tempo::cadre_dans(&a.doc, id), tempo::cadre_de(&a.doc, id));
    let dans = parent(&a.doc, id);
    // Le groupe ne prenait qu'une ligne : son contenu en prend autant qu'il en a, et pousse ce qui est dessous.
    let en_plus = g.enfants().iter().map(|e| e.lane).max().unwrap_or(0).max(0);
    let mut rendus = vec![];
    for e in g.enfants() {
        let mut e = tempo::recompter(e, &dedans, &dessus, 0.0, &a.doc.midi_sequences, a.ids);
        e.lane += g.lane;
        rendus.push(e);
    }
    retirer(a, &[id]);
    if en_plus > 0 {
        pousser(&mut a.doc, dans, g.lane, en_plus);
    }
    for mut e in rendus {
        e.stem_id = g.stem_id;
        ranger(&mut a.doc, dans, e);
    }
    let notes = g.comments.iter().cloned().map(|c| Commentaire { lane: c.lane + g.lane, ..c });
    match dans {
        None => a.doc.comments.extend(notes),
        Some(p) => _ = modifier(&mut a.doc, p, |p| p.comments.extend(notes)),
    }
    Ok(())
}

/// Descend de `de` lignes ce qui est sous la ligne `sous`.
fn pousser(doc: &mut Document, dans: Option<Id>, sous: i64, de: i64) {
    let descendre = |liste: &mut [Arc<Objet>]| {
        liste.iter_mut().filter(|o| o.lane > sous).for_each(|o| Arc::make_mut(o).lane += de);
    };
    let Some(g) = dans else { return descendre(&mut doc.items) };
    modifier(doc, g, |g| {
        if let Genre::Groupe(g) = &mut g.kind {
            descendre(&mut g.children);
        }
    });
}

/// Ce que la fenêtre du groupe cachait part avec lui. D'une boucle, il reste un tour du motif ; un infini ne cache rien.
fn rogner_a_la_fenetre(a: &mut Atelier, id: Id) {
    let Some(g) = a.doc.trouver(id).filter(|g| !g.est_bus_infini()) else { return };
    // Le morceau droit d'une coupe garde, caché, le début de son motif (M-GRP-08) : on montre le premier tour entier.
    if let Some((debut, fin)) = g.boucle()
        && let Some(avance) = premier_tour(debut, fin, g.duration)
    {
        a.avec(id, |g, cadre: &Cadre, sequences, ids| {
            decaler_le_motif(g, avance, cadre, sequences, ids);
            (g.loop_range_start, g.loop_range_end) = (Some(debut + avance), Some(fin + avance));
        });
    }
    let Some(g) = a.doc.trouver(id) else { return };
    let (mut de, mut jusqu) = (g.start_time, g.start_time + g.duration);
    if let Some((debut, fin)) = g.boucle() {
        (de, jusqu) = (de.max(g.start_time + debut), jusqu.min(g.start_time + fin));
    }
    for e in g.enfants().to_vec().iter().filter(|e| !e.est_bus_infini()) {
        let (debut, fin) = (e.start_time, e.start_time + e.duration);
        if fin <= de + MIETTE || debut >= jusqu - MIETTE {
            a.doc = enlever(&a.doc, &[e.id]);
            continue;
        }
        let (garde, duree) = (debut.max(de), fin.min(jusqu) - debut.max(de));
        if duree >= e.duration - MIETTE {
            continue;
        }
        if garde > debut {
            a.rogner(e.id, garde, duree)
        } else {
            a.finir_a(e.id, duree)
        }
        // Les fondus perdent ce qui en était caché (M-EDI-13).
        let entree = (e.fade_in - (garde - debut)).max(0.0);
        let sortie = if fin > jusqu { (e.fade_out - (fin - jusqu)).max(0.0) } else { e.fade_out };
        modifier(&mut a.doc, e.id, |o| {
            fondre_l_entree(o, entree);
            fondre_la_sortie(o, sortie);
        });
    }
}

/// De combien avancer un motif qui commence avant le bord, pour que son premier tour entier soit montré ; rien s'il l'est déjà, ou si la
/// fenêtre n'en contient aucun.
fn premier_tour(debut: f64, fin: f64, duree: f64) -> Option<f64> {
    let periode = fin - debut;
    if periode <= 1e-6 || debut >= -1e-9 {
        return None;
    }
    let avance = (-debut / periode - 1e-9).ceil().max(0.0) * periode;
    (avance > 0.0 && fin + avance <= duree + MIETTE).then_some(avance)
}

// Entrer, sortir

/// Met ces objets dans le groupe, à leur heure ; le premier à la ligne `ligne`, les autres à côté comme ils étaient. Un groupe qui
/// contiendrait sa cible ne bouge pas (M-GRP-05).
pub fn faire_entrer(a: &mut Atelier, ids: &[Id], groupe: Id, ligne: i64) -> Result<(), Refus> {
    tempo::groupe(&a.doc, groupe)?;
    let dessus = chemin(&a.doc, groupe);
    accepte(&a.doc, groupe, ids.iter().filter_map(|id| a.doc.trouver(*id)))?;
    let ids: Vec<Id> = ids.iter().copied().filter(|id| dessus.iter().all(|g| g.id != *id)).collect();
    let places = a_cote(&a.doc, &ids, ligne);
    transporter(a, &places, Some(groupe), 0.0);
    Ok(())
}

/// Sort ces enfants au premier niveau, le premier à la ligne `ligne`.
pub fn faire_sortir(a: &mut Atelier, ids: &[Id], ligne: i64) -> Result<(), Refus> {
    let tenue = ids.first().and_then(|id| a.doc.trouver(*id)).map_or(0, |o| o.lane);
    for o in ids.iter().filter_map(|id| a.doc.trouver(*id)) {
        let arrive = (ligne + o.lane - tenue).max(0);
        let la = |infini: bool| a.doc.items.iter().any(|b| b.lane == arrive && (infini || b.est_bus_infini()));
        if o.est_bus_infini() && la(true) {
            return Err(Refus::LigneOccupee(arrive));
        }
        if la(false) {
            return Err(Refus::LigneInfinie);
        }
    }
    let places = a_cote(&a.doc, ids, ligne);
    transporter(a, &places, None, 0.0);
    Ok(())
}

/// Le premier à la ligne `ligne`, les autres à côté comme ils étaient.
fn a_cote(doc: &Document, ids: &[Id], ligne: i64) -> Vec<(Id, i64)> {
    let objets: Vec<&Objet> = ids.iter().filter_map(|id| doc.trouver(*id)).collect();
    let tenue = objets.first().map_or(0, |o| o.lane);
    objets.iter().map(|o| (o.id, (ligne + o.lane - tenue).max(0))).collect()
}

/// Porte ces objets à leurs lignes dans `vers`, `dt` plus loin. Ils prennent son tempo, et ce qu'ils recouvrent leur laisse la place. Un
/// infini ne bouge pas dans le temps.
pub(crate) fn transporter(a: &mut Atelier, places: &[(Id, i64)], vers: Option<Id>, dt: f64) {
    let ids = les_plus_hauts(&a.doc, &places.iter().map(|(id, _)| *id).collect::<Vec<_>>());
    let sur_place = ids.iter().all(|id| parent(&a.doc, *id) == vers);
    let places: HashMap<Id, i64> = places.iter().copied().collect();
    croises::en_suivant(a, &ids, |a| {
        let avant: Vec<(Cadre, Objet)> =
            ids.iter().filter_map(|id| Some((tempo::cadre_de(&a.doc, *id), a.doc.trouver(*id)?.clone()))).collect();
        if !sur_place {
            retirer(a, &ids);
        }
        for (_, o) in &avant {
            let lane = places.get(&o.id).copied().unwrap_or(o.lane);
            if !sur_place {
                ranger(&mut a.doc, vers, Objet { lane, ..o.clone() });
            } else if lane != o.lane {
                modifier(&mut a.doc, o.id, |o| o.lane = lane);
            }
            place::porter(a, o.id, place::voyage(o, vers.is_none() && !sur_place, dt));
        }
        for (cadre, o) in &avant {
            place::reposer(a, o.id, cadre, o.start_time);
        }
        ids.iter().for_each(|id| recouvre::regler(a, *id));
    });
}

// Infini

/// Seuls un aux et un groupe du premier niveau peuvent l'être (M-GRP-12).
pub fn peut_etre_infini(doc: &Document, id: Id) -> bool {
    doc.items.iter().any(|o| o.id == id && (o.est_aux() || o.est_groupe()))
}

/// Rend ces bus infinis, ou leur rend leur fenêtre. Un infini prend une ligne à lui, juste dessous si la sienne est partagée.
pub fn regler_l_infini(a: &mut Atelier, ids: &[Id], oui: bool) -> Result<(), Refus> {
    let mut vises: Vec<&Arc<Objet>> = a.doc.items.iter().filter(|o| ids.contains(&o.id) && o.is_infinite != oui).collect();
    if oui && vises.iter().any(|o| o.own_tempo.is_some()) {
        return Err(Refus::InfiniAvecTempo); // M-TMP-17
    }
    vises.sort_by(|a, b| a.lane.cmp(&b.lane).then(a.start_time.total_cmp(&b.start_time)));
    let vises: Vec<Id> = vises.iter().map(|o| o.id).collect();
    for id in vises {
        croises::en_suivant(a, &[id], |a| {
            modifier(&mut a.doc, id, |o| {
                // Le zéro de ses courbes change ; chaque point reste à l'instant où on l'a posé.
                let avant = o.origine_des_courbes();
                o.is_infinite = oui;
                let de = o.origine_des_courbes() - avant;
                o.automation.iter_mut().for_each(|c| c.decaler(de));
                o.loop_enabled &= !oui;
            });
            if oui {
                donner_une_ligne(&mut a.doc, id);
            }
        });
    }
    Ok(())
}

/// Un infini du premier niveau qui partage sa ligne en prend une à lui, juste dessous (M-GRP-14).
pub(crate) fn donner_une_ligne(doc: &mut Document, id: Id) {
    let Some(ligne) = doc.items.iter().find(|o| o.id == id && o.est_bus_infini()).map(|o| o.lane) else { return };
    if doc.items.iter().any(|o| o.id != id && o.lane == ligne) {
        pousser(doc, None, ligne, 1);
        modifier(doc, id, |o| o.lane = ligne + 1);
    }
}

// Ouvrir

/// Le genre d'un groupe, celui d'un groupe du dessus compris ; rien pour un consolidé (M-MID-46).
pub fn genre(doc: &Document, id: Id) -> Option<GenreGroupe> {
    let chemin = chemin(doc, id);
    chemin.last().filter(|g| g.est_groupe() && g.definition_id.is_none())?;
    Some(if chemin.iter().any(|g| g.est_groupe_midi()) { GenreGroupe::Midi } else { GenreGroupe::Audio })
}

/// Le groupe devient audio ou MIDI ; l'entrée de l'ancien genre s'en va, les effets restent (M-MID-47).
pub fn changer_de_genre(doc: &Document, id: Id, voulu: GenreGroupe) -> Result<Document, Refus> {
    let chemin = chemin(doc, id);
    let (g, dessus) = chemin.split_last().ok_or(Refus::GroupeInconnu(id))?;
    let faute = match voulu {
        GenreGroupe::Midi => g.enfants().iter().find_map(|e| e.faute_sous_du_midi()),
        GenreGroupe::Audio if dessus.iter().any(|g| g.est_groupe_midi()) => Some("insideMIDIGroup"),
        GenreGroupe::Audio if !g.instruments().rien() => Some("instrumentLeft"),
        GenreGroupe::Audio => g.bloc_des_instruments().map(|_| "branchesLeft"),
    };
    if let Some(faute) = faute {
        return Err(Refus::GroupeInstrument(faute));
    }
    let mut neuf = doc.clone();
    modifier(&mut neuf, id, |g| {
        (g.record_input, g.record_midi_input) = (None, None);
        match voulu {
            GenreGroupe::Midi => g.devenir_midi(),
            GenreGroupe::Audio => g.group_type = Some(voulu),
        }
    });
    Ok(neuf)
}

/// Montre ou cache le contenu d'un groupe. Ce n'est pas un geste qui s'annule. Quand ses courbes sont montrées, elles sont à la place de son
/// contenu : elles se ferment d'abord, et le groupe reste comme il était.
pub fn ouvrir(doc: &mut Document, id: Id) {
    let avant = doc.clone();
    modifier(doc, id, |g| {
        if std::mem::take(&mut g.automation_open) {
            return;
        }
        if let Genre::Groupe(g) = &mut g.kind {
            g.is_expanded = !g.is_expanded;
        }
    });
    un_groupe_ouvert_par_ligne(doc, &avant);
}
