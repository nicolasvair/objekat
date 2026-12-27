import Foundation
import Perception

/// Puts the audio settings locked to the project in front into force, gives the machine its own back where there is none, and
/// waits for a locked card that is not there (M-AUD-08, M-AUD-09). What to do is `AudioLockRules`'; this only does it.
///
/// ONE per process, like the engine: the machine's settings outlive the tabs. Nothing here is written in the preferences
/// nor in Settings.xml — a project's card is not the machine's choice.
@MainActor
@Perceptible
final class AudioLockKeeper {
    static let shared = AudioLockKeeper()

    /// The locked output card, while it is not there: the project does not play.
    private(set) var awaitedOutput: String?
    /// The locked input card, while it is not there: no other is opened in its place.
    private(set) var awaitedInput: String?
    /// The locked rate or buffer the card does not offer.
    private(set) var unmet: Set<AudioLocks.Setting> = []
    private(set) var locks = AudioLocks()

    @PerceptionIgnored private(set) var machine = AudioMachine()
    @PerceptionIgnored private weak var engine: OBJEngineCore?
    /// The machine's card and buffer were chosen by a script: never remembered (M-AUD-02).
    @PerceptionIgnored private var scriptOutput = false
    @PerceptionIgnored private var scriptBuffer = false
    @PerceptionIgnored private var inputsWereOpen = false
    @PerceptionIgnored private var retries = 0
    @PerceptionIgnored private var settling = false
    /// The card, its rate or its buffer is about to change: the transport stops. Answers whether it was running.
    @PerceptionIgnored var stopTransport: (() -> Bool)?
    /// The locked card went away under the playback (its name).
    @PerceptionIgnored var onCardLost: ((String) -> Void)?
    /// Something said about the locks has changed (the title of the window).
    @PerceptionIgnored var onChange: (() -> Void)?

    private init() {}

    /// Without any audio, a lock is only a line of the file: nothing is opened, nothing is waited for.
    private var active: Bool { engine != nil && !LaunchArguments.process.noAudio }

    func attach(_ engine: OBJEngineCore) { self.engine = engine }

    // MARK: The project in front

    /// The locks of the project that comes to the front, or the padlock just clicked.
    func apply(_ next: AudioLocks) {
        guard active else { locks = next; return }
        machine.learn(from: cards(), under: locks)
        if locks != next { locks = next }
        settle()
    }

    /// The cards of the system have moved. A card that was locked and has gone is waited for; one that was waited for is taken
    /// again. Nothing else: a rate changed elsewhere is followed, not fought.
    func cardsMoved(retrying: Bool = false) {
        guard active, !settling, locks.output != nil || locks.input != nil else { return }
        let now = cards()
        let out = AudioLockRules.awaitedOutput(locks, now), input = AudioLockRules.awaitedInput(locks, now)
        let lost = out != nil && awaitedOutput == nil ? out : nil
        if input != nil, awaitedInput == nil { inputsWereOpen = engine?.audioInputsOpen() ?? false }
        // Plugged, but not open: it came back and did not answer yet.
        let closed = retrying && out == nil && locks.output != nil && now.output == nil
        guard (out != nil) != (awaitedOutput != nil) || (input != nil) != (awaitedInput != nil) || closed else { return }
        let interrupted = lost != nil && stopTransport?() == true
        settle()
        if let lost, interrupted { onCardLost?(lost) }
    }

    private func settle() {
        guard let engine, !settling else { return }
        settling = true
        defer { settling = false }
        engine.setLockedOutputCard(locks.output)
        // Settings.xml keeps what the hand chose: a project's card is not remembered.
        OBJEngineCore.noteCardChosen(byScript: locks.output != nil || scriptOutput, bufferOnly: false)
        OBJEngineCore.noteCardChosen(byScript: locks.output != nil || locks.bufferSize != nil || scriptBuffer, bufferOnly: true)

        var now = cards(), before: AudioLockStep? = nil
        engine.setAwaitedInputCard(AudioLockRules.awaitedInput(locks, now).map { $0.name ?? $0.uid ?? "" })
        while let step = AudioLockRules.next(locks, machine, now), step != before {
            before = step
            Diag.log(.audio, "réglage du projet : \(step)")
            switch step {
            case .close:
                _ = stopTransport?()
                engine.closeOutputCard()
            case .output(let name):
                _ = stopTransport?()
                engine.setOutputDevice(name)
            case .rate(let hz):
                _ = stopTransport?()
                if let card = now.output {
                    if locks.sampleRate == nil { machine.rates[card] = nil }
                    else if machine.rates[card] == nil { machine.rates[card] = now.rate }
                }
                engine.setSampleRate(hz)
            case .buffer(let frames):
                _ = stopTransport?()
                engine.setBufferSize(frames)
            case .input(let uid):
                let why = engine.setInputDevice(uid)
                AudioDeviceStatus.shared.inputAttempt(why)
                if why == nil, uid != nil, inputsWereOpen, !engine.audioInputsOpen() {
                    AudioDeviceStatus.shared.inputAttempt(engine.openAudioInputs())
                }
            }
            now = cards()
        }
        let out = AudioLockRules.awaitedOutput(locks, now)
        // A card that has just come back may refuse to open for a moment: tried again a few times, and waited for meanwhile.
        let refused = out == nil && locks.output != nil && now.output == nil ? locks.output : nil
        if refused != nil, retries < 5 {
            retries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.cardsMoved(retrying: true) }
        } else if refused == nil { retries = 0 }

        let input = AudioLockRules.awaitedInput(locks, now)
        if input == nil { inputsWereOpen = false }
        let name = out ?? refused
        if awaitedOutput != name { awaitedOutput = name }
        let inputName = input.map { $0.name ?? $0.uid ?? "" }
        if awaitedInput != inputName { awaitedInput = inputName }
        let wrong = AudioLockRules.unmet(locks, now)
        if unmet != wrong { unmet = wrong }
        AudioDeviceStatus.shared.refresh()
        AudioDeviceStatus.shared.lockNews(awaitedOutput ?? awaitedInput ?? (wrong.isEmpty ? nil : wrong.map(\.rawValue).sorted().joined()))
        onChange?()
    }

    // MARK: A choice

    /// The card or the buffer is about to be chosen, by the hand or by a script.
    func noteChosen(byScript: Bool, bufferOnly: Bool) {
        if bufferOnly || byScript { scriptBuffer = byScript }
        if !bufferOnly { scriptOutput = byScript }
        OBJEngineCore.noteCardChosen(byScript: byScript, bufferOnly: bufferOnly)
    }

    /// A buffer chosen while the project holds the card: it is the machine's choice all the same.
    func noteBuffer(_ frames: Int) { machine.buffer = frames }

    /// The card a preview plays on: the project's, else the machine's.
    var previewCardUID: String? {
        locks.output.flatMap { AudioOutputDevice.uid(forOutputDeviceNamed: $0) } ?? AudioOutputDevice.shared.uid
    }

    // MARK: The cards, now

    func cards() -> AudioCards {
        guard let engine else { return AudioCards() }
        let live = engine.audioDeviceSnapshot()
        var c = AudioCards()
        c.outputs = engine.availableOutputDevices()
        c.inputs = engine.availableInputDevices().compactMap { d in
            guard let uid = d["uid"] as? String, let name = d["name"] as? String else { return nil }
            return .init(uid: uid, name: name, sameAsOutput: (d["same_as_output"] as? NSNumber)?.boolValue ?? false)
        }
        c.systemOutput = engine.systemOutputDeviceName()
        c.output = live.deviceName
        c.input = engine.currentInputDeviceUID()
        c.rate = live.sampleRate
        c.buffer = live.bufferSize
        if live.deviceName != nil {
            c.rates = engine.availableSampleRates().map(\.doubleValue)
            c.buffers = engine.availableBufferSizes().map(\.intValue)
        }
        return c
    }
}
