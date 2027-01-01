use serde_json::{Value, json};

/// Contrat stable : un script branche sur le code, jamais sur le message.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Code {
    UnknownCommand,
    BadParams,
    NotFound,
    InvalidState,
    EngineError,
    Timeout,
    InternalError,
}

impl Code {
    pub fn as_str(self) -> &'static str {
        match self {
            Code::UnknownCommand => "unknown_command",
            Code::BadParams => "bad_params",
            Code::NotFound => "not_found",
            Code::InvalidState => "invalid_state",
            Code::EngineError => "engine_error",
            Code::Timeout => "timeout",
            Code::InternalError => "internal_error",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Error {
    pub code: Code,
    /// En anglais, jamais traduit (M-APP-08).
    pub message: String,
    pub details: Option<Value>,
}

impl Error {
    pub fn new(code: Code, message: impl Into<String>) -> Self {
        Self { code, message: message.into(), details: None }
    }

    pub fn with(mut self, details: Value) -> Self {
        self.details = Some(details);
        self
    }

    pub fn json(&self) -> Value {
        let mut o = json!({"code": self.code.as_str(), "message": self.message});
        if let Some(d) = &self.details {
            o["details"] = d.clone();
        }
        o
    }
}
