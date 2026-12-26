import AppKit

// MARK: - Dialogue policy

/// What the view-model does when it has to ASK A QUESTION or REPORT something.
///
/// An `NSAlert.runModal()` blocks the main loop until the click. From the interface that is
/// exactly what we want; from a script there is nobody to click, and the app freezes for good.
/// Hence an explicit policy, carried by the session and read at every dialogue, rather than a
/// "script mode" boolean scattered through the calls.
/// The raw values ARE the API's contract (`app.set_dialog_policy`): writing them here rather
/// than translating them on the fly guarantees that the command which sets the policy and the
/// one which reads it back speak the same vocabulary.
enum DialogPolicy: String, Sendable {
    /// The historical behaviour, and the default: the modal shows, the user decides.
    case ask
    /// Answer "yes / continue / open anyway" without showing anything.
    case assumeYes = "assume_yes"
    /// Answer "no / cancel" without showing anything.
    case assumeNo = "assume_no"
}

/// The trace of a dialogue the policy settled without showing it.
///
/// WHY KEEP A JOURNAL — without it, removing the modals just replaces a freeze with a silence,
/// which is barely better: the script carries on without knowing it was told "missing plugins"
/// or "render failed". The journal makes those messages readable after the fact.
struct DialogRecord: Sendable {
    let title: String
    let info: String
    /// What the policy answered in the user's place ("reported", "yes", "no"…).
    let answer: String
    let at: Date
    /// What KIND of question it was, when a script is meant to recognise it without reading a localised sentence
    /// (`"mapping_cut"`); nil for the older ones.
    var kind: String? = nil
    /// The ids the question was about (the objects, the mappings), in the order asked — empty for the older ones.
    var objects: [String] = []
    var mappings: [String] = []
}

/// The answer to the "project modified" guard — three outcomes, not two.
enum DirtyDecision: Sendable {
    case save
    case discard
    case cancel
}

extension EditViewModel {

    // MARK: - Journal

    /// Bounded: a long driving session must not swell memory with messages nobody will read
    /// again.
    private static let maxDialogRecords = 100

    func recordDialog(_ title: String, _ info: String, answer: String,
                      kind: String? = nil, objects: [String] = [], mappings: [String] = []) {
        dialogJournal.append(DialogRecord(title: title, info: info, answer: answer, at: Date(),
                                          kind: kind, objects: objects, mappings: mappings))
        if dialogJournal.count > Self.maxDialogRecords {
            dialogJournal.removeFirst(dialogJournal.count - Self.maxDialogRecords)
        }
        NSLog("[DIALOGUE] %@ — %@ (answer: %@)", title, info, answer)
        Diag.log(.dlg, "\(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200)) → \(answer)")
    }

    func clearDialogJournal() { dialogJournal = [] }

    // MARK: - Report (no question)

    /// A message with no decision: an "OK" to click, or nothing to do depending on the policy.
    /// Both automatic policies behave the same — there is no choice to make, only a message not
    /// to lose.
    func notify(_ title: String, _ info: String, style: NSAlert.Style = .warning) {
        guard dialogPolicy == .ask, hasInterface, CommandQuestion.current == nil else {
            recordDialog(title, info, answer: "reported")
            return
        }
        Diag.log(.dlg, "alerte affichée : \(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200))")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.alertStyle = style
        alert.runModal()
        Diag.log(.dlg, "alerte fermée")
    }

    // MARK: - Refuse (a gesture)

    /// A gesture refused by the hand: the reason by the pointer, with a beep (@see RefusalBubble). An alert is for a
    /// question or a failure, never for this. An automatic policy, or an app with no window, journals it like `notify`.
    func refuse(_ reason: String, title: String? = nil) {
        guard dialogPolicy == .ask, hasInterface, CommandQuestion.current == nil else {
            recordDialog(title ?? L("refusal.title"), reason, answer: "reported")
            return
        }
        Diag.log(.dlg, "refus : \(Diag.truncated(reason, 200))")
        RefusalBubble.shared.show(reason)
    }

    // MARK: - Ask (yes / no)

    /// A binary question. `yes` is the left-hand button (the one `assumeYes` picks). `api`: the parameter by which a
    /// command answers it (true = yes); without it, a command is refused (@see CommandQuestion).
    func confirm(_ title: String,
                 _ info: String,
                 yes: String,
                 no: String,
                 style: NSAlert.Style = .warning,
                 api: String? = nil) -> Bool {
        if let answer = commandAnswer(api) { return answer }
        if cannotAsk(title, info, hint: api.map { "pass \($0): true to accept" }) { return false }
        switch dialogPolicy {
        // The journal records a STABLE token and not the button's title: the titles are
        // localised, and `app.dialogs` is a machine contract — a script must not have to know
        // which language the machine that hosts it is running in.
        case .assumeYes:
            recordDialog(title, info, answer: "yes")
            return true
        case .assumeNo:
            recordDialog(title, info, answer: "no")
            return false
        case .ask:
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            alert.alertStyle = style
            alert.addButton(withTitle: yes)
            alert.addButton(withTitle: no)
            Diag.log(.dlg, "question affichée : \(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200))")
            let yesChosen = alert.runModal() == .alertFirstButtonReturn
            Diag.log(.dlg, "réponse : \(yesChosen ? "oui" : "non")")
            return yesChosen
        }
    }

    // MARK: - Ask (save / don't save / cancel)

    /// The "project modified" guard. `assumeYes` means CARRY ON WITHOUT SAVING, and not "save":
    /// a script that asks to continue wants to move on, and triggering a write it did not ask
    /// for would be the opposite of predictable driving. The explicit path already exists for
    /// anyone who wants the other meaning (`save`, then the operation).
    func askDirtyDecision(titleKey: String, infoKey: String = "dialog.dirty.info") -> DirtyDecision {
        askDirtyDecision(titleKey: titleKey, name: projectName, infoKey: infoKey)
    }

    /// The same guard, naming a project OTHER than the active one — the door `Workspace.confirmQuit`
    /// (tabs INC1) uses for an INACTIVE modified tab: `self` is the single view-model/engine, so its
    /// own `projectName` is the ACTIVE tab's, never the parked one being asked about.
    /// `infoKey`: the sentence under the title, `%@` = the project's name. The default says what
    /// every close/quit/continue has always said; re-opening an already open file (a REVERT to the
    /// last save, @see ReopenSameFile) says what it costs besides — the undo history.
    func askDirtyDecision(titleKey: String, name: String,
                          infoKey: String = "dialog.dirty.info") -> DirtyDecision {
        let title = L(titleKey)
        let info = L(infoKey, name)
        if cannotAsk(title, info, hint: "save the project first, or pass discard: true") { return .cancel }
        switch dialogPolicy {
        case .assumeYes:
            recordDialog(title, info, answer: "don't save")
            return .discard
        case .assumeNo:
            recordDialog(title, info, answer: "cancel")
            return .cancel
        case .ask:
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            alert.addButton(withTitle: L("dialog.dirty.save"))
            alert.addButton(withTitle: L("dialog.dirty.discard"))
            alert.addButton(withTitle: L("common.cancel"))
            alert.alertStyle = .warning
            Diag.log(.dlg, "question affichée : \(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200))")
            let response = alert.runModal()
            Diag.log(.dlg, "réponse : \(response == .alertFirstButtonReturn ? "enregistrer" : response == .alertSecondButtonReturn ? "ne pas enregistrer" : "annuler")")
            switch response {
            case .alertFirstButtonReturn:  return .save
            case .alertSecondButtonReturn: return .discard
            default:                       return .cancel
            }
        }
    }

    // MARK: - Ask (repair duplicated plugin ids)

    /// The lines the alert lists, at most this many: a file edited by hand can carry dozens, and an
    /// alert taller than the screen cannot be answered.
    private static let maxPluginIDAlertLines = 8

    /// The question a file carrying duplicated plugin ids raises when it is opened by hand: repair it
    /// (re-key the copies), leave it as it is, or take a report to have it corrected elsewhere. The
    /// answer is `true` ONLY for "Repair".
    ///
    /// NEVER repairs on its own: an automatic policy (`assume_yes` included) or a session without
    /// interface answers "not repaired" and writes the question in the journal, so that a script can see
    /// it WOULD have been asked. The user wants this to be a decision; `repair_plugin_ids` is the API's
    /// explicit way to make it. "Copy report" puts `PluginIDReport.text` on the pasteboard and opens the
    /// file as it is — the report is for correcting the file elsewhere, which rules out repairing here
    /// at the same time (reopening the project asks again).
    func askPluginIDRepair(details: [PluginIDUniqueness.DuplicateDetail],
                           projectName: String, filePath: String) -> Bool {
        // One line per copy that lost its effect: every site after the first of its id.
        let lines = details.flatMap { detail in
            detail.sites.dropFirst().map { site in
                site.fxLinkName.map { L("pluginIDs.duplicate.lineInLink", site.hostName, site.pluginName, $0) }
                    ?? L("pluginIDs.duplicate.line", site.hostName, site.pluginName)
            }
        }
        var shown = lines.prefix(Self.maxPluginIDAlertLines).map { "\u{2022} " + $0 }
        if lines.count > Self.maxPluginIDAlertLines {
            let rest = lines.count - Self.maxPluginIDAlertLines
            shown.append(Ln("pluginIDs.duplicate.more", rest, rest))
        }
        let title = L("pluginIDs.duplicate.title")
        let info = L("pluginIDs.duplicate.info", projectName, shown.joined(separator: "\n"))

        guard dialogPolicy == .ask, hasInterface, CommandQuestion.current == nil else {
            recordDialog(title, info, answer: "not repaired")
            return false
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("pluginIDs.duplicate.repair"))
        alert.addButton(withTitle: L("pluginIDs.duplicate.copyReport"))
        let dont = alert.addButton(withTitle: L("pluginIDs.duplicate.dontRepair"))
        dont.keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertSecondButtonReturn:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(PluginIDReport.text(filePath: filePath, details: details), forType: .string)
            return false
        default:
            return false
        }
    }

    // MARK: - Ask (close a consolidated object: everywhere / new variant / cancel)

    /// The box a consolidated object set to "ask" raises when its edit is closed with a CHANGED content
    /// and other instances use it: apply the change everywhere, or leave for a new variant (the others
    /// stay as they were). nil = cancel — the session stays open, nothing was done. The "Remember" box
    /// (an `NSAlert` suppression button) sets the object's own `closeMode` to the chosen answer when
    /// the closing succeeds (@see `finishCloseConsolidate`), so the box is not asked again; the setting
    /// stays editable in the synoptic's header selector.
    ///
    /// The automatic policies answer like the other questions of this file: `assume_yes` takes the first
    /// button (everywhere — the historical closing) and never remembers, `assume_no` cancels; a session
    /// with no interface cancels (nobody to ask, and nothing must be decided in silence).
    func askConsolidateClose(name: String, others: Int) -> (mode: ConsolidateCloseMode, remember: Bool)? {
        let title = L("consolidate.close.title", name)
        let info = Ln("consolidate.close.info", others, others)
        if cannotAsk(title, info, hint: "pass mode: propagate or variant") { return nil }
        switch dialogPolicy {
        case .assumeYes:
            recordDialog(title, info, answer: "everywhere")
            return (.propagate, false)
        case .assumeNo:
            recordDialog(title, info, answer: "cancel")
            return nil
        case .ask:
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            alert.alertStyle = .informational
            alert.addButton(withTitle: L("consolidate.close.everywhere"))
            alert.addButton(withTitle: L("consolidate.close.newVariant"))
            let cancel = alert.addButton(withTitle: L("common.cancel"))
            cancel.keyEquivalent = "\u{1b}"
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("consolidate.close.remember")
            Diag.log(.dlg, "question affichée : \(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200))")
            let response = alert.runModal()
            let remember = alert.suppressionButton?.state == .on
            switch response {
            case .alertFirstButtonReturn:  return (.propagate, remember)
            case .alertSecondButtonReturn: return (.variant, remember)
            default:                       return nil
            }
        }
    }

    // MARK: - Ask (a choice from a list)

    /// A choice among several titles. Returns the chosen index, or `nil` if cancelled.
    /// `assumeYes` takes the FIRST — the callers' order is meaningful (the toolbar's order, Main
    /// at the head), so the first is the least surprising default.
    func choose(_ title: String,
                _ info: String,
                options: [String],
                confirmTitle: String,
                cancelTitle: String = L("common.cancel"),
                hint: String? = nil) -> Int? {
        guard !options.isEmpty else { return nil }
        if cannotAsk(title, info, hint: hint) { return nil }
        switch dialogPolicy {
        case .assumeYes:
            recordDialog(title, info, answer: options[0])
            return 0
        case .assumeNo:
            recordDialog(title, info, answer: "cancel")
            return nil
        case .ask:
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 25),
                                      pullsDown: false)
            for option in options { popup.addItem(withTitle: option) }
            popup.selectItem(at: 0)

            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            alert.alertStyle = .informational
            alert.accessoryView = popup
            alert.addButton(withTitle: confirmTitle)
            alert.addButton(withTitle: cancelTitle)
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            return popup.indexOfSelectedItem.clamped(to: 0...(options.count - 1))
        }
    }
}
