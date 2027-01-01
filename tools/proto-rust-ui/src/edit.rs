//! Ce que les gestes font au modèle : un geste calcule un plan à chaque image, et n'écrit qu'au lâcher.
//! Un geste = un pas d'annulation ; un geste qui ne change rien n'en fait pas (M-EDI-26).
use crate::grid;
use crate::layout::{Entry, Frame, Layout, View};
use crate::model::*;
use crate::snap::{Landing, REACH_PX, Snap};
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;

const UNDO_STEPS: usize = 50;

pub struct Editor {
    pub project: Project,
    pub selection: HashSet<Id>,
    /// Groupes ouverts. Un état de la vue : hors annulation.
    pub open: HashSet<Id>,
    /// Change dès que la géométrie ou l'aspect peut avoir changé.
    pub revision: u64,
    undo: Vec<Items>,
    redo: Vec<Items>,
}

/// Où un déplacement en cours poserait les objets.
#[derive(Clone, Debug, PartialEq)]
pub struct MovePlan {
    pub dt: f64,
    pub guide: Landing,
    /// Chaque racine transportée : conteneur, ligne de base, ligne affichée.
    pub drops: Vec<Drop>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Drop {
    pub id: Id,
    pub container: Option<Id>,
    pub lane: i32,
    pub row: i32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Edge {
    Left,
    Right,
}

impl Editor {
    pub fn new(project: Project) -> Self {
        let open = project.expanded.iter().copied().collect();
        Self { project, selection: HashSet::new(), open, revision: 0, undo: vec![], redo: vec![] }
    }

    pub fn layout(&self) -> Layout {
        Layout::build(&self.project.items, &self.project.stems, &self.open)
    }

    pub fn object(&self, id: Id) -> Option<&Arc<Object>> {
        find(&self.project.items, id)
    }

    // --- Annulation ---

    /// Remplace l'arbre ; `false` si rien n'a changé.
    fn commit(&mut self, items: Items) -> bool {
        if items == self.project.items {
            return false;
        }
        self.undo.push(std::mem::replace(&mut self.project.items, items));
        if self.undo.len() > UNDO_STEPS {
            self.undo.remove(0);
        }
        self.redo.clear();
        self.revision += 1;
        true
    }

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }
    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }

    pub fn undo(&mut self) -> bool {
        let Some(items) = self.undo.pop() else { return false };
        self.redo.push(std::mem::replace(&mut self.project.items, items));
        self.after_restore()
    }

    pub fn redo(&mut self) -> bool {
        let Some(items) = self.redo.pop() else { return false };
        self.undo.push(std::mem::replace(&mut self.project.items, items));
        self.after_restore()
    }

    fn after_restore(&mut self) -> bool {
        let items = &self.project.items;
        self.selection.retain(|id| find(items, *id).is_some());
        self.revision += 1;
        true
    }

    // --- Sélection ---

    pub fn click(&mut self, id: Option<Id>, add: bool) {
        match id {
            Some(id) if add => {
                if !self.selection.remove(&id) {
                    self.selection.insert(id);
                }
            }
            Some(id) => self.selection = HashSet::from([id]),
            None if add => {}
            None => self.selection.clear(),
        }
    }

    /// Tout ce qui est au niveau courant : le groupe de la sélection, sinon la timeline (I-TIM-09).
    pub fn select_all(&mut self, layout: &Layout) {
        let parent = self.selection.iter().next().and_then(|id| layout.get(*id)).and_then(|e| e.parent);
        self.selection = layout.entries.iter().filter(|e| e.parent == parent).map(|e| e.obj.id).collect();
    }

    /// Les objets contenus EN ENTIER dans la plage de temps, sur les lignes touchées (I-TIM-11).
    pub fn in_frame(layout: &Layout, t: (f64, f64), rows: (i32, i32)) -> HashSet<Id> {
        let (a, b) = (t.0.min(t.1), t.0.max(t.1));
        layout
            .in_rows(rows.0.min(rows.1)..rows.0.max(rows.1) + 1)
            .iter()
            .filter(|e| !e.obj.infinite && e.obj.start >= a && e.obj.end() <= b)
            .map(|e| e.obj.id)
            .collect()
    }

    /// La sélection sans ce qu'un groupe sélectionné emporte déjà.
    pub fn roots(&self, layout: &Layout) -> Vec<Id> {
        let mut v: Vec<Id> = layout
            .entries
            .iter()
            .filter(|e| self.selection.contains(&e.obj.id))
            .filter(|e| e.parent.is_none_or(|p| !layout.is_within(p, &self.selection)))
            .map(|e| e.obj.id)
            .collect();
        v.sort_unstable();
        v
    }

    // --- Aimant ---

    /// Ce qu'on transporte, et ce que ça contient, ne sert jamais de cible (I-TIM-27).
    pub fn snap(&self, layout: &Layout, view: &View, carried: &HashSet<Id>, inverted: bool) -> Snap {
        let p = &self.project;
        let edges = layout
            .entries
            .iter()
            .filter(|e| !e.obj.infinite && !layout.is_within(e.obj.id, carried))
            .flat_map(|e| [e.obj.start, e.obj.end()])
            .filter(|t| *t >= 0.0)
            .collect();
        Snap {
            enabled: p.snap != inverted,
            edges,
            grid: grid::levels(view.pps, p.grid_in_bars, p.tempo, p.beats_per_bar).last().map_or(1.0, |l| l.step),
            tolerance: REACH_PX / view.pps,
        }
    }

    // --- Déplacer ---

    /// `grabbed` est l'objet tenu : lui seul s'aimante, et lui seul choisit le conteneur.
    /// Les autres gardent leurs écarts.
    pub fn plan_move(&self, layout: &Layout, snap: &Snap, grabbed: Id, raw_dt: f64, rows: i32) -> Option<MovePlan> {
        let held = layout.get(grabbed)?;
        let roots = self.roots(layout);
        // Tenu à l'intérieur d'un groupe sélectionné : c'est le groupe qui voyage.
        let held = roots
            .iter()
            .filter_map(|id| layout.get(*id))
            .find(|e| layout.is_within(held.obj.id, &HashSet::from([e.obj.id])))?;
        let moved: HashSet<Id> = roots.iter().copied().collect();

        let mut guide = Landing { time: 0.0, guide: 0.0, on_edge: false };
        let mut dt = 0.0;
        if !held.obj.infinite {
            guide = snap.object(held.obj.start + raw_dt, held.obj.duration);
            dt = guide.time - held.obj.start;
            // Le plus contraint limite tout le monde ; un objet déjà avant zéro y est libre (M-EDI-05 à 07).
            let floor = roots
                .iter()
                .filter_map(|id| self.object(*id))
                .filter(|o| !o.infinite && o.start >= 0.0)
                .map(|o| -o.start)
                .fold(f64::NEG_INFINITY, f64::max);
            if dt < floor {
                dt = floor;
                guide = Landing { time: held.obj.start + dt, guide: held.obj.start + dt, on_edge: false };
            }
        }

        let frame = |c| Frame::new(&self.project.items, layout, &self.open, c);
        let row = (held.row + rows).max(0);
        let target = if rows == 0 { held.parent } else { layout.container_at(row, &moved).map(|e| e.obj.id) };
        // Un infini ne vit qu'au premier niveau pour un groupe ; le prototype le garde où il est.
        let target = if held.obj.infinite { held.parent } else { target };
        let lane = if rows == 0 { held.obj.lane } else { frame(target)?.lane(row) };
        let mut by = lane - held.obj.lane;
        let stays = |e: &Entry| target == held.parent || e.obj.infinite;
        // Personne ne passe au-dessus de la première ligne : la sélection s'arrête d'un bloc.
        let lowest = roots.iter().filter_map(|id| layout.get(*id)).map(|e| e.obj.lane).min().unwrap_or(0);
        by = by.max(-lowest);
        let drops = roots
            .iter()
            .filter_map(|id| layout.get(*id))
            .filter_map(|e| {
                let container = if stays(e) { e.parent } else { target };
                let lane = e.obj.lane + by;
                Some(Drop { id: e.obj.id, container, lane, row: frame(container)?.row(lane) })
            })
            .collect();
        Some(MovePlan { dt, guide, drops })
    }

    pub fn apply_move(&mut self, plan: &MovePlan) -> bool {
        let mut items = self.project.items.clone();
        for d in &plan.drops {
            let Some(old) = find(&items, d.id).cloned() else { continue };
            let mut o = (*old).clone();
            if !o.infinite && plan.dt != 0.0 {
                o.shift(plan.dt);
            }
            o.lane = d.lane;
            if d.container == parent_of(&items, d.id) {
                update(&mut items, d.id, &mut |x| *x = o.clone());
            } else {
                remove(&mut items, d.id);
                insert(&mut items, d.container, Arc::new(o));
            }
        }
        self.commit(items)
    }

    // --- Rogner ---

    pub fn plan_trim(&self, snap: &Snap, id: Id, edge: Edge, to: f64) -> Option<(Object, Landing)> {
        let o = self.object(id)?;
        let guide = snap.time(to);
        let out = trimmed(o, edge, guide.time, self.project.tempo);
        let at = if edge == Edge::Left { out.start } else { out.end() };
        // Arrêté par une limite : le repère suit le bord, pas la cible.
        let guide = if (at - guide.time).abs() > 1e-9 { Landing { time: at, guide: at, on_edge: false } } else { guide };
        Some((out, guide))
    }

    pub fn replace(&mut self, object: Object) -> bool {
        let mut items = self.project.items.clone();
        update(&mut items, object.id, &mut |x| *x = object.clone());
        self.commit(items)
    }

    // --- Le reste ---

    pub fn rename(&mut self, id: Id, name: &str) -> bool {
        let name = name.trim();
        let Some(o) = self.object(id) else { return false };
        // Valider sans rien changer ne fige pas un nom composé en nom tapé.
        if name == o.display_name() {
            return false;
        }
        let mut o = (**o).clone();
        o.label = (!name.is_empty()).then(|| name.to_owned());
        self.replace(o)
    }

    pub fn toggle_mute(&mut self) -> bool {
        let muted = self.selection.iter().filter_map(|id| self.object(*id)).any(|o| !o.muted);
        let mut items = self.project.items.clone();
        for id in &self.selection {
            update(&mut items, *id, &mut |o| o.muted = muted);
        }
        self.commit(items)
    }

    pub fn delete(&mut self) -> bool {
        let mut items = self.project.items.clone();
        for id in self.selection.drain() {
            remove(&mut items, id);
        }
        self.commit(items)
    }

    /// Ouvrir un groupe ferme son voisin de ligne (I-TIM-32).
    pub fn toggle_open(&mut self, layout: &Layout, id: Id) {
        let Some(e) = layout.get(id).filter(|e| e.obj.children().is_some()) else { return };
        if !self.open.remove(&id) {
            for other in layout.in_rows(e.row..e.row + 1) {
                if other.parent == e.parent {
                    self.open.remove(&other.obj.id);
                }
            }
            self.open.insert(id);
        }
        self.revision += 1;
    }

    /// Plusieurs fichiers : même départ, une ligne chacun (I-TIM-44). Un seul pas d'annulation.
    pub fn add_clips(&mut self, files: Vec<(PathBuf, f64)>, at: f64, container: Option<Id>, lane: i32) -> bool {
        let mut items = self.project.items.clone();
        self.selection.clear();
        for (i, (path, duration)) in files.into_iter().enumerate() {
            let id = self.project.next_id;
            self.project.next_id += 1;
            let clip = Clip { path: Arc::new(path), offset: 0.0, file_duration: duration, speed: 1.0, reversed: false };
            let duration = duration.max(MIN_DURATION);
            let clip = Object::new(id, at.max(0.0), duration, lane + i as i32, Kind::Clip(clip));
            insert(&mut items, container, Arc::new(clip));
            self.selection.insert(id);
        }
        self.commit(items)
    }
}

fn parent_of(items: &[Arc<Object>], id: Id) -> Option<Id> {
    items.iter().find_map(|o| {
        let c = o.children()?;
        if c.iter().any(|x| x.id == id) { Some(o.id) } else { parent_of(c, id) }
    })
}

fn insert(items: &mut Items, container: Option<Id>, object: Arc<Object>) {
    match container {
        None => items.push(object),
        Some(c) => {
            update(items, c, &mut |g| {
                if let Kind::Group(children) = &mut g.kind {
                    children.push(object.clone());
                }
            });
        }
    }
}

/// Un objet rogné. Rogner cache, n'efface jamais : la matière garde sa place dans le temps.
pub fn trimmed(o: &Object, edge: Edge, to: f64, tempo: f64) -> Object {
    let mut out = o.clone();
    if o.infinite {
        return out;
    }
    // La matière qui reste avant et après, en secondes de timeline ; sans fin pour une boucle,
    // un groupe, un clip MIDI, ou un fichier de longueur inconnue (M-EDI-04).
    let (mut before, mut after) = (f64::INFINITY, f64::INFINITY);
    if let Kind::Clip(c) = &o.kind
        && o.loop_range.is_none()
        && c.file_duration > 0.0
    {
        let head = c.offset.max(0.0) / c.speed;
        let tail = (c.file_duration - c.offset - o.duration * c.speed).max(0.0) / c.speed;
        (before, after) = if c.reversed { (tail, head) } else { (head, tail) };
    }
    match edge {
        Edge::Left => {
            // Jamais un bord emmené avant zéro (M-EDI-08).
            let lo = (o.start - before).max(o.start.min(0.0));
            let start = to.clamp(lo, (o.end() - MIN_DURATION).max(lo));
            let by = start - o.start;
            out.start = start;
            out.duration = o.end() - start;
            if let Some((a, b)) = o.loop_range {
                // Les tours se comptent depuis le bord gauche : on recale le motif dessus.
                let (len, lead) = (b - a, a.max(0.0));
                // `lead` : un motif qui commence après le bord se lit quand même dès le bord.
                let mut a = a - lead - by;
                let mut entry = lead + by;
                if a > 0.0 {
                    let turns = (a / len).ceil();
                    a -= turns * len;
                    entry += turns * len;
                }
                out.loop_range = Some((a, a + len));
                if let Kind::Clip(c) = &mut out.kind {
                    let dir = if c.reversed { -1.0 } else { 1.0 };
                    let old = if c.reversed { c.offset + o.duration * c.speed } else { c.offset };
                    let entry = old + dir * entry * c.speed;
                    c.offset = if c.reversed { entry - out.duration * c.speed } else { entry };
                }
            } else if let Kind::Clip(c) = &mut out.kind
                && !c.reversed
            {
                // À l'envers, le bord gauche est la FIN de la plage lue : son début ne bouge pas.
                c.offset += by * c.speed;
            }
            if let Kind::Midi { origin, .. } = &mut out.kind {
                *origin += by * tempo / 60.0;
            }
        }
        Edge::Right => {
            let end = to.clamp(o.start + MIN_DURATION.min(o.duration), o.end() + after);
            out.duration = end - o.start;
            if let Kind::Clip(c) = &mut out.kind
                && c.reversed
            {
                // À l'envers, le bord droit est le DÉBUT de la plage lue.
                c.offset += (o.duration - out.duration) * c.speed;
            }
        }
    }
    // Un fondu garde sa longueur, tant qu'elle tient (M-EDI-13).
    out.fade_in = out.fade_in.min(out.duration);
    out.fade_out = out.fade_out.min(out.duration - out.fade_in);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clip(offset: f64, file: f64, speed: f64, reversed: bool) -> Kind {
        Kind::Clip(Clip { path: Arc::new("a.wav".into()), offset, file_duration: file, speed, reversed })
    }
    fn aux(id: Id, start: f64, lane: i32) -> Object {
        Object::new(id, start, 2.0, lane, Kind::Aux)
    }
    fn editor(items: Vec<Object>) -> Editor {
        let mut p = Project::empty();
        p.next_id = 100;
        p.items = items.into_iter().map(Arc::new).collect();
        Editor::new(p)
    }
    const OFF: Snap = Snap { enabled: false, edges: vec![], grid: 0.0, tolerance: 0.0 };

    fn drag(e: &mut Editor, id: Id, dt: f64, rows: i32) -> bool {
        let l = e.layout();
        let plan = e.plan_move(&l, &OFF, id, dt, rows).unwrap();
        e.apply_move(&plan)
    }
    fn place(e: &Editor, id: Id) -> (f64, i32, Option<Id>) {
        let o = e.object(id).unwrap();
        (o.start, o.lane, parent_of(&e.project.items, id))
    }

    #[test]
    fn a_selection_moves_as_one_and_stops_at_zero() {
        let mut e = editor(vec![aux(1, 1.0, 1), aux(2, 5.0, 3), aux(3, 9.0, 0)]);
        e.selection = HashSet::from([1, 2]);
        assert!(drag(&mut e, 2, -4.0, -2));
        assert_eq!((place(&e, 1), place(&e, 2)), ((0.0, 0, None), (4.0, 2, None)));
        assert_eq!(place(&e, 3), (9.0, 0, None));
        assert!(e.undo() && !e.undo());
        assert_eq!(place(&e, 1), (1.0, 1, None));
        assert!(e.redo() && !e.redo());
        assert_eq!(place(&e, 1), (0.0, 0, None));
    }

    #[test]
    fn nothing_moved_makes_no_step_and_keeps_redo() {
        let mut e = editor(vec![aux(1, 1.0, 0)]);
        e.selection = HashSet::from([1]);
        drag(&mut e, 1, 1.0, 0);
        e.undo();
        assert!(!drag(&mut e, 1, 0.0, 0));
        assert!(!e.rename(1, "Aux"));
        assert!(e.can_redo() && !e.can_undo());
        drag(&mut e, 1, 3.0, 0);
        assert!(!e.can_redo());
    }

    fn nested() -> Editor {
        let g = Object::new(2, 1.0, 6.0, 1, Kind::Group(vec![Arc::new(aux(3, 2.0, 0))]));
        let mut e = editor(vec![aux(1, 0.0, 0), g, aux(4, 0.0, 2)]);
        e.open.insert(2);
        e
    }

    #[test]
    fn a_group_takes_its_content_along() {
        let mut e = nested();
        e.selection = HashSet::from([2, 3]);
        drag(&mut e, 3, 1.5, 0);
        assert_eq!((place(&e, 2), place(&e, 3)), ((2.5, 1, None), (3.5, 0, Some(2))), "l'enfant n'est pas déplacé deux fois");
    }

    #[test]
    fn into_and_out_of_an_open_group() {
        // lignes : 0 = 1, 1 = groupe 2, 2 = 3, 3 = libre, 4 = objet 4
        let mut e = nested();
        e.selection = HashSet::from([1]);
        drag(&mut e, 1, 0.0, 3);
        assert_eq!(place(&e, 1), (0.0, 1, Some(2)));
        e.undo();
        e.selection = HashSet::from([3]);
        drag(&mut e, 3, 0.0, 2);
        assert_eq!(place(&e, 3), (2.0, 2, None));
        e.undo();
        // Un groupe ne se dépose pas dans lui-même.
        e.selection = HashSet::from([2]);
        drag(&mut e, 2, 0.0, 1);
        assert_eq!(place(&e, 2).2, None);
        assert_eq!(count(&e.project.items), 4);
    }

    #[test]
    fn the_snap_ignores_what_is_carried() {
        let mut e = nested();
        e.project.snap = true;
        let (l, v) = (e.layout(), View::default());
        let s = e.snap(&l, &v, &HashSet::from([2]), false);
        assert!(s.enabled && !s.edges.contains(&4.0), "bord de l'enfant transporté");
        assert!(!e.snap(&l, &v, &HashSet::new(), true).enabled, "⌘ inverse l'aimant");
    }

    #[test]
    fn frame_selection_wants_whole_objects() {
        let e = editor(vec![aux(1, 1.0, 0), aux(2, 4.0, 0), aux(3, 1.0, 2)]);
        let got = Editor::in_frame(&e.layout(), (5.0, 0.5), (1, 0));
        assert_eq!(got, HashSet::from([1]));
    }

    fn sources(o: &Object, times: &[f64]) -> Vec<f64> {
        let r = o.reading().unwrap();
        times.iter().map(|t| (r.source_at(t - o.start) * 1e6).round() / 1e6).collect()
    }

    /// Rogner ne déplace jamais ce qu'on entend à un instant donné.
    #[test]
    fn trimming_leaves_the_matter_in_place() {
        for speed in [1.0, 2.0] {
            for reversed in [false, true] {
                for range in [None, Some((0.0, 1.5)), Some((-0.5, 0.75)), Some((0.5, 1.5))] {
                    let mut o = Object::new(1, 10.0, 4.0, 0, clip(3.0, 20.0, speed, reversed));
                    o.loop_range = range;
                    let times = [11.1, 11.9, 12.3, 12.7];
                    let want = sources(&o, &times);
                    for (edge, to) in [(Edge::Left, 11.0), (Edge::Left, 9.2), (Edge::Right, 12.8), (Edge::Right, 15.0)] {
                        let t = trimmed(&o, edge, to, 120.0);
                        assert_eq!(sources(&t, &times), want, "×{speed} inversé={reversed} {range:?} {edge:?} {to}");
                        let back = trimmed(&t, edge, if edge == Edge::Left { 10.0 } else { 14.0 }, 120.0);
                        assert_eq!(sources(&back, &times), want, "aller-retour");
                        assert!((back.duration - 4.0).abs() < 1e-9);
                    }
                }
            }
        }
    }

    #[test]
    fn a_clip_stops_at_the_ends_of_its_file() {
        let o = Object::new(1, 10.0, 2.0, 0, clip(1.0, 5.0, 1.0, false));
        assert_eq!(trimmed(&o, Edge::Left, 0.0, 120.0).start, 9.0);
        assert_eq!(trimmed(&o, Edge::Right, 99.0, 120.0).end(), 14.0);
        let r = Object::new(1, 10.0, 2.0, 0, clip(1.0, 5.0, 1.0, true));
        assert_eq!(trimmed(&r, Edge::Left, 0.0, 120.0).start, 8.0);
        assert_eq!(trimmed(&r, Edge::Right, 99.0, 120.0).end(), 13.0);
        // Ni à rebours, ni avant zéro ; un groupe n'a pas de limite à droite.
        assert!(trimmed(&o, Edge::Left, 99.0, 120.0).duration >= MIN_DURATION - 1e-9);
        assert!(trimmed(&o, Edge::Right, 0.0, 120.0).duration >= MIN_DURATION - 1e-9);
        let g = Object::new(1, 1.0, 2.0, 0, Kind::Group(vec![]));
        assert_eq!(trimmed(&g, Edge::Left, -9.0, 120.0).start, 0.0);
        assert_eq!(trimmed(&g, Edge::Right, 500.0, 120.0).end(), 500.0);
    }

    #[test]
    fn trimming_a_midi_head_keeps_the_notes() {
        let n = Note { pitch: 60, start: 3.0, length: 1.0, velocity: 90, disabled: false };
        let o = Object::new(1, 10.0, 4.0, 0, Kind::Midi { notes: Arc::new(vec![n]), origin: 0.0 });
        let t = trimmed(&o, Edge::Left, 11.0, 120.0);
        let Kind::Midi { notes, origin } = &t.kind else { panic!() };
        // 120 BPM : une seconde = deux noires ; la note reste à 11,5 s.
        assert_eq!((t.start + (notes[0].start - origin) * 0.5, notes.len()), (11.5, 1));
    }

    #[test]
    fn fades_fit_in_what_is_left() {
        let mut o = Object::new(1, 0.0, 4.0, 0, Kind::Aux);
        (o.fade_in, o.fade_out) = (1.0, 2.0);
        let t = trimmed(&o, Edge::Right, 2.0, 120.0);
        assert_eq!((t.fade_in, t.fade_out), (1.0, 1.0));
    }

    #[test]
    fn rename_delete_mute_add() {
        let mut e = editor(vec![aux(1, 0.0, 0), aux(2, 0.0, 1)]);
        assert!(e.rename(1, "  Été à Nîmes "));
        assert_eq!(e.object(1).unwrap().display_name(), "Été à Nîmes");
        assert!(e.rename(1, "") && e.object(1).unwrap().label.is_none());
        e.selection = HashSet::from([1, 2]);
        assert!(e.toggle_mute() && e.object(2).unwrap().muted);
        assert!(e.delete() && e.project.items.is_empty());
        e.undo();
        assert!(e.add_clips(vec![("a.wav".into(), 2.0), ("b.wav".into(), 3.0)], -4.0, None, 5));
        assert_eq!((e.project.items.len(), e.project.items[3].lane, e.project.items[3].start), (4, 6, 0.0));
        e.undo();
        assert!(e.project.items.len() == 2 && e.selection.is_empty());
    }

    #[test]
    fn one_open_group_per_row() {
        let g = |id, start| Object::new(id, start, 1.0, 0, Kind::Group(vec![]));
        let mut e = editor(vec![g(1, 0.0), g(2, 2.0)]);
        e.toggle_open(&e.layout(), 1);
        e.toggle_open(&e.layout(), 2);
        assert_eq!(e.open, HashSet::from([2]));
        e.toggle_open(&e.layout(), 2);
        assert!(e.open.is_empty());
    }
}
