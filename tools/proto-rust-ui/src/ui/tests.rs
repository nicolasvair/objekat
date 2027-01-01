//! Les gestes rejoués sans fenêtre : de vrais événements egui, du pointeur au modèle.
use super::*;
use egui::{FullOutput, ImeEvent, MouseWheelSource, MouseWheelUnit, RawInput, Shape, TouchPhase};

struct Bench {
    ctx: egui::Context,
    app: App,
    time: f64,
    mods: Modifiers,
    out: FullOutput,
    origin: Pos2,
}

const CMD: Modifiers = Modifiers { ctrl: true, command: true, ..Modifiers::NONE };

impl Bench {
    /// 100 px/s, lignes de 50 px. 1 : 1→3 s ligne 0 · groupe 2 : 1→5 s ligne 1, contient 3 · 4 : 6→8 s ligne 2.
    fn new() -> Self {
        let aux = |id, start, lane| Arc::new(Object::new(id, start, 2.0, lane, Kind::Aux));
        let mut p = Project::empty();
        p.snap = false;
        p.next_id = 10;
        p.items = vec![aux(1, 1.0, 0), Arc::new(Object::new(2, 1.0, 4.0, 1, Kind::Group(vec![aux(3, 2.0, 0)]))), aux(4, 6.0, 2)];
        let ctx = egui::Context::default();
        let mut app = App::new(&ctx);
        app.show(p);
        app.fit_next = false;
        app.view = View { t0: 0.0, y0: 0.0, pps: 100.0, row_h: 50.0 };
        let mut b = Self { ctx, app, time: 0.0, mods: Modifiers::NONE, out: FullOutput::default(), origin: Pos2::ZERO };
        b.frame(vec![]);
        b.frame(vec![]);
        b.origin = b.ctx.data(|d| d.get_temp(UiId::unique("lignes"))).unwrap();
        b
    }

    fn input(&mut self, mut input: RawInput) {
        input.events.insert(0, Event::ModifiersChanged(self.mods));
        self.time += 1.0 / 60.0;
        let input = RawInput {
            screen_rect: Some(Rect::from_min_size(Pos2::ZERO, vec2(1200.0, 700.0))),
            time: Some(self.time),
            focused: true,
            ..input
        };
        let app = &mut self.app;
        self.out = self.ctx.run_ui(input, |ui| app.ui(ui, None));
        // Aucun GPU ne recevra ces textures ; egui exige qu'on le dise.
        self.out.textures_delta.clear();
    }

    fn frame(&mut self, events: Vec<Event>) {
        self.input(RawInput { events, ..Default::default() });
    }

    fn at(&self, t: f64, y: f32) -> Pos2 {
        self.origin + vec2(self.app.view.x(t) as f32, y)
    }

    fn button(&mut self, pos: Pos2, button: PointerButton, pressed: bool) {
        let modifiers = self.mods;
        self.frame(vec![Event::PointerMoved(pos), Event::PointerButton { pos, button, pressed, modifiers }]);
    }

    fn click(&mut self, pos: Pos2, button: PointerButton) {
        self.button(pos, button, true);
        self.button(pos, button, false);
        self.frame(vec![]);
    }

    /// Un clic isolé : assez tard pour ne pas faire un double-clic avec le précédent.
    fn single(&mut self, t: f64, y: f32) {
        self.time += 2.0;
        let p = self.at(t, y);
        self.click(p, PointerButton::Primary);
    }

    fn drag(&mut self, from: Pos2, to: Pos2) {
        self.button(from, PointerButton::Primary, true);
        for k in 1..=5 {
            self.frame(vec![Event::PointerMoved(from + (to - from) * (k as f32 / 5.0))]);
        }
        self.button(to, PointerButton::Primary, false);
    }

    fn key(&mut self, key: Key, modifiers: Modifiers) {
        self.mods = modifiers;
        for pressed in [true, false] {
            self.frame(vec![Event::Key { key, physical_key: None, pressed, repeat: false, modifiers }]);
        }
        self.mods = Modifiers::NONE;
        self.frame(vec![]);
    }

    /// Où un texte est dessiné dans la dernière image.
    fn text(&self, what: &str) -> Option<Pos2> {
        fn look(s: &Shape, what: &str) -> Option<Pos2> {
            match s {
                Shape::Text(t) if t.galley.text() == what => Some(t.pos + t.galley.size() / 2.0),
                Shape::Vec(v) => v.iter().find_map(|s| look(s, what)),
                _ => None,
            }
        }
        self.out.shapes.iter().rev().find_map(|s| look(&s.shape, what))
    }

    fn start(&self, id: Id) -> f64 {
        (self.app.ed.object(id).unwrap().start * 1e4).round() / 1e4
    }
}

#[test]
fn dragging_moves_in_time_and_row_then_undoes() {
    let mut b = Bench::new();
    b.drag(b.at(2.0, 20.0), b.at(4.5, 120.0));
    let o = b.app.ed.object(1).unwrap();
    assert_eq!((b.start(1), o.lane), (3.5, 2));
    b.key(Key::Z, CMD);
    assert_eq!(b.start(1), 1.0);
    b.key(Key::Z, CMD.plus(Modifiers::SHIFT));
    assert_eq!(b.start(1), 3.5);
}

#[test]
fn escape_cancels_a_drag() {
    let mut b = Bench::new();
    let (from, to) = (b.at(2.0, 20.0), b.at(4.0, 20.0));
    b.button(from, PointerButton::Primary, true);
    b.frame(vec![Event::PointerMoved(to)]);
    assert!(b.app.gesture.is_some());
    b.key(Key::Escape, Modifiers::NONE);
    b.button(to, PointerButton::Primary, false);
    assert!(b.start(1) == 1.0 && !b.app.ed.can_undo());
}

#[test]
fn the_snap_pulls_to_a_neighbour_and_cmd_inverts_it() {
    let mut b = Bench::new();
    b.app.ed.project.snap = true;
    // Le début de 1 vers 6 s (bord de 4), à 3 px près.
    b.drag(b.at(2.0, 20.0), b.at(6.97, 20.0));
    assert_eq!(b.start(1), 6.0);
    b.key(Key::Z, CMD);
    b.mods = CMD;
    b.drag(b.at(2.0, 20.0), b.at(6.97, 20.0));
    assert_eq!(b.start(1), 5.97);
}

#[test]
fn edges_trim() {
    let mut b = Bench::new();
    b.drag(b.at(1.05, 20.0), b.at(1.55, 20.0));
    assert_eq!((b.start(1), b.app.ed.object(1).unwrap().duration), (1.5, 1.5));
    b.drag(b.at(2.95, 20.0), b.at(3.95, 20.0));
    assert_eq!((b.start(1), b.app.ed.object(1).unwrap().duration), (1.5, 2.5));
}

#[test]
fn clicks_and_frame_select() {
    let mut b = Bench::new();
    b.single(2.0, 20.0);
    assert_eq!(b.app.ed.selection, HashSet::from([1]));
    b.mods = CMD;
    b.single(7.0, 120.0);
    assert_eq!(b.app.ed.selection, HashSet::from([1, 4]));
    b.mods = Modifiers::NONE;
    b.single(9.0, 20.0);
    assert!(b.app.ed.selection.is_empty() && b.app.caret == (9.0, 0));
    // Un cadre du vide : lignes 0 à 1, 0,5 → 5,5 s.
    b.drag(b.at(0.5, 5.0), b.at(5.5, 70.0));
    assert_eq!(b.app.ed.selection, HashSet::from([1, 2]));
    b.key(Key::A, CMD);
    assert_eq!(b.app.ed.selection.len(), 3);
}

#[test]
fn double_click_opens_a_group() {
    let mut b = Bench::new();
    b.single(3.0, 70.0);
    let p = b.at(3.0, 70.0);
    b.click(p, PointerButton::Primary);
    assert!(b.app.ed.open.contains(&2) && b.app.layout.get(3).is_some());
}

#[test]
fn the_wheel_scrolls_and_zooms_under_the_pointer() {
    let mut b = Bench::new();
    let p = b.at(5.0, 100.0);
    b.frame(vec![Event::PointerMoved(p)]);
    let wheel = |delta, modifiers| Event::MouseWheel {
        unit: MouseWheelUnit::Point,
        delta,
        phase: TouchPhase::Move,
        source: MouseWheelSource::Unknown,
        modifiers,
    };
    b.mods = CMD;
    b.frame(vec![wheel(vec2(0.0, 60.0), CMD)]);
    for _ in 0..30 {
        b.frame(vec![]);
    }
    assert!(b.app.view.pps > 110.0);
    assert!((b.app.view.t(f64::from(p.x - b.origin.x)) - 5.0).abs() < 1e-9, "l'instant sous le pointeur n'a pas bougé");
    b.mods = Modifiers::NONE;
    let t0 = b.app.view.t0;
    b.frame(vec![wheel(vec2(-50.0, 0.0), Modifiers::NONE)]);
    for _ in 0..30 {
        b.frame(vec![]);
    }
    assert!(((b.app.view.t0 - t0) * b.app.view.pps - 50.0).abs() < 0.5);
}

#[test]
fn renaming_takes_accents_and_composition() {
    let mut b = Bench::new();
    b.single(2.0, 20.0);
    b.key(Key::R, CMD);
    assert!(b.ctx.text_edit_focused());
    // Un accent tapé d'un coup, puis une touche morte : préédition, puis validation par le système.
    b.frame(vec![Event::Text("É".into()), Event::Text("t".into())]);
    b.frame(vec![Event::Ime(ImeEvent::Preedit { text: "´".into(), active_range_chars: None })]);
    b.frame(vec![Event::Ime(ImeEvent::Commit("é".into()))]);
    // Une lettre du champ n'est pas un raccourci de la timeline.
    let pps = b.app.view.pps;
    b.frame(vec![Event::Text(" r".into())]);
    b.key(Key::Enter, Modifiers::NONE);
    assert_eq!(b.app.ed.object(1).unwrap().display_name(), "Été r");
    assert!(b.app.rename.is_none() && b.app.view.pps == pps);
    b.key(Key::R, CMD);
    b.frame(vec![Event::Text("perdu".into())]);
    b.key(Key::Escape, Modifiers::NONE);
    assert_eq!(b.app.ed.object(1).unwrap().display_name(), "Été r");
}

#[test]
fn the_context_menu_acts_on_what_is_under_it() {
    let mut b = Bench::new();
    b.single(2.0, 20.0);
    let p = b.at(7.0, 120.0);
    b.click(p, PointerButton::Secondary);
    b.frame(vec![]);
    let item = b.text("Supprimer").expect("menu ouvert");
    b.time += 1.0;
    b.click(item, PointerButton::Primary);
    assert!(b.app.ed.object(4).is_none() && b.app.ed.object(1).is_some());
}

#[test]
fn the_menu_bar_opens() {
    let mut b = Bench::new();
    let p = b.text("Édition").unwrap();
    b.click(p, PointerButton::Primary);
    b.frame(vec![]);
    assert!(b.text("Rétablir").is_some());
}

#[test]
fn control_click_is_a_right_click() {
    let ev = |pressed, modifiers| Event::PointerButton { pos: Pos2::ZERO, button: PointerButton::Primary, pressed, modifiers };
    let ctrl = Modifiers { ctrl: true, ..Modifiers::NONE };
    // ⌃ lâché avant le bouton ; puis un clic ordinaire.
    let mut events = [ev(true, ctrl), ev(false, Modifiers::NONE), ev(true, Modifiers::NONE), ev(false, Modifiers::NONE)];
    control_click(&mut events, &mut false);
    let got = events.map(|e| matches!(e, Event::PointerButton { button: PointerButton::Secondary, .. }));
    assert_eq!(got, [true, true, false, false]);
}

#[derive(Debug)]
struct Dropped(PathBuf);
impl egui::DroppedFile for Dropped {
    fn path(&self) -> &Path {
        &self.0
    }
    fn bytes(&self) -> Result<Vec<u8>, String> {
        std::fs::read(&self.0).map_err(|e| e.to_string())
    }
}

#[test]
fn dropped_files_land_on_the_caret_and_a_project_opens() {
    let dir = std::env::temp_dir().join(format!("objekat-proto-depot-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (sound, text) = (dir.join("a.wav"), dir.join("b.txt"));
    crate::generate::write_wav(&sound, 8_000, &[[0.2, 0.1]; 4_000]).unwrap();
    std::fs::write(&text, "rien").unwrap();
    let mut b = Bench::new();
    b.single(9.0, 120.0);
    let drop = |p: &Path| -> egui::DroppedFileHandle { Arc::new(Dropped(p.to_path_buf())) };
    b.input(RawInput { dropped_files: vec![drop(&sound), drop(&text)], ..Default::default() });
    for _ in 0..500 {
        if b.app.dropped.is_empty() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
        b.frame(vec![]);
    }
    let o = b.app.ed.object(10).expect("un clip posé");
    assert_eq!((o.start, o.lane, o.duration), (9.0, 2, 0.5));
    assert!(b.app.message.contains("b.txt"));

    // La souris est connue : sous elle, ici dans le groupe ouvert (ligne 2), aimanté au bord de 3 (2 s).
    b.app.ed.toggle_open(&b.app.layout.clone(), 2);
    b.app.ed.project.snap = true;
    b.frame(vec![]);
    b.app.outside_pointer = Some(b.at(2.03, 120.0));
    b.input(RawInput { dropped_files: vec![drop(&sound)], ..Default::default() });
    assert_eq!(b.app.target, Target { time: 2.0, row: 2, container: Some(2), lane: 0, on_edge: true });
    b.app.outside_pointer = None;
    b.frame(vec![]);
    assert_eq!(b.app.layout.get(11).map(|e| (e.parent, e.obj.start)), Some((Some(2), 2.0)));

    let project = crate::generate::project(&dir, &crate::generate::Size { files: 1, ..crate::generate::SMALL }).unwrap();
    b.input(RawInput { dropped_files: vec![drop(&project)], ..Default::default() });
    b.frame(vec![]);
    assert!(b.app.ed.project.name == "projet" && b.app.layout.entries.len() > 10);
    std::fs::remove_dir_all(dir).unwrap();
}

/// Un projet abîmé au hasard : lu, affiché, parcouru, sans jamais paniquer.
#[test]
fn damaged_projects_never_crash() {
    use serde_json::{Value, json};
    fn nodes(v: &mut Value, at: &mut usize, with: &Value) -> bool {
        if *at == 0 {
            *v = with.clone();
            return true;
        }
        *at -= 1;
        match v {
            Value::Array(a) => a.iter_mut().any(|v| nodes(v, at, with)),
            Value::Object(o) => o.values_mut().any(|v| nodes(v, at, with)),
            _ => false,
        }
    }
    let dir = std::env::temp_dir().join(format!("objekat-proto-abime-{}", std::process::id()));
    let path = crate::generate::project(&dir, &crate::generate::Size { files: 1, ..crate::generate::SMALL }).unwrap();
    let whole: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    let odd = [
        json!(null), json!(-1), json!(1e300), json!(-1e300), json!(u64::MAX), json!("?"), json!(""), json!([]),
        json!({}), json!(true), json!([[1]]), json!({"type": "group", "isExpanded": true}),
    ];
    let mut b = Bench::new();
    let (mut seed, mut opened) = (7usize, 0);
    for round in 0..300 {
        let mut v = whole.clone();
        for _ in 0..8 {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345) % (1 << 31);
            // Les premiers nœuds sont la racine et les listes : on les vise moins souvent.
            nodes(&mut v, &mut (1 + (seed >> 8) % 2_000), &odd[seed % odd.len()]);
        }
        let Ok((project, _)) = load::parse(v.to_string().as_bytes(), &dir) else { continue };
        opened += 1;
        b.app.show(project);
        b.app.ed.open = b.app.layout.entries.iter().map(|e| e.obj.id).collect();
        b.app.ed.revision += 1;
        b.frame(vec![]);
        b.app.view.fit(&b.app.layout, 1_200.0);
        b.frame(vec![]);
        if round % 10 == 0 {
            b.drag(b.at(2.0, 20.0), b.at(4.0, 90.0));
        }
    }
    assert!(opened > 200);
    std::fs::remove_dir_all(dir).unwrap();
}
