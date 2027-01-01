import Foundation
import Perception

// MARK: - An extension's manifest

/// An EXTENSION (called a 'script' until 2026-12-11) is a third-party program launched from a menu. It is NOT run inside the app: it is a separate process that connects to the command
/// socket like any other client. That choice is structural, not a convenience — embedding an
/// interpreter would put third-party code in the thread that drives the audio engine, where an
/// exception, an infinite loop or an unlucky allocation would cost the sound. Here, the worst a
/// script can do is die: the app only notices through the exit code. The one exception is an image effect LANGUAGE
/// (`image_effect`, M-CTL-17): no program, a compiler read by the app and shut in JavaScriptCore (@see ShaderLanguage).
///
/// Location: `~/Library/Application Support/Objekat/Extensions/<name>/manifest.json` (`Plugins/` before 2026-12-11, moved
/// once at launch). Controller scripts live apart: @see CustomScripts.
struct ExtensionManifest: Codable, Sendable {

    /// The displayed name. Failing that, the folder's name.
    var name: String?
    var description: String?
    var version: String?

    /// The executable to launch, a path RELATIVE to the script's folder. An absolute path, or one
    /// that climbs back up (`..`), is refused: the manifest describes its own folder, it has no
    /// business naming a binary elsewhere on the machine. Absent only when `image_effect`, `tunings` or `intervals` is there.
    var executable: String?

    /// Arguments common to every menu entry.
    var arguments: [String]?

    /// The API commands the script needs. Checked against the registry at load time: an entry
    /// whose command is missing is shown GREYED OUT with the reason, rather than leaving the user
    /// to discover the incompatibility through a failure in the middle of the work.
    var requires: [String]?

    /// 'app' (the default, absent = 'app') or 'object': where the entry shows. An 'app' entry
    /// lives in the bar's Scripts menu, with no target — it would have none to give it. An
    /// 'object' entry has no business there either (nothing selected, nothing to hand it) and
    /// shows instead in the object's own context menu, under a 'Scripts' submenu, receiving
    /// `OBJEKAT_OBJECT_IDS`. Set on the manifest (every entry) or on one `MenuEntry` (that entry
    /// alone, overriding the manifest's).
    var context: String?

    /// Menu entries. Absent ⇒ a single entry, carrying the script's name — none at all when the
    /// extension brings a tool, a panel or a tuner.
    var menu: [MenuEntry]?

    /// One tool in the timeline's bar, and one permanent panel (M-CTL-15). @see EditViewModel+ExtensionParts
    var tool: Tool?
    var panel: Panel?

    /// Its program tunes the reference of a project (M-MID-45): « Tune… », in the menu of the clip, launches it with that clip.
    var tuner: Bool?

    /// A language of coded image effects.
    var image_effect: ImageEffect?

    /// A file of the folder: the true heights of the twelve degrees, drawn by the piano roll (M-CTL-18). No program needed.
    var tunings: String?
    /// A file of the folder: the true intervals the piano roll draws round a note (@see JustInterval).
    var intervals: String?

    struct ImageEffect: Codable, Sendable {
        /// What the projects call it: never changes once published.
        var language: String
        /// Two files of the folder.
        var compiler: String
        var models: String?
    }

    struct Tool: Codable, Sendable {
        var title: String
        /// One letter. Never one of Objekat's (@see ExtensionToolKeys).
        var key: String?
        var arguments: [String]?
    }

    struct Panel: Codable, Sendable {
        var title: String
        var arguments: [String]?
    }

    struct MenuEntry: Codable, Sendable {
        var title: String
        /// Arguments added to the manifest's own, to tell the entries apart.
        var arguments: [String]?
        /// Overrides the manifest's own `context` for this entry alone.
        var context: String?
    }
}

/// A loaded script: its manifest, its folder, and whatever may be keeping it from running.
struct AppExtension: Identifiable, Sendable {
    let id = UUID()
    let folder: URL
    let manifest: ExtensionManifest

    var displayName: String { manifest.name ?? folder.lastPathComponent }
    /// What the project and the API call it: its folder's name.
    var key: String { folder.lastPathComponent }

    /// Non-nil = the script cannot run, and here is why (shown as a tooltip).
    var unavailableReason: String?

    var isAvailable: Bool { unavailableReason == nil }

    /// Read once, with the manifest.
    var tunings: [Tuning] = []
    var intervals: [JustInterval] = []

    var entries: [ExtensionManifest.MenuEntry] {
        if manifest.executable == nil { return [] }
        if let menu = manifest.menu, !menu.isEmpty { return menu }
        if manifest.tool != nil || manifest.panel != nil || manifest.tuner == true { return [] }
        return [.init(title: displayName, arguments: nil, context: nil)]
    }

    /// 'app' or 'object', resolved: the entry's own `context`, else the manifest's, else 'app'.
    func effectiveContext(for entry: ExtensionManifest.MenuEntry) -> String {
        entry.context ?? manifest.context ?? "app"
    }

    /// The entries that belong in the bar's Scripts menu — no target, so an 'object' entry has no
    /// business there.
    var barEntries: [ExtensionManifest.MenuEntry] {
        entries.filter { effectiveContext(for: $0) == "app" }
    }

    /// The entries that belong in an object's own context menu.
    var objectEntries: [ExtensionManifest.MenuEntry] {
        entries.filter { effectiveContext(for: $0) == "object" }
    }

    func arguments(for entry: ExtensionManifest.MenuEntry) -> [String] {
        (manifest.arguments ?? []) + (entry.arguments ?? [])
    }
}

/// A small rolling buffer for a script's captured stderr — the last 8 KB kept, threadsafe against
/// the pipe's own read queue racing the termination handler's last read.
private final class StderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private static let cap = 8192

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        if data.count > Self.cap { data.removeFirst(data.count - Self.cap) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - Registry

/// Discovers the scripts at launch and launches them on demand.
///
/// `@Observable`: the 'Scripts' menu rebuilds itself after a reload, without the view having to
/// subscribe to anything.
@MainActor
@Perceptible
final class ExtensionRegistry {

    static let shared = ExtensionRegistry()

    /// Set once by the app at launch, so the registry can report a failed script without knowing
    /// about `EditViewModel` — `viewModel.notify` on the far side of it (@see objekatApp.swift).
    /// `(title, message)`.
    var onFailure: ((String, String) -> Void)?

    /// The manifests were read again: the tool in hand and the open panels follow.
    @PerceptionIgnored var onReload: (() -> Void)?

    private(set) var plugins: [AppExtension] = []
    /// What came of the key each tool asks for, by folder. Only the extensions that can run take part.
    private(set) var toolKeys: [String: ExtensionToolKey] = [:]
    /// The last loading error (an unreadable manifest), kept so as to show it on first use rather
    /// than lose it in the console.
    private(set) var loadErrors: [String] = []

    /// `OBJEKAT_EXTENSIONS_DIR` replaces it (tests: a folder of their own, never the user's extensions).
    static var extensionsDirectory: URL {
        if let dir = ProcessInfo.processInfo.environment["OBJEKAT_EXTENSIONS_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = CommandServer.supportDirectory()
        let folder = support.appendingPathComponent("Extensions", isDirectory: true)
        // Before 2026-12-11 the folder was `Plugins/`: moved once, as is (a word that also names the audio plugins).
        let old = support.appendingPathComponent("Plugins", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path), fm.fileExists(atPath: old.path) {
            do { try fm.moveItem(at: old, to: folder); NSLog("[EXTENSIONS] Plugins/ moved to Extensions/") }
            catch { NSLog("[EXTENSIONS] Plugins/ could not be moved: %@", error.localizedDescription) }
        }
        return folder
    }

    private init() {}

    // MARK: Loading

    /// Rereads every manifest. Idempotent, callable from the menu.
    func reload() {
        var languages: [ShaderLanguage] = []
        plugins = []
        loadErrors = []

        let fm = FileManager.default
        let root = Self.extensionsDirectory
        // The folder is created if it is missing: a user looking for where to drop a script should
        // find it open, not have to guess a path that does not exist yet.
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        let folders = (try? fm.contentsOfDirectory(at: root,
                                                   includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let manifestURL = folder.appendingPathComponent("manifest.json")
            guard fm.fileExists(atPath: manifestURL.path) else { continue }
            do {
                let data = try Data(contentsOf: manifestURL)
                let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: data)
                plugins.append(validated(manifest, in: folder, languages: &languages))
            } catch {
                loadErrors.append("\(folder.lastPathComponent): \(error.localizedDescription)")
            }
        }
        toolKeys = ExtensionToolKey.resolve(plugins.compactMap { plugin in
            plugin.isAvailable ? plugin.manifest.tool.map { (folder: plugin.key, key: $0.key) } : nil
        })
        NSLog("[EXTENSIONS] %d script(s) loaded, %d unreadable manifest(s)",
              plugins.count, loadErrors.count)
        // The detail is logged, not only the count: a script greyed out in the menu must be able to
        // explain itself without having to hover the entry to read its tooltip.
        for plugin in plugins where !plugin.isAvailable {
            NSLog("[EXTENSIONS] '%@' unavailable — %@",
                  plugin.displayName, plugin.unavailableReason ?? "?")
        }
        for error in loadErrors { NSLog("[EXTENSIONS] unreadable manifest — %@", error) }
        install(languages)
        onReload?()
    }

    /// The languages now there. One that did not change stays the same: its cards go on without a jump.
    private func install(_ read: [ShaderLanguage]) {
        let before = ShaderLanguage.installed
        let after = read.map { new in before.first { $0.isSame(as: new) } ?? new }
        guard before.map(ObjectIdentifier.init) != after.map(ObjectIdentifier.init) else { return }
        ShaderLanguages.install(after)
        ShaderLibrary.shared.languagesChanged()
        languagesRevision &+= 1
    }

    /// Read by the views that show a coded effect, to follow the languages.
    private(set) var languagesRevision = 0

    /// nil = not a file of the folder.
    private func file(_ path: String, in folder: URL) -> URL? {
        let url = folder.appendingPathComponent(path).standardizedFileURL
        return url.path.hasPrefix(folder.standardizedFileURL.path + "/") ? url : nil
    }

    /// Checks what can be checked WITHOUT launching the script: is the executable there, is it
    /// really inside the folder, is it executable, and does the API know how to do what it asks.
    private func validated(_ manifest: ExtensionManifest, in folder: URL,
                           languages: inout [ShaderLanguage]) -> AppExtension {
        var plugin = AppExtension(folder: folder, manifest: manifest)
        let fm = FileManager.default

        guard manifest.executable != nil || manifest.image_effect != nil || manifest.tunings != nil || manifest.intervals != nil else {
            plugin.unavailableReason = L("extension.error.nothing")
            return plugin
        }
        if let executable = manifest.executable {
            guard let target = file(executable, in: folder) else {
                plugin.unavailableReason = L("extension.error.executableOutsideFolder", executable)
                return plugin
            }
            guard fm.fileExists(atPath: target.path) else {
                plugin.unavailableReason = L("extension.error.executableMissing", executable)
                return plugin
            }
            guard fm.isExecutableFile(atPath: target.path) else {
                plugin.unavailableReason = L("extension.error.executableNotExecutable", executable)
                return plugin
            }
        }

        // The registry fills itself on demand: forcing it here avoids declaring 'unknown
        // command' merely because no command has been run yet.
        CommandRegistry.shared.bootstrap()
        // An old name (`script.*`, an alias) counts: a manifest written before a rename stays usable.
        let registry = CommandRegistry.shared
        let missing = (manifest.requires ?? []).filter { registry.commands[registry.aliases[$0] ?? $0] == nil }
        if !missing.isEmpty {
            plugin.unavailableReason =
                L("extension.error.missingCommands", missing.joined(separator: ", "))
            return plugin
        }
        if manifest.tunings != nil || manifest.intervals != nil {
            func data(_ path: String) throws -> Data {
                guard let url = file(path, in: folder) else { throw Tuning.Failure.unreadable(path) }
                return try Data(contentsOf: url)
            }
            do {
                if let path = manifest.tunings { plugin.tunings = try Tuning.read(data(path)) }
                if let path = manifest.intervals { plugin.intervals = try JustInterval.read(data(path)) }
            } catch {
                var why = error.localizedDescription
                if case .unreadable(let said)? = error as? Tuning.Failure { why = said }
                plugin.unavailableReason = L("extension.error.tunings", why)
                return plugin
            }
        }
        if let effect = manifest.image_effect {
            if languages.contains(where: { $0.id == effect.language }) {
                plugin.unavailableReason = L("extension.error.languageTaken", effect.language)
            } else if let compiler = file(effect.compiler, in: folder), effect.models.map({ file($0, in: folder) != nil }) ?? true {
                do {
                    languages.append(try ShaderLanguage(id: effect.language, name: plugin.displayName, compiler: compiler,
                                                        models: effect.models.flatMap { file($0, in: folder) }))
                } catch {
                    plugin.unavailableReason = L("extension.error.language", (error as? ShaderError)?.message ?? error.localizedDescription)
                }
            } else {
                plugin.unavailableReason = L("extension.error.language", [effect.compiler, effect.models].compactMap { $0 }.joined(separator: ", "))
            }
        }
        return plugin
    }

    // MARK: Running

    /// Launches the script. Returns `nil` if the START succeeded, an error message otherwise.
    ///
    /// We do NOT wait for the end: a script can work for several minutes, and blocking the main
    /// loop would freeze the interface AND the very socket it is trying to use.
    ///
    /// `objectIDs`, for an 'object'-context entry: the target(s) the script receives through
    /// `OBJEKAT_OBJECT_IDS` (comma-separated) — the effective selection if the object clicked is
    /// part of it, otherwise the object clicked alone (the caller decides which; this function
    /// only relays the list it is given).
    ///
    /// A code ≠ 0 is REPORTED, not merely logged: the convention a script is asked to follow is
    /// "write your human message on stderr, exit ≠ 0" — `onFailure` is called with that tail (an
    /// 8 KB rolling capture, @see StderrTail), or `script.error.exitCode` when stderr said
    /// nothing. Without this a script dying mid-work left no visible trace at all
    /// (@see plan_separateur_voix.md §0).
    @discardableResult
    func run(_ plugin: AppExtension, entry: ExtensionManifest.MenuEntry,
             objectIDs: [UUID] = []) -> String? {
        var environment: [String: String] = [:]
        if !objectIDs.isEmpty {
            environment["OBJEKAT_OBJECT_IDS"] = objectIDs.map(\.uuidString).joined(separator: ",")
        }
        let title = entry.title
        return start(plugin, title: title, arguments: plugin.arguments(for: entry), environment: environment) { code, reason in
            guard code != 0 else { return }
            ExtensionRegistry.shared.onFailure?(L("extension.run.failed", title), reason)
        }.error
    }

    /// The one place an extension's process is started, whatever for (a menu entry, a click of its tool, its panel).
    /// `ended` (main thread): the exit code, and what it wrote on stderr — or the code in words when it wrote nothing.
    func start(_ plugin: AppExtension, title: String, arguments: [String], environment extra: [String: String],
               ended: @escaping @MainActor (Int32, String) -> Void) -> (process: Process?, error: String?) {
        if let reason = plugin.unavailableReason { return (nil, reason) }
        guard let socketPath = CommandServer.shared.socketPath, CommandServer.shared.isRunning else {
            // With no socket, the script has nothing to drive. Saying so here is far more useful than
            // letting it fail on a 'connection refused' in its own error output.
            return (nil, L("extension.error.apiDisabled"))
        }

        guard let program = plugin.manifest.executable else { return (nil, L("extension.error.nothing")) }
        let executable = plugin.folder.appendingPathComponent(program)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = plugin.folder

        // The script learns WHERE to connect from the environment, never from a hard-coded path:
        // that is what lets it work under `--socket=` too (several instances).
        var environment = ProcessInfo.processInfo.environment
        environment["OBJEKAT_SOCKET"] = socketPath
        environment["OBJEKAT_EXTENSION_DIR"] = plugin.folder.path
        environment["OBJEKAT_PLUGIN_DIR"] = plugin.folder.path            // its name before 2026-12-11
        environment["OBJEKAT_LANGUAGE"] = Localization.current
        environment.merge(extra) { $1 }
        process.environment = environment

        let errPipe = Pipe()
        process.standardError = errPipe
        let tail = StderrTail()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }     // its end: nothing more will come
            tail.append(chunk)
        }

        process.terminationHandler = { finished in
            ChildReaper.shared.release(finished.processIdentifier)
            errPipe.fileHandleForReading.readabilityHandler = nil
            let code = finished.terminationStatus
            NSLog("[EXTENSIONS] '%@' finished, code %d", title, code)
            let stderrText = tail.text.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ended(code, stderrText.isEmpty ? L("extension.error.exitCode", Int(code)) : stderrText)
                }
            }
        }

        do {
            try process.run()
            ChildReaper.shared.adopt(process.processIdentifier)    // dies with the app, even on a crash
            NSLog("[EXTENSIONS] launched: %@ (%@)", title, executable.lastPathComponent)
            return (process, nil)
        } catch {
            errPipe.fileHandleForReading.readabilityHandler = nil
            return (nil, L("extension.error.launchFailed", error.localizedDescription))
        }
    }

    // MARK: - Tuning the reference (I-MID-42)

    var tuner: AppExtension? { plugins.first { $0.isAvailable && $0.manifest.tuner == true && $0.manifest.executable != nil } }
    /// One at a time: two would pull the same notes about.
    @PerceptionIgnored private var tuning: Process?
    var isTuning: Bool { tuning?.isRunning == true }

    /// The error if it could not start.
    func tune(clip: UUID) -> String? {
        guard let tuner else { return L("extension.error.nothing") }
        guard !isTuning else { return nil }
        let title = L("midi.tuning.tune")
        let started = start(tuner, title: title, arguments: tuner.manifest.arguments ?? [], environment: ["OBJEKAT_OBJECT_IDS": clip.uuidString]) { code, reason in
            if code != 0 { ExtensionRegistry.shared.onFailure?(L("extension.run.failed", title), reason) }
        }
        tuning = started.process
        return started.error
    }

    // MARK: - Lookup (for `extension.run` / `extension.list`)

    func plugin(named name: String) -> AppExtension? {
        plugins.first { $0.folder.lastPathComponent == name }
    }

    func entry(named title: String?, in plugin: AppExtension) -> ExtensionManifest.MenuEntry? {
        guard let title else { return plugin.entries.first }
        return plugin.entries.first { $0.title == title } ?? plugin.entries.first
    }
}
