use std::env;
use std::path::PathBuf;

/// Le dossier de l'app. Ne le crée pas.
pub fn app_folder() -> PathBuf {
    let home = env::home_dir().unwrap_or_default();
    let given = |name| env::var_os(name).map(PathBuf::from).filter(|p| p.is_absolute());
    if cfg!(windows) {
        given("LOCALAPPDATA").unwrap_or_else(|| home.join(r"AppData\Local")).join("Objekat")
    } else if cfg!(target_os = "macos") {
        let base = home.join("Library/Application Support");
        // Écrit comme le disque l'écrit : une ancienne version l'a créé « objekat », et ce disque ignore la casse.
        let on_disk = base.read_dir().ok().and_then(|entries| {
            entries.flatten().map(|e| e.file_name()).find(|n| n.to_str().is_some_and(|n| n.eq_ignore_ascii_case("Objekat")))
        });
        base.join(on_disk.unwrap_or_else(|| "Objekat".into()))
    } else {
        given("XDG_DATA_HOME").unwrap_or_else(|| home.join(".local/share")).join("Objekat")
    }
}
