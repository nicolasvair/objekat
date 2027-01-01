//! La géométrie : lignes affichées, vue, et ce qui se trouve sous un point.
//! Le dessin et le hit-test lisent cette définition-ci, et elle seule.
use crate::model::*;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ops::Range;
use std::sync::Arc;

#[derive(Clone, Debug)]
pub struct Entry {
    pub obj: Arc<Object>,
    pub name: Arc<str>,
    /// Ligne AFFICHÉE.
    pub row: i32,
    pub parent: Option<Id>,
    pub depth: u32,
    /// Lignes réservées sous l'objet par son contenu déplié ; 0 = replié.
    pub span: i32,
    /// Un groupe au-dessus (ou l'objet, ou son stem) est muet.
    pub silent: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Layout {
    /// Triées par ligne, puis par début.
    pub entries: Vec<Entry>,
    by_id: HashMap<Id, usize>,
    pub rows: i32,
    pub start: f64,
    pub end: f64,
}

/// Les lignes de base d'un conteneur, et ce que les contenus dépliés poussent vers le bas.
struct Spans(BTreeMap<i32, i32>);

impl Spans {
    fn of(items: &[Arc<Object>], open: &HashSet<Id>) -> Self {
        let mut m = BTreeMap::new();
        for o in items {
            *m.entry(o.lane).or_default() += span(o, open);
        }
        Self(m)
    }

    fn row(&self, lane: i32) -> i32 {
        lane + self.0.range(..lane).map(|(_, s)| s).sum::<i32>()
    }

    /// L'inverse : la première ligne de base dont la ligne affichée atteint `row`.
    fn lane(&self, row: i32) -> i32 {
        let mut pushed = 0;
        for (lane, s) in &self.0 {
            // Toute ligne de base jusqu'à `lane` comprise n'est poussée que par les précédentes.
            if lane + pushed >= row {
                break;
            }
            // `row` tombe dans le contenu déplié de cette ligne : la suivante.
            if lane + 1 + pushed + s > row {
                return lane + 1;
            }
            pushed += s;
        }
        (row - pushed).max(0)
    }
}

fn span(o: &Object, open: &HashSet<Id>) -> i32 {
    match o.children() {
        // Une ligne libre en plus, en bas : de quoi déposer.
        Some(children) if open.contains(&o.id) => occupied(children, open).max(1) + 1,
        _ => 0,
    }
}

fn occupied(items: &[Arc<Object>], open: &HashSet<Id>) -> i32 {
    let spans = Spans::of(items, open);
    items.iter().map(|o| spans.row(o.lane) + 1 + span(o, open)).max().unwrap_or(0)
}

impl Layout {
    pub fn build(items: &[Arc<Object>], stems: &[Stem], open: &HashSet<Id>) -> Self {
        let mut out = Self { rows: occupied(items, open), ..Self::default() };
        out.place(items, stems, open, None, 0, 0, false);
        out.entries.sort_by(|a, b| a.row.cmp(&b.row).then(a.obj.start.total_cmp(&b.obj.start)));
        for (i, e) in out.entries.iter().enumerate() {
            out.by_id.insert(e.obj.id, i);
            if !e.obj.infinite {
                out.start = out.start.min(e.obj.start);
                out.end = out.end.max(e.obj.end());
            }
        }
        out
    }

    #[allow(clippy::too_many_arguments)]
    fn place(
        &mut self, items: &[Arc<Object>], stems: &[Stem], open: &HashSet<Id>, parent: Option<Id>, depth: u32,
        origin: i32, silent: bool,
    ) {
        let spans = Spans::of(items, open);
        for o in items {
            let row = origin + spans.row(o.lane);
            let span = span(o, open);
            let silent = silent || o.muted || stems.get(o.stem).is_some_and(|s| s.muted);
            self.entries.push(Entry {
                obj: o.clone(),
                name: o.display_name().into(),
                row,
                parent,
                depth,
                span,
                silent,
            });
            if let (Some(children), true) = (o.children(), span > 0) {
                self.place(children, stems, open, Some(o.id), depth + 1, row + 1, silent);
            }
        }
    }

    pub fn get(&self, id: Id) -> Option<&Entry> {
        self.by_id.get(&id).map(|i| &self.entries[*i])
    }

    /// Les entrées d'une plage de lignes.
    pub fn in_rows(&self, rows: Range<i32>) -> &[Entry] {
        let a = self.entries.partition_point(|e| e.row < rows.start);
        let b = self.entries.partition_point(|e| e.row < rows.end);
        &self.entries[a..b.max(a)]
    }

    /// `id` ou l'un de ses ancêtres affichés est dans `set`.
    pub fn is_within(&self, id: Id, set: &HashSet<Id>) -> bool {
        let mut at = Some(id);
        while let Some(i) = at {
            if set.contains(&i) {
                return true;
            }
            at = self.get(i).and_then(|e| e.parent);
        }
        false
    }

    /// Le conteneur d'une ligne affichée : le groupe ouvert le plus profond dont la bande la contient.
    /// `except` : ce qu'on transporte, qui ne peut pas s'accueillir lui-même (M-GRP-05).
    pub fn container_at(&self, row: i32, except: &HashSet<Id>) -> Option<&Entry> {
        self.entries
            .iter()
            .take_while(|e| e.row < row)
            .filter(|e| e.span > 0 && row <= e.row + e.span && !self.is_within(e.obj.id, except))
            .max_by_key(|e| e.depth)
    }
}

/// Ligne affichée → ligne de base dans un conteneur, et retour.
pub struct Frame {
    origin: i32,
    spans: Spans,
}

impl Frame {
    pub fn new(items: &[Arc<Object>], layout: &Layout, open: &HashSet<Id>, container: Option<Id>) -> Option<Self> {
        match container {
            None => Some(Self { origin: 0, spans: Spans::of(items, open) }),
            Some(id) => {
                let e = layout.get(id)?;
                Some(Self { origin: e.row + 1, spans: Spans::of(e.obj.children()?, open) })
            }
        }
    }

    pub fn lane(&self, row: i32) -> i32 {
        self.spans.lane(row - self.origin)
    }

    pub fn row(&self, lane: i32) -> i32 {
        self.origin + self.spans.row(lane)
    }
}

// --- La vue ---------------------------------------------------------------------------------------

/// Espace entre deux blocs, en points.
pub const GAP: f64 = 4.0;
pub const MIN_PPS: f64 = 0.01;
pub const MAX_PPS: f64 = 20_000.0;
pub const MIN_ROW: f64 = 14.0;
pub const MAX_ROW: f64 = 600.0;

/// Ce que la fenêtre montre. Les positions sont relatives au coin haut gauche des lignes.
/// Tout est en `f64` : à fort zoom, un `f32` perdrait le pixel au bout de quelques minutes.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct View {
    /// Instant au bord gauche.
    pub t0: f64,
    /// Défilement vertical, en points.
    pub y0: f64,
    pub pps: f64,
    /// Hauteur d'une ligne, espace compris.
    pub row_h: f64,
}

impl Default for View {
    fn default() -> Self {
        Self { t0: 0.0, y0: 0.0, pps: 40.0, row_h: 68.0 }
    }
}

impl View {
    pub fn x(&self, t: f64) -> f64 {
        (t - self.t0) * self.pps
    }
    pub fn t(&self, x: f64) -> f64 {
        self.t0 + x / self.pps
    }
    pub fn y(&self, row: i32) -> f64 {
        f64::from(row) * self.row_h - self.y0
    }
    pub fn row(&self, y: f64) -> i32 {
        ((y + self.y0) / self.row_h).floor().clamp(-1e6, 1e6) as i32
    }
    pub fn block_h(&self) -> f64 {
        self.row_h - GAP
    }

    /// L'instant sous `x` ne bouge pas.
    pub fn zoom_time(&mut self, x: f64, factor: f64) {
        let t = self.t(x);
        self.pps = (self.pps * factor).clamp(MIN_PPS, MAX_PPS);
        self.t0 = t - x / self.pps;
    }

    /// La hauteur sous `y` ne bouge pas.
    pub fn zoom_rows(&mut self, y: f64, factor: f64) {
        let at = (y + self.y0) / self.row_h;
        self.row_h = (self.row_h * factor).clamp(MIN_ROW, MAX_ROW);
        self.y0 = at * self.row_h - y;
    }

    pub fn fit(&mut self, layout: &Layout, width: f64) {
        let span = (layout.end - layout.start).max(1.0);
        self.pps = ((width - 40.0).max(50.0) / span).clamp(MIN_PPS, MAX_PPS);
        self.t0 = layout.start - 20.0 / self.pps;
    }

    /// Borne le défilement : un peu d'air avant le début, et toujours un bout du projet à l'écran.
    pub fn clamp(&mut self, layout: &Layout, height: f64) {
        let air = 40.0 / self.pps;
        self.t0 = self.t0.min(layout.end.max(1.0)).max(layout.start.min(0.0) - air);
        let bottom = f64::from(layout.rows + 3) * self.row_h - height;
        self.y0 = self.y0.min(bottom).max(0.0);
    }
}

// --- Sous le pointeur -----------------------------------------------------------------------------

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Zone {
    TrimLeft,
    TrimRight,
    Body,
}

/// Largeur des poignées : fixe, au plus un quart du bloc, aucune sous 30 points (I-TIM-16).
pub fn handle_width(block_width: f64) -> f64 {
    if block_width < 30.0 { 0.0 } else { (block_width / 4.0).min(40.0) }
}

pub fn hit<'a>(layout: &'a Layout, view: &View, x: f64, y: f64) -> Option<(&'a Entry, Zone)> {
    let row = view.row(y);
    let local = y - view.y(row);
    if local > view.block_h() {
        return None;
    }
    // Le dernier dessiné est au-dessus.
    layout.in_rows(row..row + 1).iter().rev().find_map(|e| {
        if e.obj.infinite {
            return Some((e, Zone::Body));
        }
        let (a, b) = (view.x(e.obj.start), view.x(e.obj.end()));
        // Un bloc plus mince qu'un point se dessine sur un point : il s'attrape pareil.
        if x < a || x > b.max(a + 1.0) {
            return None;
        }
        let h = handle_width(b - a);
        let zone = if x < a + h {
            Zone::TrimLeft
        } else if x > b - h {
            Zone::TrimRight
        } else {
            Zone::Body
        };
        Some((e, zone))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clip(id: Id, start: f64, duration: f64, lane: i32) -> Arc<Object> {
        Arc::new(Object::new(id, start, duration, lane, Kind::Aux))
    }
    fn group(id: Id, lane: i32, children: Items) -> Arc<Object> {
        Arc::new(Object::new(id, 0.0, 10.0, lane, Kind::Group(children)))
    }
    /// 1 (ligne 0), groupe 2 (ligne 1) contenant 3 et le groupe 4 (qui contient 5), 6 (ligne 2).
    fn scene(open: &[Id]) -> (Items, HashSet<Id>, Layout) {
        let items = vec![
            clip(1, 0.0, 5.0, 0),
            group(2, 1, vec![clip(3, 0.0, 2.0, 0), group(4, 1, vec![clip(5, 1.0, 2.0, 0)])]),
            clip(6, 0.0, 5.0, 2),
        ];
        let open: HashSet<Id> = open.iter().copied().collect();
        let l = Layout::build(&items, &[], &open);
        (items, open, l)
    }

    #[test]
    fn open_groups_push_rows_down() {
        let (_, _, l) = scene(&[]);
        assert_eq!((l.get(6).unwrap().row, l.rows, l.entries.len()), (2, 3, 3));
        let (_, _, l) = scene(&[2]);
        assert_eq!((l.get(3).unwrap().row, l.get(4).unwrap().row, l.get(6).unwrap().row), (2, 3, 5));
        let (_, _, l) = scene(&[2, 4]);
        assert_eq!((l.get(5).unwrap().row, l.get(6).unwrap().row, l.rows), (4, 7, 8));
    }

    #[test]
    fn rows_and_lanes_are_inverse() {
        let (items, open, l) = scene(&[2, 4]);
        for c in [None, Some(2), Some(4)] {
            let f = Frame::new(&items, &l, &open, c).unwrap();
            for lane in 0..12 {
                assert_eq!(f.lane(f.row(lane)), lane, "{c:?}");
            }
        }
        // Une ligne du contenu déplié n'est pas une ligne de base : la suivante.
        assert_eq!(Frame::new(&items, &l, &open, None).unwrap().lane(4), 2);
    }

    #[test]
    fn container_is_the_deepest_open_group() {
        let (_, _, l) = scene(&[2, 4]);
        let at = |row, except: &[Id]| {
            l.container_at(row, &except.iter().copied().collect()).map(|e| e.obj.id)
        };
        assert_eq!((at(0, &[]), at(1, &[]), at(2, &[]), at(4, &[]), at(7, &[])), (None, None, Some(2), Some(4), None));
        // Jamais dans soi-même, ni dans ce qu'on contient.
        assert_eq!((at(4, &[4]), at(4, &[2])), (Some(2), None));
    }

    #[test]
    fn zoom_keeps_what_is_under_the_pointer() {
        let mut v = View { t0: 3600.0, y0: 120.0, pps: 80.0, row_h: 50.0 };
        let (t, row) = (v.t(333.0), (90.0 + v.y0) / v.row_h);
        for f in [1.7, 0.2, 9.0, 1.01] {
            v.zoom_time(333.0, f);
            v.zoom_rows(90.0, f);
        }
        assert!((v.t(333.0) - t).abs() < 1e-9 && ((90.0 + v.y0) / v.row_h - row).abs() < 1e-9);
        // Aux bornes aussi.
        v.zoom_time(333.0, 1e12);
        assert!(v.pps == MAX_PPS && (v.t(333.0) - t).abs() < 1e-9);
    }

    #[test]
    fn hit_zones() {
        let (_, _, l) = scene(&[]);
        let v = View { t0: 0.0, y0: 0.0, pps: 100.0, row_h: 50.0 };
        let at = |x, y| hit(&l, &v, x, y).map(|(e, z)| (e.obj.id, z));
        assert_eq!(at(10.0, 10.0), Some((1, Zone::TrimLeft)));
        assert_eq!(at(250.0, 10.0), Some((1, Zone::Body)));
        assert_eq!(at(490.0, 10.0), Some((1, Zone::TrimRight)));
        assert_eq!(at(510.0, 10.0), None);
        assert_eq!(at(250.0, 48.0), None, "l'espace entre deux lignes");
        assert_eq!(at(250.0, 60.0), Some((2, Zone::Body)));
        assert_eq!((handle_width(29.0), handle_width(40.0), handle_width(900.0)), (0.0, 10.0, 40.0));
    }

    #[test]
    fn an_infinite_bus_answers_everywhere() {
        let mut o = Object::new(1, 5.0, 1.0, 0, Kind::Aux);
        o.infinite = true;
        let l = Layout::build(&[Arc::new(o)], &[], &HashSet::new());
        let hit = hit(&l, &View::default(), 9000.0, 5.0).map(|(e, z)| (e.obj.id, z));
        assert_eq!(hit, Some((1, Zone::Body)));
        assert_eq!(l.end, 0.0, "sa fenêtre enregistrée ne veut rien dire");
    }
}
