//! Le banc : il joue défilement et zoom en passant par la vraie vue, image après image, et note les temps.
use crate::layout::{Layout, View};
use crate::stats::summary;
use eframe::egui::Vec2;
use std::time::Instant;

const PHASES: [(&str, u32); 5] = [
    ("défilement horizontal", 180),
    ("zoom ancré, aller-retour", 180),
    ("défilement vertical", 120),
    ("tout le projet à l'écran", 120),
    ("zoom des hauteurs", 120),
];

#[derive(Default)]
struct Frame {
    phase: usize,
    interface: f64,
    total: f64,
    interval: f64,
    blocks: usize,
}

pub struct Bench {
    /// 1, ou 3 : le même parcours en trois fois moins d'images.
    stride: u32,
    /// Le premier tour se fait pendant que les sons se lisent ; le second, tout chargé.
    pass: usize,
    phase: usize,
    i: u32,
    start: View,
    started: bool,
    settle: u32,
    last: Instant,
    /// Ce que l'image EN COURS montre ; nul hors mesure.
    drawn: Option<usize>,
    frames: [Vec<Frame>; 2],
    adapter: String,
    window: String,
    built: Instant,
}

impl Bench {
    pub fn new(adapter: String, short: bool) -> Self {
        Self {
            stride: if short { 3 } else { 1 },
            pass: 0,
            phase: 0,
            i: 0,
            start: View::default(),
            started: false,
            settle: 0,
            last: Instant::now(),
            drawn: None,
            frames: [vec![], vec![]],
            adapter,
            window: String::new(),
            built: Instant::now(),
        }
    }

    /// Note l'image qui vient d'être construite. `total` porte sur l'image d'avant (eframe ne la connaît qu'après).
    pub fn frame(&mut self, interface: f64, total: Option<f64>, blocks: usize, pending: usize) {
        let interval = self.last.elapsed().as_secs_f64() * 1e3;
        self.last = Instant::now();
        if let (Some(t), Some(f)) = (total, self.frames[self.pass].last_mut())
            && f.total == 0.0
        {
            f.total = t;
        }
        if let Some(phase) = self.drawn {
            self.frames[self.pass].push(Frame { phase, interface, total: 0.0, interval, blocks });
        }
        if pending > 0 {
            self.settle = 0;
        }
    }

    /// Prépare la vue de l'image suivante ; `true` quand tout est joué.
    pub fn step(&mut self, view: &mut View, layout: &Layout, size: Vec2, scale: f32) -> bool {
        self.window = format!("timeline de {:.0} × {:.0} points, échelle {scale}", size.x, size.y);
        let (w, h) = (f64::from(size.x), f64::from(size.y));
        self.drawn = None;
        if !self.started {
            // Quelques images pour que la fenêtre prenne sa taille ; avant le second tour, que tout soit lu.
            self.settle += 1;
            if self.settle < if self.pass == 0 { 5 } else { 30 } {
                return false;
            }
            self.started = true;
            *view = View::default();
            self.start = *view;
        }
        if self.phase == PHASES.len() {
            self.phase = 0;
            self.pass += 1;
            self.started = false;
            self.settle = 0;
            if self.pass == 2 {
                self.pass = 1;
                self.print(layout);
                return true;
            }
            return false;
        }
        let n = PHASES[self.phase].1 / self.stride;
        if self.i == 0 {
            *view = self.start;
            view.t0 = (layout.end * 0.3).max(0.0);
            if self.phase == 3 {
                view.fit(layout, w);
                view.zoom_rows(0.0, h / f64::from(layout.rows + 1) / view.row_h);
            }
        }
        let k = f64::from(self.i) / f64::from(n);
        let stride = f64::from(self.stride);
        let there_and_back = if k < 0.5 { stride } else { -stride };
        match self.phase {
            0 => view.t0 += there_and_back * 25.0 / view.pps,
            1 => view.zoom_time(w * 0.6, 1.06f64.powf(if (0.25..0.75).contains(&k) { -stride } else { stride })),
            2 => view.y0 += there_and_back * 18.0,
            3 => view.y0 += there_and_back * 18.0,
            _ => view.zoom_rows(h * 0.5, 1.02f64.powf(there_and_back)),
        }
        view.clamp(layout, h);
        self.drawn = Some(self.phase);
        self.i += 1;
        if self.i == n {
            self.i = 0;
            self.phase += 1;
        }
        false
    }

    fn print(&self, layout: &Layout) {
        println!("Affichage : {}", self.adapter);
        println!("Système : {} {} · {} · {} lignes affichées · {:.0} s en tout", std::env::consts::OS, std::env::consts::ARCH, self.window, layout.rows, self.built.elapsed().as_secs_f64());
        if cfg!(debug_assertions) {
            println!("ATTENTION : compilé sans --release.");
        }
        println!("Temps en ms : médiane / p95 / max");
        for (frames, title) in self.frames.iter().zip(["Premier tour (sons en cours de lecture)", "Second tour (tout est lu)"]) {
            println!("\n{title}\n{:<28}{:>7}  {:>22}  {:>22}  {:>22}", "", "blocs", "interface", "image (processeur)", "entre deux images");
            for phase in (0..PHASES.len()).map(Some).chain([None]) {
                let of: Vec<&Frame> = frames.iter().filter(|f| phase.is_none_or(|p| p == f.phase)).collect();
                let col = |get: fn(&Frame) -> f64| {
                    let s = summary(&of.iter().map(|f| get(f)).filter(|v| *v > 0.0).collect::<Vec<_>>());
                    format!("{:.1} / {:.1} / {:.1}", s.median, s.p95, s.max)
                };
                let blocks = of.iter().map(|f| f.blocks).max().unwrap_or(0);
                let name = phase.map_or("ENSEMBLE", |p| PHASES[p].0);
                println!("{name:<28}{blocks:>7}  {:>22}  {:>22}  {:>22}", col(|f| f.interface), col(|f| f.total), col(|f| f.interval));
            }
        }
    }
}
