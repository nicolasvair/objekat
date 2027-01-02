//! Les fichiers d'un projet : en lire un autre, retrouver ceux qui manquent, poser ceux qu'on lâche. Le disque reste à l'appelant.

use crate::arbre::{chaque, decaler_le_contenu};
use crate::bords::{DUREE_MIN, finir_les_fondus};
use crate::lacher::{Insertion, Porte, Vue, faire_la_place};
use crate::{Atelier, Ids, Refus, objets, recouvre};
use objekat_modele::objet::{Canaux, Clip, MotClip};
use objekat_modele::{Document, Genre, Id, Objet, montre};
use std::cmp::Ordering;
use std::sync::Arc;

// Lire un autre fichier

/// Ce qu'on sait d'un fichier son. Sans durée : il ne se lit pas.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Source {
    pub chemin: String,
    pub duree: Option<f64>,
    pub canaux: u32,
    pub taille: Option<i64>,
}

/// Le clip lit `source`. Sa fenêtre ne bouge que si le fichier est trop court pour elle ; faux s'il le lisait déjà.
pub fn relire(o: &mut Objet, source: &Source) -> bool {
    let Genre::Clip(c) = &mut o.kind else { return false };
    if c.file_path == source.chemin {
        return false;
    }
    c.file_path.clone_from(&source.chemin);
    recaler(o, source);
    true
}

/// Le fichier du clip est maintenant tel que `source` le dit.
pub fn recaler(o: &mut Objet, source: &Source) {
    let (image, tour) = (o.est_image(), o.lecture().filter(|l| l.boucle.is_some()));
    let Genre::Clip(c) = &mut o.kind else { return };
    o.file_size = source.taille;
    if image {
        return;
    }
    if o.channel_mode != Canaux::Stereo && source.canaux != 2 {
        o.channel_mode = Canaux::Stereo;
        o.reste.oublier("channelMode");
    }
    let Some(fichier) = source.duree.filter(|d| *d > 0.0) else { return };
    let avant = std::mem::replace(&mut c.file_duration, fichier);
    // Une boucle dont le fichier tient encore un peu du motif garde sa fenêtre.
    let tourne = tour.is_some_and(|mut l| {
        l.fichier = fichier;
        l.tour().is_some()
    });
    if tourne || (fichier - avant).abs() < 0.001 {
        return;
    }
    let vitesse = c.speed_ratio.max(1e-6);
    let lu = o.duration.max(0.0) * vitesse;
    if lu <= fichier {
        c.source_offset = c.source_offset.max(0.0).min(fichier - lu);
        return;
    }
    c.source_offset = 0.0;
    let duree = (fichier / vitesse).max(DUREE_MIN);
    if duree < o.duration {
        // Le fondu de sortie reste où il commençait : c'est de la matière qui part, pas un bord qu'on tire.
        o.fade_out = (duree - (o.duration - o.fade_out)).max(0.0);
        finir_les_fondus(o, duree);
        o.duration = duree;
    }
}

/// Ceux qui lisent `de` lisent `source`. Rend aussi combien.
pub fn remplacer(doc: &Document, de: &str, source: &Source) -> (Document, usize) {
    let mut ids = vec![];
    doc.parcourir(&mut |o| ids.extend(o.clip().filter(|c| c.file_path == de).map(|_| o.id)));
    let mut combien = 0;
    (chaque(doc, &ids, |o| combien += usize::from(relire(o, source))), combien)
}

// Retrouver

/// Ce qu'un chemin réparé apprend : ce qui commençait par `de` est sous `vers`.
#[derive(Clone, Debug, PartialEq)]
pub struct Substitution {
    pub de: String,
    pub vers: String,
}

/// Windows écrit `C:\a\b`, les autres `/a/b` ; un projet peut venir de l'un et s'ouvrir sur l'autre.
fn a_la_windows(chemin: &str) -> bool {
    chemin.starts_with("\\\\") || (chemin.as_bytes().get(1) == Some(&b':') && !chemin.starts_with('/'))
}

fn morceaux(chemin: &str) -> Vec<&str> {
    let coupe = |c: char| c == '/' || (c == '\\' && a_la_windows(chemin));
    chemin.split(coupe).filter(|m| !m.is_empty()).collect()
}

/// Ce qui précède le premier morceau.
fn racine(chemin: &str) -> &'static str {
    match chemin {
        c if c.starts_with("\\\\") => "\\\\",
        c if c.starts_with('/') => "/",
        _ => "",
    }
}

fn joindre(modele: &str, morceaux: &[&str]) -> String {
    format!("{}{}", racine(modele), morceaux.join(if a_la_windows(modele) { "\\" } else { "/" }))
}

/// Le nom, au bout du chemin.
pub fn nom(chemin: &str) -> &str {
    morceaux(chemin).last().copied().unwrap_or("")
}

impl Substitution {
    /// La plus longue fin commune s'enlève : ce qui reste de chaque côté a changé. Rien si rien ne vaut pour d'autres fichiers.
    pub fn apprise(de: &str, vers: &str) -> Option<Self> {
        let (a, b) = (morceaux(de), morceaux(vers));
        let commun = a.iter().rev().zip(b.iter().rev()).take_while(|(x, y)| x == y).count();
        if de == vers || commun == 0 || commun == a.len() || commun == b.len() {
            return None;
        }
        Some(Self { de: joindre(de, &a[..a.len() - commun]), vers: joindre(vers, &b[..b.len() - commun]) })
    }

    /// Ce chemin, s'il commence par `de`, morceau par morceau : `Sons2` n'est pas dans `Sons`.
    pub fn appliquer(&self, chemin: &str) -> Option<String> {
        let (p, de) = (morceaux(chemin), morceaux(&self.de));
        if de.is_empty() || self.vers.is_empty() || racine(chemin) != racine(&self.de) || !p.starts_with(&de) {
            return None;
        }
        Some(joindre(&self.vers, &[&morceaux(&self.vers)[..], &p[de.len()..]].concat()))
    }
}

/// Parmi des homonymes, le plus sûr : même taille, puis taille inconnue, puis une autre taille ; à égalité, l'ordre des chemins.
pub fn le_plus_sur(trouves: &[(String, Option<i64>)], taille: Option<i64>) -> Option<&str> {
    let doute = |t: Option<i64>| taille.zip(t).map_or(1, |(voulue, t)| if voulue == t { 0 } else { 2 });
    trouves.iter().min_by(|a, b| doute(a.1).cmp(&doute(b.1)).then_with(|| a.0.cmp(&b.0))).map(|(c, _)| c.as_str())
}

/// La taille notée quand ce fichier a été posé.
pub fn taille_notee(doc: &Document, chemin: &str) -> Option<i64> {
    let mut taille = None;
    doc.parcourir(&mut |o| {
        if taille.is_none() && o.clip().is_some_and(|c| c.file_path == chemin) {
            taille = o.file_size;
        }
    });
    taille
}

// Un dossier

/// Niveaux lus sous le dossier, et sons qu'il peut donner.
pub const NIVEAUX: usize = 8;
pub const SONS: usize = 2000;
/// Un dossier trop profond est sondé, pas lu en entier.
const SONDE: usize = 4000;
/// Un fichier qui ne dit pas sa longueur se pose quand même, et s'étire.
const SANS_DUREE: f64 = 5.0;

/// Ce qu'un dossier contient, caché et paquets écartés par l'appelant.
pub struct Trouve {
    pub nom: String,
    pub chemin: String,
    pub dossier: bool,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Dossier {
    pub nom: String,
    pub sons: Vec<Source>,
    pub dossiers: Vec<Dossier>,
}

#[derive(Debug, PartialEq)]
pub enum Faute {
    Illisible,
    SansSon,
    /// Combien on en avait compté en s'arrêtant.
    TropDeSons(usize),
}

impl Dossier {
    /// Lit l'arbre ; les durées restent à remplir. Rend aussi combien de dossiers trop profonds avaient du son.
    pub fn lire(
        nom: &str,
        chemin: &str,
        lister: &dyn Fn(&str) -> Option<Vec<Trouve>>,
        son: &dyn Fn(&str) -> bool,
    ) -> Result<(Self, usize), Faute> {
        let mut l = Lecture { lister, son, compte: 0, omis: 0 };
        let d = l.dossier(nom, chemin, 0)?.ok_or(Faute::Illisible)?;
        if d.vide() { Err(Faute::SansSon) } else { Ok((d, l.omis)) }
    }

    fn vide(&self) -> bool {
        self.sons.is_empty() && self.dossiers.is_empty()
    }

    pub fn nombre(&self) -> usize {
        self.sons.len() + self.dossiers.iter().map(Self::nombre).sum::<usize>()
    }

    /// Tous les sons, ceux des sous-dossiers compris.
    pub fn sons_mut(&mut self) -> Vec<&mut Source> {
        self.sons.iter_mut().chain(self.dossiers.iter_mut().flat_map(Self::sons_mut)).collect()
    }
}

struct Lecture<'a> {
    lister: &'a dyn Fn(&str) -> Option<Vec<Trouve>>,
    son: &'a dyn Fn(&str) -> bool,
    compte: usize,
    omis: usize,
}

impl Lecture<'_> {
    fn dossier(&mut self, nom: &str, chemin: &str, niveau: usize) -> Result<Option<Dossier>, Faute> {
        let Some(mut dedans) = (self.lister)(chemin) else { return Ok(None) };
        dedans.sort_by(|a, b| ordre(&a.nom, &b.nom).then_with(|| a.chemin.cmp(&b.chemin)));
        let (dossiers, fichiers): (Vec<_>, Vec<_>) = dedans.into_iter().partition(|t| t.dossier);
        let mut d = Dossier { nom: nom.into(), ..Dossier::default() };
        for f in fichiers.into_iter().filter(|f| (self.son)(&f.nom)) {
            self.compte += 1;
            if self.compte > SONS {
                return Err(Faute::TropDeSons(self.compte));
            }
            d.sons.push(Source { chemin: f.chemin, ..Source::default() });
        }
        for s in dossiers {
            if niveau >= NIVEAUX {
                self.omis += usize::from(self.a_du_son(&s.chemin, &mut SONDE.clone()));
            } else if let Some(s) = self.dossier(&s.nom, &s.chemin, niveau + 1)?.filter(|s| !s.vide()) {
                d.dossiers.push(s);
            }
        }
        Ok(Some(d))
    }

    fn a_du_son(&self, chemin: &str, reste: &mut usize) -> bool {
        if *reste == 0 {
            return false;
        }
        *reste -= 1;
        let dedans = (self.lister)(chemin).unwrap_or_default();
        dedans.iter().any(|t| if t.dossier { self.a_du_son(&t.chemin, reste) } else { (self.son)(&t.nom) })
    }
}

/// L'ordre des noms dans le Finder : ni la casse ni les accents, et les nombres comptés : « prise 2 » avant « prise 10 ».
pub fn ordre(a: &str, b: &str) -> Ordering {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().flat_map(plier).collect(), b.chars().flat_map(plier).collect());
    let (mut i, mut j) = (0, 0);
    while i < a.len() && j < b.len() {
        if a[i].is_ascii_digit() && b[j].is_ascii_digit() {
            let nombre = |t: &[char]| t.iter().take_while(|c| c.is_ascii_digit()).count();
            let (n, m) = (nombre(&a[i..]), nombre(&b[j..]));
            let sans_zeros = |t: &[char]| t.iter().copied().skip_while(|c| *c == '0').collect::<Vec<_>>();
            let (x, y) = (sans_zeros(&a[i..i + n]), sans_zeros(&b[j..j + m]));
            let o = x.len().cmp(&y.len()).then_with(|| x.cmp(&y));
            if o.is_ne() {
                return o;
            }
            (i, j) = (i + n, j + m);
            continue;
        }
        // La ponctuation avant les chiffres, les chiffres avant les lettres.
        let rang = |c: char| (if c.is_alphabetic() { 2 } else { u8::from(c.is_numeric()) }, c);
        let o = rang(a[i]).cmp(&rang(b[j]));
        if o.is_ne() {
            return o;
        }
        (i, j) = (i + 1, j + 1);
    }
    (a.len() - i).cmp(&(b.len() - j))
}

fn plier(c: char) -> impl Iterator<Item = char> {
    let sans_accent = match c {
        'à'..='å' | 'À'..='Å' => "a",
        'æ' | 'Æ' => "ae",
        'ç' | 'Ç' => "c",
        'è'..='ë' | 'È'..='Ë' => "e",
        'ì'..='ï' | 'Ì'..='Ï' => "i",
        'ñ' | 'Ñ' => "n",
        'ò'..='ö' | 'Ò'..='Ö' => "o",
        'œ' | 'Œ' => "oe",
        'ù'..='ü' | 'Ù'..='Ü' => "u",
        'ý' | 'ÿ' | 'Ý' | 'Ÿ' => "y",
        _ => "",
    };
    // Les Mac écrivent souvent l'accent à part.
    let seul = sans_accent.is_empty() && !('\u{300}'..='\u{36f}').contains(&c);
    sans_accent.chars().chain(seul.then(|| c.to_lowercase()).into_iter().flatten())
}

// Poser

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    /// Au même instant, une ligne chacun.
    Empile,
    /// Sur une ligne, bout à bout.
    ALaSuite,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Entree {
    Son(Source),
    Dossier(Dossier),
}

fn duree(s: &Source) -> f64 {
    s.duree.unwrap_or(SANS_DUREE)
}

/// Un clip qui lit tout ce fichier.
pub fn clip(s: &Source, id: Id, debut: f64) -> Objet {
    let c = Clip {
        mot: MotClip::Clip,
        file_path: s.chemin.clone(),
        source_offset: 0.0,
        file_duration: duree(s),
        speed_ratio: 1.0,
        is_reversed: false,
        reste: Default::default(),
    };
    Objet { file_size: s.taille, ..Objet::nouveau(id, debut, duree(s), Genre::Clip(c)) }
}

/// Un groupe fermé qui porte le nom du dossier. Ses bornes sont celles de ce qu'il contient.
fn groupe(d: &Dossier, mode: Mode, ids: &mut dyn FnMut() -> Id) -> Objet {
    let id = ids();
    let mut enfants = vec![];
    for s in &d.sons {
        enfants.push(clip(s, ids(), 0.0));
    }
    for s in &d.dossiers {
        enfants.push(groupe(s, mode, ids));
    }
    let mut fin = 0.0f64;
    for (o, ligne) in enfants.iter_mut().zip(0..) {
        match mode {
            Mode::Empile => {
                o.lane = ligne;
                fin = fin.max(o.duration);
            }
            Mode::ALaSuite => {
                porter(o, fin);
                fin += o.duration;
            }
        }
    }
    let label = Some(d.nom.clone()).filter(|n| !n.is_empty());
    Objet { label, ..Objet::groupe(id, 0.0, fin, enfants.into_iter().map(Arc::new).collect()) }
}

fn porter(o: &mut Objet, delta: f64) {
    o.start_time += delta;
    decaler_le_contenu(o, delta);
}

/// Pose ces fichiers et ces dossiers d'un seul geste, à partir de la ligne affichée `ligne`, ou entre deux lignes, avant la ligne affichée
/// `avant` : ce qui est dessous descend. Sans personne à pousser, la pose ordinaire. Refusé, rien ne change.
pub fn poser(
    a: &mut Atelier,
    entrees: &[Entree],
    (ligne, debut): (i64, f64),
    mode: Mode,
    avant: Option<i64>,
) -> Result<(Vec<Id>, Option<Insertion>), Refus> {
    let doc = a.doc.clone();
    let ids: Ids = a.ids;
    let (mut t, mut objets) = (debut, vec![]);
    for (e, k) in entrees.iter().zip(0..) {
        let mut o = match e {
            Entree::Son(s) => clip(s, ids(), 0.0),
            Entree::Dossier(d) => groupe(d, mode, ids),
        };
        porter(&mut o, t);
        if mode == Mode::Empile {
            o.lane = k;
        } else {
            t += o.duration;
        }
        objets.push(o);
    }
    let nombre = if mode == Mode::Empile { objets.len() as i64 } else { objets.len().min(1) as i64 };
    let vue = Vue { doc: &doc, lignes: montre::lignes(&doc), source: None };
    let insertion = avant.and_then(|l| vue.inserer(l, &Porte { copier: true, ..Porte::default() }, &Default::default(), nombre));
    let (dans, base) = match &insertion {
        Some(i) => (i.dans, i.ligne),
        None => montre::place_a_la_ligne(&vue.lignes, &doc, ligne.max(0), |_| false),
    };
    objets.iter_mut().for_each(|o| o.lane += base);
    if let Some(g) = dans {
        objets::accepte(&doc, g, objets.iter())?;
    } else if insertion.is_none() {
        let prise = |l: i64| doc.items.iter().any(|b| b.est_bus_infini() && b.lane == l);
        if objets.iter().any(|o| prise(o.lane)) {
            return Err(Refus::LigneInfinie);
        }
    }
    faire_la_place(a, None, insertion.as_ref());
    let mut poses = vec![];
    for o in objets {
        poses.push(o.id);
        objets::ranger(&mut a.doc, dans, o);
        recouvre::regler(a, *poses.last().expect("posé à l'instant"));
    }
    Ok((poses, insertion))
}
