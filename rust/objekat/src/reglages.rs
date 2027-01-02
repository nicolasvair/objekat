//! Ce que l'app retient d'un lancement à l'autre : `reglages.json`, dans son dossier. Seul un choix fait à la main s'y écrit, donc avec les menus
//! (lot 5) ; d'ici là, il se lit.

use serde_json::Value;

/// Les choix du menu audio : `output`, `input`, `buffer`, `other`. Jamais la fréquence (M-AUD-02).
pub fn audio() -> Value {
    let texte = std::fs::read(objekat_systeme::app_folder().join("reglages.json"));
    let mut tout: Value = texte.ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    tout.get_mut("audio").map(Value::take).unwrap_or_default()
}
