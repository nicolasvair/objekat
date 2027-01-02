//! Le graphe d'un projet : des nœuds (objets, groupes, aux, stems) et des envois, dans l'ordre du document.

use crate::effets::{self, Effet, Sorte};
use crate::empreinte;
use crate::instance::Ouverte;
use crate::lieu::Lieu;
use crate::metre::Metre;
use crate::notes::{Accords, Partition};
use crate::sons::{Son, Sons};
use moteur::api::{OPFold, OPKnot, OPNode, OPPoint};
use objekat_modele::Id;
use objekat_modele::courbes::{Forme, FormeFondu, Parametre, Point};
use objekat_modele::document::{Document, Stem};
use objekat_modele::objet::{Canaux, Clip, Depart, Envoi, Genre, Objet, Plugin};
use objekat_modele::tempo::Cadre;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

pub(crate) const CLIP: i32 = 0;
pub(crate) const GROUPE: i32 = 1;
pub(crate) const AUX: i32 = 2;
pub(crate) const STEM: i32 = 3;
pub(crate) const MAIN: i32 = 4;
pub(crate) const NOTES: i32 = 7;
pub(crate) const ENVOI: i32 = 9;

/// D'où part un envoi.
const A_L_ENTREE: i32 = 0;
const AVANT_FADER: i32 = 1;
const APRES_FADER: i32 = 2;
pub(crate) const AU_REPERE: i32 = 3;

/// Un bus sans début ni fin.
const TOUJOURS: (f64, f64) = (-1e5, 2e5);
/// Celle d'un bus tant qu'on n'en a pas choisi une autre (M-AUD-11).
pub const LATENCE: usize = 512;
/// En dessous, un envoi se tait.
const SILENCE: f32 = -60.0;

/// Ce qui reconnaît un nœud d'un projet modifié à l'autre.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Nom {
    Objet(Id),
    /// Ce que joue un clip MIDI.
    Notes(Id),
    Stem(Id),
    /// Un envoi, de qui vers quel aux.
    Envoi(Id, Id),
    /// Le même, à travers un groupe.
    Passage(Id, Id, Id),
    Niveau(Id, Id),
}

/// Les points d'une courbe, en secondes du projet, et le réglage qu'ils pilotent.
#[derive(Clone)]
pub struct Courbe {
    pub reglage: i32,
    pub points: Arc<[OPPoint]>,
}

impl PartialEq for Courbe {
    fn eq(&self, autre: &Self) -> bool {
        let un = |p: &OPPoint| (p.t, p.v, p.c);
        self.reglage == autre.reglage && self.points.iter().map(un).eq(autre.points.iter().map(un))
    }
}

/// Un nœud. Les adresses de `op` sont nulles : [`crate::graphe`] les pose, sur ce qui est rangé à côté.
pub struct Noeud {
    pub nom: Nom,
    pub op: OPNode,
    pub courbes: Vec<Courbe>,
    pub vitesse: Arc<[OPKnot]>,
    /// Les groupes bornés qui le contiennent, du plus grand au plus petit.
    pub replis: Arc<[OPFold]>,
    pub effets: Vec<Effet>,
    /// D'un clip MIDI.
    pub partition: Option<Partition>,
    /// Sa crête, pour un bus : posé par qui fait jouer le plan.
    pub metre: Option<Arc<Metre>>,
}

pub struct EnvoiPose {
    pub de: usize,
    pub vers: usize,
    pub prise: i32,
    pub niveau: f32,
    pub courbe: Option<Courbe>,
    pub repere: i32,
    /// Ni fenêtre ni niveau : le nœud suivant les porte.
    pub nu: bool,
    /// Zéro, ou la clé qu'il porte à un effet de l'hôte ([`Effet::cle`]).
    pub cle: i32,
    /// Voir [`crate::empreinte`].
    pub empreinte: u64,
}

/// Un bus qui sort sur la carte, et par quelle paire (aucune : il se tait).
pub struct Racine {
    pub noeud: usize,
    pub paire: Option<usize>,
    /// Celle qu'il a choisie, en échantillons ; elle ne sert qu'à « Latence complexe ».
    pub latence: usize,
}

#[derive(Default)]
pub struct Plan {
    pub noeuds: Vec<Noeud>,
    pub racines: Vec<Racine>,
    pub envois: Vec<EnvoiPose>,
    pub sons: Vec<Arc<Son>>,
    /// Les plugins qui laissent passer le son : absents, ou pas encore ouverts.
    pub laisses: Vec<Id>,
    pub illisibles: Vec<String>,
}

/// Ce qui donne l'instance d'un plugin, instrument ou non. Rien : le son passe sans lui.
pub type Instances = Box<dyn Fn(&Plugin, bool) -> Option<Ouverte> + Send>;

/// Ce que le document ne dit pas lui-même.
#[derive(Default)]
pub struct Contexte {
    /// Les envois que les règles refusent (`edition::routes`) : gardés dans le document, sans son.
    pub refuses: HashSet<(Id, Id)>,
    /// Les plugins dont la clé est refusée.
    pub cles_refusees: HashSet<Id>,
    /// Sous un solo, ceux qui ne donnent plus leur clé : un groupe muet les contient.
    pub cles_coupees: HashSet<Id>,
    /// Un solo agit : les mutes et les envois sont déjà décidés, objet par objet.
    pub sous_solo: bool,
    /// Entendus par leurs seuls envois.
    pub sans_direct: HashSet<Id>,
    /// Les paires de la carte. Aucune : un export, qui garde dans le Main un stem qui n'y va pas.
    pub paires: Option<usize>,
    /// « Latence complexe » est allumée.
    pub complexe: bool,
    pub instances: Option<Instances>,
}

struct Attente {
    envoi: EnvoiPose,
    vers: Id,
    suit: bool,
    /// Son propre nœud : ses effets et la fenêtre de l'émetteur.
    noeud: Option<Noeud>,
}

pub(crate) struct Construction<'a> {
    plan: Plan,
    sons: &'a Sons,
    contexte: &'a Contexte,
    bacs: HashMap<Id, bool>,
    rang_des_sons: HashMap<&'a str, Option<usize>>,
    reperes: HashMap<Id, i32>,
    /// Un id de plugin = une instance : en double (projet abîmé), seul le premier hôte l'a, et les objets passent avant les stems.
    joues: HashSet<Id>,
    sur_des_objets: HashSet<Id>,
    objets: HashMap<Id, usize>,
    stems: HashMap<Id, usize>,
    /// La source de chaque clé, par son numéro moins un.
    cles: Vec<Id>,
    attente: Vec<Attente>,
    /// L'objet en cours, et d'où comptent ses courbes.
    pub(crate) objet: Option<&'a Objet>,
    origine: f64,
    pub(crate) lieu: Lieu,
    accords: Option<Accords>,
    /// Les clips dont l'instrument sonne encore après la fin.
    queues: Vec<usize>,
    pub(crate) laisses: Vec<Id>,
}

/// Rien du tout, à vitesse normale.
pub(crate) fn op_vide(kind: i32, parent: i32) -> OPNode {
    // Des nombres et des adresses : zéro est une valeur pour chacun.
    OPNode { kind, parent, speed: 1.0, ..unsafe { std::mem::zeroed() } }
}

fn fenetre(kind: i32, parent: i32, (debut, duree): (f64, f64)) -> OPNode {
    OPNode { start: debut, duration: duree, ..op_vide(kind, parent) }
}

fn forme(f: &FormeFondu) -> (i32, f32) {
    let k = match f.0.shape {
        Forme::Lineaire => 0,
        Forme::Convexe => 1,
        Forme::Concave => 2,
        Forme::S => 3,
        Forme::SInverse => 4,
    };
    (k, f.0.amount as f32)
}

/// La courbe de `cible` sur l'objet en cours : bornée à la plage du modèle, portée à celle du moteur, en temps du projet.
pub(crate) fn courbe(
    c: &Construction,
    cible: impl Fn(Parametre) -> bool,
    (bas, haut): (f32, f32),
    (de, a): (f32, f32),
    reglage: i32,
) -> Option<Courbe> {
    let points = &c.objet?.automation.iter().find(|q| cible(q.param.parametre()))?.points;
    let (origine, meme) = (c.origine, (bas, haut) == (de, a));
    let porter = |v: f32| if meme { v } else { de + (v - bas) / (haut - bas) * (a - de) };
    let un = |p: &Point| OPPoint { t: p.t + origine, v: porter(p.v.clamp(bas, haut)), c: p.c.clamp(-1.0, 1.0) };
    let mut v: Vec<OPPoint> = points.iter().map(un).collect();
    v.sort_by(|a, b| a.t.total_cmp(&b.t));
    (!v.is_empty()).then(|| Courbe { reglage, points: v.into() })
}

/// La valeur d'une courbe à l'instant `t` de son objet.
pub fn valeur_d_une_courbe(points: &[Point], t: f64) -> f32 {
    let mut v: Vec<OPPoint> = points.iter().map(|p| OPPoint { t: p.t, v: p.v, c: p.c.clamp(-1.0, 1.0) }).collect();
    v.sort_by(|a, b| a.t.total_cmp(&b.t));
    unsafe { moteur::api::op_curve_value(v.as_ptr(), v.len() as i32, t) }
}

/// Le volume et le pan de l'objet en cours.
fn courbes_du_fader(c: &Construction) -> Vec<Courbe> {
    let volume = courbe(c, |p| p == Parametre::Volume, (-96.0, 40.0), (-96.0, 40.0), 0);
    let pan = courbe(c, |p| p == Parametre::Pan, (-1.0, 1.0), (-1.0, 1.0), 1);
    volume.into_iter().chain(pan).collect()
}

impl Noeud {
    fn nouveau(nom: Nom, op: OPNode) -> Self {
        Self {
            nom,
            op,
            courbes: vec![],
            vitesse: Arc::new([]),
            replis: Arc::new([]),
            effets: vec![],
            partition: None,
            metre: None,
        }
    }

    /// Un maillon d'un envoi : la fenêtre et les fondus de ce nœud, objet ou groupe ; son volume et son pan si l'envoi les suit.
    fn maillon(&self, nom: Nom, suit: bool) -> Self {
        let o = &self.op;
        let mut op = fenetre(ENVOI, -1, (o.start, o.duration));
        (op.fade_in, op.fade_out, op.curve_in, op.curve_out) = (o.fade_in, o.fade_out, o.curve_in, o.curve_out);
        (op.bend_in, op.bend_out, op.source) = (o.bend_in, o.bend_out, 1);
        if suit {
            (op.gain_db, op.pan) = (o.gain_db, o.pan);
        }
        let courbes = if suit { self.courbes.clone() } else { vec![] };
        Self { courbes, replis: self.replis.clone(), ..Self::nouveau(nom, op) }
    }

    /// Fait de ce maillon celui qui porte le niveau de l'envoi.
    fn niveau(mut self, db: f32, courbe: Option<Courbe>) -> Self {
        (self.op.source, self.op.gain_db, self.op.pan) = (0, db, 0.0);
        self.courbes = courbe.into_iter().collect();
        self
    }

    /// Les groupes bornés qui contiennent ce qu'il contient.
    fn replis_dedans(&self) -> Arc<[OPFold]> {
        if !self.est_borne() {
            return self.replis.clone();
        }
        let o = &self.op;
        let bords = OPFold { start: o.start, end: o.start + o.duration, loop_in: o.loop_in, loop_out: o.loop_out };
        self.replis.iter().copied().chain([bords]).collect()
    }

    fn est_borne(&self) -> bool {
        self.op.kind == GROUPE && self.op.duration < 1e5
    }
}

/// Les plugins qui se jouent, racks et bacs ouverts.
fn plugins_de(chaine: &[Plugin], vers: &mut HashSet<Id>) {
    Plugin::parcourir(chaine, &mut |p| {
        if p.rack.is_none() && p.fx_block.is_none() {
            vers.insert(p.id);
        }
    });
}

/// Un groupe range le sien sous une autre clé que les clips : les deux comptent.
fn instruments(o: &Objet) -> &[Plugin] {
    if o.instruments_clip.rien() { &o.instruments_groupe } else { &o.instruments_clip }
}

/// Enregistré deux fois au même endroit sous le même identifiant (vu dans un vrai projet), un objet n'est joué qu'une fois.
fn sans_doubles(liste: &[Arc<Objet>]) -> impl Iterator<Item = &Arc<Objet>> {
    let mut vus = HashSet::new();
    liste.iter().filter(move |o| vus.insert(o.id))
}

impl Plan {
    /// Nul si le projet n'a pas de Main.
    pub fn de(doc: &Document, sons: &Sons, contexte: &Contexte) -> Option<Self> {
        let projet = Arc::new(Cadre::new(doc.carte(), 0.0));
        let mut c = Construction {
            plan: Self::default(),
            sons,
            contexte,
            bacs: doc.fx_links.iter().map(|l| (l.id, l.is_enabled)).collect(),
            rang_des_sons: HashMap::new(),
            reperes: HashMap::new(),
            joues: HashSet::new(),
            sur_des_objets: HashSet::new(),
            objets: HashMap::new(),
            stems: HashMap::new(),
            cles: vec![],
            attente: vec![],
            objet: None,
            origine: 0.0,
            accords: Accords::de(doc, &projet),
            lieu: Lieu { cadre: projet, tours: Arc::new([]) },
            queues: vec![],
            laisses: vec![],
        };
        if doc.stems.iter().any(|s| !s.plugins.rien()) {
            for o in doc.items.iter() {
                o.parcourir(&mut |o| {
                    plugins_de(instruments(o), &mut c.sur_des_objets);
                    plugins_de(&o.plugins, &mut c.sur_des_objets);
                    o.sends.iter().for_each(|e| plugins_de(&e.plugins, &mut c.sur_des_objets));
                });
            }
        }
        let mut stems = HashMap::new();
        let main = c.stem(doc.stems.iter().rfind(|s| s.name == "Main")?, None);
        doc.stems.iter().filter(|s| s.name == "Main").for_each(|s| _ = stems.insert(s.id, main));
        for s in doc.stems.iter().filter(|s| s.name != "Main") {
            let k = c.stem(s, Some(main));
            stems.insert(s.id, k);
        }
        c.sur_des_objets.clear();
        for o in sans_doubles(&doc.items) {
            let stem = o.stem_id.and_then(|s| stems.get(&s)).copied().unwrap_or(main);
            let moi = c.plan.noeuds.len();
            c.objet(o, stem, false);
            // Le muet d'un stem est celui de chacun de ses objets.
            if stem != main && c.plan.noeuds[stem].op.muted == 1 && moi < c.plan.noeuds.len() {
                c.plan.noeuds[moi].op.muted = 1;
            }
        }
        c.stems = stems;
        c.poser_les_envois();
        c.poser_les_cles();
        c.laisser_sonner();
        c.plan.laisses = c.laisses;
        empreinte::poser(&mut c.plan);
        Some(c.plan)
    }
}

impl Plan {
    /// Des plugins de la machine, et pas seulement ceux d'Objekat.
    pub fn a_des_plugins_externes(&self) -> bool {
        fn un(e: &Effet) -> bool {
            match &e.sorte {
                Sorte::Plugin(b) => b.quoi.quoi.interne.is_none(),
                Sorte::Parallele(voies) => voies.iter().flatten().any(un),
                _ => false,
            }
        }
        self.noeuds.iter().flat_map(|n| &n.effets).any(un)
    }
}

impl<'a> Construction<'a> {
    pub(crate) fn repere(&mut self, aux: Id) -> i32 {
        let suivant = self.reperes.len() as i32 + 1;
        *self.reperes.entry(aux).or_insert(suivant)
    }

    /// Le numéro de sa clé, s'il en lit une.
    pub(crate) fn cle(&mut self, p: &Plugin) -> i32 {
        let Some(k) = p.sidechain.as_ref().filter(|_| !self.contexte.cles_refusees.contains(&p.id)) else { return 0 };
        self.cles.push(k.source_id);
        self.cles.len() as i32
    }

    pub(crate) fn bac_allume(&self, lien: Id) -> bool {
        self.bacs.get(&lien).copied().unwrap_or(true)
    }

    pub(crate) fn a_jouer(&mut self, plugin: Id) -> bool {
        !self.sur_des_objets.contains(&plugin) && self.joues.insert(plugin)
    }

    pub(crate) fn ouverte(&self, p: &Plugin, instrument: bool) -> Option<Ouverte> {
        self.contexte.instances.as_ref().and_then(|f| f(p, instrument)).filter(Ouverte::a_sa_place)
    }

    fn ajouter(&mut self, mut n: Noeud) -> usize {
        if let Ok(p) = usize::try_from(n.op.parent)
            && n.op.kind != ENVOI
        {
            n.replis = self.plan.noeuds[p].replis_dedans();
        }
        self.plan.noeuds.push(n);
        self.plan.noeuds.len() - 1
    }

    fn chaine(&mut self, chaine: &[Plugin]) -> Vec<Effet> {
        let mut v = vec![];
        effets::poser(self, &mut v, chaine, false);
        v
    }

    fn stem(&mut self, s: &Stem, main: Option<usize>) -> usize {
        let mut n =
            Noeud::nouveau(Nom::Stem(s.id), op_vide(if main.is_some() { STEM } else { MAIN }, main.map_or(-1, |m| m as i32)));
        let (k, a_part) = (self.plan.noeuds.len(), main.is_some() && !s.route_to_main);
        let sort = self.contexte.paires.is_some() && a_part && s.output_pair.is_some();
        n.op.muted = match self.contexte.paires {
            _ if s.muted => 1,
            Some(_) if a_part && !sort => 2,
            _ => 0,
        };
        if sort {
            n.op.parent = -1;
        }
        if sort || main.is_none() {
            let voulue = usize::try_from(s.output_pair.unwrap_or(0)).ok().filter(|p| *p < self.contexte.paires.unwrap_or(1));
            // La carte n'a pas la paire : le Main sort par la première, un autre stem se tait (S-AUD-09).
            let paire = voulue.or(main.is_none().then_some(0));
            let latence = s.latency.map_or(LATENCE, |l| l.max(0) as usize);
            self.plan.racines.push(Racine { noeud: k, paire, latence });
        }
        n.effets = self.chaine(&s.plugins);
        self.ajouter(n)
    }

    fn son(&mut self, chemin: &'a str) -> Option<usize> {
        if let Some(rang) = self.rang_des_sons.get(chemin) {
            return *rang;
        }
        let son = self.sons.prendre(chemin);
        let rang = son.map(|s| {
            self.plan.sons.push(s);
            self.plan.sons.len() - 1
        });
        if rang.is_none() {
            self.plan.illisibles.push(chemin.into());
        }
        self.rang_des_sons.insert(chemin, rang);
        rang
    }

    /// Faux : rien à jouer, l'objet n'entre pas dans le graphe.
    fn clip(&mut self, o: &Objet, k: &'a Clip, n: &mut Noeud) -> bool {
        let Some(source) = self.son(&k.file_path) else { return false };
        let (op, longueur) = (&mut n.op, self.plan.sons[source].duree());
        (op.kind, op.source, op.offset, op.speed) = (CLIP, source as i32, k.source_offset, k.speed_ratio);
        op.reversed = i32::from(k.is_reversed);
        let vitesse = o.vitesse();
        if !vitesse.noeuds().is_empty() {
            n.vitesse = vitesse.noeuds().iter().map(|&(t, st)| OPKnot { t, st }).collect();
            op.speed = 1.0;
        }
        // Ce qui est lu de la source depuis le bord gauche, courbe de vitesse comprise.
        let (noeuds, fixe) = (&n.vitesse, op.speed);
        let lu = |t: f64| match noeuds.len() {
            0 => t * fixe,
            m => unsafe { moteur::api::op_warp_source(noeuds.as_ptr(), m as i32, t) },
        };
        let entree = op.offset;
        let (a, b) = (o.loop_range_start.unwrap_or(0.0), o.loop_range_end.unwrap_or(op.duration));
        // Bornes de boucle : secondes de l'objet dans le projet, secondes du fichier dans le moteur.
        if !k.is_reversed {
            if o.loop_enabled {
                (op.loop_in, op.loop_out) = ((entree + lu(a)).max(0.0), (entree + lu(b)).min(k.file_duration));
                if op.loop_out > op.loop_in {
                    op.offset = (entree - op.loop_in).max(0.0);
                }
            }
            return true;
        }
        // À rebours, l'entrée se compte depuis la fin du fichier, et c'est le bord DROIT de l'objet qui la fixe.
        let bord = entree + lu(op.duration);
        op.offset = (longueur - bord).max(0.0);
        if o.loop_enabled {
            let (dedans, dehors) = ((bord - lu(b)).max(0.0), (bord - lu(a)).min(longueur));
            if dehors > dedans {
                (op.loop_in, op.loop_out, op.offset) = (longueur - dehors, longueur - dedans, (dehors - bord).max(0.0));
            }
        }
        true
    }

    /// Le lieu de ce qui est dans ce groupe, et de ses propres plugins.
    fn lieu_de(&self, o: &Objet, moi: usize) -> Lieu {
        let g = &self.plan.noeuds[moi];
        match &o.own_tempo {
            None if self.lieu.tours.is_empty() => self.lieu.clone(),
            propre => Lieu { cadre: propre.as_ref().unwrap_or(&self.lieu.cadre).clone(), tours: g.replis_dedans() },
        }
    }

    fn notes(&mut self, o: &Objet, n: &Noeud, parent: usize) {
        let p = Partition::de(o, &self.lieu.cadre, self.accords.as_ref());
        let mut m = Noeud::nouveau(Nom::Notes(o.id), fenetre(NOTES, parent as i32, (n.op.start, n.op.duration)));
        m.op.muted = i32::from(n.op.muted == 1);
        if let Some((periode, phase)) = p.boucle {
            (m.op.loop_out, m.op.offset) = (periode, phase);
        }
        if o.mpe {
            // Ce qui distingue ce clip des autres : leurs canaux ne se mélangent pas.
            m.op.source = o.id.0.as_chunks::<4>().0.iter().fold(0, |h, q| h ^ i32::from_le_bytes(*q)) | 1;
        }
        m.partition = Some(p);
        self.ajouter(m);
    }

    /// Le synthé sonne encore après la fin de son clip : 3 s s'il n'annonce rien, 10 au plus, et 50 ms pour fermer. La fenêtre de l'objet
    /// s'allonge, celle de ses notes non. Plusieurs instruments : la plus longue.
    fn laisser_sonner(&mut self) {
        for i in std::mem::take(&mut self.queues) {
            let mut queue: f64 = 0.0;
            let annonce = |q: f64| if q > 0.0 && q.is_finite() { q.min(10.0) } else { 3.0 };
            effets::queues(&self.plan.noeuds[i].effets, &mut |q| queue = queue.max(annonce(q)));
            let queue = if queue > 0.0 { queue } else { 3.0 };
            let envois = self.plan.envois.iter().filter(|e| e.de == i && e.nu).map(|e| e.vers);
            for k in envois.chain([i]).collect::<Vec<_>>() {
                let op = &mut self.plan.noeuds[k].op;
                op.duration += queue;
                (op.fade_out, op.curve_out) = (queue.min(0.05), 0);
            }
        }
    }

    /// `joue` : un instrument au-dessus joue ses notes.
    fn objet(&mut self, o: &'a Objet, parent: usize, joue: bool) {
        if o.est_image() {
            return; // son fichier porte aussi du son, que l'import a déjà extrait à côté
        }
        self.objet = Some(o);
        self.origine = if o.is_infinite { 0.0 } else { o.start_time };
        let place = if o.is_infinite { TOUJOURS } else { (o.start_time, o.duration) };
        let mut n = Noeud::nouveau(Nom::Objet(o.id), fenetre(GROUPE, parent as i32, place));
        let op = &mut n.op;
        (op.gain_db, op.pan) = (o.volume, o.pan);
        op.muted = if o.is_muted { 1 } else { 2 * i32::from(self.contexte.sans_direct.contains(&o.id)) };
        (op.fade_in, op.fade_out) = (o.fade_in, o.fade_out);
        ((op.curve_in, op.bend_in), (op.curve_out, op.bend_out)) = (forme(&o.fade_in_curve), forme(&o.fade_out_curve));
        n.courbes = courbes_du_fader(self);
        match &o.kind {
            Genre::Clip(k) => {
                if !self.clip(o, k, &mut n) {
                    return;
                }
            }
            Genre::Groupe(_) => {
                // Le contenu garde ses positions de projet : la boucle aussi. Un groupe infini n'a pas de fenêtre à répéter.
                if o.loop_enabled && !o.is_infinite {
                    let op = &mut n.op;
                    op.loop_in = op.start + o.loop_range_start.unwrap_or(0.0);
                    op.loop_out = op.start + o.loop_range_end.unwrap_or(op.duration);
                }
            }
            Genre::Aux(_) => n.op.kind = AUX,
            // Sans instrument à lui, il n'est que ses notes : elles vont à celui du dessus.
            Genre::Midi(_) if instruments(o).is_empty() => return self.notes(o, &n, parent),
            Genre::Midi(_) => {}
            Genre::Inconnu(_) => return,
        }
        let dehors = self.lieu.clone();
        let ferme = n.op.fade_out > 0.0;
        let moi = self.ajouter(n);
        self.objets.insert(o.id, moi);
        if o.est_groupe() {
            self.lieu = self.lieu_de(o, moi);
        }
        let canal = match o.channel_mode {
            Canaux::Stereo => 0,
            Canaux::Gauche => 1,
            Canaux::Droite => 2,
            Canaux::Centre => 3,
        };
        let mut effets: Vec<Effet> = (canal > 0).then(|| Sorte::Canal(canal).into()).into_iter().collect();
        let a_lui = !instruments(o).is_empty();
        // Un groupe sous un instrument ne porte que des notes : ses effets dorment.
        let chaine = if !o.est_groupe() || a_lui || !joue { &o.plugins[..] } else { &[] };
        effets::poser_l_objet(self, &mut effets, instruments(o), chaine);
        self.plan.noeuds[moi].effets = effets;
        if o.est_midi() {
            let n = Noeud::nouveau(Nom::Notes(o.id), self.plan.noeuds[moi].op);
            self.notes(o, &n, moi);
            if !ferme {
                self.queues.push(moi);
            }
        }
        o.sends.iter().for_each(|e| self.envoi(o.id, moi, e));
        sans_doubles(o.enfants()).for_each(|e| self.objet(e, moi, joue || a_lui));
        self.lieu = dehors;
    }

    fn envoi(&mut self, de: Id, moi: usize, e: &Envoi) {
        if !e.enabled || self.contexte.refuses.contains(&(de, e.aux_id)) {
            return;
        }
        let courbe = courbe(self, |p| p == Parametre::Envoi(e.aux_id), (-60.0, 6.0), (-60.0, 6.0), 0);
        if e.level_db <= SILENCE && courbe.is_none() {
            return;
        }
        let emetteur = &self.plan.noeuds[moi];
        let ici = |r: &&i32| emetteur.effets.iter().any(|f| f.sorte == Sorte::Repere(**r));
        let repere = self.reperes.get(&e.aux_id).filter(ici).copied();
        let mut prise = match (repere, e.tap) {
            (Some(_), _) => AU_REPERE,
            (None, Depart::Entree) => A_L_ENTREE,
            (None, Depart::Fin) => APRES_FADER,
        };
        let suit = e.follows_mix.unwrap_or(prise == APRES_FADER);
        let effets = self.chaine(&e.plugins);
        // Le volume passe après les effets de l'envoi : pris au fader, il n'en a pas et le suit. Sinon un nœud à lui porte ses effets,
        // la fenêtre de l'émetteur, et son volume s'il le suit.
        if prise == APRES_FADER && !(suit && effets.is_empty()) {
            prise = AVANT_FADER;
        }
        let a_lui = !effets.is_empty() || (suit && prise != APRES_FADER);
        let noeud = a_lui.then(|| {
            let mut n = self.plan.noeuds[moi].maillon(Nom::Envoi(de, e.aux_id), suit);
            n.effets = effets;
            n
        });
        let repere = repere.unwrap_or(0);
        let envoi = EnvoiPose { de: moi, vers: 0, prise, niveau: e.level_db, courbe, repere, nu: false, cle: 0, empreinte: 0 };
        self.attente.push(Attente { envoi, vers: e.aux_id, suit, noeud });
    }

    /// Les envois, une fois tous les aux connus. Un envoi qui fermerait une boucle est refusé, dans l'ordre du projet.
    fn poser_les_envois(&mut self) {
        let mut sorties: Vec<Vec<usize>> = vec![];
        for a in std::mem::take(&mut self.attente) {
            let Some(&aux) = self.objets.get(&a.vers).filter(|i| self.plan.noeuds[**i].op.kind == AUX) else { continue };
            sorties.resize_with(self.plan.noeuds.len(), Vec::new);
            if self.atteint(&sorties, aux, a.envoi.de) {
                continue;
            }
            let vers = self.trajet(aux, a);
            let e = self.plan.envois.last().expect("posé à l'instant");
            sorties[e.de].push(vers);
        }
    }

    /// Une clé est un envoi à 0 dB, après le fader de sa source, vers l'entrée latérale d'un effet. Un groupe muet au-dessus de la source la
    /// coupe ; un groupe que le solo écarte seulement, non.
    fn poser_les_cles(&mut self) {
        if self.cles.is_empty() {
            return;
        }
        let mut sorties: Vec<Vec<usize>> = vec![vec![]; self.plan.noeuds.len()];
        self.plan.envois.iter().for_each(|e| sorties[e.de].push(e.vers));
        for hote in 0..self.plan.noeuds.len() {
            let mut effets = std::mem::take(&mut self.plan.noeuds[hote].effets);
            effets::avec_cle(&mut effets, &mut |cle| {
                let id = self.cles[*cle as usize - 1];
                let la = self.objets.get(&id).or_else(|| self.stems.get(&id)).copied();
                let donne = |i: &usize| !matches!(self.plan.noeuds[*i].op.kind, AUX | MAIN);
                let Some(de) = la.filter(donne).filter(|i| !self.atteint(&sorties, hote, *i)) else { return *cle = 0 };
                let au_dessus = std::iter::successors(self.parent(de), |i| self.parent(*i)).map(|i| &self.plan.noeuds[i].op);
                let coupee = self.contexte.cles_coupees.contains(&id)
                    || (!self.contexte.sous_solo && au_dessus.take_while(|g| g.kind == GROUPE).any(|g| g.muted == 1));
                sorties[de].push(hote);
                self.plan.envois.push(EnvoiPose {
                    de,
                    vers: hote,
                    prise: APRES_FADER,
                    niveau: if coupee { -100.0 } else { 0.0 },
                    courbe: None,
                    repere: 0,
                    nu: false,
                    cle: *cle,
                    empreinte: 0,
                });
            });
            self.plan.noeuds[hote].effets = effets;
        }
    }

    fn parent(&self, i: usize) -> Option<usize> {
        usize::try_from(self.plan.noeuds[i].op.parent).ok()
    }

    fn atteint(&self, sorties: &[Vec<usize>], de: usize, but: usize) -> bool {
        let (mut vus, mut a_voir) = (HashSet::new(), vec![de]);
        while let Some(i) = a_voir.pop() {
            if i == but {
                return true;
            }
            if vus.insert(i) {
                a_voir.extend(self.parent(i));
                a_voir.extend(sorties.get(i).into_iter().flatten());
            }
        }
        false
    }

    /// L'émetteur, puis chaque groupe qui ne contient pas l'aux (S-MIX-16), puis le niveau. Un groupe muet y coupe l'envoi.
    fn trajet(&mut self, aux: usize, a: Attente) -> usize {
        let Attente { mut envoi, vers: nom_aux, suit, noeud } = a;
        let Nom::Objet(de) = self.plan.noeuds[envoi.de].nom else { unreachable!("seul un objet envoie") };
        envoi.nu = noeud.is_some();
        let mut etapes: Vec<Noeud> = noeud.into_iter().collect();
        let au_dessus: HashSet<usize> = std::iter::successors(Some(aux), |i| self.parent(*i)).collect();
        let mut g = self.parent(envoi.de);
        while let Some(i) = g.filter(|i| self.plan.noeuds[*i].op.kind == GROUPE && !au_dessus.contains(i)) {
            let groupe = &self.plan.noeuds[i];
            let Nom::Objet(id) = groupe.nom else { unreachable!("un groupe est un objet") };
            let mut m = groupe.maillon(Nom::Passage(de, nom_aux, id), suit);
            m.op.muted = i32::from(!self.contexte.sous_solo && groupe.op.muted == 1);
            etapes.push(m);
            g = self.parent(i);
        }
        envoi.vers = aux;
        if !etapes.is_empty() {
            let (db, courbe) = (std::mem::take(&mut envoi.niveau), envoi.courbe.take());
            // Rien d'autre à faire au seul maillon : le niveau est son fader.
            if etapes.len() == 1 && !suit {
                etapes = etapes.into_iter().map(|n| n.niveau(db, courbe.clone())).collect();
            } else {
                let n = Noeud::nouveau(Nom::Niveau(de, nom_aux), fenetre(ENVOI, -1, TOUJOURS));
                etapes.push(n.niveau(db, courbe));
            }
            for mut n in etapes.into_iter().rev() {
                n.op.parent = envoi.vers as i32;
                envoi.vers = self.ajouter(n);
            }
        }
        let vers = envoi.vers;
        self.plan.envois.push(envoi);
        vers
    }
}

// Les adresses de ses nœuds sont nulles : c'est le graphe qui pose les siennes, dans ses copies.
unsafe impl Send for Plan {}
unsafe impl Sync for Plan {}
