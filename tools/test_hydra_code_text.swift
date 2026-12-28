// The text of a shader card's window (@see ShaderCodeText), in a window that is never shown: the keys, its undo, the
// line of a mistake, what it tells the writing session.
//
//     swiftc -parse-as-library -swift-version 5 objekat/Inspector/Synoptic/ShaderCodeText.swift \
//         tools/test_hydra_code_text.swift -o /tmp/hct && /tmp/hct
//
// Exit: 0 if every assertion passes, 1 otherwise.
import AppKit

/// The session, as the text sees it.
@MainActor final class ShaderWriting {
    var texts: [String] = [], ends = 0, isAhead = false
    func typed(_ t: String) { texts.append(t) }
    func end() { ends += 1 }
}

final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true } }

@main struct Main {
    @MainActor static func main() {
        _ = NSApplication.shared
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { fails += 1 } }
        func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        let writing = ShaderWriting(), coordinator = ShaderCodeCoordinator(writing)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scroll = ShaderTextView.scrolling(), text = scroll.documentView as! ShaderTextView
        coordinator.adopt(text, code: "osc(10)\n  .out()")
        scroll.frame = window.contentView!.bounds
        window.contentView!.addSubview(scroll)
        turn()
        check(window.firstResponder !== text, "a card looked at leaves the keyboard")
        window.makeFirstResponder(text)

        text.setSelectedRange(NSRange(location: 7, length: 0))
        text.insertText(" ", replacementRange: text.selectedRange()); turn()
        text.insertText("\"", replacementRange: text.selectedRange()); turn()
        check(text.string == "osc(10) \"\n  .out()", "space and a straight quote are written: \(text.string.debugDescription)")
        check(writing.texts.last == text.string, "the session hears the text")
        text.perform(Selector(("undo:")), with: nil); turn()
        text.perform(Selector(("undo:")), with: nil); turn()
        check(text.string == "osc(10)\n  .out()", "undo takes the typing back: \(text.string.debugDescription)")
        check(writing.texts.last == text.string, "... and the session hears it")
        text.perform(Selector(("redo:")), with: nil); turn()
        check(text.string != "osc(10)\n  .out()", "redo")

        func lit(_ at: Int) -> Bool { text.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: at, effectiveRange: nil) != nil }
        coordinator.show(code: "a\nbc\n\nd", errorLine: 2)
        check(text.string == "a\nbc\n\nd" && !text.history.canUndo, "a code changed elsewhere replaces the text, its undo with it")
        check(!lit(0) && lit(2) && lit(3) && !lit(6), "the line at fault is lit, alone")
        coordinator.show(code: "a\nbc\n\nd", errorLine: 9)
        check(!lit(2), "a line that does not exist lights nothing")
        coordinator.show(code: "a\nbc\n\nd", errorLine: 4)
        text.setSelectedRange(NSRange(location: 0, length: 0)); text.insertText("x", replacementRange: text.selectedRange())
        check(!(0..<8).contains(where: lit), "typing puts it out")
        writing.isAhead = true
        coordinator.show(code: "older", errorLine: nil)
        check(text.string == "xa\nbc\n\nd", "a late answer never overwrites the hand")

        let ends = writing.ends
        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        text.keyDown(with: esc)
        check(window.firstResponder !== text && writing.ends == ends + 1, "Escape gives the keyboard back and ends the session")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window); turn()
        check(writing.ends == ends + 2, "a click in another window ends it too")

        let fresh = ShaderTextView.scrolling()
        (fresh.documentView as! ShaderTextView).takesKeyboard = true
        window.contentView!.addSubview(fresh); turn()
        check(window.firstResponder === fresh.documentView, "a new card takes the keyboard")
        exit(fails == 0 ? 0 : 1)
    }
}
