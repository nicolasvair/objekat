import Foundation

// MARK: - What a mapped transport or navigation action does (docs/plan_midi_mapping.md, 2.18 — increment 3)
//
// The catalogue is closed (@see `MappableAction`): transport and navigation, never editing. Each member calls what the
// bar, the menu or the key already calls — never a copy, never the `CommandRegistry` (no JSON on the controller's road).
// An action is a GESTURE OUTSIDE THE HISTORY: it pushes no undo point. It runs on the rising edge of its source
// (2.6), whatever the mapping's mode, and always answers — it ran, or why it did not (`ControlActionOutcome`), so that
// a headless run, which has no zoom and no scroll to move, says so in `mapping.events.tail` instead of staying silent.

extension ObjekatSession {

    /// The session's half of the control routing: where the head is, and how an action runs. Idempotent.
    func installControlHooks() {
        let rt = viewModel.controlRuntime
        rt.position = { [weak self] in
            guard let self else { return (0, "cursor") }
            if self.isPlaying { return (self.engine.currentPlaybackPosition(), "playhead") }
            if let p = self.pausedAt { return (p, "paused") }
            return (self.viewModel.cursorPosition, "cursor")
        }
        rt.runAction = { [weak self] action in self?.runControlAction(action) ?? .refused("no_session") }
        rt.actionState = { [weak self] action in
            guard let self else { return nil }
            switch action {
            case .transportPlayStop, .transportPlay: return self.isPlaying
            case .transportPause:                    return self.pausedAt != nil
            case .transportRecord:                   return self.viewModel.isRecording
            case .transportLoop:                     return self.viewModel.loopModeEnabled
            default:                                 return nil
            }
        }
        viewModel.startControlFeedback()
    }

    /// Zoom step of `nav.zoomIn` / `nav.zoomOut`: the keys' own (T / R).
    private static let controlZoomStep = 1.5
    /// Scroll step of `nav.scrollLeft` / `nav.scrollRight`: half a screen.
    private static let controlScrollStep = 0.5

    func runControlAction(_ action: MappableAction) -> ControlActionOutcome {
        let vm = viewModel
        switch action {
        case .transportPlayStop:
            guard !vm.isLoadingProject else { return .refused("loading") }
            if !isPlaying, viewModel.playBlocker != nil { togglePlay(); return .refused("card_absent") }
            togglePlay()
            return .done

        case .transportPlay:
            guard !vm.isLoadingProject else { return .refused("loading") }
            if isPlaying { return .refused("already_playing") }
            play()
            return isPlaying ? .done : .refused("card_absent")

        case .transportStop:
            stop()
            return .done

        case .transportPause:
            guard !vm.isLoadingProject else { return .refused("loading") }
            guard !vm.isRecording else { return .refused("recording") }
            togglePause()
            return .done

        case .transportRecord:
            if vm.isRecording { stopRecordingOnly(); return .done }
            guard !vm.isLoadingProject else { return .refused("loading") }
            if let why = vm.recordBlocker {
                vm.reportRecordingNotStarted(why)
                return .refused(vm.canRecord ? why : "no_armed_zone")
            }
            if let why = startRecording() {
                vm.reportRecordingNotStarted(why)
                return .refused(why)
            }
            return .done

        case .transportLoop:
            let before = vm.loopModeEnabled
            vm.toggleLoopMode()
            return vm.loopModeEnabled != before ? .done : .refused("no_loop_region")

        case .transportToStart:
            guard !vm.isLoadingProject else { return .refused("loading") }
            returnToZero()
            return .done

        case .navNextMarker, .navPrevMarker:
            guard !vm.isLoadingProject else { return .refused("loading") }
            let here = vm.controlPosition().time
            let target = action == .navNextMarker ? vm.nextMarkerTime(after: here) : vm.previousMarkerTime(before: here)
            guard let target else { return .refused("no_marker") }
            jumpPlayhead(to: target)
            return .done

        case .navZoomIn, .navZoomOut:
            guard let zoom = vm.applyHorizontalZoom else { return .refused("no_interface") }
            let step = action == .navZoomIn ? Self.controlZoomStep : 1 / Self.controlZoomStep
            zoom(vm.pixelsPerSecond * step)
            return .done

        case .navScrollLeft, .navScrollRight:
            guard let scroll = vm.scrollHorizontallyByViewport else { return .refused("no_interface") }
            scroll(action == .navScrollRight ? Self.controlScrollStep : -Self.controlScrollStep)
            return .done

        case .unknown:
            return .refused("unknown_action")
        }
    }
}
