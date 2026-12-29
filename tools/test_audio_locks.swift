// The audio settings locked to a project (`Shared/AudioLocks.swift`): what is locked, what is waited for, what is given back.
//
//     swiftc -parse-as-library ../objekat/Shared/AudioLocks.swift test_audio_locks.swift -o /tmp/al && /tmp/al
//
// The cards are a small machine: each keeps the rate it was last given, like a real one. Exit: 0 if all passes.

import Foundation

var fails = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    if ok { print("ok    " + label) } else { fails += 1; print("FAIL  \(label)  \(detail)") }
}

/// Cards that answer the steps the way the engine does.
struct Desk {
    var plugged = ["Speakers", "Apollo", "Old"]
    var rate = ["Speakers": 48000.0, "Apollo": 48000.0, "Old": 44100.0]
    let rates = ["Speakers": [44100.0, 48000.0], "Apollo": [44100.0, 48000.0, 96000.0], "Old": [44100.0]]
    let buffers = ["Speakers": [64, 256, 512], "Apollo": [64, 256, 512, 1024], "Old": [256, 512]]
    var mics = ["mic"]
    var open: String? = "Speakers"
    var buffer = 512
    var input: String? = nil
    var other = AudioLocks.Other()
    var steps: [AudioLockStep] = []

    var cards: AudioCards {
        var c = AudioCards()
        c.outputs = plugged
        c.inputs = mics.map { .init(uid: $0, name: $0.uppercased()) }
        if let o = open { c.inputs.append(.init(uid: "uid-" + o, name: o, sameAsOutput: true)) }
        c.systemOutput = "Speakers"
        c.output = open
        c.input = input
        c.other = other
        if let o = open { c.rate = rate[o]!; c.buffer = buffer; c.rates = rates[o]!; c.buffers = buffers[o]! }
        return c
    }

    mutating func settle(_ locks: AudioLocks, _ machine: inout AudioMachine) {
        steps = []
        while let s = AudioLockRules.next(locks, machine, cards) {
            steps.append(s)
            if steps.count > 8 { return }
            switch s {
            case .close: open = nil
            case .output(let n): open = n; if !buffers[n]!.contains(buffer) { buffer = 512 }
            case .rate(let r):
                if locks.sampleRate != nil { if machine.rates[open!] == nil { machine.rates[open!] = rate[open!] } }
                else { machine.rates[open!] = nil }
                rate[open!] = r
            case .buffer(let b): buffer = b
            case .input(let i): input = i
            case .other(let o): other = o
            }
        }
    }
}

@main struct Main {
    static func main() {
        typealias L = AudioLocks
        var d = Desk(); var m = AudioMachine(); var was = L()
        func show(_ l: L) { m.learn(from: d.cards, under: was); was = l; d.settle(l, &m) }

        show(L()); check("no lock: nothing is touched", d.steps.isEmpty)

        var a = L(output: "Apollo", sampleRate: 44100, bufferSize: 64)
        show(a)
        check("the locks are taken, card first", d.steps == [.output("Apollo"), .rate(44100), .buffer(64)], "\(d.steps)")
        show(L())
        check("the next project has none: the machine's settings are given back", d.open == "Speakers" && d.buffer == 512, "\(d.steps)")
        check("the machine's card was never touched", d.rate["Speakers"] == 48000)

        // Rate only, on the machine's own card.
        show(L(sampleRate: 44100)); check("rate locked on the machine's card", d.rate["Speakers"] == 44100 && d.steps.count == 1)
        show(L()); check("and given back", d.rate["Speakers"] == 48000 && m.rates["Speakers"] == nil)
        show(L(sampleRate: 48000)); check("the rate it already has: nothing to do, nothing to give back", d.steps.isEmpty && m.rates["Speakers"] == nil)
        show(L(sampleRate: 44100)); show(L(sampleRate: 48000)); show(L())
        check("two locked projects in a row: the machine's rate is not forgotten", d.rate["Speakers"] == 48000)
        show(L(sampleRate: 96000))
        check("a rate the card does not offer: kept as it is, and said", d.steps.isEmpty && AudioLockRules.unmet(was, d.cards) == [.rate])
        show(L())

        // Absent.
        d.plugged.removeAll { $0 == "Apollo" }
        show(a)
        check("the locked card is not there: closed, no other taken", d.open == nil && d.steps == [.close])
        check("and named", AudioLockRules.awaitedOutput(a, d.cards) == "Apollo")
        d.settle(a, &m); check("waiting asks for nothing more", d.steps.isEmpty)
        d.plugged.append("Apollo"); d.settle(a, &m)
        check("it comes back: taken again with the rest", d.open == "Apollo" && d.rate["Apollo"] == 44100 && d.buffer == 64)
        d.plugged.removeAll { $0 == "Apollo" }; d.settle(a, &m)
        a.open(.output); show(a)
        check("lock removed while absent: the machine's card, the other locks kept", d.open == "Speakers" && d.rate["Speakers"] == 44100 && d.buffer == 64, "\(d.steps)")
        show(L()); check("all given back", d.open == "Speakers" && d.rate["Speakers"] == 48000 && d.buffer == 512)

        // The input.
        d.input = "mic"; show(L())
        var i = L(); check("lock the input", i.close(.input, on: d.cards) && i.input == .init(uid: "mic", name: "MIC"))
        show(L(input: .init(uid: nil, name: nil))); check("locked on the output's own inputs", d.input == nil)
        show(L()); check("the machine's input given back", d.input == "mic")
        show(i); d.mics = []; d.input = nil
        d.settle(i, &m); check("locked input gone: nothing else chosen", d.input == nil && d.steps.isEmpty && AudioLockRules.awaitedInput(i, d.cards)?.name == "MIC")
        d.mics = ["mic"]; d.settle(i, &m); check("it comes back: chosen again", d.input == "mic")
        show(L(input: .init(uid: "uid-Speakers", name: "Speakers"))); check("the output card itself = the same card", d.input == nil && d.steps.count == 1)
        show(L())

        // The machine's own card gone, nothing locked: the application's usual behaviour is left alone.
        d.plugged.removeAll { $0 == "Speakers" }; d.open = "Old"; d.input = nil
        m = AudioMachine(output: "Speakers"); was = L(output: "x")     // not learnt
        d.settle(L(), &m); check("the machine's card is gone: the open one goes on", d.open == "Old" && d.steps.isEmpty)

        var none = L(); var closed = d.cards; closed.output = nil
        check("no card open: nothing can be locked", !none.close(.output, on: closed) && !none.close(.rate, on: closed) && none.isEmpty)

        // What was chosen since, or the card that took over, is learnt at once: the locked input coming back brings back nothing else.
        d = Desk(); d.input = "mic"; m = AudioMachine(); was = L(); show(L())
        var li = L(); _ = li.close(.input, on: d.cards); show(li)
        d.open = "Apollo"; m.learn(from: d.cards, under: was)
        d.mics = []; d.input = nil; d.settle(li, &m); d.mics = ["mic"]; d.settle(li, &m)
        check("only the input locked, it leaves and comes back: the output chosen since stays", d.open == "Apollo" && d.input == "mic", "\(d.steps)")

        // The machine's input which IS the output card for now: "the same card", still its choice elsewhere.
        d = Desk(); m = AudioMachine(); was = L(); d.input = "uid-Old"
        d.mics.append("uid-Old"); m.learn(from: d.cards, under: was)
        d.mics.removeLast(); d.open = "Old"; d.input = nil; m.learn(from: d.cards, under: L(output: "Old"))
        check("the machine's input is not forgotten under a project locked on that card", m.input == "uid-Old")
        d.open = "Speakers"; m.learn(from: d.cards, under: L(output: "Speakers"))
        check("but one that is no longer there is", m.input == nil)

        // The « Other » category: the option and the latency of the inputs, together, whatever the card.
        d = Desk(); m = AudioMachine(); was = L(); d.other = .init(complexLatency: true, inputLatency: 128); show(L())
        show(L(other: .init())); check("locked off: the project's", d.other == .init() && d.steps == [.other(.init())])
        show(L()); check("and the machine's given back, both", d.other == .init(complexLatency: true, inputLatency: 128))
        d.plugged = ["Speakers"]; show(L(output: "Apollo", other: .init(complexLatency: true, inputLatency: 512)))
        check("taken even while the card is waited for", d.open == nil && d.other.inputLatency == 512)
        var o = L(); check("no card open: it can be locked all the same", o.close(.other, on: d.cards) && o.other == d.other && o.holds(.other))
        o.open(.other); check("and unlocked", o.isEmpty)

        // The file.
        let full = L(output: "Apollo", input: .init(uid: nil, name: nil), sampleRate: 44100, bufferSize: 128, other: .init(complexLatency: true, inputLatency: 256))
        let back = try! JSONDecoder().decode(L.self, from: JSONEncoder().encode(full))
        check("written and read back, « same card » included", back == full && back.holds(.input))

        // At random: whatever the walk, the project in front has its settings, and the machine gets its own back.
        var rng = SystemRandomNumberGenerator()
        for round in 0..<400 {
            var d = Desk(); var m = AudioMachine(); var was = L()
            func pick<T>(_ x: [T]) -> T { x.randomElement(using: &rng)! }
            let start = d
            for _ in 0..<12 {
                if Int.random(in: 0..<4, using: &rng) == 0 {
                    d.plugged = ["Speakers"] + ["Apollo", "Old"].filter { _ in Bool.random(using: &rng) }
                    if let o = d.open, !d.plugged.contains(o) { d.open = nil }
                } else {
                    m.learn(from: d.cards, under: was)
                    was = L(output: pick([nil, "Apollo", "Old"]), input: pick([nil, .init(uid: nil), .init(uid: "mic", name: "MIC")]),
                            sampleRate: pick([nil, 44100, 48000, 96000]), bufferSize: pick([nil, 64, 256, 1024]),
                            other: pick([nil, .init(), .init(complexLatency: true, inputLatency: 64)]))
                }
                d.settle(was, &m)
                let c = d.cards
                let good = d.steps.count <= 6 && (AudioLockRules.awaitedOutput(was, c) != nil ? d.open == nil
                    : (was.output ?? "Speakers") == d.open
                    && d.other == (was.other ?? start.other)
                    && (was.sampleRate == nil || c.rate == was.sampleRate || !c.rates.contains(was.sampleRate!))
                    && (was.bufferSize == nil || c.buffer == was.bufferSize || !c.buffers.contains(was.bufferSize!)))
                if !good { check("round \(round)", false, "\(was) → \(d.open ?? "-") \(d.steps)"); break }
            }
            d.plugged = start.plugged
            for o: String? in ["Apollo", "Old", nil] { m.learn(from: d.cards, under: was); was = L(output: o); d.settle(was, &m) }
            if d.open != "Speakers" || d.rate != start.rate || d.buffer != 512 || d.input != nil || d.other != start.other {
                check("round \(round): the machine is as it was", false, "\(d.open ?? "-") \(d.rate) \(d.buffer) \(d.input ?? "-")"); break
            }
        }
        check("400 random walks", fails == 0)
        let read = { (t: String) in try? JSONDecoder().decode(AudioLocks.Other.self, from: Data(t.utf8)) }
        check("a file of before the isolation is read", read(#"{"complexLatency":true,"inputLatency":64}"#) == .init(complexLatency: true, inputLatency: 64))
        check("an unknown mode is off", read(#"{"complexLatency":false,"inputLatency":0,"isolation":"later"}"#) == .init())
        let iso = AudioLocks.Other(isolation: .chosen, isolated: ["a"])
        check("the isolation comes back", (try? JSONEncoder().encode(iso)).flatMap { try? JSONDecoder().decode(AudioLocks.Other.self, from: $0) } == iso)
        check("off, it is not written", (try? JSONEncoder().encode(AudioLocks.Other())).map { !String(decoding: $0, as: UTF8.self).contains("isolat") } == true)
        print(fails == 0 ? "\nALL PASS" : "\n\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
