use crate::language::{Text, say};
use crate::projet::{Chargement, Projet, charger, id};
use objekat_api::{Host, Jobs};
use objekat_modele::montre::Mots;
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::path::Path;
use std::time::SystemTime;

/// Ce que les commandes pilotent. Un seul onglet jusqu'au lot 2.
pub struct Session {
    pub language: &'static str,
    pub words: Mots,
    pub records_recent: bool,
    pub address: String,
    pub dialog_policy: &'static str,
    /// Ce qui a été dit sans fenêtre pour le montrer (`app.dialogs`), le plus récent à la fin.
    pub dialogs: VecDeque<Value>,
    pub jobs: Jobs,
    pub tab: String,
    pub project: Projet,
    pub last_load: Option<Chargement>,
}

impl Host for Session {
    fn in_flight(&self) -> Vec<String> {
        let jobs = self.jobs.running();
        if jobs.is_empty() { vec![] } else { vec![format!("jobs running: {}", jobs.join(", "))] }
    }

    fn batch_begins(&mut self) {
        self.project.historique.ouvrir(&self.project.doc);
    }

    fn batch_ends(&mut self) {
        self.project.historique.fermer(&self.project.doc);
    }
}

impl Session {
    pub fn new(language: &'static str, records_recent: bool, address: &Path) -> Self {
        Self {
            language,
            words: Mots::de(language),
            records_recent,
            address: address.display().to_string(),
            dialog_policy: "ask",
            dialogs: VecDeque::new(),
            jobs: Jobs::default(),
            tab: id().to_string(),
            project: Projet::vide(language),
            last_load: None,
        }
    }

    /// Une question à laquelle la politique a répondu sans la montrer.
    pub fn answered(&mut self, title: Text, info: Text, value: &str, answer: &str) {
        self.record(title, say(self.language, info, &[value]), answer);
    }

    pub fn notify(&mut self, title: Text, info: String) {
        self.record(title, info, "reported");
    }

    fn record(&mut self, title: Text, info: String, answer: &str) {
        if self.dialogs.len() == 100 {
            self.dialogs.pop_front();
        }
        let at = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap_or_default().as_secs_f64();
        self.dialogs.push_back(json!({"title": say(self.language, title, &[]), "info": info, "answer": answer, "at": at}));
    }

    /// Lit un projet sans toucher à celui qui est ouvert.
    pub fn read(&self, path: &Path) -> (Option<Projet>, Chargement) {
        charger(path, &self.words)
    }

    /// Met un projet lu à la place de celui-ci, et dit ce qu'il faut en savoir. Un échec laisse tout en place.
    pub fn adopt(&mut self, (project, load): (Option<Projet>, Chargement)) -> Result<(), String> {
        let result = load.resultat.as_ref().map(|o| o.envois_changes.clone()).map_err(String::clone);
        self.last_load = Some(load);
        let sends = result?;
        self.project = project.expect("an opening that succeeds gives a project");
        if self.project.plus_recent.is_some() {
            self.notify(Text::NewerTitle, say(self.language, Text::NewerInfo, &[&self.project.nom]));
        }
        if !sends.is_empty() {
            let mut shown: Vec<String> = sends.iter().take(12).map(|n| format!("\u{2022} {n}")).collect();
            if sends.len() > 12 {
                shown.push("\u{2026}".into());
            }
            self.notify(Text::SendsTitle, say(self.language, Text::SendsInfo, &[&shown.join("\n")]));
        }
        Ok(())
    }
}
