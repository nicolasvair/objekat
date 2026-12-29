//
//  OBJRustIsolated.h  (MRC)
//
//  The plugins that live in another process (S-PLG-10…): which ones, their hosts, what they say, their windows. Included
//  INSIDE the @implementation of OBJRustEngine.mm, and only there. Main thread, except where it says otherwise.
//

// MARK: Which ones

/// 0: none. 1: the whole session. 2: all but what is heard live. 3: the kinds chosen.
- (void)setPluginIsolation:(NSInteger)mode identifiers:(NSArray<NSString*>*)ids {
    std::set<juce::String> chosen; for (NSString* i in ids) chosen.insert(rustJ(i));
    if (mode == _isolation && chosen == _isolated) return;
    _isolation = mode; _isolated = std::move(chosen);
    if (mode != 0 && !_sandbox) {
        const std::string exe = [[NSBundle mainBundle] executablePath].UTF8String; __unsafe_unretained OBJEngineCore* me = self;
        // Never destroyed, like the engine: an idle host closes by itself, and all of them with the app.
        _sandbox = new oprust::Hosts(exe, 4, _rack->sr, _rack->block, true, (mach_port_t) MACH_PORT_NULL, 1500);
        _sandbox->limitMs = 10000; _sandbox->windows = NSApp.activationPolicy == NSApplicationActivationPolicyRegular;
        _sandbox->onNews = [me] { if (!me->_newsAsked.exchange(true)) dispatch_async(dispatch_get_main_queue(), ^{ me->_newsAsked = false; [me readHostNews]; }); };
        oprust::gAway = _sandbox;
        [self makePlayer:YES];                       // its threads now wait for a plugin no longer than their block
    }
    for (auto& [k, h] : _rack->all) { h->near = false; if (!h->internal) _moving.insert(k); }
    [self syncListening];
}
- (BOOL)isolates:(const oprust::Held&)h {
    if (_isolation == 0 || h.internal) return NO;
    if (_isolation == 3) return _isolated.count(h.identifier) > 0;
    if (_isolation == 1) return YES;
    const auto owner = h.owner.toStdString();
    return !h.near && !_hosts.count(owner) && !_inputGroups.count(owner) && !_groupInputs.count(owner) && !(_mainKey && h.owner == rustJ(_mainKey));
}
/// « Tout sauf le monitoring »: an isolated plugin a monitored signal crosses comes back here, and stays until it is next opened.
- (void)keepListeningNear:(const std::vector<oprust::Listen>&)want {
    const auto& last = _player->last; if (_isolation != 2 || !last || want.empty()) return;
    auto& plan = last->plan; auto at = want;
    for (auto& l : at) { l.node = -1; if (l.name != "*main") l.node = last->find(l.name); else for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_MASTER) l.node = (int) i; }
    const auto live = oprust::Session::liveOf(*last, at);
    const std::function<void(const std::vector<oprust::FxDef>&)> walk = [&](auto& list) { for (auto& f : list) {
        for (int k : f.plugins) if (auto h = _rack->find(plan.plugins[(size_t) k].uid); h && !h->internal && !h->near) { h->near = true; if (h->opening || h->away()) _moving.insert(h->key); }
        for (auto& v : f.voices) walk(v); } };
    for (size_t i = 0; i < live.size(); ++i) if (live[i]) walk(plan.fx[i]);
}
/// Those whose place has changed, with their settings: all that go to a host at once, one of those that come back.
- (void)movePlugins {
    while (!_moving.empty()) {
        auto h = _rack->find(*_moving.begin()); _moving.erase(_moving.begin()); if (!h || (!h->p && !h->opening)) continue;
        const bool want = [self isolates:*h], is = h->opening || h->away(); if (want == is) continue;
        oprust::Rack::read(*h); _rack->reopen(*h, 0); if (!want) { [self needDocument]; return; }
    }
}

// MARK: Their hosts

/// Ten times a second.
- (void)tendHosts {
    if (!_sandbox) return;
    if (_rack->arrivals() > 0 && !_awaitingPlugins) [self needDocument];
    [self movePlugins];
    if (_tends % 5 != 0) return;
    const double now = oprust::Rack::nowMs();
    for (auto& s : _sandbox->stuck()) if (auto& at = _toldStuck[s.seq]; at == 0 || now - at > 60000) { at = now; if (_onPluginNotAnswering) _onPluginNotAnswering(s.seq, rustNS(s.name)); }
}
- (void)stopPluginNotAnswering:(NSInteger)request { if (_sandbox) _sandbox->condemn((int) request); }
- (NSString*)isolatedError:(const oprust::Held&)h { auto* r = h.away(); return r && r->off.load() ? (r->crashed.load() ? @"!crashes" : @"!stopped") : nil; }
/// A plugin switched off after its crashes, or by hand, is given another chance. NO: it was not off.
- (BOOL)restartIsolatedPlugin:(NSString*)key {
    auto* h = [self held:key]; if (!h) return NO;
    if (auto* r = h->away(); r && r->off.load()) { _sandbox->again(*r); return YES; }
    if (h->p || !h->stopped) return NO;
    h->error.clear(); h->stopped = false; _rack->open(*h); return YES;
}
- (void)readHostNews {
    __unsafe_unretained OBJEngineCore* me = self;
    _sandbox->deliver([me](oprust::Remote& r, const oprust::Msg& m, const juce::MemoryBlock& b) { for (auto& [k, h] : me->_rack->all) if (h->p.get() == &r) { [me window:k says:m with:b]; return; } });
}
- (NSDictionary*)pluginIsolationInfo {
    NSMutableDictionary* plugins = [NSMutableDictionary dictionary]; NSMutableArray* pids = [NSMutableArray array]; NSMutableArray* stuck = [NSMutableArray array];
    for (auto& [k, h] : _rack->all) if (!h->internal) { auto* r = h->away();
        plugins[rustNS(k)] = @{ @"name": rustNS(h->name), @"isolated": @((BOOL) (r != nullptr)), @"opening": @((BOOL) (h->opening != nullptr)), @"off": @((BOOL) (r && r->off.load())), @"alive": @((BOOL) (r && r->alive())), @"silent_blocks": @(r ? r->misses.load() : 0), @"latency": @(h->p ? h->p->getLatencySamples() : 0), @"error": rustNS(h->error) }; }
    if (_sandbox) { for (int p : _sandbox->pids()) [pids addObject:@(p)]; for (auto& s : _sandbox->stuck()) [stuck addObject:@{ @"request": @(s.seq), @"name": rustNS(s.name), @"seconds": @(s.ms / 1000) }]; }
    return @{ @"mode": @(_isolation), @"hosts": pids, @"falls": @(_sandbox ? _sandbox->falls.load() : 0), @"not_answering": stuck, @"plugins": plugins, @"moving": @(_moving.size()) };
}
/// The faults of the scenarios. "crash", "hang": in the sound; "freeze", "abort": out of it, the second naming nobody; "latency": `value`
/// samples more; "freeze_open": the next opening in that host.
- (BOOL)debugIsolationFault:(NSString*)fault forPlugin:(NSString*)key value:(NSInteger)value {
    auto* h = [self held:key]; auto* r = h ? h->away() : nullptr; if (!r || !r->alive()) return NO;
    if ([fault isEqual:@"crash"] || [fault isEqual:@"hang"]) { _sandbox->sabotage(*r, [fault isEqual:@"crash"] ? 1 : 2); return YES; }
    const NSUInteger k = [@[ @"freeze", @"abort", @"latency", @"freeze_open" ] indexOfObject:fault]; if (k == NSNotFound) return NO;
    _sandbox->poke(*r, oprust::kFault, (int) k + 1, (float) value); return YES;
}

// MARK: Their windows

- (BOOL)isEditorOpen:(const juce::String&)k { return _windows.count(k) > 0 || _awayWindows.count(k) > 0; }
- (void)tell:(oprust::Remote&)r window:(int)what with:(const juce::MemoryBlock&)b { if (auto* h = r.alive()) { oprust::Msg m; m.op = oprust::kWindow; m.id = r.id; m.a = what; h->post(m, b); } }
- (void)tellWindow:(const juce::String&)k what:(int)what { if (auto h = _rack->find(k)) if (auto* r = h->away()) [self tell:*r window:what with:{}]; }
- (void)openAway:(oprust::Held&)h colour:(NSInteger)colour {
    auto* r = h.away(); if (!_sandbox->windows || !r->alive()) return;
    if (@available(macOS 14.0, *)) if (NSRunningApplication* a = [NSRunningApplication runningApplicationWithProcessIdentifier:r->alive()->pid]) [NSApp yieldActivationToApplication:a];
    if (_awayWindows.count(h.key)) { [self showAway:h.key on:YES]; [self tell:*r window:oprust::HostWindows::Front with:{}]; return; }
    juce::MemoryOutputStream o; o.writeString(h.key); o.writeString(h.p->getName()); o.writeInt((int) colour); o.writeBool(!_editorsSunk);
    r->window = true; _awayWindows[h.key] = {}; [self tell:*r window:oprust::HostWindows::Open with:o.getMemoryBlock()];
}
/// `gone`: the host took it away.
- (void)closeAway:(const juce::String&)key gone:(BOOL)gone {
    auto it = _awayWindows.find(key); if (it == _awayWindows.end()) return; const juce::String k = key; auto w = it->second; _awayWindows.erase(it);
    if (!NSIsEmptyRect(w.frame)) objRecordPluginEditorFrame(rustNS(k), w.frame);
    [w.panel orderOut:nil]; [w.panel release];
    if (auto h = _rack->find(k)) if (auto* r = h->away()) { r->window = false; if (!gone) [self tell:*r window:oprust::HostWindows::Close with:{}]; }
    if (!gone && !NSApp.isActive && [self isHostInFront]) [NSApp activateIgnoringOtherApps:YES];
}
- (void)showAway:(const juce::String&)k on:(BOOL)on {
    auto it = _awayWindows.find(k); if (it == _awayWindows.end()) return; it->second.visible = on;
    [self tellWindow:k what:on ? oprust::HostWindows::Show : oprust::HostWindows::Hide]; if (on) [self layPanel:it->second]; else [it->second.panel orderOut:nil];
}
- (BOOL)isHostInFront {
    if (!_sandbox) return NO; const pid_t front = [NSWorkspace sharedWorkspace].frontmostApplication.processIdentifier;
    for (pid_t p : _sandbox->pids()) if (p == front) return YES; return NO;
}
- (void)window:(const juce::String&)k says:(const oprust::Msg&)m with:(const juce::MemoryBlock&)b {
    if (m.op == oprust::kKey) { [self hostKey:b]; return; }
    auto it = _awayWindows.find(k); if (it == _awayWindows.end()) return; NSString* key = rustNS(k);
    if (m.op == oprust::kGone || m.a == OBJAwayCross) { if (m.op == oprust::kGone) { [self closeAway:k gone:YES]; if (_onEditorVisibilityChanged) _onEditorVisibilityChanged(key, NO); } else [self closePluginEditor:key]; return; }
    juce::MemoryInputStream s(b, false); const double x = s.readDouble(), y = s.readDouble(), w = s.readDouble(), h = s.readDouble(); auto& a = it->second; a.frame = NSMakeRect(x, y, w, h);
    if (m.a == OBJAwayAsks) {
        NSPoint o = a.frame.origin;
        // The same rules as a window of the app's: where it was, else centred, stepping down from the others.
        if (!objPlacePluginEditor(key, a.frame.size, &o)) {
            std::vector<NSRect> open; for (auto& [n, e] : _awayWindows) if (n != k) open.push_back(e.frame); for (auto& [n, e] : _windows) if (NSWindow* q = rustWindow(*e)) open.push_back(q.frame);
            const auto on = [&] { for (auto& r : open) if (std::hypot(NSMinX(r) - o.x, NSMaxY(r) - o.y - h) < 2 || std::hypot(NSMidX(r) - o.x - w / 2, NSMidY(r) - o.y - h / 2) < 2) return true; return false; };
            for (int i = 0; i < 64 && on(); ++i) { o.x += 24; o.y -= 24; }
        }
        a.frame.origin = o; juce::MemoryOutputStream to; to.writeDouble(o.x); to.writeDouble(o.y);
        if (auto held = _rack->find(k)) if (auto* r = held->away()) [self tell:*r window:oprust::HostWindows::Place with:to.getMemoryBlock()];
        [self makePanel:a for:key];
    }
    [self layPanel:a];
}
/// The app's own controls (presets, sidechain) cannot be drawn in another process's window: a strip of ours, under it.
- (void)makePanel:(OBJRustAwayWindow&)a for:(NSString*)key {
    NSView *presets = objPluginEditorTitleAccessory(key), *band = objPluginEditorAccessory(key); if (a.panel || (!presets && !band)) return;
    const CGFloat top = presets ? 28 : 0, low = band ? std::max<CGFloat>(1, band.frame.size.height) : 0, w = std::max<CGFloat>(a.frame.size.width, 300);
    a.panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, top + low) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:YES];
    a.panel.releasedWhenClosed = NO; a.panel.hidesOnDeactivate = NO; a.panel.becomesKeyOnlyIfNeeded = YES; a.panel.backgroundColor = [NSColor windowBackgroundColor]; a.panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    NSView* root = a.panel.contentView;
    if (band) { band.frame = NSMakeRect(0, 0, w, low); band.autoresizingMask = NSViewWidthSizable; [root addSubview:band]; }
    if (presets) { const CGFloat pw = std::min<CGFloat>(std::max<CGFloat>(60, presets.frame.size.width), w - 12); presets.frame = NSMakeRect(w - pw - 6, low + 3, pw, 22); presets.autoresizingMask = NSViewMinXMargin; [root addSubview:presets]; }
}
- (void)layPanel:(OBJRustAwayWindow&)a {
    if (!a.panel) return; if (!a.visible) { [a.panel orderOut:nil]; return; }
    NSRect f = a.panel.frame; f.size.width = std::max<CGFloat>(a.frame.size.width, 300); f.origin = NSMakePoint(NSMinX(a.frame), NSMinY(a.frame) - f.size.height);
    for (NSScreen* s in [NSScreen screens]) if (NSIntersectsRect(s.frame, a.frame) && NSMinY(f) < NSMinY(s.visibleFrame) && NSMaxY(a.frame) + f.size.height <= NSMaxY(s.visibleFrame)) f.origin.y = NSMaxY(a.frame);
    a.panel.level = _editorsSunk ? NSNormalWindowLevel : NSFloatingWindowLevel; [a.panel setFrame:f display:YES]; if (!a.panel.visible) [a.panel orderFront:nil];
}
/// A key the plugin left, pressed in its own process: the same road as from a window of ours, then the menus.
- (void)hostKey:(const juce::MemoryBlock&)b {
    juce::MemoryInputStream s(b, false); const auto type = (NSEventType) s.readInt(); const int code = s.readInt(); const auto flags = (NSEventModifierFlags) s.readInt64(); const bool again = s.readBool(); NSString *c = rustNS(s.readString()), *plain = rustNS(s.readString());
    NSEvent* e = [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:flags timestamp:[NSProcessInfo processInfo].systemUptime windowNumber:0 context:nil characters:c charactersIgnoringModifiers:plain isARepeat:again keyCode:(unsigned short) code];
    if (!e) return; if (type == NSEventTypeKeyUp) { [NSApp postEvent:e atStart:NO]; return; }
    if (!objPluginKeyFallback(e) && (flags & NSEventModifierFlagCommand)) [[NSApp mainMenu] performKeyEquivalent:e];
}
