//! Les courbes d'automation. Noms, textes et réponses sont ceux de l'app Swift (`Commands+Automation.swift`).

use crate::commands::{Answer, done, identifiant};
use crate::gestes::{mauvais, refus_motive};
use crate::objets::borne;
use crate::projet::id as neuf;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::courbes::{self, Molette, Pris, Rangee};
use objekat_edition::{Atelier, arbre};
use objekat_modele::courbes::{Cible, Parametre, Point};
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "automation.open",
            summary: "Unfolds or folds an object's automation band, as the timeline's own selector does (for a group it hides its children without folding them). Pure UI state, no undo.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object." },
                Param { name: "open", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
            ],
            undo: Undo::None,
            run: ouvrir,
        },
        Command {
            name: "automation.rows",
            summary: "The automation rows on screen, in display order: {object, param, lane (the DISPLAY lane, the one `timesel.set` speaks in), origin (the instant of the row's zero), span_start / span_end (the window the row exists over, null for an infinite bus), infinite}. `covered` lists the ones the time selection reaches — by lane AND by time (@see AutomationZoneFilter) — `caret` the one the caret sits in, if any, and `selected_points` the point selection ({object, param, index}).",
            params: &[],
            undo: Undo::None,
            run: rangees,
        },
        Command {
            name: "automation.list",
            summary: "An object's automation curves: one entry per automated parameter, its points in STORAGE order ({index, t, v, c}; t relative to the object's start, c the curvature of the segment the point starts).",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "The object." }],
            undo: Undo::None,
            run: lire,
        },
        Command {
            name: "automation.set_points",
            summary: "Lays a whole curve down on one parameter, replacing what it had: points [{t, v, c?}] in that storage order. An empty list removes the curve ('no point = no automation'). Values are clamped to the parameter's range, c to -1…1. Drops the point selection (its indices name the old curve).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object." },
                Param { name: "param", kind: "string|object", required: true, doc: "The parameter (see the family's note)." },
                Param { name: "points", kind: "array<object>", required: true, doc: "[{t, v, c?}]." },
            ],
            undo: Undo::Bus,
            run: poser,
        },
        Command {
            name: "automation.select_points",
            summary: "Sets the automation POINT selection (what clicks and ⇧/⌘-clicks in a band pick): `indices` (storage) on one curve; an empty list empties it. Drops the time selection, as picking points by hand does. Session state, no undo.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object." },
                Param { name: "param", kind: "string|object", required: true, doc: "The parameter." },
                Param { name: "indices", kind: "array<int>", required: true, doc: "Storage indices." },
            ],
            undo: Undo::None,
            run: prendre,
        },
        Command {
            name: "automation.straighten",
            summary: "Brings segments back to a straight line (c = 0 on their left point) — what ⌥ + double click on a segment does. `index` = the segment's left point (storage index); without it, every segment of the curve; with `selection: true` instead, every segment the POINT SELECTION holds (both ends selected), on every object — what the double click does inside a selection. One undo point, none if nothing was bent. Answers `straightened` (how many were bent).",
            params: &[
                Param { name: "id", kind: "uuid", required: false, doc: "The object (not with `selection`)." },
                Param { name: "param", kind: "string|object", required: false, doc: "The parameter (not with `selection`)." },
                Param { name: "index", kind: "int", required: false, doc: "The segment's left point." },
                Param {
                    name: "selection",
                    kind: "bool",
                    required: false,
                    doc: "true = the segments of the current point selection.",
                },
            ],
            undo: Undo::Handled,
            run: redresser,
        },
        Command {
            name: "automation.drag_point",
            summary: "One frame of the HAND dragging a point in the band: the point at storage `index` is laid at `t` (and `v` if given), through the hand's own door — a speed point is held at the end of the sound, and every frame of one gesture is re-derived from the object as it stood at its first frame. `new_gesture` (default true) opens the gesture and its undo point, as the grab does; false continues it. `end: true` closes it, as letting go does. No snap: the band's grid is the view's.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object." },
                Param { name: "param", kind: "string|object", required: true, doc: "The parameter." },
                Param { name: "index", kind: "int", required: true, doc: "The point (storage index)." },
                Param { name: "t", kind: "number", required: true, doc: "Its time, relative to the object." },
                Param { name: "v", kind: "number", required: false, doc: "Its value; unchanged if absent." },
                Param { name: "new_gesture", kind: "bool", required: false, doc: "Default true." },
                Param { name: "end", kind: "bool", required: false, doc: "Default false." },
            ],
            undo: Undo::Handled,
            run: glisser,
        },
        Command {
            name: "automation.wheel_curvature",
            summary: "The ⌥-wheel over a segment: `steps` notches UPWARDS (the curve rises), from the curvature the wheel gesture started on, through the straight-line detent (crossing straight lands on it and holds it one more notch). `new_gesture` (default true) opens a gesture and its undo point, as a pause in the wheel does; false continues the previous call's gesture.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "The object." },
                Param { name: "param", kind: "string|object", required: true, doc: "The parameter." },
                Param { name: "index", kind: "int", required: true, doc: "The segment's left point (storage index)." },
                Param { name: "steps", kind: "int", required: true, doc: "Notches, positive = upwards." },
                Param { name: "new_gesture", kind: "bool", required: false, doc: "Default true." },
            ],
            undo: Undo::Handled,
            run: courber,
        },
    ]
}

/// La molette qui courbe : elle continue tant que la courbure est celle qu'elle a laissée.
pub struct Wheel {
    id: Id,
    param: Cible,
    rang: usize,
    molette: Molette,
}

fn objet(s: &Session, p: &Params) -> Result<Id, Error> {
    let id = identifiant(p, "id")?;
    s.project.doc.trouver(id).map(|o| o.id).ok_or_else(|| Error::new(Code::NotFound, format!("no object {id}")))
}

/// `volume`, `send:<uuid>`… ou l'objet JSON du fichier.
fn parametre(p: &Params) -> Result<Cible, Error> {
    let v = p.0.get("param").filter(|v| !v.is_null()).ok_or_else(|| mauvais("'param' is required"))?;
    let lu = match v {
        Value::String(s) => {
            let mots: Vec<&str> = s.splitn(3, ':').collect();
            let param = match mots[..] {
                ["volume"] => Some(Parametre::Volume),
                ["pan"] => Some(Parametre::Pan),
                ["speed"] => Some(Parametre::Vitesse),
                ["send", aux] => Id::parse(aux).map(Parametre::Envoi),
                ["plugin", id, cle] => Id::parse(id).map(|id| Parametre::Plugin(id, cle)),
                ["video", id, cle] => Id::parse(id).map(|id| Parametre::EffetImage(id, cle)),
                _ => None,
            };
            param.map(Cible::nouvelle)
        }
        Value::Object(_) => objekat_modele::json::lire::<Cible>(&v.to_string()),
        _ => None,
    };
    lu.filter(|c| !matches!(c.parametre(), Parametre::Inconnu(_))).ok_or_else(|| {
        mauvais("'param': volume | pan | speed | send:<uuid> | plugin:<uuid>:<paramID> | video:<effect uuid>:<key>")
    })
}

fn nom(p: Parametre) -> String {
    match p {
        Parametre::Volume => "volume".into(),
        Parametre::Pan => "pan".into(),
        Parametre::Vitesse => "speed".into(),
        Parametre::EntreeChaine => "chainInGain".into(),
        Parametre::SortieChaine => "chainOutGain".into(),
        Parametre::Envoi(aux) => format!("send:{aux}"),
        Parametre::Plugin(id, cle) => format!("plugin:{id}:{cle}"),
        Parametre::EffetImage(id, cle) => format!("video:{id}:{cle}"),
        Parametre::Inconnu(mot) => mot.into(),
    }
}

fn points<'a>(d: &'a Document, id: Id, c: &Cible) -> &'a [Point] {
    d.trouver(id).map_or(&[], |o| courbes::points(o, c.parametre()))
}

fn courbe(param: Parametre, points: &[Point]) -> Value {
    let point = |(i, p): (usize, &Point)| json!({"index": i, "t": p.t, "v": p.v, "c": p.c});
    json!({"param": nom(param), "points": points.iter().enumerate().map(point).collect::<Vec<_>>()})
}

fn ouvrir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = objet(s, p)?;
    let avant = s.project.doc.trouver(id).is_some_and(|o| o.automation_open);
    let oui = p.opt_bool("open")?.unwrap_or(!avant);
    if oui != avant {
        s.project.regler(|d| _ = arbre::modifier(d, id, |o| o.automation_open = oui));
    }
    done(json!({"id": id.to_string(), "open": oui}))
}

fn rangee(r: &Rangee) -> Value {
    let (debut, fin) = r.portee();
    json!({
        "object": r.objet.id.to_string(), "param": nom(r.param), "lane": r.affichee, "origin": r.origine(),
        "span_start": debut, "span_end": fin, "infinite": r.objet.is_infinite, // un bord infini s'écrit `null`
    })
}

fn rangees(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (doc, r) = (&s.project.doc, &s.project.reperes);
    let couvertes = r.zone.as_ref().map_or(vec![], |z| courbes::sous_la_zone(doc, z));
    let pris = s.project.points_pris();
    let pris = pris.iter().flat_map(|p| {
        p.rangs.iter().map(|i| json!({"object": p.objet.to_string(), "param": nom(p.param.parametre()), "index": i}))
    });
    done(json!({
        "rows": courbes::rangees(doc).iter().map(rangee).collect::<Vec<_>>(),
        "covered": couvertes.iter().map(rangee).collect::<Vec<_>>(),
        "caret": s.project.rangee_au_curseur().as_ref().map(rangee),
        "selected_points": pris.collect::<Vec<_>>(),
    }))
}

fn lire(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = objet(s, p)?;
    let o: Option<&Objet> = s.project.doc.trouver(id);
    let courbes = o.iter().flat_map(|o| o.automation.iter()).map(|c| courbe(c.param.parametre(), &c.points));
    done(json!({"id": id.to_string(), "lanes": courbes.collect::<Vec<_>>()}))
}

fn poser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, param) = (objet(s, p)?, parametre(p)?);
    let mut voulus = vec![];
    for (k, e) in p.array("points")?.iter().enumerate() {
        let lu = |cle: &str| e.get(cle).and_then(Value::as_f64);
        let (t, v) = lu("t").zip(lu("v")).ok_or_else(|| mauvais(format!("points[{k}]: needs numeric t and v")))?;
        voulus.push(Point { t, v: v as f32, c: lu("c").unwrap_or(0.0) as f32, reste: Default::default() });
    }
    crate::places::atelier(s, |a| courbes::poser(a, id, &param, voulus.clone()).map_err(refus_motive))?;
    s.project.selection.points.clear();
    let gardes = points(&s.project.doc, id, &param);
    let mut r = courbe(param.parametre(), gardes);
    let bornes = voulus.iter().zip(gardes).filter(|(a, b)| (a.v - b.v).abs() > 1e-4 || (a.c - b.c).abs() > 1e-4).count();
    if gardes.len() == voulus.len() && bornes > 0 {
        r["limited"] = json!({"points": bornes});
    }
    done(r)
}

fn prendre(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, param) = (objet(s, p)?, parametre(p)?);
    let n = points(&s.project.doc, id, &param).len() as i64;
    let rang = |v: &Value| v.as_i64().filter(|i| (0..n).contains(i)).map(|i| i as usize);
    let rangs: Option<std::collections::BTreeSet<usize>> = p.array("indices")?.iter().map(rang).collect();
    let rangs = rangs.ok_or_else(|| mauvais(format!("'indices': 0\u{2026}{}", n - 1)))?;
    let reponse = json!({"selected": rangs});
    s.project.selection.points.clear(); // sans rien prendre, une zone reste, et garde les siens
    if let Some(o) = s.project.doc.trouver(id).filter(|_| !rangs.is_empty()) {
        s.project.selection.points = vec![Pris::nouveau(o, param, rangs)];
        s.project.selection.lacher_la_rangee();
        s.project.reperes.zone = None;
    }
    done(reponse)
}

fn redresser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let doc = &s.project.doc;
    let passages: Vec<Pris> = if p.opt_bool("selection")?.unwrap_or(false) {
        let mut pris = s.project.points_pris();
        pris.iter_mut().for_each(|pris| pris.rangs = pris.passages(doc));
        pris
    } else {
        let (id, param) = (objet(s, p)?, parametre(p)?);
        let Some(o) = doc.trouver(id) else { return Err(mauvais("unknown object")) };
        let n = points(doc, id, &param).len();
        let rang = p.opt_int("index")?;
        if rang.is_some_and(|i| !(0..n as i64).contains(&i)) {
            return Err(mauvais(format!("'index': 0\u{2026}{}", n as i64 - 1)));
        }
        let mut pris = Pris::nouveau(o, param, (0..n).collect());
        pris.rangs = rang.map_or_else(|| pris.passages(doc), |i| [i as usize].into());
        vec![pris]
    };
    let courbe = |p: &Pris| {
        let points = points(doc, p.objet, &p.param);
        p.rangs.iter().filter(|i| points[**i].c != 0.0).count()
    };
    let (courbes, total) = (passages.iter().map(courbe).sum::<usize>(), passages.iter().map(|p| p.rangs.len()).sum::<usize>());
    crate::places::atelier(s, |a| {
        objekat_edition::courbes::redresser(a, &passages);
        Ok(())
    })?;
    done(json!({"straightened": courbes, "segments": total}))
}

/// L'objet, le paramètre et le rang d'un point qui existe.
fn un_point(s: &Session, p: &Params) -> Result<(Id, Cible, usize), Error> {
    let (id, param, rang) = (objet(s, p)?, parametre(p)?, p.int("index")?);
    let la = usize::try_from(rang).ok().filter(|i| *i < points(&s.project.doc, id, &param).len());
    Ok((id, param, la.ok_or_else(|| mauvais("'index' names no point"))?))
}

/// Une image d'un geste de la main sur un point ; toutes partent de l'objet tel qu'au début du geste.
fn suivre(s: &mut Session, cle: &str, suite: bool, geste: impl FnOnce(&mut Atelier)) -> Result<(), Error> {
    let (mots, mut ids) = (&s.words, neuf);
    s.project.suivre(cle, suite, |d| {
        let mut a = Atelier::new(d, &mut ids, mots);
        geste(&mut a);
        Ok::<_, Error>(a.finir())
    })
}

fn glisser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, param, rang) = un_point(s, p)?;
    let (t, voulue) = (p.num("t")?, p.opt_num("v")?);
    let (neuf, fin) = (p.opt_bool("new_gesture")?.unwrap_or(true), p.opt_bool("end")?.unwrap_or(false));
    // Hors de la vitesse, une valeur tue garde la dernière du geste.
    let la = points(&s.project.doc, id, &param)[rang].v;
    let v = voulue.map(|v| v as f32).or((param.parametre() != Parametre::Vitesse && !neuf).then_some(la));
    let cle = format!("courbe {id} {} {rang}", nom(param.parametre()));
    suivre(s, &cle, !neuf, |a| courbes::tenir(a, id, &param, rang, t, v))?;
    if fin {
        s.project.historique.finir();
    }
    let gardes = points(&s.project.doc, id, &param);
    let mut r = courbe(param.parametre(), gardes);
    borne(&mut r, "v", voulue, gardes[rang].v.into(), 1e-4);
    done(r)
}

fn courber(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, param, rang) = un_point(s, p)?;
    let (crans, neuf) = (p.int("steps")?, p.opt_bool("new_gesture")?.unwrap_or(true));
    let la = points(&s.project.doc, id, &param);
    if let Some(sens) = courbes::sens(la, rang) {
        let c = la[rang].c;
        let suite = |w: &Wheel| w.id == id && w.param == param && w.rang == rang && w.molette.courbure() == c;
        let mut molette = s.wheel.take().filter(suite).map_or_else(|| Molette::sur(c), |w| w.molette);
        molette.tourner(crans.saturating_mul(sens));
        let cle = format!("courbure {id} {} {rang}", nom(param.parametre()));
        suivre(s, &cle, !neuf, |a| courbes::courber(a, id, param.parametre(), rang, molette.courbure()))?;
        s.wheel = Some(Wheel { id, param: param.clone(), rang, molette });
    }
    done(courbe(param.parametre(), points(&s.project.doc, id, &param)))
}
