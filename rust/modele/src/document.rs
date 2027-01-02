//! Le projet entier, tel qu'il est dans le fichier.

use crate::courbes::{Commentaire, Rangee};
use crate::json::{Brut, Json, Liste, Table, mettre_en_page};
use crate::midi::{ChainesEntrees, ReglagesEntrees, Sequence};
use crate::objet::{Consolide, Lien, Objet, Plugin};
use crate::tempo::{Carte, Mesure, Point};
use crate::{Id, mots, notice, objet};
use std::collections::HashSet;
use std::sync::Arc;

/// Le format écrit ; celui de `SessionSchema.swift`.
pub const FORMAT: i64 = 62;
/// Le plus ancien qui s'ouvre (M-PRJ-08).
pub const PLUS_ANCIEN: i64 = 25;

mots! { pub enum Grille { Temps = "Time", Bpm = "BPM" } }
mots! { pub enum Largeur { Mono = "mono", Stereo = "stereo" } }

objet! {
    /// Une fenêtre verrouillée : son coin haut gauche à l'écran, et si elle se rouvre avec le projet.
    pub struct Place {
        x: f64 = "x" requis;
        y: f64 = "y" requis;
        open: bool = "open" requis;
    }
}

objet! {
    /// Une copie coûte quelques pointeurs par objet du premier niveau : les objets sont partagés (L1-4).
    pub struct Document {
        readme: Option<Brut> = "_readme" sauf(None);
        version: i64 = "version" requis;
        tempo: f64 = "tempo" toujours(120.0);
        time_sig_numerator: i64 = "timeSigNumerator" toujours(4);
        time_sig_denominator: i64 = "timeSigDenominator" toujours(4);
        /// Écrite quand le tempo ou la mesure varie ; les trois champs d'avant disent alors comment elle s'ouvre. Voir [`Document::carte`].
        tempo_map: Option<Carte> = "tempoMap" sauf(None);
        grid_mode: Grille = "gridMode" toujours(Grille::Temps);
        snap_enabled: bool = "snapEnabled" toujours(true);
        time_locked: bool = "timeLocked" sauf(false);
        pitch_grid: Option<Brut> = "pitchGrid" sauf(None);
        stems: Liste<Stem> = "stems" toujours(Liste::VIDE);
        items: Liste<Arc<Objet>> = "items" requis;
        object_definitions: Liste<Consolide> = "objectDefinitions" sauf(Liste::VIDE);
        fx_links: Liste<Lien> = "fxLinks" sauf(Liste::VIDE);
        midi_sequences: Liste<Sequence> = "midiSequences" sauf(Liste::VIDE);
        marker_lanes: Liste<Rangee> = "markerLanes" sauf(Liste::VIDE);
        comments: Liste<Commentaire> = "comments" sauf(Liste::VIDE);
        record_inputs: Option<ReglagesEntrees> = "recordInputs" sauf(None);
        input_chains: Option<ChainesEntrees> = "inputChains" sauf(None);
        image_synoptics: Liste<Id> = "imageSynoptics" sauf(Liste::VIDE);
        viewport: Option<Brut> = "viewport" sauf(None);
        left_panel: Option<Brut> = "leftPanel" sauf(None);
        export_prefs: Option<ReglagesExport> = "exportPrefs" sauf(None);
        // Lus et gardés en texte brut : chacun aura son type avec le lot qui s'en sert. Rien n'y est vérifié, donc rien n'y est perdu.
        listening: Option<Brut> = "listening" sauf(None);
        tuning: Option<Brut> = "tuning" sauf(None);
        canvas_settings: Option<Brut> = "canvasSettings" sauf(None);
        control_mappings: Option<Brut> = "controlMappings" sauf(None);
        osc: Option<Brut> = "osc" sauf(None);
        custom_scripts: Option<Brut> = "customScripts" sauf(None);
        extensions: Option<Brut> = "extensions" sauf(None);
        editor_locks: Table<Brut> = "editorLocks" sauf(Table::VIDE);
        audio_locks: Option<Brut> = "audioLocks" sauf(None);
    }
}

objet! {
    pub struct Stem {
        id: Id = "id" requis;
        name: String = "name" requis;
        color_index: i64 = "colorIndex" requis;
        color_hex: Option<i64> = "colorHex" sauf(None);
        format: Largeur = "format" requis;
        plugins: Liste<Plugin> = "plugins" toujours(Liste::VIDE);
        route_to_main: bool = "routeToMain" toujours(true);
        muted: bool = "muted" toujours(false);
        output_pair: Option<i64> = "outputPair" sauf(None);
        latency: Option<i64> = "latency" sauf(None);
        /// Le gain d'avant le format 57, et les trims d'avant le 25 : voir [`crate::anciens`].
        gain_db: Option<f32> = "gainDb" ancien(None);
        chain_in_gain_db: f32 = "chainInGainDb" ancien(0.0);
        chain_out_gain_db: f32 = "chainOutGainDb" ancien(0.0);
    }
}

impl Stem {
    pub fn main(id: Id) -> Self {
        Self {
            id,
            name: "Main".into(),
            color_index: 0,
            color_hex: None,
            format: Largeur::Stereo,
            plugins: Liste::VIDE,
            route_to_main: true,
            muted: false,
            output_pair: None,
            latency: None,
            gain_db: None,
            chain_in_gain_db: 0.0,
            chain_out_gain_db: 0.0,
            reste: Default::default(),
        }
    }
}

objet! {
    pub struct ReglagesExport {
        folder: Option<String> = "folder" sauf(None);
        deselected_regions: Liste<Id> = "deselectedRegions" sauf(Liste::VIDE);
    }
}

impl ReglagesExport {
    /// Les clés gardées sans être nommées ici ; le test de couverture les compare au source Swift.
    pub const GARDEES: &'static [&'static str] = &[
        "scope",
        "format",
        "sampleRate",
        "bitDepth",
        "dithering",
        "videoCodec",
        "videoQuality",
        "proRes",
        "videoWidth",
        "videoHeight",
        "videoFPS",
        "projectNameTemplate",
        "regionsNameTemplate",
        "renderInBackground",
        "timeFieldUnit",
    ];
}

/// Pourquoi un fichier ne s'ouvre pas.
#[derive(Clone, Debug, PartialEq)]
pub enum Refus {
    TropAncien(i64),
    PlusRecent(i64),
    Illisible(String),
}

impl Document {
    pub fn vide(main: Id) -> Self {
        let mut doc: Self = crate::json::lire("{\"version\":61,\"items\":[]}").expect("un document vide se lit");
        doc.stems.push(Stem::main(main));
        doc
    }

    /// Lit un fichier, sans encore convertir un ancien format ([`crate::anciens::convertir`]).
    pub fn lire(octets: &[u8]) -> Result<Self, Refus> {
        let texte = crate::json::valider(octets).map_err(Refus::Illisible)?;
        let version = crate::json::lire::<Version>(texte).map(|v| v.version);
        if let Some(v) = version.filter(|v| *v < PLUS_ANCIEN) {
            return Err(Refus::TropAncien(v));
        }
        crate::json::lire(texte).ok_or_else(|| match version {
            Some(v) if v > FORMAT => Refus::PlusRecent(v),
            _ => Refus::Illisible("not a session: 'version' and 'items' are required".into()),
        })
    }

    /// Le texte du fichier, mis en page, et rien que le document : la notice en tête, le ménage fait.
    ///
    /// Un projet d'un format plus récent garde son numéro et sa notice : son contenu est resté le sien (L1-3).
    pub fn texte(&self) -> String {
        let mut doc = self.clone();
        doc.menage();
        if doc.version <= FORMAT {
            doc.version = FORMAT;
            doc.readme = Some(Brut::de(&notice::lignes()));
        }
        mettre_en_page(&Brut::de(&doc).0)
    }

    /// Ce que l'app Swift n'écrit pas non plus : ce que plus rien ne cite, et les courbes sans point.
    fn menage(&mut self) {
        let voulu = |o: &Objet| {
            o.automation.iter().any(|c| c.points.rien() && c.reste.is_empty())
                || o.automation_touch.iter().any(|c| !o.resout(c))
                || (o.record_input.is_some() && o.record_midi_input.is_some())
        };
        for o in self.items.iter_mut() {
            Objet::changer(o, &voulu, &mut |o| {
                o.automation.garder(|c| !(c.points.rien() && c.reste.is_empty()));
                let mut touche = std::mem::take(&mut o.automation_touch);
                touche.garder(|c| o.resout(c));
                o.automation_touch = touche;
                if o.record_input.is_some() {
                    o.record_midi_input = None;
                }
            });
        }
        if let Some(chaines) = &mut self.input_chains {
            chaines.menage();
        }
        self.tempo_map.take_if(|c| c.est_simple() && !c.a_garder());
        self.input_chains.take_if(|c| c.audio.rien() && c.midi.rien() && c.groups.rien() && c.reste.is_empty());
        self.record_inputs.take_if(|r| r.device_name.is_none() && r.pairs.is_empty() && r.names.rien() && r.reste.is_empty());
        self.menage_des_registres();
    }

    fn menage_des_registres(&mut self) {
        let (mut objets, mut liens, mut sequences) = (HashSet::new(), HashSet::new(), HashSet::new());
        // Une fenêtre reste verrouillée tant que son plugin existe ; les autres hôtes se cherchent dans le texte, plus bas.
        let mut orphelines: HashSet<String> = self.editor_locks.keys().cloned().collect();
        let mut bac = |p: &Plugin| {
            if !orphelines.is_empty() {
                orphelines.remove(&p.id.to_string());
            }
            if let Some(b) = &p.fx_block {
                liens.insert(b.link_id);
            }
        };
        self.parcourir(&mut |o| {
            objets.insert(o.id);
            [&o.plugins, &o.instruments_clip, &o.instruments_groupe].into_iter().for_each(|c| Plugin::parcourir(c, &mut bac));
            if let Some(s) = o.midi_sequence.as_ref().filter(|_| o.est_midi()) {
                sequences.insert(s.id);
            }
        });
        self.stems.iter().for_each(|s| Plugin::parcourir(&s.plugins, &mut bac));
        let perdus = self.fx_links.iter().any(|l| !liens.contains(&l.id))
            || self.midi_sequences.iter().any(|s| !sequences.contains(&s.id))
            || self.image_synoptics.iter().any(|i| !objets.contains(i))
            || !orphelines.is_empty();
        if !perdus {
            return;
        }
        // Un objet qu'on ne comprend pas peut les citer : avant d'oublier, on cherche l'identifiant dans tout ce qui est écrit.
        let mut ecrit = String::new();
        self.items.ecrire(&mut ecrit);
        self.stems.ecrire(&mut ecrit);
        if !orphelines.is_empty() {
            self.input_chains.ecrire(&mut ecrit);
        }
        ecrit.make_ascii_uppercase();
        self.editor_locks.retain(|id, _| !orphelines.contains(id) || ecrit.contains(&id.to_ascii_uppercase()));
        let cite = |id: &Id| ecrit.contains(&id.to_string());
        self.fx_links.garder(|l| liens.contains(&l.id) || cite(&l.id));
        self.midi_sequences.garder(|s| sequences.contains(&s.id) || cite(&s.id));
        self.image_synoptics.garder(|i| objets.contains(i) || cite(i));
    }

    // Changer un réglage oublie la valeur illisible qu'il remplaçait.

    pub fn regler_aimant(&mut self, oui: bool) {
        self.snap_enabled = oui;
        self.reste.oublier("snapEnabled");
    }

    pub fn regler_verrou_du_temps(&mut self, oui: bool) {
        self.time_locked = oui;
        self.reste.oublier("timeLocked");
    }

    /// Rend vrai si cela change quelque chose.
    pub fn regler_grille(&mut self, grille: Grille) -> bool {
        self.reste.oublier("gridMode");
        std::mem::replace(&mut self.grid_mode, grille) != grille
    }

    /// Où tombent les temps du projet (M-TMP-01).
    /// Points par seconde à l'écran : ce que la vue enregistrée en dit.
    pub fn zoom(&self) -> f64 {
        let vue = self.viewport.as_ref().and_then(|v| serde_json::from_str::<serde_json::Value>(&v.0).ok());
        vue.and_then(|v| v["pixelsPerSecond"].as_f64()).map_or(100.0, |z| z.max(1e-4))
    }

    pub fn carte(&self) -> Carte {
        let une = || Carte::simple(self.tempo, self.time_sig_numerator, self.time_sig_denominator);
        self.tempo_map.clone().unwrap_or_else(une)
    }

    pub fn regler_carte(&mut self, carte: Carte) {
        let (Point { bpm, .. }, Mesure { numerator, denominator, .. }) = (&carte.points()[0], &carte.mesures()[0]);
        (self.tempo, self.time_sig_numerator, self.time_sig_denominator) = (*bpm, *numerator, *denominator);
        ["tempo", "timeSigNumerator", "timeSigDenominator", "tempoMap"].into_iter().for_each(|cle| self.reste.oublier(cle));
        self.tempo_map = Some(carte);
    }

    /// Tous les objets, dans l'ordre du fichier.
    pub fn parcourir<'a>(&'a self, f: &mut impl FnMut(&'a Objet)) {
        self.items.iter().for_each(|o| o.parcourir(f));
    }

    /// Chaque plugin du projet, conteneurs compris : des objets (effets, instruments, envois), puis des stems ; vrai pour un instrument. Pas les
    /// définitions des FX links, qui n'ont pas d'instance.
    pub fn parcourir_les_plugins<'a>(&'a self, f: &mut impl FnMut(&'a Plugin, bool)) {
        self.parcourir(&mut |o| {
            Plugin::parcourir(&o.plugins, &mut |p| f(p, false));
            Plugin::parcourir(o.instruments(), &mut |p| f(p, true));
            o.sends.iter().for_each(|e| Plugin::parcourir(&e.plugins, &mut |p| f(p, false)));
        });
        self.stems.iter().for_each(|s| Plugin::parcourir(&s.plugins, &mut |p| f(p, false)));
    }

    /// Change les plugins que `vise` reconnaît, dans le même ordre. Un objet qui n'en porte pas n'est pas recopié.
    pub fn changer_les_plugins(&mut self, vise: &dyn Fn(&Plugin) -> bool, f: &mut dyn FnMut(&mut Plugin)) {
        fn dans(c: &mut Liste<Plugin>, vise: &dyn Fn(&Plugin) -> bool, f: &mut dyn FnMut(&mut Plugin)) {
            for p in c.iter_mut() {
                if vise(p) {
                    f(p);
                }
                p.series_mut().iter_mut().for_each(|s| dans(s, vise, f));
            }
        }
        let porte = |c: &[Plugin]| {
            let mut la = false;
            Plugin::parcourir(c, &mut |p| la |= vise(p));
            la
        };
        let objet = |o: &Objet| porte(&o.plugins) || porte(o.instruments()) || o.sends.iter().any(|e| porte(&e.plugins));
        for o in self.items.iter_mut() {
            Objet::changer(o, &objet, &mut |o| {
                o.chaines_mut().for_each(|c| dans(c, vise, f));
                o.sends.iter_mut().for_each(|e| dans(&mut e.plugins, vise, f));
            });
        }
        self.stems.iter_mut().filter(|s| porte(&s.plugins)).for_each(|s| dans(&mut s.plugins, vise, f));
    }

    pub fn trouver(&self, id: Id) -> Option<&Objet> {
        fn dans(liste: &[Arc<Objet>], id: Id) -> Option<&Objet> {
            liste.iter().find_map(|o| if o.id == id { Some(&**o) } else { dans(o.enfants(), id) })
        }
        dans(&self.items, id)
    }
}

objet! { pub struct Version { version: i64 = "version" requis; } }
