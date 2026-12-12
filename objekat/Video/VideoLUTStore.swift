import Foundation

// MARK: - The tables the « LUT » effect draws with
//
// A built-in look is made into a cube once; a `.cube` file is read once per path and modification date (a
// file rewritten on disk is read again at the next frame). Read from the render thread and the main thread
// alike: one lock. A file that cannot be read is remembered as a failure (with its reason, for the editor),
// so the render does not try again at every frame.

nonisolated final class VideoLUTStore: @unchecked Sendable {
    static let shared = VideoLUTStore()

    /// CoreImage's ceiling for a colour cube.
    static let maxCube = 64

    /// A table ready for `CIColorCube`.
    struct Prepared: @unchecked Sendable {
        let size: Int
        let data: Data
        let domainMin: [Float]
        let domainMax: [Float]
    }

    private enum Entry { case ok(Prepared), failed(String) }
    private var entries: [String: (stamp: Date?, entry: Entry)] = [:]
    private let lock = NSLock()

    /// The prepared table of `ref`, nil when none can be had (no table chosen, a file missing or unreadable).
    func prepared(_ ref: VideoLUTRef?) -> Prepared? {
        guard let ref, let key = Self.key(ref) else { return nil }
        let stamp = ref.path.flatMap { Self.modificationDate($0) }
        lock.lock()
        if let hit = entries[key], hit.stamp == stamp {
            lock.unlock()
            if case .ok(let p) = hit.entry { return p }
            return nil
        }
        lock.unlock()
        let entry = Self.load(ref)
        lock.lock(); entries[key] = (stamp, entry); lock.unlock()
        if case .ok(let p) = entry { return p }
        return nil
    }

    /// Why `ref` draws nothing, nil when it draws (or names nothing).
    func failure(_ ref: VideoLUTRef?) -> String? {
        guard let ref, let key = Self.key(ref) else { return nil }
        _ = prepared(ref)
        lock.lock(); defer { lock.unlock() }
        if case .failed(let why)? = entries[key]?.entry { return why }
        return nil
    }

    /// Reads a `.cube` file, for a check before it is chosen. nil = fine.
    static func validate(_ url: URL) -> String? {
        do { _ = try VideoCubeParser.parse(try String(contentsOf: url, encoding: .utf8)); return nil }
        catch let f as VideoCubeParser.Failure { return f.reason }
        catch { return error.localizedDescription }
    }

    private static func key(_ ref: VideoLUTRef) -> String? {
        if let b = ref.builtin { return "builtin:" + b }
        if let p = ref.path { return "file:" + p }
        return nil
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private static func load(_ ref: VideoLUTRef) -> Entry {
        let cube: VideoLUTCube
        if let b = ref.builtin {
            guard let look = VideoLUTLook(rawValue: b) else { return .failed("unknown look \(b)") }
            cube = look.cube()
        } else if let p = ref.path {
            guard FileManager.default.fileExists(atPath: p) else { return .failed("missing file") }
            do { cube = try VideoCubeParser.parse(try String(contentsOfFile: p, encoding: .utf8)) }
            catch let f as VideoCubeParser.Failure { return .failed(f.reason) }
            catch { return .failed(error.localizedDescription) }
        } else {
            return .failed("no table")
        }
        let fit = cube.size > maxCube ? cube.resampled(to: maxCube) : cube
        return .ok(Prepared(size: fit.size, data: fit.rgbaData, domainMin: fit.domainMin, domainMax: fit.domainMax))
    }
}
