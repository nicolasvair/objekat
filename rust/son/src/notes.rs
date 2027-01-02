//! Un clip MIDI, réduit à ce qu'il joue : ses notes, ses expressions et ses courbes MPE en messages, à leur place exacte sur la carte de tempo
//! qu'il suit (S-TMP-01). Une note commencée avant le bord gauche est masquée, une note à cheval sur l'entrée de la boucle part de là ; une
//! expression entre avec sa valeur en cours et sort au repos.

use moteur::api::{OPNote, OPPoint, op_curve_value};
use objekat_modele::accords::{Passage, Reference, Tenue};
use objekat_modele::midi::{Expression, Note};
use objekat_modele::objet::{Accord, Genre, Objet};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Id};
use std::collections::HashMap;
use std::sync::Arc;

const RIEN: f64 = 1e-9;

/// Les noires d'un objet, depuis son bord gauche.
struct Temps<'a> {
    cadre: &'a Cadre,
    debut: f64,
    /// Ce que dure une noire, si le tempo ne varie jamais.
    noire: Option<f64>,
    premiere: f64,
}

impl<'a> Temps<'a> {
    fn de(cadre: &'a Cadre, debut: f64) -> Self {
        Self { cadre, debut, noire: cadre.map.bpm_constant().map(|b| 60.0 / b), premiere: cadre.noire(debut) }
    }

    fn secondes(&self, q: f64) -> f64 {
        self.noire.map_or_else(|| self.cadre.seconde(self.premiere + q) - self.debut, |n| q * n)
    }

    fn noires(&self, s: f64) -> f64 {
        self.noire.map_or_else(|| self.cadre.noire(self.debut + s) - self.premiere, |n| s / n)
    }

    fn ici(&self) -> f64 {
        self.noire.unwrap_or_else(|| 60.0 / self.cadre.map.bpm(self.premiere))
    }
}

fn notes_de(o: &Objet) -> &[Note] {
    if let Genre::Midi(m) = &o.kind { &m.notes } else { &[] }
}

fn boucle(o: &Objet) -> Option<(f64, f64)> {
    o.loop_enabled.then(|| (o.loop_range_start.unwrap_or(0.0), o.loop_range_end.unwrap_or(o.duration)))
}

/// Les points d'une courbe MPE, rangés à plat : temps, valeur, courbure.
fn points(q: &[f64]) -> Vec<OPPoint> {
    let mut v: Vec<OPPoint> = q.as_chunks::<3>().0.iter().map(|p| OPPoint { t: p[0], v: p[1] as f32, c: p[2] as f32 }).collect();
    v.sort_by(|a, b| a.t.total_cmp(&b.t));
    v
}

/// La hauteur d'une note là où elle se met à sonner, en demi-tons.
fn hauteur(n: &Note) -> f64 {
    let v = points(&n.bend);
    let bend = if v.is_empty() { 0.0 } else { unsafe { op_curve_value(v.as_ptr(), v.len() as i32, 0.0) } };
    n.pitch as f64 + f64::from(bend)
}

/// Ce qui dicte les hauteurs du projet, et quand joue ce qui est au-dessus des clips qui suivent.
pub(crate) struct Accords {
    reference: Reference,
    dehors: HashMap<Id, Vec<Passage>>,
}

fn passages(o: &Objet, dehors: &[Passage], boucle: Option<(f64, f64)>) -> Vec<Passage> {
    if o.is_infinite { dehors.to_vec() } else { Passage::a_travers(dehors, o.start_time, o.start_time + o.duration, boucle) }
}

impl Accords {
    /// Nul : aucun clip n'en a besoin.
    pub(crate) fn de(doc: &Document, projet: &Cadre) -> Option<Self> {
        fn voir(liste: &[Arc<Objet>], dehors: &[Passage], cadre: &Cadre, f: &mut impl FnMut(&Objet, &[Passage], &Cadre)) {
            for o in liste {
                f(o, dehors, cadre);
                if !o.enfants().is_empty() {
                    voir(o.enfants(), &passages(o, dehors, boucle(o)), o.own_tempo.as_deref().unwrap_or(cadre), f);
                }
            }
        }
        let (mut suivi, mut dicte) = (false, false);
        doc.items.iter().for_each(|o| {
            o.parcourir(&mut |o| {
                suivi |= o.mpe && o.tuning_role == Some(Accord::Suit);
                dicte |= o.mpe && o.tuning_role == Some(Accord::Reference);
            });
        });
        (suivi && dicte).then_some(())?;
        let (mut tenues, mut suivent) = (vec![], HashMap::new());
        voir(&doc.items, &[Passage::TOUT], projet, &mut |o, dehors, cadre| match o.tuning_role {
            Some(Accord::Reference) if o.mpe => dicter(o, dehors, cadre, &mut tenues),
            Some(Accord::Suit) if o.mpe => _ = suivent.insert(o.id, dehors.to_vec()),
            _ => {}
        });
        Some(Self { reference: Reference::de(&tenues)?, dehors: suivent })
    }

    /// Ce qui s'ajoute au bend de cette note, partie à `t` de la timeline.
    fn lever(&self, n: &Note, t: f64) -> f64 {
        let sienne = hauteur(n);
        if n.tuning_detached { 0.0 } else { self.reference.hauteur(sienne, t) - sienne }
    }
}

/// De combien la référence lève chaque note de ce clip qui suit, la première fois qu'elle joue (M-MID-43).
pub fn soulevements(doc: &Document, o: &Objet, projet: &Cadre, cadre: &Cadre) -> Vec<f64> {
    let notes = notes_de(o);
    let accords = Accords::de(doc, projet);
    let Some((a, dehors)) = accords.as_ref().and_then(|a| Some((a, a.dehors.get(&o.id)?))) else { return vec![0.0; notes.len()] };
    let (temps, la) = (Temps::de(cadre, o.start_time), passages(o, dehors, boucle(o)));
    let un = |n: &Note| {
        let t = o.start_time + temps.secondes(n.start_beat);
        let p = la.iter().find(|p| t + p.decale >= p.de - RIEN && t + p.decale < p.a).or(la.first());
        a.lever(n, t + p.map_or(0.0, |p| p.decale))
    };
    notes.iter().map(un).collect()
}

/// Les notes de la référence telles qu'elles jouent : celles d'une boucle reviennent à chaque tour.
fn dicter(o: &Objet, dehors: &[Passage], cadre: &Cadre, vers: &mut Vec<Tenue>) {
    let (temps, tourne) = (Temps::de(cadre, o.start_time), boucle(o));
    for n in notes_de(o).iter().filter(|n| !n.disabled) {
        let (a, b) = (temps.secondes(n.start_beat), temps.secondes(n.start_beat + n.length_beats));
        let (de, jusqu) = tourne.map_or((a, b), |(entree, sortie)| (a.max(entree), b.min(sortie)));
        if (tourne.is_none() && a < 0.0) || jusqu <= de {
            continue;
        }
        for p in passages(o, dehors, tourne) {
            let (debut, fin) = (p.de.max(o.start_time + de + p.decale), p.a.min(o.start_time + jusqu + p.decale));
            if fin > debut {
                vers.push(Tenue { debut, fin, hauteur: hauteur(n) });
            }
        }
    }
}

/// Ce que le moteur joue d'un clip.
pub struct Partition {
    /// Ses messages, depuis le bord gauche (bouclé : depuis l'entrée). Plusieurs tours, chacun depuis son instant du projet, quand ils ne
    /// sonnent pas pareil : les mêmes messages, au bend près.
    pub tours: Vec<(f64, Arc<[OPNote]>)>,
    /// La période, et où elle en est au bord gauche.
    pub boucle: Option<(f64, f64)>,
}

type Message = [u8; 3];

/// Une note gardée, en noires. `origine` : là d'où comptent ses courbes.
struct Gardee<'a> {
    a: f64,
    b: f64,
    rang: usize,
    origine: f64,
    canal: u8,
    note: &'a Note,
}

/// Le motif : ce qui va de `de` à `a`, en noires.
struct Motif<'a> {
    de: f64,
    a: f64,
    mpe: bool,
    /// Ce que dure une noire au bord gauche : le pas des courbes en vient.
    noire: f64,
    expressions: Vec<(f64, Message)>,
    notes: Vec<Gardee<'a>>,
}

fn octet(x: i64) -> u8 {
    x.clamp(0, 127) as u8
}

fn bend(statut: u8, v: i32) -> Message {
    [statut, (v & 127) as u8, (v >> 7) as u8]
}

fn expression(e: &Expression, de: f64, a: f64, vers: &mut Vec<(f64, Message)>) {
    let k = e.kind.as_str();
    let chiffres: String = k.chars().filter(char::is_ascii_digit).collect();
    let numero = octet(chiffres.parse().unwrap_or(0));
    let statut = match k {
        "bend" => 0xe0,
        "pressure" => 0xd0,
        _ if k.starts_with("cc") => 0xb0,
        _ if k.starts_with("poly") => 0xa0,
        _ => return,
    };
    // Sa valeur au repos ; un contrôleur qui n'est ni une molette ni une pédale n'en a pas.
    let repos = match statut {
        0xe0 => Some(8192),
        0xb0 if numero != 1 && !(64..=69).contains(&numero) => None,
        _ => Some(0),
    };
    let haut = if statut == 0xe0 { 16383 } else { 127 };
    let mut tous: Vec<(f64, i32)> = e.points.as_chunks::<2>().0.iter().map(|p| (p[0], (p[1] as i32).clamp(0, haut))).collect();
    tous.sort_by(|a, b| a.0.total_cmp(&b.0));
    let en_cours = tous.iter().rev().find(|x| x.0 <= de + RIEN).map(|x| (de, x.1));
    let mut v: Vec<(f64, i32)> =
        en_cours.into_iter().chain(tous.iter().copied().filter(|x| x.0 > de + RIEN && x.0 < a)).collect();
    let Some(derniere) = v.last().map(|x| x.1) else { return };
    if let Some(r) = repos.filter(|r| *r != derniere) {
        let fin = de.max(a - 0.002);
        while v.last().is_some_and(|x| x.0 >= fin) {
            v.pop();
        }
        v.push((fin, r));
    }
    vers.extend(v.into_iter().map(|(t, x)| {
        let m = match statut {
            0xe0 => bend(statut, x),
            0xd0 => [statut, x as u8, 0],
            _ => [statut, numero, x as u8],
        };
        (t, m)
    }));
}

/// Les valeurs d'une courbe de note entre `a` et `b` : celle de l'attaque, puis chaque valeur nouvelle, un pas au plus toutes les `pas`.
fn courbe(q: &[f64], (a, b): (f64, f64), pas: f64, repos: f64, chiffrer: impl Fn(f64) -> i32, mut poser: impl FnMut(f64, i32)) {
    let v = points(q);
    let (mut k, mut derniere) = (0, -1);
    let mut lire = |t: f64| {
        while v.get(k).is_some_and(|p| p.t <= t) {
            k += 1;
        }
        let y = match (k.checked_sub(1).map(|i| &v[i]), v.get(k)) {
            (None, None) => repos,
            (None, Some(p)) | (Some(p), None) => f64::from(p.v),
            (Some(p), Some(n)) => {
                let (u, c) = ((t - p.t) / (n.t - p.t), f64::from(p.c));
                let part = match c {
                    c if c >= 1.0 => 0.0,
                    c if c <= -1.0 => f64::from(u8::from(u > 0.0)),
                    c => u * (1.0 - c) / (1.0 + c - 2.0 * c * u),
                };
                f64::from(p.v) + (f64::from(n.v) - f64::from(p.v)) * part
            }
        };
        let x = chiffrer(y);
        if x != derniere {
            derniere = x;
            poser(t, x);
        }
    };
    lire(a);
    let mut t = a;
    for (j, p) in v.iter().enumerate().filter(|_| v.len() > 1) {
        let fin = b.min(p.t);
        if fin <= t {
            continue;
        }
        if let Some(avant) = j.checked_sub(1).map(|i| &v[i]).filter(|q| q.v != p.v) {
            let mut u = t.max(avant.t) + pas;
            while u < fin - pas * 0.5 {
                lire(u);
                u += pas;
            }
        }
        if p.t < b {
            lire(p.t);
        }
        t = fin;
    }
}

impl<'a> Motif<'a> {
    fn de(o: &'a Objet, temps: &Temps, (de, a): (f64, f64), tourne: bool) -> Self {
        let mut expressions = vec![];
        o.midi_expressions.iter().for_each(|e| expression(e, de, a, &mut expressions));
        let garder = |(rang, n): (usize, &'a Note)| {
            let (debut, fin) = (n.start_beat, n.start_beat + n.length_beats);
            let hors = if tourne { debut >= a - RIEN || fin <= de + RIEN } else { debut < 0.0 || debut >= a - 1e-6 };
            let la = if tourne { debut.max(de) } else { debut };
            let gardee = !n.disabled && !hors && fin - la > 1e-5;
            gardee.then_some(Gardee { a: la, b: fin, rang, origine: debut, canal: 0, note: n })
        };
        let mut notes: Vec<Gardee> = notes_de(o).iter().enumerate().filter_map(garder).collect();
        notes.sort_by(|x, y| x.a.total_cmp(&y.a));
        let mut m = Self { de, a, mpe: o.mpe, noire: temps.ici(), expressions, notes };
        if m.mpe {
            m.asseoir();
        }
        m
    }

    /// Chaque note MPE sur le canal qui se tait depuis le plus longtemps : sa fin n'est pas tordue par la suivante. À quinze notes, la plus
    /// ancienne s'arrête.
    fn asseoir(&mut self) {
        let mut sieges = [(-1e300, usize::MAX); 16];
        for i in 0..self.notes.len() {
            let ici = self.notes[i].a;
            let mut c = 1;
            (2..16).for_each(|k| c = if sieges[k].0 < sieges[c].0 { k } else { c });
            if sieges[c].0 > ici + RIEN {
                let debut = |k: usize| self.notes[sieges[k].1].a;
                c = 1;
                (2..16).for_each(|k| c = if debut(k) < debut(c) { k } else { c });
                self.notes[sieges[c].1].b = ici;
            }
            self.notes[i].canal = c as u8;
            sieges[c] = (self.notes[i].b.min(self.a), i);
        }
    }

    /// Ses messages, en noires depuis son début. `lever` : ce qui s'ajoute au bend d'une note, par son rang. `fermer` : rien ne reprend après
    /// lui, chaque note s'éteint elle-même.
    fn messages(&self, lever: &dyn Fn(usize) -> f64, fermer: bool) -> Vec<(f64, Message)> {
        let mut out = self.expressions.clone();
        for (i, x) in self.notes.iter().enumerate() {
            let (n, fin) = (x.note, x.b.min(self.a));
            let (touche, force) = (octet(n.pitch), octet(n.velocity));
            let eteinte = |fin: f64| fermer || fin < self.a;
            if !self.mpe {
                // Celle que la suivante, à la même hauteur, vient recouvrir ne s'éteint pas elle-même.
                let couverte = self.notes[i + 1..].iter().take_while(|y| y.a < x.b).any(|y| octet(y.note.pitch) == touche);
                if couverte || fin > x.a {
                    out.push((x.a, [0x90, touche, force]));
                    if !couverte && eteinte(fin) {
                        out.push((fin, [0x80, touche, 0]));
                    }
                }
                continue;
            }
            if fin <= x.a {
                continue;
            }
            let (c, leve, bornes, pas) = (x.canal, lever(x.rang), (x.a - x.origine, fin - x.origine), 0.003 / self.noire);
            let sept = |y: f64| ((y * 127.0).round() as i32).clamp(0, 127);
            let hauteur = |y: f64| ((8192.0 + (y + leve) / 48.0 * 8192.0).round() as i32).clamp(0, 16383);
            courbe(&n.bend, bornes, pas, 0.0, hauteur, |t, v| out.push((x.origine + t, bend(0xe0 | c, v))));
            courbe(&n.pressure, bornes, pas * 2.0, 0.0, sept, |t, v| out.push((x.origine + t, [0xd0 | c, v as u8, 0])));
            courbe(&n.timbre, bornes, pas * 2.0, 0.5, sept, |t, v| out.push((x.origine + t, [0xb0 | c, 74, v as u8])));
            out.push((x.a, [0x90 | c, touche, force]));
            if eteinte(fin) {
                out.push((fin, [0x80 | c, touche, 0]));
            }
        }
        out.iter_mut().for_each(|m| m.0 -= self.de);
        out
    }

    /// En secondes, et dans l'ordre. Une extinction passe avant l'attaque suivante ; en MPE, avant les valeurs de celle-ci aussi : elles ne
    /// touchent pas la note qui finit.
    fn ranger(&self, messages: Vec<(f64, Message)>, secondes: impl Fn(f64) -> f64) -> Arc<[OPNote]> {
        let rang = |m: &Message| match (m[0] & 0xf0, self.mpe) {
            (0x80, true) => 0,
            (0x80, false) => 1,
            (0x90, _) => 2,
            (_, mpe) => i32::from(mpe),
        };
        let mut v: Vec<OPNote> = messages.into_iter().map(|(q, b)| OPNote { t: secondes(q), b, pad: [0; 5] }).collect();
        v.sort_by(|a, b| a.t.total_cmp(&b.t).then(rang(&a.b).cmp(&rang(&b.b))));
        v.into()
    }
}

impl Partition {
    pub(crate) fn de(o: &Objet, cadre: &Cadre, accords: Option<&Accords>) -> Self {
        let temps = Temps::de(cadre, o.start_time);
        let (entree, sortie) =
            (temps.noires(o.loop_range_start.unwrap_or(0.0)), temps.noires(o.loop_range_end.unwrap_or(o.duration)));
        let (tour, tourne) = (sortie - entree, o.loop_enabled && sortie - entree > 1e-6);
        let bornes = if tourne { (entree, sortie) } else { (0.0, temps.noires(o.duration)) };
        let motif = Motif::de(o, &temps, bornes, tourne);
        let phase = if entree < 0.0 { -entree % tour } else { 0.0 };
        // Son accord, et quand joue ce qui est au-dessus de lui.
        let suivi = accords.and_then(|a| Some((a, a.dehors.get(&o.id).filter(|_| o.mpe)?)));
        let notes = notes_de(o);
        let leves = |de: &dyn Fn(&Note) -> f64| match suivi {
            Some((a, _)) => notes.iter().map(|n| a.lever(n, o.start_time + de(n))).collect::<Vec<f64>>(),
            None => vec![0.0; notes.len()],
        };
        let ici = [Passage::TOUT];
        let passages = |tourne| {
            let siens = suivi.map(|(_, dehors)| passages(o, dehors, boucle(o).filter(|_| tourne)));
            siens.filter(|p| !p.is_empty()).unwrap_or(ici.to_vec())
        };

        if !tourne || temps.noire.is_some() {
            let mut tours: Vec<(f64, Arc<[OPNote]>)> = vec![];
            let mut derniers: Option<Vec<f64>> = None;
            for p in passages(tourne) {
                let l = leves(&|n| temps.secondes(if tourne { n.start_beat.max(entree) } else { n.start_beat }) + p.decale);
                if derniers.as_ref() != Some(&l) {
                    tours.push((p.de, motif.ranger(motif.messages(&|i| l[i], !tourne), |q| temps.secondes(q))));
                    derniers = Some(l);
                }
            }
            return Self { tours, boucle: tourne.then(|| (temps.secondes(tour), temps.secondes(phase))) };
        }
        // Le tempo varie : chaque tour suit celui de son endroit (M-TMP-11). Ils sont écrits l'un après l'autre.
        let fin = temps.noires(o.duration);
        let combien = ((fin + phase) / tour).ceil().clamp(1.0, 20_000.0) as usize;
        let mut tours: Vec<(f64, Arc<[OPNote]>)> = vec![];
        let mut derniers: Option<Vec<Vec<f64>>> = None;
        for p in passages(false) {
            let place = |k: usize, q: f64| q + k as f64 * tour - phase;
            let l: Vec<Vec<f64>> = (0..combien)
                .map(|k| leves(&|n| temps.secondes(place(k, n.start_beat.max(entree) - entree)) + p.decale))
                .collect();
            if derniers.as_ref() != Some(&l) {
                let tous = (0..combien).flat_map(|k| {
                    let m = motif.messages(&|i| l[k][i], true);
                    m.into_iter().map(move |(q, b)| (place(k, q), b))
                });
                tours.push((p.de, motif.ranger(tous.collect(), |q| temps.secondes(q))));
                derniers = Some(l);
            }
        }
        Self { tours, boucle: None }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objekat_modele::tempo::{Carte, Mesure, Point};
    use serde_json::{Value, json};

    const SOL: &str = "00000001-0000-4000-8000-000000000001";

    fn document(items: Value) -> Document {
        let texte = json!({"version": 62, "bpm": 60, "stems": [], "items": items});
        Document::lire(texte.to_string().as_bytes()).unwrap()
    }

    fn clip(debut: f64, duree: f64, notes: &[(i64, f64, f64)], plus: Value) -> Value {
        let notes: Vec<Value> =
            notes.iter().map(|(p, a, l)| json!({"pitch": p, "startBeat": a, "lengthBeats": l, "velocity": 90})).collect();
        let mut o = json!({"id": SOL, "startTime": debut, "duration": duree, "lane": 0, "volume": 0, "pan": 0,
            "kind": {"type": "midiClip", "notes": notes, "lengthBeats": 4}});
        plus.as_object().unwrap().iter().for_each(|(k, v)| o[k] = v.clone());
        o
    }

    fn jouer(o: Value, carte: Carte) -> Partition {
        let doc = document(json!([o]));
        Partition::de(&doc.items[0], &Cadre::new(carte, 0.0), None)
    }

    fn a_soixante(o: Value) -> Partition {
        jouer(o, Carte::simple(60.0, 4, 4))
    }

    /// À la milliseconde.
    fn dits(m: &[OPNote]) -> Vec<(i64, [u8; 3])> {
        m.iter().map(|n| ((n.t * 1000.0).round() as i64, n.b)).collect()
    }

    #[test]
    fn a_note_begun_before_the_clip_is_hidden_and_a_long_one_stops_with_it() {
        let p = a_soixante(clip(3.0, 2.0, &[(60, -0.5, 1.0), (62, 0.5, 9.0), (64, 2.0, 1.0)], json!({})));
        assert_eq!(dits(&p.tours[0].1), [(500, [0x90, 62, 90]), (2000, [0x80, 62, 0])]);
        assert!(p.boucle.is_none());
    }

    #[test]
    fn a_note_covered_by_the_next_one_is_not_cut_by_its_own_end() {
        let p = a_soixante(clip(0.0, 4.0, &[(60, 0.0, 1.0), (60, 0.5, 1.0)], json!({})));
        assert_eq!(dits(&p.tours[0].1), [(0, [0x90, 60, 90]), (500, [0x90, 60, 90]), (1500, [0x80, 60, 0])]);
    }

    #[test]
    fn a_loop_cuts_its_pattern_at_both_ends() {
        let reglage = json!({"loopEnabled": true, "loopRangeStart": 1.0, "loopRangeEnd": 2.0});
        let p = a_soixante(clip(0.0, 5.0, &[(60, 0.5, 1.0), (62, 1.25, 4.0), (64, 2.0, 1.0)], reglage));
        // Celle qui passe le bout ne s'éteint pas elle-même : le tour suivant le fait.
        assert_eq!(dits(&p.tours[0].1), [(0, [0x90, 60, 90]), (250, [0x90, 62, 90]), (500, [0x80, 60, 0])]);
        assert_eq!(p.boucle, Some((1.0, 0.0)));
    }

    #[test]
    fn an_expression_enters_at_its_value_and_leaves_at_rest() {
        let e = json!({"midiExpressions": [{"kind": "cc1", "points": [-1, 20, 1, 100]}, {"kind": "cc7", "points": [0, 80]}]});
        let p = a_soixante(clip(0.0, 2.0, &[], e));
        assert_eq!(dits(&p.tours[0].1), [(0, [0xb0, 1, 20]), (0, [0xb0, 7, 80]), (1000, [0xb0, 1, 100]), (1998, [0xb0, 1, 0])]);
    }

    #[test]
    fn mpe_notes_have_a_channel_each_and_the_oldest_gives_way() {
        let notes: Vec<_> = (0..16).map(|k| (40 + k, k as f64 * 0.1, 9.0)).collect();
        let p = a_soixante(clip(0.0, 8.0, &notes, json!({"mpe": true})));
        let touches: Vec<_> =
            p.tours[0].1.iter().filter(|m| m.b[0] & 0xe0 == 0x80).map(|m| ((m.t * 10.0).round(), m.b)).collect();
        assert_eq!(touches[14], (14.0, [0x9f, 54, 90]));
        assert_eq!(touches[15..17], [(15.0, [0x81, 40, 0]), (15.0, [0x91, 55, 90])]);
    }

    #[test]
    fn notes_follow_a_ramp_and_each_turn_its_own_place() {
        let carte = Carte::new(vec![Point::new(0.0, 60.0), Point::new(8.0, 120.0)], vec![Mesure::new(0.0, 4, 4)]);
        let p = jouer(clip(0.0, 5.0, &[(60, 0.0, 1.0), (62, 4.0, 1.0)], json!({})), carte.clone());
        let attaques: Vec<f64> = p.tours[0].1.iter().filter(|m| m.b[0] == 0x90).map(|m| m.t).collect();
        assert!((attaques[1] - carte.seconde(4.0)).abs() < 1e-9 && attaques[1] < 4.0, "{attaques:?}");
        // Une boucle d'une noire : les tours raccourcissent avec le tempo (M-TMP-11).
        let noire = carte.seconde(1.0);
        let tour = json!({"loopEnabled": true, "loopRangeStart": 0.0, "loopRangeEnd": noire});
        let p = jouer(clip(0.0, 5.0, &[(60, 0.0, 0.5)], tour), carte.clone());
        let attaques: Vec<f64> = p.tours[0].1.iter().filter(|m| m.b[0] == 0x90).map(|m| m.t).collect();
        assert!(p.boucle.is_none() && attaques.len() > 5);
        attaques.iter().enumerate().for_each(|(k, t)| assert!((t - carte.seconde(k as f64)).abs() < 1e-9, "turn {k}: {t}"));
    }

    #[test]
    fn a_clip_that_follows_takes_the_chord_of_each_turn() {
        let accord = |h: f64| json!({"pitch": 60, "startBeat": h, "lengthBeats": 2, "bend": [0, 0.1 + h * 0.1, 0]});
        let dicte = json!({"id": "00000002-0000-4000-8000-000000000002", "startTime": 0, "duration": 4, "lane": 0, "volume": 0, "pan": 0, "mpe": true,
            "tuningRole": "reference", "kind": {"type": "midiClip", "notes": [accord(0.0), accord(2.0)], "lengthBeats": 4}});
        let tour = json!({"mpe": true, "tuningRole": "follows", "loopEnabled": true, "loopRangeStart": 0.0, "loopRangeEnd": 1.0});
        let doc = document(json!([dicte, clip(0.0, 4.0, &[(72, 0.0, 0.5)], tour)]));
        let projet = Cadre::new(Carte::simple(60.0, 4, 4), 0.0);
        let accords = Accords::de(&doc, &projet);
        let p = Partition::de(&doc.items[1], &projet, accords.as_ref());
        let hauteur = |m: &[OPNote]| m.iter().find(|m| m.b[0] & 0xf0 == 0xe0).map(|m| i32::from(m.b[1]) | i32::from(m.b[2]) << 7);
        let voulu = |x: f64| Some((8192.0 + x / 48.0 * 8192.0).round() as i32);
        // Deux tours sur chaque accord : seul le premier de chacun est écrit.
        assert_eq!(p.tours.iter().map(|(t, m)| (*t, hauteur(m))).collect::<Vec<_>>(), [(0.0, voulu(0.1)), (2.0, voulu(0.3))]);
    }
}
