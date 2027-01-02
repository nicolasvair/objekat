//! Ce qui suit le tempo (docs/spec/modele/tempo.md).
//!
//! Les notes d'un clip se comptent en noires depuis son début, tout le reste en secondes. Quand la carte change, ou l'endroit :
//! - grille en mesures, les secondes suivent les noires : [`replacer`] ;
//! - grille en secondes, les noires suivent les secondes : [`recompter`].

use crate::arbre::{chemin, decaler_le_contenu, modifier, refaire};
use crate::bords::{DUREE_MIN, finir_a, serrer_les_fondus};
use crate::midi::{changer_les_noires, quitter_la_sequence};
use crate::{Ids, Refus};
use objekat_modele::courbes::Commentaire;
use objekat_modele::document::Grille;
use objekat_modele::midi::Sequence;
use objekat_modele::tempo::{Cadre, Carte};
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::BTreeMap;
use std::sync::Arc;

// Ce que suit un objet (M-TMP-01)

pub fn cadre_du_projet(doc: &Document) -> Cadre {
    Cadre::new(doc.carte(), 0.0)
}

/// Ce que suit l'objet `id` : le tempo du groupe le plus proche au-dessus de lui qui en a un, sinon celui du projet.
pub fn cadre_de(doc: &Document, id: Id) -> Cadre {
    let chemin = chemin(doc, id);
    let dessus = &chemin[..chemin.len().saturating_sub(1)];
    dessus.iter().rev().find_map(|g| g.own_tempo.as_deref().cloned()).unwrap_or_else(|| cadre_du_projet(doc))
}

/// Ce que suit le contenu du groupe `id`.
pub fn cadre_dans(doc: &Document, id: Id) -> Cadre {
    doc.trouver(id).and_then(|g| g.own_tempo.as_deref().cloned()).unwrap_or_else(|| cadre_de(doc, id))
}

// La carte du projet

/// Le projet sur une autre carte (M-TMP-06 à 09). Une mesure changée ne déplace rien (M-TMP-05).
pub fn changer_la_carte(depart: &Document, carte: Carte, ids: Ids) -> Document {
    let mut doc = depart.clone();
    let avant = depart.carte();
    if carte == avant {
        return doc;
    }
    let meme_tempo = carte.points() == avant.points();
    let (de, vers) = (Cadre::new(avant, 0.0), Cadre::new(carte.clone(), 0.0));
    doc.regler_carte(carte);
    if meme_tempo {
        return doc;
    }
    if doc.grid_mode == Grille::Temps {
        refaire(&mut doc.items, |o| recompter(o, &de, &vers, 0.0, &depart.midi_sequences, ids));
        return doc;
    }
    let place = |t: f64| vers.seconde(de.noire(t));
    replacer_la_liste(&mut doc.items, &place);
    for m in doc.marker_lanes.iter_mut().flat_map(|r| r.markers.iter_mut()) {
        let debut = place(m.time);
        if m.duration > 0.0 {
            m.duration = place(m.time + m.duration) - debut;
        }
        m.time = debut;
    }
    replacer_les_commentaires(&mut doc.comments, &place);
    doc
}

// Le tempo d'un groupe

pub fn groupe(doc: &Document, id: Id) -> Result<&Objet, Refus> {
    doc.trouver(id).filter(|o| o.est_groupe()).ok_or(Refus::GroupeInconnu(id))
}

/// Un groupe qui peut avoir son tempo.
pub fn groupe_reglable(doc: &Document, id: Id) -> Result<&Objet, Refus> {
    let g = groupe(doc, id)?;
    if g.est_bus_infini() { Err(Refus::TempoSurInfini) } else { Ok(g) }
}

fn propre(g: &Objet) -> Result<&Cadre, Refus> {
    g.own_tempo.as_deref().ok_or(Refus::PasDeTempoPropre)
}

/// Donne à un groupe la carte qu'il suivait : rien ne bouge (M-TMP-13).
pub fn donner_son_tempo(doc: &Document, id: Id) -> Result<Document, Refus> {
    let g = groupe_reglable(doc, id)?;
    let mut doc = doc.clone();
    if g.own_tempo.is_none() {
        let cadre = Arc::new(cadre_de(&doc, id).depuis(g.start_time));
        modifier(&mut doc, id, |g| g.own_tempo = Some(cadre));
    }
    Ok(doc)
}

/// Le remet sur la carte du dessus (M-TMP-14).
pub fn retirer_son_tempo(doc: &Document, id: Id, ids: Ids) -> Result<Document, Refus> {
    let g = groupe_reglable(doc, id)?;
    let Ok(propre) = propre(g) else { return Ok(doc.clone()) };
    let dessus = cadre_de(doc, id);
    let mut nu = Objet { own_tempo: None, ..g.clone() };
    nu = if doc.grid_mode == Grille::Bpm {
        let ecart = dessus.noire(g.start_time) - propre.noire(g.start_time);
        replacer(&nu, &|t| dessus.seconde(propre.noire(t) + ecart))
    } else {
        recompter(&nu, propre, &dessus, 0.0, &doc.midi_sequences, ids)
    };
    let mut doc = doc.clone();
    modifier(&mut doc, id, |g| *g = nu);
    Ok(doc)
}

/// Le groupe sur une autre carte à lui : son contenu suit, son début ne bouge pas.
pub fn changer_la_carte_du_groupe(depart: &Document, id: Id, carte: Carte, ids: Ids) -> Result<Document, Refus> {
    let g = groupe_reglable(depart, id)?;
    let de = propre(g)?;
    let mut doc = depart.clone();
    let mut vers = Cadre { map: carte, ..de.clone() };
    if vers.map.points() == de.map.points() {
        modifier(&mut doc, id, |g| g.own_tempo = Some(Arc::new(vers)));
        return Ok(doc);
    }
    let nu = Objet { own_tempo: None, ..g.clone() };
    let mut pose = if doc.grid_mode == Grille::Bpm {
        // La noire de son début y reste.
        vers.origin = g.start_time - vers.map.seconde(de.noire(g.start_time));
        replacer(&nu, &|t| vers.seconde(de.noire(t)))
    } else {
        recompter(&nu, de, &vers, 0.0, &doc.midi_sequences, ids)
    };
    pose.own_tempo = Some(Arc::new(vers));
    modifier(&mut doc, id, |g| *g = pose);
    Ok(doc)
}

// Les secondes suivent les noires

fn replacer_les_commentaires(liste: &mut [Commentaire], place: &dyn Fn(f64) -> f64) {
    for c in liste {
        let debut = place(c.start_time);
        c.duration = (place(c.start_time + c.duration) - debut).max(DUREE_MIN);
        c.start_time = debut;
    }
}

/// Un son qui déborderait alors sur l'objet suivant de sa ligne est rogné là (M-TMP-21) ; un chevauchement d'avant n'est pas allongé.
fn replacer_la_liste(liste: &mut [Arc<Objet>], place: &dyn Fn(f64) -> f64) {
    let avant = liste.to_vec();
    refaire(liste, |o| replacer(o, place));
    let mut lignes: BTreeMap<i64, Vec<usize>> = BTreeMap::new();
    for (i, o) in avant.iter().enumerate().filter(|(_, o)| !o.est_bus_infini()) {
        lignes.entry(o.lane).or_default().push(i);
    }
    for mut ligne in lignes.into_values() {
        ligne.sort_by(|a, b| avant[*a].start_time.total_cmp(&avant[*b].start_time));
        for v in ligne.windows(2) {
            let (i, s) = (v[0], v[1]);
            let (o, suivant) = (&avant[i], &avant[s]);
            if o.clip().is_none() || o.est_image() || suivant.start_time <= o.start_time {
                continue;
            }
            let commun = (o.start_time + o.duration - suivant.start_time).max(0.0);
            let place = liste[s].start_time + commun - liste[i].start_time;
            if liste[i].duration > place + 1e-6 {
                finir_a(Arc::make_mut(&mut liste[i]), place);
            }
        }
    }
}

/// L'objet posé à nouveau, `place` disant où va chaque instant. Un clip MIDI, un aux et un groupe emmènent leur longueur, leurs courbes,
/// leurs marqueurs et leur boucle ; un son garde sa durée ; une image ne bouge pas (M-TMP-06).
pub fn replacer(o: &Objet, place: &dyn Fn(f64) -> f64) -> Objet {
    let mut r = o.clone();
    if o.est_image() {
        return r;
    }
    let (avant, fin) = (o.start_time, o.start_time + o.duration);
    let debut = place(avant);
    r.start_time = debut;
    if o.est_groupe() && o.own_tempo.is_some() {
        decaler_le_contenu(&mut r, debut - avant); // d'un bloc (M-TMP-09)
        return r;
    }
    let mut nouvelle_fin = place(fin);
    match &mut r.kind {
        Genre::Clip(_) | Genre::Inconnu(_) => return r,
        Genre::Midi(_) | Genre::Aux(_) => {}
        Genre::Groupe(g) => {
            let bout = |l: &[Arc<Objet>]| l.iter().map(|o| o.start_time + o.duration).reduce(f64::max);
            let epousait = bout(&g.children).is_some_and(|b| (fin - b).abs() <= 0.001);
            replacer_la_liste(&mut g.children, place);
            // Une fenêtre qui épousait son contenu l'épouse encore : un son y a gardé sa durée.
            if let (true, Some(b)) = (epousait, bout(&g.children)) {
                nouvelle_fin = b;
            }
            replacer_les_commentaires(&mut r.comments, place);
        }
    }
    r.duration = (nouvelle_fin - debut).max(DUREE_MIN);
    for borne in [&mut r.loop_range_start, &mut r.loop_range_end].into_iter().flatten() {
        *borne = place(avant + *borne) - debut;
    }
    let (origine, nouvelle) = (o.origine_des_courbes(), r.origine_des_courbes());
    for p in r.automation.iter_mut().flat_map(|c| c.points.iter_mut()) {
        p.t = place(origine + p.t) - nouvelle;
    }
    for m in r.markers.iter_mut() {
        let depuis = place(avant + m.time);
        if m.duration > 0.0 {
            m.duration = place(avant + m.time + m.duration) - depuis;
        }
        m.time = depuis - debut;
    }
    serrer_les_fondus(&mut r); // plus court, il peut ne plus les contenir (M-CRB-14)
    r
}

// Les noires suivent les secondes

/// L'objet et son contenu, comptés dans `de`, lus dans `vers` : chaque note garde son instant (M-TMP-08). `deplace` : l'objet est déjà
/// posé d'autant plus loin que là où il a été compté.
pub fn recompter(o: &Objet, de: &Cadre, vers: &Cadre, deplace: f64, sequences: &[Sequence], ids: Ids) -> Objet {
    let mut r = o.clone();
    if de.meme_tempo(vers) || (de == vers && deplace == 0.0) {
        return r;
    }
    match &mut r.kind {
        Genre::Midi(_) => {
            quitter_la_sequence(&mut r, sequences, ids);
            let (avant, ici) = (o.start_time - deplace, o.start_time);
            changer_les_noires(&mut r, |q| vers.noires(ici, ici + de.apres(avant, q) - avant));
        }
        // Un groupe qui a son tempo l'emporte avec lui.
        Genre::Groupe(g) if o.own_tempo.is_none() => {
            refaire(&mut g.children, |e| recompter(e, de, vers, deplace, sequences, ids));
        }
        _ => {}
    }
    r
}
