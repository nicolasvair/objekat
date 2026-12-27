//
//  OBJRustEngine.mm  (MRC, like OBJEngineCore.mm)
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

#import "OBJRustEngine.h"
#import "../OBJEngineCore.h"
#include "../OBJEngineShared.h"
#include "../OBJRenderTap.h"
#include "../OBJVirtualAudioDevice.h"
#include "../Shared/OBJOverload.h"
#include "../OBJCardHelpers.h"
#include "../Shared/OBJInputLayout.h"
#include <set>

#include "OBJRustTaps.h"

using oprust::Player;

static NSString* rustNS(const juce::String& s) { NSString* n = [NSString stringWithUTF8String:s.toRawUTF8()]; return n ? n : @""; }
static juce::String rustJ(id _Nullable s) { return [s isKindOfClass:[NSString class]] ? juce::String::fromUTF8([(NSString*) s UTF8String]) : juce::String(); }

static __unsafe_unretained OBJRustEngine* gCurrent = nil;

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
    std::unique_ptr<juce::MidiInput> port;                  // last: closed first
    void handleIncomingMidiMessage(juce::MidiInput*, const juce::MidiMessage& m) override { got(this, m); }
};
/// A chain laid on an input: a card's (`device` empty) or a MIDI one's.
struct OBJRustInputHost { std::pair<int, int> input { -1, 0 }; std::string device; juce::var plugins, instruments; };
struct OBJRustGroupMonitor { std::pair<int, int> audio { -1, 0 }; std::string midiDevice; };
struct OBJRustTakenMidi { std::string device; int64_t clock; uint8_t b[3]; };
/// The card's own word that something about it changed.
struct OBJRustCardWatcher : juce::ChangeListener { std::function<void()> said; void changeListenerCallback(juce::ChangeBroadcaster*) override { said(); } };

/// The card hands its blocks to whichever player is in place. `player` changes only while the card does not call.
struct OBJRustCardCallback : juce::AudioIODeviceCallback {
    std::shared_ptr<Player> player; std::vector<float> spare; std::function<void()> changed; juce::AudioDeviceManager* cards = nullptr; double usage = 0; std::vector<int> active;      // active : the card's channel of each input handed over
    void audioDeviceIOCallbackWithContext(const float* const* in, int numIn, float* const* out, int numOut, int n,
                                          const juce::AudioIODeviceCallbackContext&) override {
        if ((size_t) n * 2 > spare.size()) { for (int c = 0; c < numOut; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n); return; }
        float* l = numOut > 0 && out[0] ? out[0] : spare.data();
        float* r = numOut > 1 && out[1] ? out[1] : spare.data() + n;
        const float* at[Player::kIn] = {}; for (size_t i = 0; i < active.size() && (int) i < numIn; ++i) if (active[i] < Player::kIn) at[active[i]] = in[i];
        // The computer cannot keep up: this block is given up (S-AUD-06), and the next one tried again.
        const bool cut = usage > objoverload::limit().load(std::memory_order_relaxed);
        if (player && !cut) player->callback(at, l, r, n); else { juce::FloatVectorOperations::clear(l, n); juce::FloatVectorOperations::clear(r, n); }
        for (int c = 2; c < numOut; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n);
        if (cut) { objoverload::blockCut(); usage = std::min(0.9, usage * 0.99); } else if (cards) usage = cards->getCpuUsage();
    }
    void audioDeviceAboutToStart(juce::AudioIODevice* d) override { spare.assign((size_t) std::max(8192, d->getCurrentBufferSizeSamples()) * 2, 0.0f); active.clear(); const auto a = d->getActiveInputChannels(); for (int c = a.findNextSetBit(0); c >= 0; c = a.findNextSetBit(c + 1)) active.push_back(c); if (changed) changed(); }
    void audioDeviceStopped() override {}
};

@interface OBJRustEngine ()
@property (nonatomic, copy, nullable) void (^onARAContentChanged)(NSString* _Nonnull objectID);
@property (nonatomic, copy, nullable) void (^onARATransportRequest)(NSInteger kind, double a, double b);
@property (nonatomic, copy, nullable) void (^onEditorVisibilityChanged)(NSString* _Nonnull pluginKey, BOOL isOpen);
@property (nonatomic, copy, nullable) void (^onPluginParamTouched)(NSString* _Nonnull pluginKey, NSString* _Nonnull paramID, float value01);
@property (nonatomic, copy, nullable) void (^onPluginHand)(NSString* _Nonnull pluginKey, NSInteger event, NSInteger parameter);
@property (nonatomic, copy, nullable) void (^onLinkedPluginStateSynced)(NSString* _Nonnull sourceKey, NSArray<NSString*>* _Nonnull targetKeys);
@property (nonatomic, copy, nullable) void (^onConsolidateEditParamChanged)(void);
@property (nonatomic, copy, nullable) void (^onAudioDeviceChanged)(void);
@property (nonatomic, copy, nullable) void (^onInputCardLost)(NSInteger kind, NSString* _Nonnull name, BOOL tookInterrupted);
@property (nonatomic, copy, nullable) void (^onRecordingFinished)(NSArray<NSDictionary<NSString*, id>*>* _Nonnull takes);
@property (nonatomic, copy, nullable) void (^onMidiDevicesChanged)(void);
@property (nonatomic, copy, nullable) void (^onControlMidiEvents)(NSArray<NSDictionary<NSString*, id>*>* _Nonnull events);
@end

static BOOL gOBJAudioDisabled = NO;

@implementation OBJRustEngine {
#include "../OBJCardIvars.h"
    juce::AudioPluginFormatManager _formats; juce::KnownPluginList _known; std::unique_ptr<oprust::Rack> _rack; std::unique_ptr<oprust::Bay> _bay;
    int _bulk; long _tends; BOOL _askedDocument, _stateCacheOff, _editorsSunk; int _cacheHits, _cacheMisses; NSInteger _foreign;
    NSString* _mainKey; NSArray<NSString*>* _leftWithApp; dispatch_source_t _tender;
    std::map<juce::String, juce::String> _authority;                                     // FX link -> the member that carried the last change
    std::map<juce::String, std::pair<int, std::map<std::string, bool>>> _widths; std::set<juce::String> _refused;
    std::map<juce::String, std::unique_ptr<juce::DocumentWindow>> _windows; std::set<juce::String> _contentWatched;
    std::unique_ptr<juce::AudioDeviceManager> _cards;
    std::unique_ptr<OBJRustTaps> _taps;           // before the player: its graphs write to it
    OBJRustCardCallback _card;
    std::shared_ptr<Player> _player;
    std::mutex _playerLock;                       // `_player` is read by the reading queue
    std::atomic<uint64_t> _asked;                 // the last document asked for
    NSData* _json; NSString* _folder;             // it, to open again when the card changes
    NSMutableDictionary<NSString*, NSNumber*>* _missing;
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
    std::map<std::string, OBJRustInputHost> _hosts; std::map<std::string, OBJRustGroupMonitor> _groupMonitors;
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
@synthesize onAudioDeviceChanged = _onAudioDeviceChanged, onInputCardLost = _onInputCardLost, onRecordingFinished = _onRecordingFinished, onMidiDevicesChanged = _onMidiDevicesChanged, onControlMidiEvents = _onControlMidiEvents;
@synthesize onARAContentChanged = _onARAContentChanged, onARATransportRequest = _onARATransportRequest;

+ (OBJEngineCore*)makeStandingIn {
    NSAssert(gCurrent == nil, @"one engine per process");
    gCurrent = [[OBJRustEngine alloc] init];
    return (OBJEngineCore*) gCurrent;
}
+ (OBJRustEngine*)current { return gCurrent; }

- (instancetype)init {
    if (!(self = [super init])) return nil;
    juce::initialiseJuce_GUI();
    _missing = [NSMutableDictionary new]; _tempo = 120; _num = _den = 4;
    juce::addDefaultFormatsToManager(_formats);
    if (NSString* xml = [[NSUserDefaults standardUserDefaults] stringForKey:kOBJPluginCacheKey]) if (auto x = juce::parseXML(rustJ(xml))) _known.recreateFromXml(*x);
    _rack = std::make_unique<oprust::Rack>(_formats, _known); _bay = std::make_unique<oprust::Bay>(_formats, &oprust::gTransport, 48000.0, 512, false, [r = _rack.get()] { return r->serials++; }); _taps = std::make_unique<OBJRustTaps>();
    _cards = std::make_unique<juce::AudioDeviceManager>(); _card.cards = _cards.get();
    _noCard = gOBJAudioDisabled = LaunchHasFlag(@"--no-audio"); if (_noCard) objvirtual::state().active = false;
    // The virtual card BEFORE the first use of the manager: JUCE then never creates the system's (@see OBJEngineCore -init).
    [self installCardTypes];
    __unsafe_unretained OBJRustEngine* me = self;
    _rack->leaving = [me](const juce::String& key) { [me closePluginEditor:rustNS(key)]; };
    _tender = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_tender, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_tender, ^{ [me tendPlugins]; }); dispatch_resume(_tender);
    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification*) { [me editorsFollowApp:NO]; }];
    [nc addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification*) { [me editorsFollowApp:YES]; }];
    // The card's thread or the main one: the player is rebuilt on the main thread, never here.
    _card.changed = [me] { dispatch_async(dispatch_get_main_queue(), ^{ [me fitPlayerToCard]; }); };
    if (!_noCard) {
        // The system's default output, at ITS rate. Nothing is ever written to Settings.xml from here.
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
    NSLog(@"[RUST] moteur Rust à la place de Tracktion (--engine=rust)");
    return self;
}

static BOOL LaunchHasFlag(NSString* f) { return [[[NSProcessInfo processInfo] arguments] containsObject:f]; }

/// A player is made for ONE rate and ONE block size: another card setting is another player, which opens the document again.
- (void)fitPlayerToCard { [self makePlayer:NO]; }
- (void)makePlayer:(BOOL)anyway {
    auto* dev = _cards->getCurrentAudioDevice();
    const double sr = dev ? dev->getCurrentSampleRate() : 48000.0; const int h = Player::block(dev ? dev->getCurrentBufferSizeSamples() : 512);
    if (sr <= 0 || h <= 0 || (!anyway && _player && _player->sr == sr && _player->H == h)) return;
    if (_recordingActive) [self stop];
    auto next = std::make_shared<Player>(sr, h, _formats);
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
    NSLog(@"[RUST] lecture à %.0f Hz, bloc %d, session %d", sr, h, _player->S);
    if (_json) { NSData* j = [_json retain]; NSString* f = [_folder retain];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self openDocument:j folder:f]; [j release]; [f release]; }); }
}

// MARK: The document

- (void)openDocument:(NSData*)json folder:(NSString*)folder {
    const uint64_t mine = ++_asked;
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

/// A loop already on follows its new bounds at once, as Tracktion's transport does (a marker let go under a recording).
- (void)setTracktionLoopRegionFrom:(double)a to:(double)b { _loopA = a; _loopB = b; if (_player->loopOut > _player->loopIn) [self activateTracktionLoop]; }
- (void)activateTracktionLoop { _player->loop(_player->samples(_loopA), _player->samples(_loopB)); }
- (void)deactivateTracktionLoop { _player->loop(0, 0); }
- (BOOL)applyTracktionLoopFrom:(double)a to:(double)b enabled:(BOOL)on { return _player->loop(on ? _player->samples(a) : 0, on ? _player->samples(b) : 0); }
- (BOOL)seekTo:(double)s keepingLoopFrom:(double)a to:(double)b enabled:(BOOL)on {
    // The loop goes off BEFORE the move and comes back after it: the head is never re-framed (same order as OBJEngineCore).
    _player->loop(0, 0); [self seekTo:s];
    return _player->playing && on ? [self applyTracktionLoopFrom:a to:b enabled:YES] : NO;
}
- (NSDictionary<NSString*, NSNumber*>*)tracktionLoopState {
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

#include "OBJRustPlugins.h"
#include "OBJRustAra.h"
#include "OBJRustInputs.h"

#include "OBJRustMeters.h"

// MARK: The card

- (juce::AudioDeviceManager&)cards { return *_cards; }
- (void)applyOverloadLimit {}      // read by the callback itself

#include "../OBJCards.h"

- (NSInteger)audioXRunCount { return _noCard || !_cards->getCurrentAudioDevice() ? -1 : _cards->getXRunCount(); }

// MARK: Diagnostic: `perf.audio_probe` — reset records the output from the next start on, dump writes it (f32 stereo)

- (BOOL)audioProbeReset { _player->record(60); _parseMs.clear(); _readMs.clear(); _fitMs.clear(); _rack->worstOpen = _rack->worstClose = _rack->worstState = 0; return YES; }
/// "fresh": a new player on the same card, the same instances prepared again — nothing left of what has been played.
- (void)audioProbeMark:(NSString*)label { if ([label isEqual:@"fresh"]) [self makePlayer:YES]; }
- (BOOL)audioProbeDumpToPath:(NSString*)path { return _player->dump(path.UTF8String); }
- (NSDictionary*)audioProbeStats {
    auto& p = *_player;
    auto list = [](const std::vector<double>& v) { NSMutableArray* a = [NSMutableArray array]; for (double d : v) [a addObject:@(d)]; return a; };
    // The clock on both sides of the head: a check of the head has to know which block it was read in.
    const int64_t c0 = p.x.now.load(), h = p.head(), c1 = p.x.now.load();
    return @{ @"engine": @"rust", @"head": @(h), @"clock_after": @(c1), @"probe_installed": @YES, @"sampleRate": @(p.sr), @"block": @(p.H), @"session_block": @(p.S), @"ready": @((BOOL) p.ready.load()),
              @"clock": @(c0), @"from": @(p.from.load()), @"kept": @(p.kept.load()), @"blocks": @(p.blocks.load()), @"late_callbacks": @(p.late.load()), @"odd_blocks": @(p.oddBlocks.load()),
              @"missed": @(p.probe.missed.load()), @"edits": @(p.probe.edits.load()), @"plugins": @(p.last ? p.last->owned.size() : 0), @"fresh_plugins": @(p.last ? p.last->fresh : 0),
              @"disk": ({ int64_t d[4]; op_stream_stats(d); @[@(d[0]), @(d[1]), @(d[2]), @(d[3])]; }),      // bytes held, pages read, refused by the disk, played as silence
              @"preroll": @(p.probe.preroll.load()), @"serve_ms": @(p.probe.serveMs.load()), @"worst_serve_ms": @(p.probe.worstServe.load()), @"parse_ms": list(_parseMs), @"read_ms": list(_readMs), @"fit_ms": list(_fitMs), @"worst_open_ms": @(_rack->worstOpen), @"worst_close_ms": @(_rack->worstClose), @"worst_state_ms": @(_rack->worstState),
              @"held": @(_rack->all.size()), @"shelved": @(_rack->shelf.size()), @"opened": @(_rack->opened), @"reused": @(_rack->reused), @"closed": @(_rack->closed), @"ara_held": @(_bay->all.size()), @"ara_shelved": @(_bay->shelf.size()), @"ara_opened": @(_bay->opened), @"ara_closed": @(_bay->closed), @"missing_calls": [self missingCalls] };
}

// MARK: What the document already says

// A cut and a send need nothing of the engine: the next document carries them. The app only asks whether it may go on.
- (BOOL)splitSoundObjectWithID:(NSString*)uuid atTime:(double)t newID:(NSString*)newID { [self splitClip:rustJ(uuid) at:t to:rustJ(newID)]; return YES; }
- (NSInteger)ensureBridgeSendFrom:(NSString*)from toAux:(NSString*)aux levelDb:(float)db gated:(BOOL)gated position:(NSInteger)position alive:(BOOL)alive follows:(BOOL)follows groups:(NSArray<NSString*>*)groups { return 1; }
- (void)setFollowMixForID:(NSString*)uuid gainDb:(float)gainDb pan:(float)pan gainPoints:(NSArray<NSDictionary*>*)g panPoints:(NSArray<NSDictionary*>*)p {}
- (BOOL)retargetBridgeSendFrom:(NSString*)from oldAux:(NSString*)a newAux:(NSString*)b { return YES; }

// MARK: Renders

#include "OBJRustRenders.h"

// MARK: Everything else

- (NSDictionary<NSString*, NSNumber*>*)missingCalls { @synchronized (self) { return [[_missing copy] autorelease]; } }

- (BOOL)respondsToSelector:(SEL)s { return [super respondsToSelector:s] || [OBJEngineCore instancesRespondToSelector:s]; }
- (BOOL)isKindOfClass:(Class)c { return [super isKindOfClass:c] || c == [OBJEngineCore class]; }
- (NSMethodSignature*)methodSignatureForSelector:(SEL)s {
    NSMethodSignature* m = [super methodSignatureForSelector:s];
    return m ? m : [OBJEngineCore instanceMethodSignatureForSelector:s];
}
- (void)forwardInvocation:(NSInvocation*)i {
    NSString* name = NSStringFromSelector(i.selector); BOOL first;
    @synchronized (self) { first = _missing[name] == nil; _missing[name] = @(_missing[name].integerValue + 1); }
    if (first) NSLog(@"[RUST] pas encore branché : %@", name);
    if (const NSUInteger n = i.methodSignature.methodReturnLength) { std::vector<char> zero(n); [i setReturnValue:zero.data()]; }
}
@end
