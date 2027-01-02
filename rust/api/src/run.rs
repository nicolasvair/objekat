use crate::{Code, Error, Host, Params, Progress, Registry, Step, Task};
use serde_json::{Value, json};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::time::Instant;

/// Une requête, et où mettre sa réponse.
pub struct Request {
    pub body: Value,
    pub reply: Sender<Value>,
}

pub enum Event {
    Request(Request),
    /// Un travail en fond a fini.
    Woken,
    /// Arrêt demandé par le système.
    Stop,
}

struct Waiting<H> {
    id: Value,
    task: Box<dyn Task<H>>,
    reply: Sender<Value>,
    until: Option<Instant>,
}

/// La boucle du fil du modèle, jusqu'à [`Event::Stop`]. Rien à faire = aucun réveil : elle dort jusqu'à un événement, ou jusqu'à
/// l'échéance de ce qui attend.
pub fn run<H: Host>(host: &mut H, registry: &Registry<H>, events: &Receiver<Event>) {
    let mut waiting: Vec<Waiting<H>> = vec![];
    loop {
        let event = match waiting.iter().filter_map(|w| w.until).min() {
            None => events.recv().map_err(|_| RecvTimeoutError::Disconnected),
            Some(at) => events.recv_timeout(at.saturating_duration_since(Instant::now())),
        };
        match event {
            Ok(Event::Request(request)) => waiting.extend(begin(host, registry, request)),
            Ok(Event::Woken) => host.woken(),
            Ok(Event::Stop) | Err(RecvTimeoutError::Disconnected) => return,
            Err(RecvTimeoutError::Timeout) => {}
        }
        let now = Instant::now();
        waiting.retain_mut(|w| match w.task.advance(host, registry, now) {
            Progress::Until(until) => {
                w.until = until;
                true
            }
            Progress::Done(outcome) => {
                let _ = w.reply.send(response(w.id.take(), outcome)); // le client est peut-être parti
                false
            }
        });
    }
}

fn begin<H: Host>(host: &mut H, registry: &Registry<H>, request: Request) -> Option<Waiting<H>> {
    let Request { body, reply } = request;
    let id = body.get("id").cloned().unwrap_or(Value::Null);
    let step = match body.get("cmd").and_then(Value::as_str) {
        Some(name) => registry.execute(host, name, &Params::of(&body)),
        None => Err(Error::new(Code::BadParams, "field 'cmd' (string) required")),
    };
    let outcome = match step {
        Ok(Step::Wait(task)) => return Some(Waiting { id, task, reply, until: None }),
        Ok(Step::Done(value)) => Ok(value),
        Err(error) => Err(error),
    };
    let _ = reply.send(response(id, outcome));
    None
}

pub(crate) fn response(id: Value, outcome: Result<Value, Error>) -> Value {
    match outcome {
        Ok(result) => json!({"id": id, "ok": true, "result": result}),
        Err(error) => json!({"id": id, "ok": false, "error": error.json()}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Command, Undo};
    use std::sync::mpsc::channel;
    use std::time::Duration;

    /// Occupé tant que `busy` n'est pas à zéro ; `tick` en retire un.
    struct Fake {
        busy: usize,
    }

    impl Host for Fake {
        fn in_flight(&self) -> Vec<String> {
            (0..self.busy).map(|i| format!("work {i}")).collect()
        }
    }

    fn tick(h: &mut Fake, _: &Registry<Fake>, _: &Params) -> Result<Step<Fake>, Error> {
        h.busy = h.busy.checked_sub(1).ok_or_else(|| Error::new(Code::InvalidState, "nothing left"))?;
        Ok(Step::Done(json!({"busy": h.busy})))
    }

    /// Envoie tout d'un coup ; rend les réponses dans l'ordre des requêtes.
    fn ask(busy: usize, requests: &[Value]) -> Vec<Value> {
        let registry = Registry::new([Command { name: "tick", summary: "", params: &[], undo: Undo::None, run: tick }]);
        let (tx, rx) = channel();
        let replies: Vec<_> = requests
            .iter()
            .map(|body| {
                let (reply, answer) = channel();
                tx.send(Event::Request(Request { body: body.clone(), reply })).unwrap();
                answer
            })
            .collect();
        let loop_ = std::thread::spawn(move || run(&mut Fake { busy }, &registry, &rx));
        let out = replies.iter().map(|r| r.recv_timeout(Duration::from_secs(5)).expect("a reply")).collect();
        tx.send(Event::Stop).unwrap();
        loop_.join().unwrap();
        out
    }

    #[test]
    fn errors_keep_the_id_and_the_code() {
        let r = ask(0, &[json!({"id": "a", "cmd": "nope"}), json!({"id": 2}), json!(3), json!({"cmd": "help", "name": "nope"})]);
        assert_eq!(
            r[0],
            json!({"id": "a", "ok": false, "error": {"code": "unknown_command", "message": "unknown command: nope"}})
        );
        assert_eq!(r[1]["error"]["message"], "field 'cmd' (string) required");
        assert_eq!((&r[2]["id"], &r[2]["error"]["code"]), (&Value::Null, &json!("bad_params")));
        assert_eq!(r[3]["error"]["code"], "not_found");
    }

    #[test]
    fn help_lists_everything_sorted() {
        let r = &ask(0, &[json!({"cmd": "help"})])[0]["result"];
        let names: Vec<_> = r["commands"].as_array().unwrap().iter().map(|c| c["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["batch", "help", "tick", "wait_idle"]);
        assert_eq!((&r["count"], &r["commands"][0]["undo"]), (&json!(4), &json!("handled")));
    }

    #[test]
    fn waiting_does_not_hold_the_others() {
        let r = ask(1, &[json!({"cmd": "wait_idle"}), json!({"cmd": "tick"})]);
        assert_eq!(r[1]["result"]["busy"], 0);
        assert_eq!((&r[0]["result"]["idle"], &r[0]["result"]["in_flight"]), (&json!(true), &json!([])));
    }

    #[test]
    fn a_wait_that_expires_says_what_it_waited_for() {
        let r = &ask(1, &[json!({"cmd": "wait_idle", "timeout_ms": 20})])[0]["error"];
        assert_eq!((&r["code"], &r["message"]), (&json!("timeout"), &json!("still busy after 20 ms")));
        assert_eq!(r["details"]["in_flight"], json!(["work 0"]));
    }

    #[test]
    fn settle_is_waited_for() {
        let r = ask(0, &[json!({"cmd": "wait_idle", "settle_ms": 30}), json!({"cmd": "wait_idle", "timeout_ms": i64::MAX})]);
        assert!(r[0]["result"]["waited_ms"].as_u64().unwrap() >= 30);
        assert_eq!(r[1]["ok"], true);
    }

    #[test]
    fn batch_stops_or_goes_on() {
        let commands =
            json!([{"cmd": "tick"}, {"cmd": "wait_idle", "params": {"settle_ms": 5}}, {"cmd": "batch"}, {"cmd": "tick"}]);
        let r = &ask(1, &[json!({"cmd": "batch", "params": {"commands": commands}})])[0]["error"];
        assert_eq!((&r["code"], &r["message"]), (&json!("invalid_state"), &json!("nested batch not allowed")));
        assert_eq!(r["details"]["results"].as_array().unwrap().len(), 3);
        assert_eq!(r["details"]["results"][1]["cmd"], "wait_idle");

        let r = &ask(1, &[json!({"cmd": "batch", "commands": commands, "stop_on_error": false})])[0]["result"];
        assert_eq!((&r["count"], &r["failed"]), (&json!(4), &json!(2)));
        let r = &ask(0, &[json!({"cmd": "batch", "commands": []})])[0]["error"];
        assert_eq!(r["message"], "'commands' cannot be empty");
    }
}
