//! Les temps musicaux d'un clip MIDI, récrits d'un coup.

use crate::{Atelier, Ids, Refus};
use objekat_modele::json::Liste;
use objekat_modele::lecture::phase;
use objekat_modele::midi::{Expression, Note, Sequence};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Genre, Id, Objet};

/// Chaque temps du clip passe par `f`, notes masquées, courbes et expressions comprises. `f` dit où va une noire comptée du début du clip.
pub fn changer_les_noires(o: &mut Objet, f: impl Fn(f64) -> f64) {
    let Genre::Midi(m) = &mut o.kind else { return };
    for n in m.notes.iter_mut() {
        let (a, debut) = (n.start_beat, f(n.start_beat));
        n.length_beats = f(a + n.length_beats) - debut;
        n.start_beat = debut;
        for courbe in [&mut n.bend, &mut n.pressure, &mut n.timbre] {
            courbe.iter_mut().step_by(3).for_each(|t| *t = f(a + *t) - debut);
        }
    }
    m.length_beats = f(m.length_beats);
    o.midi_expressions.iter_mut().flat_map(|e| e.points.iter_mut().step_by(2)).for_each(|t| *t = f(*t));
}

/// Une prise en boucle quitte sa séquence partagée : elle en garde toutes les notes, celles que sa fenêtre cachait comprises.
/// Les autres prises lisent toujours la séquence.
pub fn quitter_la_sequence(o: &mut Objet, sequences: &[Sequence], ids: Ids) {
    let Some(r) = o.midi_sequence.take() else { return };
    let (Some(s), Genre::Midi(m)) = (sequences.iter().find(|s| s.id == r.id), &mut o.kind) else { return };
    let montrees = m.notes.len();
    for n in &s.notes {
        let debut = n.start_beat - r.offset_beats;
        let la = m.notes[..montrees].iter().any(|m| m.pitch == n.pitch && (m.start_beat - debut).abs() < 1e-6);
        if !la {
            let mut n = n.clone();
            (n.id, n.start_beat) = (Some(ids()), debut);
            m.notes.push(n);
        }
    }
    if !s.expressions.rien() {
        o.midi_expressions = s.expressions.clone();
        o.midi_expressions.iter_mut().flat_map(|e| e.points.iter_mut().step_by(2)).for_each(|t| *t -= r.offset_beats);
    }
}

/// Un temps si près de zéro y est.
const RIEN: f64 = 1e-9;

fn decaler(o: &mut Objet, de: f64) {
    if de == 0.0 {
        return;
    }
    if let Genre::Midi(m) = &mut o.kind {
        for n in m.notes.iter_mut() {
            n.start_beat -= de;
            if n.start_beat.abs() < RIEN {
                n.start_beat = 0.0;
            }
        }
    }
    o.midi_expressions.iter_mut().flat_map(|e| e.points.iter_mut().step_by(2)).for_each(|t| *t -= de);
}

/// Les expressions d'une fenêtre `de`, `longueur` de long, comptées depuis son début ; la valeur qui y tenait déjà est à son temps 0.
fn fenetre_des_expressions(e: &Liste<Expression>, de: f64, longueur: f64) -> Liste<Expression> {
    let mut out = e.clone();
    for (x, avant) in out.iter_mut().zip(e.iter()) {
        let points: Vec<(f64, f64)> = avant.points.as_chunks::<2>().0.iter().map(|p| (p[0], p[1])).collect();
        let tenue = points.iter().rfind(|p| p.0 <= de + RIEN).map(|p| (0.0, p.1));
        let apres = points.iter().filter(|p| p.0 > de + RIEN).map(|p| (p.0 - de, p.1));
        x.points = tenue.into_iter().chain(apres).filter(|p| p.0 < longueur).flat_map(|p| [p.0, p.1]).collect();
    }
    out.garder(|e| !e.points.is_empty());
    out
}

/// La fenêtre d'une prise en boucle a bougé, `decale` noires plus loin : elle montre ce que la séquence a là. Rend faux si le clip n'en
/// regarde pas, ou plus : une prise mise en boucle garde ses notes.
pub fn regarder(o: &mut Objet, decale: f64, cadre: &Cadre, sequences: &[Sequence], ids: Ids) -> bool {
    if o.midi_sequence.is_some() && o.boucle().is_some() {
        quitter_la_sequence(o, sequences, ids);
    }
    let Some(r) = o.midi_sequence.as_deref().cloned() else { return false };
    let Some(s) = sequences.iter().find(|s| s.id == r.id) else {
        o.midi_sequence = None;
        return false;
    };
    let (de, longueur) = (r.offset_beats + decale, cadre.noires(o.start_time, o.start_time + o.duration));
    let Genre::Midi(m) = &mut o.kind else { return false };
    let mut notes: Vec<Note> = vec![];
    for n in s.notes.iter().filter(|n| n.start_beat >= de - RIEN && n.start_beat < de + longueur - RIEN) {
        // Un identifiant fait du clip et de la note : rouvrir le bord rend la même.
        let id = n.id.map_or_else(&mut *ids, |n| Id(std::array::from_fn(|i| n.0[i] ^ o.id.0[i])));
        notes.push(Note { id: Some(id), start_beat: (n.start_beat - de).max(0.0), ..n.clone() });
    }
    notes.sort_by(|a, b| a.start_beat.total_cmp(&b.start_beat).then(a.pitch.cmp(&b.pitch)));
    (m.notes, m.length_beats) = (notes.into(), longueur.max(1.0));
    o.midi_expressions = fenetre_des_expressions(&s.expressions, de, longueur);
    o.midi_sequence.iter_mut().for_each(|r| r.offset_beats = de);
    true
}

/// Fait de ce clip le morceau de lui-même entre `lo` et `hi`, en secondes depuis `depart`, son début d'alors. Notes et expressions gardent
/// leur instant ; ce qui sort de la fenêtre est masqué, pas perdu. Une boucle garde son motif en place.
pub fn morceau(o: &mut Objet, depart: f64, lo: f64, hi: Option<f64>, cadre: &Cadre, sequences: &[Sequence], ids: Ids) {
    let noire = |t: f64| cadre.noires(depart, depart + t);
    let boucle = o.boucle();
    if boucle.is_some() {
        quitter_la_sequence(o, sequences, ids);
    }
    let de = noire(lo);
    let Genre::Midi(m) = &mut o.kind else { return };
    let reste = m.length_beats - de;
    let longueur = hi.map_or(reste, |hi| reste.min(noire(hi) - de)).max(0.01);
    m.length_beats = longueur;
    if let Some(r) = &mut o.midi_sequence {
        // Une prise ne garde que sa fenêtre : la séquence a le reste.
        r.offset_beats += de;
        let fin = hi.map_or(f64::INFINITY, noire);
        m.notes.garder(|n| n.start_beat >= de - RIEN && n.start_beat < fin - RIEN);
        let expressions = fenetre_des_expressions(&o.midi_expressions, de, longueur);
        decaler(o, de);
        o.midi_expressions = expressions;
        return;
    }
    let Some((a, b)) = boucle.filter(|(a, b)| lo != 0.0 && b - a > 1e-6) else { return decaler(o, de) };
    let entree = 0.0 - phase(lo - a.min(0.0), b - a);
    decaler(o, noire(a - entree));
    (o.loop_range_start, o.loop_range_end) = (Some(entree), Some(entree + (b - a)));
}

// Réunir

/// Deux noires plus proches n'en sont qu'une : le bruit du passage par les secondes.
const MEME_NOIRE: f64 = 1e-7;

fn decaler_les_notes(notes: &Liste<Note>, de: f64) -> Liste<Note> {
    let mut r = notes.clone();
    for n in r.iter_mut() {
        n.start_beat -= de;
        if n.start_beat.abs() < MEME_NOIRE {
            n.start_beat = 0.0;
        }
    }
    r
}

/// `r` est `g` étendu sur `d` : il en reçoit les notes et les expressions.
pub(crate) fn mettre_bout_a_bout(r: &mut Objet, mut g: Objet, mut d: Objet, cadre: &Cadre, sequences: &[Sequence], ids: Ids) {
    let noires = |t: f64| cadre.noires(g.start_time, t);
    let (ecart, longueur) = (noires(d.start_time), noires(g.start_time + g.duration));
    // Deux fenêtres qui se suivent sur une même séquence en font une plus longue.
    let suite = g.mpe == d.mpe
        && (ecart - longueur).abs() < 1e-4
        && g.midi_sequence.as_ref().zip(d.midi_sequence.as_ref()).is_some_and(|(a, b)| {
            a.id == b.id && (a.offset_beats + ecart - b.offset_beats).abs() < 1e-4 && sequences.iter().any(|s| s.id == a.id)
        });
    if !suite {
        midi_entier(&mut g, d.mpe, sequences, ids);
        midi_entier(&mut d, g.mpe, sequences, ids);
        r.midi_sequence = None;
    }
    r.mpe = g.mpe || d.mpe;
    r.midi_expressions = enchainer_les_expressions(&g.midi_expressions, longueur, &d.midi_expressions, ecart);
    let (Genre::Midi(m), Genre::Midi(a), Genre::Midi(b)) = (&mut r.kind, &g.kind, &d.kind) else { return };
    if suite {
        m.notes = a.notes.clone();
        m.notes.garder(|n| n.start_beat < longueur - MEME_NOIRE);
        m.notes.extend(decaler_les_notes(&b.notes, -ecart).iter().cloned());
        m.length_beats = ecart + b.length_beats;
    } else {
        m.notes = enchainer_les_notes(&a.notes, longueur, &b.notes, ecart);
        m.length_beats = a.length_beats.max(ecart + b.length_beats);
    }
}

/// Le clip avec toutes ses notes. Réuni à un clip MPE, celui qui ne l'est pas perd ses courbes : personne ne les entendait.
fn midi_entier(o: &mut Objet, autre_mpe: bool, sequences: &[Sequence], ids: Ids) {
    quitter_la_sequence(o, sequences, ids);
    if let Genre::Midi(m) = &mut o.kind
        && autre_mpe
        && !o.mpe
    {
        m.notes.iter_mut().for_each(|n| (n.bend, n.pressure, n.timbre) = (vec![], vec![], vec![]));
    }
}

/// Les notes de `a`, `longueur` de long, puis de `b` posé à `ecart`. Ce que la jointure masquait s'en va, ce que masquent les bords
/// extérieurs reste ; une note coupée en deux redevient entière, une autre s'arrête où son clip s'arrêtait.
pub fn enchainer_les_notes(a: &Liste<Note>, longueur: f64, b: &Liste<Note>, ecart: f64) -> Liste<Note> {
    let se_touchent = (ecart - longueur).abs() < 1e-4;
    let mut r = a.clone();
    r.garder(|n| n.start_beat < longueur - MEME_NOIRE);
    for n in r.iter_mut().filter(|n| n.start_beat >= 0.0 && n.start_beat + n.length_beats > longueur + MEME_NOIRE) {
        let moitie = |d: &Note| {
            d.start_beat < 0.0
                && d.pitch == n.pitch
                && d.velocity == n.velocity
                && (d.start_beat + ecart - n.start_beat).abs() < 1e-4
                && (d.length_beats - n.length_beats).abs() < 1e-4
        };
        if !(se_touchent && b.iter().any(moitie)) {
            n.length_beats = (longueur - n.start_beat).max(0.01);
        }
    }
    r.extend(b.iter().filter(|n| n.start_beat >= 0.0).map(|n| Note { start_beat: n.start_beat + ecart, ..n.clone() }));
    r
}

/// L'ordre des expressions, et où l'instrument est au repos ; `None` : son affaire.
fn expression(kind: &str) -> ((i64, i64), Option<f64>) {
    let n = |debut: &str| kind.strip_prefix(debut).and_then(|n| n.parse::<i64>().ok());
    match kind {
        "bend" => ((0, 0), Some(8192.0)),
        "pressure" => ((1, 0), Some(0.0)),
        _ => match (n("cc"), n("poly")) {
            (Some(n), _) => ((2, n), (n == 1 || (64..=69).contains(&n)).then_some(0.0)),
            (_, Some(n)) => ((3, n), Some(0.0)),
            _ => ((4, 0), None),
        },
    }
}

/// Les expressions de `a`, qui finit à `longueur`, puis de `b` posé à `ecart`. Ce que `b` ne reprend pas aussitôt revient au repos.
pub fn enchainer_les_expressions(a: &Liste<Expression>, longueur: f64, b: &Liste<Expression>, ecart: f64) -> Liste<Expression> {
    let mut suite = fenetre_des_expressions(b, 0.0, f64::INFINITY);
    suite.iter_mut().flat_map(|e| e.points.iter_mut().step_by(2)).for_each(|t| *t += ecart);
    let mut r = a.clone();
    for e in suite.iter().filter(|e| a.iter().all(|a| a.kind != e.kind)) {
        r.push(Expression { points: vec![], ..e.clone() });
    }
    for e in r.iter_mut() {
        let apres = suite.iter().find(|s| s.kind == e.kind).map_or(&[][..], |s| &s.points);
        let debut = apres.first().copied().unwrap_or(f64::INFINITY);
        let bout = longueur.min(debut);
        let n = e.points.as_chunks::<2>().0.iter().take_while(|p| p[0] < bout - RIEN).count();
        e.points.truncate(2 * n);
        if let (Some(repos), Some(v)) = (expression(&e.kind).1, e.points.last().copied())
            && v != repos
            && debut > bout + 1e-4
        {
            e.points.extend([bout, repos]);
        }
        let deja = e.points.last().is_some_and(|v| apres.get(1) == Some(v));
        e.points.extend(&apres[if deja { 2 } else { 0 }..]);
    }
    r.garder(|e| !e.points.is_empty());
    r.sort_by_key(|e| expression(&e.kind).0);
    r
}

/// Change les notes d'un clip, bornes tenues. Une note peut commencer avant le bord gauche : elle est masquée. Une prise en boucle quitte
/// d'abord sa séquence.
pub fn changer_les_notes(a: &mut Atelier, id: Id, geste: impl FnOnce(&mut Liste<Note>)) {
    a.avec(id, |o, _, sequences, ids| {
        quitter_la_sequence(o, sequences, ids);
        let Genre::Midi(m) = &mut o.kind else { return };
        geste(&mut m.notes);
        for n in m.notes.iter_mut() {
            (n.pitch, n.velocity) = (n.pitch.clamp(0, 127), n.velocity.clamp(0, 127));
            n.length_beats = n.length_beats.max(0.01);
        }
    });
}

/// Ajoute une note à un clip MIDI ; ce qui sort des bornes y est ramené. Une prise en boucle quitte d'abord sa séquence.
pub fn ajouter_une_note(a: &mut Atelier, id: Id, hauteur: i64, debut: f64, longueur: f64, force: i64) -> Result<Id, Refus> {
    a.doc.trouver(id).filter(|o| o.est_midi()).ok_or(Refus::MidiInconnu(id))?;
    let neuve = (a.ids)();
    a.avec(id, |o, _, sequences, ids| {
        quitter_la_sequence(o, sequences, ids);
        let Genre::Midi(m) = &mut o.kind else { return };
        m.notes.push(Note {
            id: Some(neuve),
            pitch: hauteur.clamp(0, 127),
            start_beat: debut.max(0.0),
            length_beats: longueur.max(0.01),
            velocity: force.clamp(0, 127),
            disabled: false,
            tuning_detached: false,
            bend: vec![],
            pressure: vec![],
            timbre: vec![],
            reste: Default::default(),
        });
    });
    Ok(neuve)
}
