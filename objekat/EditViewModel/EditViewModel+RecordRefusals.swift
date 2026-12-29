import Foundation

// Every refusal of a recording gesture says why (I-MID-15), and a disk that fills up ends the take while what was
// recorded can still be kept.

extension EditViewModel {

    /// Under this much room on the project's disk, a take is ended (or not begun): a file whose header can no longer be
    /// written is a lost one.
    static let recordDiskFloor: Int64 = 50_000_000

    /// Why pressing Record would start nothing; nil when it would. The command API's words (@see `RecordFailure`).
    var recordBlocker: String? {
        let zones = armedRecordZones
        if zones.isEmpty {
            return armedGroupIDs.isEmpty ? "no zone is armed" : "the input of the armed zone is not there"
        }
        if playBlocker != nil { return "the card locked to the project is not there" }
        guard zones.contains(where: { find(id: $0)?.recordMidiInput == nil }) else { return nil }   // MIDI alone: no file
        if AudioLockKeeper.shared.awaitedInput != nil { return "the input card locked to the project is not there" }
        guard projectURL != nil else { return "the project has not been saved: there is no folder for the takes" }
        return recordDiskIsFull ? "the disk is full" : nil
    }

    /// The card, its rate and its buffer stay as they are during a recording (M-AUD-07): the reason, in the interface's words.
    var audioCardLock: String? { isRecording ? L("audio.menu.locked.recording") : nil }

    private var recordDiskIsFull: Bool {
        guard let folder = projectFolder,
              let free = (try? URL(fileURLWithPath: folder.path, isDirectory: true)
                .resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity else { return false }
        return Int64(free) < Self.recordDiskFloor
    }

    /// Looked at every second of a recording that writes files. True when the take has just been ended for it.
    func endRecordingIfDiskIsFull() -> Bool {
        guard recordingZones.contains(where: { $0.ref != nil }) else { return false }
        let now = Date()
        guard now.timeIntervalSince(recordDiskLookedAt) >= 1 else { return false }
        recordDiskLookedAt = now
        guard recordDiskIsFull else { return false }
        Diag.log(.trans, "rec arrêté : disque plein")
        onRecordDiskFull?()
        notify(L("transport.record.diskFull.title"), L("transport.record.diskFull.info"))
        return true
    }

    /// Dropped where a recording zone cannot be: says why.
    func refuseRecordDrop(_ plans: [RecordZonePlanner.Plan]) {
        for case .refuse(let why) in plans {
            let key: String
            switch why {
            case .onObject:            key = "recordDrop.refused.onObject"
            case .notRecordable:       key = "recordDrop.refused.notRecordable"
            case .parentNotRecordable: key = "recordDrop.refused.parentNotRecordable"
            case .overlap:             key = "recordDrop.refused.overlap"
            case .tooShort:            key = "recordDrop.refused.tooShort"
            case .inputGroupOnGroup:   key = "recordDrop.refused.inputGroupOnGroup"
            }
            refuse(L(key))
            return
        }
    }
}
