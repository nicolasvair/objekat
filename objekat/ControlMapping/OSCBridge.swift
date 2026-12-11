import Foundation

// MARK: - OSC, the app's side (external control, step 4)
//
// The project says whether it listens to OSC and on which ports (`OSCSettings`, saved with it). The bridge keeps the OSC
// HELPER process (@see OSCHelper — this very binary, relaunched with `--osc-helper`) running while it does: the helper owns
// the socket and the parsing; the bridge reads its JSON lines and publishes each message on the control bus as an
// `.osc(address)` event, which the router, the learning and the controller scripts serve like a MIDI one.
// A helper that dies is relaunched (half a second later); one that cannot bind its port is NOT (the port is taken: said in
// `osc.status`, tried again when the settings change). What goes back (LED feedback, `osc.send`) is written to the helper's
// stdin and leaves from the listening socket — to the last sender, on the reply port, unless a host / port is named.
// Main thread only.

struct OSCSettings: Codable, Equatable {
    var enabled = false
    var listenPort = 8000
    var replyPort = 9000
}

@MainActor
final class OSCBridge {

    static let shared = OSCBridge()
    private init() {}

    private(set) var settings = OSCSettings()
    private var process: Process?
    private var input: FileHandle?
    private var stopping = false
    private var generation = 0

    // What `osc.status` reports.
    private(set) var ready = false
    private(set) var launches = 0
    private(set) var restarts = 0
    private(set) var received = 0
    private(set) var sent = 0
    private(set) var lastError: String?
    /// The host the last message came from: where feedback goes.
    private(set) var lastSender: String?
    /// The last value of each address heard (for the window and the tests), at most 256 addresses.
    private(set) var recent: [String: Float] = [:]
    var pid: Int32? { process?.isRunning == true ? process?.processIdentifier : nil }
    var running: Bool { process?.isRunning == true }

    /// The project's settings changed (a load, a tab, the window, the API).
    func apply(_ s: OSCSettings) {
        let portChanged = s.listenPort != settings.listenPort
        settings = s
        if !s.enabled { stop(); return }
        if portChanged || !running { stop(); lastError = nil; start() }
    }

    private func stop() {
        guard let p = process else { return }
        stopping = true
        try? input?.close()                       // the helper ends with its stdin
        if p.isRunning { p.terminate() }
        process = nil; input = nil; ready = false
        stopping = false
    }

    private func start() {
        guard settings.enabled, process == nil, let exe = Bundle.main.executableURL else { return }
        generation += 1
        let gen = generation
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--osc-helper", String(settings.listenPort)]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        let lines = LineSplitter()
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            let got = lines.feed(chunk)
            guard !got.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { OSCBridge.shared.handle(got, generation: gen) } }
        }
        p.terminationHandler = { _ in
            outPipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { OSCBridge.shared.ended(generation: gen) } }
        }
        do { try p.run() } catch { lastError = "launch: \(error.localizedDescription)"; return }
        process = p
        input = inPipe.fileHandleForWriting
        launches += 1
    }

    private func ended(generation gen: Int) {
        guard gen == generation else { return }       // an old helper, already replaced
        process = nil; input = nil; ready = false
        guard settings.enabled, lastError?.hasPrefix("bind") != true else { return }
        restarts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                let b = OSCBridge.shared
                if gen == b.generation, b.process == nil { b.start() }
            }
        }
    }

    private func handle(_ lines: [Data], generation gen: Int) {
        guard gen == generation else { return }
        for line in lines {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if o["ready"] != nil { ready = true; continue }
            if let e = o["error"] as? String { lastError = "\(e) (errno \(o["errno"] as? Int ?? 0))"; continue }
            guard let address = o["address"] as? String else { continue }
            let args = (o["args"] as? [Any] ?? []).compactMap(Self.argument)
            received += 1
            lastSender = o["from"] as? String
            let value = OSCCodec.controlValue(args)
            if recent.count < 256 || recent[address] != nil { recent[address] = value }
            CommandContext.shared.viewModel?.ingestOSC(address: address, value: value)
        }
    }

    private static func argument(_ a: Any) -> OSCArgument? {
        if let n = a as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return CFNumberIsFloatType(n) ? .float(n.floatValue) : .int(Int32(clamping: n.intValue))
        }
        if let s = a as? String { return .string(s) }
        return nil
    }

    /// Sends one message (numbers go as floats, `["i": n]` as an int32). Host / port default to the last sender / the reply
    /// port. False when there is nowhere to send it (no helper, no sender yet).
    @discardableResult
    func send(address: String, args: [Any], host: String? = nil, port: Int? = nil) -> Bool {
        guard let input, ready, let host = host ?? lastSender else { return false }
        let o: [String: Any] = ["host": host, "port": port ?? settings.replyPort, "address": address, "args": args]
        guard var data = try? JSONSerialization.data(withJSONObject: o) else { return false }
        data.append(0x0A)
        do { try input.write(contentsOf: data) } catch { return false }
        sent += 1
        return true
    }

    /// TEST: kills the helper as a crash would.
    func killHelperForTest() {
        if let p = process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }
}

/// Splits a byte stream into lines (the pipe's queue).
private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    func feed(_ chunk: Data) -> [Data] {
        buffer.append(chunk)
        var out: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            out.append(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        return out
    }
}

extension EditViewModel {

    /// One OSC message, as a control event: published on the bus like a MIDI one.
    func ingestOSC(address: String, value: Float) {
        installControlRouting()
        controlBus.publish(ControlEvent(source: .osc(address: address), payload: .value(value),
                                        timestamp: ProcessInfo.processInfo.systemUptime, raw: nil),
                           origin: .osc)
    }
}
