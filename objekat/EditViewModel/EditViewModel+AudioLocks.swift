import Foundation

// The padlocks of the audio menu (M-AUD-08, I-AUD-09). They belong to the project and mark it modified, outside the undo: a
// ⌘Z must never change the sound card.
extension EditViewModel {

    /// The locks of the document that comes to the front.
    func showAudioLocks(_ locks: AudioLocks) {
        audioLocks = locks
        AudioLockKeeper.shared.apply(locks)
    }

    /// Why nothing can play: the card locked to the project is not there. In the interface's words; nil = it plays.
    var playBlocker: String? {
        AudioLockKeeper.shared.awaitedOutput.map { L("audio.lock.play.refused", $0) }
    }

    /// Closes the padlock on what is in force now, or opens it: the machine's own setting is then given back. nil = done,
    /// otherwise why not.
    func setAudioLock(_ setting: AudioLocks.Setting, _ on: Bool) -> String? {
        if let why = audioCardLock { return why }
        guard audioLocks.holds(setting) != on else { return nil }
        var next = audioLocks
        if on {
            guard next.close(setting, on: AudioLockKeeper.shared.cards()) else { return L("audio.lock.nothing") }
        } else {
            next.open(setting)
        }
        isDirty = true
        showAudioLocks(next)
        return nil
    }
}
