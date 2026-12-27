import Foundation

/// Why a recording did not start, in the user's language. The reasons stay English codes inside the app and over the
/// API (`rec.start` answers them as they are); only the hand's notice translates them, here. A reason not listed is an
/// internal one: it is shown inside a translated sentence rather than dropped.
enum RecordFailure {
    static func localized(_ why: String) -> String {
        known(why) ?? L("transport.record.failed.internal", why)
    }

    /// False for an internal error.
    static func isKnown(_ why: String) -> Bool { known(why) != nil }

    private static func known(_ why: String) -> String? {
        switch why {
        case "a project is loading": return L("transport.record.failed.loading")
        case "already recording": return L("transport.record.failed.already")
        case "no zone is armed": return L("transport.record.failed.noZone")
        case "the project has not been saved: there is no folder for the takes":
            return L("transport.record.failed.unsaved")
        case "the MIDI input of a zone is not there": return L("transport.record.failed.midiInput")
        case "the input of the armed zone is not there": return L("transport.record.failed.absentInput")
        case "the card locked to the project is not there": return L("audio.lock.play.refused", AudioLockKeeper.shared.awaitedOutput ?? "")
        case "the input card locked to the project is not there": return L("audio.lock.input.refused", AudioLockKeeper.shared.awaitedInput ?? "")
        case "the disk is full": return L("transport.record.failed.diskFull")
        case "the inputs are closed": return L("transport.record.failed.inputsClosed")
        default: return nil
        }
    }
}
