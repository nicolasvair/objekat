//! Notes, expressions, prises en boucle, entrées.

use crate::json::{Curseur, Json, Liste, Table};
use crate::objet::Plugin;
use crate::{Id, objet};

objet! {
    pub struct Note {
        id: Option<Id> = "id" sauf(None);
        pitch: i64 = "pitch" requis;
        start_beat: f64 = "startBeat" requis;
        length_beats: f64 = "lengthBeats" requis;
        velocity: i64 = "velocity" toujours(100);
        disabled: bool = "disabled" sauf(false);
        tuning_detached: bool = "tuningDetached" sauf(false);
        /// Courbes MPE, à plat : temps, valeur, courbure, temps…
        bend: Vec<f64> = "bend" sauf(Vec::<f64>::new());
        pressure: Vec<f64> = "pressure" sauf(Vec::<f64>::new());
        timbre: Vec<f64> = "timbre" sauf(Vec::<f64>::new());
    }
}

objet! {
    /// Une expression de clip (`cc11`, `bend`, `pressure`, `poly60`). Points à plat : temps en noires, valeur…
    pub struct Expression {
        kind: String = "kind" requis;
        points: Vec<f64> = "points" requis;
    }
}

objet! {
    /// La séquence qu'une prise en boucle regarde, et où tombe son temps 0.
    pub struct RefSequence {
        id: Id = "id" requis;
        offset_beats: f64 = "offsetBeats" requis;
    }
}

objet! {
    pub struct Sequence {
        id: Id = "id" requis;
        notes: Liste<Note> = "notes" toujours(Liste::VIDE);
        expressions: Liste<Expression> = "expressions" sauf(Liste::VIDE);
    }
}

objet! {
    /// Une entrée de la carte : `first` compte depuis 0, `count` vaut 1 ou 2.
    pub struct Entree {
        first: Canal = "first" requis;
        count: Cotes = "count" requis;
    }
}

/// Un canal de la carte, depuis 0.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Canal(pub i64);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Cotes {
    Un,
    Deux,
}

impl Json for Canal {
    fn lire(c: &mut Curseur) -> Option<Self> {
        i64::lire(c).filter(|n| *n >= 0).map(Self)
    }
    fn ecrire(&self, texte: &mut String) {
        self.0.ecrire(texte);
    }
}

impl Json for Cotes {
    fn lire(c: &mut Curseur) -> Option<Self> {
        match i64::lire(c)? {
            1 => Some(Self::Un),
            2 => Some(Self::Deux),
            _ => None,
        }
    }
    fn ecrire(&self, texte: &mut String) {
        texte.push(if *self == Self::Un { '1' } else { '2' });
    }
}

impl Entree {
    pub fn cle(&self) -> String {
        let n = self.first.0 + 1;
        if self.count == Cotes::Deux { format!("{n}-{}", n + 1) } else { n.to_string() }
    }
}

objet! {
    pub struct EntreeMidi {
        id: String = "id" requis;
        name: String = "name" toujours(String::new());
    }
}

objet! {
    pub struct ReglagesEntrees {
        device_name: Option<String> = "deviceName" sauf(None);
        pairs: Vec<i64> = "pairs" sauf(Vec::<i64>::new());
        names: Table<String> = "names" sauf(Table::VIDE);
    }
}

objet! {
    /// Les chaînes des entrées, par clé d'entrée (`1`, `1-2`, `<groupe>/1`…).
    pub struct ChainesEntrees {
        audio: Table<ChaineAudio> = "audio" sauf(Table::VIDE);
        midi: Table<ChaineMidi> = "midi" sauf(Table::VIDE);
        groups: Liste<GroupeEntrees> = "groups" sauf(Liste::VIDE);
    }
}

objet! {
    pub struct ChaineAudio {
        host_id: Id = "hostID" requis;
        plugins: Liste<Plugin> = "plugins" toujours(Liste::VIDE);
    }
}

objet! {
    pub struct ChaineMidi {
        host_id: Id = "hostID" requis;
        input: EntreeMidi = "input" requis;
        instrument: Option<Box<Plugin>> = "instrument" sauf(None);
        plugins: Liste<Plugin> = "plugins" sauf(Liste::VIDE);
    }
}

objet! {
    pub struct GroupeEntrees {
        id: Id = "id" requis;
        name: String = "name" toujours(String::new());
        inputs: Liste<EntreeGroupe> = "inputs" requis;
        names: Table<String> = "names" sauf(Table::VIDE);
    }
}

objet! {
    /// L'une ou l'autre.
    pub struct EntreeGroupe {
        input: Option<Entree> = "input" sauf(None);
        midi: Option<EntreeMidi> = "midi" sauf(None);
    }
}

impl ChainesEntrees {
    /// Ménage à l'écriture, comme l'app Swift : ni chaîne vide, ni chaîne d'un groupe disparu.
    pub fn menage(&mut self) {
        let groupes: Vec<Id> = self.groups.iter().map(|g| g.id).collect();
        let connu = |cle: &str| cle.get(..36).and_then(Id::parse).is_none_or(|g| groupes.contains(&g));
        let illisibles = self.groups.bruts().next().is_some();
        self.audio.retain(|k, c| !(c.plugins.rien() && c.reste.is_empty()) && (illisibles || connu(k)));
        self.midi.retain(|k, c| !(c.instrument.is_none() && c.plugins.rien() && c.reste.is_empty()) && (illisibles || connu(k)));
    }
}
