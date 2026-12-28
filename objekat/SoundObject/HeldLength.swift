import Foundation

/// The length a slowed-down clip gave up against the object that follows it (M-GRP-28), in SOURCE seconds, so that
/// going back to the former speed gives it back.
///
/// Nobody has to clear it: it also says what the clip was left with, and counts only as long as the clip still is
/// exactly that. A crop, a cut, a slip make it mean nothing.
struct HeldLength: Codable, Equatable {
    /// What the clip played before it was cut short, and its fades.
    var span: Double
    var fadeIn: Double
    var fadeOut: Double

    /// What it was left with, on the timeline.
    var duration: Double
    var speed: Double
    var sourceOffset: Double
    var laidFadeIn: Double
    var laidFadeOut: Double

    func stillHolds(duration d: Double, speed s: Double, sourceOffset o: Double) -> Bool {
        abs(d - duration) < 1e-6 && abs(s - speed) < 1e-9 && abs(o - sourceOffset) < 1e-6
    }

    /// The fades it had, each as long as nobody touched it since.
    func fades(current fadeIn: Double, _ fadeOut: Double, speed: Double) -> (Double, Double) {
        (abs(fadeIn - laidFadeIn) < 1e-6 ? self.fadeIn : fadeIn * speed,
         abs(fadeOut - laidFadeOut) < 1e-6 ? self.fadeOut : fadeOut * speed)
    }
}
