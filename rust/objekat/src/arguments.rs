/// Les arguments de lancement. `--clé=valeur` ; la forme séparée n'est tolérée que par compatibilité, comme dans l'app Swift.
pub struct Arguments(Vec<String>);

/// Connus de l'app Swift, pas encore portés : refusés au lancement, jamais ignorés en silence.
/// `virtual-midi` est accepté : il ajoute une entrée, et les commandes qui la lisent n'existent qu'au lot 8.
const NOT_PORTED: [&str; 5] = ["exec", "diag-log", "diag-dir", "diag-max-mb", "osc-helper"];

impl Arguments {
    pub fn new(raw: impl IntoIterator<Item = String>) -> Self {
        Self(raw.into_iter().collect())
    }

    pub fn flag(&self, name: &str) -> bool {
        self.0.iter().any(|a| a.strip_prefix("--") == Some(name))
    }

    pub fn value(&self, name: &str) -> Option<&str> {
        let joined = self.0.iter().find_map(|a| a.strip_prefix("--")?.strip_prefix(name)?.strip_prefix('='));
        let apart = || {
            let i = self.0.iter().position(|a| a.strip_prefix("--") == Some(name))?;
            self.0.get(i + 1).map(String::as_str).filter(|v| !v.starts_with("--"))
        };
        match joined {
            Some(v) => Some(v).filter(|v| !v.is_empty()),
            None => apart(),
        }
    }

    pub fn not_ported(&self) -> Option<&'static str> {
        NOT_PORTED.into_iter().find(|n| self.flag(n) || self.value(n).is_some())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(line: &str) -> Arguments {
        Arguments::new(line.split(' ').map(String::from))
    }

    #[test]
    fn joined_first_apart_tolerated() {
        let a = args("--headless --socket=/tmp/a=b.sock --language --api");
        assert!(a.flag("headless") && a.flag("api") && !a.flag("socket"));
        assert_eq!(a.value("socket"), Some("/tmp/a=b.sock"));
        assert_eq!(a.value("language"), None);
        assert_eq!(args("--socket /tmp/x").value("socket"), Some("/tmp/x"));
        assert_eq!(args("--socket= --api").value("socket"), None);
    }

    #[test]
    fn what_is_not_ported_is_told() {
        assert_eq!(args("--headless --exec=/a").not_ported(), Some("exec"));
        assert_eq!(args("--headless --virtual-midi --virtual-audio=in:4 --no-audio --no-recent").not_ported(), None);
    }
}
