// Banc de latence — chargement des plugins (repris du spike d'octobre, tools/sandbox-spike).
#pragma once
#include <juce_audio_processors_headless/juce_audio_processors_headless.h>
#include "common.h"
#include <memory>

namespace mrb {
using Chain = std::vector<std::unique_ptr<juce::AudioPluginInstance>>;

// "au:aufx:dely:appl". La description d'un AU se construit à la main.
inline bool loadChain (juce::AudioPluginFormatManager& fm, const std::string& spec, int count, double sr, int block,
                       Chain& out, juce::String& err) {
    auto t = juce::StringArray::fromTokens (juce::String (spec), ":", "");
    if (count > 0 && (t.size() != 4 || t[0] != "au")) { err = "plugin spec must be au:type:subtype:manufacturer"; return false; }
    for (int i = 0; i < count; ++i) {
        juce::PluginDescription d;
        d.pluginFormatName = "AudioUnit";
        d.fileOrIdentifier = "AudioUnit:" + t[1] + "," + t[2] + "," + t[3];
        d.name = spec;
        auto p = fm.createPluginInstance (d, sr, block, err);
        if (! p) return false;
        p->enableAllBuses();
        p->setPlayConfigDetails (2, 2, sr, block);
        p->prepareToPlay (sr, block);
        out.push_back (std::move (p));
    }
    return true;
}
inline void processChain (Chain& c, juce::MidiBuffer& midi, float* const* ch, int n) {
    juce::AudioBuffer<float> buf (const_cast<float**> (ch), 2, n);
    for (auto& p : c) { midi.clear(); p->processBlock (buf, midi); }
}
} // namespace mrb
