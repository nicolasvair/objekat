//! Copier, couper, coller. Noms, textes et réponses sont ceux de l'app Swift (`Commands+TimeSelection.swift`).

use crate::commands::{Answer, done};
use crate::gestes::refus_motive;
use crate::language::{Text, say};
use crate::objets::impossible;
use crate::places::{atelier, plugins_des_copies, textes, verifier_la_suite};
use crate::projet::id;
use crate::session::Session;
use crate::temps::{PLUGINS, SUR_COUPE, avec_la_suite, la_zone, vider_la_zone};
use objekat_api::{Command, Error, Params, Registry, Undo};
use objekat_edition::objets;
use objekat_edition::presse::{Point, Presse, coller};
use serde_json::json;

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "clipboard.copy",
            summary: "Copies the selection (objects and comments) to the clipboard.",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| {
                let (copied, comments) = copier(s)?;
                done(json!({"copied": copied, "comments": comments}))
            },
        },
        Command {
            name: "clipboard.cut",
            summary: "Cuts the selection (objects and comments) to the clipboard.",
            params: &[],
            undo: Undo::Bus,
            run: couper,
        },
        Command {
            name: "clipboard.paste",
            summary: "Pastes the clipboard: at the time selection if there is one, at the playhead otherwise.",
            params: &[PLUGINS],
            undo: Undo::Bus,
            run: poser,
        },
        Command {
            name: "timesel.copy",
            summary: "Copies the content of the time selection to the clipboard: the objects (`copied`) and the free comments that start in the zone (`comments`).",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| {
                let (copied, comments) = copier_la_zone(s)?;
                done(json!({"copied": copied, "comments": comments}))
            },
        },
        Command {
            name: "timesel.cut",
            summary: "Cuts the content of the time selection (copy, then delete). A hole pierced inside an object that mappings are aimed at asks, or takes `mapping_on_cut`.",
            params: &[SUR_COUPE],
            undo: Undo::Handled,
            run: |s, _, p| {
                la_zone(s)?;
                verifier_la_suite(p)?;
                let (copied, comments) = copier_la_zone(s)?;
                vider_la_zone(s, &la_zone(s)?)?;
                avec_la_suite(json!({"copied": copied, "comments": comments}))
            },
        },
    ]
}

/// Range la copie s'il y en a une, et dit ce que le presse-papiers porte.
fn garder(s: &mut Session, presse: Option<Presse>) -> (usize, usize) {
    if let Some(p) = presse {
        s.keep_copy(p);
    }
    s.clipboard.as_ref().map_or((0, 0), |c| (c.content.objets(), c.content.notes()))
}

pub fn copier(s: &mut Session) -> Result<(usize, usize), Error> {
    s.capture();
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let (ids, notes) = (sel.effectifs(doc), sel.commentaires(doc));
    if ids.is_empty() && notes.is_empty() {
        return Err(impossible("nothing selected"));
    }
    let presse = Presse::copier(doc, &ids, &notes);
    Ok(garder(s, presse))
}

pub fn copier_la_zone(s: &mut Session) -> Result<(usize, usize), Error> {
    s.capture();
    let presse = Presse::copier_la_zone(&s.project.doc, &la_zone(s)?, &mut id, &s.words);
    Ok(garder(s, presse))
}

pub fn couper(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (cut, comments) = copier(s)?;
    let (ids, notes) = (s.project.selection.effectifs(&s.project.doc), s.project.selection.commentaires(&s.project.doc));
    s.project.faire(|d| Ok::<_, Error>(objets::enlever_les_commentaires(&objets::enlever(d, &ids), &notes)))?;
    s.project.selection.vider();
    done(json!({"cut": cut, "comments": comments}))
}

pub fn poser(s: &mut Session, _: &R, p: &Params) -> Answer {
    let plugins = plugins_des_copies(p)?;
    // Sorti le temps du geste, puis rendu.
    let presse = s.clipboard.take().ok_or_else(|| impossible("clipboard empty"))?;
    let r = &s.project.reperes;
    let (temps, ligne) = match &r.zone {
        Some(z) => (z.debut, z.lignes.first().copied()),
        None => (r.curseur, r.ligne),
    };
    let ou = Point { temps, ligne, d_ailleurs: presse.origin != Some(s.tab()) };
    let colle = atelier(s, |a| {
        a.choix = plugins;
        coller(a, &presse.content, ou).map_err(refus_motive)
    });
    s.clipboard = Some(presse);
    let colle = colle?;
    let notes = if colle.zone.is_some() { vec![] } else { colle.notes };
    s.project.selection.prendre_ensemble(&colle.objets, notes);
    (s.project.reperes.curseur, s.project.reperes.zone) = (colle.fin, colle.zone);
    match colle.envois_perdus {
        0 => {}
        1 => s.notify(Text::DroppedSends, say(s.language, Text::DroppedSend, &[])),
        n => s.notify(Text::DroppedSends, say(s.language, Text::DroppedSendsInfo, &[&n.to_string()])),
    }
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    let ids = sel.objets(doc);
    done(json!({"ids": textes(&ids), "count": ids.len(), "comment_ids": textes(&sel.commentaires(doc))}))
}
