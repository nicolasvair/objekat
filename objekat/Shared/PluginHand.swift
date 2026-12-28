import Foundation

// MARK: - A setting made in a plugin's window (M-EDI-30)
//
// A knob turned in a plugin's own window never crosses the model: the plugin says so, when it says so. This unit turns what
// it says into STEPS — one per gesture — and keeps quiet about what no hand did. Pure: no engine, no clock of its own.
//
// Two ways a hand is known:
//   • the plugin frames its gestures (begin / end): that is a hand, whatever the window;
//   • it only says "a value moved" or "my state changed" (a preset chosen in its own menu, a plugin that frames nothing):
//     that is a hand only if one was seen in its window a moment before. A plugin that moves by itself (an analyser, an LFO
//     writing its own parameters) was already moving BEFORE the click, and earns nothing by it.
//
// The step is made when the hand lets go, not at every value: `check` is asked again until it answers.

struct PluginHand: Equatable {
    /// How long the hand must have let go: the last values are on their way, and the notches of a wheel are one gesture.
    static let rest = 0.3
    /// How long a click in the window waits for the change it asks for (a menu of the plugin's stays open a while).
    static let creditLife = 20.0
    /// A second parameter grabbed this soon after the first is not a hand's doing (a preset laying its values one by one).
    static let together = 0.05

    private(set) var openGestures = 0
    /// Something changed since the last step.
    private(set) var changed = false
    /// ...and a hand did it.
    private(set) var byHand = false
    private(set) var credit: Double? = nil
    private(set) var lastEvent = -Double.infinity
    /// The last change nobody was seen making.
    private(set) var lastAlone = -Double.infinity
    /// Since when it has been moving by itself, without a pause.
    private(set) var aloneSince = -Double.infinity
    private(set) var parameter: Int? = nil

    enum Verdict: Equatable {
        /// Nothing under way.
        case quiet
        /// The hand has let go: read the state, and make a step if it differs.
        case step
        /// Something moved by itself: the reference has to be read again, no step.
        case refresh
        /// Ask again in so many seconds.
        case wait(Double)
    }

    /// A click, a wheel's notch or a key in the plugin's window.
    mutating func seen(at now: Double) {
        if now - lastAlone < 1, lastAlone - aloneSince > 1 { return }
        credit = now
    }

    /// True: a gesture was over and nobody had said so yet — the step is due BEFORE this one moves anything.
    mutating func begins(_ index: Int, at now: Double) -> Bool {
        let due = openGestures == 0 && changed && byHand && index != parameter && now - lastEvent > Self.together
        openGestures += 1
        parameter = index
        if !due { lastEvent = now }
        return due
    }

    mutating func ends(at now: Double) {
        openGestures = max(0, openGestures - 1)
        lastEvent = now
    }

    mutating func moves(at now: Double) {
        if openGestures > 0 {
            byHand = true
        } else if let credit, now - credit < Self.creditLife {
            byHand = true
        } else if byHand, now - lastEvent < Self.rest {
            // The tail of a gesture that has just ended.
            changed = true
            return
        } else {
            if now - lastAlone > 1 { aloneSince = now }
            lastAlone = now
            if byHand { return }          // a step is due: what moves by itself does not hold it back
        }
        changed = true
        lastEvent = now
    }

    /// `held`: a button of the mouse is down.
    func check(at now: Double, held: Bool) -> Verdict {
        guard changed else { return .quiet }
        // An end that never came (a window closed under the hand) does not hold the step for ever.
        if held || (openGestures > 0 && now - lastEvent < 2) { return .wait(0.1) }
        let rested = now - lastEvent
        if rested < Self.rest { return .wait(Self.rest - rested + 0.005) }
        return byHand ? .step : .refresh
    }

    /// The step is made, or the model has taken over (its own gesture, an undo): what is known starts again from here.
    mutating func settled() {
        changed = false
        byHand = false
        credit = nil
        if openGestures == 0 { parameter = nil }
    }
}
