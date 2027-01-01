use crate::{Code, Error, run::response};
use serde_json::Value;
use std::io::{self, BufRead, BufReader, Read, Write};

/// Une ligne qui ne finit jamais ne doit pas faire grossir la mémoire sans fin.
const MAX_LINE: u64 = 32 * 1024 * 1024;

/// Sert un client jusqu'à son départ : une ligne, `ask`, une réponse. Les requêtes d'un client passent donc en série.
/// `ask` rend `None` quand l'app s'arrête.
pub fn converse(stream: impl Read + Write, ask: impl FnMut(Value) -> Option<Value>) -> io::Result<()> {
    converse_up_to(MAX_LINE, stream, ask)
}

fn converse_up_to(limit: u64, stream: impl Read + Write, mut ask: impl FnMut(Value) -> Option<Value>) -> io::Result<()> {
    let mut stream = BufReader::new(stream);
    let mut line = vec![];
    loop {
        line.clear();
        stream.by_ref().take(limit).read_until(b'\n', &mut line)?;
        if line.pop_if(|b| *b == b'\n').is_none() {
            return Ok(()); // fin du flux (un reste sans fin de ligne n'est pas une requête), ou ligne trop longue
        }
        line.pop_if(|b| *b == b'\r');
        if line.is_empty() {
            continue;
        }
        let answer = match serde_json::from_slice(&line) {
            Ok(request) => match ask(request) {
                Some(answer) => answer,
                None => return Ok(()),
            },
            Err(e) => response(Value::Null, Err(Error::new(Code::BadParams, format!("invalid JSON: {e}")))),
        };
        let mut out = answer.to_string();
        out.push('\n');
        stream.get_mut().write_all(out.as_bytes())?;
        if line.capacity() > 1 << 20 {
            line = vec![]; // une grosse requête ne garde pas sa place
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::io::Cursor;

    struct Pipe(Cursor<Vec<u8>>, Vec<u8>);
    impl Read for Pipe {
        fn read(&mut self, b: &mut [u8]) -> io::Result<usize> {
            let n = b.len().min(3); // des paquets minuscules
            self.0.read(&mut b[..n])
        }
    }
    impl Write for Pipe {
        fn write(&mut self, b: &[u8]) -> io::Result<usize> {
            self.1.write(b)
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    fn talk(limit: u64, text: &[u8]) -> Vec<Value> {
        let mut pipe = Pipe(Cursor::new(text.to_vec()), vec![]);
        converse_up_to(limit, &mut pipe, |v| Some(json!({"got": v}))).unwrap();
        pipe.1.split(|b| *b == b'\n').filter(|l| !l.is_empty()).map(|l| serde_json::from_slice(l).unwrap()).collect()
    }

    #[test]
    fn lines_in_order_crlf_and_blank_ones_tolerated() {
        assert_eq!(talk(99, "1\r\n\n\r\n\"é\"\n3".as_bytes()), [json!({"got": 1}), json!({"got": "é"})]);
    }

    #[test]
    fn invalid_json_is_answered_and_the_rest_goes_on() {
        let r = talk(99, b"{oops\n\xff\n2\n");
        assert_eq!((&r[0]["id"], &r[0]["error"]["code"]), (&Value::Null, &json!("bad_params")));
        assert!(r[0]["error"]["message"].as_str().unwrap().starts_with("invalid JSON: "));
        assert_eq!((r.len(), &r[2]["got"]), (3, &json!(2)));
    }

    #[test]
    fn an_endless_line_closes() {
        assert_eq!(talk(8, b"1\n123456789\n2\n"), [json!({"got": 1})]);
    }
}
