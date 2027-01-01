//! L'en-tête d'un fichier de son : WAV, AIFF, FLAC. Rien d'autre n'est lu, le son lui-même reste sur le disque.

use std::fs::File;
use std::io::{self, BufReader, Read, Seek};
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Entete {
    pub canaux: u32,
    pub frequence: f64,
    /// Échantillons par canal.
    pub trames: u64,
}

impl Entete {
    pub fn duree(&self) -> f64 {
        self.trames as f64 / self.frequence
    }

    /// Une erreur `InvalidData` dit ce qui ne va pas dans le fichier.
    pub fn lire(chemin: &Path) -> io::Result<Self> {
        let f = File::open(chemin)?;
        let taille = f.metadata()?.len();
        let mut f = BufReader::with_capacity(512, f);
        let lu = match &octets::<4>(&mut f)? {
            b"RIFF" | b"RF64" | b"BW64" => wav(&mut f, taille),
            b"FORM" => aiff(&mut f, taille),
            b"fLaC" => flac(&mut f),
            debut if debut.starts_with(b"ID3") => flac_apres_id3(&mut f),
            _ => Err(faux("not a WAV, AIFF or FLAC file")),
        }?;
        if lu.canaux == 0 || !(lu.frequence >= 1.0 && lu.frequence.is_finite()) || lu.trames == 0 {
            return Err(faux("the header gives no length"));
        }
        Ok(lu)
    }
}

fn faux(pourquoi: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, pourquoi)
}

fn octets<const N: usize>(f: &mut impl Read) -> io::Result<[u8; N]> {
    let mut b = [0; N];
    f.read_exact(&mut b).map_err(|e| if e.kind() == io::ErrorKind::UnexpectedEof { faux("the file is cut short") } else { e })?;
    Ok(b)
}

fn sauter<F: Seek>(f: &mut BufReader<F>, n: u64) -> io::Result<()> {
    f.seek_relative(i64::try_from(n).map_err(|_| faux("the file is cut short"))?)
}

fn petit(b: &[u8]) -> u64 {
    b.iter().rev().fold(0, |n, o| n << 8 | u64::from(*o))
}

fn grand(b: &[u8]) -> u64 {
    b.iter().fold(0, |n, o| n << 8 | u64::from(*o))
}

/// Un fichier en cours d'écriture, ou coupé, dit une taille qu'il n'a pas : ce qui est là compte.
fn wav<F: Read + Seek>(f: &mut BufReader<F>, taille: u64) -> io::Result<Entete> {
    sauter(f, 4)?;
    if &octets::<4>(f)? != b"WAVE" {
        return Err(faux("not a WAV file"));
    }
    let (mut format, mut grandes) = (None, None);
    loop {
        let (nom, n) = (octets::<4>(f)?, petit(&octets::<4>(f)?));
        match &nom {
            b"ds64" if n >= 24 => {
                let b = octets::<24>(f)?;
                grandes = Some(petit(&b[8..16]));
                sauter(f, n - 24 + n % 2)?;
            }
            b"fmt " if n >= 16 => {
                let b = octets::<16>(f)?;
                format = Some((petit(&b[2..4]), petit(&b[4..8]), petit(&b[12..14])));
                sauter(f, n - 16 + n % 2)?;
            }
            b"data" => {
                let (canaux, frequence, pas) =
                    format.filter(|(_, _, pas)| *pas > 0).ok_or_else(|| faux("no format before the sound"))?;
                let dit = if n == 0xffff_ffff { grandes.unwrap_or(u64::MAX) } else { n };
                let la = taille.saturating_sub(f.stream_position()?);
                return Ok(Entete { canaux: canaux as u32, frequence: frequence as f64, trames: dit.min(la) / pas });
            }
            _ => sauter(f, n + n % 2)?,
        }
    }
}

fn aiff<F: Read + Seek>(f: &mut BufReader<F>, taille: u64) -> io::Result<Entete> {
    sauter(f, 4)?;
    if !matches!(&octets::<4>(f)?, b"AIFF" | b"AIFC") {
        return Err(faux("not an AIFF file"));
    }
    while f.stream_position()? < taille {
        let (nom, n) = (octets::<4>(f)?, grand(&octets::<4>(f)?));
        if &nom == b"COMM" && n >= 18 {
            let b = octets::<18>(f)?;
            // La fréquence est un flottant de 80 bits.
            let exposant = (grand(&b[8..10]) & 0x7fff) as i32;
            let frequence = grand(&b[10..18]) as f64 * 2f64.powi(exposant - 16383 - 63);
            return Ok(Entete { canaux: grand(&b[..2]) as u32, frequence, trames: grand(&b[2..6]) });
        }
        sauter(f, n + n % 2)?;
    }
    Err(faux("no format in this AIFF file"))
}

fn flac(f: &mut impl Read) -> io::Result<Entete> {
    let b = octets::<22>(f)?; // l'en-tête du bloc, puis STREAMINFO, toujours le premier
    if b[0] & 0x7f != 0 {
        return Err(faux("not a FLAC file"));
    }
    let n = grand(&b[14..22]); // 20 bits de fréquence, 3 de canaux, 5 de profondeur, 36 de longueur
    Ok(Entete { canaux: (n >> 41 & 7) as u32 + 1, frequence: (n >> 44) as f64, trames: n & 0xf_ffff_ffff })
}

fn flac_apres_id3<F: Read + Seek>(f: &mut BufReader<F>) -> io::Result<Entete> {
    let b = octets::<6>(f)?;
    sauter(f, b[2..].iter().fold(0, |n, o| n << 7 | u64::from(o & 0x7f)))?;
    if &octets::<4>(f)? != b"fLaC" {
        return Err(faux("not a WAV, AIFF or FLAC file"));
    }
    flac(f)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lire(nom: &str, contenu: &[u8]) -> Result<Entete, String> {
        let p = std::env::temp_dir().join(format!("objekat-son-{}-{nom}", std::process::id()));
        std::fs::write(&p, contenu).unwrap();
        let lu = Entete::lire(&p).map_err(|e| e.to_string());
        std::fs::remove_file(p).unwrap();
        lu
    }

    fn wav(dit: u32, la: usize) -> Vec<u8> {
        let mut b = b"RIFF\0\0\0\0WAVEjunk\x03\0\0\0abc\0fmt \x10\0\0\0\x01\0\x02\0".to_vec();
        b.extend(48000u32.to_le_bytes());
        b.extend(288_000u32.to_le_bytes());
        b.extend([6, 0, 24, 0]);
        b.extend(b"data");
        b.extend(dit.to_le_bytes());
        b.resize(b.len() + la, 0);
        b
    }

    #[test]
    fn the_three_formats_tell_their_length() {
        let stereo = |trames| Ok(Entete { canaux: 2, frequence: 48000.0, trames });
        assert_eq!(lire("a.wav", &wav(6000, 6000)), stereo(1000));
        assert_eq!(lire("b.wav", &wav(6000, 600)), stereo(100)); // coupé
        assert_eq!(lire("c.wav", &wav(u32::MAX, 600)), stereo(100)); // en cours d'écriture

        let mut aiff = b"FORM\0\0\0\0AIFFCOMM\0\0\0\x12\0\x02\0\0\x03\xe8\0\x18".to_vec();
        aiff.extend([0x40, 0x0e, 0xbb, 0x80, 0, 0, 0, 0, 0, 0]);
        assert_eq!(lire("a.aiff", &aiff), stereo(1000));

        let mut flac = b"fLaC\x80\0\0\x22".to_vec();
        flac.extend([0; 10]);
        flac.extend((48000u64 << 44 | 1 << 41 | 23 << 36 | 1000).to_be_bytes());
        assert_eq!(lire("a.flac", &flac), stereo(1000));
        let avec_id3 = [b"ID3\x04\0\0\0\0\0\x05xxxxx".as_slice(), &flac].concat();
        assert_eq!(lire("b.flac", &avec_id3), stereo(1000));
    }

    #[test]
    fn a_file_that_is_not_a_sound_says_why() {
        assert_eq!(lire("d.wav", b"hello world").unwrap_err(), "not a WAV, AIFF or FLAC file");
        assert_eq!(lire("e.wav", b"RI").unwrap_err(), "the file is cut short");
        assert_eq!(lire("f.wav", &wav(0, 0)).unwrap_err(), "the header gives no length");
        assert_eq!(lire("g.wav", b"RIFF\0\0\0\0WAVEfmt \xff\xff\xff\xff").unwrap_err(), "the file is cut short");
    }
}
