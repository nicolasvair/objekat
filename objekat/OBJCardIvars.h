//  OBJCardIvars.h — the variables of OBJCards.h, included INSIDE the @implementation braces of each engine (no guard, on
//  purpose). The engine also has `_monitoredInputs`, `_inputMonitorGains`, `_armedInputs` and `_recordingActive`.

    // Décision de fréquence de la carte (@see -applySampleRatePolicy, OBJSampleRatePolicy.h).
    // `_rateDecision` = OBJRateDecisionKind ; 0 (adopt) tant qu'aucune décision n'a été prise.
    int    _rateDecision;
    double _rateBeforeDecision;   // la fréquence de la carte AU MOMENT de la décision
    double _rateDecided;          // celle qu'elle a eue APRÈS (sert à repérer une décision périmée)
    // Peak meter on the card's inputs; registered on the device manager ONLY while the inputs are
    // open (@see OBJInputMeter, -openAudioInputs).
    std::unique_ptr<OBJInputMeter>                        _inputMeter;

    // The card the INPUTS are taken from, when it is not the output card: its CoreAudio UID (the name of
    // the second card under `--virtual-audio`). nil = the output card's own inputs, which is the default
    // and the only thing that existed before. Only a CHOICE, remembered while the inputs are closed;
    // opening them is what uses it (@see -setInputDevice:, -openAudioInputs).
    NSString*                                             _inputDeviceUID;

    // The output card locked to the project in front, and the locked input card that is not there (its name).
    OBJLockedCardGuard                                    _lockedCard;
    NSString*                                             _awaitedInputCard;
    double                                                _awaySince;         // @see -outputCardIsAway
    int                                                   _holdToken;

    // The private aggregate held while the inputs come from a card other than the output card
    // (@see -openAggregateInputs). `_aggregateRealSetup` is the setup as it was on the REAL output card
    // just before: leaving the aggregate puts it back, channel mask included.
    objaggregate::Live                                    _aggregate;
    int                                                   _aggregateSerial;
    BOOL                                                  _aggregateIsVirtual;

    // The Bluetooth microphone: the machine that decides when it is safe to build the aggregate, and what it
    // owns while it waits (@see -beginBluetoothOpenFor:). `_btFailure` outlives the machine's `failed` state
    // until the next request, a close or a change of card, so the interface can say why.
    OBJBluetoothInputMachine                              _bt;
    OBJAbsenceJudge                                       _absence;           // @see -checkCardPresence
    NSString*                                             _inputCardName;     // the chosen input card's name, for a message after it is gone
    BOOL                                                  _inCardLoss;
    int                                                   _presenceToken;
    NSString*                                             _btUID;
    NSString*                                             _btFailure;
    dispatch_source_t                                     _btTimer;
    std::unique_ptr<objaggregate::PreSwitch>              _btPreSwitch;
    std::unique_ptr<OBJInputCardWatch>                    _btWatch;
    juce::AudioDeviceManager::AudioDeviceSetup            _aggregateRealSetup;
