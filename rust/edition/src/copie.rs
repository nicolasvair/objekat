//! Copier un objet (M-EDI-24, M-LIE-04) : des identifiants neufs partout, et ses plugins liés, copiés ou laissés.

use crate::arbre::{chemin, modifier};
use crate::{Ids, reglages, tempo};
use objekat_modele::courbes::{Cible, Commentaire, Parametre};
use objekat_modele::json::Liste;
use objekat_modele::midi::Sequence;
use objekat_modele::montre::Mots;
use objekat_modele::objet::{Bac, Lien, Plugin};
use objekat_modele::tempo::Cadre;
use objekat_modele::{Document, Genre, Id, Objet, anciens};
use std::collections::HashMap;
use std::sync::Arc;

/// Ce que devient chaque identifiant dans la copie.
pub type Paires = HashMap<Id, Id>;

/// Ce que deviennent les plugins d'une copie. Un FX link déjà là reste partagé, sauf avec `Rien`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Choix {
    /// Un FX link, partagé avec l'original.
    #[default]
    Lier,
    /// Les mêmes réglages, à elle.
    Copier,
    /// Aucun ; les étages de gain restent, c'est son niveau.
    Rien,
    /// Les plugins de l'original eux-mêmes : la copie attend d'être posée, et les renouvellera (presse-papiers).
    Garder,
}

/// Un geste en cours : le document qu'il change, et ce qu'il doit encore à ses originaux.
pub struct Atelier<'a> {
    pub doc: Document,
    pub ids: Ids<'a>,
    pub mots: &'a Mots,
    pub choix: Choix,
    /// Ce qu'une coupe a donné : l'objet, et son morceau droit.
    pub morceaux: Vec<(Id, Id)>,
    attente: Vec<Attente>,
    aux_partis: bool,
}

/// Une série de plugins mise dans un FX link par sa première copie. L'original y entre à la fin du geste, avec ses identifiants.
struct Attente {
    objet: Id,
    lien: Id,
    nom: String,
    serie: Vec<Id>,
    definitions: Paires,
}

impl<'a> Atelier<'a> {
    pub fn new(doc: &Document, ids: Ids<'a>, mots: &'a Mots) -> Self {
        Self { doc: doc.clone(), ids, mots, choix: Choix::Lier, morceaux: vec![], attente: vec![], aux_partis: false }
    }

    /// Le geste fini.
    pub fn finir(mut self) -> Document {
        for a in std::mem::take(&mut self.attente) {
            let id = (self.ids)();
            modifier(&mut self.doc, a.objet, |o| a.adopter(&mut o.plugins, id));
        }
        if self.aux_partis {
            anciens::oublier_les_aux_partis(&mut self.doc);
        }
        self.doc
    }

    /// Change un objet qui a besoin de savoir dans quel tempo il est.
    pub fn avec<R>(&mut self, id: Id, f: impl FnOnce(&mut Objet, &Cadre, &[Sequence], Ids) -> R) -> Option<R> {
        let cadre = tempo::cadre_de(&self.doc, id);
        let sequences = std::mem::take(&mut self.doc.midi_sequences);
        let r = modifier(&mut self.doc, id, |o| f(o, &cadre, &sequences, self.ids));
        self.doc.midi_sequences = sequences;
        r
    }

    /// Enlève un objet. Les fondus de ses voisins n'en savent rien.
    pub fn oter(&mut self, id: Id) {
        let Some(o) = self.doc.trouver(id) else { return };
        o.parcourir(&mut |o| self.aux_partis |= o.est_aux());
        self.dans_sa_liste(id, |liste, _| liste.garder(|o| o.id != id));
    }

    /// Un aux a pu partir sans passer par [`Atelier::oter`].
    pub fn nettoyer_les_envois(&mut self) {
        self.aux_partis = true;
    }

    /// Change la liste où est l'objet `id`, à son rang.
    pub fn dans_sa_liste(&mut self, id: Id, f: impl FnOnce(&mut Liste<Arc<Objet>>, usize)) {
        let parent = chemin(&self.doc, id).iter().rev().nth(1).map(|g| g.id);
        let agir = |liste: &mut Liste<Arc<Objet>>| {
            if let Some(i) = liste.iter().position(|o| o.id == id) {
                f(liste, i);
            }
        };
        let Some(parent) = parent else { return agir(&mut self.doc.items) };
        modifier(&mut self.doc, parent, |g| {
            if let Genre::Groupe(g) = &mut g.kind {
                agir(&mut g.children);
            }
        });
    }

    // Plugins

    /// La copie d'une chaîne. `hote` : ce qui n'est pas lié s'y lie, avec l'objet dont elle vient.
    fn chaine(&mut self, chaine: &Liste<Plugin>, hote: Option<&Objet>, paires: &mut Paires) -> Liste<Plugin> {
        let mut out = vec![];
        let mut i = 0;
        while i < chaine.len() {
            let p = &chaine[i];
            if let Some(hote) = hote
                && se_lie(p)
            {
                let n = chaine[i..].iter().take_while(|p| se_lie(p)).count();
                out.push(self.lier(&chaine[i..i + n], hote, paires));
                i += n;
                continue;
            }
            i += 1;
            let mut q = p.clone();
            if p.fx_block.is_some() || p.send_marker.is_some() || p.channel_pick.is_some() {
                self.renumeroter(&mut q, paires);
            } else {
                self.neuf(&mut q, p.id, paires);
                if p.rack.is_some() {
                    q.state_xml = None; // un bloc n'a pas d'état à lui
                }
                for s in q.series_mut() {
                    *s = self.chaine(s, None, paires);
                }
            }
            out.push(q);
        }
        let mut neuve = chaine.clone();
        *neuve = out;
        neuve
    }

    fn neuf(&mut self, p: &mut Plugin, de: Id, paires: &mut Paires) {
        neuf(p, de, paires, self.ids);
    }

    /// Le même bac, aux mêmes liens.
    fn renumeroter(&mut self, p: &mut Plugin, paires: &mut Paires) {
        let de = std::mem::replace(&mut p.id, (self.ids)());
        paires.insert(de, p.id);
        p.series_mut().iter_mut().flat_map(|s| s.iter_mut()).for_each(|p| self.renumeroter(p, paires));
    }

    /// Le bac que porte la copie d'une série ; son FX link naît à la première copie du geste.
    fn lier(&mut self, serie: &[Plugin], hote: &Objet, paires: &mut Paires) -> Plugin {
        let tete: Vec<Id> = serie.iter().map(|p| p.id).collect();
        // Un morceau qu'on colle porte encore les plugins de l'original : c'est lui qui entre dans le FX link, s'il est toujours là.
        let original = self.doc.trouver(hote.id).is_none().then(|| qui_porte(&self.doc, tete[0])).flatten();
        let hote = original.as_ref().unwrap_or(hote);
        let rang = self.attente.iter().position(|a| a.objet == hote.id && a.serie == tete).unwrap_or_else(|| {
            let mut definitions = Paires::new();
            let plugins: Vec<Plugin> = serie.iter().map(|p| definir(p, &mut definitions, self.ids)).collect();
            let base = self.mots.nom_montre(hote, self.doc.record_inputs.as_ref());
            let nom = reglages::nom_libre(&base, &self.noms_pris());
            let lien = (self.ids)();
            self.doc.fx_links.push(Lien {
                id: lien,
                name: nom.clone(),
                color_index: 0,
                plugins: plugins.into(),
                is_enabled: true,
                name_source_id: Some(hote.id),
                user_named: false,
                gain_db: 0.0,
                pan: 0.0,
                muted: false,
                reste: Default::default(),
            });
            self.attente.push(Attente { objet: hote.id, lien, nom, serie: tete, definitions });
            self.attente.len() - 1
        });
        let mut serie = serie.to_vec();
        serie.iter_mut().for_each(|p| self.instance(p, rang, paires));
        let id = (self.ids)();
        self.attente[rang].bac(id, serie)
    }

    fn noms_pris(&self) -> std::collections::HashSet<String> {
        let mut utiles = reglages::liens_du_projet(&self.doc);
        utiles.extend(self.attente.iter().map(|a| a.lien));
        self.doc.fx_links.iter().filter(|l| utiles.contains(&l.id)).map(|l| l.name.clone()).collect()
    }

    fn instance(&mut self, p: &mut Plugin, rang: usize, paires: &mut Paires) {
        let de = p.id;
        self.neuf(p, de, paires);
        p.link_group_id = self.attente[rang].definitions.get(&de).copied();
        p.series_mut().iter_mut().flat_map(|s| s.iter_mut()).for_each(|p| self.instance(p, rang, paires));
    }

    // Objets

    /// `o`, ses plugins copiés selon le choix, ses courbes sur les copies. Il garde son identifiant ; un groupe, son contenu.
    pub fn chaines_neuves(&mut self, o: &Objet) -> Objet {
        let mut r = o.clone();
        if self.choix == Choix::Garder {
            return r;
        }
        let mut paires = Paires::new();
        r.plugins = match self.choix {
            Choix::Lier => self.chaine(&o.plugins, Some(o), &mut paires),
            Choix::Copier | Choix::Garder => self.chaine(&o.plugins, None, &mut paires),
            Choix::Rien => {
                let mut nue = o.plugins.clone();
                sans_plugin(&mut nue);
                self.chaine(&nue, None, &mut paires)
            }
        };
        r.instruments_clip = self.chaine(&o.instruments_clip, None, &mut paires);
        r.instruments_groupe = self.chaine(&o.instruments_groupe, None, &mut paires);
        for s in r.sends.iter_mut() {
            s.plugins = self.chaine(&s.plugins, None, &mut paires);
        }
        if let Some(a) = &mut r.ara_source {
            let de = a.plugin.id;
            self.neuf(&mut a.plugin, de, &mut Paires::new());
        }
        // Une courbe dont le plugin n'est pas venu reste derrière.
        let suivre = |c: &mut Cible| match c.parametre() {
            Parametre::Plugin(id, _) => {
                c.plugin_key = paires.get(&id).copied();
                c.plugin_key.is_some()
            }
            _ => true,
        };
        let mut suivies = vec![];
        r.automation.iter_mut().for_each(|c| suivies.push(suivre(&mut c.param)));
        let mut s = suivies.into_iter();
        r.automation.garder(|_| s.next().unwrap_or(true));
        let mut suivies = vec![];
        r.automation_touch.iter_mut().for_each(|c| suivies.push(suivre(c)));
        let mut s = suivies.into_iter();
        r.automation_touch.garder(|_| s.next().unwrap_or(true));
        r.counted_in = None; // au contenu d'un consolidé, lot 7
        // Ce qui est à l'écran, et non à l'objet.
        (r.automation_open, r.piano_roll_open) = (false, false);
        r
    }

    /// Une copie de `o` seul : ni le contenu d'un groupe, ni ses commentaires ne sont refaits.
    pub fn deriver(&mut self, o: &Objet) -> Objet {
        let mut r = self.chaines_neuves(o);
        r.id = (self.ids)();
        if let Genre::Midi(m) = &mut r.kind {
            m.notes.iter_mut().for_each(|n| n.id = Some((self.ids)()));
        }
        r
    }

    /// Une copie de `o` et de tout son contenu, `delta` plus loin. `copies` dit qui est devenu qui.
    pub fn copier(&mut self, o: &Objet, delta: f64, copies: &mut Paires) -> Objet {
        let mut r = self.deriver(o);
        r.start_time += delta;
        if let Genre::Groupe(g) = &mut r.kind {
            g.children.iter_mut().for_each(|e| *e = Arc::new(self.copier(e, delta, copies)));
            if let Some(t) = &mut r.own_tempo {
                Arc::make_mut(t).origin += delta;
            }
        }
        r.comments = self.commentaires(&o.comments, delta);
        copies.insert(o.id, r.id);
        r
    }

    pub fn commentaires(&mut self, liste: &Liste<Commentaire>, delta: f64) -> Liste<Commentaire> {
        let mut l = liste.clone();
        for c in l.iter_mut() {
            (c.id, c.start_time) = (Some((self.ids)()), c.start_time + delta);
        }
        l
    }

    /// Un aux vient d'être coupé : ce qui lui envoyait envoie aussi à l'autre morceau.
    pub fn doubler_les_envois(&mut self, de: Id, vers: Id) {
        let mut qui = vec![];
        self.doc.parcourir(&mut |o| qui.extend(o.sends.iter().any(|s| s.aux_id == de).then_some(o.id)));
        for id in qui {
            let Some(o) = self.doc.trouver(id) else { continue };
            let Some(mut envoi) = o.sends.iter().find(|s| s.aux_id == de).cloned() else { continue };
            let mut paires = Paires::new();
            envoi.aux_id = vers;
            envoi.plugins = self.chaine(&envoi.plugins, None, &mut paires);
            let repere = (self.ids)();
            modifier(&mut self.doc, id, |o| {
                o.sends.push(envoi);
                if let Some(i) = o.plugins.iter().position(|p| p.send_marker.as_ref().is_some_and(|m| m.aux_id == de)) {
                    let mut p = Plugin { id: repere, ..o.plugins[i].clone() };
                    p.send_marker.iter_mut().for_each(|m| m.aux_id = vers);
                    o.plugins.insert(i + 1, p);
                }
                let jumelle = |c: &Cible| match c.parametre() {
                    Parametre::Envoi(a) if a == de => Some(Cible { aux_id: Some(vers), ..c.clone() }),
                    Parametre::Plugin(p, _) => paires.get(&p).map(|n| Cible { plugin_key: Some(*n), ..c.clone() }),
                    _ => None,
                };
                for i in 0..o.automation.len() {
                    if let Some(param) = jumelle(&o.automation[i].param) {
                        let courbe = objekat_modele::courbes::Courbe { param, ..o.automation[i].clone() };
                        o.automation.push(courbe);
                    }
                }
                let touche: Vec<Cible> =
                    o.automation_touch.iter().flat_map(|c| [Some(c.clone()), jumelle(c)]).flatten().collect();
                *o.automation_touch = touche;
            });
        }
    }
}

fn neuf(p: &mut Plugin, de: Id, paires: &mut Paires, ids: Ids) {
    (p.id, p.link_group_id, p.detached_link_group_id) = (ids(), None, None);
    paires.insert(de, p.id);
}

/// Ce que le FX link retient d'un plugin ; d'un bloc parallèle, ses branches et leurs gains.
pub(crate) fn definir(p: &Plugin, definitions: &mut Paires, ids: Ids) -> Plugin {
    let mut d = p.clone();
    neuf(&mut d, p.id, definitions, &mut *ids);
    if p.rack.is_some() {
        d = Plugin { color_index: p.color_index, is_enabled: p.is_enabled, rack: d.rack, ..contenant(d.id, &p.name) };
        for p in d.series_mut().iter_mut().flat_map(|s| s.iter_mut()) {
            *p = definir(p, definitions, &mut *ids);
        }
    }
    d
}

/// L'entrée elle-même devient l'instance de sa définition.
pub(crate) fn joindre(p: &mut Plugin, definitions: &Paires) {
    (p.link_group_id, p.detached_link_group_id) = (definitions.get(&p.id).copied(), None);
    p.series_mut().iter_mut().flat_map(|s| s.iter_mut()).for_each(|p| joindre(p, definitions));
}

fn qui_porte(doc: &Document, plugin: Id) -> Option<Objet> {
    let mut qui = None;
    doc.parcourir(&mut |o| {
        if o.plugins.iter().any(|p| p.id == plugin) {
            qui = Some(o.clone());
        }
    });
    qui
}

/// La chaîne d'une copie qui ne prend aucun plugin : étages de gain, places des envois, branches des instruments.
fn sans_plugin(chaine: &mut Liste<Plugin>) {
    chaine.garder(|p| p.send_marker.is_some() || p.visage_gain().is_some() || p.est_le_bloc_des_instruments());
    chaine.iter_mut().filter(|p| p.est_le_bloc_des_instruments()).flat_map(|p| p.series_mut()).for_each(sans_plugin);
}

/// Un plugin seul, ou un bloc parallèle qui n'en contient pas d'autre sorte : ce qui peut entrer dans un FX link. Les branches des
/// instruments sont à l'objet.
pub(crate) fn se_lie(p: &Plugin) -> bool {
    match &p.rack {
        Some(r) if r.instrument_slots.is_some() => false,
        Some(r) => r.voices.iter().flat_map(|v| v.iter()).all(|p| p.channel_pick.is_some() || se_lie(p)),
        None => !p.est_contenant(),
    }
}

/// Une entrée de chaîne qui n'est pas un plugin.
pub(crate) fn contenant(id: Id, nom: &str) -> Plugin {
    let texte = format!(r#"{{"id":"{id}","name":"","manufacturer":"","identifier":"","formatName":""}}"#);
    Plugin { name: nom.into(), ..objekat_modele::json::lire(&texte).expect("une entrée nue se lit") }
}

impl Attente {
    fn bac(&self, id: Id, plugins: Vec<Plugin>) -> Plugin {
        let bac = Bac { link_id: self.lien, is_detached: false, plugins: plugins.into(), local: None, reste: Default::default() };
        Plugin { fx_block: Some(Box::new(bac)), ..contenant(id, &self.nom) }
    }

    /// Met la série de l'original dans le bac : les mêmes entrées, rien ne se recharge. Rien si elle n'y est plus.
    fn adopter(&self, chaine: &mut Liste<Plugin>, id: Id) {
        let Some(i) = chaine.iter().position(|p| p.id == self.serie[0]) else { return };
        let n = self.serie.len();
        if chaine.len() < i + n || !chaine[i..i + n].iter().map(|p| p.id).eq(self.serie.iter().copied()) {
            return;
        }
        let mut serie = chaine[i..i + n].to_vec();
        serie.iter_mut().for_each(|p| joindre(p, &self.definitions));
        let suite = self.serie[1..].to_vec();
        chaine[i] = self.bac(id, serie);
        chaine.garder(|p| !suite.contains(&p.id));
    }
}

/// Les envois et les clés qui visaient un objet copié visent sa copie (M-EDI-25).
pub fn viser_les_copies(o: &mut Objet, copies: &Paires) {
    if copies.is_empty() {
        return;
    }
    viser(o, copies);
    if let Genre::Groupe(g) = &mut o.kind {
        g.children.iter_mut().for_each(|e| viser_les_copies(Arc::make_mut(e), copies));
    }
}

/// La même chose pour cet objet seul.
pub(crate) fn viser(o: &mut Objet, copies: &Paires) {
    fn cles(chaine: &mut Liste<Plugin>, copies: &Paires) {
        for p in chaine.iter_mut() {
            if let Some(c) = &mut p.sidechain {
                c.source_id = *copies.get(&c.source_id).unwrap_or(&c.source_id);
            }
            if let Some(m) = &mut p.send_marker {
                m.aux_id = *copies.get(&m.aux_id).unwrap_or(&m.aux_id);
            }
            p.series_mut().iter_mut().for_each(|s| cles(s, copies));
        }
    }
    o.chaines_mut().for_each(|c| cles(c, copies));
    for s in o.sends.iter_mut() {
        s.aux_id = *copies.get(&s.aux_id).unwrap_or(&s.aux_id);
    }
    for c in o.automation.iter_mut().map(|c| &mut c.param).chain(o.automation_touch.iter_mut()) {
        if let Some(a) = &mut c.aux_id {
            *a = *copies.get(a).unwrap_or(a);
        }
    }
}
