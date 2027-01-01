//! Un projet synthétique au format 60, avec ses WAV. Toujours le même pour une taille donnée.
use serde_json::{Value, json};
use std::io::Write;
use std::path::{Path, PathBuf};

pub struct Size {
    pub objects: usize,
    pub files: usize,
    pub lanes: i32,
}

pub const SMALL: Size = Size { objects: 60, files: 8, lanes: 7 };
pub const BIG: Size = Size { objects: 2_500, files: 60, lanes: 36 };

const TEMPO: f64 = 120.0;
const RATE: u32 = 44_100;

/// Écrit `<dossier>/projet.objekat.json` et `<dossier>/samples/` ; rend le chemin du projet.
pub fn project(folder: &Path, size: &Size) -> Result<PathBuf, String> {
    let samples = folder.join("samples");
    std::fs::create_dir_all(&samples).map_err(|e| e.to_string())?;
    let mut g = Gen { rng: Rng(0x0BEC_A7), files: vec![], made: 0, ids: 0 };
    for i in 0..size.files {
        let name = format!("{} {:02}.wav", ["cloche", "souffle", "grain", "bourdon", "éclat"][i % 5], i + 1);
        let seconds = g.rng.range(1.5, 14.0);
        let frames = g.sound(i % 5, seconds);
        write_wav(&samples.join(&name), RATE, &frames).map_err(|e| e.to_string())?;
        g.files.push((format!("samples/{name}"), frames.len() as f64 / f64::from(RATE)));
    }
    let doc = g.document(size);
    let path = folder.join("projet.objekat.json");
    let text = serde_json::to_vec_pretty(&doc).map_err(|e| e.to_string())?;
    std::fs::write(&path, text).map_err(|e| e.to_string())?;
    Ok(path)
}

/// WAV 16 bits stéréo.
pub fn write_wav(path: &Path, rate: u32, frames: &[[f32; 2]]) -> std::io::Result<()> {
    let bytes = (frames.len() * 4) as u32;
    let mut out = Vec::with_capacity(44 + bytes as usize);
    out.extend(b"RIFF");
    out.extend((36 + bytes).to_le_bytes());
    out.extend(b"WAVEfmt ");
    out.extend(16u32.to_le_bytes());
    for v in [1u16, 2] {
        out.extend(v.to_le_bytes());
    }
    out.extend(rate.to_le_bytes());
    out.extend((rate * 4).to_le_bytes());
    for v in [4u16, 16] {
        out.extend(v.to_le_bytes());
    }
    out.extend(b"data");
    out.extend(bytes.to_le_bytes());
    for s in frames.iter().flatten() {
        out.extend(((s.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
    }
    std::fs::File::create(path)?.write_all(&out)
}

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> f64 {
        // xorshift64*
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        (self.0.wrapping_mul(0x2545_F491_4F6C_DD1D) >> 11) as f64 / (1u64 << 53) as f64
    }
    fn range(&mut self, a: f64, b: f64) -> f64 {
        a + (b - a) * self.next()
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() * n as f64) as usize
    }
    fn chance(&mut self, p: f64) -> bool {
        self.next() < p
    }
}

struct Gen {
    rng: Rng,
    files: Vec<(String, f64)>,
    made: usize,
    ids: u64,
}

const STEMS: [&str; 6] = ["Main", "Voix", "Matières", "Graves", "Rythme", "Espaces"];

fn stem_id(i: usize) -> String {
    format!("00000000-0000-4000-A000-{i:012X}")
}

impl Gen {
    fn id(&mut self) -> String {
        self.ids += 1;
        format!("00000000-0000-4000-8000-{:012X}", self.ids)
    }

    fn sound(&mut self, kind: usize, seconds: f64) -> Vec<[f32; 2]> {
        let pitch = self.rng.range(60.0, 500.0);
        let mut smooth = 0.0;
        (0..(seconds * f64::from(RATE)) as usize)
            .map(|i| {
                let t = i as f64 / f64::from(RATE);
                let tone = (t * pitch * std::f64::consts::TAU).sin();
                let noise = self.rng.range(-1.0, 1.0);
                smooth += (noise - smooth) * 0.05;
                let s = match kind {
                    0 => tone * (-t * 1.5).exp(),
                    1 => smooth * 2.0 * (0.5 + 0.5 * (t * 0.9).sin()),
                    2 => noise * (-(t * 6.0).fract() * 9.0).exp(),
                    3 => tone * (0.4 + 0.3 * (t * 2.3).sin()),
                    _ => tone * noise * (-(t * 0.7).fract() * 4.0).exp(),
                } * 0.8;
                [s as f32, (s * (0.75 + 0.25 * (t * 3.0).sin())) as f32]
            })
            .collect()
    }

    fn object(&mut self, start: f64, duration: f64, lane: i32, kind: Value) -> Value {
        self.made += 1;
        let fade = |r: &mut Rng| if r.chance(0.5) { (r.range(0.05, 0.4) * duration * 1e4).round() / 1e4 } else { 0.0 };
        let (a, b) = (fade(&mut self.rng), fade(&mut self.rng));
        let mut o = json!({
            "id": self.id(), "startTime": start, "duration": duration, "lane": lane,
            "volume": -(self.rng.below(9) as i32), "pan": 0, "fadeIn": a, "fadeOut": b,
            "isMuted": self.rng.chance(0.04), "stemID": stem_id(self.rng.below(STEMS.len())),
            "plugins": [], "kind": kind,
        });
        let shape = ["convex", "concave", "sCurve", "sCurveInverse"][self.rng.below(4)];
        if a > 0.0 && self.rng.chance(0.5) {
            o["fadeInCurve"] = json!({"shape": shape, "amount": 0.5});
        }
        if b > 0.0 && self.rng.chance(0.5) {
            o["fadeOutCurve"] = json!({"shape": shape, "amount": 0.4});
        }
        if self.rng.chance(0.15) {
            o["colorHex"] = json!(["#FF8A00", "#00C8FF", "#FFFFFF", "#00FF5A"][self.rng.below(4)]);
        }
        o
    }

    fn clip(&mut self, start: f64, lane: i32) -> (Value, f64) {
        let (path, file) = self.files[self.rng.below(self.files.len())].clone();
        let speed = if self.rng.chance(0.15) { [0.5, 1.5, 2.0][self.rng.below(3)] } else { 1.0 };
        let offset = self.rng.range(0.0, file * 0.3);
        let mut duration = (file - offset) / speed * self.rng.range(0.4, 1.0);
        let looped = self.rng.chance(0.08);
        let kind = json!({"type": "clip", "filePath": path, "sourceOffset": offset, "fileDuration": file,
            "speedRatio": speed, "isReversed": self.rng.chance(0.1)});
        let pattern = duration;
        if looped {
            duration *= 2.5;
        }
        let mut o = self.object(start, duration, lane, kind);
        if looped {
            o["loopEnabled"] = json!(true);
            o["loopRangeStart"] = json!(0);
            o["loopRangeEnd"] = json!(pattern);
        }
        (o, duration)
    }

    fn midi(&mut self, start: f64, lane: i32) -> (Value, f64) {
        let beats = 4.0 * (1 + self.rng.below(4)) as f64;
        let notes: Vec<Value> = (0..beats as usize * 2)
            .map(|i| {
                json!({"id": self.id(), "pitch": 48 + self.rng.below(30), "startBeat": i as f64 * 0.5,
                    "lengthBeats": self.rng.range(0.2, 1.2), "velocity": 40 + self.rng.below(88)})
            })
            .collect();
        let duration = beats * 60.0 / TEMPO;
        let mut o = self.object(start, duration, lane, json!({"type": "midiClip", "notes": notes, "lengthBeats": beats}));
        if self.rng.chance(0.5) {
            o["label"] = json!(["Piano préparé", "Nappe", "Ostinato"][self.rng.below(3)]);
        }
        (o, duration)
    }

    fn group(&mut self, start: f64, lane: i32, depth: u32) -> (Value, f64) {
        let lanes = 2 + self.rng.below(3) as i32;
        let mut children = vec![];
        let mut end = start;
        for l in 0..lanes {
            let mut t = start + self.rng.range(0.0, 2.0);
            for _ in 0..1 + self.rng.below(3) {
                let (o, d) = self.any(t, l, depth + 1);
                children.push(o);
                t += d + self.rng.range(0.1, 2.0);
                end = end.max(t);
            }
        }
        let open = self.rng.chance(0.12);
        let duration = end - start;
        let mut o = self.object(start, duration, lane, json!({"type": "group", "children": children, "isExpanded": open}));
        if self.rng.chance(0.4) {
            o["label"] = json!(["Scène", "Forêt", "Orage — prise 2", "Chœur"][self.rng.below(4)]);
        }
        (o, duration)
    }

    fn any(&mut self, start: f64, lane: i32, depth: u32) -> (Value, f64) {
        let group = if depth < 3 { 0.10 } else { 0.0 };
        match self.rng.next() {
            x if x < group => self.group(start, lane, depth),
            x if x < group + 0.15 => self.midi(start, lane),
            x if x < group + 0.18 => {
                let d = self.rng.range(4.0, 12.0);
                let mut o = self.object(start, d, lane, json!({"type": "aux"}));
                o["label"] = json!("Réverbe");
                (o, d)
            }
            _ => self.clip(start, lane),
        }
    }

    fn document(&mut self, size: &Size) -> Value {
        let mut items = vec![];
        let mut ends: Vec<f64> = (0..size.lanes).map(|_| self.rng.range(0.0, 3.0)).collect();
        while self.made < size.objects {
            // La ligne la moins remplie : le projet reste compact.
            let lane = (0..ends.len()).min_by(|a, b| ends[*a].total_cmp(&ends[*b])).unwrap_or(0);
            let (o, d) = self.any(ends[lane], lane as i32, 0);
            items.push(o);
            ends[lane] += d + self.rng.range(0.0, 3.0);
        }
        let mut bus = self.object(0.0, 4.0, size.lanes, json!({"type": "aux"}));
        bus["label"] = json!("Écho infini");
        bus["isInfinite"] = json!(true);
        items.push(bus);
        let stems: Vec<Value> = STEMS
            .iter()
            .enumerate()
            .map(|(i, n)| {
                json!({"id": stem_id(i), "name": n, "colorIndex": i, "format": "stereo", "plugins": [],
                    "routeToMain": true, "muted": false})
            })
            .collect();
        json!({
            "_readme": ["Projet synthétique du prototype Rust."], "version": crate::load::FORMAT, "tempo": TEMPO,
            "timeSigNumerator": 4, "timeSigDenominator": 4, "gridMode": "Time", "snapEnabled": true,
            "stems": stems, "items": items,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Items, Kind};

    fn depth(items: &Items) -> usize {
        items.iter().filter_map(|o| o.children()).map(|c| 1 + depth(c)).max().unwrap_or(0)
    }

    #[test]
    fn what_is_generated_is_fully_understood() {
        // Peu de sons, mais le vrai nombre d'objets.
        let d = std::env::temp_dir().join(format!("objekat-proto-gen-{}", std::process::id()));
        let path = project(&d, &Size { files: 2, ..BIG }).unwrap();
        let before = std::fs::read(&path).unwrap();
        let (p, r) = crate::load::open(&path).unwrap();
        assert!(r.objects >= 2_000, "{}", r.objects);
        assert!(r.ignored.is_empty() && r.unknown.is_empty() && r.repaired.is_empty(), "{r:?}");
        assert!(depth(&p.items) >= 2 && p.stems.len() == 6 && p.name == "projet");
        for want in [|k: &Kind| matches!(k, Kind::Midi { .. }), |k: &Kind| matches!(k, Kind::Aux)] {
            assert!(p.items.iter().any(|o| want(&o.kind)));
        }
        let Some(Kind::Clip(c)) = p.items.iter().map(|o| &o.kind).find(|k| matches!(k, Kind::Clip(_))) else { panic!() };
        assert!(c.path.exists());
        assert_eq!(before, std::fs::read(&path).unwrap(), "ouvrir n'écrit rien");
        std::fs::remove_dir_all(d).unwrap();
    }
}
