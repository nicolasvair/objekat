//
//  OBJRustPluginHost.h  (MRC)
//
//  An isolated plugin's host process: this same binary, relaunched as `pluginhost` (@see main.swift, remote.h). Here, the
//  windows it shows. They are the app's own (OBJPluginEditorWindow), OBJEKAT's controls included: nobody can draw in another
//  process's window, so the host lays them itself, from the state the app sends (@see EditorChrome.swift). Included by OBJRustEngine.mm, outside the @implementation.
//

#pragma once

/// What a host says of a window (`kWindowIs`), and the keys it hands back (`kKey`).
enum { OBJAwayAsks = 1, OBJAwayMoved, OBJAwayCross, OBJAwaySaid, OBJAwayLayout };

/// The controls, given by the Swift side of this process (@see PluginHostControls).
static NSView* (^gHostControl)(NSString*, OBJEditorPlace) = nil;
static void (^gHostState)(NSString*, NSData*) = nil;
static void (^gHostGone)(NSString*) = nil;
void objSetPluginHostControls(NSView* (^view)(NSString*, OBJEditorPlace), void (^state)(NSString*, NSData*), void (^gone)(NSString*)) {
    gHostControl = [view copy]; gHostState = [state copy]; gHostGone = [gone copy];      // once, for the life of the process
}
static NSData* objDataOf(const juce::MemoryBlock& b) { return [NSData dataWithBytes:b.getData() length:b.getSize()]; }
static juce::MemoryBlock objRestOf(juce::MemoryInputStream& in) { juce::MemoryBlock b; in.readIntoMemoryBlock(b); return b; }
static NSWindow* objWindowOf(juce::DocumentWindow& w) { void* v = w.getWindowHandle(); return v ? [(__bridge NSView*) v window] : nil; }

struct OBJHostWindows : oprust::HostWindows {
    struct One { std::unique_ptr<juce::DocumentWindow> w; NSObject *moved = nil, *sized = nil; std::string key; };
    std::map<int, One> all; std::set<unsigned short> down; int current = -1; bool unseen = false;

    void tell(int id, int op, int a, const juce::MemoryBlock& b = {}) { oprust::Msg m; m.op = op; m.id = id; m.a = a; send(m, b); }
    void where(int id, int what) {
        auto it = all.find(id); NSWindow* n = it == all.end() ? nil : objWindowOf(*it->second.w); if (!n) return;
        const NSRect f = n.frame; juce::MemoryOutputStream o; for (double v : { f.origin.x, f.origin.y, f.size.width, f.size.height }) o.writeDouble(v);
        o.writeBool([NSEvent pressedMouseButtons] != 0 || [NSApp currentEvent].type == NSEventTypeLeftMouseUp);      // a hand did it
        tell(id, oprust::kWindowIs, what, o.getMemoryBlock());
    }
    void command(int id, juce::AudioPluginInstance& p, int what, juce::MemoryInputStream& in) override {
        if (what == Hear) { objhand::hear(p); return; }
        if (what == Open) { open(id, p, in); return; }
        auto it = all.find(id); if (it == all.end()) return; auto& w = *it->second.w;
        if (what == Place) { const double x = in.readDouble(), y = in.readDouble(); const bool quiet = in.readBool(); if (NSWindow* n = objWindowOf(w)) { [n setFrameOrigin:NSMakePoint(x, y)]; n.alphaValue = 1; where(id, OBJAwayMoved); } if (!quiet) front(w); }
        else if (what == Close) drop(id);
        else if (what == Controls) { if (gHostState) gHostState(rustKey(it->second), objDataOf(objRestOf(in))); }
        else if (what == Play) say(it->second.key, objRestOf(in));
        else if (what == Layout) { NSData* d = [NSJSONSerialization dataWithJSONObject:objPluginEditorLayout(w) options:0 error:nil]; tell(id, oprust::kWindowIs, OBJAwayLayout, { d.bytes, d.length }); }
        else if (unseen) return;
        else if (what == Hide) w.setVisible(false);
        else if (what == Show) w.setVisible(true);
        else if (what == Front) { w.setVisible(true); front(w); }
        else if (what == Float || what == Sink) w.setAlwaysOnTop(what == Float);
    }
    static NSString* rustKey(const One& o) { return [NSString stringWithUTF8String:o.key.c_str()]; }
    void say(const std::string& key, const juce::MemoryBlock& action) { for (auto& [id, o] : all) if (o.key == key) { tell(id, oprust::kWindowIs, OBJAwaySaid, action); return; } }
    void front(juce::DocumentWindow& w) { if (unseen) return; [NSApp activateIgnoringOtherApps:YES]; w.toFront(true); }
    void open(int id, juce::AudioPluginInstance& p, juce::MemoryInputStream& in) {
        const auto key = in.readString(); const auto title = in.readString(); const int colour = in.readInt(); const bool floating = in.readBool(); const auto state = objRestOf(in);
        if (auto it = all.find(id); it != all.end()) { it->second.w->setVisible(true); front(*it->second.w); return; }
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:unseen ? NSApplicationActivationPolicyProhibited : NSApplicationActivationPolicyAccessory];
        auto* editor = p.createEditorIfNeeded(); if (!editor) { tell(id, oprust::kWindowIs, OBJAwayCross); return; }
        // What the controls show first: their views are asked for as the window is made.
        if (gHostState && state.getSize() > 0) gHostState([NSString stringWithUTF8String:key.toRawUTF8()], objDataOf(state));
        auto& one = all[id]; one.key = key.toStdString(); one.w.reset(objMakePluginEditorWindow(key.toStdString(), title, editor, false, floating, colour, {}, [this, id] { tell(id, oprust::kWindowIs, OBJAwayCross); }));
        NSWindow* n = objWindowOf(*one.w); if (!n) return;
        n.alphaValue = 0; where(id, OBJAwayAsks);      // the app alone knows where it goes: shown once it has said so
        auto follow = [&](NSString* name) { return [[[NSNotificationCenter defaultCenter] addObserverForName:name object:n queue:nil usingBlock:^(NSNotification*) { where(id, OBJAwayMoved); }] retain]; };
        one.moved = follow(NSWindowDidMoveNotification); one.sized = follow(NSWindowDidResizeNotification);
    }
    void drop(int id) override {
        auto it = all.find(id); if (it == all.end()) return; auto one = std::move(it->second); all.erase(it);
        for (NSObject* o : { one.moved, one.sized }) if (o) { [[NSNotificationCenter defaultCenter] removeObserver:o]; [o release]; }
        one.w.reset(); if (gHostGone) gHostGone(rustKey(one));
    }
    int owner(NSEvent* e) override { NSWindow* n = e.window; if (n) for (auto& [id, o] : all) if (objWindowOf(*o.w) == n) return current = id; return -1; }
    /// A key the plugin did not want goes to the timeline, as it does from a window of the app's own; its release follows.
    void key(NSEvent* e) {
        juce::MemoryOutputStream o; o.writeInt((int) e.type); o.writeInt(e.keyCode); o.writeInt64((juce::int64) e.modifierFlags); o.writeBool(e.type == NSEventTypeKeyDown && e.isARepeat);
        o.writeString(juce::String::fromUTF8(e.characters.UTF8String ?: "")); o.writeString(juce::String::fromUTF8(e.charactersIgnoringModifiers.UTF8String ?: ""));
        tell(current, oprust::kKey, 0, o.getMemoryBlock());
    }
    bool event(NSEvent* e) override { if (e.type == NSEventTypeKeyUp && down.erase(e.keyCode) > 0) key(e); return false; }
};

static OBJHostWindows* gHostWindows = nullptr;
void objPluginHostSay(NSString* key, NSData* action) { if (gHostWindows) gHostWindows->say(key.UTF8String, { action.bytes, action.length }); }

/// The whole life of a host process. Never returns.
void objRunPluginHost(int argc, const char* const* argv) {
    std::map<std::string, std::string> a;
    for (int i = 2; i < argc; ++i) { const std::string s = argv[i]; if (const auto k = s.find('='); s.rfind("--", 0) == 0 && k != std::string::npos) a[s.substr(2, k - 2)] = s.substr(k + 1); }
    if (a["windows"] == "1" || a["windows"] == "2") {
        auto w = std::make_unique<OBJHostWindows>(); auto* mine = gHostWindows = w.get(); oprust::gWindows = std::move(w);
        if ((mine->unseen = a["windows"] == "2")) objKeepPluginEditorsUnseen();
        objSetPluginEditorLockViewProvider(^NSView*(NSString* k) { return gHostControl ? gHostControl(k, OBJEditorPlaceLeading) : nil; });
        objSetPluginEditorTitleAccessoryProvider(^NSView*(NSString* k) { return gHostControl ? gHostControl(k, OBJEditorPlaceTrailing) : nil; });
        objSetPluginEditorAccessoryProvider(^NSView*(NSString* k) { return gHostControl ? gHostControl(k, OBJEditorPlaceUnder) : nil; });
        objSetPluginKeyFallback(^BOOL(NSEvent* e) { mine->down.insert(e.keyCode); mine->key(e); return YES; });
    }
    _exit(oprust::pluginHost(a));
}
