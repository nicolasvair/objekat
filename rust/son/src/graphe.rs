//! Un plan monté dans le moteur : ses listes mises bout à bout, avec les adresses que le moteur attend.

use crate::effets::{Effet, Sorte};
use crate::hote::op_sinc_table;
use crate::plan::{Courbe, Noeud, Plan};
use moteur::api::{Engine, Map, OPConfig, OPCurve, OPFx, OPMidi, OPNode, OPSend, OPSource, OPTick};
use std::ffi::c_void;
use std::ptr;
use std::sync::Arc;

const EFFET_COMPRESSEUR: i32 = 1;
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
    /// Un rendu : il attend ce qui manque, et prend le filtre le plus fin.
    pub hors_temps: bool,
}

/// Le moteur, et tout ce qu'il regarde. Les listes ne changent plus : leurs adresses sont celles du tas.
pub struct Graphe {
    moteur: *mut Engine,
    bloc: usize,
    plan: Arc<Plan>,
    _listes: Listes,
}

unsafe impl Send for Graphe {}

#[derive(Default)]
struct Listes {
    noeuds: Vec<OPNode>,
    envois: Vec<OPSend>,
    sources: Vec<OPSource>,
    courbes: Vec<Box<[OPCurve]>>,
    effets: Vec<Box<[OPFx]>>,
    comptes: Vec<Box<[i32]>>,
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
        let mut f = OPFx { host: -1, ..unsafe { std::mem::zeroed() } };
        (f.curves, f.num_curves) = self.courbes(&e.courbes);
        match &e.sorte {
            Sorte::Gain(p) => {
                f.kind = EFFET_GAIN;
                f.p[..3].copy_from_slice(p);
            }
            Sorte::Compresseur(p) => (f.kind, f.p) = (EFFET_COMPRESSEUR, *p),
            Sorte::Canal(k) => (f.kind, f.id) = (EFFET_CANAL, *k),
            Sorte::Repere(r) => (f.kind, f.id) = (EFFET_REPERE, *r),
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
        f
    }

    fn noeud(&mut self, rang: usize, n: &Noeud) -> OPNode {
        let mut op = n.op;
        (op.curves, op.num_curves) = self.courbes(&n.courbes);
        (op.fx, op.num_fx) = self.effets(&n.effets);
        (op.warp, op.num_warp) = (adresse(&n.vitesse), n.vitesse.len() as i32);
        (op.folds, op.num_folds) = (adresse(&n.replis), n.replis.len() as i32);
        op.key = 2 * (rang as i32 + 1);
        op
    }

    fn de(plan: &Plan) -> Self {
        let mut l = Self::default();
        l.noeuds = plan.noeuds.iter().enumerate().map(|(i, n)| l.noeud(i, n)).collect();
        for e in &plan.envois {
            let (curve, _) = l.courbes(&e.courbe);
            let (from, to) = (e.de as i32, e.vers as i32);
            let op = OPSend {
                from,
                to,
                tap: e.prise,
                level_db: e.niveau,
                curve,
                mark: e.repere,
                bare: i32::from(e.nu),
                key: 0,
                _pad: 0,
                print: 0,
            };
            l.envois.push(op);
        }
        l.sources = plan.sons.iter().map(|s| s.source()).collect();
        l
    }
}

impl Graphe {
    /// # Safety
    /// `horloge` vit plus longtemps que le graphe.
    pub unsafe fn monter(plan: Arc<Plan>, r: Reglages, horloge: *const Map) -> Self {
        let l = Listes::de(&plan);
        let (mut sinc_len, mut sinc_inc) = (0, 0);
        let sinc = unsafe { op_sinc_table(i32::from(r.hors_temps), &mut sinc_len, &mut sinc_inc) };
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
            ctx: ptr::null_mut(),
            process: sans_plugin,
            thread_start: entrer,
            thread_stop: sortir,
            ear: None,
        };
        let moteur = unsafe {
            let m = moteur::api::op_create(&c);
            moteur::api::op_set_map(m, horloge);
            m
        };
        Self { moteur, bloc: r.bloc, plan, _listes: l }
    }

    pub fn plan(&self) -> &Plan {
        &self.plan
    }

    /// Les blocs à faire tourner avant le premier utile.
    pub fn amorce(&self) -> i32 {
        unsafe { moteur::api::op_preroll(self.moteur) }
    }

    /// Demande au disque ce que `[de, de + n)` va lire ; rend combien de pages manquent encore.
    pub fn demander(&self, de: i64, n: i32) -> i32 {
        unsafe { moteur::api::op_prefetch(self.moteur, ptr::null(), de, n) }
    }

    /// Le bloc à l'horloge `a`.
    pub fn bloc(&mut self, a: i64, g: &mut [f32], d: &mut [f32]) {
        assert!(g.len() >= self.bloc && d.len() >= self.bloc);
        unsafe { moteur::api::op_process(self.moteur, a, g.as_mut_ptr(), d.as_mut_ptr(), 0) };
    }
}

impl Drop for Graphe {
    fn drop(&mut self) {
        unsafe { moteur::api::op_destroy(self.moteur) };
    }
}

#[allow(clippy::too_many_arguments)]
extern "C" fn sans_plugin(
    _: *mut c_void,
    _: i32,
    _: *const *mut f32,
    _: *const *const f32,
    _: i32,
    _: *const OPMidi,
    _: i32,
    _: *const OPTick,
    _: i32,
    _: i64,
    _: i32,
) {
}

/// En entrant dans un fil audio : les nombres minuscules deviennent zéro, ils coûteraient cent fois plus cher.
pub extern "C" fn entrer(_: *mut c_void, _: i32) {
    #[cfg(target_arch = "aarch64")]
    unsafe {
        let mut mots: u64;
        std::arch::asm!("mrs {}, fpcr", out(reg) mots);
        mots |= 1 << 24;
        std::arch::asm!("msr fpcr, {}", in(reg) mots);
    }
    #[cfg(target_arch = "x86_64")]
    unsafe {
        let mut mots = 0u32;
        std::arch::asm!("stmxcsr [{}]", in(reg) &mut mots);
        mots |= 0x8040;
        std::arch::asm!("ldmxcsr [{}]", in(reg) &mots);
    }
}

extern "C" fn sortir(_: *mut c_void, _: i32) {}
