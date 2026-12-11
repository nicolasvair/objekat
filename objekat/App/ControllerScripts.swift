import Foundation

// MARK: - Controller scripts (external control, step 3)
//
// A CONTROLLER script is a third-party script (@see ScriptPluginManifest) whose manifest names a MIDI input:
// `"controller": "Midi Fighter Twister"`. It has no menu entry. It belongs to its device:
//
//  - launched when the device is plugged in (or at launch, if it is there already);
//  - stopped (SIGTERM) when the device goes, launched again when it comes back;
//  - a script that dies on its own while its device is there is REPORTED and not relaunched straight away (a script
//    that crashes at start would otherwise loop): it comes back at the next plugging-in.
//
// It drives the app through the command socket like any script, with three more doors (@see Commands+ControllerScripts):
//  - `control.claim`: the controls it takes for itself — the engine's filter consumes them (no instrument, no recording,
//    no « All MIDI Ins »), and the user's mappings on them are set aside while it runs (the script wins);
//  - `control.events.wait`: the stream of what those controls send (a long poll, numbered events);
//  - `midi.out.send`: any message to the output of its device's name (its own LEDs).
// Its claims die with it. It must exit when its socket closes: an app killed by a signal cannot stop it. Identified by `OBJEKAT_SCRIPT_TOKEN`, handed in its environment with `OBJEKAT_SOCKET` and
// `OBJEKAT_CONTROLLER` (the device's name).
//
// Headless, nothing is launched unless `OBJEKAT_PLUGINS_DIR` points at a folder of the test's own: a test must never wake
// the user's scripts. Main thread only.

@MainActor
final class ControllerScripts {

    static let shared = ControllerScripts()
    private init() {}

    /// One event a claimed control sent, as the script reads it.
    struct Item {
        let seq: Int
        let event: ControlEvent
    }

    /// A script launched for its device, and what it holds.
    final class Session {
        let token: String
        let folderName: String
        let displayName: String
        let device: String
        let process: Process
        var claims: [ControlSource] = []
        var queue: [Item] = []
        var seq = 0
        var delivered = 0
        var dropped = 0
        /// Stopped by us (the device went, the app quits, the scripts were reloaded): its end is not a failure.
        var stopping = false
        init(token: String, folderName: String, displayName: String, device: String, process: Process) {
            self.token = token; self.folderName = folderName; self.displayName = displayName
            self.device = device; self.process = process
        }
    }

    /// What became of one controller script, for `controller.scripts`.
    struct Record {
        var launches = 0
        var stops = 0
        var failures = 0
        var lastExit: Int32? = nil
        /// It died on its own while its device was there: not relaunched until the device goes and comes back.
        var waitsForReplug = false
    }

    static let queueCapacity = 1024

    private(set) var sessions: [String: Session] = [:]          // token → session
    private(set) var records: [String: Record] = [:]            // script folder → record
    /// `midi.virtual.plug`: device names the supervisor takes as UNPLUGGED (a test, without hardware).
    var simulatedUnplugged: Set<String> = []
    /// `midi.out.send` calls, for a test.
    var midiSent = 0
    /// The names of the MIDI inputs present, as last told.
    private var presentNames: [String] = []
    /// The serial ports present (`cu.*` names), polled every second while a serial script exists.
    private var presentSerial: [String] = []
    private var serialTimer: Timer?

    /// Where serial ports are looked for: /dev, or `OBJEKAT_SERIAL_DIR` (a test's folder of links to pseudo-terminals).
    static var serialDirectory: String {
        ProcessInfo.processInfo.environment["OBJEKAT_SERIAL_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/dev"
    }

    private func pollSerial() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: Self.serialDirectory)) ?? [])
            .filter { $0.hasPrefix("cu.") }.sorted()
        if names != presentSerial { presentSerial = names; reconcile() }
    }

    /// The serial port a manifest's `serial` stands for among those present (its name contains it, ignoring case).
    func presentSerialPort(for wanted: String) -> String? {
        presentSerial.first { !simulatedUnplugged.contains($0) && $0.range(of: wanted, options: .caseInsensitive) != nil }
    }

    private func armSerialPolling(_ on: Bool) {
        if on, serialTimer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { ControllerScripts.shared.pollSerial() } }
            RunLoop.main.add(t, forMode: .common)
            serialTimer = t
            pollSerial()
        } else if !on, let t = serialTimer {
            t.invalidate(); serialTimer = nil; presentSerial = []
        }
    }

    /// Whether the supervisor may launch anything here.
    var enabled: Bool {
        !LaunchArguments.process.headless || ProcessInfo.processInfo.environment["OBJEKAT_PLUGINS_DIR"] != nil
    }

    // MARK: Devices

    /// The MIDI inputs changed (or were read for the first time). Launches and stops what must be.
    func devicesChanged(_ names: [String]) {
        presentNames = names
        reconcile()
    }

    /// The scripts were read again: what runs is stopped, then everything is reconciled anew.
    func scriptsReloaded() {
        for s in sessions.values { stop(s) }
        reconcile()
    }

    /// The device name a manifest's `controller` stands for among those present: exact, then ignoring case.
    func presentDevice(for wanted: String) -> String? {
        let live = presentNames.filter { !simulatedUnplugged.contains($0) }
        if live.contains(wanted) { return wanted }
        return live.first { $0.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    func reconcile() {
        guard enabled else { return }
        let controllers = ScriptPluginRegistry.shared.plugins.filter { $0.manifest.isDeviceScript }
        armSerialPolling(controllers.contains { $0.manifest.serial != nil })
        for plugin in controllers {
            let name = plugin.folder.lastPathComponent
            let running = sessions.values.first { $0.folderName == name && !$0.stopping }
            let device = plugin.manifest.serial.map { presentSerialPort(for: $0) }
                ?? presentDevice(for: plugin.manifest.controller ?? "")
            if let device {
                if running == nil, plugin.isAvailable, records[name]?.waitsForReplug != true {
                    launch(plugin, device: device)
                }
            } else {
                records[name, default: Record()].waitsForReplug = false      // gone: the next plugging-in relaunches it
                if let running { stop(running) }
            }
        }
        // A script whose manifest went away (reload) is stopped too.
        for s in sessions.values where !s.stopping && !controllers.contains(where: { $0.folder.lastPathComponent == s.folderName }) {
            stop(s)
        }
    }

    /// The app quits: every controller script is stopped.
    func stopAll() {
        for s in sessions.values { stop(s) }
    }

    // MARK: Processes

    /// SIGTERM / SIGINT to the app: its device scripts are stopped first, then the signal does what it always did (the app
    /// dies). A script blocked on its serial port would not notice its socket closing. Installed at the first launch.
    private var signalSources: [DispatchSourceSignal] = []
    private func installSignalHandlers() {
        guard signalSources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                MainActor.assumeIsolated { ControllerScripts.shared.stopAll() }
                signal(sig, SIG_DFL)
                raise(sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    private func launch(_ plugin: ScriptPlugin, device: String) {
        installSignalHandlers()
        guard let socketPath = CommandServer.shared.socketPath, CommandServer.shared.isRunning else {
            NSLog("[SCRIPTS] controller '%@' not launched: the API socket is off", plugin.displayName)
            return
        }
        let name = plugin.folder.lastPathComponent
        let token = UUID().uuidString
        let process = Process()
        process.executableURL = plugin.folder.appendingPathComponent(plugin.manifest.executable)
        process.arguments = plugin.manifest.arguments ?? []
        process.currentDirectoryURL = plugin.folder
        var env = ProcessInfo.processInfo.environment
        env["OBJEKAT_SOCKET"] = socketPath
        env["OBJEKAT_PLUGIN_DIR"] = plugin.folder.path
        env["OBJEKAT_LANGUAGE"] = Localization.current
        env["OBJEKAT_CONTROLLER"] = device
        if plugin.manifest.serial != nil {
            env["OBJEKAT_SERIAL_PORT"] = (Self.serialDirectory as NSString).appendingPathComponent(device)
        }
        env["OBJEKAT_SCRIPT_TOKEN"] = token
        process.environment = env
        let errPipe = Pipe()
        process.standardError = errPipe
        let tail = ControllerStderrTail()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if !chunk.isEmpty { tail.append(chunk) }
        }
        let session = Session(token: token, folderName: name, displayName: plugin.displayName, device: device, process: process)
        process.terminationHandler = { finished in
            errPipe.fileHandleForReading.readabilityHandler = nil
            let code = finished.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ControllerScripts.shared.ended(token: token, code: code, stderr: tail.text) }
            }
        }
        do {
            try process.run()
        } catch {
            errPipe.fileHandleForReading.readabilityHandler = nil
            ScriptPluginRegistry.shared.onFailure?(L("script.controller.failed", plugin.displayName),
                                                   L("script.error.launchFailed", error.localizedDescription))
            return
        }
        sessions[token] = session
        records[name, default: Record()].launches += 1
        NSLog("[SCRIPTS] controller '%@' launched for « %@ » (pid %d)", plugin.displayName, device, process.processIdentifier)
    }

    private func stop(_ s: Session) {
        guard !s.stopping else { return }
        s.stopping = true
        releaseClaims(of: s)
        if s.process.isRunning { s.process.terminate() }
        records[s.folderName, default: Record()].stops += 1
        NSLog("[SCRIPTS] controller '%@' stopped", s.displayName)
    }

    private func ended(token: String, code: Int32, stderr: String) {
        guard let s = sessions.removeValue(forKey: token) else { return }
        releaseClaims(of: s)
        records[s.folderName, default: Record()].lastExit = code
        NSLog("[SCRIPTS] controller '%@' ended, code %d", s.displayName, code)
        guard !s.stopping else { return }
        // It died on its own, its device still there: reported, and left alone until the device comes back.
        records[s.folderName, default: Record()].failures += 1
        records[s.folderName, default: Record()].waitsForReplug = true
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        ScriptPluginRegistry.shared.onFailure?(L("script.controller.failed", s.displayName),
                                               text.isEmpty ? L("script.error.exitCode", Int(code)) : text)
    }

    // MARK: Claims and events

    func session(token: String) -> Session? {
        guard let s = sessions[token], !s.stopping else { return nil }
        return s
    }

    /// Replaces what a script holds. The filter and the router read it at once.
    func setClaims(_ sources: [ControlSource], token: String) {
        guard let s = session(token: token) else { return }
        s.claims = sources
        CommandContext.shared.viewModel?.controlClaimsChanged()
    }

    private func releaseClaims(of s: Session) {
        guard !s.claims.isEmpty else { return }
        s.claims = []
        CommandContext.shared.viewModel?.controlClaimsChanged()
    }

    /// Every source a running script holds.
    var allClaims: [ControlSource] {
        sessions.values.filter { !$0.stopping }.flatMap(\.claims)
    }

    /// The script that holds a control, if one does (`key` is the router's key, devices resolved by the caller).
    func owner(of key: ControlRouter.Key, keyOf: (ControlSource) -> ControlRouter.Key?) -> Session? {
        sessions.values.first { s in !s.stopping && s.claims.contains { keyOf($0) == key } }
    }

    /// An event of a claimed control: queued for its script.
    func deliver(_ event: ControlEvent, to s: Session) {
        s.seq += 1
        s.delivered += 1
        s.queue.append(Item(seq: s.seq, event: event))
        if s.queue.count > Self.queueCapacity {
            s.dropped += s.queue.count - Self.queueCapacity
            s.queue.removeFirst(s.queue.count - Self.queueCapacity)
        }
    }

    /// The events after `since`, and forgets those at or before it (the script has read them).
    func events(token: String, since: Int) -> [Item] {
        guard let s = sessions[token] else { return [] }
        s.queue.removeAll { $0.seq <= since }
        return s.queue
    }
}

/// The last 8 KB of a controller script's stderr (the pipe's queue races the termination handler).
private final class ControllerStderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        if data.count > 8192 { data.removeFirst(data.count - 8192) }
    }
    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
