//! Un plan monté dans le moteur : ses listes mises bout à bout, avec les adresses que le moteur attend.

use crate::effets::{Branche, Effet, Sorte};
use crate::empreinte;
use crate::fils::{Fil, entrer, sortir};
use crate::horloge::Horloge;
use crate::hote::{self, CourbeDeVoie, ReglageDeVoie, op_sinc_table};
use crate::lieu::Lieu;
use crate::oreille::entendre;
use crate::plan::{Courbe, MAIN, Plan};
use moteur::api::{Engine, OPConfig, OPCurve, OPFx, OPMidi, OPNode, OPPass, OPSend, OPSource, OPTick, Ring, op_curve_value};
use std::ffi::c_void;
use std::ptr;
use std::sync::Arc;

const EFFET_PLUGIN: i32 = 0;
const EFFET_COMPRESSEUR: i32 = 1;
const EFFET_INSTRUMENT: i32 = 2;
const EFFET_GAIN: i32 = 3;
const EFFET_CANAL: i32 = 4;
const EFFET_PARALLELE: i32 = 5;
const EFFET_REPERE: i32 = 6;

/// Attente active avant de dormir, en tours.
const TOURS: i32 = 1000;

#[derive(Clone, Copy)]
pub struct Reglages {
    pub frequence: f64,
    pub bloc: usize,
    /// Fils en plus de celui qui appelle.
    pub fils: usize,
    /// Un rendu : il attend ce qui manque.
    pub hors_temps: bool,
    /// Le filtre de lecture des sons : le plus fin, celui des rendus, ou celui de la lecture.
    pub fin: bool,
}

/// Ce qui entre dans un moteur : des nœuds du plan, et ceux qu'on y ajoute pour le relier à un autre.
#[derive(Default)]
pub struct Montage {
    /// Le nœud, et son rang dans le plan s'il en vient : il en prend les effets, les courbes et l'empreinte.
    pub noeuds: Vec<(OPNode, Option<usize>)>,
    pub envois: Vec<Trajet>,
}

/// Un envoi du plan, d'où il part et où il va ici. `entree` : l'effet de l'arrivée qui le lit comme clé, ou zéro.
pub struct Trajet {
    pub rang: usize,
    pub de: usize,
    pub vers: usize,
    pub entree: i32,
}

impl Montage {
    /// Le plan, tel quel.
    pub fn entier(plan: &Plan) -> Self {
        let cle = |i: usize| 2 * (i as i32 + 1);
        Self {
            noeuds: plan.noeuds.iter().enumerate().map(|(i, n)| (OPNode { key: cle(i), ..n.op }, Some(i))).collect(),
            envois: plan
                .envois
                .iter()
                .enumerate()
                .map(|(rang, e)| Trajet { rang, de: e.de, vers: e.vers, entree: e.cle })
                .collect(),
        }
    }

    pub fn ajouter(&mut self, n: OPNode, rang: Option<usize>) -> usize {
        self.noeuds.push((n, rang));
        self.noeuds.len() - 1
    }
}

/// Le moteur, et tout ce qu'il regarde. Les listes ne changent plus : leurs adresses sont celles du tas.
pub struct Graphe {
    moteur: *mut Engine,
    bloc: usize,
    _plan: Arc<Plan>,
    _listes: Listes,
    _regie: Box<Regie>,
    _horloge: Arc<Horloge>,
}

unsafe impl Send for Graphe {}

/// Ce que le moteur rend à chacun de ses appels. Le fil d'abord : [`entrer`] ne lit que lui.
#[repr(C)]
struct Regie {
    fil: Fil,
    frequence: f64,
    voies: Vec<Voie>,
}

/// Un plugin à sa place (`hote/plugins.cpp`) ; le plan tient son instance et ses points. Le moteur ne l'appelle que d'un fil à la fois.
struct Voie {
    la: *mut c_void,
    lieu: Lieu,
}

impl Voie {
    fn de(b: &Branche, courbes: &[Courbe], frequence: f64) -> Self {
        let suite: Vec<CourbeDeVoie> = courbes
            .iter()
            .map(|c| CourbeDeVoie { rang: c.reglage, n: c.points.len() as i32, points: c.points.as_ptr() })
            .collect();
        let r = ReglageDeVoie {
            entree_db: b.entree_db,
            sortie_db: b.sortie_db,
            sec: b.sec,
            mouille: b.mouille,
            instrument: i32::from(b.instrument),
            repli: b.repli,
            courbes: suite.len() as i32,
            _rien: 0,
            suite: suite.as_ptr(),
            valeur: op_curve_value,
            frequence,
        };
        Self { la: unsafe { hote::hote_voie(b.quoi.quoi.ici(), &r) }, lieu: b.lieu.clone() }
    }
}

impl Drop for Voie {
    fn drop(&mut self) {
        unsafe { hote::hote_voie_fermer(self.la) };
    }
}

#[derive(Default)]
struct Listes {
    noeuds: Vec<OPNode>,
    envois: Vec<OPSend>,
    sources: Vec<OPSource>,
    courbes: Vec<Box<[OPCurve]>>,
    effets: Vec<Box<[OPFx]>>,
    comptes: Vec<Box<[i32]>>,
    passes: Vec<Box<[OPPass]>>,
    voies: Vec<Voie>,
    frequence: f64,
}

fn adresse<T>(v: &[T]) -> *const T {
    if v.is_empty() { ptr::null() } else { v.as_ptr() }
}

impl Listes {
    fn courbes<'a>(&mut self, c: impl IntoIterator<Item = &'a Courbe>) -> (*const OPCurve, i32) {
        let v: Box<[OPCurve]> =
            c.into_iter().map(|c| OPCurve { param: c.reglage, num: c.points.len() as i32, points: c.points.as_ptr() }).collect();
        let rendu = (adresse(&v), v.len() as i32);
        self.courbes.push(v);
        rendu
    }

    fn effets(&mut self, chaine: &[Effet]) -> (*const OPFx, i32) {
        let v: Box<[OPFx]> = chaine.iter().map(|e| self.effet(e)).collect();
        let rendu = (adresse(&v), v.len() as i32);
        self.effets.push(v);
        rendu
    }

    fn effet(&mut self, e: &Effet) -> OPFx {
        // Des nombres et des adresses : zéro est une valeur pour chacun.
        let mut f = OPFx { host: -1, key: e.cle, ..unsafe { std::mem::zeroed() } };
        if !matches!(e.sorte, Sorte::Plugin(_)) {
            (f.curves, f.num_curves) = self.courbes(&e.courbes);
        }
        match &e.sorte {
            Sorte::Gain(p) => {
                f.kind = EFFET_GAIN;
                f.p[..3].copy_from_slice(p);
            }
            Sorte::Compresseur(p) => (f.kind, f.p) = (EFFET_COMPRESSEUR, *p),
            Sorte::Canal(k) => (f.kind, f.id) = (EFFET_CANAL, *k),
            Sorte::Repere(r) => (f.kind, f.id) = (EFFET_REPERE, *r),
            Sorte::Plugin(b) => {
                (f.kind, f.id) = (if b.instrument { EFFET_INSTRUMENT } else { EFFET_PLUGIN }, self.voies.len() as i32);
                f.latency = b.quoi.fiche.latence;
                self.voies.push(Voie::de(b, &e.courbes, self.frequence));
                // Ses courbes sont à lui ; le moteur n'en sait que l'instant où elles se lisent : à la sortie.
                if !e.courbes.is_empty() {
                    let retard: Box<[i32]> = Box::new([f.latency]);
                    (f.lags, f.num_lags) = (retard.as_ptr(), 1);
                    self.comptes.push(retard);
                }
            }
            Sorte::Parallele(voies) => {
                // Les voies bout à bout, chacune de la longueur dite dans `counts`.
                let bout: Box<[OPFx]> = voies.iter().flatten().map(|e| self.effet(e)).collect();
                let comptes: Box<[i32]> = voies.iter().map(|v| v.len() as i32).collect();
                (f.kind, f.voices, f.counts) = (EFFET_PARALLELE, adresse(&bout), adresse(&comptes));
                f.num_voices = comptes.len() as i32;
                self.effets.push(bout);
                self.comptes.push(comptes);
            }
        }
        f.print = empreinte::effet(e, &f);
        let (q, [entree, sortie]) = (&e.ecoute, &e.ecoute.prises);
        f.ear_in = entree.as_ref().map_or(ptr::null_mut(), |p| p.oreille.adresse());
        if let Some(p) = sortie {
            f.meter = p.vu.adresse();
            if q.sortie.is_some() {
                (f.ear_out, f.ear_gain) = (p.oreille.adresse(), q.compense);
            }
        }
        f
    }

    fn noeud(&mut self, plan: &Plan, mut op: OPNode, rang: Option<usize>) -> OPNode {
        let Some(n) = rang.map(|i| &plan.noeuds[i]) else { return op };
        (op.curves, op.num_curves) = self.courbes(&n.courbes);
        (op.fx, op.num_fx) = self.effets(&n.effets);
        (op.warp, op.num_warp) = (adresse(&n.vitesse), n.vitesse.len() as i32);
        (op.folds, op.num_folds) = (adresse(&n.replis), n.replis.len() as i32);
        if let Some(p) = &n.partition {
            let premier = p.tours.first().map_or(&[][..], |t| &t.1);
            (op.midi, op.num_midi) = (adresse(premier), premier.len() as i32);
            if p.tours.len() > 1 {
                let un = |(de, m): &(f64, Arc<[_]>)| OPPass { at: *de, midi: m.as_ptr(), num: m.len() as i32, pad: 0 };
                let tours: Box<[OPPass]> = p.tours.iter().map(un).collect();
                (op.passes, op.num_passes) = (tours.as_ptr(), tours.len() as i32);
                self.passes.push(tours);
            }
        }
        // Le Main se lit avant son fader, un stem après le sien.
        (op.meter, op.meter_pre) = (n.metre.as_ref().map_or(ptr::null(), |m| m.adresse()), i32::from(op.kind == MAIN));
        op
    }

    fn de(plan: &Plan, m: &Montage, frequence: f64) -> Self {
        let mut l = Self { frequence, ..Self::default() };
        l.noeuds = m.noeuds.iter().map(|&(op, rang)| l.noeud(plan, op, rang)).collect();
        for &Trajet { rang, de, vers, entree } in &m.envois {
            let e = &plan.envois[rang];
            let (curve, _) = l.courbes(&e.courbe);
            let op = OPSend {
                from: de as i32,
                to: vers as i32,
                tap: e.prise,
                level_db: e.niveau,
                curve,
                mark: e.repere,
                bare: i32::from(e.nu),
                key: entree,
                _pad: 0,
                print: e.empreinte,
            };
            l.envois.push(op);
        }
        l.sources = plan.sons.iter().map(|s| s.source()).collect();
        l
    }
}

impl Graphe {
    pub fn monter(plan: &Arc<Plan>, m: &Montage, r: Reglages, horloge: &Arc<Horloge>) -> Self {
        let mut l = Listes::de(plan, m, r.frequence);
        let (mut sinc_len, mut sinc_inc) = (0, 0);
        let sinc = unsafe { op_sinc_table(i32::from(r.fin), &mut sinc_len, &mut sinc_inc) };
        let fil = Fil { periode: (!r.hors_temps).then_some(1000.0 * r.bloc as f64 / r.frequence) };
        let mut regie = Box::new(Regie { fil, frequence: r.frequence, voies: std::mem::take(&mut l.voies) });
        let c = OPConfig {
            sr: r.frequence,
            block: r.bloc as i32,
            workers: r.fils as i32,
            spin: TOURS,
            offline: i32::from(r.hors_temps),
            compat: 0,
            nodes: l.noeuds.as_ptr(),
            sends: adresse(&l.envois),
            sources: adresse(&l.sources),
            hosts: ptr::null(),
            num_nodes: l.noeuds.len() as i32,
            num_sends: l.envois.len() as i32,
            num_sources: l.sources.len() as i32,
            num_hosts: 0,
            sinc,
            sinc_len,
            sinc_inc,
            ctx: (&raw mut *regie).cast(),
            process: jouer,
            thread_start: entrer,
            thread_stop: sortir,
            ear: Some(entendre),
        };
        let moteur = unsafe {
            let m = moteur::api::op_create(&c);
            moteur::api::op_set_map(m, horloge.adresse());
            m
        };
        Self { moteur, bloc: r.bloc, _plan: plan.clone(), _listes: l, _regie: regie, _horloge: horloge.clone() }
    }

    /// Les blocs à faire tourner avant le premier utile.
    pub fn amorce(&self) -> i32 {
        unsafe { moteur::api::op_preroll(self.moteur) }
    }

    /// Demande au disque ce que `[de, de + n)` va lire, d'après `horloge` ou la sienne ; rend combien de pages manquent encore.
    pub fn demander(&self, horloge: Option<&Horloge>, de: i64, n: i64) -> i32 {
        unsafe { moteur::api::op_prefetch(self.moteur, horloge.map_or(ptr::null(), Horloge::adresse), de, n as i32) }
    }

    /// Le bloc à l'horloge `a`.
    pub fn bloc(&mut self, a: i64, g: &mut [f32], d: &mut [f32]) {
        assert!(g.len() >= self.bloc && d.len() >= self.bloc);
        unsafe { self.bloc_vers(a, g.as_mut_ptr(), d.as_mut_ptr()) };
    }

    /// # Safety
    /// `g` et `d` tiennent un bloc.
    pub unsafe fn bloc_vers(&mut self, a: i64, g: *mut f32, d: *mut f32) {
        unsafe { moteur::api::op_process(self.moteur, a, g, d, 0) };
    }

    /// Ce que le nœud `i` a donné au dernier bloc.
    ///
    /// # Safety
    /// `g` et `d` tiennent un bloc.
    pub unsafe fn sortie_vers(&mut self, i: usize, g: *mut f32, d: *mut f32) {
        unsafe { moteur::api::op_output(self.moteur, i as i32, g, d) };
    }

    /// L'avance à laquelle un nœud lit ce qui l'alimente.
    pub fn avance(&self, i: usize) -> i32 {
        unsafe { moteur::api::op_node_lead(self.moteur, i as i32) }
    }

    /// Le nœud `i` lit cet anneau si c'est une entrée, y dépose sa sortie sinon. Avant le premier bloc.
    pub fn brancher(&mut self, i: usize, a: &Arc<Anneau>) {
        unsafe { moteur::api::op_set_ring(self.moteur, i as i32, a.0) };
    }

    // Passer d'un état du projet au suivant, sans rien interrompre (`morph.rs`).

    /// D'avance, sur n'importe quel fil : ce qui change de `ancien` à celui-ci, et de quoi le faire sans rien réserver ensuite.
    ///
    /// # Safety
    /// `ancien` vit encore, et peut jouer ; celui-ci n'a pas commencé.
    pub unsafe fn preparer(&mut self, ancien: *const Self) {
        let mut deux_fois = 0;
        unsafe { moteur::api::op_morph_prepare(self.moteur, (*ancien).moteur, &mut deux_fois) };
    }

    /// Prend la suite de `ancien` à cette horloge, en s'amorçant de `amorce` blocs au plus. Rend l'horloge jusqu'à laquelle il s'en sert.
    ///
    /// # Safety
    /// Aucun des deux ne joue pendant ce temps ; `ancien` vit jusqu'à [`Self::lacher`].
    pub unsafe fn suivre(&mut self, ancien: *mut Self, horloge: i64, amorce: i32) -> i64 {
        unsafe { moteur::api::op_morph(self.moteur, (*ancien).moteur, horloge, amorce) }
    }

    /// Repartir ailleurs après un silence : ne reprend de l'ancien que ce qui ne tient pas à l'horloge.
    ///
    /// # Safety
    /// Aucun des deux ne joue pendant ce temps.
    pub unsafe fn heriter(&mut self, ancien: &Self) {
        unsafe { moteur::api::op_handoff(self.moteur, ancien.moteur) };
    }

    /// Ne se sert plus de l'ancien.
    pub fn lacher(&mut self) {
        unsafe { moteur::api::op_morph_end(self.moteur) };
    }
}

impl Drop for Graphe {
    fn drop(&mut self) {
        unsafe { moteur::api::op_destroy(self.moteur) };
    }
}

/// Ce qu'un moteur dépose pour un autre, rangé par horloge.
pub struct Anneau(*mut Ring);

unsafe impl Send for Anneau {}
unsafe impl Sync for Anneau {}

impl Anneau {
    pub fn de(longueur: usize) -> Arc<Self> {
        Arc::new(Self(moteur::api::op_ring_create(longueur as i32)))
    }

    /// Oublie tout à partir de cette horloge : ce sera refait.
    pub fn rembobiner(&self, horloge: i64) {
        unsafe { moteur::api::op_ring_rewind(self.0, horloge) };
    }

    /// Combien de fois on y a lu ce qui n'y était pas encore.
    pub fn manques(&self) -> u32 {
        unsafe { moteur::api::op_ring_missed(self.0) }
    }
}

impl Drop for Anneau {
    fn drop(&mut self) {
        unsafe { moteur::api::op_ring_destroy(self.0) };
    }
}

/// Un bloc d'un plugin, sur un fil audio. `tete` : celle de ce qui entre en lui.
#[allow(clippy::too_many_arguments)]
extern "C" fn jouer(
    regie: *mut c_void,
    k: i32,
    ch: *const *mut f32,
    cle: *const *const f32,
    n: i32,
    notes: *const OPMidi,
    n_notes: i32,
    pas: *const OPTick,
    n_pas: i32,
    tete: i64,
    joue: i32,
) {
    let regie = unsafe { &*regie.cast::<Regie>() };
    let v = &regie.voies[k as usize];
    let quand = v.lieu.moment(tete, regie.frequence, joue != 0);
    unsafe { hote::hote_voie_jouer(v.la, &quand, ch, cle, n, notes, n_notes, pas, n_pas) };
}
