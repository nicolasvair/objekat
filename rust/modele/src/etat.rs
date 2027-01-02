//! L'état d'un plugin tel que le fichier le garde (`stateXML`) : une balise `<PLUGIN …>`, ses réglages en attributs. L'état binaire d'un plugin
//! externe y est un attribut, `state`, dans le codage de JUCE.

use crate::json::Brut;
use crate::objet::Plugin;
use std::fmt::Write;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Etat {
    attributs: Vec<(String, String)>,
    /// Ce que la balise contient, tel quel.
    dedans: String,
}

/// Au modèle, jamais dans un état : les courbes et la clé.
const AU_MODELE: [&str; 2] = ["AUTOMATIONCURVE", "SIDECHAINCONNECTIONS"];
const AU_MODELE_AUSSI: [&str; 3] = ["sidechainSourceID", "objBridgeRank", "sidechainTrigger"];

impl Etat {
    /// D'un effet interne aux réglages de départ.
    pub fn interne(identifiant: &str) -> Self {
        Self { attributs: vec![("type".into(), identifiant.into())], dedans: String::new() }
    }

    pub fn de(p: &Plugin) -> Option<Self> {
        Self::lire(&p.state_xml.as_ref()?.lire::<String>()?)
    }

    /// Rien si ce n'est pas l'état d'un plugin.
    pub fn lire(xml: &str) -> Option<Self> {
        let (_, mut reste) = xml.split_once("<PLUGIN")?;
        let mut attributs = vec![];
        let seule = loop {
            reste = reste.trim_start();
            if let Some(r) = reste.strip_prefix("/>") {
                reste = r;
                break true;
            }
            if let Some(r) = reste.strip_prefix('>') {
                reste = r;
                break false;
            }
            let (cle, suite) = reste.split_once('=')?;
            let suite = suite.trim_start();
            let guillemet = suite.chars().next().filter(|c| matches!(c, '"' | '\''))?;
            let (valeur, suite) = suite[1..].split_once(guillemet)?;
            attributs.push((cle.trim_end().to_owned(), en_clair(valeur)));
            reste = suite;
        };
        let dedans = if seule { "" } else { reste.rsplit_once("</PLUGIN")?.0 };
        attributs.retain(|(k, _)| !AU_MODELE_AUSSI.contains(&&**k));
        let dedans = AU_MODELE.iter().fold(dedans.trim().to_owned(), |d, nom| sans(&d, nom));
        Some(Self { attributs, dedans })
    }

    pub fn texte(&self) -> String {
        let mut t = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\r\n\r\n<PLUGIN");
        for (k, v) in &self.attributs {
            t += " ";
            t += k;
            t += "=\"";
            code(v, &mut t);
            t += "\"";
        }
        if self.dedans.trim().is_empty() {
            return t + "/>\r\n";
        }
        t + ">" + &self.dedans + "</PLUGIN>\r\n"
    }

    pub fn brut(&self) -> Brut {
        Brut::de(&self.texte())
    }

    pub fn get(&self, cle: &str) -> Option<&str> {
        self.attributs.iter().find(|(k, _)| k == cle).map(|(_, v)| v.as_str())
    }

    pub fn poser(&mut self, cle: &str, valeur: impl Into<String>) {
        let valeur = valeur.into();
        match self.attributs.iter_mut().find(|(k, _)| k == cle) {
            Some((_, v)) => *v = valeur,
            None => self.attributs.push((cle.into(), valeur)),
        }
    }

    /// Comme JUCE lit un nombre : ce qui n'en est pas un vaut zéro.
    pub fn nombre(&self, cle: &str) -> Option<f32> {
        self.get(cle).map(|v| v.trim().parse::<f64>().unwrap_or(0.0) as f32)
    }

    /// Un nombre écrit en hexadécimal.
    pub fn hexa(&self, cle: &str) -> i32 {
        u32::from_str_radix(self.get(cle).unwrap_or(""), 16).unwrap_or(0) as i32
    }

    /// L'état binaire ; vide s'il n'y en a pas.
    pub fn octets(&self) -> Vec<u8> {
        self.get("state").and_then(depuis_juce).unwrap_or_default()
    }

    pub fn poser_octets(&mut self, octets: &[u8]) {
        self.poser("state", vers_juce(octets));
    }

    /// Les entrées et sorties qu'il avait.
    pub fn largeur(&self) -> Option<Vec<u8>> {
        self.get("base64:layout").and_then(depuis_juce)
    }

    pub fn poser_largeur(&mut self, octets: &[u8]) {
        self.poser("base64:layout", vers_juce(octets));
    }
}

fn en_clair(t: &str) -> String {
    let (mut out, mut reste) = (String::with_capacity(t.len()), t);
    while let Some((avant, suite)) = reste.split_once('&') {
        out += avant;
        let c = suite.split_once(';').and_then(|(nom, apres)| {
            let c = match nom {
                "amp" => '&',
                "lt" => '<',
                "gt" => '>',
                "quot" => '"',
                "apos" => '\'',
                _ => {
                    let n = nom.strip_prefix('#')?;
                    let n = n.strip_prefix(['x', 'X']).map_or_else(|| n.parse().ok(), |h| u32::from_str_radix(h, 16).ok());
                    char::from_u32(n?)?
                }
            };
            Some((c, apres))
        });
        match c {
            Some((c, apres)) => {
                out.push(c);
                reste = apres;
            }
            None => {
                out.push('&');
                reste = suite;
            }
        }
    }
    out + reste
}

fn code(t: &str, out: &mut String) {
    for c in t.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            c if c < ' ' => _ = write!(out, "&#{};", c as u32),
            c => out.push(c),
        }
    }
}

/// `xml` sans les balises de ce nom.
fn sans(xml: &str, nom: &str) -> String {
    let (ouvre, ferme) = (format!("<{nom}"), format!("</{nom}>"));
    let (mut out, mut reste) = (String::new(), xml);
    while let Some(i) = reste.find(&ouvre) {
        out += &reste[..i];
        let la = &reste[i..];
        // `>` est toujours codé dans un attribut.
        let fin = la.find('>').map_or(la.len(), |f| f + 1);
        reste = if la[..fin].ends_with("/>") { &la[fin..] } else { la.split_once(&ferme).map_or("", |(_, r)| r) };
    }
    out + reste
}

const LETTRES: &[u8; 64] = b".ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+";

/// `taille.lettres`, six bits par lettre, les premiers d'abord (`MemoryBlock::toBase64Encoding`).
pub fn vers_juce(octets: &[u8]) -> String {
    let mut t = format!("{}.", octets.len());
    t.reserve(octets.len() * 4 / 3 + 2);
    let (mut bits, mut n) = (0u32, 0);
    for o in octets {
        bits |= u32::from(*o) << n;
        n += 8;
        while n >= 6 {
            t.push(LETTRES[(bits & 63) as usize] as char);
            (bits, n) = (bits >> 6, n - 6);
        }
    }
    if n > 0 {
        t.push(LETTRES[(bits & 63) as usize] as char);
    }
    t
}

pub fn depuis_juce(t: &str) -> Option<Vec<u8>> {
    let (taille, lettres) = t.split_once('.')?;
    let taille: usize = taille.trim().parse().ok()?;
    // Un fichier abîmé peut annoncer n'importe quoi.
    let mut out = Vec::with_capacity(taille.min(lettres.len()));
    let (mut bits, mut n) = (0u32, 0);
    for c in lettres.bytes() {
        let Some(v) = LETTRES.iter().position(|l| *l == c) else { continue };
        bits |= (v as u32) << n;
        n += 6;
        if n >= 8 && out.len() < taille {
            out.push(bits as u8);
            (bits, n) = (bits >> 8, n - 8);
        }
    }
    (out.len() == taille || lettres.len() * 6 >= taille * 8).then_some(out)
}

/// Le codage de tout le monde.
pub fn base64(octets: &[u8]) -> String {
    const L: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut t = String::with_capacity(octets.len().div_ceil(3) * 4);
    for trois in octets.chunks(3) {
        let v = trois.iter().enumerate().fold(0u32, |v, (i, o)| v | u32::from(*o) << (16 - 8 * i));
        for k in 0..4 {
            t.push(if k <= trois.len() { L[(v >> (18 - 6 * k) & 63) as usize] as char } else { '=' });
        }
    }
    t
}

/// L'inverse de [`base64`] ; rien si ce n'en est pas.
pub fn depuis_base64(t: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(t.len() / 4 * 3);
    let (mut v, mut bits) = (0u32, 0);
    for c in t.trim_end_matches('=').bytes() {
        let six = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => return None,
        };
        v = v << 6 | u32::from(six);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((v >> bits) as u8);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_state_is_read_and_written_back() {
        let xml = "<?xml version=\"1.0\"?>\n<PLUGIN type=\"vst\" name='a=b &gt; c' gainDb=\"-6.5\" sidechainTrigger=\"1\"\n state=\"3.d\"><A/><AUTOMATIONCURVE p=\"1\"><P/></AUTOMATIONCURVE><B c=\"d\"/></PLUGIN>";
        let e = Etat::lire(xml).unwrap();
        assert_eq!((e.get("name"), e.nombre("gainDb"), e.get("sidechainTrigger")), (Some("a=b > c"), Some(-6.5), None));
        assert_eq!(e.dedans, "<A/><B c=\"d\"/>");
        assert_eq!(Etat::lire(&e.texte()), Some(e));
        assert_eq!(Etat::lire("<P/>"), None);
        let mut e = Etat::interne("reverb");
        e.poser("wet", "a\"\n&é");
        assert_eq!(Etat::lire(&e.texte()), Some(e));
    }

    #[test]
    fn bytes_go_through_the_juce_coding() {
        for n in 0..9 {
            let v: Vec<u8> = (0..n).map(|i| (i * 37 + 200) as u8).collect();
            assert_eq!(depuis_juce(&vers_juce(&v)), Some(v));
        }
        assert_eq!(vers_juce(&[1]), "1.A.");
        assert_eq!(depuis_juce("x"), None);
        assert_eq!(depuis_juce("99999999999.A"), None);
        assert_eq!([base64(b"a"), base64(b"ab"), base64(b"abc")], ["YQ==", "YWI=", "YWJj"]);
    }
}
