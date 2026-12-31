import AppKit

// MARK: - What ⌘Z / ⌘X / ⌘C / ⌘V / ⌘A / ⌘D do, for the keyboard AND the Edit menu

/// ONE definition of the edit shortcuts, read by two doors: the timeline's key monitor
/// (@see TimelineKeyHandler) and the Edit menu's entries (@see objekatApp). The monitor sees a key
/// first and consumes it, so the menu's own key equivalent only fires when the monitor let the key
/// through — that is, while text is being typed, where the menu hands the standard selector to the
/// responder chain instead (a field keeps its own copy, paste and undo).
extension EditViewModel {

    /// Text is being typed somewhere in the app — a field of ours, a system panel (out of process),
    /// or a JUCE plugin's own text box. The same three worlds as `TimelineView.isTextInputActive`.
    var textInputHasKeyboard: Bool {
        guard let key = NSApp.keyWindow else { return engine?.isEditingTextInPluginEditor() ?? false }
        if key.firstResponder is NSTextView { return true }
        if TimelineView.isSystemPanelKey(key) { return true }
        return engine?.isEditingTextInPluginEditor() ?? false
    }

    /// A menu entry: the responder chain's selector while text is typed, otherwise the project's action.
    func performEditMenu(_ selector: Selector, _ action: () -> Void) {
        if textInputHasKeyboard { NSApp.sendAction(selector, to: nil, from: nil) } else { action() }
    }

    /// The menu's Duplicate. No standard selector exists for it: while text is typed it does nothing, nor
    /// with a script canvas or the plugin browser in front.
    func performDuplicateMenu() {
        guard !textInputHasKeyboard, !pluginBrowserOpen, !(NSApp.keyWindow is ExtensionCanvasPanel) else { return }
        performDuplicateShortcut()
    }

    /// ⌘D.
    func performDuplicateShortcut() {
        if pluginSurfaceHasKeyboard {
            duplicateSelectedPlugins()     // the signal view (internal undo push)
        } else if sendSurfaceHasKeyboard {
            // The send cards hold the keyboard and have no ⌘D: a dead key, not a duplication of the
            // OBJECTS the hand is plainly not pointing at.
        } else if midiExpressionHasKeyboard || midiCurvesHaveKeyboard {
            // A passage of expression, a note's curve, has no ⌘D: a dead key, not a duplication of the clip.
        } else if midiNotesHaveKeyboard {
            duplicateSelectedMidiNotes()   // the piano-roll context (internal undo push)
        } else {
            edit { duplicateSelected() }
        }
    }

    /// ⌘Z / ⇧⌘Z, for `edit.undo` / `edit.redo` too: one step, an open consolidated object included — it stays open, and the
    /// step that opened it closes it (@see EditSnapshot.sessions). While its closing is being rendered, ⌘Z takes THAT back. While a
    /// recording runs the stack is not ours to move: the recording's own bookkeeping (@see `RecordingMuteLog.undoDepthAfterPush`)
    /// counts on it, so ⌘Z is refused.
    func performUndoShortcut(redo: Bool) {
        guard !isRecording else { refuse(L("refusal.undo.recording")); return }
        let stopped = !directExportIsRunning && stopClosingRender()
        if redo { self.redo() } else if !stopped { undo() }
    }

    /// ⌘A. The Inputs tab's list when it holds the keyboard (@see KeyboardClaim); the piano-roll context:
    /// every note of the focused clip, or every point when the hand is in the notes' curves; else every object.
    func performSelectAllShortcut() {
        // A list that holds the keyboard and selects its own rows (the Inputs tab) takes it first.
        if KeyboardClaim.shared.performSelectAll() { return }
        if midiCurvesHaveKeyboard {
            selectAllMidiCurvePoints()
        } else if let cid = focusedMidiClipID, let clip = find(id: cid), midiEditorPlace(of: clip) != nil, !midiEditorIsIdle {
            selectedMidiNoteIDs = shownMidiNoteIDs(of: clip)   // never a note masked behind an edge
        } else {
            selectAll()
        }
    }

    /// Which surface an edit shortcut ended up acting on — what `edit.copy` / `edit.cut` / `edit.paste`
    /// answer, so a script can assert that the key went where the hand meant it to.
    enum EditShortcutBranch: String {
        /// The signal view's chain fragment.
        case plugins
        /// The signal view's send cards (⌘C, ⌘V; ⌘X is a dead key there).
        case sends
        /// A passage of automation, on the zone or the loose points selected.
        case automation
        /// A passage of automation laid at the CARET of a band (⌘V only).
        case automationCaret
        /// The piano roll's notes.
        case midiNotes
        /// The time selection's objects.
        case timeSelection
        /// The selected objects, or the clipboard's objects.
        case objects
        /// Nothing to act on.
        case none
    }

    /// ⌘X.
    @discardableResult
    func performCutShortcut() -> EditShortcutBranch {
        // The send cards hold the keyboard and are deleted, never moved: ⌘X is a dead key there, and not a
        // cut of the OBJECT the hand is plainly not pointing at.
        if sendSurfaceHasKeyboard {
            return .none
        }
        sendClipboardIsLive = false
        // The signal view holds the keyboard: ⌘X is ⌘C then ⌫ on its cards — never a cut of the object
        // whose chain it shows (nothing chosen: nothing cut).
        if pluginSurfaceHasKeyboard {
            if copySelectedPluginsToClipboard() > 0 { removeSelectedPlugins() }   // internal undo push
            return .plugins
        }
        if tempoHasKeyboard {
            if copyTempoPick() { deleteTempoPick() }    // the « Tempo » band (internal undo push)
            return .automation
        } else if automationSurfaceHasKeyboard {
            cutAutomationSelection()       // the automation band (internal undo push)
            return .automation
        } else if midiExpressionHasKeyboard {
            cutSelectedMidiExpression()    // the band under the notes (internal undo push)
            return .midiNotes
        } else if midiCurvesHaveKeyboard {
            cutSelectedMidiCurvePoints()   // the notes' curves (internal undo push)
            return .midiNotes
        } else if midiNotesHaveKeyboard {
            cutSelectedMidiNotes()         // the piano-roll context (internal undo push)
            return .midiNotes
        } else if focusedMidiEditorClipID != nil {
            return .none                   // the editor has the keys, with nothing taken: never the timeline's objects
        } else if timeSelection != nil {
            // The question to the mappings comes BEFORE `edit` pushes its point: a cancelled ⌘X leaves no trace at all.
            if let sel = timeSelection {
                mappingCutGesture(bothSurvive: carveSplitCandidates(lo: sel.timeRange.lowerBound,
                                                                    hi: sel.timeRange.upperBound, lanes: sel.lanes)) {
                    edit { cutTimeSelection() }
                }
            }
            return .timeSelection
        } else if !selectedIDs.isEmpty || !selectedCommentIDs.isEmpty {
            edit { cutSelected() }
            return .objects
        }
        return .none
    }

    /// ⌘C.
    @discardableResult
    func performCopyShortcut() -> EditShortcutBranch {
        // The send cards of the signal view (exclusive with the plugin cards).
        if sendSurfaceHasKeyboard {
            copySelectedSends()                // nothing chosen: the clipboard is left as it was
            return .sends
        }
        sendClipboardIsLive = false
        if pluginSurfaceHasKeyboard {
            copySelectedPluginsToClipboard()   // the signal view
            return .plugins
        } else if tempoHasKeyboard {
            copyTempoPick()                    // the « Tempo » band
            return .automation
        } else if automationSurfaceHasKeyboard {
            copyAutomationSelection()          // the automation band
            return .automation
        } else if midiExpressionHasKeyboard {
            copySelectedMidiExpression()       // the band under the notes
            return .midiNotes
        } else if midiCurvesHaveKeyboard {
            copySelectedMidiCurvePoints()      // the notes' curves
            return .midiNotes
        } else if midiNotesHaveKeyboard {
            copySelectedMidiNotes()            // the piano-roll context
            return .midiNotes
        } else if focusedMidiEditorClipID != nil {
            return .none                       // the editor has the keys, with nothing taken
        } else if timeSelection != nil {
            copyTimeSelection()
            return .timeSelection
        } else if !selectedIDs.isEmpty || !selectedCommentIDs.isEmpty {
            copySelected()
            return .objects
        }
        return .none
    }

    /// ⌘V.
    @discardableResult
    func performPasteShortcut() -> EditShortcutBranch {
        // The send cards hold the keyboard: the sends copied go onto the objects the signal view is about —
        // the selection, or, with none, the object the inspector shows on its own (a click on the time half
        // of its block: @see inspectorTargetIDs).
        if sendSurfaceHasKeyboard, sendClipboard != nil {
            pasteSendsOntoInspectorTarget()    // internal undo push
            return .sends
        }
        // THE LAST COPY WINS. The sends are the last thing copied (`sendClipboardIsLive`, put back to false by
        // every other copy, plugins' included) and the signal view holds the keyboard for the chain of an object
        // the inspector shows — a click in its empty space, on a plugin card or on a row of a send's mini-chain
        // takes the keyboard for that chain, and the sends are still what the hand just copied: ⌘V lays them,
        // plugin card chosen or not. Plugins copied AFTER the sends leave the flag down and fall through to
        // `pastePlugins`, as before. A stem or the Main is no object of the inspector: its chain keeps ⌘V.
        if sendClipboardIsLive, sendClipboard != nil, let host = selectedPluginHostID,
           inspectorTargetIDs.contains(host) {
            pasteSendsOntoInspectorTarget()    // internal undo push
            return .sends
        }
        // The sends are the LAST thing copied and objects are selected in the timeline (several, perhaps:
        // the signal view shows none then): ⌘V lays the sends on all of them. Not with the Send tool, whose
        // ⌘V stays the objects' paste, and not over a surface that holds the keyboard for another paste.
        if sendClipboardIsLive, sendClipboard != nil, !selectedIDs.isEmpty, activeTool != .toolAux,
           selectedPluginHostID == nil, !automationSurfaceHasKeyboard, !pasteGoesToMidiNotes,
           timeSelection == nil {
            pasteSendsOntoSelection()          // internal undo push
            return .sends
        }
        // The signal view holds the keyboard ⇒ the chain fragment goes into ITS chain, after the last
        // selected card or at the end when none is chosen.
        if let host = selectedPluginHostID, !pluginClipboard.isEmpty {
            pastePlugins(into: host)           // internal undo push
            return .plugins
        }
        // The « Tempo » band: points of tempo, and nothing else, are laid there.
        if tempoHasKeyboard {
            pasteTempo()                       // internal undo push
            return .automation
        }
        // A passage of automation goes back into the band it was traced on — the zone says which rows
        // and at which instant (@see pasteAutomation).
        if automationSurfaceHasKeyboard, canPasteAutomation {
            pasteAutomation()                  // internal undo push
            return .automation
        }
        // The notes take priority in the piano-roll context: notes selected, or a piano roll that holds
        // the keyboard (a click on its background, a cut that emptied the selection) with notes to
        // paste. They land in THAT piano roll, at the caret (@see pasteGoesToMidiNotes).
        if pasteGoesToMidiNotes {
            pasteMidiNotes()                   // internal undo push
            return .midiNotes
        }
        if focusedMidiEditorClipID != nil { return .none }   // the editor has the keys, and no note to lay
        // A click in a band leaves a caret and nothing traced: with a passage of automation copied,
        // that is a place to lay it, and it wins over the objects' paste, which would land the
        // clipboard's objects on the band's lane instead (@see automationTarget, `forPaste`).
        if canPasteAutomationAtCaret {
            pasteAutomation()                  // internal undo push
            return .automationCaret
        }
        edit { paste() }
        return .objects
    }
}
