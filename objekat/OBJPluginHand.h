//
//  OBJPluginHand.h
//  objekat
//
//  What a hand does in a plugin's own window, as the plugin tells it (M-EDI-30, @see EditViewModel+PluginHand). Read at the
//  juce::AudioProcessor, below Tracktion: some plugins never say it to the AutomatableParameter. Shared by both engines.
//

#pragma once

namespace objhand {

enum Event { Begin = 0, End = 1, Value = 2, State = 3 };       // @see EditViewModel.PluginHandEvent
using Say = std::function<void (int event, int parameter)>;

/// Heard at once on the main thread — `Begin` must be heard before the value moves. From any other (a plugin that writes its
/// parameters while it processes), only counted there: no allocation, one passage on the main thread for all of them.
struct Relay : juce::AsyncUpdater {
    const Say tell;
    std::atomic<int> begins { 0 }, ends { 0 }, values { 0 }, states { 0 }, parameter { -1 };
    explicit Relay(Say s) : tell(std::move(s)) {}
    ~Relay() override { cancelPendingUpdate(); }
    void say(int event, int p) {
        if (juce::MessageManager::existsAndIsCurrentThread()) { tell(event, p); return; }
        (event == Begin ? begins : event == End ? ends : event == Value ? values : states).fetch_add(1);
        if (p >= 0) parameter.store(p);
        triggerAsyncUpdate();
    }
    void handleAsyncUpdate() override {
        const int p = parameter.load();
        for (int n = begins.exchange(0); n > 0; --n) tell(Begin, p);
        if (values.exchange(0) > 0) tell(Value, p);
        if (states.exchange(0) > 0) tell(State, -1);
        for (int n = ends.exchange(0); n > 0; --n) tell(End, p);
    }
};

/// A change of latency or of the parameter list alone is no setting.
inline bool isSetting(const juce::AudioProcessorListener::ChangeDetails& d) { return d.programChanged || d.nonParameterStateChanged; }

struct Watcher : juce::AudioProcessorListener {
    juce::AudioProcessor* const processor;
    Relay relay;
    std::function<bool(juce::AudioProcessor*)> stillThere;      // the instance may have been replaced under the window
    Watcher(juce::AudioProcessor* p, Say s, std::function<bool(juce::AudioProcessor*)> alive)
        : processor(p), relay(std::move(s)), stillThere(std::move(alive)) { processor->addListener(this); }
    ~Watcher() override { if (stillThere(processor)) processor->removeListener(this); }
    void audioProcessorParameterChanged(juce::AudioProcessor*, int i, float) override { relay.say(Value, i); }
    void audioProcessorChanged(juce::AudioProcessor*, const ChangeDetails& d) override { if (isSetting(d)) relay.say(State, -1); }
    void audioProcessorParameterChangeGestureBegin(juce::AudioProcessor*, int i) override { relay.say(Begin, i); }
    void audioProcessorParameterChangeGestureEnd(juce::AudioProcessor*, int i) override { relay.say(End, i); }
};

/// A VST3 whose window and sound are two objects learns a value only as it PLAYS: while nothing plays it (the head stopped, or
/// outside its object), its state still says the old one. A few samples of silence, heard by nobody, tell it. Main thread; safe
/// beside the audio thread, `processBlock` of JUCE's VST3 taking its own lock. False: not a plugin of that kind.
inline bool hear(juce::AudioPluginInstance& p) {
    if (p.getPluginDescription().pluginFormatName != "VST3" || p.isUsingDoublePrecision() || p.getSampleRate() <= 0) return false;
    juce::AudioBuffer<float> silence(std::max(1, std::max(p.getTotalNumInputChannels(), p.getTotalNumOutputChannels())), std::max(1, std::min(32, p.getBlockSize())));
    silence.clear();
    juce::MidiBuffer none;
    p.processBlock(silence, none);
    return true;
}

/// DEBUG: what a native window does, with no window.
inline bool play(juce::AudioProcessor& p, NSString* action, int index, float value) {
    if ([action isEqualToString:@"state"]) { p.updateHostDisplay(juce::AudioProcessorListener::ChangeDetails().withProgramChanged(true)); return true; }
    auto& all = p.getParameters();
    if (index < 0 || index >= all.size() || !all[index]) return false;
    if ([action isEqualToString:@"begin"]) all[index]->beginChangeGesture();
    else if ([action isEqualToString:@"end"]) all[index]->endChangeGesture();
    else if ([action isEqualToString:@"set"]) all[index]->setValueNotifyingHost(juce::jlimit(0.0f, 1.0f, value));
    else return false;
    return true;
}

}  // namespace objhand
