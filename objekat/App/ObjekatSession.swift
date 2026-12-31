import Foundation
import Perception

/// An Objekat session: the engine, the document, and the TRANSPORT state that ties them.
///
/// WHY THIS TYPE — that transport state (`isPlaying`, playhead position, pause,
/// the engine's loop) used to live as `@State` in `ContentView`. Two consequences: it only
/// existed while a view was showing it, and nothing outside the view could read or write it —
/// a `transport.play` command did start the sound, but the button stayed on ▶ and the playhead
/// did not run, since nobody had touched the view's `@State`.
///
/// Lifted up here, the same truth serves the interface AND external driving: `ContentView`
/// OBSERVES it instead of owning it, and the commands call the same methods as the buttons. It
/// is also what will make a windowless mode possible — the session needs no view at all to run.
@MainActor
@Perceptible
final class ObjekatSession {

    let engine: OBJEngineCore
    /// The MIDI inputs a take recognised as MPE since the launch: one note is enough from then on.
    @PerceptionIgnored private var mpeInputs: Set<String> = []
    let viewModel: EditViewModel

    // MARK: - Transport state

    var isPlaying = false {
        didSet {
            // A source file that changed during playback is reloaded when the engine stops, not
            // under the hand that is listening (@see EditViewModel+ChangedFiles). Pause counts as
            // stopped: the engine is.
            if viewModel.isTransportRunning != isPlaying { viewModel.isTransportRunning = isPlaying }
            if oldValue, !isPlaying { viewModel.flushPendingFileChanges() }
        }
    }
    var playheadPosition: Double = 0

    /// Playback suspended by ⌥space: the position where it was cut, and where it will resume.
    /// nil = not paused (a normal stop, or playback under way).
    var pausedAt: Double? = nil

    /// Distinct from `viewModel.loopModeEnabled`: that one is the user's INTENT (it can be true
    /// before the loopIn is even reached), this one only becomes true once the engine is
    /// really looping.
    var engineLoopActive = false

    /// The position the transport's time readout shows — and it is NOT `playheadPosition`.
    ///
    /// WHY — the readout used to read the playhead, and the playhead only moves under the tick
    /// (which returns at once while stopped) or at the transport's own doors (`play`, `stop`,
    /// `seek`). A click in the timeline, the ruler or an automation band moves the CURSOR and
    /// nothing else, so while stopped the readout sat on wherever the last stop had left it, and
    /// only caught up on the next play: the one number meant to say "you are here" answered the
    /// question one gesture late. The same went for everything else that moves the cursor
    /// (the arrows, a paste's seek request, a project opening at 0, a tab switch restoring its
    /// own cursor).
    ///
    /// The answer is to READ the right value rather than to copy the cursor into the playhead:
    /// stopped, the cursor IS where one is (it is where play starts, @see `play`); playing, the
    /// playhead is; paused, the playhead held at the pause is, since that is the muted red line
    /// the timeline still draws and where ⌥space resumes. A computed read of three observed
    /// properties costs nothing while stopped — no timer, no `onChange`, no hook in the dozen
    /// places that move the cursor — and the observation tracking of the ONE view that calls it
    /// (@see TransportView's `PlayheadTimeText`) is what makes a cursor move redraw that text,
    /// and only that text, at once.
    var displayedPosition: Double {
        (isPlaying || pausedAt != nil) ? playheadPosition : viewModel.cursorPosition
    }

    /// The playhead's refresh rate. Unchanged (50 ms).
    private static let playheadInterval: TimeInterval = 0.05
    private var playheadTimer: Timer?
    /// True while `stopRecordingOnly` collects the takes: the end of the recording is not the end of playback.
    @PerceptionIgnored private var punchingOut = false

    /// The picture preview (plan-video V1). Built on first use; under `--headless` only the commands
    /// reach it, nothing starts it.
    @PerceptionIgnored private var videoPreviewStorage: VideoPreviewController?
    var videoPreview: VideoPreviewController {
        if let p = videoPreviewStorage { return p }
        let p = VideoPreviewController(session: self)
        videoPreviewStorage = p
        return p
    }

    // MARK: - Lifecycle

    /// The default values are `nil` and not `OBJEngineCore()` / `EditViewModel()`: a default value
    /// is evaluated AT THE CALL SITE, hence outside the class's `@MainActor`, while those two
    /// initialisers are isolated to it. Built in the body, we really are isolated.
    init(engine: OBJEngineCore? = nil, viewModel: EditViewModel? = nil) {
        self.engine = engine ?? OBJEngineCore()
        self.viewModel = viewModel ?? EditViewModel()
    }

    /// Wires the engine to the document and arms the playhead tracking. Idempotent: callable from
    /// the view's `.onAppear` as from a windowless launch.
    func start() {
        viewModel.engine = engine
        engine.onExportLiftsSolo = { [weak self] lifted in MainActor.assumeIsolated { self?.viewModel.liftSoloForExport(lifted) } }
        viewModel.sendDocumentToRustEngine()   // the empty project counts too
        // The volume watch belongs to the APP, not to a loaded document: a session that starts on an empty
        // project (`project.new`, the first launch) must see a volume go before it has opened anything.
        // Idempotent — `performFinalize` arms it again at every load. @see EditViewModel+MissingFiles
        viewModel.armMissingFileWatch()
        viewModel.installARAHooks()
        viewModel.installMidiHooks()
        installControlHooks()
        viewModel.transportPosition = { [weak self] in self?.displayedPosition ?? 0 }
        viewModel.onRecordDiskFull = { [weak self] in self?.stopRecordingOnly() }
        // An ARA plugin (Melodyne's own play button, a click in its ruler) asks the HOST to move the
        // transport: the session stays master. Loop requests are ignored in v1.
        engine.onARATransportRequest = { [weak self] kind, a, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch kind {
                    case 0: if !self.isPlaying { self.play() }
                    case 1: if self.isPlaying { self.stop() }
                    case 2: self.seek(to: a)
                    default: break
                    }
                }
            }
        }
        // The takes of a recording arrive here, whoever ended it (our `stop`, a seek it did not
        // survive, the card going away): the model gets them, and the transport reads stopped.
        engine.onRecordingFinished = { [weak self] takes in
            MainActor.assumeIsolated {
                guard let self else { return }
                let files = takes.compactMap { d -> RecordedFile? in
                    guard let first = d["first"] as? Int, let count = d["count"] as? Int,
                          let path = d["path"] as? String, let origin = d["origin"] as? Double,
                          let length = d["length"] as? Double else { return nil }
                    return RecordedFile(ref: InputRef(first: first, count: count), path: path, origin: origin,
                                        length: length, sampleRate: d["sampleRate"] as? Double ?? 0)
                }
                let midi = takes.compactMap { d -> RecordedMidi? in
                    guard let zoneString = d["zone"] as? String, let zone = UUID(uuidString: zoneString),
                          let origin = d["origin"] as? Double, let length = d["length"] as? Double,
                          let raw = d["notes"] as? [[String: Any]] else { return nil }
                    let device = d["device"] as? String ?? ""
                    if let messages = d["messages"] as? Data,
                       let mpe = RecordedMidi(mpe: messages, zone: zone, origin: origin, length: length,
                                              known: self.mpeInputs.contains(device)) {
                        self.mpeInputs.insert(device)
                        return mpe
                    }
                    let notes = raw.compactMap { n -> MidiTakePlanner.RawNote? in
                        guard let p = (n["pitch"] as? NSNumber)?.intValue, let s = (n["start"] as? NSNumber)?.doubleValue,
                              let e = (n["end"] as? NSNumber)?.doubleValue else { return nil }
                        return .init(pitch: p, start: s, end: e, velocity: (n["velocity"] as? NSNumber)?.intValue ?? 100)
                    }
                    let expressions = (d["expressions"] as? [[String: Any]] ?? []).compactMap { e -> MidiExpressions.Raw? in
                        guard let code = e["kind"] as? String, let kind = MidiExpressionKind(code: code),
                              let t = (e["time"] as? NSNumber)?.doubleValue, let v = (e["value"] as? NSNumber)?.intValue
                        else { return nil }
                        return .init(kind: kind, time: t, value: v)
                    }
                    return RecordedMidi(zone: zone, origin: origin, length: length, notes: notes, expressions: expressions)
                }
                let journal = self.engine.lastRecordJournal.compactMap { d -> RecordLoopPlanner.JournalPoint? in
                    guard let c = (d["clock"] as? NSNumber)?.doubleValue, let t = (d["timeline"] as? NSNumber)?.doubleValue
                    else { return nil }
                    return .init(clock: c, timeline: t)
                }
                self.viewModel.completeRecording(files: files, midi: midi, journal: journal)
                if self.isPlaying, !self.punchingOut { self.stop() }
            }
        }
        // A card the inputs depended on is gone: the engine already closed them (and ended a running take, whose
        // object arrived through `onRecordingFinished` just before). The CHOICE of the input card is reset here,
        // in the preference too; the interface speaks only when a take was interrupted — otherwise the card
        // simply is not offered any more.
        engine.onInputCardLost = { [weak self] kind, name, interrupted in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The project's own card is waited for, and the machine's choice left alone (M-AUD-08).
                if kind == 0, !AudioLockKeeper.shared.locks.holds(.input) { AudioInputDevice.shared.uid = nil }
                AudioDeviceStatus.shared.refresh()
                guard interrupted else { return }
                self.viewModel.notify(L(kind == 0 ? "inputCard.lost.title" : "outputCard.lost.title"),
                                      L(kind == 0 ? "inputCard.lost.info" : "outputCard.lost.info", name))
            }
        }
        // Fixes the bug flagged by project_load_progress_plan: a project load stops the engine
        // directly (`engine?.stop()`), which never touched `isPlaying` — a reopen while playing
        // left the transport showing ▶ although the sound had already stopped.
        viewModel.projectLoadWillBeginHook = { [weak self] in self?.stop() }
        // The loop reaches the engine through the model, not through a view's `.onChange` (absent headless).
        viewModel.loopRelay = { [weak self] change in
            guard let self else { return }
            switch change {
            case .region: self.loopRegionChanged(self.viewModel.loopRegion)
            case .mode:   self.loopModeChanged(self.viewModel.loopModeEnabled)
            }
            // The loop may now bring the head through a zone it was not going to reach: its previous takes are muted too.
            if self.viewModel.isRecording, !self.viewModel.loopRegionDragging {
                self.viewModel.retakeRecordingMutes(head: self.engine.currentPlaybackPosition())
            }
        }
        // The device really open — the title bar's grey line and `audio.status` read the same
        // object. The hook is set BEFORE attaching: `attach`'s own first `refresh()` must reach
        // it too, to cover the startup device (restored from Settings.xml) with no extra call.
        // Runs for the windowed AND the headless launch; `attach` is idempotent.
        AudioDeviceStatus.shared.onChange = { [weak viewModel] in viewModel?.updateWindowSubtitle() }
        let keeper = AudioLockKeeper.shared
        keeper.stopTransport = { [weak self] in
            guard let self, self.isPlaying || self.viewModel.isRecording else { return false }
            self.stop()
            return true
        }
        keeper.onCardLost = { [weak self] name in
            self?.viewModel.notify(L("audio.lock.lost.title"), L("audio.lock.lost.info", name))
        }
        keeper.onChange = { [weak viewModel] in viewModel?.updateWindowSubtitle() }
        keeper.attach(engine)
        AudioDeviceStatus.shared.attach(engine)
        keeper.apply(viewModel.audioLocks)
        if viewModel.hasInterface {
            VideoPreviewWindow.shared.install(for: videoPreview)
            videoPreview.startWatching()
        }
        guard playheadTimer == nil else { return }
        // `.common` mode — and not the default one: without it, the playhead freezes while tracking
        // a menu or scrolling. It was already the mode of the view's `Timer.publish`, and keeping it
        // is what makes the movement invisible on screen.
        let timer = Timer(timeInterval: Self.playheadInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickPlayhead() }
        }
        RunLoop.main.add(timer, forMode: .common)
        playheadTimer = timer
    }

    func stopSession() {
        playheadTimer?.invalidate()
        playheadTimer = nil
    }

    // MARK: - Playhead tracking

    /// One tick: advances the playhead and arms the engine's loop when the playhead enters the
    /// region.
    func tickPlayhead() {
        AudioDeviceStatus.shared.readOverloads()
        guard isPlaying else { return }
        playheadPosition = engine.currentPlaybackPosition()
        // An automated parameter moves on its own during playback: the inspector has to show that,
        // not the static setting the curve has replaced.
        viewModel.refreshLiveAutomation(at: playheadPosition)

        // Under a recording, the loop is armed as it always was: when the playhead ENTERS the region. The end bound is
        // EXCLUDED — a cursor sitting exactly on the loop's end is AFTER it (like a clip's right edge), and we read
        // straight on. The loop is kept under a recording (the recording goes THROUGH it), unless it is
        // too short for the recorder (`RecordLoopPlanner.minimumLoopLength`): that one records linearly.
        if viewModel.isRecording {
            if viewModel.loopModeEnabled,
               !engineLoopActive,
               let r = viewModel.loopRegion,
               Self.loopIsLongEnoughToRecord(r),
               playheadPosition >= r.lowerBound,
               playheadPosition < r.upperBound {
                engine.setLoopRegionFrom(r.lowerBound, to: r.upperBound)
                engine.activateLoop()
                engineLoopActive = true
            }
            return
        }
        // Not recording, the loop reaches the head through `syncEngineLoop` at every gesture that matters (the region, the
        // mode, a jump, a start): the tick only keeps a safety net — a loop the hand wants, a head before its end, and the
        // engine not following (a head that was past the end while the region moved, then came back) → armed again.
        if !engineLoopActive,
           viewModel.loopModeEnabled,
           let r = viewModel.loopRegion,
           playheadPosition < r.upperBound {
            syncEngineLoop(head: playheadPosition)
        }
    }

    // MARK: - The loop on the head (outside a recording)

    /// The loop as the HAND wants it: mode on and a region. Nil = no loop.
    private var wantedLoop: ClosedRange<Double>? {
        viewModel.loopModeEnabled ? viewModel.loopRegion : nil
    }

    /// Hands the wanted loop to the engine WITHOUT EVER MOVING THE HEAD (Ableton's behaviour): the loop only decides what
    /// happens at the NEXT return. Before the region the head rolls in and loops at its end; inside, it loops at the (new)
    /// end; at its end or after (the end is EXCLUDED), playback carries on straight. Switching the loop off, or moving a
    /// bound, never jumps. Applied at once and exactly (`PlayHead::setLoopRangeRollingIn`), no tick
    /// involved. Under a recording the loop keeps its own path (`loopRegionChanged`, `tickPlayhead`).
    /// `head`: where the head is when the caller knows (a jump); the engine decides on the real head either way.
    func syncEngineLoop(head: Double? = nil) {
        guard !viewModel.isRecording else { return }
        guard isPlaying, let r = wantedLoop, head.map({ $0 < r.upperBound }) ?? true else {
            // Nothing to follow: no loop, or the head is already past its end. Playing, the head keeps its place and the
            // loop goes off at once; stopped, the engine only has to forget it.
            if isPlaying { _ = engine.applyLoop(from: 0, to: 0, enabled: false) }
            else if engineLoopActive { engine.deactivateLoop() }
            engineLoopActive = false
            return
        }
        engineLoopActive = engine.applyLoop(from: r.lowerBound, to: r.upperBound, enabled: true)
    }

    /// Moves the engine's transport to `t` without the loop re-framing it: a playing transport has its loop disarmed for the
    /// move and re-armed after it (before the region: rolls in; inside: loops; at its end or after: straight on).
    /// Stopped or paused, a plain move (nothing is looping then).
    private func engineSeek(_ t: Double) {
        guard isPlaying, !viewModel.isRecording else { engine.seek(to: t); return }
        let r = wantedLoop
        engineLoopActive = engine.seek(to: t, keepingLoopFrom: r?.lowerBound ?? 0, to: r?.upperBound ?? 0, enabled: r != nil)
    }

    /// The state of the loop on the engine's side (tests, `debug.engine_loop`).
    func engineLoopState() -> [String: Double] {
        (engine.loopState() as? [String: NSNumber])?.mapValues { $0.doubleValue } ?? [:]
    }

    // MARK: - Transport commands

    /// Normal playback, from the cursor. Does NOT touch solo any more: solo is a listening state
    /// that survives the transport, not one it resets on every play. A temporary solo held down
    /// with "s" has to keep filtering the whole playback, otherwise pressing space would break it
    /// at the very moment one wants to hear it.
    func play() {
        // The anti-reentrance guard (step 4): a project load owns the engine and the transport for
        // its whole duration — starting playback mid-load would race `applyProjectDocument`'s own
        // `engine?.stop()`/rebuild.
        guard !viewModel.isLoadingProject, !viewModel.isRecording else { return }
        if let why = viewModel.playBlocker { viewModel.refuse(why); return }
        if !isPlaying { willStartRolling() }   // (a play while already playing is a seek: nothing starts)
        pausedAt = nil   // a plain playback starts from the cursor, not from the pause
        playheadPosition = viewModel.cursorPosition
        Diag.log(.trans, String(format: "play depuis %.3f s (boucle=%@)", playheadPosition,
                                viewModel.loopRegion == nil ? "non" : "oui"))
        engineSeek(playheadPosition)   // (already playing: a seek that the loop does not re-frame)
        isPlaying = true
        engine.play()
        // Stock `TransportControl::play` brings a head that is before the loop (or within 0.1 s of its end) back to the loop's
        // start: the loop is therefore handed over AFTER the start, to the head where it really is.
        syncEngineLoop(head: playheadPosition)
    }

    /// The one door every start of rolling goes through — a play from stop or from pause, a resume after a pause, a recording
    /// begun from stop or pause (never a punch-in on a transport that already rolls, never a lap of the loop, which does not
    /// pass through here). A MIDI controller that touched an automated parameter held over its curve until now: the curves
    /// rule again from this start on (docs/plan_midi_mapping.md 2.9). Called BEFORE the engine rolls, so that the first block
    /// already reads them. A new door that starts the transport must call it.
    private func willStartRolling() {
        viewModel.releaseControlAutomationOverrides()
    }

    /// Space: plays from the cursor, or stops. The one definition the bar, the key and a mapped control share.
    func togglePlay() {
        if isPlaying { stop() } else { play() }
    }

    /// Record: the armed zones' inputs are recorded from here to the next stop. Stopped, it plays AND
    /// records from the caret; playing, it is a punch-in on the fly at the current position (the hidden
    /// tracks were readied when the zones were armed, so the graph is not rebuilt under the music).
    /// Loop is out of it: a loop under recording would cut a take per lap. nil on success,
    /// otherwise why not.
    func startRecording() -> String? {
        guard !viewModel.isLoadingProject else { return "a project is loading" }
        guard !viewModel.isRecording else { return "already recording" }
        if viewModel.playBlocker != nil { return "the card locked to the project is not there" }
        // The loop is KEPT under the recording, except a loop too short for the recorder.
        if engineLoopActive, let r = viewModel.loopRegion, !Self.loopIsLongEnoughToRecord(r) {
            engine.deactivateLoop()
            engineLoopActive = false
        }
        let wasRolling = isPlaying
        if !isPlaying {
            pausedAt = nil
            playheadPosition = viewModel.cursorPosition
            engine.seek(to: playheadPosition)
        }
        // The instant of the press: the playhead where it is when playing (a punch-in), the caret otherwise.
        let pressedAt = isPlaying ? engine.currentPlaybackPosition() : viewModel.cursorPosition
        Diag.log(.trans, String(format: "rec départ à %.3f s", pressedAt))
        if let why = viewModel.beginRecording(startTime: pressedAt) {
            Diag.log(.trans, "rec refusé : \(why)")
            return why
        }
        // Lifted once the recording has really begun (a refusal starts nothing, so a controller keeps its hold); a punch-in on a
        // transport that already rolls is not a start.
        if !wasRolling { willStartRolling() }
        isPlaying = true
        return nil
    }

    /// Ends the recording WITHOUT stopping playback (a punch-out): the takes land in their zones, the head goes on and the
    /// loop is handed back to the ordinary rule (`syncEngineLoop`). Space and Stop end both.
    func stopRecordingOnly() {
        guard viewModel.isRecording else { return }
        Diag.log(.trans, "rec arrêté, la lecture continue")
        punchingOut = true
        engine.stopRecordingKeepingPlayback()
        punchingOut = false
        // Whatever the engine made of it, nothing may be left recording.
        guard !viewModel.isRecording else { stop(); return }
        syncEngineLoop()
    }

    /// The record button and ⌘⇧R: ends a recording (playback goes on), or starts one when a zone is armed (and tells why not).
    func toggleRecording() {
        if viewModel.isRecording { stopRecordingOnly(); return }
        if let why = viewModel.recordBlocker ?? startRecording() { viewModel.reportRecordingNotStarted(why) }
    }

    /// ⌥space: suspends playback WITHOUT moving the playhead, and resumes exactly there. Touches
    /// nothing about solo — pausing and resuming must give back the exact same listening, and so
    /// must a plain stop; only the playhead differs between the two (the cursor vs. where it was
    /// cut).
    func togglePause() {
        guard !viewModel.isLoadingProject, !viewModel.isRecording else { return }
        Diag.log(.trans, isPlaying ? "pause" : "reprise")
        if isPlaying {
            // Read at the instant of the pause, not at the last tick (up to 50 ms behind).
            let t = engine.currentPlaybackPosition()
            engine.stop()
            isPlaying = false
            pausedAt = t
            // Nothing loops while paused: the stock `play` would re-frame the resumed head into the loop.
            if engineLoopActive {
                engine.deactivateLoop()
                engineLoopActive = false
            }
        } else {
            if let why = viewModel.playBlocker { viewModel.refuse(why); return }
            let t = pausedAt ?? playheadPosition
            pausedAt = nil
            playheadPosition = t
            willStartRolling()   // a resume counts: pause → rolling
            engine.seek(to: t)
            isPlaying = true
            engine.play()
            syncEngineLoop(head: t)   // the loop comes back AFTER the start: the resume is exactly where the pause was
        }
    }

    func stop() {
        Diag.log(.trans, "stop (lecture=\(isPlaying ? 1 : 0) rec=\(viewModel.isRecording ? 1 : 0))")
        engine.stop()
        isPlaying = false
        pausedAt = nil
        playheadPosition = viewModel.cursorPosition
        // Resets the engine's loop for the next play (`loopModeEnabled` stays untouched — that is
        // the user's intent).
        if engineLoopActive {
            engine.deactivateLoop()
            engineLoopActive = false
        }
    }

    func returnToZero() {
        Diag.log(.trans, "retour à zéro")
        engine.stop()
        engine.seek(to: 0)
        isPlaying = false
        pausedAt = nil
        playheadPosition = 0
        viewModel.cursorPosition = 0
    }

    /// Moves the cursor AND the playhead. It is the path `transport.seek` takes: setting the
    /// cursor without moving the playhead would leave the screen at odds with the engine.
    func seek(to seconds: Double) {
        if viewModel.isRecording { stop() }   // a position change ends a recording
        let t = max(0, seconds)
        viewModel.cursorPosition = t
        playheadPosition = t
        pausedAt = nil
        engineSeek(t)
    }

    /// ⌥-click in the ruler: the cursor AND the playhead go there. Playing, playback carries on
    /// from that point; paused, ⌥space resumes from it; stopped, it is a plain cursor move.
    /// Unlike `seek(to:)` it keeps a pause a pause.
    func jumpPlayhead(to seconds: Double) {
        guard !viewModel.isLoadingProject else { return }
        if viewModel.isRecording { stop() }
        let t = max(0, seconds)
        viewModel.cursorPosition = t
        playheadPosition = t
        if pausedAt != nil { pausedAt = t }
        // The engine seeks WITHOUT the loop re-framing the head, then the loop is handed back to the head where it landed:
        // before the region it rolls in, inside it loops, at its end or after playback carries on straight.
        engineSeek(t)
    }

    // MARK: - Reacting to changes in the document

    /// `viewModel.seekRequest` is the channel through which the interface asks for a move.
    /// Drains the pending request, if there is one.
    func applyPendingSeekRequest() {
        guard let req = viewModel.seekRequest else { return }
        viewModel.cursorPosition = req
        viewModel.seekRequest = nil
    }

    /// The region moved (a drag of a marker, ⌘L, the API): outside a recording, the engine follows at once, the head where it
    /// is (@see `syncEngineLoop`) — a bound dragged under the head makes it linear, dragged over it makes it loop at the new
    /// end. Under a recording: the engine loop, if active, is resynced; a region under `minimumLoopLength` is ignored (the last
    /// valid bounds are kept), and a ruler marker being dragged is applied once, on release (`EditViewModel.endLoopRegionDrag`)
    /// — the head would otherwise follow every pixel of the drag.
    func loopRegionChanged(_ newRegion: ClosedRange<Double>?) {
        guard viewModel.isRecording else {
            syncEngineLoop()
            return
        }
        if engineLoopActive, let r = newRegion {
            guard Self.loopIsLongEnoughToRecord(r), !viewModel.loopRegionDragging else { return }
            engine.setLoopRegionFrom(r.lowerBound, to: r.upperBound)
        }
    }

    /// A loop shorter than this is not a loop for the recorder (the recording is linear).
    static func loopIsLongEnoughToRecord(_ r: ClosedRange<Double>) -> Bool {
        r.upperBound - r.lowerBound >= RecordLoopPlanner.minimumLoopLength
    }

    /// Loop mode switched on or off during playback: outside a recording, the engine follows at once and never moves the head
    /// (on: before the region it rolls in, inside it loops, past its end nothing happens; off: straight on from where it is).
    /// Under a recording the loop is cut straight away when switched off (the tick arms it when it is switched on).
    func loopModeChanged(_ enabled: Bool) {
        guard viewModel.isRecording else {
            syncEngineLoop()
            return
        }
        if !enabled && engineLoopActive {
            engine.deactivateLoop()
            engineLoopActive = false
        }
    }
}
