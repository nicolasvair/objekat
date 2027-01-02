//! L'objet sonore, ce qu'il porte, et les FX links et consolidés qu'il cite.

use crate::courbes::{Cible, Commentaire, Courbe, FormeFondu, Marqueur, Parametre};
use crate::image::EffetImage;
use crate::json::{Brut, Curseur, Json, Liste};
use crate::lecture::Lecture;
use crate::midi::{Entree, EntreeMidi, Expression, Note, RefSequence};
use crate::tempo::Cadre;
use crate::vitesse::Vitesse;
use crate::{Id, mots, objet};
use std::sync::Arc;

mots! { pub enum GenreGroupe { Audio = "audio", Midi = "midi" } }
mots! { pub enum Canaux { Stereo = "lr", Gauche = "l", Droite = "r", Centre = "c" } }
mots! { pub enum Prise { Muette = "mute", Ajoute = "add" } }
mots! { pub enum Somme { Gauche = "left", Droite = "right", Somme = "sum" } }
mots! { pub enum Fermeture { Demander = "ask", Partout = "propagate", Variante = "variant" } }
mots! { pub enum Accord { Reference = "reference", Suit = "follows" } }
mots! { pub enum Depart { Fin = "end", Entree = "input" } }

objet! {
    pub struct Objet {
        id: Id = "id" requis;
        start_time: f64 = "startTime" requis;
        duration: f64 = "duration" requis;
        lane: i64 = "lane" requis;
        volume: f32 = "volume" requis;
        pan: f32 = "pan" requis;
        fade_in: f64 = "fadeIn" toujours(0.0);
        fade_out: f64 = "fadeOut" toujours(0.0);
        fade_in_curve: FormeFondu = "fadeInCurve" sauf(FormeFondu::droite());
        fade_out_curve: FormeFondu = "fadeOutCurve" sauf(FormeFondu::droite());
        is_muted: bool = "isMuted" toujours(false);
        stem_id: Option<Id> = "stemID" sauf(None);
        plugins: Liste<Plugin> = "plugins" toujours(Liste::VIDE);
        /// Un clip MIDI range son instrument ici, un groupe dans `zone_instruments` : voir [`Objet::instruments`].
        instruments_clip: Liste<Plugin> = "instruments" sauf(Liste::VIDE);
        instruments_groupe: Liste<Plugin> = "zoneInstruments" sauf(Liste::VIDE);
        label: Option<String> = "label" sauf(None);
        color_index: Option<i64> = "colorIndex" sauf(None);
        color_hex: Option<Couleur> = "colorHex" sauf(None);
        sends: Liste<Envoi> = "sends" sauf(Liste::VIDE);
        base_bpm: Option<f64> = "baseBPM" sauf(None);
        definition_id: Option<Id> = "definitionID" sauf(None);
        piano_roll_open: bool = "pianoRollOpen" sauf(false);
        automation: Liste<Courbe> = "automation" sauf(Liste::VIDE);
        automation_open: bool = "automationOpen" sauf(false);
        automation_touch: Liste<Cible> = "automationTouch" sauf(Liste::VIDE);
        is_infinite: bool = "isInfinite" sauf(false);
        loop_enabled: bool = "loopEnabled" sauf(false);
        loop_range_start: Option<f64> = "loopRangeStart" sauf(None);
        loop_range_end: Option<f64> = "loopRangeEnd" sauf(None);
        /// Sur un groupe : ce que suit son contenu, au lieu de la carte du dessus. `origin`, sa mesure 1, est absolu (M-TMP-13).
        own_tempo: Option<Arc<Cadre>> = "ownTempo" sauf(None);
        /// Sur le contenu d'un consolidé : ce avec quoi il a été rendu (M-TMP-18).
        counted_in: Option<Arc<Cadre>> = "countedIn" sauf(None);
        held_length: Option<Box<Longueur>> = "heldLength" sauf(None);
        markers: Liste<Marqueur> = "markers" sauf(Liste::VIDE);
        comments: Liste<Commentaire> = "comments" sauf(Liste::VIDE);
        file_size: Option<i64> = "fileSize" sauf(None);
        channel_mode: Canaux = "channelMode" sauf(Canaux::Stereo);
        ara_source: Option<Box<SourceAra>> = "araSource" sauf(None);
        video: Option<Brut> = "video" sauf(None);
        video_effects: Liste<EffetImage> = "videoEffects" sauf(Liste::VIDE);
        record_input: Option<Entree> = "recordInput" sauf(None);
        record_midi_input: Option<Box<EntreeMidi>> = "recordMidiInput" sauf(None);
        /// Sur un groupe : des sons, ou des notes (M-MID-46). Toujours là après [`crate::anciens::convertir`] ; lu par [`Objet::est_groupe_midi`].
        group_type: Option<GenreGroupe> = "groupType" sauf(None);
        record_take_mode: Prise = "recordTakeMode" sauf(Prise::Muette);
        midi_sequence: Option<Box<RefSequence>> = "midiSequence" sauf(None);
        midi_expressions: Liste<Expression> = "midiExpressions" sauf(Liste::VIDE);
        mpe: bool = "mpe" sauf(false);
        tuning_role: Option<Accord> = "tuningRole" sauf(None);
        /// Les trims d'avant le format 25 : voir [`crate::anciens`].
        chain_in_gain_db: f32 = "chainInGainDb" ancien(0.0);
        chain_out_gain_db: f32 = "chainOutGainDb" ancien(0.0);
        kind: Genre = "kind" requis;
    }
}

/// Un nombre du fichier est toujours fini : l'égalité est entière, et deux objets partagés sont égaux sans être lus.
impl Eq for Objet {}

/// Ce qu'est l'objet.
#[derive(Clone, Debug, PartialEq)]
pub enum Genre {
    Clip(Clip),
    Groupe(Groupe),
    Aux(Aux),
    Midi(Midi),
    /// D'une version future, ou illisible : gardé tel quel, sans effet, muet (L1-2).
    Inconnu(Brut),
}

mots! { pub enum MotClip { Clip = "clip" } }
mots! { pub enum MotGroupe { Groupe = "group" } }
mots! { pub enum MotAux { Aux = "aux" } }
mots! { pub enum MotMidi { Midi = "midiClip" } }

objet! {
    /// `source_offset` et `file_duration` en secondes de la source.
    pub struct Clip {
        mot: MotClip = "type" requis;
        file_path: String = "filePath" requis;
        source_offset: f64 = "sourceOffset" toujours(0.0);
        file_duration: f64 = "fileDuration" toujours(0.0);
        speed_ratio: f64 = "speedRatio" toujours(1.0);
        is_reversed: bool = "isReversed" toujours(false);
    }
}

objet! {
    pub struct Groupe {
        mot: MotGroupe = "type" requis;
        children: Liste<Arc<Objet>> = "children" toujours(Liste::VIDE);
        is_expanded: bool = "isExpanded" toujours(false);
    }
}

objet! { pub struct Aux { mot: MotAux = "type" requis; } }

objet! {
    pub struct Midi {
        mot: MotMidi = "type" requis;
        notes: Liste<Note> = "notes" toujours(Liste::VIDE);
        length_beats: f64 = "lengthBeats" toujours(4.0);
    }
}

impl Json for Genre {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let mot = c.mot_de("type");
        let lu = c.essayer(|c| match mot.as_deref()? {
            "clip" => Clip::lire(c).map(Self::Clip),
            "group" => Groupe::lire(c).map(Self::Groupe),
            "aux" => Aux::lire(c).map(Self::Aux),
            "midiClip" => Midi::lire(c).map(Self::Midi),
            _ => None,
        });
        lu.or_else(|| <Brut as Json>::lire(c).map(Self::Inconnu))
    }
    fn ecrire(&self, texte: &mut String) {
        match self {
            Self::Clip(k) => k.ecrire(texte),
            Self::Groupe(k) => k.ecrire(texte),
            Self::Aux(k) => k.ecrire(texte),
            Self::Midi(k) => k.ecrire(texte),
            Self::Inconnu(k) => k.ecrire(texte),
        }
    }
}

impl Objet {
    /// Un objet neuf, à 0 dB et au centre, sans rien d'autre.
    pub fn nouveau(id: Id, debut: f64, duree: f64, kind: Genre) -> Self {
        let texte = format!(r#"{{"id":"{id}","startTime":0,"duration":0,"lane":0,"volume":0,"pan":0,"kind":{{"type":"aux"}}}}"#);
        let nu = crate::json::lire::<Self>(&texte).expect("un objet nu se lit");
        Self { start_time: debut, duration: duree, kind, ..nu }
    }

    /// Un groupe neuf, fermé.
    pub fn groupe(id: Id, debut: f64, duree: f64, enfants: Vec<Arc<Objet>>) -> Self {
        let g = Groupe { mot: MotGroupe::Groupe, children: enfants.into(), is_expanded: false, reste: Default::default() };
        let group_type = Some(genre_de_naissance(&g.children));
        Self { group_type, ..Self::nouveau(id, debut, duree, Genre::Groupe(g)) }
    }

    pub fn enfants(&self) -> &[Arc<Objet>] {
        if let Genre::Groupe(g) = &self.kind { &g.children } else { &[] }
    }

    pub fn clip(&self) -> Option<&Clip> {
        if let Genre::Clip(c) = &self.kind { Some(c) } else { None }
    }

    pub fn est_groupe(&self) -> bool {
        matches!(self.kind, Genre::Groupe(_))
    }

    /// Un groupe qui prend des notes, jamais un son (M-MID-07). Un sous-groupe d'un groupe MIDI l'est aussi, quoi qu'il dise : c'est à
    /// l'appelant de regarder au-dessus. Un consolidé est un son.
    pub fn est_groupe_midi(&self) -> bool {
        let dit = self.group_type == Some(GenreGroupe::Midi) || !self.instruments().rien();
        self.est_groupe() && self.definition_id.is_none() && dit
    }

    /// Fait de ce groupe un groupe MIDI, et de ses sous-groupes avec lui.
    pub fn devenir_midi(&mut self) {
        let Genre::Groupe(g) = &mut self.kind else { return };
        self.group_type = Some(GenreGroupe::Midi);
        let autre = |e: &&mut Arc<Self>| e.est_groupe() && e.group_type != Some(GenreGroupe::Midi);
        g.children.iter_mut().filter(autre).for_each(|e| Arc::make_mut(e).devenir_midi());
    }

    /// Ce qui, en lui, ne peut pas vivre dans un groupe MIDI (M-MID-07).
    pub fn faute_sous_du_midi(&self) -> Option<&'static str> {
        match &self.kind {
            _ if self.definition_id.is_some() => Some("consolidatedChild"),
            Genre::Clip(_) | Genre::Inconnu(_) => Some("audioChild"),
            Genre::Aux(_) => Some("auxChild"),
            _ if !self.instruments().rien() => Some("childWithInstrument"),
            Genre::Groupe(_) if self.record_input.is_some() => Some("audioInput"),
            _ => self.enfants().iter().find_map(|e| e.faute_sous_du_midi()),
        }
    }

    pub fn est_aux(&self) -> bool {
        matches!(self.kind, Genre::Aux(_))
    }

    pub fn est_midi(&self) -> bool {
        matches!(self.kind, Genre::Midi(_))
    }

    /// Un bus sans début ni fin : sa fenêtre écrite ne veut rien dire.
    pub fn est_bus_infini(&self) -> bool {
        self.is_infinite && (self.est_aux() || self.est_groupe())
    }

    /// L'image d'une vidéo importée : pas de son, et elle ne suit pas le tempo.
    pub fn est_image(&self) -> bool {
        self.video.is_some() && self.definition_id.is_none()
    }

    /// D'où comptent ses courbes : l'instant 0 pour un bus infini, son début sinon.
    pub fn origine_des_courbes(&self) -> f64 {
        if self.est_bus_infini() { 0.0 } else { self.start_time }
    }

    pub fn vitesse(&self) -> Vitesse {
        let fixe = self.clip().map_or(1.0, |c| c.speed_ratio);
        let courbe = self.automation.iter().find(|c| c.param.parametre() == Parametre::Vitesse);
        courbe.map_or_else(|| Vitesse::fixe(fixe), |c| Vitesse::courbe(&c.points, fixe))
    }

    /// Ce qu'un clip lit de son fichier.
    pub fn lecture(&self) -> Option<Lecture> {
        let c = self.clip()?;
        let debut = self.loop_range_start.filter(|_| self.loop_enabled);
        Some(Lecture {
            decalage: c.source_offset,
            duree: self.duration,
            fichier: c.file_duration,
            vitesse: self.vitesse(),
            inverse: c.is_reversed,
            boucle: debut.map(|a| (a, self.loop_range_end.unwrap_or(self.duration))),
        })
    }

    /// Fait de ce clip le morceau de `tout` qui s'ouvre `delta` après son bord gauche. Sa durée et ses courbes sont déjà les siennes.
    pub fn prendre_la_matiere(&mut self, tout: &Lecture, delta: f64) {
        let (duree, vitesse) = (self.duration, self.vitesse());
        let Genre::Clip(c) = &mut self.kind else { return };
        let w = tout.fenetre(delta, duree, vitesse);
        c.source_offset = w.decalage;
        if let Some((a, b)) = w.boucle {
            (self.loop_range_start, self.loop_range_end) = (Some(a), Some(b));
        }
    }

    /// Une boucle qui joue, en secondes depuis le bord gauche.
    pub fn boucle(&self) -> Option<(f64, f64)> {
        self.loop_range_start.zip(self.loop_range_end).filter(|(a, b)| self.loop_enabled && b > a)
    }

    /// Un groupe en boucle : une fenêtre sur un motif, sans bord à lui.
    pub fn est_hublot(&self) -> bool {
        self.est_groupe() && !self.is_infinite && self.boucle().is_some_and(|(a, b)| b - a > 0.001)
    }

    /// Le motif d'un groupe en boucle, vu d'un bord gauche posé à l'instant `t`. `ouvrir` : le bord peut remonter avant le premier tour.
    pub fn hublot(&self, t: f64, ouvrir: bool) -> Option<Hublot> {
        let (a, b) = self.boucle().filter(|_| self.est_hublot())?;
        let (periode, entree) = (b - a, self.start_time + a);
        let origine = self.start_time.min(entree);
        let x = (t - origine) / periode;
        let tour = if ouvrir && (x - x.round()).abs() < 1e-9 { x.round() } else { x.floor() };
        let neuve = origine + if ouvrir { tour } else { tour.max(0.0) } * periode;
        let debut = neuve - t + 0.0; // jamais −0
        Some(Hublot { deplace: neuve - entree, debut, fin: debut + periode })
    }

    pub fn instruments(&self) -> &Liste<Plugin> {
        if self.est_groupe() { &self.instruments_groupe } else { &self.instruments_clip }
    }

    /// Les chaînes de l'objet, toutes racines comprises (`SendChain.allRoots`).
    pub fn chaines_mut(&mut self) -> impl Iterator<Item = &mut Liste<Plugin>> {
        [&mut self.plugins, &mut self.instruments_clip, &mut self.instruments_groupe]
            .into_iter()
            .chain(self.sends.iter_mut().map(|s| &mut s.plugins))
    }

    /// Cet objet puis tout ce qu'il contient, dans l'ordre du fichier.
    pub fn parcourir<'a>(&'a self, f: &mut impl FnMut(&'a Objet)) {
        f(self);
        for o in self.enfants() {
            o.parcourir(f);
        }
    }

    /// Change cet objet et ses enfants ; les enfants d'abord. Un morceau partagé n'est recopié que si `voulu` le demande pour lui ou
    /// pour l'un de ses descendants.
    pub fn changer(objet: &mut Arc<Objet>, voulu: &dyn Fn(&Objet) -> bool, f: &mut dyn FnMut(&mut Objet)) -> bool {
        let mut enfants = None;
        if let Genre::Groupe(g) = &objet.kind {
            let mut copie = g.children.clone();
            let change = copie.iter_mut().fold(false, |change, o| Self::changer(o, voulu, f) | change);
            enfants = change.then_some(copie);
        }
        let lui = voulu(objet);
        let change = lui || enfants.is_some();
        if change {
            let o = Arc::make_mut(objet);
            if let (Genre::Groupe(g), Some(enfants)) = (&mut o.kind, enfants) {
                g.children = enfants;
            }
            if lui {
                f(o);
            }
        }
        change
    }

    /// La cible d'une courbe existe encore sur cet objet.
    pub fn resout(&self, cible: &Cible) -> bool {
        match cible.parametre() {
            Parametre::Volume | Parametre::Pan => true,
            Parametre::Vitesse => {
                (self.clip().is_some() && self.video.is_none() && self.ara_source.is_none())
                    || self.a_des_points(Parametre::Vitesse)
            }
            Parametre::EntreeChaine | Parametre::SortieChaine => false,
            Parametre::Envoi(aux) => self.envoie_a(aux),
            Parametre::EffetImage(id, _) => {
                let mut la = false;
                EffetImage::feuilles(&self.video_effects, &mut |e| la |= e.id == Some(id));
                la
            }
            Parametre::Plugin(id, _) => {
                let mut la = false;
                let chaines = [&self.plugins, self.instruments()].into_iter().chain(self.sends.iter().map(|s| &s.plugins));
                chaines.for_each(|c| Plugin::parcourir(c, &mut |p| la |= p.id == id));
                la || self.chaine_illisible_cite(id)
            }
            Parametre::Inconnu(_) => true, // ce qu'on ne comprend pas ne se retire pas
        }
    }

    /// Un envoi vers cet aux. Un envoi illisible peut être celui-là : dans le doute, oui.
    pub fn envoie_a(&self, aux: Id) -> bool {
        self.sends.iter().any(|s| s.aux_id == aux) || self.sends.bruts().next().is_some()
    }

    fn chaine_illisible_cite(&self, id: Id) -> bool {
        Brut::de(&self.plugins).cite(id) || Brut::de(self.instruments()).cite(id) || Brut::de(&self.sends).cite(id)
    }

    pub fn a_des_points(&self, p: Parametre) -> bool {
        self.automation.iter().any(|c| c.param.parametre() == p && !c.points.rien())
    }

    /// Une instance dont plus rien du contenu n'est sous sa fenêtre : elle joue du silence.
    pub fn hors_du_contenu(&self) -> bool {
        self.definition_id.is_some()
            && self.clip().is_some_and(|c| c.file_duration > 0.0 && c.source_offset >= c.file_duration - 1e-6)
    }
}

/// Le genre d'un groupe neuf : MIDI s'il ne tient que des clips MIDI vides (M-MID-46).
pub fn genre_de_naissance(enfants: &[Arc<Objet>]) -> GenreGroupe {
    let mut clip = false;
    enfants.iter().for_each(|e| e.parcourir(&mut |o| clip |= o.est_midi()));
    let midi = clip && enfants.iter().all(|e| e.faute_sous_du_midi().is_none());
    if midi { GenreGroupe::Midi } else { GenreGroupe::Audio }
}

/// Le tour d'un motif qui joue sous un nouveau bord : de combien il se déplace, et ses bornes depuis ce bord.
#[derive(Clone, Copy, Debug)]
pub struct Hublot {
    pub deplace: f64,
    pub debut: f64,
    pub fin: f64,
}

/// Une couleur libre, `"#RRGGBB"` ; lue aussi sans dièse, ou comme un entier.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Couleur(pub u32);

impl Couleur {
    pub fn parse(mot: &str) -> Option<Self> {
        let mot = mot.trim();
        let mot = mot.strip_prefix('#').unwrap_or(mot);
        let six = mot.len() == 6 && mot.bytes().all(|b| b.is_ascii_hexdigit());
        u32::from_str_radix(mot, 16).ok().filter(|_| six).map(Self)
    }
}

impl std::fmt::Display for Couleur {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        write!(f, "#{:06X}", self.0)
    }
}

impl Json for Couleur {
    fn lire(c: &mut Curseur) -> Option<Self> {
        if c.est_une_chaine() {
            return Self::parse(&String::lire(c)?);
        }
        u32::try_from(i64::lire(c)?).ok().filter(|n| *n <= 0xff_ffff).map(Self)
    }
    fn ecrire(&self, texte: &mut String) {
        self.to_string().ecrire(texte);
    }
}

objet! {
    /// Une entrée de chaîne : un plugin, un bloc parallèle, un bac de FX link, un repère d'envoi ou un choix de canal.
    pub struct Plugin {
        id: Id = "id" requis;
        name: String = "name" requis;
        manufacturer: String = "manufacturer" requis;
        identifier: String = "identifier" requis;
        format_name: String = "formatName" requis;
        is_enabled: bool = "isEnabled" toujours(true);
        color_index: Option<i64> = "colorIndex" sauf(None);
        /// L'état, comme il est dans le fichier : une chaîne JSON, jamais décodée ni recopiée ici.
        state_xml: Option<Brut> = "stateXML" sauf(None);
        link_group_id: Option<Id> = "linkGroupID" sauf(None);
        detached_link_group_id: Option<Id> = "detachedLinkGroupID" sauf(None);
        rack: Option<Box<Rack>> = "rack" sauf(None);
        fx_block: Option<Box<Bac>> = "fxBlock" sauf(None);
        sidechain: Option<Box<Cle>> = "sidechain" sauf(None);
        send_marker: Option<Box<Repere>> = "sendMarker" sauf(None);
        mono_fold: Option<Somme> = "monoFold" sauf(None);
        channel_pick: Option<Box<ChoixCanal>> = "channelPick" sauf(None);
        input_trim_db: f32 = "inputTrimDb" sauf(0.0);
        output_trim_db: f32 = "outputTrimDb" sauf(0.0);
        compensation_db: f32 = "compensationDb" sauf(0.0);
    }
}

objet! {
    pub struct Rack {
        voices: Vec<Liste<Plugin>> = "voices" requis;
        wet_db: Option<Vec<f32>> = "wetDb" sauf(None);
        voice_mutes: Option<Vec<bool>> = "voiceMutes" sauf(None);
        /// Le bloc des instruments : chaque voie en porte-t-elle un ? Voir [`crate::branches`].
        instrument_slots: Option<Vec<bool>> = "instrumentSlots" sauf(None);
    }
}

objet! { pub struct Cle { source_id: Id = "sourceID" requis; } }
objet! { pub struct Repere { aux_id: Id = "auxID" requis; } }
objet! { pub struct ChoixCanal { mode: Somme = "mode" requis; } }

objet! {
    pub struct Bac {
        link_id: Id = "linkID" requis;
        is_detached: bool = "isDetached" sauf(false);
        plugins: Liste<Plugin> = "plugins" toujours(Liste::VIDE);
        local: Option<SortieBac> = "local" sauf(None);
    }
}

objet! {
    pub struct SortieBac {
        is_enabled: bool = "isEnabled" toujours(true);
        gain_db: f32 = "gainDb" ancien(0.0);
        pan: f32 = "pan" ancien(0.0);
        muted: bool = "muted" ancien(false);
    }
}

impl Plugin {
    /// Une entrée qui n'est pas un plugin à charger.
    /// Un plugin allumé, sans état : à ses réglages de départ.
    pub fn nouveau(id: Id, nom: &str, fabricant: &str, format: &str, identifiant: &str) -> Self {
        Self {
            id,
            name: nom.into(),
            manufacturer: fabricant.into(),
            identifier: identifiant.into(),
            format_name: format.into(),
            is_enabled: true,
            color_index: Some(id.0[0] as i64 % 16), // au hasard, comme tout plugin neuf
            state_xml: None,
            link_group_id: None,
            detached_link_group_id: None,
            rack: None,
            fx_block: None,
            sidechain: None,
            send_marker: None,
            mono_fold: None,
            channel_pick: None,
            input_trim_db: 0.0,
            output_trim_db: 0.0,
            compensation_db: 0.0,
            reste: Default::default(),
        }
    }

    pub fn est_contenant(&self) -> bool {
        self.rack.is_some() || self.fx_block.is_some() || self.send_marker.is_some() || self.channel_pick.is_some()
    }

    /// La place d'un envoi, ou le choix d'un canal : rien qu'on voie comme un plugin.
    pub fn est_un_repere(&self) -> bool {
        self.send_marker.is_some() || self.channel_pick.is_some()
    }

    /// Les séries qu'elle contient : les voies d'un bloc parallèle, ou la chaîne d'un bac.
    pub fn series_mut(&mut self) -> &mut [Liste<Plugin>] {
        match (&mut self.rack, &mut self.fx_block) {
            (Some(rack), _) => &mut rack.voices,
            (None, Some(bac)) => std::slice::from_mut(&mut bac.plugins),
            _ => &mut [],
        }
    }

    pub fn series(&self) -> &[Liste<Plugin>] {
        match (&self.rack, &self.fx_block) {
            (Some(rack), _) => &rack.voices,
            (None, Some(bac)) => std::slice::from_ref(&bac.plugins),
            _ => &[],
        }
    }

    pub fn parcourir<'a>(chaine: &'a [Plugin], f: &mut impl FnMut(&'a Plugin)) {
        for p in chaine {
            f(p);
            p.series().iter().for_each(|s| Self::parcourir(s, f));
        }
    }

    pub fn visage_gain(&self) -> Option<&'static str> {
        (self.format_name == "TracktionInternal" && !self.est_contenant()).then_some(())?;
        match self.identifier.as_str() {
            "objGainStage" => Some("gain"),
            "objGainPanMute" => Some("gain_pan_mute"),
            _ => None,
        }
    }
}

objet! {
    pub struct Envoi {
        aux_id: Id = "auxID" requis;
        level_db: f32 = "levelDb" toujours(0.0);
        enabled: bool = "enabled" toujours(true);
        tap: Depart = "tap" sauf(Depart::Fin);
        /// Absent d'un vieux fichier : décidé à l'ouverture ([`crate::anciens`]), d'après le point de départ.
        follows_mix: Option<bool> = "followsMix" sauf(None);
        plugins: Liste<Plugin> = "plugins" sauf(Liste::VIDE);
        refusal: Option<String> = "refusal" sauf(None);
    }
}

objet! {
    /// Ce qu'un étirement a retenu, pour revenir à la longueur d'avant.
    pub struct Longueur {
        span: f64 = "span" requis;
        fade_in: f64 = "fadeIn" requis;
        fade_out: f64 = "fadeOut" requis;
        duration: f64 = "duration" requis;
        speed: f64 = "speed" requis;
        source_offset: f64 = "sourceOffset" requis;
        laid_fade_in: f64 = "laidFadeIn" requis;
        laid_fade_out: f64 = "laidFadeOut" requis;
    }
}

objet! {
    pub struct SourceAra {
        plugin: Plugin = "plugin" requis;
        archive: Option<Brut> = "archive" sauf(None);
    }
}

objet! {
    /// La définition d'un FX link.
    pub struct Lien {
        id: Id = "id" requis;
        name: String = "name" requis;
        color_index: i64 = "colorIndex" toujours(0);
        plugins: Liste<Plugin> = "plugins" toujours(Liste::VIDE);
        is_enabled: bool = "isEnabled" toujours(true);
        name_source_id: Option<Id> = "nameSourceID" sauf(None);
        user_named: bool = "userNamed" sauf(false);
        gain_db: f32 = "gainDb" ancien(0.0);
        pan: f32 = "pan" ancien(0.0);
        muted: bool = "muted" ancien(false);
    }
}

objet! {
    pub struct Consolide {
        id: Id = "id" requis;
        name: String = "name" requis;
        wave: String = "wave" requis;
        revision: i64 = "revision" toujours(0);
        was_group: bool = "wasGroup" toujours(false);
        root_is_content: bool = "rootIsContent" toujours(false);
        picture: Option<Brut> = "picture" sauf(None);
        depends_on: Liste<Dependance> = "dependsOn" toujours(Liste::VIDE);
        close_mode: Fermeture = "closeMode" toujours(Fermeture::Demander);
    }
}

objet! {
    pub struct Dependance {
        definition_id: Id = "definitionID" requis;
        revision: i64 = "revision" requis;
    }
}
