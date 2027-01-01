//! Lire et écrire le fichier sans rien perdre (P-06).
//!
//! Le texte est vérifié une fois ([`valider`]), puis lu en une passe par un [`Curseur`], sans arbre intermédiaire. Ce qu'un type ne
//! connaît pas, ou ne sait pas lire, est gardé en texte brut dans son [`Reste`] et réécrit tel quel : aucun nombre n'est donc arrondi.

use std::borrow::Cow;
use std::collections::BTreeMap;
use std::fmt::Write;
use std::sync::Arc;

/// Comme `JSONDecoder` : au-delà, le fichier est illisible plutôt que dangereux pour la pile.
const PROFONDEUR: usize = 512;

/// Une valeur JSON gardée comme elle est écrite, partagée entre les copies.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Brut(pub Arc<str>);

impl Brut {
    pub fn de(valeur: &impl Json) -> Self {
        let mut texte = String::new();
        valeur.ecrire(&mut texte);
        Self(texte.into())
    }

    /// Cet identifiant y est écrit quelque part.
    pub fn cite(&self, id: crate::Id) -> bool {
        self.0.to_ascii_uppercase().contains(&id.to_string())
    }

    pub fn lire<T: Json>(&self) -> Option<T> {
        lire(&self.0)
    }
}

/// Une valeur qui se lit et s'écrit. Après un `lire` raté, la position du curseur ne compte plus : l'appelant y revient.
pub trait Json: Sized {
    fn lire(c: &mut Curseur) -> Option<Self>;
    fn ecrire(&self, texte: &mut String);
}

/// Lit un texte DÉJÀ vérifié.
pub fn lire<T: Json>(texte: &str) -> Option<T> {
    T::lire(&mut Curseur { texte, i: 0 })
}

/// Le JSON est bien formé, et pas trop profond.
pub fn valider(octets: &[u8]) -> Result<&str, String> {
    let octets = octets.strip_prefix(b"\xef\xbb\xbf").unwrap_or(octets);
    let texte = std::str::from_utf8(octets).map_err(|e| e.to_string())?;
    let mut lecteur = serde_json::Deserializer::from_str(texte);
    <&serde_json::value::RawValue as serde::Deserialize>::deserialize(&mut lecteur).map_err(|e| e.to_string())?;
    lecteur.end().map_err(|e| e.to_string())?;
    let (mut niveau, mut c) = (0usize, Curseur { texte, i: 0 });
    while let Some(b) = c.octet() {
        match b {
            b'"' => c.chaine(),
            b'{' | b'[' => {
                niveau += 1;
                c.i += 1;
            }
            b'}' | b']' => {
                niveau -= 1;
                c.i += 1;
            }
            _ => c.i += 1,
        }
        if niveau > PROFONDEUR {
            return Err(format!("nested deeper than {PROFONDEUR} levels"));
        }
    }
    Ok(texte)
}

pub struct Curseur<'a> {
    texte: &'a str,
    i: usize,
}

impl<'a> Curseur<'a> {
    /// Le prochain octet, les blancs passés.
    fn octet(&mut self) -> Option<u8> {
        let b = self.texte.as_bytes();
        while matches!(b.get(self.i), Some(b' ' | b'\n' | b'\r' | b'\t')) {
            self.i += 1;
        }
        b.get(self.i).copied()
    }

    /// Passe une chaîne, guillemets compris.
    fn chaine(&mut self) {
        let b = self.texte.as_bytes();
        self.i += 1;
        while b[self.i] != b'"' {
            self.i += if b[self.i] == b'\\' { 2 } else { 1 };
        }
        self.i += 1;
    }

    /// Passe une valeur et rend son texte.
    fn brut(&mut self) -> &'a str {
        let premier = self.octet();
        let debut = self.i;
        match premier {
            Some(b'"') => self.chaine(),
            Some(b'{' | b'[') => {
                let mut niveau = 0;
                loop {
                    match self.texte.as_bytes()[self.i] {
                        b'"' => {
                            self.chaine();
                            continue;
                        }
                        b'{' | b'[' => niveau += 1,
                        b'}' | b']' => niveau -= 1,
                        _ => {}
                    }
                    self.i += 1;
                    if niveau == 0 {
                        break;
                    }
                }
            }
            _ => {
                let b = self.texte.as_bytes();
                while !matches!(b.get(self.i), None | Some(b',' | b'}' | b']' | b' ' | b'\n' | b'\r' | b'\t')) {
                    self.i += 1;
                }
            }
        }
        &self.texte[debut..self.i]
    }

    fn mot(&mut self) -> Cow<'a, str> {
        let brut = self.brut();
        // Une demi-paire Unicode ne se lit pas : chaîne gardée brute par l'appelant, clé prise telle quelle.
        chaine(brut).unwrap_or(Cow::Borrowed(brut))
    }

    pub fn est_une_chaine(&mut self) -> bool {
        self.octet() == Some(b'"')
    }

    /// Le mot rangé sous `cle` dans l'objet qui vient, sans avancer.
    pub fn mot_de(&mut self, cle: &str) -> Option<String> {
        let (debut, mut mot) = (self.i, None);
        self.objet(&mut Reste::default(), |k, c| {
            let brut = c.brut();
            if k == cle {
                mot = chaine(brut).map(Cow::into_owned);
            }
            true
        });
        self.i = debut;
        mot
    }

    /// Essaie de lire ; revient au départ en cas d'échec.
    pub fn essayer<T>(&mut self, lire: impl FnOnce(&mut Self) -> Option<T>) -> Option<T> {
        let debut = self.i;
        lire(self).or_else(|| {
            self.i = debut;
            None
        })
    }

    /// Chaque champ d'un objet. `lu` rend faux quand la valeur ne se lit pas : elle est alors rangée dans `reste`.
    pub fn objet(&mut self, reste: &mut Reste, mut lu: impl FnMut(&str, &mut Self) -> bool) -> Option<()> {
        if self.octet()? != b'{' {
            return None;
        }
        self.i += 1;
        while self.octet()? != b'}' {
            if self.octet() == Some(b',') {
                self.i += 1;
            }
            self.octet();
            let cle = self.mot();
            self.octet(); // « : »
            self.i += 1;
            self.octet();
            let debut = self.i;
            if !lu(&cle, self) {
                self.i = debut;
                reste.garder(&cle, self.brut());
            }
        }
        self.i += 1;
        Some(())
    }

    /// Chaque élément d'une liste.
    pub fn liste(&mut self, mut lu: impl FnMut(&mut Self) -> Option<()>) -> Option<()> {
        if self.octet()? != b'[' {
            return None;
        }
        self.i += 1;
        while self.octet()? != b']' {
            if self.octet() == Some(b',') {
                self.i += 1;
            }
            self.octet();
            lu(self)?;
        }
        self.i += 1;
        Some(())
    }
}

fn chaine(brut: &str) -> Option<Cow<'_, str>> {
    let dedans = brut.strip_prefix('"')?.strip_suffix('"')?;
    if dedans.contains('\\') { serde_json::from_str(brut).ok().map(Cow::Owned) } else { Some(Cow::Borrowed(dedans)) }
}

/// Les champs inconnus et les valeurs illisibles d'un objet. Huit octets quand il n'y a rien.
#[derive(Clone, Debug, Default, PartialEq)]
#[allow(clippy::type_complexity)]
pub struct Reste(Option<Box<Vec<(Box<str>, Brut)>>>);

impl Reste {
    fn garder(&mut self, cle: &str, brut: &str) {
        self.0.get_or_insert_default().push((cle.into(), Brut(brut.into())));
    }

    pub fn get(&self, cle: &str) -> Option<&Brut> {
        self.iter().find(|(k, _)| &**k == cle).map(|(_, v)| v)
    }

    pub fn iter(&self) -> impl Iterator<Item = &(Box<str>, Brut)> {
        self.0.iter().flat_map(|v| v.iter())
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_none()
    }

    pub fn oublier(&mut self, cle: &str) {
        if let Some(v) = &mut self.0 {
            v.retain(|(k, _)| &**k != cle);
        }
        self.0.take_if(|v| v.is_empty());
    }

    /// Ces clés redeviennent ce qu'elles étaient dans `avant`.
    pub fn reprendre(&mut self, avant: &Self, cles: &[&str]) {
        cles.iter().for_each(|cle| self.oublier(cle));
        for (cle, brut) in avant.iter().filter(|(k, _)| cles.contains(&&**k)) {
            self.0.get_or_insert_default().push((cle.clone(), brut.clone()));
        }
    }
}

/// Un objet en cours d'écriture.
pub struct Champs<'a> {
    texte: &'a mut String,
    vide: bool,
}

impl<'a> Champs<'a> {
    pub fn nouveau(texte: &'a mut String) -> Self {
        texte.push('{');
        Self { texte, vide: true }
    }

    pub fn champ(&mut self, cle: &str, valeur: &impl Json) {
        if !std::mem::take(&mut self.vide) {
            self.texte.push(',');
        }
        ecrire_chaine(cle, self.texte);
        self.texte.push(':');
        valeur.ecrire(self.texte);
    }

    /// Ce que le type ne connaît pas ; `connues` a déjà été écrit.
    pub fn finir(mut self, reste: &Reste, connues: &[&str]) {
        for (cle, brut) in reste.iter().filter(|(k, _)| !connues.contains(&&**k)) {
            self.champ(cle, brut);
        }
        self.texte.push('}');
    }
}

fn ecrire_chaine(s: &str, texte: &mut String) {
    if s.bytes().all(|b| b >= 0x20 && b != b'"' && b != b'\\') {
        let _ = write!(texte, "\"{s}\"");
    } else {
        texte.push_str(&serde_json::to_string(s).expect("une chaîne s'écrit toujours"));
    }
}

/// Met le texte en page, pour un fichier lisible (M-PRJ-06). Les valeurs ne sont pas touchées.
pub fn mettre_en_page(compact: &str) -> String {
    let b = compact.as_bytes();
    let mut out = String::with_capacity(compact.len() * 2);
    let mut niveau = 0;
    let mut i = 0;
    let ligne = |out: &mut String, niveau: usize| {
        out.push('\n');
        out.extend(std::iter::repeat_n("  ", niveau));
    };
    while i < b.len() {
        let c = b[i];
        match c {
            b'"' => {
                let mut passe = Curseur { texte: compact, i };
                passe.chaine();
                out.push_str(&compact[i..passe.i]);
                i = passe.i;
                continue;
            }
            b'{' | b'[' => {
                out.push(c as char);
                let suivant = b[i + 1..].iter().position(|b| !b.is_ascii_whitespace()).map(|n| i + 1 + n);
                if let Some(fin) = suivant.filter(|n| matches!(b[*n], b'}' | b']')) {
                    out.push(b[fin] as char);
                    i = fin;
                } else {
                    niveau += 1;
                    ligne(&mut out, niveau);
                }
            }
            b'}' | b']' => {
                niveau -= 1;
                ligne(&mut out, niveau);
                out.push(c as char);
            }
            b',' => {
                out.push(',');
                ligne(&mut out, niveau);
            }
            b':' => out.push_str(": "),
            _ if c.is_ascii_whitespace() => {}
            _ => out.push(c as char), // hors des chaînes, tout est ASCII
        }
        i += 1;
    }
    out
}

impl Json for Brut {
    fn lire(c: &mut Curseur) -> Option<Self> {
        Some(Self(c.brut().into()))
    }
    fn ecrire(&self, texte: &mut String) {
        texte.push_str(&self.0);
    }
}

impl Json for bool {
    fn lire(c: &mut Curseur) -> Option<Self> {
        c.brut().parse().ok()
    }
    fn ecrire(&self, texte: &mut String) {
        texte.push_str(if *self { "true" } else { "false" });
    }
}

impl Json for i64 {
    /// `1.0` est un entier, comme pour `JSONDecoder`.
    fn lire(c: &mut Curseur) -> Option<Self> {
        let brut = c.brut();
        brut.parse().ok().or_else(|| nombre(brut).filter(|d| d.fract() == 0.0 && d.abs() < 9e15).map(|d| d as i64))
    }
    fn ecrire(&self, texte: &mut String) {
        let _ = write!(texte, "{self}");
    }
}

/// Un nombre JSON : `inf` et `nan`, que Rust sait lire, n'en sont pas.
fn nombre(brut: &str) -> Option<f64> {
    brut.starts_with(|c: char| c == '-' || c.is_ascii_digit())
        .then(|| brut.parse().ok())
        .flatten()
        .filter(|d: &f64| d.is_finite())
}

impl Json for f64 {
    fn lire(c: &mut Curseur) -> Option<Self> {
        nombre(c.brut())
    }
    fn ecrire(&self, texte: &mut String) {
        debug_assert!(self.is_finite());
        let _ = write!(texte, "{self}");
    }
}

/// Un `Float` reste un `Float` : écrit avec le moins de chiffres qui le redonnent.
impl Json for f32 {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let brut = c.brut();
        nombre(brut).and_then(|_| brut.parse().ok()).filter(|f: &f32| f.is_finite())
    }
    fn ecrire(&self, texte: &mut String) {
        debug_assert!(self.is_finite());
        let _ = write!(texte, "{self}");
    }
}

impl Json for String {
    fn lire(c: &mut Curseur) -> Option<Self> {
        chaine(c.brut()).map(Cow::into_owned)
    }
    fn ecrire(&self, texte: &mut String) {
        ecrire_chaine(self, texte);
    }
}

impl<T: Json> Json for Option<T> {
    /// `null` n'est pas lu : il est gardé, et réécrit tant que le champ reste vide.
    fn lire(c: &mut Curseur) -> Option<Self> {
        T::lire(c).map(Some)
    }
    fn ecrire(&self, texte: &mut String) {
        match self {
            Some(v) => v.ecrire(texte),
            None => texte.push_str("null"),
        }
    }
}

macro_rules! derriere {
    ($($p:ident)*) => {$(
        impl<T: Json> Json for $p<T> {
            fn lire(c: &mut Curseur) -> Option<Self> {
                T::lire(c).map($p::new)
            }
            fn ecrire(&self, texte: &mut String) {
                (**self).ecrire(texte);
            }
        }
    )*};
}
derriere!(Box Arc);

/// Une liste où tout doit se lire ; sinon elle est gardée brute en entier.
impl<T: Json> Json for Vec<T> {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let mut out = vec![];
        c.liste(|c| {
            out.push(T::lire(c)?);
            Some(())
        })?;
        Some(out)
    }
    fn ecrire(&self, texte: &mut String) {
        ecrire_liste(self.iter(), texte);
    }
}

fn ecrire_liste<'a, T: Json + 'a>(elements: impl Iterator<Item = &'a T>, texte: &mut String) {
    texte.push('[');
    for (i, e) in elements.enumerate() {
        if i > 0 {
            texte.push(',');
        }
        e.ecrire(texte);
    }
    texte.push(']');
}

/// Une liste dont les éléments illisibles sont gardés bruts, chacun avec le nombre d'éléments lus avant lui.
#[derive(Clone, Debug, PartialEq)]
pub struct Liste<T> {
    lus: Vec<T>,
    #[allow(clippy::box_collection)] // huit octets quand il n'y a rien, au lieu de vingt-quatre
    bruts: Option<Box<Vec<(usize, Brut)>>>,
}

impl<T> Liste<T> {
    pub const VIDE: Self = Self { lus: vec![], bruts: None };

    /// Ce qui n'a pas pu être lu.
    pub fn bruts(&self) -> impl Iterator<Item = &Brut> {
        self.bruts.iter().flat_map(|v| v.iter().map(|(_, b)| b))
    }

    /// Ni élément lu, ni élément gardé.
    pub fn rien(&self) -> bool {
        self.lus.is_empty() && self.bruts.is_none()
    }

    /// Ne garde que les éléments lus qui conviennent ; les autres restent à leur place.
    pub fn garder(&mut self, mut ok: impl FnMut(&T) -> bool) {
        let gardes: Vec<bool> = self.lus.iter().map(&mut ok).collect();
        for (n, _) in self.bruts.iter_mut().flat_map(|v| v.iter_mut()) {
            *n = gardes.iter().take(*n).filter(|g| **g).count();
        }
        let mut g = gardes.into_iter();
        self.lus.retain(|_| g.next().unwrap_or(true));
    }

    /// Insère en tête : ce qui était gardé reste derrière ce qu'il suivait.
    pub fn en_tete(&mut self, element: T) {
        self.lus.insert(0, element);
        for (n, _) in self.bruts.iter_mut().flat_map(|v| v.iter_mut()) {
            *n += 1;
        }
    }
}

impl<T> Default for Liste<T> {
    fn default() -> Self {
        Self::VIDE
    }
}

impl<T> From<Vec<T>> for Liste<T> {
    fn from(lus: Vec<T>) -> Self {
        Self { lus, bruts: None }
    }
}

impl<T> std::ops::Deref for Liste<T> {
    type Target = Vec<T>;
    fn deref(&self) -> &Vec<T> {
        &self.lus
    }
}

impl<T> std::ops::DerefMut for Liste<T> {
    fn deref_mut(&mut self) -> &mut Vec<T> {
        &mut self.lus
    }
}

impl<'a, T> IntoIterator for &'a Liste<T> {
    type Item = &'a T;
    type IntoIter = std::slice::Iter<'a, T>;
    fn into_iter(self) -> Self::IntoIter {
        self.lus.iter()
    }
}

impl<T: Json> Json for Liste<T> {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let mut out = Self::VIDE;
        c.liste(|c| {
            let debut = c.i;
            match T::lire(c) {
                Some(v) => out.lus.push(v),
                None => {
                    c.i = debut;
                    out.bruts.get_or_insert_default().push((out.lus.len(), Brut(c.brut().into())));
                }
            }
            Some(())
        })?;
        out.lus.shrink_to_fit();
        Some(out)
    }

    fn ecrire(&self, texte: &mut String) {
        let Some(bruts) = &self.bruts else { return ecrire_liste(self.lus.iter(), texte) };
        let (mut bruts, mut vide) = (bruts.iter().peekable(), true);
        let mut virgule = |texte: &mut String| {
            if !std::mem::take(&mut vide) {
                texte.push(',');
            }
        };
        texte.push('[');
        for i in 0..=self.lus.len() {
            while let Some((_, b)) = bruts.next_if(|(n, _)| *n <= i || i == self.lus.len()) {
                virgule(texte);
                b.ecrire(texte);
            }
            if let Some(v) = self.lus.get(i) {
                virgule(texte);
                v.ecrire(texte);
            }
        }
        texte.push(']');
    }
}

/// Un objet dont les clés sont des données (`names`, `audio`…). Une valeur illisible y est gardée à part.
#[derive(Clone, Debug, PartialEq)]
pub struct Table<T> {
    lus: BTreeMap<String, T>,
    reste: Reste,
}

impl<T> Table<T> {
    pub const VIDE: Self = Self { lus: BTreeMap::new(), reste: Reste(None) };

    pub fn rien(&self) -> bool {
        self.lus.is_empty() && self.reste.is_empty()
    }
}

impl<T> std::ops::Deref for Table<T> {
    type Target = BTreeMap<String, T>;
    fn deref(&self) -> &BTreeMap<String, T> {
        &self.lus
    }
}

impl<T> std::ops::DerefMut for Table<T> {
    fn deref_mut(&mut self) -> &mut BTreeMap<String, T> {
        &mut self.lus
    }
}

impl<T: Json> Json for Table<T> {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let (mut lus, mut reste) = (BTreeMap::new(), Reste::default());
        c.objet(&mut reste, |cle, c| T::lire(c).map(|v| lus.insert(cle.into(), v)).is_some())?;
        Some(Self { lus, reste })
    }
    fn ecrire(&self, texte: &mut String) {
        let mut champs = Champs::nouveau(texte);
        for (cle, v) in &self.lus {
            champs.champ(cle, v);
        }
        champs.finir(&self.reste, &[]);
    }
}

/// Déclare un objet du fichier : ses champs, leur clé, et comment chacun s'absente.
///
/// - `requis` : sans lui, l'objet ne se lit pas (il est gardé brut par la liste qui le porte) ;
/// - `toujours(d)` : vaut `d` s'il manque, toujours écrit ;
/// - `sauf(d)` : vaut `d` s'il manque, écrit seulement s'il en diffère ;
/// - `ancien(d)` : lu dans un vieux fichier, jamais écrit.
///
/// Une valeur illisible laisse le champ à `d` ; l'originale est réécrite tant que le champ n'a pas changé.
#[macro_export]
macro_rules! objet {
    ($(#[$a:meta])* pub struct $nom:ident { $($(#[$fa:meta])* $f:ident: $t:ty = $cle:literal $mode:ident $(($d:expr))?;)* }) => {
        $(#[$a])*
        #[derive(Clone, Debug, PartialEq)]
        pub struct $nom {
            $($(#[$fa])* pub $f: $t,)*
            /// Ce que cette version ne comprend pas.
            pub reste: $crate::json::Reste,
        }

        impl $nom {
            pub const CLES: &'static [&'static str] = &[$($cle),*];
        }

        impl $crate::json::Json for $nom {
            fn lire(c: &mut $crate::json::Curseur) -> Option<Self> {
                let mut reste = $crate::json::Reste::default();
                $(let mut $f: Option<$t> = None;)*
                c.objet(&mut reste, |cle, c| match cle {
                    $($cle => { $f = $crate::json::Json::lire(c); $f.is_some() })*
                    _ => false,
                })?;
                Some(Self { $($f: $crate::objet!(@lu $mode $f $(($d))?),)* reste })
            }

            fn ecrire(&self, texte: &mut String) {
                let mut champs = $crate::json::Champs::nouveau(texte);
                $($crate::objet!(@ecrit $mode self champs $f $cle $(($d))?);)*
                champs.finir(&self.reste, Self::CLES);
            }
        }
    };
    (@lu requis $f:ident) => { $f? };
    (@lu $mode:ident $f:ident ($d:expr)) => { $f.unwrap_or_else(|| $d) };
    (@ecrit requis $s:ident $c:ident $f:ident $cle:literal) => { $c.champ($cle, &$s.$f) };
    (@ecrit toujours $s:ident $c:ident $f:ident $cle:literal ($d:expr)) => {
        match $s.reste.get($cle) {
            Some(brut) if $s.$f == $d => $c.champ($cle, brut),
            _ => $c.champ($cle, &$s.$f),
        }
    };
    (@ecrit sauf $s:ident $c:ident $f:ident $cle:literal ($d:expr)) => {
        if $s.$f != $d { $c.champ($cle, &$s.$f) } else if let Some(brut) = $s.reste.get($cle) { $c.champ($cle, brut) }
    };
    (@ecrit ancien $s:ident $c:ident $f:ident $cle:literal ($d:expr)) => {
        if let (true, Some(brut)) = ($s.$f == $d, $s.reste.get($cle)) { $c.champ($cle, brut) }
    };
}

/// Un choix écrit en toutes lettres. Un mot inconnu ne se lit pas : il est gardé, et le défaut s'applique.
#[macro_export]
macro_rules! mots {
    ($(#[$a:meta])* pub enum $nom:ident { $($v:ident = $mot:literal),* $(,)? }) => {
        $(#[$a])*
        #[derive(Clone, Copy, Debug, PartialEq, Eq)]
        pub enum $nom { $($v),* }

        impl $nom {
            pub const TOUS: &'static [Self] = &[$(Self::$v),*];

            pub fn mot(self) -> &'static str {
                match self { $(Self::$v => $mot),* }
            }
        }

        impl $crate::json::Json for $nom {
            fn lire(c: &mut $crate::json::Curseur) -> Option<Self> {
                let mot = <String as $crate::json::Json>::lire(c)?;
                Self::TOUS.iter().copied().find(|v| v.mot() == mot)
            }
            fn ecrire(&self, texte: &mut String) {
                <String as $crate::json::Json>::ecrire(&self.mot().into(), texte);
            }
        }
    };
}

#[cfg(test)]
mod tests {
    use super::*;

    mots! { pub enum Mode { A = "a", B = "b" } }
    objet! {
        pub struct Essai {
            id: i64 = "id" requis;
            nom: String = "nom" toujours(String::from("x"));
            mode: Mode = "mode" sauf(Mode::A);
            gain: f32 = "gain" sauf(0.0);
            vieux: f32 = "vieux" ancien(0.0);
            dedans: Liste<Essai> = "dedans" sauf(Liste::VIDE);
        }
    }

    fn aller_retour(texte: &str) -> String {
        let mut out = String::new();
        lire::<Essai>(valider(texte.as_bytes()).unwrap()).unwrap().ecrire(&mut out);
        out
    }

    #[test]
    fn unknown_fields_and_values_come_back_untouched() {
        let t = r#"{"id":1,"nom":"é\n\"","mode":"futur","gain":-3.2,"dedans":[{"id":2,"nom":"y","z":1e400},{"sans":"id"},7,{"id":3,"nom":null}],"grand":9007199254740993,"x":{"a":[1.10, null]}}"#;
        assert_eq!(aller_retour(t), t);
    }

    #[test]
    fn a_value_set_by_the_user_wins_over_the_kept_one() {
        let mut e: Essai = lire(r#"{"id":1,"mode":"futur"}"#).unwrap();
        e.mode = Mode::B;
        assert_eq!(&*Brut::de(&e).0, r#"{"id":1,"nom":"x","mode":"b"}"#);
    }

    #[test]
    fn defaults_and_old_keys_are_not_written() {
        assert_eq!(aller_retour(r#" { "id" : 1.0 , "gain" : 0, "vieux": 2, "dedans": [ ] } "#), r#"{"id":1,"nom":"x"}"#);
    }

    #[test]
    fn a_required_field_is_required() {
        for t in ["{}", r#"{"id":"1"}"#, r#"{"id":1.5}"#, "[]", "3"] {
            assert_eq!(lire::<Essai>(t), None, "{t}");
        }
    }

    #[test]
    fn numbers_are_exact() {
        for t in ["0.1", "-3.2", "5e-324", "1.7976931348623157e308", "0.3333333333333333"] {
            let d: f64 = lire(t).unwrap();
            assert_eq!(lire::<f64>(&Brut::de(&d).0), Some(d));
        }
        assert_eq!(&*Brut::de(&-3.2f32).0, "-3.2");
        assert_eq!(lire::<f32>("1e39"), None);
        assert_eq!(lire::<f64>("true"), None);
    }

    #[test]
    fn what_was_not_read_keeps_its_place_when_the_list_changes() {
        let mut l: Liste<i64> = lire(r#"["a",1,2,"b",3,"c"]"#).unwrap();
        l.garder(|n| *n != 2);
        assert_eq!(&*Brut::de(&l).0, r#"["a",1,"b",3,"c"]"#);
        l.en_tete(0);
        l.push(4);
        assert_eq!(&*Brut::de(&l).0, r#"[0,"a",1,"b",3,"c",4]"#);
        l.clear();
        assert_eq!(&*Brut::de(&l).0, r#"["a","b","c"]"#);
    }

    #[test]
    fn broken_or_bottomless_files_are_refused() {
        assert!(valider(b"{\"a\":1").is_err() && valider(b"{} x").is_err() && valider(b"\"\xff\"").is_err());
        assert!(valider("[".repeat(600).as_bytes()).is_err());
        let profond = format!("{}{}", "[".repeat(513), "]".repeat(513));
        assert!(valider(profond.as_bytes()).unwrap_err().contains("512"));
        assert_eq!(valider(b"\xef\xbb\xbf{}"), Ok("{}"));
    }

    #[test]
    fn layout_changes_nothing_but_spaces() {
        assert_eq!(
            mettre_en_page(r#"{"a":[1,{ }],"b":"x: {,é","c":[ ]}"#),
            "{\n  \"a\": [\n    1,\n    {}\n  ],\n  \"b\": \"x: {,é\",\n  \"c\": []\n}"
        );
    }
}
