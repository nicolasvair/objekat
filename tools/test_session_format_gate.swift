// Which session formats open (M-PRJ-08, M-PRJ-09): `EditViewModel/SessionFormatGate.swift`.
//
//     swiftc -parse-as-library ../objekat/EditViewModel/SessionFormatGate.swift test_session_format_gate.swift -o /tmp/sfg && /tmp/sfg

import Foundation

@main struct Main {
    static func main() {
        var bad = 0
        func check(_ label: String, _ ok: Bool) { print((ok ? "ok    " : "FAIL  ") + label); if !ok { bad += 1 } }
        func v(_ n: Int) -> SessionFormatGate.Verdict { SessionFormatGate.verdict(version: n, current: 59) }
        check("24 and less are too old", v(24) == .tooOld(24) && v(0) == .tooOld(0))
        check("25 to the current one open", v(25) == .current && v(59) == .current)
        check("above, a warning", v(59) == .newer(59))
        func read(_ s: String) -> Int? { SessionFormatGate.version(of: Data(s.utf8)) }
        check("the number is read without decoding the rest", read(#"{"version": 59, "items": "not a list"}"#) == 59)
        check("no number, or no JSON: nil", read("{}") == nil && read("hello") == nil)
        check("the reason names the number", "\(SessionFormatError.tooOld(12))".contains("12"))
        exit(bad == 0 ? 0 : 1)
    }
}
