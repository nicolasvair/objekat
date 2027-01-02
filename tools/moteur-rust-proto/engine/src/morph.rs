//! Passer d'un moteur à un autre dont le graphe a changé, pendant la lecture. `op_morph_prepare`, à l'avance, sur n'importe quel fil :
//! qui est touché, et les tampons. `op_morph`, à l'horloge du raccord : ni allocation ni verrou, le fil audio s'en sert.
//!
//! La règle : une instance de plugin traite chaque bloc UNE fois. Deux passages, et un délai ou une réverbe rendrait le défaut plus tard.
//! D'où, pour un nœud présent des deux côtés :
//! - il joue la même chose : il continue. Si l'ancien graphe a encore besoin de sa sortie pour s'éteindre, il l'a calculée là-bas, et le neuf la rejoue ;
//! - il a changé et porte un plugin qui reste (SINGLE) : il tourne une fois, et ce qui a changé en lui (source, fenêtre, bout de chaîne) est
//!   fondu sur place, en amont des plugins qui restent ;
//! - il a changé, sans plugin qui reste : l'ancien s'éteint, le neuf monte, chez celui qui les reçoit.
use super::*;

/// Un bout de chaîne qui change, entre un début et une fin communs : `new[p..np]` remplace `old[p..gp]`.
pub struct Mid { pub p: usize, pub np: usize, pub gp: usize, inner: Option<Voices>, buf: Stereo }
/// Le bout est un rack des deux côtés : on descend dans ses voix.
struct Voices { new: Vec<(Option<usize>, Option<Mid>)>, gone: Vec<usize>, buf: Stereo }

pub struct Fade {
    /// Ce que l'ancien envoie encore ici, à éteindre et ajouter au premier bloc (`sides` : déjà éteint).
    pub tail: Stereo, pub sides: Vec<Stereo>,
    pub tmp: Stereo, pub env: Stereo,
    next: i64, pub done: i64,
    /// Durée des fondus de bouts de chaîne et de retards : un bloc de la session, même dans le trajet en direct où un bloc n'en fait que 32.
    pub len: i64,
    /// Durée d'une coupure et de sa réouverture : 5 ms (S-MIX-08), dans le premier bloc.
    pub cut: i64,
    /// Il jouait avant le raccord : il joue encore le temps de s'éteindre, même muet ou hors de sa fenêtre.
    pub lit: bool,
    /// Muet qui change : 1 il le devient, -1 il ne l'est plus.
    pub mute: i32,
    /// Pareil pour la sortie directe seule : muet, ou entendu par ses seuls envois.
    pub quiet: i32,
    /// Un bout de chaîne neuf se tait le temps de sa latence : l'ancien joue jusque-là. `edge` : la même chose pour les arêtes neuves.
    pub wait: i64, pub edge: i64,
    pub old: *const Shared, pub was: usize,
    pub source: bool, pub window: bool, pub mid: Option<Mid>,
}
impl Fade {
    /// Le nœud doit-il tourner à ce bloc, quoi que dise son nouvel état ?
    pub fn holds(&self, pos: i64) -> bool { self.lit && self.next == pos && self.done < self.len }
    /// Le fondu du muet, à la sortie du nœud et de ses envois. `done` est déjà au bloc suivant.
    pub fn hush(&self, way: i32, b: &mut Stereo) {
        let n = b[0].len() as i64;
        if way == 0 || self.done > self.len { return; }
        for c in b { for (i, x) in c.iter_mut().enumerate() { let g = (((self.done - n + i as i64) as f32 + 0.5) / self.cut as f32).min(1.0); *x *= if way > 0 { 1.0 - g } else { g }; } }
    }
    /// Le raccord vaut-il encore à cette horloge ? Un geste de transport qui passe par là l'annule.
    pub fn step(&mut self, pos: i64, n: usize) -> bool {
        if self.done >= self.wait.max(self.edge) + self.len.max(n as i64) { return false; }
        if self.next != pos { self.done = i64::MAX / 2; return false; }
        self.next = pos + n as i64;
        true
    }
}
/// Le gain de ce qui monte, `done` échantillons après le raccord.
pub fn rise(b: &mut Stereo, done: i64, wait: i64, len: i64) {
    let [l, r] = b;
    for i in 0..l.len() { let g = (((done - wait + i as i64) as f32 + 0.5) / len as f32).clamp(0.0, 1.0); l[i] *= g; r[i] *= g; }
}
pub fn fall(b: &mut Stereo) { let n = b[0].len() as f32; for b in b { for (i, x) in b.iter_mut().enumerate() { *x *= 1.0 - (i as f32 + 0.5) / n; } } }
/// Ce qui, passé ensuite dans `fall`, s'éteint en `cut` échantillons.
fn short(b: &mut [f32], cut: i64) { let n = b.len() as f32; for (i, x) in b.iter_mut().enumerate() { let t = i as f32 + 0.5; *x *= (1.0 - t / cut as f32).max(0.0) / (1.0 - t / n); } }
/// `l, r` = eux-mêmes × montée + `old` × descente.
pub fn mix(l: &mut [f32], r: &mut [f32], old: &Stereo, done: i64, wait: i64, len: i64) {
    for i in 0..l.len() { let g = (((done - wait + i as i64) as f32 + 0.5) / len as f32).clamp(0.0, 1.0); l[i] = l[i] * g + old[0][i] * (1.0 - g); r[i] = r[i] * g + old[1][i] * (1.0 - g); }
}

const FADE: i64 = 512;
/// Blocs d'amorçage d'un plugin neuf.
const WARM: usize = 8;
pub const NEW: u8 = 0;      // rien à reprendre
pub const PLAIN: u8 = 1;    // reprend tout, tel quel
pub const REPLAY: u8 = 2;   // idem, un bloc plus loin : ce bloc-ci est déjà calculé
pub const SINGLE: u8 = 3;
pub const DEFER: u8 = 4;    // changé, mais l'ancien a encore besoin de lui : il rejoue ce bloc-ci, et ne change qu'au suivant
pub struct Morph {
    pub class: Vec<u8>, new: Vec<bool>, extra: Vec<bool>,
    /// L'ancien, un second bloc : ce qui s'éteint chez un nœud qui ne change qu'alors.
    again: Vec<bool>,
    /// Notes neuves d'un instrument qui ne change qu'au bloc suivant.
    late: Vec<bool>,
    /// (ancien, neuf) : présents des deux côtés.
    pairs: Vec<(usize, usize)>,
    /// (arête de l'ancien : receveur, rang), receveur neuf, entrée latérale neuve.
    joins: Vec<(usize, usize, usize, Option<usize>)>,
    /// Un clip dont les notes s'en vont, et l'instrument qui les tient.
    orphans: Vec<(usize, usize)>,
    /// Une arête neuve dont la source retardait déjà le même son vers un autre : (receveur neuf, rang), (receveur ancien, rang).
    seeds: Vec<(usize, usize, usize, usize)>,
    /// Un nœud de l'ancien qui devient muet (sa sortie directe, ses envois) : ce qu'il envoyait s'éteint en 5 ms.
    hushed: Vec<(bool, bool)>,
    depth: i64, pure: bool, end: i64,
    /// Des plugins neufs, à amorcer même sans latence : un filtre qui démarre à froid creuse le son quelques millisecondes.
    cold: bool,
}

fn side_order(fx: &[Slot], v: &mut Vec<usize>) { for s in fx { v.extend(s.side); if let Fx::Rack { voices, .. } = &s.fx { for x in voices { side_order(&x.fx, v); } } } }
fn states(fx: &[Slot], v: &mut Vec<u64>) { for s in fx { match &s.fx { Fx::Rack { voices, .. } => for x in voices { states(&x.fx, v); }, Fx::Plugin(_) | Fx::Instrument(..) | Fx::Remote { .. } | Fx::Comp(_) => v.push(s.print), _ => {} } } }
fn shared(a: &[Slot], b: &[Slot]) -> bool { let (mut x, mut y) = (vec![], vec![]); states(a, &mut x); states(b, &mut y); x.iter().any(|p| y.contains(p)) }
fn alike(a: &[Slot], b: &[Slot]) -> bool { a.len() == b.len() && a.iter().zip(b).all(|(x, y)| x.print == y.print) }
/// Ce qui change d'une chaîne à l'autre, et combien de temps le neuf met à parler. `None` : rien.
fn compare(a: &[Slot], b: &[Slot], n: usize) -> (Option<Mid>, i64) {
    let p = a.iter().zip(b).take_while(|(x, y)| x.print == y.print).count();
    let q = a[p..].iter().rev().zip(b[p..].iter().rev()).take_while(|(x, y)| x.print == y.print).count();
    let (np, gp) = (a.len() - q, b.len() - q);
    if p == np && p == gp { return (None, 0); }
    let mut wait: i64 = a[p..np].iter().map(|s| s.lat).sum();
    let mut inner = None;
    if let ([Slot { fx: Fx::Rack { voices: x, .. }, .. }], [Slot { fx: Fx::Rack { voices: y, .. }, .. }]) = (&a[p..np], &b[p..gp]) {
        let mut free: Vec<bool> = vec![true; y.len()];
        let mut to = vec![None; x.len()];
        for exact in [true, false] { for (k, v) in x.iter().enumerate() { if to[k].is_none() {
            to[k] = (0..y.len()).find(|&o| free[o] && if exact { alike(&v.fx, &y[o].fx) } else { shared(&v.fx, &y[o].fx) });
            if let Some(o) = to[k] { free[o] = false; }
        } } }
        if to.iter().any(|t| t.is_some()) {
            wait = 0;
            let len = |d: &Option<Delay>| d.as_ref().map_or(0, |d| d.n as i64);
            let new = x.iter().zip(&to).map(|(v, t)| {
                let Some(o) = *t else { wait = wait.max(v.fx.iter().map(|s| s.lat).sum::<i64>() + len(&v.delay)); return (None, None) };
                let (m, w) = compare(&v.fx, &y[o].fx, n);
                wait = wait.max(w).max(len(&v.delay) - len(&y[o].delay));
                (Some(o), m)
            }).collect();
            inner = Some(Voices { new, gone: (0..y.len()).filter(|&o| free[o]).collect(), buf: stereo(n) });
        }
    }
    (Some(Mid { p, np, gp, inner, buf: stereo(n) }), wait)
}
/// Reprend l'état des effets communs.
pub fn adopt_chain(a: &mut [Slot], b: &[Slot], m: Option<&Mid>, clock: i64) {
    let Some(m) = m else { return adopt_fx(a, b, clock) };
    adopt_fx(&mut a[..m.p], &b[..m.p], clock);
    adopt_fx(&mut a[m.np..], &b[m.gp..], clock);
    if let (Some(v), Fx::Rack { voices: x, .. }, Some(Fx::Rack { voices: y, .. })) = (&m.inner, &mut a[m.p..].first_mut().map(|s| &mut s.fx).unwrap_or(&mut Fx::Mark), b.get(m.p).map(|s| &s.fx)) {
        for (x, (o, m)) in x.iter_mut().zip(&v.new) { if let Some(o) = *o {
            adopt_chain(&mut x.fx, &y[o].fx, m.as_ref(), clock);
            if let (Some(x), Some(y)) = (&mut x.delay, &y[o].delay) { x.adopt(y, clock); }
        } }
    }
}

/// Ce que traverse un bout de chaîne, des deux côtés.
pub struct Pass<'a> { pub folds: &'a [Fold], pub was: &'a [Fold], pub window: Option<&'a Envelope>, pub sides: &'a [Stereo], pub old_sides: &'a [Stereo], pub pos: i64, pub shift: i64, pub notes: &'a [OPMidi], pub done: i64, pub wait: i64, pub len: i64 }
impl Shared {
    /// Le bout qui change, seul. Rend l'horloge à sa sortie.
    #[allow(clippy::too_many_arguments)]
    pub unsafe fn run_mid(&self, old: &Shared, c: &Pass, m: &mut Mid, a: &mut [Slot], b: &mut [Slot], l: &mut [f32], r: &mut [f32], clock: i64, any: &mut bool, lost: &mut bool) -> i64 {
        self.open_mid(old, c, m, b, l, r, clock, any);
        if m.inner.is_some() { return self.run_voices(old, c, m, a, b, l, r, clock, any, lost); }
        let mut some = *any;
        let out = self.run_series(c.folds, c.window, &mut a[m.p..m.np], c.sides, l, r, c.pos, clock, c.notes, &mut some, lost);
        self.close_mid(c, m, l, r, &mut some);
        *any = some;
        out
    }
    /// L'ancien bout, sur la même entrée. À fermer par `close_mid`, une fois le neuf passé.
    #[allow(clippy::too_many_arguments)]
    pub unsafe fn open_mid(&self, old: &Shared, c: &Pass, m: &mut Mid, b: &mut [Slot], l: &[f32], r: &[f32], clock: i64, any: &bool) {
        if m.inner.is_some() { return; }
        let [x, y] = &mut m.buf;
        x.copy_from_slice(l);
        y.copy_from_slice(r);
        let (mut some, mut lost) = (*any, false);
        old.run_series(c.was, c.window, &mut b[m.p..m.gp], c.old_sides, x, y, c.pos, clock + c.shift, c.notes, &mut some, &mut lost);
        if !some { x.fill(0.0); y.fill(0.0); }
    }
    pub fn close_mid(&self, c: &Pass, m: &Mid, l: &mut [f32], r: &mut [f32], any: &mut bool) {
        if m.inner.is_some() { return; }
        if !*any { l.fill(0.0); r.fill(0.0); }
        mix(l, r, &m.buf, c.done, c.wait, c.len);
        *any = true;
    }
    pub fn nested(m: &Mid) -> bool { m.inner.is_some() }
    #[allow(clippy::too_many_arguments)]
    pub unsafe fn run_voices(&self, old: &Shared, c: &Pass, m: &mut Mid, a: &mut [Slot], b: &mut [Slot], l: &mut [f32], r: &mut [f32], clock: i64, any: &mut bool, lost: &mut bool) -> i64 {
        let lat = a[m.p].lat;
        let (Fx::Rack { voices: x, sum: [sl, sr] }, Fx::Rack { voices: y, .. }, Some(v)) = (&mut a[m.p].fx, &mut b[m.p].fx, &mut m.inner) else { unreachable!() };
        sl.fill(0.0);
        sr.fill(0.0);
        for (x, (o, mid)) in x.iter_mut().zip(&mut v.new) {
            let [p, q] = &mut x.buf;
            p.copy_from_slice(l);
            q.copy_from_slice(r);
            let mut some = *any;
            let Some(o) = *o else {
                self.run_series(c.folds, c.window, &mut x.fx, c.sides, p, q, c.pos, clock, c.notes, &mut some, lost);
                through(x.delay.as_mut(), c.pos, some.then_some(&x.buf), &mut v.buf);
                rise(&mut v.buf, c.done, c.wait, c.len);
                add(sl, &v.buf[0]);
                add(sr, &v.buf[1]);
                continue;
            };
            let y = &mut y[o];
            match mid {
                None => { self.run_series(c.folds, c.window, &mut x.fx, c.sides, p, q, c.pos, clock, c.notes, &mut some, lost); }
                Some(mid) => {
                    let at = self.run_series(c.folds, c.window, &mut x.fx[..mid.p], c.sides, p, q, c.pos, clock, c.notes, &mut some, lost);
                    let at = self.run_mid(old, c, mid, &mut x.fx, &mut y.fx, p, q, at, &mut some, lost);
                    self.run_series(c.folds, c.window, &mut x.fx[mid.np..], c.sides, p, q, c.pos, at, c.notes, &mut some, lost);
                }
            }
            let src = some.then_some(&x.buf);
            cross(x.delay.as_mut(), y.delay.as_mut(), c.pos, src, &mut v.buf, &mut m.buf, c.done, c.wait, c.len);
            add(sl, &v.buf[0]);
            add(sr, &v.buf[1]);
        }
        for &o in &v.gone {
            let y = &mut y[o];
            let [p, q] = &mut y.buf;
            p.copy_from_slice(l);
            q.copy_from_slice(r);
            let mut some = *any;
            old.run_series(c.was, c.window, &mut y.fx, c.old_sides, p, q, c.pos, clock + c.shift, c.notes, &mut some, lost);
            through(y.delay.as_mut(), c.pos, some.then_some(&y.buf), &mut m.buf);
            for b in &mut v.buf { b.fill(0.0); }
            let [p, q] = &mut v.buf;
            mix(p, q, &m.buf, c.done, c.wait, c.len);
            add(sl, p);
            add(sr, q);
        }
        l.copy_from_slice(sl);
        r.copy_from_slice(sr);
        *any = true;
        clock - lat
    }
}
/// Une source, retardée ou non, dans un tampon vidé.
unsafe fn through(d: Option<&mut Delay>, pos: i64, src: Option<&Stereo>, out: &mut Stereo) {
    let [a, b] = out;
    a.fill(0.0);
    b.fill(0.0);
    match (d, src) { (Some(d), _) => { d.run(pos, src, [a, b]); } (None, Some(s)) => { a.copy_from_slice(&s[0]); b.copy_from_slice(&s[1]); } _ => {} }
}
/// La même source par deux retards : celui d'avant s'éteint, le neuf monte. De même longueur, il n'y en a qu'un, repris.
#[allow(clippy::too_many_arguments)]
pub unsafe fn cross(new: Option<&mut Delay>, old: Option<&mut Delay>, pos: i64, src: Option<&Stereo>, out: &mut Stereo, tmp: &mut Stereo, done: i64, wait: i64, len: i64) {
    let same = new.as_ref().map_or(0, |d| d.n) == old.as_ref().map_or(0, |d| d.n);
    through(new, pos, src, out);
    if same { return; }
    through(old, pos, src, tmp);
    let [a, b] = out;
    mix(a, b, tmp, done, wait, len);
}

/// Les nœuds à clé, avec leur rang parmi ceux qui ont la même.
fn named(s: &Shared) -> std::collections::HashMap<(i32, usize), usize> {
    let mut count = std::collections::HashMap::new();
    s.key.iter().enumerate().filter(|(_, k)| **k > 0).map(|(i, &k)| { let c = count.entry(k).or_insert(0usize); *c += 1; ((k, *c), i) }).collect()
}

/// À appeler avant que `dst` ne tourne, ses anneaux posés ; `src` peut tourner. Rend le nombre de nœuds touchés ; dans `twice`, combien de nœuds
/// à plugins devront passer deux fois sur un même bloc (la règle du haut, enfreinte).
#[no_mangle]
pub unsafe extern "C" fn op_morph_prepare(dst: *mut Engine, src: *mut Engine, twice: *mut i32) -> i32 {
    let (d, s): (&Shared, &Shared) = (&(*dst).s, &(*src).s);
    let n = d.n;
    let nb = |i: usize| unsafe { &mut *d.nodes[i].get() };
    let so = |i: usize| unsafe { &*s.nodes[i].get() };
    let (kd, ks) = (named(d), named(s));
    let mut to: Vec<Option<usize>> = { let mut v = vec![None; s.shape.len()]; for (k, &j) in &ks { v[j] = kd.get(k).copied().filter(|&i| nb(i).kind == so(j).kind); } v };
    let mut from: Vec<Option<usize>> = { let mut v = vec![None; d.shape.len()]; for (j, i) in to.iter().enumerate() { if let Some(i) = i { v[*i] = Some(j); } } v };
    let pairs: Vec<(usize, usize)> = to.iter().enumerate().filter_map(|(j, i)| i.map(|i| (j, i))).collect();
    // L'entrée latérale `k` d'un nœud, reconnue par son rang dans la chaîne.
    let rank = |fx: &[Slot], k: Option<usize>| k.map(|k| { let mut v = vec![]; side_order(fx, &mut v); v.iter().position(|&z| z == k).unwrap_or(0) });
    let out_print = |nd: &Node, out: usize| if out == 0 { 0 } else { nd.taps[out - 1].print };
    // Les arêtes de l'ancien, par nœud d'où elles partent : un bus en reçoit des milliers, un nœud en donne quelques-unes.
    let mut leaves: Vec<Vec<(usize, usize)>> = vec![vec![]; s.ins.len()];
    for (j, v) in s.ins.iter().enumerate() { for (k, y) in v.iter().enumerate() { leaves[y.0].push((j, k)); } }
    // L'arête de `j`, dans l'ancien, qui est celle-ci dans le neuf.
    let twin = |i: usize, x: &(usize, usize, Option<usize>, i64), j: usize, from: &[Option<usize>]| -> Option<usize> {
        let c = from[x.0]?;
        leaves[c].iter().filter(|l| l.0 == j).map(|l| l.1).find(|&k| { let y = &s.ins[j][k]; out_print(nb(x.0), x.1) == out_print(so(c), y.1) && rank(&nb(i).fx, x.2) == rank(&so(j).fx, y.2) })
    };
    // Une entrée ou un clavier n'ont pas d'avance. Un FEED lit un anneau que l'autre moteur a déjà raccordé.
    let still = |i: usize, j: usize| matches!(nb(i).kind, INPUT | KEYS | FEED) || d.shape[i].lout + d.shape[i].lat == s.shape[j].lout + s.shape[j].lat && d.shape[i].lout == s.shape[j].lout;
    let core: Vec<bool> = (0..from.len()).map(|i| from[i].is_some_and(|j| d.shape[i].print == s.shape[j].print && still(i, j) && alike(&nb(i).fx, &so(j).fx))).collect();
    // Le trajet en direct ne peut ni s'amorcer, ni relire ce que l'ancienne session n'a pas écrit : tout y change sur place.
    let direct = (0..from.len()).any(|i| nb(i).kind == FEED);
    // `same` : même sortie. `single`, voir plus haut ; un anneau, lui, ne sait pas recevoir deux nœuds.
    let (mut same, mut single) = (core.clone(), vec![false; from.len()]);
    for &i in &d.order {
        let Some(j) = from[i] else { continue };
        let mut moved = d.ins[i].len() != s.ins[j].len();
        let mut fed = false;
        for x in &d.ins[i] {
            match twin(i, x, j, &from) { Some(k) => { moved |= !same[x.0] || s.ins[j][k].3 != x.3; fed |= !same[x.0] && (single[x.0] || core[x.0]); } None => moved = true }
        }
        same[i] = core[i] && !moved;
        single[i] = !core[i] && nb(i).kind != MIDI && (fed || direct || i == d.root || !nb(i).ring.is_null() || shared(&nb(i).fx, &so(j).fx));
    }
    // Un nœud dont le mute change est souvent remplacé : c'est par ces paires-là qu'on sait qu'il se tait ou qu'il rouvre.
    let (went, came) = (to.clone(), from.clone());
    for i in 0..from.len() { if let Some(j) = from[i] { if !core[i] && !single[i] { to[j] = None; from[i] = None; } } }
    // Ce que l'ancien calcule encore : ce qui s'en va, les arêtes qui s'en vont, et tout ce qui les nourrit.
    let mut extra: Vec<bool> = to.iter().map(|t| t.is_none()).collect();
    let mut joins = vec![];
    for (i, j) in from.iter().enumerate() {
        let Some(j) = *j else { continue };
        let mut kept = vec![false; s.ins[j].len()];
        for x in &d.ins[i] { if let Some(k) = twin(i, x, j, &from) { kept[k] = true; } }
        for (k, x) in s.ins[j].iter().enumerate() { if !kept[k] {
            extra[x.0] = true;
            let mut a = vec![];
            side_order(&nb(i).fx, &mut a);
            let side = match rank(&so(j).fx, x.2) { None => None, Some(p) => match a.get(p) { Some(&k) => Some(k), None => continue } };
            joins.push((j, k, i, side));
        } }
    }
    // Un anneau que le neuf n'écrit plus (un stem quitte sa sortie de carte) : le trajet en lit encore un bloc, pour l'éteindre. Ou qu'il écrit de plus loin.
    for (j, i) in to.iter().enumerate() { if let Some(i) = *i { extra[j] |= so(j).kind != FEED && !so(j).ring.is_null() && (nb(i).ring.is_null() || d.shape[i].lout > s.shape[j].lout); } }
    for &j in s.order.iter().rev() { if extra[j] { for x in &s.ins[j] { extra[x.0] = true; } } }
    let new: Vec<bool> = from.iter().map(|j| j.is_none()).collect();
    let class: Vec<u8> = (0..from.len()).map(|i| match from[i] { None => NEW, Some(_) if nb(i).kind == FEED => PLAIN /* il relit l'anneau : à une autre avance, ce n'est plus le même bloc */, Some(j) if extra[j] => if same[i] { REPLAY } else { DEFER }, _ if core[i] => PLAIN, _ => SINGLE }).collect();
    let mut again = vec![false; to.len()];
    for &(j, k, i, _) in &joins { if class[i] == DEFER { again[s.ins[j][k].0] = true; } }
    for &j in s.order.iter().rev() { if again[j] { for x in &s.ins[j] { again[x.0] = true; } } }
    let late: Vec<bool> = (0..new.len()).map(|i| { let mut up = i; while up != usize::MAX && nb(up).player.is_none() { up = d.parent[up]; } nb(i).kind == MIDI && up != usize::MAX && class[up] == DEFER && class[i] == NEW }).collect();
    let holds = |fx: &[Slot]| { let mut v = vec![]; states(fx, &mut v); !v.is_empty() };
    *twice = (0..to.len()).filter(|&j| again[j] && to[j].is_some() && holds(&so(j).fx)).count() as i32;

    let mut seeds = vec![];
    for i in 0..new.len() { for (k, x) in d.ins[i].iter().enumerate() {
        let Some(c) = from[x.0].filter(|_| x.3 > 0 && from[i].is_none_or(|j| twin(i, x, j, &from).is_none())) else { continue };
        if let Some((j, q)) = (0..to.len()).find_map(|j| s.ins[j].iter().position(|y| y.0 == c && y.3 >= x.3 && out_print(nb(x.0), x.1) == out_print(so(c), y.1)).map(|q| (j, q))) { seeds.push((i, k, j, q)); }
    } }
    let mut pure = seeds.iter().all(|x| !new[x.0]);        // l'amorçage viderait ces lignes
    let seeded = |i: usize, k: usize| seeds.iter().any(|x| (x.0, x.1) == (i, k));
    // La latence qu'une partie neuve doit traverser. Amorcée d'avance si rien d'ancien n'y entre, sinon attendue.
    let mut deep = vec![0i64; new.len()];
    for &i in &d.order { if new[i] {
        deep[i] = d.shape[i].lat + d.ins[i].iter().enumerate().map(|(k, x)| if new[x.0] { deep[x.0] + x.3 } else if seeded(i, k) { 0 } else { x.3 }).max().unwrap_or(0);
        pure &= deep[i] == 0 || d.ins[i].iter().all(|x| new[x.0]);
    } }
    let shut = |x: &Node| x.muted || x.dry_off;
    // Un groupe muet au-dessus de l'émetteur coupe aussi ses envois : l'arête s'en va, sans que lui soit muet.
    let under = |e: &Shared, mut i: usize| { while i != usize::MAX { if unsafe { (*e.nodes[i].get()).muted } { return true; } i = e.parent[i]; } false };
    let hushed = (0..to.len()).map(|j| went[j].map_or((false, false), |i| (shut(nb(i)) && !shut(so(j)), under(d, i) && !under(s, j)))).collect();
    let mut depth = 0;
    for i in 0..new.len() {
        let Some(j) = from[i] else { continue };
        let nd = nb(i);
        let mut busy = class[i] == SINGLE || class[i] == DEFER || joins.iter().any(|x| x.2 == i);
        let mut fresh = 0;
        for k in 0..nd.edges.len() {
            let x = d.ins[i][k];
            match twin(i, &x, j, &from) {
                Some(q) => if s.ins[j][q].3 != x.3 {
                    let y: &mut Node = &mut *s.nodes[j].get();
                    let e = &mut y.edges[q];
                    nd.edges[k].was = Some(e.delay.as_mut().map_or(std::ptr::null_mut(), |d| d as *mut Delay));
                    fresh = fresh.max(x.3 - s.ins[j][q].3);
                    busy = true;
                },
                None => { nd.edges[k].rise = true; nd.edges[k].quick = came[x.0].is_some_and(|c| if x.1 == 0 { shut(so(c)) && !shut(nb(x.0)) } else { under(s, c) && !under(d, x.0) }); busy = true; depth = depth.max(if new[x.0] { deep[x.0] + x.3 } else if seeded(i, k) { 0 } else { x.3 }); pure &= new[x.0] || x.3 == 0 || seeded(i, k); if class[x.0] >= REPLAY && class[x.0] != SINGLE && x.1 > 0 && !so(from[x.0].unwrap()).taps.iter().any(|t| t.print == nb(x.0).taps[x.1 - 1].print) { fresh = fresh.max(n as i64); } }
            }
        }
        if !busy { continue; }
        let (mid, wait) = compare(&nd.fx, &so(j).fx, n);
        // Des plugins qui changent d'ordre : les deux ordres tournent sur les mêmes instances.
        if let Some(m) = &mid { if m.inner.is_none() && shared(&nd.fx[m.p..m.np], &so(j).fx[m.p..m.gp]) { *twice += 1; } }
        let moved = !core[i] && !still(i, j);
        let differ = d.shape[i].print != s.shape[j].print;
        nd.fade = Some(Box::new(Fade { tail: stereo(n), sides: nd.sides.iter().map(|_| stereo(n)).collect(), tmp: stereo(n), env: stereo(n), next: i64::MIN, done: i64::MAX / 2, len: FADE.max(n as i64), cut: ((0.005 * d.sr) as i64).clamp(1, FADE.max(n as i64)), lit: false, mute: nd.muted as i32 - so(j).muted as i32, quiet: (nd.muted || nd.dry_off) as i32 - (so(j).muted || so(j).dry_off) as i32, wait, edge: fresh, old: s, was: j,
            source: nd.clip.is_some() && (differ || moved), window: nd.env.is_some() && (differ || moved), mid }));
    }
    let mut orphans = vec![];
    for (j, x) in s.shape.iter().enumerate().filter(|(j, _)| so(*j).kind == MIDI) {
        let i = pairs.iter().find(|p| p.0 == j).map(|p| p.1);
        if i.is_some_and(|i| d.shape[i].print == x.print) { continue; }
        let mut up = j;
        while up != usize::MAX && so(up).player.is_none() { up = s.parent[up]; }
        if up != usize::MAX { if let Some(i) = to[up] { if nb(i).player.is_some() { orphans.push((j, i)); nb(i).release.reserve(orphans.len()); } } }
    }
    let cold = (0..new.len()).any(|i| new[i] && holds(&nb(i).fx));
    let count = class.iter().filter(|c| **c == NEW || **c == SINGLE || **c == DEFER).count() + to.iter().filter(|t| t.is_none()).count();
    *d.morph.get() = Some(Box::new(Morph { class, new, extra, again, late, pairs, joins, orphans, seeds, hushed, depth, pure, end: 0, cold }));
    count as i32
}

/// `e` ne se sert plus de l'ancien, qui va être détruit. Un nœud qui dormait au raccord garde son fondu armé à cette horloge : si la session y revient (un départ
/// reprend de l'avance), il irait lire dans l'ancien. `e` ne doit pas tourner.
#[no_mangle]
pub unsafe extern "C" fn op_morph_end(e: *mut Engine) {
    let s: &Shared = &(*e).s;
    for nd in &s.nodes {
        let nd = &mut *nd.get();
        if let Some(f) = &mut nd.fade { (f.next, f.done, f.old) = (i64::MIN, i64::MAX / 2, std::ptr::null()); }
        for x in &mut nd.edges { x.was = None; }
    }
}

/// `dst` prend la suite de `src` à l'horloge `clock`. `prime` : combien de blocs d'amorçage on s'autorise. Ni l'un ni l'autre ne doit tourner.
/// Rend l'horloge jusqu'à laquelle `dst` se sert encore de `src` et de ses plugins.
#[no_mangle]
pub unsafe extern "C" fn op_morph(dst: *mut Engine, src: *mut Engine, clock: i64, prime: i32) -> i64 {
    let (d, s): (&Shared, &Shared) = (&(*dst).s, &(*src).s);
    let Some(m) = &mut *d.morph.get() else { op_adopt(dst, src, clock, 1); return clock };
    let n = d.n;
    let nb = |i: usize| unsafe { &mut *d.nodes[i].get() };
    let so = |i: usize| unsafe { &mut *s.nodes[i].get() };
    let later = |m: &Morph, i: usize| if m.class[i] == DEFER || m.late[i] { clock + n as i64 } else { clock };
    // Où en sont les notes. Un clip inchangé continue, même si son avance a changé.
    let carry = |m: &Morph, at: i64| for &(j, i) in m.pairs.iter().filter(|p| !matches!(m.class[p.1], PLAIN | REPLAY) && later(m, p.1) == at) {
        let start = |e: &Shared, i: usize, nd: &Node| local(e.map.load(Acquire), at + e.shape[i].lout + e.shape[i].lat, n, &nd.folds).first().copied().unwrap_or_default();
        let (a, b) = (nb(i), so(j));
        let (ua, ub) = (start(d, i, a), start(s, j, b));
        if let (Some(x), Some(y)) = (&mut a.notes, &b.notes) { if d.shape[i].print == s.shape[j].print && y.follow.meets(&ub) { x.follow = Follow::at(&ua); x.held = y.held; x.sent = Some(ub.t); } }
        if let (Some(x), Some(y)) = (&mut a.player, &b.player) { let f = if y.follow.meets(&ub) { Follow::at(&ua) } else { Follow::default() }; *x = *y; x.follow = f; }
    };
    let release = |m: &Morph, at: i64| for &(j, i) in m.orphans.iter().filter(|o| later(m, o.1) == at) { let Some(x) = &so(j).notes else { continue }; if !x.held.any() { continue; } let r = &mut nb(i).release; match r.iter_mut().find(|y| y.0 == x.src) { Some(y) => y.1.or(&x.held), None => r.push((x.src, x.held)) } };
    carry(m, clock);
    release(m, clock);
    // Ce que l'ancien anneau n'a pas encore, le neuf l'a.
    for &(j, i) in &m.pairs { let (a, b) = (nb(i), so(j)); if a.kind == FEED && !a.ring.is_null() && d.shape[i].lout == s.shape[j].lout { b.ring = a.ring; } }
    for &(i, k, j, q) in &m.seeds { let (a, b): (&mut Node, &mut Node) = (nb(i), so(j)); if let (Some(x), Some(y)) = (&mut a.edges[k].delay, &b.edges[q].delay) { x.adopt(y, clock); } }
    for i in 0..m.new.len() { if let Some(f) = &mut nb(i).fade { f.lit = s.active[f.was].load(Relaxed); } }
    // L'ancien, un bloc de plus : ce qui s'éteint, et ce qui le nourrit.
    let dump = [std::ptr::null_mut(); 2];
    if m.extra.iter().any(|x| *x) { s.mode.store(EXTRA, Relaxed); s.process(clock, dump, 0, Some(&m.extra)); s.mode.store(NORMAL, Relaxed); }
    // Un nœud écrit son anneau en avance (un stem qui sort sur la carte et sert de clé à un autre, plus en retard) : le neuf a déjà ce bout-là.
    for &(j, i) in &m.pairs { let (a, b) = (nb(i), so(j)); if a.kind != FEED && !a.ring.is_null() && !b.ring.is_null() && a.ring != b.ring { (*a.ring).follow(&*b.ring, clock); } }
    let blocks = if m.pure { ((m.depth as usize).div_ceil(n)).max(if m.cold { WARM } else { 0 }).min(prime as usize) as i64 } else { 0 }.min(clock.max(0) / n as i64);
    let wait = (m.depth - blocks * n as i64).max(0);
    m.end = clock + n as i64;
    for i in 0..m.new.len() { if let Some(f) = &mut nb(i).fade {
        let at = later(m, i);
        (f.next, f.done) = (at, 0);
        f.edge = f.edge.max(wait);
        m.end = m.end.max(at + f.wait.max(f.edge) + f.len + n as i64);
        for b in f.tail.iter_mut().chain(f.sides.iter_mut().flatten()) { b.fill(0.0); }
    } }
    let join = |m: &Morph, at: i64| for &(j, k, i, side) in m.joins.iter().filter(|x| later(m, x.2) == at) {
        let (r, f) = (so(j), nb(i).fade.as_mut().unwrap());
        let e = &mut r.edges[k];
        let y: &Node = &*s.nodes[e.from].get();
        let o = &y.outs[e.out];
        let on = s.active[e.from].load(Relaxed) && !o.silent;
        for b in &mut f.tmp { b.fill(0.0); }
        let [a, b] = &mut f.tmp;
        match &mut e.delay { Some(x) => { x.run(at, on.then_some(&o.buf), [a, b]); } None if on => { add(a, &o.buf[0]); add(b, &o.buf[1]); } None => {} }
        // Le receveur éteindra le tout sur un bloc : une source devenue muette s'éteint en 5 ms, quoi qu'il fasse ensuite.
        let (main, sends) = m.hushed[e.from];
        if if e.out == 0 { main } else { sends } { for b in &mut f.tmp { short(b, f.cut); } }
        for (d, s) in (match side { Some(k) => &mut f.sides[k], None => &mut f.tail }).iter_mut().zip(&f.tmp) { add(d, s); }
    };
    join(m, clock);
    // Ce que les nœuds rejoués ont déjà rendu.
    for &(j, i) in m.pairs.iter().filter(|p| matches!(m.class[p.1], REPLAY | DEFER)) {
        let (a, b) = (nb(i), so(j));
        a.replay = clock;
        let on = s.active[j].load(Relaxed);
        for k in 0..a.outs.len() {
            let q = if k == 0 { Some(0) } else { b.taps.iter().position(|t| t.print == a.taps[k - 1].print).map(|q| q + 1) };
            a.outs[k].silent = true;
            if let Some(q) = q.filter(|_| on) { std::mem::swap(&mut a.outs[k], &mut b.outs[q]); }
        }
        if on { std::mem::swap(&mut a.events, &mut b.events); } else { a.events.v.clear(); }
    }
    // Et ce qui ne change qu'au bloc suivant.
    let next = clock + n as i64;
    carry(m, next);
    release(m, next);
    for i in 0..m.new.len() { if m.late[i] { nb(i).replay = clock; nb(i).events.v.clear(); nb(i).outs[0].silent = true; } }
    if m.again.iter().any(|x| *x) { s.mode.store(EXTRA, Relaxed); s.process(next, dump, 0, Some(&m.again)); s.mode.store(NORMAL, Relaxed); }
    join(m, next);
    for i in 0..m.new.len() { if let Some(f) = &mut nb(i).fade { for b in &mut f.sides { fall(b); } } }
    op_adopt(dst, src, clock, 1);
    // Le neuf, sur les blocs qui précèdent : ses latences se remplissent, ses notes attendent.
    if blocks > 0 && m.new.iter().any(|x| *x) {
        d.mode.store(PRIME, Relaxed);
        for q in (1..=blocks).rev() {
            let at = clock - q * n as i64;
            d.process(at, dump, 0, Some(&m.new));
            for i in 0..m.new.len() {
                if m.new[i] { continue; }
                let nd = nb(i);
                let Some(f) = &mut nd.fade else { continue };
                for e in nd.edges.iter_mut().filter(|e| e.rise && m.new[e.from]) {
                    let Some(x) = &mut e.delay else { continue };
                    let y: &Node = &*d.nodes[e.from].get();
                    let o = &y.outs[e.out];
                    let [a, b] = &mut f.tmp;
                    x.run(at, (d.active[e.from].load(Relaxed) && !o.silent).then_some(&o.buf), [a, b]);
                }
            }
        }
        d.mode.store(NORMAL, Relaxed);
    }
    m.end
}
