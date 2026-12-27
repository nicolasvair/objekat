//
//  OBJBridgeTapPlugin.h
//  objekat
//
//  The TAP of the audio bridge: an engine-only marker laid at the END of a source's chain (after
//  its fader and its window, so what it records is what is HEARD of the source — the point the
//  sends tap), or of a stem's chain (after the bus fader and the meter).
//
//  It never touches what passes through. The graph builder does not build a PluginNode for it: it builds a
//  BridgeTapNode in its place (createPluginNodeForList, patch 0037), which records the signal in
//  the ring this plugin carries (`BridgeTapSource::ring`). What is recorded goes through this plugin's
//  SHUTTER first (a copy, as for a send): the key taken on the child of a muted group is cut there
//  (S-MIX-26). The plugin exists because the ring and
//  the age of the previous build must outlive every graph, and a plugin outlives the graph.
//
//  It is NOT a model plugin: the model never sees it, never saves it, and gives it no id of its
//  own — the engine mints the EditItemID, so the "a plugin id is unique in the project" rule is
//  not concerned. Why a plugin and not a node, same reasoning as the send plugin: a chain lives
//  on the plugin list of its clip, inside a TimedNode.
//  @see tracktion_ObjBridge.h, docs/plan_sidechain.md §5.8
//

#pragma once

#include <tracktion_engine/tracktion_engine.h>
#include "OBJListeningHold.h"

namespace tracktion { inline namespace engine {

//==============================================================================
/// A shutter: open or shut, on a 5 ms ramp (the ramp of a mute). Its state is a property of the plugin's tree, so that a
/// render's clone has it; written by the main thread, read once per block by the audio thread.
class ObjShutter
{
public:
    ObjShutter (juce::ValueTree& state)                     { isShut.referTo (state, juce::Identifier ("shut"), nullptr, false); }

    void set (bool shut)                                    { if (isShut.get() != shut) isShut = shut; }
    /// Main thread, before the listening is held. @see OBJListeningHold.h
    void remember()                                         { remembered = isShut.get(); }
    void restore (const juce::ValueTree& v)                 { copyPropertiesToCachedValues (v, isShut); }

    void prepare (double sampleRate)
    {
        level.reset (sampleRate > 0.0 ? sampleRate : 44100.0, 0.005);
        level.setCurrentAndTargetValue (target());
    }

    void apply (juce::AudioBuffer<float>& buffer, int start, int n)
    {
        if (n <= 0)
            return;

        level.setTargetValue (target());

        if (! level.isSmoothing())
        {
            if (level.getTargetValue() == 0.0f)
                buffer.clear (start, n);
            return;
        }

        const int numChans = buffer.getNumChannels();

        for (int i = 0; i < n; ++i)
        {
            const float g = level.getNextValue();
            for (int c = 0; c < numChans; ++c)
                buffer.getWritePointer (c, start)[i] *= g;
        }
    }

private:
    juce::CachedValue<bool> isShut;
    bool remembered = false;
    juce::SmoothedValue<float> level { 1.0f };              // audio thread only

    float target() const
    {
        return (objListeningIsHeld.load (std::memory_order_acquire) ? remembered : isShut.get()) ? 0.0f : 1.0f;
    }
};

//==============================================================================
class ObjBridgeTapPlugin  : public Plugin,
                            public BridgeTapSource
{
public:
    ObjBridgeTapPlugin (PluginCreationInfo info)
        : Plugin (info), shutter (state)
    {
    }

    ~ObjBridgeTapPlugin() override
    {
        notifyListenersOfDeletion();
    }

    using Ptr = juce::ReferenceCountedObjectPtr<ObjBridgeTapPlugin>;

    static const char* getPluginName()                      { return NEEDS_TRANS("Bridge Tap"); }
    static const char* xmlTypeName;

    static juce::ValueTree create()
    {
        juce::ValueTree v (IDs::PLUGIN);
        v.setProperty (IDs::type, xmlTypeName, nullptr);
        return v;
    }

    //==============================================================================
    juce::String getName() const override                   { return TRANS("Bridge Tap"); }
    juce::String getPluginType() override                   { return xmlTypeName; }
    juce::String getShortName (int) override                { return "Tap"; }
    juce::String getSelectableDescription() override        { return getName(); }
    bool shouldMeasureCpuUsage() const noexcept final       { return false; }

    int getNumOutputChannelsGivenInputs (int numInputs) override    { return juce::jmax (2, numInputs); }
    BusLayout getBusses() const override                            { return BusLayout::singlePassThrough(); }

    bool processesTapCopy() const override                  { return true; }

    void initialise (const PluginInitialisationInfo& info) override     { shutter.prepare (info.sampleRate); }
    void deinitialise() override {}

    /// Called by the BridgeTapNode on the COPY it records.
    void applyToBuffer (const PluginRenderContext& fc) override
    {
        if (fc.destBuffer != nullptr)
            shutter.apply (*fc.destBuffer, fc.bufferStartSample, fc.bufferNumSamples);
    }

    void restorePluginStateFromValueTree (const juce::ValueTree& v) override    { shutter.restore (v); }

    ObjShutter shutter;

private:
    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR (ObjBridgeTapPlugin)
};

inline const char* ObjBridgeTapPlugin::xmlTypeName = "objBridgeTap";

//==============================================================================
/** Right behind a tap: what cuts a source a solo leaves out, while its key goes on (S-MIX-25). An object's window-fade
    has its own dry gate, but upstream of the tap, and a stem has no window at all: here, one place serves both. Laid and
    removed with the tap, so that a solo never rebuilds the graph for it. Engine-only, like the tap. */
class ObjListeningGatePlugin  : public Plugin
{
public:
    ObjListeningGatePlugin (PluginCreationInfo info)
        : Plugin (info), shutter (state)
    {
    }

    ~ObjListeningGatePlugin() override                      { notifyListenersOfDeletion(); }

    static const char* getPluginName()                      { return NEEDS_TRANS("Listening Gate"); }
    static const char* xmlTypeName;

    static juce::ValueTree create()
    {
        juce::ValueTree v (IDs::PLUGIN);
        v.setProperty (IDs::type, xmlTypeName, nullptr);
        return v;
    }

    juce::String getName() const override                   { return TRANS("Listening Gate"); }
    juce::String getPluginType() override                   { return xmlTypeName; }
    juce::String getShortName (int) override                { return "Gate"; }
    juce::String getSelectableDescription() override        { return getName(); }
    bool shouldMeasureCpuUsage() const noexcept final       { return false; }
    BusLayout getBusses() const override                    { return BusLayout::singlePassThrough(); }

    void initialise (const PluginInitialisationInfo& info) override     { shutter.prepare (info.sampleRate); }
    void deinitialise() override {}

    void applyToBuffer (const PluginRenderContext& fc) override
    {
        if (isEnabled() && fc.destBuffer != nullptr)
            shutter.apply (*fc.destBuffer, fc.bufferStartSample, fc.bufferNumSamples);
    }

    void restorePluginStateFromValueTree (const juce::ValueTree& v) override    { shutter.restore (v); }

    ObjShutter shutter;

private:
    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR (ObjListeningGatePlugin)
};

inline const char* ObjListeningGatePlugin::xmlTypeName = "objListeningGate";

}} // namespace tracktion { inline namespace engine }
