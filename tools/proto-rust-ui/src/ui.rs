//! La fenêtre : gestes, clavier, menus. Aucune règle d'édition ici, elles sont dans `edit`.
pub mod bench;
mod look;
#[cfg(target_os = "macos")]
mod mac;
mod paint;
mod pointer;
mod symbols;

use crate::edit::{Edge, Editor, MovePlan};
use crate::layout::{self, Layout, View, Zone};
use crate::load::{self, Report};
use crate::model::*;
use crate::snap::Landing;
use crate::stats;
use crate::wave::{Wave, WaveStore};
use eframe::egui::{
    self, Align2, Area, CentralPanel, CursorIcon, Event, FontId, Id as UiId, Key, KeyboardShortcut, MenuBar, Modifiers,
    Order, Panel, PointerButton, Pos2, Rect, Sense, TextEdit, Ui, vec2,
};
use std::collections::{HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::Arc;

/// `MarkerBandGeometry.rulerCoreHeight`.
const RULER_H: f32 = 50.0;
const UNDO: KeyboardShortcut = KeyboardShortcut::new(Modifiers::COMMAND, Key::Z);
const REDO: KeyboardShortcut = KeyboardShortcut::new(Modifiers::COMMAND.plus(Modifiers::SHIFT), Key::Z);
const REDO_ALT: KeyboardShortcut = KeyboardShortcut::new(Modifiers::COMMAND, Key::Y);
const ALL: KeyboardShortcut = KeyboardShortcut::new(Modifiers::COMMAND, Key::A);
const RENAME: KeyboardShortcut = KeyboardShortcut::new(Modifiers::COMMAND, Key::R);

enum Gesture {
    Move { grabbed: Id, t: f64, row: i32, plan: Option<MovePlan> },
    Trim { id: Id, edge: Edge, from_edge: f64, preview: Option<(Object, Landing)> },
    /// Le coin de départ est gardé en temps et en hauteur de document : on peut défiler pendant le geste.
    Frame { t: f64, y: f64, before: HashSet<Id> },
}

struct Rename {
    id: Id,
    text: String,
    focused: bool,
}

pub struct App {
    pub ed: Editor,
    pub view: View,
    layout: Arc<Layout>,
    layout_revision: u64,
    waves: WaveStore,
    look: look::Look,
    gesture: Option<Gesture>,
    rename: Option<Rename>,
    menu_on: Option<Id>,
    /// Point d'insertion : un instant et une ligne affichée.
    caret: (f64, i32),
    /// Fichiers déposés dont la durée n'est pas encore lue.
    dropped: Vec<Arc<PathBuf>>,
    /// Où ils iront : choisi au moment du dépôt, pas à la fin de la lecture.
    target: Target,
    /// La souris pendant un glisser venu d'une autre application (`pointer`). `None` : le système ne la donne pas.
    pub outside_pointer: Option<Pos2>,
    report: Report,
    message: String,
    show_report: bool,
    show_times: bool,
    size: egui::Vec2,
    times: Times,
    bench: Option<bench::Bench>,
    /// Image à écrire, et combien d'images attendre encore.
    capture: Option<(PathBuf, u32)>,
}

/// Où arrive un fichier déposé.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Target {
    time: f64,
    row: i32,
    container: Option<Id>,
    lane: i32,
    on_edge: bool,
}

fn is_project(path: &Path) -> bool {
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or_default();
    ext.eq_ignore_ascii_case("objekat") || ext.eq_ignore_ascii_case("json")
}

/// Les dernières images, en millisecondes.
#[derive(Default)]
struct Times {
    interface: VecDeque<f64>,
    total: VecDeque<f64>,
    blocks: usize,
}

impl Times {
    fn push(list: &mut VecDeque<f64>, ms: f64) {
        if list.len() == 240 {
            list.pop_front();
        }
        list.push_back(ms);
    }
}

/// Le thème et les options communs à la fenêtre et aux tests.
pub fn setup(ctx: &egui::Context) {
    ctx.set_theme(egui::Theme::Dark);
    // ⌘+ et ⌘− grossiraient toute l'interface, texte compris.
    ctx.options_mut(|o| o.zoom_with_keyboard = false);
}

impl App {
    pub fn new(ctx: &egui::Context) -> Self {
        setup(ctx);
        let look = look::Look::new(ctx);
        let window = look.sys(look.system.window).c();
        ctx.all_styles_mut(|s| s.visuals.panel_fill = window);
        let ctx = ctx.clone();
        let ed = Editor::new(Project::empty());
        Self {
            layout: Arc::new(ed.layout()),
            layout_revision: ed.revision,
            ed,
            view: View::default(),
            waves: WaveStore::new(move || ctx.request_repaint()),
            look,
            gesture: None,
            rename: None,
            menu_on: None,
            caret: (0.0, 0),
            dropped: vec![],
            target: Target::default(),
            outside_pointer: None,
            report: Report::default(),
            message: "Déposez un projet ou un son sur la fenêtre.".into(),
            show_report: false,
            show_times: true,
            size: egui::Vec2::ZERO,
            times: Times::default(),
            bench: None,
            capture: None,
        }
    }

    pub fn open(&mut self, path: &Path) {
        match load::open(path) {
            Ok((project, report)) => {
                self.message = format!("{} objets lus.", report.objects);
                self.report = report;
                self.show(project);
            }
            Err(e) => self.message = format!("Projet non ouvert. {e}"),
        }
    }

    pub fn show(&mut self, project: Project) {
        let saved = project.view;
        // Les révisions repartent de zéro : la géométrie gardée ne vaut plus rien.
        self.ed = Editor::new(project);
        self.layout = Arc::new(self.ed.layout());
        self.layout_revision = self.ed.revision;
        self.gesture = None;
        self.rename = None;
        self.caret = (0.0, 0);
        self.view = View::default();
        if let Some((pps, block, x, y)) = saved {
            self.view.pps = pps.clamp(layout::MIN_PPS, layout::MAX_PPS);
            self.view.row_h = (block + layout::GAP).clamp(layout::MIN_ROW, layout::MAX_ROW);
            self.view.t0 = x / self.view.pps;
            self.view.y0 = y;
        }
    }

    pub fn start_bench(&mut self, bench: bench::Bench) {
        self.bench = Some(bench);
    }

    /// Écrit la fenêtre dans un PNG puis quitte : deux tailles de blocs, un groupe ouvert, un objet sélectionné.
    pub fn start_capture(&mut self, file: PathBuf) {
        let of = |f: fn(&Object) -> bool| self.layout.entries.iter().find(|e| f(&e.obj)).map(|e| e.obj.id);
        let (group, clip) = (of(|o| o.children().is_some() && !o.infinite), of(|o| matches!(o.kind, Kind::Clip(_))));
        if let Some(id) = group.filter(|id| !self.ed.open.contains(id)) {
            self.ed.toggle_open(&self.layout.clone(), id);
        }
        self.ed.selection.extend(clip);
        (self.view.pps, self.view.row_h) = (36.0, 74.0);
        self.capture = Some((file, 20));
    }

    fn capture_step(&mut self, ctx: &egui::Context) {
        let Some((file, wait)) = &mut self.capture else { return };
        ctx.request_repaint();
        if self.waves.pending() > 0 {
            return;
        }
        *wait = wait.saturating_sub(1);
        if *wait == 1 {
            let (file, ctx2) = (file.clone(), ctx.clone());
            ctx.request_screenshot(move |image| {
                if let Err(e) = write_png(&file, &image) {
                    eprintln!("{} : {e}", file.display());
                }
                ctx2.send_viewport_cmd(egui::ViewportCommand::Close);
            });
        }
    }

    fn relayout(&mut self) {
        if self.layout_revision != self.ed.revision {
            self.layout = Arc::new(self.ed.layout());
            self.layout_revision = self.ed.revision;
        }
    }

    /// Une image. `total_ms` : le temps processeur de l'image d'avant, mesuré par eframe.
    pub fn ui(&mut self, ui: &mut Ui, total_ms: Option<f64>) {
        let started = std::time::Instant::now();
        let ctx = ui.ctx().clone();
        self.waves.collect();
        self.take_files(&ctx);
        self.keyboard(&ctx);
        self.relayout();

        Panel::top("menus").show(ui, |ui| self.menus(ui));
        Panel::bottom("etat").show(ui, |ui| self.status(ui));
        CentralPanel::no_frame().show(ui, |ui| self.canvas(ui));
        self.rename_field(&ctx);
        self.report_window(&ctx);

        let interface = started.elapsed().as_secs_f64() * 1e3;
        Times::push(&mut self.times.interface, interface);
        if let Some(ms) = total_ms {
            Times::push(&mut self.times.total, ms);
        }
        self.capture_step(&ctx);
        if let Some(b) = &mut self.bench {
            b.frame(interface, total_ms, self.times.blocks, self.waves.pending());
            if b.step(&mut self.view, &self.layout, self.size, ctx.pixels_per_point()) {
                ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            }
            ctx.request_repaint();
        }
    }

    // --- Fichiers déposés ---

    fn take_files(&mut self, ctx: &egui::Context) {
        let files: Vec<PathBuf> =
            ctx.input(|i| i.raw.dropped_files.iter().map(|f| f.path().to_path_buf()).collect());
        for f in files {
            if is_project(&f) {
                self.open(&f);
            } else {
                self.target = self.drop_target(ctx);
                let f = Arc::new(f);
                self.waves.get(&f);
                self.dropped.push(f);
            }
        }
        if self.dropped.is_empty() || self.dropped.iter().any(|f| matches!(self.waves.get(f), Wave::Pending)) {
            return;
        }
        // Tous lus : ils arrivent ensemble, en un seul pas d'annulation.
        let (mut ready, mut refused) = (vec![], vec![]);
        for f in std::mem::take(&mut self.dropped) {
            match self.waves.get(&f) {
                Wave::Ready(p) => ready.push(((*f).clone(), p.duration)),
                _ => refused.push(f.file_name().unwrap_or_default().to_string_lossy().into_owned()),
            }
        }
        let n = ready.len();
        if n > 0 {
            let t = self.target;
            self.ed.add_clips(ready, t.time, t.container, t.lane);
        }
        self.message = if refused.is_empty() {
            format!("{n} son(s) posé(s).")
        } else {
            format!("{n} son(s) posé(s). Non lus : {}.", refused.join(", "))
        };
    }

    /// Sous la souris, aimanté ; au point d'insertion si le système ne dit pas où elle est.
    fn drop_target(&self, ctx: &egui::Context) -> Target {
        let origin = ctx.data(|d| d.get_temp::<Pos2>(UiId::unique("lignes"))).unwrap_or_default();
        let lanes = Rect::from_min_size(origin, self.size);
        let (time, row, on_edge) = match self.outside_pointer.filter(|p| lanes.contains(*p)) {
            Some(p) => {
                let at = p - origin;
                let inverted = ctx.input(|i| i.modifiers.command);
                let snap = self.ed.snap(&self.layout, &self.view, &HashSet::new(), inverted);
                let l = snap.time(self.view.t(f64::from(at.x)).max(0.0));
                (l.time, self.view.row(f64::from(at.y)).max(0), l.on_edge)
            }
            None => (self.caret.0, self.caret.1, false),
        };
        let container = self.layout.container_at(row, &HashSet::new()).map(|e| e.obj.id);
        let frame = layout::Frame::new(&self.ed.project.items, &self.layout, &self.ed.open, container);
        let lane = frame.as_ref().map_or(0, |f| f.lane(row));
        Target { time, row: frame.map_or(row, |f| f.row(lane)), container, lane, on_edge }
    }

    /// Pendant le survol : un fantôme par fichier, à sa vraie longueur dès qu'elle est lue.
    fn drop_ghosts(&mut self, ui: &Ui, lanes: Rect) {
        let files: Vec<Option<PathBuf>> = ui.input(|i| i.raw.hovered_files.iter().map(|f| f.path.clone()).collect());
        if files.is_empty() {
            return;
        }
        // Le système n'envoie aucun mouvement pendant ce glisser : sans cela, le repère resterait sur place.
        ui.ctx().request_repaint();
        let p = ui.painter().with_clip_rect(lanes);
        p.rect_stroke(lanes.shrink(2.0), 4.0, (2.0, egui::Color32::WHITE), egui::StrokeKind::Inside);
        let note = |text| {
            p.text(lanes.center(), Align2::CENTER_CENTER, text, FontId::proportional(20.0), egui::Color32::WHITE);
        };
        if files.iter().flatten().any(|f| is_project(f)) {
            note("Ouvrir ce projet");
            return;
        }
        let t = self.drop_target(ui.ctx());
        if self.outside_pointer.is_none() {
            note("Poser au point d'insertion");
        }
        let x = self.view.x(t.time);
        let frame = layout::Frame::new(&self.ed.project.items, &self.layout, &self.ed.open, t.container);
        for (i, f) in files.into_iter().enumerate() {
            let length = match f.map(|f| self.waves.get(&Arc::new(f))) {
                Some(Wave::Ready(w)) => w.duration * self.view.pps,
                _ => 60.0,
            };
            let row = frame.as_ref().map_or(t.row, |f| f.row(t.lane + i as i32));
            let y = self.view.y(row);
            let r = rect_at(lanes.min, (x, (x + length).min(f64::from(self.size.x) + 10.0)), (y, y + self.view.block_h()));
            let fill = egui::Color32::from_white_alpha(50);
            p.rect(r, 2.0, fill, (1.0, egui::Color32::WHITE), egui::StrokeKind::Inside);
        }
        let c = if t.on_edge { egui::Color32::WHITE } else { egui::Color32::from_gray(130) };
        p.vline(lanes.left() + x as f32, lanes.y_range(), (1.0, c));
    }

    // --- Clavier ---

    fn keyboard(&mut self, ctx: &egui::Context) {
        if ctx.text_edit_focused() || self.rename.is_some() {
            return;
        }
        // ⇧⌘Z avant ⌘Z : egui accepte un ⇧ en trop.
        let hit = |s: &KeyboardShortcut| ctx.input_mut(|i| i.consume_shortcut(s));
        let key = |m, k| ctx.input_mut(|i| i.consume_key(m, k));
        if self.gesture.is_some() {
            if key(Modifiers::NONE, Key::Escape) {
                self.gesture = None;
            }
            return;
        }
        if hit(&REDO) || hit(&REDO_ALT) {
            self.ed.redo();
        } else if hit(&UNDO) {
            self.ed.undo();
        } else if hit(&ALL) {
            self.ed.select_all(&self.layout.clone());
        } else if hit(&RENAME) {
            self.begin_rename();
        } else if key(Modifiers::NONE, Key::Delete) || key(Modifiers::NONE, Key::Backspace) {
            self.ed.delete();
        } else if key(Modifiers::NONE, Key::Escape) {
            self.ed.selection.clear();
        }
        for (k, f) in [(Key::R, 1.0 / 1.25), (Key::T, 1.25)] {
            if key(Modifiers::ALT, k) {
                self.view.zoom_rows(f64::from(self.size.y) / 2.0, f);
            } else if key(Modifiers::NONE, k) {
                self.view.zoom_time(f64::from(self.size.x) / 2.0, f);
            }
        }
    }

    // --- Menus ---

    fn menus(&mut self, ui: &mut Ui) {
        let text = |ui: &Ui, s: &KeyboardShortcut| ui.ctx().format_shortcut(s);
        MenuBar::new().ui(ui, |ui| {
            ui.menu_button("Projet", |ui| {
                if ui.button("Rapport de lecture").clicked() {
                    self.show_report = true;
                }
                ui.separator();
                if ui.button("Quitter").clicked() {
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
                }
            });
            ui.menu_button("Édition", |ui| {
                let undo = egui::Button::new("Annuler").shortcut_text(text(ui, &UNDO));
                if ui.add_enabled(self.ed.can_undo(), undo).clicked() {
                    self.ed.undo();
                }
                let redo = egui::Button::new("Rétablir").shortcut_text(text(ui, &REDO));
                if ui.add_enabled(self.ed.can_redo(), redo).clicked() {
                    self.ed.redo();
                }
                ui.separator();
                if ui.add(egui::Button::new("Tout sélectionner").shortcut_text(text(ui, &ALL))).clicked() {
                    self.ed.select_all(&self.layout.clone());
                }
                ui.separator();
                self.object_items(ui);
            });
            ui.menu_button("Affichage", |ui| {
                if ui.button("Tout voir").clicked() {
                    self.view.fit(&self.layout, f64::from(self.size.x));
                }
                ui.checkbox(&mut self.ed.project.snap, "Aimant");
                ui.checkbox(&mut self.ed.project.grid_in_bars, "Grille en mesures");
                ui.checkbox(&mut self.show_times, "Temps par image");
            });
        });
    }

    /// Les entrées qui portent sur la sélection, communes à la barre et au menu contextuel.
    fn object_items(&mut self, ui: &mut Ui) {
        let any = !self.ed.selection.is_empty();
        let one = self.ed.selection.len() == 1;
        let rename = egui::Button::new("Renommer…").shortcut_text(ui.ctx().format_shortcut(&RENAME));
        if ui.add_enabled(one, rename).clicked() {
            self.begin_rename();
        }
        if ui.add_enabled(any, egui::Button::new("Muet / sonore")).clicked() {
            self.ed.toggle_mute();
        }
        if ui.add_enabled(any, egui::Button::new("Supprimer")).clicked() {
            self.ed.delete();
        }
    }

    fn context_items(&mut self, ui: &mut Ui) {
        let Some(id) = self.menu_on else {
            if ui.button("Tout sélectionner").clicked() {
                self.ed.select_all(&self.layout.clone());
            }
            if ui.button("Tout voir").clicked() {
                self.view.fit(&self.layout, f64::from(self.size.x));
            }
            return;
        };
        let group = self.ed.object(id).is_some_and(|o| o.children().is_some());
        if group {
            let word = if self.ed.open.contains(&id) { "Fermer le groupe" } else { "Ouvrir le groupe" };
            if ui.button(word).clicked() {
                self.ed.toggle_open(&self.layout.clone(), id);
            }
            ui.separator();
        }
        self.object_items(ui);
    }

    // --- Renommer ---

    fn begin_rename(&mut self) {
        let mut ids = self.ed.selection.iter();
        if let (Some(id), None) = (ids.next(), ids.next())
            && let Some(o) = self.ed.object(*id)
        {
            self.rename = Some(Rename { id: *id, text: o.display_name(), focused: false });
        }
    }

    fn rename_field(&mut self, ctx: &egui::Context) {
        let Some(r) = &mut self.rename else { return };
        let Some(e) = self.layout.get(r.id) else {
            self.rename = None;
            return;
        };
        let x = self.view.x(e.obj.start).clamp(0.0, f64::from(self.size.x - 220.0).max(0.0));
        let y = self.view.y(e.row).clamp(0.0, f64::from(self.size.y - 24.0).max(0.0));
        let origin = ctx.data(|d| d.get_temp::<Pos2>(UiId::unique("lignes"))).unwrap_or_default();
        let field = Area::new(UiId::unique("renommer"))
            .order(Order::Foreground)
            .fixed_pos(origin + vec2(x as f32, y as f32))
            .show(ctx, |ui| {
                let out = TextEdit::singleline(&mut r.text).id(UiId::unique("nom")).desired_width(210.0).show(ui);
                if !r.focused {
                    r.focused = true;
                    out.response.request_focus();
                    // Tout le nom est pris : taper le remplace.
                    let mut state = out.state;
                    let end = egui::text::CCursor::new(r.text.chars().count());
                    state.cursor.set_char_range(Some(egui::text::CCursorRange::two(egui::text::CCursor::new(0), end)));
                    state.store(ui.ctx(), out.response.id);
                }
                out.response
            })
            .inner;
        if field.lost_focus() {
            let cancelled = ctx.input(|i| i.key_pressed(Key::Escape));
            if let Some(r) = self.rename.take().filter(|_| !cancelled) {
                self.ed.rename(r.id, &r.text);
            }
        }
    }

    // --- Une seconde fenêtre du système ---

    fn report_window(&mut self, ctx: &egui::Context) {
        if !self.show_report {
            return;
        }
        let builder = egui::ViewportBuilder::default().with_title("Rapport de lecture").with_inner_size([520.0, 420.0]);
        let lines = self.report.lines();
        let close = ctx.show_viewport_immediate(egui::ViewportId::from_hash_of("rapport"), builder, |ui, _| {
            CentralPanel::default().show(ui, |ui| {
                egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                    for l in &lines {
                        ui.label(l);
                    }
                });
            });
            ui.ctx().input(|i| i.viewport().close_requested() || i.key_pressed(Key::Escape))
        });
        self.show_report = !close;
    }

    fn status(&self, ui: &mut Ui) {
        ui.horizontal(|ui| {
            ui.label(format!("{} · {}", self.ed.project.name, self.message));
            if self.waves.pending() > 0 {
                ui.label(format!("{} sons en lecture…", self.waves.pending()));
            }
            if self.show_times {
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let line = |name: &str, v: &VecDeque<f64>| {
                        let s = stats::summary(&v.iter().copied().collect::<Vec<_>>());
                        format!("{name} {:.1} / {:.1} / {:.1} ms", s.median, s.p95, s.max)
                    };
                    ui.monospace(format!(
                        "{} blocs · {} · {}",
                        self.times.blocks,
                        line("interface", &self.times.interface),
                        line("image", &self.times.total)
                    ))
                    .on_hover_text("Médiane / p95 / maximum des 240 dernières images, en temps processeur. « image » comprend l'interface, la tessellation et l'envoi au GPU.");
                });
            }
        });
    }

    // --- La timeline ---

    fn canvas(&mut self, ui: &mut Ui) {
        let all = ui.available_rect_before_wrap();
        let (ruler, lanes) = all.split_top_bottom_at_y(all.top() + RULER_H);
        self.size = lanes.size();
        ui.ctx().data_mut(|d| d.insert_temp(UiId::unique("lignes"), lanes.min));
        let canvas = ui.allocate_rect(lanes, Sense::click_and_drag());
        canvas.widget_info(|| {
            let what = format!("Timeline, {} blocs, {} sélectionnés", self.layout.entries.len(), self.ed.selection.len());
            egui::WidgetInfo::labeled(egui::accesskit::Role::Canvas, true, what)
        });
        self.scroll(ui, &canvas);
        self.view.clamp(&self.layout, f64::from(self.size.y));
        self.pointer(ui, &canvas);
        canvas.context_menu(|ui| self.context_items(ui));
        self.relayout();

        self.times.blocks = paint::timeline(
            ui,
            ruler,
            lanes,
            paint::Scene {
                project: &self.ed.project,
                look: &self.look,
                open: &self.ed.open,
                selection: &self.ed.selection,
                layout: &self.layout,
                view: self.view,
                gesture: self.gesture.as_ref(),
                caret: self.caret,
            },
            &mut self.waves,
        );
        self.drop_ghosts(ui, lanes);
    }

    fn scroll(&mut self, ui: &Ui, canvas: &egui::Response) {
        let Some(p) = ui.ctx().pointer_latest_pos().filter(|_| canvas.contains_pointer() || self.gesture.is_some()) else {
            return;
        };
        let at = p - canvas.rect.min;
        let (scroll, zoom, alt) = ui.input(|i| (i.smooth_scroll_delta(), i.zoom_delta_2d(), i.modifiers.alt));
        if zoom != egui::Vec2::splat(1.0) {
            if alt {
                self.view.zoom_rows(f64::from(at.y), f64::from(zoom.y));
            } else {
                self.view.zoom_time(f64::from(at.x), f64::from(zoom.x));
            }
        } else {
            self.view.t0 -= f64::from(scroll.x) / self.view.pps;
            self.view.y0 -= f64::from(scroll.y);
        }
    }

    fn pointer(&mut self, ui: &Ui, canvas: &egui::Response) {
        let local = |p: Pos2| (f64::from(p.x - canvas.rect.left()), f64::from(p.y - canvas.rect.top()));
        let mods = ui.input(|i| i.modifiers);
        let add = mods.command || mods.shift;
        let layout = self.layout.clone();
        let hit = |view: &View, p: Pos2| {
            let (x, y) = local(p);
            layout::hit(&layout, view, x, y).map(|(e, z)| (e.obj.id, z))
        };

        if let (Some(p), None) = (canvas.hover_pos(), &self.gesture) {
            ui.ctx().set_cursor_icon(match hit(&self.view, p) {
                Some((_, Zone::Body)) => CursorIcon::Grab,
                Some(_) => CursorIcon::ResizeHorizontal,
                None => CursorIcon::Default,
            });
        }
        let Some(p) = canvas.interact_pointer_pos().or(ui.ctx().pointer_latest_pos()) else { return };
        let (x, y) = local(p);

        if canvas.double_clicked() {
            if let Some((id, _)) = hit(&self.view, p) {
                self.ed.toggle_open(&layout, id);
            }
        } else if canvas.clicked() {
            let on = hit(&self.view, p).map(|(id, _)| id);
            self.ed.click(on, add);
            self.caret = match on.and_then(|id| layout.get(id)) {
                Some(e) => (e.obj.start, e.row),
                None => (self.view.t(x).max(0.0), self.view.row(y).max(0)),
            };
        }
        if canvas.secondary_clicked() {
            self.menu_on = hit(&self.view, p).map(|(id, _)| id);
            if let Some(id) = self.menu_on.filter(|id| !self.ed.selection.contains(id)) {
                self.ed.click(Some(id), false);
            }
        }

        if canvas.drag_started_by(PointerButton::Primary)
            && let Some(from) = ui.input(|i| i.pointer.press_origin())
        {
            let (x, y) = local(from);
            let t = self.view.t(x);
            self.gesture = Some(match hit(&self.view, from) {
                None => {
                    if !add {
                        self.ed.selection.clear();
                    }
                    Gesture::Frame { t, y: y + self.view.y0, before: self.ed.selection.clone() }
                }
                Some((id, zone)) => {
                    // Saisir un objet hors de la sélection la remplace, ou l'étend.
                    if !self.ed.selection.contains(&id) {
                        self.ed.click(Some(id), add);
                    }
                    match (zone, self.ed.object(id)) {
                        (Zone::TrimLeft, Some(o)) => {
                            Gesture::Trim { id, edge: Edge::Left, from_edge: t - o.start, preview: None }
                        }
                        (Zone::TrimRight, Some(o)) => {
                            Gesture::Trim { id, edge: Edge::Right, from_edge: t - o.end(), preview: None }
                        }
                        _ => Gesture::Move { grabbed: id, t, row: self.view.row(y), plan: None },
                    }
                }
            });
        }

        let (view, ed) = (self.view, &mut self.ed);
        // ⌘ se lit à chaque image : le tenir ou le lâcher pendant le geste prend effet (I-TIM-02).
        match &mut self.gesture {
            None => {}
            Some(Gesture::Move { grabbed, t, row, plan }) => {
                ui.ctx().set_cursor_icon(CursorIcon::Grabbing);
                let snap = ed.snap(&layout, &view, &ed.selection, mods.command);
                *plan = ed.plan_move(&layout, &snap, *grabbed, view.t(x) - *t, view.row(y) - *row);
            }
            Some(Gesture::Trim { id, edge, from_edge, preview }) => {
                ui.ctx().set_cursor_icon(CursorIcon::ResizeHorizontal);
                let snap = ed.snap(&layout, &view, &HashSet::from([*id]), mods.command);
                *preview = ed.plan_trim(&snap, *id, *edge, view.t(x) - *from_edge);
            }
            Some(Gesture::Frame { t, y: from, before }) => {
                let rows = (view.row(*from - view.y0), view.row(y));
                let inside = Editor::in_frame(&layout, (*t, view.t(x)), rows);
                ed.selection = before.union(&inside).copied().collect();
            }
        }
        // Un bouton lâché hors de la fenêtre, ou un geste volé par un menu, termine aussi.
        let released = canvas.drag_stopped() || !ui.input(|i| i.pointer.primary_down());
        if released {
            match self.gesture.take() {
                Some(Gesture::Move { plan: Some(plan), .. }) => {
                    self.ed.apply_move(&plan);
                }
                Some(Gesture::Trim { preview: Some((o, _)), .. }) => {
                    self.ed.replace(o);
                }
                _ => {}
            }
        }
        // `Event` n'est lu que pour savoir si la fenêtre a perdu la main au milieu d'un geste.
        if ui.input(|i| i.events.iter().any(|e| matches!(e, Event::WindowFocused(false)))) {
            self.gesture = None;
        }
    }
}

fn write_png(file: &Path, image: &egui::ColorImage) -> Result<(), String> {
    let out = std::fs::File::create(file).map_err(|e| e.to_string())?;
    let mut png = png::Encoder::new(std::io::BufWriter::new(out), image.width() as u32, image.height() as u32);
    png.set_color(png::ColorType::Rgba);
    png.set_depth(png::BitDepth::Eight);
    let mut w = png.write_header().map_err(|e| e.to_string())?;
    w.write_image_data(image.as_raw()).map_err(|e| e.to_string())
}

/// La fenêtre eframe.
pub struct Window {
    pub app: App,
    control_click: bool,
}

impl Window {
    pub fn new(app: App) -> Self {
        Self { app, control_click: false }
    }
}

/// Sur Mac, ⌃ clic EST un clic droit ; ni winit ni egui ne le font. `held` : le clic en cours en est un.
fn control_click(events: &mut [Event], held: &mut bool) {
    for e in events {
        if let Event::PointerButton { button, pressed, modifiers, .. } = e
            && *button == PointerButton::Primary
        {
            if *pressed {
                *held = modifiers.ctrl && !modifiers.mac_cmd;
            }
            if *held {
                *button = PointerButton::Secondary;
                *held = *pressed;
            }
        }
    }
}

impl eframe::App for Window {
    fn raw_input_hook(&mut self, _: &egui::Context, input: &mut egui::RawInput) {
        if cfg!(target_os = "macos") {
            control_click(&mut input.events, &mut self.control_click);
        }
    }

    fn ui(&mut self, ui: &mut Ui, frame: &mut eframe::Frame) {
        let dragging = ui.input(|i| !i.raw.hovered_files.is_empty() || !i.raw.dropped_files.is_empty());
        let scale = ui.ctx().pixels_per_point();
        self.app.outside_pointer = dragging.then(|| pointer::in_window(frame, scale)).flatten();
        #[cfg(target_os = "macos")]
        {
            self.app.look.p3 = mac::display_p3(frame);
        }
        self.app.ui(ui, frame.info().cpu_usage.map(|s| f64::from(s) * 1e3));
    }
}

fn rect_at(min: Pos2, x: (f64, f64), y: (f64, f64)) -> Rect {
    Rect::from_min_max(min + vec2(x.0 as f32, y.0 as f32), min + vec2(x.1 as f32, y.1 as f32))
}


#[cfg(test)]
mod tests;
