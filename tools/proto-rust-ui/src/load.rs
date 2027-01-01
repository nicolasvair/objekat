//! Lecture TOLÉRANTE d'une session (`.objekat`, `.objekat.json`, `.json`), format 60.
//! Rien n'est jamais écrit. Ce qui n'est pas compris est ignoré et compté dans le `Report`.
use crate::model::*;
use serde_json::{Map, Value};
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::Arc;

pub const FORMAT: i64 = 60;
/// Au-delà, une valeur ne peut être qu'une erreur ; en deçà, le dessin reste exact.
const MAX_TIME: f64 = 1e7;
const MAX_LANE: i64 = 100_000;

#[derive(Clone, Debug, Default)]
pub struct Report {
    pub version: Option<i64>,
    pub objects: usize,
    /// Objets ou éléments laissés de côté, par raison.
    pub ignored: BTreeMap<String, usize>,
    /// Champs que le prototype ne connaît pas.
    pub unknown: BTreeMap<String, usize>,
    /// Champs connus du format, présents, mais que le prototype ne montre pas.
    pub not_shown: BTreeMap<String, usize>,
    /// Valeurs illisibles remplacées par leur valeur par défaut.
    pub repaired: BTreeMap<String, usize>,
}

impl Report {
    pub fn lines(&self) -> Vec<String> {
        let mut out = vec![];
        out.push(match self.version {
            Some(FORMAT) => format!("Format {FORMAT}."),
            Some(v) if v > FORMAT => format!("Format {v}, plus récent que {FORMAT} : lecture partielle possible."),
            Some(v) if v <= 24 => format!("Format {v} : Objekat n'ouvre plus ces projets, lecture sans garantie."),
            Some(v) => format!("Format {v}, plus ancien que {FORMAT}."),
            None => "Aucun numéro de format.".into(),
        });
        out.push(format!("{} objets lus.", self.objects));
        for (title, map) in [
            ("Ignoré", &self.ignored),
            ("Champ inconnu", &self.unknown),
            ("Valeur illisible, remplacée", &self.repaired),
            ("Présent mais non montré", &self.not_shown),
        ] {
            for (what, n) in map {
                out.push(format!("{title} : {what} × {n}"));
            }
        }
        out
    }
}

pub fn open(path: &Path) -> Result<(Project, Report), String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{} : {e}", path.display()))?;
    let folder = path.parent().unwrap_or(Path::new(""));
    let (mut project, report) = parse(&bytes, folder)?;
    let file = path.file_name().unwrap_or_default().to_string_lossy();
    let name = file.trim_end_matches(".json").trim_end_matches(".objekat");
    project.name = name.to_owned();
    Ok((project, report))
}

pub fn parse(bytes: &[u8], folder: &Path) -> Result<(Project, Report), String> {
    let bytes = bytes.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(bytes);
    let root: Value = serde_json::from_slice(bytes).map_err(|e| format!("JSON illisible : {e}"))?;
    let Value::Object(root) = root else { return Err("Ce JSON n'est pas une session Objekat.".into()) };
    if !root.contains_key("items") && !root.contains_key("version") {
        return Err("Ce JSON n'est pas une session Objekat (ni `items` ni `version`).".into());
    }
    let mut l = Loader { folder, report: Report::default(), stems: HashMap::new(), next_id: 1, expanded: vec![] };
    let mut p = Project::empty();
    l.keys(
        &root,
        "projet",
        &[
            "_readme", "version", "items", "stems", "tempo", "timeSigNumerator", "timeSigDenominator", "gridMode",
            "snapEnabled", "viewport",
        ],
        &[
            "timeLocked", "pitchGrid", "leftPanel", "imageSynoptics", "markerLanes", "comments", "fxLinks",
            "canvasSettings", "recordInputs", "inputChains", "midiSequences", "controlMappings", "exportPrefs", "osc",
            "customScripts", "extensions", "editorLocks", "audioLocks", "objectDefinitions",
        ],
    );
    l.report.version = root.get("version").and_then(Value::as_i64);
    p.tempo = l.num(&root, "projet", "tempo", 120.0).clamp(1.0, 1000.0);
    p.beats_per_bar = l.num(&root, "projet", "timeSigNumerator", 4.0).clamp(1.0, 64.0) as u32;
    p.grid_in_bars = l.text(&root, "projet", "gridMode").is_some_and(|m| m == "BPM");
    p.snap = l.flag(&root, "projet", "snapEnabled", true);
    if let Some(Value::Object(v)) = root.get("viewport") {
        let mut g = |k| l.num(v, "viewport", k, 0.0);
        let view = (g("pixelsPerSecond"), g("blockHeight"), g("scrollX"), g("scrollY"));
        if view.0 > 0.0 && view.1 > 0.0 {
            p.view = Some(view);
        }
    }
    let stems = l.stems(root.get("stems"));
    if !stems.is_empty() {
        p.stems = stems;
    }
    p.items = l.items(root.get("items"), "projet.items");
    p.expanded = l.expanded;
    p.next_id = l.next_id;
    l.report.objects = count(&p.items);
    Ok((p, l.report))
}

struct Loader<'a> {
    folder: &'a Path,
    report: Report,
    stems: HashMap<String, usize>,
    next_id: Id,
    expanded: Vec<Id>,
}

fn bump(map: &mut BTreeMap<String, usize>, key: impl Into<String>) {
    *map.entry(key.into()).or_default() += 1;
}

/// Une valeur qui ne dit rien : absente, fausse, nulle, vide.
fn says_nothing(v: &Value) -> bool {
    match v {
        Value::Null | Value::Bool(false) => true,
        Value::Array(a) => a.is_empty(),
        Value::Object(o) => o.is_empty(),
        Value::Number(n) => n.as_f64() == Some(0.0),
        Value::String(s) => s.is_empty(),
        Value::Bool(true) => false,
    }
}

impl Loader<'_> {
    fn keys(&mut self, o: &Map<String, Value>, ctx: &str, read: &[&str], not_shown: &[&str]) {
        for (k, v) in o {
            if read.contains(&k.as_str()) {
                continue;
            }
            if not_shown.contains(&k.as_str()) {
                if !says_nothing(v) {
                    bump(&mut self.report.not_shown, format!("{ctx}.{k}"));
                }
            } else {
                bump(&mut self.report.unknown, format!("{ctx}.{k}"));
            }
        }
    }

    fn num(&mut self, o: &Map<String, Value>, ctx: &str, key: &str, default: f64) -> f64 {
        match o.get(key) {
            None | Some(Value::Null) => default,
            Some(v) => v.as_f64().filter(|n| n.is_finite()).unwrap_or_else(|| {
                bump(&mut self.report.repaired, format!("{ctx}.{key}"));
                default
            }),
        }
    }

    /// Un nombre borné ; ce qui dépasse est ramené au bord et compté.
    fn bounded(&mut self, o: &Map<String, Value>, ctx: &str, key: &str, default: f64, lo: f64, hi: f64) -> f64 {
        let n = self.num(o, ctx, key, default);
        if n < lo || n > hi {
            bump(&mut self.report.repaired, format!("{ctx}.{key}"));
        }
        n.clamp(lo, hi)
    }

    fn flag(&mut self, o: &Map<String, Value>, ctx: &str, key: &str, default: bool) -> bool {
        match o.get(key) {
            None | Some(Value::Null) => default,
            Some(Value::Bool(b)) => *b,
            Some(_) => {
                bump(&mut self.report.repaired, format!("{ctx}.{key}"));
                default
            }
        }
    }

    fn text<'v>(&mut self, o: &'v Map<String, Value>, ctx: &str, key: &str) -> Option<&'v str> {
        match o.get(key) {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) => Some(s),
            Some(_) => {
                bump(&mut self.report.repaired, format!("{ctx}.{key}"));
                None
            }
        }
    }

    fn array<'v>(&mut self, v: Option<&'v Value>, ctx: &str) -> &'v [Value] {
        match v {
            None | Some(Value::Null) => &[],
            Some(Value::Array(a)) => a,
            Some(_) => {
                bump(&mut self.report.repaired, ctx);
                &[]
            }
        }
    }

    fn stems(&mut self, v: Option<&Value>) -> Vec<Stem> {
        let old_palette = self.report.version.is_some_and(|v| v < 57);
        let mut out = vec![];
        for s in self.array(v, "projet.stems") {
            let Value::Object(s) = s else {
                bump(&mut self.report.ignored, "stem illisible");
                continue;
            };
            self.keys(
                s,
                "stem",
                &["id", "name", "colorIndex", "colorHex", "muted"],
                &["format", "gainDb", "plugins", "chainInGainDb", "chainOutGainDb", "routeToMain", "outputPair", "latency"],
            );
            let mut index = self.num(s, "stem", "colorIndex", 0.0) as i64;
            let mut free = s.get("colorHex").and_then(Value::as_u64).filter(|n| *n <= 0xFF_FFFF);
            if old_palette {
                // Avant le format 57, la palette avait dix couleurs (`StemFormat57.swift`).
                index = index.rem_euclid(10);
                if index == 7 {
                    free = Some(0x009873);
                } else if index > 7 {
                    index -= 1;
                }
            }
            let color = match free {
                Some(c) => hex(c as u32),
                None => STEM_COLORS[index.rem_euclid(9) as usize],
            };
            if let Some(id) = self.text(s, "stem", "id") {
                self.stems.insert(id.to_ascii_uppercase(), out.len());
            }
            let name = self.text(s, "stem", "name").unwrap_or("Stem").to_owned();
            let muted = self.flag(s, "stem", "muted", false);
            out.push(Stem { name, color, muted });
        }
        out
    }

    fn items(&mut self, v: Option<&Value>, ctx: &str) -> Items {
        self.array(v, ctx).iter().filter_map(|v| self.object(v)).map(Arc::new).collect()
    }

    fn object(&mut self, v: &Value) -> Option<Object> {
        const C: &str = "objet";
        let Value::Object(o) = v else {
            bump(&mut self.report.ignored, "objet illisible");
            return None;
        };
        let Some(Value::Object(k)) = o.get("kind") else {
            bump(&mut self.report.ignored, "objet sans `kind`");
            return None;
        };
        for key in ["startTime", "duration"] {
            if o.get(key).and_then(Value::as_f64).is_none() {
                bump(&mut self.report.ignored, format!("objet sans `{key}`"));
                return None;
            }
        }
        let id = self.next_id;
        self.next_id += 1;
        let kind = self.kind(k, id)?;
        self.keys(
            o,
            C,
            &[
                "id", "startTime", "duration", "lane", "volume", "pan", "fadeIn", "fadeOut", "fadeInCurve", "fadeOutCurve",
                "isMuted", "stemID", "label", "colorIndex", "colorHex", "kind", "isInfinite", "loopEnabled",
                "loopRangeStart", "loopRangeEnd", "video", "definitionID", "channelMode",
            ],
            &[
                "plugins", "instruments", "sends", "baseBPM", "chainInGainDb", "chainOutGainDb", "pianoRollOpen",
                "automation", "automationOpen", "automationTouch", "heldLength", "markers", "comments", "fileSize",
                "araSource", "recordInput", "recordTakeMode", "recordMidiInput", "zoneInstruments",
                "midiSequence", "midiExpressions", "mpe", "tuningRole", "videoEffects",
            ],
        );
        let start = self.bounded(o, C, "startTime", 0.0, -MAX_TIME, MAX_TIME);
        let duration = self.bounded(o, C, "duration", 1.0, 1e-6, MAX_TIME);
        let lane = self.bounded(o, C, "lane", 0.0, 0.0, MAX_LANE as f64) as i32;
        let mut out = Object::new(id, start, duration, lane, kind);
        out.volume_db = self.num(o, C, "volume", 0.0).min(24.0);
        out.pan = self.num(o, C, "pan", 0.0).clamp(-1.0, 1.0);
        out.fade_in = self.bounded(o, C, "fadeIn", 0.0, 0.0, MAX_TIME);
        out.fade_out = self.bounded(o, C, "fadeOut", 0.0, 0.0, MAX_TIME);
        out.fade_in_curve = self.curve(o.get("fadeInCurve"));
        out.fade_out_curve = self.curve(o.get("fadeOutCurve"));
        out.muted = self.flag(o, C, "isMuted", false);
        if let Some(s) = self.text(o, C, "stemID") {
            match self.stems.get(&s.to_ascii_uppercase()) {
                Some(i) => out.stem = *i,
                None => bump(&mut self.report.repaired, "objet.stemID (stem absent, Main à la place)"),
            }
        }
        out.label = self.text(o, C, "label").filter(|l| !l.is_empty()).map(str::to_owned);
        out.color = self.color(o);
        out.infinite = self.flag(o, C, "isInfinite", false) && matches!(out.kind, Kind::Aux | Kind::Group(_));
        if self.flag(o, C, "loopEnabled", false) {
            let a = self.num(o, C, "loopRangeStart", 0.0);
            let b = self.num(o, C, "loopRangeEnd", 0.0);
            out.loop_range = (b > a).then_some((a, b));
        }
        out.picture = o.get("video").is_some_and(|v| !v.is_null());
        out.consolidated = o.get("definitionID").is_some_and(|v| !v.is_null());
        out.channels = match self.text(o, C, "channelMode") {
            Some("l") => Channels::Left,
            Some("r") => Channels::Right,
            Some("c") => Channels::Sum,
            _ => Channels::Both,
        };
        Some(out)
    }

    fn color(&mut self, o: &Map<String, Value>) -> Option<Rgb> {
        let free = match o.get("colorHex") {
            Some(Value::String(s)) => u32::from_str_radix(s.trim_start_matches('#'), 16).ok(),
            Some(v) => v.as_u64().and_then(|n| u32::try_from(n).ok()),
            None => None,
        };
        if let Some(c) = free.filter(|c| *c <= 0xFF_FFFF) {
            return Some(hex(c));
        }
        let i = o.get("colorIndex")?.as_i64()?;
        Some(OBJECT_COLORS[i.rem_euclid(16) as usize])
    }

    /// Deux écritures : `"convex"` (courbure entière) ou `{shape, amount}`.
    fn curve(&mut self, v: Option<&Value>) -> FadeCurve {
        let (name, amount) = match v {
            None | Some(Value::Null) => return FadeCurve::LINEAR,
            Some(Value::String(s)) => (s.as_str(), 1.0),
            Some(Value::Object(o)) => (
                o.get("shape").and_then(Value::as_str).unwrap_or("linear"),
                o.get("amount").and_then(Value::as_f64).unwrap_or(1.0),
            ),
            Some(_) => ("", 0.0),
        };
        let shape = match name {
            "linear" => FadeShape::Linear,
            "convex" => FadeShape::Convex,
            "concave" => FadeShape::Concave,
            "sCurve" => FadeShape::SCurve,
            "sCurveInverse" => FadeShape::SCurveInverse,
            _ => {
                bump(&mut self.report.repaired, "courbe de fondu");
                FadeShape::Linear
            }
        };
        FadeCurve { shape, amount: amount.clamp(0.0, 1.0) }
    }

    fn kind(&mut self, k: &Map<String, Value>, id: Id) -> Option<Kind> {
        const C: &str = "objet.kind";
        match k.get("type").and_then(Value::as_str) {
            Some("clip") => {
                self.keys(k, C, &["type", "filePath", "sourceOffset", "fileDuration", "speedRatio", "isReversed"], &[]);
                let path = self.text(k, C, "filePath").unwrap_or_default();
                if path.is_empty() {
                    bump(&mut self.report.repaired, "objet.kind.filePath");
                }
                // `join` garde tel quel un chemin absolu.
                let path: PathBuf = self.folder.join(path);
                let mut speed = self.num(k, C, "speedRatio", 1.0);
                if !(1e-3..=1e3).contains(&speed) {
                    bump(&mut self.report.repaired, "objet.kind.speedRatio");
                    speed = 1.0;
                }
                Some(Kind::Clip(Clip {
                    path: Arc::new(path),
                    offset: self.bounded(k, C, "sourceOffset", 0.0, -MAX_TIME, MAX_TIME),
                    file_duration: self.bounded(k, C, "fileDuration", 0.0, 0.0, MAX_TIME),
                    speed,
                    reversed: self.flag(k, C, "isReversed", false),
                }))
            }
            Some("group") => {
                self.keys(k, C, &["type", "children", "isExpanded"], &[]);
                if self.flag(k, C, "isExpanded", false) {
                    self.expanded.push(id);
                }
                Some(Kind::Group(self.items(k.get("children"), "objet.kind.children")))
            }
            Some("aux") => {
                self.keys(k, C, &["type"], &[]);
                Some(Kind::Aux)
            }
            Some("midiClip") => {
                self.keys(k, C, &["type", "notes", "lengthBeats"], &[]);
                let notes = self.array(k.get("notes"), "objet.kind.notes").iter().filter_map(|n| self.note(n)).collect();
                Some(Kind::Midi { notes: Arc::new(notes), origin: 0.0 })
            }
            Some(other) => {
                let other: String = other.chars().take(40).collect();
                bump(&mut self.report.ignored, format!("objet de type inconnu « {other} »"));
                None
            }
            None => {
                bump(&mut self.report.ignored, "objet sans type");
                None
            }
        }
    }

    fn note(&mut self, v: &Value) -> Option<Note> {
        const C: &str = "note";
        let complete = |o: &Map<String, Value>| {
            ["pitch", "startBeat", "lengthBeats"].iter().all(|k| o.get(*k).is_some_and(Value::is_number))
        };
        let Some(o) = v.as_object().filter(|o| complete(o)) else {
            bump(&mut self.report.ignored, "note incomplète");
            return None;
        };
        self.keys(
            o,
            C,
            &["id", "pitch", "startBeat", "lengthBeats", "velocity", "disabled"],
            &["bend", "pressure", "timbre", "tuningDetached"],
        );
        Some(Note {
            pitch: self.bounded(o, C, "pitch", 60.0, 0.0, 127.0) as u8,
            start: self.bounded(o, C, "startBeat", 0.0, -MAX_TIME, MAX_TIME),
            length: self.bounded(o, C, "lengthBeats", 1.0, 0.0, MAX_TIME),
            velocity: self.bounded(o, C, "velocity", 100.0, 0.0, 127.0) as u8,
            disabled: self.flag(o, C, "disabled", false),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(json: &str) -> (Project, Report) {
        parse(json.as_bytes(), Path::new("dossier")).unwrap()
    }

    #[test]
    fn a_full_object() {
        let (p, r) = read(
            r##"{"_readme":["x"],"version":60,"tempo":90,"gridMode":"BPM",
            "stems":[{"id":"AA","name":"Main","colorIndex":0,"format":"stereo"},
                     {"id":"bb","name":"Voix","colorIndex":4,"format":"stereo"}],
            "items":[{"id":"1","startTime":-1.5,"duration":4,"lane":2,"volume":-6,"pan":0,"fadeIn":1,
              "fadeInCurve":"convex","fadeOutCurve":{"shape":"sCurve","amount":0.5},"stemID":"BB","colorHex":"#102030",
              "loopEnabled":true,"loopRangeStart":0,"loopRangeEnd":2,
              "kind":{"type":"clip","filePath":"samples/é.wav","sourceOffset":1,"fileDuration":9,"speedRatio":2,"isReversed":true}}]}"##,
        );
        let o = &p.items[0];
        assert_eq!((o.start, o.duration, o.lane, o.stem), (-1.5, 4.0, 2, 1));
        assert_eq!(o.color, Some([0x10, 0x20, 0x30]));
        assert_eq!(o.fade_in_curve, FadeCurve { shape: FadeShape::Convex, amount: 1.0 });
        assert_eq!(o.loop_range, Some((0.0, 2.0)));
        let Kind::Clip(c) = &o.kind else { panic!() };
        assert_eq!(**c.path, Path::new("dossier").join("samples/é.wav"));
        assert!(c.reversed && c.speed == 2.0 && p.grid_in_bars && p.tempo == 90.0);
        assert!(r.unknown.is_empty() && r.repaired.is_empty() && r.ignored.is_empty(), "{r:?}");
    }

    #[test]
    fn unknown_things_are_counted_and_siblings_survive() {
        let (p, r) = read(
            r#"{"version":61,"avenir":1,"items":[
            {"startTime":0,"duration":1,"kind":{"type":"hologramme"}},
            {"startTime":0,"duration":1,"parfum":3,"lane":"haut","kind":{"type":"aux"}},
            {"duration":1,"kind":{"type":"aux"}}, 12, {"startTime":0,"duration":1},
            {"startTime":0,"duration":1,"plugins":[{}],"kind":{"type":"group","children":[
               {"startTime":0,"duration":1,"kind":{"type":"midiClip","notes":[{"pitch":60,"startBeat":0,"lengthBeats":1},{"pitch":1},7]}}]}}]}"#,
        );
        assert_eq!((p.items.len(), r.objects), (2, 3));
        assert_eq!(r.ignored.values().sum::<usize>(), 6);
        assert_eq!(r.ignored["objet de type inconnu « hologramme »"], 1);
        assert_eq!((r.unknown["projet.avenir"], r.unknown["objet.parfum"]), (1, 1));
        assert_eq!((r.repaired["objet.lane"], r.not_shown["objet.plugins"]), (1, 1));
        assert!(r.lines()[0].contains("plus récent"));
    }

    #[test]
    fn hostile_values_are_bounded() {
        let (p, _) = read(
            r#"{"version":60,"tempo":0,"stems":{},"viewport":[],"items":[{"startTime":1e300,"duration":-4,"lane":9e18,
            "fadeIn":-1,"stemID":5,"kind":{"type":"clip","speedRatio":0}}]}"#,
        );
        let o = &p.items[0];
        assert!(o.start <= MAX_TIME && o.duration > 0.0 && o.lane <= MAX_LANE as i32 && o.fade_in == 0.0);
        assert!(p.tempo >= 1.0 && p.stems.len() == 1);
    }

    #[test]
    fn what_is_not_a_session_is_an_error() {
        for bad in ["", "[]", "{", "{\"a\":1}", "nul"] {
            assert!(parse(bad.as_bytes(), Path::new("")).is_err(), "{bad}");
        }
        // Trop profond : serde_json refuse, la pile ne déborde pas.
        let deep = format!("{{\"version\":60,\"items\":{}", "[".repeat(100_000));
        assert!(parse(deep.as_bytes(), Path::new("")).is_err());
        assert!(read("\u{feff}{\"version\":60}").0.items.is_empty());
    }

    #[test]
    fn old_stem_palette() {
        let (p, _) = read(
            r#"{"version":56,"stems":[{"id":"a","colorIndex":7},{"id":"b","colorIndex":9}]}"#,
        );
        assert_eq!((p.stems[0].color, p.stems[1].color), (hex(0x009873), STEM_COLORS[8]));
    }
}
