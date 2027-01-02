//! Les stems. Noms, textes et réponses sont ceux de l'app Swift (`Commands+Stems.swift`).

use crate::commands::{Answer, done, identifiant};
use crate::gestes::mauvais;
use crate::language::{Text, say};
use crate::objets::{cibles, impossible};
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::Refus;
use objekat_edition::bus::{self, Sortie, TEINTES, Teinte};
use objekat_modele::document::{Largeur, Stem};
use objekat_modele::objet::Couleur;
use objekat_modele::{Document, Id};
use serde_json::{Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "stem.add",
            summary: "Creates a stem (an output bus).",
            params: &[
                Param { name: "name", kind: "string", required: true, doc: "Stem name." },
                Param { name: "format", kind: "string", required: false, doc: "mono | stereo (default stereo)." },
                Param { name: "color_index", kind: "int", required: false, doc: "Tint 0…8 (default 1)." },
            ],
            undo: Undo::Handled,
            run: ajouter,
        },
        Command {
            name: "stem.remove",
            summary: "Deletes a stem; its objects go back to the Main.",
            params: &[Param { name: "id", kind: "uuid", required: true, doc: "Stem to delete." }],
            undo: Undo::Handled,
            run: enlever,
        },
        Command {
            name: "stem.rename",
            summary: "Renames a stem.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target stem." },
                Param { name: "name", kind: "string", required: true, doc: "New name." },
            ],
            undo: Undo::Handled,
            run: renommer,
        },
        Command {
            name: "stem.recolor",
            summary: "Changes a stem's tint: one of the nine of the palette, or a free colour.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target stem." },
                Param { name: "color_index", kind: "int", required: false, doc: "Tint 0…8." },
                Param {
                    name: "color_hex",
                    kind: "string",
                    required: false,
                    doc: "A free colour, \"#RRGGBB\", instead of the tint.",
                },
            ],
            undo: Undo::Handled,
            run: colorer,
        },
        Command {
            name: "stem.move",
            summary: "Reorders the bar: moves a stem to `index` (the Main is never a target).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Stem to move." },
                Param { name: "index", kind: "int", required: true, doc: "New position, 1...stem count - 1 (0 = the Main)." },
            ],
            undo: Undo::Handled,
            run: deplacer,
        },
        Command {
            name: "stem.assign",
            summary: "Assigns objects to a stem (a group's children follow).",
            params: &[
                Param { name: "stem", kind: "uuid", required: true, doc: "Receiving stem." },
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
            ],
            undo: Undo::Bus,
            run: affecter,
        },
        Command {
            name: "stem.set_gain",
            summary: "Always refused: a stem is an export channel and has no level, the Main neither. Lay a gain stage in its chain: plugin.add_gain_stage {host: <stem>, face: \"gain\", gain_db}.",
            params: &[
                Param { name: "id", kind: "uuid", required: false, doc: "Ignored." },
                Param { name: "db", kind: "number", required: false, doc: "Ignored." },
            ],
            undo: Undo::None,
            run: sans_gain,
        },
        Command {
            name: "stem.mute",
            summary: "Mutes or unmutes a stem's bus (without touching the objects' own mute).",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target stem." },
                Param { name: "muted", kind: "bool", required: false, doc: "Wanted state; absent = toggle." },
            ],
            undo: Undo::Handled,
            run: muet,
        },
        Command {
            name: "stem.set_output",
            summary: "Where a stem leaves: `main` (the default), a pair of the card's outputs (`1-2`, `3-4`…), or `none` (computed, heard nowhere). The Main only takes a pair. A pair the card does not have is kept and answered `output_absent`: the Main then plays on 1-2, another stem is silent. Refused during a recording.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target stem." },
                Param { name: "output", kind: "string", required: true, doc: "main | none | 1-2 | 3-4 | …" },
            ],
            undo: Undo::Handled,
            run: sortir,
        },
        Command {
            name: "stem.set_latency",
            summary: "« Complex latency »: how far ahead a stem that leaves by the card is computed, in samples (the Main too); 0 = the card's own. Kept while the option is off (`audio.set_complex_latency`) and while the stem goes to the Main, whose latency it then follows. `played`: what it is now, never less than the card's. Refused during a recording.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target stem." },
                Param { name: "frames", kind: "int", required: true, doc: "0, or a power of two up to 2048. 512 to begin with." },
            ],
            undo: Undo::Handled,
            run: retarder,
        },
        Command {
            name: "stem.level",
            summary: "Instantaneous audio level of the bus (VU). Read only.",
            params: &[Param { name: "id", kind: "uuid", required: false, doc: "Target stem; default = all." }],
            undo: Undo::None,
            run: niveau,
        },
        Command {
            name: "stem.route_to_main",
            summary: "Sums (or not) the stem's bus into the main mix. The same as `stem.set_output` with `main` or `none`.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target stem." },
                Param { name: "on", kind: "bool", required: true, doc: "true = summed into the Main." },
            ],
            undo: Undo::Handled,
            run: rendre_au_main,
        },
    ]
}

pub fn le_stem(s: &Session, p: &Params, cle: &str) -> Result<(Id, usize), Error> {
    let id = identifiant(p, cle)?;
    let rang = bus::rang(&s.project.doc, id);
    rang.map(|i| (id, i)).ok_or_else(|| Error::new(Code::NotFound, format!("unknown stem: {id}")))
}

/// Un stem, mais pas le Main.
fn sauf_le_main(s: &Session, p: &Params, pourquoi: &str) -> Result<Id, Error> {
    let (id, rang) = le_stem(s, p, "id")?;
    if rang == 0 { Err(impossible(pourquoi)) } else { Ok(id) }
}

fn regler(s: &mut Session, geste: impl FnOnce(&Document) -> Document) -> Result<(), Error> {
    s.project.faire(|d| Ok(geste(d)))
}

/// Ce que le stem est devenu.
fn relu(s: &Session, id: Id) -> Result<&Stem, Error> {
    s.project.doc.stems.iter().find(|s| s.id == id).ok_or_else(|| impossible("the stem is gone"))
}

pub fn couleur(c: Option<i64>) -> Value {
    c.map(|c| format!("#{c:06X}")).into()
}

fn ajouter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (nom, mot) = (p.str("name")?, p.opt_str("format")?.unwrap_or("stereo"));
    let format = match mot {
        "mono" => Largeur::Mono,
        "stereo" => Largeur::Stereo,
        _ => return Err(mauvais(format!("unknown format: '{mot}' (mono or stereo)"))),
    };
    let (teinte, neuf) = (p.opt_int("color_index")?.unwrap_or(1), id());
    regler(s, |d| bus::ajouter(d, neuf, nom, teinte, format))?;
    done(json!({"id": neuf.to_string(), "name": nom}))
}

fn enlever(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = sauf_le_main(s, p, "the Main cannot be deleted")?;
    regler(s, |d| bus::enlever(d, id))?;
    done(json!({"removed": id.to_string(), "stems": s.project.doc.stems.len()}))
}

fn renommer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, _) = le_stem(s, p, "id")?;
    let nom = p.str("name")?;
    regler(s, |d| bus::renommer(d, id, nom))?;
    done(json!({"id": id.to_string(), "name": relu(s, id)?.name}))
}

fn colorer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, _) = le_stem(s, p, "id")?;
    let teinte = if let Some(mot) = p.opt_str("color_hex")? {
        let libre = Couleur::parse(mot).ok_or_else(|| mauvais(format!("color_hex: #RRGGBB (got '{mot}')")))?;
        Teinte::Libre(libre.0.into())
    } else {
        let n = p.int("color_index")?;
        if !(0..TEINTES.len() as i64).contains(&n) {
            return Err(mauvais(format!("color_index: 0…{} (got {n})", TEINTES.len() - 1)));
        }
        Teinte::Rang(n)
    };
    regler(s, |d| bus::colorer(d, id, teinte))?;
    let stem = relu(s, id)?;
    done(json!({"id": id.to_string(), "color_index": stem.color_index, "color_hex": couleur(stem.color_hex)}))
}

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = sauf_le_main(s, p, "the Main cannot be moved")?;
    let (vers, fin) = (p.int("index")?, s.project.doc.stems.len() as i64 - 1);
    if !(1..=fin).contains(&vers) {
        return Err(mauvais(format!("index out of range: {vers} (1...{fin})")));
    }
    regler(s, |d| bus::deplacer(d, id, vers as usize))?;
    done(json!({"stems": s.project.doc.stems.iter().map(|s| s.id.to_string()).collect::<Vec<_>>()}))
}

fn affecter(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (stem, _) = le_stem(s, p, "stem")?;
    let ids = cibles(s, p)?;
    let langue = s.language;
    s.project.faire(|d| {
        bus::affecter(d, &ids, stem).map_err(|r| {
            let texte = if r == Refus::StemDUneImage { Text::StemPicture } else { Text::StemChild };
            impossible(&format!("nothing assigned: {}", say(langue, texte, &[])))
        })
    })?;
    done(json!({"stem": stem.to_string(), "count": ids.len()}))
}

fn sans_gain(_: &mut Session, _: &R, _: &Params) -> Answer {
    Err(impossible(
        "a stem has no gain of its own: use a gain stage in its chain (plugin.add_gain_stage, host = the stem, face = gain, gain_db = the level)",
    ))
}

fn muet(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, rang) = le_stem(s, p, "id")?;
    let voulu = p.opt_bool("muted")?.unwrap_or(!relu(s, id)?.muted);
    if voulu && rang == 0 {
        return Err(impossible("the Main cannot be muted"));
    }
    regler(s, |d| bus::muet(d, id, voulu))?;
    done(json!({"id": id.to_string(), "muted": relu(s, id)?.muted}))
}

fn sortir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, rang) = le_stem(s, p, "id")?;
    let mot = p.str("output")?;
    let par = Sortie::lire(mot).ok_or_else(|| mauvais(format!("output '{mot}': main, none, or a pair (1-2, 3-4…)")))?;
    if rang == 0 && !matches!(par, Sortie::Paire(_)) {
        return Err(impossible("the Main leaves by a pair of the card"));
    }
    regler(s, |d| bus::sortir(d, id, par))?;
    let stem = relu(s, id)?;
    let sortie = Sortie::de(stem, rang == 0);
    done(json!({
        "id": id.to_string(), "output": sortie.mot(), "output_absent": s.ecoute.paire_absente(sortie), "route_to_main": stem.route_to_main,
    }))
}

fn retarder(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, _) = le_stem(s, p, "id")?;
    let images = p.int("frames")?;
    if !bus::est_une_latence(images) {
        return Err(mauvais(format!("frames {images}: 0, or a power of two from 16 to {}", bus::LATENCE_MAXIMALE)));
    }
    regler(s, |d| bus::latence(d, id, images))?;
    let gardee = relu(s, id)?.latency.unwrap_or(bus::LATENCE);
    done(json!({"id": id.to_string(), "latency": gardee, "played": s.ecoute.latence_jouee(gardee)}))
}

fn niveau(s: &mut Session, _: &R, p: &Params) -> Answer {
    if p.opt_str("id")?.is_some() {
        let (id, _) = le_stem(s, p, "id")?;
        return done(json!({"id": id.to_string(), "level": s.ecoute.niveau(id)}));
    }
    let niveaux: serde_json::Map<String, Value> =
        s.project.doc.stems.iter().map(|b| (b.id.to_string(), s.ecoute.niveau(b.id).into())).collect();
    done(json!({"levels": niveaux}))
}

fn rendre_au_main(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, rang) = le_stem(s, p, "id")?;
    let oui = p.bool("on")?;
    // « Non » n'enlève pas sa paire à un stem qui en a déjà une.
    if rang > 0 && relu(s, id)?.route_to_main != oui {
        regler(s, |d| bus::sortir(d, id, if oui { Sortie::Main } else { Sortie::Aucune }))?;
    }
    done(json!({"id": id.to_string(), "route_to_main": relu(s, id)?.route_to_main}))
}
