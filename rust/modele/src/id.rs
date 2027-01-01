use crate::json::{Curseur, Json};
use std::fmt;

/// Un identifiant. Seize octets ; écrit en majuscules, comme `UUID().uuidString`, lu dans les deux casses.
#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Id(pub [u8; 16]);

impl Id {
    /// Version 4, à partir d'octets pris au hasard.
    pub fn v4(mut b: [u8; 16]) -> Self {
        b[6] = b[6] & 0x0f | 0x40;
        b[8] = b[8] & 0x3f | 0x80;
        Self(b)
    }

    pub fn parse(s: &str) -> Option<Self> {
        let s = s.as_bytes();
        if s.len() != 36 {
            return None;
        }
        let (mut out, mut n) = ([0u8; 16], 0);
        for (i, c) in s.iter().enumerate() {
            if matches!(i, 8 | 13 | 18 | 23) {
                if *c != b'-' {
                    return None;
                }
                continue;
            }
            out[n / 2] = out[n / 2] << 4 | (*c as char).to_digit(16)? as u8;
            n += 1;
        }
        Some(Self(out))
    }
}

impl fmt::Display for Id {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        for (i, b) in self.0.iter().enumerate() {
            if matches!(i, 4 | 6 | 8 | 10) {
                f.write_str("-")?;
            }
            write!(f, "{b:02X}")?;
        }
        Ok(())
    }
}

impl fmt::Debug for Id {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        fmt::Display::fmt(self, f)
    }
}

impl Json for Id {
    fn lire(c: &mut Curseur) -> Option<Self> {
        Self::parse(&String::lire(c)?)
    }
    fn ecrire(&self, texte: &mut String) {
        self.to_string().ecrire(texte);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn upper_case_out_both_in() {
        let id = Id::v4([0xab; 16]);
        assert_eq!(id.to_string(), "ABABABAB-ABAB-4BAB-ABAB-ABABABABABAB");
        assert_eq!(Id::parse(&id.to_string().to_lowercase()), Some(id));
        for bad in [
            "",
            "ABABABAB-ABAB-4BAB-ABAB-ABABABABABA",
            "ABABABABAABAB-4BAB-ABAB-ABABABABABAB",
            "GBABABAB-ABAB-4BAB-ABAB-ABABABABABAB",
        ] {
            assert_eq!(Id::parse(bad), None, "{bad}");
        }
    }
}
