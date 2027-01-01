//! Le dessin, calqué sur celui de l'app : mêmes valeurs, mêmes couches, dans le même ordre
//! (`TimelineView.plainBlocksCanvas`, `GroupBlocksCanvas`, `WaveformDrawing`, `MidiNotesDrawing`, `TimeRulerView`).
//! Son coût suit ce qui est MONTRÉ : lignes, blocs et colonnes visibles.
use super::look::{Ink, Look, Weight, wants_light_ink};
use super::symbols::Symbol;
use super::{Gesture, rect_at};
use crate::grid::{self, Kind as Step};
use crate::layout::{Entry, GAP, Layout, View};
use crate::model::*;
use crate::snap::Landing;
use crate::wave::{Peaks, Wave, WaveStore};
use eframe::egui::{
    Align2, Color32, CornerRadius, Mesh, Painter, Pos2, Rect, Shape, Stroke, StrokeKind, Ui, epaint::TextShape, pos2,
    text::LayoutJob, vec2,
};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

/// Arrondi d'un groupe ou d'un aux ; d'un clip.
const ROUND: f64 = 20.0;
const SQUARE: f64 = 4.0;

pub struct Scene<'a> {
    pub project: &'a Project,
    pub look: &'a Look,
    pub open: &'a HashSet<Id>,
    pub selection: &'a HashSet<Id>,
    pub layout: &'a Layout,
    pub view: View,
    pub gesture: Option<&'a Gesture>,
    pub caret: (f64, i32),
}

/// Un bloc tel qu'il est montré : à sa place, ou là où la main le tient.
struct Block<'a> {
    o: &'a Object,
    e: &'a Entry,
    /// Bord gauche et largeur exacts, même loin hors de l'écran.
    x: f64,
    w: f64,
    y: f64,
    selected: bool,
    stem: Ink,
    /// La couleur propre de l'objet, sinon celle du stem : contour et damier.
    own: Ink,
    missing: bool,
}

struct Pen<'a> {
    p: Painter,
    o: Pos2,
    width: f64,
    view: View,
    h: f64,
    look: &'a Look,
    stems: &'a [Stem],
    beat: f64,
}

/// Dessine tout ; rend le nombre de blocs montrés.
pub fn timeline(ui: &Ui, ruler: Rect, lanes: Rect, s: Scene<'_>, waves: &mut WaveStore) -> usize {
    let v = s.view;
    let width = f64::from(lanes.width());
    let pen = Pen {
        p: ui.painter().with_clip_rect(lanes),
        o: lanes.min,
        width,
        view: v,
        h: v.block_h(),
        look: s.look,
        stems: &s.project.stems,
        beat: 60.0 / s.project.tempo,
    };
    let rows = v.row(0.0)..v.row(f64::from(lanes.height())) + 1;
    pen.ground(&s, rows.clone(), f64::from(lanes.height()));

    let mut shown = pen.visible(&s, rows.clone());
    // Un sélectionné passe au-dessus de ses voisins.
    shown.sort_by_key(|b| b.selected);
    let count = shown.len();
    for b in &mut shown {
        b.missing = pen.request(b.o, waves);
    }
    let is_group = |b: &&Block<'_>| b.o.children().is_some();
    let (buses, blocks): (Vec<_>, Vec<_>) = shown.into_iter().partition(|b| b.o.infinite);
    let clips = || blocks.iter().filter(|b| !is_group(b));
    let groups = || blocks.iter().filter(is_group);

    for b in &buses {
        pen.bus(b, waves);
    }
    clips().chain(groups()).for_each(|b| pen.background(b));
    clips().for_each(|b| pen.content(b, waves));
    groups().for_each(|b| pen.composite(b, b.x, b.w, ROUND, waves));
    clips().for_each(|b| pen.overlay(b, false));
    clips().filter(|b| b.o.consolidated).for_each(|b| pen.ring(b));
    groups().for_each(|b| pen.overlay(b, s.open.contains(&b.o.id)));

    pen.masks(&s, rows);
    pen.marks(&s, f64::from(lanes.height()));
    pen.ruler(ui, ruler, &s);
    count
}

/// Le décalage d'une entrée transportée, elle-même ou par un groupe au-dessus d'elle.
fn carried(layout: &Layout, e: &Entry, moving: &HashMap<Id, (f64, i32)>) -> Option<(f64, i32)> {
    let mut at = Some(e);
    while let Some(e) = at {
        if let Some(m) = moving.get(&e.obj.id) {
            return Some(*m);
        }
        at = e.parent.and_then(|p| layout.get(p));
    }
    None
}

fn round(o: &Object) -> f64 {
    if matches!(o.kind, Kind::Group(_) | Kind::Aux) { ROUND } else { SQUARE }
}

fn gain(db: f64) -> f64 {
    if db <= -96.0 { 0.0 } else { 10f64.powf(db / 20.0) }
}

impl<'a> Pen<'a> {
    fn rect(&self, x: f64, w: f64, y: f64, h: f64) -> Rect {
        // Ramené juste hors champ : un bloc de plusieurs heures garderait mal ses pixels en `f32`.
        let (a, b) = (x.max(-60.0), (x + w).min(self.width + 60.0));
        rect_at(self.o, (a, b.max(a)), (y, y + h))
    }

    fn fill(&self, x0: f64, x1: f64, y: f64, h: f64, ink: Ink) {
        let (a, b) = (x0.max(-1.0), x1.min(self.width + 1.0));
        if b > a && h > 0.0 {
            self.p.rect_filled(rect_at(self.o, (a, b), (y, y + h)), 0.0, ink.c());
        }
    }

    fn at(&self, x: f64, y: f64) -> Pos2 {
        self.o + vec2(x as f32, y as f32)
    }

    fn stem(&self, o: &Object) -> Ink {
        self.look.rgb(self.stems.get(o.stem).map_or(STEM_COLORS[0], |s| s.color))
    }

    fn own(&self, o: &Object) -> Ink {
        o.color.map_or_else(|| self.stem(o), |c| self.look.rgb(c))
    }

    // --- Sous les blocs ---

    fn ground(&self, s: &Scene<'_>, rows: std::ops::Range<i32>, height: f64) {
        let sys = &self.look.system;
        let step = self.view.row_h;
        let editing = self.look.sys(sys.editing);
        self.fill(-1.0, self.width + 1.0, 0.0, height, editing);
        let even = Ink::BLACK.alpha(0.02);
        for row in rows.clone().filter(|r| r % 2 == 0) {
            self.fill(-1.0, self.width + 1.0, self.view.y(row), step, even);
        }

        // Les bandes des groupes ouverts ; plus marquées quand on y travaille.
        let mut focus: Vec<i32> =
            s.selection.iter().filter_map(|id| s.layout.get(*id)).map(|e| e.row).collect();
        focus.push(s.caret.1);
        let bands: Vec<_> = s
            .layout
            .entries
            .iter()
            .filter(|e| e.span > 0)
            .map(|e| {
                let lanes = e.row + 1..e.row + e.span + 1;
                let inside = focus.iter().any(|r| lanes.contains(r));
                (e, lanes, self.own(&e.obj), inside)
            })
            .collect();
        for (e, lanes, color, inside) in &bands {
            if lanes.start > rows.end || lanes.end < rows.start {
                continue;
            }
            let (x0, x1) = if e.obj.infinite {
                (-1.0, self.width + 1.0)
            } else {
                (self.view.x(e.obj.start), self.view.x(e.obj.end()))
            };
            let (top, h) = (self.view.y(lanes.start), f64::from(e.span) * step);
            self.fill(-1.0, self.width + 1.0, top, h, color.alpha(if *inside { 0.22 } else { 0.11 }));
            let border = color.alpha(if *inside { 0.8 } else { 0.35 });
            self.fill(-1.0, x0, top, 1.0, border);
            self.fill(x1, self.width + 1.0, top, 1.0, border);
            self.fill(-1.0, self.width + 1.0, top + h - 1.0, 1.0, border);
            // La bande remonte sous le bloc, jusqu'à ses coins arrondis.
            let (ry, rh) = (top - GAP - ROUND, GAP + ROUND);
            self.fill(x0, x1, ry, rh, editing);
            if lanes.start % 2 == 0 {
                self.fill(x0, x1, ry, rh, even);
            }
            for (_, other, c, inside) in &bands {
                if other.contains(&lanes.start) {
                    self.fill(x0, x1, ry, rh, c.alpha(if *inside { 0.22 } else { 0.11 }));
                }
            }
            let plus = self.at(self.view.x((e.obj.start + e.obj.end()) / 2.0), self.view.y(lanes.end - 1) + self.h / 2.0);
            let f = self.look.text(64.0, Weight::Light, self.look.sys(sys.gray).alpha(0.45));
            let g = self.p.layout_job(LayoutJob::single_section("+".into(), f));
            self.p.galley(plus - g.size() / 2.0, g, Color32::WHITE);
        }

        let p = s.project;
        if p.snap || p.grid_in_bars {
            for l in grid::levels(self.view.pps, p.grid_in_bars, p.tempo, p.beats_per_bar) {
                let ink = Stroke::new(0.5, self.look.sys(sys.primary).alpha(l.opacity).c());
                for x in self.lines(l.step) {
                    let line = [self.at(x, 0.0), self.at(x, height)];
                    if p.snap {
                        self.p.line_segment(line, ink);
                    } else {
                        self.p.extend(Shape::dashed_line(&line, ink, 2.0, 3.0));
                    }
                }
            }
        }
    }

    /// Les abscisses visibles des multiples de `step` secondes.
    fn lines(&self, step: f64) -> impl Iterator<Item = f64> + use<> {
        let view = self.view;
        let first = (view.t0 / step).floor().max(0.0) as i64;
        let count = (self.width / (step * view.pps)) as i64 + 2;
        (first..first + count).map(move |k| view.x(k as f64 * step))
    }

    /// Hors de la fenêtre d'un groupe ouvert, ses lignes sont voilées.
    fn masks(&self, s: &Scene<'_>, rows: std::ops::Range<i32>) {
        let veil = Ink::BLACK.alpha(0.28);
        for e in s.layout.entries.iter().filter(|e| e.span > 0 && !e.obj.infinite) {
            if e.row + 1 < rows.end && e.row + e.span >= rows.start {
                let (y, h) = (self.view.y(e.row + 1), f64::from(e.span) * self.view.row_h);
                let o = match s.gesture {
                    Some(Gesture::Trim { preview: Some((o, _)), .. }) if o.id == e.obj.id => o,
                    _ => &e.obj,
                };
                self.fill(-1.0, self.view.x(o.start), y, h, veil);
                self.fill(self.view.x(o.end()), self.width + 1.0, y, h, veil);
            }
        }
    }

    // --- Quels blocs, et où ---

    fn visible(&self, s: &Scene<'a>, rows: std::ops::Range<i32>) -> Vec<Block<'a>> {
        let moving: HashMap<Id, (f64, i32)> = match s.gesture {
            Some(Gesture::Move { plan: Some(plan), .. }) => plan
                .drops
                .iter()
                .filter_map(|d| Some((d.id, (plan.dt, d.row - s.layout.get(d.id)?.row))))
                .collect(),
            _ => HashMap::new(),
        };
        let trimmed = match s.gesture {
            Some(Gesture::Trim { preview: Some((o, _)), .. }) => Some(o),
            _ => None,
        };
        let mut out = vec![];
        let mut add = |e: &'a Entry, o: &'a Object, dt: f64, row: i32| {
            let (x, w) = if o.infinite {
                (3.0, (self.width - 6.0).max(80.0))
            } else {
                (self.view.x(o.start + dt), (o.duration * self.view.pps).max(2.0))
            };
            if x < self.width + 2.0 && x + w > -2.0 {
                let (stem, own) = (self.stem(o), self.own(o));
                let selected = s.selection.contains(&o.id);
                out.push(Block { o, e, x, w, y: self.view.y(row), selected, stem, own, missing: false });
            }
        };
        let layout: &'a Layout = s.layout;
        for e in layout.in_rows(rows.clone()) {
            if moving.is_empty() || carried(layout, e, &moving).is_none() {
                add(e, trimmed.filter(|t| t.id == e.obj.id).unwrap_or(&e.obj), 0.0, e.row);
            }
        }
        if !moving.is_empty() {
            for e in &layout.entries {
                if let Some((dt, dr)) = carried(layout, e, &moving)
                    && rows.contains(&(e.row + dr))
                {
                    add(e, &e.obj, if e.obj.infinite { 0.0 } else { dt }, e.row + dr);
                }
            }
        }
        out
    }

    /// Demande les sons du bloc ; dit s'il en manque un.
    fn request(&self, o: &Object, waves: &mut WaveStore) -> bool {
        match &o.kind {
            Kind::Clip(c) if !o.picture => matches!(waves.get(&c.path), Wave::Failed(_)),
            Kind::Group(children) => {
                // Tous, même après le premier manquant : chacun doit être demandé.
                let mut missing = false;
                for c in children {
                    missing |= self.request(c, waves);
                }
                missing
            }
            _ => false,
        }
    }

    // --- Un bloc ---

    /// Fond blanc teinté, et contour. Un objet qui a sa couleur la porte en haut, sur un cinquième.
    fn background(&self, b: &Block<'_>) {
        let r = self.rect(b.x, b.w, b.y, self.h);
        let radius = (round(b.o).min(b.w / 2.0).min(self.h / 2.0)) as u8;
        let body = b.stem.alpha(if b.selected { 0.55 } else { 0.30 }).on_white().c();
        if b.o.color.is_some() {
            let cut = r.top() + (self.h * 0.20).max(3.0).min(self.h) as f32;
            let (top, rest) = r.split_top_bottom_at_y(cut);
            let band = b.own.alpha(if b.selected { 0.85 } else { 0.60 }).on_white().c();
            self.p.rect_filled(top, CornerRadius { nw: radius, ne: radius, sw: 0, se: 0 }, band);
            self.p.rect_filled(rest, CornerRadius { nw: 0, ne: 0, sw: radius, se: radius }, body);
        } else {
            self.p.rect_filled(r, CornerRadius::same(radius), body);
        }
        let group = b.o.children().is_some();
        let (width, kind) = if group { (2.0, StrokeKind::Inside) } else { (1.5, StrokeKind::Middle) };
        let strength = match (b.selected, group) {
            (true, _) => 0.9,
            (_, true) => 0.5,
            _ => 0.3,
        };
        self.p.rect_stroke(r, CornerRadius::same(radius), Stroke::new(width, b.own.alpha(strength).c()), kind);
    }

    fn content(&self, b: &Block<'_>, waves: &mut WaveStore) {
        let (o, gray) = (b.o, self.look.sys(self.look.system.gray));
        match &o.kind {
            Kind::Aux => self.tiles(b.x, b.w, b.y, b.own.alpha(0.7)),
            Kind::Midi { notes, origin } => {
                let Some(range) = pitches(o, notes, *origin, self.beat) else { return };
                let ink = if o.muted { (0.30, b.stem) } else { (0.55, b.stem) };
                self.notes(o, notes, *origin, range, (b.x, 0.0, b.w), b.y, ink, 0.0, SQUARE, b.x, b.w);
            }
            Kind::Clip(c) if !o.picture && b.w >= 3.0 => {
                let Wave::Ready(peaks) = waves.get(&c.path) else { return };
                let (ink, line) = if b.e.silent { (gray.alpha(0.45), gray) } else { (b.stem.alpha(if b.selected { 1.0 } else { 0.95 }), b.stem) };
                self.wave(b, &peaks, ink, line);
                let Some((read, c)) = o.reading().zip(Some(c)) else { return };
                if let Some(lap) = read.lap {
                    let ink = if b.selected { line.alpha(0.6) } else { Ink::BLACK.alpha(0.35) };
                    let (from, step) = (lap.x_in.min(0.0) / c.speed, lap.length / c.speed);
                    self.laps(from, step, o.duration, b, ink);
                }
            }
            _ => {}
        }
    }

    /// Les reprises d'une boucle, en pointillé.
    fn laps(&self, from: f64, step: f64, duration: f64, b: &Block<'_>, ink: Ink) {
        if step * self.view.pps < 1.0 {
            return;
        }
        let first = ((-b.x / self.view.pps - from) / step).ceil().max(0.0) as i64;
        for k in first..first + (self.width / (step * self.view.pps)) as i64 + 2 {
            let t = from + k as f64 * step;
            if t > 0.02 && t < duration - 0.02 {
                let x = b.x + t * self.view.pps;
                let line = [self.at(x, b.y), self.at(x, b.y + self.h)];
                self.p.extend(Shape::dashed_line(&line, Stroke::new(1.0, ink.c()), 3.0, 2.0));
            }
        }
    }

    /// Ce qui est montré est ce qui sort : volume, fondus, vitesse, inversion, boucle. Une colonne par point, comptée
    /// depuis le bord du bloc : la forme ne tremble pas quand on défile.
    fn wave(&self, b: &Block<'_>, peaks: &Peaks, ink: Ink, line: Ink) {
        let Some(read) = b.o.reading() else { return };
        let (from, to) = ((-b.x - 2.0).max(0.0) as i64, b.w.min(self.width - b.x + 2.0) as i64);
        if to <= from {
            return;
        }
        let pps = self.view.pps;
        let volume = gain(b.o.volume_db);
        let pair = peaks.lanes() == 2;
        let lanes = if pair && b.o.channels != Channels::Sum { 2 } else { 1 };
        let h = self.h / f64::from(lanes);
        for lane in 0..lanes {
            let top = b.y + f64::from(lane) * h;
            self.ribbon((from, to), b.x, top, h, ink, (b.x, b.w, b.y, SQUARE), |i| {
                let t = i as f64 / pps;
                let (x, y) = read.span(t, t + 1.0 / pps);
                let e = match (pair, b.o.channels) {
                    (false, _) => peaks.envelope(0, x, y),
                    (_, Channels::Both) => peaks.envelope(lane as usize, x, y),
                    (_, Channels::Left) => peaks.envelope(0, x, y),
                    (_, Channels::Right) => peaks.envelope(1, x, y),
                    (_, Channels::Sum) => peaks
                        .envelope(0, x, y)
                        .zip(peaks.envelope(1, x, y))
                        .map(|(l, r)| ((l.0 + r.0) / 2.0, (l.1 + r.1) / 2.0)),
                };
                let (lo, hi) = e.unwrap_or((0.0, 0.0));
                let g = volume * b.o.fade_gain(t.min(b.o.duration));
                (f64::from(lo) * g, f64::from(hi) * g)
            });
        }
        if lanes == 2 {
            let y = b.y + h;
            let l = [self.at(b.x + from as f64, y), self.at(b.x + to as f64, y)];
            self.p.line_segment(l, Stroke::new(1.0, line.alpha(0.35).c()));
        }
    }

    /// Une enveloppe remplie : deux sommets par colonne. `frame` : le bloc (x, largeur, y, arrondi) qui la découpe.
    #[allow(clippy::too_many_arguments)]
    fn ribbon(
        &self, (from, to): (i64, i64), x0: f64, top: f64, h: f64, ink: Ink, frame: (f64, f64, f64, f64),
        mut column: impl FnMut(i64) -> (f64, f64),
    ) {
        let (mid, color) = (top + h / 2.0, ink.c());
        let (fx, fw, fy, radius) = frame;
        let mut mesh = Mesh::default();
        mesh.vertices.reserve((to - from + 1) as usize * 2);
        mesh.indices.reserve((to - from + 1) as usize * 6);
        for i in from..=to {
            let (lo, hi) = column(i);
            let x = x0 + i as f64;
            // Dans un coin arrondi, la hauteur disponible diminue.
            let edge = (x - fx).min(fx + fw - x).max(0.0);
            let cut = if edge < radius { radius - (radius * radius - (radius - edge).powi(2)).sqrt() } else { 0.0 };
            let (a, b) = (top.max(fy + cut), (top + h).min(fy + self.h - cut).max(top));
            let y = |v: f64| (mid - v * h / 2.0).clamp(a.min(b), b.max(a));
            mesh.colored_vertex(self.at(x, y(hi)), color);
            mesh.colored_vertex(self.at(x, y(lo)), color);
            if i > from {
                let k = mesh.vertices.len() as u32 - 2;
                mesh.add_triangle(k - 2, k - 1, k);
                mesh.add_triangle(k - 1, k, k + 1);
            }
        }
        self.p.add(Shape::mesh(mesh));
    }

    /// Les notes d'un clip. `place` : (x du clip, début de la fenêtre, fin) ; les bornes sont relatives à `x0`.
    #[allow(clippy::too_many_arguments)]
    fn notes(
        &self, o: &Object, notes: &[Note], origin: f64, range: (u8, u8), (x, lo, hi): (f64, f64, f64), y0: f64,
        (base, ink): (f64, Ink), x_shift: f64, radius: f64, fx: f64, fw: f64,
    ) {
        let (lo_p, hi_p) = (i32::from(range.0) - 1, i32::from(range.1) + 1);
        let span = (hi_p - lo_p).max(8);
        let top = hi_p + (span - (hi_p - lo_p)) / 2;
        let margin = self.h * 0.10;
        let row = (self.h - 2.0 * margin).max(1.0) / f64::from(span + 1);
        let h = (row - 1.0).max(1.5);
        let gray = self.look.sys(self.look.system.gray).alpha(0.35);
        let per_beat = self.beat * self.view.pps;
        let period = o.loop_range.map(|(a, b)| ((b - a) * self.view.pps, a, b)).filter(|p| p.0 > 0.5);
        let mut thin = Mesh::default();
        for n in notes {
            let at = (n.start - origin) * self.beat;
            let w = (n.length * per_beat).max(1.5);
            let (first, step, turns) = match period {
                Some((p, a, b)) => {
                    if at < a - 1e-6 || at >= b - 1e-6 {
                        continue;
                    }
                    let base = (at - a.max(0.0)) * self.view.pps;
                    (base, p, ((hi - lo) / p).ceil() as i64 + 1)
                }
                None => (at * self.view.pps, 1.0, 0),
            };
            let skip = if period.is_some() { ((lo.max(-x - x_shift - w) - first) / step).floor().max(0.0) as i64 } else { 0 };
            for k in skip..=skip + turns {
                let nx = first + k as f64 * step;
                if nx < lo - 1e-3 {
                    continue;
                }
                if nx >= hi || x + x_shift + nx > self.width {
                    break;
                }
                let w = w.min(hi - nx);
                let sx = x + x_shift + nx;
                if sx + w < 0.0 {
                    continue;
                }
                let y = y0 + margin + f64::from(top - i32::from(n.pitch)) * row;
                let color = if n.disabled { gray } else { ink.alpha(base + 0.40 * f64::from(n.velocity) / 127.0) };
                let r = rect_at(self.o, (sx, sx + w), (y, y + h));
                // Les coins arrondis du bloc : une note qui commence dedans est à peine rognée, on l'écarte du bord.
                let edge = (sx - fx).min(fx + fw - sx);
                if edge < 1.0 && radius > SQUARE && (y - y0 < radius / 2.0 || y0 + self.h - y < radius / 2.0) {
                    continue;
                }
                let soft = (h / 2.0).min(2.0);
                if w < 4.0 || soft < 1.0 {
                    thin.add_colored_rect(r, color.c());
                } else {
                    self.p.rect_filled(r, soft as f32, color.c());
                }
            }
        }
        if !thin.is_empty() {
            self.p.add(Shape::mesh(thin));
        }
    }

    /// Le damier d'un aux : il reçoit, il n'a pas de son à lui.
    fn tiles(&self, x: f64, w: f64, y: f64, ink: Ink) {
        const TILE: f64 = 30.0;
        let frame = self.rect(x, w, y, self.h);
        let mut row = 0;
        while f64::from(row) * TILE + TILE / 2.0 - 10.0 < self.h {
            let stagger = if row % 2 == 0 { 0.0 } else { TILE / 2.0 };
            let first = ((-x - 30.0) / TILE).floor().max(0.0) as i64;
            for i in first..first + (self.width / TILE) as i64 + 4 {
                let cx = TILE / 2.0 + stagger + i as f64 * TILE;
                if cx - 10.0 < w {
                    let at = self.at(x + cx, y + TILE / 2.0 + f64::from(row) * TILE);
                    self.symbol((Symbol::Receive, 17, Weight::Regular), at, Align2::CENTER_CENTER, ink, frame);
                }
            }
            row += 1;
        }
    }

    /// Un symbole posé par `anchor`, rogné par `frame`. Rend sa largeur.
    fn symbol(&self, (s, size, w): (Symbol, u8, Weight), at: Pos2, anchor: Align2, ink: Ink, frame: Rect) -> f64 {
        let (uv, size) = self.look.atlas.place(s, size, w);
        let r = anchor.anchor_size(at, size);
        let cut = r.intersect(frame);
        if cut.is_positive() && uv.is_positive() {
            let map = |p: Pos2| uv.min + (p - r.min) / size * uv.size();
            let mut mesh = Mesh::with_texture(self.look.atlas.texture.id());
            mesh.add_rect_with_uv(cut, Rect::from_min_max(map(cut.min), map(cut.max)), ink.c());
            self.p.add(Shape::mesh(mesh));
        }
        f64::from(size.x)
    }

    // --- Un groupe replié ou ouvert : tout son contenu superposé, dans la couleur de SON stem ---

    fn composite(&self, b: &Block<'_>, bx: f64, bw: f64, radius: f64, waves: &mut WaveStore) {
        let Kind::Group(children) = &b.o.kind else { return };
        let pps = self.view.pps;
        // Secondes depuis le bord gauche du bloc montré.
        let seen = ((-bx - 2.0).max(0.0) / pps, (self.width - bx + 2.0).min(bw) / pps);
        let start = if b.o.infinite { self.view.t(bx) } else { b.o.start };
        let root = Mod { o: b.o, start, whole: b.o.infinite };
        let mut found = Found::default();
        let window = (0.0, bw / pps);
        let pattern = b.o.loop_range.filter(|(a, b)| b - a > 0.02);
        expand_loop(children, start, 0.0, 0.0, window, pattern, &[root], seen, &mut found);

        let gray = self.look.sys(self.look.system.gray);
        let ink = if b.o.muted { gray.alpha(0.4) } else { b.stem.alpha(0.55) };
        for c in &found.clips {
            let Kind::Clip(clip) = &c.o.kind else { continue };
            let (Wave::Ready(peaks), Some(read)) = (waves.get(&clip.path), c.o.reading()) else { continue };
            let from = (c.lo.max(seen.0) * pps) as i64;
            let to = (c.hi.min(seen.1) * pps) as i64;
            if to <= from {
                continue;
            }
            let rel = c.o.start - start + c.shift;
            self.ribbon((from, to), bx, b.y, self.h, ink, (bx, bw, b.y, radius), |i| {
                let t = i as f64 / pps;
                let (x, y) = read.span(t - rel, t - rel + 1.0 / pps);
                let (lo, hi) = peaks.merged(x, y).unwrap_or((0.0, 0.0));
                let g: f64 = c.mods.iter().map(|m| m.at(start + t)).product();
                (f64::from(lo) * g, f64::from(hi) * g)
            });
        }
        if let Some(range) = group_pitches(children, self.beat) {
            let ink = if b.o.muted { (0.30, gray) } else { (0.55, b.stem) };
            for m in &found.midi {
                let Kind::Midi { notes, origin } = &m.o.kind else { continue };
                let rel = (m.o.start - start + m.shift) * pps;
                let window = (bx, m.lo * pps - rel, m.hi * pps - rel);
                let on: Vec<Note> = notes.iter().filter(|n| !n.disabled).copied().collect();
                self.notes(m.o, &on, *origin, range, window, b.y, ink, rel, radius, bx, bw);
            }
        }
        if let Some((a, e)) = pattern {
            self.laps(a.min(0.0), e - a, b.o.duration, b, b.stem.alpha(0.5));
        }
    }

    // --- Par-dessus : fondus, bornes de boucle, voile du muet, nom ---

    fn overlay(&self, b: &Block<'_>, open: bool) {
        self.fades(b);
        let group = b.o.children().is_some();
        let midi = matches!(b.o.kind, Kind::Midi { .. });
        if (group || midi || b.selected) && b.o.loop_range.is_some() {
            self.grips(b);
        }
        if b.e.silent {
            let radius = round(b.o).min(b.w / 2.0).min(self.h / 2.0) as f32;
            self.p.rect_filled(self.rect(b.x, b.w, b.y, self.h), radius, Ink::BLACK.alpha(0.38).c());
        }
        if b.w <= if group { 30.0 } else { 10.0 } {
            return;
        }
        let light = b.o.color.is_some_and(|c| wants_light_ink(c, if b.selected { 0.85 } else { 0.60 }));
        let ink = if light { Ink::WHITE } else { Ink::BLACK };
        let chevron = group && b.w >= 60.0;
        let right = b.x + if chevron { b.w - 22.0 } else { b.w };
        // 5 points après le fondu d'entrée, ou 8 ; puis le nom suit le bord de l'écran.
        let natural = b.x + (b.o.fade_in * self.view.pps + 5.0).max(8.0).min((b.w - 36.0).max(8.0));
        let sticks = 6.0 > natural && b.w >= 40.0;
        let x = if sticks { 6.0 } else { natural };
        if !sticks || right - x >= 12.0 {
            let meta = b.w >= if group { 80.0 } else { 60.0 };
            let mute = !group && b.o.muted && b.w >= 30.0;
            let symbol = match &b.o.kind {
                _ if b.o.consolidated => Symbol::WaveformCircle,
                Kind::Group(_) => Symbol::Folder,
                Kind::Aux => Symbol::Receive,
                Kind::Midi { .. } => Symbol::Keys,
                Kind::Clip(_) => Symbol::Waveform,
            };
            self.label(b, (symbol, 11), x, b.y + 4.0, right, ink, meta, mute);
        }
        if chevron {
            let s = if open { Symbol::Down } else { Symbol::Right };
            let at = self.at(b.x + b.w - 6.0, b.y + 11.0);
            self.symbol((s, 9, Weight::Semibold), at, Align2::RIGHT_CENTER, ink.alpha(0.5), self.p.clip_rect());
        }
    }

    /// Symbole, nom, résumé : une seule ligne, coupée net au bord du bloc.
    #[allow(clippy::too_many_arguments)]
    fn label(&self, b: &Block<'_>, (symbol, size): (Symbol, u8), x: f64, y: f64, right: f64, ink: Ink, meta: bool, mute: bool) {
        let red = self.look.sys(self.look.system.red);
        let (name_ink, weight) = if b.missing { (red, Weight::Bold) } else { (ink, Weight::Medium) };
        let mut job = LayoutJob::default();
        job.wrap.max_width = f32::INFINITY;
        job.append(&b.e.name, 0.0, self.look.text(12.0, weight, name_ink));
        let meta = if meta { b.o.meta() } else { String::new() };
        if !meta.is_empty() {
            job.append(&format!(" {meta}"), 0.0, self.look.text(9.0, Weight::Regular, ink.alpha(0.5)));
        }
        if mute {
            job.append(" MUTE", 0.0, self.look.text(9.0, Weight::Bold, red));
        }
        let frame = rect_at(self.o, (x.min(right), right), (b.y, b.y + self.h)).intersect(self.p.clip_rect());
        let galley = self.p.layout_job(job);
        // Un symbole est centré sur les majuscules, dont la ligne de base est à 11,4 points du haut.
        let middle = self.at(x, y + 11.4 - 4.2);
        // Un aux ou un MIDI muet de fichier manquant n'existe pas : seuls ces symboles ont une version grasse.
        let bold = b.missing && matches!(symbol, Symbol::Waveform | Symbol::WaveformCircle | Symbol::Folder);
        let key = (symbol, size, if bold { Weight::Bold } else { Weight::Medium });
        let w = self.symbol(key, middle, Align2::LEFT_CENTER, name_ink, frame);
        let at = self.at(x + w + 3.3, y);
        let p = if at.x + galley.size().x > frame.right() || at.x < frame.left() {
            self.p.with_clip_rect(frame)
        } else {
            self.p.clone()
        };
        if b.missing {
            // Le halo blanc : le rouge seul se perd sur un bloc rouge ou saumon.
            for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                let mut halo = TextShape::new(at + vec2(dx, dy), galley.clone(), Color32::WHITE);
                halo.override_text_color = Some(Ink::WHITE.alpha(0.6).c());
                p.add(halo);
            }
        }
        p.galley(at, galley, Color32::BLACK);
    }

    /// Le voile couvre ce que le fondu enlève : son bord bas EST la courbe.
    fn fades(&self, b: &Block<'_>) {
        let ink = Ink::BLACK.alpha(0.30).c();
        for (length, curve, out) in
            [(b.o.fade_in, b.o.fade_in_curve, false), (b.o.fade_out, b.o.fade_out_curve, true)]
        {
            let full = length * self.view.pps;
            let w = full.min(b.w);
            if w <= 0.0 {
                continue;
            }
            let (x0, x1) = if out { (b.x + b.w - w, b.x + b.w) } else { (b.x, b.x + w) };
            let (from, to) = (x0.max(-2.0), x1.min(self.width + 2.0));
            if to <= from {
                continue;
            }
            let steps = (to - from).round().clamp(2.0, 512.0) as u32;
            let mut mesh = Mesh::default();
            for i in 0..=steps {
                let x = from + (to - from) * f64::from(i) / f64::from(steps);
                let progress = if out { (x1 - x) / w } else { (x - x0) / w };
                mesh.colored_vertex(self.at(x, b.y), ink);
                mesh.colored_vertex(self.at(x, b.y + self.h * (1.0 - curve.gain(progress))), ink);
                if i > 0 {
                    let k = i * 2;
                    mesh.add_triangle(k - 2, k - 1, k);
                    mesh.add_triangle(k - 1, k, k + 1);
                }
            }
            self.p.add(Shape::mesh(mesh));
        }
    }

    fn grips(&self, b: &Block<'_>) {
        let Some((mut a, mut z)) = b.o.loop_range else { return };
        // Le premier tour qui commence dans le bloc.
        if a < 0.0 {
            let shift = (-a / (z - a)).ceil() * (z - a);
            (a, z) = (a + shift, z + shift);
        }
        let ink = self.look.sys(self.look.system.accent).c();
        for (t, side) in [(a, 1.0), (z, -1.0)] {
            let px = t * self.view.pps;
            if (-0.5..=b.w + 0.5).contains(&px) {
                let x = b.x + px.clamp(0.0, b.w);
                self.p.rect_filled(rect_at(self.o, (x - 0.75, x + 0.75), (b.y, b.y + self.h)), 0.0, ink);
                let flag = vec![self.at(x, b.y), self.at(x + 6.0 * side, b.y), self.at(x, b.y + 8.0)];
                self.p.add(Shape::convex_polygon(flag, ink, Stroke::NONE));
            }
        }
    }

    /// L'anneau d'un consolidé.
    fn ring(&self, b: &Block<'_>) {
        let ink = self.look.sys(self.look.system.purple).alpha(if b.selected { 0.95 } else { 0.6 });
        let radius = round(b.o).min(b.w / 2.0).min(self.h / 2.0) as f32;
        self.p.rect_stroke(self.rect(b.x, b.w, b.y, self.h), radius, Stroke::new(1.5, ink.c()), StrokeKind::Inside);
    }

    /// Un bus infini : une bande posée sur l'écran, qui ne défile pas.
    fn bus(&self, b: &Block<'_>, waves: &mut WaveStore) {
        let (r, color) = (self.rect(b.x, b.w, b.y, self.h), b.own);
        let radius = CornerRadius::same(ROUND.min(self.h / 2.0) as u8);
        self.p.rect_filled(r, radius, color.alpha(if b.selected { 0.55 } else { 0.30 }).on_white().c());
        let border = color.alpha(if b.selected { 0.9 } else { 0.5 });
        self.p.rect_stroke(r, radius, Stroke::new(1.5, border.c()), StrokeKind::Inside);
        self.composite(b, b.x, b.w, ROUND, waves);
        if matches!(b.o.kind, Kind::Aux) {
            self.tiles(b.x, b.w, b.y, color.alpha(0.7));
        }
        if b.e.silent {
            self.p.rect_filled(r, radius, Ink::BLACK.alpha(0.38).c());
        }
        let y = b.y + 4.0;
        let mut x = b.x + 12.0;
        let middle = |x: f64| self.at(x, y + 11.4 - 4.2);
        x += 5.0 + self.symbol((Symbol::Infinity, 10, Weight::Bold), middle(x), Align2::LEFT_CENTER, color.alpha(0.9), r);
        let group = b.o.children().is_some();
        if group {
            let folder = (Symbol::Folder, 10, Weight::Medium);
            x += 5.0 + self.symbol(folder, middle(x), Align2::LEFT_CENTER, color.alpha(0.85), r);
        }
        let symbol = if group { Symbol::Folder } else { Symbol::Receive };
        self.label(b, (symbol, 12), x, y, b.x + b.w - 12.0, Ink::BLACK, false, b.o.muted);
    }

    // --- Repères ---

    fn marks(&self, s: &Scene<'_>, height: f64) {
        let sys = &self.look.system;
        let gray = self.look.sys(sys.gray);
        if let Some(Gesture::Frame { t, y, .. }) = s.gesture
            && let Some(to) = self.p.ctx().pointer_latest_pos()
        {
            let to = to - self.o;
            let (a, b) = (self.view.x(*t), f64::from(to.x));
            let (r0, r1) = (self.view.row(*y - self.view.y0), self.view.row(f64::from(to.y)));
            for row in r0.min(r1).max(0)..=r0.max(r1) {
                self.fill(a.min(b), a.max(b), self.view.y(row), self.h, self.look.sys(sys.cyan).alpha(0.18));
            }
        }
        let (t, row) = s.caret;
        let x = self.view.x(t);
        self.fill(x - 0.75, x + 0.75, 0.0, height, gray.alpha(0.5));
        // Le curseur est noir sur un bloc, blanc ailleurs.
        let over = s.layout.in_rows(row..row + 1).iter().any(|e| e.obj.infinite || (e.obj.start <= t && t < e.obj.end()));
        self.fill(x - 0.75, x + 0.75, self.view.y(row), self.h, if over { Ink::BLACK } else { Ink::WHITE });

        let guide = |l: &Landing| {
            let x = self.view.x(l.guide);
            let line = [self.at(x, 0.0), self.at(x, height)];
            if l.on_edge {
                self.p.line_segment(line, Stroke::new(1.0, Ink::WHITE.alpha(0.9).c()));
            } else {
                self.p.extend(Shape::dashed_line(&line, Stroke::new(1.0, gray.alpha(0.55).c()), 3.0, 3.0));
            }
        };
        match s.gesture {
            Some(Gesture::Move { plan: Some(p), .. }) => guide(&p.guide),
            Some(Gesture::Trim { preview: Some((_, l)), .. }) => guide(l),
            _ => {}
        }
    }

    fn ruler(&self, ui: &Ui, r: Rect, s: &Scene<'_>) {
        let sys = &self.look.system;
        let (primary, secondary) = (self.look.sys(sys.primary), self.look.sys(sys.secondary));
        let p = ui.painter().with_clip_rect(r);
        p.rect_filled(r, 0.0, self.look.sys(sys.window).c());
        let (pr, pps, h) = (s.project, self.view.pps, r.height());
        let tick = |x: f64, a: f32, b: f32, ink: Ink, w: f32| {
            let x = r.left() + x as f32;
            p.line_segment([pos2(x, r.top() + a * h), pos2(x, r.top() + b * h)], Stroke::new(w, ink.c()));
        };
        let text = |x: f64, y: f32, t: String, ink: Ink| {
            let g = p.layout_job(LayoutJob::single_section(t, self.look.text(9.0, Weight::Regular, ink)));
            p.galley(pos2(r.left() + x as f32 + 3.0, r.top() + y * h), g, Color32::WHITE);
        };
        let levels = grid::levels(pps, pr.grid_in_bars, pr.tempo, pr.beats_per_bar);
        let near = |x: f64, step: f64| ((x / pps + self.view.t0) / step).round() * step;
        if !pr.grid_in_bars {
            let (Some(major), Some(fine)) = (levels.first(), levels.last()) else { return };
            for x in self.lines(fine.step) {
                if pr.snap {
                    tick(x, 0.0, 1.0, self.look.sys(sys.accent).alpha(0.18), 0.5);
                }
                let t = near(x, fine.step);
                let named = (t / major.step - (t / major.step).round()).abs() < 0.01;
                let (top, strength, w) = if named { (0.25, 0.60, 1.0) } else { (0.55, 0.30, 0.5) };
                tick(x, top, 1.0, secondary.alpha(strength), w);
                if named {
                    text(x, 0.05, grid::label(t), secondary);
                }
            }
            return;
        }
        let bar = 60.0 / pr.tempo * f64::from(pr.beats_per_bar.max(1));
        let beats = f64::from(pr.beats_per_bar.max(1));
        let (anchor, major) = (grid::bar_step(bar * pps, 24.0), grid::bar_step(bar * pps, 48.0));
        for l in &levels {
            let (top, ink, w) = match l.kind {
                Step::Ghost => (0.78, primary.alpha(0.16), 0.5),
                Step::HalfBar => (0.62, secondary.alpha(0.28), 0.5),
                Step::Beat => (0.68, secondary.alpha(0.30), 0.5),
                Step::HalfBeat => (0.82, secondary.alpha(0.18), 0.5),
                Step::QuarterBeat => (0.89, secondary.alpha(0.12), 0.5),
                Step::Time | Step::Bars => continue,
            };
            for x in self.lines(l.step) {
                // Chaque trait appartient au niveau le plus large qui passe là.
                let t = near(x, l.step);
                let on = |step: f64| (t / step - (t / step).round()).abs() < 1e-6;
                let taken = match l.kind {
                    Step::Ghost => on(bar * anchor),
                    Step::QuarterBeat => on(bar / beats / 2.0),
                    Step::HalfBeat => on(bar / beats),
                    _ => on(bar),
                };
                if !taken {
                    tick(x, top, 1.0, ink, w);
                }
            }
        }
        for x in self.lines(bar * anchor) {
            let t = near(x, bar * anchor);
            tick(x, 0.54, 1.0, primary.alpha(0.45), 1.0);
            let k = (t / bar).round();
            if (k / major).fract() == 0.0 {
                text(x, 0.55, format!("{}", k as i64 + 1), secondary);
                tick(x, 0.06, 0.43, primary.alpha(0.28), 1.0);
                let time = if t == 0.0 { "0s".into() } else { grid::label(t) };
                text(x, 0.05, time, secondary.alpha(0.5));
            }
        }
        // Les secondes, en haut, entre les mesures.
        let (fine, named) = (grid::time_step(pps, 10.0), grid::time_step(pps, 40.0));
        for x in self.lines(fine) {
            let t = near(x, fine);
            let label = (t / named - (t / named).round()).abs() < 0.01;
            let (top, strength, w) = if label { (0.06, 0.28, 1.0) } else { (0.22, 0.13, 0.5) };
            tick(x, top, 0.43, secondary.alpha(strength), w);
            let by_bar = (x - self.view.x(near(x, bar * major))).abs() < 20.0;
            if label && !by_bar {
                text(x, 0.05, grid::label(t), secondary.alpha(0.5));
            }
        }
    }
}

// --- Le contenu d'un groupe, déplié pour le dessin -------------------------------------------------

/// Le volume et les fondus d'un objet, à sa place dans le temps.
#[derive(Clone, Copy)]
struct Mod<'a> {
    o: &'a Object,
    start: f64,
    /// Un infini n'a pas de bord, donc pas de fondu.
    whole: bool,
}

impl Mod<'_> {
    fn at(&self, t: f64) -> f64 {
        let fade = if self.whole { 1.0 } else { self.o.fade_gain(t - self.start) };
        gain(self.o.volume_db) * fade
    }
}

/// Un son ou un clip MIDI du groupe, avec la fenêtre où il s'entend (secondes depuis le bord du bloc).
struct Piece<'a> {
    o: &'a Object,
    mods: Arc<[Mod<'a>]>,
    shift: f64,
    lo: f64,
    hi: f64,
}

#[derive(Default)]
struct Found<'a> {
    clips: Vec<Piece<'a>>,
    midi: Vec<Piece<'a>>,
}

/// `from` : le bord de l'objet qui porte `pattern`, en secondes depuis le bloc. Une boucle rejoue ses enfants.
#[allow(clippy::too_many_arguments)]
fn expand_loop<'a>(
    items: &'a [Arc<Object>], start: f64, shift: f64, from: f64, window: (f64, f64), pattern: Option<(f64, f64)>,
    mods: &[Mod<'a>], seen: (f64, f64), out: &mut Found<'a>,
) {
    let Some((a, b)) = pattern else {
        return expand(items, start, shift, window, mods, seen, out);
    };
    let (period, origin) = (b - a, a.min(0.0));
    let mut k = ((window.0.max(seen.0) - from - origin) / period).floor().max(0.0);
    loop {
        let at = from + origin + k * period;
        if at >= window.1.min(seen.1) || out.clips.len() + out.midi.len() > 4_000 {
            break;
        }
        let turn = (window.0.max(at), window.1.min(at + period));
        expand(items, start, shift + origin + k * period - a, turn, mods, seen, out);
        k += 1.0;
    }
}

fn expand<'a>(
    items: &'a [Arc<Object>], start: f64, shift: f64, window: (f64, f64), mods: &[Mod<'a>], seen: (f64, f64),
    out: &mut Found<'a>,
) {
    // Un enfant muet disparaît du dessin de son groupe (I-TIM-34).
    for o in items.iter().filter(|o| !o.muted) {
        let from = o.start - start + shift;
        let (lo, hi) = (window.0.max(from), window.1.min(from + o.duration));
        if hi <= lo || hi <= seen.0 || lo >= seen.1 || out.clips.len() + out.midi.len() > 4_000 {
            continue;
        }
        let with = || -> Arc<[Mod<'a>]> {
            mods.iter().copied().chain([Mod { o, start: o.start + shift, whole: o.infinite }]).collect()
        };
        match &o.kind {
            Kind::Clip(_) if !o.picture => out.clips.push(Piece { o, mods: with(), shift, lo, hi }),
            Kind::Midi { .. } => out.midi.push(Piece { o, mods: Arc::new([]), shift, lo, hi }),
            Kind::Group(sub) => {
                let pattern = o.loop_range.filter(|(a, b)| b - a > 0.02);
                expand_loop(sub, start, shift, from, (lo, hi), pattern, &with(), seen, out);
            }
            _ => {}
        }
    }
}

/// Les hauteurs des notes qu'un clip fait entendre : celles de sa fenêtre, ou de son motif.
fn pitches(o: &Object, notes: &[Note], origin: f64, beat: f64) -> Option<(u8, u8)> {
    let (a, b) = o.loop_range.unwrap_or((0.0, o.duration));
    notes
        .iter()
        .filter(|n| {
            let t = (n.start - origin) * beat;
            t >= a - 1e-6 && t < b - 1e-6
        })
        .fold(None, |r: Option<(u8, u8)>, n| {
            let (l, h) = r.unwrap_or((n.pitch, n.pitch));
            Some((l.min(n.pitch), h.max(n.pitch)))
        })
}

/// Tous les clips d'un groupe partagent une seule échelle de hauteurs.
fn group_pitches(items: &[Arc<Object>], beat: f64) -> Option<(u8, u8)> {
    items
        .iter()
        .filter(|o| !o.muted)
        .filter_map(|o| match &o.kind {
            Kind::Midi { notes, origin } => pitches(o, notes, *origin, beat),
            Kind::Group(sub) => group_pitches(sub, beat),
            _ => None,
        })
        .reduce(|a, b| (a.0.min(b.0), a.1.max(b.1)))
}
