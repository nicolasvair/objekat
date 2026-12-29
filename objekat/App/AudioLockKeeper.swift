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
    /// The « Other » category in force: the project's when it is locked, else the machine's.
    private(set) var other = AudioLocks.Other()

    @PerceptionIgnored private(set) var machine = AudioMachine()
    @PerceptionIgnored private weak var engine: OBJEngineCore?
    @PerceptionIgnored private var inputsWereOpen = false
    /// `awaitedOutput` is not plugged; false when it is there and does not open.
    @PerceptionIgnored private var absent = false
    /// The card the locked rate and buffer were last put on.
    @PerceptionIgnored private var onCard: String?
    @PerceptionIgnored private var retries = 0
    @PerceptionIgnored private var retryToken = 0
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

    func attach(_ engine: OBJEngineCore) {
        self.engine = engine
        // The machine's « Other »: a test fixture neither reads nor writes it. `apply` comes right behind.
        guard !OBJEngineCore.isVirtualAudio(), active else { return }
        setOther(AudioOutputDevice.shared.other)
    }

    private func setOther(_ o: AudioLocks.Other) {
        engine?.setComplexLatency(o.complexLatency, inputLatency: o.inputLatency)
        engine?.setPluginIsolation(o.isolation.engineMode, identifiers: o.isolated)
        if other != o { other = o }
    }

    /// A choice in the « Other » category, or in the Inputs tab. `remember`: a hand's, never a script's (M-AUD-02).
    func chooseOther(_ o: AudioLocks.Other, remember: Bool) {
        if remember, !OBJEngineCore.isVirtualAudio(), locks.other == nil { AudioOutputDevice.shared.rememberOther(o) }
        setOther(o)
        chosen()
    }

    // MARK: The project in front

    /// The locks of the project that comes to the front, or the padlock just clicked.
    func apply(_ next: AudioLocks) {
        guard active else { locks = next; return }
        machine.learn(from: cards(), under: locks)
        if locks != next { locks = next }
        retries = 0
        settle()
    }

    /// The cards of the system have moved. A card that was locked and has gone is waited for; one that was waited for is taken
    /// again; the card that took over from another gets the locked rate and buffer. Nothing else: a rate changed elsewhere is
    /// followed, not fought.
    func cardsMoved(retrying: Bool = false) {
        guard active, !settling, !locks.isEmpty, engine?.outputCardIsHeld() != true else { return }
        let now = cards()
        let out = AudioLockRules.awaitedOutput(locks, now), input = AudioLockRules.awaitedInput(locks, now)
        let lost = out != nil && awaitedOutput == nil ? out : nil
        if input != nil, awaitedInput == nil { inputsWereOpen = engine?.audioInputsOpen() ?? false }
        // Plugged, but not open: it came back and did not answer yet.
        let closed = retrying && out == nil && locks.output != nil && now.output == nil
        // A card that refuses to open says at each attempt that it has changed: only its coming or going, or the time, tries again.
        guard (out != nil) != absent || (input != nil) != (awaitedInput != nil) || closed
            || (now.output != nil && now.output != onCard) else { return }
        // What was chosen since, or the card that took over, is the machine's: a card coming back changes nothing else.
        machine.learn(from: now, under: locks)
        let interrupted = lost != nil && stopTransport?() == true
        settle()
        if let lost, interrupted { onCardLost?(lost) }
    }

    private func settle() {
        guard let engine, !settling else { return }
        settling = true
        defer { settling = false }
        engine.setLockedOutputCard(locks.output)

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
            case .other(let o):
                setOther(o)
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
        absent = out != nil
        onCard = now.output
        // A card that has just come back may refuse to open for a moment, and one held by another application for long: tried
        // again each second, then every five, and waited for meanwhile.
        let refused = out == nil && locks.output != nil && now.output == nil ? locks.output : nil
        retryToken += 1
        if refused != nil {
            retries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + (retries <= 5 ? 1 : 5)) { [weak self, token = retryToken] in
                if let self, self.retryToken == token { self.cardsMoved(retrying: true) }
            }
        } else { retries = 0 }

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

    /// A choice has just been applied, by the hand or by a script: what is open and not locked is the machine's. The locked rate
    /// and buffer go to the card just chosen.
    func chosen(rate: Bool = false) {
        guard active else { return }
        let now = cards()
        if rate, locks.sampleRate == nil, let card = now.output { machine.rates[card] = nil }
        machine.learn(from: now, under: locks)
        if !locks.isEmpty, !settling { settle() }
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
        c.other = other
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
