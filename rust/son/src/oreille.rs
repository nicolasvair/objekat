//! Ce qu'on mesure autour d'un plugin pendant qu'il joue : la sonie de ce qui y entre et de ce qui en sort (le gain match, M-PLG-06), et le son qui
//! lui arrive vraiment. Rien ne se calcule tant que personne ne l'a demandé.
//!
//! Traduit de `OBJProbeMeasure.h` et `OBJLoudness.h`. Le fil du moteur écrit, un autre lit ; aucun n'attend.

use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::*};

/// Un pas de mesure, en secondes.
const PAS: f64 = 0.1;
/// 12,8 s de pas.
const ANNEAU: usize = 128;

/// Les deux filtres de la pondération K (BS.1770), à cette fréquence.
#[derive(Clone, Copy, Default)]
struct Filtres([[f64; 5]; 2]);

impl Filtres {
    fn a(frequence: f64) -> Self {
        let k = |f0: f64| (std::f64::consts::PI * f0 / frequence).tan();
        let plateau = {
            let (q, k) = (0.707_175_236_955_419_6, k(1_681.974_450_955_533));
            let haut = 10f64.powf(3.999_843_853_973_347 / 20.0);
            let milieu = haut.powf(0.499_666_774_154_541_6);
            let a0 = 1.0 + k / q + k * k;
            [
                (haut + milieu * k / q + k * k) / a0,
                2.0 * (k * k - haut) / a0,
                (haut - milieu * k / q + k * k) / a0,
                2.0 * (k * k - 1.0) / a0,
                (1.0 - k / q + k * k) / a0,
            ]
        };
        let passe_haut = {
            let (q, k) = (0.500_327_037_323_877_3, k(38.135_470_876_024_44));
            let a0 = 1.0 + k / q + k * k;
            [1.0, -2.0, 1.0, 2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0]
        };
        Self([plateau, passe_haut])
    }

    /// Ce que pèse ce bloc, les deux canaux ensemble.
    fn energie(&self, ch: [&[f32]; 2], z: &mut [[[f64; 2]; 2]; 2]) -> f64 {
        let mut somme = 0.0;
        for (x, z) in ch.into_iter().zip(z) {
            for v in x {
                let mut v = f64::from(*v);
                for ([b0, b1, b2, a1, a2], z) in self.0.iter().zip(z.iter_mut()) {
                    let y = b0 * v + z[0];
                    *z = [b1 * v - a1 * y + z[1], b2 * v - a2 * y];
                    v = y;
                }
                somme += v * v;
            }
        }
        somme
    }
}

fn lufs(energie: f64) -> f64 {
    -0.691 + 10.0 * energie.log10()
}

/// Ce que tient le fil qui joue.
#[derive(Default)]
struct Calcul {
    filtres: Filtres,
    avant: [[[f64; 2]; 2]; 2],
    apres: [[[f64; 2]; 2]; 2],
    energies: [f64; 2],
    remplis: usize,
    reprise: u32,
    /// Ce bloc-ci compte.
    compte: bool,
}

struct Anneau {
    pas: [[AtomicU64; 2]; ANNEAU],
    calcul: UnsafeCell<Calcul>,
}

#[derive(Default)]
pub struct Oreille {
    frequence: f64,
    mesure: AtomicBool,
    /// L'interrupteur du plugin lui-même le contourne.
    contourne: AtomicBool,
    /// Change quand une mesure commence : ce qui précède s'oublie.
    reprise: AtomicU32,
    /// Combien de pas écrits.
    ecrits: AtomicU64,
    /// Aucun tant que rien n'a été demandé.
    anneau: OnceLock<Box<Anneau>>,
    guette: AtomicBool,
    blocs: AtomicU64,
    /// Crête à gauche, à droite, et le plus grand écart entre les deux.
    cretes: [AtomicU32; 3],
}

// Le moteur n'appelle un plugin que d'un fil à la fois : `calcul` n'a jamais deux mains.
unsafe impl Send for Oreille {}
unsafe impl Sync for Oreille {}

/// La sonie des dernières secondes jouées.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Sonie {
    /// Les pas au-dessus du seuil.
    pub pas: usize,
    /// Tous ceux jamais mesurés.
    pub total: u64,
    pub entree: f64,
    pub sortie: f64,
}

/// Le son arrivé à un plugin depuis qu'on le guette.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Arrive {
    pub blocs: u64,
    pub gauche: f32,
    pub droite: f32,
    pub ecart: f32,
}

impl Oreille {
    pub(crate) fn neuve(frequence: f64) -> Self {
        Self { frequence, ..Default::default() }
    }

    pub(crate) fn adresse(&self) -> *mut c_void {
        (&raw const *self).cast_mut().cast()
    }

    pub(crate) fn sert(&self) -> bool {
        self.mesure.load(Relaxed) || self.guette.load(Relaxed)
    }

    pub(crate) fn mesurer(&self, oui: bool) {
        if oui && !self.mesure.load(Relaxed) {
            self.anneau.get_or_init(|| {
                Box::new(Anneau { pas: std::array::from_fn(|_| Default::default()), calcul: UnsafeCell::default() })
            });
            self.reprise.fetch_add(1, Relaxed);
        }
        self.mesure.store(oui, Release);
    }

    pub(crate) fn guetter(&self, oui: bool) {
        self.guette.store(oui, Relaxed);
    }

    pub(crate) fn recommencer_le_guet(&self) {
        self.cretes.iter().for_each(|c| c.store(0, Relaxed));
        self.blocs.store(0, Relaxed);
    }

    pub(crate) fn contourner(&self, oui: bool) {
        self.contourne.store(oui, Relaxed);
    }

    pub(crate) fn sonie(&self, secondes: f64) -> Option<Sonie> {
        let a = self.anneau.get()?;
        let total = self.ecrits.load(Acquire);
        let voulus = (secondes / PAS).round().clamp(1.0, (ANNEAU - 8) as f64) as u64;
        let seuil = 10f64.powf((-70.0 + 0.691) / 10.0); // un silence ne dit rien d'un gain
        let (mut pas, mut e, mut s) = (0, 0.0, 0.0);
        for i in total.saturating_sub(voulus)..total {
            let [entree, sortie] = &a.pas[i as usize % ANNEAU];
            let entree = f64::from_bits(entree.load(Relaxed));
            if entree > seuil {
                (pas, e, s) = (pas + 1, e + entree, s + f64::from_bits(sortie.load(Relaxed)));
            }
        }
        let dire = |e: f64| if pas > 0 { lufs(e / pas as f64) } else { f64::NEG_INFINITY };
        Some(Sonie { pas, total, entree: dire(e), sortie: dire(s) })
    }

    pub(crate) fn arrive(&self) -> Arrive {
        let [gauche, droite, ecart] = [0, 1, 2].map(|k| f32::from_bits(self.cretes[k].load(Relaxed)));
        Arrive { blocs: self.blocs.load(Relaxed), gauche, droite, ecart }
    }

    /// Ce qui va entrer, avant son gain d'entrée.
    fn avant(&self, ch: [&[f32]; 2]) {
        if self.guette.load(Relaxed) {
            let mut c = [0.0f32; 3];
            for (g, d) in ch[0].iter().zip(ch[1]) {
                c = [c[0].max(g.abs()), c[1].max(d.abs()), c[2].max((g - d).abs())];
            }
            self.cretes.iter().zip(c).for_each(|(la, c)| _ = la.fetch_max(c.to_bits(), Relaxed)); // positifs : leurs bits se comparent
            self.blocs.fetch_add(1, Relaxed);
        }
        let Some(a) = self.anneau.get() else { return };
        let c = unsafe { &mut *a.calcul.get() };
        c.compte = self.mesure.load(Acquire) && !self.contourne.load(Relaxed) && self.frequence >= 8000.0;
        if !c.compte {
            return;
        }
        let reprise = self.reprise.load(Relaxed);
        if reprise != c.reprise {
            *c = Calcul { filtres: Filtres::a(self.frequence), reprise, compte: true, ..Default::default() };
        }
        c.energies[0] += c.filtres.energie(ch, &mut c.avant);
    }

    /// Ce qui en est sorti. `gain` : la compensation déjà dedans, qui ne doit pas compter.
    fn apres(&self, ch: [&[f32]; 2], gain: f32) {
        let Some(a) = self.anneau.get() else { return };
        let c = unsafe { &mut *a.calcul.get() };
        if !c.compte {
            return;
        }
        let gain = f64::from(gain);
        c.energies[1] += c.filtres.energie(ch, &mut c.apres) / (gain * gain);
        c.remplis += ch[0].len();
        if c.remplis as f64 >= (self.frequence * PAS + 0.5).floor() {
            let n = self.ecrits.load(Relaxed);
            for (la, e) in a.pas[n as usize % ANNEAU].iter().zip(c.energies) {
                la.store((e / c.remplis as f64).to_bits(), Relaxed);
            }
            self.ecrits.store(n + 1, Release);
            (c.energies, c.remplis) = ([0.0; 2], 0);
        }
    }
}

/// Le moteur l'appelle sur le fil qui joue le plugin.
pub(crate) unsafe extern "C" fn entendre(o: *mut c_void, apres: i32, gain: f32, ch: *const *const f32, n: i32) {
    let o = unsafe { &*o.cast_const().cast::<Oreille>() };
    let ch = [0, 1].map(|k| unsafe { std::slice::from_raw_parts(*ch.add(k), n as usize) });
    if apres == 0 { o.avant(ch) } else { o.apres(ch, gain) }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// BS.1770 : un sinus de 997 Hz à pleine échelle sur un canal pèse −3,01 LUFS.
    #[test]
    fn a_full_scale_sine_reads_what_the_standard_says() {
        let o = Oreille::neuve(48_000.0);
        let sinus: Vec<f32> = (0..96_000).map(|i| (i as f64 * 997.0 * std::f64::consts::TAU / 48_000.0).sin() as f32).collect();
        let jouer = |gain: f32| {
            for b in sinus.chunks(480) {
                let (muet, fort) = (vec![0.0; b.len()], b.iter().map(|x| x * gain).collect::<Vec<_>>());
                o.avant([b, &muet]);
                o.apres([&fort, &muet], 2.0);
            }
        };
        jouer(1.0);
        assert_eq!(o.sonie(5.0), None, "nothing is measured unasked");
        o.mesurer(true);
        jouer(1.0);
        let l = o.sonie(1.0).unwrap();
        assert!((l.pas, l.total) == (10, 20) && (l.entree + 3.01).abs() < 0.01 && (l.sortie + 9.03).abs() < 0.01, "{l:?}");
        o.contourner(true);
        jouer(1.0);
        assert_eq!(o.sonie(1.0), Some(l));
        o.guetter(true);
        jouer(1.0);
        let a = o.arrive();
        assert!(a.blocs == 200 && a.gauche > 0.99 && a.droite == 0.0 && a.ecart == a.gauche);
    }
}
