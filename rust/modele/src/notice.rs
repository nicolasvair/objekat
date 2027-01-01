//! La notice écrite en tête de chaque projet (`_readme`) : ce que chaque champ veut dire. Le texte de `SessionSchema.swift`, mot pour mot.

const TEXTE: &str = include_str!("notice.txt");

pub fn lignes() -> Vec<String> {
    TEXTE.lines().map(str::to_owned).collect()
}
