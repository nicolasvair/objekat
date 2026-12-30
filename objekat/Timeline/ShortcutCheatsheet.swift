import SwiftUI
import AppKit

// MARK: - Context

/// What the cheat sheet shows: the shortcuts of a TOOL (its key being held) or those of a HELD
/// COMBINATION OF MODIFIERS (⌘, ⌘⇧, ⌥…).
enum CheatsheetContext: Equatable, Sendable {
    case tool(ActiveTool)
    /// `NSEvent.ModifierFlags.rawValue` restricted to ⌘⇧⌥⌃ (the type is not Equatable/Sendable).
    case modifiers(UInt)
}

/// One row of the cheat sheet: the combination on the left, what it does on the right.
struct ShortcutRow: Identifiable {
    let id = UUID()
    let keys: String
    let label: String
}

struct ShortcutSection: Identifiable {
    let id = UUID()
    let title: String
    let rows: [ShortcutRow]
}

// MARK: - Content

/// The shortcut table, written by hand and kept in step with `TimelineKeyHandler`,
/// `TimelineView+TapHandler`, `TimelineView+DragHandler` and `objekatApp`'s menu.
enum ShortcutCheatsheet {

    static func title(for context: CheatsheetContext) -> String {
        switch context {
        case .tool(let t):        return L("cheatsheet.toolTitle", toolName(t))
        case .modifiers(let raw): return modifierGlyphs(raw)
        }
    }

    static func sections(for context: CheatsheetContext) -> [ShortcutSection] {
        switch context {
        case .tool(let t):        return toolSections(t)
        case .modifiers(let raw): return modifierSections(raw)
        }
    }

    // MARK: Tools

    static func toolName(_ tool: ActiveTool) -> String {
        switch tool {
        case .toolSelection:  return L("tool.edit.help")
        case .toolCut:        return L("tool.cut.name")
        case .toolVolume:     return L("tool.volume.help")
        case .toolPan:        return L("tool.pan.help")
        case .toolAux:        return L("tool.aux.help")
        case .toolStemAssign: return L("tool.stem.name")
        case .toolFX:         return L("tool.fx.help")
        case .toolExtension(let folder): return folder      // no sheet of its own
        }
    }

    /// A key's cheat sheet only shows what THAT key opens: the global shortcuts (transport, zoom,
    /// solo, changing tool) are not repeated in every tool — drowned in the list, they made it
    /// unreadable.
    private static func toolSections(_ tool: ActiveTool) -> [ShortcutSection] {
        switch tool {
        // Edit, the tool everything goes back to: the BARE keys, the ones no other sheet carries
        // (I-APP-02: every shortcut is written somewhere). No mouse gesture: that list was removed on
        // 2026-08-31, it read like a manual.
        case .toolSelection:
            return [
                ShortcutSection(title: L("cheatsheet.section.keyboard"), rows: [
                    declared("shortcut.transport.playStop"),
                    declared("shortcut.transport.toStart"),
                    declared("shortcut.transport.loop"),
                    declared("shortcut.nav.zoomOut"),
                    declared("shortcut.nav.zoomIn"),
                    ShortcutRow(keys: "↑ · ↓", label: L("cheatsheet.edit.arrows")),
                    declared("shortcut.edit.delete"),
                    ShortcutRow(keys: "⎋", label: L("cheatsheet.edit.escape")),
                ]),
                ShortcutSection(title: L("cheatsheet.section.tools"), rows: [
                    declared("shortcut.tool.cut"), declared("shortcut.tool.volume"),
                    declared("shortcut.tool.pan"), declared("shortcut.tool.aux"),
                    declared("shortcut.tool.fx"), declared("shortcut.tool.stemAssign"),
                    ShortcutRow(keys: L("cheatsheet.keys.shiftTool"), label: L("cheatsheet.edit.lockTool")),
                ]),
                ShortcutSection(title: L("cheatsheet.section.solo"), rows: [
                    ShortcutRow(keys: L("cheatsheet.keys.soloHeld"), label: L("cheatsheet.solo.held")),
                    ShortcutRow(keys: "S + ⏎", label: L("cheatsheet.solo.keep")),
                    ShortcutRow(keys: "S + 1…9", label: L("cheatsheet.solo.stem")),
                    ShortcutRow(keys: "S + ⌫ · ⎋", label: L("cheatsheet.solo.clear")),
                ]),
            ]
        // The mouse has moved into a tooltip on the block, like Volume and Pan (@see toolZoneHelp).
        case .toolCut:
            return [
                ShortcutSection(title: L("cheatsheet.section.keyboard"), rows: [
                    ShortcutRow(keys: "⏎", label: L("cheatsheet.cut.atCursor")),
                    ShortcutRow(keys: "⏎", label: L("cheatsheet.cut.atSelection")),
                    ShortcutRow(keys: "⌥⌫", label: L("cheatsheet.ripple.delete")),
                ]),
                // The ONE mouse gesture that does not read off the block: ⌥ changes the nature of
                // the cut by dragging instead of naming a zone of it, so no tooltip could carry it.
                ShortcutSection(title: L("cheatsheet.section.mouse"), rows: [
                    ShortcutRow(keys: L("cheatsheet.keys.optDragSide"),
                                label: L("cheatsheet.ripple.cut")),
                ]),
            ]
        // The mouse has moved into tooltips, laid on the zones of the block itself: the gesture
        // reads where it is made (@see TimelineView.toolZoneHelp). What is left here is the keyboard,
        // which has nowhere else to show itself.
        case .toolVolume:
            return [
                ShortcutSection(title: L("cheatsheet.section.keyboard"), rows: [
                    ShortcutRow(keys: "↑ · ↓", label: "± 1 dB"),
                    ShortcutRow(keys: "⇧ ↑ · ↓", label: "± 0.5 dB"),
                    ShortcutRow(keys: "⌘ ↑ · ↓", label: "± 3 dB"),
                    ShortcutRow(keys: "M", label: L("cheatsheet.volume.mute")),
                    ShortcutRow(keys: "⌫", label: L("cheatsheet.volume.reset")),
                ]),
            ]
        // The mouse has moved into a tooltip on the block, like Volume (@see toolZoneHelp).
        case .toolPan:
            return [
                ShortcutSection(title: L("cheatsheet.section.keyboard"), rows: [
                    ShortcutRow(keys: "↑ · ↓", label: "± 10 %"),
                    ShortcutRow(keys: "⌫", label: L("cheatsheet.pan.reset")),
                ]),
            ]
        // Aux: the list was removed on 2026-08-31. Everything there was done with the mouse, and the
        // mouse now documents itself on the object — but the aux's gestures aim at the send KNOBS
        // (@see sendRowHit), not at a block's zones: their tooltips are still to be written.
        // Empty ⇒ no panel is shown (@see CheatsheetPanel).
        case .toolAux:
            return []
        // The list was removed on 2026-08-31: the tool has its OWN band (@see
        // TimelineView.stemAssignHUD), carrying the target stem's colour, its muted state, ⏎, M and S.
        // Two bands for one tool was one too many. Empty ⇒ no panel (@see
        // CheatsheetPanel).
        case .toolStemAssign, .toolExtension:
            return []
        // FX: the mouse, whose strip says it on its boxes (their tooltips), and ONE key: H, held
        // with F, puts every plugin editor away (or brings them back).
        case .toolFX:
            return [
                ShortcutSection(title: L("cheatsheet.section.keyboard"), rows: [
                    ShortcutRow(keys: "F + H", label: L("cheatsheet.fx.hideEditors")),
                ]),
                ShortcutSection(title: L("cheatsheet.section.mouse"), rows: [
                    ShortcutRow(keys: L("cheatsheet.keys.hoverObject"), label: L("cheatsheet.fx.strip")),
                    ShortcutRow(keys: L("cheatsheet.keys.doubleClickBox"), label: L("cheatsheet.fx.openEditor")),
                ]),
            ]
        }
    }

    /// The row of a shortcut `AppShortcutCatalog` declares: its label is written « what it does (keys) ».
    private static func declared(_ key: String) -> ShortcutRow {
        let text = L(key)
        guard text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards) else {
            return ShortcutRow(keys: "", label: text)
        }
        return ShortcutRow(keys: String(text[open.upperBound...].dropLast()), label: String(text[..<open.lowerBound]))
    }

    // MARK: Modifiers

    static func modifierGlyphs(_ raw: UInt) -> String {
        let f = NSEvent.ModifierFlags(rawValue: raw)
        var s = ""
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option)  { s += "⌥" }
        if f.contains(.shift)   { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s.isEmpty ? "—" : s
    }

    private static func modifierSections(_ raw: UInt) -> [ShortcutSection] {
        let f = NSEvent.ModifierFlags(rawValue: raw)
        let cmd = f.contains(.command), shift = f.contains(.shift)
        let opt = f.contains(.option), ctrl = f.contains(.control)

        if cmd && shift && !opt && !ctrl {
            return [ShortcutSection(title: "⌘⇧", rows: [
                ShortcutRow(keys: "⌘⇧Z", label: L("cheatsheet.redo")),
                ShortcutRow(keys: "⌘⇧S", label: L("cheatsheet.saveAs")),
                ShortcutRow(keys: "⌘⇧R", label: L("cheatsheet.record")),
                ShortcutRow(keys: "⎋", label: L("cheatsheet.record.escDisarm")),
            ])]
        }
        if cmd && !shift && !opt && !ctrl {
            // Two sections cut down to one: the shortcuts EVERY macOS app shares
            // (⌘Z, ⌘X/C/V, ⌘S, ⌘N/O…) do not have to be relearned here. What is left are those
            // that belong to Objekat.
            return [ShortcutSection(title: "⌘", rows: [
                ShortcutRow(keys: "⌘Z", label: L("cheatsheet.undo")),
                declared("shortcut.edit.cut"), declared("shortcut.edit.copy"),
                declared("shortcut.edit.paste"), declared("shortcut.edit.duplicate"),
                declared("shortcut.edit.selectAll"),
                declared("shortcut.tab.go"),
                declared("shortcut.system.hide"), declared("shortcut.system.minimize"),
                ShortcutRow(keys: "⌘G", label: L("cheatsheet.group")),
                ShortcutRow(keys: "⌘L", label: L("cheatsheet.loopSelection")),
                ShortcutRow(keys: "⌘R", label: L("cheatsheet.rename")),
                ShortcutRow(keys: L("cheatsheet.keys.cmdHeld"), label: L("cheatsheet.invertSnap")),
                ShortcutRow(keys: "⌘↑ · ⌘↓", label: L("cheatsheet.transposeOctave")),
                ShortcutRow(keys: "mouse wheel", label: L("cheatsheet.zoomWheel")),
            ])]
        }
        if shift && !cmd && !opt && !ctrl {
            // ⇧ is the fine adjustment of every value (22 October 2026); zoom and the transport's
            // pause moved to ⌘ and ⌥.
            return [ShortcutSection(title: "⇧", rows: [
                ShortcutRow(keys: L("cheatsheet.keys.shiftHeld"), label: L("cheatsheet.fineAdjust")),
                ShortcutRow(keys: "⇧↑ · ⇧↓", label: L("cheatsheet.transposeSemitone")),
            ])]
        }
        if ctrl && !cmd && !opt {
            return [ShortcutSection(title: "⌃", rows: [declared("shortcut.tab.next"),
                                                       declared("shortcut.tab.previous")])]
        }
        if cmd && opt && !shift && !ctrl {
            return [ShortcutSection(title: "⌥⌘", rows: [declared("shortcut.edit.duplicateTime"),
                                                        declared("shortcut.system.hideOthers")])]
        }
        if opt && !cmd && !shift && !ctrl {
            // The two '⌥ = copy' rows have moved into the move band, which says them DURING the
            // gesture and shows which one is held (@see TimelineView.moveDragHUD).
            return [ShortcutSection(title: "⌥", rows: [
                ShortcutRow(keys: L("cheatsheet.keys.optSpace"), label: L("cheatsheet.pauseResume")),
                ShortcutRow(keys: "⌥T · ⌥R", label: L("cheatsheet.zoomVertical")),
                ShortcutRow(keys: L("cheatsheet.keys.optDragTop"),
                            label: L("cheatsheet.slip")),
                ShortcutRow(keys: "⌥⌫", label: L("cheatsheet.ripple.delete")),
                ShortcutRow(keys: L("cheatsheet.keys.optDragFade"),
                            label: L("cheatsheet.fade.sCurve")),
                ShortcutRow(keys: L("cheatsheet.keys.optDragCrossfade"),
                            label: L("cheatsheet.crossfade.sCurve")),
                ShortcutRow(keys: L("cheatsheet.keys.optClickRuler"),
                            label: L("cheatsheet.playheadJump")),
                ShortcutRow(keys: L("cheatsheet.keys.optDoubleClickCurve"),
                            label: L("cheatsheet.automation.straighten")),
            ])]
        }
        // Any other combination: nothing to say. We do NOT put up a 'no shortcut' panel — an empty
        // panel is one panel too many. `CheatsheetPanel` renders nothing on [].
        return []
    }
}

// MARK: - Panel

/// The shortcuts panel, shown after ~0.6 s of holding a tool key or a modifier. Purely
/// informative: it disappears on release.
struct CheatsheetPanel: View {
    let context: CheatsheetContext

    @ViewBuilder
    var body: some View {
        let sections = ShortcutCheatsheet.sections(for: context)
        // A context with no row at all shows NOTHING: an empty frame carrying a title and
        // 'release to close' would read as a fault.
        if sections.isEmpty {
            EmptyView()
        } else {
        // A two-column grid set on its content (no more fixed-width key column): the panel is only
        // as big as what it says, and sits at the bottom of the view.
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(ShortcutCheatsheet.title(for: context))
                    .font(.system(size: 12, weight: .bold))
                Text(L("cheatsheet.releaseToClose"))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 18) {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(section.title.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 1)
                        if #available(macOS 13, *) {
                            Grid(alignment: .leadingFirstTextBaseline,
                                 horizontalSpacing: 8, verticalSpacing: 3) {
                                ForEach(section.rows) { row in
                                    GridRow {
                                        Text(row.keys)
                                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                            .gridColumnAlignment(.trailing)
                                        Text(row.label)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } else {
                            // No `Grid` below macOS 13: a row per line, the keys in a fixed column.
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(section.rows) { row in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(row.keys)
                                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                            .frame(width: 96, alignment: .trailing)
                                        Text(row.label)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
        .shadow(radius: 12, y: 4)
        .allowsHitTesting(false)
        }
    }
}

// MARK: - Key hold

/// Schedules the cheat sheet's appearance after a hold delay: a normal keystroke (changing
/// tool, triggering ⌘Z) must show nothing. It lives in the keyboard monitor's closure, like
/// `SoloChordState`.
final class CheatsheetHold {
    /// The hold delay before showing.
    static let delay: TimeInterval = 0.6

    private var work: DispatchWorkItem?

    /// `context == nil` cancels the hold under way and hides the panel.
    func schedule(_ context: CheatsheetContext?, in vm: EditViewModel) {
        work?.cancel()
        work = nil
        guard let context else {
            DispatchQueue.main.async { vm.cheatsheet = nil }
            return
        }
        let item = DispatchWorkItem {
            MainActor.assumeIsolated { vm.cheatsheet = context }
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: item)
    }
}
