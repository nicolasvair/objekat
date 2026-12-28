import Foundation

/// The audio engine a launch runs on. Read ONCE, when the session is built: the two never run together in one process, so a
/// change of the setting waits for the next launch.
///
/// `--engine=rust` / `--engine=tracktion` wins for that launch and touches no setting; else the setting; else Rust.
nonisolated enum AudioEngineChoice: String, CaseIterable, Sendable {
    case rust, tracktion

    static let defaultsKey = "pref.audioEngine"
    static let standard = AudioEngineChoice.rust

    static func resolve(argument: String?, setting: String?) -> AudioEngineChoice {
        argument.flatMap(AudioEngineChoice.init) ?? setting.flatMap(AudioEngineChoice.init) ?? standard
    }

    /// This process's.
    static let current: AudioEngineChoice = {
        let argument = LaunchArguments.process.engine
        if let argument, AudioEngineChoice(rawValue: argument) == nil { NSLog("[ENGINE] unknown engine '%@': the setting decides", argument) }
        let choice = resolve(argument: argument, setting: UserDefaults.standard.string(forKey: defaultsKey))
        NSLog("[ENGINE] %@", choice.rawValue)
        return choice
    }()
}
