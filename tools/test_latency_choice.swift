// The latencies one can choose, and the outputs of a bus (`Shared/LatencyChoice.swift`): what is offered, what is really played.
//
//     swiftc -parse-as-library ../objekat/Shared/LatencyChoice.swift test_latency_choice.swift -o /tmp/lc && /tmp/lc
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    if ok { print("ok    " + label) } else { fails += 1; print("FAIL  \(label)  \(detail)") }
}

@main struct Main {
    static func main() {
        typealias C = LatencyChoice
        check("the sizes above the card's, up to 2048", C.sizes(card: 256) == [512, 1024, 2048] && C.sizes(card: 32).first == 64)
        check("a card at 2048 or more: min only", C.sizes(card: 2048).isEmpty && C.sizes(card: 4096).isEmpty)
        check("an odd card: its own doubles", C.sizes(card: 480) == [960, 1920])
        check("no card: nothing", C.sizes(card: 0).isEmpty && C.played(512, card: 0) == 512)
        check("min is the card's, whatever it is", [32, 64, 480, 2048].allSatisfy { C.played(C.min, card: $0) == $0 && C.ticked(C.min, card: $0) == C.min })
        for card in [32, 64, 128, 256, 480, 512, 1024, 2048, 4096] {
            for chosen in [0, 64, 128, 256, 512, 1024, 2048] {
                let p = C.played(chosen, card: card), t = C.ticked(chosen, card: card)
                check("card \(card), chosen \(chosen): never under the card, and a row that exists", p >= card && (p == card || C.sizes(card: card).contains(p))
                      && (t == C.min ? p == card : t == p), "\(p) \(t)")
                if [64, 128, 256, 512, 1024, 2048].contains(chosen), chosen >= card, card.nonzeroBitCount == 1 { check("  … and the size itself", p == chosen, "\(p)") }
            }
        }
        check("what a script may ask", C.isValid(0) && C.isValid(2048) && !C.isValid(4096) && !C.isValid(100) && !C.isValid(-1) && !C.isValid(8))

        typealias O = StemOutput
        check("a pair reads as the card writes it", O.name(ofPair: 0) == "1-2" && O.name(ofPair: 3) == "7-8")
        for o in [O.main, .none, .pair(0), .pair(5), .pair(31)] { check("there and back: \(o.apiName)", O(apiName: o.apiName) == o) }
        for bad in ["", "2-3", "1-3", "0-1", "65-66", "-1-0", "a-b", "Main", "1", "1-2-3"] { check("refused: '\(bad)'", O(apiName: bad) == nil) }
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
