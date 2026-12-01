import Perception
import AppKit
import Carbon   // TIS* / UCKeyTranslate: an Apple system framework, so the AGPL rule is unaffected

/// The keyboard layout in use, as the « Computer Keyboard » input needs it: a NAME (AZERTY, QWERTY, or the
/// layout's own name when it is neither) and the letter each PHYSICAL key types, for the tooltips that name the
/// real keys. The decision (which family does this top row spell?) is pure and lives in `KeyboardLayoutName`.
///
/// Refreshed at creation and whenever the system says the selected input source changed (the menu bar's
/// switcher), so a name read through observation renames itself live. Nothing is polled.
@MainActor @Perceptible
final class KeyboardLayoutWatcher {
    static let shared = KeyboardLayoutWatcher()

    /// The name to show; nil when the layout cannot be read (the callers then fall back on the plain name).
    private(set) var name: String?
    private(set) var family: KeyboardLayoutFamily?
    /// keyCode → the character that key types, lowercased, for every key the computer keyboard input uses.
    private var characters: [UInt16: String] = [:]

    @PerceptionIgnored private var observer: NSObjectProtocol?
    /// What each physical key types now (plain and with ⇧), read on demand for the user-key mappings (increment 8) and
    /// dropped whenever the layout changes. Not observed: it is a cache, not a state.
    @PerceptionIgnored private var typedCache: [UInt16: TypedKeys] = [:]
    /// Bumped at every refresh that changed the layout, so what was computed from it (the key conflicts) knows to be redone.
    @PerceptionIgnored private(set) var layoutEpoch = 0

    private init() {
        refresh()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// What the « Computer Keyboard » input is called on screen: « Clavier AZERTY » / « QWERTY keyboard »…, or the
    /// plain localised name when the layout could not be read. The one place that decides it (the Inputs panel,
    /// the synoptic's menu, the zones' names, the API); the internal name `Computer Keyboard` stays the contract.
    var inputDisplayName: String {
        name.map { L("midi.computer_keyboard.layout", $0) } ?? L("midi.computer_keyboard")
    }

    /// The key's character in capitals as the tooltips write it, or "?" when the layout does not give one.
    func label(forKeyCode keyCode: UInt16) -> String {
        characters[keyCode]?.uppercased() ?? "?"
    }

    /// Re-reads the layout. Published properties are only written when they change (they are observed).
    func refresh() {
        let read = Self.readLayout()
        let topRow = KeyboardLayoutName.topRowKeyCodes.map { read.characters[$0] ?? "" }.joined().lowercased()
        let newFamily = KeyboardLayoutName.family(topRow: topRow)
        let newName = KeyboardLayoutName.displayName(family: newFamily, localizedLayoutName: read.localizedName)
        if newFamily != family { family = newFamily }
        if newName != name { name = newName }
        if read.characters != characters { characters = read.characters }
        // The typed keys of the user's mappings are re-read lazily, from the layout in force.
        typedCache.removeAll()
        layoutEpoch += 1   // only called at creation and when the system says the input source changed
    }

    /// What the physical key `keyCode` types in the layout in force: without modifiers and with ⇧ (both lowercased). Cached until
    /// the layout changes. `.none` where the layout gives nothing (no layout data, a function key).
    func typedKeys(forKeyCode keyCode: UInt16) -> TypedKeys {
        if let hit = typedCache[keyCode] { return hit }
        let plain = Self.translate(keyCode: keyCode, shift: false)
        let shifted = Self.translate(keyCode: keyCode, shift: true)
        let typed = TypedKeys(plain: plain, shifted: shifted)
        typedCache[keyCode] = typed
        return typed
    }

    /// One key through `UCKeyTranslate` in the current layout, with or without ⇧ (the display action: dead keys do not compose).
    /// nil for a key that types nothing printable.
    private static func translate(keyCode: UInt16, shift: Bool) -> String? {
        guard var source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        if TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) == nil {
            guard let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
            source = ascii
        }
        guard let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeys: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        let modifierState: UInt32 = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), modifierState,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKeys, buffer.count, &length, &buffer)
        withExtendedLifetime(source) {}
        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: buffer, count: length)
        // A control character (a function key, an arrow) is no letter, no punctuation.
        guard let first = s.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F,
              !(0xF700...0xF8FF).contains(first.value) else { return nil }
        return s.lowercased()
    }

    // MARK: Reading the system

    /// The keyCodes whose character is wanted: the six of the family test and every key the input uses.
    private static var wantedKeyCodes: Set<UInt16> {
        Set(KeyboardLayoutName.topRowKeyCodes)
            .union(ComputerKeyboardMap.noteOffsets.keys)
            .union([ComputerKeyboardMap.octaveDownKeyCode, ComputerKeyboardMap.octaveUpKeyCode])
    }

    private static func readLayout() -> (localizedName: String?, characters: [UInt16: String]) {
        // Both copies come back as implicitly unwrapped Optionals: with no input source at all (a login window, a
        // sandbox) the layout is simply unknown.
        guard var source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return (nil, [:]) }
        // An input method (Japanese, Chinese…) has no layout data of its own: its ASCII-capable layout stands in.
        if TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) == nil {
            guard let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else {
                return (nil, [:])
            }
            source = ascii
        }
        var localizedName: String?
        if let rawName = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) {
            localizedName = Unmanaged<CFString>.fromOpaque(rawName).takeUnretainedValue() as String
        }
        guard let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return (localizedName, [:])
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return (localizedName, [:]) }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)

        var result: [UInt16: String] = [:]
        for keyCode in wantedKeyCodes {
            var deadKeys: UInt32 = 0
            var length = 0
            var buffer = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                        &deadKeys, buffer.count, &length, &buffer)
            guard status == noErr, length > 0 else { continue }
            result[keyCode] = String(utf16CodeUnits: buffer, count: length).lowercased()
        }
        // `source` must outlive every read of its layout data: the reads end here.
        withExtendedLifetime(source) {}
        return (localizedName, result)
    }
}
