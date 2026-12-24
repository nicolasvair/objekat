import Foundation

// The Rust engine knows no gesture: it receives the document and finds what changed by itself
// (docs/branchement_moteur_rust.md). Here the main thread only PHOTOGRAPHS the document (value types: a copy on
// write); writing it, reading it back and turning it into a graph happen on `queue`, in order.
extension EditViewModel {

    private static let rustDocumentQueue = DispatchQueue(label: "objekat.rust.document", qos: .userInitiated)

    /// Hands the current document over. Does nothing under the usual engine.
    func sendDocumentToRustEngine() {
        guard let rust = OBJRustEngine.current() else { return }
        let doc = projectDocument(items: items, consolidateDefinitions: Array(consolidateDefinitions.values))
        // The paths are absolute in memory: the folder only serves a project that kept relative ones.
        let folder = projectURL?.deletingLastPathComponent().path ?? NSTemporaryDirectory()
        Self.rustDocumentQueue.async {
            do { rust.openDocument(try JSONEncoder().encode(doc), folder: folder) }
            catch { NSLog("[RUST] document non écrit : \(error)") }
        }
    }
}
