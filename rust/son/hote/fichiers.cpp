// Lire et écrire un fichier son, avec JUCE. Rien d'autre : ce qui décide est en Rust (src/fichiers.rs).
#include <juce_audio_formats/juce_audio_formats.h>
#include <limits>

namespace {
struct Lecteur { juce::FileInputStream* flux = nullptr; std::unique_ptr<juce::AudioFormatReader> lit; };
struct Ecrivain { std::unique_ptr<juce::AudioFormatWriter> ecrit; };
struct Fiche { double frequence; int64_t images; int32_t canaux, par_morceaux; };

// Le nom du fichier ne compte pas : le contenu dit quel format c'est. WAV et AIFF d'abord, ceux qui se lisent par morceaux à l'image près.
juce::AudioFormatManager& formats() {
    static juce::AudioFormatManager m;
    static const bool faits = [] { m.registerBasicFormats(); return true; }();
    juce::ignoreUnused (faits);
    return m;
}
}

extern "C" {
void* hote_lire_ouvrir (const char* chemin, Fiche* fiche) {
    const juce::File f (juce::String::fromUTF8 (chemin));
    for (int k = 0; k < formats().getNumKnownFormats(); ++k) {
        auto flux = std::make_unique<juce::FileInputStream> (f);
        if (! flux->openedOk()) return nullptr;
        auto l = std::make_unique<Lecteur>(); l->flux = flux.get();
        l->lit.reset (formats().getKnownFormat (k)->createReaderFor (flux.release(), true));
        if (! l->lit || l->lit->lengthInSamples <= 0 || l->lit->sampleRate <= 0 || l->lit->numChannels < 1) continue;
        const auto nom = l->lit->getFormatName();
        *fiche = { l->lit->sampleRate, l->lit->lengthInSamples, (int32_t) l->lit->numChannels, nom.startsWith ("WAV") || nom.startsWith ("AIFF") };
        return l.release();
    }
    return nullptr;
}
int32_t hote_lire (void* p, int64_t de, int32_t n, float* const* vers, int32_t canaux) {
    auto& l = *static_cast<Lecteur*> (p);
    juce::AudioBuffer<float> b (const_cast<float**> (vers), canaux, n);
    const bool bon = l.lit->read (&b, 0, n, de, true, true);
    return bon && ! l.flux->getStatus().failed();
}
void hote_lire_fermer (void* p) { delete static_cast<Lecteur*> (p); }

// `depart` : où le fichier commence sur la timeline, en images (référence BWAV).
void* hote_ecrire_ouvrir (const char* chemin, int32_t flac, double frequence, int32_t bits, int64_t depart) {
    const juce::File f (juce::String::fromUTF8 (chemin));
    std::unique_ptr<juce::OutputStream> flux = f.createOutputStream();
    if (! flux) return nullptr;
    auto o = juce::AudioFormatWriterOptions{}.withSampleRate (frequence).withNumChannels (2).withBitsPerSample (bits);
    auto e = std::make_unique<Ecrivain>();
    if (flac) e->ecrit = juce::FlacAudioFormat().createWriterFor (flux, o);
    else {
        std::unordered_map<juce::String, juce::String> m;
        const auto tout = juce::WavAudioFormat::createBWAVMetadata ({}, "created by objekat", {}, juce::Time::getCurrentTime(), depart, {});
        for (auto& k : tout.getAllKeys()) m[k] = tout[k];
        e->ecrit = juce::WavAudioFormat().createWriterFor (flux, o.withMetadataValues (m));
    }
    return e->ecrit ? e.release() : nullptr;
}
int32_t hote_ecrire (void* p, float* const* ch, int32_t n) {
    const juce::AudioBuffer<float> b (const_cast<float**> (ch), 2, n);
    return static_cast<Ecrivain*> (p)->ecrit->writeFromAudioSampleBuffer (b, 0, n);
}
int32_t hote_ecrire_vider (void* p) { return static_cast<Ecrivain*> (p)->ecrit->flush(); }
void hote_ecrire_fermer (void* p) { delete static_cast<Ecrivain*> (p); }
}
