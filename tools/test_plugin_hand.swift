// What counts as a hand's gesture in a plugin's window (Shared/PluginHand.swift, M-EDI-30).
//
//   swiftc -o /tmp/test_plugin_hand tools/test_plugin_hand.swift objekat/Shared/PluginHand.swift && /tmp/test_plugin_hand

import Foundation

@main struct TestPluginHand {
    static var failures = 0
    static func check(_ label: String, _ ok: Bool) {
        print((ok ? "ok    " : "FAIL  ") + label)
        if !ok { failures += 1 }
    }

    /// Asks `check` as the app does, from `now` on; the time of the verdict and the verdict.
    static func settle(_ h: PluginHand, from now: Double, heldUntil: Double = 0) -> (Double, PluginHand.Verdict) {
        var t = now
        for _ in 0..<1000 {
            let v = h.check(at: t, held: t < heldUntil)
            if case .wait(let d) = v { t += d } else { return (t, v) }
        }
        return (t, .wait(0))
    }

    static func main() {
        var h = PluginHand()
        check("nothing said: quiet", h.check(at: 10, held: false) == .quiet)

        // A knob, framed.
        _ = h.begins(3, at: 10)
        for i in 0..<50 { h.moves(at: 10 + Double(i) * 0.02) }
        check("a gesture under way waits", h.check(at: 11, held: true) != .step)
        h.ends(at: 11)
        var (t, v) = settle(h, from: 11)
        check("a knob: one step, once let go", v == .step && t >= 11.3 && t < 11.4)
        h.settled()
        check("and no other", h.check(at: 20, held: false) == .quiet)

        // Grabbed and let go: nothing.
        h = PluginHand(); _ = h.begins(1, at: 1); h.ends(at: 1.5)
        check("grabbed without moving: no step", settle(h, from: 1.5).1 == .quiet)

        // A second knob before the first one's step.
        h = PluginHand(); _ = h.begins(1, at: 1); h.moves(at: 1.1); h.ends(at: 1.2)
        check("another knob at once: the first one's step is due", h.begins(2, at: 1.3))
        h.settled(); h.moves(at: 1.4); h.ends(at: 1.5)
        check("the second one makes its own", settle(h, from: 1.5).1 == .step)

        // The notches of a wheel: one gesture.
        h = PluginHand(); var due = 0
        for i in 0..<10 {
            let at = 1 + Double(i) * 0.1
            if h.begins(1, at: at) { due += 1 }
            h.moves(at: at + 0.001); h.ends(at: at + 0.002)
        }
        check("ten notches of a wheel on one knob: one step", due == 0 && settle(h, from: 2).1 == .step)

        // A preset laying its values, framed one by one.
        h = PluginHand(); due = 0
        for i in 0..<200 {
            let at = 1 + Double(i) * 0.0005
            if h.begins(i, at: at) { due += 1 }
            h.moves(at: at); h.ends(at: at)
        }
        check("a preset of 200 framed values: one step", due == 0 && settle(h, from: 1.1).1 == .step)

        // Two fingers, an XY pad.
        h = PluginHand(); _ = h.begins(1, at: 1); check("two at once: not due", !h.begins(2, at: 1.2))
        h.moves(at: 1.3); h.ends(at: 1.4); h.moves(at: 1.5)
        check("one of two let go: waits", settle(h, from: 1.5).0 > 3)
        h.ends(at: 1.6); check("both: one step", settle(h, from: 1.6).1 == .step)

        // Nothing framed.
        h = PluginHand(); h.moves(at: 5)
        check("a value moved, nobody there: the reference, no step", settle(h, from: 5).1 == .refresh)
        h = PluginHand(); h.seen(at: 5); h.moves(at: 5.1); h.moves(at: 5.2)
        (t, v) = settle(h, from: 5.2, heldUntil: 8)
        check("after a click: a step, once the button is up", v == .step && t >= 8)
        h = PluginHand(); h.seen(at: 5); h.moves(at: 15)
        check("a menu left open ten seconds: a step", settle(h, from: 15).1 == .step)
        h = PluginHand(); h.seen(at: 5); h.moves(at: 40)
        check("a click long ago is nobody", settle(h, from: 40).1 == .refresh)
        h.settled(); h.seen(at: 50); h.moves(at: 50.1); h.settled(); h.moves(at: 51)
        check("one click, one step", settle(h, from: 51).1 == .refresh)

        // A plugin that moves by itself, all the time.
        h = PluginHand(); var steps = 0, now = 0.0
        func alone(for seconds: Double) {
            let end = now + seconds
            while now < end {
                h.moves(at: now)
                if h.check(at: now, held: false) == .step { steps += 1; h.settled() }
                now += 0.03
            }
        }
        alone(for: 5); h.seen(at: now); alone(for: 5)
        check("a plugin that moves by itself, clicked: no step", steps == 0)
        _ = h.begins(4, at: now); alone(for: 1); h.ends(at: now); alone(for: 5)
        check("...one of its knobs turned: one step, though it never rests", steps == 1)

        h = PluginHand(); h.moves(at: 5); h.settled(); h.seen(at: 5.4); h.moves(at: 5.5)
        check("a state laid by an undo, then a click at once: a step", settle(h, from: 5.5).1 == .step)

        // An end that never comes.
        h = PluginHand(); _ = h.begins(1, at: 1); h.moves(at: 1.1)
        (t, v) = settle(h, from: 1.1)
        check("an end that never comes: the step all the same", v == .step && t < 4)

        // Random: every gesture apart from the next makes exactly one step.
        var g = SystemRandomNumberGenerator()
        var wrong = 0
        for _ in 0..<500 {
            h = PluginHand(); now = 0; steps = 0; var wanted = 0
            for _ in 0..<20 {
                now += Double.random(in: 0.5...2, using: &g)
                let framed = Bool.random(using: &g), moved = Bool.random(using: &g), k = Int.random(in: 0..<5, using: &g)
                if framed { if h.begins(k, at: now) { steps += 1; h.settled() } } else { h.seen(at: now) }
                for _ in 0..<Int.random(in: 1...20, using: &g) { now += 0.02; if moved { h.moves(at: now) } }
                if framed { h.ends(at: now) }
                if moved { wanted += 1 }
                let r = settle(h, from: now); now = r.0
                if r.1 == .step { steps += 1; h.settled() }
            }
            if steps != wanted { wrong += 1 }
        }
        check("500 random runs of 20 gestures: one step each", wrong == 0)

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
