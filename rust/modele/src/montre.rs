//! Ce que l'écran et l'API montrent d'un document : le nom des objets, et leur ligne une fois les groupes dépliés.

use crate::courbes::{Cible, Commentaire};
use crate::midi::{Canal, Cotes, Entree, ReglagesEntrees};
use crate::objet::{Genre, Objet};
use crate::{Document, Id};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::Arc;

/// Les mots des noms par défaut, dans la langue de l'interface.
pub struct Mots {
    pub groupe: &'static str,
    pub aux: &'static str,
    pub midi: &'static str,
    pub inconnu: &'static str,
    pub entree_midi: &'static str,
}

impl Mots {
    pub fn de(langue: &str) -> Self {
        let (groupe, inconnu, entree_midi) = match langue {
            "fr" => ("Groupe", "Type inconnu", "Entrée MIDI"),
            "es" => ("Grupo", "Tipo desconocido", "Entrada MIDI"),
            _ => ("Group", "Unknown type", "MIDI input"),
        };
        Self { groupe, aux: "Aux", midi: "MIDI", inconnu, entree_midi }
    }

    /// Le nom d'un objet pris seul. Celui d'un groupe est fait de ceux de son contenu.
    pub fn nom(&self, o: &Objet) -> String {
        if let Some(label) = &o.label {
            return label.clone();
        }
        match &o.kind {
            Genre::Clip(c) => nom_de_fichier(&c.file_path).into(),
            Genre::Groupe(g) => {
                let mut enfants: Vec<&Arc<Objet>> = g.children.iter().collect();
                enfants.sort_by(|a, b| a.lane.cmp(&b.lane).then(a.start_time.total_cmp(&b.start_time)));
                let nom = compose(enfants.iter().map(|o| self.nom(o)));
                if nom.is_empty() { self.groupe.into() } else { nom }
            }
            Genre::Aux(_) => self.aux.into(),
            Genre::Midi(_) => match o.instruments().first() {
                Some(i) if !i.name.trim().is_empty() => tronque(&i.name, LARGEUR),
                _ => self.midi.into(),
            },
            Genre::Inconnu(_) => self.inconnu.into(),
        }
    }

    /// Le nom montré : une zone d'enregistrement porte celui de son entrée.
    /// Celui d'une image faite par une carte demande l'extension qui la lit : lot 10.
    pub fn nom_montre(&self, o: &Objet, entrees: Option<&ReglagesEntrees>) -> String {
        if o.label.is_some() || !o.est_groupe() {
            return self.nom(o);
        }
        if let Some(e) = &o.record_input {
            return nom_d_entree(e, entrees);
        }
        if let Some(e) = &o.record_midi_input {
            return if e.name.is_empty() { self.entree_midi.into() } else { e.name.clone() };
        }
        self.nom(o)
    }
}

/// `1`, `1-2` ou le nom donné à l'entrée ; une paire sans nom prend ceux de ses deux côtés.
fn nom_d_entree(e: &Entree, reglages: Option<&ReglagesEntrees>) -> String {
    let donne = |e: &Entree| reglages?.names.get(&e.cle()).cloned();
    if let Some(nom) = donne(e) {
        return nom;
    }
    if e.count == Cotes::Un {
        return format!("In {}", e.cle());
    }
    let cotes = [0, 1].map(|i| Entree { first: Canal(e.first.0 + i), count: Cotes::Un, reste: Default::default() });
    if cotes.iter().any(|c| donne(c).is_some()) {
        return cotes.each_ref().map(|c| nom_d_entree(c, reglages)).join(" + ");
    }
    format!("In {}", e.cle())
}

/// Le dernier morceau d'un chemin, de ce système ou d'un autre.
pub fn nom_de_fichier(chemin: &str) -> &str {
    let windows = cfg!(windows) || (crate::chemins::est_absolu(chemin) && !chemin.starts_with('/'));
    chemin.trim_end_matches('/').rsplit(|c| c == '/' || (windows && c == '\\')).next().unwrap_or(chemin)
}

// Noms composés (`ComposedName.swift`)

const LARGEUR: usize = 100;
const PLUS: &str = " + ";

fn compose(noms: impl Iterator<Item = String>) -> String {
    let noms: Vec<String> = noms.map(|n| n.trim().to_owned()).filter(|n| !n.is_empty()).collect();
    let montres = noms.len().min(5);
    if montres == 0 {
        return String::new();
    }
    let fin = if noms.len() > montres { format!(" +{}", noms.len() - montres) } else { String::new() };
    let place = LARGEUR - fin.len() - PLUS.len() * (montres - 1);
    let tenus = repartir(&noms[..montres], place);
    tenus.into_iter().filter(|n| !n.is_empty()).collect::<Vec<_>>().join(PLUS) + &fin
}

/// Les noms courts gardent tout, les longs se partagent ce qui reste.
fn repartir(noms: &[String], mut place: usize) -> Vec<String> {
    let tailles: Vec<usize> = noms.iter().map(|n| lettres(n).count()).collect();
    if tailles.iter().sum::<usize>() <= place {
        return noms.to_vec();
    }
    let mut entier = vec![false; noms.len()];
    let mut reste = noms.len();
    while reste > 0 {
        let part = place / reste;
        let courts: Vec<usize> = (0..noms.len()).filter(|i| !entier[*i] && tailles[*i] <= part).collect();
        if courts.is_empty() {
            break;
        }
        for i in courts {
            entier[i] = true;
            place -= tailles[i];
            reste -= 1;
        }
    }
    let (part, mut surplus) = (place / reste.max(1), place % reste.max(1));
    let couper = |(nom, entier): (&String, &bool)| {
        if *entier {
            return nom.clone();
        }
        let un = (surplus > 0) as usize;
        surplus -= un;
        tronque(nom, part + un)
    };
    noms.iter().zip(&entier).map(couper).collect()
}

fn tronque(nom: &str, max: usize) -> String {
    if lettres(nom).count() <= max {
        return nom.into();
    }
    if max < 2 {
        return String::new();
    }
    format!("{}…", &nom[..lettres(nom).nth(max - 1).unwrap_or(nom.len())])
}

/// Où commence chaque lettre, ses accents combinants compris (un nom de fichier de macOS en est plein).
fn lettres(nom: &str) -> impl Iterator<Item = usize> {
    let colle = |c: char| matches!(c, '\u{300}'..='\u{36f}' | '\u{200d}' | '\u{fe00}'..='\u{fe0f}' | '\u{1f3fb}'..='\u{1f3ff}');
    let mut avant = ' ';
    nom.char_indices()
        .filter_map(move |(i, c)| (!colle(c) && std::mem::replace(&mut avant, c) != '\u{200d}' || i == 0).then_some(i))
}

// Lignes

/// Un objet et sa place dans la timeline, groupes dépliés.
pub struct Ligne<'a> {
    pub objet: &'a Objet,
    pub parent: Option<&'a Objet>,
    pub affichee: i64,
    /// Les lignes qu'il ouvre sous lui.
    pub ouvre: i64,
    pub profondeur: usize,
}

/// Les objets visibles, de haut en bas.
pub fn lignes(doc: &Document) -> Vec<Ligne<'_>> {
    fn ajouter<'a>(objets: &'a [Arc<Objet>], parent: Option<&'a Objet>, profondeur: usize, base: i64, out: &mut Vec<Ligne<'a>>) {
        let etage = Etage::de(objets);
        for (objet, ouvre) in objets.iter().zip(&etage.ouvre) {
            let affichee = base + objet.lane + etage.dessus(objet.lane);
            out.push(Ligne { objet, parent, affichee, ouvre: *ouvre, profondeur });
            if montre_ses_enfants(objet) {
                ajouter(objet.enfants(), Some(objet), profondeur + 1, affichee + 1, out);
            }
        }
    }
    let mut out = Vec::with_capacity(doc.items.len());
    ajouter(&doc.items, None, 0, 0, &mut out);
    out.sort_by_key(|l| l.affichee);
    out
}

/// Où mène une ligne affichée : le groupe ouvert le plus profond qui la montre, sans ceux que `sauf` écarte, et la ligne qu'elle est chez lui.
pub fn place_a_la_ligne(lignes: &[Ligne], doc: &Document, affichee: i64, sauf: impl Fn(&Objet) -> bool) -> (Option<Id>, i64) {
    let affichee = affichee.max(0);
    let montre = |l: &&Ligne| (l.affichee + 1..=l.affichee + l.ouvre).contains(&affichee) && montre_ses_enfants(l.objet);
    match lignes.iter().filter(montre).filter(|l| !sauf(l.objet)).max_by_key(|l| l.affichee) {
        Some(l) => (Some(l.objet.id), ligne_de_base_chez(l.objet.enfants(), affichee - l.affichee - 1)),
        None => (None, ligne_de_base(doc, affichee)),
    }
}

/// La ligne de base du premier niveau qui se montre à cette ligne.
pub fn ligne_de_base(doc: &Document, affichee: i64) -> i64 {
    ligne_de_base_chez(&doc.items, affichee)
}

/// La même chose chez ces frères, `affichee` comptée depuis leur première ligne.
pub fn ligne_de_base_chez(freres: &[Arc<Objet>], affichee: i64) -> i64 {
    let etage = Etage::de(freres);
    (0..512).find(|b| b + etage.dessus(*b) >= affichee).unwrap_or(512)
}

/// La ligne affichée d'une ligne de ces frères, depuis leur première.
pub fn ligne_montree_chez(freres: &[Arc<Objet>], ligne: i64) -> i64 {
    ligne + Etage::de(freres).dessus(ligne)
}

/// La dernière ligne que la timeline dessine : une de plus que celles du premier niveau.
pub fn derniere_ligne(doc: &Document) -> i64 {
    let base = doc.items.iter().map(|o| o.lane).max().unwrap_or(0) + 1;
    base + Etage::de(&doc.items).dessus(base)
}

/// Les lignes où vivent des objets : toutes, sauf les rangées de courbes.
pub fn lignes_d_objets(doc: &Document) -> BTreeSet<i64> {
    let mut out: BTreeSet<i64> = (0..=derniere_ligne(doc)).collect();
    for l in lignes(doc).iter().filter(|l| l.objet.automation_open) {
        (l.affichee + 1..=l.affichee + l.ouvre).for_each(|r| _ = out.remove(&r));
    }
    out
}

/// Des frères dans un même cadre : ce que chacun ouvre, et ce que cela pousse vers le bas.
struct Etage {
    ouvre: Vec<i64>,
    par_ligne: BTreeMap<i64, i64>,
}

impl Etage {
    fn de(objets: &[Arc<Objet>]) -> Self {
        let ouvre: Vec<i64> = objets.iter().map(|o| ouvre(o)).collect();
        let mut par_ligne = BTreeMap::new();
        for (o, n) in objets.iter().zip(&ouvre).filter(|(_, n)| **n > 0) {
            *par_ligne.entry(o.lane).or_default() += n;
        }
        Self { ouvre, par_ligne }
    }

    fn dessus(&self, ligne: i64) -> i64 {
        self.par_ligne.range(..ligne).map(|(_, n)| n).sum()
    }
}

pub fn est_deplie(o: &Objet) -> bool {
    matches!(&o.kind, Genre::Groupe(g) if g.is_expanded)
}

/// Ses enfants ont leurs lignes sous la sienne.
pub fn montre_ses_enfants(o: &Objet) -> bool {
    est_deplie(o) && !o.automation_open
}

fn ouvre(o: &Objet) -> i64 {
    if o.automation_open {
        // Une bande vierge propose le volume ; la carte d'un groupe a sa rangée, sous ses courbes.
        let vierge = o.automation.is_empty() && o.automation_touch.is_empty();
        let tempo = o.est_groupe() && o.own_tempo.is_some();
        return (courbes_montrees(o).len() + usize::from(vierge) + usize::from(tempo)).max(1) as i64;
    }
    match &o.kind {
        Genre::Groupe(g) if g.is_expanded => {
            let etage = Etage::de(&g.children);
            let bas = g.children.iter().zip(&etage.ouvre).map(|(e, n)| e.lane + etage.dessus(e.lane) + 1 + n);
            bas.max().unwrap_or(0).max(1) + 1
        }
        Genre::Midi(_) if o.piano_roll_open => 2,
        _ => 0,
    }
}

/// Les rangées d'automation d'un objet ouvert : les courbes qui ont des points, puis celle qu'on vient de toucher.
fn courbes_montrees(o: &Objet) -> Vec<&Cible> {
    let mut out: Vec<&Cible> = vec![];
    for c in o.automation.iter().filter(|c| !c.points.rien()) {
        if !out.contains(&&c.param) {
            out.push(&c.param);
        }
    }
    match o.automation_touch.first() {
        Some(c) if o.resout(c) && !o.a_des_points(c.parametre()) => out.push(c),
        _ => {} // sans courbe ni réglage touché, le volume : une rangée, que `ouvre` compte déjà
    }
    out
}

/// La ligne affichée d'un commentaire, ou rien si son groupe est fermé.
pub fn ligne_du_commentaire(doc: &Document, ouvertes: &HashMap<Id, i64>, parent: Option<&Objet>, c: &Commentaire) -> Option<i64> {
    let (base, freres) = match parent {
        None => (0, &doc.items[..]),
        Some(g) if montre_ses_enfants(g) => (ouvertes.get(&g.id)? + 1, g.enfants()),
        Some(_) => return None,
    };
    Some(base + c.lane + Etage::de(freres).dessus(c.lane))
}

/// Tous les commentaires, avec le groupe qui les porte ; ceux de la timeline d'abord.
pub fn commentaires(doc: &Document) -> Vec<(Option<&Objet>, &Commentaire)> {
    let mut out: Vec<_> = doc.comments.iter().map(|c| (None, c)).collect();
    doc.parcourir(&mut |o| out.extend(o.comments.iter().map(|c| (Some(o), c))));
    out
}

/// Qui joue les notes d'un clip MIDI sans instrument : le premier groupe au-dessus qui en porte un.
pub fn hote_de_l_instrument<'a>(doc: &'a Document, clip: &Objet) -> Option<&'a Objet> {
    fn chercher<'a>(objets: &'a [Arc<Objet>], id: Id, hote: Option<&'a Objet>) -> Option<Option<&'a Objet>> {
        objets.iter().find_map(|o| {
            if o.id == id {
                return Some(hote);
            }
            chercher(o.enfants(), id, if o.instruments().rien() { hote } else { Some(o) })
        })
    }
    (clip.est_midi() && clip.instruments().rien()).then(|| chercher(&doc.items, clip.id, None))??
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn composed_names_share_the_room() {
        let c = |n: &[&str]| compose(n.iter().map(|s| s.to_string()));
        assert_eq!(c(&[]), "");
        assert_eq!(c(&[" a ", "", "b"]), "a + b");
        assert_eq!(c(&["1", "2", "3", "4", "5", "6", "7"]), "1 + 2 + 3 + 4 + 5 +2");
        let long = c(&["court", &"x".repeat(200), &"y".repeat(200)]);
        assert_eq!(lettres(&long).count(), 100);
        assert!(long.starts_with("court + xxx") && long.ends_with("y…"));
        assert_eq!(tronque("e\u{301}te\u{301}s", 3), "e\u{301}t…");
    }

    #[test]
    fn file_names_of_any_system() {
        assert_eq!(nom_de_fichier("/a/b.wav"), "b.wav");
        assert_eq!(nom_de_fichier(r"D:\sons\b.wav"), "b.wav");
    }
}
