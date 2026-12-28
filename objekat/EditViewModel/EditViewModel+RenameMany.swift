import AppKit

// Renaming SEVERAL objects at once (11 December 2026). ⌘R with several objects selected — in the timeline or
// in the sound list — asks for ONE name in an alert (OK / Cancel) and gives it to all of them, numbered in the
// order they play: « Kick 1 », « Kick 2 »… One undo point for the batch.

@MainActor
extension EditViewModel {

    /// `ids` in the order they play: start, then lane (the higher row first), then stored order — a TOTAL order,
    /// `sort` not being stable in Swift.
    func objectsInTimeOrder(_ ids: [UUID]) -> [UUID] {
        let found = ids.enumerated().compactMap { i, id in find(id: id).map { (i, id, $0) } }
        return found.sorted { a, b in
            if a.2.startTime != b.2.startTime { return a.2.startTime < b.2.startTime }
            if a.2.lane != b.2.lane { return a.2.lane < b.2.lane }
            return a.0 < b.0
        }.map(\.1)
    }

    /// « base 1 », « base 2 »… in time order, ONE undo point. An empty base does nothing. Returns the ids renamed,
    /// in the order they were numbered.
    @discardableResult
    func renameObjectsNumbered(_ ids: [UUID], base: String) -> [UUID] {
        let name = base.trimmingCharacters(in: .whitespaces)
        let ordered = objectsInTimeOrder(ids)
        guard !name.isEmpty, !ordered.isEmpty else { return [] }
        pushUndo()
        for (i, id) in ordered.enumerated() { applyObjectRename(id: id, label: "\(name) \(i + 1)") }
        return ordered
    }

    /// The name the field opens on: the first object's (in time order), a trailing number taken off — renaming
    /// « Kick 1, Kick 2 » again starts from « Kick ».
    func renameManySuggestion(_ ids: [UUID]) -> String {
        guard let first = objectsInTimeOrder(ids).first, let o = find(id: first) else { return "" }
        let name = displayName(of: o)
        if let r = name.range(of: #"\s+\d+$"#, options: .regularExpression) { return String(name[..<r.lowerBound]) }
        return name
    }

    /// The alert of ⌘R on several objects. Headless (an automatic dialogue policy) it is journalled and answered
    /// with the suggested name or not at all, like every other question of the app.
    func presentRenameMany(_ ids: [UUID]) {
        let title = L("rename.many.title", ids.count)
        let info = L("rename.many.info")
        let suggestion = renameManySuggestion(ids)
        if cannotAsk(title, info, hint: "use object.rename_many with a name") { return }
        switch dialogPolicy {
        case .assumeYes:
            recordDialog(title, info, answer: "yes")
            renameObjectsNumbered(ids, base: suggestion)
        case .assumeNo:
            recordDialog(title, info, answer: "no")
        case .ask:
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.stringValue = suggestion
            alert.accessoryView = field
            alert.addButton(withTitle: L("rename.many.ok"))
            alert.addButton(withTitle: L("common.cancel"))
            alert.window.initialFirstResponder = field
            if alert.runModal() == .alertFirstButtonReturn {
                renameObjectsNumbered(ids, base: field.stringValue)
            }
        }
    }
}
