//! Le solo : ce qu'on écoute seul (M-MIX-30 à 35). Il n'est ni enregistré ni annulable, et le document ne le connaît pas ; ce qu'il fait
//! entendre est posé sur la copie que le moteur reçoit.

use objekat_modele::objet::Envoi;
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

type Ids = HashSet<Id>;

/// Ce qui est en solo : gardé, et le temps d'une touche tenue. Les deux s'ajoutent.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Solo {
    objets: Ids,
    stems: Ids,
    /// Le solo tenu ; vide, il fait le silence.
    tenu: Option<Ids>,
    stems_tenus: Ids,
    /// La touche est enfoncée.
    pub touche: bool,
}

fn basculer(ids: &mut Ids, id: Id) {
    if !ids.remove(&id) {
        ids.insert(id);
    }
}

impl Solo {
    /// Rien à écouter seul, même pas un objet supprimé qu'annuler ramènerait.
    pub fn rien(&self) -> bool {
        self.objets.is_empty() && self.stems.is_empty() && self.tenu.is_none()
    }

    pub fn garder(&mut self, id: Id, oui: bool) {
        if oui {
            self.objets.insert(id);
        } else if self.objets.remove(&id)
            && let Some(t) = &mut self.tenu
            && t.remove(&id)
            && t.is_empty()
            && self.stems_tenus.is_empty()
        {
            self.tenu = None;
        }
    }

    pub fn tenir(&mut self, pris: Ids) {
        self.touche = true;
        if !pris.is_empty() {
            self.tenu = Some(pris);
        }
    }

    pub fn relacher(&mut self) {
        (self.touche, self.tenu, self.stems_tenus) = (false, None, Ids::new());
    }

    /// Un clic, touche tenue.
    pub fn cliquer(&mut self, id: Id) {
        let tenu = self.tenu.get_or_insert_default();
        if self.objets.remove(&id) {
            tenu.remove(&id);
        } else {
            basculer(tenu, id);
        }
        self.reste_tenu();
    }

    pub fn stem(&mut self, id: Id) {
        if !self.touche {
            return basculer(&mut self.stems, id);
        }
        if self.stems.remove(&id) {
            self.stems_tenus.remove(&id);
        } else {
            basculer(&mut self.stems_tenus, id);
        }
        self.reste_tenu();
    }

    fn reste_tenu(&mut self) {
        let garde = self.touche || !self.stems_tenus.is_empty() || self.tenu.as_ref().is_some_and(|t| !t.is_empty());
        self.tenu = garde.then(|| self.tenu.take().unwrap_or_default());
    }

    /// Un objet coupé laisse ses morceaux en solo (M-MIX-33).
    pub fn heriter(&mut self, morceaux: &[(Id, Id)]) {
        for (de, vers) in morceaux {
            for pris in [Some(&mut self.objets), self.tenu.as_mut()].into_iter().flatten() {
                if pris.contains(de) {
                    pris.insert(*vers);
                }
            }
        }
    }
}

/// Un élément du projet, ses groupes avant lui.
struct Rang<'a> {
    objet: &'a Objet,
    parent: Option<usize>,
    stem: Id,
}

struct Arbre<'a> {
    rangs: Vec<Rang<'a>>,
    ou: HashMap<Id, usize>,
}

impl<'a> Arbre<'a> {
    fn de(doc: &'a Document, main: Id) -> Self {
        fn ajouter<'a>(liste: &'a [Arc<Objet>], parent: Option<usize>, stem: Option<Id>, main: Id, a: &mut Arbre<'a>) {
            for o in liste {
                let (moi, stem) = (a.rangs.len(), stem.or(o.stem_id).unwrap_or(main));
                a.ou.entry(o.id).or_insert(moi);
                a.rangs.push(Rang { objet: o, parent, stem });
                ajouter(o.enfants(), Some(moi), Some(stem), main, a);
            }
        }
        let mut a = Self { rangs: vec![], ou: HashMap::new() };
        ajouter(&doc.items, None, None, main, &mut a);
        a
    }

    /// Les groupes qui le contiennent, du plus proche au plus grand.
    fn au_dessus(&self, i: usize) -> impl Iterator<Item = usize> {
        std::iter::successors(self.rangs[i].parent, |p| self.rangs[*p].parent)
    }

    fn de_proche_en_haut(&self, id: Id) -> impl Iterator<Item = usize> {
        self.ou.get(&id).into_iter().flat_map(|i| self.au_dessus(*i))
    }
}

/// Ce que le solo fait entendre de ce document.
pub struct Ecoute {
    /// Un solo agit.
    pub actif: bool,
    pub gardes: Ids,
    pub stems: Ids,
    pub tenus: Option<Ids>,
    pub stems_tenus: Ids,
    pub entendus: Ids,
    /// Les groupes et les aux dont la fenêtre ne coupe plus.
    pub ouverts: Ids,
    /// Entendus par leurs seuls envois : leur son direct est coupé, au bout de leur chaîne.
    pub sans_direct: Ids,
    /// Tous ceux que le mute, ou le solo des autres, réduit au silence.
    silencieux: Ids,
    /// Les envois coupés, par émetteur et aux.
    coupes: HashSet<(Id, Id)>,
    /// Ceux qu'un groupe muet contient : ils ne donnent plus leur clé.
    pub sous_un_muet: Ids,
}

fn part(e: &Envoi) -> bool {
    e.enabled && e.level_db > crate::routes::SILENCE
}

/// Un envoi pris avant le fader : le silence de l'émetteur ne le coupe pas tout seul.
fn avant_le_fader(o: &Objet, e: &Envoi) -> bool {
    let repere = o.plugins.iter().any(|p| p.send_marker.as_ref().is_some_and(|m| m.aux_id == e.aux_id));
    repere || e.tap != objekat_modele::objet::Depart::Fin || !e.follows_mix.unwrap_or(true) || !e.plugins.is_empty()
}

impl Ecoute {
    /// `refuses` : les envois que les règles gardent muets ([`crate::routes::refuses`]).
    pub fn de(doc: &Document, solo: &Solo, refuses: &HashSet<(Id, Id)>) -> Self {
        let main = doc.stems.iter().rfind(|s| s.name == "Main").map_or(Id([0; 16]), |s| s.id);
        let a = Arbre::de(doc, main);
        let existe = |ids: &Ids| ids.iter().copied().filter(|i| a.ou.contains_key(i)).collect::<Ids>();
        let (gardes, tenus) = (existe(&solo.objets), solo.tenu.as_ref().map(existe));
        let stems: Ids = doc.stems.iter().map(|s| s.id).filter(|i| solo.stems.contains(i)).collect();
        let actif = !gardes.is_empty() || !stems.is_empty() || tenus.is_some();
        let mut e = Self {
            actif,
            stems,
            stems_tenus: solo.stems_tenus.clone(),
            entendus: Ids::new(),
            ouverts: Ids::new(),
            sans_direct: Ids::new(),
            silencieux: Ids::new(),
            coupes: HashSet::new(),
            sous_un_muet: Ids::new(),
            gardes,
            tenus,
        };
        if !actif {
            return e;
        }
        let racines: Ids = e.gardes.iter().chain(e.tenus.iter().flatten()).copied().collect();
        let passe = |o: &Objet, s: &Envoi| part(s) && !refuses.contains(&(o.id, s.aux_id));
        e.entendre(&a, &racines, &passe);

        let chemin: Ids = racines.iter().flat_map(|i| a.de_proche_en_haut(*i)).map(|g| a.rangs[g].objet.id).collect();
        let (nourris, bouts, zone) = e.par_ses_envois(&a, &racines, &passe);
        e.sans_direct = bouts;

        let muets: Ids = doc.stems.iter().filter(|s| s.muted && s.id != main).map(|s| s.id).collect();
        let direct = |o: &Objet| racines.contains(&o.id) || chemin.contains(&o.id);
        let muet = |r: &Rang| !direct(r.objet) && (r.objet.is_muted || muets.contains(&r.stem));
        let tait = |r: &Rang| muet(r) || (!direct(r.objet) && !e.entendus.contains(&r.objet.id) && !zone.contains(&r.objet.id));
        let (mut ouverts, mut sous) = (vec![false; a.rangs.len()], vec![false; a.rangs.len()]);
        for (i, r) in a.rangs.iter().enumerate() {
            let o = r.objet;
            sous[i] = r.parent.is_some_and(|p| sous[p] || muet(&a.rangs[p]));
            if sous[i] {
                e.sous_un_muet.insert(o.id);
            }
            ouverts[i] = !o.is_infinite
                && match &o.kind {
                    Genre::Groupe(_) => chemin.contains(&o.id) && !o.loop_enabled,
                    Genre::Aux(_) => r.parent.is_some_and(|p| ouverts[p]),
                    _ => false,
                };
            if ouverts[i] {
                e.ouverts.insert(o.id);
            }
            if tait(r) {
                e.silencieux.insert(o.id);
            }
            let la = zone.contains(&o.id);
            for s in o.sends.iter().filter(|s| s.enabled) {
                // Un groupe réduit au silence coupe aussi ce que son contenu envoie dehors ; celui que le solo écarte seulement, non.
                let par_un_groupe = || {
                    let avec_l_aux: HashSet<usize> = a.de_proche_en_haut(s.aux_id).collect();
                    a.au_dessus(i).any(|g| {
                        let g_tait = if la { muet(&a.rangs[g]) } else { tait(&a.rangs[g]) };
                        g_tait && !avec_l_aux.contains(&g)
                    })
                };
                if (la && !nourris.contains(&s.aux_id)) || (avant_le_fader(o, s) && tait(r)) || par_un_groupe() {
                    e.coupes.insert((o.id, s.aux_id));
                }
            }
        }
        e
    }

    /// Ce qui est en solo, ce qu'il contient, ses groupes, et les aux qu'il alimente, de proche en proche (M-MIX-31).
    fn entendre(&mut self, a: &Arbre, racines: &Ids, passe: &impl Fn(&Objet, &Envoi) -> bool) {
        let mut vus = vec![false; a.rangs.len()];
        let mut a_voir = vec![];
        for (i, r) in a.rangs.iter().enumerate().filter(|(_, r)| !r.objet.est_groupe()) {
            let par_son_stem = self.stems.contains(&r.stem) || self.stems_tenus.contains(&r.stem);
            if par_son_stem || racines.contains(&r.objet.id) || a.au_dessus(i).any(|g| racines.contains(&a.rangs[g].objet.id)) {
                a_voir.push(i);
            }
        }
        while let Some(i) = a_voir.pop() {
            if std::mem::replace(&mut vus[i], true) {
                continue;
            }
            let o = a.rangs[i].objet;
            self.entendus.insert(o.id);
            a_voir.extend(a.rangs[i].parent);
            a_voir.extend(o.sends.iter().filter(|s| passe(o, s)).filter_map(|s| a.ou.get(&s.aux_id)));
        }
    }

    /// Un aux en solo fait entendre ce qu'on lui envoie, et rien d'autre de ceux qui l'alimentent (M-MIX-32). Rend les aux de la chaîne,
    /// les émetteurs les plus hauts, et tout ce qu'ils contiennent.
    fn par_ses_envois(&self, a: &Arbre, racines: &Ids, passe: &impl Fn(&Objet, &Envoi) -> bool) -> (Ids, Ids, Ids) {
        let mut nourris: Ids =
            a.rangs.iter().map(|r| r.objet).filter(|o| o.est_aux() && racines.contains(&o.id)).map(|o| o.id).collect();
        let mut emetteurs = Ids::new();
        if nourris.is_empty() {
            return Default::default();
        }
        loop {
            let avant = nourris.len();
            for o in a.rangs.iter().map(|r| r.objet).filter(|o| !self.entendus.contains(&o.id)) {
                if o.sends.iter().any(|s| nourris.contains(&s.aux_id) && passe(o, s)) {
                    emetteurs.insert(o.id);
                    if o.est_aux() {
                        nourris.insert(o.id);
                    }
                }
            }
            if nourris.len() == avant {
                break;
            }
        }
        let mut dedans = vec![false; a.rangs.len()];
        let (mut bouts, mut zone) = (Ids::new(), Ids::new());
        for (i, r) in a.rangs.iter().enumerate() {
            let (sous, emet) = (r.parent.is_some_and(|p| dedans[p]), emetteurs.contains(&r.objet.id));
            dedans[i] = sous || emet;
            if dedans[i] {
                zone.insert(r.objet.id);
            }
            if emet && !sous {
                bouts.insert(r.objet.id);
            }
        }
        (nourris, bouts, zone)
    }

    /// Ce que le moteur doit jouer : chaque silence posé sur son objet, et les envois coupés ajoutés aux refusés.
    pub fn poser(&self, doc: &mut Document, refuses: &mut HashSet<(Id, Id)>) {
        if !self.actif {
            return;
        }
        fn refaire(liste: &mut [Arc<Objet>], e: &Ecoute) {
            for o in liste {
                let (tait, ouvre) = (e.silencieux.contains(&o.id), e.ouverts.contains(&o.id));
                if tait == o.is_muted && !ouvre && !o.est_groupe() {
                    continue;
                }
                let o = Arc::make_mut(o);
                o.is_muted = tait;
                if ouvre {
                    // Un bus sans bords compte ses courbes depuis le zéro du projet.
                    let debut = o.start_time;
                    o.automation.iter_mut().for_each(|c| c.points.iter_mut().for_each(|p| p.t += debut));
                    (o.is_infinite, o.fade_in, o.fade_out) = (true, 0.0, 0.0);
                }
                if let Genre::Groupe(g) = &mut o.kind {
                    refaire(&mut g.children, e);
                }
            }
        }
        refaire(&mut doc.items, self);
        // Le mute d'un stem est déjà sur chacun de ses objets.
        doc.stems.iter_mut().filter(|s| s.name != "Main").for_each(|s| s.muted = false);
        refuses.extend(&self.coupes);
    }
}
