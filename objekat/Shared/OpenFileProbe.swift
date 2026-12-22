import Foundation
import Darwin

/// How many file DESCRIPTORS this process holds open on files under a folder (a volume's mount point,
/// usually). The descriptors only: a memory mapping is not one (`vmmap` sees those) and, since engine
/// patch 0054, nothing outside the boot disk is mapped.
///
/// Pure and stateless — a snapshot of the process's file table through `libproc`, no allocation
/// in a loop, safe from any thread. Used by `EditViewModel.prepareVolumeForUnmount` (to know when the
/// engine has really let go of a volume's files) and by the `debug.volume_eject_state` test command.
nonisolated enum OpenFileProbe {

    /// The paths (vnode descriptors only) this process has open under `prefix`. The comparison is on
    /// a COMPONENT boundary: `/Volumes/A` does not match `/Volumes/AB/x`. The mount point itself
    /// (a directory held open) counts too.
    static func openPaths(under prefix: String) -> [String] {
        let root = prefix.hasSuffix("/") && prefix.count > 1 ? String(prefix.dropLast()) : prefix
        let pid = getpid()
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for the descriptors opened between the two calls.
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = fds.withUnsafeMutableBytes { raw in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
        }
        guard filled > 0 else { return [] }
        // A project folder's anchor keeps no volume from leaving: it is not a file in use.
        let anchors = ProjectFolderAnchor.heldDescriptors
        var found: [String] = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE)
            && !anchors.contains(fd.proc_fd) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            let got = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size)
            guard got == size else { continue }       // closed since the listing, or not readable
            let path = withUnsafePointer(to: &info.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if path == root || path.hasPrefix(root + "/") { found.append(path) }
        }
        return found
    }

    /// `openPaths(under:).count`.
    static func count(under prefix: String) -> Int { openPaths(under: prefix).count }
}
