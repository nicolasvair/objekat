//! Copier, couper, coller comme au clavier : ce qui tient le clavier répond (`EditViewModel+EditMenu.swift`).
//! Les notes arrivent au lot 5.

use crate::commands::done;
use crate::language::{Text, say};
use crate::places::atelier;
use crate::session::Session;
use crate::{chaines, envois, presse};
use objekat_api::{Command, Error, Params, Registry, Undo};
use objekat_edition::aimant::Aimant;
use objekat_edition::courbes::{self, Passage};
use objekat_edition::tempo;
use objekat_modele::Id;
use objekat_modele::courbes::{Cible, Parametre};
use serde_json::json;

type R = Registry<Session>;

macro_rules! touche {
    ($nom:literal, $signe:literal, $geste:ident) => {
        Command {
            name: $nom,
            summary: concat!(
                $signe,
                ", as the keyboard does it: the surface that holds the keyboard (send cards, plugin chain, automation band, piano roll notes, time selection, objects) takes it. Answers `branch`: sends | plugins | automation | automation_caret | midi_notes | time_selection | objects | none."
            ),
            params: &[],
            undo: Undo::Handled,
            run: |s, r, p| done(json!({"branch": $geste(s, r, p)?})),
        }
    };
}

pub fn all() -> Vec<Command<Session>> {
    vec![touche!("edit.copy", "⌘C", copier), touche!("edit.cut", "⌘X", couper), touche!("edit.paste", "⌘V", coller)]
}

type Branche = Result<&'static str, Error>;

/// La zone touche une rangée de courbes, ou des points sont pris.
fn sur_les_courbes(s: &Session) -> bool {
    let (doc, zone) = (&s.project.doc, &s.project.reperes.zone);
    let touche = zone.as_ref().is_some_and(|z| courbes::rangees(doc).iter().any(|r| z.lignes.contains(&r.affichee)));
    touche || !s.project.points_pris().is_empty()
}

fn rien_de_pris(s: &Session) -> bool {
    let (doc, sel) = (&s.project.doc, &s.project.selection);
    sel.objets(doc).is_empty() && sel.commentaires(doc).is_empty()
}

/// Un passage sans point se copie aussi : collé, il efface.
fn copier_les_courbes(s: &mut Session) {
    let pris = s.project.points_pris();
    let la = courbes::endroit(&s.project.doc, s.project.reperes.zone.as_ref(), &pris);
    if let Some(passage) = la.map(|la| Passage::copier(&la, &pris)) {
        s.curves = Some(passage);
    }
}

fn copier(s: &mut Session, r: &R, p: &Params) -> Branche {
    if s.sends.sender.is_some() {
        let _ = envois::copier(s, r, p); // aucune carte choisie : ce qui était copié le reste
        return Ok("sends");
    }
    s.sends.last = false;
    if s.cards.host.is_some() {
        chaines::garder(s);
        Ok("plugins")
    } else if sur_les_courbes(s) {
        copier_les_courbes(s);
        Ok("automation")
    } else if s.project.reperes.zone.is_some() {
        presse::copier_la_zone(s)?;
        Ok("time_selection")
    } else if !rien_de_pris(s) {
        presse::copier(s)?;
        Ok("objects")
    } else {
        Ok("none")
    }
}

fn couper(s: &mut Session, r: &R, p: &Params) -> Branche {
    if s.sends.sender.is_some() {
        return Ok("none"); // une carte d'envoi s'efface, elle ne se coupe pas
    }
    s.sends.last = false;
    if s.cards.host.is_some() {
        if chaines::garder(s) > 0 {
            chaines::effacer(s)?;
        }
        Ok("plugins")
    } else if sur_les_courbes(s) {
        copier_les_courbes(s);
        let pris = s.project.points_pris();
        atelier(s, |a| {
            courbes::effacer(a, &pris);
            Ok(())
        })?;
        s.project.selection.points.clear();
        Ok("automation")
    } else if let Some(zone) = s.project.reperes.zone.clone() {
        presse::copier_la_zone(s)?;
        crate::temps::vider_la_zone(s, &zone)?;
        Ok("time_selection")
    } else if !rien_de_pris(s) {
        presse::couper(s, r, p)?;
        Ok("objects")
    } else {
        Ok("none")
    }
}

fn coller(s: &mut Session, r: &R, p: &Params) -> Branche {
    let envois_copies = !s.sends.copied.is_empty();
    let (zone, courbes_) = (s.project.reperes.zone.is_some(), sur_les_courbes(s));
    let pris = s.project.selection.objets(&s.project.doc);
    // Les cartes d'un objet qui est pris lui laissent les envois copiés en dernier.
    let sur_des_objets = match s.cards.host {
        Some(h) => pris.contains(&h.id),
        None => !pris.is_empty() && !courbes_ && !zone,
    };
    if envois_copies && (s.sends.sender.is_some() || (s.sends.last && sur_des_objets)) {
        envois::coller(s, r, p)?;
        return Ok("sends");
    }
    if s.cards.host.is_some() && !s.cards.copied.is_empty() {
        chaines::coller(s, r, p)?;
        return Ok("plugins");
    }
    if coller_les_courbes(s)? {
        return Ok(if courbes_ { "automation" } else { "automation_caret" });
    }
    if s.clipboard.is_some() {
        presse::poser(s, r, p)?;
    }
    Ok("objects")
}

/// Sur la zone, sur les points pris, sinon où le dernier clic a laissé le point d'insertion. Faux : il n'y a pas où.
fn coller_les_courbes(s: &mut Session) -> Result<bool, Error> {
    let Some(passage) = s.curves.take() else { return Ok(false) };
    let (doc, zone, pris) = (&s.project.doc, s.project.reperes.zone.as_ref(), s.project.points_pris());
    let la = courbes::endroit(doc, zone, &pris).map(|e| e.rangees).or_else(|| s.project.rangee_au_curseur().map(|r| vec![r]));
    let Some(la) = la else {
        s.curves = Some(passage);
        return Ok(false);
    };
    let curseur = s.project.reperes.curseur;
    let debut = match zone {
        Some(z) => z.debut,
        None if doc.snap_enabled => {
            Aimant::nouveau(doc.grid_mode, tempo::cadre_de(doc, la[0].objet.id), doc.zoom()).plus_proche(curseur)
        }
        None => curseur,
    };
    // Une courbe de vitesse ne va pas avec une source Melodyne.
    let (mut vers, mut melodyne): (Vec<(Id, Cible, f64)>, _) = (vec![], false);
    let mut courbes_ = vec![];
    for (c, r) in passage.courbes.iter().zip(&la) {
        if r.param == Parametre::Vitesse && r.objet.ara_source.is_some() && !r.objet.a_des_points(Parametre::Vitesse) {
            melodyne = true;
            continue;
        }
        vers.push((r.objet.id, Cible::nouvelle(r.param), r.origine()));
        courbes_.push(c.clone());
    }
    if melodyne {
        s.notify(Text::RefusalTitle, say(s.language, Text::AraSpeedCurve, &[]));
    }
    if !vers.is_empty() {
        let pose = Passage { courbes: courbes_, duree: passage.duree };
        let zone = atelier(s, |a| Ok(pose.coller(a, &vers, debut)))?;
        s.project.selection.points.clear();
        s.project.reperes.zone = zone;
    }
    s.curves = Some(passage);
    Ok(true)
}
