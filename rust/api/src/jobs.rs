use crate::{Code, Error};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::time::{SystemTime, UNIX_EPOCH};

/// Les terminés gardés en mémoire : un long pilotage en enchaîne des milliers.
const MAX_FINISHED: usize = 200;

/// Les travaux longs : la commande rend un `job_id` tout de suite, l'appelant suit.
#[derive(Default)]
pub struct Jobs {
    jobs: BTreeMap<u64, Job>,
    last: u64,
}

struct Job {
    command: String,
    started: f64,
    /// L'instant et l'issue ; `None` = en cours.
    ended: Option<(f64, Result<Value, Error>)>,
}

fn now() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64())
}

impl Jobs {
    pub fn begin(&mut self, command: &str) -> u64 {
        self.last += 1;
        self.jobs.insert(self.last, Job { command: command.into(), started: now(), ended: None });
        self.last
    }

    /// Un travail déjà fini garde sa première issue.
    pub fn finish(&mut self, id: u64, outcome: Result<Value, Error>) {
        if let Some(job) = self.jobs.get_mut(&id).filter(|j| j.ended.is_none()) {
            job.ended = Some((now(), outcome));
        }
        let finished: Vec<u64> = self.jobs.iter().filter(|(_, j)| j.ended.is_some()).map(|(id, _)| *id).collect();
        for id in finished.iter().take(finished.len().saturating_sub(MAX_FINISHED)) {
            self.jobs.remove(id);
        }
    }

    pub fn running(&self) -> Vec<String> {
        self.jobs.iter().filter(|(_, j)| j.ended.is_none()).map(|(id, _)| format!("job-{id}")).collect()
    }

    pub fn is_running(&self, id: &str) -> Result<bool, Error> {
        Ok(self.json(id)?["state"] == "running")
    }

    /// Tous, du plus ancien au plus récent.
    pub fn all(&self) -> Vec<Value> {
        self.jobs.keys().filter_map(|id| self.json(&format!("job-{id}")).ok()).collect()
    }

    pub fn json(&self, id: &str) -> Result<Value, Error> {
        let found = id.strip_prefix("job-").and_then(|n| n.parse().ok()).and_then(|n| self.jobs.get(&n));
        let job = found.ok_or_else(|| Error::new(Code::NotFound, format!("unknown job: {id}")))?;
        let mut o = json!({"job_id": id, "command": job.command, "state": "running", "started_at": job.started});
        if let Some((ended, outcome)) = &job.ended {
            o["ended_at"] = json!(ended);
            o["duration_ms"] = json!(((ended - job.started).max(0.0) * 1000.0) as u64);
            let (state, key, value) = match outcome {
                Ok(v) => ("done", "result", v.clone()),
                Err(e) => ("failed", "error", e.json()),
            };
            o["state"] = json!(state);
            o[key] = value;
        }
        Ok(o)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_job_lives_then_keeps_its_first_outcome() {
        let mut jobs = Jobs::default();
        let (a, b) = (jobs.begin("x"), jobs.begin("y"));
        assert_eq!(jobs.running(), ["job-1", "job-2"]);
        jobs.finish(a, Ok(json!(1)));
        jobs.finish(a, Ok(json!(2)));
        jobs.finish(b, Err(Error::new(Code::EngineError, "no")));
        assert_eq!((&jobs.json("job-1").unwrap()["state"], &jobs.json("job-1").unwrap()["result"]), (&json!("done"), &json!(1)));
        assert_eq!(jobs.json("job-2").unwrap()["error"]["code"], "engine_error");
        assert_eq!(jobs.json("job-3").unwrap_err().message, "unknown job: job-3");
    }

    #[test]
    fn only_the_last_finished_ones_are_kept() {
        let mut jobs = Jobs::default();
        let running = jobs.begin("long");
        for _ in 0..MAX_FINISHED + 5 {
            let id = jobs.begin("x");
            jobs.finish(id, Ok(Value::Null));
        }
        assert_eq!((jobs.jobs.len(), jobs.running()), (MAX_FINISHED + 1, vec![format!("job-{running}")]));
    }
}
