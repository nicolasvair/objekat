//
//  OBJCards.h
//
//  The sound card, for both engines: the outputs and the inputs, the rate, the buffer, an input card of its own, the
//  Bluetooth microphone, a card that goes away, the virtual card. Included INSIDE each @implementation (no guard, on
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
    type->addListener(&_lockedCard);
    dm.addAudioDeviceType(std::move(type));
}

- (void)setLockedOutputCard:(NSString* _Nullable)name {
    _lockedCard.name = name != nil ? juce::String::fromUTF8([name UTF8String]) : juce::String();
}

- (void)setAwaitedInputCard:(NSString* _Nullable)name {
    if (_awaitedInputCard != name) { [_awaitedInputCard release]; _awaitedInputCard = [name copy]; }
}

/// No card at all: the one locked to the project is not there.
- (void)closeOutputCard {
    auto& dm = [self cards];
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
    // Same card while the aggregate is the open device: nothing to do (and never write the real
    // name over the aggregate's in the setup — that would reopen the card alone, inputs lost).
    if (_aggregate && dm.getCurrentAudioDevice() != nullptr && objRealOutputName(dm.getAudioDeviceSetup()) == newName) return;
    BOOL wasPlaying = [self isCurrentlyPlaying];
    // Inputs on a CHOSEN card that were open (or opening) follow the change of output: reopened on the new one.
    const BOOL reopenInputs = _inputDeviceUID != nil &&
        ([self audioInputsOpen] || _bt.state == OBJBluetoothInputState::stabilising);
    [self stop];
    [self cancelBluetoothOpen];
    if (_bt.state == OBJBluetoothInputState::open) _bt.close();
    // Another card: the aggregate is built on the old one, so it goes first (JUCE back on the real
    // card BEFORE the aggregate is destroyed under it).
    if (_aggregate) [self leaveAggregate];

    auto setup = dm.getAudioDeviceSetup();
    // Même carte : on ne touche à rien (le setup reste identique, JUCE ne rouvre pas) — c'est le
    // cas du rappel du choix mémorisé à l'apparition de la fenêtre.
    const bool sameDevice = dm.getCurrentAudioDevice() != nullptr && setup.outputDeviceName == newName;
    setup.outputDeviceName = newName;
    // Autre carte : on N'EMPORTE PAS la fréquence de l'ancienne (c'est elle qui, rejouée sur la
    // nouvelle, changeait la fréquence nominale d'une carte pour tout le système). 0 = « celle
    // dont la carte tourne déjà » (AudioDeviceManager::chooseBestSampleRate).
    if (!sameDevice) {
        setup.sampleRate = 0;
        // The inputs belong to the card they were opened on: another card starts with them closed
        // (the user opens them again), never half-open on the previous card.
        [self releaseInputMeter];
        setup.inputDeviceName = {};
        setup.inputChannels.clear();
        setup.useDefaultInputChannels = false;
    }
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR setting device: %s", err.toRawUTF8());
        return;
    }
    if (!sameDevice) [self applySampleRatePolicy];
    if (reopenInputs && !sameDevice) {
        // The new output may BE the chosen input card: then it is the same card again.
        if ([_inputDeviceUID isEqualToString:@([self outputCardUID].c_str())]) { [_inputDeviceUID release]; _inputDeviceUID = nil; }
        if (_inputDeviceUID != nil) {
            NSString* why = [self openAudioInputs];
            if (why != nil) { [self setBluetoothFailure:why]; NSLog(@"[OBJ] inputs not reopened on the new output: %@", why); }
        }
        [self notifyAudioDeviceChanged];
    }
    // Relance si on était en lecture (l'Edit est intact, pas besoin de reconstruire)
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
}

// MARK: Réglages audio avancés (fréquence d'échantillonnage / taille du buffer)

- (NSArray<NSNumber*>*)availableSampleRates {
    auto& dm = [self cards];
    NSMutableArray* result = [NSMutableArray array];
    if (auto* dev = dm.getCurrentAudioDevice())
        for (double r : dev->getAvailableSampleRates())
            [result addObject:@(r)];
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
    BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    auto& dm = [self cards];
    auto setup = dm.getAudioDeviceSetup();
    setup.sampleRate = rate;
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR setting sample rate: %s", err.toRawUTF8());
        return;
    }
    // Un choix explicite de l'utilisateur : ni imposé ni corrigé, donc `adopt`.
    if (auto* dev = dm.getCurrentAudioDevice()) {
        _rateDecision       = (int)OBJRateDecisionKind::adopt;
        _rateBeforeDecision = _rateDecided = dev->getCurrentSampleRate();
    }
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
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
    [self applyOverloadLimit];
}

- (void)setBufferSize:(NSInteger)frames {
    NSLog(@"[OBJ] setBufferSize: %ld", (long)frames);
    BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    auto& dm = [self cards];
    auto setup = dm.getAudioDeviceSetup();
    setup.bufferSize = (int)frames;
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR setting buffer size: %s", err.toRawUTF8());
        return;
    }
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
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
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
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
    return [self openSeparateAudioInputsFor:uid];
}

/// The inputs of ANOTHER card than the output's. `--virtual-audio`: the virtual second card, as one
/// device with the output card's outputs. A real CoreAudio card: the private aggregate.
- (NSString* _Nullable)openSeparateAudioInputsFor:(NSString*)uid {
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    if (type == nullptr) return @"no audio device is open";
    if (type->getTypeName() == "CoreAudio") return [self openAggregateInputsFor:uid];
    if (type->getTypeName() != objvirtual::cardName())
        return @"an input card different from the output card is not available on this card type";

    auto setup = dm.getAudioDeviceSetup();
    const juce::String inName = juce::String::fromUTF8([uid UTF8String]);
    const int numIn = inName == objvirtual::secondCardName() ? objvirtual::state().config.numIn2
                                                              : objvirtual::state().config.numIn;
    if (numIn <= 0) return @"this input card has no input channels";

    NSLog(@"[OBJ] openSeparateAudioInputs : %s, %d canaux", inName.toRawUTF8(), numIn);
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];
    const auto before = setup;
    setup.inputDeviceName = inName;
    setup.useDefaultInputChannels = false;
    setup.inputChannels.clear();
    setup.inputChannels.setRange(0, numIn, true);
    auto err = dm.setAudioDeviceSetup(setup, true);
    NSString* failure = nil;
    if (!err.isEmpty()) {
        NSLog(@"[OBJ] ERROR opening the inputs: %s", err.toRawUTF8());
        failure = [NSString stringWithUTF8String:err.toRawUTF8()];
        auto back = before;
        dm.setAudioDeviceSetup(back, true);
    } else {
        [self ensureInputMeter];
    }
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
    return failure;
}

/// The inputs of a REAL card other than the output card: one private aggregate of both, opened as ONE
/// CoreAudio device (so JUCE builds no combiner — the output is the master clock and the input
/// is drift-compensated against it). The input card is listed first, so its channels are the aggregate's
/// first (window [0, N)); the output card's channels follow, at [J, J+M).
- (NSString* _Nullable)openAggregateInputsFor:(NSString*)uid {
    auto& dm = [self cards];
    auto* type = dm.getCurrentDeviceTypeObject();
    auto* cur  = dm.getCurrentAudioDevice();
    if (type == nullptr || cur == nullptr || !cur->isOpen()) return @"no audio device is open";

    const std::string outUID = [self outputCardUID];
    if (outUID.empty()) return @"the output card cannot be identified";
    const std::string inUID = std::string([uid UTF8String]);
    objaggregate::Card outCard, inCard;
    if (!objaggregate::describe(outUID, outCard)) return @"the output card is not available";
    if (!objaggregate::describe(inUID, inCard))   return @"this input card is not available";
    if (inCard.inputChannels <= 0) return @"this input card has no input channels";
    if (outCard.outputChannels <= 0) return @"the output card has no output channels";
    const objaggregate::Window win = objaggregate::window(outCard, inCard);

    // THE FREQUENCY: the output card decides, the input card aligns on it or the choice is refused with a
    // message (never the other way round, never a resampling nobody asked for).
    {
        const double outRate = cur->getCurrentSampleRate();
        const OBJInputRateDecision d = objDecideInputRate(outRate, objaggregate::nominalRate(inUID),
                                                          objaggregate::availableRates(inUID));
        if (d.kind == OBJInputRateKind::refuse) {
            NSLog(@"[OBJ] input card refused: %s runs at %.0f Hz and does not offer %.0f Hz", inCard.name.c_str(),
                  objaggregate::nominalRate(inUID), outRate);
            return [NSString stringWithFormat:@"%s does not offer %.0f Hz, the rate of the output card (it runs at %.0f Hz).",
                    inCard.name.c_str(), outRate, objaggregate::nominalRate(inUID)];
        }
        if (d.kind == OBJInputRateKind::align && !objaggregate::setNominalRate(inUID, d.rate))
            return [NSString stringWithFormat:@"%s did not move to %.0f Hz, the rate of the output card.",
                    inCard.name.c_str(), d.rate];
    }

    const auto before = dm.getAudioDeviceSetup();     // the REAL setup, put back on any failure
    NSLog(@"[OBJ] openAggregateInputs : in %s (%d), out %s (%d, window from %d)", inCard.name.c_str(), win.inCount,
          outCard.name.c_str(), win.outCount, win.outFirst);
    const BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    std::string error;
    objaggregate::Live live = objaggregate::create(outCard, inCard, ++_aggregateSerial, error);
    if (!live) {
        NSLog(@"[OBJ] ERROR aggregate: %s", error.c_str());
        return [NSString stringWithUTF8String:error.c_str()];
    }
    type->scanForDevices();
    // The aggregate must be listed under its name, on both sides, or JUCE would answer "No such device"
    // with the output already deleted.
    const juce::String aggName(live.name);
    if (!type->getDeviceNames(false).contains(aggName) || !type->getDeviceNames(true).contains(aggName)) {
        objaggregate::destroy(live);
        NSLog(@"[OBJ] ERROR aggregate: not listed by the audio system");
        return @"the aggregate device is not listed by the audio system";
    }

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
    _aggregateRealSetup = before;

    // The output channels: the same COUNT as on the real card, shifted to the window.
    juce::BigInteger outMask;
    const juce::BigInteger realOut = cur->getActiveOutputChannels();
    for (int i = 0; i < win.outCount; ++i)
        if (realOut[i]) outMask.setBit(win.outFirst + i);
    if (outMask.isZero()) outMask.setRange(win.outFirst, std::min(2, win.outCount), true);

    auto setup = before;
    setup.outputDeviceName = aggName;
    setup.inputDeviceName  = aggName;
    setup.useDefaultOutputChannels = false;
    setup.outputChannels = outMask;
    setup.useDefaultInputChannels = false;
    setup.inputChannels.clear();
    setup.inputChannels.setRange(win.inFirst, win.inCount, true);
    setup.sampleRate = cur->getCurrentSampleRate();      // the output card's: the aggregate follows its master

    auto err = dm.setAudioDeviceSetup(setup, true);
    NSString* failure = nil;
    if (!err.isEmpty()) failure = [NSString stringWithUTF8String:err.toRawUTF8()];
    else {
        // The anti-combiner guard: what is open must be ONE CoreAudio device, our aggregate, with the
        // input window we asked for. Anything else is a combiner (or nothing) — back out.
        auto* d = dm.getCurrentAudioDevice();
        if (d == nullptr || !d->isOpen() || d->getTypeName() != "CoreAudio" || d->getName() != aggName
            || d->getActiveInputChannels().countNumberOfSetBits() != win.inCount)
            failure = @"the audio system did not open the input card as expected";
    }
    if (failure != nil) {
        NSLog(@"[OBJ] ERROR opening the aggregate inputs: %@", failure);
        [self leaveAggregateWithSetup:before];
    } else {
        [self ensureInputMeter];
    }
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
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
    switch (_bt.poll(objBtNow())) {
        case OBJBluetoothAction::none: return;
        case OBJBluetoothAction::giveUp:
            [self setBluetoothFailure:@"The Bluetooth microphone did not settle: the audio system kept changing. Try again."];
            NSLog(@"[OBJ] Bluetooth input: given up");
            [self releaseBluetoothHelpers];
            [self notifyAudioDeviceChanged];
            return;
        case OBJBluetoothAction::openNow: {
            NSLog(@"[OBJ] Bluetooth input: calm, opening");
            NSString* uid = [[_btUID copy] autorelease];
            // The watch and the timer go BEFORE the open (it changes the device itself); the pre-switch stays
            // until the inputs are open, or the headset would flip back to music under it.
            [self releaseBluetoothWatching];
            NSString* why = [self openSeparateAudioInputsFor:uid];
            if (why != nil) { _bt.failed(); [self setBluetoothFailure:why]; } else _bt.opened();
            [self releaseBluetoothHelpers];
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
    setup.inputDeviceName = {};
    setup.inputChannels.clear();
    setup.useDefaultInputChannels = false;
    // Real card, its own channel mask — the aggregate's is not meaningful on it.
    auto err = dm.setAudioDeviceSetup(setup, true);
    if (!err.isEmpty()) NSLog(@"[OBJ] ERROR leaving the aggregate: %s", err.toRawUTF8());
    objaggregate::destroy(_aggregate);
    {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        objAgg().live = false;           // `name` stays: a late save may still carry it
        objAgg().inputCount = 0;
    }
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
        if (wasPlayingAgg) {
            dispatch_async(dispatch_get_main_queue(), ^{
                dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
            });
        }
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
    if (wasPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [self play]; });
        });
    }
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
    if (st.secondOutPresent == (bool) present) return nil;
    st.secondOutPresent = present;
    if (st.fireDeviceChange) st.fireDeviceChange();
    return nil;
}

// MARK: Virtual card (--virtual-audio)

/// Test hook (`audio.virtual.capture`): starts keeping what the card plays, or stops and writes it (32-bit float, stereo).
- (NSString* _Nullable)captureVirtualOutput:(BOOL)on seconds:(double)seconds to:(NSString* _Nullable)path {
    auto& st = objvirtual::state();
    if (!st.active) return @"the virtual card is not active (launch with --virtual-audio)";
    auto* dev = [self cards].getCurrentAudioDevice();
    if (dev == nullptr) return @"no card is open";
    if (on) {
        if (st.capturing.load()) return @"already capturing";
        st.capture.assign((size_t) (2 * std::clamp(seconds, 1.0, 120.0) * dev->getCurrentSampleRate()), 0.0f);
        st.captureAt = 0;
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
