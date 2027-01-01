//! Le dessin. Son coût suit ce qui est MONTRÉ : lignes visibles, blocs visibles, colonnes visibles.
use super::{Gesture, rect_at};
use crate::grid;
use crate::layout::{Entry, Layout, View};
use crate::model::*;
use crate::snap::Landing;
use crate::wave::{Wave, WaveStore};
use eframe::egui::{
    Align2, Color32, CornerRadius, FontId, Mesh, Painter, Pos2, Rect, Shape, Stroke, StrokeKind, Ui, pos2, text::LayoutJob,
    text::TextFormat, text::TextWrapping, vec2,
};
use std::collections::{HashMap, HashSet};

const BACK: Color32 = Color32::from_rgb(24, 24, 27);
const BAND_H: f64 = 16.0;

pub struct Scene<'a> {
    pub project: &'a Project,
    pub open: &'a HashSet<Id>,
    pub selection: &'a HashSet<Id>,
    pub layout: &'a Layout,
    pub view: View,
    pub gesture: Option<&'a Gesture>,
    pub caret: (f64, i32),
}

struct Pen<'a> {
    p: Painter,
    o: Pos2,
    width: f64,
    view: View,
    /// Un pixel physique, en points.
    px: f64,
    stems: &'a [Stem],
    beat: f64,
    waves: &'a mut WaveStore,
}

fn mix(c: Rgb, with: Rgb, k: f32) -> Color32 {
    let m = |a: u8, b: u8| (f32::from(a) * (1.0 - k) + f32::from(b) * k) as u8;
    Color32::from_rgb(m(c[0], with[0]), m(c[1], with[1]), m(c[2], with[2]))
}

/// Dessine tout ; rend le nombre de blocs montrés.
pub fn timeline(ui: &Ui, ruler: Rect, lanes: Rect, s: Scene<'_>, waves: &mut WaveStore) -> usize {
    let px = f64::from(1.0 / ui.ctx().pixels_per_point());
    let p = ui.painter().with_clip_rect(lanes);
    p.rect_filled(lanes, 0.0, BACK);
    let width = f64::from(lanes.width());
    let mut pen = Pen {
        p,
        o: lanes.min,
        width,
        view: s.view,
        px,
        stems: &s.project.stems,
        beat: 60.0 / s.project.tempo,
        waves,
    };
    grid_and_ruler(ui, ruler, lanes, &s);

    let v = s.view;
    let rows = v.row(0.0)..v.row(f64::from(lanes.height())) + 1;
    let (t0, t1) = (v.t(-2.0), v.t(width + 2.0));

    // La bande des groupes ouverts, y compris ceux dont le bloc est au-dessus de l'écran.
    for e in s.layout.entries.iter().take_while(|e| e.row < rows.end) {
        if e.span > 0 && e.row + e.span >= rows.start && (e.obj.infinite || (e.obj.start < t1 && e.obj.end() > t0)) {
            pen.open_band(e);
        }
    }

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
    let mut shown = 0;
    for e in s.layout.in_rows(rows.clone()) {
        let o = trimmed.filter(|t| t.id == e.obj.id).unwrap_or(&e.obj);
        if !o.infinite && (o.start > t1 || o.end() < t0) {
            continue;
        }
        if !moving.is_empty() && carried(s.layout, e, &moving).is_some() {
            continue;
        }
        pen.block(o, e, 0.0, e.row, s.selection.contains(&o.id), s.open.contains(&o.id));
        shown += 1;
    }
    // Ce que la main tient passe au-dessus.
    if !moving.is_empty() {
        for e in &s.layout.entries {
            let Some((dt, dr)) = carried(s.layout, e, &moving) else { continue };
            let (o, row) = (&e.obj, e.row + dr);
            let dt = if o.infinite { 0.0 } else { dt };
            if rows.contains(&row) && (o.infinite || (o.start + dt <= t1 && o.end() + dt >= t0)) {
                pen.block(o, e, dt, row, s.selection.contains(&o.id), s.open.contains(&o.id));
                shown += 1;
            }
        }
    }
    overlays(&pen, lanes, &s);
    shown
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

fn grid_and_ruler(ui: &Ui, ruler: Rect, lanes: Rect, s: &Scene<'_>) {
    let pr = s.project;
    let g = grid::grid(s.view.pps, pr.grid_in_bars, pr.tempo, pr.beats_per_bar);
    let top = ui.painter().with_clip_rect(ruler);
    let body = ui.painter().with_clip_rect(lanes);
    top.rect_filled(ruler, 0.0, Color32::from_rgb(36, 36, 40));
    let lines = |step: f64| {
        let first = (s.view.t0 / step).ceil() as i64;
        let count = (f64::from(lanes.width()) / (step * s.view.pps)) as i64 + 1;
        (first..first + count).map(move |k| k as f64 * step)
    };
    let x = |t: f64| lanes.left() + s.view.x(t) as f32;
    for t in lines(g.fine) {
        body.vline(x(t), lanes.y_range(), (1.0, Color32::from_white_alpha(10)));
    }
    for t in lines(g.major) {
        body.vline(x(t), lanes.y_range(), (1.0, Color32::from_white_alpha(18)));
        top.vline(x(t), ruler.y_range(), (1.0, Color32::from_white_alpha(70)));
        let text = grid::label(t, pr.grid_in_bars, pr.tempo, pr.beats_per_bar);
        top.text(pos2(x(t) + 3.0, ruler.center().y), Align2::LEFT_CENTER, text, FontId::proportional(10.0), Color32::from_gray(190));
    }
}

fn overlays(pen: &Pen<'_>, lanes: Rect, s: &Scene<'_>) {
    let v = s.view;
    let x = |t: f64| lanes.left() + v.x(t) as f32;
    let (t, row) = s.caret;
    let y = lanes.top() + v.y(row) as f32;
    pen.p.vline(x(t), y..=y + v.block_h() as f32, (1.5, Color32::WHITE));
    let guide = |l: &Landing| {
        let c = if l.on_edge { Color32::WHITE } else { Color32::from_gray(130) };
        pen.p.vline(x(l.guide), lanes.y_range(), (1.0, c));
    };
    match s.gesture {
        Some(Gesture::Move { plan: Some(p), .. }) => guide(&p.guide),
        Some(Gesture::Trim { preview: Some((_, l)), .. }) => guide(l),
        Some(Gesture::Frame { t, y, .. }) => {
            if let Some(to) = pen.p.ctx().pointer_latest_pos() {
                let from = pos2(x(*t), lanes.top() + (*y - v.y0) as f32);
                let r = Rect::from_two_pos(from, to);
                pen.p.rect(r, 0.0, Color32::from_white_alpha(18), (1.0, Color32::from_white_alpha(160)), StrokeKind::Inside);
            }
        }
        _ => {}
    }
}

impl Pen<'_> {
    /// Bords d'un objet à l'écran, ramenés juste hors champ quand ils sont loin.
    fn edges(&self, o: &Object, dt: f64) -> (f64, f64) {
        if o.infinite {
            return (-10.0, self.width + 10.0);
        }
        (self.view.x(o.start + dt), self.view.x(o.end() + dt))
    }

    fn rect(&self, x: (f64, f64), y: (f64, f64)) -> Rect {
        let a = x.0.max(-10.0);
        rect_at(self.o, (a, x.1.min(self.width + 10.0).max(a + 1.0)), y)
    }

    fn stem(&self, o: &Object, silent: bool) -> Rgb {
        if silent { [110, 110, 114] } else { self.stems.get(o.stem).map_or(STEM_COLORS[0], |s| s.color) }
    }

    fn open_band(&self, e: &Entry) {
        let y = self.view.y(e.row + 1);
        let r = self.rect(self.edges(&e.obj, 0.0), (y - 4.0, y + f64::from(e.span) * self.view.row_h - 4.0));
        let c = self.stem(&e.obj, e.silent);
        self.p.rect_filled(r, 0.0, Color32::from_rgba_unmultiplied(c[0], c[1], c[2], 26));
    }

    fn block(&mut self, o: &Object, e: &Entry, dt: f64, row: i32, selected: bool, open: bool) {
        let x = self.edges(o, dt);
        let y0 = self.view.y(row);
        let y1 = y0 + self.view.block_h();
        let r = self.rect(x, (y0, y1));
        let color = self.stem(o, e.silent);
        let back = mix(color, [0, 0, 0], if selected { 0.30 } else { 0.55 });
        let corner = if o.children().is_some() { CornerRadius::same(7) } else { CornerRadius::same(2) };
        if r.width() < 3.0 {
            self.p.rect_filled(r, 0.0, if selected { Color32::WHITE } else { mix(color, [0, 0, 0], 0.2) });
            return;
        }
        self.p.rect_filled(r, corner, back);

        let named = self.view.block_h() >= 34.0;
        let top = if named { y0 + BAND_H } else { y0 };
        let missing = self.content(o, dt, x, (top + 1.0, y1 - 1.0), e.silent, 0);
        self.fades(o, x, (y0, y1));

        if named && let Some(c) = o.color {
            let band = Rect::from_min_max(r.min, pos2(r.right(), r.top() + BAND_H as f32));
            self.p.rect_filled(band, corner, mix(c, [255, 255, 255], if selected { 0.15 } else { 0.4 }));
        }
        let (w, c) = match (missing, selected) {
            (true, _) => (2.0, Color32::from_rgb(255, 60, 50)),
            (_, true) => (1.5, Color32::WHITE),
            _ => (1.0, mix(color, [0, 0, 0], 0.1)),
        };
        self.p.rect_stroke(r, corner, Stroke::new(w, c), StrokeKind::Inside);

        // Le nom reste lisible quand le début du bloc sort de l'écran (I-TIM-36).
        let left = x.0.max(0.0);
        let room = x.1.min(self.width) - left - 8.0;
        if self.view.block_h() >= 12.0 && room > 20.0 {
            let ink = if named && o.color.is_some() { Color32::BLACK } else { Color32::WHITE };
            // Le triangle est dessiné : les polices d'egui n'ont pas ce caractère.
            let at = self.o + vec2(left as f32 + 4.0, y0 as f32 + 1.0);
            let mut indent = 0.0;
            if o.children().is_some() {
                let t = at + vec2(1.0, 3.0);
                let points = if open {
                    vec![t, t + vec2(8.0, 0.0), t + vec2(4.0, 7.0)]
                } else {
                    vec![t, t + vec2(7.0, 4.0), t + vec2(0.0, 8.0)]
                };
                self.p.add(Shape::convex_polygon(points, ink, Stroke::NONE));
                indent = 12.0;
            }
            let mark = if o.infinite { "∞ " } else { "" };
            // La largeur va par pas de 8 : pendant un zoom, la plupart des noms restent en cache.
            let job = LayoutJob {
                wrap: TextWrapping::truncate_at_width((((room - indent) / 8.0).floor() * 8.0) as f32),
                ..LayoutJob::single_section(
                    format!("{mark}{}", e.name),
                    TextFormat::simple(FontId::proportional(11.0), ink),
                )
            };
            let galley = self.p.layout_job(job);
            self.p.galley(at + vec2(indent as f32, 0.0), galley, ink);
        }
    }

    /// L'intérieur d'un bloc, ou d'un enfant dans la miniature de son groupe. `true` : un fichier manque.
    fn content(&mut self, o: &Object, dt: f64, x: (f64, f64), y: (f64, f64), silent: bool, depth: u32) -> bool {
        if x.1 < 0.0 || x.0 > self.width || y.1 - y.0 < 1.0 {
            return false;
        }
        match &o.kind {
            Kind::Aux => false,
            Kind::Clip(c) => {
                if o.picture {
                    return false;
                }
                let ink = mix(self.stem(o, silent), [255, 255, 255], 0.55);
                match self.waves.get(&c.path) {
                    Wave::Ready(p) => {
                        self.wave(o, &p, x, y, ink);
                        false
                    }
                    Wave::Pending => false,
                    Wave::Failed(_) => true,
                }
            }
            Kind::Midi { notes, origin } => {
                self.notes(notes, *origin, x, y, mix(self.stem(o, silent), [255, 255, 255], 0.7));
                false
            }
            Kind::Group(children) => {
                let lanes = f64::from(children.iter().map(|c| c.lane).max().unwrap_or(0) + 1);
                let h = (y.1 - y.0) / lanes;
                let mut missing = false;
                for c in children {
                    // Un enfant muet disparaît du dessin de son groupe replié (I-TIM-34).
                    if c.muted {
                        continue;
                    }
                    let edges = self.edges(c, dt);
                    let frame = (edges.0.max(x.0), edges.1.min(x.1));
                    if frame.1 <= frame.0 || frame.1 < 0.0 || frame.0 > self.width {
                        continue;
                    }
                    let y0 = y.0 + f64::from(c.lane) * h;
                    let cy = (y0, y0 + (h - 1.0).max(h * 0.7));
                    self.p.rect_filled(self.rect(frame, cy), 0.0, mix(self.stem(c, silent), [0, 0, 0], 0.35));
                    if depth < 4 {
                        // Le contenu garde l'échelle de l'enfant ; ce qui dépasse du groupe est coupé.
                        let keep = self.p.clone();
                        if frame != edges {
                            self.p = keep.with_clip_rect(self.rect(frame, cy).intersect(keep.clip_rect()));
                        }
                        missing |= self.content(c, dt, edges, cy, silent, depth + 1);
                        self.p = keep;
                    }
                }
                missing
            }
        }
    }

    /// Un ruban : deux sommets par colonne de pixels, haut et bas de l'enveloppe.
    /// Ce qui est montré est ce qui sort : volume, fondus, vitesse, inversion, boucle (I-TIM-33).
    fn wave(&self, o: &Object, peaks: &crate::wave::Peaks, x: (f64, f64), y: (f64, f64), ink: Color32) {
        let Some(read) = o.reading() else { return };
        if y.1 - y.0 < 3.0 {
            return;
        }
        let from = (x.0.max(0.0) / self.px).floor() * self.px;
        let to = x.1.min(self.width);
        let columns = ((to - from) / self.px).ceil().max(1.0) as u32;
        let gain = 10f64.powf(o.volume_db / 20.0);
        let (mid, half) = ((y.0 + y.1) / 2.0, (y.1 - y.0) / 2.0);
        let step = self.px / self.view.pps;
        let mut mesh = Mesh::default();
        mesh.vertices.reserve(columns as usize * 2);
        mesh.indices.reserve(columns as usize * 6);
        for i in 0..columns {
            let cx = from + f64::from(i) * self.px;
            let t = ((cx - x.0) / self.view.pps).clamp(0.0, o.duration);
            let (a, b) = read.span(t, t + step);
            let (lo, hi) = peaks.envelope(a, b).unwrap_or((0.0, 0.0));
            let g = gain * o.fade_gain(t);
            let amp = |v: f32| (f64::from(v) * g).clamp(-1.0, 1.0) * half;
            // Jamais plus mince qu'un demi-pixel : un silence reste une ligne.
            let (up, down) = (amp(hi).max(self.px / 2.0), amp(lo).min(-self.px / 2.0));
            let at = |v: f64| self.o + vec2((cx + self.px / 2.0) as f32, (mid - v) as f32);
            mesh.colored_vertex(at(up), ink);
            mesh.colored_vertex(at(down), ink);
            if i > 0 {
                let k = i * 2;
                mesh.add_triangle(k - 2, k - 1, k);
                mesh.add_triangle(k - 1, k, k + 1);
            }
        }
        self.p.add(Shape::mesh(mesh));
    }

    fn notes(&self, notes: &[Note], origin: f64, x: (f64, f64), y: (f64, f64), ink: Color32) {
        let (lo, hi) = notes.iter().fold((127, 0), |(l, h), n| (n.pitch.min(l), n.pitch.max(h)));
        if notes.is_empty() {
            return;
        }
        // Une octave au moins : une seule note ne remplit pas le bloc.
        let range = f64::from(hi - lo + 1).max(12.0);
        let h = (y.1 - y.0) / range;
        let scale = self.beat * self.view.pps;
        let mut mesh = Mesh::default();
        for n in notes {
            let a = (x.0 + (n.start - origin) * scale).max(x.0);
            let b = (x.0 + (n.start + n.length - origin) * scale).min(x.1);
            if b <= a || b < 0.0 || a > self.width {
                continue;
            }
            let top = y.1 - f64::from(n.pitch - lo + 1) * h;
            let r = self.rect((a, (b - 0.5).max(a + 0.5)), (top, top + (h - 0.5).max(1.0)));
            let strength = if n.disabled { 0.25 } else { 0.45 + 0.55 * f32::from(n.velocity) / 127.0 };
            mesh.add_colored_rect(r, ink.gamma_multiply(strength));
        }
        self.p.add(Shape::mesh(mesh));
    }

    fn fades(&self, o: &Object, x: (f64, f64), y: (f64, f64)) {
        if o.infinite {
            return;
        }
        let pps = self.view.pps;
        for (w, curve, out) in [(o.fade_in, o.fade_in_curve, false), (o.fade_out, o.fade_out_curve, true)] {
            let w = w.min(o.duration) * pps;
            if w < 2.0 {
                continue;
            }
            let (a, b) = if out { (x.1 - w, x.1) } else { (x.0, x.0 + w) };
            let (from, to) = (a.max(-2.0), b.min(self.width + 2.0));
            if to <= from {
                continue;
            }
            let steps = ((to - from) / 4.0).clamp(1.0, 48.0) as u32;
            let mut veil = Mesh::default();
            let mut line = vec![];
            for i in 0..=steps {
                let cx = from + (to - from) * f64::from(i) / f64::from(steps);
                let progress = if out { (b - cx) / w } else { (cx - a) / w };
                let cy = y.1 - curve.gain(progress) * (y.1 - y.0);
                let at = |v: f64| self.o + vec2(cx as f32, v as f32);
                veil.colored_vertex(at(y.0), Color32::from_black_alpha(90));
                veil.colored_vertex(at(cy), Color32::from_black_alpha(90));
                line.push(at(cy));
                if i > 0 {
                    let k = i * 2;
                    veil.add_triangle(k - 2, k - 1, k);
                    veil.add_triangle(k - 1, k, k + 1);
                }
            }
            self.p.add(Shape::mesh(veil));
            self.p.line(line, Stroke::new(1.0, Color32::from_white_alpha(150)));
        }
    }
}
