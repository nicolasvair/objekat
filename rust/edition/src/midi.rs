//! Les temps musicaux d'un clip MIDI, récrits d'un coup.

use crate::Ids;
use objekat_modele::midi::Sequence;
use objekat_modele::{Genre, Objet};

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
