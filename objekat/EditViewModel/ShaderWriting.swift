import Foundation

// MARK: - Writing a shader code (docs/spec/modele/video.md, I-HYD-06, -07, -10)
//
// What stands between the keys and the document. A text is compiled apart (0.1 to 0.2 s, 1 s for a code that
// never ends), once the hand pauses, one at a time, and then laid in the card: the picture follows the
// typing, and the main thread never waits for it. The whole session — from the first change to the moment the
// text loses the keyboard — is ONE undo step, unless another gesture pushed its own in between.

@MainActor
final class ShaderWriting {
    /// The sessions of the windows open now: a save takes the text as it stands (@see flushAll).
    private static var open: [UUID: ShaderWriting] = [:]

    let viewModel: EditViewModel
    let objectID: UUID
    let effectID: UUID

    /// The text typed and not laid yet.
    private var pending: String?
    private var isCompiling = false
    /// The undo step of the session: valid as long as nobody else touched the stack.
    private var step: (pushes: Int, depth: Int, before: String, wasDirty: Bool)?

    /// The hand is ahead of the document.
    var isAhead: Bool { pending != nil }

    /// The hand pauses this long before its text is tried.
    private static let pause: UInt64 = 150_000_000

    init(viewModel: EditViewModel, objectID: UUID, effectID: UUID) {
        self.viewModel = viewModel; self.objectID = objectID; self.effectID = effectID
    }

    private var shader: VideoShader? { viewModel.videoEffect(effectID, of: objectID)?.shader }
    private var code: String? { shader?.code }

    func typed(_ text: String) {
        pending = text
        Self.open[effectID] = self
        guard !isCompiling else { return }
        isCompiling = true
        Task {
            while let text = pending {
                try? await Task.sleep(nanoseconds: Self.pause)
                guard pending == text else { continue }
                if let language = shader?.languageID {
                    _ = await Task.detached(priority: .userInitiated) { ShaderLibrary.shared.program(text, language) }.value
                }
                // Something else was typed meanwhile: that one is next.
                if pending == text { flush() }
            }
            isCompiling = false
        }
    }

    /// Lays the text in the card now, compiling it here if it was not yet.
    func flush() {
        guard let text = pending else { return }
        pending = nil
        guard let before = code, before != text, shader?.reader != nil else { return }
        if !holdsStep {
            let wasDirty = viewModel.isDirty
            viewModel.pushUndo()
            step = (Int(viewModel.undoPushCount), viewModel.undoStack.count, before, wasDirty)
        }
        viewModel.setVideoEffectCode(effectID, of: objectID, text)
    }

    private var holdsStep: Bool {
        step.map { $0.pushes == Int(viewModel.undoPushCount) && $0.depth == viewModel.undoStack.count } ?? false
    }

    /// The text has lost the keyboard: the session is over. One that ends where it began leaves no step.
    func end() {
        flush()
        if holdsStep, let step, code == step.before {
            viewModel.dropUndoPoint()
            viewModel.isDirty = step.wasDirty
        }
        step = nil
        Self.open[effectID] = nil
    }

    static func flushAll() { open.values.forEach { $0.flush() } }
}
