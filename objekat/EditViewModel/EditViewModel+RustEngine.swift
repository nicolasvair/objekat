import Foundation
import Perception

// The Rust engine knows no gesture: it receives the document and finds what changed by itself
// (docs/branchement_moteur_rust.md). Here the main thread only PHOTOGRAPHS the document (value types: a copy on
// write); writing it, reading it back and turning it into a graph happen on `RustDocumentFeed.queue`.
// No gesture calls this: the model is OBSERVED, whole, so a gesture written tomorrow is heard too.

/// The one document waiting to be read: a newer photograph replaces it, a drag never queues up.
private final class RustDocumentFeed: @unchecked Sendable {
    static let shared = RustDocumentFeed()
    private let queue = DispatchQueue(label: "objekat.rust.document", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting: (doc: ProjectDocument, folder: String)?

    func post(_ doc: ProjectDocument, folder: String, to rust: OBJRustEngine) {
        lock.lock(); let busy = waiting != nil; waiting = (doc, folder); lock.unlock()
        if busy { return }
        queue.async { [self] in
            lock.lock(); let next = waiting; waiting = nil; lock.unlock()
            guard let next else { return }
            do { rust.openDocument(try JSONEncoder().encode(next.doc), folder: next.folder) }
            catch { NSLog("[RUST] document non écrit : \(error)") }
        }
    }
}

extension EditViewModel {

    /// Hands the current document over, and listens for its next change. Does nothing under the usual engine.
    func sendDocumentToRustEngine() {
        guard let rust = OBJRustEngine.current() else { return }
        rustWatch &+= 1                       // the previous watch is over: one at a time
        let mine = rustWatch
        rust.onNeedsDocument = { [weak self] in MainActor.assumeIsolated { guard let self, !self.isLoadingProject else { return }; self.sendDocumentToRustEngine() } }
        // Read BEFORE the watch is laid. The plugins' states stay where they are: the engine's instances hold them.
        photographingForRust = true
        defer { photographingForRust = false }
        let doc = projectDocument(items: items, consolidateDefinitions: Array(consolidateDefinitions.values))
        // The paths are absolute in memory: the folder only serves a project that kept relative ones.
        RustDocumentFeed.shared.post(doc, folder: projectURL?.deletingLastPathComponent().path ?? NSTemporaryDirectory(), to: rust)
        withPerceptionTracking {
            _ = (items, stems, tempo, timeSigNumerator, timeSigDenominator)
            _ = (consolidateDefinitions, fxLinks, recordInputs)
        } onChange: { [weak self] in
            // Called BEFORE the write, and once: the photograph waits for the end of the gesture's own turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.rustWatch == mine, !self.isLoadingProject else { return }   // a load hands its document over at its end
                    self.sendDocumentToRustEngine()
                }
            }
        }
    }
}
