use crate::{Code, Error, Params, runtime};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::time::Instant;

/// Ce sur quoi les commandes agissent (la session), vu d'ici.
pub trait Host: Sized + 'static {
    /// Ce qui est encore en cours, en clair : `wait_idle` attend que ce soit vide.
    fn in_flight(&self) -> Vec<String>;
    /// Un travail en fond a fini : prendre son résultat.
    fn woken(&mut self) {}
    /// Une commande a fini, quoi qu'elle ait fait.
    fn moved_on(&mut self) {}
    /// Un `batch` commence, puis finit : tout ce qu'il a fait ne demande qu'un pas d'annulation.
    fn batch_begins(&mut self) {}
    fn batch_ends(&mut self) {}
    /// Une commande qui peut écrire commence ; celles d'un `batch` passent aussi par ici.
    fn edit_begins(&mut self, _: &Params) {}
    /// Elle a fini, `failed` : en erreur. Ce qu'elle a fait peut encore être refusé.
    fn edit_ends(&mut self, _failed: bool) -> Result<(), Error> {
        Ok(())
    }
}

/// Qui pose le pas d'annulation. Publié par `help` ; `Bus` prend effet avec l'annulation, au lot 2.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Undo {
    None,
    Bus,
    Handled,
}

pub struct Param {
    pub name: &'static str,
    pub kind: &'static str,
    pub required: bool,
    pub doc: &'static str,
}

/// Une commande répond tout de suite, ou rend une tâche que la boucle reprendra : pendant ce temps les autres clients sont servis.
pub enum Step<H> {
    Done(Value),
    Wait(Box<dyn Task<H>>),
}

pub enum Progress {
    Done(Result<Value, Error>),
    /// À reprendre au prochain événement, ou à cet instant au plus tard.
    Until(Option<Instant>),
}

pub trait Task<H> {
    fn advance(&mut self, host: &mut H, registry: &Registry<H>, now: Instant) -> Progress;
}

pub type Handler<H> = fn(&mut H, &Registry<H>, &Params) -> Result<Step<H>, Error>;

pub struct Command<H> {
    pub name: &'static str,
    pub summary: &'static str,
    pub params: &'static [Param],
    pub undo: Undo,
    pub run: Handler<H>,
}

impl<H> Command<H> {
    pub(crate) fn json(&self) -> Value {
        let params: Vec<Value> =
            self.params.iter().map(|p| json!({"name": p.name, "type": p.kind, "required": p.required, "doc": p.doc})).collect();
        let undo = match self.undo {
            Undo::None => "none",
            Undo::Bus => "bus",
            Undo::Handled => "handled",
        };
        json!({"name": self.name, "summary": self.summary, "undo": undo, "params": params})
    }
}

pub struct Registry<H> {
    pub(crate) commands: BTreeMap<&'static str, Command<H>>,
}

impl<H: Host> Registry<H> {
    /// `help`, `wait_idle` et `batch` y sont d'office.
    pub fn new(commands: impl IntoIterator<Item = Command<H>>) -> Self {
        let all = runtime::commands().into_iter().chain(commands);
        Self { commands: all.map(|c| (c.name, c)).collect() }
    }

    pub fn execute(&self, host: &mut H, name: &str, params: &Params) -> Result<Step<H>, Error> {
        let command =
            self.commands.get(name).ok_or_else(|| Error::new(Code::UnknownCommand, format!("unknown command: {name}")))?;
        if command.undo == Undo::None {
            let outcome = (command.run)(host, self, params);
            host.moved_on();
            return outcome;
        }
        host.edit_begins(params);
        let outcome = (command.run)(host, self, params);
        match &outcome {
            Ok(Step::Wait(_)) => {} // `batch` : il finit lui-même
            outcome => {
                let ended = host.edit_ends(outcome.is_err());
                host.moved_on();
                ended?;
            }
        }
        outcome
    }
}
