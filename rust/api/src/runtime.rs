//! `help`, `wait_idle`, `batch` : ce qui ne dépend pas du document.

use crate::{Code, Command, Error, Host, Param, Params, Progress, Registry, Step, Task, Undo};
use serde_json::{Value, json};
use std::time::{Duration, Instant};

const fn optional(name: &'static str, kind: &'static str, doc: &'static str) -> Param {
    Param { name, kind, required: false, doc }
}

pub(crate) fn commands<H: Host>() -> [Command<H>; 3] {
    [
        Command {
            name: "help",
            summary: "Lists the available commands and their parameters.",
            params: const { &[optional("name", "string", "Detail only this command.")] },
            undo: Undo::None,
            run: help,
        },
        Command {
            name: "wait_idle",
            summary: "Waits for the model's deferred work to finish.",
            params: const {
                &[
                    optional("timeout_ms", "int", "Waiting budget (default 5000)."),
                    optional(
                        "settle_ms",
                        "int",
                        "Grace period after things go quiet, for the engine's deferred work (default 0).",
                    ),
                ]
            },
            undo: Undo::None,
            run: wait_idle,
        },
        Command {
            name: "batch",
            summary: "Runs a sequence of commands under A SINGLE undo. With coalesce=true, the \
                      flattening cache is rebuilt ONCE on the way out — but the commands in the \
                      batch then see the lane cache as it was at the START of the batch, and those \
                      that read it (duplicate, groups, auxes, MIDI, consolidated objects, time selection) \
                      do NOTHING without saying so. Only turn it on for a batch of pure, \
                      independent writes.",
            params: const {
                &[
                    Param {
                        name: "commands",
                        kind: "array<object>",
                        required: true,
                        doc: "{cmd, params} requests, run in order.",
                    },
                    optional("stop_on_error", "bool", "Stop at the first failure (default true)."),
                    optional(
                        "coalesce",
                        "bool",
                        "Coalesce item mutations (default false); only turn it on for a batch of pure, independent writes.",
                    ),
                ]
            },
            undo: Undo::Handled,
            run: batch,
        },
    ]
}

fn help<H: Host>(_: &mut H, registry: &Registry<H>, p: &Params) -> Result<Step<H>, Error> {
    Ok(Step::Done(match p.opt_str("name")? {
        Some(name) => {
            registry.commands.get(name).ok_or_else(|| Error::new(Code::NotFound, format!("unknown command: {name}")))?.json()
        }
        None => {
            let all: Vec<Value> = registry.commands.values().map(Command::json).collect();
            json!({"count": all.len(), "commands": all})
        }
    }))
}

// MARK: wait_idle

struct WaitIdle {
    started: Instant,
    timeout_ms: i64,
    settle: Duration,
    /// Le calme a été vu : reste le délai de grâce.
    settled_at: Option<Instant>,
}

fn millis(ms: i64) -> Duration {
    Duration::from_millis(ms.max(0) as u64)
}

fn wait_idle<H: Host>(_: &mut H, _: &Registry<H>, p: &Params) -> Result<Step<H>, Error> {
    let timeout_ms = p.opt_int("timeout_ms")?.unwrap_or(5000);
    let settle = millis(p.opt_int("settle_ms")?.unwrap_or(0));
    Ok(Step::Wait(Box::new(WaitIdle { started: Instant::now(), timeout_ms, settle, settled_at: None })))
}

impl<H: Host> Task<H> for WaitIdle {
    fn advance(&mut self, host: &mut H, _: &Registry<H>, now: Instant) -> Progress {
        let pending = host.in_flight();
        if self.settled_at.is_none() {
            if !pending.is_empty() {
                let end = self.started.checked_add(millis(self.timeout_ms));
                if end.is_some_and(|end| now >= end) {
                    let message = format!("still busy after {} ms", self.timeout_ms);
                    return Progress::Done(Err(Error::new(Code::Timeout, message).with(json!({"in_flight": pending}))));
                }
                return Progress::Until(end);
            }
            self.settled_at = Some(now);
        }
        let end = self.settled_at.and_then(|t| t.checked_add(self.settle));
        if end.is_none_or(|end| now < end) {
            return Progress::Until(end);
        }
        // Le délai a pu laisser repartir quelque chose : on le dit.
        let waited = now.duration_since(self.started).as_millis() as u64;
        Progress::Done(Ok(json!({"idle": pending.is_empty(), "waited_ms": waited, "in_flight": pending})))
    }
}

// MARK: batch

struct Batch<H> {
    entries: Vec<Value>,
    stop_on_error: bool,
    next: usize,
    current: Option<Box<dyn Task<H>>>,
    results: Vec<Value>,
    first_error: Option<Error>,
}

fn batch<H: Host>(host: &mut H, _: &Registry<H>, p: &Params) -> Result<Step<H>, Error> {
    let entries = p.array("commands")?.clone();
    if entries.is_empty() {
        return Err(Error::new(Code::BadParams, "'commands' cannot be empty"));
    }
    let stop_on_error = p.opt_bool("stop_on_error")?.unwrap_or(true);
    p.opt_bool("coalesce")?; // rien à regrouper tant qu'aucune commande n'écrit d'objet (lot 2)
    host.batch_begins();
    Ok(Step::Wait(Box::new(Batch { entries, stop_on_error, next: 0, current: None, results: vec![], first_error: None })))
}

impl<H: Host> Batch<H> {
    fn start(&self, host: &mut H, registry: &Registry<H>) -> Result<Step<H>, Error> {
        let (index, entry) = (self.next, &self.entries[self.next]);
        let name = entry
            .get("cmd")
            .and_then(Value::as_str)
            .ok_or_else(|| Error::new(Code::BadParams, format!("command {index}: field 'cmd' required")))?;
        if name == "batch" {
            return Err(Error::new(Code::InvalidState, "nested batch not allowed"));
        }
        registry.execute(host, name, &Params::of(entry))
    }

    fn record(&mut self, outcome: Result<Value, Error>) {
        self.results.push(match outcome {
            Ok(value) => json!({"index": self.next, "cmd": self.entries[self.next]["cmd"], "ok": true, "result": value}),
            Err(error) => {
                let row = json!({"index": self.next, "ok": false, "error": error.json()});
                self.first_error.get_or_insert(error);
                row
            }
        });
        self.next += 1;
    }
}

impl<H: Host> Task<H> for Batch<H> {
    fn advance(&mut self, host: &mut H, registry: &Registry<H>, now: Instant) -> Progress {
        loop {
            if let Some(mut task) = self.current.take() {
                match task.advance(host, registry, now) {
                    Progress::Done(outcome) => self.record(outcome),
                    wait => {
                        self.current = Some(task);
                        return wait;
                    }
                }
            } else if self.next == self.entries.len() || (self.stop_on_error && self.first_error.is_some()) {
                break;
            } else {
                match self.start(host, registry) {
                    Ok(Step::Wait(task)) => self.current = Some(task),
                    Ok(Step::Done(value)) => self.record(Ok(value)),
                    Err(error) => self.record(Err(error)),
                }
            }
        }
        host.batch_ends();
        if let Err(refused) = host.edit_ends(self.stop_on_error && self.first_error.is_some()) {
            return Progress::Done(Err(refused));
        }
        let results = std::mem::take(&mut self.results);
        Progress::Done(match self.first_error.take() {
            Some(error) if self.stop_on_error => Err(Error { details: Some(json!({"results": results})), ..error }),
            _ => {
                let failed = results.iter().filter(|r| r["ok"] == false).count();
                Ok(json!({"count": results.len(), "failed": failed, "results": results}))
            }
        })
    }
}
