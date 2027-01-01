//! Les formes d'onde : lues et réduites dans des fils à part, en pyramide de niveaux.
//! Le fil d'interface ne touche jamais au disque : il demande, et dessine ce qui est arrivé.
use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};

/// Échantillons par case du niveau le plus fin, puis le rapport d'un niveau au suivant.
const BASE: usize = 32;
const STEP: usize = 4;

pub struct Peaks {
    pub duration: f64,
    rate: f64,
    /// Un canal, ou les deux d'un fichier stéréo ; au-delà, tous confondus.
    lanes: Vec<Levels>,
}

/// (min, max) par case, du plus fin au plus grossier.
type Levels = Vec<Vec<[i16; 2]>>;

impl Peaks {
    fn new(rate: f64, frames: usize, lanes: Vec<Vec<[i16; 2]>>) -> Self {
        let pyramid = |base| {
            let mut levels: Levels = vec![base];
            while let Some(last) = levels.last().filter(|l| l.len() > 64) {
                let next = last
                    .chunks(STEP)
                    .map(|c| [c.iter().map(|p| p[0]).min().unwrap_or(0), c.iter().map(|p| p[1]).max().unwrap_or(0)])
                    .collect();
                levels.push(next);
            }
            levels
        };
        Self { duration: frames as f64 / rate, rate, lanes: lanes.into_iter().map(pyramid).collect() }
    }

    pub fn lanes(&self) -> usize {
        self.lanes.len()
    }

    /// L'enveloppe (−1…1) de la plage `[a, b]`, en secondes de fichier. Hors du fichier : rien.
    /// Coût borné : on lit le niveau dont quelques cases couvrent la plage.
    pub fn envelope(&self, lane: usize, a: f64, b: f64) -> Option<(f32, f32)> {
        if b < 0.0 || a >= self.duration {
            return None;
        }
        let levels = self.lanes.get(lane)?;
        let (fa, fb) = (a.max(0.0) * self.rate / BASE as f64, b * self.rate / BASE as f64);
        let mut level = 0;
        let mut size = 1.0;
        while level + 1 < levels.len() && size * STEP as f64 <= fb - fa {
            level += 1;
            size *= STEP as f64;
        }
        let bins = &levels[level];
        let first = ((fa / size) as usize).min(bins.len().checked_sub(1)?);
        let last = ((fb / size) as usize).clamp(first, bins.len() - 1);
        let (lo, hi) = bins[first..=last].iter().fold((i16::MAX, i16::MIN), |(l, h), p| (l.min(p[0]), h.max(p[1])));
        Some((f32::from(lo) / 32767.0, f32::from(hi) / 32767.0))
    }

    /// Tous les canaux à la fois.
    pub fn merged(&self, a: f64, b: f64) -> Option<(f32, f32)> {
        (0..self.lanes())
            .filter_map(|l| self.envelope(l, a, b))
            .reduce(|x, y| (x.0.min(y.0), x.1.max(y.1)))
    }

    pub fn read(path: &Path) -> Result<Self, String> {
        use symphonia::core::errors::Error;
        use symphonia::core::formats::{TrackType, probe::Hint};
        use symphonia::core::io::MediaSourceStream;

        let file = std::fs::File::open(path).map_err(|e| e.to_string())?;
        let mut hint = Hint::new();
        if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
            hint.with_extension(ext);
        }
        let stream = MediaSourceStream::new(Box::new(file), Default::default());
        let err = |e: Error| e.to_string();
        let mut format = symphonia::default::get_probe()
            .probe(&hint, stream, Default::default(), Default::default())
            .map_err(err)?;
        let track = format.default_track(TrackType::Audio).ok_or("aucune piste audio")?;
        let track_id = track.id;
        let params = track.codec_params.as_ref().and_then(|p| p.audio()).ok_or("format audio non décrit")?;
        let mut decoder =
            symphonia::default::get_codecs().make_audio_decoder(params, &Default::default()).map_err(err)?;

        let (mut rate, mut frames) = (0.0, 0);
        let mut base: Vec<Vec<[i16; 2]>> = vec![];
        let mut samples: Vec<f32> = vec![];
        // Une fin tronquée ne jette pas ce qui a été lu.
        while let Ok(Some(packet)) = format.next_packet() {
            if packet.track_id != track_id {
                continue;
            }
            let buf = match decoder.decode(&packet) {
                Ok(b) => b,
                Err(Error::DecodeError(_)) => continue,
                Err(_) => break,
            };
            let channels = buf.spec().channels().count().max(1);
            rate = f64::from(buf.spec().rate());
            samples.resize(buf.samples_interleaved(), 0.0);
            buf.copy_to_slice_interleaved(&mut samples);
            let lanes = if channels == 2 { 2 } else { 1 };
            base.resize(lanes.max(base.len()), vec![]);
            for frame in samples.chunks_exact(channels) {
                for (lane, bins) in base.iter_mut().enumerate() {
                    if frames % BASE == 0 {
                        bins.push([i16::MAX, i16::MIN]);
                    }
                    let Some(bin) = bins.last_mut() else { continue };
                    let heard = if lanes == 2 { &frame[lane..=lane] } else { frame };
                    for s in heard {
                        let v = (s.clamp(-1.0, 1.0) * 32767.0) as i16;
                        *bin = [bin[0].min(v), bin[1].max(v)];
                    }
                }
                frames += 1;
            }
        }
        if frames == 0 || rate <= 0.0 {
            return Err("aucun son lu".into());
        }
        Ok(Self::new(rate, frames, base))
    }
}

#[derive(Clone)]
pub enum Wave {
    Pending,
    Ready(Arc<Peaks>),
    Failed(Arc<str>),
}

type Done = (Arc<PathBuf>, Result<Peaks, String>);

#[derive(Default)]
struct Shared {
    queue: Mutex<(VecDeque<Arc<PathBuf>>, bool)>,
    wake: Condvar,
    done: Mutex<Vec<Done>>,
}

pub struct WaveStore {
    shared: Arc<Shared>,
    known: HashMap<Arc<PathBuf>, Wave>,
    pending: usize,
}

impl WaveStore {
    /// `notify` : appelé depuis un fil de lecture quand une forme d'onde est prête.
    pub fn new(notify: impl Fn() + Send + Sync + Clone + 'static) -> Self {
        let shared = Arc::new(Shared::default());
        let workers = std::thread::available_parallelism().map_or(2, |n| n.get()).saturating_sub(1).clamp(1, 4);
        for _ in 0..workers {
            let (shared, notify) = (shared.clone(), notify.clone());
            std::thread::spawn(move || {
                while let Some(path) = next(&shared) {
                    // Un fichier abîmé qui ferait paniquer le décodeur ne coûte que sa forme d'onde.
                    let read = std::panic::catch_unwind(|| Peaks::read(&path)).unwrap_or(Err("décodage interrompu".into()));
                    if let Ok(mut d) = shared.done.lock() {
                        d.push((path, read));
                    }
                    notify();
                }
            });
        }
        Self { shared, known: HashMap::new(), pending: 0 }
    }

    /// À appeler une fois par image.
    pub fn collect(&mut self) {
        let done = self.shared.done.lock().map(|mut d| std::mem::take(&mut *d)).unwrap_or_default();
        for (path, read) in done {
            self.pending -= 1;
            let wave = match read {
                Ok(p) => Wave::Ready(Arc::new(p)),
                Err(e) => Wave::Failed(e.into()),
            };
            self.known.insert(path, wave);
        }
    }

    pub fn get(&mut self, path: &Arc<PathBuf>) -> Wave {
        if let Some(w) = self.known.get(path) {
            return w.clone();
        }
        self.known.insert(path.clone(), Wave::Pending);
        self.pending += 1;
        if let Ok(mut q) = self.shared.queue.lock() {
            q.0.push_back(path.clone());
        }
        self.shared.wake.notify_one();
        Wave::Pending
    }

    pub fn pending(&self) -> usize {
        self.pending
    }
}

impl Drop for WaveStore {
    fn drop(&mut self) {
        if let Ok(mut q) = self.shared.queue.lock() {
            q.0.clear();
            q.1 = true;
        }
        self.shared.wake.notify_all();
    }
}

fn next(shared: &Shared) -> Option<Arc<PathBuf>> {
    let mut q = shared.queue.lock().ok()?;
    loop {
        if q.1 {
            return None;
        }
        // La demande la plus récente d'abord : c'est ce qui est à l'écran maintenant.
        if let Some(p) = q.0.pop_back() {
            return Some(p);
        }
        q = shared.wake.wait(q).ok()?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::generate::write_wav;

    fn folder(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("objekat-proto-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn every_level_agrees_with_the_file() {
        let d = folder("niveaux");
        let path = d.join("é.wav");
        // 2 s à 8 kHz stéréo : silence, puis un plateau à +0,5 (gauche) et −0,25 (droite).
        let frames: Vec<[f32; 2]> = (0..16_000).map(|i| if i < 8_000 { [0.0; 2] } else { [0.5, -0.25] }).collect();
        write_wav(&path, 8_000, &frames).unwrap();
        let p = Peaks::read(&path).unwrap();
        assert!((p.duration - 2.0).abs() < 1e-9 && p.lanes() == 2 && p.lanes[0].len() > 2);
        for width in [0.001, 0.05, 0.4] {
            let near = |x: f32, y: f32| (x - y).abs() < 0.001;
            let (lo, hi) = p.merged(0.2, 0.2 + width).unwrap();
            assert!(near(lo, 0.0) && near(hi, 0.0), "silence, largeur {width}");
            let (lo, hi) = p.merged(1.5, 1.5 + width).unwrap();
            assert!(near(lo, -0.25) && near(hi, 0.5), "plateau, largeur {width}");
        }
        assert!(p.merged(2.5, 3.0).is_none() && p.merged(-2.0, -1.0).is_none());
        let (left, right) = (p.envelope(0, 1.5, 1.6).unwrap(), p.envelope(1, 1.5, 1.6).unwrap());
        assert!(left.0 > 0.49 && right.1 < -0.24, "un canal par voie");
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn loading_happens_elsewhere_and_errors_are_kept() {
        let d = folder("fils");
        let (good, bad, missing) = (d.join("a.wav"), d.join("b.wav"), d.join("absent.wav"));
        write_wav(&good, 8_000, &[[0.1, 0.1]; 800]).unwrap();
        std::fs::write(&bad, b"RIFF pas un son").unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let mut store = WaveStore::new(move || {
            let _ = tx.send(());
        });
        let paths = [good, bad, missing].map(Arc::new);
        for p in &paths {
            assert!(matches!(store.get(p), Wave::Pending));
        }
        while store.pending() > 0 {
            rx.recv_timeout(std::time::Duration::from_secs(20)).unwrap();
            store.collect();
        }
        assert!(matches!(store.get(&paths[0]), Wave::Ready(_)));
        assert!(matches!(store.get(&paths[1]), Wave::Failed(_)) && matches!(store.get(&paths[2]), Wave::Failed(_)));
        std::fs::remove_dir_all(d).unwrap();
    }
}
