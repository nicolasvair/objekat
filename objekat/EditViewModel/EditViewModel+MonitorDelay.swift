import Foundation

/// The delay an input is heard with (I-AUD-13): the engine's own figures, put in words for the hover of a speaker.
struct MonitorDelay: Equatable {
    struct Worst: Equatable { var name: String; var samples: Int; var ms: Double }
    var samples: Int, ms: Double
    /// Its parts: the card both ways, what the latency of the inputs adds, the plugins crossed.
    var card: Int, chosen: Int, plugins: Int
    var worst: Worst?

    init?(_ d: [String: Any]?) {
        guard let d, let samples = d["samples"] as? Int, let ms = d["ms"] as? Double else { return nil }
        self.samples = samples; self.ms = ms
        card = d["card"] as? Int ?? 0; chosen = d["chosen"] as? Int ?? 0; plugins = d["plugins"] as? Int ?? 0
        if let name = d["worstName"] as? String, let n = d["worst"] as? Int, let ms = d["worstMs"] as? Double { worst = Worst(name: name, samples: n, ms: ms) }
    }

    /// « Retard d'écoute : 6,2 ms. Le plus lent : Limiter, 3,0 ms. »
    var text: String {
        guard let worst else { return L("monitor.delay", ms) }
        return L("monitor.delay.worst", ms, worst.name, worst.ms)
    }
}

extension EditViewModel {
    func monitorDelay(of ref: InputRef) -> MonitorDelay? {
        guard let engine, engine.audioInputsOpen() else { return nil }
        return MonitorDelay(engine.monitorDelayFirst(ref.first, count: ref.count))
    }

    func monitorDelay(ofMidiInput deviceID: String) -> MonitorDelay? { MonitorDelay(engine?.monitorDelay(ofMidiInput: deviceID)) }

    func monitorDelay(ofGroup id: UUID) -> MonitorDelay? {
        guard let engine, let source = find(id: id)?.recordSource else { return nil }
        let midi: Bool
        if case .midi = source { midi = true } else { midi = false; guard engine.audioInputsOpen() else { return nil } }
        return MonitorDelay(engine.monitorDelay(ofGroup: id.uuidString, midi: midi))
    }
}
