//! Les cartes son : les choisir, les voir partir et revenir, et donner au projet montré les réglages qu'il a verrouillés (M-AUD-01 à 04, 08, 09).
//! La règle est dans `verrous.rs` ; ici on l'applique. Noms, textes et réponses des commandes sont ceux de l'app Swift.

use crate::commands::{Answer, done};
use crate::ecoute::{Ecoute, Ouverte};
use crate::gestes::mauvais;
use crate::language::{Text, say};
use crate::objets::impossible;
use crate::session::Session;
use objekat_api::{Command, Error, Event, Param, Params, Registry, Undo};
use objekat_son::cartes::{Demande, Fiche, Machine, Sorte, frequence_a_prendre};
use objekat_son::lecture::{Lecteur, Reglage as Lecture};
use objekat_son::simulee::Simulees;
use objekat_son::vraies::Vraies;
use serde_json::{Value, json};
use std::sync::Arc;
use std::sync::atomic::{AtomicU8, Ordering::*};
use std::time::Duration;

use crate::verrous::{Autre, Cartes, Memoire, Pas, Reglage, Verrous, suivant};
use objekat_modele::json::Brut;

type R = Registry<Session>;

/// Ce que les cartes ont fait depuis le dernier regard.
const BOUGE: u8 = 1;
const REESSAI: u8 = 2;

/// Ce qui est arrivé à la carte sans qu'on l'ait demandé, et ce que l'utilisateur en a lu (I-AUD-08).
#[derive(Default)]
struct Nouvelles {
    frequence: Option<(f64, f64)>,
    entree: Option<String>,
    verrou: Option<String>,
    coupes: u64,
    /// Les coupures déjà comptées, depuis le lancement.
    comptees: u64,
    /// Ce que le menu, ouvert, a montré : le même ennui qui revient est de nouveau une nouvelle.
    lues: Vec<Nouvelle>,
}

#[derive(Clone, PartialEq)]
enum Nouvelle {
    Entree(String),
    Verrou(String),
    Coupes,
    Frequence(f64, f64),
}

impl Nouvelle {
    fn nom(&self) -> &'static str {
        match self {
            Self::Entree(_) => "input",
            Self::Verrou(_) => "lock",
            Self::Coupes => "overload",
            Self::Frequence(..) => "rate",
        }
    }
}

impl Nouvelles {
    fn toutes(&self) -> Vec<Nouvelle> {
        let entree = self.entree.clone().map(Nouvelle::Entree);
        let verrou = self.verrou.clone().map(Nouvelle::Verrou);
        let frequence = self.frequence.map(|(de, a)| Nouvelle::Frequence(de, a));
        [entree, verrou, (self.coupes > 0).then_some(Nouvelle::Coupes), frequence].into_iter().flatten().collect()
    }

    /// Le menu s'ouvre : tout ce qu'il dit est lu. Il se ferme : une coupure est un moment, pas un état, elle a été dite.
    fn lire(&mut self, ouvert: bool) {
        if !ouvert {
            self.coupes = 0;
        }
        self.lues = self.toutes();
    }
}

/// Tient les réglages audio : ceux de la machine, et ceux du projet montré.
#[derive(Default)]
pub struct Garde {
    bouge: Arc<AtomicU8>,
    brut: Option<Brut>,
    verrous: Verrous,
    memoire: Memoire,
    /// La carte d'entrée choisie ; aucune : celle de la sortie.
    entree: Option<String>,
    /// La carte verrouillée, tant qu'elle n'est pas là : le projet ne joue pas.
    pub attendue: Option<String>,
    entree_attendue: Option<String>,
    manquants: Vec<&'static str>,
    /// Elle n'est pas branchée ; faux quand elle l'est et ne s'ouvre pas.
    absente: bool,
    /// La carte qui a reçu les réglages verrouillés.
    sur: Option<String>,
    essais: u32,
    /// Ce qui a été décidé de la fréquence, celle d'avant, et celle d'après.
    decision: (Sorte, f64, f64),
    nouvelles: Nouvelles,
    dernier: Option<Fiche>,
    generation: u64,
}

impl Ecoute {
    fn averti(&mut self, reveil: std::sync::mpsc::Sender<Event>) -> impl Fn() + Send + Sync + use<> {
        let bouge = self.garde.bouge.clone();
        self.reveil = Some(reveil.clone());
        move || {
            bouge.fetch_or(BOUGE, Relaxed);
            let _ = reveil.send(Event::Woken);
        }
    }

    pub fn simuler(&mut self, reglage: &str, reveil: std::sync::mpsc::Sender<Event>) {
        let averti = self.averti(reveil);
        let salle = Simulees::nouvelles(objekat_son::simulee::Reglage::lire(reglage), averti);
        self.simulee = Some(salle.clone());
        self.commencer(Box::new(salle), Autre::default(), None, None);
    }

    /// Les vraies cartes. `retenu` : ce que le menu audio a gardé (M-AUD-02).
    pub fn brancher(&mut self, retenu: &Value, reveil: std::sync::mpsc::Sender<Event>) {
        let averti = self.averti(reveil);
        let Some(machine) = Vraies::nouvelles(averti) else { return };
        let (sortie, bloc) = (retenu["output"].as_str().map(String::from), retenu["buffer"].as_u64().map(|b| b as usize));
        self.garde.entree = retenu["input"].as_str().map(String::from);
        self.commencer(Box::new(machine), Autre::lire(&retenu["other"]), sortie, bloc);
    }

    fn commencer(&mut self, machine: Box<dyn Machine>, autre: Autre, sortie: Option<String>, bloc: Option<usize>) {
        self.autre = autre;
        let sortie = sortie.filter(|s| machine.sorties().contains(s)).or_else(|| machine.du_systeme());
        self.machine = Some(machine);
        if sortie.is_none_or(|s| self.ouvrir(&s, Demande { bloc, frequence: None }).is_err()) {
            self.une_autre();
        }
        let c = self.cartes();
        self.garde.memoire.apprendre(&c, &Verrous::default());
        self.regarder();
    }

    /// La carte ouverte, à cet instant.
    fn fiche(&self) -> Option<Fiche> {
        self.ouverte.as_ref().map(|o| o.carte.fiche())
    }

    fn cartes(&self) -> Cartes {
        let Some(m) = &self.machine else { return Cartes { autre: self.autre.clone(), ..Cartes::default() } };
        let f = self.fiche();
        let sortie = f.as_ref().map(|f| f.nom.clone());
        let (frequence, bloc) = f.as_ref().map_or((0.0, 0), |f| (f.frequence, f.bloc));
        let (frequences, blocs) = f.map(|f| (f.frequences, f.blocs)).unwrap_or_default();
        Cartes {
            sorties: m.sorties(),
            entrees: m.entrees(sortie.as_deref()),
            du_systeme: m.du_systeme(),
            entree: self.garde.entree.clone(),
            autre: self.autre.clone(),
            sortie,
            frequence,
            bloc,
            frequences,
            blocs,
        }
    }

    // ---- ouvrir et fermer

    /// Le son descend, puis la carte s'en va. Ce qui joue reste « en lecture », la tête où elle est : la suivante reprend là.
    fn lacher(&mut self) {
        if let Some(mut o) = self.ouverte.take() {
            o.lecteur.se_taire();
            self.tete = o.lecteur.position();
            // La carte part la première : plus personne n'appelle le lecteur quand il s'en va.
            drop(o.carte);
        }
    }

    /// Ouvre une carte à la place de celle qui l'est. Une fréquence que personne n'a demandée est celle de la carte, si elle est utilisable.
    fn ouvrir(&mut self, nom: &str, demande: Demande) -> Result<(), String> {
        self.lacher();
        let Some(m) = &self.machine else { return Err("audio is disabled (--no-audio)".into()) };
        let mut carte = m.ouvrir(nom, demande)?;
        let mut f = carte.fiche();
        let avant = f.frequence;
        let sorte = if demande.frequence.is_some() {
            Sorte::Adoptee
        } else {
            let (sorte, voulue) = frequence_a_prendre(avant, &f.frequences);
            if sorte == Sorte::Remplacee {
                drop(carte);
                let bloc = Some(f.bloc);
                carte = m.ouvrir(nom, Demande { frequence: Some(voulue), bloc }).or_else(|_| m.ouvrir(nom, demande))?;
                f = carte.fiche();
            }
            if sorte == Sorte::Remplacee && f.frequence == avant { Sorte::Gardee } else { sorte }
        };
        self.garde.decision = (sorte, avant, f.frequence);

        let reglage = Lecture { frequence: f.frequence, bloc: f.bloc, paires: f.sorties.div_ceil(2), fin: false };
        let reveil = self.reveil.clone();
        let averti = move || _ = reveil.as_ref().map(|e| e.send(Event::Woken));
        let (mut lecteur, sortie) = Lecteur::nouveau(reglage, self.sons.clone(), self.charge.clone(), averti);
        lecteur.mesures_des_plugins().demander(&self.regards.demandes());
        lecteur.aller(self.tete);
        if self.joue {
            lecteur.jouer();
            lecteur.boucler(self.boucle);
        }
        // Le projet lui sera donné au premier regard : rien n'est encore à lui.
        self.donne = None;
        carte.jouer(sortie);
        self.ouverte = Some(Ouverte { carte, fiche: f, lecteur });
        Ok(())
    }

    /// La carte est partie, ou ne s'ouvre pas : une autre de la machine prend la suite, celle du système d'abord (M-AUD-04).
    fn une_autre(&mut self) {
        let Some(m) = self.machine.as_ref().filter(|_| self.garde.verrous.sortie.is_none()) else { return };
        let noms: Vec<String> = m.du_systeme().into_iter().chain(m.sorties()).collect();
        let _ = noms.iter().any(|n| self.ouvrir(n, Demande::default()).is_ok());
    }

    /// Demande quelque chose à la carte ; un refus rend celle d'avant, ou une autre.
    fn prendre(&mut self, nom: &str, demande: Demande) -> Result<(), String> {
        let avant = self.fiche();
        if avant.as_ref().is_some_and(|f| f.nom == nom && demande == Demande::default()) {
            return Ok(());
        }
        // Le bloc suit d'une carte à l'autre, comme un choix de la main.
        let bloc = demande.bloc.or(avant.as_ref().map(|f| f.bloc));
        let issue = self.ouvrir(nom, Demande { bloc, ..demande });
        if issue.is_err()
            && self.garde.verrous.sortie.is_none()
            && avant.is_none_or(|f| self.ouvrir(&f.nom, Demande { frequence: Some(f.frequence), bloc: Some(f.bloc) }).is_err())
        {
            self.une_autre();
        }
        self.oublier_l_entree_de_la_sortie();
        issue
    }

    fn changer(&mut self, frequence: Option<f64>, bloc: Option<usize>) -> Result<(), String> {
        let Some(f) = self.fiche() else { return Err("no output card is open".into()) };
        let frequence = frequence.unwrap_or(f.frequence);
        self.prendre(&f.nom, Demande { frequence: Some(frequence), bloc: Some(bloc.unwrap_or(f.bloc)) })
    }

    /// Une carte d'entrée devenue la sortie n'est plus un choix à part.
    fn oublier_l_entree_de_la_sortie(&mut self) {
        let Some(voulue) = self.garde.entree.clone() else { return };
        if self.cartes().entrees.iter().any(|e| e.uid == voulue && e.la_sortie) {
            self.garde.entree = None;
        }
    }

    // ---- ce qui bouge tout seul

    /// Des cartes vont ou viennent, ou celle qui est ouverte a changé ailleurs. Vrai : il faut redonner le projet au lecteur.
    pub fn bouge(&mut self) -> Option<String> {
        let quoi = self.garde.bouge.swap(0, Relaxed);
        if quoi == 0 {
            return None;
        }
        let joue = self.joue;
        if let Some(f) = self.fiche() {
            let Ouverte { lecteur, .. } = self.ouverte.as_ref().expect("elle vient de répondre");
            let la = self.machine.as_ref().is_some_and(|m| m.sorties().contains(&f.nom));
            if !la {
                self.lacher();
                self.une_autre();
            } else if f.frequence != lecteur.reglage.frequence || f.bloc != lecteur.reglage.bloc {
                // Changée ailleurs : on la suit, sans la contredire.
                let _ = self.ouvrir(&f.nom, Demande { bloc: Some(f.bloc), frequence: None });
            }
        } else if self.garde.verrous.sortie.is_none() {
            self.une_autre();
        }
        // L'entrée partie n'est plus un choix, sauf verrouillée (M-AUD-04).
        let c = self.cartes();
        if self.garde.verrous.entree.is_none() && c.entree.as_ref().is_some_and(|u| !c.entrees.iter().any(|e| e.uid == *u)) {
            self.garde.entree = None;
        }
        let perdue = self.reprendre_les_verrous(quoi & REESSAI != 0);
        self.regarder();
        perdue.filter(|_| joue)
    }

    /// Une carte verrouillée qui s'en va est attendue ; revenue, elle est reprise ; celle qui a pris la suite reçoit la fréquence et le bloc
    /// verrouillés. Rien d'autre : une fréquence changée ailleurs est suivie. Rend la carte qui vient de partir.
    fn reprendre_les_verrous(&mut self, reessai: bool) -> Option<String> {
        if self.garde.verrous.aucun() {
            return None;
        }
        let (c, v) = (self.cartes(), self.garde.verrous.clone());
        let (sortie, entree) = (v.sortie_attendue(&c).cloned(), v.entree_attendue(&c).is_some());
        let perdue = sortie.clone().filter(|_| self.garde.attendue.is_none());
        let fermee = reessai && sortie.is_none() && v.sortie.is_some() && c.sortie.is_none();
        let autre = c.sortie.is_some() && c.sortie != self.garde.sur;
        if sortie.is_some() == self.garde.absente && entree == self.garde.entree_attendue.is_some() && !fermee && !autre {
            return None;
        }
        self.garde.memoire.apprendre(&c, &v);
        if perdue.is_some() {
            self.arreter();
        }
        self.regler();
        perdue
    }

    // ---- le projet montré

    /// Les verrous du projet montré. Vrai : ils ont changé, et la carte peut-être avec eux.
    pub fn montrer(&mut self, brut: Option<&Brut>) {
        if self.garde.brut.as_ref() == brut {
            return;
        }
        self.garde.brut = brut.cloned();
        let neufs = Verrous::lire(brut);
        if self.machine.is_none() {
            self.garde.verrous = neufs; // sans son, un verrou n'est qu'une ligne du fichier
            return;
        }
        let c = self.cartes();
        self.garde.memoire.apprendre(&c, &self.garde.verrous);
        self.garde.verrous = neufs;
        self.garde.essais = 0;
        self.regler();
        self.regarder();
    }

    fn regler(&mut self) {
        let (v, mut c, mut avant) = (self.garde.verrous.clone(), self.cartes(), None);
        while let Some(pas) = suivant(&v, &self.garde.memoire, &c) {
            if avant.as_ref() == Some(&pas) {
                break; // refusé : insister n'y changerait rien
            }
            // La carte, sa fréquence ou son bloc change : la lecture s'arrête (M-AUD-09).
            if !matches!(pas, Pas::Autre(_) | Pas::Entree(_)) {
                self.arreter();
            }
            match &pas {
                Pas::Fermer => self.lacher(),
                Pas::Sortie(nom) => _ = self.prendre(nom, Demande::default()),
                Pas::Frequence(f) => {
                    let (carte, retenues) = (c.sortie.clone().unwrap_or_default(), &mut self.garde.memoire.frequences);
                    if v.frequence.is_none() {
                        retenues.remove(&carte);
                    } else {
                        retenues.entry(carte).or_insert(c.frequence);
                    }
                    let _ = self.changer(Some(*f), None);
                }
                Pas::Bloc(b) => _ = self.changer(None, Some(*b)),
                Pas::Entree(uid) => self.garde.entree = uid.clone(),
                Pas::Autre(a) => self.autre = a.clone(),
            }
            avant = Some(pas);
            c = self.cartes();
        }
        let absente = v.sortie_attendue(&c).cloned();
        // Revenue à l'instant, ou tenue par une autre application, elle peut refuser de s'ouvrir : on réessaie, chaque seconde puis toutes les cinq.
        let refusee = v.sortie.clone().filter(|_| absente.is_none() && c.sortie.is_none());
        self.garde.essais = if refusee.is_some() { self.garde.essais + 1 } else { 0 };
        if refusee.is_some() {
            self.reessayer(Duration::from_secs(if self.garde.essais <= 5 { 1 } else { 5 }));
        }
        let g = &mut self.garde;
        (g.absente, g.sur) = (absente.is_some(), c.sortie.clone());
        g.attendue = absente.or(refusee);
        g.entree_attendue = v.entree_attendue(&c).map(|e| e.appelee());
        g.manquants = v.manquants(&c);
        let manque = (!g.manquants.is_empty()).then(|| g.manquants.concat());
        g.nouvelles.verrou = g.attendue.clone().or_else(|| g.entree_attendue.clone()).or(manque);
    }

    fn reessayer(&self, dans: Duration) {
        let (bouge, reveil) = (self.garde.bouge.clone(), self.reveil.clone());
        let attendre = move || {
            std::thread::sleep(dans);
            bouge.fetch_or(REESSAI, Relaxed);
            let _ = reveil.map(|e| e.send(Event::Woken));
        };
        let _ = std::thread::Builder::new().name("carte attendue".into()).spawn(attendre);
    }

    /// Un choix vient d'être fait : ce qui est ouvert et n'est pas verrouillé est à la machine, et la carte reçoit ce qui l'est.
    fn choisi(&mut self, frequence: bool) {
        let c = self.cartes();
        if frequence && self.garde.verrous.frequence.is_none() {
            self.garde.memoire.frequences.remove(c.sortie.as_deref().unwrap_or_default());
        }
        self.garde.memoire.apprendre(&c, &self.garde.verrous);
        if !self.garde.verrous.aucun() {
            self.regler();
        }
        self.regarder();
    }

    // ---- ce qu'on en dit

    /// Compte les changements de la carte, et ce qu'il y a à signaler.
    fn regarder(&mut self) -> Option<Fiche> {
        let (f, g) = (self.fiche(), &mut self.garde);
        if g.dernier != f {
            g.generation += 1;
            g.dernier = f.clone();
        }
        let (sorte, avant, apres) = g.decision;
        let bougee = f.as_ref().is_some_and(|f| (f.frequence - apres).abs() > 1.0);
        let signalee = matches!(sorte, Sorte::Remplacee | Sorte::Gardee) && !bougee && f.is_some();
        g.nouvelles.frequence = signalee.then_some((avant, apres));
        let coupes = self.charge.coupes();
        let neuves = coupes - std::mem::replace(&mut g.nouvelles.comptees, coupes);
        g.nouvelles.coupes += neuves;
        let la = g.nouvelles.toutes();
        g.nouvelles.lues.retain(|n| la.contains(n) && (neuves == 0 || *n != Nouvelle::Coupes));
        f
    }

    pub fn etat_de_la_carte(&self) -> Value {
        let f = self.fiche();
        let (frequence, bloc) = f.as_ref().map_or((0.0, 0), |f| (f.frequence, f.bloc));
        json!({"engine_ready": true, "playing": self.joue, "sample_rate": frequence, "buffer_size": bloc,
            "output_device": f.as_ref().map(|f| &f.nom), "audio_running": f.as_ref().is_some_and(|f| f.marche)})
    }

    /// « MOTU M2 — 48k — 512 », ou ce qui manque.
    fn ligne(&self, f: Option<&Fiche>, langue: &str) -> String {
        if let Some(nom) = &self.garde.attendue {
            return say(langue, Text::CardAbsent, &[nom]);
        }
        let Some(f) = f else { return say(langue, Text::NoCard, &[]) };
        let k = format!("{:.2}", f.frequence / 1000.0);
        let mut l = format!("{} — {}k — {}", f.nom, k.trim_end_matches('0').trim_end_matches('.'), f.bloc);
        if !f.marche {
            l += " — ";
            l += &say(langue, Text::CardStopped, &[]);
        }
        l
    }
}

// ---- les commandes

pub fn all() -> Vec<Command<Session>> {
    const fn p(name: &'static str, kind: &'static str, required: bool, doc: &'static str) -> Param {
        Param { name, kind, required, doc }
    }
    let c = |name, summary, params, run| Command { name, summary, params, undo: Undo::None, run };
    vec![
        c(
            "audio.status",
            "The audio device really in use — cached (what the title bar shows) alongside `live` (read from the engine at this instant), so a script can prove the two agree. `device: null` means no output device is OPEN (--no-audio, or the open failed) — never a lie about a device that merely isn't playing.",
            &[],
            |s, _, _| done(etat(s)),
        ),
        c(
            "audio.devices",
            "The engine's output devices, sample rates and buffer sizes — re-scanned live, so a device freshly plugged in is already there.",
            &[],
            |s, _, _| {
                let c = s.ecoute.cartes();
                done(json!({"outputs": c.sorties, "inputs": entrees(&c), "sample_rates": c.frequences, "buffer_sizes": c.blocs}))
            },
        ),
        c(
            "audio.devices.inputs",
            "The cards the inputs can be taken from, re-read from the system: `{uid, name, channels, same_as_output, selected}`. `same_as_output` is the output card's own entry (choosing it is choosing `null`); `selected` is the card the engine was told to use (`selected: null` on none of them = the output card's own inputs).",
            &[],
            |s, _, _| {
                let c = s.ecoute.cartes();
                done(json!({"inputs": entrees(&c), "input_device": entree_choisie(&c)}))
            },
        ),
        c(
            "audio.set_buffer_size",
            "Sets the CURRENT device's buffer size (latency). Touches the real hardware. Not remembered: the next launch takes the size last chosen in the menu.",
            const { &[p("frames", "int", true, "One of `audio.devices.buffer_sizes`.")] },
            |s, _, p| {
                let (voulu, offerts) = (p.int("frames")?, s.ecoute.cartes().blocs);
                let Some(b) = offerts.iter().copied().find(|b| *b as i64 == voulu) else {
                    return Err(mauvais(format!("frames {voulu} not in the device's available list {offerts:?}")));
                };
                libre(s, Reglage::Bloc)?;
                s.ecoute.garde.memoire.bloc = Some(b); // choisi, même sur une carte que le projet tient
                s.ecoute.changer(None, Some(b)).map_err(|e| impossible(&e))?;
                s.ecoute.choisi(false);
                regle(s)
            },
        ),
        c(
            "audio.set_sample_rate",
            "Sets the CURRENT device's nominal sample rate — for the WHOLE system (CoreAudio), not only for OBJEKAT. Touches the real hardware.",
            const { &[p("hz", "number", true, "One of `audio.devices.sample_rates`.")] },
            |s, _, p| {
                let (voulue, offertes) = (p.num("hz")?, s.ecoute.cartes().frequences);
                if !offertes.contains(&voulue) {
                    return Err(mauvais(format!("hz {voulue:?} not in the device's available list {offertes:?}")));
                }
                libre(s, Reglage::Frequence)?;
                s.ecoute.changer(Some(voulue), None).map_err(|e| impossible(&e))?;
                s.ecoute.choisi(true);
                regle(s)
            },
        ),
        c(
            "audio.set_device",
            "Switches the output device. Touches the real hardware. Not remembered, like every choice of a script. The new card keeps the sample rate it already runs at (`rate_decision: adopt`); only a rate unusable for OBJEKAT (outside 22.05-192 kHz, or not offered by the card) is changed (`fallback`, `device_rate_before` says what it was).",
            const { &[p("name", "string", true, "One of `audio.devices.outputs`.")] },
            |s, _, p| {
                let nom = p.str("name")?;
                if !s.ecoute.cartes().sorties.iter().any(|n| n == nom) {
                    return Err(mauvais(format!("'{nom}' not in the device's available list")));
                }
                libre(s, Reglage::Sortie)?;
                let issue = s.ecoute.prendre(nom, Demande::default());
                s.ecoute.choisi(false);
                issue.map_err(|_| impossible(&format!("'{nom}' does not open")))?;
                regle(s)
            },
        ),
        c(
            "audio.set_input_device",
            "Chooses the card the inputs are taken from: a UID of `audio.devices.inputs`, or `null` for the output card's own inputs. Only a choice while the inputs are closed (it takes effect when they open); if they are open they are closed and opened again on the new card. Never writes the user's remembered choice (`pref.inputDevice`) — a script must not.",
            const { &[p("uid", "string", false, "A UID of `audio.devices.inputs`; null or absent = the output card.")] },
            |s, _, p| {
                let uid = p.opt_str("uid")?.filter(|u| !u.is_empty());
                libre(s, Reglage::Entree)?;
                let c = s.ecoute.cartes();
                let la = uid.and_then(|u| c.entrees.iter().find(|e| e.uid == u));
                let refus = (uid.is_some() && la.is_none()).then(|| "no such input card".to_owned());
                s.ecoute.garde.nouvelles.entree = refus.clone();
                if refus.is_none() {
                    s.ecoute.garde.entree = la.filter(|e| !e.la_sortie).map(|e| e.uid.clone());
                }
                s.ecoute.choisi(false);
                refus.map_or(Ok(()), |r| Err(impossible(&r)))?;
                regle(s)
            },
        ),
        c(
            "audio.lock",
            "The padlocks of the audio menu: locks a setting to the project on what is in force now (`on: true`), or gives it back to the machine (`on: false`). A locked setting is written in the file and taken again whenever the project is in front; the others are the machine's. With no `setting`: only the answer. `awaited_output` is a locked output card that is not there (nothing plays, no other card is taken), `unmet` the locked rate or buffer the card does not offer. `machine` is what is given back.",
            const {
                &[
                    p(
                        "setting",
                        "string",
                        false,
                        "output | input | rate | buffer | other (the « complex latency » option and the latency of the inputs, together).",
                    ),
                    p("on", "bool", false, "Lock or unlock. Default true."),
                ]
            },
            verrouiller,
        ),
        c(
            "audio.virtual.set_present",
            "TEST HOOK: unplugs or plugs back the second INPUT card of the virtual machine (`in2:N`), or its second OUTPUT card (`card: output`, `out2:N`), which the system then lists no more. Only under `--virtual-audio`.",
            const {
                &[
                    p("present", "bool", true, "false = unplug, true = plug back."),
                    p("card", "string", false, "`input` (the default) or `output`: the second OUTPUT card, `out2:N`."),
                    p("broken", "bool", false, "With `card: output`: listed, and refuses to open, until the next call."),
                ]
            },
            |s, _, p| {
                let salle = simulees(s)?;
                let (la, sortie) = (p.bool("present")?, p.opt_str("card")? == Some("output"));
                let cassee = sortie && p.opt_bool("broken")? == Some(true);
                if !salle.brancher(sortie, la, cassee) {
                    let quoi = if sortie { "output" } else { "input" };
                    return Err(impossible(&format!("no second virtual {quoi} card")));
                }
                s.cards_moved();
                done(crate::ecoute::etat_simule(s))
            },
        ),
        c(
            "debug.audio_menu",
            "DEBUG. The audio menu opened (or closed) as its button does, for what it has to say.",
            const { &[p("open", "bool", true, "Open or close.")] },
            |s, _, p| {
                let ouvert = p.bool("open")?;
                s.ecoute.regarder();
                s.ecoute.garde.nouvelles.lire(ouvert);
                done(etat(s))
            },
        ),
        c(
            "audio.debug.broadcast_change",
            "TEST: makes the cards say that something changed when nothing did (what the system does when a device list or a MIDI list moves, or the same device restarts). Only under `--virtual-audio`; the real card is never touched.",
            &[],
            |s, _, _| {
                simulees(s)?;
                s.ecoute.garde.bouge.fetch_or(BOUGE, Relaxed);
                s.cards_moved();
                done(json!({"broadcast": true}))
            },
        ),
        c(
            "debug.audio_load_limit",
            "DEBUG. The load above which the engine cuts the sound (0.98 without this): a tiny one cuts it for good, what an overloaded computer does. Only under `--virtual-audio`.",
            const { &[p("limit", "number", true, "Share of a block's duration.")] },
            |s, _, p| {
                let limite = p.num("limit")?;
                simulees(s)?;
                s.ecoute.charge.limiter(limite);
                done(json!({}))
            },
        ),
    ]
}

fn simulees(s: &Session) -> Result<Simulees, Error> {
    let non = || impossible("the virtual card is not active (launch with --virtual-audio)");
    s.ecoute.simulee.clone().ok_or_else(non)
}

/// Un réglage verrouillé au projet ne se change qu'une fois son cadenas ouvert.
pub fn libre(s: &Session, r: Reglage) -> Result<(), Error> {
    if Verrous::lire(s.project.doc.audio_locks.as_ref()).tient(r) {
        return Err(impossible("this setting is locked to the project: open its lock first (`audio.lock`)"));
    }
    Ok(())
}

/// Après un réglage : la carte a déjà répondu.
fn regle(s: &mut Session) -> Answer {
    let mut e = etat(s);
    e["settled"] = true.into();
    done(e)
}

fn entrees(c: &Cartes) -> Vec<Value> {
    let une = |e: &objekat_son::cartes::Entree| json!({"uid": e.uid, "name": e.nom, "channels": e.canaux, "same_as_output": e.la_sortie, "selected": c.entree.as_ref() == Some(&e.uid)});
    c.entrees.iter().map(une).collect()
}

fn entree_choisie(c: &Cartes) -> Value {
    let nom = |u: &String| c.entrees.iter().find(|e| e.uid == *u).map(|e| e.nom.clone());
    c.entree.as_ref().map_or(Value::Null, |u| json!({"uid": u, "name": nom(u)}))
}

fn verrouiller(s: &mut Session, _: &R, p: &Params) -> Answer {
    if let Some(mot) = p.opt_str("setting")? {
        let r = Reglage::lire(mot).ok_or_else(|| mauvais(format!("setting '{mot}': output, input, rate, buffer or other")))?;
        let (fermer, mut v) = (p.opt_bool("on")?.unwrap_or(true), Verrous::lire(s.project.doc.audio_locks.as_ref()));
        if v.tient(r) != fermer {
            if !fermer {
                v.ouvrir(r);
            } else if !v.fermer(r, &s.ecoute.cartes()) {
                return Err(impossible(&say(s.language, Text::NothingToLock, &[])));
            }
            // Hors de l'historique : ⌘Z ne change jamais la carte son.
            s.project.doc.audio_locks = v.ecrire();
            s.project.modifie = true;
            s.ecoute.montrer(s.project.doc.audio_locks.as_ref());
        }
    }
    done(verrous(s))
}

fn verrous(s: &Session) -> Value {
    let (v, g) = (Verrous::lire(s.project.doc.audio_locks.as_ref()), &s.ecoute.garde);
    json!({
        "output": v.sortie,
        "input": v.entree.map(|e| json!({"uid": e.uid, "name": e.nom})),
        "rate": v.frequence,
        "buffer": v.bloc,
        "other": v.autre.map(|a| a.dire()),
        "awaited_output": g.attendue,
        "awaited_input": g.entree_attendue,
        "unmet": g.manquants,
        "machine": {"output": g.memoire.sortie, "input": g.memoire.entree, "buffer": g.memoire.bloc, "other": g.memoire.autre.dire()},
    })
}

fn etat(s: &mut Session) -> Value {
    let (f, langue) = (s.ecoute.regarder(), s.language);
    let (e, g) = (&s.ecoute, &s.ecoute.garde);
    let (sorte, avant, apres) = g.decision;
    // Une fréquence changée depuis ailleurs n'est plus celle qu'on avait décidée.
    let bougee = f.as_ref().is_some_and(|f| (f.frequence - apres).abs() > 1.0);
    let decision = match (&f, sorte) {
        (None, _) | (_, Sorte::Inconnue) => "unknown",
        (_, Sorte::Remplacee) if !bougee => "fallback",
        (_, Sorte::Gardee) if !bougee => "out_of_range",
        _ => "adopt",
    };
    let avant = f.as_ref().map_or(0.0, |f| if bougee || avant <= 0.0 { f.frequence } else { avant });
    let nouvelles = g.nouvelles.toutes();
    let a_lire = nouvelles.iter().any(|n| !g.nouvelles.lues.contains(n));
    let noms: Vec<_> = nouvelles.iter().map(Nouvelle::nom).collect();
    let a_part = f.is_some() && g.entree.is_none() && e.simulee.as_ref().is_some_and(|m| m.reglage().entrees_a_part);
    let (frequence, bloc) = f.as_ref().map_or((0.0, 0), |f| (f.frequence, f.bloc));
    let live = json!({
        "device": f.as_ref().map(|f| &f.nom),
        "type": f.as_ref().map(|f| &f.genre),
        "sample_rate": frequence,
        "buffer_size": bloc,
        "output_channels": f.as_ref().map_or(0, |f| f.sorties),
        "input_channels": 0,
        "inputs_separate": a_part,
        "inputs_state": "closed",
        "running": f.as_ref().is_some_and(|f| f.marche),
        "rate_decision": decision,
        "device_rate_before": avant,
    });
    let mut tout = live.clone();
    tout["notices"] = json!({"badge": a_lire, "cuts": g.nouvelles.coupes, "current": noms});
    tout["input_device"] = entree_choisie(&e.cartes());
    tout["inputs_message"] = Value::Null;
    tout["text"] = e.ligne(f.as_ref(), langue).into();
    tout["other"] = e.autre.dire();
    tout["locks"] = verrous(s);
    tout["generation"] = g.generation.into();
    tout["window_subtitle"] = Value::Null;
    tout["live"] = live;
    tout
}
