import AppKit
import Foundation

// MARK: - What becomes of the plugins of a copy (M-LIE-04, I-LIE-10)
//
// Cutting, duplicating, ⌥-dragging or pasting an object that has plugins asks: link, copy, or nothing. ONE question per
// gesture, before anything is touched. The answer lives on the view model for the length of the gesture, and
// `copiedPlugins(of:)` — the one door of every copied chain — reads it.
//
// What is not a copy the hand asked for LINKS without a word: an object laid over another that it cuts in two, a blank
// opened through an object, a time zone carried away. A command of the API answers with `copied_plugins`, and links
// without it. When another question comes with the same gesture (« Réunir », « Qui garde le lien ? »), this one is a
// line of ITS window (@see `CopiedPluginsAccessory`).

enum CopiedPluginsChoice: String, CaseIterable {
    /// One bin shared by the original and the copy.
    case link
    /// Plugins of its own, with the same settings; an FX link already there stays shared.
    case copy
    /// No plugin, no FX link. Its gain stages stay: they are its level.
    case none

    var title: String {
        switch self {
        case .link: return L("copiedPlugins.link")
        case .copy: return L("copiedPlugins.copy")
        case .none: return L("copiedPlugins.none")
        }
    }
}

/// The answer a gesture holds; nil = still to be asked (@see `settleCopiedPlugins`).
final class CopiedPluginsGesture {
    var choice: CopiedPluginsChoice?
    init(_ choice: CopiedPluginsChoice?) { self.choice = choice }
}

extension EditViewModel {

    /// The parameter by which a command answers.
    static let copiedPluginsParameter = "copied_plugins"

    /// Runs `body` as ONE gesture that copies `objects`. The body calls `settleCopiedPlugins()` before it touches
    /// anything, and gives up when that says no. Nested in another gesture, it only runs `body`.
    func copyingPlugins<T>(of objects: @autoclosure () -> [SoundObject], _ body: () -> T) -> T {
        guard copiedPluginsGesture == nil else { return body() }
        copiedPluginsGesture = CopiedPluginsGesture(copiedPluginsAnswer(for: objects))
        defer { copiedPluginsGesture = nil }
        return body()
    }

    /// The copies made in `body` are not the ones the hand asked for: they link.
    func linkingCopies<T>(_ body: () -> T) -> T {
        guard let held = copiedPluginsGesture else { return body() }
        copiedPluginsGesture = CopiedPluginsGesture(.link)
        defer { copiedPluginsGesture = held }
        return body()
    }

    /// The answer known without asking: the command's, or link when nobody is there; link when there is nothing to choose
    /// about; the one the hand asked to keep. nil = ask.
    private func copiedPluginsAnswer(for objects: () -> [SoundObject]) -> CopiedPluginsChoice? {
        if let command = CommandQuestion.current {
            guard case .string(let s)? = command.params[Self.copiedPluginsParameter] else { return .link }
            return CopiedPluginsChoice(rawValue: s) ?? .link
        }
        guard hasInterface, dialogPolicy == .ask, objects().contains(where: Self.hasPluginsToCopy) else { return .link }
        return ObjekatPreferences.shared.copiedPlugins
    }

    /// A plugin outside every FX link, in the object or in what it holds. A gain stage is not a plugin.
    static func hasPluginsToCopy(_ o: SoundObject) -> Bool {
        if let block = o.instrumentBlock, block.childSeries.contains(where: { $0.contains { !$0.isGainStage && !$0.isSendMarker } }) { return true }
        if o.plugins.contains(where: { ($0.rack != nil && !$0.isInstrumentBlock) || (!$0.isContainer && !$0.isGainStage) }) { return true }
        if case .group(let children, _) = o.kind { return children.contains(where: hasPluginsToCopy) }
        return false
    }

    /// Asks if the gesture still has no answer. False = the hand cancelled: touch nothing.
    func settleCopiedPlugins() -> Bool {
        guard let gesture = copiedPluginsGesture, gesture.choice == nil else { return true }
        let alert = NSAlert()
        alert.messageText = L("copiedPlugins.title")
        alert.informativeText = L("copiedPlugins.info")
        alert.alertStyle = .informational
        for choice in CopiedPluginsChoice.allCases { alert.addButton(withTitle: choice.title) }
        let cancel = alert.addButton(withTitle: L("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("copiedPlugins.remember")
        Diag.log(.dlg, "question affichée : plugins de la copie")
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard CopiedPluginsChoice.allCases.indices.contains(index) else {
            Diag.log(.dlg, "réponse : annuler")
            return false
        }
        answerCopiedPlugins(CopiedPluginsChoice.allCases[index], remember: alert.suppressionButton?.state == .on)
        return true
    }

    fileprivate func answerCopiedPlugins(_ choice: CopiedPluginsChoice, remember: Bool) {
        Diag.log(.dlg, "réponse : \(choice.rawValue)\(remember ? " (retenue)" : "")")
        copiedPluginsGesture?.choice = choice
        if remember { ObjekatPreferences.shared.copiedPlugins = choice }
    }

    /// For the window of another question of the same gesture: this one's line, nil when it is not to be asked.
    func copiedPluginsAccessory() -> CopiedPluginsAccessory? {
        guard let gesture = copiedPluginsGesture, gesture.choice == nil else { return nil }
        return CopiedPluginsAccessory(self)
    }

    /// The chain of a copy that takes « nothing »: its gain stages, its sends' places, and the instruments' branches (bare too).
    static func chainWithoutPlugins(_ plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.filter { $0.isSendMarker || $0.isGainStage || $0.isInstrumentBlock }
            .map { $0.isInstrumentBlock ? $0.mappingChildSeries(chainWithoutPlugins) : $0 }
    }
}

/// The question as a line in another alert: a choice, and « don't ask again ».
@MainActor
final class CopiedPluginsAccessory {
    private weak var viewModel: EditViewModel?
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let remember = NSButton(checkboxWithTitle: L("copiedPlugins.remember"), target: nil, action: nil)
    let view: NSView

    init(_ viewModel: EditViewModel) {
        self.viewModel = viewModel
        for choice in CopiedPluginsChoice.allCases { popup.addItem(withTitle: choice.title) }
        let stack = NSStackView(views: [NSTextField(labelWithString: L("copiedPlugins.title")), popup, remember])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        view = stack
    }

    /// The other question was answered (not cancelled): so is this one.
    func accept() {
        let i = popup.indexOfSelectedItem.clamped(to: 0...(CopiedPluginsChoice.allCases.count - 1))
        viewModel?.answerCopiedPlugins(CopiedPluginsChoice.allCases[i], remember: remember.state == .on)
    }
}
