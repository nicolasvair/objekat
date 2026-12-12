import Foundation

// MARK: - Portable paths (a project folder has to be movable)
//
// A `.clip` carries a file path. Two clearly distinct natures:
//   • an EXTERNAL file (sound library, Finder): it lives outside the project folder → an ABSOLUTE
//     path, the only way to find it again, and moving the project does not concern it;
//   • an INTERNAL file (`samples/consolidate/` for consolidated-object waves — `samples/objects/`
//     for a project predating that name, read for ever — `samples/sources/` for a capsule's
//     embedded sources): it travels WITH the project → we record a path RELATIVE to the project
//     folder, otherwise moving (or renaming) the folder breaks the link.
//
// The conversion happens at the write/read boundaries — the `.json` version file
// and the `*_objectstate.json` sidecars — never in memory: the live model, the engine and the
// waveform cache go on handling absolute paths.
//
// The `.wfc` caches have nothing to rewrite: they are named after the file name alone and
// validated on (size, mtime), which a move preserves.
enum ProjectPaths {

    /// The project folder's sub-folders that host audio, in search order. `consolidate` wins a
    /// collision (cas E18); `objects` is the legacy folder, still read (cas E1, never migrated).
    private static let audioSubfolders = ConsolidateFolders.audioSubfolders

    // MARK: Writing

    /// The path as it gets recorded: relative if the file lives in the project folder,
    /// absolute otherwise (an external file).
    static func portable(_ path: String, projectFolder: URL) -> String {
        guard !path.isEmpty else { return path }
        let base = projectFolder.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        guard full.hasPrefix(prefix) else { return path }
        return String(full.dropFirst(prefix.count))
    }

    // MARK: Reading

    /// The path as it gets used in memory: always absolute.
    ///
    /// - relative ⇒ resolved inside the current project folder (folder moved: the link follows);
    /// - absolute but going through a project audio folder (`samples/objects|sources/…`) ⇒ if THIS
    ///   project has the file at the same relative place, that is the one that counts. This is what
    ///   catches up projects saved before portability, whether they were moved
    ///   (the old path no longer points at anything) or duplicated (the old path still exists,
    ///   but names the OTHER project's wave — the one next door is the right one);
    /// - otherwise ⇒ unchanged (an external source).
    static func resolved(_ path: String, projectFolder: URL) -> String {
        guard !path.isEmpty else { return path }
        if !path.hasPrefix("/") {
            let direct = projectFolder.appendingPathComponent(path).standardizedFileURL
            // Cas E2/E16: a path recorded as `samples/objects/x.wav` (the legacy folder) whose file
            // is not there any more, but IS under `samples/consolidate/x.wav` — a definition
            // re-baked since the session was last written, whose relative path was not itself
            // rewritten anywhere else. Only tried when the direct path misses.
            if !FileManager.default.fileExists(atPath: direct.path),
               let swapped = ConsolidateFolders.swappedToConsolidate(path) {
                let swappedURL = projectFolder.appendingPathComponent(swapped).standardizedFileURL
                if FileManager.default.fileExists(atPath: swappedURL.path) { return swappedURL.path }
            }
            return direct.path
        }
        if let suffix = audioSuffix(of: path) {
            let local = projectFolder.appendingPathComponent(suffix).standardizedFileURL
            if FileManager.default.fileExists(atPath: local.path) { return local.path }
            // The same repli, for an ABSOLUTE path going through another project's
            // `samples/objects/…` (cas E16: a project duplicated in the Finder).
            if let swapped = ConsolidateFolders.swappedToConsolidate(suffix) {
                let swappedLocal = projectFolder.appendingPathComponent(swapped).standardizedFileURL
                if FileManager.default.fileExists(atPath: swappedLocal.path) { return swappedLocal.path }
            }
        }
        return path
    }

    /// "/old/project/samples/objects/x.wav" → "samples/objects/x.wav". nil if the path goes
    /// through no project audio folder. The LAST occurrence is the one kept (a project filed
    /// inside a folder named `samples` must not skew the cut).
    private static func audioSuffix(of path: String) -> String? {
        let comps = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        guard comps.count >= 3 else { return nil }
        for i in stride(from: comps.count - 3, through: 0, by: -1) where comps[i] == "samples" {
            let leaf = comps[i + 1]
            guard audioSubfolders.contains("samples/\(leaf)") else { continue }
            return comps[i...].joined(separator: "/")
        }
        return nil
    }

    // MARK: Walking

    /// Applies `transform` to the path of every `.clip` in the sub-tree (recursive over groups).
    static func rewritingClipPaths(_ o: SoundObject,
                                   _ transform: (String) -> String) -> SoundObject {
        var n = o
        switch o.kind {
        case .clip(let fp, let so, let fd, let sr, let rev):
            n.kind = .clip(filePath: transform(fp), sourceOffset: so, fileDuration: fd,
                           speedRatio: sr, isReversed: rev)
        case .group(let children, let isExpanded):
            n.kind = .group(children: children.map { rewritingClipPaths($0, transform) },
                            isExpanded: isExpanded)
        case .aux, .midiClip:
            break
        }
        // A LUT effect's `.cube` file travels like a sound (format 49): relative when it lives in the folder.
        if !o.videoEffects.isEmpty { n.videoEffects = rewritingLUTPaths(o.videoEffects, transform) }
        return n
    }

    static func rewritingLUTPaths(_ chain: [VideoEffect], _ transform: (String) -> String) -> [VideoEffect] {
        chain.map { e in
            var n = e.mappingChildSeries { rewritingLUTPaths($0, transform) }
            if let p = n.lut?.path { n.lut?.path = transform(p) }
            return n
        }
    }

    /// Every `.cube` path a sub-tree's image effects read (recursive over groups and blocks).
    static func lutPaths(_ o: SoundObject) -> [String] {
        var out = VideoEffect.leaves(o.videoEffects).compactMap { $0.lut?.path }
        if case .group(let children, _) = o.kind { out += children.flatMap(lutPaths) }
        return out
    }
}
