import AppKit
import Foundation
import Perception

// MARK: - Custom scripts (external control, 2026-12-11)
//
// A CUSTOM SCRIPT is a program of the user's (Python most often) that drives the app from controllers: several MIDI devices,
// OSC, a serial port — at once. It lives in `~/Library/Application Support/Objekat/Custom Scripts/<folder>/` (a README
// there says everything a person, or a language model writing one, needs), apart from the EXTENSIONS (menu entries, @see
// ExtensionRegistry). Its manifest declares NAMED controls; the PROJECT says which real control each name is (learnt in
// the mapping window's sheet, @see CustomScriptBinding) and switches the script on. Then:
//
//  - it runs while it is switched on AND at least one of its inputs is there (a bound MIDI device plugged in, OSC listening
//    with an OSC binding, its serial port present); stopped (SIGTERM) when the last one goes, launched again when one
//    comes back; told by a `device` event when another one comes or goes;
//  - what its bindings name is CONSUMED (the engine's filter: no instrument, no recording; the user's mappings on it are
//    set aside) and queued for it — `control.events.wait` — tagged with the control's NAME when it is a named one;
//  - `control.send` lights a named control back (its LED, its OSC address); `midi.out.send` / `osc.send` stay raw;
//  - a script that dies on its own is reported and not relaunched until its inputs go and come back, or it is switched
//    off and on again;
//  - its stdout and stderr are kept (the sheet's log, `custom_script.log`).
//
// It must exit when its socket closes. Headless, nothing is launched unless `OBJEKAT_CUSTOM_SCRIPTS_DIR` points at a folder
// of the test's own: a test must never wake the user's scripts. Main thread only.

/// A custom script's manifest (`manifest.json`).
struct CustomScriptManifest: Codable, Sendable {
    var name: String?
    var description: String?
    var version: String?
    /// The executable, relative to the script's folder (never outside it).
    var executable: String
    var arguments: [String]?
    /// The names of the controls it wants bound (« volume », « rec »…). Optional: a script may take whole devices only.
    var controls: [String]?
    /// A piece of a serial port's name (« usbmodem »): the script also runs while such a `/dev/cu.*` port is there, and
    /// finds its path in `OBJEKAT_SERIAL_PORT`. It opens the port itself, in whatever format it likes.
    var serial: String?
    /// API commands it needs (checked at load time, like an extension's).
    var requires: [String]?
}

struct CustomScript: Identifiable, Sendable {
    var id: String { folder.lastPathComponent }
    let folder: URL
    let manifest: CustomScriptManifest
    var unavailableReason: String?
    var displayName: String { manifest.name ?? folder.lastPathComponent }
    var isAvailable: Bool { unavailableReason == nil }
    var controlNames: [String] { manifest.controls ?? [] }
    var executableURL: URL { folder.appendingPathComponent(manifest.executable) }
}

@MainActor
@Perceptible
final class CustomScripts {

    static let shared = CustomScripts()
    private init() {}

    /// Reports a failed script (title, message) — `viewModel.notify` on the far side (@see objekatApp.swift).
    @PerceptionIgnored var onFailure: ((String, String) -> Void)?

    // MARK: Folder

    /// `OBJEKAT_CUSTOM_SCRIPTS_DIR` replaces it (tests).
    static var directory: URL {
        if let dir = ProcessInfo.processInfo.environment["OBJEKAT_CUSTOM_SCRIPTS_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        return CommandServer.supportDirectory().appendingPathComponent("Custom Scripts", isDirectory: true)
    }

    /// The README the app keeps in the folder. Rewritten when the app's own text changes, unless the user took the marker
    /// line out (then it is theirs).
    static let readmeMarker = "<!-- objekat-custom-scripts-readme"

    private func writeReadmeIfNeeded(in root: URL) {
        guard let url = Bundle.main.url(forResource: "CustomScriptsREADME", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let dest = root.appendingPathComponent("README.md")
        if let current = try? String(contentsOf: dest, encoding: .utf8) {
            guard current.hasPrefix(Self.readmeMarker), current != text else { return }
        }
        try? text.write(to: dest, atomically: true, encoding: .utf8)
    }

    // MARK: Scripts

    private(set) var scripts: [CustomScript] = []
    private(set) var loadErrors: [String] = []

    func script(_ folder: String) -> CustomScript? { scripts.first { $0.id == folder } }

    /// Rereads the folder. What runs is stopped, then everything is reconciled anew.
    func reload() {
        let fm = FileManager.default
        let root = Self.directory
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        writeReadmeIfNeeded(in: root)
        var found: [CustomScript] = [], errors: [String] = []
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let manifestURL = folder.appendingPathComponent("manifest.json")
            guard fm.fileExists(atPath: manifestURL.path) else { continue }
            do {
                let manifest = try JSONDecoder().decode(CustomScriptManifest.self, from: Data(contentsOf: manifestURL))
                found.append(validated(manifest, in: folder))
            } catch {
                errors.append("\(folder.lastPathComponent): \(error.localizedDescription)")
            }
        }
        for s in sessions.values { stop(s) }
        scripts = found
        loadErrors = errors
        NSLog("[CUSTOM] %d script(s), %d unreadable manifest(s)", found.count, errors.count)
        reconcile()
    }

    private func validated(_ manifest: CustomScriptManifest, in folder: URL) -> CustomScript {
        var s = CustomScript(folder: folder, manifest: manifest)
        let fm = FileManager.default
        let target = folder.appendingPathComponent(manifest.executable).standardizedFileURL
        if !target.path.hasPrefix(folder.standardizedFileURL.path + "/") {
            s.unavailableReason = L("extension.error.executableOutsideFolder", manifest.executable)
        } else if !fm.fileExists(atPath: target.path) {
            s.unavailableReason = L("extension.error.executableMissing", manifest.executable)
        } else if !fm.isExecutableFile(atPath: target.path) {
            s.unavailableReason = L("extension.error.executableNotExecutable", manifest.executable)
        } else {
            CommandRegistry.shared.bootstrap()
            let missing = (manifest.requires ?? []).filter {
                CommandRegistry.shared.commands[CommandRegistry.shared.aliases[$0] ?? $0] == nil
            }
            if !missing.isEmpty { s.unavailableReason = L("extension.error.missingCommands", missing.joined(separator: ", ")) }
        }
        return s
    }

    /// « Nouveau script »: a folder made from the template, named after `name`. Returns the folder.
    func create(named name: String) throws -> URL {
        let fm = FileManager.default
        let root = Self.directory
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var slug = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if slug.isEmpty || slug.hasPrefix(".") { slug = "script" }
        var folder = root.appendingPathComponent(slug, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = root.appendingPathComponent("\(slug) \(n)", isDirectory: true); n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let manifest: [String: Any] = ["name": name.isEmpty ? slug : name, "executable": "script.py",
                                       "controls": ["knob", "button"]]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("manifest.json"))
        let exe = folder.appendingPathComponent("script.py")
        if let url = Bundle.main.url(forResource: "custom_script_template", withExtension: "py") {
            try fm.copyItem(at: url, to: exe)
        } else {
            try "#!/usr/bin/env python3\n".write(to: exe, atomically: true, encoding: .utf8)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        reload()
        return folder
    }

    // MARK: Supervision state

    /// One queued thing for a script: an event of what it is bound to, or a device coming / going.
    struct Item {
        let seq: Int
        let event: ControlEvent?
        /// The named control the event's source is bound to (nil = a raw binding).
        let control: String?
        /// A device change: its name, and whether it is there now.
        let device: (name: String, present: Bool)?
    }

    final class Session {
        let token: String
        let folder: String
        let displayName: String
        let process: Process
        var inputs: Set<String>
        var queue: [Item] = []
        var seq = 0
        var delivered = 0
        var dropped = 0
        var stopping = false
        init(token: String, folder: String, displayName: String, process: Process, inputs: Set<String>) {
            self.token = token; self.folder = folder; self.displayName = displayName
            self.process = process; self.inputs = inputs
        }
    }

    struct Record {
        var launches = 0
        var stops = 0
        var failures = 0
        var lastExit: Int32?
        /// Died on its own: not relaunched until its inputs go and come back, or it is switched off and on.
        var waitsForReplug = false
    }

    static let queueCapacity = 1024
    static let logCapacity = 400

    @PerceptionIgnored private(set) var sessions: [String: Session] = [:]       // token → session
    private(set) var records: [String: Record] = [:]                           // folder → record
    private(set) var logs: [String: [String]] = [:]                            // folder → last lines
    /// Bumped whenever something the sheet shows changed (a launch, a stop, a log line).
    private(set) var revision = 0
    /// The named control waiting for its learn: (script folder, control name).
    private(set) var learnTarget: (folder: String, control: String)?
    /// TEST: device names taken as unplugged (`midi.virtual.plug`).
    @PerceptionIgnored var simulatedUnplugged: Set<String> = []
    @PerceptionIgnored var midiSent = 0
    @PerceptionIgnored private var presentSerial: [String] = []
    @PerceptionIgnored private var serialTimer: Timer?

    var enabled: Bool {
        !LaunchArguments.process.headless || ProcessInfo.processInfo.environment["OBJEKAT_CUSTOM_SCRIPTS_DIR"] != nil
    }

    func session(token: String) -> Session? {
        guard let s = sessions[token], !s.stopping else { return nil }
        return s
    }

    // MARK: Undo of a script's writes

    /// The socket connections a running script has shown its token on (connection id → token). Its edits then follow the
    /// controller's undo rule: a burst of the same command on the same targets is ONE undo point (@see UndoCoalescer).
    @PerceptionIgnored private(set) var connections: [UUID: String] = [:]
    struct UndoKey: Hashable { let token: String; let command: String; let targets: String }
    @PerceptionIgnored var undo = UndoCoalescer<UndoKey>()

    func adopt(connection: UUID, token: String) {
        if connections[connection] != token { connections[connection] = token }
    }

    /// The running script behind a connection, if one presented its token there.
    func token(forConnection id: UUID?) -> String? {
        guard let id, let token = connections[id], session(token: token) != nil else { return nil }
        return token
    }

    func runningSession(folder: String) -> Session? {
        sessions.values.first { $0.folder == folder && !$0.stopping }
    }

    // MARK: Log

    func log(_ folder: String, _ text: String) {
        var lines = logs[folder] ?? []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) where !line.isEmpty {
            lines.append(String(line))
        }
        if lines.count > Self.logCapacity { lines.removeFirst(lines.count - Self.logCapacity) }
        logs[folder] = lines
        revision += 1
    }

    func clearLog(_ folder: String) { logs[folder] = []; revision += 1 }

    // MARK: Serial

    static var serialDirectory: String {
        ProcessInfo.processInfo.environment["OBJEKAT_SERIAL_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/dev"
    }

    private func pollSerial() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: Self.serialDirectory)) ?? [])
            .filter { $0.hasPrefix("cu.") }.sorted()
        if names != presentSerial { presentSerial = names; reconcile() }
    }

    func presentSerialPort(for wanted: String) -> String? {
        presentSerial.first { !simulatedUnplugged.contains($0) && $0.range(of: wanted, options: .caseInsensitive) != nil }
    }

    private func armSerialPolling(_ on: Bool) {
        if on, serialTimer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { CustomScripts.shared.pollSerial() } }
            RunLoop.main.add(t, forMode: .common)
            serialTimer = t
            pollSerial()
        } else if !on, let t = serialTimer {
            t.invalidate(); serialTimer = nil; presentSerial = []
        }
    }

    // MARK: Inputs and reconciling

    /// The inputs of a script that are there now: MIDI device names, « OSC », the serial port's name.
    func presentInputs(of script: CustomScript, binding: CustomScriptBinding, vm: EditViewModel) -> Set<String> {
        var out: Set<String> = []
        func midi(_ d: MidiDeviceRef) {
            guard !simulatedUnplugged.contains(d.name), let id = vm.controlLiveDevice(d),
                  let live = vm.midiInputs.first(where: { $0.id == id }) else { return }
            out.insert(live.name)
        }
        let oscOn = vm.oscSettings.enabled
        for source in binding.controls.values {
            switch source {
            case .midiCC(let d, _, _), .midiNote(let d, _, _): midi(d)
            case .osc: if oscOn { out.insert("OSC") }
            case .key: break
            }
        }
        binding.devices.forEach(midi)
        if oscOn, !binding.oscPrefixes.isEmpty { out.insert("OSC") }
        if let wanted = script.manifest.serial, let port = presentSerialPort(for: wanted) { out.insert(port) }
        return out
    }

    /// The MIDI inputs changed (or were read for the first time).
    func devicesChanged() { reconcile() }

    /// Launches what must run, stops what must not, tells the running ones what came or went.
    func reconcile() {
        guard enabled else { return }
        guard let vm = CommandContext.shared.viewModel else { return }
        // A project loading: nothing is launched or stopped until it is done (its bindings arrive mid-way).
        guard !vm.isLoadingProject else { return }
        armSerialPolling(scripts.contains { $0.manifest.serial != nil })
        for script in scripts {
            let binding = vm.customScriptBindings[script.id] ?? CustomScriptBinding()
            let running = runningSession(folder: script.id)
            let inputs = binding.enabled ? presentInputs(of: script, binding: binding, vm: vm) : []
            if inputs.isEmpty {
                if binding.enabled { records[script.id, default: Record()].waitsForReplug = false }
                if let running { stop(running) }
                continue
            }
            if let running {
                let gone = running.inputs.subtracting(inputs), came = inputs.subtracting(running.inputs)
                for name in gone.sorted() { enqueue(device: (name, false), to: running) }
                for name in came.sorted() { enqueue(device: (name, true), to: running) }
                running.inputs = inputs
            } else if script.isAvailable, records[script.id]?.waitsForReplug != true {
                launch(script, inputs: inputs)
            }
        }
        for s in sessions.values where !s.stopping && script(s.folder) == nil { stop(s) }
    }

    /// Switched on or off in the sheet: a crash waiting for a replug is forgotten, the script is relaunched.
    /// (The switch itself starts or stops it, through the bindings; this only lifts a crash's wait.)
    func restart(folder: String) {
        records[folder, default: Record()].waitsForReplug = false
        reconcile()
    }

    func stopAll() {
        for s in sessions.values { stop(s) }
    }

    // MARK: Processes

    @PerceptionIgnored private var signalSources: [DispatchSourceSignal] = []

    /// SIGTERM / SIGINT to the app: the scripts are stopped first (one blocked on its serial port would not notice its
    /// socket closing), then the signal does what it always did.
    private func installSignalHandlers() {
        guard signalSources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                MainActor.assumeIsolated { CustomScripts.shared.stopAll() }
                signal(sig, SIG_DFL)
                raise(sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    private func launch(_ script: CustomScript, inputs: Set<String>) {
        installSignalHandlers()
        guard let socketPath = CommandServer.shared.socketPath, CommandServer.shared.isRunning else {
            log(script.id, "[objekat] not launched: the command API is off")
            return
        }
        let token = UUID().uuidString
        let process = Process()
        process.executableURL = script.executableURL
        process.arguments = script.manifest.arguments ?? []
        process.currentDirectoryURL = script.folder
        var env = ProcessInfo.processInfo.environment
        env["OBJEKAT_SOCKET"] = socketPath
        env["OBJEKAT_SCRIPT_TOKEN"] = token
        env["OBJEKAT_SCRIPT_DIR"] = script.folder.path
        env["OBJEKAT_LANGUAGE"] = Localization.current
        env["PYTHONUNBUFFERED"] = "1"                         // its prints reach the log as they happen
        if let wanted = script.manifest.serial, let port = presentSerialPort(for: wanted) {
            env["OBJEKAT_SERIAL_PORT"] = (Self.serialDirectory as NSString).appendingPathComponent(port)
        }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let folder = script.id
        pipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { CustomScripts.shared.log(folder, text) } }
        }
        process.terminationHandler = { finished in
            let code = finished.terminationStatus
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                MainActor.assumeIsolated { CustomScripts.shared.ended(token: token, code: code) }
            }
        }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            log(folder, "[objekat] launch failed: \(error.localizedDescription)")
            onFailure?(L("customScript.failed", script.displayName), L("extension.error.launchFailed", error.localizedDescription))
            return
        }
        let session = Session(token: token, folder: folder, displayName: script.displayName, process: process, inputs: inputs)
        sessions[token] = session
        records[folder, default: Record()].launches += 1
        log(folder, "[objekat] launched (pid \(process.processIdentifier)) — inputs: \(inputs.sorted().joined(separator: ", "))")
        CommandContext.shared.viewModel?.controlClaimsChanged()
    }

    private func stop(_ s: Session) {
        guard !s.stopping else { return }
        s.stopping = true
        if s.process.isRunning { s.process.terminate() }
        records[s.folder, default: Record()].stops += 1
        log(s.folder, "[objekat] stopped")
        CommandContext.shared.viewModel?.controlClaimsChanged()
    }

    private func ended(token: String, code: Int32) {
        guard let s = sessions.removeValue(forKey: token) else { return }
        connections = connections.filter { $0.value != token }
        records[s.folder, default: Record()].lastExit = code
        log(s.folder, "[objekat] ended, code \(code)")
        CommandContext.shared.viewModel?.controlClaimsChanged()
        guard !s.stopping else { return }
        records[s.folder, default: Record()].failures += 1
        records[s.folder, default: Record()].waitsForReplug = true
        let tail = (logs[s.folder] ?? []).suffix(8).filter { !$0.hasPrefix("[objekat]") }.joined(separator: "\n")
        onFailure?(L("customScript.failed", s.displayName), tail.isEmpty ? L("extension.error.exitCode", Int(code)) : tail)
    }

    // MARK: Events

    private func enqueue(_ item: (ControlEvent?, String?, (String, Bool)?), to s: Session) {
        s.seq += 1
        s.queue.append(Item(seq: s.seq, event: item.0, control: item.1, device: item.2.map { (name: $0.0, present: $0.1) }))
        if s.queue.count > Self.queueCapacity {
            s.dropped += s.queue.count - Self.queueCapacity
            s.queue.removeFirst(s.queue.count - Self.queueCapacity)
        }
    }

    private func enqueue(device: (String, Bool), to s: Session) { enqueue((nil, nil, device), to: s) }

    func deliver(_ event: ControlEvent, control: String?, to s: Session) {
        s.delivered += 1
        enqueue((event, control, nil), to: s)
    }

    func events(token: String, since: Int) -> [Item] {
        guard let s = sessions[token] else { return [] }
        s.queue.removeAll { $0.seq <= since }
        return s.queue
    }

    // MARK: Learning a named control

    func startLearning(folder: String, control: String) {
        learnTarget = (folder, control)
        CommandContext.shared.viewModel?.controlClaimsChanged()
    }

    func stopLearning() {
        guard learnTarget != nil else { return }
        learnTarget = nil
        CommandContext.shared.viewModel?.controlClaimsChanged()
    }
}
