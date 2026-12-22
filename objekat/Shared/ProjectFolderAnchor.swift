import Foundation
import Darwin

/// A hold on a project's FOLDER itself, not on its path: an `O_EVTONLY` descriptor, which the kernel
/// keeps pointing at the same directory however it is renamed or moved on its volume (that mode never
/// keeps a volume from being ejected). It is what lets a project follow its folder instead of writing
/// a second one at the old place. A move to ANOTHER volume is a copy followed by a deletion: nothing
/// ties the copy to the original, and the folder reads as gone.
/// @see EditViewModel+ProjectFolder
nonisolated final class ProjectFolderAnchor: @unchecked Sendable {
    enum Location: Equatable {
        /// The folder is where `folder` says (whatever the spelling: a symlink, another case).
        case here
        case moved(URL)
        /// Deleted, in the Trash, or on a volume that is gone.
        case gone
    }

    private let descriptor: Int32
    /// The folder's real path when it was anchored: files may be named through it rather than through
    /// the spelling the project was opened with (`/private/tmp` for `/tmp`).
    let originalPath: String

    private static let lock = NSLock()
    nonisolated(unsafe) private static var descriptors = Set<Int32>()
    /// The descriptors held right now, for whoever counts what still uses a volume (@see OpenFileProbe).
    static var heldDescriptors: Set<Int32> { lock.withLock { descriptors } }

    init?(folder: URL) {
        let fd = open(folder.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, let path = Self.path(of: fd) else {
            close(fd)
            return nil
        }
        descriptor = fd
        originalPath = path
        Self.lock.withLock { _ = Self.descriptors.insert(fd) }
    }

    deinit {
        // Out of the set BEFORE the number can be handed to another file.
        Self.lock.withLock { _ = Self.descriptors.remove(descriptor) }
        close(descriptor)
    }

    /// Where the folder is now, for a project that believes it at `folder`.
    func locate(from folder: URL) -> Location {
        if isAt(folder.path) { return .here }
        guard let path = Self.path(of: descriptor), isAt(path) else { return .gone }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        if url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) { return .gone }
        return .moved(url)
    }

    private func isAt(_ path: String) -> Bool {
        var held = stat(), found = stat()
        return fstat(descriptor, &held) == 0 && stat(path, &found) == 0
            && held.st_dev == found.st_dev && held.st_ino == found.st_ino
    }

    private static func path(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
    }
}

/// A project folder that went from one place to another: the rewriting of every path that names
/// something inside it.
nonisolated struct FolderMove: Equatable {
    /// The spellings the old folder may have been named with.
    let old: [String]
    let new: URL

    init(from folder: URL, originalPath: String, to new: URL) {
        var spellings: [String] = []
        for path in [folder.path, folder.standardizedFileURL.path, originalPath] {
            for p in [path, path.hasPrefix("/private/") ? String(path.dropFirst(8)) : "/private" + path]
            where !spellings.contains(p) { spellings.append(p) }
        }
        old = spellings
        self.new = new
    }

    /// The path after the move, or nil if it names nothing inside the folder. On a COMPONENT boundary.
    func moved(_ path: String) -> String? {
        for prefix in old {
            if path == prefix { return new.path }
            if path.hasPrefix(prefix + "/") { return new.path + path.dropFirst(prefix.count) }
        }
        return nil
    }

    func rewriting(_ path: String) -> String { moved(path) ?? path }

    func rewriting(_ url: URL) -> URL {
        moved(url.path).map { URL(fileURLWithPath: $0, isDirectory: url.hasDirectoryPath) } ?? url
    }
}
