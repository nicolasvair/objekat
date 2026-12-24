//
//  OBJRustEngine.mm  (MRC, like OBJEngineCore.mm)
//

#pragma STDC FP_CONTRACT OFF          // the same bits as the prototype's own build (-ffp-contract=off)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#define OP_EMBED 1
#include "../../tools/moteur-rust-proto/host.cpp"
namespace oprust {
#include "../../tools/moteur-rust-proto/player.h"
#include "../../tools/moteur-rust-proto/rack.h"
}
#pragma clang diagnostic pop

#import "OBJRustEngine.h"
#import "../OBJEngineCore.h"
#include "../OBJEngineShared.h"
#include "../OBJVirtualAudioDevice.h"

using oprust::Player;

static NSString* rustNS(const juce::String& s) { NSString* n = [NSString stringWithUTF8String:s.toRawUTF8()]; return n ? n : @""; }
static juce::String rustJ(id _Nullable s) { return [s isKindOfClass:[NSString class]] ? juce::String::fromUTF8([(NSString*) s UTF8String]) : juce::String(); }

static __unsafe_unretained OBJRustEngine* gCurrent = nil;

/// The card hands its blocks to whichever player is in place. `player` changes only while the card does not call.
struct OBJRustCardCallback : juce::AudioIODeviceCallback {
    std::shared_ptr<Player> player; std::vector<float> spare; std::function<void()> changed;
    void audioDeviceIOCallbackWithContext(const float* const*, int, float* const* out, int numOut, int n,
                                          const juce::AudioIODeviceCallbackContext&) override {
        if ((size_t) n * 2 > spare.size()) { for (int c = 0; c < numOut; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n); return; }
        float* l = numOut > 0 && out[0] ? out[0] : spare.data();
        float* r = numOut > 1 && out[1] ? out[1] : spare.data() + n;
        if (player) player->callback(l, r, n); else { juce::FloatVectorOperations::clear(l, n); juce::FloatVectorOperations::clear(r, n); }
        for (int c = 2; c < numOut; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n);
    }
    void audioDeviceAboutToStart(juce::AudioIODevice* d) override { spare.assign((size_t) std::max(8192, d->getCurrentBufferSizeSamples()) * 2, 0.0f); if (changed) changed(); }
    void audioDeviceStopped() override {}
};

@interface OBJRustEngine ()
@property (nonatomic, copy, nullable) void (^onEditorVisibilityChanged)(NSString* _Nonnull pluginKey, BOOL isOpen);
@property (nonatomic, copy, nullable) void (^onPluginParamTouched)(NSString* _Nonnull pluginKey, NSString* _Nonnull paramID, float value01);
@property (nonatomic, copy, nullable) void (^onLinkedPluginStateSynced)(NSString* _Nonnull sourceKey, NSArray<NSString*>* _Nonnull targetKeys);
@property (nonatomic, copy, nullable) void (^onConsolidateEditParamChanged)(void);
@end

@implementation OBJRustEngine {
    juce::AudioPluginFormatManager _formats; juce::KnownPluginList _known; std::unique_ptr<oprust::Rack> _rack;
    int _bulk; long _tends; BOOL _askedDocument, _stateCacheOff, _editorsSunk; int _cacheHits, _cacheMisses; NSInteger _foreign;
    NSString* _mainKey; NSArray<NSString*>* _leftWithApp; dispatch_source_t _tender;
    std::map<juce::String, juce::String> _authority;                                     // FX link -> the member that carried the last change
    std::map<juce::String, std::pair<int, std::map<std::string, bool>>> _widths; std::set<juce::String> _refused;
    std::map<juce::String, std::unique_ptr<juce::DocumentWindow>> _windows; std::set<juce::String> _contentWatched;
    std::unique_ptr<juce::AudioDeviceManager> _cards;
    OBJRustCardCallback _card;
    std::shared_ptr<Player> _player;
    std::mutex _playerLock;                       // `_player` is read by the reading queue
    std::atomic<uint64_t> _asked;                 // the last document asked for
    NSData* _json; NSString* _folder;             // it, to open again when the card changes
    NSMutableDictionary<NSString*, NSNumber*>* _missing;
    double _tempo; NSInteger _num, _den; double _loopA, _loopB; BOOL _noCard;
    std::vector<double> _parseMs, _readMs, _fitMs;    // main thread
}

@synthesize onNeedsDocument = _onNeedsDocument, onEditorVisibilityChanged = _onEditorVisibilityChanged, onPluginParamTouched = _onPluginParamTouched, onLinkedPluginStateSynced = _onLinkedPluginStateSynced, onConsolidateEditParamChanged = _onConsolidateEditParamChanged;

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
    _rack = std::make_unique<oprust::Rack>(_formats, _known);
    _cards = std::make_unique<juce::AudioDeviceManager>();
    // The virtual card BEFORE the first use of the manager: JUCE then never creates the system's (@see OBJEngineCore -init).
    if (objvirtual::state().active) {
        _cards->addAudioDeviceType(std::make_unique<objvirtual::OBJVirtualAudioDeviceType>(objvirtual::state().config));
    }
    _noCard = LaunchHasFlag(@"--no-audio");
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
        _cards->addAudioCallback(&_card);
    }
    [self fitPlayerToCard];
    NSLog(@"[RUST] moteur Rust à la place de Tracktion (--engine=rust)");
    return self;
}

static BOOL LaunchHasFlag(NSString* f) { return [[[NSProcessInfo processInfo] arguments] containsObject:f]; }

/// A player is made for ONE rate and ONE block size: another card setting is another player, which opens the document again.
- (void)fitPlayerToCard { [self makePlayer:NO]; }
- (void)makePlayer:(BOOL)anyway {
    auto* dev = _cards->getCurrentAudioDevice();
    const double sr = dev ? dev->getCurrentSampleRate() : 48000.0; const int h = dev ? dev->getCurrentBufferSizeSamples() : 512;
    if (sr <= 0 || h <= 0 || (!anyway && _player && _player->sr == sr && _player->H == h)) return;
    auto next = std::make_shared<Player>(sr, h, _formats);
    auto* rack = _rack.get(); next->x.lend = [rack](const oprust::PluginDef& d, const juce::String& id) { auto g = rack->lend(d, id); return g ? oprust::Doc::Open { {}, g->p, g->last, g->serial } : oprust::Doc::Open {}; };
    if (_player) { next->playing = false; next->want = std::llround((double) _player->head() / _player->sr * sr); if (_player->playing) next->play(); else next->seek(next->want); }
    if (!_noCard) _cards->removeAudioCallback(&_card);
    { std::lock_guard<std::mutex> g(_playerLock); std::swap(_player, next); }
    if (next) next->halt();                               // the instances pass from one player to the other: nobody plays them now
    _rack->prepare(sr, _player->S, anyway);
    _card.player = _player;
    if (!_noCard) _cards->addAudioCallback(&_card);
    NSLog(@"[RUST] lecture à %.0f Hz, bloc %d, session %d", sr, h, _player->S);
    if (_json) { NSData* j = [_json retain]; NSString* f = [_folder retain];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self openDocument:j folder:f]; [j release]; [f release]; }); }
}

// MARK: The document

- (void)openDocument:(NSData*)json folder:(NSString*)folder {
    static std::mutex oneAtATime;
    const uint64_t mine = ++_asked;
    std::lock_guard<std::mutex> g(oneAtATime);
    if (mine != _asked.load()) return;                    // a newer state is behind this one
    std::shared_ptr<Player> p; { std::lock_guard<std::mutex> h(_playerLock); p = _player; }
    const double t0 = juce::Time::getMillisecondCounterHiRes();
    const juce::var v = juce::JSON::parse(juce::String::fromUTF8((const char*) json.bytes, (int) json.length));
    const double t1 = juce::Time::getMillisecondCounterHiRes();
    __block std::map<juce::String, juce::XmlElement> living;
    dispatch_sync(dispatch_get_main_queue(), ^{ living = _rack->living(); });
    auto doc = p->read(v, juce::File(juce::String::fromUTF8(folder.UTF8String)), living);
    const double t2 = juce::Time::getMillisecondCounterHiRes();
    if (!doc) { NSLog(@"[RUST] document illisible"); return; }
    // Plugins open on the main thread (AudioUnit), ONE per run loop turn: the interface breathes between two.
    __block std::vector<int> toOpen; auto* rawDoc = doc.get();
    dispatch_sync(dispatch_get_main_queue(), ^{ for (size_t i = 0; i < rawDoc->plan.plugins.size(); ++i) if (auto h = _rack->find(rawDoc->plan.plugins[i].uid); !h || (!h->p && h->error.isEmpty())) toOpen.push_back((int) i); });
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
        _player->open(h->second);
        const double b = juce::Time::getMillisecondCounterHiRes(); _fitMs.push_back(b - a);
        _parseMs.push_back(t1 - t0); _readMs.push_back(t2 - t1);
        for (auto& [k, n] : h->second->plan.skipped) NSLog(@"[RUST] pas encore joué : %s (%d)", k.toRawUTF8(), n);
    });
}

// MARK: Transport (main thread)

- (void)play { _player->play(); }
- (void)stop { _player->stop(); }
- (void)seekTo:(double)s { _player->seek(_player->samples(s)); }
- (double)currentPlaybackPosition { return (double) _player->head() / _player->sr; }
- (BOOL)isCurrentlyPlaying { return _player->playing; }

- (void)setTracktionLoopRegionFrom:(double)a to:(double)b { _loopA = a; _loopB = b; }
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

// MARK: The card, read only for now (choosing one comes with 10.5)

- (OBJAudioDeviceSnapshot*)audioDeviceSnapshot {
    OBJAudioDeviceSnapshot* s = [[OBJAudioDeviceSnapshot new] autorelease];
    auto* dev = _cards->getCurrentAudioDevice();
    s.rateDecision = 3;
    if (_noCard || dev == nullptr || !dev->isOpen()) return s;
    const juce::String n = dev->getName(), t = dev->getTypeName();
    s.deviceName = [NSString stringWithUTF8String:n.toRawUTF8()]; s.deviceType = [NSString stringWithUTF8String:t.toRawUTF8()];
    s.sampleRate = s.deviceRateBeforeDecision = dev->getCurrentSampleRate(); s.bufferSize = dev->getCurrentBufferSizeSamples();
    s.outputChannels = dev->getActiveOutputChannels().countNumberOfSetBits(); s.running = dev->isPlaying(); s.rateDecision = 0;
    return s;
}
- (NSString*)currentOutputDeviceName { return [self audioDeviceSnapshot].deviceName; }
- (double)currentSampleRate { return [self audioDeviceSnapshot].sampleRate; }
- (NSInteger)currentBufferSize { return [self audioDeviceSnapshot].bufferSize; }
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
              @"missed": @(p.ready.load() ? p.x.missed() : 0), @"edits": @(p.x.edits), @"plugins": @(p.last ? p.last->owned.size() : 0), @"fresh_plugins": @(p.last ? p.last->fresh : 0),
              @"preroll": @(p.ready.load() ? p.x.preroll() : 0), @"serve_ms": @(p.x.serveMs()), @"worst_serve_ms": @(p.x.worstServe), @"parse_ms": list(_parseMs), @"read_ms": list(_readMs), @"fit_ms": list(_fitMs), @"worst_open_ms": @(_rack->worstOpen), @"worst_close_ms": @(_rack->worstClose), @"worst_state_ms": @(_rack->worstState),
              @"held": @(_rack->all.size()), @"shelved": @(_rack->shelf.size()), @"opened": @(_rack->opened), @"reused": @(_rack->reused), @"closed": @(_rack->closed), @"missing_calls": [self missingCalls] };
}

// MARK: What the document already says

// A cut and a send need nothing of the engine: the next document carries them. The app only asks whether it may go on.
- (BOOL)splitSoundObjectWithID:(NSString*)uuid atTime:(double)t newID:(NSString*)newID { return YES; }
- (NSInteger)ensureBridgeSendFrom:(NSString*)from toAux:(NSString*)aux levelDb:(float)db gated:(BOOL)gated position:(NSInteger)position alive:(BOOL)alive { return 1; }
- (BOOL)retargetBridgeSendFrom:(NSString*)from oldAux:(NSString*)a newAux:(NSString*)b { return YES; }

// MARK: Renders — not there yet, and said at once: a caller must never wait for an answer that will not come

- (void)refuse:(void (^)(BOOL))done { done = [[done copy] autorelease]; NSLog(@"[RUST] rendu refusé : pas encore branché"); if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(NO); }); }
- (void)renderGroupToFileAsync:(NSString*)i filePath:(NSString*)f start:(double)a end:(double)b completion:(void (^)(BOOL))done { [self refuse:done]; }
- (void)renderClipToFileAsync:(NSString*)i filePath:(NSString*)f start:(double)a end:(double)b completion:(void (^)(BOOL))done { [self refuse:done]; }
- (void)renderObjectAloneToFileAsync:(NSString*)i filePath:(NSString*)f start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits completion:(void (^)(BOOL))done { [self refuse:done]; }
- (void)renderConsolidateContentToFileAsync:(NSString*)i filePath:(NSString*)f start:(double)a end:(double)b faders:(NSArray<NSDictionary*>*)faders completion:(void (^)(BOOL))done { [self refuse:done]; }
- (void)exportMixToFileAsync:(NSString*)f start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits dithering:(BOOL)d onEditCopy:(BOOL)c completion:(void (^)(BOOL, NSString*))done {
    done = [[done copy] autorelease]; [self refuse:^(BOOL ok) { if (done) done(NO, @"The Rust engine does not export yet."); }]; }
- (void)exportMixToFileAsync:(NSString*)f fromSnapshot:(NSString*)s rangeIndex:(NSInteger)i start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits dithering:(BOOL)d completion:(void (^)(BOOL, NSString*))done {
    [self exportMixToFileAsync:f start:a end:b sampleRate:sr bitDepth:bits dithering:d onEditCopy:YES completion:done]; }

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
