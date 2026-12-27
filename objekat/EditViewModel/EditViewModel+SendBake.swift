import AppKit

// Sends that tap inside a chain, at the moment the chain is baked (docs/plan_sends_rework.md §A.i,
// Q-U6). The rule and the model transformation are `SendBakePolicy` (pure); this is the view-model's
// side: the question, the write, the engine.
//
// Hooked at the ENTRY of every operation that bakes an object: `consolidate(groupID:)`,
// `consolidateClip`, `consolidateEachInSelection`, `consolidateSelectionAsLinkedInstances`.
// It runs BEFORE the first mutation of the operation, so a "Cancel" leaves the project untouched, and
// the existing bake path is otherwise unchanged.

extension EditViewModel {

    /// What baking these objects breaks: their own sends, and those of a group's children that go outside it.
    func midChainSends(of ids: [UUID]) -> [SendBakePolicy.Concerned] {
        var seen = Set<UUID>()
        let objects = ids.filter { seen.insert($0).inserted }.compactMap { find(id: $0) }
        return SendBakePolicy.concerned(in: objects)
    }

    /// Settles the concerned sends of `ids` before they are baked. True if the operation may go on:
    /// nothing was concerned, or the choice was applied. False if the operation must NOT start
    /// (refused, cancelled, or no way to ask) — nothing has been changed then.
    ///
    ///   • `choice == nil` is the hand's path: an alert offers Fold / Delete / Cancel. Without an
    ///     interface or under an automatic dialogue policy nobody can answer, and both other choices
    ///     change what is heard without anyone having seen it: it is a refusal, journalled.
    ///   • an explicit choice is the API's (`mid_chain_sends`); `refuse` leaves everything as it is.
    ///
    /// The change is ONE undo point taken before it (the convention), distinct from the bake's own,
    /// which is pushed when the render lands.
    @discardableResult
    func resolveMidChainSends(for ids: [UUID], choice: SendBakePolicy.Choice? = nil) -> Bool {
        let concerned = midChainSends(of: ids)
        guard !concerned.isEmpty else { return true }

        let decided: SendBakePolicy.Choice
        if let choice {
            decided = choice
        } else if let asked = askMidChainSends(concerned) {
            decided = asked
        } else {
            return false
        }
        guard decided != .refuse else {
            NSLog("[BAKE] refused: %d send(s) tap inside the chain (mid_chain_sends = refuse)", concerned.count)
            return false
        }

        let own = concerned.filter { !$0.isLost }
        guard !own.isEmpty else { return true }        // only the children's: the bake takes them, nothing to rewrite
        pushUndo()
        let owners = Array(Set(own.map(\.objectID)))
        for id in owners {
            let hadMarker = find(id: id).map { o in
                ObjectPlugin.containsSendMarker(in: o.plugins) { _ in true }
            } ?? false
            update(id: id) { $0 = SendBakePolicy.resolve($0, choice: decided) }
            if hadMarker { recompileForSendMarker(id) }
        }
        for c in own { syncSendEngine(objectID: c.objectID, auxID: c.auxID) }
        scheduleBridgeSync()
        isDirty = true
        return true
    }

    /// The hand's question. nil = cancel (or: nobody can answer).
    private func askMidChainSends(_ concerned: [SendBakePolicy.Concerned]) -> SendBakePolicy.Choice? {
        func list(_ sends: [SendBakePolicy.Concerned]) -> String {
            let maxLines = 8
            var lines = sends.prefix(maxLines).map { c -> String in
                let aux = find(id: c.auxID)?.displayName ?? "?"
                let at: String
                switch c.position {
                case .input:     at = L("sendBake.at.input")
                case .chain:     at = L("sendBake.at.chain")
                case .end where c.isLost: return "\u{2022} " + L("sendBake.line.plain", c.objectName, aux)
                case .end:       at = L("sendBake.at.unfollowed")
                }
                return "\u{2022} " + L("sendBake.line", c.objectName, aux, at)
            }
            if sends.count > maxLines { lines.append("\u{2026}") }
            return lines.joined(separator: "\n")
        }
        let own = concerned.filter { !$0.isLost }, lost = concerned.filter(\.isLost)
        let title = L(own.isEmpty ? "sendBake.lost.title" : "sendBake.title")
        let info = [own.isEmpty ? nil : L("sendBake.info", list(own)), lost.isEmpty ? nil : L("sendBake.lost.info", list(lost))]
            .compactMap { $0 }.joined(separator: "\n\n")

        if cannotAsk(title, info, hint: "pass mid_chain_sends: fold or remove") { return nil }
        guard dialogPolicy == .ask else {
            recordDialog(title, info, answer: "refused")
            return nil
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: L(own.isEmpty ? "sendBake.lost.go" : "sendBake.fold"))
        if !own.isEmpty { alert.addButton(withTitle: L("sendBake.remove")) }
        let cancel = alert.addButton(withTitle: L("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn:  return .fold
        case .alertSecondButtonReturn: return own.isEmpty ? nil : .remove
        default:                       return nil
        }
    }
}
