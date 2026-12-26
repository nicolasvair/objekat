// The meters' scale: where the colours change (I-MIX-11, the same thresholds as a stem's dot).
//
//     swiftc -parse-as-library ../objekat/Shared/VUScale.swift test_vu_scale.swift -o /tmp/vus && /tmp/vus
//
// Exit: 0 if every assertion passes, 1 otherwise.
import Foundation
import SwiftUI

@main
enum VUScaleTest {
    static func main() {
        var fails = 0
        func check(_ label: String, _ ok: Bool) { print((ok ? "ok    " : "FAIL  ") + label); if !ok { fails += 1 } }
        let z = VUScale.zones.map { (from: VUScale.dB($0.from).rounded(), color: $0.color) }
        check("green, then yellow from -12, orange from -6, red from 0", z.map(\.from) == [-60, -12, -6, 0]
              && z.map(\.color) == [.green, .yellow, .orange, .red])
        check("no hole between two zones", zip(VUScale.zones, VUScale.zones.dropFirst()).allSatisfy { $0.to == $1.from } && VUScale.zones.last?.to == 1)
        check("a level and back", abs(VUScale.dB(VUScale.fraction(-23.5)) + 23.5) < 1e-9)
        print(fails == 0 ? "all passed" : "\(fails) FAILED")
        if fails > 0 { exit(1) }
    }
}
