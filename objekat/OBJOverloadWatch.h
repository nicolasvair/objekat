//
//  OBJOverloadWatch.h
//  objekat
//
//  Tracktion cuts a block by itself but tells nobody. Laid as its global output processor, this one reads, after each
//  block, the very figure Tracktion compares with its limit before the next (DeviceManager::audioDeviceIOCallbackInternal).
//  It never touches the sound.
//

#pragma once

#include <tracktion_engine/tracktion_engine.h>
#include "Shared/OBJOverload.h"

class OBJOverloadWatch : public juce::AudioProcessor
{
public:
    explicit OBJOverloadWatch (tracktion::engine::DeviceManager& dm) : deviceManager (dm) {}

    const juce::String getName() const override                     { return "OBJOverloadWatch"; }
    void prepareToPlay (double, int) override                       {}
    void releaseResources() override                                {}
    double getTailLengthSeconds() const override                    { return 0; }
    bool acceptsMidi() const override                               { return false; }
    bool producesMidi() const override                              { return false; }
    juce::AudioProcessorEditor* createEditor() override             { return nullptr; }
    bool hasEditor() const override                                 { return false; }
    int getNumPrograms() override                                   { return 1; }
    int getCurrentProgram() override                                { return 0; }
    void setCurrentProgram (int) override                           {}
    const juce::String getProgramName (int) override                { return {}; }
    void changeProgramName (int, const juce::String&) override      {}
    void getStateInformation (juce::MemoryBlock&) override          {}
    void setStateInformation (const void*, int) override            {}

    void processBlock (juce::AudioBuffer<float>&, juce::MidiBuffer&) override { objoverload::blockEnded (deviceManager.getCpuUsage()); }

private:
    tracktion::engine::DeviceManager& deviceManager;
};
