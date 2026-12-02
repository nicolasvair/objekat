import SwiftUI
import AppKit

// The text field of a NAME TEMPLATE, in the export window — an `NSTextField` rather than SwiftUI's
// `TextField`, for one reason: a chip ("{date}") clicked beside it must INSERT its key where the caret
// was, and SwiftUI gives no access to the caret.
//
// What it shows is the template as the INTERFACE writes it (`{projet}` in French, the labels of
// `ExportNameTemplate+Labels`); what it hands back to the model is the CANONICAL form (`{project}`, any
// language's alias being accepted — `ExportTemplateEditing.canonical`). The model never holds anything
// but canonical keys, so the project's file reads the same whichever language the app runs in.
//
// THE CARET. A click on a chip is a click elsewhere than the field: the field may have lost the
// focus, and the focus brings a fresh field editor whose selection is "everything". So the coordinator
// keeps the LAST selection the editor had (`NSTextView.didChangeSelectionNotification`, and the one
// it ends editing with), and `ExportTemplateFieldController.insert` hands the focus back, restores
// that selection and types the key through `insertText(_:replacementRange:)` — which is a real
// typing: it lands in the field editor's undo stack and fires `controlTextDidChange` like any key.
// A field that never had the focus has no selection to restore: the key goes at the END.
//
// WHILE IT IS BEING EDITED the field is not rewritten from the model unless the model means something
// else than the text it holds (`{projet}` typed in an English interface is stored `{project}`: the
// field keeps what the hand typed, and only when editing ends is it written the interface's way).
// Rewriting under the hand would throw the caret to the end at every key.

/// What the window holds on to, to write into the field from a chip.
final class ExportTemplateFieldController {
    fileprivate weak var field: NSTextField?
    /// The last selection the field editor had (UTF-16, as `NSRange`), nil before the first focus.
    fileprivate(set) var lastSelection: NSRange?
    /// Where a text goes when there is no window to type into (the canonical form).
    fileprivate var deliver: ((String) -> Void)?

    /// Types `piece` at the caret (over the selection, if there is one). @see the head of the file.
    func insert(_ piece: String) {
        guard let field else { return }
        if field.window != nil {
            let wasEditing = field.currentEditor() != nil
            if !wasEditing { field.window?.makeFirstResponder(field) }
            if let editor = field.currentEditor() as? NSTextView {
                let length = (editor.string as NSString).length
                var range = editor.selectedRange
                if !wasEditing {
                    // A fresh editor has "everything" selected; the caret the hand left is what counts.
                    if let last = lastSelection, last.location <= length {
                        range = NSRange(location: last.location, length: min(last.length, length - last.location))
                    } else {
                        range = NSRange(location: length, length: 0)
                    }
                    editor.setSelectedRange(range)
                }
                editor.insertText(piece, replacementRange: range)
                lastSelection = editor.selectedRange
                return
            }
        }
        // No window (or no editor to be had): the same arithmetic, on the text itself.
        let edit = ExportTemplateEditing.insert(piece, into: field.stringValue, selection: lastSelection)
        field.stringValue = edit.text
        lastSelection = NSRange(location: edit.caret, length: 0)
        deliver?(ExportTemplateEditing.canonical(fromDisplayed: edit.text))
    }
}

struct ExportTemplateField: NSViewRepresentable {
    /// The model's template, canonical keys.
    let canonical: String
    /// Orange border: the template holds a `{key}` that names nothing.
    let invalid: Bool
    let controller: ExportTemplateFieldController
    /// The typed text, back into canonical keys.
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: Self.shown(canonical))
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: 11)
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.wantsLayer = true
        field.layer?.cornerRadius = 5
        controller.field = field
        controller.deliver = { [weak coordinator = context.coordinator] text in
            coordinator?.parent.onChange(text)
        }
        context.coordinator.field = field
        context.coordinator.observeSelection()
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        controller.field = field
        let wanted = Self.shown(canonical)
        if field.currentEditor() != nil {
            // The hand has it: only rewrite what no longer means the same.
            if ExportTemplateEditing.canonical(fromDisplayed: field.stringValue) != canonical {
                field.stringValue = wanted
            }
        } else if field.stringValue != wanted {
            field.stringValue = wanted
        }
        field.layer?.borderWidth = invalid ? 1.5 : 0
        field.layer?.borderColor = NSColor.systemOrange.cgColor
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    /// The canonical template as the interface writes it.
    fileprivate static func shown(_ canonical: String) -> String {
        ExportTemplateEditing.displayed(canonical: canonical, label: { $0.label })
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ExportTemplateField
        weak var field: NSTextField?
        private var selectionObserver: NSObjectProtocol?

        init(_ parent: ExportTemplateField) { self.parent = parent }

        deinit { stopObserving() }

        /// Keeps the controller's idea of the caret current: every move of the selection in THIS
        /// field's editor (a click, an arrow, a typed key).
        func observeSelection() {
            stopObserving()
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let field = self.field,
                      let editor = note.object as? NSTextView,
                      editor === field.currentEditor() else { return }
                self.parent.controller.setLastSelection(editor.selectedRange)
            }
        }

        func stopObserving() {
            if let o = selectionObserver { NotificationCenter.default.removeObserver(o) }
            selectionObserver = nil
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.onChange(ExportTemplateEditing.canonical(fromDisplayed: field.stringValue))
        }

        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            if let editor = note.userInfo?["NSFieldEditor"] as? NSTextView {
                parent.controller.setLastSelection(editor.selectedRange)
            }
            // Editing is over: the text is written the interface's way (`{project}` → `{projet}`).
            let canonical = ExportTemplateEditing.canonical(fromDisplayed: field.stringValue)
            field.stringValue = ExportTemplateField.shown(canonical)
        }
    }
}

extension ExportTemplateFieldController {
    fileprivate func setLastSelection(_ range: NSRange) { lastSelection = range }
}
