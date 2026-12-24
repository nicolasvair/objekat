//
//  OBJRenderTap.h
//  objekat
//
//  What a render writes and measures, whichever engine renders: the file formats, the peaks drawn while it is
//  made, its loudness. Moved out of OBJEngineCore.mm as it was; nothing here knows an engine. C++ only.
//

#pragma once
#import <Foundation/Foundation.h>
#include <juce_audio_formats/juce_audio_formats.h>
#include <atomic>
#include <memory>
#include <vector>
#include "Shared/OBJLoudness.h"

// Format WAV des rendus : celui de JUCE, à une différence près — le champ « Originator » du chunk
// bext vaut « created by objekat ».
//
// Pourquoi ici : Tracktion écrit `"tracktion"` dans ce champ, SANS condition, au moment du rendu
// (AudioFileUtils::addBWAVStartToMetadata, appelé par NodeRenderContext qui ÉCRASE r.metadata —
// pré-remplir les métadonnées du Renderer::Parameters ne sert donc à rien). Le seul point de passage
// qui voit la valeur finale et qui nous appartient est le format d'écriture : on le dérive, on
// remplace la valeur à la création du writer, et on laisse tout le reste (début BWF, date, taux,
// profondeur) à JUCE. Pas de patch moteur. « created by objekat » = 18 caractères pour 32 octets.
// Utilisé aux DEUX seuls sites de rendu : renderTrackToFileAsync (bake, consolidé, aperçu live) et
// exportMixToFileAsync (export WAV, panneau, régions). Le MP3 n'est pas concerné.
struct OBJWavAudioFormat final : public juce::WavAudioFormat {
    using juce::WavAudioFormat::createWriterFor;

    std::unique_ptr<juce::AudioFormatWriter> createWriterFor(std::unique_ptr<juce::OutputStream>& stream,
                                                             const juce::AudioFormatWriterOptions& options) override {
        auto meta = options.getMetadataValues();
        const juce::String key(juce::WavAudioFormat::bwavOriginator);
        auto it = meta.find(key);
        if (it != meta.end())
            it->second = "created by objekat";
        return juce::WavAudioFormat::createWriterFor(stream, options.withMetadataValues(meta));
    }
};

// Sonde du rendu d'export : les crêtes de ce qui vient d'être rendu, pendant qu'on rend.
//
// C'est l'accroche que Tracktion offre déjà — NodeRenderContext passe chaque bloc à son
// IncomingDataReceiver après dithering et juste avant l'écriture. Les échantillons sont donc déjà
// là : la sonde ne coûte qu'un min/max, sans patch de moteur et sans relire le fichier.
//
// Deux contraintes expliquent la forme. addBlock arrive sur le THREAD DE RENDU et le sondage vient
// du thread principal : d'où des atomiques relâchées et pas un verrou — un verrou ferait attendre
// le rendu pour un dessin, et une crête lue à moitié écrite ne coûte qu'un pixel d'un seau, le
// temps d'une image. Et le nombre de seaux est FIXE : la mémoire ne dépend pas de la durée.
//
// SONIE (BS.1770-4 / EBU R128). La même accroche porte la mesure : chaque bloc rendu passe dans
// `objloud_process` (Shared/OBJLoudness.h — pondération K recalculée pour la vraie fréquence,
// énergie par sous-blocs de 100 ms, true peak 4×), qui rend un sous-bloc à chaque fois qu'un est
// complet. Les sous-blocs sont publiés un par un (énergie, crête) dans un tableau dont la taille est
// connue dès `reset` — durée du rendu ÷ 100 ms — et alloué là, sur le thread principal, AVANT que le
// rendu ne démarre : `addBlock` (thread de rendu) n'alloue rien et ne prend aucun verrou. Le lecteur
// (le poll à 10 Hz) relit incrémentalement : les valeurs sont écrites en relaxed PUIS le compteur
// `loudBlocks` en release, lu en acquire — un sous-bloc compté est donc un sous-bloc entièrement
// écrit, ce qui est plus exigeant que pour les crêtes (où une lecture à moitié écrite ne coûte qu'un
// pixel) : une énergie lue à moitié fausserait toute la fenêtre de 3 s qui la contient.
// Le calcul des fenêtres et des portes est fait côté Swift (LoudnessAnalysis) : ici, seulement le signal.
struct OBJExportTap : public juce::AudioFormatWriter::ThreadedWriter::IncomingDataReceiver {
    static constexpr int kBuckets = 1024;

    std::atomic<float>      lo[kBuckets];
    std::atomic<float>      hi[kBuckets];
    std::atomic<int>        filled { 0 };          // seaux déjà touchés, donc avancement visible
    std::atomic<long long>  totalSamples { 0 };

    // — Sonie : les sous-blocs de 100 ms déjà mesurés.
    struct LoudSeries {
        int capacity = 0;
        std::unique_ptr<std::atomic<double>[]> energy;
        std::unique_ptr<std::atomic<float>[]>  truePeak;
        explicit LoudSeries(int n) : capacity(n),
            energy(new std::atomic<double>[(size_t) n]), truePeak(new std::atomic<float>[(size_t) n]) {
            for (int i = 0; i < n; ++i) {
                energy[(size_t) i].store(0.0, std::memory_order_relaxed);
                truePeak[(size_t) i].store(0.0f, std::memory_order_relaxed);
            }
        }
    };
    std::atomic<LoudSeries*>                 loudSeries { nullptr };   // publiée par reset()
    std::atomic<int>                         loudBlocks { 0 };         // sous-blocs COMPLETS, release
    std::vector<std::unique_ptr<LoudSeries>> loudOwned;                // propriétaire (reset + destructeur)
    OBJLoudness*                             loudState = nullptr;      // état DSP, thread de rendu seul

    OBJExportTap() { clear(); }
    ~OBJExportTap() { if (loudState) objloud_destroy(loudState); }
    OBJExportTap(const OBJExportTap&) = delete;
    OBJExportTap& operator=(const OBJExportTap&) = delete;

    static void emitLoudBlock(void* context, int index, double energy, float truePeak) {
        auto* self = static_cast<OBJExportTap*>(context);
        LoudSeries* series = self->loudSeries.load(std::memory_order_relaxed);
        if (!series || index < 0 || index >= series->capacity) return;
        series->energy[(size_t) index].store(energy, std::memory_order_relaxed);
        series->truePeak[(size_t) index].store(truePeak, std::memory_order_relaxed);
        self->loudBlocks.store(index + 1, std::memory_order_release);
    }

    void clear() {
        for (int i = 0; i < kBuckets; ++i) {
            lo[i].store(0.0f, std::memory_order_relaxed);
            hi[i].store(0.0f, std::memory_order_relaxed);
        }
        filled.store(0, std::memory_order_relaxed);
    }

    // Ce que lit la fenêtre d'export (@see OBJEngineCore.h, exportPeaks et exportLoudnessBlocksFrom:).
    NSData* peaks() const {
        const int n = juce::jlimit(0, kBuckets, filled.load(std::memory_order_relaxed));
        if (n <= 0) return [NSData data];
        std::vector<float> out((size_t) n * 2);
        for (int i = 0; i < n; ++i) {
            out[(size_t) i * 2]     = lo[i].load(std::memory_order_relaxed);
            out[(size_t) i * 2 + 1] = hi[i].load(std::memory_order_relaxed);
        }
        return [NSData dataWithBytes:out.data() length:out.size() * sizeof(float)];
    }
    NSData* loudnessFrom(NSInteger from) const {
        LoudSeries* series = loudSeries.load(std::memory_order_acquire);
        if (!series) return [NSData data];
        const int n = juce::jlimit(0, series->capacity, loudBlocks.load(std::memory_order_acquire));
        const int start = (int) juce::jlimit<NSInteger>(0, (NSInteger) n, from);
        if (start >= n) return [NSData data];
        std::vector<double> out((size_t) (n - start) * 2);
        for (int i = start; i < n; ++i) {
            out[(size_t) (i - start) * 2]     = series->energy[(size_t) i].load(std::memory_order_relaxed);
            out[(size_t) (i - start) * 2 + 1] = (double) series->truePeak[(size_t) i].load(std::memory_order_relaxed);
        }
        return [NSData dataWithBytes:out.data() length:out.size() * sizeof(double)];
    }

    void reset(int numChannels, double sampleRate, juce::int64 totalSamplesInSource) override {
        totalSamples.store((long long) juce::jmax((juce::int64) 1, totalSamplesInSource),
                           std::memory_order_relaxed);
        clear();

        // La mesure de sonie : SEULE allocation, faite ici (thread principal, avant que le rendu
        // ne démarre — NodeRenderContext appelle reset dans son constructeur).
        loudBlocks.store(0, std::memory_order_release);
        if (loudState) { objloud_destroy(loudState); loudState = nullptr; }
        loudState = objloud_create(sampleRate, numChannels);
        if (loudState) {
            const long long capacity = totalSamplesInSource / loudState->subblockLength + 2;
            loudOwned.push_back(std::make_unique<LoudSeries>(
                (int) juce::jlimit<long long>(1, 100000000LL, capacity)));   // 100 M sous-blocs = 115 jours
            loudSeries.store(loudOwned.back().get(), std::memory_order_release);
        } else {
            loudSeries.store(nullptr, std::memory_order_release);
        }
    }

    void addBlock(juce::int64 startSample, const juce::AudioBuffer<float>& buffer,
                  int startOffsetInBuffer, int numSamples) override {
        const long long total = totalSamples.load(std::memory_order_relaxed);
        if (numSamples <= 0 || total <= 0 || buffer.getNumChannels() <= 0) return;

        if (loudState) {
            const float* channels[OBJLOUD_MAX_CHANNELS];
            const int last = buffer.getNumChannels() - 1;
            for (int c = 0; c < loudState->channels; ++c)
                channels[c] = buffer.getReadPointer(juce::jmin(c, last), startOffsetInBuffer);
            objloud_process(loudState, channels, numSamples, &OBJExportTap::emitLoudBlock, this);
        }

        // Un bloc peut chevaucher deux seaux (il tombe presque toujours dans un seul) : on le
        // découpe sur les frontières plutôt que de l'attribuer en bloc au seau de son début.
        int pos = 0;
        while (pos < numSamples) {
            const long long sample = (long long) startSample + pos;
            if (sample < 0) break;
            int bucket = (int) ((sample * (long long) kBuckets) / total);
            if (bucket < 0) break;
            if (bucket >= kBuckets) bucket = kBuckets - 1;

            // Premier échantillon du seau suivant — d'où la fin de celui-ci, bornée par le bloc.
            const long long bucketEnd = ((long long) (bucket + 1) * total + kBuckets - 1) / kBuckets;
            int n = (int) juce::jmin((long long) (numSamples - pos), bucketEnd - sample);
            if (n <= 0) n = numSamples - pos;

            float mn = 0.0f, mx = 0.0f;
            for (int ch = buffer.getNumChannels(); --ch >= 0;) {
                const auto r = juce::FloatVectorOperations::findMinAndMax(
                                   buffer.getReadPointer(ch, startOffsetInBuffer + pos), n);
                mn = juce::jmin(mn, r.getStart());
                mx = juce::jmax(mx, r.getEnd());
            }
            if (mn < lo[bucket].load(std::memory_order_relaxed))
                lo[bucket].store(mn, std::memory_order_relaxed);
            if (mx > hi[bucket].load(std::memory_order_relaxed))
                hi[bucket].store(mx, std::memory_order_relaxed);
            if (bucket + 1 > filled.load(std::memory_order_relaxed))
                filled.store(bucket + 1, std::memory_order_relaxed);

            pos += n;
        }
    }
};

// Sonde de crête d'un rendu de bake : la valeur absolue maximale du signal tel qu'il est remis à
// l'écrivain, AVANT quantification. Elle existe pour le FLAC : un fichier FLAC est entier (16 ou
// 24 bits), alors que les bakes étaient des WAV 32 bits flottants qui conservaient tout dépassement
// de 0 dBFS ; l'écrivain JUCE écrête en silence tout échantillon |x| ≥ 1,0. Cette crête permet à
// l'appelant de DIRE qu'un wave baké a été écrêté, au lieu de le laisser passer sous silence.
// Pas de patch moteur : EditRenderer::render accepte un IncomingDataReceiver (comme OBJExportTap),
// et NodeRenderContext l'appelle avec le tampon final juste avant l'écriture. Un seul écrivain
// (le thread de rendu), un seul lecteur (le message thread, une fois le rendu fini).
struct OBJRenderPeakProbe : public juce::AudioFormatWriter::ThreadedWriter::IncomingDataReceiver {
    std::atomic<float> peak { 0.0f };

    void reset(int, double, juce::int64) override { peak.store(0.0f, std::memory_order_relaxed); }

    void addBlock(juce::int64, const juce::AudioBuffer<float>& buffer,
                  int startOffsetInBuffer, int numSamples) override {
        if (numSamples <= 0) return;
        float m = peak.load(std::memory_order_relaxed);
        for (int ch = buffer.getNumChannels(); --ch >= 0;)
            m = juce::jmax(m, buffer.getMagnitude(ch, startOffsetInBuffer, numSamples));
        peak.store(m, std::memory_order_relaxed);
    }
};

// Choix du format d'écriture d'un rendu d'après l'EXTENSION de la destination : `.flac` → FLAC,
// tout le reste → WAV (comportement historique, bext « created by objekat »). C'est l'extension, et
// non un paramètre de plus, qui décide : le nom de fichier est déjà ce que l'appelant maîtrise, et
// ce que le moteur relira (Tracktion choisit lui aussi son lecteur par l'extension).
inline bool objIsFlacDestination(const juce::File& f) {
    return f.hasFileExtension("flac");
}

// La destination d'un rendu doit être VIDÉE avant : l'écrivain de Tracktion ouvre son flux par
// `File::createOutputStream()`, qui se place à la FIN d'un fichier existant — un rendu par-dessus un
// fichier ajoutait donc un second RIFF derrière l'ancien, et tout lecteur s'arrêtait au premier,
// c'est-à-dire à l'ANCIEN rendu. Tracktion attend que l'appelant efface (@see
// EditRenderer::checkFileForOverwrite) ; ce pont ne passait pas par là.
inline bool objClearRenderDestination(const juce::File& f) {
    if (!f.existsAsFile()) return true;
    if (f.deleteFile()) return true;
    const juce::String path = f.getFullPathName();   // toRawUTF8() jamais sur un temporaire
    NSLog(@"[OBJ] rendu : impossible d'effacer la destination existante %s", path.toRawUTF8());
    return false;
}

// FLAC est ENTIER, 16 ou 24 bits seulement (FlacAudioFormat::getPossibleBitDepths ; un autre
// nombre fait échouer la création de l'écrivain, donc le rendu entier). 16 si on le demande
// explicitement, 24 sinon — y compris pour un défaut « 32 bits flottant » d'avant, dont le FLAC
// ne peut pas conserver le dépassement de 0 dBFS.
inline int objFlacBitDepth(int requested) {
    return requested == 16 ? 16 : 24;
}
