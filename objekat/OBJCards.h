//
//  OBJCards.h
//
//  The sound card: the outputs and the inputs, the rate, the buffer, an input card of its own, the
//  Bluetooth microphone, a card that goes away, the virtual card. Included INSIDE the engine's @implementation (no guard, on
//  purpose), which gives it `-cards` (the juce::AudioDeviceManager), `-isCurrentlyPlaying`, `-play`, `-stop`,
//  `-stopRecordingIfActive`, `-syncInputMonitors`, `gOBJAudioDisabled` and the variables of OBJCardIvars.h.
//

// MARK: The kinds of card, and the card locked to the project

/// Before the first use of the manager: JUCE then never creates the kinds of card itself, and scans these like its own. The
/// virtual one alone under `--virtual-audio`, so that such a run cannot reach a real card. The guard registers FIRST.
- (void)installCardTypes {
    auto& dm = [self cards];
    std::unique_ptr<juce::AudioIODeviceType> type;
    if (objvirtual::state().active) type = std::make_unique<objvirtual::OBJVirtualAudioDeviceType>(objvirtual::state().config);
    else type.reset(juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio());
    if (type == nullptr) return;
    _lockedCard.cards = &dm;
    _lockedCard.type = type.get();
    __unsafe_unretained __typeof__(self) me = self;
    _lockedCard.onAway = [me] { [me outputCardIsAway]; };
    type->addListener(&_lockedCard);
    dm.addAudioDeviceType(std::move(type));
}

- (void)setLockedOutputCard:(NSString* _Nullable)name {
    _lockedCard.name = name != nil ? juce::String::fromUTF8([name UTF8String]) : juce::String();
}

- (void)setAwaitedInputCard:(NSString* _Nullable)name {
    if (_awaitedInputCard != name) { [_awaitedInputCard release]; _awaitedInputCard = [name copy]; }
}

/// Playback goes on after a change of card, once the engine has settled on it.
- (void)playAgain {
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
    });
}

// MARK: The output card, always a real one, always heard

/// A setup that opens a card other than the one it describes: its first pairs, at the rate the card already runs at
/// (0, @see AudioDeviceManager::chooseBestSampleRate), inputs closed. Nothing of the channels of the card before may stay: an
/// aggregate's output window, kept on a real card, opens channels it does not have, and nothing is heard.
/// How many pairs of outputs are open: what the project sends to (@see -setOutputPairsNeeded:), the first one always.
static int objOutputPairs = 1;
static void objOutputAlone(juce::AudioDeviceManager::AudioDeviceSetup& setup, const juce::String& name) {
    setup.outputDeviceName = name;
    setup.useDefaultOutputChannels = false;
    setup.outputChannels.clear();
    setup.outputChannels.setRange(0, 2 * objOutputPairs, true);        // a card that has fewer opens what it has
    setup.sampleRate = 0;
    setup.inputDeviceName = {};
    setup.inputChannels.clear();
    setup.useDefaultInputChannels = false;
}

/// The pairs of the output card, whatever is open.
- (NSArray<NSString*>*)outputChannelNames {
    NSMutableArray* out = [NSMutableArray array]; auto* dev = [self cards].getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return out;
    const auto names = dev->getOutputChannelNames();
    // Behind an aggregate, the outputs before the window are the input card's.
    for (int i = _aggregate ? std::max(0, dev->getActiveOutputChannels().findNextSetBit(0)) : 0; i < names.size(); ++i) { const auto n = names[i]; [out addObject:[NSString stringWithUTF8String:n.toRawUTF8()] ?: @""]; }
    return out;
}

/// The project sends to a pair that is not open yet: the card is reopened with it. Never fewer than before, so that going back and forth costs one cut.
- (void)setOutputPairsNeeded:(NSInteger)pairs {
    pairs = std::clamp<NSInteger>(pairs, 1, 32);
    if (pairs <= objOutputPairs || _recordingActive) return;
    objOutputPairs = (int) pairs;
    if (![self outputIsOpen]) return;
    auto& dm = [self cards]; auto setup = dm.getAudioDeviceSetup(); const auto open = dm.getCurrentAudioDevice()->getActiveOutputChannels();
    const int first = std::max(0, open.findNextSetBit(0)), n = std::min(2 * (int) pairs, dm.getCurrentAudioDevice()->getOutputChannelNames().size() - first);
    if (n <= open.countNumberOfSetBits()) return;
    NSLog(@"[OBJ] outputs opened: %d channels", n);
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];
    const auto before = setup;
    setup.useDefaultOutputChannels = false; setup.outputChannels.clear(); setup.outputChannels.setRange(first, n, true);
    if (const auto err = dm.setAudioDeviceSetup(setup, true); err.isNotEmpty()) { NSLog(@"[OBJ] ERROR opening the outputs: %s", err.toRawUTF8()); dm.setAudioDeviceSetup(before, true); }
    if (wasPlaying) [self playAgain];
}

- (BOOL)outputIsOpen {
    auto* dev = [self cards].getCurrentAudioDevice();
    return dev != nullptr && dev->isOpen() && !dev->getActiveOutputChannels().isZero();
}

/// The card is gone or does not open, and none is locked: another of the machine takes over, the system's first (M-AUD-04).
- (void)takeAnotherOutput {
    if (_lockedCard.name.isNotEmpty() || gOBJAudioDisabled) return;
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    if (type == nullptr) return;
    juce::StringArray names = type->getDeviceNames(false);
    if (const int first = type->getDefaultDeviceIndex(false); first > 0) names.move(first, 0);
    for (const auto& name : names) {
        if (objIsAggregateName(name)) continue;
        auto setup = dm.getAudioDeviceSetup();
        objOutputAlone(setup, name);
        const auto err = dm.setAudioDeviceSetup(setup, false);
        if (err.isNotEmpty() || ![self outputIsOpen]) continue;
        NSLog(@"[OBJ] another output card: %s", name.toRawUTF8());
        [self applySampleRatePolicy];
        [self forgetInputChoiceOfOutput];
        return;
    }
}

/// The input card chosen has become the output card: it is "the same card" again. Built as another one, it would be an
/// aggregate of a card with itself, which never opens.
- (void)forgetInputChoiceOfOutput {
    if (_inputDeviceUID == nil || _aggregate || ![_inputDeviceUID isEqualToString:@([self outputCardUID].c_str())]) return;
    [_inputDeviceUID release];
    _inputDeviceUID = nil;
}

// A headset's speaker leaves the system's list for a moment when its microphone opens or closes. For that time the output card
// is HELD: if it leaves it is closed, looked for, and taken again as it was; three seconds later it is judged gone. Our
// aggregate with no headset in it is judged after half a second: nothing in it is expected back.

- (void)holdOutputCardFor:(double)seconds {
    if (_lockedCard.away) return;
    _lockedCard.held = objRealOutputName([self cards].getAudioDeviceSetup());
    const int token = ++_holdToken;
    if (seconds <= 0) return;                      // until told otherwise
    __unsafe_unretained __typeof__(self) me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (me->_holdToken == token && !me->_lockedCard.away) [me releaseOutputCard];
    });
}

- (void)releaseOutputCard { ++_holdToken; _lockedCard.held = {}; _lockedCard.away = false; }

- (BOOL)outputCardIsHeld { return _lockedCard.away; }

- (void)outputCardIsAway {
    _awaySince = [NSProcessInfo processInfo].systemUptime;
    NSLog(@"[OBJ] the output card has left the list: held");
    [self lookForHeldCard:++_holdToken];
}

- (void)lookForHeldCard:(int)token {
    __unsafe_unretained __typeof__(self) me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (me->_holdToken != token || !me->_lockedCard.away) return;
        auto& dm = [me cards];
        auto* type = dm.getCurrentDeviceTypeObject();
        const juce::String name = objRealOutputName(me->_lockedCard.setup);
        const BOOL late = [NSProcessInfo processInfo].systemUptime - me->_awaySince > (me->_lockedCard.held.isEmpty() ? 0.5 : 3.0);
        const BOOL listed = type != nullptr && type->getDeviceNames(false).contains(name);
        if (!listed && !late) { [me lookForHeldCard:token]; return; }
        const BOOL aggregate = (bool) me->_aggregate;
        if (aggregate) {
            [me releaseOutputCard];
            [me closeAudioInputs];                 // back on the real card, or on another if it is gone
            [me setBluetoothFailure:@"one of the two cards stopped answering"];
        } else {
            auto setup = me->_lockedCard.setup;
            objOutputAlone(setup, name);
            if (listed) dm.setAudioDeviceSetup(setup, true);
            if (![me outputIsOpen] && !late) { [me lookForHeldCard:token]; return; }
            const juce::String held = me->_lockedCard.held;
            [me releaseOutputCard];
            if ([me outputIsOpen]) { me->_lockedCard.held = held; [me holdOutputCardFor:me->_bt.state == OBJBluetoothInputState::stabilising ? 0 : 3]; }
            else [me takeAnotherOutput];
        }
        [me notifyAudioDeviceChanged];
    });
}

/// The inputs of a CHOSEN card, open or opening, are left before the output card or its rate changes under them. Answers whether
/// they have to be opened again (@see -takeInputsAgain).
- (BOOL)setInputsAside {
    const BOOL again = _inputDeviceUID != nil && ([self audioInputsOpen] || _bt.state == OBJBluetoothInputState::stabilising);
    [self cancelBluetoothOpen];
    if (_aggregate) [self leaveAggregate];
    return again;
}

- (void)takeInputsAgain {
    NSString* why = [self openAudioInputs];
    if (why != nil) { [self setBluetoothFailure:why]; NSLog(@"[OBJ] inputs not reopened: %@", why); }
    [self notifyAudioDeviceChanged];
}

/// No card at all: the one locked to the project is not there.
- (void)closeOutputCard {
    auto& dm = [self cards];
    [self releaseOutputCard];
    if (_aggregate) [self closeAudioInputs];
    if (dm.getCurrentAudioDevice() == nullptr) return;
    NSLog(@"[OBJ] closeOutputCard");
    [self stop];
    [self closeAudioInputs];
    dm.closeAudioDevice();
    [self notifyAudioDeviceChanged];
}

- (NSString* _Nullable)systemOutputDeviceName {
    auto* type = [self cards].getCurrentDeviceTypeObject();
    if (type == nullptr) return nil;
    const juce::StringArray names = type->getDeviceNames(false);
    const juce::String n = names[type->getDefaultDeviceIndex(false)];
    return n.isEmpty() || objIsAggregateName(n) ? nil : [NSString stringWithUTF8String:n.toRawUTF8()];
}

- (NSArray<NSString*>*)availableOutputDevices {
    auto& dm = [self cards];
    NSMutableArray* result = [NSMutableArray array];
    for (auto* type : dm.getAvailableDeviceTypes()) {
        // getDeviceNames() sert une liste MISE EN CACHE : sans ce scan, une carte branchée
        // après le lancement n'apparaît jamais (elle ne surgissait que parce que changer de
        // device force JUCE à re-scanner de son côté).
        type->scanForDevices();
        for (auto& name : type->getDeviceNames(false)) {
            if (objIsAggregateName(name)) continue;       // our private aggregate is nobody's card
            [result addObject:[NSString stringWithUTF8String:name.toRawUTF8()]];
        }
    }
    return result;
}

- (NSString*)currentOutputDeviceName {
    auto& dm = [self cards];
    if (auto* dev = dm.getCurrentAudioDevice()) {
        juce::String n = objRealDeviceName(*dev);   // local nommé (piège toRawUTF8 sur temporaire)
        return [NSString stringWithUTF8String:n.toRawUTF8()];
    }
    return nil;
}

// MARK: Fréquence de la carte : adopter, ne pas imposer
//
// La carte tourne à SA fréquence, qui peut avoir été choisie dans Réglages Audio MIDI, par une
// autre application, par la carte elle-même. On la prend telle quelle (`adopt`) et on ne touche à
// la carte que si cette fréquence est inutilisable pour nous (`fallback`) : hors de [22,05 ; 192]
// kHz, ou absente de la liste que la carte propose. Rien n'est jamais « rappelé » d'une session à
// l'autre. Un changement DÉCIDÉ AILLEURS (le système, une autre application) est suivi, pas
// combattu : le veilleur de device relit, personne ne remet l'ancienne valeur.
// @see Shared/OBJSampleRatePolicy.h (la décision, pure) et OBJPropertyStorage (le démarrage).
- (void)applySampleRatePolicy {
    auto& jdm = [self cards];
    auto* dev = jdm.getCurrentAudioDevice();
    // `--no-audio` : le device est CRÉÉ et jamais OUVERT — rien à décider, rien à changer. Et même
    // si Settings.xml l'a fait ouvrir malgré tout (@see docs/command_api.md, « audio.* »), une
    // instance sans audio ne touche JAMAIS à la fréquence d'une vraie carte.
    if (gOBJAudioDisabled || dev == nullptr || !dev->isOpen()) return;

    const double cur = dev->getCurrentSampleRate();
    std::vector<double> available;
    for (double r : dev->getAvailableSampleRates()) available.push_back(r);

    const OBJRateDecision d = objDecideSampleRate(cur, available);
    _rateDecision       = (int)d.kind;
    _rateBeforeDecision = cur;
    _rateDecided        = cur;
    NSLog(@"[OBJ] Fréquence de la carte : %.0f Hz → décision %d (%.0f Hz)", cur, (int)d.kind, d.rate);
    if (d.kind != OBJRateDecisionKind::fallback) return;

    auto setup = jdm.getAudioDeviceSetup();
    setup.sampleRate = d.rate;
    auto err = jdm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR switching sample rate to %.0f: %s", d.rate, err.toRawUTF8());
        // Un échec de réouverture ferme la carte : on tente de la rendre telle qu'elle tournait.
        setup.sampleRate = cur;
        jdm.setAudioDeviceSetup(setup, true);
        _rateDecision = (int)OBJRateDecisionKind::outOfRangeKept;
        if (auto* back = jdm.getCurrentAudioDevice()) _rateDecided = back->getCurrentSampleRate();
        return;
    }
    if (auto* now = jdm.getCurrentAudioDevice()) _rateDecided = now->getCurrentSampleRate();
}

- (void)setOutputDevice:(NSString*)name {
    NSLog(@"[OBJ] setOutputDevice: %@", name);
    auto& dm = [self cards];
    const juce::String newName = juce::String::fromUTF8([name UTF8String]);
    // Already this card, and heard: nothing to do, the inputs taken from another card included.
    if ([self outputIsOpen] && objRealOutputName(dm.getAudioDeviceSetup()) == newName) return;
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];
    const BOOL reopenInputs = [self setInputsAside];
    [self releaseOutputCard];

    const auto before = dm.getAudioDeviceSetup();
    const BOOL hadCard = [self outputIsOpen];
    // The inputs belong to the card they were opened on: another card starts with them closed.
    [self releaseInputMeter];
    auto setup = before;
    objOutputAlone(setup, newName);
    const auto err = dm.setAudioDeviceSetup(setup, true);
    if (err.isNotEmpty() || ![self outputIsOpen]) {
        NSLog(@"[OBJ] ERROR setting device: %s", err.toRawUTF8());
        if (_lockedCard.name.isNotEmpty()) { dm.closeAudioDevice(); return; }        // waited for: no other in its place
        if (hadCard) dm.setAudioDeviceSetup(before, true);
        if (![self outputIsOpen]) [self takeAnotherOutput];
        if ([self audioInputsOpen]) [self ensureInputMeter];
    } else [self applySampleRatePolicy];
    [self forgetInputChoiceOfOutput];
    if (reopenInputs) [self takeInputsAgain];
    if (wasPlaying) [self playAgain];          // the Edit is intact, nothing to rebuild
}

// MARK: Réglages audio avancés (fréquence d'échantillonnage / taille du buffer)

- (NSArray<NSNumber*>*)availableSampleRates {
    auto& dm = [self cards];
    NSMutableArray* result = [NSMutableArray array];
    auto* dev = dm.getCurrentAudioDevice();
    if (dev == nullptr) return result;
    std::set<double> rates;
    if (_aggregate) {                              // the output card's own: it decides (M-AUD-03)
        std::string uid;
        { std::lock_guard<std::mutex> lock(objAgg().mutex); uid = objAgg().outputUID; }
        for (double r : objcard::System { _aggregateIsVirtual == YES }.availableRates(uid)) rates.insert(r);
    }
    if (rates.empty()) for (double r : dev->getAvailableSampleRates()) rates.insert(r);
    for (double r : rates) [result addObject:@(r)];
    return result;
}

- (double)currentSampleRate {
    auto& dm = [self cards];
    if (auto* dev = dm.getCurrentAudioDevice())
        return dev->getCurrentSampleRate();
    return 0;
}

- (void)setSampleRate:(double)rate {
    NSLog(@"[OBJ] setSampleRate: %.0f", rate);
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];
    // An input card aligns on the output's rate or is refused (M-AUD-03): its inputs open again on the new one.
    const BOOL reopenInputs = _aggregate && [self setInputsAside];

    auto& dm = [self cards];
    const auto before = dm.getAudioDeviceSetup();
    auto setup = before;
    setup.sampleRate = rate;
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR setting sample rate: %s", err.toRawUTF8());
        dm.setAudioDeviceSetup(before, true);      // a failure leaves the card closed
        if (![self outputIsOpen]) [self takeAnotherOutput];
    } else if (auto* dev = dm.getCurrentAudioDevice()) {
        // Un choix explicite de l'utilisateur : ni imposé ni corrigé, donc `adopt`.
        _rateDecision       = (int)OBJRateDecisionKind::adopt;
        _rateBeforeDecision = _rateDecided = dev->getCurrentSampleRate();
    }
    if (reopenInputs) [self takeInputsAgain];
    if (wasPlaying) [self playAgain];
}

- (NSArray<NSNumber*>*)availableBufferSizes {
    auto& dm = [self cards];
    NSMutableArray* result = [NSMutableArray array];
    if (auto* dev = dm.getCurrentAudioDevice())
        for (int b : dev->getAvailableBufferSizes())
            [result addObject:@(b)];
    return result;
}

- (NSInteger)currentBufferSize {
    auto& dm = [self cards];
    if (auto* dev = dm.getCurrentAudioDevice())
        return dev->getCurrentBufferSizeSamples();
    return 0;
}

/// The load above which the sound is cut. For a test: 0.98 otherwise.
- (void)setOverloadLimit:(double)limit {
    objoverload::limit() = limit;
}

- (void)setBufferSize:(NSInteger)frames {
    NSLog(@"[OBJ] setBufferSize: %ld", (long)frames);
    BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    auto& dm = [self cards];
    const auto before = dm.getAudioDeviceSetup();
    auto setup = before;
    setup.bufferSize = (int)frames;
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR setting buffer size: %s", err.toRawUTF8());
        dm.setAudioDeviceSetup(before, true);
    }
    if (wasPlaying) [self playAgain];
}

// The verdict, from the live system. Only a device we can actually ask about is ever judged
// "separate": the virtual card says so by configuration (`splitin:1`), a CoreAudio card by the
// probe; any other type, or an answer we cannot get, is "not separate" — the previous behaviour.
static bool objOutputInputsAreSeparate(juce::AudioDeviceManager& dm)
{
    auto* type = dm.getCurrentDeviceTypeObject();
    const juce::String outName = objRealOutputName(dm.getAudioDeviceSetup());
    if (type == nullptr || outName.isEmpty()) return false;
    if (!type->getDeviceNames(true).contains(outName)) return false;     // no input of that name at all

    if (type->getTypeName() == objvirtual::cardName())
        return objvirtual::state().active && objvirtual::state().config.splitIn;
    if (type->getTypeName() == "CoreAudio")
        return objcoreaudio::outputOwnership(outName.toStdString()) == objcoreaudio::Ownership::separateInputs;
    return false;
}

// Le device RÉELLEMENT en usage. Deux pièges que ne referment pas les getters ci-dessus
// (@see plan_titlebar_audio_device.md §1) :
//  - `--no-audio` : getCurrentAudioDevice() est non nul et getName() rend un vrai nom bien que
//    rien ne soit ouvert (le device est CRÉÉ, jamais OUVERT) → il faut tester isOpen().
//  - un device ouvert mais arrêté (mort, ou dans le trou d'un redémarrage) : ouvert, ne joue pas.
- (OBJAudioDeviceSnapshot*)audioDeviceSnapshot {
    OBJAudioDeviceSnapshot* s = [OBJAudioDeviceSnapshot new];
    auto& dm = [self cards];
    auto* dev = dm.getCurrentAudioDevice();
    s.rateDecision = (NSInteger)OBJRateDecisionKind::unknown;       // rien d'ouvert : rien de décidé
    s.inputsState = [self inputsState];
    s.inputsMessage = _btFailure;
    if (dev == nullptr || !dev->isOpen()) return s;                 // --no-audio, ouverture ratée
    const int outs = dev->getActiveOutputChannels().countNumberOfSetBits();
    if (outs == 0) return s;                                        // device entrée seule
    juce::String n = objRealDeviceName(*dev), t = dev->getTypeName();   // locaux nommés (piège toRawUTF8)
    s.deviceName = [NSString stringWithUTF8String:n.toRawUTF8()];
    s.deviceType = [NSString stringWithUTF8String:t.toRawUTF8()];
    s.sampleRate = dev->getCurrentSampleRate();
    s.bufferSize = dev->getCurrentBufferSizeSamples();
    s.outputChannels = outs;
    s.inputChannels = dev->getActiveInputChannels().countNumberOfSetBits();
    s.running = dev->isPlaying();
    // With another card CHOSEN for the inputs, the output card's own inputs are not in question.
    s.inputsSeparate = s.inputChannels == 0 && _inputDeviceUID == nil && objOutputInputsAreSeparate(dm);
    s.inputsSeparateUnnamed = s.inputsSeparate && [self separateInputSiblingUID] == nil;
    s.inputDeviceUID = _inputDeviceUID;
    s.inputDeviceName = _inputDeviceUID != nil ? [self nameOfInputDevice:_inputDeviceUID] : nil;
    // La décision de fréquence — sauf si la carte ne tourne plus à ce qu'elle avait décidé (le
    // système ou une autre application l'a changée depuis) : un message « passée à 48k » devant
    // une carte à 96k serait faux, et ce changement-là est suivi, pas combattu.
    NSInteger kind = _rateDecision;
    double before = _rateBeforeDecision;
    const bool moved = std::fabs(s.sampleRate - _rateDecided) > 1.0;
    if (moved && (kind == (NSInteger)OBJRateDecisionKind::fallback ||
                  kind == (NSInteger)OBJRateDecisionKind::outOfRangeKept)) {
        kind = (NSInteger)OBJRateDecisionKind::adopt;
        before = s.sampleRate;
    }
    s.rateDecision = kind;
    s.deviceRateBeforeDecision = before > 0 ? before : s.sampleRate;
    return s;
}

// MARK: Audio inputs (on demand)
//
// The card's inputs stay CLOSED until -openAudioInputs, and then stay open until the device
// changes (-setOutputDevice with another card, or -closeAudioInputs). Why on demand: opening an
// input is what makes macOS ask for the microphone — and what switches AirPods from music to the
// call profile. Neither may happen at launch for an app that has not been asked to record.
// Opening is the SAME device as the output (`inputDeviceName = outputDeviceName`), so playback and
// recording share one clock: no drift to compensate, no aggregate device.

- (BOOL)audioInputsOpen {
    auto* dev = [self cards].getCurrentAudioDevice();
    return dev != nullptr && dev->isOpen() && !dev->getActiveInputChannels().isZero();
}

- (void)ensureInputMeter {
    if (_inputMeter != nullptr) return;
    _inputMeter = std::make_unique<OBJInputMeter>();
    [self cards].addAudioCallback(_inputMeter.get());
}

- (void)releaseInputMeter {
    if (_inputMeter == nullptr) return;
    [self cards].removeAudioCallback(_inputMeter.get());
    _inputMeter.reset();
}

// MARK: The input card (it may differ from the output card)
//
// The inputs come from the OUTPUT card unless another one is CHOSEN (`-setInputDevice:`, by CoreAudio
// UID: a name is not an identity, two AirPods or two identical interfaces share one). The choice is
// only remembered here; the inputs open on demand like they always did, and open on the chosen card.

/// The CoreAudio UID of the output card, when it can be told (exactly one output-capable device
/// carries the open output's name); empty otherwise. Under `--virtual-audio`, the virtual card's name.
- (std::string)outputCardUID {
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    const juce::String outName = objRealOutputName(dm.getAudioDeviceSetup());
    if (type == nullptr || outName.isEmpty()) return {};
    if (type->getTypeName() == objvirtual::cardName()) return outName.toStdString();
    if (type->getTypeName() != "CoreAudio") return {};
    return objcoreaudio::outputUID(objcoreaudio::listDevices(), outName.toStdString());
}

- (NSString* _Nullable)nameOfInputDevice:(NSString*)uid {
    for (NSDictionary* d in [self availableInputDevices])
        if ([d[@"uid"] isEqualToString:uid]) return d[@"name"];
    return nil;
}

- (NSArray<NSDictionary<NSString*, id>*>*)availableInputDevices {
    NSMutableArray* result = [NSMutableArray array];
    if (gOBJAudioDisabled) return result;
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    if (type == nullptr) return result;
    const std::string outUID = [self outputCardUID];

    if (type->getTypeName() == objvirtual::cardName()) {
        auto& cfg = objvirtual::state().config;
        if (cfg.numIn > 0)
            [result addObject:@{ @"uid": @(objvirtual::cardName()), @"name": @(objvirtual::cardName()),
                                 @"channels": @(cfg.numIn), @"same_as_output": @(outUID.empty() || outUID == objvirtual::cardName()) }];
        if (cfg.numIn2 > 0 && objvirtual::state().secondPresent)
            [result addObject:@{ @"uid": @(objvirtual::secondCardName()), @"name": @(objvirtual::secondCardName()),
                                 @"channels": @(cfg.numIn2), @"same_as_output": @NO }];
        return result;
    }
    if (type->getTypeName() != "CoreAudio") return result;
    for (const auto& d : objcoreaudio::listDevices()) {
        if (d.inputChannels <= 0 || d.uid.empty() || objaggregate::isOurs(d.name)) continue;
        [result addObject:@{ @"uid": @(d.uid.c_str()), @"name": @(d.name.c_str()),
                             @"channels": @(d.inputChannels),
                             @"same_as_output": @(!outUID.empty() && d.uid == outUID) }];
    }
    return result;
}

- (NSString* _Nullable)currentInputDeviceUID { return _inputDeviceUID; }

- (NSString* _Nullable)setInputDevice:(NSString* _Nullable)uid {
    if (uid.length == 0) uid = nil;
    // Choosing the output card itself is choosing "the same card".
    if (uid != nil) {
        BOOL listed = NO;
        for (NSDictionary* d in [self availableInputDevices]) {
            if (![d[@"uid"] isEqualToString:uid]) continue;
            listed = YES;
            if ([d[@"same_as_output"] boolValue]) uid = nil;
            break;
        }
        if (!listed) return @"no such input card";
    }
    if ((uid == nil && _inputDeviceUID == nil) || [uid isEqualToString:_inputDeviceUID ?: @""]) return nil;
    if (_recordingActive) return @"a recording is running";
    [self cancelBluetoothOpen];

    const BOOL wasOpen = [self audioInputsOpen];
    NSLog(@"[OBJ] setInputDevice: %@ (was %@, inputs %s)", uid ?: @"(same card)", _inputDeviceUID ?: @"(same card)",
          wasOpen ? "open" : "closed");
    if (wasOpen) [self closeAudioInputs];
    [_inputDeviceUID release];
    _inputDeviceUID = [uid copy];
    [self rememberInputCardName:uid];
    if (!wasOpen) return nil;          // only a choice: nothing changes in the engine until the inputs open
    return [self openAudioInputs];
}

- (BOOL)audioInputsAreOnSeparateDevice {
    if (gOBJAudioDisabled) return NO;
    return objOutputInputsAreSeparate([self cards]);
}

- (NSString* _Nullable)openAudioInputs {
    if (gOBJAudioDisabled) return @"audio is disabled (--no-audio)";
    auto& dm = [self cards];
    auto* dev = dm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return @"no audio device is open";
    if (_awaitedInputCard != nil) return OBJInputCardAwaitedReason;
    [self forgetInputChoiceOfOutput];
    if ([self audioInputsOpen]) { [self ensureInputMeter]; return nil; }
    if (_inputDeviceUID != nil) return [self beginOpenInputsFor:_inputDeviceUID];

    auto setup = dm.getAudioDeviceSetup();
    const juce::String outName = setup.outputDeviceName;
    auto* type = dm.getCurrentDeviceTypeObject();
    // JUCE deletes the current device BEFORE it checks that a new input name exists, and answers
    // "No such device" with the output dead: look first, so a refusal costs nothing.
    if (type == nullptr || !type->getDeviceNames(true).contains(outName))
        return @"this device has no inputs";
    // The inputs under this name may be ANOTHER CoreAudio device (AirPods: speaker and microphone are
    // two devices with one name). JUCE's own aggregation of them is what crashed (the switch to the call
    // profile makes CoreAudio retire and republish both while this thread is still inside
    // setAudioDeviceSetup), so it is never used: the microphone half is taken as THE INPUT CARD and opened
    // through our own private aggregate, after the Bluetooth state machine has waited for the switch to
    // settle (@see -beginBluetoothOpenFor:). With no microphone to be found, the old refusal stands, before
    // anything is touched.
    if (objOutputInputsAreSeparate(dm)) {
        NSString* sibling = [self separateInputSiblingUID];
        if (sibling == nil) {
            NSLog(@"[OBJ] openAudioInputs refused: the inputs of '%s' are a separate device nobody can name", outName.toRawUTF8());
            return OBJInputsSeparateDeviceReason;
        }
        return [self beginOpenInputsFor:sibling];
    }

    // How many channels to ask for: a throw-away input-only object of the same card answers without
    // opening anything (so without any microphone prompt). Asking for "all" with a default count
    // would open none — the setup's default input count is 0.
    int numIn = 0;
    {
        std::unique_ptr<juce::AudioIODevice> probe(type->createDevice({}, outName));
        if (probe != nullptr) numIn = probe->getInputChannelNames().size();
    }
    if (numIn <= 0) return @"this device has no input channels";

    NSLog(@"[OBJ] openAudioInputs : %s, %d canaux", outName.toRawUTF8(), numIn);
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    const auto before = setup;
    setup.inputDeviceName = outName;
    setup.useDefaultInputChannels = false;
    setup.inputChannels.clear();
    setup.inputChannels.setRange(0, numIn, true);
    auto err = dm.setAudioDeviceSetup(setup, true);
    NSString* failure = nil;
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR opening the inputs: %s", err.toRawUTF8());
        failure = [NSString stringWithUTF8String:err.toRawUTF8()];
        // A failed reopening leaves the card closed: bring the output back as it was.
        auto back = before;
        dm.setAudioDeviceSetup(back, true);
    } else {
        [self ensureInputMeter];
    }
    if (wasPlaying) [self playAgain];
    return failure;
}

/// The input card that carries the inputs of an output card whose inputs are a SEPARATE device (AirPods), when
/// it can be named: nil otherwise. `--virtual-audio` with `splitin:1`: the second card, if there is one.
- (NSString* _Nullable)separateInputSiblingUID {
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    if (type == nullptr) return nil;
    if (type->getTypeName() == objvirtual::cardName())
        return objvirtual::state().config.numIn2 > 0 ? @(objvirtual::secondCardName()) : nil;
    if (type->getTypeName() != "CoreAudio") return nil;
    const juce::String outName = objRealOutputName(dm.getAudioDeviceSetup());
    const std::string uid = objcoreaudio::siblingInputUID(objcoreaudio::listDevices(), outName.toStdString(),
                                                          [self outputCardUID]);
    return uid.empty() ? nil : @(uid.c_str());
}

- (void)rememberInputCardName:(NSString* _Nullable)uid {
    NSString* name = uid != nil ? [self nameOfInputDevice:uid] : nil;
    if (name == nil) return;                      // keep what was known: the card may be about to vanish
    [_inputCardName release];
    _inputCardName = [name copy];
}

/// Is this input card a Bluetooth microphone? `--virtual-audio` with `hfp:1`: the second card plays one.
- (BOOL)inputCardIsBluetooth:(NSString*)uid {
    auto* type = [self cards].getCurrentDeviceTypeObject();
    if (type == nullptr) return NO;
    if (type->getTypeName() == objvirtual::cardName())
        return objvirtual::state().config.hfp && [uid isEqualToString:@(objvirtual::secondCardName())];
    if (type->getTypeName() != "CoreAudio") return NO;
    return objcoreaudio::isBluetooth(objcoreaudio::listDevices(), std::string([uid UTF8String]));
}

/// Opens the inputs on `uid`, a card other than the output's: at once, or — a Bluetooth microphone — by the
/// state machine, which answers nil NOW and finishes later (`-inputsState` says where it stands).
- (NSString* _Nullable)beginOpenInputsFor:(NSString*)uid {
    [self rememberInputCardName:uid];
    if ([self inputCardIsBluetooth:uid]) return [self beginBluetoothOpenFor:uid];
    return [self openAggregateInputsFor:uid];
}

/// The inputs of a card other than the output card: one private aggregate of both, opened as ONE
/// device, the virtual cards' as well (so the tests go the way the real cards go; so JUCE builds no combiner — the output is the master clock and the input
/// is drift-compensated against it). The input card is listed first, so its channels are the aggregate's
/// first (window [0, N)); the output card's channels follow, at [J, J+M).
- (NSString* _Nullable)openAggregateInputsFor:(NSString*)uid {
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    auto* cur  = dm.getCurrentAudioDevice();
    if (type == nullptr || cur == nullptr || !cur->isOpen()) return @"no audio device is open";
    const objcard::System cards { type->getTypeName() == objvirtual::cardName() };
    if (!cards.isVirtual && type->getTypeName() != "CoreAudio")
        return @"an input card different from the output card is not available on this card type";

    const std::string outUID = [self outputCardUID];
    if (outUID.empty()) return @"the output card cannot be identified";
    const std::string inUID = std::string([uid UTF8String]);
    objaggregate::Card outCard, inCard;
    if (!cards.describe(outUID, outCard)) return @"the output card is not available";
    if (!cards.describe(inUID, inCard))   return @"this input card is not available";
    if (inCard.inputChannels <= 0) return @"this input card has no input channels";
    if (outCard.outputChannels <= 0) return @"the output card has no output channels";
    const objaggregate::Window win = objaggregate::window(outCard, inCard);

    double outRate = 0;
    // THE FREQUENCY: the output card decides, the input card aligns on it or the choice is refused with a
    // message (never the other way round, never a resampling nobody asked for).
    {
        // Asked of the card: a headset that has just changed profile runs at another rate than the one it was opened at.
        const double live = cards.nominalRate(outUID);
        outRate = live > 0 ? live : cur->getCurrentSampleRate();
        const OBJInputRateDecision d = objDecideInputRate(outRate, cards.nominalRate(inUID),
                                                          cards.availableRates(inUID));
        if (d.kind == OBJInputRateKind::refuse) {
            NSLog(@"[OBJ] input card refused: %s runs at %.0f Hz and does not offer %.0f Hz", inCard.name.c_str(),
                  cards.nominalRate(inUID), outRate);
            return [NSString stringWithFormat:@"%s does not offer %.0f Hz, the rate of the output card (it runs at %.0f Hz).",
                    inCard.name.c_str(), outRate, cards.nominalRate(inUID)];
        }
        if (d.kind == OBJInputRateKind::align && !cards.setNominalRate(inUID, d.rate))
            return [NSString stringWithFormat:@"%s did not move to %.0f Hz, the rate of the output card.",
                    inCard.name.c_str(), d.rate];
    }

    const auto before = dm.getAudioDeviceSetup();     // the REAL setup, put back on any failure
    NSLog(@"[OBJ] openAggregateInputs : in %s (%d), out %s (%d, window from %d)", inCard.name.c_str(), win.inCount,
          outCard.name.c_str(), win.outCount, win.outFirst);

    // A group of devices (AirPods heard through AirPlay, a multi-output) has not been seen to enter another: tried, not waited for.
    const bool outGroup = cards.isGroup(outUID), inGroup = cards.isGroup(inUID);
    std::string error;
    objaggregate::Live live = cards.create(outCard, inCard, ++_aggregateSerial, error, outGroup || inGroup ? 400 : 4000);
    if (!live) {
        NSLog(@"[OBJ] ERROR aggregate: %s", error.c_str());
        if (outGroup) return OBJInputsOutputIsGroupReason;
        if (inGroup) return OBJInputsInputIsGroupReason;
        return [NSString stringWithUTF8String:error.c_str()];
    }
    type->scanForDevices();
    // The aggregate must be listed under its name, on both sides, or JUCE would answer "No such device"
    // with the output already deleted.
    const juce::String aggName(live.name);
    if (!type->getDeviceNames(false).contains(aggName) || !type->getDeviceNames(true).contains(aggName)) {
        cards.destroy(live);
        NSLog(@"[OBJ] ERROR aggregate: not listed by the audio system");
        return @"the aggregate device is not listed by the audio system";
    }
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    // The state the property storage and the readers need, BEFORE JUCE saves the new setup.
    {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        objAgg().live = true;
        objAgg().name = live.name;
        objAgg().outputName = objRealOutputName(before).toStdString();
        objAgg().outputUID = outUID;
        objAgg().inputUID = inUID;
        objAgg().inputCount = win.inCount;
    }
    _aggregate = live;
    _aggregateIsVirtual = cards.isVirtual;
    _aggregateRealSetup = before;

    // The output channels: the same as on the real card, shifted to the window.
    juce::BigInteger outMask;
    outMask.setRange(win.outFirst, std::min(2 * objOutputPairs, win.outCount), true);

    auto setup = before;
    setup.outputDeviceName = aggName;
    setup.inputDeviceName  = aggName;
    setup.useDefaultOutputChannels = false;
    setup.outputChannels = outMask;
    setup.useDefaultInputChannels = false;
    setup.inputChannels.clear();
    setup.inputChannels.setRange(win.inFirst, win.inCount, true);
    setup.sampleRate = outRate;      // the output card's: the aggregate follows its master

    auto err = dm.setAudioDeviceSetup(setup, true);
    NSString* failure = nil;
    if (!err.isEmpty()) failure = [NSString stringWithUTF8String:err.toRawUTF8()];
    else {
        // The anti-combiner guard: what is open must be ONE CoreAudio device, our aggregate, with the
        // input window we asked for. Anything else is a combiner (or nothing) — back out.
        auto* d = dm.getCurrentAudioDevice();
        if (d == nullptr || !d->isOpen() || d->getName() != aggName
            || d->getActiveInputChannels().countNumberOfSetBits() != win.inCount)
            failure = @"the audio system did not open the input card as expected";
    }
    if (failure != nil) {
        NSLog(@"[OBJ] ERROR opening the aggregate inputs: %@", failure);
        [self leaveAggregateWithSetup:before];
    } else {
        [self ensureInputMeter];
    }
    if (wasPlaying) [self playAgain];
    return failure;
}

// MARK: The Bluetooth microphone
//
// Opening a Bluetooth headset's microphone flips it from music to the call profile, and the system republishes
// its devices in bursts, changing their rate. An aggregate built DURING that would hold devices that are
// about to vanish. So the open goes through `OBJBluetoothInputMachine`: a throw-away IOProc started on the
// microphone PROVOKES the switch (on `--virtual-audio` with `hfp:1`, a scripted burst of device-list changes
// stands in for it), every change of the system is counted, and the aggregate is built once the system has
// been calm for a second — or given up on at six, with a message the interface shows.

static double objBtNow() { return [NSProcessInfo processInfo].systemUptime; }

- (NSInteger)inputsState {
    if (_bt.state != OBJBluetoothInputState::closed) return (NSInteger) _bt.state;
    if (_btFailure != nil && ![self audioInputsOpen]) return (NSInteger) OBJBluetoothInputState::failed;
    return [self audioInputsOpen] ? (NSInteger) OBJBluetoothInputState::open : (NSInteger) OBJBluetoothInputState::closed;
}

- (NSString* _Nullable)inputsFailureMessage { return _btFailure; }

- (void)notifyAudioDeviceChanged {
    if (self.onAudioDeviceChanged) self.onAudioDeviceChanged();
}

- (NSString* _Nullable)beginBluetoothOpenFor:(NSString*)uid {
    if (_bt.state == OBJBluetoothInputState::stabilising) return nil;       // already on its way
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    if (type == nullptr) return @"no audio device is open";
    [self setBluetoothFailure:nil];
    [_btUID release];
    _btUID = [uid copy];
    [self holdOutputCardFor:0];
    _bt.request(objBtNow());
    NSLog(@"[OBJ] Bluetooth input %@: stabilising", uid);

    std::vector<AudioObjectID> devices;
    const bool virt = type->getTypeName() == objvirtual::cardName();
    if (!virt) {
        devices.push_back(objaggregate::deviceByUID(std::string([uid UTF8String])));
        devices.push_back(objaggregate::deviceByUID([self outputCardUID]));
    }
    __unsafe_unretained __typeof__(self) me = self;
    _btWatch = std::make_unique<OBJInputCardWatch>(dm, devices, [me] { [me bluetoothNoteChange]; });

    if (virt) {
        // The simulated profile switch: a burst of device-list changes, a quarter of a second apart.
        for (int i = 0; i < 5; ++i)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (i * 0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (objvirtual::state().config.hfpDrop) objvirtual::state().secondOutPresent = i != 1 && i != 2;
                if (me->_bt.state == OBJBluetoothInputState::stabilising && objvirtual::state().fireDeviceChange)
                    objvirtual::state().fireDeviceChange();
            });
    } else {
        _btPreSwitch = std::make_unique<objaggregate::PreSwitch>();
        if (!_btPreSwitch->start(std::string([uid UTF8String])))
            NSLog(@"[OBJ] Bluetooth input: the pre-switch could not start (the system may not switch)");
    }

    _btTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_btTimer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), 100 * NSEC_PER_MSEC, 10 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_btTimer, ^{ [me bluetoothTick]; });
    dispatch_resume(_btTimer);
    [self notifyAudioDeviceChanged];
    return nil;
}

- (void)bluetoothNoteChange { _bt.noteChange(objBtNow()); }

- (void)bluetoothTick {
    if (_lockedCard.away) _bt.noteChange(objBtNow());      // its speaker is not back yet
    switch (_bt.poll(objBtNow())) {
        case OBJBluetoothAction::none: return;
        case OBJBluetoothAction::giveUp:
            [self setBluetoothFailure:@"The Bluetooth microphone did not settle: the audio system kept changing. Try again."];
            NSLog(@"[OBJ] Bluetooth input: given up");
            [self releaseBluetoothHelpers];
            [self holdOutputCardFor:4];
            [self notifyAudioDeviceChanged];
            return;
        case OBJBluetoothAction::openNow: {
            NSLog(@"[OBJ] Bluetooth input: calm, opening");
            NSString* uid = [[_btUID copy] autorelease];
            // The watch and the timer go BEFORE the open (it changes the device itself); the pre-switch stays
            // until the inputs are open, or the headset would flip back to music under it.
            [self releaseBluetoothWatching];
            NSString* why = [self openAggregateInputsFor:uid];
            if (why != nil) { _bt.failed(); [self setBluetoothFailure:why]; } else _bt.opened();
            [self releaseBluetoothHelpers];
            [self holdOutputCardFor:4];
            [self notifyAudioDeviceChanged];
            return;
        }
    }
}

- (void)releaseBluetoothWatching {
    if (_btTimer != nil) { dispatch_source_cancel(_btTimer); dispatch_release(_btTimer); _btTimer = nil; }
    _btWatch.reset();
}

- (void)releaseBluetoothHelpers {
    [self releaseBluetoothWatching];
    _btPreSwitch.reset();
}

/// The inputs were closed, another card was chosen, the output changed: the machine starts over.
- (void)cancelBluetoothOpen {
    [self releaseBluetoothHelpers];
    if (_bt.state == OBJBluetoothInputState::closed && _btFailure == nil) return;
    if (_bt.state != OBJBluetoothInputState::closed) [self holdOutputCardFor:4];      // back to music: its speaker may blink
    _bt.close();
    [self setBluetoothFailure:nil];
    [_btUID release];
    _btUID = nil;
}

- (void)setBluetoothFailure:(NSString* _Nullable)why {
    if (why == _btFailure) return;
    [_btFailure release];
    _btFailure = [why copy];
}

/// Back to the real output card, inputs closed, then the aggregate destroyed — in THAT order: JUCE
/// must have let go of the aggregate before it disappears under it.
- (void)leaveAggregate { [self leaveAggregateWithSetup:_aggregateRealSetup]; }

- (void)leaveAggregateWithSetup:(juce::AudioDeviceManager::AudioDeviceSetup)real {
    if (!_aggregate) return;
    auto& dm = [self cards];
    [self releaseInputMeter];
    auto setup = real;
    // Its own channels, never the aggregate's; the rate it runs at and the buffer in force, which may have been chosen since.
    objOutputAlone(setup, objRealOutputName(real));
    if (auto* dev = dm.getCurrentAudioDevice(); dev != nullptr && dev->isOpen()) setup.bufferSize = dev->getCurrentBufferSizeSamples();
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) NSLog(@"[OBJ] ERROR leaving the aggregate: %s", err.toRawUTF8());
    objcard::System { _aggregateIsVirtual == YES }.destroy(_aggregate);
    {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        objAgg().live = false;           // `name` stays: a late save may still carry it
        objAgg().inputCount = 0;
    }
    if (![self outputIsOpen]) [self takeAnotherOutput];        // the output card has gone while its inputs were elsewhere
}

- (void)closeAudioInputs {
    const BOOL btWasWaiting = _bt.state == OBJBluetoothInputState::stabilising || _bt.state == OBJBluetoothInputState::failed;
    [self cancelBluetoothOpen];
    if (btWasWaiting) [self notifyAudioDeviceChanged];
    [self stopRecordingIfActive];
    [self releaseInputMeter];
    _monitoredInputs.clear();
    _inputMonitorGains.clear();
    _armedInputs.clear();
    [self syncInputMonitors];
    if (_bt.state == OBJBluetoothInputState::open) _bt.close();
    if (_aggregate) {
        NSLog(@"[OBJ] closeAudioInputs (aggregate)");
        const BOOL wasPlayingAgg = [self isCurrentlyPlaying];
        [self stop];
        [self leaveAggregate];
        if (wasPlayingAgg) [self playAgain];
        return;
    }
    if (![self audioInputsOpen]) return;
    NSLog(@"[OBJ] closeAudioInputs");
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];
    auto& dm = [self cards];
    auto setup = dm.getAudioDeviceSetup();
    setup.inputDeviceName = {};
    setup.inputChannels.clear();
    setup.useDefaultInputChannels = false;
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) NSLog(@"[OBJ] ERROR closing the inputs: %s", err.toRawUTF8());
    if (wasPlaying) [self playAgain];
}

- (NSArray<NSString*>*)audioInputChannelNames {
    NSMutableArray* result = [NSMutableArray array];
    if (![self audioInputsOpen]) return result;
    auto* dev = [self cards].getCurrentAudioDevice();
    const int window = objInputWindowCount(*dev);
    int i = 0;
    for (auto& n : dev->getInputChannelNames()) {
        if (i++ >= window) break;       // on the aggregate: the input card's channels, not the output card's
        juce::String name = n;      // named local (toRawUTF8 trap)
        [result addObject:[NSString stringWithUTF8String:name.toRawUTF8()]];
    }
    return result;
}

- (NSArray<NSNumber*>*)audioInputPeaksDb {
    NSMutableArray* result = [NSMutableArray array];
    if (_inputMeter == nullptr || ![self audioInputsOpen]) return result;
    const int n = _inputMeter->numDeviceChannels.load();
    for (int c = 0; c < n; ++c) {
        const float p = _inputMeter->peak[(size_t) c].exchange(0.0f);
        [result addObject:@(p > 1.0e-6f ? std::max(-120.0, 20.0 * std::log10((double) p)) : -120.0)];
    }
    return result;
}

// The peak of each DEVICE input channel since the last call, for the picture of a take being recorded (L11) — read off
// its own accumulator (`recPeak`), so the Inputs tab's meters keep theirs. Cleared by the read. Main thread.
- (NSArray<NSNumber*>*)audioInputRecordPeaksDb {
    NSMutableArray* result = [NSMutableArray array];
    if (_inputMeter == nullptr || ![self audioInputsOpen]) return result;
    const int n = _inputMeter->numDeviceChannels.load();
    for (int c = 0; c < n; ++c) {
        const float p = _inputMeter->recPeak[(size_t) c].exchange(0.0f);
        [result addObject:@(p > 1.0e-6f ? std::max(-120.0, 20.0 * std::log10((double) p)) : -120.0)];
    }
    return result;
}

// MARK: The input card is gone
//
// A card that leaves the system's list is not necessarily gone (a Bluetooth headset republishes its
// devices when its profile changes, a USB hub blinks): absence is judged BY UID, and only once the list
// has been STABLE for a second (`OBJAbsenceJudge`). Then the inputs close — a running recording is ended
// cleanly FIRST (its take is kept and becomes an object through `onRecordingFinished`), the aggregate is left
// before the card disappears from under it — the choice of the input card goes back to the output card's own,
// and `onInputCardLost` tells the interface (which says so only if a take was interrupted). Nothing
// switches back by itself when the card returns.

/// The UIDs the system lists right now (the virtual cards' names under `--virtual-audio`).
- (std::vector<std::string>)presentCardUIDs {
    std::vector<std::string> uids;
    auto* type = [self cards].getCurrentDeviceTypeObject();
    if (type == nullptr) return uids;
    if (type->getTypeName() == objvirtual::cardName()) {
        uids.push_back(objvirtual::cardName());
        if (objvirtual::state().config.numIn2 > 0 && objvirtual::state().secondPresent)
            uids.push_back(objvirtual::secondCardName());
        if (objvirtual::state().config.numOut2 > 0 && objvirtual::state().secondOutPresent)
            uids.push_back(objvirtual::secondOutCardName());
        return uids;
    }
    if (type->getTypeName() != "CoreAudio") return uids;
    for (const auto& d : objcoreaudio::listDevices())
        if (!d.uid.empty() && !objaggregate::isOurs(d.name)) uids.push_back(d.uid);
    return uids;
}

- (void)checkCardPresence {
    if (gOBJAudioDisabled || _inCardLoss) return;
    [self forgetInputChoiceOfOutput];              // the output may have fallen back on it
    std::string inUID, outUID;
    if (_aggregate) {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        inUID = objAgg().inputUID;
        outUID = objAgg().outputUID;
    } else if (_inputDeviceUID != nil) {
        inUID = std::string([_inputDeviceUID UTF8String]);
    }
    if (inUID.empty()) return;

    const double now = objBtNow();
    _absence.note([self presentCardUIDs], now);
    bool undecided = false;
    int lost = -1;
    switch (_absence.verdict(inUID, now)) {
        case OBJPresence::absent:    lost = 0; break;
        case OBJPresence::undecided: undecided = true; break;
        case OBJPresence::present:   break;
    }
    if (lost < 0 && !outUID.empty()) {
        switch (_absence.verdict(outUID, now)) {
            case OBJPresence::absent:    lost = 1; break;
            case OBJPresence::undecided: undecided = true; break;
            case OBJPresence::present:   break;
        }
    }
    if (lost >= 0) { [self handleCardLoss:lost]; return; }
    if (undecided) {
        // No further broadcast is guaranteed: look again once the list has had time to settle.
        const int token = ++_presenceToken;
        __unsafe_unretained __typeof__(self) me = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (me->_presenceToken == token) [me checkCardPresence];
        });
    }
}

- (void)handleCardLoss:(int)kind {
    _inCardLoss = YES;
    NSString* name = nil;
    if (kind == 0) {
        name = _inputCardName != nil ? [[_inputCardName copy] autorelease] : @"";
    } else {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        name = [NSString stringWithUTF8String:objAgg().outputName.c_str()];
    }
    const BOOL interrupted = _recordingActive;
    NSLog(@"[OBJ] %s card gone (%@)%s", kind == 0 ? "input" : "output", name, interrupted ? ", a take was running" : "");
    if (interrupted) [self stop];            // the take is kept: finishRecording delivers it before we say anything
    [self closeAudioInputs];
    if (kind == 0) { [_inputDeviceUID release]; _inputDeviceUID = nil; }
    if (self.onInputCardLost) self.onInputCardLost(kind, name, interrupted);
    [self notifyAudioDeviceChanged];
    _inCardLoss = NO;
}

- (NSString* _Nullable)setVirtualInputCardPresent:(BOOL)present {
    auto& st = objvirtual::state();
    if (!st.active) return @"the virtual card is not active (launch with --virtual-audio)";
    if (st.config.numIn2 <= 0) return @"the virtual card has no second card (in2:N)";
    if (st.secondPresent == (bool) present) return nil;
    st.secondPresent = present;
    if (st.fireDeviceChange) st.fireDeviceChange();
    return nil;
}

- (NSString* _Nullable)setVirtualOutputCardPresent:(BOOL)present {
    auto& st = objvirtual::state();
    if (!st.active) return @"the virtual card is not active (launch with --virtual-audio)";
    if (st.config.numOut2 <= 0) return @"the virtual card has no second output card (out2:N)";
    st.secondOutBroken = false;
    if (st.secondOutPresent == (bool) present) return nil;
    st.secondOutPresent = present;
    if (st.fireDeviceChange) st.fireDeviceChange();
    return nil;
}

/// The second output card stays listed and refuses to open, until it is plugged or unplugged.
- (NSString* _Nullable)breakVirtualOutputCard {
    if (NSString* why = [self setVirtualOutputCardPresent:YES]) return why;
    objvirtual::state().secondOutBroken = true;
    return nil;
}

// MARK: Virtual card (--virtual-audio)

/// Test hook (`audio.virtual.capture`): starts keeping what the card plays, or stops and writes it (32-bit float, stereo).
- (NSString* _Nullable)captureVirtualOutput:(BOOL)on pair:(NSInteger)pair seconds:(double)seconds to:(NSString* _Nullable)path {
    auto& st = objvirtual::state();
    if (!st.active) return @"the virtual card is not active (launch with --virtual-audio)";
    auto* dev = [self cards].getCurrentAudioDevice();
    if (dev == nullptr) return @"no card is open";
    if (on) {
        if (st.capturing.load()) return @"already capturing";
        st.capture.assign((size_t) (2 * std::clamp(seconds, 1.0, 120.0) * dev->getCurrentSampleRate()), 0.0f);
        st.captureAt = 0; st.capturePair = (int) std::max<NSInteger>(0, pair);
        st.capturing.store(true, std::memory_order_release);
        return nil;
    }
    if (!st.capturing.exchange(false)) return @"nothing is being captured";
    juce::Thread::sleep(2 + (int) (1000.0 * dev->getCurrentBufferSizeSamples() / dev->getCurrentSampleRate()));   // the block under way
    juce::File f(juce::String::fromUTF8([path UTF8String])); f.deleteFile();
    std::unique_ptr<juce::OutputStream> out = f.createOutputStream();
    if (out == nullptr) return @"the file cannot be written";
    const int n = (int) st.captureAt.load();
    juce::AudioBuffer<float> b(2, std::max(1, n));
    for (int i = 0; i < n; ++i) { b.setSample(0, i, st.capture[(size_t) (2 * i)]); b.setSample(1, i, st.capture[(size_t) (2 * i + 1)]); }
    std::unique_ptr<juce::AudioFormatWriter> w(juce::WavAudioFormat().createWriterFor(out.get(), dev->getCurrentSampleRate(), 2, 32, {}, 0));
    if (w == nullptr) return @"the file cannot be written";
    out.release();
    w->writeFromAudioSampleBuffer(b, 0, n);
    return nil;
}

- (NSDictionary<NSString*, id>*)virtualAudioStatus {
    auto& st = objvirtual::state();
    if (!st.active) return @{ @"active": @NO };

    auto& dm = [self cards];
    auto* dev = dm.getCurrentAudioDevice();
    const bool onVirtual = dev != nullptr && dev->isOpen() && dev->getTypeName() == objvirtual::cardName();
    const int block = onVirtual ? dev->getCurrentBufferSizeSamples() : st.config.blockSize;

    NSMutableArray* signals = [NSMutableArray array];
    for (int i = 0; i < st.config.numIn + st.config.numIn2; ++i) {
        auto& sig = st.inputs[(size_t) i];
        [signals addObject:@{ @"channel": @(i),
                              @"signal": [NSString stringWithUTF8String:objvirtual::signalName((objvirtual::Signal) sig.kind.load())],
                              @"frequency": @(sig.freq.load()),
                              @"amplitude": @(sig.amp.load()),
                              @"period": @(sig.period.load()) }];
    }
    return @{ @"active": @YES,
              @"open": @(onVirtual),
              @"inputs": @(st.config.numIn),
              @"outputs": @(st.config.numOut),
              @"second_card_inputs": @(st.config.numIn2),
              @"sample_rate": @(onVirtual ? dev->getCurrentSampleRate() : st.config.sampleRate),
              @"block_size": @(block),
              @"input_latency": @(st.config.inLatency),
              @"output_latency": @(st.config.outLatency),
              @"split_inputs": @(st.config.splitIn),
              @"hfp": @(st.config.hfp),
              @"announced_input_latency": @(onVirtual ? dev->getInputLatencyInSamples() : st.config.inLatency + block),
              @"announced_output_latency": @(onVirtual ? dev->getOutputLatencyInSamples() : st.config.outLatency + block),
              @"loopback_delay": @(objvirtual::loopbackDelaySamples(st.config, block)),
              @"signals": signals };
}

- (NSString* _Nullable)setVirtualInputChannel:(NSInteger)channel signal:(NSString*)signal
                                    frequency:(double)frequency amplitude:(double)amplitude
                                       period:(double)period {
    auto& st = objvirtual::state();
    if (!st.active) return @"the virtual card is not active (launch with --virtual-audio)";
    const int totalIn = st.config.numIn + st.config.numIn2;     // the second card's channels follow the main card's
    if (channel < 0 || channel >= totalIn)
        return [NSString stringWithFormat:@"channel %ld outside 0..%d", (long) channel, totalIn - 1];
    objvirtual::Signal kind;
    if (!objvirtual::parseSignal(std::string([signal UTF8String]), kind))
        return [NSString stringWithFormat:@"unknown signal '%@'", signal];
    auto& sig = st.inputs[(size_t) channel];
    sig.freq.store(frequency);
    sig.amp.store(amplitude);
    sig.period.store(period);
    sig.kind.store((int) kind);          // last: the audio thread reads the parameters after the kind
    return nil;
}
