import Foundation

// The side of the synoptic an object was left on (Image / Sound).
//
//     swiftc -parse-as-library ../objekat/Shared/SynopticSide.swift test_synoptic_side.swift -o /tmp/tss && /tmp/tss

@main struct TestSynopticSide {
    static func main() {
        var n = 0
        func check(_ ok: Bool, _ what: String) {
            n += 1
            if !ok { print("FAIL — \(what)"); exit(1) }
        }
        let a = UUID(), b = UUID(), gone = UUID()
        check(!SynopticSide.showsImage(pictureOnly: false, chosen: false), "image and sound: opens on Sound")
        check(SynopticSide.showsImage(pictureOnly: false, chosen: true), "the hand's choice holds")
        check(SynopticSide.showsImage(pictureOnly: true, chosen: false), "a picture alone: Image")
        check(SynopticSide.persisted([], existing: [a, b]) == nil, "nothing chosen: no key")
        check(SynopticSide.persisted([gone], existing: [a]) == nil, "an object gone is not written")
        let out = SynopticSide.persisted([a, b, gone], existing: [a, b])
        check(out == [a, b].sorted { $0.uuidString < $1.uuidString }, "existing ones, in a stable order")
        check(SynopticSide.resolved(saved: out?.map(\.uuidString)) == [a, b], "round trip")
        check(SynopticSide.resolved(saved: nil).isEmpty, "an older project")
        check(SynopticSide.resolved(saved: ["rubbish", a.uuidString]) == [a], "a bad entry costs only itself")
        print("OK — \(n) checks")
    }
}
