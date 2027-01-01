use crate::{Code, Error};
use serde_json::{Map, Value};

/// Les paramètres d'une commande ; chaque lecture ratée donne le même `bad_params`.
#[derive(Default)]
pub struct Params(pub Map<String, Value>);

impl Params {
    /// `{"cmd":"x","params":{…}}`, ou les paramètres à plat à côté de `cmd`. `params` l'emporte.
    pub fn of(request: &Value) -> Self {
        if let Some(Value::Object(explicit)) = request.get("params") {
            return Self(explicit.clone());
        }
        let mut flat = request.as_object().cloned().unwrap_or_default();
        flat.remove("cmd");
        flat.remove("id");
        Self(flat)
    }

    fn get<'a, T>(&'a self, key: &str, expected: &str, read: impl Fn(&'a Value) -> Option<T>) -> Result<Option<T>, Error> {
        let Some(v) = self.0.get(key) else { return Ok(None) };
        read(v).map(Some).ok_or_else(|| {
            Error::new(Code::BadParams, format!("parameter '{key}': {expected} expected, {} received", type_name(v)))
        })
    }

    pub fn opt_str(&self, key: &str) -> Result<Option<&str>, Error> {
        self.get(key, "string", Value::as_str)
    }
    /// Un entier strict : `2.0` passe, `2.5` non.
    pub fn opt_int(&self, key: &str) -> Result<Option<i64>, Error> {
        self.get(key, "int", |v| {
            v.as_i64().or_else(|| v.as_f64().filter(|d| d.fract() == 0.0 && d.abs() < 9e15).map(|d| d as i64))
        })
    }
    pub fn opt_num(&self, key: &str) -> Result<Option<f64>, Error> {
        self.get(key, "number", Value::as_f64)
    }
    pub fn opt_bool(&self, key: &str) -> Result<Option<bool>, Error> {
        self.get(key, "bool", Value::as_bool)
    }

    pub fn str(&self, key: &str) -> Result<&str, Error> {
        self.opt_str(key)?.ok_or_else(|| missing(key, "string"))
    }
    pub fn int(&self, key: &str) -> Result<i64, Error> {
        self.opt_int(key)?.ok_or_else(|| missing(key, "int"))
    }
    pub fn num(&self, key: &str) -> Result<f64, Error> {
        self.opt_num(key)?.ok_or_else(|| missing(key, "number"))
    }
    pub fn bool(&self, key: &str) -> Result<bool, Error> {
        self.opt_bool(key)?.ok_or_else(|| missing(key, "bool"))
    }
    pub fn array(&self, key: &str) -> Result<&Vec<Value>, Error> {
        self.get(key, "array", Value::as_array)?.ok_or_else(|| missing(key, "array"))
    }
}

fn missing(key: &str, kind: &str) -> Error {
    Error::new(Code::BadParams, format!("parameter '{key}' ({kind}) required"))
}

fn type_name(v: &Value) -> &'static str {
    match v {
        Value::Null => "null",
        Value::Bool(_) => "bool",
        Value::Number(_) => "number",
        Value::String(_) => "string",
        Value::Array(_) => "array",
        Value::Object(_) => "object",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn explicit_wins_over_flat() {
        assert_eq!(Params::of(&json!({"id": 1, "cmd": "x", "a": 2})).0, *json!({"a": 2}).as_object().unwrap());
        assert_eq!(Params::of(&json!({"cmd": "x", "a": 2, "params": {"b": 3}})).0, *json!({"b": 3}).as_object().unwrap());
    }

    #[test]
    fn messages_are_those_of_the_contract() {
        let p = Params::of(&json!({"n": 2.5, "two": 2.0, "s": null}));
        assert_eq!(p.opt_int("n").unwrap_err().message, "parameter 'n': int expected, number received");
        assert_eq!(p.opt_int("two").unwrap(), Some(2));
        assert_eq!(p.str("s").unwrap_err().message, "parameter 's': string expected, null received");
        assert_eq!(p.str("z").unwrap_err().message, "parameter 'z' (string) required");
        assert_eq!(p.opt_bool("z").unwrap(), None);
    }
}
