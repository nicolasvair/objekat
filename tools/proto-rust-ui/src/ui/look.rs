//! Les valeurs de l'app actuelle : couleurs, police, symboles. Relevées dans `ObjekatPalette`, `ObjectColorChoice`,
//! `BlockInk`, `TimelineLabelMetrics`. Sur Mac, ce qui vient du système (gris, accent, police, symboles) lui est demandé.
use super::symbols::Atlas;
use crate::model::Rgb;
use eframe::egui::{
    self, Color32, FontData, FontDefinitions, FontFamily, FontId, FontTweak, epaint::text::VariationCoords, text::TextFormat,
};
use std::sync::Arc;

/// Les couleurs du système en thème sombre : (rouge, vert, bleu, opacité), sRGB.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct System {
    pub window: [f32; 4],
    pub editing: [f32; 4],
    pub primary: [f32; 4],
    pub secondary: [f32; 4],
    pub gray: [f32; 4],
    pub red: [f32; 4],
    pub cyan: [f32; 4],
    pub purple: [f32; 4],
    pub accent: [f32; 4],
}

impl Default for System {
    fn default() -> Self {
        let c = |r: u8, g: u8, b: u8, a| [f32::from(r) / 255.0, f32::from(g) / 255.0, f32::from(b) / 255.0, a];
        Self {
            window: c(50, 50, 50, 1.0),
            editing: c(30, 30, 30, 1.0),
            primary: c(255, 255, 255, 0.847),
            secondary: c(255, 255, 255, 0.549),
            gray: c(152, 152, 157, 1.0),
            red: c(255, 69, 58, 1.0),
            cyan: c(100, 210, 255, 1.0),
            purple: c(191, 90, 242, 1.0),
            accent: c(0, 122, 255, 1.0),
        }
    }
}

pub struct Look {
    pub system: System,
    pub atlas: Atlas,
    /// La surface est réellement en Display P3 : les couleurs s'écrivent alors dans cet espace.
    pub p3: bool,
    sf: bool,
}

/// `ObjekatPalette.displayP3` : les teintes de la palette, élargies. Le sRGB reste leur identité.
const WIDE: [(u32, [f32; 3]); 13] = [
    (0x0070EC, [0.027, 0.400, 1.000]),
    (0x6C2DFC, [0.395, 0.133, 0.988]),
    (0xE50080, [0.857, 0.000, 0.495]),
    (0xB09300, [0.686, 0.577, 0.000]),
    (0x50A600, [0.369, 0.655, 0.000]),
    (0x0093B5, [0.000, 0.578, 0.752]),
    (0xEB0E00, [0.881, 0.074, 0.000]),
    (0x009873, [0.000, 0.612, 0.442]),
    (0xC200E3, [0.711, 0.000, 0.886]),
    (0xE27000, [0.860, 0.439, 0.000]),
    (0xFF2D2D, [0.991, 0.000, 0.091]),
    (0xFF8A00, [0.973, 0.541, 0.000]),
    (0x00FF5A, [0.387, 1.000, 0.380]),
];

fn linear(v: f32) -> f32 {
    if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
}

fn encoded(v: f32) -> f32 {
    let v = v.clamp(0.0, 1.0);
    if v <= 0.003_130_8 { v * 12.92 } else { 1.055 * v.powf(1.0 / 2.4) - 0.055 }
}

/// La même couleur, écrite dans un autre espace (même courbe, primaires différentes).
fn convert(c: [f32; 3], m: [[f32; 3]; 3]) -> [f32; 3] {
    let l = c.map(linear);
    m.map(|row| encoded(row[0] * l[0] + row[1] * l[1] + row[2] * l[2]))
}

const TO_P3: [[f32; 3]; 3] =
    [[0.822_462, 0.177_538, 0.0], [0.033_194, 0.966_806, 0.0], [0.017_083, 0.072_397, 0.910_520]];
const FROM_P3: [[f32; 3]; 3] =
    [[1.224_94, -0.224_94, 0.0], [-0.042_057, 1.042_057, 0.0], [-0.019_638, -0.078_636, 1.098_274]];

/// Une couleur et son opacité. egui et SwiftUI mélangent tous deux dans l'espace codé.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Ink(pub [f32; 4]);

impl Ink {
    pub const WHITE: Self = Self([1.0; 4]);
    pub const BLACK: Self = Self([0.0, 0.0, 0.0, 1.0]);

    pub fn alpha(self, a: f64) -> Self {
        let [r, g, b, k] = self.0;
        Self([r, g, b, k * a as f32])
    }

    /// Posée sur du blanc opaque : le fond de tous les blocs.
    pub fn on_white(self) -> Self {
        let [r, g, b, a] = self.0;
        Self([1.0 - a + r * a, 1.0 - a + g * a, 1.0 - a + b * a, 1.0])
    }

    pub fn c(self) -> Color32 {
        let [r, g, b, a] = self.0.map(|v| (v.clamp(0.0, 1.0) * 255.0).round() as u8);
        Color32::from_rgba_unmultiplied(r, g, b, a)
    }
}

impl Look {
    pub fn new(ctx: &egui::Context) -> Self {
        #[cfg(target_os = "macos")]
        let system = super::mac::system_colors().unwrap_or_default();
        #[cfg(not(target_os = "macos"))]
        let system = System::default();
        let sf = install_font(ctx);
        Self { system, atlas: Atlas::new(ctx), p3: false, sf }
    }

    /// Une couleur de la palette ou d'un objet.
    pub fn rgb(&self, c: Rgb) -> Ink {
        let id = u32::from_be_bytes([0, c[0], c[1], c[2]]);
        let plain = c.map(|v| f32::from(v) / 255.0);
        let [r, g, b] = match (WIDE.iter().find(|(k, _)| *k == id), self.p3) {
            (Some((_, wide)), true) => *wide,
            // Sans P3, le système ramènerait la teinte large en sRGB : on fait de même.
            (Some((_, wide)), false) => convert(*wide, FROM_P3),
            (None, true) => convert(plain, TO_P3),
            (None, false) => plain,
        };
        Ink([r, g, b, 1.0])
    }

    pub fn sys(&self, c: [f32; 4]) -> Ink {
        let [r, g, b, a] = c;
        let [r, g, b] = if self.p3 { convert([r, g, b], TO_P3) } else { [r, g, b] };
        Ink([r, g, b, a])
    }

    /// La police du système à ce corps et cette graisse, avec l'approche que macOS lui donne.
    pub fn text(&self, size: f32, weight: Weight, ink: Ink) -> TextFormat {
        let mut f = TextFormat::simple(FontId::new(size, FontFamily::Proportional), ink.c());
        if self.sf {
            f.coords = VariationCoords::new([(b"wght", weight.axis()), (b"opsz", size.clamp(17.0, 28.0))]);
            f.extra_letter_spacing = match size as u32 {
                0..=9 => 0.17,
                10 => 0.12,
                11 => 0.06,
                _ => 0.0,
            };
        }
        f
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Weight {
    Light,
    Regular,
    Medium,
    Semibold,
    Bold,
}

impl Weight {
    /// Sur l'axe de SF.
    fn axis(self) -> f32 {
        match self {
            Self::Light => 274.0,
            Self::Regular => 400.0,
            Self::Medium => 510.0,
            Self::Semibold => 590.0,
            Self::Bold => 700.0,
        }
    }
}

/// SF est lue sur le Mac où l'on tourne, jamais distribuée : sa licence l'interdit. Ailleurs, la police d'egui.
fn install_font(ctx: &egui::Context) -> bool {
    if !cfg!(target_os = "macos") {
        return false;
    }
    let Ok(bytes) = std::fs::read("/System/Library/Fonts/SFNS.ttf") else { return false };
    let mut fonts = FontDefinitions::default();
    let tweak = FontTweak { hinting: Some(false), ..Default::default() };
    fonts.font_data.insert("SF".into(), Arc::new(FontData::from_owned(bytes).tweak(tweak)));
    if let Some(f) = fonts.families.get_mut(&FontFamily::Proportional) {
        f.insert(0, "SF".into());
    }
    ctx.set_fonts(fonts);
    true
}

/// `ObjectColorChoice.prefersLightInk` : un bandeau sombre porte un nom blanc.
pub fn wants_light_ink(c: Rgb, opacity: f64) -> bool {
    let over = c.map(|v| (opacity * f64::from(v) + (1.0 - opacity) * 255.0).round() as f32 / 255.0);
    let l = over.map(linear);
    0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2] < 0.179
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spaces_are_inverse_and_grays_do_not_move() {
        for c in [[0.2, 0.5, 0.7], [0.4; 3], [1.0; 3]] {
            let back = convert(convert(c, TO_P3), FROM_P3);
            assert!(c.iter().zip(back).all(|(a, b)| (a - b).abs() < 2e-3), "{c:?} {back:?}");
        }
        assert!(convert([0.4; 3], TO_P3).iter().all(|v| (v - 0.4).abs() < 1e-3));
    }

    #[test]
    fn ink_follows_the_band() {
        assert!(wants_light_ink([0, 0, 0], 0.60) != wants_light_ink([255, 255, 255], 0.60));
        assert!(!wants_light_ink([0xFF, 0x8A, 0], 0.85));
        let c = Ink([0.0, 0.0, 0.0, 0.25]).on_white().0;
        assert_eq!(c, [0.75, 0.75, 0.75, 1.0]);
    }
}
