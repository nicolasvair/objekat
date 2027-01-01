use crate::arguments::Arguments;

const SUPPORTED: [&str; 3] = ["fr", "en", "es"];

/// `--language=` pour ce lancement, sinon celle du système, sinon l'anglais. Rien n'est retenu.
pub fn current(arguments: &Arguments) -> &'static str {
    let asked = arguments.value("language").and_then(|code| SUPPORTED.into_iter().find(|s| *s == code));
    asked.unwrap_or_else(|| among(&objekat_systeme::ui_languages()))
}

/// La première que nous parlons, dans l'ordre du compte.
fn among(wanted: &[String]) -> &'static str {
    let known = |w: &String| SUPPORTED.into_iter().find(|s| w.split(['-', '_', '.']).next() == Some(*s));
    wanted.iter().find_map(known).unwrap_or("en")
}

/// Les textes arrivent avec leur catalogue (lot 5) ; celui-ci est le seul que l'API montre déjà.
pub fn untitled(language: &str) -> &'static str {
    match language {
        "fr" => "Sans titre",
        "es" => "Sin título",
        _ => "Untitled",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_one_we_speak() {
        let pick = |l: &[&str]| among(&l.iter().map(|s| s.to_string()).collect::<Vec<_>>());
        assert_eq!(pick(&["de-DE", "es-419", "fr"]), "es");
        assert_eq!(pick(&["fr_FR.UTF-8"]), "fr");
        assert_eq!(pick(&["C.UTF-8"]), "en");
        assert_eq!(pick(&["fra"]), "en");
    }

    #[test]
    fn the_argument_wins_when_we_speak_it() {
        let with = |a: &str| current(&Arguments::new([a.to_string()]));
        assert_eq!(with("--language=es"), "es");
        assert!(SUPPORTED.contains(&with("--language=xx")));
    }
}
