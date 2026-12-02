import Foundation

extension EditViewModel {

    // MARK: - Conversions at the edge of the project's I/O

    /// Items ready to be written into a version file laid down in `folder`.
    func portableItems(_ list: [SoundObject], projectFolder folder: URL) -> [SoundObject] {
        list.map { ProjectPaths.rewritingClipPaths($0) { ProjectPaths.portable($0, projectFolder: folder) } }
    }

    /// Items read back from a version file laid down in `folder`, paths made absolute.
    func resolvedItems(_ list: [SoundObject], projectFolder folder: URL) -> [SoundObject] {
        list.map { ProjectPaths.rewritingClipPaths($0) { ProjectPaths.resolved($0, projectFolder: folder) } }
    }

    // MARK: - Consolidated sidecars

    /// Encodes a consolidated object's editable sub-tree, paths made portable. `folder` is the
    /// PROJECT folder (not `samples/objects/`): the relative-path convention is the same
    /// as in the version file.
    ///
    /// The automation laid on the sub-tree's ROOT is SHARED OUT along the way: what the render
    /// bakes in stays, what belongs to the instance goes — @see
    /// `SoundObject.asConsolidateDefinition`, which carries the rule. It is applied here because this
    /// is the ONE WAY THROUGH for every sidecar write (creation, closing an edit,
    /// a headless re-bake, saving a copy): a single site to hold, instead of a definition
    /// that would leave carrying an instance's automation as soon as one more write path
    /// was added. Idempotent: re-encoding an already read sidecar removes nothing more.
    ///
    /// `rootIsContent`: which writer. TRUE for a definition that follows the format-26 rule (the root is
    /// entirely content: its fader, window, fades, loop and ALL its curves stay —
    /// @see `SoundObject.asContentRootDefinition`), FALSE for the old rule, where the root is the
    /// instance's layer (`asConsolidateDefinition`). A sidecar must be re-encoded with the rule of
    /// the definition it belongs to: a copy of the project (which reads then writes every sidecar back)
    /// passes the definition's own flag, and never converts one rule into the other by accident.
    func encodedConsolidateSidecar(_ subtree: SoundObject, rootIsContent: Bool = false,
                                   projectFolder folder: URL?) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let frozen = freezingFXBlocks(in: subtree)
        let definition = rootIsContent ? frozen.asContentRootDefinition : frozen.asConsolidateDefinition
        guard let folder else { return try enc.encode(definition) }
        return try enc.encode(ProjectPaths.rewritingClipPaths(definition) {
            ProjectPaths.portable($0, projectFolder: folder)
        })
    }

    /// Decodes a sidecar and makes its paths absolute in the CURRENT project.
    func decodedConsolidateSidecar(_ data: Data, projectFolder folder: URL?) throws -> SoundObject {
        var subtree = try JSONDecoder().decode(SoundObject.self, from: data)
        // A sidecar written before format 25 carries trims and frozen FX outputs: the same
        // conversion as the session's (@see LegacyGainMigration).
        LegacyGainMigration.migrate(&subtree)
        // And one written before format 32 may carry the single-instance manual link, which is gone.
        LegacyManualLinkMigration.migrate(&subtree)
        guard let folder else { return subtree }
        return ProjectPaths.rewritingClipPaths(subtree) {
            ProjectPaths.resolved($0, projectFolder: folder)
        }
    }
}
