//! Le projet ouvert : son document, son fichier, son dossier (docs/portage/lot-1.md, `objekat::projet`).

use crate::language::{Text, say};
use objekat_edition::courbes::{self, Pris, Rangee};
use objekat_edition::divergences::{self, Divergence};
use objekat_edition::zone::Zone;
use objekat_edition::{Boucle, Historique, Selection, Suivie, tempo};
use objekat_modele::document::{FORMAT, Grille, Refus};
use objekat_modele::montre::Mots;
use objekat_modele::{Document, Id, anciens, chemins, doublons};
use objekat_systeme::disques::est_ferme;
use objekat_systeme::{Ancre, Ou, disque_absent, meme_fichier};
use std::collections::{BTreeMap, HashMap};
use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

pub struct Projet {
    pub nom: String,
    /// Le fichier, toujours absolu. Aucun : jamais enregistré.
    pub chemin: Option<PathBuf>,
    pub doc: Document,
    pub modifie: bool,
    /// Son fichier vient d'une version plus récente : on n'écrit jamais dessus (M-PRJ-09).
    pub plus_recent: Option<i64>,
    /// Les sons absents au dernier regard : chemin, et si c'est le disque entier qui manque (M-PRJ-11).
    pub absents: BTreeMap<String, bool>,
    /// Ses fichiers tels qu'il les a lus.
    pub connus: crate::modifies::Connus,
    ancre: Option<Ancre>,
    pub historique: Historique,
    pub selection: Selection,
    pub reperes: Reperes,
}

/// Où l'on est dans le temps : ni enregistré, ni annulé (M-AUD-06).
#[derive(Default)]
pub struct Reperes {
    pub curseur: f64,
    /// La ligne affichée du dernier clic.
    pub ligne: Option<i64>,
    pub zone: Option<Zone>,
    pub boucle: Boucle,
    pub en_boucle: bool,
}

/// Ce qu'a donné la dernière ouverture (`project.load_status`).
pub struct Chargement {
    pub chemin: PathBuf,
    pub duree: Duration,
    pub resultat: Result<Ouverture, String>,
}

/// Ce que l'ouverture a vu, et qu'il faut dire.
pub struct Ouverture {
    pub envois_changes: Vec<String>,
    pub doublons: Vec<doublons::Doublon>,
    /// Combien de ces identifiants ont été refaits.
    pub repares: usize,
    pub divergences: Vec<Divergence>,
}

/// Pourquoi un enregistrement n'a pas eu lieu.
#[derive(Debug, PartialEq)]
pub enum Echec {
    DossierDisparu,
    PlusRecent(i64),
    Ecriture(String),
}

impl Echec {
    /// Pour un script, à la suite de « could not write: <chemin> ».
    pub fn api(&self) -> String {
        match self {
            Self::DossierDisparu => " (the project folder cannot be found)".into(),
            Self::Ecriture(why) => format!(" ({why})"),
            Self::PlusRecent(v) => format!(
                " (the file is of format {v}, newer than this app's {FORMAT}: it is never written over — use project.save_as with \
                 another path)"
            ),
        }
    }

    /// Pour la personne : toujours annoncé, avec sa raison (M-PRJ-19).
    pub fn annonce(&self, langue: &str, nom: &str) -> String {
        match self {
            Self::DossierDisparu => say(langue, Text::FolderMissing, &[nom]),
            Self::PlusRecent(_) => say(langue, Text::NewerNoOverwrite, &[nom]),
            Self::Ecriture(why) => say(langue, Text::SaveFailedWhy, &[nom, why]),
        }
    }
}

impl From<io::Error> for Echec {
    fn from(e: io::Error) -> Self {
        Self::Ecriture(e.to_string())
    }
}

/// Lit un fichier et le remet au format d'aujourd'hui, chemins résolus. Ne change rien au projet ouvert.
pub fn lire(fichier: &Path, mots: &Mots, reparer: bool) -> Result<(Document, Option<i64>, Ouverture), String> {
    let octets = fs::read(fichier).map_err(|e| e.to_string())?;
    let mut doc = Document::lire(&octets).map_err(|r| match r {
        Refus::TropAncien(v) => format!("session format {v} is too old: this version opens formats 25 and later"),
        Refus::PlusRecent(v) => {
            format!("session format {v} comes from a newer version of the app and cannot be read by this one")
        }
        Refus::Illisible(why) => why,
    })?;
    drop(octets);
    let plus_recent = Some(doc.version).filter(|v| *v > FORMAT);
    let doublons = doublons::chercher(&doc, mots);
    let repares = if reparer && !doublons.is_empty() { doublons::reparer(&mut doc, &mut id) } else { 0 };
    let rapport = anciens::convertir(&mut doc, &mut id);
    chemins::resoudre(&mut doc, dossier(fichier), &|p| p.exists());
    let nom = |i: &Id| doc.trouver(*i).map_or(String::new(), |o| mots.nom(o));
    let envois_changes = rapport.envois_changes.iter().map(nom).collect();
    let divergences = divergences::chercher(&doc, &|o| mots.nom(o));
    Ok((doc, plus_recent, Ouverture { envois_changes, doublons, repares, divergences }))
}

impl Projet {
    pub fn vide(langue: &str) -> Self {
        Self {
            nom: say(langue, Text::Untitled, &[]),
            chemin: None,
            doc: Document::vide(id()),
            modifie: false,
            plus_recent: None,
            absents: BTreeMap::new(),
            connus: Default::default(),
            ancre: None,
            historique: Historique::default(),
            selection: Selection::default(),
            reperes: Reperes::default(),
        }
    }

    pub fn ouvrir(fichier: &Path, mots: &Mots, reparer: bool) -> Result<(Self, Ouverture), String> {
        let (doc, plus_recent, vu) = lire(fichier, mots, reparer)?;
        let mut p = Self {
            nom: nom_montre(fichier),
            chemin: Some(fichier.into()),
            doc,
            modifie: vu.repares > 0,
            plus_recent,
            absents: BTreeMap::new(),
            connus: Default::default(),
            ancre: Ancre::nouvelle(dossier(fichier)).ok(),
            historique: Historique::default(),
            selection: Selection::default(),
            reperes: Reperes::default(),
        };
        p.chercher_les_absents();
        Ok((p, vu))
    }

    /// Un geste : un pas d'annulation, aucun s'il ne change rien.
    pub fn faire<E>(&mut self, geste: impl FnOnce(&Document) -> Result<Document, E>) -> Result<(), E> {
        let nouveau = geste(&self.doc)?;
        self.modifie |= self.historique.faire(&mut self.doc, nouveau);
        Ok(())
    }

    /// Une valeur d'un geste qui peut durer ; `suite` : celle d'après, sans nouveau pas.
    pub fn suivre<E>(&mut self, cle: &str, suite: bool, geste: impl FnOnce(&Document) -> Result<Document, E>) -> Result<(), E> {
        if !suite {
            self.historique.finir();
        }
        self.modifie |= self.historique.suivre(cle, &mut self.doc, geste)?;
        Ok(())
    }

    /// Un geste sur la carte de tempo : en mesures, la boucle et la zone suivent (M-AUD-05).
    pub fn changer_le_tempo<E>(&mut self, geste: impl FnOnce(&mut Self) -> Result<(), E>) -> Result<(), E> {
        let avant = tempo::cadre_du_projet(&self.doc);
        geste(self)?;
        let apres = tempo::cadre_du_projet(&self.doc);
        if self.doc.grid_mode != Grille::Bpm || avant.meme_tempo(&apres) {
            return Ok(());
        }
        let place = |t: f64| apres.seconde(avant.noire(t));
        let boucle = self.reperes.boucle.map(|(a, b)| (place(a), place(b)));
        let suivie = self.reperes.en_boucle;
        let avant = std::mem::replace(&mut self.reperes.boucle, boucle);
        self.historique.retenir_la_boucle((avant, suivie), (boucle, suivie));
        if let Some(z) = &mut self.reperes.zone {
            (z.debut, z.fin) = (place(z.debut), place(z.fin));
        }
        Ok(())
    }

    /// Un geste qui insère ou retire du temps ; `boucle` : où il laisse celle de lecture.
    pub fn changer_le_temps(&mut self, nouveau: Document, boucle: Boucle) -> bool {
        // Tout ce qu'elle entourait est parti : elle s'éteint, et ⌘Z la rallume.
        let suivie = self.reperes.en_boucle && (boucle.is_some() || self.reperes.boucle.is_none());
        let change = self.avec_la_boucle(|h, doc, b| h.faire_avec_la_boucle(doc, nouveau, b, (boucle, suivie)));
        self.modifie |= change;
        change
    }

    /// Les points d'automation pris, par la zone ou un à un.
    pub fn points_pris(&self) -> Vec<Pris> {
        match &self.reperes.zone {
            Some(z) => courbes::pris_par_la_zone(&self.doc, z),
            None => self.selection.points.iter().filter(|p| p.tient(&self.doc)).cloned().collect(),
        }
    }

    /// La rangée d'automation où le dernier clic a laissé le point d'insertion.
    pub fn rangee_au_curseur(&self) -> Option<Rangee<'_>> {
        let (r, pris) = (&self.reperes, self.selection.objets(&self.doc));
        r.zone.is_none().then_some(())?;
        courbes::au_curseur(&self.doc, r.ligne?, r.curseur, &pris)
    }

    /// Plus rien de sélectionné, ni zone.
    pub fn tout_lacher(&mut self) {
        self.selection.vider();
        self.reperes.zone = None;
    }

    /// Un réglage du projet : il s'enregistre, mais ne s'annule pas (M-EDI-27).
    pub fn regler(&mut self, reglage: impl FnOnce(&mut Document)) {
        self.historique.finir();
        reglage(&mut self.doc);
        self.modifie = true;
    }

    fn avec_la_boucle<T>(&mut self, f: impl FnOnce(&mut Historique, &mut Document, &mut Suivie) -> T) -> T {
        let mut suivie = (self.reperes.boucle, self.reperes.en_boucle);
        let rendu = f(&mut self.historique, &mut self.doc, &mut suivie);
        (self.reperes.boucle, self.reperes.en_boucle) = suivie;
        rendu
    }

    pub fn annuler(&mut self) -> bool {
        let fait = self.avec_la_boucle(Historique::annuler);
        self.selection.points.clear(); // leurs rangs ne nomment plus les mêmes
        self.modifie |= fait;
        fait
    }

    pub fn refaire(&mut self) -> bool {
        let fait = self.avec_la_boucle(Historique::refaire);
        self.selection.points.clear(); // leurs rangs ne nomment plus les mêmes
        self.modifie |= fait;
        fait
    }

    /// La commande en cours n'a pas lieu : le projet redevient `avant`.
    pub fn reprendre(&mut self, avant: Document) {
        self.avec_la_boucle(|h, doc, b| h.reprendre(doc, b, avant));
    }

    /// Le texte du fichier, comme il serait écrit dans `ou` ; jamais enregistré, les chemins restent absolus.
    pub fn texte(&self, ou: Option<&Path>) -> String {
        let Some(ou) = ou else { return self.doc.texte() };
        let mut doc = self.doc.clone();
        chemins::rendre_portable(&mut doc, ou);
        doc.texte()
    }

    pub fn etat(&self) -> String {
        self.texte(self.chemin.as_deref().map(dossier))
    }

    /// Enregistre dans son fichier.
    pub fn enregistrer(&mut self) -> Result<(), Echec> {
        if let Some(v) = self.plus_recent {
            return Err(Echec::PlusRecent(v));
        }
        self.suivre_le_dossier()?;
        let fichier = self.chemin.clone().ok_or(Echec::DossierDisparu)?;
        self.ecrire(&fichier)
    }

    /// Enregistre sous un autre nom : le dossier, `samples/`, `waveforms/`, puis le fichier. Un échec ne change rien au projet.
    pub fn enregistrer_sous(&mut self, fichier: &Path) -> Result<(), Echec> {
        if let (Some(v), Some(origine)) = (self.plus_recent, &self.chemin)
            && (origine == fichier || meme_fichier(origine, fichier))
        {
            return Err(Echec::PlusRecent(v));
        }
        let _ = self.suivre_le_dossier(); // parti ou non, on écrit ailleurs
        let dossier = fichier.parent().ok_or(Echec::from(io::Error::from(io::ErrorKind::IsADirectory)))?;
        fs::create_dir_all(dossier)?;
        self.ecrire(fichier)?;
        self.plus_recent = None;
        self.nom = nom_montre(fichier);
        self.chemin = Some(fichier.into());
        self.ancre = Ancre::nouvelle(dossier).ok();
        Ok(())
    }

    fn ecrire(&mut self, fichier: &Path) -> Result<(), Echec> {
        let la = dossier(fichier);
        for sous in ["waveforms", "samples"] {
            match fs::create_dir(la.join(sous)) {
                Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e.into()),
                _ => {}
            }
        }
        write_atomically(fichier, self.texte(Some(la)).as_bytes())?;
        self.modifie = false;
        Ok(())
    }

    /// Le projet suit son dossier déplacé ou renommé : ses chemins changent, sans le marquer modifié (M-PRJ-01).
    pub fn suivre_le_dossier(&mut self) -> Result<(), Echec> {
        let Some(fichier) = self.chemin.clone() else { return Ok(()) };
        let ici = dossier(&fichier);
        let Some(ancre) = &self.ancre else {
            self.ancre = Ancre::nouvelle(ici).ok();
            return if self.ancre.is_some() { Ok(()) } else { Err(Echec::DossierDisparu) };
        };
        match ancre.ou(ici) {
            Ou::Ici => Ok(()),
            Ou::Deplace(la) => {
                let anciens = ecritures(ici, &ancre.origine);
                chemins::demenager(&mut self.doc, &anciens, &la);
                self.chemin = chemins::demenage(&fichier, &anciens, &la);
                self.chercher_les_absents();
                Ok(())
            }
            // Parti, mais un autre dossier est à sa place : on y écrit, comme l'app Swift (un disque rebranché, une sauvegarde remise).
            Ou::Disparu => {
                self.ancre = Ancre::nouvelle(ici).ok();
                if self.ancre.is_some() { Ok(()) } else { Err(Echec::DossierDisparu) }
            }
        }
    }

    /// Redemande au disque chaque fichier que le projet nomme.
    pub fn chercher_les_absents(&mut self) {
        let mut absents = BTreeMap::new();
        for chemin in self.sons().into_keys() {
            // Un chemin d'un autre système n'est nulle part ici ; le prendre pour un chemin relatif serait pire.
            let p = Path::new(chemin);
            // Sur un disque qu'on vient de lâcher, il est déjà parti.
            let ferme = est_ferme(p);
            if ferme || !(p.is_absolute() && p.exists()) {
                absents.insert(chemin.to_owned(), ferme || (p.is_absolute() && disque_absent(p)));
            }
        }
        self.absents = absents;
    }

    /// Les sons nommés, et combien d'objets nomment chacun.
    pub fn sons(&self) -> HashMap<&str, usize> {
        let mut sons = HashMap::new();
        self.doc.parcourir(&mut |o| {
            if let Some(c) = o.clip().filter(|c| !c.file_path.is_empty()) {
                *sons.entry(c.file_path.as_str()).or_default() += 1;
            }
        });
        sons
    }
}

/// Les écritures d'un même dossier : celle du projet, celle du système, et sur Mac avec ou sans `/private`.
fn ecritures(ici: &Path, origine: &Path) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = vec![];
    for p in [ici.to_owned(), chemins::nettoyer(ici), origine.to_owned()] {
        let autre = match p.strip_prefix("/private") {
            _ if !cfg!(target_os = "macos") => p.clone(),
            Ok(court) => Path::new("/").join(court),
            Err(_) => Path::new("/private").join(p.strip_prefix("/").unwrap_or(&p)),
        };
        for p in [p, autre] {
            if !out.contains(&p) {
                out.push(p);
            }
        }
    }
    out
}

fn dossier(fichier: &Path) -> &Path {
    fichier.parent().unwrap_or(fichier)
}

/// Où « Enregistrer sous » écrit : dans ce dossier si c'est déjà un projet, sinon dans un dossier neuf du nom choisi.
pub fn fichier_choisi(choisi: &Path) -> PathBuf {
    let (ou, base) = (dossier(choisi), nom_montre(choisi));
    let nom = format!("{base}.objekat");
    if ou.join("waveforms").is_dir() { ou.join(nom) } else { ou.join(base).join(nom) }
}

/// Le nom montré : sans `.objekat` ni l'ancien `.json`, un seul des deux, et rien d'autre (« Mix 1.2 » est un nom).
fn nom_montre(path: &Path) -> String {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let base = [".objekat", ".json"].into_iter().find_map(|end| {
        let at = name.len().checked_sub(end.len()).filter(|at| *at > 0)?;
        name.get(at..).filter(|tail| tail.eq_ignore_ascii_case(end)).map(|_| name[..at].to_owned())
    });
    base.unwrap_or_else(|| name.into_owned())
}

/// Jamais à moitié écrit (M-PRJ-10) : un brouillon à côté, puis l'échange.
pub fn write_atomically(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let mut name = OsString::from(".");
    name.push(path.file_name().ok_or(io::ErrorKind::IsADirectory)?);
    name.push(format!(".{}.tmp", std::process::id()));
    let draft = path.with_file_name(name);
    let written = File::create(&draft).and_then(|mut f| {
        f.write_all(bytes)?;
        f.sync_all()
    });
    written.and_then(|()| fs::rename(&draft, path)).inspect_err(|_| drop(fs::remove_file(&draft)))
}

/// Un identifiant neuf.
pub fn id() -> Id {
    Id::v4(objekat_systeme::random().expect("the system's random generator"))
}

/// Ouvre en mesurant ; le projet en cours n'est touché que si c'est réussi.
pub fn charger(fichier: &Path, mots: &Mots, reparer: bool) -> (Option<Projet>, Chargement) {
    let debut = Instant::now();
    let (projet, resultat) = match Projet::ouvrir(fichier, mots, reparer) {
        Ok((p, vu)) => (Some(p), Ok(vu)),
        Err(why) => (None, Err(why)),
    };
    (projet, Chargement { chemin: fichier.into(), duree: debut.elapsed(), resultat })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn racine() -> PathBuf {
        std::env::temp_dir().join(format!("objekat-{}", id()))
    }

    fn relire(p: &Path) -> Value {
        serde_json::from_slice(&fs::read(p).unwrap()).unwrap()
    }

    #[test]
    fn names_lose_one_extension_at_most() {
        let name = |p: &str| nom_montre(Path::new(p));
        assert_eq!(name("/a/Mix 1.2"), "Mix 1.2");
        assert_eq!(name("/a/Mix.OBJEKAT"), "Mix");
        assert_eq!(name("/a/p.objekat.json"), "p.objekat");
        assert_eq!(name("/a/.json"), ".json");
        assert_eq!(name("/a/été"), "été");
    }

    #[test]
    fn saving_makes_the_folder_and_leaves_no_draft() {
        let root = racine();
        let path = root.join("new/One.objekat");
        let mut p = Projet::vide("fr");
        assert_eq!(p.nom, "Sans titre");
        p.enregistrer_sous(&path).unwrap();
        p.enregistrer_sous(&path).unwrap(); // par-dessus lui-même
        p.enregistrer().unwrap();
        let doc = relire(&path);
        assert_eq!((&doc["version"], &doc["stems"][0]["name"], p.nom.as_str()), (&json!(FORMAT), &json!("Main"), "One"));
        let mut names: Vec<_> = fs::read_dir(root.join("new")).unwrap().map(|e| e.unwrap().file_name()).collect();
        names.sort();
        assert_eq!(names, ["One.objekat", "samples", "waveforms"]);

        // Un échec ne change ni le nom, ni le disque.
        assert!(p.enregistrer_sous(&root.join("new/samples")).is_err());
        assert_eq!((p.nom.as_str(), fs::read_dir(root.join("new")).unwrap().count()), ("One", 3));
        fs::remove_dir_all(root).unwrap();
    }

    fn avec_un_son(version: i64, chemin: &str) -> String {
        let clip = json!({"id": "00000064-0000-4000-8000-000000000064", "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0,
            "kind": {"type": "clip", "filePath": chemin}});
        json!({"version": version, "items": [clip]}).to_string()
    }

    #[test]
    fn a_project_follows_its_folder_and_says_when_it_is_gone() {
        let root = racine();
        let (ici, la) = (root.join("ici"), root.join("là"));
        fs::create_dir_all(ici.join("samples/rec")).unwrap();
        fs::write(ici.join("samples/rec/a.wav"), "").unwrap();
        fs::write(ici.join("P.objekat"), avec_un_son(60, "samples/rec/a.wav")).unwrap();
        let (mut p, _) = Projet::ouvrir(&ici.join("P.objekat"), &Mots::de("fr"), false).unwrap();
        assert!(p.absents.is_empty());

        fs::rename(&ici, &la).unwrap();
        p.enregistrer().unwrap();
        assert!(!ici.exists() && p.absents.is_empty());
        assert!(meme_fichier(p.chemin.as_deref().unwrap(), &la.join("P.objekat")));
        assert_eq!(relire(&la.join("P.objekat"))["items"][0]["kind"]["filePath"], "samples/rec/a.wav");
        assert!(Path::new(&p.doc.items[0].clip().unwrap().file_path).exists());

        p.modifie = true;
        fs::remove_dir_all(&root).unwrap();
        assert_eq!(p.enregistrer(), Err(Echec::DossierDisparu));
        assert!(p.modifie && !la.exists());
    }

    #[test]
    fn a_newer_file_is_never_written_over() {
        let root = racine();
        fs::create_dir_all(&root).unwrap();
        let (f, g) = (root.join("a.objekat"), root.join("b.objekat"));
        let texte = avec_un_son(FORMAT + 1, "/nulle/part.wav");
        fs::write(&f, &texte).unwrap();
        let (mut p, _) = Projet::ouvrir(&f, &Mots::de("fr"), false).unwrap();
        assert_eq!(p.absents.len(), 1);
        for r in [
            p.enregistrer(),
            p.enregistrer_sous(&f),
            p.enregistrer_sous(&root.join("../").join(root.file_name().unwrap()).join("a.objekat")),
        ] {
            assert_eq!(r, Err(Echec::PlusRecent(FORMAT + 1)));
        }
        assert_eq!(fs::read_to_string(&f).unwrap(), texte);
        p.enregistrer_sous(&g).unwrap();
        assert_eq!(relire(&g)["version"], FORMAT + 1); // son contenu est resté le sien (L1-3)
        p.enregistrer().unwrap();
        fs::remove_dir_all(root).unwrap();
    }
}
