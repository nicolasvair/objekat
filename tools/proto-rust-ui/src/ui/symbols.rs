//! Les symboles des blocs, dans une seule texture blanche qu'on teinte au dessin.
//! Sur Mac ce sont les vrais SF Symbols, demandés au système. Ailleurs leur licence l'interdit : des formes simples les
//! remplacent, dessinées ici.
use super::look::Weight;
use eframe::egui::{self, Color32, ColorImage, Rect, TextureHandle, TextureOptions, Vec2, pos2, vec2};
use std::collections::HashMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Symbol {
    Waveform,
    WaveformCircle,
    Folder,
    Receive,
    Keys,
    Down,
    Right,
    Infinity,
}

impl Symbol {
    #[cfg(target_os = "macos")]
    pub fn name(self) -> &'static str {
        match self {
            Self::Waveform => "waveform",
            Self::WaveformCircle => "waveform.circle",
            Self::Folder => "folder",
            Self::Receive => "arrow.down.right.circle",
            Self::Keys => "pianokeys",
            Self::Down => "chevron.down",
            Self::Right => "chevron.right",
            Self::Infinity => "infinity",
        }
    }
}

/// (symbole, corps, graisse) : tous ceux que l'app dessine dans la timeline.
pub const USED: [(Symbol, u8, Weight); 15] = [
    (Symbol::Waveform, 11, Weight::Medium),
    (Symbol::WaveformCircle, 11, Weight::Medium),
    (Symbol::Folder, 11, Weight::Medium),
    (Symbol::Receive, 11, Weight::Medium),
    (Symbol::Keys, 11, Weight::Medium),
    (Symbol::Waveform, 11, Weight::Bold),
    (Symbol::WaveformCircle, 11, Weight::Bold),
    (Symbol::Folder, 11, Weight::Bold),
    (Symbol::Receive, 17, Weight::Regular),
    (Symbol::Down, 9, Weight::Semibold),
    (Symbol::Right, 9, Weight::Semibold),
    (Symbol::Infinity, 10, Weight::Bold),
    (Symbol::Folder, 10, Weight::Medium),
    (Symbol::Folder, 12, Weight::Medium),
    (Symbol::Receive, 12, Weight::Medium),
];

/// Pixels par point dans la texture.
pub const SCALE: usize = 3;

/// Une image en opacités, ligne par ligne.
pub struct Mask {
    pub width: usize,
    pub height: usize,
    pub alpha: Vec<u8>,
}

pub struct Atlas {
    pub texture: TextureHandle,
    places: HashMap<(Symbol, u8, Weight), (Rect, Vec2)>,
}

impl Atlas {
    pub fn new(ctx: &egui::Context) -> Self {
        let masks: Vec<Mask> = USED.iter().map(|(s, size, w)| mask(*s, *size, *w)).collect();
        let width = masks.iter().map(|m| m.width + 2).sum::<usize>();
        let height = masks.iter().map(|m| m.height + 2).max().unwrap_or(1);
        let mut pixels = vec![Color32::TRANSPARENT; width * height];
        let (mut left, mut places) = (1, HashMap::new());
        for (key, m) in USED.iter().zip(&masks) {
            for y in 0..m.height {
                for x in 0..m.width {
                    pixels[(y + 1) * width + left + x] = Color32::from_white_alpha(m.alpha[y * m.width + x]);
                }
            }
            let uv = |x: usize, y: usize| pos2(x as f32 / width as f32, y as f32 / height as f32);
            let r = Rect::from_min_max(uv(left, 1), uv(left + m.width, 1 + m.height));
            places.insert(*key, (r, vec2(m.width as f32, m.height as f32) / SCALE as f32));
            left += m.width + 2;
        }
        let image = ColorImage::new([width, height], pixels);
        Self { texture: ctx.load_texture("symboles", image, TextureOptions::LINEAR), places }
    }

    /// Coordonnées dans la texture, et taille en points.
    pub fn place(&self, s: Symbol, size: u8, w: Weight) -> (Rect, Vec2) {
        self.places.get(&(s, size, w)).copied().unwrap_or((Rect::ZERO, Vec2::ZERO))
    }
}

fn mask(s: Symbol, size: u8, w: Weight) -> Mask {
    #[cfg(target_os = "macos")]
    if let Some(m) = super::mac::symbol(s.name(), f64::from(size), w, SCALE) {
        return m;
    }
    drawn(s, size, w)
}

/// Des traits d'épaisseur constante : l'opacité d'un pixel est sa distance au trait le plus proche.
fn drawn(s: Symbol, size: u8, w: Weight) -> Mask {
    type Line = Vec<(f32, f32)>;
    let bars = |x0: f32, x1: f32, heights: &[f32]| -> Vec<Line> {
        let step = (x1 - x0) / (heights.len() - 1) as f32;
        heights.iter().enumerate().map(|(i, h)| vec![(x0 + step * i as f32, -h), (x0 + step * i as f32, *h)]).collect()
    };
    let ring = |r: f32| -> Line {
        (0..=32).map(|i| (i as f32 / 32.0 * std::f32::consts::TAU).sin_cos()).map(|(y, x)| (x * r, y * r)).collect()
    };
    // Unités : la demi-hauteur des majuscules vaut 0,35 du corps.
    let lines: Vec<Line> = match s {
        Symbol::Waveform => bars(-0.52, 0.52, &[0.05, 0.22, 0.42, 0.14, 0.32, 0.20, 0.05]),
        Symbol::WaveformCircle => {
            let mut l = bars(-0.30, 0.30, &[0.05, 0.16, 0.26, 0.10, 0.05]);
            l.push(ring(0.54));
            l
        }
        Symbol::Receive => vec![
            ring(0.54),
            vec![(-0.20, -0.20), (0.20, 0.20)],
            vec![(0.20, -0.12), (0.20, 0.20), (-0.12, 0.20)],
        ],
        Symbol::Folder => vec![
            vec![
                (-0.58, -0.40), (-0.22, -0.40), (-0.10, -0.28), (0.58, -0.28), (0.58, 0.40), (-0.58, 0.40),
                (-0.58, -0.40),
            ],
            vec![(-0.58, -0.10), (0.58, -0.10)],
        ],
        Symbol::Keys => vec![
            vec![(-0.55, -0.40), (0.55, -0.40), (0.55, 0.40), (-0.55, 0.40), (-0.55, -0.40)],
            vec![(-0.18, -0.40), (-0.18, 0.40)],
            vec![(0.18, -0.40), (0.18, 0.40)],
        ],
        Symbol::Down => vec![vec![(-0.38, -0.18), (0.0, 0.20), (0.38, -0.18)]],
        Symbol::Right => vec![vec![(-0.18, -0.38), (0.20, 0.0), (-0.18, 0.38)]],
        Symbol::Infinity => vec![
            (0..=48)
                .map(|i| {
                    let (s, c) = (i as f32 / 48.0 * std::f32::consts::TAU).sin_cos();
                    (0.62 * c / (1.0 + s * s), 0.75 * s * c / (1.0 + s * s))
                })
                .collect(),
        ],
    };
    let em = f32::from(size) * SCALE as f32;
    let half = em * match w {
        Weight::Light => 0.03,
        Weight::Regular => 0.04,
        Weight::Medium => 0.05,
        Weight::Semibold => 0.06,
        Weight::Bold => 0.07,
    };
    let (width, height) = ((em * 1.36).ceil() as usize, (em * 1.3).ceil() as usize);
    let to = |p: (f32, f32)| (width as f32 / 2.0 + p.0 * em, height as f32 / 2.0 + p.1 * em);
    let distance = |x: f32, y: f32| {
        lines
            .iter()
            .flat_map(|l| l.windows(2))
            .map(|s| {
                let ((ax, ay), (bx, by)) = (to(s[0]), to(s[1]));
                let (dx, dy) = (bx - ax, by - ay);
                let t = (((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy).max(1e-6)).clamp(0.0, 1.0);
                (x - ax - t * dx).hypot(y - ay - t * dy)
            })
            .fold(f32::MAX, f32::min)
    };
    let alpha = (0..width * height)
        .map(|i| distance((i % width) as f32 + 0.5, (i / width) as f32 + 0.5))
        .map(|d| ((half + 0.5 - d).clamp(0.0, 1.0) * 255.0) as u8)
        .collect();
    Mask { width, height, alpha }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Sur Mac, vérifie aussi que le système a rendu ses propres symboles.
    #[test]
    fn every_symbol_has_ink_and_does_not_fill_its_box() {
        for (s, size, w) in USED {
            #[cfg(target_os = "macos")]
            let m = super::super::mac::symbol(s.name(), f64::from(size), w, SCALE).expect("SF Symbol");
            #[cfg(not(target_os = "macos"))]
            let m = drawn(s, size, w);
            assert_eq!(m.alpha.len(), m.width * m.height);
            let ink = m.alpha.iter().filter(|a| **a > 128).count() as f32 / m.alpha.len() as f32;
            assert!((0.03..0.8).contains(&ink), "{s:?} {size} {ink} {}×{}", m.width, m.height);
        }
    }
}
