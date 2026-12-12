import Foundation

// MARK: - The model's chain against the engine's, after a compile (diagnostic, 2026-12-12)
//
// Bug reported 2026-12-12 and NOT reproduced: a mono chain fed a STEREO, delayed-sounding signal after a
// parallel branch was made; it survived a close / reopen and went away after the branch was deleted and
// re-made a few times. One reading is an engine node the model does not know about — a plugin left in a
// branch, a branch too many, a plugin compiled in the wrong series — that the model would never show and a
// save would carry on. Nothing here repairs: it COMPARES and says what differs, in the diagnostic journal
// (~/Library/Logs/Objekat) and over the API (`debug.chain_audit`), so the next occurrence leaves a trace.
//
// Pure: two trees of `ChainAuditNode`, no model, no engine (tools/test_chain_audit.swift).
//
//   • the MODEL side: every leaf plugin (gain stages included) by id; a parallel block by id with one series
//     per branch; an FX link bin's instances are inlined (the engine unfolds a bin into leaves); a send's
//     marker and a choice of channel are not plugins (the engine lays no keyed plugin for a marker, and a
//     pick is checked by its own scenarios);
//   • the ENGINE side (`debug.engine_chain`): role `fx` (a keyed plugin) and role `parallel` (a block, its
//     branches); everything else is a service plugin (fader, window, folds, picks, branch gains, sends).

indirect enum ChainAuditNode: Equatable {
    case leaf(String)
    case parallel(String, [[ChainAuditNode]])

    var key: String {
        switch self {
        case .leaf(let k): return k
        case .parallel(let k, _): return k
        }
    }
}

enum ChainAudit {

    /// The differences between the model's tree and the engine's, as short sentences (empty = in step).
    static func compare(model: [ChainAuditNode], engine: [ChainAuditNode]) -> [String] {
        var out: [String] = []

        // Keys present twice in the MODEL: the engine has one instance per key, so one place plays nothing.
        var seen: [String: Int] = [:]
        countKeys(model, into: &seen)
        for (k, n) in seen.sorted(by: { $0.key < $1.key }) where n > 1 {
            out.append("model: key \(short(k)) appears \(n) times")
        }

        compareSeries(model, engine, path: "root", into: &out)

        // A key the engine holds that the model has nowhere: an orphan node.
        let modelKeys = Set(seen.keys)
        var engineKeys: [String: Int] = [:]
        countKeys(engine, into: &engineKeys)
        for k in engineKeys.keys.sorted() where !modelKeys.contains(k) {
            out.append("engine: orphan node \(short(k)) (not in the model)")
        }
        for (k, n) in engineKeys.sorted(by: { $0.key < $1.key }) where n > 1 {
            out.append("engine: key \(short(k)) laid \(n) times")
        }
        return out
    }

    private static func compareSeries(_ m: [ChainAuditNode], _ e: [ChainAuditNode], path: String,
                                      into out: inout [String]) {
        if m.map(\.key) != e.map(\.key) {
            out.append("\(path): model [\(m.map { short($0.key) }.joined(separator: " "))] "
                     + "≠ engine [\(e.map { short($0.key) }.joined(separator: " "))]")
            return
        }
        for (mn, en) in zip(m, e) {
            switch (mn, en) {
            case (.parallel(let k, let mb), .parallel(_, let eb)):
                if mb.count != eb.count {
                    out.append("\(path)/\(short(k)): model \(mb.count) branches ≠ engine \(eb.count)")
                }
                for i in 0..<min(mb.count, eb.count) {
                    compareSeries(mb[i], eb[i], path: "\(path)/\(short(k))#\(i + 1)", into: &out)
                }
            case (.leaf, .leaf):
                break
            default:
                out.append("\(path): \(short(mn.key)) is a \(kind(mn)) in the model, a \(kind(en)) in the engine")
            }
        }
    }

    private static func countKeys(_ s: [ChainAuditNode], into c: inout [String: Int]) {
        for n in s {
            c[n.key, default: 0] += 1
            if case .parallel(_, let b) = n { for v in b { countKeys(v, into: &c) } }
        }
    }

    private static func kind(_ n: ChainAuditNode) -> String {
        if case .parallel = n { return "parallel block" }
        return "plugin"
    }

    static func short(_ k: String) -> String { String(k.prefix(8)) }

    // MARK: Reading the engine's dump

    /// `debug.engine_chain`'s entries (role / key / branches) as audit nodes. A keyed entry of another role
    /// (a pick, a fold half, a branch gain) is a service plugin and is left out.
    static func engineNodes(_ raw: [[String: Any]]) -> [ChainAuditNode] {
        raw.compactMap { e in
            guard let role = e["role"] as? String else { return nil }
            switch role {
            case "fx":
                return (e["key"] as? String).map { .leaf($0.uppercased()) }
            case "parallel":
                let branches = (e["branches"] as? [[[String: Any]]]) ?? []
                return .parallel(((e["key"] as? String) ?? "?").uppercased(), branches.map { engineNodes($0) })
            default:
                return nil
            }
        }
    }
}
