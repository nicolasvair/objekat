import Foundation

/// Which session formats this build opens (M-PRJ-08, M-PRJ-09). Read off the file's `version` alone, BEFORE the
/// document is decoded: a format too old or too new may not even decode. Pure (@see tools/test_session_format_gate.swift).
enum SessionFormatGate {

    /// The oldest format that opens. Up to 24, the trims and the FX link outputs were not gain stages.
    static let oldest = 25

    enum Verdict: Equatable {
        case current
        /// Refused: its number.
        case tooOld(Int)
        /// Opens after a warning; the file is never written over: its number.
        case newer(Int)
    }

    static func verdict(version: Int, current: Int) -> Verdict {
        if version < oldest { return .tooOld(version) }
        return version > current ? .newer(version) : .current
    }

    private struct Header: Decodable { var version: Int? }

    /// The file's format number, nil when the JSON carries none (it is then no project, and the decoder says so).
    static func version(of data: Data) -> Int? {
        try? JSONDecoder().decode(Header.self, from: data).version
    }
}

/// Why a file was not read as a project, when the reason is its format.
enum SessionFormatError: Error, Equatable, CustomStringConvertible {
    case tooOld(Int)
    /// A newer format this build could not decode.
    case newerUnreadable(Int)

    /// English: what the command API answers.
    var description: String {
        switch self {
        case .tooOld(let v):
            return "session format \(v) is too old: this version opens formats \(SessionFormatGate.oldest) and later"
        case .newerUnreadable(let v):
            return "session format \(v) comes from a newer version of the app and cannot be read by this one"
        }
    }
}
