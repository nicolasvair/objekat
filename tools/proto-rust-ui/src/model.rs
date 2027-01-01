//! Le modèle en mémoire. Les nœuds sont des `Arc` : copier un arbre entier (un pas d'annulation)
//! ne coûte que le premier niveau, et modifier un objet ne recopie que son chemin.
use std::path::PathBuf;
use std::sync::Arc;

/// Identifiant interne, unique par construction. Les UUID du fichier peuvent manquer ou se répéter.
pub type Id = u32;
pub type Rgb = [u8; 3];
pub type Items = Vec<Arc<Object>>;

/// Plus petite durée qu'un rognage laisse, en secondes.
pub const MIN_DURATION: f64 = 0.01;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FadeShape {
    Linear,
    Convex,
    Concave,
    SCurve,
    SCurveInverse,
}

/// Même formule que `FadeCurve.swift` : une puissance, dont l'exposant est `8 ^ amount`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct FadeCurve {
    pub shape: FadeShape,
    pub amount: f64,
}

impl FadeCurve {
    pub const LINEAR: Self = Self { shape: FadeShape::Linear, amount: 0.0 };

    pub fn gain(&self, alpha: f64) -> f64 {
        let a = alpha.clamp(0.0, 1.0);
        if self.shape == FadeShape::Linear || self.amount <= 0.0 {
            return a;
        }
        let p = 8f64.powf(self.amount.min(1.0));
        let hollow = matches!(self.shape, FadeShape::Concave | FadeShape::SCurve);
        let e = if hollow { p } else { 1.0 / p };
        match self.shape {
            FadeShape::Convex | FadeShape::Concave => a.powf(e),
            _ if a < 0.5 => 0.5 * (2.0 * a).powf(e),
            _ => 1.0 - 0.5 * (2.0 - 2.0 * a).powf(e),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Note {
    pub pitch: u8,
    pub start: f64,
    pub length: f64,
    pub velocity: u8,
    pub disabled: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Clip {
    pub path: Arc<PathBuf>,
    /// Début de la plage lue, en secondes de SOURCE : `[offset, offset + durée × vitesse]`.
    pub offset: f64,
    /// 0 = inconnue.
    pub file_duration: f64,
    pub speed: f64,
    pub reversed: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Kind {
    Clip(Clip),
    Group(Items),
    Aux,
    /// `origin` : le temps (en noires, dans le repère des notes) qui tombe au bord gauche du clip.
    /// Rogner la tête ne touche donc jamais aux notes.
    Midi { notes: Arc<Vec<Note>>, origin: f64 },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Channels {
    Both,
    Left,
    Right,
    Sum,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Object {
    pub id: Id,
    /// Secondes ABSOLUES, y compris pour l'enfant d'un groupe.
    pub start: f64,
    pub duration: f64,
    /// Ligne de BASE dans son conteneur ; la ligne affichée est l'affaire de `layout`.
    pub lane: i32,
    pub volume_db: f64,
    pub pan: f64,
    pub fade_in: f64,
    pub fade_out: f64,
    pub fade_in_curve: FadeCurve,
    pub fade_out_curve: FadeCurve,
    pub muted: bool,
    /// Indice dans `Project::stems` ; 0 = le Main.
    pub stem: usize,
    pub label: Option<String>,
    /// Couleur propre de l'objet : elle ne teinte que le bandeau du nom.
    pub color: Option<Rgb>,
    pub infinite: bool,
    /// Motif répété, en secondes LOCALES à l'objet.
    pub loop_range: Option<(f64, f64)>,
    /// Une image (piste vidéo) : pas de forme d'onde.
    pub picture: bool,
    /// Exemplaire d'un objet consolidé.
    pub consolidated: bool,
    /// Canaux écoutés d'un fichier stéréo.
    pub channels: Channels,
    pub kind: Kind,
}

impl Object {
    pub fn new(id: Id, start: f64, duration: f64, lane: i32, kind: Kind) -> Self {
        Self {
            id,
            start,
            duration,
            lane,
            volume_db: 0.0,
            pan: 0.0,
            fade_in: 0.0,
            fade_out: 0.0,
            fade_in_curve: FadeCurve::LINEAR,
            fade_out_curve: FadeCurve::LINEAR,
            muted: false,
            stem: 0,
            label: None,
            color: None,
            infinite: false,
            loop_range: None,
            picture: false,
            consolidated: false,
            channels: Channels::Both,
            kind,
        }
    }

    pub fn end(&self) -> f64 {
        self.start + self.duration
    }

    pub fn children(&self) -> Option<&Items> {
        match &self.kind {
            Kind::Group(c) => Some(c),
            _ => None,
        }
    }

    /// Le gain de la fenêtre de l'objet (fondus seuls) à `t` secondes de son début.
    pub fn fade_gain(&self, t: f64) -> f64 {
        let mut g = 1.0;
        if self.fade_in > 0.0 && t < self.fade_in {
            g *= self.fade_in_curve.gain(t / self.fade_in);
        }
        let left = self.duration - t;
        if self.fade_out > 0.0 && left < self.fade_out {
            g *= self.fade_out_curve.gain(left / self.fade_out);
        }
        g
    }

    /// Nom affiché : celui qu'on a tapé, sinon celui du contenu.
    pub fn display_name(&self) -> String {
        if let Some(l) = &self.label {
            return l.clone();
        }
        match &self.kind {
            Kind::Clip(c) => {
                c.path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "?".into())
            }
            Kind::Aux => "Aux".into(),
            Kind::Midi { .. } => "MIDI".into(),
            Kind::Group(children) => {
                let mut order: Vec<_> = children.iter().collect();
                order.sort_by(|a, b| a.lane.cmp(&b.lane).then(a.start.total_cmp(&b.start)));
                let mut out = String::new();
                for c in order {
                    if out.chars().count() > 40 {
                        if !out.ends_with('…') {
                            out.push('…');
                        }
                        break;
                    }
                    if !out.is_empty() {
                        out.push_str(" + ");
                    }
                    out.push_str(&c.display_name());
                }
                if out.is_empty() { "Groupe".into() } else { out }
            }
        }
    }

    /// Combien de tours de boucle un clip lit, et où : voir `reading`.
    pub fn reading(&self) -> Option<Reading> {
        let Kind::Clip(c) = &self.kind else { return None };
        let span = self.duration * c.speed;
        let entry = if c.reversed { c.offset + span } else { c.offset };
        let dir = if c.reversed { -1.0 } else { 1.0 };
        let lap = self.loop_range.and_then(|(a, b)| {
            let length = (b - a) * c.speed;
            (length > 1e-6).then_some(Lap { x_in: a * c.speed, length })
        });
        Some(Reading { entry, dir, speed: c.speed, lap })
    }

    /// Volume, panoramique et vitesse, quand ils diffèrent du neutre (`timelineMetaSummary`).
    pub fn meta(&self) -> String {
        let mut parts = vec![];
        let v = self.volume_db;
        if v <= -96.0 {
            parts.push("-∞ dB".into());
        } else if v.abs() >= 0.05 {
            parts.push(if (v - v.round()).abs() < 0.05 { format!("{v:.0} dB") } else { format!("{v:.1} dB") });
        }
        if self.pan.abs() >= 0.01 {
            parts.push(format!("{}{:.0}", if self.pan < 0.0 { "L" } else { "R" }, self.pan.abs() * 100.0));
        }
        if let Kind::Clip(c) = &self.kind
            && (c.speed - 1.0).abs() >= 0.01
        {
            parts.push(format!("×{:.2}", c.speed));
        }
        parts.join(" · ")
    }

    /// Décale l'objet et tout ce qu'il contient.
    pub fn shift(&mut self, dt: f64) {
        self.start += dt;
        if let Kind::Group(children) = &mut self.kind {
            for c in children {
                Arc::make_mut(c).shift(dt);
            }
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Lap {
    pub x_in: f64,
    pub length: f64,
}

/// Ce qu'un clip lit de son fichier : boucle, inversion et vitesse ensemble (`ClipReading.swift`).
#[derive(Clone, Copy, Debug)]
pub struct Reading {
    entry: f64,
    dir: f64,
    speed: f64,
    pub lap: Option<Lap>,
}

impl Reading {
    /// Position dans le fichier (secondes) lue à `t` secondes du début du bloc.
    pub fn source_at(&self, t: f64) -> f64 {
        let x = t * self.speed;
        let x = match self.lap {
            Some(l) => l.x_in + (x - l.x_in.min(0.0)).rem_euclid(l.length),
            None => x,
        };
        self.entry + self.dir * x
    }

    /// La plage du fichier couverte par `[t0, t1]`, dans l'ordre croissant.
    pub fn span(&self, t0: f64, t1: f64) -> (f64, f64) {
        let travel = (t1 - t0) * self.speed;
        let (a, travel) = match self.lap {
            // Plus d'un tour dans la même colonne : tout le motif.
            Some(l) if travel >= l.length => (self.entry + self.dir * l.x_in, l.length),
            _ => (self.source_at(t0), travel),
        };
        let b = a + self.dir * travel;
        (a.min(b), a.max(b))
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Stem {
    pub name: String,
    pub color: Rgb,
    pub muted: bool,
}

#[derive(Clone, Debug)]
pub struct Project {
    pub name: String,
    pub items: Items,
    /// Jamais vide : le premier est le Main.
    pub stems: Vec<Stem>,
    pub tempo: f64,
    pub beats_per_bar: u32,
    pub grid_in_bars: bool,
    pub snap: bool,
    /// px/s, hauteur de bloc, défilement : la vue enregistrée, si elle est utilisable.
    pub view: Option<(f64, f64, f64, f64)>,
    /// Groupes ouverts dans le fichier.
    pub expanded: Vec<Id>,
    pub next_id: Id,
}

impl Project {
    pub fn empty() -> Self {
        Self {
            name: "Sans titre".into(),
            items: vec![],
            stems: vec![Stem { name: "Main".into(), color: STEM_COLORS[0], muted: false }],
            tempo: 120.0,
            beats_per_bar: 4,
            grid_in_bars: false,
            snap: true,
            view: None,
            expanded: vec![],
            next_id: 1,
        }
    }
}

/// `ObjekatPalette.stemsHex`.
pub const STEM_COLORS: [Rgb; 9] = [
    hex(0x0070EC), hex(0x6C2DFC), hex(0xE50080), hex(0xB09300), hex(0x50A600),
    hex(0x0093B5), hex(0xEB0E00), hex(0xC200E3), hex(0xE27000),
];

/// `ObjekatPalette.objectsHex` (les pastels des anciens projets).
pub const OBJECT_COLORS: [Rgb; 16] = [
    hex(0xFFA1AA), hex(0xFFAA86), hex(0xFFB966), hex(0xFFCC3E), hex(0xF5E322), hex(0xC9F045),
    hex(0x9AF57F), hex(0x72EFAC), hex(0x49ECD0), hex(0x4CEBF6), hex(0x6DD8FF), hex(0x8DC6FF),
    hex(0xA2B4FF), hex(0xCBB3FF), hex(0xF0A9FF), hex(0xFDA5D8),
];

pub const fn hex(v: u32) -> Rgb {
    [(v >> 16) as u8, (v >> 8) as u8, v as u8]
}

// --- L'arbre -------------------------------------------------------------------------------------

pub fn find(items: &[Arc<Object>], id: Id) -> Option<&Arc<Object>> {
    items.iter().find_map(|o| {
        if o.id == id { Some(o) } else { o.children().and_then(|c| find(c, id)) }
    })
}

/// Modifie un objet en place ; `false` s'il n'existe pas.
pub fn update(items: &mut Items, id: Id, f: &mut dyn FnMut(&mut Object)) -> bool {
    for o in items.iter_mut() {
        if o.id == id {
            f(Arc::make_mut(o));
            return true;
        }
        // On ne déplie (et ne recopie) un groupe que s'il contient l'objet.
        if o.children().is_some_and(|c| find(c, id).is_some())
            && let Kind::Group(children) = &mut Arc::make_mut(o).kind
        {
            return update(children, id, f);
        }
    }
    false
}

pub fn remove(items: &mut Items, id: Id) -> Option<Arc<Object>> {
    if let Some(i) = items.iter().position(|o| o.id == id) {
        return Some(items.remove(i));
    }
    for o in items.iter_mut() {
        if o.children().is_some_and(|c| find(c, id).is_some())
            && let Kind::Group(children) = &mut Arc::make_mut(o).kind
        {
            return remove(children, id);
        }
    }
    None
}

pub fn count(items: &[Arc<Object>]) -> usize {
    items.iter().map(|o| 1 + o.children().map_or(0, |c| count(c))).sum()
}
