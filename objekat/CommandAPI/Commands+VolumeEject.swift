import Foundation

// MARK: - Ejecting a volume (test door)

/// `debug.volume_eject_state` — what OBJEKAT let go of when a volume was ejected, and what waits to come back.
/// A Debug-only reading door for `tools/scenario_volume_eject.py`: nothing here changes anything.
/// @see EditViewModel+VolumeEject
extension CommandRegistry {

    func registerVolumeEjectCommands() {
        #if DEBUG
        register("debug.volume_eject_state",
                 summary: """
                 DEBUG, read-only. What the eject bookkeeping holds for `volume` (its mount point, e.g. \
                 `/Volumes/NAME`): `released` (ids of the objects OBJEKAT let go of — ghosts a remount relaunches), \
                 `silenced` (let go of and NOT relaunchable: ARA, instance of a consolidated object — silent until the \
                 project is reopened), `pending_restore` (paths recovered by a mount, waiting for a good moment: the \
                 transport stopped, no load / export / bake), `open_files` (file descriptors this process holds under \
                 the volume right now), `last_approval` (the last DiskArbitration approval: `volume`, `decision` = \
                 `nothing_to_do` | `refused` | `released`, `reason`, `ms`; null before the first). Not present in Release builds.
                 """,
                 params: [ParamSpec("volume", "string", "Mount point of the volume, e.g. /Volumes/NAME.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let volume = try p.string("volume")
            let snapshot = vm.volumeEjectSnapshot(for: volume)
            var last: JSONValue = .null
            if let record = snapshot.last {
                last = .object(["volume": .string(record.volume),
                                "decision": .string(record.decision),
                                "reason": .stringOrNull(record.reason),
                                "ms": .int(record.milliseconds)])
            }
            return .object(["volume": .string(volume),
                            "released": .array(snapshot.released.map { .string($0.uuidString) }),
                            "silenced": .array(snapshot.silenced.map { .string($0.uuidString) }),
                            "pending_restore": .array(snapshot.pendingRestore.map { .string($0) }),
                            "open_files": .int(vm.volumeOpenFileCount(volume)),
                            "last_approval": last])
        }
        #endif
    }
}
