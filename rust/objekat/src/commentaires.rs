//! Les commentaires, un par un. Noms, textes et réponses sont ceux de l'app Swift.

use crate::commands::{Answer, done, identifiant};
use crate::gestes::mauvais;
use crate::marques::{changer, teinte};
use crate::objets::identifiants;
use crate::places::textes;
use crate::projet::id;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::notes::{self, Voulu};
use objekat_edition::objets;
use objekat_edition::reperes::Marque;
use objekat_modele::Id;
use serde_json::{Value, json};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "comment.create",
            summary: "Lays a free text over a span of the timeline. The text is markdown, inline (bold, italic, code, links). A comment is not a sound object: it has no engine object. One laid on the timeline is not moved by a cut, while a ripple delete or an insert of time slides it (`timesel.ripple_delete`, `timesel.insert_time`); one laid IN a group is carried by the group like a child.",
            params: &[
                Param { name: "from", kind: "number", required: true, doc: "Start, in ABSOLUTE seconds." },
                Param { name: "to", kind: "number", required: true, doc: "End, in ABSOLUTE seconds." },
                Param {
                    name: "lane",
                    kind: "int",
                    required: false,
                    doc: "Its row (default 0), in the same frame as `object.add`'s — the BASE row, not the visual one: opening a group above it pushes the comment down with everything else instead of leaving it beside somebody else's lane. WITH `parent`, it is a row of that group's band (0 = the first row under it).",
                },
                Param {
                    name: "parent",
                    kind: "uuid",
                    required: false,
                    doc: "The GROUP to lay it IN, recursively. Absent = the timeline. The comment is then held by that group: its time stays ABSOLUTE and its row becomes the group's own, so it follows the group when it is moved or copied, and it is not drawn while the group is folded. A parent that is not a group is ignored.",
                },
                Param { name: "text", kind: "string", required: false, doc: "Its content." },
            ],
            undo: Undo::Handled,
            run: ecrire,
        },
        Command {
            name: "comment.set_text",
            summary: "Rewrites a comment's text.",
            params: &[
                Param { name: "comment", kind: "uuid", required: true, doc: "The comment." },
                Param { name: "text", kind: "string", required: true, doc: "Its new content, in markdown." },
            ],
            undo: Undo::Handled,
            run: reecrire,
        },
        Command {
            name: "comment.move",
            summary: "Moves a comment, and resizes, re-rows or re-homes it if asked.",
            params: &[
                Param { name: "comment", kind: "uuid", required: true, doc: "The comment." },
                Param { name: "at", kind: "number", required: true, doc: "Its new start, in ABSOLUTE seconds." },
                Param { name: "duration", kind: "number", required: false, doc: "Its new length." },
                Param { name: "lane", kind: "int", required: false, doc: "Its new row (the BASE one, in its own frame)." },
                Param {
                    name: "parent",
                    kind: "uuid",
                    required: false,
                    doc: "The GROUP to move it into. Give it EXPLICITLY NULL to bring it back onto the timeline; absent leaves the frame alone. `at` stays absolute; `lane` is read in the frame it ends up in. It keeps its id.",
                },
            ],
            undo: Undo::Handled,
            run: deplacer,
        },
        Command {
            name: "comment.crop",
            summary: "Crops SEVERAL comments by the same edge: every one takes the same delta, held back by the tightest (a comment keeps at least 0.05 s; a start edge does not go below 0). ONE undo point. Answers `dt`, the delta really applied (0 and no undo point if nothing moved).",
            params: &[
                Param { name: "ids", kind: "array<uuid>", required: true, doc: "The comments." },
                Param {
                    name: "edge",
                    kind: "string",
                    required: true,
                    doc: "`start` (the left edge moves, the end stays) or `end` (the right edge moves, the start stays).",
                },
                Param { name: "dt", kind: "number", required: true, doc: "The edge's travel in seconds (negative = leftwards)." },
            ],
            undo: Undo::Handled,
            run: rogner,
        },
        Command {
            name: "comment.set_color",
            summary: "A comment's hue. WITHOUT `color_index` it goes back to WHITE, which is what a comment is born: white is not in the object palette, so a note never reads as one more object laid on the lane.",
            params: &[
                Param { name: "comment", kind: "uuid", required: true, doc: "The comment." },
                Param {
                    name: "color_index",
                    kind: "int",
                    required: false,
                    doc: "A hue from the object palette (0…15). Absent = white.",
                },
            ],
            undo: Undo::Handled,
            run: colorer,
        },
        Command {
            name: "comment.remove",
            summary: "Deletes a comment.",
            params: &[Param { name: "comment", kind: "uuid", required: true, doc: "The comment." }],
            undo: Undo::Handled,
            run: enlever,
        },
    ]
}

fn inconnu(id: Id) -> Error {
    Error::new(Code::NotFound, format!("unknown comment: {id}"))
}

/// Le groupe nommé ; `null` : la timeline.
fn parent(p: &Params) -> Result<Option<Id>, Error> {
    if p.0.get("parent").is_none_or(Value::is_null) { Ok(None) } else { identifiant(p, "parent").map(Some) }
}

fn ecrire(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (parent, passage, ligne) = (parent(p)?, (p.num("from")?, p.num("to")?), p.opt_int("lane")?.unwrap_or(0));
    let texte = p.opt_str("text")?.unwrap_or_default().to_owned();
    let mut neuf = None;
    s.project.faire(|d| {
        let (doc, id) = notes::ecrire(d, parent, passage, ligne, texte, &mut id)
            .ok_or_else(|| mauvais("'from' and 'to' must bound a real span"))?;
        neuf = Some(id);
        Ok::<_, Error>(doc)
    })?;
    done(json!({"comment": neuf.map(|i| i.to_string())}))
}

fn reecrire(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, texte) = (identifiant(p, "comment")?, p.str("text")?);
    changer(s, |d| notes::changer(d, id, |c| c.text = texte.into()), || inconnu(id))?;
    done(json!({"comment": id.to_string()}))
}

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let note = identifiant(p, "comment")?;
    let (duree, ligne) = (p.opt_num("duration")?, p.opt_int("lane")?);
    let parent = p.0.contains_key("parent").then(|| parent(p)).transpose()?;
    let voulu = Voulu { debut: p.num("at")?, duree, ligne, parent };
    changer(s, |d| notes::deplacer(d, note, voulu, &mut id), || inconnu(note))?;
    done(json!({"comment": note.to_string()}))
}

fn rogner(s: &mut Session, _: &R, p: &Params) -> Answer {
    let par_le_debut = match p.str("edge")? {
        "start" => true,
        "end" => false,
        _ => return Err(mauvais("'edge': 'start' or 'end' was expected")),
    };
    let (ids, dt, mut fait) = (identifiants(p, "ids")?, p.num("dt")?, 0.0);
    s.project.faire(|d| {
        let rogne = notes::rogner(d, &ids, par_le_debut, dt, &mut id);
        let (doc, dt) = rogne.ok_or_else(|| Error::new(Code::NotFound, "unknown comment among the ids"))?;
        fait = dt;
        Ok::<_, Error>(doc)
    })?;
    done(json!({"dt": fait, "ids": textes(&ids)}))
}

fn colorer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, couleur) = (identifiant(p, "comment")?, teinte(p)?);
    changer(s, |d| notes::changer(d, id, |c| c.color_index = couleur), || inconnu(id))?;
    done(json!({"comment": id.to_string(), "color_index": couleur}))
}

fn enlever(s: &mut Session, _: &R, p: &Params) -> Answer {
    let id = identifiant(p, "comment")?;
    changer(s, |d| notes::trouver(d, id).map(|_| objets::enlever_les_commentaires(d, &[id])), || inconnu(id))?;
    s.project.selection.lacher_les_marques(&[Marque::Commentaire(id)]);
    done(json!({"removed": id.to_string()}))
}
