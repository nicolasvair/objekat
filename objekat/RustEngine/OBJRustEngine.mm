//
//  OBJRustEngine.mm  (MRC)
//
//  `OBJEngineCore` (@see OBJEngineCore.h), written on the Rust engine (tools/moteur-rust-proto) and on JUCE for the files,
//  the plugins and the card. It knows no gesture: it receives the whole document.
//

#pragma STDC FP_CONTRACT OFF          // the same bits as the prototype's own build (-ffp-contract=off)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#define OP_EMBED 1
#include "../../tools/moteur-rust-proto/host.cpp"
#include "../OBJPluginHand.h"
namespace oprust {
#include "../../tools/moteur-rust-proto/player.h"
#include "../../tools/moteur-rust-proto/rack.h"
#include "../../tools/moteur-rust-proto/ara.h"
#include "../../tools/moteur-rust-proto/bounce.h"
}
#pragma clang diagnostic pop

#import "../OBJEngineCore.h"
#include "../OBJEngineShared.h"
#include "../OBJRenderTap.h"
#include "../OBJVirtualAudioDevice.h"
#include "../Shared/OBJOverload.h"
#include "../OBJCardHelpers.h"
#include "../Shared/OBJInputLayout.h"
#include <set>

#include "OBJRustTaps.h"
#include "OBJRustPluginHost.h"

using oprust::Player;

static NSString* rustNS(const juce::String& s) { NSString* n = [NSString stringWithUTF8String:s.toRawUTF8()]; return n ? n : @""; }
static juce::String rustJ(id _Nullable s) { return [s isKindOfClass:[NSString class]] ? juce::String::fromUTF8([(NSString*) s UTF8String]) : juce::String(); }

/// The project as it stood at one instant: the model (written to JSON only when a render reads it) and the state of
/// every instance. A render reads nothing else, so the project may change, or be closed, right after.
struct OBJRustFrozen {
    NSData* (^document)(void) = nil; juce::File folder; std::map<juce::String, juce::String> states;
    std::vector<std::pair<double, double>> ranges;
    ~OBJRustFrozen() { [document release]; }
};
/// One render under way.
struct OBJRustRender {
    std::shared_ptr<OBJRustFrozen> what; std::unique_ptr<oprust::Bounce> bounce; std::shared_ptr<OBJExportTap> tap;
    juce::File file; double from = 0, to = 0, sr = 48000; int bits = 24; bool dither = false, ring = false; std::atomic<float> peak { 0 }, progress { 0 };
    std::atomic<bool> cancelled { false }; std::string error; void (^done)(BOOL, NSString* _Nullable) = nil;
    ~OBJRustRender() { [done release]; }
};

/// One MIDI input: a port of the system, or one of ours (no port).
struct OBJRustMidiInput : juce::MidiInputCallback {
    juce::String id, name; bool isVirtual = false; OBJMidiActivityCore activity; std::function<void(OBJRustMidiInput*, const juce::MidiMessage&)> got;
    /// The MPE it announced (RPN 6: its zones; RPN 0: the reach of the bend), by channel then number: said once, when it is plugged in, long
    /// before a recording. `rpn`: what each channel is setting.
    std::map<std::pair<int, int>, uint8_t> said; std::array<std::pair<int, int>, 16> rpn {};
    void hear(const uint8_t* b) {
        auto& n = rpn[b[0] & 15]; const int c = b[0] & 15;
        if (b[1] == 101) n.first = b[2] + 1; else if (b[1] == 100) n.second = b[2] + 1; else if (b[1] == 98 || b[1] == 99) n = {};
        else if (b[1] == 6 && n.first == 1 && (n.second == 1 || n.second == 7)) said[{ n.second - 1, c }] = b[2];
    }
    std::unique_ptr<juce::MidiInput> port;                  // last: closed first
    void handleIncomingMidiMessage(juce::MidiInput*, const juce::MidiMessage& m) override { got(this, m); }
};
/// A chain laid on an input: a card's (`device` empty) or a MIDI one's.
struct OBJRustInputHost { std::pair<int, int> input { -1, 0 }; std::string device; juce::var plugins, instruments; };
/// An input of an input group: heard through its own chain, then through the group's.
struct OBJRustGroupInput { std::string group; float db = 0; bool heard = false; auto operator<=>(const OBJRustGroupInput&) const = default; };
struct OBJRustGroupMonitor { std::pair<int, int> audio { -1, 0 }; std::string midiDevice; };
struct OBJRustTakenMidi { std::string device; int64_t clock; uint8_t b[3]; };
/// The card's own word that something about it changed.
struct OBJRustCardWatcher : juce::ChangeListener { std::function<void()> said; void changeListenerCallback(juce::ChangeBroadcaster*) override { said(); } };

/// The window of an isolated plugin, in its host: what we know of it. `quiet`: it opens without taking the keyboard.
struct OBJRustAwayWindow { NSRect frame = NSZeroRect; bool visible = true, quiet = false; NSDictionary* layout = nil; };

/// The card hands its blocks to whichever player is in place. `player` changes only while the card does not call.
struct OBJRustCardCallback : juce::AudioIODeviceCallback {
    std::shared_ptr<Player> player; std::vector<float> spare; std::function<void()> changed; juce::AudioDeviceManager* cards = nullptr; double usage = 0; std::vector<int> active;      // active : the card's channel of each input handed over
    void audioDeviceIOCallbackWithContext(const float* const* in, int numIn, float* const* out, int numOut, int n,
                                          const juce::AudioIODeviceCallbackContext&) override {
        const int pairs = player ? player->x.pairs : 1;
        if ((size_t) n * 2 > spare.size()) { for (int c = 0; c < numOut; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n); return; }
        // Two channels per open pair; what the card does not have is computed for nothing.
        float* to[2 * Player::kIn]; for (int c = 0; c < 2 * pairs; ++c) to[c] = c < numOut && out[c] ? out[c] : spare.data() + (c % 2) * n;
        const float* at[Player::kIn] = {}; for (size_t i = 0; i < active.size() && (int) i < numIn; ++i) if (active[i] < Player::kIn) at[active[i]] = in[i];
        // The computer cannot keep up: this block is given up (S-AUD-06), and the next one tried again.
        const bool cut = usage > objoverload::limit().load(std::memory_order_relaxed);
        if (player && !cut) player->callback(at, to, n); else for (int c = 0; c < std::min(2 * pairs, numOut); ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n);
        for (int c = 2 * pairs; c < numOut; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n);
        if (cut) { objoverload::blockCut(); usage = std::min(0.9, usage * 0.99); } else if (cards) usage = cards->getCpuUsage();
    }
    void audioDeviceAboutToStart(juce::AudioIODevice* d) override { spare.assign((size_t) std::max(8192, d->getCurrentBufferSizeSamples()) * 2, 0.0f); active.clear(); const auto a = d->getActiveInputChannels(); for (int c = a.findNextSetBit(0); c >= 0; c = a.findNextSetBit(c + 1)) active.push_back(c); if (changed) changed(); }
    void audioDeviceStopped() override {}
};

static BOOL gOBJAudioDisabled = NO, gVirtualMidi = NO;      // set by main.swift before the engine is built

@implementation OBJEngineCore {
#include "../OBJCardIvars.h"
    juce::AudioPluginFormatManager _formats; juce::KnownPluginList _known; std::unique_ptr<oprust::Rack> _rack; std::unique_ptr<oprust::Bay> _bay;
    int _bulk; long _tends; BOOL _askedDocument, _stateCacheOff, _editorsSunk; int _cacheHits, _cacheMisses; NSInteger _foreign;
    NSString* _mainKey; NSArray<NSString*>* _leftWithApp; dispatch_source_t _tender;
    std::map<juce::String, juce::String> _authority;                                     // FX link -> the member that carried the last change
    std::map<juce::String, std::pair<int, std::map<std::string, bool>>> _widths; std::set<juce::String> _refused;
    std::map<juce::String, std::unique_ptr<juce::DocumentWindow>> _windows; std::set<juce::String> _contentWatched;
    // The plugins that live in another process (@see OBJRustIsolated.h)
    oprust::Hosts* _sandbox; NSInteger _isolation; std::set<juce::String> _isolated, _moving; std::map<juce::String, OBJRustAwayWindow> _awayWindows;
    std::atomic<bool> _newsAsked; std::map<int, double> _toldStuck; BOOL _awaitingPlugins, _editorsAway;
    std::unique_ptr<juce::AudioDeviceManager> _cards;
    std::unique_ptr<OBJRustTaps> _taps;           // before the player: its graphs write to it
    OBJRustCardCallback _card;
    std::shared_ptr<Player> _player;
    std::mutex _playerLock;                       // `_player` is read by the reading queue
    BOOL _complexLatency; NSInteger _inputLatency, _audioProbePair;      // « Latence complexe », the latency of what is heard live (0 : the card's)
    std::atomic<uint64_t> _asked;                 // the last document asked for
    NSData* _json; NSString* _folder;             // the one that plays
    NSData* _askedJson; NSString* _askedFolder;   // the last one asked for, under _playerLock: what another player opens again
    double _tempo; NSInteger _num, _den; double _loopA, _loopB; BOOL _noCard;
    std::vector<double> _parseMs, _readMs, _fitMs;    // main thread
    BOOL _unswept;                                   // documents have gone since the sounds were last looked over
    std::mutex _reading;                              // one document read at a time: the sounds are shared
    std::mutex _staleLock; std::vector<juce::String> _stale;      // files changed on disk since the last reading: never `_reading` on the main thread, it waits for that one
    std::map<std::string, std::shared_ptr<OBJRustFrozen>> _frozen;
    std::multimap<std::string, std::shared_ptr<OBJRustRender>> _objectRenders; std::map<std::string, float> _renderPeaks;
    std::shared_ptr<OBJRustRender> _export; std::shared_ptr<OBJExportTap> _exportTap;
    // What comes in (@see OBJRustInputs.h)
    OBJRustCardWatcher _cardWatcher; std::vector<int> _inputPairs;
    std::set<std::pair<int, int>> _monitoredInputs, _armedInputs; std::map<std::pair<int, int>, float> _inputMonitorGains;
    std::map<std::string, OBJRustInputHost> _hosts; std::map<std::string, OBJRustGroupInput> _groupInputs; std::map<std::string, float> _inputGroups; std::map<std::string, OBJRustGroupMonitor> _groupMonitors;
    std::map<std::string, std::shared_ptr<OBJRustMidiInput>> _midi; std::vector<std::shared_ptr<OBJRustMidiInput>> _midiList; std::shared_ptr<OBJRustMidiInput> _allMidi;
    std::map<std::string, OBJMidiActivityCore*> _midiActivity; std::unique_ptr<OBJControlMidiGate> _controlFilter; std::set<std::string> _monitoredMidi; std::map<std::string, float> _midiGains;
    juce::MidiDeviceListConnection _midiPorts;
    std::map<std::string, std::string> _zones; std::vector<std::pair<std::string, std::string>> _takeZones;
    std::mutex _midiLock;                             // `_midi`, `_allMidi`, `_doors`, the MIDI of a take: read by whatever thread delivers a message, never by the audio one
    std::map<std::pair<std::string, std::string>, std::shared_ptr<oprust::KeyDoor>> _doors; int _doorIDs;
    std::vector<OBJRustTakenMidi> _midiTaken; bool _midiTaking, _recordingActive; double _recordPress; BOOL _midiScanLate, _takeWaits; NSInteger _debugRecordStallMs;
    std::atomic<int> _virtualSent, _virtualPending; int64_t _takeLatency; juce::String _recordCard; NSArray* _lastJournal;
    struct Clip { juce::String file; double start = 0, duration = 0, offset = 0, speed = 1; bool reversed = false, loop = false; };
    std::map<juce::String, Clip> _clips; std::map<juce::String, juce::String> _araEditors;      // object -> its Melodyne window's key (@see OBJRustAra.h)
    std::set<juce::String> _heldLanes;                 // the curves a controller has taken over
}

@synthesize isDocumentInFlight = _isDocumentInFlight, onNeedsDocument = _onNeedsDocument, onPhotograph = _onPhotograph, onEditorVisibilityChanged = _onEditorVisibilityChanged, onPluginParamTouched = _onPluginParamTouched, onPluginHand = _onPluginHand, onLinkedPluginStateSynced = _onLinkedPluginStateSynced, onConsolidateEditParamChanged = _onConsolidateEditParamChanged;
@synthesize onAudioDeviceChanged = _onAudioDeviceChanged, onInputCardLost = _onInputCardLost, onRecordingFinished = _onRecordingFinished, onMidiDevicesChanged = _onMidiDevicesChanged, onControlMidiEvents = _onControlMidiEvents, onPluginNotAnswering = _onPluginNotAnswering;
@synthesize onIsolatedEditorOpens = _onIsolatedEditorOpens, onIsolatedEditorSaid = _onIsolatedEditorSaid, onIsolatedEditorMoved = _onIsolatedEditorMoved, opensEditorsQuietly = _opensEditorsQuietly;
@synthesize audioProbePair = _audioProbePair;
@synthesize onARAContentChanged = _onARAContentChanged, onARATransportRequest = _onARATransportRequest;

// MARK: The launch

+ (void)setAudioDisabled:(BOOL)disabled { gOBJAudioDisabled = disabled; }
/// The spec is parsed here (@see objvirtual::parseConfig); `--no-audio` wins over it (-init).
+ (void)setVirtualAudio:(BOOL)on spec:(NSString*)spec {
    auto& st = objvirtual::state();
    st.active = on; st.config = objvirtual::Config();
    if (on && spec.length > 0) st.config = objvirtual::parseConfig(std::string([spec UTF8String]));
}
+ (BOOL)isVirtualAudio { return objvirtual::state().active; }
+ (void)setVirtualMidi:(BOOL)on { gVirtualMidi = on; }
+ (BOOL)isVirtualMidi { return gVirtualMidi; }
+ (NSUInteger)overloadCutCount { return (NSUInteger) objoverload::cuts().load(std::memory_order_relaxed); }
+ (NSInteger)exportPeakResolution { return OBJExportTap::kBuckets; }

- (instancetype)init {
    if (!(self = [super init])) return nil;
    juce::initialiseJuce_GUI();
    _tempo = 120; _num = _den = 4;
    juce::addDefaultFormatsToManager(_formats);
    if (NSString* xml = [[NSUserDefaults standardUserDefaults] stringForKey:kOBJPluginCacheKey]) if (auto x = juce::parseXML(rustJ(xml))) _known.recreateFromXml(*x);
    _rack = std::make_unique<oprust::Rack>(_formats, _known); _bay = std::make_unique<oprust::Bay>(_formats, &oprust::gTransport, 48000.0, 512, false, [r = _rack.get()] { return r->serials++; }); _taps = std::make_unique<OBJRustTaps>();
    _cards = std::make_unique<juce::AudioDeviceManager>(); _card.cards = _cards.get();
    _noCard = gOBJAudioDisabled; if (_noCard) objvirtual::state().active = false;
    // The virtual card BEFORE the first use of the manager: JUCE then never creates the system's.
    [self installCardTypes];
    __unsafe_unretained OBJEngineCore* me = self;
    _rack->leaving = [me](const juce::String& key) { [me closePluginEditor:rustNS(key)]; };
    _rack->away = [me](const oprust::Held& h) { return [me isolates:h] ? me->_sandbox : nullptr; };
    _tender = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_tender, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_tender, ^{ [me tendPlugins]; }); dispatch_resume(_tender);
    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification*) { [me appLeft]; }];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:nil usingBlock:^(NSNotification*) { if (me->_sandbox && !NSApp.isActive) [me appLeft]; }];
    [nc addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification*) { [me editorsFollowApp:YES]; }];
    // The card's thread or the main one: the player is rebuilt on the main thread, never here.
    _card.changed = [me] { dispatch_async(dispatch_get_main_queue(), ^{ [me fitPlayerToCard]; }); };
    if (!_noCard) {
        // The system's default output, at ITS rate. Nothing is remembered here: the app holds the choices.
        const juce::String err = _cards->initialiseWithDefaultDevices(0, 2);
        if (err.isNotEmpty()) NSLog(@"[RUST] carte refusée : %s", err.toRawUTF8());
        // The buffer the hand last chose in the menu (@see AudioOutputDevice.bufferSize).
        if (const int frames = (int) [[NSUserDefaults standardUserDefaults] integerForKey:@"pref.bufferSize"]; frames > 0 && !objvirtual::state().active) {
            auto setup = _cards->getAudioDeviceSetup();
            if (setup.bufferSize != frames) { setup.bufferSize = frames; _cards->setAudioDeviceSetup(setup, true); }
        }
        _cards->addAudioCallback(&_card);
        [self applySampleRatePolicy];
    }
    [self fitPlayerToCard];
    // A recording ends with the card it started on; a card that has gone is judged; what no longer exists is not heard.
    _cardWatcher.said = [me] { [me stopRecordingIfCardChanged]; [me checkCardPresence]; [me syncInputMonitors]; if (me->_onAudioDeviceChanged) me->_onAudioDeviceChanged(); };
    _cards->addChangeListener(&_cardWatcher);
    _controlFilter = std::make_unique<OBJControlMidiGate>(); _controlFilter->wake = [me] { dispatch_async(dispatch_get_main_queue(), ^{ [me drainControlMidi]; }); };
    [self scanMidi]; _midiPorts = juce::MidiDeviceListConnection::make([me] { [me scanMidi]; });
    NSLog(@"[RUST] moteur Rust");
    return self;
}

- (void)setComplexLatency:(BOOL)on inputLatency:(NSInteger)frames {
    if (_complexLatency == on && _inputLatency == frames) return;
    _complexLatency = on; _inputLatency = frames; if (_player) [self fitPlayerToCard];
}
- (BOOL)complexLatency { return _complexLatency; }

/// A player is made for ONE rate and ONE block size: another card setting is another player, which opens the document again.
- (void)fitPlayerToCard { [self makePlayer:NO]; }
- (void)makePlayer:(BOOL)anyway {
    auto* dev = _cards->getCurrentAudioDevice();
    const double sr = dev ? dev->getCurrentSampleRate() : 48000.0; const int h = Player::block(dev ? dev->getCurrentBufferSizeSamples() : 512);
    const oprust::Setup setup { (bool) _complexLatency, (int) _inputLatency, std::clamp(dev ? dev->getActiveOutputChannels().countNumberOfSetBits() / 2 : 1, 1, (int) Player::kIn) };
    if (sr <= 0 || h <= 0 || (!anyway && _player && _player->sr == sr && _player->H == h && _player->setup == setup)) return;
    if (_recordingActive) [self stop];
    auto next = std::make_shared<Player>(sr, h, _formats, setup);
    // The same card, still playing: the sound goes down, then comes back up. A card that has just been reopened was silent already.
    const bool same = !anyway && !_noCard && _player && _player->sr == sr && _player->H == h && _player->setup.pairs == setup.pairs && dev && dev->isPlaying();
    if (same) { next->soft.store(_player->playing); _player->hush.store(true); for (int k = 0; k < 100 && !_player->hushed.load(); ++k) juce::Thread::sleep(1); }
    auto* rack = _rack.get(); auto* bay = _bay.get(); next->x.ara = true; next->x.lend = [rack, bay](const oprust::PluginDef& d, const juce::String& id) { if (d.ara) return bay->lend(d, id); auto g = rack->lend(d, id); return g ? oprust::Doc::Open { {}, g->p, g->last, g->serial } : oprust::Doc::Open {}; };
    next->x.taps = _taps.get(); next->x.ear = OBJRustTaps::hear;
    if (_player) { next->playing = false; next->want = std::llround((double) _player->head() / _player->sr * sr); if (_player->playing) next->play(); else next->seek(next->want);
        if (_player->loopOut > _player->loopIn) { const double k = sr / _player->sr; next->loop(std::llround((double) _player->loopIn * k), std::llround((double) _player->loopOut * k)); } }      // the app never says a loop twice
    if (!_noCard) _cards->removeAudioCallback(&_card);
    { std::lock_guard<std::mutex> g(_playerLock); std::swap(_player, next); }
    if (next) next->halt();                               // the instances pass from one player to the other: nobody plays them now
    _rack->prepare(sr, _player->S, anyway); _bay->prepare(sr, _player->S); _taps->restart(sr);
    _card.player = _player;
    if (!_noCard) _cards->addAudioCallback(&_card);
    [self syncListening];
    NSLog(@"[RUST] lecture à %.0f Hz, bloc %d, session %d, écoute %d, paires %d%s", sr, h, _player->S, _player->B, setup.pairs, setup.complex ? ", latence complexe" : "");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self openDocument:nil folder:nil]; });
}

// MARK: The document

/// No `json`: the last one asked for, again. It is chosen with its place in the queue, so an older state never comes back over a newer one.
- (void)openDocument:(NSData*)json folder:(NSString*)folder {
    uint64_t mine;
    { std::lock_guard<std::mutex> h(_playerLock);
        if (json) { NSData* j = [json copy]; NSString* f = [folder copy]; [_askedJson release]; [_askedFolder release]; _askedJson = j; _askedFolder = f; }
        else if (!_askedJson) return;
        json = [[_askedJson retain] autorelease]; folder = [[_askedFolder retain] autorelease]; mine = ++_asked; }
    std::lock_guard<std::mutex> g(_reading);
    if (mine != _asked.load()) return;                    // a newer state is behind this one
    std::shared_ptr<Player> p; { std::lock_guard<std::mutex> h(_playerLock); p = _player; }
    [self forgetStale:*p];
    const double t0 = juce::Time::getMillisecondCounterHiRes();
    const juce::var v = juce::JSON::parse(juce::String::fromUTF8((const char*) json.bytes, (int) json.length));
    const double t1 = juce::Time::getMillisecondCounterHiRes();
    __block std::map<juce::String, juce::XmlElement> living;
    dispatch_sync(dispatch_get_main_queue(), ^{ living = _rack->living(); [self layInputHosts:v]; [self liftHeldLanes:v]; });
    auto doc = p->read(v, juce::File(juce::String::fromUTF8(folder.UTF8String)), living);
    const double t2 = juce::Time::getMillisecondCounterHiRes();
    if (!doc) { NSLog(@"[RUST] document illisible"); return; }
    // Plugins open on the main thread (AudioUnit), ONE per run loop turn: the interface breathes between two.
    __block std::vector<int> toOpen; auto* rawDoc = doc.get();
    dispatch_sync(dispatch_get_main_queue(), ^{ for (size_t i = 0; i < rawDoc->plan.plugins.size(); ++i) if (auto h = _rack->find(rawDoc->plan.plugins[i].uid); !h || (!h->p && h->error.isEmpty())) toOpen.push_back((int) i);
        // The order the project declares them in, the one `tendPlugins` follows too: whichever comes first, a synth that cares (Apple's) sounds the same.
        auto rank = [&](int i) { auto h = _rack->find(rawDoc->plan.plugins[(size_t) i].uid); return h ? h->rank : INT_MAX; };
        std::stable_sort(toOpen.begin(), toOpen.end(), [&](int a, int b) { return rank(a) < rank(b); }); });
    for (int k : toOpen) dispatch_sync(dispatch_get_main_queue(), ^{
        const auto& d = rawDoc->plan.plugins[(size_t) k]; if (auto h = _rack->find(d.uid); h && mine == _asked.load()) _rack->open(*h);
    });
    // Those that open in another process: this document waits for them, not for ever, and not once a newer one is asked for.
    if (!toOpen.empty()) {
        __block bool more = false; const double until = juce::Time::getMillisecondCounterHiRes() + 10000;
        do { dispatch_sync(dispatch_get_main_queue(), ^{ more = false; for (int k : toOpen) if (auto h = _rack->find(rawDoc->plan.plugins[(size_t) k].uid)) more |= !_rack->arrive(*h); _awaitingPlugins = more; }); if (more) juce::Thread::sleep(5); }
        while (more && mine == _asked.load() && juce::Time::getMillisecondCounterHiRes() < until);
        if (more) dispatch_sync(dispatch_get_main_queue(), ^{ _awaitingPlugins = NO; });
    }
    // The main thread owns a player's end: a state read for one that has gone is dropped there.
    auto* held = new std::pair<std::shared_ptr<Player>, std::shared_ptr<oprust::Doc>>(std::move(p), std::move(doc));
    dispatch_async(dispatch_get_main_queue(), ^{
        std::unique_ptr<std::pair<std::shared_ptr<Player>, std::shared_ptr<oprust::Doc>>> h(held);
        [_json autorelease]; _json = [json copy]; [_folder autorelease]; _folder = [folder copy];
        if (h->first != _player) return;
        const double a = juce::Time::getMillisecondCounterHiRes();
        _player->open(h->second); [self syncListening];
        // Opened by a document older than the gesture that took them away: nobody declares them, this one does not play them.
        std::vector<juce::String> strays;
        for (auto& [k, held] : _rack->all) if (held->owner.isEmpty() && !k.endsWithChar('+') && std::none_of(h->second->plan.plugins.begin(), h->second->plan.plugins.end(), [&k = k](auto& d) { return k.startsWith(d.uid); })) strays.push_back(k);
        for (auto& k : strays) _rack->park(k);
        const double b = juce::Time::getMillisecondCounterHiRes(); _fitMs.push_back(b - a);
        _parseMs.push_back(t1 - t0); _readMs.push_back(t2 - t1);
        for (auto& [k, n] : h->second->plan.skipped) NSLog(@"[RUST] pas encore joué : %s (%d)", k.toRawUTF8(), n);
    });
}

/// A source file changed on disk: its samples are read again by the next document or render.
- (void)refreshSourceFileAtPath:(NSString*)path {
    { std::lock_guard<std::mutex> g(_staleLock); _stale.push_back(rustJ(path)); }
    [self needDocument];
}
/// The files are let go with the last document that plays them: nothing to do per path, the next document is already on its way.
- (void)releaseAudioReadersForPaths:(NSArray<NSString*>*)paths { [self needDocument]; }
/// Main thread, at every tick too. A document being read holds the sounds: the next tick will do.
- (void)releaseStalePlaybackGraph {
    const size_t n = _player->x.docs.size(); _player->x.prune(); if (n != _player->x.docs.size()) _unswept = true;
    if (_unswept && _reading.try_lock()) { std::lock_guard<std::mutex> g(_reading, std::adopt_lock); _player->sweep(); _unswept = false; }
}
/// Under `_reading`.
- (void)forgetStale:(Player&)p { std::lock_guard<std::mutex> g(_staleLock); for (auto& s : _stale) p.x.forget(s); _stale.clear(); }

// MARK: Transport (main thread)

- (void)play { if (!_takeWaits) _player->play(); }
- (void)stop {
    if (!_recordingActive) { _player->stop(); return; }
    [self startWaitingTake]; _player->post({ Player::kCut }); _player->stop(); [self finishRecording];
}
- (void)seekTo:(double)s { [self stopRecordingKeepingPlayback]; _player->seek(_player->samples(s)); }
- (double)currentPlaybackPosition { return (double) _player->head() / _player->sr; }
- (BOOL)isCurrentlyPlaying { return _player->playing || _takeWaits; }

/// A loop already on follows its new bounds at once (a marker let go under a recording).
- (void)setLoopRegionFrom:(double)a to:(double)b { _loopA = a; _loopB = b; if (_player->loopOut > _player->loopIn) [self activateLoop]; }
- (void)activateLoop { _player->loop(_player->samples(_loopA), _player->samples(_loopB)); }
- (void)deactivateLoop { _player->loop(0, 0); }
- (BOOL)applyLoopFrom:(double)a to:(double)b enabled:(BOOL)on { return _player->loop(on ? _player->samples(a) : 0, on ? _player->samples(b) : 0); }
- (BOOL)seekTo:(double)s keepingLoopFrom:(double)a to:(double)b enabled:(BOOL)on {
    // The loop goes off BEFORE the move and comes back after it: the head is never re-framed.
    _player->loop(0, 0); [self seekTo:s];
    return _player->playing && on ? [self applyLoopFrom:a to:b enabled:YES] : NO;
}
- (NSDictionary<NSString*, NSNumber*>*)loopState {
    const double sr = _player->sr; const BOOL on = _player->loopOut > _player->loopIn; const int64_t h = _player->head();
    return @{ @"transportLooping": @(on), @"transportPlaying": @(_player->playing), @"hasPlayHead": @YES, @"isLooping": @(on),
              @"isRollingIntoLoop": @((BOOL) (on && h < _player->loopIn)), @"transportLoopStart": @(_player->loopIn / sr), @"transportLoopEnd": @(_player->loopOut / sr),
              @"loopStartSamples": @(_player->loopIn), @"loopEndSamples": @(_player->loopOut), @"headSamples": @(h), @"headSeconds": @(h / sr), @"sampleRate": @(sr) };
}
- (void)videoClockSample:(double*)audible latency:(double*)latency playing:(BOOL*)playing {
    if (audible) *audible = [self currentPlaybackPosition];
    if (playing) *playing = _player->playing;
    auto* dev = _cards->getCurrentAudioDevice();
    if (latency) *latency = dev && dev->getCurrentSampleRate() > 0 ? dev->getOutputLatencyInSamples() / dev->getCurrentSampleRate() : 0.0;
}

- (double)getTempo { return _tempo; }
- (void)setTempo:(double)bpm { _tempo = bpm; }
- (void)setTempo:(double)bpm remap:(BOOL)remap { _tempo = bpm; }
- (NSInteger)getTimeSigNumerator { return _num; }
- (NSInteger)getTimeSigDenominator { return _den; }
- (void)setTimeSig:(NSInteger)n denominator:(NSInteger)d { _num = n; _den = d; }

static NSWindow* rustWindow(juce::DocumentWindow& w);
#include "OBJRustIsolated.h"
#include "OBJRustPlugins.h"
#include "OBJRustAra.h"
#include "OBJRustInputs.h"

#include "OBJRustMeters.h"

// MARK: The card

- (juce::AudioDeviceManager&)cards { return *_cards; }

#include "../OBJCards.h"

- (NSInteger)audioXRunCount { return _noCard || !_cards->getCurrentAudioDevice() ? -1 : _cards->getXRunCount(); }

// MARK: Diagnostic: `perf.audio_probe` — reset records the output from the next start on, dump writes it (f32 stereo)

- (BOOL)audioProbeReset { _player->tapePair = std::clamp((int) _audioProbePair, 0, _player->x.pairs - 1); _player->record(60); _parseMs.clear(); _readMs.clear(); _fitMs.clear(); _rack->worstOpen = _rack->worstClose = _rack->worstState = 0; return YES; }
/// "fresh": a new player on the same card, the same instances prepared again — nothing left of what has been played.
- (void)audioProbeMark:(NSString*)label { if ([label isEqual:@"fresh"]) [self makePlayer:YES]; }
- (BOOL)audioProbeDumpToPath:(NSString*)path { return _player->dump(path.UTF8String); }
- (NSDictionary*)audioProbeStats {
    auto& p = *_player;
    auto list = [](const std::vector<double>& v) { NSMutableArray* a = [NSMutableArray array]; for (double d : v) [a addObject:@(d)]; return a; };
    // The clock on both sides of the head: a check of the head has to know which block it was read in.
    const int64_t c0 = p.card.heard(), h = p.head(), c1 = p.card.heard();
    return @{ @"engine": @"rust", @"head": @(h), @"clock_after": @(c1), @"probe_installed": @YES, @"sampleRate": @(p.sr), @"block": @(p.H), @"session_block": @(p.S), @"input_block": @(p.B), @"input_delay": @(p.card.D), @"complex_latency": @((BOOL) p.setup.complex), @"output_pairs": @(p.setup.pairs), @"card_late": @(p.card.late.load()), @"resets": @(p.probe.resets.load()), @"ready": @((BOOL) p.ready.load()),
              @"clock": @(c0), @"from": @(p.from.load()), @"kept": @(p.kept.load()), @"blocks": @(p.blocks.load()), @"late_callbacks": @(p.late.load()), @"odd_blocks": @(p.oddBlocks.load()),
              @"missed": @(p.probe.missed.load()), @"edits": @(p.probe.edits.load()), @"plugins": @(p.last ? p.last->owned.size() : 0), @"fresh_plugins": @(p.last ? p.last->fresh : 0),
              @"disk": ({ int64_t d[4]; op_stream_stats(d); @[@(d[0]), @(d[1]), @(d[2]), @(d[3])]; }),      // bytes held, pages read, refused by the disk, played as silence
              @"preroll": @(p.probe.preroll.load()), @"serve_ms": @(p.probe.serveMs.load()), @"worst_serve_ms": @(p.probe.worstServe.load()), @"parse_ms": list(_parseMs), @"read_ms": list(_readMs), @"fit_ms": list(_fitMs), @"worst_open_ms": @(_rack->worstOpen), @"worst_close_ms": @(_rack->worstClose), @"worst_state_ms": @(_rack->worstState),
              @"held": @(_rack->all.size()), @"shelved": @(_rack->shelf.size()), @"opened": @(_rack->opened), @"reused": @(_rack->reused), @"closed": @(_rack->closed), @"ara_held": @(_bay->all.size()), @"ara_shelved": @(_bay->shelf.size()), @"ara_opened": @(_bay->opened), @"ara_closed": @(_bay->closed) };
}

/// The next document carries the cut; the plugins' instances are shared out now. The app only asks whether it may go on.
- (BOOL)splitSoundObjectWithID:(NSString*)uuid atTime:(double)t newID:(NSString*)newID { [self splitClip:rustJ(uuid) at:t to:rustJ(newID)]; return YES; }

// MARK: Renders

#include "OBJRustRenders.h"

@end
