use eframe::egui;
use objekat_proto_ui::{generate, load, ui};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const HELP: &str = "\
Prototype jetable de la timeline d'Objekat. N'écrit jamais dans le projet ouvert.

  objekat-proto-ui [PROJET]                 ouvre la fenêtre
  objekat-proto-ui --rapport PROJET         dit ce qui est lu et ignoré, sans fenêtre
  objekat-proto-ui --generer petit|gros DOSSIER   écrit un projet synthétique et ses WAV
  objekat-proto-ui --banc PROJET            joue défilement et zoom, affiche les temps, quitte
  objekat-proto-ui --banc-court PROJET      le même parcours en trois fois moins d'images
  objekat-proto-ui --capture PROJET PNG     écrit une image de la fenêtre, quitte";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let done = match args[..] {
        ["--aide" | "--help" | "-h"] => {
            println!("{HELP}");
            Ok(())
        }
        ["--rapport", file] => report(Path::new(file)),
        ["--generer", size, folder] => generate(size, Path::new(folder)),
        ["--banc", file] => window(Some(file.into()), Mode::Bench { short: false }),
        ["--banc-court", file] => window(Some(file.into()), Mode::Bench { short: true }),
        ["--capture", file, png] => window(Some(file.into()), Mode::Capture(png.into())),
        [] => window(None, Mode::Open),
        [file] if !file.starts_with('-') => window(Some(file.into()), Mode::Open),
        _ => Err(format!("Arguments non compris.\n\n{HELP}")),
    };
    match done {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

fn report(file: &Path) -> Result<(), String> {
    for line in load::open(file)?.1.lines() {
        println!("{line}");
    }
    Ok(())
}

fn generate(size: &str, folder: &Path) -> Result<(), String> {
    let size = match size {
        "petit" => generate::SMALL,
        "gros" => generate::BIG,
        other => return Err(format!("Taille « {other} » : petit ou gros.")),
    };
    // Un dossier qui contient déjà un projet n'est jamais écrasé.
    if folder.join("projet.objekat.json").exists() {
        return Err(format!("{} contient déjà un projet.", folder.display()));
    }
    println!("{}", generate::project(folder, &size)?.display());
    Ok(())
}

enum Mode {
    Open,
    Bench { short: bool },
    Capture(PathBuf),
}

fn window(file: Option<PathBuf>, mode: Mode) -> Result<(), String> {
    if let Some(f) = file.as_ref().filter(|_| !matches!(mode, Mode::Open)) {
        load::open(f)?;
    }
    let mut options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default().with_title("Objekat — prototype Rust").with_inner_size([1400.0, 860.0]),
        // Les formes d'onde sont des maillages : sans cela, leurs bords seraient crénelés.
        multisampling: 4,
        ..Default::default()
    };
    if matches!(mode, Mode::Bench { .. }) {
        // Sans attendre l'écran : sinon on mesure sa fréquence.
        options.wgpu_options.surface.present_mode = eframe::wgpu::PresentMode::AutoNoVsync;
    }
    eframe::run_native(
        "objekat-proto-ui",
        options,
        Box::new(move |cc| {
            let mut app = ui::App::new(&cc.egui_ctx);
            if let Some(f) = &file {
                app.open(f);
            }
            match mode {
                Mode::Open => {}
                Mode::Capture(png) => app.start_capture(png),
                Mode::Bench { short } => {
                let adapter = cc.wgpu_render_state.as_ref().map(|r| {
                    let i = r.adapter.get_info();
                    let soft = if i.device_type == eframe::wgpu::DeviceType::Cpu { " — RENDU LOGICIEL, sans GPU" } else { "" };
                    format!("{} ({:?}){soft}", i.name, i.backend)
                });
                app.start_bench(ui::bench::Bench::new(adapter.unwrap_or_default(), short));
            }
            }
            Ok(Box::new(ui::Window::new(app)))
        }),
    )
    .map_err(|e| format!("Fenêtre impossible : {e}"))
}
