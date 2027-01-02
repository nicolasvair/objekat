//! L'empreinte de ce qui se joue : pareille d'un état du projet au suivant, rien n'a changé là et le son continue. Ce qui glisse d'une
//! valeur à l'autre (gain, pan, niveau d'un envoi) n'y entre pas.

use crate::effets::{Effet, Sorte};
use crate::plan::{AU_REPERE, CLIP, ENVOI, Plan};
use moteur::api::OPFx;
use std::hash::{Hash, Hasher};
use std::sync::Arc;

/// FNV-1a.
struct Empreinte(u64);

impl Default for Empreinte {
    fn default() -> Self {
        Self(0xcbf2_9ce4_8422_2325)
    }
}

impl Hasher for Empreinte {
    fn finish(&self) -> u64 {
        self.0
    }
    fn write(&mut self, octets: &[u8]) {
        octets.iter().for_each(|o| self.0 = (self.0 ^ u64::from(*o)).wrapping_mul(0x100_0000_01b3));
    }
}

impl Empreinte {
    fn mettre(&mut self, x: impl Hash) -> &mut Self {
        x.hash(self);
        self
    }

    fn nombres<const N: usize>(&mut self, v: [f64; N]) -> &mut Self {
        self.mettre(v.map(f64::to_bits))
    }
}

/// Un plugin est son instance, quels que soient ses réglages ; un compresseur réglé autrement en est un autre ; un parallèle vaut ce que valent ses voies. `f` : lui, tel que le moteur le reçoit.
pub fn effet(e: &Effet, f: &OPFx) -> u64 {
    if let Sorte::Plugin(b) = &e.sorte {
        return 1 + b.quoi.quoi.serie;
    }
    let mut h = Empreinte::default();
    h.mettre(f.kind);
    match &e.sorte {
        Sorte::Canal(_) => _ = h.mettre(f.id),
        Sorte::Compresseur(p) if e.courbes.is_empty() => _ = h.mettre(p.map(f32::to_bits)),
        Sorte::Parallele(voies) => {
            let mut suite = 0;
            for v in voies {
                h.mettre(v.len());
                v.iter().for_each(|_| {
                    h.mettre(unsafe { (*f.voices.add(suite)).print });
                    suite += 1;
                });
            }
        }
        _ => {}
    }
    h.finish()
}

fn noeud(plan: &Plan, i: usize) -> u64 {
    let (n, mut h) = (&plan.noeuds[i], Empreinte::default());
    let op = &n.op;
    match op.kind {
        // Un fichier relu est un autre son, à une autre adresse : les deux vivent pendant le raccord.
        CLIP => _ = h.mettre(Arc::as_ptr(&plan.sons[op.source as usize]) as usize),
        ENVOI => _ = h.mettre(op.source),
        _ => {}
    }
    h.mettre((op.kind, op.muted, op.channels, op.reversed, op.curve_in, op.curve_out));
    h.nombres([op.start, op.duration, op.offset, op.speed, op.loop_in, op.loop_out, op.fade_in, op.fade_out]);
    h.nombres([op.bend_in.into(), op.bend_out.into()]);
    let messages = n.partition.iter().flat_map(|p| &p.tours);
    for (k, (de, m)) in messages.enumerate() {
        h.mettre((k, if k == 0 { 0 } else { de.to_bits() }, m.len()));
        m.iter().for_each(|m| _ = h.mettre((m.t.to_bits(), m.b)));
    }
    h.mettre((n.vitesse.len(), n.courbes.len()));
    n.vitesse.iter().for_each(|k| _ = h.nombres([k.t, k.st]));
    // Un groupe qui ne le coupe ni ne le boucle ne change rien à ce qu'il joue.
    let fin = op.start + op.duration;
    for r in n.replis.iter().filter(|r| r.loop_out > r.loop_in || r.start > op.start || r.end < fin) {
        h.nombres([r.start, r.end, r.loop_in, r.loop_out]);
    }
    for c in &n.courbes {
        h.mettre((c.reglage, c.points.len()));
        c.points.iter().for_each(|p| _ = h.nombres([p.t, p.v.into(), p.c.into()]));
    }
    h.finish()
}

pub fn poser(plan: &mut Plan) {
    for i in 0..plan.noeuds.len() {
        plan.noeuds[i].op.print = noeud(plan, i);
    }
    for k in 0..plan.envois.len() {
        let e = &plan.envois[k];
        let reperes = plan.noeuds[e.de].effets.iter().filter_map(|f| if let Sorte::Repere(r) = f.sorte { Some(r) } else { None });
        let rang = if e.prise == AU_REPERE { reperes.take_while(|r| *r != e.repere).count() } else { 0 };
        let mut h = Empreinte::default();
        h.mettre((plan.noeuds[e.vers].nom, e.prise, rang, e.nu));
        if e.cle > 0 {
            h.mettre(plan.noeuds[e.de].nom);
        }
        plan.envois[k].empreinte = h.finish();
    }
}
