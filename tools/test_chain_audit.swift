// The model's chain against the engine's (`Shared/ChainAudit.swift`), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/ChainAudit.swift test_chain_audit.swift -o /tmp/chainaudit && /tmp/chainaudit
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) } else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

@main
enum ChainAuditTest {
  static func main() {
    let a = ChainAuditNode.leaf("AAAAAAAA-1"), b = ChainAuditNode.leaf("BBBBBBBB-1"), c = ChainAuditNode.leaf("CCCCCCCC-1")
    let block = ChainAuditNode.parallel("PPPPPPPP-1", [[a], []])

    check("identical trees: nothing", ChainAudit.compare(model: [block, b], engine: [block, b]).isEmpty)

    let orphan = ChainAudit.compare(model: [.parallel("PPPPPPPP-1", [[a], []]), b],
                                    engine: [.parallel("PPPPPPPP-1", [[a], [c]]), b])
    check("a plugin left in a branch: orphan named", orphan.contains { $0.contains("orphan node CCCCCCCC") }, "\(orphan)")
    check("…and the branch's series differs", orphan.contains { $0.contains("PPPPPPPP#2") }, "\(orphan)")

    let extra = ChainAudit.compare(model: [.parallel("PPPPPPPP-1", [[a], []])],
                                   engine: [.parallel("PPPPPPPP-1", [[a], [], []])])
    check("a branch too many", extra.contains { $0.contains("2 branches ≠ engine 3") }, "\(extra)")

    let moved = ChainAudit.compare(model: [.parallel("PPPPPPPP-1", [[a], []]), b],
                                   engine: [a, .parallel("PPPPPPPP-1", [[], []]), b])
    check("a plugin compiled in another series", moved.contains { $0.hasPrefix("root:") }, "\(moved)")

    let dup = ChainAudit.compare(model: [.parallel("PPPPPPPP-1", [[a], [a]])],
                                 engine: [.parallel("PPPPPPPP-1", [[a], []])])
    check("a key twice in the model", dup.contains { $0.contains("AAAAAAAA appears 2 times") }, "\(dup)")

    let kind = ChainAudit.compare(model: [a], engine: [.parallel("AAAAAAAA-1", [])])
    check("a leaf that the engine laid as a block", kind.contains { $0.contains("is a plugin in the model") }, "\(kind)")

    let raw: [[String: Any]] = [
        ["role": "pick", "key": "x"], ["role": "fold_in"], ["role": "fx", "key": "aaaaaaaa-1"],
        ["role": "parallel", "key": "pppppppp-1", "branches": [[["role": "fx", "key": "bbbbbbbb-1"], ["role": "gain", "key": "pppppppp-1#wet0"]],
                                                               [["role": "gain", "key": "pppppppp-1#wet1"]]]],
        ["role": "fader"], ["role": "windowFade"]]
    let parsed = ChainAudit.engineNodes(raw)
    check("engine dump: service plugins dropped, keys upper-cased",
          parsed == [.leaf("AAAAAAAA-1"), .parallel("PPPPPPPP-1", [[.leaf("BBBBBBBB-1")], []])], "\(parsed)")

    print("\n\(total - fails.count)/\(total) passed")
    exit(fails.isEmpty ? 0 : 1)
  }
}
