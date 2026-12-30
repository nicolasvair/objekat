import AppKit
import SwiftUI
import Perception

// The controls OBJEKAT puts around a plugin's editor (I-PLG-13): the padlock, the switch and the presets in the title bar,
// the sidechain, the trims and the compensation under it. The VIEWS are the same everywhere; what they read and what they
// say goes through `EditorChrome`, because the window is not always ours:
//
//   • a plugin in the app: `LocalEditorChrome`, the view model itself;
//   • an ISOLATED plugin (S-PLG-10): its window belongs to its host, another process, and macOS lets nobody draw in the
//     window of another. The host is this same binary: it lays these same views in its own window, on a
//     `HostedEditorChrome` that only holds the last state the app sent, and sends the gestures back. In the app,
//     `EditorChromeRelay` stands at the other end.

nonisolated struct EditorTrims: Codable, Equatable {
    var input: Float = 0, output: Float = 0
}

nonisolated struct EditorPresetList: Codable, Equatable {
    var names: [String] = []
    /// The preset that is its type's default.
    var defaultName: String?
    var hasDefault = false
}

nonisolated struct EditorSidechain: Codable, Equatable {
    var current: SidechainCurrent?
    var picking = false
}

/// What a hand does on these controls.
nonisolated enum EditorChromeAction: Codable, Equatable {
    case lock, power
    /// A gesture starts: one undo step for all that follows.
    case begin
    case trims(EditorTrims), resetTrims, compensation(Float), match
    /// The library is read again: the menu is about to open.
    case readPresets
    case loadPreset(String), savePreset(String), savePresetAs, deletePreset(String)
    case currentAsDefault, restoreDefault, clearDefault, revealPresets
    case pickSource, readSources, setSource(UUID?)
}

@MainActor
protocol EditorChrome: AnyObject {
    var isLocked: Bool { get }
    /// nil: this editor has no switch.
    var isOn: Bool? { get }
    var presetStatus: PluginPresetStatus? { get }
    var presets: EditorPresetList { get }
    var trims: EditorTrims { get }
    var compensation: Float { get }
    /// nil: no sidechain controls.
    var sidechain: EditorSidechain? { get }
    var sources: [TreePickerSection] { get }
    var isPlaying: Bool { get }
    /// `isPlaying` is not observable here: whoever shows it calls `tick` 30 times a second.
    var needsTick: Bool { get }
    func tick()
    /// The bar is shown, or no longer is.
    func shown(_ on: Bool)
    func act(_ action: EditorChromeAction)
    /// The sources of the key, read afresh: `then` once `sources` holds them.
    func readSources(_ then: @escaping () -> Void)
}

// MARK: - In the app

@MainActor
final class LocalEditorChrome: EditorChrome {
    let viewModel: EditViewModel
    let plugin: UUID
    /// The chain holding the plugin; nil = found from the plugin.
    private let givenHost: UUID?
    /// The gesture was made in another process: whatever asks something comes to the front first.
    private let fromAway: Bool

    init(_ viewModel: EditViewModel, plugin: UUID, host: UUID? = nil, fromAway: Bool = false) {
        self.viewModel = viewModel; self.plugin = plugin; givenHost = host; self.fromAway = fromAway
    }

    private var host: UUID? { givenHost ?? viewModel.chainHost(ofPlugin: plugin) }

    var isLocked: Bool { viewModel.isEditorLocked(plugin) }
    var isOn: Bool? { viewModel.editorSwitch(plugin) }
    var presetStatus: PluginPresetStatus? { viewModel.pluginPresetStatus[plugin] }
    var presets: EditorPresetList {
        EditorPresetList(names: viewModel.presets(for: plugin).map(\.name),
                         defaultName: viewModel.defaultPresetName(for: plugin),
                         hasDefault: viewModel.defaultKind(for: plugin) != .none)
    }
    var trims: EditorTrims {
        let t = viewModel.pluginTrims(plugin) ?? (0, 0)
        return EditorTrims(input: t.input, output: t.output)
    }
    var compensation: Float { viewModel.pluginCompensation(plugin) ?? 0 }
    var sidechain: EditorSidechain? {
        guard let host, viewModel.showsSidechainStrip(host: host, plugin: plugin) else { return nil }
        return EditorSidechain(current: viewModel.sidechainCurrent(host: host, plugin: plugin),
                               picking: viewModel.sidechainPick == SidechainPick(host: host, plugin: plugin))
    }
    var sources: [TreePickerSection] {
        host.map { SidechainSources.sections(viewModel.sidechainSourceTree(host: $0, plugin: plugin)) } ?? []
    }
    var isPlaying: Bool { viewModel.isTransportRunning }
    var needsTick: Bool { true }
    /// The plugin's own bypass: nothing is measured while it is on (@see OBJProbeMeasure.h).
    func tick() { viewModel.refreshGainMatchBypass(pluginID: plugin) }
    func shown(_ on: Bool) { viewModel.setGainMatchMeasuring(pluginID: plugin, on) }
    func readSources(_ then: @escaping () -> Void) { then() }

    func act(_ action: EditorChromeAction) {
        switch action {
        case .lock: viewModel.toggleEditorLock(plugin)
        case .power: viewModel.flipEditorSwitch(plugin)
        case .begin: viewModel.pushUndo()
        case .trims(let t): try? viewModel.setPluginTrims(pluginID: plugin, input: t.input, output: t.output, undo: false)
        case .resetTrims: try? viewModel.setPluginTrims(pluginID: plugin, input: 0, output: 0)
        case .compensation(let db): try? viewModel.setPluginCompensation(pluginID: plugin, db: db, undo: false)
        case .match:
            do { try viewModel.gainMatch(pluginID: plugin) } catch {
                comeForward()
                viewModel.notify(L("expert.match.error.title"),
                                 (error as? EditViewModel.TrimError) == .notPlaying
                                    ? L("expert.match.help.stopped") : L("expert.match.error.signal"))
            }
        case .readPresets, .readSources: break
        case .loadPreset(let name): run { try viewModel.loadPreset(pluginID: plugin, name: name) }
        case .savePreset(let name): run { try viewModel.savePreset(pluginID: plugin, name: name) }
        case .savePresetAs: comeForward(); savePresetAs(suggested: presetStatus?.name)
        case .deletePreset(let name): comeForward(); confirmDelete(name)
        case .currentAsDefault: run { try viewModel.setCurrentStateAsDefault(pluginID: plugin) }
        case .restoreDefault: run { try viewModel.restoreDefaultState(pluginID: plugin) }
        case .clearDefault: run { try viewModel.setDefaultPreset(pluginID: plugin, name: nil) }
        case .revealPresets: revealPresets()
        case .pickSource: if let host { viewModel.beginSidechainPick(host: host, plugin: plugin) }
        case .setSource(let id): if let host { try? viewModel.setSidechain(host: host, plugin: plugin, source: id) }
        }
    }

    private func comeForward() { if fromAway, viewModel.hasInterface { NSApp.activate(ignoringOtherApps: true) } }

    // MARK: The presets' questions

    private func run(_ f: () throws -> Void) {
        do { try f() } catch {
            comeForward()
            viewModel.notify(L("preset.error.title"), String(describing: error))
        }
    }

    private func savePresetAs(suggested: String?) {
        guard viewModel.hasInterface else { return }
        let pluginName = viewModel.presetTarget(plugin)?.plugin.name ?? ""
        let alert = NSAlert()
        alert.messageText = L("preset.saveAs.title")
        alert.informativeText = L("preset.saveAs.message", pluginName)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        field.stringValue = suggested ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: L("preset.saveAs.ok"))
        alert.addButton(withTitle: L("common.cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let name = PluginPresetLibrary.normalisedName(field.stringValue) else { return }
        if viewModel.presets(for: plugin).contains(where: {
            PluginPresetLibrary.fileStem($0.name).lowercased() == PluginPresetLibrary.fileStem(name).lowercased()
        }) {
            let ask = NSAlert()
            ask.messageText = L("preset.saveAs.replace", name)
            ask.addButton(withTitle: L("preset.saveAs.replaceOk"))
            ask.addButton(withTitle: L("common.cancel"))
            guard ask.runModal() == .alertFirstButtonReturn else { return }
        }
        run { try viewModel.savePreset(pluginID: plugin, name: name) }
    }

    private func confirmDelete(_ name: String) {
        guard viewModel.hasInterface else { return }
        let alert = NSAlert()
        alert.messageText = L("preset.delete.title", name)
        alert.informativeText = L("preset.delete.message")
        alert.addButton(withTitle: L("preset.delete.ok"))
        alert.addButton(withTitle: L("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run {
            try viewModel.deletePreset(pluginID: plugin, name: name)
            viewModel.pluginPresetStatus[plugin] = nil
        }
    }

    /// The type's folder in the library (made if it does not exist yet, so the Finder has something to show).
    private func revealPresets() {
        guard viewModel.hasInterface, let t = viewModel.presetTarget(plugin) else { return }
        let dir = PluginPresetLibrary.shared.folder(for: viewModel.presetKey(of: t.plugin), pluginName: t.plugin.name)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }
}

// MARK: - From one process to the other

/// All the controls show, as it goes from the app to the host.
nonisolated struct EditorChromeState: Codable, Equatable {
    var language = ""
    var isLocked = false
    var isOn: Bool?
    var presetStatus: PluginPresetStatus?
    var presets = EditorPresetList()
    var trims = EditorTrims()
    var compensation: Float = 0
    var sidechain: EditorSidechain?
    /// Only after a `readSources`, counted by `sourcesRead`.
    var sources: [TreePickerSection] = []
    var sourcesRead = 0
    var isPlaying = false
}

/// The app's end: follows the model for as long as an isolated plugin's window is open, and does what its controls ask.
@MainActor
final class EditorChromeRelay {
    private let chrome: LocalEditorChrome
    private let send: (Data) -> Void
    private var state = EditorChromeState(), sent: EditorChromeState?
    private var timer: Timer?, stale = false, open = true

    init(viewModel: EditViewModel, plugin: UUID, host: UUID, send: @escaping (Data) -> Void) {
        chrome = LocalEditorChrome(viewModel, plugin: plugin, host: host, fromAway: true)
        self.send = send
        state.language = Localization.current
    }

    /// The state the window is born with.
    func start() -> Data {
        state.presets = chrome.presets
        read()
        sent = state
        chrome.shown(true)
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.chrome.tick()
                self.state.isPlaying = self.chrome.isPlaying
                self.push()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        return (try? JSONEncoder().encode(state)) ?? Data()
    }

    func stop() {
        guard open else { return }
        open = false
        timer?.invalidate(); timer = nil
        chrome.shown(false)
    }

    func heard(_ data: Data) {
        guard open, let action = try? JSONDecoder().decode(EditorChromeAction.self, from: data) else { return }
        chrome.act(action)
        switch action {
        case .readPresets, .savePreset, .savePresetAs, .deletePreset, .currentAsDefault, .clearDefault: state.presets = chrome.presets
        case .readSources: state.sources = chrome.sources; state.sourcesRead += 1
        default: break
        }
        push()
    }

    /// Reads what is observed, and is told the next time any of it moves.
    private func read() {
        withPerceptionTracking {
            state.isLocked = chrome.isLocked
            state.isOn = chrome.isOn
            state.presetStatus = chrome.presetStatus
            state.trims = chrome.trims
            state.compensation = chrome.compensation
            state.sidechain = chrome.sidechain
        } onChange: { [weak self] in
            // Before the write, and once: read again at the end of the gesture's own turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.open else { return }
                    self.read(); self.push()
                }
            }
        }
    }

    private func push() {
        guard open, state != sent, let data = try? JSONEncoder().encode(state) else { return }
        sent = state
        send(data)
    }
}

/// The host's end.
@MainActor
@Perceptible
final class HostedEditorChrome: EditorChrome {
    private(set) var state = EditorChromeState()
    @PerceptionIgnored private let key: String
    @PerceptionIgnored private var waiting: [() -> Void] = []

    init(key: String) { self.key = key }

    func heard(_ data: Data) {
        guard let next = try? JSONDecoder().decode(EditorChromeState.self, from: data), next != state else { return }
        let answered = next.sourcesRead != state.sourcesRead
        Localization.use(next.language)
        state = next
        if answered { let all = waiting; waiting = []; all.forEach { $0() } }
    }

    var isLocked: Bool { state.isLocked }
    var isOn: Bool? { state.isOn }
    var presetStatus: PluginPresetStatus? { state.presetStatus }
    var presets: EditorPresetList { state.presets }
    var trims: EditorTrims { state.trims }
    var compensation: Float { state.compensation }
    var sidechain: EditorSidechain? { state.sidechain }
    var sources: [TreePickerSection] { state.sources }
    var isPlaying: Bool { state.isPlaying }
    var needsTick: Bool { false }
    func tick() {}
    func shown(_ on: Bool) {}
    func readSources(_ then: @escaping () -> Void) { waiting.append(then); act(.readSources) }

    func act(_ action: EditorChromeAction) {
        guard let data = try? JSONEncoder().encode(action) else { return }
        // The app may have to come to the front for it (a question, a click to make on the timeline): it cannot unless we let it.
        if #available(macOS 14.0, *), let app = NSRunningApplication(processIdentifier: getppid()) { NSApp.yieldActivation(to: app) }
        objPluginHostSay(key, data)
    }
}

/// What a host process puts around the plugins' windows (@see RustEngine/OBJRustPluginHost.h). Called before it runs.
@MainActor
enum PluginHostControls {
    private static var open: [String: HostedEditorChrome] = [:]

    static func install() {
        objSetPluginHostControls({ key, place in
            MainActor.assumeIsolated {
                guard let chrome = open[key] else { return nil }
                switch place {
                case .leading:  return EditorTitleButtons.hosted(chrome)
                case .trailing: return PluginPresetMenu.titleBarView(chrome)
                case .under:    return PluginExpertBar.bandView(chrome)
                @unknown default: return nil
                }
            }
        }, { key, state in
            MainActor.assumeIsolated {
                let chrome = open[key] ?? HostedEditorChrome(key: key)
                open[key] = chrome
                chrome.heard(state)
            }
        }, { key in MainActor.assumeIsolated { open[key] = nil } })
    }
}

/// A click on these controls does what it says even when the window was not the key one, nor the app in front: the plugin's
/// own view already takes that first click, and SwiftUI throws it away (@see FirstClickThrough).
final class EditorChromeHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension View {
    /// For the JUCE window, dark whatever the app's appearance.
    @MainActor func inEditorWindow(size: NSSize) -> NSView {
        let view = EditorChromeHostingView(rootView: environment(\.colorScheme, .dark))
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(origin: .zero, size: size)
        return view
    }
}
