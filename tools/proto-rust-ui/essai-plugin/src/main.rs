//! Essai : l'éditeur d'un plugin ouvert à côté d'une fenêtre egui, puis incrusté dedans.
//! `essai-plugin [PLUGIN]` à la main ; `essai-plugin --essai [PLUGIN]` joue tout seul et rend 0 si tout va.
mod host;

use eframe::egui::{self, CentralPanel, Panel, Sense, vec2};
use eframe::wgpu::rwh::{HasWindowHandle, RawWindowHandle};
use host::{Host, Plugin};
use std::ffi::c_void;
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

static FAILED: AtomicBool = AtomicBool::new(false);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Place {
    Apart,
    Inside,
}

struct App {
    host: Host,
    plugin: Option<Plugin>,
    file: String,
    name: String,
    place: Option<Place>,
    typed: String,
    frames: u64,
    /// Les durées entre deux images pendant qu'un éditeur est ouvert.
    last: Instant,
    worst: Duration,
    script: Option<Script>,
}

fn native(frame: &eframe::Frame) -> Option<*mut c_void> {
    match frame.window_handle().ok()?.as_raw() {
        RawWindowHandle::AppKit(h) => Some(h.ns_view.as_ptr()),
        RawWindowHandle::Win32(h) => Some(h.hwnd.get() as *mut c_void),
        RawWindowHandle::Xlib(h) => Some(h.window as *mut c_void),
        RawWindowHandle::Xcb(h) => Some(h.window.get() as usize as *mut c_void),
        // Wayland n'accepte pas la fenêtre d'un autre client dans la sienne.
        _ => None,
    }
}

impl App {
    fn load(&mut self) -> Result<(), String> {
        self.plugin = None;
        self.place = None;
        let started = Instant::now();
        let (plugin, name) = self.host.open(self.file.trim())?;
        println!("Chargé : {name}, en {} ms", started.elapsed().as_millis());
        (self.plugin, self.name) = (Some(plugin), name);
        Ok(())
    }

    fn show(&mut self, place: Place, frame: &eframe::Frame) -> Result<(), String> {
        let plugin = self.plugin.as_ref().ok_or("aucun plugin")?;
        let parent = match place {
            Place::Apart => None,
            Place::Inside => Some(native(frame).ok_or("cette fenêtre ne peut pas en accueillir une autre (Wayland)")?),
        };
        if !plugin.show(parent) {
            return Err("l'éditeur ne s'est pas ouvert".into());
        }
        (self.place, self.worst, self.last) = (Some(place), Duration::ZERO, Instant::now());
        Ok(())
    }

    fn hide(&mut self) {
        if let Some(p) = &self.plugin {
            p.hide();
        }
        self.place = None;
    }
}

impl eframe::App for App {
    fn logic(&mut self, ctx: &egui::Context, _: &mut eframe::Frame) {
        self.host.pump();
        if self.plugin.as_ref().is_some_and(Plugin::crossed) {
            self.hide();
        }
        // Linux : c'est cette boucle qui fait vivre l'éditeur.
        ctx.request_repaint_after(Duration::from_millis(16));
    }

    fn ui(&mut self, ui: &mut egui::Ui, frame: &mut eframe::Frame) {
        self.frames += 1;
        self.worst = self.worst.max(self.last.elapsed());
        self.last = Instant::now();
        let mut asked = Ok(());
        Panel::top("commandes").show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut self.file).desired_width(420.0));
                if ui.button("Charger").clicked() {
                    asked = self.load();
                }
                ui.add_enabled_ui(self.plugin.is_some(), |ui| {
                    if ui.button("Fenêtre à part").clicked() {
                        asked = self.show(Place::Apart, frame);
                    }
                    if ui.button("Dans cette fenêtre").clicked() {
                        asked = self.show(Place::Inside, frame);
                    }
                    if ui.button("Fermer").clicked() {
                        self.hide();
                    }
                });
            });
            ui.horizontal(|ui| {
                ui.label(&self.name);
                if let Some(p) = &self.plugin {
                    let mut v = p.get();
                    if ui.add(egui::Slider::new(&mut v, 0.0..=1.0).text("premier réglage")).changed() {
                        p.set(v);
                    }
                }
                ui.add(egui::TextEdit::singleline(&mut self.typed).hint_text("taper ici aussi").desired_width(160.0));
                ui.label(format!("image {} · pire écart {} ms", self.frames, self.worst.as_millis()));
            });
        });
        if let Err(e) = asked {
            self.name = e;
        }
        CentralPanel::default().show(ui, |ui| {
            ui.label("L'éditeur incrusté se pose sous cette ligne. La barre animée prouve qu'egui continue de dessiner.");
            let w = ui.available_width();
            let (bar, _) = ui.allocate_exact_size(vec2(w, 6.0), Sense::hover());
            let x = bar.left() + (self.frames % 200) as f32 / 200.0 * (w - 40.0);
            let knob = egui::Rect::from_min_size(egui::pos2(x, bar.top()), vec2(40.0, 6.0));
            ui.painter().rect_filled(knob, 3.0, egui::Color32::LIGHT_BLUE);
            if let (Some(p), Some(Place::Inside)) = (&self.plugin, self.place) {
                let at = ui.cursor().min;
                p.place(at.x.round() as i32, at.y.round() as i32);
            }
        });
        if let Some(mut s) = self.script.take() {
            match s.step(self, frame) {
                Ok(true) => println!("TOUT VA"),
                Ok(false) => {
                    self.script = Some(s);
                    return;
                }
                Err(e) => {
                    println!("ÉCHEC : {e}");
                    FAILED.store(true, Ordering::Relaxed);
                }
            }
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
        }
    }

    fn on_exit(&mut self) {
        self.plugin = None;
        self.host.stop();
    }
}

/// Ouvre et ferme plusieurs fois de chaque façon, change la taille et le réglage, vérifie qu'egui dessine toujours.
struct Script {
    turn: usize,
    wait: u32,
    since: Instant,
    frames: u64,
}

const TURNS: usize = 10;

impl Script {
    fn step(&mut self, app: &mut App, frame: &eframe::Frame) -> Result<bool, String> {
        if self.since.elapsed() > Duration::from_secs(20) {
            return Err(format!("bloqué au tour {} (état {})", self.turn, app.plugin.as_ref().map_or(-1, Plugin::state)));
        }
        let place = if self.turn < TURNS / 2 { Place::Apart } else { Place::Inside };
        self.wait += 1;
        match self.wait {
            5 if self.turn == 0 => app.load()?,
            10 => {
                app.show(place, frame)?;
                self.frames = app.frames;
            }
            40 => {
                let p = app.plugin.as_ref().ok_or("plugin perdu")?;
                let (w, h) = p.size();
                if p.state() < 2 || w < 10 || h < 10 {
                    // Une machine lente : on laisse encore du temps.
                    self.wait = 39;
                    return Ok(false);
                }
                let v = 0.1 + self.turn as f32 * 0.07;
                p.set(v);
                p.resize(w + 60, h + 40);
            }
            70 => {
                let p = app.plugin.as_ref().ok_or("plugin perdu")?;
                let want = 0.1 + self.turn as f32 * 0.07;
                let (w, h) = p.size();
                println!(
                    "tour {} {place:?} : état {} · {w}×{h} · réglage {:.2} (posé {want:.2}) · {} images · pire écart {} ms",
                    self.turn + 1, p.state(), p.get(), app.frames - self.frames, app.worst.as_millis()
                );
                if (p.get() - want).abs() > 0.02 {
                    return Err("le réglage n'est pas revenu".into());
                }
                app.hide();
                if app.plugin.as_ref().is_some_and(|p| p.state() != 0) {
                    return Err("l'éditeur est resté ouvert".into());
                }
            }
            80 => {
                self.turn += 1;
                self.wait = 6;
                self.since = Instant::now();
                return Ok(self.turn == TURNS);
            }
            _ => {}
        }
        Ok(false)
    }
}

fn main() -> ExitCode {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let auto = args.first().is_some_and(|a| a == "--essai");
    if auto {
        args.remove(0);
    }
    let file = args.pop().unwrap_or_else(|| host::output().join("Temoin.vst3").display().to_string());
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default().with_title("Essai de plugin").with_inner_size([1000.0, 640.0]),
        ..Default::default()
    };
    let ran = eframe::run_native(
        "objekat-essai-plugin",
        options,
        Box::new(move |_| {
            // Après la création de la fenêtre : winit doit avoir installé son application le premier.
            let host = Host::start()?;
            let script = auto.then(|| Script { turn: 0, wait: 0, since: Instant::now(), frames: 0 });
            Ok(Box::new(App {
                host,
                plugin: None,
                file,
                name: "aucun plugin".into(),
                place: None,
                typed: String::new(),
                frames: 0,
                last: Instant::now(),
                worst: Duration::ZERO,
                script,
            }))
        }),
    );
    if let Err(e) = ran {
        println!("ÉCHEC : {e}");
        return ExitCode::FAILURE;
    }
    if FAILED.load(Ordering::Relaxed) { ExitCode::FAILURE } else { ExitCode::SUCCESS }
}
