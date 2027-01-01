//! Le lâcher d'un glisser ; le même, comparé à l'app Swift : tools/portage/memes_gestes.py. Les cas viennent de `test_lane_insertion`,
//! `test_nested_drop_target` et `test_zero_floor`.

use objekat_edition::lacher::{self, Lache, Ou, Porte};
use objekat_edition::notes::{Montre, montres};
use objekat_edition::{Atelier, Refus};
use objekat_modele::montre::Mots;
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};
use std::sync::Arc;

fn neuf() -> impl FnMut() -> Id {
    let mut n = 0u8;
    move || {
        n += 1;
        Id::v4([0xee, n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, n])
    }
}

/// Un objet porte le nom d'une lettre ; une copie n'en a pas.
fn id(c: char) -> Id {
    Id::parse(&format!("000000{:02X}-0000-4000-8000-000000000000", c as u8)).unwrap()
}

fn nom(i: Id) -> char {
    (b'A'..=b'z').map(char::from).find(|c| id(*c) == i).unwrap_or('*')
}

fn groupe(contenu: Value) -> Value {
    json!({"type": "group", "isExpanded": true, "children": contenu})
}

/// `A0[b0 c1] d1` : un groupe ouvert `A` ligne 0, deux sons dedans, un son ligne 1. Chacun a sa seconde à lui. `~` : un infini.
fn scene(texte: &str) -> Document {
    fn liste(l: &mut std::iter::Peekable<std::str::Chars>, t: &mut f64) -> Value {
        let mut out = vec![];
        while let Some(c) = l.next_if(|c| *c != ']') {
            if c == ' ' {
                continue;
            }
            let ligne = l.next().unwrap().to_digit(10).unwrap();
            let infini = l.next_if_eq(&'~').is_some();
            *t += 2.0;
            let debut = *t;
            let kind = match l.next_if_eq(&'[') {
                Some(_) => {
                    let g = groupe(liste(l, t));
                    l.next();
                    g
                }
                None if infini => json!({"type": "aux"}),
                None => json!({"type": "clip", "filePath": "/a.wav"}),
            };
            out.push(json!({"id": id(c).to_string(), "startTime": debut, "duration": 1, "lane": ligne, "volume": 0, "pan": 0,
                "isInfinite": infini, "kind": kind}));
        }
        out.into()
    }
    let items = liste(&mut texte.chars().peekable(), &mut 0.0);
    Document::lire(json!({"version": 61, "tempo": 120, "gridMode": "BPM", "items": items}).to_string().as_bytes()).unwrap()
}

/// Le projet, écrit comme une scène, lignes puis débuts en ordre.
fn voir(l: &[Arc<Objet>]) -> String {
    let mut l: Vec<&Objet> = l.iter().map(|o| &**o).collect();
    l.sort_by(|a, b| (a.lane, a.start_time).partial_cmp(&(b.lane, b.start_time)).unwrap());
    let un = |o: &&Objet| {
        let dedans = if o.est_groupe() { format!("[{}]", voir(o.enfants())) } else { String::new() };
        format!("{}{}{dedans}", nom(o.id), o.lane)
    };
    l.iter().map(un).collect::<Vec<_>>().join(" ")
}

fn faire<R>(doc: &Document, geste: impl FnOnce(&mut Atelier) -> R) -> (Document, R) {
    let (mots, mut ids) = (Mots::de("en"), neuf());
    let mut a = Atelier::new(doc, &mut ids, &mots);
    let r = geste(&mut a);
    (a.finir(), r)
}

fn lacher(doc: &Document, qui: &str, porte: Porte) -> (Document, Result<Lache, Refus>) {
    let objets: Vec<Id> = qui.chars().map(id).collect();
    faire(doc, |a| lacher::lacher(a, &Porte { objets: &objets, ..porte }))
}

/// La scène après une insertion avant la ligne affichée `avant` ; `-` si rien ne s'insère.
fn inserer(texte: &str, qui: &str, avant: i64, copier: bool) -> String {
    let (d, r) = lacher(&scene(texte), qui, Porte { avant: Some(avant), copier, ..Porte::default() });
    if r.unwrap().insertion.is_some() { voir(&d.items) } else { "-".into() }
}

#[test]
fn an_insertion_pushes_what_is_below_and_closes_the_emptied_lane() {
    let plat = "a0 b1 c2 d3";
    assert_eq!(inserer(plat, "d", 1, false), "a0 d1 b2 c3");
    assert_eq!(inserer(plat, "d", 0, false), "d0 a1 b2 c3");
    // Personne dessous à pousser.
    assert_eq!([inserer(plat, "d", 4, false), inserer(plat, "d", 3, false)], ["-", "-"]);
    assert_eq!(inserer("a0 b1 c2 d3 e4", "bd", 0, false), "b0 d1 a2 c3 e4");
    assert_eq!(inserer("a0 b1 c2 d3 e4", "bd", 0, true), "*0 *1 a2 b3 c4 d5 e6");
    // Deux sur une ligne n'en prennent qu'une.
    assert_eq!(inserer("a0 p2 q2 z3", "pq", 0, false), "p0 q0 a1 z3");
    // Là où il est déjà.
    assert_eq!(inserer("a0 x1 c2", "x", 1, false), "a0 x1 c2");
}

#[test]
fn an_insertion_goes_into_the_deepest_open_group() {
    let d = "G0[a0 b1] t1 u2"; // les lignes : G 0, a 1, b 2, la ligne libre 3, t 4, u 5
    assert_eq!(inserer(d, "u", 1, false), "G0[u0 a1 b2] t1");
    assert_eq!(inserer(d, "t", 2, false), "G0[a0 t1 b2] u1");
    assert_eq!(inserer(d, "u", 3, false), "-");
    assert_eq!(inserer(d, "u", 4, false), "G0[a0 b1] u1 t2");
    assert_eq!(inserer(d, "u", 0, false), "u0 G1[a0 b1] t2");
    assert_eq!(inserer(d, "a", 4, false), "G0[b0] a1 t2 u3");
    assert_eq!(inserer("A0[B0[a0 b1] x1] t1 u2", "t", 3, false), "A0[B0[a0 t1 b2] x1] u1");
    // Ni dans sa propre bande, ni dans un groupe pour une copie du premier niveau.
    assert_eq!([inserer(d, "G", 2, false), inserer(d, "t", 2, true)], ["-", "-"]);
}

/// Deux cents scènes au hasard : ce qui ne bouge pas garde son ordre, rien ne se perd, et le bloc est seul sur ses lignes.
#[test]
fn any_insertion_keeps_the_order_of_the_others() {
    let mut graine = 5u64;
    let mut hasard = |n: u64| {
        graine = graine.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (graine >> 33) % n
    };
    let mut faites = 0;
    for _ in 0..200 {
        let noms = &"abcdefg"[..3 + hasard(5) as usize];
        let texte: Vec<String> = noms.chars().map(|c| format!("{c}{}", hasard(6))).collect();
        let qui: String = noms.chars().filter(|_| hasard(3) == 0).collect();
        let (avant, d) = (hasard(7) as i64, scene(&texte.join(" ")));
        let (r, l) = lacher(&d, &qui, Porte { avant: Some(avant), ..Porte::default() });
        let Some(i) = l.unwrap().insertion else { continue };
        faites += 1;
        assert_eq!(r.items.len(), d.items.len());
        let ligne = |d: &Document, c: char| d.trouver(id(c)).unwrap().lane;
        let autres: Vec<char> = noms.chars().filter(|c| !qui.contains(*c)).collect();
        for a in &autres {
            let (de, vers) = (ligne(&d, *a), ligne(&r, *a));
            assert_eq!(de < i.dessous, vers < i.ligne, "{texte:?} {qui} {avant}");
            assert!(!(i.ligne..i.ligne + i.nombre).contains(&vers));
            for b in &autres {
                assert_eq!(de.cmp(&ligne(&d, *b)), vers.cmp(&ligne(&r, *b)), "{texte:?} {qui} {avant}");
            }
        }
    }
    assert!(faites > 60, "{faites}");
}

#[test]
fn a_drop_enters_the_group_the_preview_shows() {
    // Les lignes : A 0, B 1, C 2, Z 3, la libre de C 4, Y 5, la libre de B 6, X 7, la libre de A 8, T 9.
    let d = scene("A0[B0[C0[Z0] Y1] X1] T1");
    for (qui, dl, attendu) in [
        ("T", -5, Ou::Entre(id('C'), 1)),
        ("X", -3, Ou::Entre(id('C'), 1)),
        ("X", -4, Ou::Entre(id('C'), 0)),
        ("Y", -1, Ou::Entre(id('C'), 1)),
        ("Y", -2, Ou::Entre(id('C'), 0)),
        ("T", -3, Ou::Entre(id('B'), 2)),
        ("X", -1, Ou::Entre(id('B'), 2)),
        ("X", 1, Ou::DansSaSource(2)),
        ("X", 2, Ou::Sort(1)),
        ("A", 3, Ou::Nulle),
    ] {
        assert_eq!(lacher(&d, qui, Porte { dl, ..Porte::default() }).1.unwrap().ou, attendu, "{qui} {dl}");
    }
    for qui in "ABCXYZT".chars() {
        let (r, l) = lacher(&d, &qui.to_string(), Porte::default());
        assert!(!matches!(l.unwrap().ou, Ou::Entre(..) | Ou::Sort(_)), "{qui}");
        assert!(d.items.iter().zip(r.items.iter()).all(|(a, b)| Arc::ptr_eq(a, b)), "{qui}"); // rien n'a bougé, rien n'est refait
    }
    // Une copie du premier niveau y reste ; celle d'un enfant entre ailleurs.
    let copie = Porte { dl: -5, copier: true, ..Porte::default() };
    assert!(matches!(lacher(&d, "T", copie).1.unwrap().ou, Ou::Racine(_)));
    let (r, l) = lacher(&d, "X", Porte { dl: -3, copier: true, ..Porte::default() });
    assert_eq!((l.unwrap().ou, voir(&r.items).as_str()), (Ou::Entre(id('C'), 1), "A0[B0[C0[Z0 *1] Y1] X1] T1"));
}

#[test]
fn everything_travels_together_and_stops_at_zero() {
    let d = scene("a0 b1 c2"); // débuts à 2, 4 et 6
    let debuts = |d: &Document| "abc".chars().map(|c| d.trouver(id(c)).unwrap().start_time).collect::<Vec<_>>();
    assert_eq!(debuts(&lacher(&d, "ca", Porte { dt: 1.3, ..Porte::default() }).0), [3.3, 4.0, 7.3]);
    assert_eq!(debuts(&lacher(&d, "ca", Porte { dt: -9.0, ..Porte::default() }).0), [0.0, 4.0, 4.0]);
    // Temps verrouillé : les lignes seules (I-TIM-25).
    let mut ferme = d.clone();
    ferme.time_locked = true;
    let (r, _) = lacher(&ferme, "a", Porte { dt: 1.0, dl: 5, ..Porte::default() });
    assert_eq!((debuts(&r), voir(&r.items).as_str()), (vec![2.0, 4.0, 6.0], "b1 c2 a5"));
}

#[test]
fn nothing_shares_the_row_of_an_infinite() {
    let d = scene("a0 x1~ b2 c3");
    let porter = |qui: &str, dl| lacher(&d, qui, Porte { dl, dt: 3.0, ..Porte::default() });
    assert_eq!(porter("a", 1).1.unwrap_err(), Refus::LigneInfinie);
    assert_eq!(porter("x", 1).1.unwrap_err(), Refus::LigneInfinie);
    let (r, _) = porter("x", 4);
    assert_eq!((voir(&r.items).as_str(), r.trouver(id('x')).unwrap().start_time), ("a0 b2 c3 x5", 4.0));
    // En bloc, avec ce qui est pris au premier niveau ; refusé en entier.
    let bloc = |dl, copier| faire(&d, |a| lacher::porter_un_bloc(a, id('x'), &[id('a')], &[], dl, copier));
    assert_eq!(voir(&bloc(4, false).0.items), "b2 c3 a4 x5");
    assert!(!bloc(1, false).1.bouge && !bloc(-1, false).1.bouge);
}

#[test]
fn the_tightest_edge_holds_the_others() {
    let d = scene("a0 b1");
    let bord = |gauche, dt| {
        let (r, fait) = faire(&d, |a| lacher::lacher_un_bord(a, &[id('a'), id('b')], &[], gauche, dt));
        (fait, ['a', 'b'].map(|c| r.trouver(id(c)).map(|o| (o.start_time, o.duration)).unwrap()))
    };
    assert_eq!(bord(true, 0.25), (0.25, [(2.25, 0.75), (4.25, 0.75)]));
    assert_eq!(bord(true, -9.0), (-2.0, [(0.0, 3.0), (2.0, 3.0)]));
    assert_eq!(bord(false, -9.0).0, -0.99);
}

fn note(c: char, ligne: i64, debut: f64) -> Value {
    json!({"id": id(c).to_string(), "startTime": debut, "duration": 1, "lane": ligne, "text": "", "colorIndex": 0})
}

#[test]
fn a_carried_comment_never_vanishes() {
    let mut v: Value = serde_json::from_str(&scene("G0[a0] s1").texte()).unwrap();
    v["comments"] = json!([note('n', 1, 1.0)]);
    let d = Document::lire(v.to_string().as_bytes()).unwrap();
    let vues: Vec<Montre> = montres(&d);
    let (r, l) = faire(&d, |a| lacher::lacher(a, &Porte { notes: &vues, dl: -2, dt: 0.5, ..Porte::default() }).unwrap());
    assert_eq!((l.ou, l.notes), (Ou::Notes, vec![id('n')]));
    assert!(r.comments.is_empty());
    assert_eq!(r.trouver(id('G')).unwrap().comments[0].start_time, 1.5);

    // Le groupe où il entrerait disparaît sous l'objet porté avec lui : il reste où il était.
    let mut v: Value = serde_json::from_str(&d.texte()).unwrap();
    let s = v["items"].as_array_mut().unwrap().iter_mut().find(|o| o["id"] == id('s').to_string()).unwrap();
    (s["startTime"], s["duration"]) = (0.0.into(), 9.into());
    s["kind"]["fileDuration"] = 20.into();
    let d = Document::lire(v.to_string().as_bytes()).unwrap();
    let vues = montres(&d);
    let depuis = vues[0].affichee;
    let (r, _) = lacher(&d, "s", Porte { notes: &vues, dl: -depuis, ..Porte::default() });
    let restent = r.comments.len() + r.items.iter().map(|o| o.comments.len()).sum::<usize>();
    assert_eq!((voir(&r.items).as_str(), restent), ("s0", 1));
}
