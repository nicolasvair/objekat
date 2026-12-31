// "What a time selection lands on when the hand carries it" — the precedence, asserted with no
// screen. `SelectionMoveSnap` (`Shared/SelectionMoveSnap.swift`) has no view and no model behind
// it, which is why it can be compiled and run alone, like `CrossfadeGrab` / `CutSelection`.
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/TempoMap.swift ../objekat/Shared/SnapGrid.swift ../objekat/Shared/SnapReach.swift ../objekat/Shared/SelectionMoveSnap.swift test_selection_move_snap.swift \
//         -o /tmp/selmovesnap && /tmp/selmovesnap
//
// Numbers are chosen EXACT in binary (multiples of 1/16 and 1/8) where a tie has to be a tie: a
// decimal like 10.03 - 10.0 and 12.03 - 12.0 differ in the last bit and a "tie" would be luck.
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

func near(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { abs(a - b) <= tol }

typealias S = SelectionMoveSnap

/// 100 px/s: 5 px = 0.05 s of tolerance, a grid of 0.5 s. `targets`: edges.
func resolve(lo: Double = 4, hi: Double = 6, rawDt: Double,
             targets: [Double] = [], marks: [Double] = [], grid: Double = 0.5, snap: Bool = true,
             minDt: Double? = nil) -> S.Result {
    S.resolve(lo: lo, hi: hi, rawDt: rawDt,
              targets: SnapTargets(edges: targets, marks: marks), grid: grid > 0 ? .even(fine: grid, major: grid) : nil, tolerance: SnapReach.pixels / 100, onTargetEpsilon: 0.005,
              snapEnabled: snap, minDt: minDt ?? -lo)
}

@main
enum SelectionMoveSnapTest {
  static func main() {

    // MARK: - 1. The range's own bounds against a real target

    // The START reaches an edge although the range begins in silence — no object edge anywhere.
    do {
        let r = resolve(rawDt: 6.02, targets: [10.03])
        check("start lands on an edge (no object grabbed at all)",
              near(4 + r.dt, 10.03) && r.edge == .start && r.onTarget && near(r.guideTime, 10.03), "\(r)")
    }
    // An edge beats the grid even when the grid line is NEARER (10.01 is 0.01 from 10.0 and 0.02 from it);
    // a mark does not.
    do {
        let r = resolve(rawDt: 6.01, targets: [10.03])
        check("an edge is never beaten by the grid",
              near(4 + r.dt, 10.03) && r.onTarget, "\(r)")
        let m = resolve(rawDt: 6.01, marks: [10.03])
        check("a mark gives way to a grid line as near", near(4 + m.dt, 10.0) && !m.onTarget, "\(m)")
        let n = resolve(rawDt: 6.02, marks: [10.03])
        check("…and wins when it is the nearer", near(4 + n.dt, 10.03) && n.onTarget, "\(n)")
    }
    // The END reaches a target the start does not.
    do {
        let r = resolve(rawDt: 7.99, targets: [14.03])   // end -> 13.99, start -> 11.98
        check("end lands on an edge", near(6 + r.dt, 14.03) && r.edge == .end && r.onTarget, "\(r)")
    }
    // Both within reach: the START wins, even though the END is the nearer (start priority).
    do {
        let r = resolve(rawDt: 6.0, targets: [10.046875, 12.03125])   // start .046875 away, end .03125
        check("both bounds within reach: the start wins although the end is nearer",
              r.edge == .start && near(4 + r.dt, 10.046875) && r.onTarget, "\(r)")
    }
    // Only the end within reach: it is the end that lands.
    do {
        let r = resolve(rawDt: 6.0, targets: [12.03125])
        check("only the end within reach: the end lands", r.edge == .end && near(6 + r.dt, 12.03125), "\(r)")
    }

    // Out of reach: 0.06 s is more than 5 px at 100 px/s. The edge is off the grid on purpose.
    do {
        let r = resolve(rawDt: 6.26, targets: [10.2])    // start -> 10.26, 0.06 from it
        check("out of reach (6 px) nothing pulls: the grid decides",
              !r.onTarget && near(4 + r.dt, 10.5), "\(r)")
    }

    // MARK: - 2. Only the range's bounds are references (no object edge)

    // A mark lies where the start of an object INSIDE the range (4.8) would land (10.91): with
    // the range's own bounds out of reach of every mark, it is the GRID that decides, on them.
    do {
        let r = resolve(rawDt: 6.10, targets: [10.91])      // start -> 10.10, end -> 12.10
        check("a mark out of reach of the range's bounds is ignored: the grid takes the start",
              r.edge == .start && near(4 + r.dt, 10.0) && !r.onTarget && near(r.guideTime, 10.0), "\(r)")
    }
    do {
        // The marker 6.0625 is out of reach of both bounds (5.0, 7.0): the grid decides.
        let r = resolve(rawDt: 1.0, targets: [6.0625])
        check("out of reach of both bounds it falls through to the grid",
              !r.onTarget && near(4 + r.dt, 5.0), "\(r)")
    }

    // MARK: - 3. The grid, on the range's bounds

    do {
        let r = resolve(rawDt: 5.75)                      // start -> 9.75, end -> 11.75: both 0.25 off
        check("with no target, the grid takes the start (a tie)",
              r.edge == .start && near(4 + r.dt, 10.0) && !r.onTarget && near(r.guideTime, 10.0), "\(r)")
    }
    do {
        // A range whose END is the one near a grid line: 4 -> 6.1 (not a multiple of the grid). The
        // grid is read on the START only (start priority): 7.4 -> 7.5, though the end sits on 9.5.
        let r2 = resolve(lo: 4, hi: 6.1, rawDt: 3.4)      // start -> 7.4 (0.1 from 7.5), end -> 9.5 (0.0)
        check("the grid is read on the START, even when the end is nearer to a line",
              r2.edge == .start && near(4 + r2.dt, 7.5), "\(r2)")
    }
    // A grid line that FALLS on a mark counts as landing on it (the guide goes yellow).
    do {
        let r = resolve(rawDt: 5.75, targets: [10.0])
        check("a grid line falling on a mark counts as landing on it", r.onTarget && near(4 + r.dt, 10.0), "\(r)")
    }
    do {
        let r = resolve(rawDt: 5.8, grid: 0)
        check("no grid at all: the range follows the hand", near(r.dt, 5.8) && !r.onTarget, "\(r)")
    }

    // MARK: - 4. The snap off

    do {
        let r = resolve(rawDt: 6.02, targets: [10.03], snap: false)
        check("snap off: the raw travel, a grey guide on the start",
              near(r.dt, 6.02) && !r.onTarget && r.edge == .start && near(r.guideTime, 10.02), "\(r)")
    }

    // MARK: - 5. The floor: the RANGE stops at zero

    do {
        let r = resolve(rawDt: -10)
        check("the range stops at zero", near(r.dt, -4) && r.clamped && near(r.guideTime, 0) && !r.onTarget, "\(r)")
    }
    // The first object inside begins at 4.8 — later than the range's start. It limits nothing: the
    // floor is the RANGE's start, so the travel is -4 (not -4.8, which would be the object's).
    do {
        let r = resolve(rawDt: -4.5)
        check("a later object does not limit the travel: it is cut at the range's start",
              r.clamped && near(r.dt, -4) && near(r.guideTime, 0), "\(r)")
    }
    do {
        let r = resolve(rawDt: -3.0)                      // lands on 1.0: the grid
        check("short of the wall: not clamped", !r.clamped && near(4 + r.dt, 1.0), "\(r)")
    }
    // The wall wins over a target that would pull further than it.
    do {
        let r = resolve(rawDt: -3.97, targets: [0.03], minDt: -3.5)   // an explicit, tighter floor
        check("an explicit floor wins over a target", r.clamped && near(r.dt, -3.5), "\(r)")
    }

    print("\n\(total - fails.count)/\(total) assertions")
    if !fails.isEmpty { print("FAILED: \(fails)"); exit(1) }
  }
}
