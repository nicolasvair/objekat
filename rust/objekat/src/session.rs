use crate::courbes::Wheel;
use crate::ecoute::meme_son;
use crate::language::{Text, say};
use crate::projet::{Chargement, Projet, charger, id};
use objekat_api::{Error, Event, Host, Jobs, Params};
use objekat_edition::courbes::Passage;
use objekat_edition::envois;
use objekat_edition::etages::Hote;
use objekat_edition::presse::Presse;
use objekat_edition::solo::Solo;
use objekat_modele::montre::Mots;
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id};
use objekat_son::plugins::Registre;
use serde_json::{Value, json};
use std::collections::{HashSet, VecDeque};
use std::path::Path;
use std::sync::mpsc::Sender;
use std::time::SystemTime;

/// Un onglet ; celui qu'on montre a son projet dans la session.
pub struct Tab {
    pub id: Id,
    parked: Option<Projet>,
}

/// Ce qui a été copié, et l'onglet d'où il vient tant que son projet y est encore.
pub struct Clipboard {
    pub content: Presse,
    pub origin: Option<Id>,
}

pub struct Edit {
    pub before: Document,
    /// Modifié depuis le dernier enregistrement, déjà avant elle.
    pub modified: bool,
    pub tab: Id,
    /// La réponse donnée d'avance à « couper ou reprendre ? ».
    pub cut_routes: Option<bool>,
}

/// Les envois choisis dans l'inspecteur, et ceux qu'on a copiés. Ils appartiennent à l'écran, pas au projet.
#[derive(Default)]
pub struct SendSelection {
    pub sender: Option<Id>,
    pub auxes: HashSet<Id>,
    pub copied: Vec<envois::Copie>,
    /// Le projet d'où ils viennent, tant que son onglet le tient encore.
    pub origin: Option<Id>,
    /// La dernière copie faite était celle-là.
    pub last: bool,
}

impl SendSelection {
    pub fn clear(&mut self) {
        (self.sender, self.auxes) = (None, HashSet::new());
    }
}

/// Les cartes choisies dans une chaîne, et celles qu'on a copiées. Comme les envois, elles appartiennent à l'écran.
#[derive(Default)]
pub struct CardSelection {
    pub host: Option<Hote>,
    pub ids: HashSet<Id>,
    pub copied: Vec<Plugin>,
    pub origin: Option<Id>,
}

impl CardSelection {
    pub fn clear(&mut self) {
        (self.host, self.ids) = (None, HashSet::new());
    }

    pub fn take(&mut self, host: Hote, ids: HashSet<Id>) {
        (self.host, self.ids) = (Some(host), ids);
    }
}

/// Ce que les commandes pilotent.
pub struct Session {
    pub language: &'static str,
    pub words: Mots,
    pub records_recent: bool,
    pub address: String,
    pub dialog_policy: &'static str,
    /// Ce qui a été dit sans fenêtre pour le montrer (`app.dialogs`), le plus récent à la fin.
    pub dialogs: VecDeque<Value>,
    pub jobs: Jobs,
    /// Où un travail en fond dit qu'il a fini.
    pub events: Option<Sender<Event>>,
    pub export: Option<crate::export::Export>,
    /// Jamais vide.
    pub tabs: Vec<Tab>,
    pub active: usize,
    /// Le projet de l'onglet montré.
    pub project: Projet,
    pub last_load: Option<Chargement>,
    pub clipboard: Option<Clipboard>,
    in_batch: bool,
    /// Ce qu'il faut pour reprendre la commande en cours.
    pub edit: Option<Edit>,
    pub sends: SendSelection,
    pub cards: CardSelection,
    /// Le passage de courbes copié.
    pub curves: Option<Passage>,
    pub wheel: Option<Wheel>,
    pub ecoute: crate::ecoute::Ecoute,
    pub disques: crate::disques::Disques,
    pub modifies: crate::modifies::Modifies,
    /// Les instances du projet montré.
    pub plugins: Registre,
    /// Le document qu'elles suivent.
    suivi: Option<Document>,
    pub catalogue: crate::plugins::Catalogue,
    pub solo: Solo,
    /// Un export n'entend pas le solo ; pour les essais, si.
    pub exports_keep_solo: bool,
}

impl Host for Session {
    fn in_flight(&self) -> Vec<String> {
        let jobs = self.jobs.running();
        let busy = (!jobs.is_empty()).then(|| format!("jobs running: {}", jobs.join(", ")));
        let silent = (!self.ecoute.a_jour()).then(|| "the last change is not heard yet".to_owned());
        let opening = match self.plugins.a_ouvrir() {
            0 => None,
            n => Some(format!("plugins opening: {n}")),
        };
        busy.into_iter().chain(opening).chain(silent).collect()
    }

    fn woken(&mut self) {
        crate::export::finish(self);
        crate::plugins::finir(self);
        self.plugins.avancer();
        self.cards_moved();
        crate::disques::entendre(self);
        crate::modifies::reprendre(self);
    }

    fn moved_on(&mut self) {
        crate::disques::rendre(self);
        crate::modifies::reprendre(self);
        self.moved_on_here();
    }

    fn batch_begins(&mut self) {
        self.capture();
        self.in_batch = true;
        self.project.historique.ouvrir(&self.project.doc);
    }

    fn batch_ends(&mut self) {
        self.in_batch = false;
        self.project.historique.fermer(&self.project.doc);
    }

    fn edit_begins(&mut self, p: &Params) {
        self.capture();
        if !self.in_batch {
            self.project.historique.commencer();
            let cut_routes = p.0.get("cut_routes").and_then(Value::as_bool);
            self.edit =
                Some(Edit { before: self.project.doc.clone(), modified: self.project.modifie, tab: self.tab(), cut_routes });
        }
    }

    fn edit_ends(&mut self, failed: bool) -> Result<(), Error> {
        if self.in_batch { Ok(()) } else { crate::cables::regler(self, failed) }
    }
}

impl Session {
    /// Ce qui a changé s'entend.
    pub fn moved_on_here(&mut self) {
        self.suivre_les_plugins();
        self.ecoute.montrer(self.project.doc.audio_locks.as_ref());
        let r = &self.project.reperes;
        let jouees = self.plugins.jouees();
        self.ecoute.suivre(&self.project.doc, &self.solo, &jouees, r.boucle.filter(|_| r.en_boucle));
    }

    /// Les instances suivent le projet, si quelque chose a pu changer pour elles.
    pub fn suivre_les_plugins(&mut self) {
        if let Some(o) = &self.ecoute.ouverte {
            self.plugins.regler(o.lecteur.reglage.frequence, o.lecteur.bloc_de_seance);
        }
        let doc = &self.project.doc;
        if !self.suivi.as_ref().is_some_and(|d| meme_son(d, doc)) || self.plugins.a_redemander() {
            self.plugins.suivre(doc);
            self.suivi = Some(doc.clone());
        }
    }

    /// Le document prend l'état des plugins qui en ont changé : avant un geste, une copie, une annulation ou un enregistrement.
    pub fn capture(&mut self) {
        self.project.modifie |= self.plugins.capturer(&mut self.project.doc);
    }

    /// Ce plugin donne son état aux autres de son FX link. Rend qui a changé.
    pub fn spread(&mut self, id: Id) -> Vec<Id> {
        let (touched, laid) = self.plugins.capturer_de(&mut self.project.doc, Some(id));
        self.project.modifie |= touched || !laid.is_empty();
        laid
    }

    pub fn each_project(&mut self, mut f: impl FnMut(&mut Projet)) {
        self.tabs.iter_mut().filter_map(|t| t.parked.as_mut()).chain([&mut self.project]).for_each(&mut f);
    }

    /// Une carte est partie, revenue, ou a changé : la lecture suit, et le lecteur neuf reçoit le projet.
    pub fn cards_moved(&mut self) {
        if let Some(lost) = self.ecoute.bouge() {
            self.notify(Text::CardLostTitle, say(self.language, Text::CardLostInfo, &[&lost]));
        }
        self.moved_on();
    }

    /// Les cartes d'un projet qui s'en va ne désignent plus rien ; celles qu'on a copiées viennent d'ailleurs.
    pub fn leaves_chains(&mut self) {
        self.sends.clear();
        self.cards.clear();
        let here = self.tab();
        self.cards.origin.take_if(|o| *o == here);
    }

    /// La lecture s'arrête, et le solo avec elle.
    pub fn leaves_project(&mut self) {
        self.ecoute.arreter();
        self.solo = Solo::default();
        // Un autre projet peut tenir les mêmes plugins, à d'autres réglages.
        self.suivi = None;
    }

    pub fn new(language: &'static str, records_recent: bool, address: &Path) -> Self {
        Self {
            language,
            words: Mots::de(language),
            records_recent,
            address: address.display().to_string(),
            dialog_policy: "ask",
            dialogs: VecDeque::new(),
            jobs: Jobs::default(),
            events: None,
            export: None,
            tabs: vec![Tab { id: id(), parked: None }],
            active: 0,
            project: Projet::vide(language),
            last_load: None,
            clipboard: None,
            in_batch: false,
            edit: None,
            sends: SendSelection::default(),
            cards: CardSelection::default(),
            curves: None,
            wheel: None,
            ecoute: Default::default(),
            disques: Default::default(),
            modifies: Default::default(),
            plugins: Registre::default(),
            suivi: None,
            catalogue: Default::default(),
            solo: Solo::default(),
            exports_keep_solo: false,
        }
    }

    /// Une question à laquelle la politique a répondu sans la montrer.
    pub fn answered(&mut self, title: Text, info: Text, value: &str, answer: &str) {
        self.record(title, say(self.language, info, &[value]), answer);
    }

    pub fn notify(&mut self, title: Text, info: String) {
        self.record(title, info, "reported");
    }

    pub fn record(&mut self, title: Text, info: String, answer: &str) {
        self.record_said(say(self.language, title, &[]), info, answer);
    }

    pub fn record_said(&mut self, title: String, info: String, answer: &str) {
        if self.dialogs.len() == 100 {
            self.dialogs.pop_front();
        }
        let at = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap_or_default().as_secs_f64();
        self.dialogs.push_back(json!({"title": title, "info": info, "answer": answer, "at": at}));
    }

    /// L'onglet montré.
    pub fn tab(&self) -> Id {
        self.tabs[self.active].id
    }

    pub fn tab_project(&self, i: usize) -> &Projet {
        self.tabs[i].parked.as_ref().unwrap_or(&self.project)
    }

    /// L'onglet qui tient ce fichier, même si son dossier a changé de place.
    pub fn tab_of(&mut self, path: &Path) -> Option<usize> {
        for p in self.tabs.iter_mut().filter_map(|t| t.parked.as_mut()).chain([&mut self.project]) {
            let _ = p.suivre_le_dossier(); // parti : son ancien chemin ne sera le même fichier que personne
        }
        let holds = |i: &usize| self.tab_project(*i).chemin.as_ref().is_some_and(|c| objekat_systeme::meme_fichier(c, path));
        (0..self.tabs.len()).find(holds)
    }

    /// Un projet vide dans un onglet neuf, montré.
    pub fn new_tab(&mut self) {
        self.tabs.push(Tab { id: id(), parked: Some(Projet::vide(self.language)) });
        self.select_tab(self.tabs.len() - 1);
    }

    pub fn select_tab(&mut self, i: usize) {
        let Some(mut shown) = self.tabs[i].parked.take() else { return };
        self.capture();
        self.leaves_project();
        // Un lot qui change d'onglet laisse un pas dans chacun.
        if self.in_batch {
            self.project.historique.fermer(&self.project.doc);
            shown.historique.ouvrir(&shown.doc);
        }
        let left = std::mem::replace(&mut self.project, shown);
        self.tabs[self.active].parked = Some(left);
        self.sends.clear();
        self.cards.clear();
        self.active = i;
        crate::modifies::regarder(self, "tabReturn");
    }

    pub fn move_tab(&mut self, from: usize, to: usize) {
        let shown = self.tab();
        let tab = self.tabs.remove(from);
        self.tabs.insert(to, tab);
        self.active = self.tabs.iter().position(|t| t.id == shown).expect("the tab shown is still there");
    }

    /// Ferme un onglet, jamais le dernier ; celui qu'on montrait laisse la place au suivant, sinon au précédent.
    pub fn close_tab(&mut self, i: usize) {
        if i == self.active {
            self.select_tab(if i + 1 < self.tabs.len() { i + 1 } else { i - 1 });
        }
        self.tabs.remove(i);
        self.active -= usize::from(self.active > i);
    }

    pub fn keep_copy(&mut self, content: Presse) {
        self.clipboard = Some(Clipboard { content, origin: Some(self.tab()) });
        self.sends.last = false;
    }

    /// Lit un projet sans toucher à celui qui est ouvert.
    pub fn read(&self, path: &Path, repair: bool) -> (Option<Projet>, Chargement) {
        charger(path, &self.words, repair)
    }

    /// Met un projet lu à la place de celui-ci, et dit ce qu'il faut en savoir. Un échec laisse tout en place.
    pub fn adopt(&mut self, (project, load): (Option<Projet>, Chargement)) -> Result<(), String> {
        let result = load.resultat.as_ref().map(|o| o.envois_changes.clone()).map_err(String::clone);
        self.last_load = Some(load);
        let sends = result?;
        self.capture(); // un réglage pas enregistré s'en va avec son projet, pas avec son plugin
        self.leaves_project();
        self.project = project.expect("an opening that succeeds gives a project");
        self.disques.oublier();
        crate::modifies::regarder(self, "open");
        if self.in_batch {
            self.project.historique.ouvrir(&self.project.doc);
        }
        // Cet onglet tient un autre projet : ce qu'on y avait copié vient d'ailleurs.
        let here = self.tab();
        if let Some(c) = self.clipboard.as_mut().filter(|c| c.origin == Some(here)) {
            c.origin = None;
        }
        self.leaves_chains();
        self.sends.origin.take_if(|o| *o == here);
        crate::cables::eteindre_les_impossibles(self);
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
