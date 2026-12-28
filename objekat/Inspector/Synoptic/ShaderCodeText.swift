import SwiftUI
import AppKit

// MARK: - The text of a shader card's window (@see VideoShaderEditor)
//
// An AppKit text: it needs its own undo, a line that can be marked, and an Escape that gives the keyboard back to
// the application (the next one closes the window, as for any editor).

struct ShaderCodeText: NSViewRepresentable {
    let code: String
    let errorLine: Int?
    let writing: ShaderWriting
    let startsInCode: Bool
    /// false = its language is not there: the code is read, not written.
    let isEditable: Bool

    func makeCoordinator() -> ShaderCodeCoordinator { ShaderCodeCoordinator(writing) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ShaderTextView.scrolling()
        if let text = scroll.documentView as? ShaderTextView {
            context.coordinator.adopt(text, code: code)
            text.takesKeyboard = startsInCode
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(code: code, errorLine: errorLine)
        (scroll.documentView as? ShaderTextView)?.isEditable = isEditable
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ShaderCodeCoordinator) { coordinator.leave() }
}

@MainActor
final class ShaderCodeCoordinator: NSObject, NSTextViewDelegate {
    private let writing: ShaderWriting
    private weak var text: ShaderTextView?
    /// The document's code when it was last read here: another one means that someone else changed it.
    private var seen = ""
    private var observers: [NSObjectProtocol] = []

    init(_ writing: ShaderWriting) { self.writing = writing }

    func adopt(_ view: ShaderTextView, code: String) {
        text = view
        view.string = code
        seen = code
        view.delegate = self
        view.onLeave = { [weak self] in self?.writing.end() }
        // A click elsewhere, or the window closed: the text keeps its place in the window but the session is over.
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let window = n.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let window, window === self.text?.window else { return }
                    self.writing.end()
                }
            })
        }
    }

    func leave() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        writing.end()
    }

    func textDidChange(_ notification: Notification) {
        guard let text else { return }
        text.mark(line: nil)
        writing.typed(text.string)
    }

    func show(code: String, errorLine: Int?) {
        guard let text else { return }
        if code != seen {
            seen = code
            // The hand's own text coming back, or an undo and a script, which replace it.
            if text.string != code, !writing.isAhead {
                text.string = code
                text.history.removeAllActions()
            }
        }
        text.mark(line: text.string == code ? errorLine : nil)
    }
}

/// Plain text, in a fixed-width font, with its own undo.
final class ShaderTextView: NSTextView {
    let history = UndoManager()
    /// Called when the text gives the keyboard away.
    var onLeave: () -> Void = {}
    /// Takes the keyboard as soon as it is in a window, once.
    var takesKeyboard = false

    static func scrolling() -> NSScrollView {
        // The layout manager is asked for by name: marking a line goes through it, on every macOS alike.
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = ShaderTextView(frame: .zero, textContainer: container)
        view.retainedStorage = storage
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .textColor
        view.backgroundColor = .textBackgroundColor
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = view
        return scroll
    }

    /// A text view does not hold its storage when it is built from the container.
    private var retainedStorage: NSTextStorage?

    override var undoManager: UndoManager? { history }
    // The Edit menu sends these down the responder chain (@see EditViewModel.performEditMenu).
    @objc func undo(_ sender: Any?) { if history.canUndo { history.undo() } }
    @objc func redo(_ sender: Any?) { if history.canRedo { history.redo() } }

    override func keyDown(with event: NSEvent) {
        // Escape gives the keyboard back; a composition under way (an accent, a Japanese word) keeps it.
        if event.keyCode == 53, !hasMarkedText() { window?.makeFirstResponder(nil); return }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let gone = super.resignFirstResponder()
        if gone { onLeave() }
        return gone
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        let takes = takesKeyboard
        takesKeyboard = false
        // After the window has chosen its own first responder. A card merely looked at leaves the space bar to
        // the transport.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if takes { window.makeFirstResponder(self) } else if window.firstResponder === self { window.makeFirstResponder(nil) }
        }
    }

    /// Lights the line of the mistake, counted from 1; nil = none.
    func mark(line: Int?) {
        guard let layoutManager else { return }
        let s = string as NSString
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: s.length))
        guard let line, let r = Self.range(ofLine: line, in: s) else { return }
        layoutManager.addTemporaryAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.3),
                                            forCharacterRange: r)
    }

    static func range(ofLine line: Int, in s: NSString) -> NSRange? {
        var at = 0, n = 1
        while n < line, at < s.length { at = NSMaxRange(s.lineRange(for: NSRange(location: at, length: 0))); n += 1 }
        guard n == line, at < s.length else { return nil }
        return s.lineRange(for: NSRange(location: at, length: 0))
    }
}
