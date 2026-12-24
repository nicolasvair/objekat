//
//  OBJEngineCore.mm
//  objekat
//

#import "OBJEngineCore.h"
#include "OBJEngineShared.h"
#import <AppKit/AppKit.h>   // notifications d'activation de l'app (éditeurs suivant le focus)
#import <AudioUnit/AudioUnit.h>
#include <chrono>
#include <mutex>
#include <thread>
#include <sys/mount.h>   // statfs : which volume holds a source file (engine patch 0054)
#include <mach/mach.h>   // task_info : le RSS journalisé autour d'une source ARA
#include <tracktion_engine/tracktion_engine.h>
#include <tracktion_graph/tracktion_graph.h>   // PlayHead complet : la boucle donnée à la tête (setLoopRangeRollingIn)
#include "OBJGainPlugin.h"
#include "OBJControlMidiFilter.h"   // which incoming MIDI a mapping owns (engine patch 0052) — pure C++, shared with its test
#include "OBJGainStagePlugin.h"
#include "OBJWindowFadePlugin.h"
#include "OBJChannelModePlugin.h"
#include "OBJMonoFoldPlugin.h"
#include "OBJParallelBlockPlugin.h"
#include "OBJBridgeTapPlugin.h"
#include "OBJBridgeSendPlugin.h"
#include "OBJKeyProbePlugin.h"
#include "OBJGainTesterPlugin.h"
#include "OBJAudioProbe.h"
#include "OBJPluginProbe.h"     // trims + gain match around a plugin (engine patch 0045)
#include "Shared/OBJDiagLog.h"      // le journal de diagnostic (C pur) : le logger JUCE y verse tout, catégorie TE

// Journal de diagnostic (catégorie PLUG) : ce que le pont fait des plugins, la ligne qui précède un
// chargement qui plante. Jamais sur un thread temps réel ; éteint, ne coûte que la lecture d'un entier.
#define OBJ_DIAG_PLUG(...) \
    do { if (objdiag_enabled() && !objdiag_is_realtime_thread()) \
             objdiag_log("PLUG", [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); } while (0)
#include "Shared/OBJLoudness.h"   // la mesure de sonie de l'export (OBJExportTap) — C pur, partagé avec le test
#include "Shared/OBJSampleRatePolicy.h"   // adopter ou non la fréquence de la carte — C++ pur, partagé avec le test
#include "Shared/OBJInputLayout.h"        // which input channels are described as mono / stereo devices — pure C++, shared with its test
#include "OBJVirtualAudioDevice.h"        // --virtual-audio: a paced test card with synthetic inputs
#include "Shared/OBJCoreAudioProbe.h"     // does the output device own its inputs? (AirPods = no)
#include "Shared/OBJAggregateDevice.h"     // a private aggregate for an input card other than the output card
#include "Shared/OBJInputCardPolicy.h"     // the input's frequency rule, the Bluetooth state machine, the absence judge
#include <unordered_map>
#include <unordered_set>
#include <set>
#include <string>
#include <vector>
#include <array>
#include <functional>
#include <map>
#include <optional>
#include <cmath>
#include <limits>
#include <dlfcn.h>
#include <sys/sysctl.h>

namespace te = tracktion;

// Filtre de chargement des plugins pendant la construction d'un CLONE DE RENDU.
//
// `Edit::EditRole::forRendering` ne vaut que `playDisabled` — il n'implique PAS `pluginsDisabled`
// (c'est `forExporting` qui le porte). Un clone charge donc tous les plugins de l'Edit, alors
// qu'un bake ne rend qu'une piste, détachée à la racine, avec `useMasterPlugins` à faux : tout AU
// hors de la chaîne rendue s'instancie pour rien, sur le thread principal. Mesuré sur une session
// à 6 AU dont un seul servait : 5,9 s des 6,9 s de blocage.
//
// L'état est GLOBAL, et c'est le point d'entrée qui l'impose — `shouldLoadPlugin` ne transporte
// que le plugin. Sa portée reste sûre parce que la construction du clone est synchrone et se fait
// sur le thread principal : tout plugin construit pendant la fenêtre appartient au clone.
struct OBJRenderPluginFilter {
    static inline bool                    active = false;
    static inline std::set<te::EditItemID> allowedClips;
    static inline te::EditItemID           targetTrack;
    // Régime EXPORT du mix (@see ExportScope) : toute piste (stems, pool) et tout plugin sans clip
    // propriétaire (chaîne Main) sont TOUJOURS chargés ; seuls les plugins de CLIPS sont filtrés.
    static inline bool                    exportMode = false;
    // Décompte de l'export (journal [PERF]) : plugins externes qui ont demandé à se charger pendant
    // la fenêtre du filtre, et parmi eux ceux qu'on a refusés.
    static inline int                     consulted = 0;
    static inline int                     refused   = 0;

    // Vrai si ce plugin appartient à la chaîne rendue. On REMONTE jusqu'au premier CLIP ou
    // TRACK — c'est lui le propriétaire. Remonter, et pas se contenter du parent direct, parce
    // qu'un plugin de bloc parallèle vit sous le PLUGIN qui l'héberge et non sous son clip.
    static bool wants(const juce::ValueTree& pluginState) {
        for (auto v = pluginState.getParent(); v.isValid(); v = v.getParent()) {
            if (te::Clip::isClipState(v))
                return allowedClips.count(te::EditItemID::fromID(v)) > 0;
            if (te::TrackList::isTrack(v))
                return exportMode || te::EditItemID::fromID(v) == targetTrack;
        }
        // Ni clip ni piste au-dessus : hors de ce qu'on rend pour un bake ; pour un export c'est
        // la chaîne Main (ou un hôte inconnu), qu'on charge toujours — le doute autorise.
        return exportMode;
    }

    struct Scope {
        Scope(const std::vector<te::EditItemID>& clips, te::EditItemID track) {
            allowedClips.clear();
            allowedClips.insert(clips.begin(), clips.end());
            targetTrack = track;
            exportMode = false;
            // Chaîne VIDE = objet inconnu, et le rendu prend alors toute la piste : on ne filtre
            // pas, faute de savoir ce qui doit sonner. @see renderChainForKey:.
            active = !allowedClips.empty();
        }
        ~Scope() { active = false; allowedClips.clear(); }
    };

    // Export du mix sur copie : l'ensemble de clips vient de la plage IN-OUT (@see
    // exportLoadScopeFrom:to:), tout le reste (pistes, Main) reste chargé.
    struct ExportScope {
        explicit ExportScope(const std::set<te::EditItemID>& clips) {
            allowedClips = clips;
            targetTrack  = {};
            exportMode   = true;
            consulted = refused = 0;
            active       = true;
        }
        ~ExportScope() { active = false; exportMode = false; allowedClips.clear(); }
    };
};

// The private AGGREGATE the engine holds while the inputs are taken from a card other than the output
// card (@see Shared/OBJAggregateDevice.h). From JUCE's side it is ONE CoreAudio device with both sides,
// named `objaggregate::makeName`; from everyone else's it does not exist: its name never reaches a
// list, an answer, the window or Settings.xml, and what is shown and kept is the REAL output card.
// A function-local static behind a mutex: the property storage reads it from whatever thread saves.
struct OBJAggState {
    std::mutex  mutex;
    bool        live = false;      // an aggregate is the open device
    std::string name;              // the aggregate's own name (kept after it is gone: a late save may still carry it)
    std::string outputName;        // the REAL output card's name: what the user chose, what Settings.xml keeps
    std::string outputUID, inputUID;
    int         inputCount = 0;    // the input window's width (N): the engine sees the card's inputs and no others
};
static OBJAggState& objAgg() { static OBJAggState s; return s; }

static bool objIsAggregateName(const juce::String& n) { return objaggregate::isOurs(n.toStdString()); }

/// The output card's name as the USER knows it: the setup's own, unless the setup names our aggregate.
static juce::String objRealOutputName(const juce::AudioDeviceManager::AudioDeviceSetup& setup) {
    if (!objIsAggregateName(setup.outputDeviceName)) return setup.outputDeviceName;
    std::lock_guard<std::mutex> lock(objAgg().mutex);
    return juce::String(objAgg().outputName);
}

/// How many input channels the engine sees on a device: all of them, except on the aggregate, where
/// the input card's own window (the output card's inputs sit after it and are never addressed).
static int objInputWindowCount(juce::AudioIODevice& d) {
    const int n = d.getInputChannelNames().size();
    if (!objIsAggregateName(d.getName())) return n;
    std::lock_guard<std::mutex> lock(objAgg().mutex);
    return std::min(n, objAgg().inputCount);
}

/// The name of the card a device stands for: its own, unless it is our aggregate (then the real output card).
static juce::String objRealDeviceName(juce::AudioIODevice& d) {
    juce::String n = d.getName();
    if (!objIsAggregateName(n)) return n;
    std::lock_guard<std::mutex> lock(objAgg().mutex);
    return juce::String(objAgg().outputName);
}

// Stockage des réglages moteur (Settings.xml) : celui de Tracktion, à UNE différence près — il ne
// RELIT jamais la fréquence d'échantillonnage mémorisée de la carte son.
//
// Pourquoi : DeviceManager::loadSettings() passe `audioDeviceRate` à JUCE à l'ouverture, et JUCE
// ouvre alors la carte À CETTE fréquence (chooseBestSampleRate → CoreAudio setNominalSampleRate).
// Or la fréquence nominale d'une carte CoreAudio n'est pas locale à l'application : la changer la
// change pour tout le système. OBJEKAT imposait donc à chaque lancement la fréquence de la
// dernière session, même si la carte tournait entre-temps à une autre. Sans l'attribut, JUCE
// garde la fréquence COURANTE de la carte (setup.sampleRate = 0 → chooseBestSampleRate renvoie
// getCurrentSampleRate() si la carte la propose) — c'est l'adoption. Le fichier sur disque n'est
// PAS modifié : seule la lecture est filtrée (getXmlValue renvoie une copie), et la sauvegarde
// continue d'écrire la fréquence réellement ouverte.
// @see Shared/OBJSampleRatePolicy.h, -applySampleRatePolicy.
//
// Three more rules, all about what must NEVER reach Settings.xml (recording work, 2026-10):
//  - `--virtual-audio` (@see OBJVirtualAudioDevice.h): the virtual card exists in this process
//    only. Every device-related setting is neither read nor written while it is on, so the next
//    normal launch finds the real card's settings exactly as they were.
//  - The card's INPUTS are opened on demand (-openAudioInputs) and stay open until the device
//    changes: the saved setup never carries an input device or input channels, neither written
//    nor read back (an old file may hold some). Otherwise a launch would reopen the microphone —
//    and with AirPods, switch them to the call profile — before anybody asked for an input.
//  - The `wavein` items (a wave input's gain, monitor mode, record adjustment...) are never
//    persisted nor read: an input's settings belong to the PROJECT, not to a per-machine file, and
//    Tracktion would otherwise write one at every device destruction.
// The internal name of the computer keyboard's virtual MIDI input: a CONSTANT, never shown as it is (the
// interface localises it from `computerKeyboard` in -midiInputDevices). Tracktion derives the device id from it
// (`vmidiin_<hash>`), so it is also stable from one launch, and one machine, to the next.
static const juce::String kOBJComputerKeyboardMidiName ("Computer Keyboard");

struct OBJPropertyStorage : public te::PropertyStorage {
    using te::PropertyStorage::PropertyStorage;

    /// Settings that describe the sound card. Off-limits while the virtual card is on.
    static bool isDeviceSetting(te::SettingID s) {
        return s == te::SettingID::audio_device_setup || s == te::SettingID::audiosettings
            || s == te::SettingID::defaultWaveOutDevice || s == te::SettingID::defaultWaveInDevice
            || s == te::SettingID::waveout || s == te::SettingID::wavein
            || s == te::SettingID::audioDeviceLayoutPresets;
    }
    static bool blocked(te::SettingID s) {
        return s == te::SettingID::wavein || isMidiDeviceItemSetting(s)
            || (objvirtual::state().active && isDeviceSetting(s));
    }

    /// MIDI inputs, like the wave ones, are a matter of the moment and not of the machine: whether a device
    /// is enabled, its monitor mode, its manual adjustment are decided by the app every time (rec3-midi), so
    /// Tracktion neither reads nor writes them. The scan interval is blocked for the same reason: a recording
    /// suspends the rescan (@see -startRecordingInputs:) and must not leave a 0 behind in the file.
    static bool isMidiDeviceItemSetting(te::SettingID s) {
        return s == te::SettingID::midiin || s == te::SettingID::virtualmidiin;
    }
    static bool isMidiScanSetting(te::SettingID s) { return s == te::SettingID::midiScanIntervalSeconds; }

    /// `--virtual-midi` (the harness's "OBJ Virtual MIDI" input) is a flag of its own...
    static std::atomic<bool>& virtualMidiOn() { static std::atomic<bool> on { false }; return on; }
    /// ...but the LIST of Tracktion's virtual MIDI devices lives in memory only, always: the app creates its
    /// own virtual input ("Computer Keyboard", @see kOBJComputerKeyboardMidiName) at every launch, and
    /// that must not leave anything in Settings.xml. It is rebuilt from scratch at each start.
    juce::String virtualMidiList;

    juce::var getProperty(te::SettingID setting, const juce::var& defaultValue = {}) override {
        if (isMidiScanSetting(setting)) return defaultValue;
        if (setting == te::SettingID::virtualmididevices) return virtualMidiList;
        return te::PropertyStorage::getProperty(setting, defaultValue);
    }

    void setProperty(te::SettingID setting, const juce::var& value) override {
        if (isMidiScanSetting(setting)) return;
        if (setting == te::SettingID::virtualmididevices) { virtualMidiList = value.toString(); return; }
        te::PropertyStorage::setProperty(setting, value);
    }

    /// The setup without its INPUT side (@see the rules above).
    static void stripInputs(juce::XmlElement& xml) {
        // An old-style single `audioDeviceName` names output AND input: keep it as the output.
        const auto both = xml.getStringAttribute("audioDeviceName");
        if (both.isNotEmpty()) {
            xml.removeAttribute("audioDeviceName");
            if (xml.getStringAttribute("audioOutputDeviceName").isEmpty())
                xml.setAttribute("audioOutputDeviceName", both);
        }
        xml.removeAttribute("audioInputDeviceName");
        xml.removeAttribute("audioDeviceInChans");
    }

    std::unique_ptr<juce::XmlElement> getXmlProperty(te::SettingID setting) override {
        if (blocked(setting)) return nullptr;
        auto xml = te::PropertyStorage::getXmlProperty(setting);
        if (xml != nullptr && setting == te::SettingID::audio_device_setup) {
            xml->removeAttribute("audioDeviceRate");
            stripInputs(*xml);
        }
        return xml;
    }

    void setXmlProperty(te::SettingID setting, const juce::XmlElement& xml) override {
        if (blocked(setting)) return;
        if (setting == te::SettingID::audio_device_setup) {
            juce::XmlElement copy(xml);
            stripInputs(copy);
            // Our private aggregate is the open device while the inputs come from another card: it must
            // never reach the file (the next launch would look for a device that is gone). The file keeps
            // the REAL output card, and the channel mask of the aggregate's window (which is not the real
            // card's) goes with it: the next launch takes that card's default channels.
            if (objIsAggregateName(copy.getStringAttribute("audioOutputDeviceName"))) {
                std::string real;
                { std::lock_guard<std::mutex> lock(objAgg().mutex); real = objAgg().outputName; }
                if (real.empty()) copy.removeAttribute("audioOutputDeviceName");
                else copy.setAttribute("audioOutputDeviceName", juce::String(real));
                copy.removeAttribute("audioDeviceOutChans");
            }
            te::PropertyStorage::setXmlProperty(setting, copy);
            return;
        }
        te::PropertyStorage::setXmlProperty(setting, xml);
    }

    void removeProperty(te::SettingID setting) override {
        if (blocked(setting)) return;
        te::PropertyStorage::removeProperty(setting);
    }

    void removePropertyItem(te::SettingID setting, juce::StringRef item) override {
        if (blocked(setting)) return;
        te::PropertyStorage::removePropertyItem(setting, item);
    }

    juce::var getPropertyItem(te::SettingID setting, juce::StringRef item, const juce::var& defaultValue) override {
        if (blocked(setting)) return defaultValue;
        return te::PropertyStorage::getPropertyItem(setting, item, defaultValue);
    }

    void setPropertyItem(te::SettingID setting, juce::StringRef item, const juce::var& value) override {
        if (blocked(setting)) return;
        te::PropertyStorage::setPropertyItem(setting, item, value);
    }

    std::unique_ptr<juce::XmlElement> getXmlPropertyItem(te::SettingID setting, juce::StringRef item) override {
        if (blocked(setting)) return nullptr;
        return te::PropertyStorage::getXmlPropertyItem(setting, item);
    }

    void setXmlPropertyItem(te::SettingID setting, juce::StringRef item, const juce::XmlElement& xml) override {
        if (blocked(setting)) return;
        te::PropertyStorage::setXmlPropertyItem(setting, item, xml);
    }
};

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

// Qualité de rééchantillonnage des clips audio.
//
// Le défaut de Tracktion est `lagrange`, dont le lecteur recale la source sur une position
// ARRONDIE à chaque bloc : un saut d'un échantillon de temps en temps, donc un grésillement dès
// que fichier et sortie n'ont pas le même taux (44,1 ↔ 48, 96 → 44,1). On n'utilise donc plus
// Lagrange : sinc (libsamplerate), `sincMedium` à l'écoute — SNR ~121 dB, bande passante 90 % de
// Nyquist — et `sincBest` pour tout ce qui s'écrit dans un fichier (export, bake), où le coût CPU
// ne se paie qu'une fois. Ce lecteur suit sa position à la vitesse du clip depuis le patch
// moteur 0034 : sans lui, le varispeed (vitesse ≠ 1) cliquait à chaque bloc.
static te::ResamplingQuality objDefaultResamplingQuality() {
    return te::ResamplingQuality::sincMedium;
}

// Passe tous les clips audio d'un CLONE DE RENDU en `sincBest`, groupes compris. Ne jamais
// l'appeler sur l'Edit vivant : le graphe d'écoute s'en trouverait reconstruit et plus lourd.
static void objUpgradeResamplingForRender(te::ClipOwner& owner) {
    for (auto* c : owner.getClips()) {
        if (!c) continue;
        if (auto* wc = dynamic_cast<te::WaveAudioClip*>(c))
            wc->setResamplingQuality(te::ResamplingQuality::sincBest);
        if (auto* sub = dynamic_cast<te::ClipOwner*>(c))
            objUpgradeResamplingForRender(*sub);
    }
}

static void objUpgradeResamplingForRender(te::Edit& clone) {
    for (auto* t : te::getAllTracks(clone))
        if (auto* owner = dynamic_cast<te::ClipOwner*>(t))
            objUpgradeResamplingForRender(*owner);
}

// ─────────────────────────────────────────────────────────────────────────────
// RÉGLAGES MULTI-CŒUR (plan multi-cœur, étape 1). Tous commutables PAR VARIABLE D'ENVIRONNEMENT
// pour comparer A/B dans le même build ; sans variable, le comportement est celui décrit ici.
//
//   OBJ_AUDIO_WORKGROUP=0     désactive le workgroup audio Apple (défaut : ACTIVÉ). Les threads de
//                             travail du moteur rejoignent alors le workgroup du device : le
//                             planificateur les place ensemble sur les cœurs performance, avec la
//                             même échéance temps réel que le thread audio.
//   OBJ_AUDIO_THREADS=N       nombre de threads de calcul audio, thread audio compris (le moteur
//                             lance N-1 workers). Défaut : cœurs PERFORMANCE
//                             (`hw.perflevel0.physicalcpu`), repli `SystemStats::getNumCpus()`.
//                             Le défaut du moteur (tous les cœurs logiques) fait déborder du travail
//                             temps réel sur les cœurs efficacité, deux fois plus lents.
//   OBJ_THREAD_POOL_STRATEGY  stratégie d'attente du pool (conditionVariable | realTime | hybrid |
//                             semaphore | lightweightSemaphore | lightweightSemHybrid, ou 0…5).
//                             Défaut : celle du moteur (lightweightSemHybrid).
//
// Lus UNE fois (premier appel), jamais pendant que l'audio tourne.
// ─────────────────────────────────────────────────────────────────────────────

/// Cœurs PERFORMANCE physiques (Apple silicon), 0 si la machine n'en déclare pas (Intel).
static int objPerformanceCoreCount() {
    int n = 0;
    size_t size = sizeof(n);
    if (sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nullptr, 0) != 0 || n < 1) return 0;
    return n;
}

/// `OBJ_AUDIO_WORKGROUP=0` éteint le workgroup ; toute autre valeur, ou rien, l'allume.
static bool objWorkgroupWanted() {
    static const bool wanted = [] {
        const char* v = getenv("OBJ_AUDIO_WORKGROUP");
        return !(v != nullptr && (std::string(v) == "0" || std::string(v) == "off" || std::string(v) == "false"));
    }();
    return wanted;
}

/// OBJ_AUDIO_THREADS a-t-elle réellement fixé le nombre de threads (valeur valide) ?
static bool gOBJAudioThreadsFromEnv = false;

/// Nombre de threads de calcul audio demandé au moteur (thread audio compris).
static int objAudioThreadCount() {
    static const int count = [] {
        if (const char* v = getenv("OBJ_AUDIO_THREADS")) {
            const int n = atoi(v);
            if (n >= 1) { gOBJAudioThreadsFromEnv = true; return n; }
            if (v[0] != '\0') NSLog(@"[OBJ] OBJ_AUDIO_THREADS=%s ignoré (entier >= 1 attendu)", v);
        }
        const int perf = objPerformanceCoreCount();
        return juce::jmax(1, perf > 0 ? perf : juce::SystemStats::getNumCpus());
    }();
    return count;
}

/// Stratégie de pool demandée par l'environnement, -1 = ne rien changer.
static int objThreadPoolStrategyFromEnv() {
    const char* v = getenv("OBJ_THREAD_POOL_STRATEGY");
    if (v == nullptr || v[0] == '\0') return -1;
    static const char* const names[] = { "conditionVariable", "realTime", "hybrid",
                                         "semaphore", "lightweightSemaphore", "lightweightSemHybrid" };
    for (int i = 0; i < 6; ++i)
        if (strcasecmp(v, names[i]) == 0) return i;
    char* end = nullptr;
    const long n = strtol(v, &end, 10);
    if (end != v && *end == '\0' && n >= 0 && n <= 5) return (int) n;
    NSLog(@"[OBJ] OBJ_THREAD_POOL_STRATEGY=%s ignoré (nom ou 0…5 attendu)", v);
    return -1;
}

/// Ce qui, dans le device ouvert, change le workgroup que les workers doivent rejoindre : la carte,
/// sa fréquence, son buffer. Vide = rien d'ouvert.
static juce::String objAudioBindingSignature(juce::AudioDeviceManager& jdm) {
    auto* dev = jdm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return {};
    // The aggregate is named by the process and a serial: a signature carrying that name would change at
    // every rebuild, and stop a recording for nothing. It carries what the aggregate is MADE of instead.
    juce::String name = dev->getName();
    if (objIsAggregateName(name)) {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        name = juce::String("aggregate[in=") + objAgg().inputUID + ",out=" + objAgg().outputUID + "]";
    }
    return dev->getTypeName() + "|" + name + "|" + juce::String(dev->getCurrentSampleRate())
         + "|" + juce::String(dev->getCurrentBufferSizeSamples());
}

/// What a recording depends on in the open card: the binding signature (type, name, rate, buffer) AND the
/// active input / output channels. Empty = nothing open. @see -stopRecordingIfCardChanged.
static juce::String objRecordCardSignature(juce::AudioDeviceManager& jdm) {
    auto* dev = jdm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return {};
    return objAudioBindingSignature(jdm)
         + "|in=" + dev->getActiveInputChannels().toString(16)
         + "|out=" + dev->getActiveOutputChannels().toString(16);
}

static const char* objThreadPoolStrategyName(int s) {
    static const char* const names[] = { "conditionVariable", "realTime", "hybrid",
                                         "semaphore", "lightweightSemaphore", "lightweightSemHybrid" };
    return (s >= 0 && s < 6) ? names[s] : "?";
}

// Comportement moteur custom : relève les limites par défaut de Tracktion.
// La valeur par défaut maxPluginsOnClip vaut 5 ; comme chaque clip embarque déjà
// un ObjGainPlugin post-FX, l'utilisateur ne pouvait ajouter que 4 plugins avant
// de heurter le jassertfalse dans PluginList::insertPlugin.
// Engine patch 0054 — which files the engine may MEMORY-MAP. A file mapped from a volume that is then force-unmounted
// (a pulled drive, `hdiutil detach -force`) raises SIGBUS on the next touch of any of its pages, and the cache's
// refresher thread touches them every 250 ms even with the transport stopped. Only the files of the BOOT disk may be
// mapped (the volume holding `/` and the APFS data volume beside it, which are one disk that cannot be ejected);
// everything else — an external SSD, a disk image, a network volume, a second internal disk — is read through the
// buffered reader (an ordinary descriptor: a read on a vanished volume fails, it does not kill the process).
// The two reference fsids are read ONCE (thread-safe local static). Called under the cache's file-list lock from
// engine threads: statfs only, no NSWorkspace / NSURL, no allocation beyond the path's C string.
static bool objFileMayBeMemoryMapped(const juce::File& file) {
    struct BootFsids { fsid_t root {}; fsid_t data {}; bool hasRoot = false, hasData = false; };
    static const BootFsids boot = [] {
        BootFsids b;
        struct statfs sf {};
        if (statfs("/", &sf) == 0)                        { b.root = sf.f_fsid; b.hasRoot = true; }
        if (statfs("/System/Volumes/Data", &sf) == 0)     { b.data = sf.f_fsid; b.hasData = true; }
        return b;
    }();
    struct statfs sf {};
    const juce::String path = file.getFullPathName();   // a named String: toRawUTF8() on a temporary is the classic trap
    if (statfs(path.toRawUTF8(), &sf) != 0) return false;
    auto same = [&](const fsid_t& a) { return a.val[0] == sf.f_fsid.val[0] && a.val[1] == sf.f_fsid.val[1]; };
    return (boot.hasRoot && same(boot.root)) || (boot.hasData && same(boot.data));
}

struct OBJEngineBehaviour : public te::EngineBehaviour {
    // Engine patch 0054: see objFileMayBeMemoryMapped.
    bool canMemoryMapAudioFile(const juce::File& f) override { return objFileMayBeMemoryMapped(f); }

    // Engine patch 0050 (docs/plan_enregistrement_audio.md, "rec en boucle"): a recording goes THROUGH the loop.
    // ON for every recording (the loop may be switched on after the press); the environment variable
    // OBJ_REC_STOCK=1 puts the stock behaviour back (test A/B only: tools/scenario_record_loop_proof.py).
    // The same switch cuts the MIDI live play-over of Tracktion (patch 0051: the earlier passes are never replayed under a new one).
    std::atomic<bool> recordThroughLoop { getenv("OBJ_REC_STOCK") == nullptr };
    bool recordsThroughLoop() override { return recordThroughLoop.load(); }

    // @see OBJRenderPluginFilter. Hors clonage de rendu, le comportement natif s'applique
    // (`p.edit.shouldLoadPlugins()`), donc le graphe live n'est jamais amputé.
    bool shouldLoadPlugin(te::ExternalPlugin& p) override {
        if (!OBJRenderPluginFilter::active) return te::EngineBehaviour::shouldLoadPlugin(p);
        // L'instance d'une source ARA est un ExternalPlugin SANS parent dans l'arbre (il appartient au
        // proxy du clip, pas à une plugin-list) : `wants` le refuserait. Les clips ARA hors de la chaîne
        // rendue ont été repassés en lecture fichier dans la copie (@see objStampARAArchives), donc
        // tout ARA parentless qui se construit ici sert la chaîne rendue.
        if (!p.state.getParent().isValid() && p.desc.hasARAExtension) return true;
        const bool wanted = OBJRenderPluginFilter::wants(p.state);
        ++OBJRenderPluginFilter::consulted;
        if (!wanted) ++OBJRenderPluginFilter::refused;
        return wanted;
    }

    te::EditLimits getEditLimits() override {
        auto limits = te::EngineBehaviour::getEditLimits();
        // Branche containerclip : TOUTE la chaîne d'un objet (FX user, fader, fenêtre)
        // vit désormais sur sa CLIP plugin-list — c'est cette limite-là qui borne le nombre de
        // FX par objet, et non plus celle de la piste. 5 slots système (dont l'instrument d'un
        // objet MIDI, en tête de SA chaîne de clip) + 40 FX utilisateur.
        limits.maxPluginsOnClip    = 45;
        limits.maxPluginsOnTrack   = 20;
        limits.maxNumMasterPlugins = 20;
        return limits;
    }

    // OBJEKAT n'a pas de « clip launcher » (grille de slots à la Ableton) : tout se
    // joue sur la timeline. Or Tracktion emballe CHAQUE piste dans un
    // ArrangerLauncherSwitchingNode chargé d'arbitrer entre les deux, plus un
    // écouteur de minuterie partagée par nœud. Mesuré : 348 nœuds sur 3765 (9 %)
    // pour un arbitrage qui n'a jamais rien à arbitrer. C'est aussi la source de
    // l'assertion « duplicate nodeID » qui pollue la console en Debug.
    bool areClipSlotsEnabled() override { return false; }

    // `--virtual-audio`: the virtual card is the ONLY device type (@see OBJVirtualAudioDevice.h).
    // JUCE would not create the system types anyway once one has been added, but a card that
    // appears in a test run is a test that depends on the machine.
    bool addSystemAudioIODeviceTypes() override { return !objvirtual::state().active; }

    // Threads de calcul audio : les cœurs PERFORMANCE, pas tous les cœurs logiques — le moteur
    // retire lui-même le thread audio (workers = n-1). @see objAudioThreadCount (OBJ_AUDIO_THREADS).
    int getNumberOfCPUsToUseForAudio() override { return objAudioThreadCount(); }

    // Défauts d'un clip neuf : le proxy reste celui du moteur (`useProxyFile = true`), seule la
    // qualité de rééchantillonnage change. @see objDefaultResamplingQuality. N'atteint que les
    // clips posés sur une AudioTrack (`ClipOwner::insertClip`) : les autres passent par
    // `configureFreshClip`, qui l'affirme explicitement.
    ClipDefaults getClipDefaults() override {
        ClipDefaults d;
        d.resamplingQuality = objDefaultResamplingQuality();
        return d;
    }

    // Appairage des canaux physiques : OBJEKAT est une application STÉRÉO — tout part au main,
    // il n'y a aucune UI de routage multicanal. On décrit donc nous-mêmes les devices wave :
    // des paires L/R consécutives, plus un mono résiduel si la carte a un nombre impair de
    // canaux. Les ENTRÉES (enregistrement) sont décrites plus bas, à la demande.
    //
    // Pourquoi c'est nécessaire, et pas seulement propre :
    // le socle moteur multicanal choisit l'appairage dans cet ordre — describeWaveDevices, puis
    // l'état stocké (AUDIODEVICE_LAYOUT), puis l'ancien format (monoChansOut), puis le défaut.
    // Sans cette surcharge, la migration depuis l'ancien format a converti une vieille
    // préférence « première paire en mono » en deux devices mono sur les canaux 0 et 1. Le
    // device par défaut mémorisé ne résolvant plus, checkDefaultDevicesAreValid retombe sur le
    // PREMIER device activé = le mono canal 0 : le master, pourtant stéréo, ne sortait plus que
    // par la gauche. Et comme le layout est stocké par TYPE de device (« CoreAudio ») et non par
    // carte, changer de carte son ne rebattait rien.
    //
    // En déclarant l'appairage ici, on devient la source autoritaire : l'état stocké n'est plus
    // ni lu ni réécrit (DeviceManager::saveSettings saute l'enregistrement du layout), donc
    // aucune préférence héritée ne peut plus désappairer la sortie.
    bool isDescriptionOfWaveDevicesSupported() override { return true; }

    // The INPUT side: every possible recording input is described up front — one mono per channel
    // plus one stereo per neighbouring pair, 2N - 1 — and only `enabled` moves with the user's
    // choices (which channels are open, which pairs are declared). The decision is the pure
    // `objinput::describe` (Shared/OBJInputLayout.h, tools/test_input_layout.cpp). "Open" is read
    // off the device itself: the channels its active input mask holds.
    std::vector<int> inputPairs;      // first channel of each declared stereo pair; main thread only

    // The file each hidden input track records into, by the track's raw item ID (@see -startRecordingInputs:).
    // Tracktion asks for it, on the main thread, when a recording is prepared; an empty File = its default.
    std::map<uint64_t, juce::File> recordFiles;

    juce::File getFileForNewAudioRecording (te::Track& track, const juce::String&) override
    {
        auto it = recordFiles.find (track.itemID.getRawID());
        return it != recordFiles.end() ? it->second : juce::File();
    }

    void describeWaveDevices (std::vector<te::WaveDeviceDescription>& descs,
                              juce::AudioIODevice& device, bool isInput) override
    {
        descs.clear();

        // The aggregate: the inputs are the input card's window (it starts at 0), the outputs are the
        // output card's, and JUCE hands the callback only the ACTIVE output channels, packed — so the
        // outputs are described over that packed range, from 0, whatever the window's offset.
        const bool aggregate = objIsAggregateName(device.getName());

        if (isInput)
        {
            const int numIn = objInputWindowCount(device);
            const auto active = device.getActiveInputChannels();
            std::vector<bool> open((size_t) std::max(0, numIn));
            for (int i = 0; i < numIn; ++i) open[(size_t) i] = active[i];

            for (const auto& d : objinput::describe(numIn, open, inputPairs))
                descs.push_back (te::WaveDeviceDescription::withNumChannels ({}, (uint32_t) d.first,
                                                                            (uint32_t) d.count, d.enabled));
            return;
        }

        const int numChannels = aggregate ? device.getActiveOutputChannels().countNumberOfSetBits()
                                          : device.getOutputChannelNames().size();

        for (int i = 0; i < numChannels; ++i) {
            const bool canBeStereo = i + 1 < numChannels;
            descs.push_back (te::WaveDeviceDescription::withNumChannels ({}, (uint32_t) i,
                                                                        canBeStereo ? 2 : 1, true));
            if (canBeStereo) ++i;
        }
    }
};

// Logger JUCE silencieux : capte tout juce::Logger::writeToLog (macro TRACKTION_LOG)
// — sinon Tracktion crache au démarrage la liste des devices MIDI/Wave sur la console.
// Nos propres diagnostics passent par NSLog et ne sont donc pas affectés.
// Alloué une fois et jamais libéré (leak volontaire) pour éviter l'assert
// ~Logger (jassert currentLogger != this) à la fin du process.
//
// Silencieux pour la console ; mais le journal de diagnostic (Shared/OBJDiagLog.h) reçoit TOUT ce que
// le moteur dit, catégorie TE — c'est souvent là que se trouve la dernière phrase avant un crash.
// Jamais depuis un thread audio temps réel (un write() sous verrou) : le message est alors perdu.
struct OBJSilentLogger : public juce::Logger {
    void logMessage(const juce::String& message) override {
        if (objdiag_enabled() && ! objdiag_is_realtime_thread())
            objdiag_log("TE", message.toRawUTF8());   // `message` est une référence : pas un temporaire
    }
};

// Purge des alias de « track input devices » accumulés dans Settings.xml.
//
// Le moteur tracktion v3.2.0 publié écrit, dans InputDevice::setAlias(), une entrée de réglages
// PERMANENTE par device d'entrée de piste — y compris pour les devices virtuels « Track Wave Input »
// / « Track MIDI Input » que le moteur crée pour CHAQUE piste. Comme OBJEKAT crée une piste par
// objet sonore / lane / stem et que la clé est indexée par un compteur monotone
// (« invalid_Track Wave Inputin_<N>_alias »), le fichier grossit à chaque session et n'est jamais
// purgé. Le garde `! isTrackDevice()` n'est arrivé en amont qu'avec le refactor multicanal
// (tracktion 1e1a7d2c097, 27/02/2026) : le sous-module de cette branche l'a, mais rien ne supprime
// les entrées déjà écrites par les versions précédentes.
//
// Or juce::PropertiesFile::loadAsXml() insère via StringPairArray::set(), qui fait un scan linéaire
// des clés déjà chargées : le chargement est O(n²). Mesuré sur une install réelle : 19 282 entrées
// dont 19 224 mortes → 50 s de démarrage (build Debug), tout entières dans le constructeur de
// te::Engine. Après purge : 1,3 s.
//
// On nettoie donc le fichier sur DISQUE, avant de construire le moteur — un nettoyage après coup
// n'accélérerait que le lancement suivant, puisque c'est la construction elle-même qui paie.
static void purgeStaleTrackDeviceAliases() {
    auto file = juce::File::getSpecialLocation(juce::File::userApplicationDataDirectory)
                    .getChildFile("objekat").getChildFile("Settings.xml");
    if (! file.existsAsFile()) return;

    // Pré-filtre texte : évite de parser le XML à chaque démarrage quand il n'y a rien à purger.
    auto text = file.loadFileAsString();
    if (! text.contains("Inputin_")) return;

    auto xml = juce::XmlDocument::parse(text);
    if (xml == nullptr) return;

    int removed = 0;
    for (auto* child = xml->getFirstChildElement(); child != nullptr;) {
        auto* next = child->getNextElement();
        auto name = child->getStringAttribute("name");
        if (name.endsWith("_alias")
            && (name.startsWith("invalid_Track Wave Inputin_")
                || name.startsWith("invalid_Track MIDI Inputin_"))) {
            xml->removeChildElement(child, true);
            ++removed;
        }
        child = next;
    }

    if (removed > 0 && file.replaceWithText(xml->toString()))
        NSLog(@"[OBJ] Settings.xml : %d alias de pistes obsolètes purgés", removed);
}

// Applique gain (dB) + pan sur un ObjGainPlugin déjà repéré (le fader de l'objet).
static void applyGainAndPan(te::Plugin::Ptr fader, float gainDb, float pan);

// Insère le plugin de gain de sortie en DERNIER (post-FX) dans la plugin list.
static te::Plugin::Ptr insertObjGain(te::PluginList& plugins) {
    return plugins.insertPlugin(te::ObjGainPlugin::create(), plugins.size());
}

// ─────────────────────────────────────────────────────────────────────────────
// MODÈLE MOTEUR « containerclip »
//
// Objectif : que le coût du graphe suive ce qui JOUE, pas ce qui EXISTE. Trois
// bascules par rapport au modèle de référence (« 1 objet = 1 AudioTrack, groupe =
// FolderTrack submix, FX dans un RackType ») :
//
//   1. UNE PISTE = UN COMPARTIMENT D'ORDONNANCEMENT, pas une ligne de l'interface.
//      Les objets top-level sont des CLIPS posés sur la piste que leur alloue la
//      politique du pool (`trackSlotForKey:lane:`, `_poolTracks`) ; la chaîne
//      propre à un objet (FX, fader, fenêtre/fades) vit sur sa CLIP
//      plugin-list. La lane, elle, ne dit rien au moteur — @see « Pool de pistes ».
//   2. UN GROUPE = UN ContainerClip posé sur la piste de son compartiment ; ses
//      enfants sont des clips DANS le container, à leur position absolue. La chaîne
//      de bus du groupe vit sur la plugin-list du container. Un AUX et un OBJET MIDI
//      sont eux aussi des ContainerClip — le premier sans enfant (il somme les envois
//      qui le visent), le second avec pour unique enfant son MidiClip et l'instrument
//      en tête de sa chaîne. Tout objet d'Objekat est donc un clip, et un seul.
//   3. CHAÎNE FX SANS RACK. Plus de RackType/RackInstance (le graphe d'un rack est
//      bâti à la racine de l'Edit et relie ses Send/Return par le graphe en cours de
//      transformation — invisible depuis le graphe local d'un container) : les plugins
//      user sont insérés directement dans la plugin-list hôte. Les blocs parallèles du
//      synoptique deviennent des ObjParallelBlockPlugin, une PluginList par branche,
//      que le moteur déplie en SummingNode (voir compileSeries:into:anchor:order:failed:).
//
// Conséquences assumées : les vu-mètres par plugin retournent 0 (ils vivaient dans le rack).
// Les queues de plugin (reverb/delay) sont coupées à la fin du clip, puisque le
// nœud de clip ne produit plus rien au-delà de ses bornes.
// (Les sends/AUX, eux, ne sont plus des no-op : @see « AUX et sends ».)
// ─────────────────────────────────────────────────────────────────────────────

// Étendue du ContainerClip d'un groupe : STRICTEMENT l'union des positions de ses enfants,
// tenue à jour par refreshContainerSpanForKey:. L'offset vaut le début de cette étendue, donc
// temps local = temps edit et les enfants gardent leurs positions ABSOLUES. (Une seule exception :
// sous BOUCLE l'offset se décale de −loopStart pour caler la phase du repli — le temps local reste
// de même nature, il est juste avancé. @see refreshContainerSpanForKey:)
//
// ⚠️ CRITIQUE POUR LES PERFS — ne jamais donner une étendue « infinie » à un container :
//   • le CombiningNode de la piste indexe ses clips par tranches de 8 s et ne traite (ni ne
//     prefetche) que ceux qui croisent le bloc courant. Un container de 24 h atterrit dans les
//     10800 tranches et se retrouve donc traité à CHAQUE bloc — avec tous ses enfants, car
//     DynamicOffsetNode traite ses nœuds internes en bloc.
//   • pire, la construction du graphe l'insère dans ces 10800 tableaux : 38 groupes = ~400 000
//     insertions par reconstruction.
// C'était la cause du stutter dès qu'une session comptait quelques dizaines de groupes.
//
// Étendue d'un container VIDE (créé avant que ses enfants n'y entrent) : minuscule, il ne
// produit de toute façon aucun nœud (createNodeForContainerClip sort si getClips() est vide).
static constexpr double kEmptyContainerSpanSecs = 0.001;

// Les derniers arguments de géométrie que le modèle a posés pour un objet / un groupe, tels quels
// (début du MODÈLE, éventuellement négatif). Sert à rejouer la géométrie d'un objet SOUS LE ZÉRO
// quand son régime change sans que le modèle ne la repousse : une boucle armée ou coupée sur un
// ancêtre, une entrée dans un groupe ou une sortie. @see hasLoopingAncestorForKey:
struct OBJPositionArgs   { double start, duration, sourceOffset; bool loopEnabled; double loopStart, loopEnd; };
struct OBJGroupWindowArgs { double start, end, fadeIn, fadeOut; bool loopEnabled; double loopStart, loopEnd; };

// Fenêtre par défaut d'un ObjWindowFade à la création : grande ouverte, en attendant que le
// modèle pose la vraie. Simple paramètre de plugin, sans effet sur le graphe — à ne pas
// confondre avec l'étendue du container ci-dessus. TOUT objet en porte un, container compris :
// c'est lui qui coupe la queue des FX (et celle de l'instrument d'un objet MIDI) à la fin de
// l'objet, et qui pose les fondus juste avant le point de prélèvement des envois.
// @see installObjectChainTail
static constexpr double kOpenWindowSecs = 86400.0;

// Au-delà, la fenêtre reçue pour un groupe signifie « infini » (le modèle envoie
// EditViewModel.infiniteWindowEnd = 1e9) : le container suit alors ses enfants au lieu de
// prendre des bornes qu'aucune session réelle n'atteint.
static constexpr double kInfiniteWindowThresholdSecs = 1.0e8;

// Index d'insertion d'un plugin user dans une plugin-list hôte : juste AVANT `anchor`
// (la fin du segment user, @see userSegmentEndAnchorForKey:in:), sinon en fin de liste.
static int indexBefore(te::PluginList& plugins, const te::Plugin::Ptr& anchor) {
    if (anchor) {
        int i = plugins.indexOf(anchor.get());
        if (i >= 0) return i;
    }
    return plugins.size();
}

// DÉPLACE `p` juste AVANT `anchor` dans `pl` (en fin de liste si `anchor` est absente).
//
// Le détachement est fait ICI, avant de demander l'index : `PluginList::insertPlugin` relève
// l'index d'arbre de l'ancre PUIS appelle `removeFromParent()`. Quand le plugin déplacé était
// déjà DEVANT l'ancre — le cas normal d'une recompilation — son retrait décale l'ancre d'un cran
// vers la gauche, et le plugin atterrit DERRIÈRE elle. Ce qu'on payait : dans une branche
// parallèle le FX passait derrière son gain de voie (le gain réglait alors son ENTRÉE, d'où « le
// niveau ne fait rien ») ; à la racine, la chaîne user passait derrière le trim de sortie dans l'ordre
// INVERSE du modèle, et l'état alternait correct/inversé à chaque compile. (Les trims ont
// disparu au format 25 — l'ancre de fin est désormais le fader — mais le piège reste le même.)
//
// Détaché d'abord, `insertPlugin` voit l'ancre à sa place définitive et n'a plus rien à retirer.
// L'instance survit au détachement : le Ptr de `_pluginMap` la tient, et le cache de plugins la
// retrouve par identité de ValueTree (état, éditeur ouvert, link préservés).
static void movePluginBefore(te::PluginList& pl, const te::Plugin::Ptr& p,
                             const te::Plugin::Ptr& anchor) {
    if (!p) return;

    p->removeFromParent();
    pl.insertPlugin(p, indexBefore(pl, anchor), nullptr);

    // Un refus d'insertion (limite de plugins, liste qui n'accepte pas ce type) laisserait le
    // plugin détaché, donc muet et invisible : le dire, plutôt que d'y perdre une soirée.
    if (pl.indexOf(p.get()) < 0)
        NSLog(@"[FX] ordre : insertion de '%s' refusée — plugin laissé détaché",
              p->getName().toRawUTF8());
}

// MARK: - Compilateur déclaratif arbre → chaîne LINÉAIRE
//
// L'arbre (source de vérité = modèle Swift) garde sa forme d'origine :
//   feuille : { id, kind:"plugin", identifier, format, name, stateXML?, enabled? }
//   bloc //  : { kind:"rack", voices:[ [<entrées série>], ... ] }
//   bac FX   : { id, kind:"fxlink", plugins:[<feuilles>] }
// et il est compilé TEL QUEL : un bloc parallèle devient un ObjParallelBlockPlugin, dont
// chaque branche porte la chaîne série de sa voie et un ObjGain de fin (wetDb). Le moteur le
// déplie en SummingNode { branche… } et égalise les latences entre branches.
// Un BAC FX (kind:"fxlink") n'a pas de forme propre côté moteur : il est DÉPLIÉ au parsing en
// ses feuilles, rien d'autre. Son on/off commun est déjà replié dans chaque feuille côté Swift, et
// ce qui était sa section de sortie (volume, pan, mute) est depuis le format 25 un ÉTAGE DE GAIN
// du bac, une feuille comme une autre (@see ObjGainStagePlugin, LegacyGainMigration.swift). Rien
// de plus à réconcilier : les feuilles sont des plugins ordinaires, et leur miroir (link) est
// celui qui existait déjà.
// @see ObjParallelBlockPlugin, te::ParallelPluginBlock

namespace {

struct CompileNode;
using CompileSeries = std::vector<CompileNode>;

struct CompileNode {
    bool                       isRack = false;
    // feuille (!isRack)
    std::string                key;        // pluginKey (ObjectPlugin.id)
    bool                       enabled = true;
    NSDictionary*              info = nil;  // identifier/format/name/stateXML (pour la création)
    // What the plugin is fed from a stereo signal when it has ONE input: 0 = the left channel (nothing
    // laid), else te::ObjMonoFoldPlugin::Mode (1 = right, 2 = (L+R)/2). @see OBJMonoFoldPlugin.h
    int                        fold = 0;
    // bloc parallèle (isRack) — `key` = id du rack-carrier ; `wetDb` = gain dB par voie
    std::vector<CompileSeries> voices;
    std::vector<float>         wetDb;
    // JETON D'ORDRE d'un envoi (isSend) : la place d'un envoi sur le tronc, à la racine SEULEMENT.
    // Ce n'est pas un plugin — `key` reste VIDE, donc ni compileSeries ni collectCompileKeys n'y touchent :
    // jamais créé, jamais détruit, jamais dans `failed`. Il ne sert qu'à `chain.rootOrder`, que lit
    // -applySendPositionsForKey:. `sendAux` = l'id de l'aux visé.
    bool                       isSend = false;
    std::string                sendAux;
    // A CHOICE OF CHANNEL written on a cable (`{kind:"pick", id, mode, enabled}`, session format 31): one
    // te::ObjChannelModePlugin laid at its place, `key` = the pick's id (a key like a plugin's: kept
    // alive across compiles, wanted by `collectCompileKeys`, destroyed by the orphan pass). It is NOT a
    // plugin to resolve — never goes through `resolvedPluginTreeForInfo`, never in `failed` (Swift would
    // erase the entry). `pickMode` = te::ObjChannelModePlugin::Mode (1 = left, 2 = right, 3 = centre).
    bool                       isPick = false;
    int                        pickMode = 0;
};

static CompileSeries parseCompileSeries(NSArray<NSDictionary*>* arr);

static CompileNode parseCompileNode(NSDictionary* d) {
    CompileNode n;
    if ([d[@"kind"] isEqualToString:@"send"]) {
        n.isSend  = true;
        n.sendAux = std::string([(d[@"aux"] ?: @"") UTF8String]);
    } else if ([d[@"kind"] isEqualToString:@"pick"]) {
        n.isPick  = true;
        n.key     = std::string([(d[@"id"] ?: @"") UTF8String]);
        n.enabled = d[@"enabled"] ? [d[@"enabled"] boolValue] : YES;
        NSString* mode = d[@"mode"];
        if ([mode isKindOfClass:[NSString class]]) {
            if ([mode isEqualToString:@"left"])       n.pickMode = (int)te::ObjChannelModePlugin::left;
            else if ([mode isEqualToString:@"right"]) n.pickMode = (int)te::ObjChannelModePlugin::right;
            else if ([mode isEqualToString:@"sum"])   n.pickMode = (int)te::ObjChannelModePlugin::centre;
        }
    } else if ([d[@"kind"] isEqualToString:@"rack"]) {
        n.isRack = true;
        n.key = std::string([(d[@"id"] ?: @"") UTF8String]);   // id du bloc → clé des gains de voie
        for (NSArray* v in (NSArray*)d[@"voices"])
            n.voices.push_back(parseCompileSeries(v));
        for (NSNumber* g in (NSArray*)d[@"wetDb"])
            n.wetDb.push_back([g floatValue]);
    } else {
        n.isRack  = false;
        n.key     = std::string([(d[@"id"] ?: @"") UTF8String]);
        n.enabled = d[@"enabled"] ? [d[@"enabled"] boolValue] : YES;
        n.info    = d;
        NSString* fold = d[@"fold"];
        if ([fold isKindOfClass:[NSString class]]) {
            if ([fold isEqualToString:@"right"])     n.fold = (int)te::ObjMonoFoldPlugin::right;
            else if ([fold isEqualToString:@"sum"])  n.fold = (int)te::ObjMonoFoldPlugin::sum;
            else if ([fold isEqualToString:@"left"]) n.fold = (int)te::ObjMonoFoldPlugin::left;
        }
    }
    return n;
}

static CompileSeries parseCompileSeries(NSArray<NSDictionary*>* arr) {
    CompileSeries s;
    for (NSDictionary* d in arr) {
        if ([d[@"kind"] isEqualToString:@"fxlink"]) {
            for (NSDictionary* leaf in (NSArray*)d[@"plugins"])
                s.push_back(parseCompileNode(leaf));
            continue;
        }
        s.push_back(parseCompileNode(d));
    }
    return s;
}

// Clé du gain de voie (wetDb) d'un bloc parallèle. N'existe pas dans le modèle — c'est un
// plugin que le compilateur pose de lui-même en fin de branche — mais elle DOIT figurer parmi
// les clés attendues, sinon la passe de nettoyage détruirait le gain à chaque recompilation.
static std::string voiceGainKey(const std::string& rackKey, size_t voice) {
    return rackKey + "#wet" + std::to_string(voice);
}

// The keys of the two service halves laid around a one-input plugin whose fold is not the left channel
// (@see OBJMonoFoldPlugin.h). Like the branch gains, they are not in the model and MUST be wanted keys,
// or the clean-up pass would destroy them at every compile.
static std::string monoFoldKey(const std::string& pluginKey, int half) {
    return pluginKey + (half == (int)te::ObjMonoFoldPlugin::outHalf ? "#foldOut" : "#foldIn");
}

// Whether a fold half has anything to do beside `plugin`: an external plugin, loaded, whose main bus
// takes ONE input (and, for the OUT half, gives at most one output). Nothing is laid anywhere else, so a
// stereo plugin or a built-in costs no slot of the plugin list (20 at most, @see OBJEngineBehaviour). An
// explicit `left` has no IN half (the plugin reads channel 0 by itself), only the OUT half that cuts R.
static bool objMonoFoldHalfFits(te::Plugin& plugin, int half, int mode) {
    if (mode == (int)te::ObjMonoFoldPlugin::left && half == (int)te::ObjMonoFoldPlugin::inHalf) return false;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(&plugin);
    if (!ext || ext->isInitialisingAsync()) return false;
    auto* proc = ext->getAudioPluginInstance();
    if (!proc || proc->getMainBusNumInputChannels() != 1) return false;
    return half == (int)te::ObjMonoFoldPlugin::inHalf || proc->getMainBusNumOutputChannels() <= 1;
}

// Toutes les clés que l'arbre demande, récursivement : feuilles, porteurs de blocs parallèles
// et gains de voie.
static void collectCompileKeys(const CompileSeries& s, std::unordered_set<std::string>& out) {
    for (auto& n : s) {
        if (n.key.empty()) continue;
        out.insert(n.key);
        if (!n.isRack && n.fold != 0) {
            out.insert(monoFoldKey(n.key, (int)te::ObjMonoFoldPlugin::inHalf));
            out.insert(monoFoldKey(n.key, (int)te::ObjMonoFoldPlugin::outHalf));
        }
        if (!n.isRack) continue;
        for (size_t i = 0; i < n.voices.size(); ++i) {
            out.insert(voiceGainKey(n.key, i));
            collectCompileKeys(n.voices[i], out);
        }
    }
}

}  // namespace

// MARK: - Fenêtre d'éditeur natif de plugin

// Composant intermédiaire entre l'AudioProcessorEditor du plugin et la DocumentWindow.
// INDISPENSABLE : poser l'éditeur directement comme contenu de la fenêtre fait que
// certains plugins (AU/VST3 qui se redimensionnent de façon ASYNCHRONE après l'ouverture)
// s'étendent sur toute la fenêtre et recouvrent la barre de titre (plus de titre ni de
// bouton fermer ; le titre ne réapparaît qu'au resize manuel, qui force un relayout).
// Le wrapper recale toujours l'éditeur dans son repère local (sous la barre de titre) et
// propage les changements de taille de l'éditeur vers la fenêtre, qui conserve sa barre.
// Calque sur AudioProcessorEditorContentComp de l'exemple Tracktion (PluginWindow.h).
//
// Une BANDE optionnelle sous l'éditeur (la bande Sidechain, une vue SwiftUI fournie par l'app,
// @see -setPluginEditorAccessoryProvider:) : hauteur fixe, largeur de l'éditeur. Le wrapper fait
// alors éditeur + bande ; l'éditeur garde exactement sa taille à lui.
struct OBJEditorHolder : public juce::Component {
    std::unique_ptr<juce::AudioProcessorEditor> editor;
    std::unique_ptr<juce::NSViewComponent> band;
    int bandHeight = 0;

    OBJEditorHolder(juce::AudioProcessorEditor* ed, NSView* accessory) : editor(ed) {
        if (editor) addAndMakeVisible(*editor);
        if (accessory) {
            bandHeight = juce::jmax(1, (int) accessory.frame.size.height);
            band = std::make_unique<juce::NSViewComponent>();
            addAndMakeVisible(*band);
            band->setView(accessory);
        }
        setSize(juce::jmax(8, editor ? editor->getWidth()  : 0),
                juce::jmax(8, (editor ? editor->getHeight() : 0) + bandHeight));
    }
    ~OBJEditorHolder() override {
        // La vue AppKit d'abord : elle peut encore être dans la fenêtre au moment où l'éditeur part.
        if (band) band->setView(nullptr);
    }
    void resized() override {
        auto r = getLocalBounds();
        if (band) band->setBounds(r.removeFromBottom(bandHeight));
        if (editor) editor->setBounds(r);
    }
    void childBoundsChanged(juce::Component* c) override {
        if (c == editor.get())
            setSize(juce::jmax(8, editor->getWidth()),
                    juce::jmax(8, editor->getHeight() + bandHeight));
    }
};

// La description JUCE d'un AUv3 (appex), bâtie SANS l'instancier.
//
// `findAllTypesForFile` ne rend RIEN pour un AUv3 appelé du thread principal : JUCE refuse de le
// créer de façon synchrone (`requiresUnblockedMessageThreadDuringCreation`) et rend une liste vide
// en silence. On restait alors sur la description de notre propre scan — identifiant
// « aufx,Msur,Nvai » SANS le préfixe « AudioUnit: », uid à nous. Avec elle, Tracktion ne voit pas
// un AUv3 (`requiresAsyncInstantiation` lit l'identifiant), tente une création synchrone que JUCE ne
// sait pas faire faute de pouvoir lire l'identifiant : aucune instance, donc aucun son, et l'éditeur
// attend son instance puis abandonne — un double-clic qui n'ouvre rien.
//
// On produit ici ce que JUCE aurait produit (`fillInPluginDescription`) : identifiant
// « AudioUnit:Effects/aufx,Msur,Nvai », uid = type ^ subType ^ manufacturer. Tracktion la
// reconnaît comme AUv3 et la crée en asynchrone, ce qui marche. Rend false pour un AUv2 (ou un
// composant introuvable) : pour ceux-là, `findAllTypesForFile` reste la seule source.
// L'appelant l'ajoute à knownPluginList : `ExternalPlugin::findMatchingPlugin` y relit la
// description à chaque chargement, l'entrée de notre scan ne doit pas reprendre le dessus.
static bool objAUv3Description(const juce::String& idStr, juce::PluginDescription& out) {
    const juce::String bare = idStr.fromLastOccurrenceOf(":", false, false)
                                   .fromLastOccurrenceOf("/", false, false);
    juce::StringArray tok;
    tok.addTokens(bare, ",", juce::StringRef());
    if (tok.size() != 3) return false;
    auto fourCC = [](const juce::String& s) -> OSType {
        if (s.length() != 4) return 0;
        OSType v = 0;
        for (int i = 0; i < 4; ++i) v = (v << 8) | (OSType) (s[i] & 0xFF);
        return v;
    };
    AudioComponentDescription cd {};
    cd.componentType         = fourCC(tok[0]);
    cd.componentSubType      = fourCC(tok[1]);
    cd.componentManufacturer = fourCC(tok[2]);
    if (!cd.componentType || !cd.componentSubType || !cd.componentManufacturer) return false;

    AudioComponent comp = AudioComponentFindNext(nullptr, &cd);
    if (!comp || AudioComponentGetDescription(comp, &cd) != noErr) return false;
    if ((cd.componentFlags & kAudioComponentFlag_IsV3AudioUnit) == 0) return false;

    // « Fabricant: Nom », comme le découpe JUCE (getNameAndManufacturer).
    juce::String name = bare, maker = tok[2];
    CFStringRef cfName = nullptr;
    if (AudioComponentCopyName(comp, &cfName) == noErr && cfName) {
        const juce::String full = juce::String::fromCFString(cfName);
        CFRelease(cfName);
        if (full.containsChar(':')) {
            maker = full.upToFirstOccurrenceOf(":", false, false).trim();
            name  = full.fromFirstOccurrenceOf(":", false, false).trim();
        } else {
            name = full;
        }
    }
    UInt32 version = 0;
    AudioComponentGetVersion(comp, &version);

    juce::String folder;
    switch (cd.componentType) {
        case kAudioUnitType_MusicDevice:   folder = "Synths/";      break;
        case kAudioUnitType_MusicEffect:
        case kAudioUnitType_Effect:        folder = "Effects/";     break;
        case kAudioUnitType_Generator:     folder = "Generators/";  break;
        case kAudioUnitType_Panner:        folder = "Panners/";     break;
        case kAudioUnitType_Mixer:         folder = "Mixers/";      break;
        case kAudioUnitType_MIDIProcessor: folder = "MidiEffects/"; break;
        default: break;
    }

    juce::PluginDescription d;
    d.name             = name;
    d.descriptiveName  = name;
    d.manufacturerName = maker;
    d.pluginFormatName = "AudioUnit";
    d.fileOrIdentifier = "AudioUnit:" + folder + tok[0] + "," + tok[1] + "," + tok[2];
    d.uniqueId = d.deprecatedUid = (int) cd.componentType ^ (int) cd.componentSubType
                                 ^ (int) cd.componentManufacturer;
    d.version = juce::String((version >> 16) & 0xFFFF) + "." + juce::String((version >> 8) & 0xFF)
              + "." + juce::String(version & 0xFF);
    d.isInstrument      = (cd.componentType == kAudioUnitType_MusicDevice);
    d.category          = d.isInstrument ? "Synth" : "Effect";
    d.numInputChannels  = d.isInstrument ? 0 : 2;
    d.numOutputChannels = 2;
    d.lastInfoUpdateTime = juce::Time::getCurrentTime();
    out = d;
    return true;
}

// Fenêtre JUCE autonome pour les éditeurs VST3/AU.
// Gère sa propre destruction : le bouton de fermeture appelle onClose,
// qui supprime le unique_ptr dans _editorWindows.
// Relais clavier des fenêtres d'éditeur : @see -setPluginKeyFallback: (OBJEngineCore.h).
// Global et non par-fenêtre — il n'y a qu'un seul destinataire, la timeline.
static BOOL (^gPluginKeyFallback)(NSEvent*) = nil;
// La bande posée sous un éditeur natif (@see -setPluginEditorAccessoryProvider:). Global comme le
// relais clavier : un seul fournisseur, l'app.
static NSView* (^gPluginEditorAccessoryProvider)(NSString*) = nil;
// La vue posée à DROITE de la barre de titre d'un éditeur natif (le menu des presets, @see
// -setPluginEditorTitleAccessoryProvider:). Même régime : un seul fournisseur, l'app.
static NSView* (^gPluginEditorTitleAccessoryProvider)(NSString*) = nil;
// La vue posée à côté de la croix (le cadenas, @see -setPluginEditorLockViewProvider:). Même régime.
static NSView* (^gPluginEditorLockViewProvider)(NSString*) = nil;
// Où une fenêtre d'éditeur ROUVRE (@see -setPluginEditorPlacementProvider:) et où elle s'est
// fermée (@see -setPluginEditorFrameRecorder:). Même régime : un seul destinataire, l'app.
static BOOL (^gPluginEditorPlacementProvider)(NSString*, NSSize, NSPoint*) = nil;
static void (^gPluginEditorFrameRecorder)(NSString*, NSRect) = nil;

// Les deux moteurs les posent (@see OBJEngineShared.h).
void objSetPluginKeyFallback(BOOL (^b)(NSEvent*)) { auto old = gPluginKeyFallback; gPluginKeyFallback = [b copy]; [old release]; }
void objSetPluginEditorAccessoryProvider(NSView* (^b)(NSString*)) { auto old = gPluginEditorAccessoryProvider; gPluginEditorAccessoryProvider = [b copy]; [old release]; }
void objSetPluginEditorTitleAccessoryProvider(NSView* (^b)(NSString*)) { auto old = gPluginEditorTitleAccessoryProvider; gPluginEditorTitleAccessoryProvider = [b copy]; [old release]; }
void objSetPluginEditorLockViewProvider(NSView* (^b)(NSString*)) { auto old = gPluginEditorLockViewProvider; gPluginEditorLockViewProvider = [b copy]; [old release]; }
void objSetPluginEditorPlacementProvider(BOOL (^b)(NSString*, NSSize, NSPoint*)) { auto old = gPluginEditorPlacementProvider; gPluginEditorPlacementProvider = [b copy]; [old release]; }
void objSetPluginEditorFrameRecorder(void (^b)(NSString*, NSRect)) { auto old = gPluginEditorFrameRecorder; gPluginEditorFrameRecorder = [b copy]; [old release]; }

struct OBJPluginEditorWindow : public juce::DocumentWindow {
    std::function<void()> onClose;
    // La clé de CE plugin (l'UUID en chaîne), posée par l'ouvreur juste après la construction :
    // c'est elle que le destructeur rend à l'app avec le cadre où la fenêtre se ferme.
    std::string editorKey;
    juce::Colour accentColour;
    // LookAndFeel dédié à CETTE fenêtre (la barre de titre JUCE ne lit pas la
    // `backgroundColour` du constructeur, elle vient du LookAndFeel actif) — teint la barre de
    // titre avec la couleur d'identité du plugin sans affecter les autres fenêtres/éditeurs.
    std::unique_ptr<juce::LookAndFeel_V4> accentLookAndFeel;

    // Bout de chaîne des répondants. AppKit envoie un keyDown au PREMIER RÉPONDANT ; il ne
    // remonte jusqu'à la fenêtre que si personne en dessous ne l'a voulu. Arriver ici signifie
    // donc exactement une chose : la GUI du plugin a décliné la touche. C'est l'unique façon
    // fiable de distinguer « l'utilisateur tape dans un champ du plugin » de « l'utilisateur
    // veut un raccourci de la timeline » — aucune inspection du plugin ne le dirait, sa vue
    // étant opaque (@see isPluginEditorWindowKey). Les hôtes du marché ne font pas autrement.
    bool keyPressed (const juce::KeyPress&) override {
        if (!gPluginKeyFallback) return false;
        // JUCE ne transporte pas le NSEvent d'origine, mais on est appelé SYNCHRONEMENT depuis
        // le `keyDown:` qui l'a produit : c'est l'événement courant de l'application.
        NSEvent* e = [NSApp currentEvent];
        if (!e || e.type != NSEventTypeKeyDown) return false;
        return gPluginKeyFallback(e) ? true : false;
    }

    // Le menu des presets, à droite de la barre de titre (dessinée par JUCE : c'est un enfant de
    // la fenêtre, recalé à chaque `resized`). La largeur est celle que la vue a demandée.
    std::unique_ptr<juce::NSViewComponent> titleAccessory;
    int titleAccessoryWidth = 0;

    // Le cadenas, juste à côté de la croix.
    std::unique_ptr<juce::NSViewComponent> lockAccessory;
    juce::Point<int> lockAccessorySize;

    void setLockView(NSView* view) {
        if (!view) return;
        lockAccessorySize = { (int) view.frame.size.width, (int) view.frame.size.height };
        lockAccessory = std::make_unique<juce::NSViewComponent>();
        Component::addAndMakeVisible(*lockAccessory);
        lockAccessory->setView(view);
        resized();
    }

    void resized() override {
        juce::DocumentWindow::resized();
        auto bar = getTitleBarArea();
        if (lockAccessory) {
            auto* close = getCloseButton();
            const int h = juce::jmin(bar.getHeight(), lockAccessorySize.y);
            lockAccessory->setBounds(close ? close->getRight() : bar.getX() + 4,
                                     bar.getY() + (bar.getHeight() - h) / 2, lockAccessorySize.x, h);
        }
        if (!titleAccessory) return;
        const int h = juce::jmin(bar.getHeight() - 2, 22);
        const int w = juce::jmin(titleAccessoryWidth, juce::jmax(0, bar.getWidth() / 2 - 8));
        titleAccessory->setBounds(bar.getRight() - w - 6, bar.getY() + (bar.getHeight() - h) / 2, w, h);
        titleAccessory->setVisible(w >= 60);
    }

    OBJPluginEditorWindow(const juce::String& name,
                          juce::AudioProcessorEditor* editor,
                          NSView* accessory,
                          NSView* titleView,
                          std::function<void()> closeCb,
                          bool floating,
                          juce::Colour accent)
        : juce::DocumentWindow(name,
                               juce::Colours::darkgrey,
                               juce::DocumentWindow::closeButton,
                               true),
          onClose(std::move(closeCb)),
          accentColour(accent)
    {
        accentLookAndFeel = std::make_unique<juce::LookAndFeel_V4>(juce::LookAndFeel_V4::getDarkColourScheme());
        accentLookAndFeel->getCurrentColourScheme().setUIColour(
            juce::LookAndFeel_V4::ColourScheme::widgetBackground, accentColour.darker(0.45f));
        setLookAndFeel(accentLookAndFeel.get());

        const bool resizable = editor->isResizable();
        // La fenêtre possède le wrapper (qui possède l'éditeur) ; resizeToFit=true pour
        // que les redimensionnements asynchrones du plugin remontent à la fenêtre.
        setContentOwned(new OBJEditorHolder(editor, accessory), true);
        if (titleView) {
            titleAccessoryWidth = juce::jmax(60, (int) titleView.frame.size.width);
            titleAccessory = std::make_unique<juce::NSViewComponent>();
            Component::addAndMakeVisible(*titleAccessory);
            titleAccessory->setView(titleView);
        }
        setResizable(resizable, false);
        centreWithSize(juce::jmax(400, getWidth()),
                       juce::jmax(200, getHeight()));
        setVisible(true);
        // Premier plan par défaut, mais pas inconditionnel : l'explorateur de plugins doit
        // pouvoir passer devant (cf. setPluginEditorsFloating:).
        setAlwaysOnTop(floating);
    }

    ~OBJPluginEditorWindow() override {
        // Le cadre où la fenêtre PART, rendu à l'app pour qu'elle rouvre au même endroit. Ici et
        // non dans le callback de fermeture : une fenêtre s'en va aussi sans lui (un plugin
        // retiré, un onglet quitté, l'effacement direct de `_editorWindows`), et c'est le
        // destructeur que tous ces chemins ont en commun. Le pair natif existe encore à ce stade
        // (le corps du destructeur dérivé tourne AVANT celui de Component).
        if (gPluginEditorFrameRecorder && !editorKey.empty()) {
            if (auto* peer = getPeer()) {
                NSView* view = (__bridge NSView*) peer->getNativeHandle();
                NSWindow* nsw = view.window;
                if (nsw) gPluginEditorFrameRecorder([NSString stringWithUTF8String:editorKey.c_str()], nsw.frame);
            }
        }
        if (titleAccessory) titleAccessory->setView(nullptr);
        if (lockAccessory) lockAccessory->setView(nullptr);
        // Le LookAndFeel dédié se détruit avant le sous-objet Component (ordre C++ : membres
        // avant bases) — le détacher ici évite que Component ne garde un pointeur pendouillant
        // pendant sa propre destruction.
        setLookAndFeel(nullptr);
    }

    // paintOverChildren (pas paint) : l'UI du plugin est un enfant qui se peint PAR-DESSUS le
    // paint() de la fenêtre, quel que soit l'ordre du code — un liseret dessiné dans paint() se
    // retrouve donc recouvert partout où le contenu touche les bords. paintOverChildren est le
    // point d'accroche JUCE prévu pour dessiner par-dessus les enfants une fois peints.
    void paintOverChildren(juce::Graphics& g) override {
        // Cadre fin reprenant la couleur d'identité, tout autour de la fenêtre — même repère
        // visuel que le halo/bordure de la carte dans le synoptique (@see SynopticView).
        g.setColour(accentColour);
        g.drawRect(getLocalBounds(), 2);
    }

    void closeButtonPressed() override {
        if (onClose) onClose();
    }
};

// MARK: - OBJSoundObjectData

@implementation OBJSoundObjectData
@end

// MARK: - OBJAudioDeviceSnapshot

@implementation OBJAudioDeviceSnapshot
@end

NSString* const kOBJPluginCacheKey = @"OBJPluginListXMLCache";

// MARK: - LINK : mirroir de paramètres entre instances liées

// Fenêtres de la garde du mirror (@see -linkChangeIsUserOriginated:) : ce qui suit une écriture
// de l'hôte, et la traîne d'un geste natif (ses dernières valeurs arrivent APRÈS sa fin : deux
// sauts asynchrones, l'évènement AU puis l'AsyncUpdater de Tracktion).
static constexpr double kObjLinkHostWriteMs    = 1000.0;
static constexpr double kObjLinkGestureGraceMs = 1000.0;
static constexpr double kObjLinkStateEchoMs         = 600.0;
static constexpr double kObjLinkStateGestureStaleMs = 5000.0;
static constexpr int    kObjLinkStateTimerMs        = 500;
static constexpr int    kObjLinkStateGestureEndMs   = 300;

// Écoute le proxy ARA d'un clip (te::ARAFileReader est un ChangeBroadcaster) : une retouche dans
// Melodyne, ou la fin d'une analyse, y fait émettre un message — asynchrone, sur le thread
// principal. Tient une référence sur le proxy, donc À RELÂCHER avant de retirer le clip
// (@see -closeEditorsAndPurgePluginsForObjectID:, -removeARASourceForObjectID:).
struct OBJARAWatcher : public juce::ChangeListener {
    te::ARAFileReader::Ptr proxy;
    std::function<void()>  onChange;
    OBJARAWatcher(te::ARAFileReader::Ptr p, std::function<void()> cb)
        : proxy(std::move(p)), onChange(std::move(cb)) { proxy->addChangeListener(this); }
    ~OBJARAWatcher() override { if (proxy) proxy->removeChangeListener(this); }
    void changeListenerCallback(juce::ChangeBroadcaster*) override { if (onChange) onChange(); }
};

// Écoute tous les paramètres automatables d'un plugin et notifie un callback à chaque
// changement de valeur (index dans la liste des params + nouvelle valeur). Le callback
// tourne sur le message thread (AsyncCaller de Tracktion), jamais sur le thread audio.
struct OBJParamMirror : public te::AutomatableParameter::Listener {
    std::function<void(int, float)>           onChange;
    /// Optionnel : le paramètre vient d'être SAISI (bouton enfoncé sur un knob), avant toute
    /// modification — et même s'il n'y en a aucune. Les GUI natives AU/VST encadrent leurs gestes
    /// (`beginChangeGesture` / `endChangeGesture`), ce que Tracktion relaie ici : c'est le seul
    /// signal qui dise « l'utilisateur s'intéresse à CE paramètre » sans qu'il ait à le dérégler.
    std::function<void(int)>                  onGestureBegin;
    /// Optionnel : le geste sur ce paramètre vient de FINIR (bouton relâché). Sert à la synchro
    /// d'ÉTAT au repos d'un groupe lié (@see syncLinkedStateFrom:force:), qui attend que la main
    /// ait lâché avant de lire le chunk du plugin.
    std::function<void(int)>                  onGestureEnd;
    juce::Array<te::AutomatableParameter*>    params;  // bruts : le plugin les possède

    OBJParamMirror(te::Plugin::Ptr plugin, std::function<void(int, float)> cb,
                   std::function<void(int)> gestureCb = {},
                   std::function<void(int)> gestureEndCb = {})
        : onChange(std::move(cb)), onGestureBegin(std::move(gestureCb)),
          onGestureEnd(std::move(gestureEndCb)) {
        for (auto* p : plugin->getAutomatableParameters()) {  // NOLINT — copy intentional
            if (!p) continue;
            params.add(p);
            p->addListener(this);
        }
    }
    ~OBJParamMirror() override {
        for (auto* p : params)
            if (p) p->removeListener(this);
    }
    void curveHasChanged (te::AutomatableParameter&) override {}
    void currentValueChanged (te::AutomatableParameter& param) override {
        const int idx = params.indexOf(&param);
        if (idx >= 0 && onChange) onChange(idx, param.getCurrentValue());
    }
    void parameterChangeGestureBegin (te::AutomatableParameter& param) override {
        const int idx = params.indexOf(&param);
        if (idx >= 0 && onGestureBegin) onGestureBegin(idx);
    }
    void parameterChangeGestureEnd (te::AutomatableParameter& param) override {
        const int idx = params.indexOf(&param);
        if (idx >= 0 && onGestureEnd) onGestureEnd(idx);
    }
};

// Cache de l'état d'un plugin pour l'instantané d'annulation (audit perf, item 2). L'undo relisait
// l'état de CHAQUE plugin du projet à chaque geste ; il ne relit plus que ceux qui ont pu changer.
// L'entrée garde le dernier XML lu et se marque « à relire » (dirty) dès que :
//  - un paramètre bouge (parameterChanged est SYNCHRONE dans setParameter : aucune fenêtre entre une
//    écriture et l'instantané suivant ; currentValueChanged rattrape l'automation et les modifiers) ;
//  - l'arbre du plugin bouge (propriétés des built-ins, état, courbes).
// Le reste — éditeur ouvert, état réécrit par le moteur — est marqué par l'hôte (@see touchStateCache:).
// Identité de l'instance : pointeur + EditItemID + objet ValueTree, jamais déréférencés tels quels.
struct OBJStateCacheEntry : public te::AutomatableParameter::Listener,
                            private juce::ValueTree::Listener {
    const te::Plugin*  plugin;
    te::EditItemID     itemID;
    juce::ValueTree    tree;
    juce::Array<te::SafeSelectable<te::AutomatableParameter>> params;
    juce::String       xml;
    bool               dirty = true;

    explicit OBJStateCacheEntry(te::Plugin& p) : plugin(&p), itemID(p.itemID), tree(p.state) {
        auto list = p.getAutomatableParameters();   // par valeur (@see les pièges JUCE)
        for (auto* ap : list) {
            if (!ap) continue;
            params.add(te::SafeSelectable<te::AutomatableParameter>(ap));
            ap->addListener(this);
        }
        tree.addListener(this);
    }
    ~OBJStateCacheEntry() override {
        for (auto& sp : params)
            if (auto* ap = sp.get()) ap->removeListener(this);
        tree.removeListener(this);
    }
    bool isFor(const te::Plugin& p) const {
        if (plugin != &p || itemID != p.itemID || tree != p.state) return false;
        for (auto& sp : params) if (sp.get() == nullptr) return false;
        return true;
    }
    void curveHasChanged (te::AutomatableParameter&) override                 { dirty = true; }
    void currentValueChanged (te::AutomatableParameter&) override             { dirty = true; }
    void parameterChanged (te::AutomatableParameter&, float) override         { dirty = true; }
    void valueTreePropertyChanged (juce::ValueTree&, const juce::Identifier&) override { dirty = true; }
    void valueTreeChildAdded (juce::ValueTree&, juce::ValueTree&) override    { dirty = true; }
    void valueTreeChildRemoved (juce::ValueTree&, juce::ValueTree&, int) override { dirty = true; }
    void valueTreeChildOrderChanged (juce::ValueTree&, int, int) override     { dirty = true; }
};

// Écoute un plugin EXTERNE (AU/VST) au niveau de son juce::AudioProcessor. Un OBJParamMirror
// (listener sur te::AutomatableParameter) rate certaines modifs faites dans la GUI native du plugin
// (le plugin ne notifie pas toujours l'AutomatableParameter). L'AudioProcessorListener, lui, reçoit
// `audioProcessorParameterChanged` / `audioProcessorChanged` directement du plugin. Utilisé en plus
// du mirror pendant qu'un objet consolidé est ouvert (miroir vivant). Les callbacks peuvent tomber sur un
// thread non-message → on marshale vers le message thread.
struct OBJProcessorWatcher : public juce::AudioProcessorListener {
    juce::AudioProcessor*  processor = nullptr;
    std::function<void()>  onChange;

    OBJProcessorWatcher(juce::AudioProcessor* p, std::function<void()> cb)
        : processor(p), onChange(std::move(cb)) {
        if (processor) processor->addListener(this);
    }
    ~OBJProcessorWatcher() override {
        if (processor) processor->removeListener(this);
    }
    void notify() {
        auto cb = onChange;
        juce::MessageManager::callAsync([cb] { if (cb) cb(); });
    }
    void audioProcessorParameterChanged(juce::AudioProcessor*, int, float) override { notify(); }
    void audioProcessorChanged(juce::AudioProcessor*, const ChangeDetails&) override { notify(); }
};

// Écoute du dernier paramètre TOUCHÉ sur un plugin, le temps que son éditeur soit ouvert. La Ptr
// retenue garde les te::AutomatableParameter écoutés valides même si le plugin quitte la chaîne
// pendant que sa fenêtre vit encore — le mirror ne tient, lui, que des pointeurs bruts.
// L'ordre des membres compte : le mirror est détruit AVANT que la Ptr soit rendue.
struct OBJTouchWatch {
    te::Plugin::Ptr                  plugin;
    std::unique_ptr<OBJParamMirror>  mirror;
};

// Job de bake en tâche de fond : un Edit cloné (rôle forRendering) + son handle de rendu async,
// maintenus vivants jusqu'au callback de fin (qui efface l'entrée sur le main thread).
// The reversed sources a render clone still waits for.
//
// A reversed clip plays a REVERSED COPY of its file, made in the background. A render clone never makes
// it (engine patch 0044): it adopts the copy if it is already there, and otherwise reads the ORIGINAL —
// so a consolidation or an export started right after a reversal was written the right way round, without
// a word. The clone's clips are therefore collected here, each with the job that makes its copy (the live
// Edit's if it runs, a new one if nobody makes it: a frozen export may outlive the Edit it came from), and
// the render starts when all are done. Holding the job also keeps it alive if the live clip goes away.
// Message thread only, like the jobs' listeners.
struct OBJReversedSourceWait : te::RenderManager::Job::Listener {
    struct Item {
        te::WaveAudioClip* clip;             // belongs to the clone, which outlives this wait
        te::AudioFile target;
        te::RenderManager::Job::Ptr job;     // null once finished
    };
    std::vector<Item> items;
    bool failed = false;

    explicit OBJReversedSourceWait(te::Edit& clone, const juce::Array<te::Clip*>& allowed) {
        for (auto* t : te::getAllTracks(clone))
            if (auto* owner = dynamic_cast<te::ClipOwner*>(t)) collect(*owner, allowed);
    }
    ~OBJReversedSourceWait() override {
        for (auto& i : items) if (i.job) i.job->removeListener(this);
    }
    bool isWaiting() const {
        return std::any_of(items.begin(), items.end(), [](const Item& i) { return i.job != nullptr; });
    }
    void jobStarted(te::RenderManager::Job&) override {}
    void jobFinished(te::RenderManager::Job& job, bool ok) override {
        for (auto& i : items) {
            if (i.job.get() != &job) continue;
            if (ok && i.target.isValid()) adopt(*i.clip, i.target);
            else failed = true;
            i.job->removeListener(this);
            i.job = nullptr;
        }
    }

private:
    // `Clip::setCurrentSourceFile` is protected; naming it through a derived class gives the member pointer.
    struct SourceAccess : te::Clip { using te::Clip::setCurrentSourceFile; };
    static void adopt(te::Clip& clip, const te::AudioFile& f) {
        (clip.*(&SourceAccess::setCurrentSourceFile))(f.getFile());
    }
    void collect(te::ClipOwner& owner, const juce::Array<te::Clip*>& allowed) {
        for (auto* c : owner.getClips()) {
            if (!c) continue;
            if (auto* sub = dynamic_cast<te::ClipOwner*>(c)) collect(*sub, allowed);
            auto* wc = dynamic_cast<te::WaveAudioClip*>(c);
            if (!wc || !wc->getIsReversed() || wc->isUsingARA()) continue;
            if (!allowed.isEmpty() && !allowed.contains(c)) continue;
            auto& engine = wc->edit.engine;
            if (!te::AudioFile(engine, wc->getOriginalFile()).isValid()) continue;   // a missing sound: nothing to reverse
            const auto target = te::RenderManager::getAudioFileForHash(engine, wc->edit.getTempDirectory(true), wc->getHash());
            if (wc->getCurrentSourceFile() == target.getFile() && target.isValid()) continue;
            auto job = engine.getRenderManager().getRenderJobWithoutCreating(target);
            if (!job && target.getFile().existsAsFile()) {
                // Made, but the engine still held the "no such file" it had read before.
                engine.getAudioFileManager().forceFileUpdate(target);
                if (target.isValid()) { adopt(*wc, target); continue; }
            }
            if (!job) job = te::ReverseRenderJob::getOrCreateRenderJob(engine, wc->getOriginalFile(), target.getFile());
            job->addListener(this);          // a set: two clips on one file share the job and the listener
            items.push_back({ wc, target, job });
        }
    }
};

struct OBJRenderJob {
    std::unique_ptr<te::Edit>                       edit;
    std::shared_ptr<te::EditRenderer::Handle>       handle;
    // L'objet du modèle que ce job rend (son UUID, la clé des maps de clips) — vide pour l'export
    // du mix. C'est ce qui permet de répondre « où en est le rendu de CET objet ? » sans que
    // l'appelant ait à connaître l'identifiant du job. @see renderProgressForObject:
    std::string                                     objectKey;
    // Set while the render has not started: its reversed sources are still being made (`handle` is null then).
    // Declared after `edit`, hence destroyed before it.
    std::unique_ptr<OBJReversedSourceWait>          sourceWait;
    bool                                            cancelled = false;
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
static bool objIsFlacDestination(const juce::File& f) {
    return f.hasFileExtension("flac");
}

// La destination d'un rendu doit être VIDÉE avant : l'écrivain de Tracktion ouvre son flux par
// `File::createOutputStream()`, qui se place à la FIN d'un fichier existant — un rendu par-dessus un
// fichier ajoutait donc un second RIFF derrière l'ancien, et tout lecteur s'arrêtait au premier,
// c'est-à-dire à l'ANCIEN rendu. Tracktion attend que l'appelant efface (@see
// EditRenderer::checkFileForOverwrite) ; ce pont ne passait pas par là.
static bool objClearRenderDestination(const juce::File& f) {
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
static int objFlacBitDepth(int requested) {
    return requested == 16 ? 16 : 24;
}

// MARK: - OBJEngineCore

// INC 2 — veilleur de latence (PDC à chaud). Un te::Plugin peut changer la latence qu'il rapporte
// (ajout/retrait de FX, ou réglage : EQ phase-linéaire, oversampling d'un limiteur…). Tracktion ne
// reconstruit le graphe que si le plugin *notifie* (audioProcessorChanged) — certains ne le font pas.
// Ce timer relit périodiquement les latences et déclenche un restartPlayback (= réallocation
// complète, comme un reload de projet) dès qu'une latence change → compensation type Ableton.
struct OBJLatencyWatcher : public juce::Timer {
    std::function<void()> onTick;
    void timerCallback() override { if (onTick) onTick(); }
};

// Veilleur du device audio : un second écouteur sur LE MÊME ChangeBroadcaster que
// te::DeviceManager (device ouvert/fermé/redémarré, taux ou buffer changés, liste de devices
// changée — @see plan_titlebar_audio_device.md §1). changeListenerCallback tourne déjà sur le
// message thread (= le thread principal sur macOS) : pas de dispatch_async ici.
// Défini plus bas (MARK « Workgroup audio ») ; déclaré ici pour le veilleur ci-dessous.
@interface OBJEngineCore ()
- (void)rebindAudioWorkgroupIfDeviceChanged;
- (void)syncInputMonitors;       // @see "Input monitoring"
- (BOOL)isLiveInputFirst:(NSInteger)first count:(NSInteger)count;     // @see "Input monitoring"
- (void)stopRecordingIfActive;   // @see "Recording"
- (void)stopRecordingIfCardChanged;   // @see "Recording"
- (void)checkCardPresence;           // @see "The input card is gone"
- (void)midiDevicesChanged;      // @see "MIDI inputs"
- (void)drainControlMidi;        // @see "Control mapping — MIDI"
- (void)syncMidiZoneMonitors;    // @see "MIDI inputs"
- (void)syncMidiInputMonitors;   // @see "Input chains"
- (void)syncGroupMonitors;       // @see "Group monitoring"
- (void)stripHiddenTracksFromRenderCopy:(juce::ValueTree&)state;   // @see "Input chains"
@end

// Peak meter on the card's INPUTS (recording work, increment 1): a second juce::AudioIODeviceCallback
// beside Tracktion's DeviceManager, registered only while the inputs are open. It reads the device's
// own input buffers — what the card delivers, before any gain or routing — and keeps, per DEVICE
// channel, the linear peak since the last read (the reader clears it: -audioInputPeaksDb).
//
// Two JUCE facts it is built around:
//  - the input buffers are COMPACTED to the active channels, so `map` turns "i-th active channel"
//    back into the device's channel number (a card with inputs 1, 3, 4 open hands over 3 buffers);
//  - every callback after the first is given an UNCLEARED scratch buffer as its output, and
//    AudioDeviceManager ADDS that buffer to the real output: a meter that left it alone would put
//    garbage into the speakers. It clears its outputs every block.
struct OBJInputMeter : public juce::AudioIODeviceCallback {
    static constexpr int kMax = 64;
    std::array<std::atomic<float>, kMax> peak;
    // A SEPARATE accumulator for the picture of a take being recorded (L11): reading it clears only itself, so it never
    // steals the peaks the Inputs tab's meters read from `peak`.
    std::array<std::atomic<float>, kMax> recPeak;
    std::array<int, kMax>                map {};
    std::atomic<int>                     numActive { 0 };
    std::atomic<int>                     numDeviceChannels { 0 };

    OBJInputMeter() { for (auto& p : peak) p.store(0.0f); for (auto& p : recPeak) p.store(0.0f); }

    void audioDeviceAboutToStart(juce::AudioIODevice* d) override {
        int n = 0;
        const auto act = d->getActiveInputChannels();
        for (int c = act.findNextSetBit(0); c >= 0 && n < kMax; c = act.findNextSetBit(c + 1))
            if (c < kMax) map[(size_t) n++] = c;
        numActive.store(n);
        numDeviceChannels.store(std::min(kMax, objInputWindowCount(*d)));
        for (auto& p : peak) p.store(0.0f);
        for (auto& p : recPeak) p.store(0.0f);
    }

    void audioDeviceStopped() override {}

    void audioDeviceIOCallbackWithContext(const float* const* in, int nIn, float* const* out, int nOut,
                                          int numSamples, const juce::AudioIODeviceCallbackContext&) override {
        for (int c = 0; c < nOut; ++c)
            if (out[c] != nullptr) juce::FloatVectorOperations::clear(out[c], numSamples);
        const int n = std::min(nIn, numActive.load(std::memory_order_relaxed));
        for (int i = 0; i < n; ++i) {
            if (in[i] == nullptr) continue;
            const auto r = juce::FloatVectorOperations::findMinAndMax(in[i], numSamples);
            const float m = std::max(std::abs(r.getStart()), std::abs(r.getEnd()));
            auto& p = peak[(size_t) map[(size_t) i]];
            if (m > p.load(std::memory_order_relaxed)) p.store(m, std::memory_order_relaxed);
            auto& rp = recPeak[(size_t) map[(size_t) i]];
            if (m > rp.load(std::memory_order_relaxed)) rp.store(m, std::memory_order_relaxed);
        }
    }
};

// Listens to the transport while inputs record: collects the clip Tracktion makes for each recorded file
// (on the hidden input track) and says when the recording stopped. The clips are read and removed by
// -finishRecording, once the stop call has returned (never from inside Tracktion's own callback).
// [REC] trace (permanent, quiet: a handful of lines per take): milliseconds since the press of the record
// button (`-startRecordingInputs:`), so that a take cut short by the engine can be read in the log.
static std::atomic<int64_t> gRecPressNs { 0 };
static void objRecMarkPress() {
    gRecPressNs.store(std::chrono::duration_cast<std::chrono::nanoseconds>(
                          std::chrono::steady_clock::now().time_since_epoch()).count());
}
static double objRecMs() {
    const int64_t now = std::chrono::duration_cast<std::chrono::nanoseconds>(
                            std::chrono::steady_clock::now().time_since_epoch()).count();
    return (double) (now - gRecPressNs.load()) / 1.0e6;
}

struct OBJRecordListener : public te::TransportControl::Listener {
    struct Capture {
        te::EditItemID target;
        te::Clip::Ptr  clip;
        juce::File     file;
        double         origin = 0.0;     // timeline instant of the file's first sample
    };
    std::vector<Capture> captures;
    /// The targets that ended with no clip: Tracktion makes none for a MIDI input that received nothing.
    std::vector<te::EditItemID> empties;
    /// Where the recording clock was when the first target ended, seconds (negative: no clock).
    double clockAtEnd = -1.0;
    std::function<void()> onStopped;
    te::Edit* edit = nullptr;            // for the trace only

    bool transportRecording() const { return edit != nullptr && edit->getTransport().isRecording(); }
    double transportPosition() const { return edit != nullptr ? edit->getTransport().getPosition().inSeconds() : 0.0; }

    void recordingAboutToStart(te::InputDeviceInstance&, te::EditItemID target) override {
        NSLog(@"[REC] +%.1f ms aboutToStart target=%llu transport.isRecording=%d pos=%.3f",
              objRecMs(), (unsigned long long) target.getRawID(), (int) transportRecording(), transportPosition());
    }
    void recordingAboutToStop(te::InputDeviceInstance&, te::EditItemID target) override {
        if (clockAtEnd < 0.0 && edit != nullptr)
            if (auto* epc = edit->getCurrentPlaybackContext(); epc != nullptr && epc->isRecordClockActive())
                clockAtEnd = epc->getUnloopedPosition().inSeconds();
        NSLog(@"[REC] +%.1f ms aboutToStop target=%llu transport.isRecording=%d pos=%.3f",
              objRecMs(), (unsigned long long) target.getRawID(), (int) transportRecording(), transportPosition());
    }
    void recordingFinished(te::InputDeviceInstance&, te::EditItemID target,
                           const juce::ReferenceCountedArray<te::Clip>& clips) override {
        int n = 0;
        if (clips.isEmpty()) empties.push_back(target);
        for (auto* c : clips) {
            // A MIDI take: the clip holds the notes, -finishRecording reads them before it goes.
            if (auto* mc = dynamic_cast<te::MidiClip*>(c)) {
                captures.push_back({ target, te::Clip::Ptr(c), juce::File(), mc->getPosition().getStart().inSeconds() });
                continue;
            }
            auto* wc = dynamic_cast<te::WaveAudioClip*>(c);
            if (wc == nullptr) continue;
            const auto pos = wc->getPosition();
            captures.push_back({ target, te::Clip::Ptr(c), wc->getOriginalFile(),
                                 (pos.time.getStart() - pos.offset).inSeconds() });
            ++n;
            NSLog(@"[REC] +%.1f ms finished target=%llu clip=%.1f ms (%.0f samples) origin=%.4f transport.isRecording=%d pos=%.3f",
                  objRecMs(), (unsigned long long) target.getRawID(),
                  pos.getLength().inSeconds() * 1000.0, pos.getLength().inSeconds() * (edit != nullptr ? edit->engine.getDeviceManager().getSampleRate() : 0.0),
                  (pos.time.getStart() - pos.offset).inSeconds(), (int) transportRecording(), transportPosition());
        }
        if (n == 0)
            NSLog(@"[REC] +%.1f ms finished target=%llu NO CLIP transport.isRecording=%d pos=%.3f",
                  objRecMs(), (unsigned long long) target.getRawID(), (int) transportRecording(), transportPosition());
    }
    void recordingStopped(te::SyncPoint, bool discard) override {
        NSLog(@"[REC] +%.1f ms stopped discard=%d transport.isRecording=%d pos=%.3f",
              objRecMs(), (int) discard, (int) transportRecording(), transportPosition());
        if (onStopped) onStopped();
    }
};

// A MIDI zone's hidden track while it is armed: the track the device is targeted at, to capture the take
// (@see -setMidiZones:). Nothing sounds on it: the zone's instrument lives on the group's own container
// (@see -setInstrument:forObjectID:stateXML:), so arming is not hearing.
struct OBJMidiZoneTrack {
    te::EditItemID    track;
    std::string       deviceID;
};

// What a monitored group plays live (@see -setMonitoredGroups:): a MIDI device id, or an audio input (first channel, count).
struct OBJGroupMonitorSource {
    std::string         midiDevice;
    std::pair<int, int> audio { 0, 0 };
};

// A MIDI INPUT host's hidden track (plan_groupes_midi.md, E8): the track the device is targeted at while the input is
// heard, with the host's instrument on its plugin list (the instrument itself is in `_instrumentMap[host]`).
struct OBJMidiInputTrack {
    te::EditItemID    track;
    std::string       deviceID;
};

// A note event kept for the red block of a recording in progress (L11, docs/plan_retours_2026-11-04.md).
struct OBJLiveMidiEvent {
    uint8_t pitch    = 0;
    uint8_t velocity = 0;
    bool    on       = false;
    double  ms       = 0.0;      // juce::Time::getMillisecondCounterHiRes() when it arrived
};

// The loudest note-on velocity on a MIDI input since the last read. The device is held so that the keyboard
// state this listens to outlives the listener.
//
// While a recording is under way (`capturing`) it also keeps the note events, for the picture of the take being
// made — a fixed ring of 1024, emptied by `drain` on the main thread. The listener runs on whatever thread delivered
// the message (CoreMIDI's, the main thread for the computer keyboard, several for "All MIDI Ins"): it never blocks —
// the lock is only TRIED, and an event that finds it busy or the ring full is dropped (a picture, not the recording,
// which Tracktion makes by its own road). Nothing is allocated here.
struct OBJMidiActivity : public juce::MidiKeyboardState::Listener {
    static constexpr size_t kLiveRing = 1024;

    std::shared_ptr<te::MidiInputDevice> device;
    std::atomic<int> peak { 0 };
    std::atomic<bool> capturing { false };
    juce::SpinLock lock;                                  // guards `ring` and `ringCount`
    std::array<OBJLiveMidiEvent, kLiveRing> ring {};
    size_t ringCount = 0;

    explicit OBJMidiActivity(std::shared_ptr<te::MidiInputDevice> d) : device(std::move(d)) {
        device->keyboardState.addListener(this);
    }
    ~OBJMidiActivity() override { device->keyboardState.removeListener(this); }

    void push(int pitch, int velocity, bool on) {
        if (!capturing.load(std::memory_order_relaxed)) return;
        const juce::SpinLock::ScopedTryLockType guard(lock);
        if (!guard.isLocked() || ringCount >= kLiveRing) return;
        ring[ringCount++] = { (uint8_t) juce::jlimit(0, 127, pitch), (uint8_t) juce::jlimit(0, 127, velocity), on,
                              juce::Time::getMillisecondCounterHiRes() };
    }

    // Main thread: the events since the last drain, oldest first.
    void drain(std::vector<OBJLiveMidiEvent>& out) {
        const juce::SpinLock::ScopedLockType guard(lock);
        out.assign(ring.begin(), ring.begin() + (std::ptrdiff_t) ringCount);
        ringCount = 0;
    }

    // Main thread: starts (or stops) keeping events; either way the ring starts empty.
    void setCapturing(bool on) {
        {
            const juce::SpinLock::ScopedLockType guard(lock);
            ringCount = 0;
        }
        capturing.store(on, std::memory_order_relaxed);
    }

    void handleNoteOn(juce::MidiKeyboardState*, int, int note, float velocity) override {
        const int v = std::max(1, (int) std::lround(velocity * 127.0f));
        int cur = peak.load();
        while (v > cur && !peak.compare_exchange_weak(cur, v)) {}
        push(note, v, true);
    }
    void handleNoteOff(juce::MidiKeyboardState*, int, int note, float velocity) override {
        push(note, (int) std::lround(velocity * 127.0f), false);
    }
};

// Tells the engine the list of MIDI devices changed (plugged, unplugged, enabled): the device manager
// broadcasts it from the message thread (@see -midiDevicesChanged).
struct OBJMidiDevicesWatcher : public juce::ChangeListener {
    __unsafe_unretained OBJEngineCore* owner = nil;
    void changeListenerCallback(juce::ChangeBroadcaster*) override { [owner midiDevicesChanged]; }
};

// The engine's door for the control mapping (patch 0052): tracktion calls `consumeIncoming` on the thread that delivers
// each MIDI message (CoreMIDI's, the injecting thread of the virtual device), before anything else sees it. All the
// rules live in objctl::FilterCore; this only turns a juce message into plain numbers, leaves out the two devices that
// are never a source ("All MIDI Ins", a mirror; the computer keyboard, which has its own road), and asks the main
// thread for a drain when the queue goes from empty to not. It never blocks and, once a device has been seen, never
// allocates — apart from the block of that one `dispatch_async`.
struct OBJControlMidiFilter : public te::MidiInputMessageFilter {
    objctl::FilterCore core;
    __unsafe_unretained OBJEngineCore* owner = nil;

    static uint64_t nowNs() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }   // ProcessInfo.systemUptime's clock

    /// The part of `consumeIncoming` that does not need a tracktion device (the test hook of
    /// `-sendVirtualMidiEvents:` uses neither).
    bool consume(const juce::String& deviceID, const juce::String& deviceName, const juce::MidiMessage& m) noexcept {
        if (deviceID == "all_midi_in" || deviceName == kOBJComputerKeyboardMidiName) { core.noteIgnored(); return false; }
        objctl::Kind kind = objctl::Kind::other;
        int number = 0, value = 0;
        if (m.isController())      { kind = objctl::Kind::cc;      number = m.getControllerNumber(); value = m.getControllerValue(); }
        else if (m.isNoteOn())     { kind = objctl::Kind::noteOn;  number = m.getNoteNumber();       value = m.getVelocity(); }
        else if (m.isNoteOff())    { kind = objctl::Kind::noteOff; number = m.getNoteNumber(); }   // includes a note-on of velocity 0
        bool needWake = false;
        const auto verdict = core.decide(std::string_view(deviceID.toRawUTF8(), deviceID.getNumBytesAsUTF8()), kind,
                                         m.getChannel(), number, value, nowNs(), needWake);
        if (needWake) {
            __unsafe_unretained OBJEngineCore* me = owner;
            dispatch_async(dispatch_get_main_queue(), ^{ [me drainControlMidi]; });
        }
        return verdict == objctl::Verdict::consumed;
    }

    bool consumeIncoming(te::MidiInputDevice& dev, const juce::MidiMessage& m) noexcept override {
        return consume(dev.getDeviceID(), dev.getName(), m);
    }
};

struct OBJDeviceChangeWatcher : public juce::ChangeListener {
    __unsafe_unretained OBJEngineCore* owner = nil;   // même convention que les autres veilleurs
    void changeListenerCallback(juce::ChangeBroadcaster*) override {
        jassert(juce::MessageManager::existsAndIsCurrentThread());
        // AVANT de prévenir l'interface : un workgroup périmé (autre carte, autre buffer) doit être
        // remplacé tant que le transport est à l'arrêt, sans quoi les workers resteraient attachés
        // à l'ancien. @see -rebindAudioWorkgroupIfDeviceChanged.
        [owner rebindAudioWorkgroupIfDeviceChanged];
        // A recording does not survive its CARD changing under it (another device, rate, buffer or channels):
        // it ends cleanly, the files are kept. A broadcast that changes nothing about the card (a device list
        // or a MIDI list that moved, a start/stop of the same device) leaves it alone.
        [owner stopRecordingIfCardChanged];
        // A card the inputs depend on may be gone (judged by UID, once the list is stable).
        [owner checkCardPresence];
        // An input that closed or vanished with the change stops being monitored; the others are
        // re-attached to their hidden track (the engine rebuilt its devices).
        [owner syncInputMonitors];
        if (owner.onAudioDeviceChanged) owner.onAudioDeviceChanged();
    }
};

/// What the Bluetooth state machine listens to while it waits for the system to calm down: the audio device
/// manager's own change broadcasts (the device list, the open device) and CoreAudio's own properties —
/// the device list, and the rate and channel layout of the cards involved. Main thread, both ways.
struct OBJInputCardWatch : public juce::ChangeListener {
    juce::AudioDeviceManager&  dm;
    std::function<void()>      onChange;
    struct Registered { AudioObjectID object; AudioObjectPropertyAddress address; AudioObjectPropertyListenerBlock block; };
    std::vector<Registered>    registered;

    OBJInputCardWatch(juce::AudioDeviceManager& manager, const std::vector<AudioObjectID>& devices, std::function<void()> fn)
        : dm(manager), onChange(std::move(fn))
    {
        dm.addChangeListener(this);
        add(kAudioObjectSystemObject, { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain });
        for (AudioObjectID d : devices) {
            if (d == kAudioObjectUnknown) continue;
            add(d, { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain });
            add(d, { kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain });
            add(d, { kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain });
        }
    }
    ~OBJInputCardWatch() override
    {
        dm.removeChangeListener(this);
        for (auto& r : registered) {
            AudioObjectRemovePropertyListenerBlock(r.object, &r.address, dispatch_get_main_queue(), r.block);
            Block_release(r.block);          // this file is MRC: the block was copied to the heap by `add`
        }
    }
    void add(AudioObjectID object, AudioObjectPropertyAddress address)
    {
        std::function<void()>* fn = &onChange;
        AudioObjectPropertyListenerBlock block = Block_copy(^(UInt32, const AudioObjectPropertyAddress*) { if (*fn) (*fn)(); });
        if (AudioObjectAddPropertyListenerBlock(object, &address, dispatch_get_main_queue(), block) == noErr)
            registered.push_back({ object, address, block });
        else
            Block_release(block);
    }
    void changeListenerCallback(juce::ChangeBroadcaster*) override { if (onChange) onChange(); }
};

// Timer générique à callback (même patron que OBJLatencyWatcher ci-dessus).
struct OBJCallbackTimer : public juce::Timer {
    std::function<void()> onTick;
    void timerCallback() override { if (onTick) onTick(); }
};

// Un plugin externe créé depuis un état sauvé, dont il faut vérifier — et au besoin ré-affirmer —
// l'état une fois l'instance réellement préparée. Voir -schedulePluginStateReassert:fromTree:.
struct OBJPendingStateReassert {
    te::Plugin::Ptr   plugin;
    juce::ValueTree   savedTree;
    juce::MemoryBlock desired;      // chunk binaire attendu (décodé de savedTree)
    juce::String      name;         // pour les logs (l'instance peut disparaître entre-temps)
    int               ticks = 0;
    // Ré-affirmation d'un CHANGEMENT DE LARGEUR (setChannelLayoutVariant:) : `desired` est l'état d'AVANT
    // le changement, ce qui devient FAUX dès qu'une main (éditeur du plugin, `plugin.set_param`) règle un
    // paramètre dans l'intervalle — la ré-appliquer l'écraserait (un réglage fait juste après l'insertion
    // d'un plugin sautait). Une retouche constatée (`*touched`, posée par `touchMirror`) ANNULE donc la
    // ré-affirmation. nullptr pour les ré-affirmations du chargement / de l'annulation, qui n'ont pas
    // cette difficulté (leur état voulu est la vérité du modèle).
    std::shared_ptr<bool>             touched;
    std::shared_ptr<OBJParamMirror>   touchMirror;
};

static constexpr int kObjStateReassertIntervalMs = 250;
static constexpr int kObjStateReassertMaxTicks   = 40;   // ~10 s avant abandon

// CONSIGNE DE PLUGINS.
//
// Beaucoup de gestes retirent un objet du moteur pour le réajouter aussitôt, identique :
// emballer un clip MIDI dans un groupe pour en faire un objet consolidé, matérialiser puis
// refermer une session d'édition, couper/coller, défaire. Chaque aller-retour DÉTRUISAIT les
// plugins de l'objet et les recréait — soit, pour un AU, un chargement complet sur le thread
// principal : 2,4 s mesurées pour un UADx Opal, à chaque geste.
//
// Rien à réécrire côté moteur pour l'éviter : `PluginList::insertPlugin(ValueTree)` passe par
// `PluginCache::getOrCreatePluginFor`, qui rend le plugin DÉJÀ VIVANT dont c'est le state
// (comparaison d'identité de ValueTree) ; et le cache ne libère un plugin que lorsque plus
// personne d'autre ne le tient (`getReferenceCount() == 1`). Il suffit donc de garder un `Ptr`
// le temps de l'aller-retour pour que le même objet — et son instance AU chargée — revienne.
// C'est exactement le principe de `moveClipToOwner` pour les clips, appliqué aux plugins.
//
// Ce qu'on ne peut PAS servir depuis la consigne : une vraie duplication (deux exemplaires
// simultanés = deux instances, c'est de la physique) et le clone de rendu (autre Edit, autre
// graphe). La consigne ne sert qu'un plugin RETIRÉ, une seule fois, à l'identique.
struct OBJParkedPlugin {
    te::Plugin::Ptr   plugin;
    std::string       typeKey;      // desc.createIdentifierString()
    juce::MemoryBlock state;        // chunk au moment du parking — l'identité fonctionnelle
    double            deadlineMs;
    std::string       holdTag;      // onglet inactif qui le retient (sans échéance) ; vide sinon
};

// VU PAR PLUGIN (carte du synoptique) : un Client de mesure branché sur le `objOutputMeasurer` du
// plugin lui-même (patch moteur 0042) — AUCUN nœud de plus dans le graphe, AUCUNE reconstruction :
// le plugin mesure sa sortie en fin de PluginNode::process quand son drapeau est levé.
//
// Le plugin n'est tenu que par une référence FAIBLE : l'enregistrement ne doit jamais prolonger la
// vie d'un plugin (un AU garde sa mémoire et son éditeur), ni jamais en lire un détruit. Détruire
// l'enregistrement retire le Client de la mesure du plugin s'il vit encore (sinon le fil audio
// garderait un pointeur sur un Client libéré) ; s'il est mort, sa mesure est partie avec lui.
struct OBJPluginMeter {
    te::SafeSelectable<te::Plugin>              plugin;
    std::unique_ptr<te::LevelMeasurer::Client>  client;
    double                                      lastReadMs = 0.0;   // cache de lecture (15 ms)
    float                                       lastValue  = 0.0f;

    OBJPluginMeter() = default;
    OBJPluginMeter (OBJPluginMeter&&) = default;
    OBJPluginMeter& operator= (OBJPluginMeter&&) = default;
    ~OBJPluginMeter() { detach(); }

    void detach() {
        if (client)
            if (auto* p = plugin.get())
                p->objOutputMeasurer.removeClient (*client);
        client.reset();
    }
};

// Au-delà, l'instance est relâchée : un AU consigné garde sa mémoire et ses ressources, on ne
// le garde donc que le temps d'un aller-retour, pas d'une session.
static constexpr double kObjPluginParkingTtlMs   = 20000.0;
static constexpr int    kObjPluginParkingSweepMs = 2000;

// Lit l'état binaire courant d'une instance, en suspendant le traitement le temps de la lecture
// (même précaution que ExternalPlugin::flushPluginStateToValueTree). Un résultat VIDE signifie que
// le plugin refuse de rendre son état — pour un AU, typiquement parce qu'il n'est pas initialisé.
static juce::MemoryBlock objReadInstanceState(juce::AudioPluginInstance& pi) {
    juce::MemoryBlock mb;
    pi.suspendProcessing(true);
    pi.getStateInformation(mb);
    pi.suspendProcessing(false);
    return mb;
}

// Chunk attendu, décodé de la propriété `state` d'une PLUGIN ValueTree. Vide si elle est absente
// (plugin neuf, ou built-in qui n'a pas d'état binaire) → rien à ré-affirmer.
static juce::MemoryBlock objDesiredStateFromTree(const juce::ValueTree& tree) {
    juce::MemoryBlock mb;
    juce::String encoded = tree.getProperty(juce::Identifier("state")).toString();
    if (encoded.isNotEmpty()) mb.fromBase64Encoding(encoded);
    return mb;
}

// Identifie un MODÈLE de plugin, pas une instance : « cet AU-là ne converge jamais » est une
// propriété du plugin, pas de l'exemplaire qu'on tient. @see forcePluginStatesForRenderClone:.
static std::string objPluginTypeKey(te::ExternalPlugin& ext) {
    return ext.desc.createIdentifierString().toStdString();
}

// Signature de MODÈLE lue sur une PLUGIN ValueTree — `filename` + `uniqueId`, les deux propriétés
// qu'écrit `ExternalPlugin::create` depuis la description. On la lit sur l'ARBRE et non sur la
// description résolue pour que les deux côtés de l'appariement de consigne se comparent sur la
// même source. @see OBJParkedPlugin.
static std::string objPluginTreeTypeKey(const juce::ValueTree& pluginTree) {
    juce::String sig = pluginTree.getProperty(juce::Identifier("filename")).toString()
                     + "|" + pluginTree.getProperty(juce::Identifier("uniqueId")).toString();
    return sig.toStdString();
}

// Vrai si ce plugin peut être flushé sans risque. `flushPluginStateToValueTree` sur un plugin
// externe qui ne rend pas son état écrit 0 octet → Tracktion fait alors `state.removeProperty` et
// EFFACE l'état sauvé. Ne jamais flusher dans ce cas.
static bool objCanFlushPluginState(te::Plugin& p) {
    auto* ext = dynamic_cast<te::ExternalPlugin*>(&p);
    if (!ext) return true;                       // built-in : pas d'état binaire, rien à perdre
    auto* pi = ext->getAudioPluginInstance();
    return pi != nullptr && objReadInstanceState(*pi).getSize() > 0;
}

// Tous les plugins de l'Edit, CONTENU DES CONTAINERS COMPRIS. `te::getAllPlugins` s'arrête aux
// clips DIRECTS d'une piste : sur ce modèle, où tout objet groupé est un clip imbriqué et où
// l'instrument d'un objet MIDI vit sur son ContainerClip, ça laisse dehors exactement les
// plugins qu'un bake doit emporter — ceux du contenu du groupe qu'on rend.
// Une liste ne montre pas non plus ce que ses plugins PORTENT : les branches d'un bloc parallèle et
// la chaîne propre d'un envoi. @see objAllPluginsDeep.
static void objCollectContainedPlugins(te::ClipOwner& owner, te::Plugin::Array& out) {
    for (auto* c : owner.getClips()) {
        if (!c) continue;
        if (auto* pl = c->getPluginList())
            for (auto* p : *pl)
                out.addIfNotAlreadyThere(p);
        // Descente sur ClipOwner (et non ContainerClip) : même idiome que
        // `getClipsOfTypeRecursive`, seul type concerné aujourd'hui mais pas forcément demain.
        if (auto* sub = dynamic_cast<te::ClipOwner*>(c))
            objCollectContainedPlugins(*sub, out);
    }
}

static te::Plugin::Array objAllPluginsDeep(te::Edit& edit) {
    te::Plugin::Array list = te::getAllPlugins(edit, false);
    for (auto* t : te::getAllTracks(edit))
        for (auto* cc : te::getTrackItemsOfType<te::ContainerClip>(*t))
            objCollectContainedPlugins(*cc, list);
    // Sans cette descente, un plugin en branche parallèle (ou dans un envoi) partait au rendu sans ses
    // trims, et avec son dernier état sérialisé au lieu du réglage en cours. La liste s'allonge pendant
    // le parcours : c'est ce qui suit les blocs imbriqués.
    for (int i = 0; i < list.size(); ++i) {
        auto* p = list.getObjectPointer(i);
        auto carry = [&list](te::PluginList* pl) {
            if (pl) for (auto* q : *pl) list.addIfNotAlreadyThere(q);
        };
        if (auto* block = dynamic_cast<te::ObjParallelBlockPlugin*>(p))
            for (auto* branch : block->getParallelBranches()) carry(branch);
        else if (auto* send = dynamic_cast<te::ObjBridgeSendPlugin*>(p))
            carry(send->getChainList());
    }
    return list;
}

// ARA et rendus (docs/ara_melodyne_plan.md, étape 7).
//
// Un CLONE de rendu naît de `_edit->state.createCopy()`. Or l'état d'une source ARA ne vit PAS dans
// cet arbre : les retouches sont dans l'instance Melodyne du clip, et l'enfant ARADOCUMENT de l'Edit
// ne porte qu'un état périmé (écrit à la sauvegarde seulement). Sans cette étape, le clone relirait
// le fichier sans retouche. On capture donc l'archive de chaque proxy ARA VIVANT et on l'écrit sur
// le clip HOMOLOGUE de la copie (mêmes propriétés que `captureARAStateToValueTree` : `setupARA` du
// clone les relit et les rend à son plugin), puis on retire ARADOCUMENT de la copie : une seule
// source de vérité, les archives par clip.
//
// `allowed` (rendu ciblé / bake) : un clip ARA HORS de l'ensemble n'est de toute façon pas rendu ;
// on le repasse en lecture fichier dans la copie plutôt que d'instancier un Melodyne pour rien
// (et, sans description, `setupARA` irait chercher le plugin ARA par défaut).
// Retourne le nombre d'archives estampillées.
static juce::ValueTree objFindClipState(const juce::ValueTree& root, te::EditItemID id) {
    if (te::Clip::isClipState(root) && te::EditItemID::fromID(root) == id) return root;
    for (int i = 0; i < root.getNumChildren(); ++i) {
        auto found = objFindClipState(root.getChild(i), id);
        if (found.isValid()) return found;
    }
    return {};
}

template <typename ClipMap>
static int objStampARAArchives(const ClipMap& clips, juce::ValueTree& stateCopy,
                               const std::set<te::EditItemID>* allowed, int* demoted = nullptr) {
    int stamped = 0;
    for (auto& kv : clips) {
        te::WaveAudioClip* clip = kv.second.get();
        if (!clip || !clip->isUsingARA()) continue;
        auto cs = objFindClipState(stateCopy, clip->itemID);
        if (!cs.isValid()) continue;

        if (allowed && allowed->count(clip->itemID) == 0) {
            cs.setProperty(te::IDs::elastiqueMode,
                           juce::VariantConverter<te::TimeStretcher::Mode>::toVar(te::TimeStretcher::disabled), nullptr);
            cs.removeProperty(te::IDs::araPluginDescription, nullptr);
            if (demoted) ++*demoted;
            continue;
        }
        auto proxy = clip->getARAProxy();
        if (!proxy || !proxy->isValid()) continue;
        juce::MemoryBlock block = proxy->storeARAArchiveForCopy();
        if (block.getSize() == 0) continue;
        cs.setProperty(te::IDs::araArchive, block.toBase64Encoding(), nullptr);
        cs.setProperty(te::IDs::araArchiveSourceID, proxy->getAudioSourcePersistentID(), nullptr);
        cs.setProperty(te::IDs::araArchiveModID, proxy->getAudioModificationPersistentID(), nullptr);
        cs.setProperty(te::IDs::araDocumentArchiveID, proxy->getDocumentArchiveID(), nullptr);
        ++stamped;
    }
    for (int i = stateCopy.getNumChildren(); --i >= 0;)
        if (stateCopy.getChild(i).hasType(te::IDs::ARADOCUMENT)) stateCopy.removeChild(i, nullptr);
    return stamped;
}

// DIAGNOSTIC PERF : seuls les plugins EXTERNES coûtent à l'instanciation — un AU se charge,
// s'initialise et restaure son chunk, là où un plugin interne n'est qu'un objet C++. Le second
// nombre est celui qui compte vraiment : combien ont une INSTANCE, c'est-à-dire combien ont
// réellement été chargés une fois le filtre passé. @see OBJRenderPluginFilter.
struct OBJExternalPluginCount { int declared = 0; int loaded = 0; };

static OBJExternalPluginCount objCountExternalPlugins(te::Edit& edit) {
    OBJExternalPluginCount c;
    std::set<te::EditItemID> seen;   // objAllPluginsDeep liste certains plugins deux fois (mesuré)
    for (auto* p : objAllPluginsDeep(edit))
        if (auto* ext = dynamic_cast<te::ExternalPlugin*>(p)) {
            if (!seen.insert(ext->itemID).second) continue;
            ++c.declared;
            if (ext->getAudioPluginInstance() != nullptr) ++c.loaded;
        }
    return c;
}

// Compartiment d'ordonnancement : la ressource que la politique du pool alloue à un objet
// top-level. Le STEM (chaîne vide = Main) dit dans quel FolderTrack submix la piste doit
// vivre ; la LANE ne sert qu'à répartir le travail sur plusieurs pistes, donc plusieurs
// threads. @see « Pool de pistes ».
struct OBJTrackSlot {
    std::string stemKey;
    int lane = 0;
    // The audio bridge's rank (docs/plan_sidechain.md §5.5): a unit that reads a key written by
    // another runs in a pool track of a HIGHER rank. 0 = every session without a route.
    int rank = 0;
};

// Une piste du pool, avec le compartiment qu'elle sert. Un vecteur (et non deux tables) :
// les deux sens de lecture sont utiles — trouver la piste d'un compartiment, et retrouver le
// compartiment d'une piste quand un objet change de stem sans changer de lane. Il y a autant
// d'entrées que de compartiments OCCUPÉS, soit quelques dizaines au plus.
struct OBJPoolTrack {
    std::string stemKey;
    int lane = 0;
    te::AudioTrack* track = nullptr;
    int rank = 0;
};

// Résultat de `renderChainForKey:` — deux listes qu'il ne faut surtout pas confondre.
// Réglages du fichier écrit par un rendu de piste. Défauts = ceux des bakes (consolidé, aperçu) :
// wave 32 bits flottant à la fréquence de la carte, avec la marge de fin que demandent les queues
// d'effets. `strictRange` (le rendu « juste l'objet ») écrit la plage demandée à l'échantillon
// près, à la fréquence et à la profondeur demandées. @see renderObjectAloneToFileAsync:
struct OBJRenderFileSpec {
    double sampleRate  = 0.0;     // 0 = fréquence de la carte
    int    bitDepth    = 32;
    bool   strictRange = false;   // pas de endAllowance
};

// Un fader du CONTENU à forcer sur le clone d'un rendu « contenu consolidé » : ses valeurs sont
// celles du MODÈLE (volume, pan, mute propre de l'objet, courbe de gain), jamais l'état d'écoute
// du graphe vivant — mute de stem, solo ailleurs, ni la courbe de gain que le solo écarte
// (`engineCurvePoints`). Repéré sur le graphe vivant (clip porteur + identifiant du fader), retrouvé
// sur le clone par ces identifiants, que la copie de l'arbre conserve.
struct OBJForcedFader {
    struct Point { double t; float v; float c; };
    te::EditItemID     clipID;
    te::EditItemID     faderID;
    float              gainDb = 0.0f;
    float              pan    = 0.0f;
    bool               muted  = false;
    std::vector<Point> gainCurve;   // temps EDIT, tri croissant ; ignorée si `muted`
    // Un clip MIDI VIDE (sans instrument propre) n'est pas coupé par son fader mais par le mute
    // NATIF du te::MidiClip (E3 du plan groupes MIDI) : sur le clone aussi, c'est la valeur du
    // MODÈLE, jamais le mute vivant que le solo / un mute de stem composent.
    bool               hasMidiMute = false;
    bool               midiMuted   = false;
    te::EditItemID     midiClipID;
};

// Mode « contenu consolidé » d'un rendu d'objet (@see renderConsolidateContentToFileAsync:). Absent
// (`enabled` faux) = le comportement historique, bake ou « juste l'objet ». Présent : la cible n'est
// rien coupée, son étendue n'est pas ouverte, et les faders de la cible ET de tout son contenu
// sont forcés sur les valeurs du MODÈLE (`faders`).
struct OBJContentRender {
    bool  enabled = false;
    std::vector<OBJForcedFader> faders;
};

struct OBJRenderChain {
    // Liste blanche passée au renderer : la cible, TOUT son contenu, et ses containers ancêtres.
    std::vector<te::EditItemID> allowed;
    // Les ANCÊTRES seuls. Eux seuls se rendent transparents sur le clone ; le contenu, lui, EST
    // ce qu'on cuit — le toucher revenait à bypasser les FX (et l'instrument) de ce qu'on rend.
    std::vector<te::EditItemID> ancestors;
    // L'instrument de l'HÔTE de la cible : celui du premier ancêtre qui en porte un. Une cible sans instrument
    // propre (clip MIDI vide, sous-groupe) n'est jouée que par lui ; l'éteindre avec le reste de l'ancêtre
    // rendait le silence (docs/plan_groupes_midi.md, E6). Invalide si aucun ancêtre n'en porte.
    te::EditItemID hostInstrument;
};

// Ce que le clone d'un EXPORT SUR COPIE doit charger de plugins de clips. @see
// -exportLoadScopeFrom:to:livePlugins:.
struct OBJExportLoadScope {
    std::set<te::EditItemID> clips;   // clips dont les plugins se chargent (le reste est écarté)
    int    clipsTotal  = 0;           // tous les clips de l'Edit, containers et enfants compris
    double tailMargin  = 0.0;         // secondes d'avant-plage tenues pour la queue des effets
    double preRoll     = 0.0;         // secondes d'après-plage tenues (latence, pré-roll)
};

// The address of one automated parameter a controller holds over (@see `_automationOverrides`).
struct OBJAutomationOverrideRec {
    std::string uuid;
    OBJAutomationTarget target = OBJAutomationTargetVolume;
    std::string targetKey;
    std::string paramID;
};

// The trim gains (input / output / compensation, linear) a plugin carried on the LIVE graph, by plugin id.
// A render clone recreates its plugins from the tree, so it must be told them: the table is read ONCE
// (at the freeze for an export, at the clone for a bake) and never again. @see -liveTrimTable.
struct OBJTrimGains { float inGain = 1.0f, outGain = 1.0f, compGain = 1.0f; };

// What a send holds OUTSIDE the tree: its audibility gate, and the window-fade whose fades it follows when it
// taps before it. A render clone is made from the tree, so without this table its sends play through a muted
// group and ignore their object's fades. Same life as the trims (read once). @see -liveSendTable.
struct OBJSendLink { bool gated = false; te::EditItemID envelope; };

// A FROZEN export source: everything an export reads from the live Edit, taken at one instant, so that
// the clone (and the render) can be made later — even after the document was edited or replaced by
// another tab. The tree is cleaned (hidden tracks out, ARA archives stamped, curve bypass cleared) and
// is never loaded itself: each render starts from `state.createCopy()`. One plug-in load scope per
// range (a batch of regions is ONE snapshot with one range per region). @see -makeExportSnapshotForRanges:.
struct OBJExportSnapshot {
    juce::ValueTree                          state;
    std::vector<std::pair<double, double>>   ranges;           // seconds, one per render
    std::vector<OBJExportLoadScope>          scopes;           // same order as `ranges`
    std::set<te::EditItemID>                 unionClips;       // clips kept by at least one range
    bool                                     unionFiltering = false;   // false = some range loads every clip
    std::map<te::EditItemID, OBJTrimGains>   trims;
    std::map<te::EditItemID, OBJSendLink>    sends;
    // Journal only.
    int    flushedCount = 0, livePluginCount = 0;
    double flushMs = 0.0, scopeMs = 0.0, copyMs = 0.0;
};

@interface OBJEngineCore ()
- (OBJExportLoadScope)exportLoadScopeFrom:(double)startSecs to:(double)endSecs
                              livePlugins:(const te::Plugin::Array&)livePlugins;
// Export, three internal steps (the bridge's freeze / clone / render split). @see their definitions.
- (std::shared_ptr<OBJExportSnapshot>)makeExportSnapshotForRanges:(const std::vector<std::pair<double, double>>&)ranges;
- (std::unique_ptr<te::Edit>)cloneForExport:(const OBJExportSnapshot&)snap rangeIndex:(size_t)rangeIndex;
- (void)startExportRender:(std::unique_ptr<te::Edit>&)clone
                 filePath:(NSString*)filePath
                    start:(double)startSecs
                      end:(double)endSecs
               sampleRate:(double)sampleRate
                 bitDepth:(NSInteger)bitDepth
                dithering:(BOOL)dithering
                   direct:(BOOL)direct
                   tStart:(double)tStart
               completion:(void(^)(BOOL ok, NSString* _Nullable errorMessage))completion;
- (std::map<te::EditItemID, OBJTrimGains>)liveTrimTable;
- (void)installTrimProbes:(const std::map<te::EditItemID, OBJTrimGains>&)table onClone:(te::Edit&)clone;
- (std::map<te::EditItemID, OBJSendLink>)liveSendTable;
- (void)installSendLinks:(const std::map<te::EditItemID, OBJSendLink>&)table onClone:(te::Edit&)clone;
- (void)ensureMasterMeter;
// Décide, sur la fréquence que la carte ouverte tourne DÉJÀ, de l'adopter ou — seulement si elle
// est inutilisable — de la ramener à une fréquence proposée. @see la définition.
- (void)applySampleRatePolicy;
- (void)checkLatencyAndRebuild;
// Met un plugin externe fraîchement créé en file d'attente de ré-affirmation d'état. Sans effet
// pour un built-in, ou si l'arbre ne porte aucun état à restaurer.
- (void)schedulePluginStateReassert:(te::Plugin::Ptr)plugin fromTree:(juce::ValueTree)tree;
// Idem pour un changement de largeur : une retouche d'un paramètre pendant l'attente ANNULE la ré-affirmation.
- (void)schedulePluginStateReassert:(te::Plugin::Ptr)plugin fromTree:(juce::ValueTree)tree
                  cancelOnUserEdit:(BOOL)cancelOnUserEdit;
- (void)tickPluginStateReasserts;
// Idem, mais en synchrone, sur le clone d'Edit d'un rendu offline (pas le temps d'attendre).
- (void)forcePluginStatesForRenderClone:(te::Edit&)clone;
- (void)installTrimProbesOnRenderClone:(te::Edit&)clone;
- (void)attachProbeIfWanted:(const std::string&)key plugin:(const te::Plugin::Ptr&)plugin;
// Consigne de plugins : garde vivant un plugin retiré, le temps d'un aller-retour. @see
// OBJParkedPlugin pour le pourquoi et les limites.
- (void)syncPluginMeters;   // VU par plugin : aligne les enregistrements sur l'union et sur _pluginMap
- (void)parkPluginsForObjectID:(NSString*)uuid;
- (void)parkPlugin:(te::Plugin&)plugin;
- (te::Plugin::Ptr)takeParkedPluginMatching:(const juce::ValueTree&)wantedTree;
- (void)reassertWantedState:(const juce::ValueTree&)wantedTree onTakenPlugin:(te::Plugin::Ptr)plugin;
- (void)sweepPluginParking;
- (void)propagateLinkedParamFromKey:(const std::string&)pluginKey index:(int)index value:(float)value;
- (void)reportParamTouch:(const std::string&)pluginKey index:(int)index;
// Synchro d'ÉTAT au repos d'un groupe lié — voir l'implémentation (MARK « État des instances
// liées ») pour le pourquoi. Rend les clés des instances réellement écrasées.
- (NSArray<NSString*>*)syncLinkedStateFrom:(const std::string&)pluginKey force:(BOOL)force;
- (te::ExternalPlugin*)linkStateExternalForKey:(const std::string&)pluginKey;
- (void)seedLinkStateBaseline:(const std::string&)pluginKey overwrite:(BOOL)overwrite;
- (void)updateLinkStateTimer;
- (void)tickLinkedState;
- (void)linkedGestureEndedForKey:(const std::string&)pluginKey;
- (std::unique_ptr<OBJParamMirror>)makeLinkMirrorForKey:(const std::string&)pluginKey
                                                 plugin:(te::Plugin::Ptr)plugin;
// Suivi du focus de l'app pour les fenêtres d'éditeurs (cf. init).
- (void)hidePluginEditorsOnResign;
- (void)restorePluginEditorsOnActivate;
- (void)teardownPluginLink:(const std::string&)pluginKey;
// Résout la PLUGIN ValueTree (description AU/VST3 / type built-in / état sauvé) pour un
// descripteur d'inspecteur, SANS l'insérer nulle part. Tree invalide = échec de résolution.
- (juce::ValueTree)resolvedPluginTreeForInfo:(NSDictionary*)pluginInfo
                                    stateXML:(NSString* _Nullable)stateXML;
// Renumérote les EditItemID d'un arbre PLUGIN désérialisé. @see l'implémentation.
- (void)freshenItemIDsInTree:(juce::ValueTree&)tree;
// PluginList qui héberge la chaîne FX user + le fader ObjGain d'un objet. Dans ce modèle
// c'est TOUJOURS une CLIP plugin-list : clip audio → son WaveAudioClip ; groupe, aux et objet
// MIDI → leur ContainerClip (pour le MIDI, l'instrument y est en index 0).
- (te::PluginList*)userPluginListForKey:(const std::string&)key;
// Pool de pistes : politique d'allocation, piste d'un compartiment, ramassage des vides.
- (OBJTrackSlot)trackSlotForKey:(const std::string&)key lane:(int)lane;
- (te::AudioTrack*)trackForSlot:(const OBJTrackSlot&)slot;
- (OBJTrackSlot)slotOfTrack:(te::Track*)track;
// Rank of the pool track an object lives on (0 when it has none yet, or for a child of a group).
- (int)currentRankForKey:(const std::string&)key;
- (std::string)stemKeyForKey:(const std::string&)key;
- (te::ClipOwner*)clipOwnerForKey:(const std::string&)key lane:(int)lane;
- (void)pruneEmptyPoolTracks;
// Réapplique à TOUTES les pistes du folder d'un stem le routage mémorisé pour ce stem.
- (void)applyStemRouting:(const std::string&)stemKey;
// Recale l'étendue du ContainerClip d'un groupe sur ses enfants (indispensable aux perfs).
- (void)refreshContainerSpanForKey:(const std::string&)key;
- (void)refreshOwnerContainerSpanFor:(const std::string&)childKey;
- (void)installObjectChainTail:(te::PluginList&)pl
                        forKey:(const std::string&)key
                        volume:(float)volumeDb
                           pan:(float)pan
                        window:(te::TimeRange)window
                        fadeIn:(double)fadeIn
                       fadeOut:(double)fadeOut;
- (void)setWindowForKey:(const std::string&)key
                  start:(double)startSecs
                    end:(double)endSecs
                 fadeIn:(double)fadeIn
                fadeOut:(double)fadeOut;
// Mémorise (ou oublie) ce que `key` a sous le zéro de la timeline. @see _headCutMap
- (void)noteHeadCutForKey:(const std::string&)key modelStart:(double)startSecs;
- (double)headCutForKey:(const std::string&)key;
// Vrai si un groupe BORNÉ et BOUCLÉ contient `key` (à n'importe quelle profondeur). @see 0058
- (BOOL)hasLoopingAncestorForKey:(const std::string&)key;
// Rejoue la géométrie de `key` (s'il est sous le zéro) puis celle de ses descendants sous le zéro.
- (void)reapplyBelowZeroTreeForKey:(const std::string&)key includeSelf:(BOOL)includeSelf;
// Oublie tout ce que le moteur retient de l'objet (chaîne, repères, appartenance).
- (void)forgetObjectBookkeeping:(const std::string&)key;
// La fin du segment user de `key` dans sa plugin-list : fader, gain de stem, ancre du master, ou
// nullptr (fin de liste).
- (te::Plugin::Ptr)userSegmentEndAnchorForKey:(const std::string&)key in:(te::PluginList&)pl;
// Index où insérer un FX user de l'objet `key` dans sa plugin-list : devant la fin de son segment
// user (@see userSegmentEndAnchorForKey:in:), sinon en fin de liste.
- (int)userInsertIndexForKey:(const std::string&)key in:(te::PluginList&)pl;
// Le premier et le dernier plugin du segment user de `key` présents dans `pl` (l'ordre de la racine
// de la dernière compile, jetons d'envoi « dans la chaîne » compris). Nuls si le segment est vide.
- (std::pair<te::Plugin::Ptr, te::Plugin::Ptr>)userSegmentBoundsForKey:(const std::string&)key
                                                                    in:(te::PluginList&)pl;
// Vrai si ces plugins occupent déjà `pl` dans cet ordre, tous devant `anchor`.
- (BOOL)plugins:(const std::vector<std::string>&)keys
   areInOrderIn:(te::PluginList&)pl
         before:(const te::Plugin::Ptr&)anchor;
// Sonde : journalise l'ordre RÉEL d'une chaîne compilée, branches parallèles comprises.
- (void)dumpChainOrderForKey:(const std::string&)key in:(te::PluginList&)pl;
// Où chaque envoi de `key` se tient dans la liste de son émetteur. YES si quelque chose a bougé.
- (BOOL)applySendPositionsForKey:(const std::string&)key;
// Pushes `_wetOnlyKeys`' verdict for `key` onto its window-fade's dry gate. @see -setWetOnlyObjectIDs:
- (void)applyDryGateForKey:(const std::string&)key;
// The send plugin of (sender, aux): the registry's, one adopted from the list, or — `create` — a new
// one laid at the end, DISABLED and silent. `outcome`: 0 none, 1 was there, 2 new or adopted, -1 list full.
- (te::ObjBridgeSendPlugin*)bridgeSendFrom:(const std::string&)sKey toAux:(const std::string&)aKey
                                    create:(BOOL)create outcome:(NSInteger*)outcome;
// Forgets what the engine keeps of the plugins a send CARRIES, before the send leaves its list.
- (void)purgeSendChainOf:(te::Plugin*)sendPlugin;
// Helper générique de rendu offline en tâche de fond (clone d'Edit + EditRenderer async). `prepare`
// applique le bypass spécifique (fader/fenêtre/fades) sur la piste clonée détachée à la racine.
// `allowedClipIDs` restreint le rendu à ces clips (vide = toute la piste) : c'est ce qui ISOLE
// l'objet visé, y compris à l'intérieur d'un ContainerClip. @see renderChainForKey:
- (void)renderTrackToFileAsync:(te::EditItemID)trackID
                      filePath:(NSString*)filePath
                         start:(double)startSecs
                           end:(double)endSecs
                 allowedClipIDs:(const std::vector<te::EditItemID>&)allowedClipIDs
                       prepare:(std::function<void(te::Track*)>)prepare
                          desc:(NSString*)desc
                     objectKey:(const std::string&)objectKey
                      fileSpec:(OBJRenderFileSpec)fileSpec
                    completion:(void(^)(BOOL ok))completion;
// Rendu d'un objet (clip, groupe, MIDI). `keepOwnTail` laisse VIVRE la queue de chaîne de l'objet
// (fader + fenêtre/fondus) au lieu de la bypasser : c'est le rendu « juste l'objet ».
- (void)renderObjectToFileAsync:(NSString*)objectID
                       filePath:(NSString*)filePath
                          start:(double)startSecs
                            end:(double)endSecs
                           desc:(NSString*)desc
                    keepOwnTail:(BOOL)keepOwnTail
                        content:(OBJContentRender)content
                       fileSpec:(OBJRenderFileSpec)fileSpec
                     completion:(void(^)(BOOL ok))completion;
// Chaîne des clips à laisser vivre pour qu'un objet sonne : lui-même, son contenu, puis chacun
// de ses containers ancêtres jusqu'à la piste.
- (OBJRenderChain)renderChainForKey:(const std::string&)key;
@end

@implementation OBJEngineCore {
    // AVANT _engine : détruit APRÈS lui, donc après tout rendu encore en vol (le Renderer en tient
    // un pointeur brut).
    std::unique_ptr<OBJWavAudioFormat> _wavFormat;
    std::unique_ptr<juce::FlacAudioFormat> _flacFormat;   // destination `.flac` (@see objIsFlacDestination)
    std::unique_ptr<te::Engine> _engine;
    // Décision de fréquence de la carte (@see -applySampleRatePolicy, OBJSampleRatePolicy.h).
    // `_rateDecision` = OBJRateDecisionKind ; 0 (adopt) tant qu'aucune décision n'a été prise.
    int    _rateDecision;
    double _rateBeforeDecision;   // la fréquence de la carte AU MOMENT de la décision
    double _rateDecided;          // celle qu'elle a eue APRÈS (sert à repérer une décision périmée)
    OBJAudioProbe* _audioProbe;   // DIAGNOSTIC, possédé par le DeviceManager (@see OBJAudioProbe.h)
    // Workgroup audio : ce que le device offrait la dernière fois qu'on a regardé (@see
    // -rebindAudioWorkgroupIfDeviceChanged). `_wgRebindPending` = un changement a été vu pendant
    // que le transport jouait ; le contexte de lecture est recréé à l'arrêt suivant.
    juce::AudioWorkgroup _wgSeen;
    juce::String         _wgSignature;
    BOOL                 _wgRebindPending;
    std::vector<std::pair<uint64_t, std::string>> _audioProbeMarks;
    // @see beginPlaybackEdit — fenêtres retenues pendant une coupe en lecture.
    int _playbackEditDepth;
    // Cache d'état pour l'undo (audit perf, item 2) : interrupteur + compteurs du dernier instantané.
    BOOL _stateCacheDisabled;
    int  _stateCacheHits;
    int  _stateCacheMisses;
    std::unordered_map<std::string, std::array<double, 4>> _heldWindows;
    std::unique_ptr<te::Edit>   _edit;

    // UUID string → pointeurs Tracktion (valides tant que _edit est vivant)
    // POOL DE PISTES : les pistes porteuses, créées à la demande, une par compartiment
    // (stem, lane) occupé. Elles ne portent AUCUN plugin (simple support) — tout ce qui est
    // propre à un objet vit sur la plugin-list de SON clip. @see trackSlotForKey:lane:.
    //
    // N.B. il n'y a PAS de table « objet → compartiment » : la piste porteuse d'un objet se
    // déduit de son clip (objOwningTrack) et son stem du folder de cette piste. Une table de
    // plus serait une occasion de plus de désynchroniser.
    std::vector<OBJPoolTrack>                                 _poolTracks;
    // Input monitoring (@see -setAudioInputMonitor:first:count:). The inputs the hand asked to hear, and the
    // hidden track each one plays through — NOT pool tracks, so nothing that prunes or counts the pool
    // sees them. Both are keyed (first channel, channel count).
    std::set<std::pair<int, int>>                             _monitoredInputs;
    std::map<std::pair<int, int>, te::EditItemID>             _inputTrackIDs;
    // The listening level (dB) of each input, applied by `syncInputMonitors` as an ObjGain on its hidden track.
    std::map<std::pair<int, int>, float>                      _inputMonitorGains;
    // Recording: the inputs prepared to record (their hidden track exists and is targeted), the file each
    // one is writing, and the listener collecting the result. @see -startRecordingInputs:.
    std::set<std::pair<int, int>>                             _armedInputs;
    std::map<std::pair<int, int>, juce::File>                 _recordFiles;
    NSArray<NSDictionary<NSString*, NSNumber*>*>*              _lastRecordJournal;   // @see -lastRecordJournal
    std::unique_ptr<OBJRecordListener>                        _recordListener;
    bool                                                      _recordingActive;
    juce::String                                              _recordCardSignature;   // the card as it was at the press (@see -stopRecordingIfCardChanged)
    // MIDI inputs (rec3-midi): the armed zones wanted and their hidden tracks, the activity listeners, the
    // watcher of the device list, and what a recording changes on the devices (undone at its end).
    NSArray<NSDictionary*>*                                   _midiZonesWanted;
    std::map<std::string, OBJMidiZoneTrack>                   _midiZoneTracks;
    // Input chains (E8): host id -> audio input key / MIDI hidden track, and the MIDI devices heard through one.
    std::map<std::string, std::pair<int, int>>                _audioInputHosts;
    std::map<std::string, OBJMidiInputTrack>                  _midiInputTracks;
    std::set<std::string>                                     _monitoredMidiInputs;
    // The LISTENING level of a MIDI input (dB, by device id; the engine owns it, it is not saved) and the ObjGain that
    // carries it at the end of the host's hidden track (by host id) — the audio inputs' counterpart.
    std::map<std::string, float>                              _midiMonitorGains;
    std::map<std::string, te::Plugin::Ptr>                    _midiListenGain;
    std::map<std::string, std::unique_ptr<OBJMidiActivity>>   _midiActivity;
    std::unique_ptr<OBJMidiDevicesWatcher>                    _midiWatcher;
    // Group monitoring (@see -setMonitoredGroups:): the source each group plays live through its own chain.
    std::map<std::string, OBJGroupMonitorSource>              _groupMonitors;
    std::unique_ptr<OBJControlMidiFilter>                     _controlFilter;   // engine patch 0052
    std::map<std::string, double>                             _midiAdjustBeforeRecord;
    int                                                       _midiScanBeforeRecord;
    std::atomic<int>                                          _virtualMidiSent;
    std::atomic<int>                                          _virtualMidiPending;
    // objectID d'un ENFANT de groupe → groupID du container qui l'héberge. Sa présence
    // signifie « cet objet ne vit pas sur une piste du pool mais dans un ContainerClip ».
    std::unordered_map<std::string, std::string>              _childOwnerMap;
    // groupID → ContainerClip (le groupe est un CLIP posé sur une piste du pool, ou dans
    // le container de son groupe parent pour un sous-groupe).
    std::unordered_map<std::string, te::ContainerClip*>       _containerClipMap;
    // groupID → bornes AUDIBLES du groupe, telles que le modèle les pose (updateGroupWindow:).
    // C'est l'étendue donnée au ContainerClip, qui coupe alors nativement — et sans destruction —
    // ce qui déborde. Absent = groupe INFINI : là on retombe sur l'enveloppe des enfants, car
    // donner [0, 1e9] au container ruinerait la paresse du CombiningNode de la piste.
    std::unordered_map<std::string, te::TimeRange>            _groupBoundsMap;
    // groupID → bornes IN/OUT de la boucle demandée (secondes EDIT ABSOLUES, posées telles
    // quelles par updateGroupWindow: — plus de calcul d'enveloppe côté moteur, le modèle Swift
    // fait foi). Présent = boucle active avec cette plage ; absent = pas de boucle. Lu par
    // refreshContainerSpanForKey:, qui applique directement `cc->setLoopRange(...)`. Jamais posé
    // pour un aux (canLoop l'exclut côté modèle) ni consulté pour un groupe infini (pas de
    // fenêtre à dépasser). @see [[loop-item-plan]]
    std::unordered_map<std::string, te::TimeRange>            _groupLoopRangeMap;
    // objectID → durée (secondes) que l'objet a SOUS LE ZÉRO de la timeline, quand le modèle le
    // fait commencer avant lui. C'est un fait légitime du modèle : la fenêtre d'un groupe est un
    // CADRE, pas une coupe, donc croper un groupe puis le ramener à 0 laisse ses enfants — dont la
    // position est absolue — à un temps négatif, et ré-ouvrir le bord doit les rendre. Tracktion,
    // lui, ne sait pas représenter ça : `Clip::setPosition` clampe le début à 0 et GARDE la fin
    // (tracktion_Clip.cpp), sans toucher à l'offset — le clip se mettait donc à jouer le début de
    // son fichier au zéro, tout son contenu en avance d'autant, et sa queue perdue.
    //
    // La traduction est faite à l'entrée (@see updatePosition:) : le début se pose à 0 et c'est
    // l'OFFSET SOURCE qui absorbe la coupe, exactement comme un rognage du bord gauche
    // (@see WaveformShaping.retrimmedSourceOffset, même convention, reverse compris). Ce qui
    // reste ici est ce que l'offset ne dit pas — de combien la fenêtre a été raccourcie en tête —
    // et sert à poser les fondus (@see setWindowForKey:) et à rendre au modèle sa vérité
    // (@see getClipStartTimeForID:). Absent = l'objet commence à 0 ou après.
    std::unordered_map<std::string, double>                   _headCutMap;
    // objectID → dernière géométrie posée par le modèle (updatePosition: / updateGroupWindow:).
    // @see OBJPositionArgs, reapplyBelowZeroTreeForKey:
    std::unordered_map<std::string, OBJPositionArgs>          _lastPositionArgs;
    std::unordered_map<std::string, OBJGroupWindowArgs>       _lastGroupWindowArgs;
    // objectID → courbe de vitesse (patch 0055), nœuds dans le repère du MODÈLE (avant la coupe
    // de tête). Absent = vitesse fixe. @see setSpeedWarp:forID:
    std::unordered_map<std::string, std::shared_ptr<const te::ClipTimeWarp>> _speedWarpMap;
    // objectID → fondus (entrée, sortie) TELS QUE LE MODÈLE LES POSE, avant le raccourcissement
    // que peut leur valoir une tête passée sous le zéro. La fenêtre se repose à chaque
    // déplacement, et la reposer en RELISANT le fondu du plugin rendrait ce raccourcissement
    // cumulatif — puis irréversible le jour où l'objet repasse au-dessus de 0. Le modèle fait foi,
    // donc on garde ce qu'il a dit. @see setWindowForKey:
    std::unordered_map<std::string, std::pair<double, double>> _modelFadeMap;
    // objectID → fader ObjGain (volume/pan) dans sa plugin-list hôte. Repère EXPLICITE : la
    // chaîne contient d'autres ObjGain (gains de voie, sorties de bloc…), on ne peut plus « prendre le premier ».
    std::unordered_map<std::string, te::Plugin::Ptr>          _faderGainMap;
    // The automation parameters a CONTROLLER holds over (docs/plan_midi_mapping.md 2.9): key = host + target + key + paramID
    // → the address `automatableParamForObject:` resolves. A runtime state of the session, never saved and never in an
    // undo snapshot. The curve's `bypass` flag lives in the parameter's tree and does not survive a chain recompilation
    // (a NEW parameter), so every push of a curve reads this table again (@see -setAutomationCurve:…).
    std::map<std::string, OBJAutomationOverrideRec>           _automationOverrides;
    // objectID → ObjWindowFade (fenêtre + fades post-FX), en fin de chaîne hôte.
    std::unordered_map<std::string, te::Plugin::Ptr>          _windowFadeMap;
    // Objects heard ONLY through their sends (the solo of an aux they feed, @see
    // -setWetOnlyObjectIDs:): their window-fade's dry gate is shut and their post-fader sends sit
    // before it. A listening state written by the app, never an edit.
    std::unordered_set<std::string>                           _wetOnlyKeys;
    // objectID → ObjChannelMode, en TÊTE de la plugin-list d'un clip stéréo. Absent tant que le
    // mode vaut LR : le plugin n'existe que quand il a quelque chose à faire.
    // @see updateChannelMode:forID:
    std::unordered_map<std::string, te::Plugin::Ptr>          _channelModeMap;
    // auxID des ContainerClip marqués BUS D'AUX. Ils sont aussi dans _containerClipMap (ce
    // sont des containers : ils se déplacent, se dissolvent, portent une chaîne de la même
    // façon), mais ils ne jouent pas leur contenu — ils somment les envois qui les visent.
    std::unordered_set<std::string>                           _auxKeys;
    // The audio bridge (docs/plan_sidechain.md §5.8). Source key (object or stem) → its engine-only
    // tap plugin, at the end of that chain. Never a model plugin: the model does not know it.
    std::unordered_map<std::string, te::Plugin::Ptr>          _bridgeTapMap;
    // "émetteurID|auxID" → ObjBridgeSendPlugin posé en fin de chaîne de l'émetteur (patch 0039,
    // docs/plan_sends_rework.md) : les envois, tous posés par le pont. Touchés = ce que
    // la transaction courante a posé ou confirmé ; le reste est retiré au commit.
    std::unordered_map<std::string, te::Plugin::Ptr>          _bridgeSendMap;
    std::unordered_set<std::string>                           _bridgeTouchedSends;
    // Plugin keys that carry a sidechain source / object keys whose rank was set: what the NEXT
    // sync must clear if it does not touch them again. The `_bridgeTouched*` sets are what the
    // current transaction (beginBridgeSync … commitBridgeSync) touched.
    std::unordered_set<std::string>                           _bridgeKeyedPlugins, _bridgeRankedKeys;
    std::unordered_set<std::string>                           _bridgeTouchedTaps, _bridgeTouchedKeyed, _bridgeTouchedRanked;
    // Plugin keys whose wires could not be laid yet (an AU still loading): done by the latency tick.
    std::unordered_set<std::string>                           _bridgePendingWires;
    // The stereo -> mono fold each leaf asks for (key -> te::ObjMonoFoldPlugin::Mode; absent = left), and
    // the leaves whose instance was still loading when the compile ran, so their halves are laid once it
    // has (@see layPendingMonoFolds, syncMonoFoldHalvesForPluginKey:).
    std::unordered_map<std::string, int>                      _monoFoldWanted;
    std::unordered_set<std::string>                           _monoFoldPending;
    // The transaction changed something the graph reads: ONE restartPlayback at its end.
    bool                                                      _bridgeDirty;
    std::unordered_map<std::string, te::WaveAudioClip::Ptr>   _clipMap;
    // ARA (source Melodyne, docs/ara_melodyne_plan.md). objectID → écouteur du proxy ARA de son clip ;
    // objectID → « l'archive vivante a bougé depuis la dernière capture » ; clé de fenêtre d'éditeur
    // ARA → objectID (ces fenêtres vivent dans _editorWindows, sous une clé qui n'est PAS un plugin
    // de _pluginMap : pas de lien d'état, pas de synchro).
    std::unordered_map<std::string, std::unique_ptr<OBJARAWatcher>> _araWatchers;
    std::unordered_set<std::string>                           _araStale;
    std::unordered_map<std::string, std::string>              _araEditorObjectByKey;
    // clipID → MidiClip. Un objet MIDI est un ContainerClip (dans _containerClipMap, sous la
    // MÊME clé) dont ce clip est l'unique enfant : c'est le container qui porte la chaîne,
    // instrument compris. @see addMidiClip:withID:
    std::unordered_map<std::string, te::MidiClip::Ptr>        _midiClipMap;
    // clipID → où en est le motif (beats) au bord gauche d'un clip MIDI qui boucle. @see setMidiLoop:
    std::unordered_map<std::string, double>                   _midiLoopPhaseMap;
    // clipID → instrument virtuel en tête de chaîne (slot index 0 du container, hors RackType)
    std::unordered_map<std::string, te::Plugin::Ptr>          _instrumentMap;

    // stemID → FolderTrack submix (bus de stem)
    std::unordered_map<std::string, te::FolderTrack*>         _stemBusMap;
    // stemID → « la sortie de ce bus est-elle sommée dans le Main ? » (absent = oui).
    //
    // Le routage doit être MÉMORISÉ ici et non lu sur le graphe, parce qu'un FolderTrack n'a pas
    // de TrackOutput à lui : `FolderTrack::getOutput()` renvoie celui de sa PREMIÈRE piste audio
    // (@see applyStemRouting). Le porteur de l'état change donc dès qu'un compartiment naît ou
    // disparaît dans le folder — il faut une source de vérité qui, elle, ne bouge pas.
    std::unordered_map<std::string, bool>                     _stemRouteToMain;
    // Mixer (increment 1) : gain + VU par stem, + VU master.
    // stemID → ObjGain inséré sur le folder du stem (niveau de bus).
    std::unordered_map<std::string, te::Plugin::Ptr>         _stemGainMap;
    // stemID → client de mesure (LevelMeter en fin de chaîne du folder du stem).
    std::unordered_map<std::string, std::unique_ptr<te::LevelMeasurer::Client>> _stemMeterClients;
    // VU du master (LevelMeter inséré paresseusement sur getMasterPluginList).
    std::unique_ptr<te::LevelMeasurer::Client>              _masterMeterClient;
    // INC 2 — clé du Main : userPluginListForKey: la route sur getMasterPluginList(). Vide tant que
    // setMasterStemKey: n'a pas été appelé. Le rack master s'insère avant cet ObjGain d'ancre.
    std::string                                            _masterStemKey;
    te::Plugin::Ptr                                        _masterAnchorGain;  // ObjGain ancre sur le master
    // VU par plugin (patch moteur 0042). pluginKey → enregistrement de mesure ; propriétaire (une vue
    // synoptique) → clés qu'il affiche. L'UNION des clés est ce qui est mesuré : plusieurs synoptiques
    // peuvent être ouverts à la fois (inspecteur + fenêtre, deux onglets de popover de stem…).
    std::unordered_map<std::string, OBJPluginMeter>                              _pluginMeters;
    std::unordered_map<std::string, std::unordered_set<std::string>>             _meterOwners;
    std::unordered_set<std::string>                                              _meteredKeyUnion;
    // pluginKey (ObjectPlugin.id) → Plugin::Ptr
    std::unordered_map<std::string, te::Plugin::Ptr>          _pluginMap;
    // pluginKey → dernier état lu pour l'undo (@see OBJStateCacheEntry, getPluginStateXMLForUndo:)
    std::unordered_map<std::string, std::unique_ptr<OBJStateCacheEntry>> _stateCache;
    // pluginKey → the state of its probe (trims + gain-match measurement, patch 0045). Kept across
    // instances of the same key: a rebuilt plugin gets a new probe on the SAME state. @see OBJPluginProbe.h
    std::unordered_map<std::string, std::shared_ptr<OBJProbeState>>  _probeStates;
    // pluginKey → fenêtre éditeur ouverte (nullptr = fermée)
    std::unordered_map<std::string, std::unique_ptr<OBJPluginEditorWindow>> _editorWindows;
    // Les éditeurs flottent-ils au-dessus du reste de l'app ? Vrai par défaut, abaissé le temps
    // qu'une UI doive passer devant (explorateur de plugins). S'applique aussi à l'ouverture.
    bool _pluginEditorsFloating;
    // Éditeurs masqués parce que l'app a perdu le focus, à ré-afficher au retour. Une fenêtre
    // flottante reste sinon au-dessus des AUTRES applications, ce qu'aucun hôte ne fait.
    std::vector<std::string> _editorsHiddenOnResign;
    // Jetons des observateurs d'activation de l'app (retirés au dealloc).
    id _appResignObserver;
    id _appActivateObserver;

    // CHAÎNE FX LINÉAIRE (branche containerclip) — remplace le RackType par objet. Les plugins
    // user sont insérés EN SÉRIE dans la plugin-list hôte, AVANT le fader et la fenêtre/fades :
    //   [ channel mode? | instrument? | FX… (étages de gain compris) | fader ObjGain | ObjWindowFade ]
    // Plus de trims de début/fin depuis le format 25 : ce sont des étages de gain du modèle, des
    // plugins user comme les autres (@see ObjGainStagePlugin, LegacyGainMigration.swift).
    struct OBJObjectChain {
        std::vector<std::string> pluginKeys;   // ordre série (source de vérité de l'ordre)
        // L'ordre de la RACINE de la dernière compile, jetons d'envoi compris (« @émetteur|aux »).
        // Ce que lit -applySendPositionsForKey: pour poser un envoi « dans la chaîne ».
        std::vector<std::string> rootOrder;
    };
    std::unordered_map<std::string, OBJObjectChain> _objectChainMap;  // objectID → chaîne user

    // GARDE-FOU « un id de plugin = un seul hôte » (the app repairs duplicated ids at load —
    // PluginIDUniqueness — this is the engine's own net for whatever slips past it). pluginKey → key
    // of the host whose chain compiled it (written by compileUserRackForObjectID:). compileSeries
    // refuses to reuse or MOVE a key another host's live chain still lists: `movePluginBefore`
    // detaches the instance from that chain, which would leave the first host playing dry.
    std::unordered_map<std::string, std::string>     _pluginOwnerHost;
    std::string                                      _compilingHostKey;   // host being compiled, "" outside
    int                                              _foreignKeyRefusals; // refusals since launch (debug counter)

    // LINK d'instances de plugin (voir setPluginLinkGroup:).
    std::unordered_map<std::string, std::string>           _linkGroup;     // pluginKey → groupID
    std::unordered_map<std::string, std::unique_ptr<OBJParamMirror>> _mirrors; // pluginKey → listener
    // groupID → (index param → dernière valeur canonique). Sert de garde anti-boucle.
    std::unordered_map<std::string, std::unordered_map<int, float>> _groupCanonical;

    // SYNCHRO D'ÉTAT AU REPOS d'un groupe lié (@see syncLinkedStateFrom:force:). Le mirror de
    // paramètres ne voit que les paramètres que l'hôte peut écrire ; un plugin comme Pro-Q 4
    // en garde d'autres (le switch « Spectral » d'une bande dynamique…) qui n'existent QUE dans
    // son chunk. Cette synchro-là compare des chunks, pas des paramètres.
    //   baseline    : le chunk que l'instance avait à la dernière synchro (ou à l'armement) ;
    //   lastSeen    : le chunk lu au tick précédent (exigence de stabilité, hors force) ;
    //   echoUntil   : jusqu'à cet instant (ms), les notifications de paramètres de cette
    //                 instance sont l'écho de NOTRE écriture d'état, pas un geste de la main ;
    //   gestureOpen : gestes de paramètre en cours (un chunk lu pendant un geste est en vol) ;
    //   pending     : instances dont le chunk diffère de la baseline mais pas encore stable ;
    //   unstable    : modèles de plugin dont deux lectures successives diffèrent (horloge,
    //                 analyseur… dans le chunk) — seul un `force` les pousse.
    std::unordered_map<std::string, juce::MemoryBlock> _linkStateBaseline;
    std::unordered_map<std::string, juce::MemoryBlock> _linkStateLastSeen;
    std::unordered_map<std::string, double>            _linkStateEchoUntil;
    // pluginKey → (gestes ouverts, instant du dernier geste ouvert en ms). Un Begin sans End n'est
    // pas exclu (plugin mal élevé) : au-delà de 5 s le geste est tenu pour fermé.
    std::unordered_map<std::string, std::pair<int, double>> _linkStateGestureOpen;
    std::unordered_set<std::string>                    _linkStatePending;
    std::unordered_set<std::string>                    _unstableStateTypes;
    std::unordered_map<std::string, int>               _linkStatePushCount;   // par SOURCE
    int                                                _linkStatePushTotal;
    std::unique_ptr<OBJCallbackTimer>                  _linkStateTimer;

    // QUI A LE DROIT DE PARLER POUR UN GROUPE (@see -linkChangeIsUserOriginated:). Le mirror ne
    // rediffuse plus que ce qu'une main a fait : un geste sur l'instance (plus une courte traîne,
    // les valeurs arrivant après la fin du geste), une écriture de l'hôte (setPluginParam: —
    // inspecteur, éditeur intégré, API), ou un éditeur natif ouvert sur elle.
    //   hostWriteUntil : jusqu'à cet instant (ms), les changements de cette instance suivent une
    //                    écriture de l'hôte ;
    //   gestureGrace   : jusqu'à cet instant (ms), la traîne d'un geste qui vient de finir.
    std::unordered_map<std::string, double>            _linkHostWriteUntil;
    std::unordered_map<std::string, double>            _linkGestureGraceUntil;
    // groupID → pluginKey du membre dont l'état fait foi pour la DÉFINITION du groupe : celui qui
    // a porté la dernière modification réelle (propagée par le mirror, ou poussée par la synchro
    // d'état). Absent = rien n'a été modifié depuis l'armement : la définition enregistrée reste
    // la référence, quel que soit l'ordre des membres. @see -linkGroupAuthority:
    std::unordered_map<std::string, std::string>       _linkGroupAuthority;
    int                                                _linkParamPropagations; // changements rediffusés
    int                                                _linkParamRefused;      // changements non rediffusés (pas une main)

    // Écoute des params tant qu'un objet consolidé est ouvert (re-miroir vivant). Écouteurs
    // installés sur les FX user de l'objet édité ; vidés à la fin de session (begin/end).
    std::vector<std::unique_ptr<OBJParamMirror>>          _consolidateEditMirrors;
    // Idem pour les plugins EXTERNES (AU/VST) : listener au niveau du juce::AudioProcessor, qui capte
    // les modifs faites dans la GUI native que l'AutomatableParameter rate parfois.
    std::vector<std::unique_ptr<OBJProcessorWatcher>>     _consolidateEditProcWatchers;
    std::vector<te::Plugin::Ptr>                          _consolidateEditPlugins;  // pour flush pré-rendu

    // Écoute du dernier paramètre TOUCHÉ, armée le temps qu'un éditeur de plugin soit ouvert
    // (@see beginPluginParamTouchWatch:).
    std::unordered_map<std::string, OBJTouchWatch>        _paramTouchWatches;  // pluginKey → écoute

    // INC 2 — veilleur de latence (PDC à chaud) + dernière signature de latence observée.
    std::unique_ptr<OBJLatencyWatcher>                    _latencyWatcher;
    double                                                _lastLatencySignature;  // <0 = non initialisée

    // Veilleur du device audio (@see OBJDeviceChangeWatcher) : diffuse -onAudioDeviceChanged
    // sur tout changement du juce::AudioDeviceManager (device, taux, buffer, liste).
    std::unique_ptr<OBJDeviceChangeWatcher>               _deviceWatcher;

    // Peak meter on the card's inputs; registered on the device manager ONLY while the inputs are
    // open (@see OBJInputMeter, -openAudioInputs).
    std::unique_ptr<OBJInputMeter>                        _inputMeter;

    // The card the INPUTS are taken from, when it is not the output card: its CoreAudio UID (the name of
    // the second card under `--virtual-audio`). nil = the output card's own inputs, which is the default
    // and the only thing that existed before. Only a CHOICE, remembered while the inputs are closed;
    // opening them is what uses it (@see -setInputDevice:, -openAudioInputs).
    NSString*                                             _inputDeviceUID;

    // The private aggregate held while the inputs come from a card other than the output card
    // (@see -openAggregateInputs). `_aggregateRealSetup` is the setup as it was on the REAL output card
    // just before: leaving the aggregate puts it back, channel mask included.
    objaggregate::Live                                    _aggregate;
    int                                                   _aggregateSerial;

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

    // Barre de progression au chargement de projet : posé par -beginBulkLoad, détruit par
    // -endBulkLoad. Tant qu'il vit, l'Edit n'alloue aucun nouveau graphe de lecture — chaque
    // compileUserRackForObjectID: appelé pendant la file de plugins différés se contente de
    // modifier la PluginList, sans reconstruction. @see EditViewModel+ProjectLoad.
    std::unique_ptr<te::TransportControl::ReallocationInhibitor> _bulkLoadInhibitor;
    // Un compile de rack vient d'avoir lieu : il a DÉJÀ demandé une reconstruction, donc le
    // changement de latence qui en découle est déjà compensé. Le prochain tic du veilleur doit
    // absorber la nouvelle signature sans reconstruire une deuxième fois (cf. checkLatencyAndRebuild).
    bool                                                  _latencyResyncPending;

    // Plugins externes en attente de vérification d'état (cf. -schedulePluginStateReassert:).
    // Le timer ne tourne que tant que la file n'est pas vide.
    std::vector<OBJPendingStateReassert>                  _pendingStateReasserts;
    std::unique_ptr<OBJCallbackTimer>                     _stateReassertTimer;

    // Modèles de plugin dont la ré-affirmation d'état sur un clone de rendu s'est révélée SANS
    // EFFET (état d'instance inchangé après coup). Mesuré une fois, plus jamais retenté : sans
    // ça, un AU qui ne rend pas d'état comparable coûte son AudioUnitInitialize à chaque bake,
    // pour rien. @see forcePluginStatesForRenderClone:.
    std::unordered_set<std::string>                       _inertStateReasserts;

    // Plugins retirés du graphe et gardés vivants le temps d'un aller-retour. @see OBJParkedPlugin.
    std::vector<OBJParkedPlugin>                          _pluginParking;
    std::unique_ptr<OBJCallbackTimer>                     _pluginParkingTimer;
    // Non vide : ce qui part en consigne appartient à cet onglet et n'expire pas. @see
    // -beginHoldingParkedPluginsForTab:.
    std::string                                           _parkingHoldTag;

    // jobID → job de bake en tâche de fond (clone d'Edit + handle de rendu).
    std::unordered_map<std::string, OBJRenderJob>          _renderJobs;
    // jobID (NSString) → block completion (retenu côté ObjC — ne JAMAIS capturer un block ObjC
    // dans un lambda C++ type-erasé : ARC ne le gère pas de façon fiable → crash).
    NSMutableDictionary<NSString*, id>*                    _renderCompletions;
    // Chemin du fichier FLAC baké → crête (linéaire, avant quantification) du signal remis à
    // l'écrivain, posée à la fin du rendu et retirée par -takeRenderPeakForFilePath:. Sert à
    // signaler un écrêtage (FLAC = entier, la marge au-dessus de 0 dBFS du WAV flottant est perdue).
    std::unordered_map<std::string, float>                 _renderPeaks;

    // Export du mix : le job vit dans _renderJobs comme un bake, mais son identifiant est retenu
    // à part — c'est lui qui répond à « un export tourne-t-il ? », « où en est-il ? » et
    // « annule ». Vide = aucun export en cours (un seul à la fois). Completions à part aussi :
    // leur signature porte un message d'erreur. @see exportMixToFileAsync:.
    std::string                                            _exportJobID;
    NSMutableDictionary<NSString*, id>*                    _exportCompletions;
    // Crêtes du rendu d'export. Survit à la fin du job — c'est le lancement du suivant qui
    // l'efface, pour que la fenêtre garde sous les yeux ce qu'elle vient de produire.
    std::shared_ptr<OBJExportTap>                          _exportTap;
    // Gels d'export en attente d'un rendu (id → gel). Aucun lien avec le document courant : un
    // changement de projet / d'onglet n'y touche pas ; seul -releaseExportSnapshot: (ou le dealloc)
    // les libère. @see -freezeExportSnapshotForRanges:.
    std::map<std::string, std::shared_ptr<OBJExportSnapshot>> _exportSnapshots;
}

/// Drapeau global posé par main.swift AVANT toute construction du moteur (c'est `init` qui ouvre
/// la carte son, il est donc trop tard une fois l'objet créé).
static BOOL gOBJAudioDisabled = NO;

+ (void)setAudioDisabled:(BOOL)disabled { gOBJAudioDisabled = disabled; }

/// `--virtual-audio[=spec]`, set by main.swift BEFORE the engine is built for the same reason. The
/// spec is parsed here (@see objvirtual::parseConfig); `--no-audio` wins over it (-init).
+ (void)setVirtualAudio:(BOOL)on spec:(NSString* _Nullable)spec {
    auto& st = objvirtual::state();
    st.active = on;
    st.config = objvirtual::Config();
    if (on && spec.length > 0) st.config = objvirtual::parseConfig(std::string([spec UTF8String]));
}

+ (BOOL)isVirtualAudio { return objvirtual::state().active; }

+ (void)setVirtualMidi:(BOOL)on { OBJPropertyStorage::virtualMidiOn() = on; }
+ (BOOL)isVirtualMidi { return OBJPropertyStorage::virtualMidiOn(); }

- (instancetype)init {
    if (self = [super init]) {
        juce::initialiseJuce_GUI();
        _stateCacheDisabled = [[NSUserDefaults standardUserDefaults] boolForKey:@"OBJDisableUndoStateCache"];
        // No audio at all outranks the virtual card: nothing is opened, so nothing to simulate.
        if (gOBJAudioDisabled) objvirtual::state().active = false;
        // ARA : les requêtes de transport d'un plugin (play / stop / position / boucle) passent par
        // l'hôte. Sans rappel posé, on rend false et Tracktion garde son comportement natif.
        {
            OBJEngineCore* hostSelf = self;
            te::ARAHostTransportHook::handler = [hostSelf](te::ARAHostTransportHook::Kind kind, double a, double b) {
                auto cb = hostSelf.onARATransportRequest;
                if (!cb) return false;
                cb((NSInteger) kind, a, b);
                return true;
            };
        }
        // Coupe le bruit console de Tracktion (scan MIDI/Wave devices, etc.).
        juce::Logger::setCurrentLogger(new OBJSilentLogger());
        // Réglages multi-cœur (plan multi-cœur, étape 1). Drapeaux GLOBAUX du moteur : le workgroup
        // est lu à la construction de chaque contexte de lecture (NodePlaybackContext), il faut donc
        // le poser avant tout Edit, donc avant tout contexte. @see « RÉGLAGES MULTI-CŒUR ».
        te::EditPlaybackContext::enableAudioWorkgroup(objWorkgroupWanted());
        if (const int strategy = objThreadPoolStrategyFromEnv(); strategy >= 0)
            te::EditPlaybackContext::setThreadPoolStrategy(strategy);
        NSLog(@"[OBJ] Multi-cœur : workgroup=%d, threads de calcul=%d (cœurs performance=%d, cœurs logiques=%d), pool=%s",
              (int) objWorkgroupWanted(), objAudioThreadCount(), objPerformanceCoreCount(),
              juce::SystemStats::getNumCpus(),
              objThreadPoolStrategyName(te::EditPlaybackContext::getThreadPoolStrategy()));
        // AVANT la construction du moteur : c'est elle qui charge Settings.xml (en O(n²)).
        purgeStaleTrackDeviceAliases();
        // Mêmes réglages que le constructeur à nom d'application (te::Engine("objekat", ub, eb) crée
        // un PropertyStorage("objekat")), à ceci près que le stockage ne relit pas la fréquence de
        // la carte. @see OBJPropertyStorage.
        _engine = std::make_unique<te::Engine>(std::make_unique<OBJPropertyStorage>("objekat"),
                                               std::make_unique<te::UIBehaviour>(),
                                               std::make_unique<OBJEngineBehaviour>());
        // Gain de sortie clip post-FX (plage -96…+40 dB). Doit être enregistré
        // avant toute création/restauration de clip.
        _wavFormat = std::make_unique<OBJWavAudioFormat>();
        _flacFormat = std::make_unique<juce::FlacAudioFormat>();
        _engine->getPluginManager().createBuiltInType<te::ObjGainPlugin>();
        // The user GAIN STAGE (a "+" gesture, or a migrated trim / FX link output): one class, two
        // type names — its two faces (@see OBJGainStagePlugin.h). Not in objBuiltInPlugins():
        // it is never offered by the browser.
        _engine->getPluginManager().registerBuiltInType(
            std::make_unique<te::ObjGainStageBuiltInType>(te::ObjGainStagePlugin::xmlTypeName));
        _engine->getPluginManager().registerBuiltInType(
            std::make_unique<te::ObjGainStageBuiltInType>(te::ObjGainStagePlugin::panMuteXmlTypeName));
        // Enveloppe fenêtre+fade de bus de groupe (folder). Enregistrer avant toute
        // création/restauration de folder de groupe.
        _engine->getPluginManager().createBuiltInType<te::ObjWindowFadePlugin>();
        // Choix de canal d'un clip stéréo (L / R / C), en tête de sa chaîne. Même règle
        // d'enregistrement : avant toute création/restauration de clip.
        _engine->getPluginManager().createBuiltInType<te::ObjChannelModePlugin>();
        // What a one-input plugin is fed from a stereo signal (R or (L+R)/2), laid around it by the
        // compile. Registered like the others so a render clone recreates it from its state.
        _engine->getPluginManager().createBuiltInType<te::ObjMonoFoldPlugin>();
        _engine->getPluginManager().createBuiltInType<te::ObjParallelBlockPlugin>();
        // The audio bridge (patch 0037): the engine-only tap, and two MEASURING tools reachable only
        // through DEBUG commands. None is added to objBuiltInPlugins(): nothing new in the UI.
        _engine->getPluginManager().createBuiltInType<te::ObjBridgeTapPlugin>();
        // The bridge SEND (patch 0039): the tap that carries a send's level.
        _engine->getPluginManager().createBuiltInType<te::ObjBridgeSendPlugin>();
        _engine->getPluginManager().createBuiltInType<te::ObjKeyProbePlugin>();
        _engine->getPluginManager().createBuiltInType<te::ObjGainTesterPlugin>();
        _engine->getPluginManager().createBuiltInType<te::ObjClipTesterPlugin>();
        _engine->getPluginManager().createBuiltInType<te::LatencyPlugin>();
        // `--no-audio` : on initialise le gestionnaire de périphériques avec ZÉRO sortie plutôt
        // que de sauter l'appel — Tracktion s'attend à un device manager initialisé, et le
        // court-circuiter le ferait trébucher plus loin. Zéro canal suffit à ne pas réquisitionner
        // la carte son, ce qui est le but : faire tourner plusieurs instances, ou une machine de
        // test sans sortie audio.
        // The virtual card is added BEFORE initialise(): JUCE then never creates the system device
        // types (createDeviceTypesIfNeeded only runs on an empty list), so this run cannot reach
        // a real card, whatever Settings.xml says.
        if (objvirtual::state().active) {
            _engine->getDeviceManager().deviceManager.addAudioDeviceType(
                std::make_unique<objvirtual::OBJVirtualAudioDeviceType>(objvirtual::state().config));
            NSLog(@"[OBJ] --virtual-audio : carte « %s » (%d in, %d out, %.0f Hz, %d frames, latences %d/%d)",
                  objvirtual::cardName(), objvirtual::state().config.numIn, objvirtual::state().config.numOut,
                  objvirtual::state().config.sampleRate, objvirtual::state().config.blockSize,
                  objvirtual::state().config.inLatency, objvirtual::state().config.outLatency);
        }
        _engine->getDeviceManager().initialise(0, gOBJAudioDisabled ? 0 : 2);
        // Veilleur du device audio : posé APRÈS initialise() (@see plan_titlebar_audio_device.md
        // §Step 1) — un changement diffusé avant qu'il existe (la restauration au démarrage)
        // est lu une fois, directement, par le premier -refresh de AudioDeviceStatus.
        _deviceWatcher = std::make_unique<OBJDeviceChangeWatcher>();
        _deviceWatcher->owner = self;
        _engine->getDeviceManager().deviceManager.addChangeListener(_deviceWatcher.get());
        // The MIDI device list (rec3-midi): watched from here, so the first scan's result is seen too.
        _virtualMidiSent = 0;
        _virtualMidiPending = 0;
        _midiWatcher = std::make_unique<OBJMidiDevicesWatcher>();
        _midiWatcher->owner = self;
        _engine->getDeviceManager().addChangeListener(_midiWatcher.get());
        // The control mapping's filter in front of every incoming MIDI message (engine patch 0052): installed BEFORE the
        // first device exists, removed first thing in -dealloc (it names `self`). Empty snapshot: nothing is consumed.
        _controlFilter = std::make_unique<OBJControlMidiFilter>();
        _controlFilter->owner = self;
        te::MidiInputDevice::setIncomingMessageFilter(_controlFilter.get());
        // The computer keyboard's MIDI input: created ONCE, here, and never again whatever the mode does. A change
        // of the device list destroys and rebuilds every input instance (@see -midiDevicesChanged), which would
        // cut a live monitor or a recording: the mode is a flag on the app's side, the device is always there.
        // The list that names it is kept in memory (OBJPropertyStorage), so it never reaches Settings.xml.
        _engine->getDeviceManager().createVirtualMidiDevice(kOBJComputerKeyboardMidiName);
        if (OBJPropertyStorage::virtualMidiOn()) {
            // Tracktion's own virtual MIDI input, fed by -sendVirtualMidiEvents:.
            _engine->getDeviceManager().createVirtualMidiDevice("OBJ Virtual MIDI");
            NSLog(@"[OBJ] --virtual-midi : entrée MIDI « OBJ Virtual MIDI »");
        }
        [self logDefaultWaveOutput];
        // Après l'ouverture, AVANT createEdit : si la carte tourne à une fréquence inutilisable on
        // la ramène ici, une fois, sans qu'aucun graphe de lecture n'existe encore à réallouer.
        [self applySampleRatePolicy];
        // Référence du workgroup : le premier contexte de lecture (createEdit, juste dessous) captera
        // celui-ci. Tout changement ultérieur sera vu par le veilleur du device.
        if (!gOBJAudioDisabled) {
            auto& jdm = _engine->getDeviceManager().deviceManager;
            _wgSeen = jdm.getDeviceAudioWorkgroup();
            _wgSignature = objAudioBindingSignature(jdm);
        }
        if (getenv("OBJ_AUDIO_PROBE") != nullptr) {
            auto probe = std::make_unique<OBJAudioProbe>(_engine->getDeviceManager());
            _audioProbe = probe.get();
            _engine->getDeviceManager().setGlobalOutputAudioProcessor(std::move(probe));
        }
        _renderCompletions = [NSMutableDictionary dictionary];
        _exportCompletions = [NSMutableDictionary dictionary];
        _pluginEditorsFloating = true;
        [self createEdit];
        [self loadPluginCache];

        // Les éditeurs suivent le focus de l'app : masqués quand elle passe à l'arrière-plan,
        // rétablis au retour. Sans ça, leur niveau flottant les laisse au-dessus de TOUTES les
        // applications — on ne peut plus lire quoi que ce soit derrière objekat.
        {
            __unsafe_unretained OBJEngineCore* obsSelf = self;
            NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
            _appResignObserver =
                [nc addObserverForName:NSApplicationDidResignActiveNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification* _Nonnull note) {
                                (void)note;
                                [obsSelf hidePluginEditorsOnResign];
                            }];
            _appActivateObserver =
                [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification* _Nonnull note) {
                                (void)note;
                                [obsSelf restorePluginEditorsOnActivate];
                            }];
        }

        // Veilleur de latence (PDC à chaud) — relit les latences ~4×/s, rebuild si elles changent.
        _lastLatencySignature = -1.0;
        _latencyResyncPending = false;
        _latencyWatcher = std::make_unique<OBJLatencyWatcher>();
        __unsafe_unretained OBJEngineCore* rawSelf = self;
        _latencyWatcher->onTick = [rawSelf] { [rawSelf checkLatencyAndRebuild]; };
        _latencyWatcher->startTimer(250);

        NSLog(@"[OBJ] Engine + Edit ready");
    }
    return self;
}

- (void)dealloc {
    te::ARAHostTransportHook::handler = nullptr;   // il capture `self`
    te::MidiInputDevice::setIncomingMessageFilter(nullptr);   // le filtre MIDI nomme `self` (patch 0052)
    if (_midiWatcher)
        _engine->getDeviceManager().removeChangeListener(_midiWatcher.get());
    _midiActivity.clear();
    if (_deviceWatcher)
        _engine->getDeviceManager().deviceManager.removeChangeListener(_deviceWatcher.get());
    if (_latencyWatcher)      _latencyWatcher->stopTimer();      // coupe les timers avant
    if (_stateReassertTimer)  _stateReassertTimer->stopTimer();  // destruction des ivars
    if (_pluginParkingTimer)  _pluginParkingTimer->stopTimer();
    _pluginParking.clear();   // relâche les plugins consignés tant que leur Edit est vivant
    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    if (_appResignObserver)   [nc removeObserver:_appResignObserver];
    if (_appActivateObserver) [nc removeObserver:_appActivateObserver];
}

// MARK: - Éditeurs de plugins : niveau et suivi du focus

- (void)setPluginEditorsFloating:(BOOL)floating {
    _pluginEditorsFloating = floating ? true : false;
    for (auto& kv : _editorWindows)
        if (kv.second) kv.second->setAlwaysOnTop(_pluginEditorsFloating);
}

// @see la déclaration (OBJEngineCore.h) pour le partage des rôles avec la détection Cocoa.
// Le composant focalisé est celui de TOUT le processus côté JUCE : nos propres fenêtres étant
// SwiftUI, il ne peut appartenir qu'à un éditeur de plugin. On exige tout de même qu'un éditeur
// soit ouvert, pour ne rien répondre sur un focus resté d'une fenêtre déjà fermée.
- (BOOL)isEditingTextInPluginEditor {
    if (_editorWindows.empty()) return NO;
    auto* focused = juce::Component::getCurrentlyFocusedComponent();
    if (!focused) return NO;
    // Un Label en cours d'édition délègue à un TextEditor enfant, qui prend le focus : ce seul
    // test couvre donc aussi les libellés éditables.
    return dynamic_cast<juce::TextEditor*>(focused) != nullptr;
}

// @see la déclaration (OBJEngineCore.h). La fenêtre native d'une fenêtre JUCE s'obtient par le
// handle de son peer, qui est la NSView de contenu.
- (BOOL)isPluginEditorWindowKey {
    if (_editorWindows.empty()) return NO;
    NSWindow* key = [NSApp keyWindow];
    if (!key) return NO;
    for (auto& kv : _editorWindows) {
        auto* win = kv.second.get();
        if (!win) continue;
        if (void* handle = win->getWindowHandle())
            if ([(__bridge NSView*)handle window] == key) return YES;
    }
    return NO;
}

- (void)setPluginKeyFallback:(BOOL (^)(NSEvent*))handler { objSetPluginKeyFallback(handler); }

- (void)setPluginEditorAccessoryProvider:(NSView* (^)(NSString*))provider { objSetPluginEditorAccessoryProvider(provider); }

- (void)setPluginEditorTitleAccessoryProvider:(NSView* (^)(NSString*))provider { objSetPluginEditorTitleAccessoryProvider(provider); }

- (void)setPluginEditorLockViewProvider:(NSView* (^)(NSString*))provider { objSetPluginEditorLockViewProvider(provider); }

- (void)setPluginEditorPlacementProvider:(BOOL (^)(NSString*, NSSize, NSPoint*))provider { objSetPluginEditorPlacementProvider(provider); }

- (void)setPluginEditorFrameRecorder:(void (^)(NSString*, NSRect))recorder { objSetPluginEditorFrameRecorder(recorder); }

// App passée à l'arrière-plan : on masque les éditeurs visibles et on retient lesquels, pour ne
// rétablir QUE ceux-là (un éditeur fermé entre-temps ne doit pas ressusciter).
- (void)hidePluginEditorsOnResign {
    _editorsHiddenOnResign.clear();
    for (auto& kv : _editorWindows) {
        auto* win = kv.second.get();
        if (win && win->isVisible()) {
            _editorsHiddenOnResign.push_back(kv.first);
            win->setVisible(false);
        }
    }
}

// F + Échap (la bascule « masquer / montrer tous les éditeurs »). Même geste que la mise à l'abri
// au passage en arrière-plan, mais DÉCIDÉ par la main et sur une liste à part : les deux ne
// s'écrasent pas (une fenêtre masquée ici n'est plus visible, donc le passage en arrière-plan ne la
// retient pas, et le retour ne la rétablit pas).
- (NSArray<NSString*>* _Nonnull)visiblePluginEditorKeys {
    NSMutableArray<NSString*>* keys = [NSMutableArray array];
    for (auto& kv : _editorWindows)
        if (kv.second && kv.second->isVisible())
            [keys addObject:[NSString stringWithUTF8String:kv.first.c_str()]];
    return keys;
}

- (NSArray<NSString*>* _Nonnull)openPluginEditorKeys {
    NSMutableArray<NSString*>* keys = [NSMutableArray array];
    for (auto& kv : _editorWindows)
        if (kv.second) [keys addObject:[NSString stringWithUTF8String:kv.first.c_str()]];
    return keys;
}

- (void)hidePluginEditors:(NSArray<NSString*>* _Nonnull)keys {
    for (NSString* key in keys) {
        auto it = _editorWindows.find(std::string([key UTF8String]));
        if (it != _editorWindows.end() && it->second) it->second->setVisible(false);
    }
}

// Seuls les éditeurs encore OUVERTS reviennent : un éditeur fermé entre-temps ne ressuscite pas.
- (void)showPluginEditors:(NSArray<NSString*>* _Nonnull)keys {
    for (NSString* key in keys) {
        auto it = _editorWindows.find(std::string([key UTF8String]));
        if (it != _editorWindows.end() && it->second) {
            it->second->setVisible(true);
            it->second->setAlwaysOnTop(_pluginEditorsFloating);
        }
    }
}

- (void)restorePluginEditorsOnActivate {
    for (const auto& key : _editorsHiddenOnResign) {
        auto it = _editorWindows.find(key);
        if (it != _editorWindows.end() && it->second) {
            it->second->setVisible(true);
            it->second->setAlwaysOnTop(_pluginEditorsFloating);
        }
    }
    _editorsHiddenOnResign.clear();
}

// PDC à chaud : signature = somme des latences rapportées par tous les plugins user (FX de
// clip/groupe/aux/stem/master + instruments). Si elle change (ajout, retrait, ou réglage modifiant
// la latence), on reconstruit le graphe pour recompenser. restartPlayback → editHasChanged →
// ensureContextAllocated(true) = réallocation complète (ce qu'un reload de projet fait déjà).
- (void)checkLatencyAndRebuild {
    if (!_edit) return;
    [self layPendingBridgeWires];
    [self layPendingMonoFolds];
    double sig = 0.0;
    for (auto& kv : _pluginMap)     if (kv.second) sig += kv.second->getLatencySeconds();
    for (auto& kv : _instrumentMap) if (kv.second) sig += kv.second->getLatencySeconds();
    if (_lastLatencySignature < 0.0) { _lastLatencySignature = sig; return; }  // 1er passage = baseline
    // Un compile de rack vient de reconstruire le graphe : la latence lue ici est déjà celle que
    // cette reconstruction a compensée. On absorbe la nouvelle référence sans reconstruire —
    // sinon on payait une reconstruction complète de plus, 250 ms après chaque ajout de plugin.
    // (On absorbe au TIC, pas au compile : la latence d'un plugin n'est fiable qu'une fois le
    // graphe préparé. Si elle rebouge après, le tic suivant la rattrape normalement.)
    if (_latencyResyncPending) { _latencyResyncPending = false; _lastLatencySignature = sig; return; }
    if (std::abs(sig - _lastLatencySignature) > 1.0e-7) {
        _lastLatencySignature = sig;
        _edit->restartPlayback();
    }
}

// Barre de progression au chargement de projet (@see EditViewModel+ProjectLoad). Pendant toute la
// durée d'un chargement, la file de compiles différés appelle compileUserRackForObjectID: une fois
// par objet/instrument — chacun se termine par un restartPlayback() (cf. plus haut) qui, sans
// l'inhibiteur, réallouerait le graphe de lecture à CHAQUE plugin. ReallocationInhibitor rend ces
// appels inoffensifs : la PluginList est modifiée normalement, seule l'allocation du graphe est
// différée jusqu'à -endBulkLoad.
- (void)beginPlaybackEdit {
    if (_playbackEditDepth > 0 || (_edit && _edit->getTransport().isPlaying()))
        ++_playbackEditDepth;
}

- (void)endPlaybackEdit {
    if (_playbackEditDepth == 0 || --_playbackEditDepth > 0) return;
    // D'abord le graphe qui contient les nouvelles pièces (et leurs plugins, déjà instanciés),
    // PUIS les fenêtres : jusque-là l'ancien graphe joue encore l'objet entier.
    // Par l'amortisseur de l'Edit, pas directement par le transport : la coupe y a déjà armé
    // une reconstruction (restartPlayback), et un editHasChanged() direct la laissait partir
    // ~120 ms plus tard — un graphe identique, reconstruit une seconde fois sur le thread
    // principal (~70 ms sur PERREO WUB 2, un second gel de l'interface). On (ré)arme puis on
    // vide : UNE reconstruction, maintenant, et plus rien en attente.
    if (_edit && _edit->getTransport().isPlaying()) {
        _edit->restartPlayback();
        _edit->dispatchPendingUpdatesSynchronously();
    }
    for (auto& [key, w] : _heldWindows)
        if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end())
            if (auto* p = dynamic_cast<te::ObjWindowFadePlugin*>(it->second.get()))
                p->setWindow(w[0], w[1], w[2], w[3]);
    _heldWindows.clear();
}

// MARK: Workgroup audio

// Le workgroup du device est capté UNE FOIS, à la construction du contexte de lecture
// (NodePlaybackContext → TracktionNodePlayer), puis les threads de travail le REJOIGNENT à leur
// création. Un changement de carte, de fréquence ou de buffer rouvre le device — donc un autre
// workgroup — alors que le contexte, lui, survit (DeviceManager::prepareToStart ne fait que
// restartPlayback) : les workers resteraient attachés à l'ancien. On libère donc le contexte du
// transport et on le réalloue ; le suivant capte le workgroup courant. Les plugins vivent sur
// l'Edit et ne sont pas ré-instanciés (le graphe est seulement reconstruit).
//
// Appelé par le veilleur du device (tout changement de réglage audio), au début de -play et à la fin
// de -stop. Pendant la lecture, l'enregistrement ou un chargement en bloc on ne touche à rien : on
// note `_wgRebindPending` et on y revient à l'arrêt.
- (void)rebindAudioWorkgroupIfDeviceChanged {
    if (gOBJAudioDisabled || !_engine || !objWorkgroupWanted()) return;
    auto& jdm = _engine->getDeviceManager().deviceManager;
    const juce::String signature = objAudioBindingSignature(jdm);
    const juce::AudioWorkgroup workgroup = jdm.getDeviceAudioWorkgroup();
    const bool changed = signature != _wgSignature || workgroup != _wgSeen;
    if (!changed && !_wgRebindPending) return;
    _wgSignature = signature;
    _wgSeen = workgroup;

    if (!_edit) return;
    auto& tc = _edit->getTransport();
    if (!tc.isPlayContextActive()) { _wgRebindPending = NO; return; }   // le prochain captera le bon
    if (signature.isEmpty()) return;                                    // carte fermée : au prochain événement
    if (tc.isPlaying() || tc.isRecording() || _bulkLoadInhibitor) { _wgRebindPending = YES; return; }

    _wgRebindPending = NO;
    NSLog(@"[OBJ] Workgroup audio : device modifié (%s) → contexte de lecture recréé",
          signature.toRawUTF8());
    tc.freePlaybackContext();
    tc.ensureContextAllocated();
}

// MARK: Pont d'horloge vidéo (plan-video §4.2) — petit bloc séparé, rien d'autre n'en dépend

/// LA latence de sortie que la vidéo retranche à la position audible, en secondes — le seul endroit où elle
/// se calcule. Ce que renvoie JUCE est la latence DÉCLARÉE du device ouvert (tampon de sortie + décalage de
/// sécurité + latence du flux, selon le backend), 0 sans device (--no-audio) ou device virtuel muet.
/// ⚠️ À REVOIR AU RETOUR de `feat/low-latency-monitoring` : cette branche touche au tampon et à la manière
/// dont la latence d'une carte est annoncée ; si elle change ce que `getOutputLatencyInSamples` couvre (ou
/// introduit une compensation d'écoute), c'est ICI, et nulle part ailleurs, que la vidéo doit suivre.
static double objVideoOutputLatencySeconds(juce::AudioDeviceManager& jdm) {
    auto* dev = jdm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return 0.0;
    const double sr = dev->getCurrentSampleRate();
    return sr > 0.0 ? (double) dev->getOutputLatencyInSamples() / sr : 0.0;
}

// Main thread seulement (règle Tracktion : le contexte de lecture ne se touche pas d'ailleurs). `audible` =
// getAudibleTimelineTime() : la position, en secondes de timeline, du bloc que le graphe est en train de
// calculer, déjà corrigée de la latence INTERNE du graphe (PlayHeadPositionNode) — pas de celle de la carte,
// que `latency` donne à part. Pendant le décompte de latence du départ le nœud RETIENT la position : l'image
// attend le son. Sans graphe alloué, `audible` retombe sur la position du transport.
- (void)videoClockSample:(double*)audible latency:(double*)latency playing:(BOOL*)playing {
    if (audible)  *audible  = 0.0;
    if (latency)  *latency  = 0.0;
    if (playing)  *playing  = NO;
    if (!_edit) return;
    auto& tc = _edit->getTransport();
    if (playing) *playing = (BOOL) tc.isPlaying();
    double a = tc.getPosition().inSeconds();
    if (auto* epc = tc.getCurrentPlaybackContext())
        if (epc->isPlaybackGraphAllocated())
            a = epc->getAudibleTimelineTime().inSeconds();
    if (audible) *audible = a;
    if (latency && _engine != nullptr && !gOBJAudioDisabled)
        *latency = objVideoOutputLatencySeconds(_engine->getDeviceManager().deviceManager);
}

// MARK: Sonde multi-cœur (plan multi-cœur, étape 0)

- (NSInteger)audioXRunCount {
    if (_engine == nullptr || gOBJAudioDisabled) return -1;
    auto& jdm = _engine->getDeviceManager().deviceManager;
    if (jdm.getCurrentAudioDevice() == nullptr) return -1;
    return (NSInteger) jdm.getXRunCount();
}

- (NSDictionary*)audioProbeStats {
    NSMutableDictionary* out = [NSMutableDictionary dictionary];
    auto& dm = _engine->getDeviceManager();
    const juce::AudioWorkgroup wg = dm.deviceManager.getDeviceAudioWorkgroup();
    const bool wgOffered = (bool) wg;
    const size_t wgMax = wgOffered ? wg.getMaxParallelThreadCount() : 0;

    // Même formule que le moteur (EditPlaybackContext::updateNumCPUs + getMaxNumThreadsToUse) :
    // workers = min(threads demandés - 1, plafond du workgroup - 1 | cœurs logiques - 1).
    const int requested = objAudioThreadCount();
    const long cap = (wgOffered && objWorkgroupWanted() && wgMax >= 1) ? (long) wgMax - 1
                                                                       : (long) juce::SystemStats::getNumCpus() - 1;
    const long workers = std::max(0L, std::min((long) requested - 1, cap));

    out[@"threads"] = @{
        @"requested": @(requested),                       // thread audio compris
        @"requested_source": gOBJAudioThreadsFromEnv ? @"env" : (objPerformanceCoreCount() > 0 ? @"perf_cores" : @"logical_cpus"),
        @"worker_threads": @(workers),                    // threads de travail du pool (sans le thread audio)
        @"performance_cores": @(objPerformanceCoreCount()),
        @"logical_cpus": @(juce::SystemStats::getNumCpus()),
        @"pool_strategy": [NSString stringWithUTF8String:objThreadPoolStrategyName(te::EditPlaybackContext::getThreadPoolStrategy())],
    };
    out[@"workgroup"] = @{
        @"wanted": @((bool) objWorkgroupWanted()),        // OBJ_AUDIO_WORKGROUP != 0
        @"device_offers": @(wgOffered),                   // le device ouvert fournit un workgroup
        @"active": @((bool) (objWorkgroupWanted() && wgOffered)),
        @"max_parallel_threads": @((long) wgMax),
        @"rebind_pending": @((bool) _wgRebindPending),
    };
    if (_audioProbe == nullptr) { out[@"probe_installed"] = @NO; return out; }

    out[@"probe_installed"] = @YES;
    const OBJAudioProbeStats st = _audioProbe->computeStats();
    out[@"probe"] = @{
        @"blocks": @((unsigned long long) st.blocks),
        @"seconds": @(st.seconds),
        @"block_size": @(st.blockSize),
        @"sample_rate": @(st.sampleRate),
        @"cpu_mean": @(st.cpuMean),
        @"cpu_p99": @(st.cpuP99),
        @"cpu_max": @(st.cpuMax),
        @"late_callbacks": @((unsigned long long) st.lateCallbacks),   // écart > 1,5× la durée du bloc
        @"max_gap_ms": @(st.maxGapMs),
        @"muted_blocks": @((unsigned long long) st.mutedBlocks),       // cpu > 0,98
    };
    return out;
}

// Recensement du parallélisme EXPLOITABLE. Sur ce modèle une piste du pool est un
// CombiningNode qui traite ses clips en série, et un container (groupe) est un nœud interne qui
// traite ses enfants en série lui aussi : ce qui compte, c'est donc combien de travail (plugins
// externes surtout) se trouve DANS UNE SEULE piste / UN SEUL container racine.
struct OBJContainerCensus {
    int externalPlugins = 0;   // dans le container et tout son sous-arbre
    int leafClips = 0;
    int containers = 1;        // lui compris
    int depth = 1;             // 1 = pas de sous-container
};

static int objExternalPluginsIn(te::PluginList* list) {
    int n = 0;
    if (list != nullptr)
        for (auto* p : *list)
            if (dynamic_cast<te::ExternalPlugin*>(p) != nullptr) ++n;
    return n;
}

static void objCensusContainer(te::ContainerClip& cc, int depth, OBJContainerCensus& out) {
    out.depth = std::max(out.depth, depth);
    out.externalPlugins += objExternalPluginsIn(cc.getPluginList());
    for (auto* child : cc.getClips()) {
        if (!child) continue;
        if (auto* sub = dynamic_cast<te::ContainerClip*>(child)) {
            ++out.containers;
            objCensusContainer(*sub, depth + 1, out);
        } else {
            ++out.leafClips;
            out.externalPlugins += objExternalPluginsIn(child->getPluginList());
        }
    }
}

- (NSArray<NSDictionary*>*)debugEngineLayout {
    NSMutableArray* out = [NSMutableArray array];
    if (!_edit) return out;
    std::unordered_map<const te::Clip*, std::string> idOf;
    for (auto& [k, c] : _clipMap)          if (c) idOf[c.get()] = k;
    for (auto& [k, c] : _midiClipMap)      if (c) idOf[c.get()] = k;
    for (auto& [k, c] : _containerClipMap) if (c) idOf[c] = k;
    std::function<void(te::Clip*, const std::string*, int)> visit =
        [&](te::Clip* clip, const std::string* parent, int track) {
        if (!clip) return;
        auto it = idOf.find(clip);
        std::string key = it != idOf.end() ? it->second : std::string();
        auto* cc = dynamic_cast<te::ContainerClip*>(clip);
        const char* kind = cc ? "container" : (dynamic_cast<te::MidiClip*>(clip) ? "midi" : "clip");
        const auto range = clip->getPosition().time;
        const double cut = (!cc && !key.empty()) ? [self headCutForKey:key] : 0.0;
        [out addObject:@{ @"id": [NSString stringWithUTF8String:key.c_str()],
                          @"kind": [NSString stringWithUTF8String:kind],
                          @"parent": parent ? (id)[NSString stringWithUTF8String:parent->c_str()] : (id)[NSNull null],
                          @"start": @(range.getStart().inSeconds() - cut),
                          @"end": @(range.getEnd().inSeconds()),
                          @"track": @(track) }];
        if (cc) for (auto* child : cc->getClips()) visit(child, &key, track);
    };
    for (size_t i = 0; i < _poolTracks.size(); ++i) {
        auto& pt = _poolTracks[i];
        if (!pt.track) continue;
        for (auto* clip : pt.track->getClips()) visit(clip, nullptr, (int)i);
    }
    return out;
}

- (NSDictionary*)parallelismCensus {
    NSMutableDictionary* out = [NSMutableDictionary dictionary];
    if (!_edit) return out;

    std::unordered_map<te::ContainerClip*, std::string> groupIDs;
    for (auto& [gid, cc] : _containerClipMap) groupIDs[cc] = gid;

    int tracksUsed = 0, externalTotal = 0, maxTrackExternal = 0, maxDepth = 0, rootCount = 0, topClips = 0;
    struct Root { std::string id; int external; int depth; int leaves; int containers; };
    std::vector<Root> roots;

    for (auto& pt : _poolTracks) {
        if (!pt.track) continue;
        int trackExternal = 0, trackItems = 0;
        for (auto* clip : pt.track->getClips()) {
            if (!clip) continue;
            ++trackItems;
            if (auto* cc = dynamic_cast<te::ContainerClip*>(clip)) {
                OBJContainerCensus c;
                objCensusContainer(*cc, 1, c);
                trackExternal += c.externalPlugins;
                maxDepth = std::max(maxDepth, c.depth);
                ++rootCount;
                auto it = groupIDs.find(cc);
                roots.push_back({ it != groupIDs.end() ? it->second : std::string(), c.externalPlugins,
                                  c.depth, c.leafClips, c.containers });
            } else {
                ++topClips;
                trackExternal += objExternalPluginsIn(clip->getPluginList());
            }
        }
        if (trackItems > 0) ++tracksUsed;
        externalTotal += trackExternal;
        maxTrackExternal = std::max(maxTrackExternal, trackExternal);
    }

    int stemExternal = 0;
    for (auto& kv : _stemBusMap)
        if (kv.second) stemExternal += objExternalPluginsIn(&kv.second->pluginList);
    const int masterExternal = objExternalPluginsIn(&_edit->getMasterPluginList());

    std::sort(roots.begin(), roots.end(), [](const Root& a, const Root& b) { return a.external > b.external; });
    int maxRootExternal = roots.empty() ? 0 : roots.front().external;
    NSMutableArray* top = [NSMutableArray array];
    for (size_t i = 0; i < roots.size() && i < 10; ++i)
        [top addObject:@{ @"group_id": [NSString stringWithUTF8String:roots[i].id.c_str()],
                          @"external_plugins": @(roots[i].external), @"depth": @(roots[i].depth),
                          @"containers": @(roots[i].containers), @"leaf_clips": @(roots[i].leaves) }];

    out[@"pool_tracks"] = @((int) _poolTracks.size());
    out[@"pool_tracks_used"] = @(tracksUsed);
    out[@"top_level_clips"] = @(topClips);
    out[@"root_containers"] = @(rootCount);
    out[@"max_container_depth"] = @(maxDepth);
    out[@"external_plugins_in_pool"] = @(externalTotal);                   // pistes + containers
    out[@"external_plugins_busiest_track"] = @(maxTrackExternal);          // le travail d'une SEULE piste (série)
    out[@"external_plugins_largest_root"] = @(maxRootExternal);            // celui d'un SEUL container racine
    out[@"external_plugins_stems"] = @(stemExternal);
    out[@"external_plugins_master"] = @(masterExternal);
    out[@"largest_root_share"] = @(externalTotal > 0 ? (double) maxRootExternal / externalTotal : 0.0);
    out[@"top_roots"] = top;
    return out;
}

- (BOOL)audioProbeReset {
    if (!_audioProbe) return NO;
    _audioProbe->reset();
    _audioProbeMarks.clear();
    return YES;
}

- (void)audioProbeMark:(NSString*)label {
    _audioProbeMarks.emplace_back(mach_absolute_time(), std::string(label.UTF8String ?: ""));
}

- (BOOL)audioProbeDumpToPath:(NSString*)path {
    if (!_audioProbe) return NO;
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    auto ms = [&](uint64_t t) { return (double) t * tb.numer / tb.denom / 1.0e6; };
    juce::String out;
    out << "sr," << _engine->getDeviceManager().getSampleRate() << "\n";
    for (auto& m : _audioProbeMarks)
        out << "mark," << juce::String(ms(m.first), 3) << "," << juce::String::fromUTF8(m.second.c_str()) << "\n";
    for (auto& e : _audioProbe->snapshot())
        out << "blk," << juce::String(ms(e.hostTime), 3) << "," << e.peak << "," << e.cpu << "," << e.numSamples << "\n";
    return juce::File(juce::String::fromUTF8(path.UTF8String)).replaceWithText(out);
}

- (void)beginBulkLoad {
    if (!_edit || _bulkLoadInhibitor) return;   // ré-entrance refusée : une paire stricte, jamais imbriquée
    // Le veilleur de latence lirait un signal en pleine reconstruction du projet (moitié ancien,
    // moitié nouveau) et déclencherait sa propre reconstruction au tic suivant — sans compter que
    // l'inhibiteur la rendrait de toute façon inopérante tant qu'il vit.
    if (_latencyWatcher) _latencyWatcher->stopTimer();
    _bulkLoadInhibitor = std::make_unique<te::TransportControl::ReallocationInhibitor>(_edit->getTransport());
}

- (void)endBulkLoad {
    if (!_bulkLoadInhibitor) return;
    _bulkLoadInhibitor.reset();   // lève l'inhibition : le graphe peut de nouveau être réalloué
    if (_edit) {
        _edit->getTransport().ensureContextAllocated();
        _edit->restartPlayback();   // LA seule reconstruction pour tout ce que le chargement a changé
    }
    // Nouvelle baseline : la reconstruction ci-dessus vient de compenser la latence du projet
    // fraîchement chargé, le tic suivant ne doit pas la comparer à celle de l'ANCIEN projet.
    _lastLatencySignature = -1.0;
    if (_latencyWatcher) _latencyWatcher->startTimer(250);
}

// MARK: - Cache plugins

- (void)loadPluginCache {
    NSString* xml = [[NSUserDefaults standardUserDefaults] stringForKey:kOBJPluginCacheKey];
    if (!xml) return;
    auto xmlElem = juce::XmlDocument::parse(juce::String::fromUTF8([xml UTF8String]));
    if (!xmlElem) return;
    _engine->getPluginManager().knownPluginList.recreateFromXml(*xmlElem);
    NSLog(@"[OBJ] Plugin cache chargé : %d plugins",
          _engine->getPluginManager().knownPluginList.getNumTypes());
}

- (void)savePluginCache {
    auto xmlElem = _engine->getPluginManager().knownPluginList.createXml();
    if (!xmlElem) return;
    juce::String xmlStr = xmlElem->toString();
    NSString* xml = [NSString stringWithUTF8String:xmlStr.toRawUTF8()];
    [[NSUserDefaults standardUserDefaults] setObject:xml forKey:kOBJPluginCacheKey];
    NSLog(@"[OBJ] Plugin cache sauvegardé : %d plugins",
          _engine->getPluginManager().knownPluginList.getNumTypes());
}

- (BOOL)hasCachedPlugins {
    return [[NSUserDefaults standardUserDefaults] objectForKey:kOBJPluginCacheKey] != nil;
}

- (void)clearPluginCache {
    // Effacer uniquement le cache persisté (UserDefaults).
    // Ne PAS toucher knownPluginList en mémoire : les ExternalPlugin actifs
    // y sont ancrés ; les vider détruirait les instances déjà chargées.
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kOBJPluginCacheKey];
    NSLog(@"[OBJ] Plugin cache UserDefaults effacé (liste mémoire conservée)");
}

// MARK: - Edit persistant

- (void)createEdit {
    // ARA : les éditeurs et les écouteurs tiennent le plugin / le proxy d'un clip de l'Edit qui part.
    [self teardownAllARA];
    // AVANT de remplacer l'Edit : vider la consigne. Un plugin consigné tient une référence sur
    // SON Edit et vit dans SON PluginCache ; le laisser survivre au remplacement ferait courir
    // son destructeur après celui de l'Edit qui le possède.
    if (_pluginParkingTimer) _pluginParkingTimer->stopTimer();
    _pluginParking.clear();

    auto editTree = te::createEmptyEdit(*_engine);
    // Not `te::loadEditFromState`: it builds its Edit::Options with the engine's DEFAULT master
    // volume, `defaultMasterVolumedB = -3 dB`, which lands on the master VolumeAndPanPlugin when
    // the tree has none. The model's Main says 0 dB and nobody pushes it to the engine until a
    // gesture (an undo, `setMasterGain`) does — so every export / playback of a fresh session
    // came out 3 dB under the source, and 3 dB louder after the first undo. Same Options as
    // `loadEditFromState` (@see tracktion_EditFileOperations.cpp), except that one value.
    {
        auto projectID = te::ProjectItemID::fromProperty(editTree, te::IDs::projectID);
        if (!projectID.isValid())
            projectID = te::ProjectItemID::createNewID(te::ProjectID{});
        te::Edit::Options options { *_engine, editTree, projectID, te::Edit::forEditing, nullptr,
                                    te::Edit::getDefaultNumUndoLevels(), {}, {} };
        options.defaultMasterVolumedB = 0.0f;
        _edit = te::Edit::createEdit(std::move(options));
    }
    _poolTracks.clear();
    _monitoredInputs.clear();       // (the Edit is built once, at launch: nothing is monitored yet)
    _inputTrackIDs.clear();
    _audioInputHosts.clear();
    _midiInputTracks.clear();
    _monitoredMidiInputs.clear();
    _midiListenGain.clear();
    _groupMonitors.clear();
    _childOwnerMap.clear();
    _containerClipMap.clear();
    _groupBoundsMap.clear();
    _groupLoopRangeMap.clear();
    _faderGainMap.clear();
    _windowFadeMap.clear();
    _wetOnlyKeys.clear();
    _channelModeMap.clear();
    _clipMap.clear();
    _midiClipMap.clear();
    _midiLoopPhaseMap.clear();
    _instrumentMap.clear();
    _bridgeTapMap.clear();
    _bridgeSendMap.clear();
    _bridgeTouchedSends.clear();
    _bridgeKeyedPlugins.clear();
    _bridgeRankedKeys.clear();
    _bridgeTouchedTaps.clear();
    _bridgeTouchedKeyed.clear();
    _bridgeTouchedRanked.clear();
    _bridgePendingWires.clear();
    _monoFoldWanted.clear();
    _monoFoldPending.clear();
    _bridgeDirty = false;
    _objectChainMap.clear();
    _pluginOwnerHost.clear();
    _stemBusMap.clear();
    _stemRouteToMain.clear();
    _stemGainMap.clear();
    _pluginMeters.clear();   // détache les Clients des plugins encore vivants (propriétaires conservés : une vue reste ouverte)
    _stemMeterClients.clear();
    _masterMeterClient.reset();
    _masterStemKey.clear();
    _masterAnchorGain = nullptr;

    // VU master créé tout de suite (dans la master plugin-list → toujours dans le graphe au play).
    [self ensureMasterMeter];
}

// MARK: - Pool de pistes (allocation d'ordonnancement)
//
// La LANE est une donnée d'affichage portée par l'objet : elle ne dit rien au moteur. La PISTE
// est une ressource d'ORDONNANCEMENT, et c'est tout ce qu'elle est ici :
//   • c'est la seule unité que le player racine parallélise (un CombiningNode sérialise TOUS
//     ses TimedNode sur le thread qui le traite) ;
//   • Tracktion crée deux devices d'entrée virtuels par AudioTrack, dont les alias gonflaient
//     Settings.xml jusqu'aux 50 s de démarrage (@see purgeStaleTrackDeviceAliases).
// Elle ne porte donc ni identité ni réglage : ni nom montré, ni plugin, ni volume.
//
// Les deux ne sont reliées que par une POLITIQUE, `trackSlotForKey:lane:`, et par elle seule.
// Politique en vigueur : **un compartiment par (STEM, lane)**. La lane conserve le
// parallélisme d'avant le découplage ; le stem, lui, est ce qui rend les bus de stem possibles
// — un stem est un FolderTrack submix, et l'appartenance d'un objet s'exprime en le posant sur
// une piste QUI EST DANS ce folder. En changer (un pool borné par le nombre de cœurs, un
// compartiment réservé aux objets à forte latence pour que leur rembourrage ne se paie pas sur
// leurs voisins) ne demande de toucher qu'à cette méthode et à `trackForSlot:`.
//
// ⚠️ Ce qu'aucune politique ne doit faire : rendre le nombre de pistes proportionnel au nombre
// d'OBJETS. C'est ce coût-là qu'a supprimé la bascule containerclip ; « une lane = une piste »
// n'en était qu'un proxy commode, et un mauvais (30 lanes visibles = 30 pistes, même si trois
// objets jouent). Le facteur stem borne à (stems × lanes occupées), et les compartiments vides
// sont ramassés.

// Clé du compartiment où doit vivre un objet top-level. Voir la note ci-dessus avant d'y toucher.
//
// Le stem n'est PAS un paramètre : il se DÉDUIT de l'endroit où l'objet vit déjà (@see
// stemKeyForKey:). Même doctrine que pour la piste porteuse — le graphe est la seule vérité,
// une table parallèle ne serait qu'une occasion de dériver. Conséquence utile : changer de lane
// garde l'objet dans son stem, et un objet qui n'a pas encore de piste naît au Main, où
// assignObjects:toStemID: viendra le chercher.
- (OBJTrackSlot)trackSlotForKey:(const std::string&)key lane:(int)lane {
    return { [self stemKeyForKey:key], lane, [self currentRankForKey:key] };
}

static te::Track* objOwningTrack(te::Clip& clip);   // defined below

// The rank is DEDUCED from where the clip lives, like the stem (the doctrine above): the pool track
// is the only truth, so a lane change or a stem change keeps the object at its rank.
- (int)currentRankForKey:(const std::string&)key {
    if (_childOwnerMap.count(key)) return 0;      // a child lives in a container, not on a pool track
    te::Clip* clip = nullptr;
    if (auto it = _clipMap.find(key); it != _clipMap.end())                        clip = it->second.get();
    else if (auto it = _containerClipMap.find(key); it != _containerClipMap.end()) clip = it->second;
    else if (auto it = _midiClipMap.find(key); it != _midiClipMap.end())           clip = it->second.get();
    if (!clip) return 0;
    return [self slotOfTrack:objOwningTrack(*clip)].rank;
}

// Piste d'un compartiment, créée à la demande. C'est le SEUL endroit qui crée des AudioTracks
// pour l'arrangement. Elle ne reçoit AUCUN plugin (support pur) : la chaîne d'un objet vit sur
// son clip, celle d'un stem sur son FolderTrack.
- (te::AudioTrack*)trackForSlot:(const OBJTrackSlot&)slot {
    if (!_edit) return nullptr;

    for (auto& p : _poolTracks)
        if (p.lane == slot.lane && p.stemKey == slot.stemKey && p.rank == slot.rank)
            return p.track;

    // Un compartiment de stem naît DANS le folder du stem : c'est là, et nulle part ailleurs,
    // que se joue l'appartenance. Si le folder n'existe pas (stem pas encore créé côté moteur),
    // on retombe à la racine — le Main — plutôt que de ne rien rendre.
    te::FolderTrack* folder = nullptr;
    if (!slot.stemKey.empty())
        if (auto it = _stemBusMap.find(slot.stemKey); it != _stemBusMap.end())
            folder = it->second;

    auto track = _edit->insertNewAudioTrack(te::TrackInsertPoint(folder, nullptr), nullptr);
    if (!track) return nullptr;
    // Nom de diagnostic uniquement : rien ne le lit, aucune UI ne le montre.
    track->setName(juce::String("Slot ") + juce::String(slot.lane));
    // The rank is read by the graph builder (createClipsNode): a pool track of rank >= 1 waits for
    // every unit of a lower rank. Absent = 0, so a rank-0 track is written exactly as before.
    if (slot.rank > 0) track->state.setProperty(te::objbridge_ids::rank, slot.rank, nullptr);
    _poolTracks.push_back({ folder ? slot.stemKey : std::string(), slot.lane, track.get(), slot.rank });
    // Une piste neuve s'initialise sur le device par défaut, et elle vient de s'insérer EN TÊTE
    // du folder : sans ce rappel, elle devient la sortie du bus (@see applyStemRouting) et
    // rebranche au Main un stem qu'on avait détaché.
    if (folder) [self applyStemRouting:slot.stemKey];
    return track.get();
}

// Compartiment d'une piste du pool (lane -1 si ce n'en est pas une).
- (OBJTrackSlot)slotOfTrack:(te::Track*)track {
    for (auto& p : _poolTracks)
        if (p.track == track)
            return { p.stemKey, p.lane, p.rank };
    return { {}, -1, 0 };
}

// Stem d'un objet, DÉDUIT du folder qui porte sa piste. Chaîne vide = Main (aucun folder).
// Un enfant de groupe rend le stem de son groupe : il vit dans le container, qui vit sur la
// piste du groupe — c'est exactement la règle du modèle (un enfant suit son groupe).
- (std::string)stemKeyForKey:(const std::string&)key {
    te::Track* t = [self trackForKey:key];
    if (!t) return {};
    auto* parent = t->getParentTrack();
    if (!parent) return {};
    for (auto& [stemKey, folder] : _stemBusMap)
        if (folder == parent) return stemKey;
    return {};
}

// Supprime les pistes du pool devenues vides. Un compartiment ne se « ferme » jamais
// explicitement : il se vide quand son dernier objet part (suppression, réallocation, entrée
// dans un groupe, changement de stem). Garder des pistes vides annulerait une partie du gain
// visé — chacune coûte encore ses nœuds dans le graphe. À appeler après tout retrait de clip.
- (void)pruneEmptyPoolTracks {
    if (!_edit) return;
    for (auto it = _poolTracks.begin(); it != _poolTracks.end(); ) {
        te::AudioTrack* t = it->track;
        if (t && t->getClips().isEmpty()) {
            _edit->deleteTrack(t);
            it = _poolTracks.erase(it);
        } else ++it;
    }
}

// Piste qui PORTE ce clip, containers ancêtres traversés. `Clip::getTrack()` ne répond que pour
// un clip posé DIRECTEMENT sur une piste : dans un ContainerClip il renvoie nullptr, puisque le
// parent est le container. On remonte donc de container en container — un ContainerClip est à la
// fois Clip et ClipOwner, c'est ce qui rend la boucle possible.
static te::Track* objOwningTrack(te::Clip& clip) {
    te::Clip* c = &clip;
    while (c) {
        if (auto* t = c->getTrack()) return t;
        c = dynamic_cast<te::ContainerClip*>(c->getParent());
    }
    return nullptr;
}

// Piste Tracktion qui PORTE un objet — DÉDUITE de son clip, jamais mémorisée : le graphe est la
// seule vérité, et une table parallèle ne serait qu'une occasion de dériver. Un clip ou un
// groupe n'a pas de piste à lui, il partage celle de son compartiment ; un enfant de groupe
// remonte jusqu'à la piste qui porte son groupe racine. Seuls les clips MIDI gardent une piste
// dédiée. Sert au rendu offline (bake) et au diagnostic.
- (te::Track*)trackForKey:(const std::string&)key {
    te::Clip* clip = nullptr;
    if (auto it = _clipMap.find(key); it != _clipMap.end())                    clip = it->second.get();
    else if (auto it = _containerClipMap.find(key); it != _containerClipMap.end()) clip = it->second;
    else if (auto it = _midiClipMap.find(key); it != _midiClipMap.end())       clip = it->second.get();
    return clip ? objOwningTrack(*clip) : nullptr;
}

// Propriétaire de clips (ClipOwner) où doit vivre l'objet `key` : le container de son groupe
// s'il est enfant, sinon la piste de son compartiment.
- (te::ClipOwner*)clipOwnerForKey:(const std::string&)key lane:(int)lane {
    if (auto ow = _childOwnerMap.find(key); ow != _childOwnerMap.end())
        if (auto c = _containerClipMap.find(ow->second); c != _containerClipMap.end())
            return c->second;
    return [self trackForSlot:[self trackSlotForKey:key lane:lane]];
}

// Recale l'étendue du ContainerClip d'un groupe sur l'union des positions de ses enfants, avec
// un offset égal à son début (temps local = temps edit → les enfants gardent leurs positions
// absolues). À appeler après TOUTE opération qui bouge, ajoute ou retire un enfant : c'est ce
// qui permet au CombiningNode de la piste de ne traiter que les groupes qui croisent le bloc
// courant (cf le commentaire de kEmptyContainerSpanSecs — sans ça, tout est traité en permanence).
- (void)refreshContainerSpanForKey:(const std::string&)key {
    auto it = _containerClipMap.find(key);
    if (it == _containerClipMap.end() || !it->second) return;
    te::ContainerClip* cc = it->second;

    double start = 0.0, end = 0.0;
    bool bounded = false;

    if (auto bit = _groupBoundsMap.find(key); bit != _groupBoundsMap.end()) {
        // Groupe borné : l'étendue du container EST la fenêtre du modèle. Un enfant qui
        // déborde n'agrandit plus le groupe, il est coupé par ContainerClipNode::process —
        // ré-élargir les bornes le fait réapparaître, comme le faisait ObjWindowFade.
        bounded = true;
        start = bit->second.getStart().inSeconds();
        end   = bit->second.getEnd().inSeconds();
    } else {
        // Groupe infini : enveloppe des enfants. Une étendue « ouverte » ([0, 1e9]) coûterait
        // la paresse du CombiningNode de la piste — le stutter que fe6625a avait corrigé.
        bool any = false;
        for (auto* c : cc->getClips()) {
            if (!c) continue;
            // Un bus d'aux enfant est HORS enveloppe : il ne joue pas de contenu (le graphe
            // le sort des enfants avant de bâtir le CombiningNode), et un aux infini
            // ([0, 1e9]) ferait exploser l'étendue du groupe — la paresse de la lane avec.
            if (auto* sub = dynamic_cast<te::ContainerClip*>(c); sub && sub->isObjAuxBus())
                continue;
            const auto t = c->getPosition().time;
            const double s = t.getStart().inSeconds(), e = t.getEnd().inSeconds();
            if (!any) { start = s; end = e; any = true; }
            else      { start = std::min(start, s); end = std::max(end, e); }
        }
        if (!any) { start = 0.0; end = kEmptyContainerSpanSecs; }
    }

    // Objet MIDI : son container reste ouvert le temps de la QUEUE de l'instrument — le MidiClip
    // finit, lui, à la fin de l'objet (ses note-off y partent), mais la release continue de
    // sonner. @see midiTailForKey:
    if (!bounded) end += [self midiTailForKey:key];

    // Sous le zéro : ramené à 0 (la coupe de tête du container), SAUF sous un groupe bouclé, où
    // le temps local d'un container descend sous le zéro (@see hasLoopingAncestorForKey:, 0058).
    const double rawStart = start;
    const bool trueTime = [self hasLoopingAncestorForKey:key];
    if (!trueTime) start = juce::jmax(0.0, start);
    const double headCut = start - rawStart;   // ≥ 0 ; ce que le clamp a mangé
    if (end <= start) end = start + kEmptyContainerSpanSecs;

    // Boucle (groupes BORNÉS uniquement — un infini n'a pas de fenêtre, rien à dépasser ; un aux
    // n'a pas d'enfants, `_groupLoopRangeMap` n'est jamais posé pour lui) : la plage IN/OUT posée
    // par le modèle (`updateGroupWindow:`) se répète tant que [start,end] la dépasse. Plus de
    // calcul d'enveloppe ici : le modèle Swift fait foi.
    //
    // ⚠️ La plage est en secondes EDIT ABSOLUES, pas locales au groupe — c'est le repère du
    // container, dont l'offset vaut son propre début (temps local = temps edit, les enfants y
    // sont à leur position absolue). Donnée en local, elle désignait une région vide de la
    // timeline et le groupe se taisait ENTIÈREMENT dès qu'il ne commençait pas à 0.
    // @see [[loop-item-plan]]
    te::TimeRange desiredLoop;
    if (bounded) {
        if (auto lit = _groupLoopRangeMap.find(key); lit != _groupLoopRangeMap.end())
            desiredLoop = lit->second;
    }
    if (cc->getLoopRange() != desiredLoop)
        cc->setLoopRange(desiredLoop);

    // OFFSET du container — normalement son propre début (temps local = temps edit, cf. le
    // commentaire d'en-tête). Sous boucle, il se décale de −loopStart. Raison : le repli de
    // ContainerClipNode lit
    //     position locale = loopStart + ((T − (start − offset)) mod longueurBoucle)
    // (tracktion_ContainerClipNode.cpp) — il AJOUTE loopStart AVANT le modulo, ce qui suppose un
    // temps local compté depuis le début du clip. Avec offset = start il recevait T tel quel et
    // partait sur une phase arbitraire (`loopStart + (T mod L)`), le motif jouant décalé de
    // `start mod L` par rapport à ce que l'écran montre. Retrancher loopStart remet la phase
    // d'aplomb : le bord GAUCHE du groupe joue le point IN, et la tranche [IN,OUT] se répète
    // ensuite — même règle que pour un clip audio (@see updatePosition:...:forID:).
    // Le clamp à 0 est la règle, pas l'exception : IN vit DANS le groupe, donc loopStart ≥ start.
    //
    // SOUS LE ZÉRO (constat 5 de l'audit pont 2026-11-16) : le repli se compte depuis le VRAI bord
    // gauche du modèle, pas depuis le 0 où le container a été ramené. La tête coupée avance donc la
    // phase de sa longueur — l'offset reçoit `headCut`, et le motif repart du même point qu'avant
    // d'être tiré sous le zéro. Avant, la plage restait absolue avec un offset −IN : le zéro jouait
    // IN, en retard de la coupe (faux dès que la coupe n'est pas un multiple de la période).
    const double desiredOffset = desiredLoop.isEmpty()
        ? start
        : headCut + juce::jmax(0.0, rawStart - desiredLoop.getStart().inSeconds());

    // La fenêtre de la CHAÎNE suit l'étendue du container — y compris pour un groupe infini, dont
    // l'étendue bouge dès qu'un enfant bouge. Posée AVANT la sortie sèche ci-dessous : celle-ci ne
    // regarde que la géométrie du clip, or les fondus peuvent avoir changé sans qu'elle bouge.
    // Les durées de fondu sont relues sur le plugin lui-même, seul endroit où elles vivent
    // désormais (les fondus DU CLIP d'un container sont tenus à zéro).
    if (auto wit = _windowFadeMap.find(key); wit != _windowFadeMap.end())
        if (auto* wf = dynamic_cast<te::ObjWindowFadePlugin*>(wit->second.get()))
            wf->setWindow(start, end, wf->fadeIn, wf->fadeOut);

    te::ClipPosition pos = cc->getPosition();
    const double curStart = pos.time.getStart().inSeconds();
    const double curEnd   = pos.time.getEnd().inSeconds();
    const double curOff   = pos.offset.inSeconds();
    constexpr double eps = 1.0e-9;
    // Sortie sèche si rien n'a bougé : setPosition déclencherait une reconstruction du graphe.
    if (std::abs(curStart - start) < eps && std::abs(curEnd - end) < eps
        && std::abs(curOff - desiredOffset) < eps)
        return;

    pos.time   = te::TimeRange(te::TimePosition::fromSeconds(start),
                               te::TimePosition::fromSeconds(end));
    pos.offset = te::TimeDuration::fromSeconds(desiredOffset);
    if (trueTime) cc->setPositionAllowingNegativeTime(pos);   // début ET offset négatifs (0058)
    else          cc->setPosition(pos);

    // Un sous-groupe qui s'étend déplace aussi les bornes de son parent.
    if (auto ow = _childOwnerMap.find(key); ow != _childOwnerMap.end())
        [self refreshContainerSpanForKey:ow->second];
}

// Variante « côté enfant » : si l'objet vit dans un groupe, recale l'étendue de ce groupe.
- (void)refreshOwnerContainerSpanFor:(const std::string&)childKey {
    if (auto ow = _childOwnerMap.find(childKey); ow != _childOwnerMap.end())
        [self refreshContainerSpanForKey:ow->second];
}

// Pose la chaîne commune de fin d'un objet sur sa plugin-list hôte : fader ObjGain puis
// ObjWindowFade (fenêtre + fondus post-FX). Les deux sont mémorisés par objectID — la chaîne
// contiendra d'autres ObjGain (gains de voie…), donc « le premier ObjGain » n'est plus un repère.
//
// TOUT objet en reçoit un, container compris. Ça n'a pas toujours été le cas : un GROUPE et un
// AUX s'en passaient, leurs bornes venant de l'étendue du ContainerClip et leurs fondus de
// `createFadeNodeForClip`, appliqué APRÈS la plugin-list. Deux raisons d'y avoir renoncé :
//
//  1. L'INCOHÉRENCE AVEC UN CLIP, dans les deux sens. La queue des FX d'un groupe SANS fondu
//     sonnait au-delà de ses bornes, celle d'un clip était rasée — et un groupe AVEC fondu se
//     comportait comme un clip, puisque `FadeInOutNode` est construit avec
//     `clearSamplesOutsideFade`. Le groupe n'était donc même pas cohérent avec lui-même : poser
//     un fondu changeait le sort de la queue. Et l'envoi, posé en fin de plugin-list, était
//     prélevé AVANT ces fondus-là : un groupe qui s'éteignait alimentait son aux à plein niveau.
//  2. L'objection historique est PÉRIMÉE. ObjWindowFade lit son temps sur
//     `PluginRenderContext::editTime`, que `PluginNode` recule de la latence amont ; ça lui
//     faisait couper les L premiers samples d'un groupe DU TEMPS de la lecture anticipée
//     (patchs 0007/0008), où le matériau du bloc `t` appartenait à `t + L - Lc`. Le patch 0017
//     a abandonné cette lecture anticipée : `automationAdjustmentTime` vaut désormais
//     `-latence` partout, donc le plugin voit le vrai temps d'edit de son matériau.
//
// Règle unique qui en résulte, valable pour tout objet : **la fenêtre coupe la chaîne, fondus
// compris**. Un bus qui doit laisser sonner sa queue se déclare INFINI (fenêtre à 24 h), ce qui
// est exactement ce que le modèle appelle un bus infini.
//
// Corollaire à ne pas oublier côté appelant : les fondus DU CLIP d'un container doivent être
// remis à zéro (@see updateGroupWindow:, updateAuxWindow:), sans quoi ils s'appliqueraient une
// seconde fois par-dessus — fondu au carré.
- (void)installObjectChainTail:(te::PluginList&)pl
                        forKey:(const std::string&)key
                        volume:(float)volumeDb
                           pan:(float)pan
                        window:(te::TimeRange)window
                        fadeIn:(double)fadeIn
                       fadeOut:(double)fadeOut {
    te::Plugin::Ptr fader = insertObjGain(pl);
    if (fader) {
        if (auto* g = dynamic_cast<te::ObjGainPlugin*>(fader.get())) {
            g->setGainDb(volumeDb);
            g->setPan(pan);
        }
        _faderGainMap[key] = fader;
    }

    te::Plugin::Ptr wf = pl.insertPlugin(te::ObjWindowFadePlugin::create(), pl.size());
    if (wf) {
        _windowFadeMap[key] = wf;               // AVANT : setWindowForKey: cherche la clé ici
        // Par setWindowForKey: plutôt qu'en direct, pour que la règle de tête (un objet qui
        // commence sous le zéro) et la mémoire des fondus du modèle valent DÈS LA NAISSANCE de
        // la chaîne — un projet se recharge avec ses objets déjà en place. @see _headCutMap
        [self setWindowForKey:key
                        start:window.getStart().inSeconds()
                          end:window.getEnd().inSeconds()
                       fadeIn:fadeIn fadeOut:fadeOut];
        // A NEW window-fade is born open: an object heard only through its sends gets its gate back.
        [self applyDryGateForKey:key];
    }
    // A rebuilt tail lands AFTER the sends already in the list: put them back where the model wants them.
    [self applySendPositionsForKey:key];
}

// Repose la fenêtre + les fades de l'objet (ObjWindowFade mémorisé). Conserve les fades
// courants si `keepFades` (déplacement/redimensionnement).
- (void)noteHeadCutForKey:(const std::string&)key modelStart:(double)startSecs {
    if (startSecs < 0.0) _headCutMap[key] = -startSecs;
    else                 _headCutMap.erase(key);
}

- (double)headCutForKey:(const std::string&)key {
    auto it = _headCutMap.find(key);
    return it == _headCutMap.end() ? 0.0 : it->second;
}

// TEMPS NÉGATIF DANS UN GROUPE BOUCLÉ (audit pont 2026-11-16, constat 5 ; patch moteur 0058).
// Hors boucle, ce qui passe sous le zéro ne s'entend jamais : on le COUPE en tête (@see
// _headCutMap). Sous un groupe bouclé, si : le motif [IN, OUT] du groupe se répète tel qu'il était,
// y compris sa part tombée sous le zéro quand le groupe y a été tiré (rognage du parent, puis
// parent ramené à 0). Couper en tête l'effaçait — le repli relisait alors autre chose (mesuré :
// a 0,5 / P 2 lisait 2,55…2,90 au lieu de 0,55…0,90). Un descendant d'un groupe bouclé garde donc
// sa VRAIE position, négative comprise, et sa fenêtre et ses fondus entiers : le temps local d'un
// container peut être négatif (Clip::setPositionAllowingNegativeTime, 0058). Rien ne change pour
// un objet qu'aucun groupe bouclé ne contient.
- (BOOL)hasLoopingAncestorForKey:(const std::string&)key {
    auto ow = _childOwnerMap.find(key);
    for (int depth = 0; ow != _childOwnerMap.end() && depth < 64; ++depth) {
        const std::string g = ow->second;
        if (_groupLoopRangeMap.count(g) && _groupBoundsMap.count(g)) return YES;
        ow = _childOwnerMap.find(g);
    }
    return NO;
}

// Le régime d'un objet sous le zéro (coupé en tête ou en vrai temps) dépend de ses ancêtres, que le
// modèle ne repousse pas quand ils changent : rejoue la dernière géométrie connue, du haut vers le
// bas. Seuls les objets SOUS LE ZÉRO changent de régime — les autres sont laissés tels quels.
- (void)reapplyBelowZeroTreeForKey:(const std::string&)key includeSelf:(BOOL)includeSelf {
    std::vector<std::string> order;
    if (includeSelf) order.push_back(key);
    std::vector<std::string> frontier { key };
    while (!frontier.empty()) {
        std::vector<std::string> next;
        for (const auto& parent : frontier)
            for (const auto& [child, owner] : _childOwnerMap)
                if (owner == parent) { order.push_back(child); next.push_back(child); }
        frontier.swap(next);
    }
    for (const auto& k : order) {
        NSString* uid = [NSString stringWithUTF8String:k.c_str()];
        if (auto w = _lastGroupWindowArgs.find(k); w != _lastGroupWindowArgs.end()) {
            const auto a = w->second;
            if (a.start < 0.0)
                [self updateGroupWindow:uid start:a.start end:a.end fadeIn:a.fadeIn fadeOut:a.fadeOut
                            loopEnabled:a.loopEnabled loopStart:a.loopStart loopEnd:a.loopEnd];
        } else if (auto p = _lastPositionArgs.find(k); p != _lastPositionArgs.end()) {
            const auto a = p->second;
            if (a.start < 0.0)
                [self updatePosition:a.start duration:a.duration sourceOffset:a.sourceOffset
                         loopEnabled:a.loopEnabled loopRangeStart:a.loopStart loopRangeEnd:a.loopEnd
                               forID:uid];
        }
    }
}

// La QUEUE d'un objet MIDI : ce qui sonne encore après sa fin, la release des notes coupées par
// le bord droit. Elle n'existait pas — la fenêtre (ObjWindowFade) et l'étendue du container
// tombaient exactement sur la fin de l'objet et coupaient net le son de l'instrument.
// Règles : seulement un objet MIDI qui a un instrument, et sans fondu de sortie (un fondu dessiné
// est une coupe voulue) ; durée = celle que l'instrument annonce (getTailLength, plafonnée à
// 10 s), sinon 3 s — la plupart des instruments annoncent 0. Le modèle n'en sait rien : l'objet
// garde sa durée, seul le moteur laisse sonner.
- (double)midiTailForKey:(const std::string&)key {
    if (!_midiClipMap.count(key)) return 0.0;
    auto iit = _instrumentMap.find(key);
    if (iit == _instrumentMap.end() || !iit->second) return 0.0;
    if (auto fit = _modelFadeMap.find(key); fit != _modelFadeMap.end() && fit->second.second > 0.0)
        return 0.0;
    const double announced = iit->second->getTailLength();
    if (announced > 0.0 && std::isfinite(announced)) return juce::jmin(10.0, announced);
    return 3.0;
}

// Repose la fenêtre et l'étendue d'un objet MIDI après un changement de ce dont dépend sa queue
// (instrument posé ou retiré, fondu de sortie). No-op hors objet MIDI.
- (void)refreshMidiTailForKey:(const std::string&)key {
    auto mit = _midiClipMap.find(key);
    if (mit == _midiClipMap.end() || !mit->second) return;
    const auto t = mit->second->getPosition().time;
    double fi = 0.0, fo = 0.0;
    if (auto it = _modelFadeMap.find(key); it != _modelFadeMap.end()) { fi = it->second.first; fo = it->second.second; }
    [self setWindowForKey:key start:t.getStart().inSeconds() end:t.getEnd().inSeconds() fadeIn:fi fadeOut:fo];
    [self refreshContainerSpanForKey:key];
}

- (void)setWindowForKey:(const std::string&)key
                  start:(double)startSecs
                    end:(double)endSecs
                 fadeIn:(double)fadeIn
                fadeOut:(double)fadeOut {
    auto it = _windowFadeMap.find(key);
    if (it == _windowFadeMap.end()) return;

    // Un objet qui commence sous le zéro de la timeline (@see _headCutMap). La fenêtre se pose à
    // 0 — il n'y a pas d'avant — et le FONDU D'ENTRÉE perd exactement ce qui est passé dessous :
    // sa FIN, l'instant du plein niveau, est un point DANS la matière et ne doit pas bouger.
    // Même règle que `EditViewModel.fadeInAnchoredAtEnd` côté Swift, et pour la même raison : le
    // laisser entier ferait redémarrer le fondu au zéro, donc arriver au niveau trop tard.
    //
    // La coupe vient de l'appel quand il porte encore le début du modèle (updateGroupWindow:,
    // updateAuxWindow:), et de la table quand elle a déjà été appliquée à l'étendue du clip
    // qu'on relit ici (updateFadeIn:fadeOut:forID:). Jamais des deux : le clamp du début est
    // inconditionnel et ne dépend pas de la provenance.
    // Sauf sous un groupe bouclé : là le temps local descend sous le zéro et l'objet garde sa
    // fenêtre et son fondu entiers (@see hasLoopingAncestorForKey:, 0058).
    const bool trueTime = [self hasLoopingAncestorForKey:key];
    const double headCut = trueTime ? 0.0
                         : (startSecs < 0.0 ? -startSecs : [self headCutForKey:key]);
    _modelFadeMap[key] = { fadeIn, fadeOut };   // AVANT de raccourcir : le modèle fait foi
    if (!trueTime) startSecs = juce::jmax(0.0, startSecs);
    fadeIn    = juce::jmax(0.0, fadeIn - headCut);

    // Objet MIDI sans fondu de sortie : la fenêtre s'étend de la queue de l'instrument, refermée
    // par 50 ms de fondu pour qu'une queue encore audible ne finisse pas sur un clic. Un fondu de
    // sortie dessiné reste, lui, la coupe voulue. @see midiTailForKey:
    const double tail = [self midiTailForKey:key];
    if (tail > 0.0) {
        endSecs += tail;
        fadeOut  = juce::jmin (0.05, tail);
    }

    if (_playbackEditDepth > 0) {
        _heldWindows[key] = { startSecs, endSecs, fadeIn, fadeOut };
        return;
    }
    if (auto* w = dynamic_cast<te::ObjWindowFadePlugin*>(it->second.get()))
        w->setWindow(startSecs, endSecs, fadeIn, fadeOut);
}

// Invariants d'un clip wave fraîchement créé dans ce modèle :
//  • pas de time-stretch (aucune lib activée dans ce build — sinon StretchSegment jassert) :
//    ni autoTempo ni autoPitch. `ClipOwner` pose autoPitch=true dès que le fichier porte une
//    note racine (chunk `acid` d'un WAV, `basc` d'un AIFF…) ; EditNodeBuilder construit alors
//    un PitchAdjustReader (SyncPitch::yes) sur un time-stretch inexistant → pointeur nul,
//    plantage au premier rendu (« Guiro Piola 1.wav »).
//
// Le proxy n'est PLUS interdit dans un groupe : l'assert(!acb->canUseProxy()) vivait dans la
// branche USE_DYNAMIC_OFFSET_CONTAINER_CLIP de createNodeForContainerClip, abandonnée à
// l'étape 1. Les enfants passent maintenant par createNodeForClips → createNodeForAudioClip,
// le chemin ordinaire, donc la lecture inversée y marche comme sur une piste.
// Le proxy ne sert ici qu'à deux choses : décoder un format compressé (MP3, FLAC…) et relancer
// la lecture une fois le rendu inversé prêt — le time-stretch est désactivé et le pitch est
// mort (cf. MARK: - Reverse). Partout ailleurs il ne fait qu'une chose : après chaque changement
// du clip, son minuteur (AudioClipBase::timerCallback) finit par restartPlayback, soit un SECOND
// rebuild complet du graphe sur le thread principal (~70 ms sur PERREO WUB 2), qui gelait
// l'interface une deuxième fois après chaque coupe en lecture. À rappeler quand l'inversion change.
static void updateProxyUse(te::AudioClipBase& clip) {
    const te::AudioFile original(clip.edit.engine, clip.getOriginalFile());
    const bool needed = clip.getIsReversed() || original.getInfo().needsCachedProxy;
    if (clip.canUseProxy() != needed) clip.setUsesProxy(needed);
}

static void configureFreshClip(const te::WaveAudioClip::Ptr& clip, const te::ClipPosition& pos,
                               double speed, bool reversed) {
    clip->setAutoTempo(false);
    clip->setAutoPitch(false);   // cf. invariant ci-dessus : une note racine du fichier l'active d'office
    clip->setTimeStretchMode(te::TimeStretcher::disabled);
    // Explicite et non hérité de `getClipDefaults` : un clip posé dans un container (groupe), ou
    // un projet rouvert, ne passe pas par le chemin des défauts de `ClipOwner`.
    clip->setResamplingQuality(objDefaultResamplingQuality());
    if (reversed) clip->setIsReversed(true);
    updateProxyUse(*clip);
    if (speed != 1.0) clip->setSpeedRatio(speed);
    clip->setPosition(pos);   // EN DERNIER : les appels ci-dessus redimensionnent le clip
}

// MARK: - CRUD live

- (void)addSoundObject:(OBJSoundObjectData*)data withID:(NSString*)uuid {
    if (!_edit) return;

    // Idempotent : supprimer l'éventuel track existant pour cet UUID
    [self removeSoundObjectWithID:uuid];

    juce::File audioFile(juce::String::fromUTF8([data.filePath UTF8String]));
    if (!audioFile.existsAsFile()) {
        NSLog(@"[OBJ] addSoundObject: file not found: %@", data.filePath);
        return;
    }

    te::AudioFile tracktionFile(*_engine, audioFile);
    double fileLength = tracktionFile.getLength();
    if (fileLength <= 0) {
        NSLog(@"[OBJ] addSoundObject: zero-length/unsupported: %@", data.filePath);
        return;
    }

    // A clip of NO length is no clip at all. It used to fall back on the whole file — so a
    // degenerate object (0 s in the model, invisible on the timeline) was heard in full: the
    // 18 December 2026 "stacked kicks". The model is the authority on the window; a zero there
    // plays nothing, like a missing file (@see SliverFloor on the Swift side).
    if (!(data.duration > 0)) {
        NSLog(@"[OBJ] addSoundObject: zero-length window, nothing created: %@", uuid);
        return;
    }
    double clipDuration = data.duration;
    std::string key([uuid UTF8String]);

    // Le clip se pose sur la piste de son compartiment (créée à la demande), ou dans le
    // ContainerClip de son groupe si l'appelant l'y a déjà rattaché.
    te::ClipOwner* owner = [self clipOwnerForKey:key lane:(int)data.lane];
    if (!owner) return;
    const bool insideContainer = (_childOwnerMap.find(key) != _childOwnerMap.end());

    te::ClipPosition pos;
    pos.time = te::TimeRange(
        te::TimePosition::fromSeconds(data.startTime),
        te::TimePosition::fromSeconds(data.startTime + clipDuration)
    );
    pos.offset = te::TimeDuration::fromSeconds(juce::jmax(0.0, data.sourceOffset));

    auto clip = te::insertWaveClip(*owner, audioFile.getFileNameWithoutExtension(),
                                   audioFile, pos, te::DeleteExistingClips::no);
    if (!clip) return;

    // ⚠️ INVARIANT « clip sans time-stretch » — à appliquer à TOUT clip fraîchement créé
    // (ici, à la migration dans un container, et au split).
    // Ce build n'a aucune lib de time-stretch activée → defaultMode == disabled. Si on laisse
    // l'autoTempo/autoPitch/timeStretchMode par défaut, Tracktion demande un proxy time-stretché
    // et StretchSegment appelle timestretcher.initialise(mode=disabled) → !isInitialised() →
    // jassert/EXC_BREAKPOINT (tracktion_AudioClipBase.cpp) ; autoPitch (activé par une note
    // racine du fichier) fait construire un PitchAdjustReader sur un time-stretch nul.
    // Invariant : ni autoTempo ni autoPitch.
    configureFreshClip(clip, pos, 1.0, false);

    _clipMap[key] = clip;

    // La chaîne propre à l'objet (FX user + fader + fenêtre/fades) vit sur la CLIP
    // plugin-list : la piste est partagée par toute la lane, elle ne peut rien porter de
    // spécifique. C'est ce qui impose une chaîne LINÉAIRE (pas de RackInstance sur un clip).
    if (auto* pl = clip->getPluginList()) {
        [self installObjectChainTail:*pl forKey:key
                              volume:data.volume pan:data.pan
                              window:pos.time fadeIn:data.fadeIn fadeOut:data.fadeOut];
        // Le choix de canal (clip stéréo) vient AVEC le clip : un objet recréé (undo qui
        // reconstruit, collage, chargement d'un projet) naît déjà dans son mode.
        [self applyChannelMode:(int)data.channelMode toList:*pl forKey:key];
    }

    // Un enfant qui arrive étend son groupe.
    if (insideContainer) [self refreshOwnerContainerSpanFor:key];

    auto fileName = audioFile.getFileName();
    NSLog(@"[OBJ] addSoundObject: %s lane=%ld start=%.2f dur=%.2f off=%.2f%s",
          fileName.toRawUTF8(), (long)data.lane, data.startTime, clipDuration, data.sourceOffset,
          insideContainer ? " (dans un groupe)" : "");
}

// MARK: - Source file changed on disk

// Tracktion keys everything it derives from a file by the HASH OF ITS PATH, never by its content or
// its mtime: the reversed copy of a clip (`RenderManager::getAudioFileForHash(... clip->getHash())`,
// `getHash()` being path ^ reversed), and the cached proxy of a compressed source
// (`getProxyFileToCreate(false)`). Both live in the Edit's temp folder and are reused by name — so a
// clip re-created on a file that has changed would find the OLD render and play it, silently.
// Deleting them first is what makes the new clip render again. `AudioFile::deleteFile` also
// releases the cached readers on the file. Then `forceFileUpdate` re-parses the source's info: the
// length `addSoundObject` reads comes from that cache, not from the disk.
//
// ARA clips are left alone: their audio source is analysed once and the user's retouches live in
// the plugin; relaunching the analysis would throw them away (the caller does not touch them
// either).
- (void)refreshSourceFileAtPath:(NSString*)path {
    if (!_edit || !_engine || path.length == 0) return;
    juce::File source(juce::String::fromUTF8([path UTF8String]));
    const juce::File tempDir = _edit->getTempDirectory(false);
    int purged = 0;
    for (auto& entry : _clipMap) {
        te::WaveAudioClip::Ptr clip = entry.second;
        if (!clip || clip->getOriginalFile() != source || clip->isUsingARA()) continue;
        if (tempDir != juce::File()) {
            te::AudioFile reversed = te::RenderManager::getAudioFileForHash(*_engine, tempDir, clip->getHash());
            if (reversed.getFile().existsAsFile()) { reversed.deleteFile(); ++purged; }
        }
        te::AudioFile proxy = clip->getProxyFileToCreate(false);
        if (proxy.getFile().existsAsFile()) { proxy.deleteFile(); ++purged; }
    }
    _engine->getAudioFileManager().forceFileUpdate(te::AudioFile(*_engine, source));
    NSLog(@"[OBJ] refreshSourceFile: %@ (%d render(s) dropped)", path, purged);
}

- (void)relocateSourceFilesFrom:(NSArray<NSString*>*)oldFolders to:(NSString*)newFolder {
    if (!_edit || !_engine) return;
    const juce::File target(juce::String::fromUTF8([newFolder UTF8String]));
    int moved = 0;
    for (auto& entry : _clipMap) {
        te::WaveAudioClip::Ptr clip = entry.second;
        if (!clip || clip->isUsingARA()) continue;
        const juce::File source = clip->getOriginalFile();
        for (NSString* folder in oldFolders) {
            const juce::File old(juce::String::fromUTF8([folder UTF8String]));
            if (!source.isAChildOf(old)) continue;
            const juce::File file = target.getChildFile(source.getRelativePathFrom(old));
            if (!file.existsAsFile()) break;
            _engine->getAudioFileManager().forceFileUpdate(te::AudioFile(*_engine, file));
            clip->getSourceFileReference().setToFile(file, te::SourceFileReference::PathStyle::alwaysAbsolute, false);
            updateProxyUse(*clip);
            ++moved;
            break;
        }
    }
    NSLog(@"[OBJ] relocateSourceFiles: %d clip(s) -> %@", moved, newFolder);
}

// A volume is about to go. The caller has just removed the clips that read it (@see
// EditViewModel+VolumeEject); what still holds a descriptor on those files is the PLAYBACK GRAPH — its
// WaveNodes own `AudioFileCache::Reader`s — and the engine's per-file handles. The graph is rebuilt
// synchronously (the same pair `endPlaybackEdit` uses: `restartPlayback` arms the damper,
// `dispatchPendingUpdatesSynchronously` fires it), and the old nodes are destroyed with the old graph.
// Not a guarantee at this call's return: the player's lock-free slot keeps the REPLACED graph alive until
// the audio thread has swapped to the new one and somebody frees the slot — engine patch 0054's
// `releaseStalePlaybackGraph`, which `-releaseStalePlaybackGraph` exposes and the caller repeats while it
// polls the process's descriptors (`OpenFileProbe`), giving up after a short while. Without it the old
// graph (and the readers its nodes own) lingered until the NEXT rebuild, whatever that was: a normal eject
// was refused "Resource busy" exactly as before the fix.
- (void)releaseAudioReadersForPaths:(NSArray<NSString*>*)paths {
    if (!_edit || !_engine) return;
    _edit->restartPlayback();
    _edit->dispatchPendingUpdatesSynchronously();
    [self releaseStalePlaybackGraph];
    for (NSString* path in paths) {
        if (path.length == 0) continue;
        _engine->getAudioFileManager().releaseFile(te::AudioFile(*_engine, juce::File(juce::String::fromUTF8([path UTF8String]))));
    }
    NSLog(@"[OBJ] releaseAudioReaders: %lu file(s)", (unsigned long)paths.count);
}

// Frees the playback graph a rebuild replaced, once the audio thread is on the new one (nothing stale before
// that: it does nothing). Cheap; main thread. @see -releaseAudioReadersForPaths:
- (void)releaseStalePlaybackGraph {
    if (!_edit) return;
    if (auto* context = _edit->getCurrentPlaybackContext())
        context->releaseStalePlaybackGraph();
}

// MARK: - MIDI (clip MIDI + instrument virtuel)
//
// Un objet MIDI = UN ContainerClip dont l'unique enfant est un te::MidiClip, l'instrument
// virtuel en index 0 de la plugin-list du CONTAINER : [Instrument, FX…, ObjGain, ObjWindowFade].
// Le MIDI sort du container (ContainerClipNode passe pc.buffers.midi à son player local) et
// traverse cette chaîne — l'instrument le convertit en audio, le reste le traite.
//
// Pourquoi un container par objet MIDI, et pas le MidiClip nu sur la piste comme avant :
//   • un MidiClip n'est pas un AudioClipBase — il n'a NI plugin-list NI fades, donc sa chaîne
//     devait vivre ailleurs. Sur une piste dédiée, ça coûtait une piste par clip MIDI (et un
//     instrument tournant sur TOUS les blocs de la session, pas seulement sa fenêtre) ;
//   • et surtout un tel clip ne pouvait pas entrer dans le container d'un groupe : il restait
//     audible mais hors du bus, donc le bake d'un groupe qui en contenait perdait le MIDI.
// Avec le container, un objet MIDI est un objet comme les autres : chaîne, fenêtre, fondus,
// lane, groupe, aux, bake, objet consolidé. @see canContainMIDI (patch moteur 0021)
//
// L'instrument NE PEUT PAS être posé sur le container d'un groupe qui porte aussi des enfants
// audio : un VSTi ÉCRIT son buffer, il ne l'additionne pas — il écraserait leur somme. D'où
// « un container par objet MIDI », dont le contenu est exactement un MidiClip.

- (void)addMidiClip:(OBJSoundObjectData*)data withID:(NSString*)uuid {
    if (!_edit) return;
    std::string key([uuid UTF8String]);
    if (_containerClipMap.count(key)) return;   // idempotent

    double clipDuration = (data.duration > 0) ? data.duration : 4.0;
    te::TimeRange range(
        te::TimePosition::fromSeconds(data.startTime),
        te::TimePosition::fromSeconds(data.startTime + clipDuration));

    te::ClipOwner* owner = [self clipOwnerForKey:key lane:(int)data.lane];
    if (!owner) return;

    auto* raw = te::insertNewClip(*owner, te::TrackItem::Type::container, range);
    auto* cc  = dynamic_cast<te::ContainerClip*>(raw);
    if (!cc) { NSLog(@"[OBJ] addMidiClip: création du container refusée (%@)", uuid); return; }

    juce::String shortID = juce::String::fromUTF8(key.c_str()).substring(0, 8);
    cc->setName("MIDI " + shortID);   // ASCII only (String(const char*) assert sur du non-ASCII)
    cc->setAutoTempo(false);          // Objekat raisonne en secondes, comme pour un groupe

    auto clip = te::insertMIDIClip(*cc, juce::String("MIDI"), range);
    if (!clip) {
        NSLog(@"[OBJ] addMidiClip: le container refuse le clip MIDI (%@)", uuid);
        cc->removeFromParent();
        return;
    }

    _containerClipMap[key] = cc;
    _midiClipMap[key]      = clip;

    // Chaîne complète AVEC ObjWindowFade, contrairement au container d'un groupe : ici la
    // fenêtre est celle du clip et c'est elle qui coupe la queue de l'instrument à la fin de
    // l'objet — exactement ce que faisait la chaîne de piste avant. Un groupe, lui, laisse
    // volontairement sonner cette queue. @see installObjectChainTail
    if (auto* pl = cc->getPluginList())
        [self installObjectChainTail:*pl forKey:key
                              volume:data.volume pan:data.pan
                              window:range fadeIn:data.fadeIn fadeOut:data.fadeOut];

    [self refreshContainerSpanForKey:key];

    NSLog(@"[OBJ] addMidiClip: %@ lane=%ld start=%.2f dur=%.2f (container)",
          uuid, (long)data.lane, data.startTime, clipDuration);
}

- (void)setMidiNotes:(NSArray<NSDictionary*>*)notes expressions:(NSArray<NSDictionary*>*)expressions forID:(NSString*)uuid {
    auto it = _midiClipMap.find(std::string([uuid UTF8String]));
    if (it == _midiClipMap.end()) return;

    auto& seq = it->second->getSequence();
    seq.clear(nullptr);
    for (NSDictionary* n in notes) {
        int    pitch = [n[@"pitch"]  intValue];
        double start = [n[@"start"]  doubleValue];
        double len   = [n[@"length"] doubleValue];
        int    vel   = n[@"velocity"] ? [n[@"velocity"] intValue] : 100;
        seq.addNote(pitch,
                    te::BeatPosition::fromBeats(start),
                    te::BeatDuration::fromBeats(len),
                    vel, 0, nullptr);
    }
    // Tracktion keeps every controller value on 14 bits: the 7-bit ones are shifted up.
    for (NSDictionary* e in expressions) {
        const int type = [e[@"type"] intValue], meta = [e[@"note"] intValue];
        const int shift = type == te::MidiControllerEvent::pitchWheelType ? 0 : 7;
        NSArray<NSNumber*>* pts = e[@"points"];
        for (NSUInteger i = 0; i + 1 < pts.count; i += 2)
            seq.addControllerEvent(te::BeatPosition::fromBeats([pts[i] doubleValue]), type,
                                   [pts[i + 1] intValue] << shift, meta, nullptr);
    }
    NSLog(@"[OBJ] setMidiNotes: %@ → %lu notes", uuid, (unsigned long)notes.count);
}

// Boucle d'un clip MIDI : le motif de notes entre [startBeats, endBeats] se répète tant que la
// fenêtre de l'objet le dépasse — mécanisme NATIF de te::MidiClip (setLoopRangeBeats, consommé
// par LoopingMidiNode/MidiNode selon canUseProxy), indépendant du container qui l'héberge : pas
// de lien avec _groupLoopRangeMap/refreshContainerSpanForKey (réservés aux GROUPES). La fenêtre
// elle-même (ce qui est audible du motif bouclé) reste posée par ObjWindowFade, inchangée ici.
// @see [[loop-item-plan]]
// PHASE : le bord gauche du clip peut tomber au milieu d'un cycle (un rognage, une coupe : le motif
// reste ancré). LoopingMidiNode lit `loopStart + fmod(position dans le clip + offset, période)` :
// l'offset du clip EST la phase, ajoutée à la coupe de tête (@see offsetOfMidiClipForKey:).
- (void)setMidiLoop:(BOOL)enabled startBeats:(double)startBeats endBeats:(double)endBeats
         phaseBeats:(double)phaseBeats forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto it = _midiClipMap.find(key);
    if (it == _midiClipMap.end()) return;
    auto& clip = it->second;
    if (enabled && endBeats > startBeats) {
        if (phaseBeats > 0.0) _midiLoopPhaseMap[key] = phaseBeats;
        else                  _midiLoopPhaseMap.erase(key);
        clip->setLoopRangeBeats(te::BeatRange(
            te::BeatPosition::fromBeats(startBeats),
            te::BeatPosition::fromBeats(endBeats)));
    } else {
        _midiLoopPhaseMap.erase(key);
        if (!clip->isLooping()) return;
        // `disableLooping` raccourcit le clip à UNE période et réécrit son offset : la fenêtre est
        // celle du modèle, elle se remet telle quelle.
        const auto pos = clip->getPosition();
        clip->disableLooping();
        clip->setPosition(pos);
    }
    clip->setOffset([self offsetOfMidiClipForKey:key]);
}

// L'offset d'un clip MIDI : ce qu'il a sous le zéro de la timeline, plus la phase de sa boucle (en
// beats, convertie au tempo du début du clip, comme le moteur la relit : `getOffsetInBeats`).
- (te::TimeDuration)offsetOfMidiClipForKey:(const std::string&)key {
    double secs = [self headCutForKey:key];
    auto phase = _midiLoopPhaseMap.find(key);
    auto clip  = _midiClipMap.find(key);
    if (phase != _midiLoopPhaseMap.end() && clip != _midiClipMap.end() && clip->second && _edit)
        secs += phase->second
              / _edit->tempoSequence.getBeatsPerSecondAt(clip->second->getPosition().getStart());
    return te::TimeDuration::fromSeconds(secs);
}

// Mute natif d'un clip MIDI (voir le commentaire du .h). `Clip::setMuted` écrit la propriété `mute`
// de l'arbre du clip ; les nœuds MidiNode / LoopingMidiNode la lisent en temps réel.
- (void)setMidiClipMuted:(BOOL)muted forID:(NSString*)uuid {
    auto it = _midiClipMap.find(std::string([uuid UTF8String]));
    if (it == _midiClipMap.end()) return;
    it->second->setMuted(muted ? true : false);
}

- (BOOL)isMidiClipMutedForID:(NSString*)uuid {
    auto it = _midiClipMap.find(std::string([uuid UTF8String]));
    if (it == _midiClipMap.end()) return NO;
    return it->second->isMuted() ? YES : NO;
}

- (BOOL)hasMidiClipForID:(NSString*)uuid {
    return _midiClipMap.find(std::string([uuid UTF8String])) != _midiClipMap.end() ? YES : NO;
}

// Un arbre PLUGIN sérialisé (`getPluginStateXML`) porte l'`id` — l'EditItemID — de l'instance
// D'ORIGINE, avec ses params et son chunk. L'insérer tel quel enregistre un SECOND EditItem
// sous le même id : `Edit::addItem` assert, le registre `knownEditItems` ne retient que le
// dernier venu, et l'instance d'origine devient introuvable par id. C'est ce qui se produisait
// à chaque duplication / coupe / collage d'un objet portant des plugins, et à chaque
// recompilation de rack depuis un état sauvé.
//
// On renumérote donc tout le sous-arbre. `remapIDs` — et pas un simple retrait de la propriété
// — parce qu'il réécrit AUSSI les références internes (macro-paramètres, assignations de
// modifieurs) : les supprimer les casserait, les garder les ferait pointer chez le voisin.
- (void)freshenItemIDsInTree:(juce::ValueTree&)tree {
    if (!_edit || !tree.isValid()) return;
    te::EditItemID::remapIDs(tree, nullptr, *_edit);
}

// Résout une description de plugin (état sauvé, ou knownPluginList + findAllTypesForFile +
// fallback) et l'insère dans `list` à `index`. Variante isolée de -addPlugin: pour pouvoir
// forcer l'index 0 (instrument). Retourne le Plugin::Ptr inséré, ou nullptr.
- (te::Plugin::Ptr)insertResolvedPlugin:(NSDictionary*)pluginInfo
                               stateXML:(NSString*)stateXML
                                   into:(te::PluginList&)list
                                atIndex:(int)index {
    NSString* identifier = pluginInfo[@"identifier"];
    NSString* format     = pluginInfo[@"format"];
    NSString* pluginName = pluginInfo[@"name"] ?: @"?";
    if (!identifier || !format) return nullptr;

    juce::String fmtStr(juce::String::fromUTF8([format UTF8String]));
    juce::String idStr(juce::String::fromUTF8([identifier UTF8String]));

    if (stateXML.length > 0) {
        if (auto xml = juce::parseXML(juce::String::fromUTF8([stateXML UTF8String]))) {
            juce::ValueTree savedTree = juce::ValueTree::fromXml(*xml);
            if (savedTree.isValid() && savedTree.hasType(juce::Identifier("PLUGIN"))) {
                // CONSIGNE : ce plugin vient peut-être d'être retiré à l'identique (aller-retour
                // d'emballage, de matérialisation, de coupe, d'annulation). Le reprendre vivant
                // évite un chargement d'AU complet sur le thread principal. Réinsérer SON arbre
                // rend le même objet — @see OBJParkedPlugin.
                if (auto parked = [self takeParkedPluginMatching:savedTree]) {
                    if (auto p = list.insertPlugin(parked->state, index)) {
                        [self reassertWantedState:savedTree onTakenPlugin:p];
                        NSLog(@"[PERF] plugin « %@ » repris de la consigne (aucun chargement)",
                              pluginName);
                        return p;
                    }
                    // Refusé par la liste (limite, type incompatible) : on relâche et on charge
                    // normalement plus bas.
                }
                [self freshenItemIDsInTree:savedTree];   // sinon on vole son id à l'instance source
                if (auto p = list.insertPlugin(savedTree, index)) {
                    // Idem que dans le compilateur de rack : un AU peut avoir ignoré sa
                    // restauration d'état faute d'être initialisé → on revérifie plus tard.
                    [self schedulePluginStateReassert:p fromTree:savedTree];
                    return p;
                }
            }
        }
    }

    if (fmtStr == "TracktionInternal") {
        juce::ValueTree pt("PLUGIN");
        pt.setProperty("type", idStr, nullptr);
        return list.insertPlugin(pt, index);
    }

    auto& kl = _engine->getPluginManager().knownPluginList;
    juce::PluginDescription foundDesc;
    bool found = false;
    for (int i = 0; i < kl.getNumTypes(); i++) {
        auto* d = kl.getType(i);
        if (!d || d->pluginFormatName != fmtStr) continue;
        bool match = (d->fileOrIdentifier == idStr);
        if (!match && fmtStr == "AudioUnit") {
            juce::String bare = d->fileOrIdentifier.fromLastOccurrenceOf(":", false, false)
                                                   .fromLastOccurrenceOf("/", false, false);
            juce::String qb   = idStr.fromLastOccurrenceOf(":", false, false)
                                     .fromLastOccurrenceOf("/", false, false);
            match = (bare == qb && !bare.isEmpty());
        }
        if (match) { foundDesc = *d; found = true; break; }
    }
    {
        auto& fmgr = _engine->getPluginManager().pluginFormatManager;
        for (int fi = 0; fi < fmgr.getNumFormats(); fi++) {
            auto* fmt = fmgr.getFormat(fi);
            if (!fmt || fmt->getName() != fmtStr) continue;
            juce::String searchId = (fmtStr == "AudioUnit" && !idStr.startsWith("AudioUnit:"))
                                    ? "AudioUnit:" + idStr : idStr;
            juce::OwnedArray<juce::PluginDescription> realTypes;
            fmt->findAllTypesForFile(realTypes, searchId);
            if (!realTypes.isEmpty()) {
                foundDesc = *realTypes[0];
                juce::String targetName(juce::String::fromUTF8([pluginName UTF8String]));
                for (auto* rd : realTypes) if (rd->name == targetName) { foundDesc = *rd; break; }
                kl.addType(foundDesc);
                [self savePluginCache];
                found = true;
            } else if (fmtStr == "AudioUnit" && objAUv3Description(idStr, foundDesc)) {
                // AUv3 : JUCE ne rend rien sur ce thread (@see objAUv3Description).
                kl.addType(foundDesc);
                [self savePluginCache];
                found = true;
            }
            break;
        }
    }
    if (!found || foundDesc.fileOrIdentifier.isEmpty()) {
        foundDesc.name             = juce::String::fromUTF8([pluginName UTF8String]);
        foundDesc.pluginFormatName = fmtStr;
        foundDesc.fileOrIdentifier = idStr;
        foundDesc.uniqueId         = 0;
        foundDesc.numInputChannels  = 2;
        foundDesc.numOutputChannels = 2;
    }
    auto tree = te::ExternalPlugin::create(*_engine, foundDesc);
    return list.insertPlugin(tree, index);
}

- (NSString* _Nullable)setInstrument:(NSDictionary*)pluginInfo
                          forObjectID:(NSString*)uuid
                             stateXML:(NSString* _Nullable)stateXML {
    if (!_edit) return nil;
    std::string key([uuid UTF8String]);
    // L'instrument vit en tête de la chaîne de l'objet, c'est-à-dire sur la plugin-list de son
    // ContainerClip — le même endroit que ses FX. @see addMidiClip:withID:
    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) {
        NSLog(@"[OBJ] setInstrument: objet MIDI '%@' introuvable", uuid);
        return nil;
    }

    // Remplace l'instrument courant (slot index 0), s'il existe.
    [self removeInstrumentForObjectID:uuid];

    auto ptr = [self insertResolvedPlugin:pluginInfo stateXML:stateXML
                                     into:*pl atIndex:0];
    if (!ptr) {
        NSLog(@"[OBJ] setInstrument: ECHEC '%@'", pluginInfo[@"name"]);
        return nil;
    }

    _instrumentMap[key] = ptr;
    NSString* pluginKey = pluginInfo[@"pluginKey"];
    std::string pk = pluginKey ? std::string([pluginKey UTF8String]) : (key + ":instr");
    _pluginMap[pk] = ptr;
    [self attachProbeIfWanted:pk plugin:ptr];
    [self refreshMidiTailForKey:key];
    NSLog(@"[OBJ] setInstrument: %@ ← %@ (index 0)", uuid, pluginInfo[@"name"]);
    return [NSString stringWithUTF8String:pk.c_str()];
}

// Plusieurs instruments EN PARALLÈLE sur un objet MIDI (ou un groupe hôte) : un bloc parallèle en
// tête de chaîne, une branche par instrument. Chaque branche part de la même entrée — le MIDI de
// l'objet (le ConnectedNode transporte audio ET MIDI) — et les sorties se somment ; un instrument
// ÉCRIT son buffer, c'est donc la somme du bloc et non une chaîne qui pouvait les réunir. Chaque
// instance est enregistrée dans _pluginMap sous sa clé (bypass, éditeur, paramètres, lien, comme
// un instrument seul) ; _instrumentMap pointe le BLOC. Un seul instrument = setInstrument:, sans
// bloc (rien ne change pour l'existant) ; aucun = retrait. Rend les clés, dans l'ordre.
- (NSArray<NSString*>*)setInstruments:(NSArray<NSDictionary*>*)infos forObjectID:(NSString*)uuid {
    if (!_edit) return @[];
    if (infos.count == 0) { [self removeInstrumentForObjectID:uuid]; return @[]; }
    if (infos.count == 1) {
        NSString* k = [self setInstrument:infos[0] forObjectID:uuid stateXML:infos[0][@"stateXML"]];
        return k ? @[k] : @[];
    }
    std::string key([uuid UTF8String]);
    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) { NSLog(@"[OBJ] setInstruments: objet MIDI '%@' introuvable", uuid); return @[]; }
    [self removeInstrumentForObjectID:uuid];

    auto blockPtr = pl->insertPlugin(te::ObjParallelBlockPlugin::create(), 0);
    auto* block = dynamic_cast<te::ObjParallelBlockPlugin*>(blockPtr.get());
    if (!block) { NSLog(@"[OBJ] setInstruments: bloc refusé (%@)", uuid); return @[]; }

    NSMutableArray<NSString*>* keys = [NSMutableArray array];
    for (NSDictionary* info in infos) {
        te::PluginList* br = block->addBranch();
        if (!br) continue;
        auto ptr = [self insertResolvedPlugin:info stateXML:info[@"stateXML"] into:*br atIndex:0];
        if (!ptr) { NSLog(@"[OBJ] setInstruments: ECHEC '%@'", info[@"name"]); continue; }
        NSString* pluginKey = info[@"pluginKey"];
        std::string pk = pluginKey ? std::string([pluginKey UTF8String]) : (key + ":instr" + std::to_string(keys.count));
        _pluginMap[pk] = ptr;
        [self attachProbeIfWanted:pk plugin:ptr];
        [keys addObject:[NSString stringWithUTF8String:pk.c_str()]];
    }
    _instrumentMap[key] = blockPtr;
    [self refreshMidiTailForKey:key];
    [self syncPluginMeters];
    NSLog(@"[OBJ] setInstruments: %@ ← %lu instruments en parallèle", uuid, (unsigned long)keys.count);
    return keys;
}

- (void)removeInstrumentForObjectID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto it = _instrumentMap.find(key);
    if (it == _instrumentMap.end()) return;
    te::Plugin::Ptr inst = it->second;

    // Instruments EN PARALLÈLE : l'entrée est le bloc, ses branches portent les instances.
    // @see setInstruments:forObjectID:
    std::vector<te::Plugin::Ptr> members { inst };
    if (auto* block = dynamic_cast<te::ObjParallelBlockPlugin*>(inst.get()))
        for (auto* br : block->getParallelBranches())
            if (br) for (auto* p : *br) if (p) members.push_back(p);
    auto isMember = [&members](te::Plugin* p) {
        for (auto& m : members) if (m.get() == p) return true;
        return false;
    };

    // Ferme l'éditeur natif éventuel + retire du _pluginMap (par identité de pointeur).
    for (auto pit = _pluginMap.begin(); pit != _pluginMap.end(); ) {
        if (isMember(pit->second.get())) {
            [self teardownPluginLink:pit->first];
            _editorWindows.erase(pit->first);
            _pluginOwnerHost.erase(pit->first);
            pit = _pluginMap.erase(pit);
        } else {
            ++pit;
        }
    }
    // remplacer un instrument par le même = un aller-retour de plus
    for (size_t i = members.size() > 1 ? 1 : 0; i < members.size(); ++i) [self parkPlugin:*members[i]];
    inst->deleteFromParent();
    _instrumentMap.erase(it);
    [self refreshMidiTailForKey:key];
    [self syncPluginMeters];   // VU par plugin
}

// Ferme les fenêtres d'éditeur natives ouvertes ET purge _pluginMap pour tous les
// plugins portés par le clip/container d'id `uuid`, AVANT que son AudioProcessor
// soit détruit. Sans ça : (1) ~AudioProcessor assert activeEditor==nullptr si un
// éditeur reste ouvert (crash), (2) _pluginMap garde des Ptr détachés (fuite).
// Idempotent ; ne touche pas les enfants (les retirer séparément avant).
- (te::PluginList*)userPluginListForKey:(const std::string&)key {
    if (auto it = _clipMap.find(key); it != _clipMap.end())
        return it->second->getPluginList();      // clip audio → sa CLIP plugin-list
    if (auto it = _containerClipMap.find(key); it != _containerClipMap.end())
        return it->second->getPluginList();      // groupe, aux OU objet MIDI → son ContainerClip
    if (auto it = _stemBusMap.find(key); it != _stemBusMap.end())
        return &it->second->pluginList;          // stem → chaîne de son FolderTrack submix
    if (!_masterStemKey.empty() && key == _masterStemKey && _edit)
        return &_edit->getMasterPluginList();    // Main → chaîne de mastering
    // Hôte d'ENTRÉE (E8) : la piste cachée de l'entrée. nullptr tant que l'entrée est absente (chaîne dormante).
    if (auto it = _audioInputHosts.find(key); it != _audioInputHosts.end()) {
        if (auto* t = [self hiddenInputTrackForKey:it->second create:NO]) return &t->pluginList;
        return nullptr;
    }
    if (auto it = _midiInputTracks.find(key); it != _midiInputTracks.end()) {
        if (_edit)
            if (auto* t = dynamic_cast<te::AudioTrack*>(te::findTrackForID(*_edit, it->second.track)))
                return &t->pluginList;
        return nullptr;
    }
    return nullptr;
}

// La FIN du segment user d'un hôte : le plugin juste devant lequel la chaîne user se termine.
// Objet → son fader ; stem → son gain de bus (donc devant le VU aussi : le vu-mètre d'un stem doit
// montrer ce qui sort du bus, FX compris) ; Main → l'ObjGain d'ancre du master (pour rester
// pré-VU). nullptr = fin de liste — un premier compile d'objet arrive avant son fader, que
// installObjectChainTail: pose ensuite DERRIÈRE. Seule ancre de la chaîne user depuis que les
// trims de début/fin ont disparu (format 25) : compileSeries:, userInsertIndexForKey:in: et
// applySendPositionsForKey: la lisent toutes trois.
- (te::Plugin::Ptr)userSegmentEndAnchorForKey:(const std::string&)key in:(te::PluginList&)pl {
    auto inList = [&](const te::Plugin::Ptr& p) -> te::Plugin::Ptr {
        return (p && pl.indexOf(p.get()) >= 0) ? p : te::Plugin::Ptr();
    };
    if (auto it = _faderGainMap.find(key); it != _faderGainMap.end())
        if (auto p = inList(it->second)) return p;
    if (auto it = _stemGainMap.find(key); it != _stemGainMap.end())
        if (auto p = inList(it->second)) return p;
    if (_masterAnchorGain && _edit && &pl == &_edit->getMasterPluginList())
        if (auto p = inList(_masterAnchorGain)) return p;
    // A MIDI input host: the same, the listening ObjGain laid by syncMidiInputMonitors (remembered by identity: the user's own
    // gain stages are ObjGains too).
    if (auto it = _midiListenGain.find(key); it != _midiListenGain.end())
        if (auto p = inList(it->second)) return p;
    // An audio input host: the chain ends in front of the LISTENING gain (an ObjGain laid by syncInputMonitors).
    if (_audioInputHosts.count(key))
        if (auto* g = pl.findFirstPluginOfType<te::ObjGainPlugin>()) return inList(te::Plugin::Ptr(g));
    return {};
}

- (int)userInsertIndexForKey:(const std::string&)key in:(te::PluginList&)pl {
    return indexBefore(pl, [self userSegmentEndAnchorForKey:key in:pl]);
}

// Oublie tout le bookkeeping moteur d'un objet (sans toucher aux objets Tracktion, déjà
// détruits ou sur le point de l'être par l'appelant).
- (void)forgetObjectBookkeeping:(const std::string&)key {
    _clipMap.erase(key);
    _midiClipMap.erase(key);
    _midiLoopPhaseMap.erase(key);
    _instrumentMap.erase(key);
    _containerClipMap.erase(key);
    _groupBoundsMap.erase(key);
    _groupLoopRangeMap.erase(key);
    _headCutMap.erase(key);
    _lastPositionArgs.erase(key);
    _lastGroupWindowArgs.erase(key);
    _speedWarpMap.erase(key);
    _modelFadeMap.erase(key);
    _faderGainMap.erase(key);
    _windowFadeMap.erase(key);
    _channelModeMap.erase(key);
    _objectChainMap.erase(key);
    _childOwnerMap.erase(key);
    _auxKeys.erase(key);
    // Les envois PARTANT de cet objet meurent avec sa chaîne : ne pas laisser de Ptr pendante.
    // (Ceux qui le VISAIENT, s'il était un aux, sont retirés par removeAux: — ici la chaîne
    // émettrice, elle, est bien vivante.)
    for (auto it = _bridgeSendMap.begin(); it != _bridgeSendMap.end(); ) {
        if (it->first.compare(0, key.size(), key) == 0 && it->first.size() > key.size()
            && it->first[key.size()] == '|') {
            [self purgeSendChainOf:it->second.get()];     // its plugins' keys first (INC 3)
            it = _bridgeSendMap.erase(it);
        } else {
            ++it;
        }
    }
}

// Déclare la clé du Main et pose sur le master un ObjGain « ancre » (gain 0 dB, neutre) avant
// le LevelMeter : la chaîne user du master s'insère AVANT cet ObjGain → le VU master reste
// post-FX. Le mastering est le seul bus qui survit dans cette branche (il ne dépend d'aucun
// FolderTrack).
- (void)setMasterStemKey:(NSString*)mainStemID {
    std::string newKey([mainStemID UTF8String]);
    if (!_edit) { _masterStemKey = newKey; return; }

    // Rechargement de projet : purge TOUJOURS l'ancienne chaîne master (plugins + éditeurs), que la
    // clé change ou non. Le test `newKey != _masterStemKey` était un bug : deux projets peuvent
    // partager l'UUID de leur Main (V1/V2, Save As, copie, onglets d'une même lignée), et alors
    // (1) `compileSeries` retrouvait la clé de chaque plugin dans `_pluginMap` et gardait l'instance
    // vivante SANS appliquer l'état du fichier — le réglage du projet précédent fuyait dans le
    // suivant ; (2) un projet sans plugin sur le Main héritait de ceux du précédent. Les instances
    // externes partent en consigne (@see takeParkedPluginMatching:) : les reprendre reste gratuit.
    // Aucun appelant n'a besoin que la chaîne survive à cet appel : la clé vide (init) n'a rien à
    // purger, et un chargement / un « nouveau projet » / un retour d'onglet recompilent la chaîne
    // du Main depuis le modèle juste après.
    if (!_masterStemKey.empty()) {
        // Contrairement à un clip (dont la chaîne meurt avec lui), la plugin-list du master
        // survit : il faut retirer nous-mêmes les plugins de l'ancienne chaîne.
        std::vector<te::Plugin::Ptr> toDelete;
        if (auto it = _objectChainMap.find(_masterStemKey); it != _objectChainMap.end()) {
            for (auto& pk : it->second.pluginKeys)
                if (auto pit = _pluginMap.find(pk); pit != _pluginMap.end())
                    toDelete.push_back(pit->second);
        }
        [self closeEditorsAndPurgePluginsForObjectID:
            [NSString stringWithUTF8String:_masterStemKey.c_str()]];   // résout encore sur le master
        for (auto& p : toDelete) if (p) p->deleteFromParent();
    }

    _masterStemKey = newKey;

    // Ancre = ObjGain 0 dB neutre en tête du master : la chaîne user s'insère AVANT elle → VU
    // master (ensureMasterMeter, en fin) reste post-FX. Persiste pour la durée de l'edit.
    if (!_masterAnchorGain) {
        auto& pl = _edit->getMasterPluginList();
        if (auto* existing = pl.findFirstPluginOfType<te::ObjGainPlugin>())
            _masterAnchorGain = existing;
        else
            _masterAnchorGain = pl.insertPlugin(te::ObjGainPlugin::create(), 0);
    }
}

- (void)closeEditorsAndPurgePluginsForObjectID:(NSString*)uuid {
    std::string key([uuid UTF8String]);

    // ARA : l'éditeur d'abord (piège ~AudioProcessor avec un éditeur ouvert), puis l'écouteur, qui
    // tient une référence sur le proxy du clip qu'on s'apprête à retirer.
    [self closeARAEditorForObjectID:uuid];
    _araWatchers.erase(key);
    _araStale.erase(key);

    // AVANT de lâcher les Ptr : mettre en consigne. Beaucoup de gestes retirent un objet pour le
    // réajouter identique dans la foulée, et sans ça chaque aller-retour recharge ses AU.
    [self parkPluginsForObjectID:uuid];

    // The plugins its SENDS carry (INC 3) live in the send plugins' own lists, which the loops below do
    // not walk: parked like the others, then forgotten — editors closed, links torn down, keys dropped —
    // before anything is destroyed.
    {
        const std::string prefix = key + "|";
        for (auto& [mk, sp] : _bridgeSendMap) {
            if (!sp || mk.compare(0, prefix.size(), prefix) != 0) continue;
            if (auto* bs = dynamic_cast<te::ObjBridgeSendPlugin*>(sp.get()))
                if (auto* list = bs->getChainList())
                    for (auto* cp : *list) if (cp) [self parkPlugin:*cp];
            [self purgeSendChainOf:sp.get()];
        }
    }

    // Chaîne linéaire : les plugins user vivent dans la plugin-list hôte, donc la boucle
    // ci-dessous les couvre déjà. On ne garde ici que l'oubli des clés de la chaîne.
    if (auto cit = _objectChainMap.find(key); cit != _objectChainMap.end()) {
        for (auto& pk : cit->second.pluginKeys) {
            [self teardownPluginLink:pk];
            _editorWindows.erase(pk);
            _pluginMap.erase(pk);
            _pluginOwnerHost.erase(pk);
        }
        _objectChainMap.erase(cit);
    }

    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) { [self syncPluginMeters]; return; }
    for (auto* p : *pl) {
        for (auto it = _pluginMap.begin(); it != _pluginMap.end(); ) {
            if (it->second.get() == p) {
                [self teardownPluginLink:it->first];  // retire les listeners (params encore vivants)
                _editorWindows.erase(it->first);   // détache l'éditeur du processor
                _pluginOwnerHost.erase(it->first);
                it = _pluginMap.erase(it);
            } else {
                ++it;
            }
        }
    }
    [self syncPluginMeters];   // VU par plugin : les clés qui viennent de partir
}

// Retire un objet du moteur : on retire son CLIP (le clip audio, ou le ContainerClip d'un
// groupe / d'un aux / d'un objet MIDI — qui emporte son contenu). La piste porteuse, elle,
// reste en place pour ses voisins ; pruneEmptyPoolTracks ramasse celles qui se vident.
- (void)removeSoundObjectWithID:(NSString*)uuid {
    if (!_edit) return;
    std::string key([uuid UTF8String]);

    const bool isClip      = _clipMap.count(key) > 0;
    const bool isContainer = _containerClipMap.count(key) > 0;
    if (!isClip && !isContainer) return;

    [self closeEditorsAndPurgePluginsForObjectID:uuid];

    if (isContainer) {
        if (auto* cc = _containerClipMap[key]) cc->removeFromParent();
    } else if (isClip) {
        if (auto clip = _clipMap[key]) clip->removeFromParent();
    }

    std::string parentKey;
    if (auto ow = _childOwnerMap.find(key); ow != _childOwnerMap.end()) parentKey = ow->second;
    [self forgetObjectBookkeeping:key];
    if (!parentKey.empty()) [self refreshContainerSpanForKey:parentKey];
    [self pruneEmptyPoolTracks];
    NSLog(@"[OBJ] removeSoundObject: %@", uuid);
}

// Déplace un clip d'un ClipOwner vers un autre SANS le recréer : on ne fait que reparenter son
// ValueTree, et Tracktion retrouve l'objet dans son `clipCache` par EditItemID
// (Clip::createClipForState). Le clip, sa plugin-list et les instances AU/VST chargées — donc
// les éditeurs ouverts — survivent au déplacement. C'est ce que fait Clip::moveTo, qui ne
// gère hélas que les ClipTrack ; ici on couvre aussi le ContainerClip.
static bool moveClipToOwner(te::Clip& clip, te::ClipOwner& dest) {
    if (clip.getParent() == &dest) return true;
    if (!clip.canBeAddedTo(dest))  return false;
    te::Clip::Ptr refHolder(&clip);   // survit à la parenthèse « sans parent »
    auto* um = clip.getUndoManager();
    clip.state.getParent().removeChild(clip.state, um);
    dest.getClipOwnerState().addChild(clip.state, -1, um);
    // A send's mini-chain is a nested list that remembers its owner TRACK: it follows the clip.
    if (auto* pl = clip.getPluginList())
        for (auto p : *pl)
            if (auto* bs = dynamic_cast<te::ObjBridgeSendPlugin*>(p))
                bs->refreshChainOwners();
    return true;
}

// La lane d'un objet top-level a changé : RÉÉVALUE son allocation dans le pool. Sous la
// politique en vigueur (un compartiment par lane) ça le déplace de piste, comme avant ; sous
// une politique qui ignore la lane, ça ne fera rien du tout — et c'est le but du découplage.
// Sans objet pour un enfant de groupe : il vit dans le container, pas sur une piste.
- (void)setLane:(NSInteger)lane forID:(NSString*)uuid {
    if (!_edit) return;
    std::string key([uuid UTF8String]);
    if (_childOwnerMap.count(key)) return;

    te::Clip* clip = nullptr;
    if (auto cit = _containerClipMap.find(key); cit != _containerClipMap.end())
        clip = cit->second;                       // groupe/aux/objet MIDI : le container part
                                                  // avec son contenu
    else if (auto it = _clipMap.find(key); it != _clipMap.end())
        clip = it->second.get();
    if (!clip) return;

    auto* dest = [self trackForSlot:[self trackSlotForKey:key lane:(int)lane]];
    if (!dest) return;
    // Déjà au bon endroit : le parent réel du clip est la seule source de vérité — plus de
    // table « objet → lane » à tenir à jour, donc plus rien à désynchroniser.
    if (clip->getParent() == static_cast<te::ClipOwner*>(dest)) return;

    if (!moveClipToOwner(*clip, *dest)) {
        NSLog(@"[OBJ] setLane: déplacement refusé pour %@", uuid);
        return;
    }
    [self pruneEmptyPoolTracks];
}

- (void)updatePosition:(double)startTime duration:(double)duration sourceOffset:(double)sourceOffset loopEnabled:(BOOL)loopEnabled loopRangeStart:(double)loopRangeStart loopRangeEnd:(double)loopRangeEnd forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);

    // Un clip MIDI vit dans _midiClipMap (et non _clipMap) mais doit être repositionné comme un
    // clip audio — sinon ses notes continuent de jouer à l'emplacement initial après un déplacement.
    te::Clip* clip = nullptr;
    bool isMidi = false;
    if (auto it = _clipMap.find(key); it != _clipMap.end()) {
        clip = it->second.get();
    } else if (auto it = _midiClipMap.find(key); it != _midiClipMap.end()) {
        clip = it->second.get();
        isMidi = true;
    }
    if (!clip) return;

    // SOUS LE ZÉRO — un objet que le modèle fait commencer avant le début de la timeline. C'est
    // un état ordinaire ici : les enfants d'un groupe portent une position ABSOLUE, la fenêtre du
    // groupe n'est qu'un cadre, donc croper un groupe puis le ramener à 0 pousse légitimement sa
    // matière de tête sous le zéro — et ré-ouvrir le bord doit la rendre.
    //
    // Tracktion ne sait pas la porter : `setPosition` clampe le début à 0, GARDE la fin et NE
    // TOUCHE PAS à l'offset (tracktion_Clip.cpp). Laissé faire, le clip jouait le début de son
    // fichier au zéro — tout son contenu en avance de la coupe, et sa queue jamais atteinte.
    //
    // On traduit donc nous-mêmes, et la traduction est celle d'un ROGNAGE du bord gauche jusqu'à
    // 0 : même convention que `WaveformShaping.retrimmedSourceOffset` côté modèle, reverse
    // compris — à l'endroit c'est le bord GAUCHE qui commande la plage source (l'offset avance de
    // la coupe × la vitesse), à l'envers c'est le bord DROIT, qui ne bouge pas (l'offset reste,
    // et la formule proxy plus bas se recale seule sur la durée raccourcie).
    // La coupe est mémorisée : elle sert ensuite aux fondus (@see setWindowForKey:) et à rendre
    // au modèle sa vérité (@see getClipStartTimeForID:). @see _headCutMap
    _lastPositionArgs[key] = { startTime, duration, sourceOffset, (bool)loopEnabled,
                               loopRangeStart, loopRangeEnd };
    // Sous un groupe bouclé, pas de coupe : l'objet garde sa VRAIE position, négative comprise, et
    // le motif du groupe relit sa matière sous le zéro. @see hasLoopingAncestorForKey: (0058)
    const bool trueTime = [self hasLoopingAncestorForKey:key];
    if (trueTime) _headCutMap.erase(key);
    else          [self noteHeadCutForKey:key modelStart:startTime];
    double headCut = 0.0;
    if (startTime < 0.0 && !trueTime) {
        // Entièrement sous le zéro ⇒ étendue nulle, donc muet : rien à entendre avant le début.
        headCut   = juce::jmin(-startTime, duration);
        startTime = juce::jmax(0.0, startTime + headCut);
        duration  = juce::jmax(0.0, duration - headCut);
    }

    te::ClipPosition pos;
    pos.time = te::TimeRange(
        te::TimePosition::fromSeconds(startTime),
        te::TimePosition::fromSeconds(startTime + duration)
    );
    if (trueTime) clip->setPositionAllowingNegativeTime(pos);
    else          clip->setPosition(pos);
    // CONVENTION OFFSET : le modèle stocke sourceOffset en SECONDES SOURCE (point d'entrée
    // dans le fichier, invariant). Le reader Tracktion fait fichier = offsetClip × vitesse,
    // donc l'offset CLIP est en temps-clip → on divise par la vitesse. Ainsi le point d'entrée
    // fichier (= offsetClip × vitesse = sourceOffset) ne bouge JAMAIS quand la vitesse change.
    // (Sans objet pour un clip MIDI : pas de fichier source.)
    //
    // REVERSE : Tracktion ne lit pas le fichier à l'envers, il lit à l'endroit un PROXY inversé
    // (updateReversedState) — l'offset y est donc compté depuis la FIN du fichier d'origine.
    // Le modèle, lui, garde toujours sourceOffset = DÉBUT de la plage source dans le fichier
    // d'origine (@see WaveformShaping.sourceTime). La conversion est le miroir de la plage :
    //     offsetProxy = longueurSource − sourceOffset − plage jouée.
    // Sans elle, tout déplacement ou rognage d'un clip inversé republiait un offset « à
    // l'endroit » et faisait sauter le clip ailleurs dans son fichier.
    if (!isMidi) {
        const double speed = clip->getSpeedRatio();
        auto* acb = dynamic_cast<te::AudioClipBase*>(clip);
        // `headCut` : la tête passée sous le zéro avance le point d'entrée fichier d'autant (en
        // secondes SOURCE, donc × vitesse) — c'est ce qui maintient à sa place ce qu'on entend à
        // un instant donné. En reverse la branche ci-dessous écrase ce calcul : là c'est le bord
        // DROIT qui commande la plage, il n'a pas bougé, et la durée raccourcie suffit.
        double offsetSourceSecs = sourceOffset + headCut * speed;
        if (acb && acb->getIsReversed()) {
            const double srcLen = acb->getSourceLength().inSeconds();   // fichier d'ORIGINE
            offsetSourceSecs = srcLen - sourceOffset - duration * speed;
        }
        // COURBE DE VITESSE (patch 0055) : la plage source n'est plus durée × vitesse mais W(durée),
        // l'intégrale de la vitesse (@see SpeedWarp.swift). Le clip est à vitesse 1 et lit
        // `offset + W'(t)`, W' étant la courbe décalée de la coupe de tête :
        //     W'(a) = W(a + coupe) − W(coupe).
        // À l'endroit l'entrée avance donc de W(coupe) ; à l'envers (proxy lu à l'endroit) la plage
        // se lit depuis srcLen − so − W(durée MODÈLE), la coupe avançant d'autant.
        if (auto wit = _speedWarpMap.find(key); wit != _speedWarpMap.end() && wit->second && acb) {
            const auto& w = *wit->second;
            const double modelDuration = duration + headCut;
            offsetSourceSecs = acb->getIsReversed()
                ? acb->getSourceLength().inSeconds() - sourceOffset - w.sourceAt(modelDuration) + w.sourceAt(headCut)
                : sourceOffset + w.sourceAt(headCut);
            juce::String shifted;
            for (size_t i = 0; i < w.times.size(); ++i) {
                if (i) shifted << ";";
                shifted << juce::String(w.times[i] - headCut, 9) << ":" << juce::String(w.semitones[i], 9);
            }
            if (acb->state.getProperty("objSpeedWarp").toString() != shifted)
                acb->state.setProperty("objSpeedWarp", shifted, nullptr);
        } else if (acb && acb->state.hasProperty("objSpeedWarp")) {
            acb->state.removeProperty("objSpeedWarp", nullptr);
        }
        offsetSourceSecs = juce::jmax(0.0, offsetSourceSecs);

        // PHASE DE BOUCLE : sous boucle, l'offset posé au clip se décale de −loopRangeStart.
        // Le repli de Tracktion (LoopReader, tracktion_WaveNode.cpp) lit
        //     position fichier = loopStart + (position brute mod longueurBoucle)
        // — il AJOUTE loopStart APRÈS le modulo mais ne le retranche pas AVANT. Avec l'offset
        // brut, un clip rogné (sourceOffset ≠ 0) démarrait donc sur `loopStart + (sourceOffset
        // mod L)` : la boucle repartait au milieu de la tranche, décalée d'une phase arbitraire
        // (mesuré : point d'entrée 0,1 s, tranche [0,1 ; 0,4] → reprises à 0,18 s au lieu de
        // 0,28). Retrancher loopStart remet la phase d'aplomb : le bord GAUCHE du clip joue le
        // point IN, et la tranche [IN,OUT] se répète ensuite. Même règle côté groupe
        // (@see refreshContainerSpanForKey:). La phase au bord gauche du MODÈLE est
        // `max(0, sourceOffset − IN)` (0 = IN au bord ; > 0 après un rognage dans la boucle, motif
        // ancré, @see WaveformDrawing.LoopFold), et la tête passée sous le zéro l'avance encore de
        // sa longueur en secondes fichier (`offsetSourceSecs − sourceOffset`, courbe de vitesse
        // comprise). Avant (audit pont 2026-11-16, constat 4) la tête coupée était retranchée de IN
        // puis bornée à 0 : la boucle repartait d'IN au zéro au lieu d'être déjà avancée.
        // Le moteur replie aussi une position jamais posée (patch 0057, constat 0), donc une phase
        // nulle joue bien IN quel que soit le point de départ de la lecture.
        const bool loopingClip = loopEnabled && loopRangeEnd > loopRangeStart
                              && acb && !acb->getIsReversed();
        const double offsetForRead = loopingClip
            ? juce::jmax(0.0, sourceOffset - loopRangeStart)
                + juce::jmax(0.0, offsetSourceSecs - sourceOffset)
            : offsetSourceSecs;
        clip->setOffset(te::TimeDuration::fromSeconds(offsetForRead / speed));

        // Boucle — le motif [loopRangeStart, loopRangeEnd] (secondes FICHIER, posées par
        // EditViewModel.clipLoopFileBounds depuis les bornes IN/OUT du modèle) se répète tant
        // que la fenêtre du clip (`duration`) le dépasse, au lieu de laisser du silence.
        // `loopStart`/`loopLength` (AudioClipBase, autoTempo=false) vivent dans les MÊMES unités
        // que `offset` ci-dessus — temps-CLIP, pré-vitesse — c'est WaveNode qui reconvertit en
        // temps-fichier en multipliant par la vitesse, exactement comme il le fait pour l'offset.
        // Donc les bornes FICHIER se convertissent en divisant par la vitesse, comme offset.
        // Exclu en reverse : `offsetSourceSecs` s'y recalcule depuis `duration`, qui devient
        // justement illimitée sous boucle — la période dégénère. `SoundObject.canLoop` l'exclut
        // déjà côté modèle ; ce garde couvre l'ordre inverse (boucle activée PUIS reverse).
        // @see [[loop-item-plan]]
        if (acb) {
            if (loopingClip) {
                const double loopStartClip = loopRangeStart / speed;
                const double loopLenClip   = (loopRangeEnd - loopRangeStart) / speed;
                acb->setLoopRange(te::TimeRange(
                    te::TimePosition::fromSeconds(loopStartClip),
                    te::TimePosition::fromSeconds(loopStartClip + loopLenClip)));
            } else {
                acb->setLoopRange(te::TimeRange());
            }
        }
    } else {
        // MIDI — pas de fichier source, mais le même problème de tête : les notes sont lues
        // RELATIVEMENT au début du clip (LoopingMidiNode prend `getOffsetInBeats()`), donc un
        // début clampé les décalerait toutes en avant de la coupe. L'offset joue ici le rôle que
        // l'offset source joue pour l'audio ; il est en secondes, converti en beats par le tempo.
        // S'y ajoute la phase de la boucle, quand il boucle. @see setMidiLoop:
        clip->setOffset([self offsetOfMidiClipForKey:key]);
    }

    // La fenêtre de fade (post-plugins) suit la position/durée du clip, déjà ramenées au-dessus
    // du zéro. Les fondus repassent par `setWindowForKey:` avec ceux du MODÈLE et non ceux du
    // plugin : c'est lui qui applique la règle de tête, et la relecture du plugin la cumulerait.
    {
        double fi = 0.0, fo = 0.0;
        if (auto it = _modelFadeMap.find(key); it != _modelFadeMap.end()) {
            fi = it->second.first;
            fo = it->second.second;
        } else if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end()) {
            if (auto* wf = dynamic_cast<te::ObjWindowFadePlugin*>(it->second.get())) {
                fi = wf->fadeIn;                // jamais encore raccourci : rien n'est mémorisé
                fo = wf->fadeOut;
            }
        }
        [self setWindowForKey:key start:startTime end:startTime + duration fadeIn:fi fadeOut:fo];
    }

    // Objet MIDI : le clip qu'on vient de bouger est l'enfant de SON PROPRE container, dont
    // l'étendue doit suivre (sans quoi le CombiningNode de la piste continuerait de l'activer
    // à l'ancienne place — et de ne pas l'activer à la nouvelle). Cet appel remonte ensuite
    // de lui-même jusqu'au groupe parent éventuel ; no-op si la clé n'a pas de container.
    [self refreshContainerSpanForKey:key];
    // L'enfant a bougé → l'étendue de son groupe suit.
    [self refreshOwnerContainerSpanFor:key];
}

- (void)updateVolume:(float)volume pan:(float)pan forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    // Fader = l'ObjGain mémorisé de l'objet. Repère explicite : la chaîne contient aussi les
    // gains de voie des blocs parallèles, qui sont des ObjGain — « le premier de la liste » serait faux.
    if (auto it = _faderGainMap.find(key); it != _faderGainMap.end())
        applyGainAndPan(it->second, volume, pan);
}

// Applique gain (dB) + pan sur le fader ObjGain de l'objet (post-FX, avant la fenêtre).
static void applyGainAndPan(te::Plugin::Ptr fader, float gainDb, float pan) {
    if (auto* g = dynamic_cast<te::ObjGainPlugin*>(fader.get())) {
        g->setGainDb(gainDb);
        g->setPan(pan);
    }
}

// MARK: - Fades

- (void)updateFadeIn:(double)fadeIn fadeOut:(double)fadeOut forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    // Tout objet a la même fin de chaîne (ObjGain puis ObjWindowFade), donc le même geste :
    // clip audio, objet MIDI, groupe et aux passent tous par ici. La fenêtre est l'étendue du
    // clip porteur — pour un container, celle que refreshContainerSpanForKey: a posée.
    // Objet MIDI : l'étendue du MidiClip, PAS celle du container — celle-ci porte déjà la queue
    // de l'instrument, que setWindowForKey: ajouterait une seconde fois. Et le fondu de sortie
    // décide de la queue : l'étendue du container suit. @see midiTailForKey:
    if (auto mit = _midiClipMap.find(key); mit != _midiClipMap.end() && mit->second) {
        const auto span = mit->second->getPosition().time;
        [self setWindowForKey:key start:span.getStart().inSeconds() end:span.getEnd().inSeconds()
                       fadeIn:fadeIn fadeOut:fadeOut];
        [self refreshContainerSpanForKey:key];
        return;
    }
    te::Clip* clip = nullptr;
    if (auto it = _clipMap.find(key); it != _clipMap.end())
        clip = it->second.get();
    else if (auto it = _containerClipMap.find(key); it != _containerClipMap.end())
        clip = it->second;                       // groupe ou aux
    if (!clip) return;

    const auto span = clip->getPosition().time;
    [self setWindowForKey:key
                    start:span.getStart().inSeconds()
                      end:span.getEnd().inSeconds()
                   fadeIn:fadeIn fadeOut:fadeOut];
}

- (void)previewFadesIn:(double)fadeIn out:(double)fadeOut forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto it = _windowFadeMap.find(key);
    if (it == _windowFadeMap.end()) return;
    // Même règle de tête que la fenêtre (@see setWindowForKey:) : l'aperçu doit sonner comme ce
    // que le lâcher posera. Pas mémorisé, lui — c'est un aperçu, il n'engage pas le modèle.
    const double headCut = [self headCutForKey:key];
    if (auto* w = dynamic_cast<te::ObjWindowFadePlugin*>(it->second.get()))
        w->setFades(juce::jmax(0.0, fadeIn - headCut), fadeOut);
}

- (void)updateFadeCurvesIn:(int)curveIn amountIn:(float)amountIn out:(int)curveOut amountOut:(float)amountOut forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto it = _windowFadeMap.find(key);
    if (it == _windowFadeMap.end()) return;
    if (auto* w = dynamic_cast<te::ObjWindowFadePlugin*>(it->second.get()))
        w->setCurves(curveIn, amountIn, curveOut, amountOut);
}

// MARK: - Choix de canal (clip stéréo)
//
// Un clip stéréo peut se lire par son canal gauche seul, son droit seul ou leur somme mono, sur
// les deux côtés — sans toucher au fichier. Le travail est fait par un petit plugin de service,
// ObjChannelMode, posé en TÊTE de la plugin-list du clip (AVANT FX et fader : le choix
// porte sur la source). Il n'existe que quand le mode n'est pas LR, si bien qu'un clip ordinaire
// ne paie rien. Codes : 0 = LR, 1 = L, 2 = R, 3 = C (@see ObjChannelModePlugin::Mode).
//
// Pose / retire / règle le plugin d'une plugin-list de clip. Idempotent, et ne reconstruit le
// graphe que quand la STRUCTURE de la liste bouge (un plugin de plus ou de moins) — passer de L à
// R, lui, n'écrit qu'un entier lu par le thread audio.
- (void)applyChannelMode:(int)mode toList:(te::PluginList&)pl forKey:(const std::string&)key {
    mode = juce::jlimit(0, 3, mode);
    auto it = _channelModeMap.find(key);
    // Le Ptr mémorisé peut avoir quitté la liste (chaîne refaite) : la liste fait foi.
    if (it != _channelModeMap.end() && pl.indexOf(it->second.get()) < 0) {
        _channelModeMap.erase(it);
        it = _channelModeMap.end();
    }

    if (mode == 0) {
        if (it == _channelModeMap.end()) return;
        te::Plugin::Ptr gone = it->second;
        _channelModeMap.erase(it);
        gone->deleteFromParent();
        if (_edit) _edit->restartPlayback();
        return;
    }

    if (it == _channelModeMap.end()) {
        // Index 0 : AVANT les FX (étages de gain compris) et le fader. `userInsertIndexForKey:` pose
        // tout le reste devant la fin du segment user (le fader), donc rien ne passera devant celui-là.
        te::Plugin::Ptr p = pl.insertPlugin(te::ObjChannelModePlugin::create(), 0);
        if (!p) { NSLog(@"[OBJ] channelMode: insertion refusée (%s)", key.c_str()); return; }
        _channelModeMap[key] = p;
        it = _channelModeMap.find(key);
        if (auto* cm = dynamic_cast<te::ObjChannelModePlugin*>(p.get())) cm->setMode(mode);
        if (_edit) _edit->restartPlayback();
        return;
    }
    if (auto* cm = dynamic_cast<te::ObjChannelModePlugin*>(it->second.get())) cm->setMode(mode);
}

- (void)updateChannelMode:(NSInteger)mode forID:(NSString*)uuid {
    if (!_edit) return;
    std::string key([uuid UTF8String]);
    auto cit = _clipMap.find(key);
    if (cit == _clipMap.end()) return;          // un choix de canal n'existe que sur un clip audio
    if (auto* pl = cit->second->getPluginList())
        [self applyChannelMode:(int)mode toList:*pl forKey:key];
}

- (NSInteger)channelModeForID:(NSString*)uuid {
    auto it = _channelModeMap.find(std::string([uuid UTF8String]));
    if (it == _channelModeMap.end()) return 0;
    if (auto* cm = dynamic_cast<te::ObjChannelModePlugin*>(it->second.get())) return cm->getMode();
    return 0;
}

// MARK: - Reverse
// (updatePitchChange: retiré — API morte : le pitch passe par le varispeed,
// updateSpeedRatio:, qui change durée ET hauteur. Cf. convention varispeed.)

- (void)updateIsReversed:(BOOL)reversed forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto clipIt = _clipMap.find(key);
    if (clipIt == _clipMap.end()) return;
    // Le reverse passe par le proxy, jadis interdit dans un groupe. Cette interdiction venait
    // de la branche USE_DYNAMIC_OFFSET_CONTAINER_CLIP, abandonnée à l'étape 1 : un enfant de
    // container emprunte désormais createNodeForAudioClip comme un clip de piste.
    // Proxy AVANT d'inverser : c'est lui qui relance la lecture une fois le rendu prêt.
    if (reversed) clipIt->second->setUsesProxy(true);
    clipIt->second->setIsReversed(reversed ? true : false);
    updateProxyUse(*clipIt->second);
}

- (void)updateSpeedRatio:(double)ratio forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto clipIt = _clipMap.find(key);
    if (clipIt == _clipMap.end()) return;

    auto clip = clipIt->second;
    double clamped = juce::jlimit(0.0625, 16.0, ratio);  // ±48 demi-tons (2^±4)

    // Point d'entrée fichier (secondes source) = offsetClip × vitesse. On le capture AVANT,
    // puis on repose l'offset après changement de vitesse pour le garder identique
    // (offsetClip = pointFichier / nouvelleVitesse). Sans ça, changer la vitesse déplacerait
    // l'endroit où on entre dans le sample.
    double fileEntrySourceSecs = clip->getPosition().offset.inSeconds() * clip->getSpeedRatio();
    clip->setSpeedRatio(clamped);
    clip->setOffset(te::TimeDuration::fromSeconds(fileEntrySourceSecs / clamped));
}

- (void)setSpeedWarp:(nullable NSString*)knots forID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto clipIt = _clipMap.find(key);
    if (clipIt == _clipMap.end()) return;
    auto warp = knots ? te::ClipTimeWarp::fromString(juce::String::fromUTF8([knots UTF8String]))
                      : std::shared_ptr<const te::ClipTimeWarp>();
    if (warp) {
        _speedWarpMap[key] = warp;
        // Sous courbe, la vitesse est TOUTE dans W : le clip lit à 1 (l'offset sera reposé par
        // updatePosition, en secondes source = secondes clip).
        if (clipIt->second->getSpeedRatio() != 1.0) clipIt->second->setSpeedRatio(1.0);
    } else {
        _speedWarpMap.erase(key);
        if (auto* acb = dynamic_cast<te::AudioClipBase*>(clipIt->second.get()))
            if (acb->state.hasProperty("objSpeedWarp")) acb->state.removeProperty("objSpeedWarp", nullptr);
    }
}

// MARK: - Groupes audio (ContainerClip)
//
// Un groupe = UN ContainerClip posé sur la piste de son compartiment (ou dans le container de
// son groupe parent, pour un sous-groupe : Tracktion sait imbriquer, cf createNodeForContainerClip
// qui recurse). Ses enfants sont des clips DANS le container, à leur position ABSOLUE — le
// container couvre une grande étendue avec un offset nul, donc temps local = temps edit, et
// toutes les opérations par clip (position, volume, vitesse, fades) les atteignent inchangées.
//
// La chaîne de bus du groupe (FX, fader, fenêtre/fades) vit sur la plugin-list du
// ContainerClip. Gain structurel visé par l'expérience : un groupe de N enfants coûte UN clip
// sur une piste partagée, là où le modèle folder coûtait N+1 pistes.

- (void)createGroupFolder:(NSString*)groupID lane:(NSInteger)lane {
    if (!_edit) return;
    std::string key([groupID UTF8String]);
    if (_containerClipMap.count(key)) return;  // idempotent

    te::ClipOwner* owner = [self clipOwnerForKey:key lane:(int)lane];
    if (!owner) return;

    // Étendue minuscule à la création : refreshContainerSpanForKey: la recalera sur les enfants
    // au fur et à mesure qu'ils entrent. Un container vide ne produit aucun nœud de toute façon.
    te::TimeRange span(te::TimePosition::fromSeconds(0.0),
                       te::TimePosition::fromSeconds(kEmptyContainerSpanSecs));
    auto* raw = te::insertNewClip(*owner, te::TrackItem::Type::container, span);
    auto* cc  = dynamic_cast<te::ContainerClip*>(raw);
    if (!cc) { NSLog(@"[OBJ] createGroupFolder: création du container refusée (%@)", groupID); return; }

    juce::String shortID = juce::String::fromUTF8(key.c_str()).substring(0, 8);
    // ASCII uniquement : String(const char*) assert sur du non-ASCII (cf piège JUCE).
    cc->setName("Groupe " + shortID);
    // Plus d'autoTempo : il n'était exigé que par la branche USE_DYNAMIC_OFFSET_CONTAINER_CLIP.
    // ContainerClipNode lit getStartBeat/getEndBeat/getOffsetInBeats, qui sont de simples
    // conversions temps→beats de la TempoSequence (TrackItem.cpp:135-140) et ne regardent pas
    // ce drapeau. Objekat raisonne en secondes : autoTempo=false est le comportement juste.
    cc->setAutoTempo(false);

    _containerClipMap[key] = cc;

    // Chaîne de bus du groupe sur la plugin-list du container : fader PUIS ObjWindowFade, comme
    // pour un clip. Fenêtre grande ouverte en attendant que refreshContainerSpanForKey: pose
    // l'étendue réelle (l'étendue du container reste, elle, ce qui borne le CONTENU en amont).
    if (auto* pl = cc->getPluginList())
        [self installObjectChainTail:*pl forKey:key
                              volume:0.0f pan:0.0f
                              window:te::TimeRange(te::TimePosition::fromSeconds(0.0),
                                                   te::TimePosition::fromSeconds(kOpenWindowSecs))
                              fadeIn:0.0 fadeOut:0.0];

    NSLog(@"[OBJ] createGroupFolder(container): %@ lane=%ld", groupID, (long)lane);
}

// Compat : ancienne signature sans lane (lane 0 par défaut).
- (void)createGroupFolder:(NSString*)groupID {
    [self createGroupFolder:groupID lane:0];
}

- (void)assignObject:(NSString*)objectID toGroupFolder:(NSString*)groupID {
    if (!_edit) return;
    std::string gKey([groupID UTF8String]);
    auto cit = _containerClipMap.find(gKey);
    if (cit == _containerClipMap.end()) {
        NSLog(@"[OBJ] assignObject:toGroupFolder: container '%@' introuvable", groupID);
        return;
    }
    te::ContainerClip* container = cit->second;
    std::string oKey([objectID UTF8String]);

    te::Clip* clip = nullptr;
    if (auto sub = _containerClipMap.find(oKey); sub != _containerClipMap.end())
        clip = sub->second;                        // sous-groupe, aux ou objet MIDI : container
                                                   // dans container
    else if (auto it = _clipMap.find(oKey); it != _clipMap.end())
        clip = it->second.get();
    if (!clip) { NSLog(@"[OBJ] assignObject: objet '%@' introuvable", objectID); return; }

    if (!moveClipToOwner(*clip, *container)) {
        NSLog(@"[OBJ] assignObject: le container refuse '%@'", objectID);
        return;
    }
    _childOwnerMap[oKey] = gKey;
    [self refreshContainerSpanForKey:gKey];
    // Entré dans un groupe bouclé (ou dans un de ses descendants) : ce qui est sous le zéro passe
    // en vrai temps. @see hasLoopingAncestorForKey:
    if ([self hasLoopingAncestorForKey:oKey]) [self reapplyBelowZeroTreeForKey:oKey includeSelf:YES];
    [self pruneEmptyPoolTracks];
    NSLog(@"[OBJ] assignObject(container): %@ → %@", objectID, groupID);
}

// Dissout le groupe : chaque membre ressort chez le propriétaire du container (la piste qui
// portait le groupe, ou le container parent si le groupe était imbriqué), puis le container
// disparaît. Les positions sont absolues des deux côtés → rien à recalculer.
- (void)disbandGroupFolder:(NSString*)groupID memberIDs:(NSArray<NSString*>*)memberIDs {
    if (!_edit) return;
    std::string key([groupID UTF8String]);
    auto cit = _containerClipMap.find(key);
    if (cit == _containerClipMap.end()) return;
    te::ContainerClip* container = cit->second;

    // Les membres ressortent LÀ OÙ ÉTAIT le container : sa piste porteuse, ou son container
    // parent. Rien à reconstituer — le propriétaire réel dit tout.
    te::ClipOwner* dest = container->getParent();
    const bool destIsContainer = (dynamic_cast<te::ContainerClip*>(dest) != nullptr);
    std::string destOwnerKey;
    if (destIsContainer)
        if (auto ow = _childOwnerMap.find(key); ow != _childOwnerMap.end()) destOwnerKey = ow->second;

    for (NSString* mid in memberIDs) {
        std::string mKey([mid UTF8String]);
        te::Clip* clip = nullptr;
        if (auto sub = _containerClipMap.find(mKey); sub != _containerClipMap.end())
            clip = sub->second;
        else if (auto it = _clipMap.find(mKey); it != _clipMap.end())
            clip = it->second.get();

        if (!clip) {                       // membre inconnu du moteur : rien à ressortir
            _childOwnerMap.erase(mKey);
            continue;
        }
        if (dest && moveClipToOwner(*clip, *dest)) {
            if (destIsContainer) _childOwnerMap[mKey] = destOwnerKey;
            else                 _childOwnerMap.erase(mKey);   // redevenu top-level
        }
    }
    // Le groupe dissous pouvait être (ou contenir) le groupe bouclé qui tenait ses membres en vrai
    // temps : leur géométrie sous le zéro se rejoue dans leur nouveau régime.
    for (NSString* mid in memberIDs)
        [self reapplyBelowZeroTreeForKey:std::string([mid UTF8String]) includeSelf:YES];

    [self closeEditorsAndPurgePluginsForObjectID:groupID];
    container->removeFromParent();
    const std::string parentKey = destOwnerKey;   // vidé par forgetObjectBookkeeping
    [self forgetObjectBookkeeping:key];
    // Groupe imbriqué dissous : les membres ressortent dans le container parent, dont
    // l'étendue peut changer (le groupe dissous pouvait la borner).
    if (!parentKey.empty()) [self refreshContainerSpanForKey:parentKey];
    [self pruneEmptyPoolTracks];
    NSLog(@"[OBJ] disbandGroupFolder(container): %@ (%lu membres)",
          groupID, (unsigned long)memberIDs.count);
}

- (void)removeGroupFolder:(NSString*)groupID {
    if (!_edit) return;
    std::string key([groupID UTF8String]);
    auto cit = _containerClipMap.find(key);
    if (cit == _containerClipMap.end()) return;
    [self closeEditorsAndPurgePluginsForObjectID:groupID];
    std::string parentKey;
    if (auto ow = _childOwnerMap.find(key); ow != _childOwnerMap.end()) parentKey = ow->second;
    cit->second->removeFromParent();   // descendants déjà retirés côté Swift
    [self forgetObjectBookkeeping:key];
    if (!parentKey.empty()) [self refreshContainerSpanForKey:parentKey];
    NSLog(@"[OBJ] removeGroupFolder(container): %@", groupID);
}

// Fenêtre + fondus du groupe. Deux mécanismes distincts, et il faut les deux :
//   • l'ÉTENDUE du container borne le CONTENU en amont de la chaîne (ContainerClipNode coupe
//     nativement, et c'est elle qui donne au CombiningNode de la piste sa paresse) ;
//   • l'ObjWindowFade en fin de chaîne borne la SORTIE, queue des FX de bus comprise, et pose
//     les fondus — exactement comme sur un clip. @see installObjectChainTail
// Les fondus DU CLIP sont donc remis à zéro : laissés en place, createFadeNodeForClip les
// appliquerait une seconde fois par-dessus ceux de la chaîne.
// À appeler à la création, au move/resize et au changement de fondu. Secondes edit.
- (void)updateGroupWindow:(NSString*)groupID
                    start:(double)startSecs
                      end:(double)endSecs
                   fadeIn:(double)fadeInSecs
                  fadeOut:(double)fadeOutSecs
              loopEnabled:(BOOL)loopEnabled
                loopStart:(double)loopStartSecs
                  loopEnd:(double)loopEndSecs {
    if (!_edit) return;
    std::string gKey([groupID UTF8String]);

    // Un SOUS-groupe peut commencer sous le zéro comme n'importe quel enfant (position absolue).
    // Son contenu est corrigé enfant par enfant ; ce qui reste à faire ici tient au FONDU d'entrée,
    // que `setWindowForKey:` raccourcira de la coupe — l'étendue du container, elle, est déjà
    // ramenée à 0 par refreshContainerSpanForKey:. @see _headCutMap
    // (Sous un groupe bouclé, pas de coupe : @see hasLoopingAncestorForKey:.)
    if ([self hasLoopingAncestorForKey:gKey]) _headCutMap.erase(gKey);
    else                                     [self noteHeadCutForKey:gKey modelStart:startSecs];
    _lastGroupWindowArgs[gKey] = { startSecs, endSecs, fadeInSecs, fadeOutSecs,
                                   (bool)loopEnabled, loopStartSecs, loopEndSecs };
    const bool wasLooping = _groupLoopRangeMap.count(gKey) && _groupBoundsMap.count(gKey);

    // Un groupe INFINI (fenêtre [0, 1e9] côté modèle, cf. EditViewModel.infiniteWindowEnd)
    // n'a pas de bornes à faire porter au container : on le laisse suivre ses enfants.
    if (endSecs >= kInfiniteWindowThresholdSecs || endSecs <= startSecs)
        _groupBoundsMap.erase(gKey);
    else
        _groupBoundsMap[gKey] = te::TimeRange(te::TimePosition::fromSeconds(startSecs),
                                              te::TimePosition::fromSeconds(endSecs));
    // Plage IN/OUT en secondes EDIT ABSOLUES (repère du container) — @see [[loop-item-plan]].
    if (loopEnabled && loopEndSecs > loopStartSecs)
        _groupLoopRangeMap[gKey] = te::TimeRange(te::TimePosition::fromSeconds(loopStartSecs),
                                                 te::TimePosition::fromSeconds(loopEndSecs));
    else
        _groupLoopRangeMap.erase(gKey);

    // AVANT de poser les fondus : c'est ce recalage qui donne au container son étendue réelle,
    // et c'est elle que la fenêtre de la chaîne doit épouser (un groupe infini n'a pas d'autres
    // bornes que celles de ses enfants).
    [self refreshContainerSpanForKey:gKey];

    auto it = _containerClipMap.find(gKey);
    if (it == _containerClipMap.end()) return;

    const auto span = it->second->getPosition().time;
    [self setWindowForKey:gKey
                    start:span.getStart().inSeconds()
                      end:span.getEnd().inSeconds()
                   fadeIn:std::max(0.0, fadeInSecs)
                  fadeOut:std::max(0.0, fadeOutSecs)];

    // Les fondus vivent dans la chaîne désormais : ceux du clip doivent rester à zéro, sans quoi
    // le FadeInOutNode du graphe les appliquerait par-dessus (fondu au carré) — et, comme il est
    // bâti avec `clearSamplesOutsideFade`, raserait aussi ce que la fenêtre laisse passer.
    it->second->setFadeIn (te::TimeDuration());
    it->second->setFadeOut(te::TimeDuration());

    // Boucle armée ou coupée : les descendants sous le zéro changent de régime (coupe de tête ↔
    // vrai temps) sans que le modèle ne les repousse. @see hasLoopingAncestorForKey:
    const bool isLooping = _groupLoopRangeMap.count(gKey) && _groupBoundsMap.count(gKey);
    if (isLooping != wasLooping) [self reapplyBelowZeroTreeForKey:gKey includeSelf:NO];
    // The container may be a new one (undo, a move between tabs), or have just started / stopped looping.
    if (_groupMonitors.count(gKey)) [self syncGroupMonitors];
}

// MARK: - Bake — rendu offline
// (renderGroupToFile: synchrone retiré — API morte : tous les bakes passent par les
// variantes async sur copie d'Edit, cf. renderTrackToFileAsync ci-dessous.)

// Tous les clips d'un container, récursivement (sous-containers compris).
static void collectContainedClipIDs(te::ContainerClip& cc, std::vector<te::EditItemID>& out) {
    for (auto* c : cc.getClips()) {
        if (!c) continue;
        out.push_back(c->itemID);
        if (auto* sub = dynamic_cast<te::ContainerClip*>(c))
            collectContainedClipIDs(*sub, out);
    }
}

// Clips à autoriser au rendu pour que `key` sonne : lui-même, TOUT son contenu, et la chaîne de
// ses containers ancêtres. `allowedClips` est une liste blanche appliquée à CHAQUE niveau —
// `createNodeForContainerClip` passe les mêmes `CreateNodeParams` à `createNodeForClips`, donc
// le filtre s'applique aussi dans le container. D'où les deux sens :
//   • vers le HAUT, sans les ancêtres, le container qui porte la cible n'a pas de nœud et la
//     cible n'existe pas ;
//   • vers le BAS, sans le contenu, le container de la cible a un nœud mais plus rien dedans —
//     il rendrait le silence.
// Renvoie la liste vide pour un objet inconnu : le rendu prend alors toute la piste — repli
// large, mais aucun objet du modèle n'y tombe (tous ont un clip).
//
// Les ancêtres sortent à part (`ancestors`) : ce sont les SEULS clips que le clone doit rendre
// transparents. Contenu et ancêtres arrivaient jusqu'ici mélangés dans une liste plate, et
// `renderObjectToFileAsync` traitait « tout ce qui n'est pas la cible » en ancêtre — donc
// désactivait aussi les plugins DU CONTENU. Sur un objet MIDI (dont l'instrument est un plugin
// du container), ça coupait l'instrument : le rendu ne trouvait plus aucun audio et échouait.
- (OBJRenderChain)renderChainForKey:(const std::string&)key {
    OBJRenderChain chain;
    std::unordered_set<std::string> seen;
    std::string k = key;
    bool isTarget = true;

    while (seen.insert(k).second) {
        te::Clip* c = nullptr;
        if (auto cit = _containerClipMap.find(k); cit != _containerClipMap.end())   c = cit->second;
        else if (auto it = _clipMap.find(k); it != _clipMap.end())                  c = it->second.get();
        else if (auto mit = _midiClipMap.find(k); mit != _midiClipMap.end())        c = mit->second.get();

        if (c) {
            chain.allowed.push_back(c->itemID);
            if (!isTarget) chain.ancestors.push_back(c->itemID);
            if (!isTarget && !chain.hostInstrument.isValid())
                if (auto iit = _instrumentMap.find(k); iit != _instrumentMap.end() && iit->second)
                    chain.hostInstrument = iit->second->itemID;
            // Le contenu ne se collecte que sous la CIBLE : sous un ancêtre, on ne veut que la
            // branche qui mène à elle — ses autres enfants sont justement ce qu'on isole.
            if (isTarget)
                if (auto* cc = dynamic_cast<te::ContainerClip*>(c))
                    collectContainedClipIDs(*cc, chain.allowed);
        }
        isTarget = false;

        auto ow = _childOwnerMap.find(k);
        if (ow == _childOwnerMap.end()) break;
        k = ow->second;
    }
    return chain;
}

// Runs `start` once the job's reversed sources are ready: at once (synchronously) when nothing is missing,
// which is the ordinary case. `start` receives nil, or why the render cannot run ("Cancelled", a reversal that
// failed): it then ends the job itself. @see OBJReversedSourceWait
- (void)whenReversedSourcesReadyForJob:(const std::string&)jobID start:(std::function<void(NSString*)>)start {
    auto it = _renderJobs.find(jobID);
    if (it == _renderJobs.end()) return;
    auto& job = it->second;
    NSString* why = job.cancelled ? @"Cancelled"
                  : (job.sourceWait && job.sourceWait->failed) ? @"a reversed sound could not be made" : nil;
    if (!why && job.sourceWait && job.sourceWait->isWaiting()) {
        __unsafe_unretained OBJEngineCore* me = self;     // the engine lives for the whole session
        juce::Timer::callAfterDelay(20, [me, jobID, start] { [me whenReversedSourcesReadyForJob:jobID start:start]; });
        return;
    }
    job.sourceWait.reset();
    if (why) NSLog(@"[OBJ] render not started: %@", why);
    start(why);
}

- (void)renderTrackToFileAsync:(te::EditItemID)trackID
                      filePath:(NSString*)filePath
                         start:(double)startSecs
                           end:(double)endSecs
                 allowedClipIDs:(const std::vector<te::EditItemID>&)allowedClipIDs
                       prepare:(std::function<void(te::Track*)>)prepare
                          desc:(NSString*)desc
                     objectKey:(const std::string&)objectKey
                      fileSpec:(OBJRenderFileSpec)fileSpec
                    completion:(void(^)(BOOL ok))completion {
    if (!_edit) { if (completion) completion(NO); return; }

    // Tout ce qui suit jusqu'au lancement du job tourne sur le THREAD PRINCIPAL : c'est la
    // fenêtre pendant laquelle l'UI est bloquée, et les quatre jalons en séparent les postes —
    // flush d'états, copie de l'arbre, construction du clone (qui INSTANCIE les plugins),
    // ré-affirmation. Ces mesures restent : le clone est le premier suspect dès qu'un bake rame,
    // et sans elles le diagnostic repart de zéro.
    const double tStart = juce::Time::getMillisecondCounterHiRes();

    // L'état binaire d'un plugin ne descend dans la ValueTree que via flushPluginStateToValueTree :
    // sans ce flush, le clone partirait du dernier état sérialisé et non de ce qu'on entend. On
    // saute les plugins qui ne rendent pas leur état — les flusher les effacerait.
    // Balayage PROFOND : les plugins des objets contenus dans un groupe sont précisément ceux
    // qu'un bake de groupe doit emporter, et te::getAllPlugins ne descend pas jusqu'à eux.
    auto livePlugins = objAllPluginsDeep(*_edit);
    int flushedCount = 0;
    for (auto* p : livePlugins)
        if (p && objCanFlushPluginState(*p)) { p->flushPluginStateToValueTree(); ++flushedCount; }
    const double tFlush = juce::Time::getMillisecondCounterHiRes();

    // Clone l'Edit en rôle forRendering (playDisabled → ne s'attache PAS au device live).
    // On opère le détach/bypass sur cette copie : le graphe live est intact.
    auto stateCopy = _edit->state.createCopy();
    [self stripHiddenTracksFromRenderCopy:stateCopy];
    {   // Source ARA : les retouches vivent dans l'instance, pas dans l'arbre (@see objStampARAArchives).
        const std::set<te::EditItemID> allowedSet(allowedClipIDs.begin(), allowedClipIDs.end());
        int demoted = 0;
        const int stamped = objStampARAArchives(_clipMap, stateCopy,
                                                allowedSet.empty() ? nullptr : &allowedSet, &demoted);
        if (stamped > 0 || demoted > 0)
            NSLog(@"[ARA] rendu « %@ » : %d archive(s) transmise(s) au clone, %d source(s) repassée(s) en fichier",
                  desc, stamped, demoted);
    }
    const double tCopy = juce::Time::getMillisecondCounterHiRes();
    std::unique_ptr<te::Edit> clone;
    {
        // `forRendering` charge TOUS les plugins de l'Edit. On restreint le chargement à la
        // chaîne qu'on va réellement rendre : les AU des autres objets et des stems ne peuvent
        // pas entrer dans le wave (piste détachée à la racine, useMasterPlugins faux), et un AU
        // coûte des secondes à instancier sur le thread principal. @see OBJRenderPluginFilter.
        OBJRenderPluginFilter::Scope pluginFilter(allowedClipIDs, trackID);
        clone = te::loadEditFromState(*_engine, stateCopy, te::Edit::EditRole::forRendering);
    }
    const double tClone = juce::Time::getMillisecondCounterHiRes();
    if (!clone) { if (completion) completion(NO); return; }
    objUpgradeResamplingForRender(*clone);   // sincBest : un wave baké s'écrit une fois pour toutes

    // Le clone recrée ses plugins depuis la ValueTree → même refus de restauration que le graphe
    // live, mais sans délai d'attente possible : on force l'état AVANT de lancer le rendu, sinon
    // un AU récalcitrant serait baké à ses réglages d'usine.
    [self forcePluginStatesForRenderClone:*clone];
    [self installTrimProbesOnRenderClone:*clone];
    [self installSendLinks:[self liveSendTable] onClone:*clone];
    const double tForce = juce::Time::getMillisecondCounterHiRes();

    // « chargés / déclarés » mesure directement l'effet du filtre : tout AU déclaré mais non
    // chargé est une instanciation évitée sur le thread principal.
    const auto auCount = objCountExternalPlugins(*clone);
    NSLog(@"[PERF] bake « %@ » : flush %d/%d plugin(s) %.0f ms | copie d'arbre %.0f ms | "
          @"clone %.0f ms (%d/%d AU chargés) | ré-affirmation %.0f ms",
          desc, flushedCount, livePlugins.size(), tFlush - tStart, tCopy - tFlush,
          tClone - tCopy, auCount.loaded, auCount.declared, tForce - tClone);

    te::Track* track = te::findTrackForID(*clone, trackID);
    if (!track) {
        NSLog(@"[OBJ] renderTrackToFileAsync: piste absente du clone (%@)", desc);
        if (completion) completion(NO);
        return;
    }

    // Détacher à la racine (sortie → device, sinon le graphe top-level skippe une piste qui
    // alimente une autre). Puis bypass spécifique (fader/fenêtre/fades) sur la copie. Pas de
    // restauration : le clone est jeté à la fin.
    clone->moveTrack(track, te::TrackInsertPoint((te::Track*)nullptr, (te::Track*)nullptr));
    if (prepare) prepare(track);

    auto allTracks = te::getAllTracks(*clone);
    juce::BigInteger tracksToDo;
    const int idx = allTracks.indexOf(track);
    if (idx >= 0) tracksToDo.setBit(idx);

    juce::Array<te::EditItemID> trackIDs;
    trackIDs.add(track->itemID);
    for (auto* t : track->getAllSubTracks(true)) trackIDs.add(t->itemID);

    // Isolation de l'objet visé : plutôt que de retirer ses voisins du clone (ce qui ne savait
    // pas descendre dans un container), on déclare les seuls clips à rendre. `findClipForID`
    // cherche récursivement, containers compris — les identifiants viennent du graphe live, les
    // pointeurs doivent venir du CLONE.
    juce::Array<te::Clip*> allowedClips;
    juce::StringArray missingIDs;
    for (auto itemID : allowedClipIDs) {
        if (auto* c = te::findClipForID(*clone, itemID)) allowedClips.add(c);
        else                                             missingIDs.add(itemID.toString());
    }

    // Un seul clip manquant suffit à faire sortir le wave muet (ou à faire échouer le rendu
    // faute d'audio) : on nomme les absents, sans quoi le diagnostic repart de zéro.
    if (!missingIDs.isEmpty()) {
        juce::String list = missingIDs.joinIntoString(", ");
        NSLog(@"[OBJ] renderTrackToFileAsync: %d/%lu clip(s) retrouvé(s) dans le clone (%@) — absents : %s",
              allowedClips.size(), (unsigned long)allowedClipIDs.size(), desc, list.toRawUTF8());
    }

    auto& dm = _engine->getDeviceManager();
    te::Renderer::Parameters r(*clone);
    r.tracksToDo         = tracksToDo;
    r.allowedClips       = allowedClips;   // vide = toute la piste
    r.destFile           = juce::File(juce::String::fromUTF8([filePath UTF8String]));
    if (!objClearRenderDestination(r.destFile)) {
        if (completion) completion(NO);
        return;
    }
    // Format d'après l'extension de la destination. WAV : 32 bits flottant par défaut (marge au-dessus
    // de 0 dBFS conservée, lisible partout). FLAC : entier, 16 ou 24 bits (@see objFlacBitDepth) —
    // la marge flottante est perdue, d'où la sonde de crête ci-dessous.
    const bool flacTarget = objIsFlacDestination(r.destFile);
    if (flacTarget) {
        r.audioFormat    = _flacFormat.get();
        r.bitDepth       = objFlacBitDepth(fileSpec.bitDepth);
    } else {
        r.audioFormat    = _wavFormat.get();   // @see OBJWavAudioFormat (bext : « created by objekat »)
        r.bitDepth       = fileSpec.bitDepth;
    }
    r.sampleRateForAudio = fileSpec.sampleRate > 0.0 ? fileSpec.sampleRate : dm.getSampleRate();
    r.blockSizeForAudio  = dm.getBlockSize();
    r.time               = te::TimeRange(te::TimePosition::fromSeconds(startSecs),
                                         te::TimePosition::fromSeconds(endSecs));
    // Plage stricte : la fenêtre demandée est celle qu'on écrit (le rendu « juste l'objet » dont
    // le fichier revient à la même place). Sinon, la marge de queue des effets, comme un freeze.
    if (!fileSpec.strictRange)
        r.endAllowance   = te::RenderOptions::findEndAllowance(*clone, &trackIDs,
                                                               allowedClips.isEmpty() ? nullptr : &allowedClips);
    r.usePlugins         = true;
    r.useMasterPlugins   = false;
    r.canRenderInMono    = false;
    r.ditheringEnabled   = false;

    NSString* jobKey = [[NSUUID UUID] UUIDString];
    std::string jobID([jobKey UTF8String]);
    if (completion) _renderCompletions[jobKey] = [completion copy];  // retenu côté ObjC
    juce::File outFile = r.destFile;
    __unsafe_unretained OBJEngineCore* weakSelf = self;  // l'engine vit pour toute la session

    // Sonde de crête, pour les seuls rendus FLAC (entiers : tout dépassement de 0 dBFS y est écrêté).
    std::shared_ptr<OBJRenderPeakProbe> peakProbe;
    if (flacTarget) peakProbe = std::make_shared<OBJRenderPeakProbe>();
    const std::string peakKey([filePath UTF8String]);

    // Ends the job without a render (nothing started, or the reversed sources never came).
    auto fail = [weakSelf, jobID] {
        weakSelf->_renderJobs.erase(jobID);
        NSString* k = [NSString stringWithUTF8String:jobID.c_str()];
        void (^cb)(BOOL) = [[weakSelf->_renderCompletions[k] retain] autorelease];
        [weakSelf->_renderCompletions removeObjectForKey:k];
        if (cb) cb(NO);
    };
    const std::string what([desc UTF8String]);

    auto start = [weakSelf, r, jobID, outFile, peakProbe, peakKey, fail, what](NSString* why) {
    if (why) { fail(); return; }
    // EditRenderer::render lance un thread dédié ; finishedCallback à la fin (succès/échec).
    // Le lambda C++ ne capture QUE des POD/objets C++ (jamais le block ObjC) ; on marshale vers
    // le main thread via juce::MessageManager::callAsync, où on récupère le block côté ObjC.
    auto handle = te::EditRenderer::render(r,
        [weakSelf, jobID, outFile, peakProbe, peakKey](tl::expected<juce::File, std::string> res) {
            const bool ok = res.has_value() && outFile.existsAsFile();
            juce::MessageManager::callAsync([weakSelf, jobID, ok, peakProbe, peakKey] {
                if (peakProbe) weakSelf->_renderPeaks[peakKey] = peakProbe->peak.load(std::memory_order_relaxed);
                // Cette ligne DÉTRUIT le clone, donc ferme toutes
                // ses instances d'AU — sur le message thread. C'est le second blocage, celui qui
                // tombe alors que le rendu est déjà terminé.
                const double tDel = juce::Time::getMillisecondCounterHiRes();
                weakSelf->_renderJobs.erase(jobID);   // libère le clone + le handle (rendu fini)
                const double delMs = juce::Time::getMillisecondCounterHiRes() - tDel;
                if (delMs >= 1)
                    NSLog(@"[PERF] bake : clone détruit en %.0f ms (thread principal)", delMs);
                NSString* k = [NSString stringWithUTF8String:jobID.c_str()];
                void (^cb)(BOOL) = [[weakSelf->_renderCompletions[k] retain] autorelease];
                [weakSelf->_renderCompletions removeObjectForKey:k];
                if (cb) cb(ok ? YES : NO);
            });
        }, peakProbe);

    if (!handle) {
        NSLog(@"[OBJ] renderTrackToFileAsync: EditRenderer::render a échoué (%s)", what.c_str());
        fail();
        return;
    }
    weakSelf->_renderJobs[jobID].handle = handle;
    };

    // The job is known from here on, with its clone: it can be cancelled while it waits for its sources.
    auto wait = std::make_unique<OBJReversedSourceWait>(*clone, allowedClips);
    _renderJobs[jobID] = OBJRenderJob{ std::move(clone), nullptr, objectKey, std::move(wait) };
    [self whenReversedSourcesReadyForJob:jobID start:start];
    // Total de la partie BLOQUANTE. Au-delà, le rendu tourne sur
    // son propre thread — reste la destruction du clone, journalisée dans le callback.
    NSLog(@"[PERF] bake « %@ » : %.0f ms sur le thread principal avant de rendre la main",
          desc, juce::Time::getMillisecondCounterHiRes() - tStart);
    NSLog(@"[OBJ] renderTrackToFileAsync %@ → %@ (job %s, en arrière-plan)",
          desc, filePath, jobID.c_str());
}

// Rendu offline d'UN objet posé sur une piste partagée. L'isolation est DÉCLARÉE au renderer
// (`allowedClips` : l'objet + ses containers ancêtres, cf. renderChainForKey:) et non plus
// obtenue en amputant le clone. La différence n'est pas cosmétique : la liste des clips d'une
// piste ne contient que ses clips DIRECTS, si bien que l'ancienne boucle, pour un objet vivant
// dans un groupe, retirait l'ancêtre qui le portait et rendait une piste vide — un wave
// silencieux, publié sans erreur. On ne touche plus au clone que pour ce que le renderer ne
// peut pas savoir : bypasser la queue de chaîne de l'objet (fader + fenêtre/fades, gardés live
// sur le baké) en laissant ses FX user, qui sont justement ce qu'on veut cuire.
//
// Cas du CONTAINER (groupe, aux, objet MIDI) : sa queue de chaîne se bypasse comme celle d'un
// clip — son ObjWindowFade est un plugin, `bypassTail` le désactive — mais ça ne suffit pas.
// L'étendue du ContainerClip borne aussi le CONTENU, en AMONT de la chaîne
// (ContainerClipNode::process), et aucun bypass de plugin ne l'atteint. Sans correctif le wave
// baké sortait fenêtré, alors que l'appelant garde fenêtre et fondus LIVE sur le clip baké :
// queue et pré-fenêtre perdues (le « reveal par trim » que bakeRenderRange prépare).
// On élargit donc l'étendue du container CLONÉ à la plage de rendu. L'offset suit le début
// (invariant de refreshContainerSpanForKey : temps local = temps edit, donc les enfants gardent
// leurs positions absolues). Les fondus du clip sont déjà à zéro dans le modèle vivant
// (@see updateGroupWindow:) ; on les remet à zéro par sécurité, le clone pouvant venir d'un
// projet enregistré avant cette convention. Les sous-groupes, eux, gardent leurs bornes et leurs
// fondus : ils font partie du contenu à cuire.
//
// D'où la séparation contenu / ancêtres de `renderChainForKey:` : la liste blanche du renderer
// mélange les deux (il lui faut les deux), mais le clone ne doit rendre transparents QUE les
// ancêtres. Traiter « tout ce qui n'est pas la cible » en ancêtre désactivait aussi les plugins
// du contenu — donc l'INSTRUMENT d'un objet MIDI, seul producteur d'audio du groupe qui
// l'emballe : le renderer ne trouvait plus rien à rendre et le bake échouait.
- (void)renderObjectToFileAsync:(NSString*)objectID
                       filePath:(NSString*)filePath
                          start:(double)startSecs
                            end:(double)endSecs
                           desc:(NSString*)desc
                    keepOwnTail:(BOOL)keepOwnTail
                        content:(OBJContentRender)content
                       fileSpec:(OBJRenderFileSpec)fileSpec
                     completion:(void(^)(BOOL ok))completion {
    std::string key([objectID UTF8String]);
    te::Clip* item = nullptr;
    if (auto cit = _containerClipMap.find(key); cit != _containerClipMap.end()) item = cit->second;
    else if (auto it = _clipMap.find(key); it != _clipMap.end())                item = it->second.get();

    te::Track* track = [self trackForKey:key];
    if (!track) {
        NSLog(@"[OBJ] renderObjectToFileAsync: piste introuvable pour %@", objectID);
        if (completion) completion(NO);
        return;
    }
    const te::EditItemID keepID = item ? item->itemID : te::EditItemID{};
    const auto chain = [self renderChainForKey:key];

    // Mode contenu : les faders à forcer ont été repérés par l'appelant sur le graphe VIVANT (le
    // repère explicite `_faderGainMap`, pas « le premier ObjGain de la liste »). Celui de la cible
    // est exigé : sans lui on refuse — un wave baké avec le mute / solo vivant dedans serait
    // silencieux sans qu'aucune erreur ne le dise.
    if (content.enabled) {
        bool targetForced = false;
        for (const auto& f : content.faders)
            if (f.clipID == keepID && f.faderID.isValid()) targetForced = true;
        if (!keepID.isValid() || !targetForced) {
            NSLog(@"[OBJ] renderConsolidateContent: cible ou fader introuvable pour %@", objectID);
            if (completion) completion(NO);
            return;
        }
    }

    [self renderTrackToFileAsync:track->itemID
                        filePath:filePath start:startSecs end:endSecs
                  allowedClipIDs:chain.allowed
                         prepare:[ancestors = chain.ancestors, hostInstrument = chain.hostInstrument, keepID, startSecs, endSecs, keepOwnTail, content](te::Track* t) {
                             auto* ct = dynamic_cast<te::ClipTrack*>(t);
                             if (!ct) return;
                             auto bypassTail = [](te::PluginList* pl) {
                                 if (!pl) return;
                                 for (auto* p : *pl)
                                     if (dynamic_cast<te::ObjGainPlugin*>(p)
                                         || dynamic_cast<te::ObjWindowFadePlugin*>(p))
                                         p->setEnabled(false);
                             };

                             // Ouvre l'étendue d'un container sur toute la plage de rendu et annule
                             // ses fondus : sur un ContainerClip, bornes et fondus sont de la
                             // géométrie, pas des plugins. @see l'en-tête de la méthode.
                             auto openContainer = [startSecs, endSecs](te::Clip* c) {
                                 auto* cc = dynamic_cast<te::ContainerClip*>(c);
                                 if (!cc) return;
                                 const double s = juce::jmax(0.0, startSecs);
                                 const double e = juce::jmax(s + 1.0e-3, endSecs);
                                 te::ClipPosition pos = cc->getPosition();
                                 pos.time   = te::TimeRange(te::TimePosition::fromSeconds(s),
                                                            te::TimePosition::fromSeconds(e));
                                 pos.offset = te::TimeDuration::fromSeconds(s);
                                 cc->setPosition(pos);
                                 // APRÈS le recalage : setFadeIn/Out borne à la longueur du clip.
                                 cc->setFadeIn (te::TimeDuration());
                                 cc->setFadeOut(te::TimeDuration());
                             };

                             // La CIBLE : on cuit ses FX user, on laisse sa queue de chaîne
                             // (fader, fenêtre/fades) au clip baké qui la portera live. Elle peut
                             // vivre à n'importe quelle profondeur : on la retrouve par identifiant
                             // dans le clone plutôt que dans les clips de la piste, qui ne connaît
                             // que ses clips directs.
                             if (keepID.isValid())
                                 if (auto* c = te::findClipForID(t->edit, keepID)) {
                                     if (content.enabled) {
                                         // Mode CONTENU : rien n'est coupé (l'ObjWindowFade reste
                                         // actif : fenêtre et fondus de la racine sont du contenu) et
                                         // l'étendue du container n'est pas ouverte. Les faders,
                                         // eux, sont forcés plus bas, pour toute la cible.
                                     } else {
                                         // `keepOwnTail` : rendu « juste l'objet » — fader (gain, pan)
                                         // et fenêtre/fondus sont CUITS dans le fichier, le clip qui le
                                         // remplace n'a rien à réappliquer.
                                         if (!keepOwnTail) bypassTail(c->getPluginList());
                                         openContainer(c);
                                     }
                                 }

                             // Mode CONTENU : le fader de la cible ET celui de chaque objet de son
                             // contenu prennent les valeurs du MODÈLE. Le fader vivant porte aussi
                             // le mute de stem, le solo ailleurs et le mute qu'ils composent
                             // (engineVolume) — qui ne doivent jamais entrer dans le wave, sans
                             // quoi tout objet que le solo filtre est cuit en silence. La courbe
                             // de gain est du contenu : le solo l'écarte du graphe vivant, on la
                             // remet depuis le modèle — sauf sous un mute du modèle, où elle
                             // écraserait le −96. La courbe de pan, elle, n'est jamais écartée.
                             if (content.enabled)
                                 for (const auto& f : content.faders) {
                                     auto* c = te::findClipForID(t->edit, f.clipID);
                                     auto* pl = c ? c->getPluginList() : nullptr;
                                     bool forced = false;
                                     if (pl)
                                         for (auto* p : *pl)
                                             if (p->itemID == f.faderID)
                                                 if (auto* g = dynamic_cast<te::ObjGainPlugin*>(p)) {
                                                     auto& curve = g->gainParam->getCurve();
                                                     curve.clear(nullptr);
                                                     if (!f.muted)
                                                         for (const auto& pt : f.gainCurve)
                                                             curve.addPoint(te::TimePosition::fromSeconds(pt.t),
                                                                            pt.v, pt.c, nullptr);
                                                     g->setGainDb(f.muted ? -96.0f : f.gainDb);
                                                     g->setPan(f.pan);
                                                     g->gainParam->updateStream();   // l'itérateur de courbe, tout de suite
                                                     forced = true;
                                                 }
                                     if (!forced)
                                         NSLog(@"[OBJ] renderConsolidateContent: fader absent du clone");
                                     if (f.hasMidiMute)
                                         if (auto* mc = dynamic_cast<te::MidiClip*>(te::findClipForID(t->edit, f.midiClipID)))
                                             mc->setMuted(f.midiMuted);
                                 }

                             // Un ANCÊTRE n'est là que pour porter la cible : sa fenêtre la
                             // rognerait et son traitement (fader, FX de bus) serait cuit
                             // dans le wave PUIS réappliqué à la lecture. On le rend transparent.
                             // Le CONTENU de la cible, lui, n'est touché en RIEN : c'est ce qu'on
                             // cuit — ses FX, l'instrument d'un objet MIDI, les bornes et fondus
                             // d'un sous-groupe en font partie.
                             for (auto ancestorID : ancestors) {
                                 auto* c = te::findClipForID(t->edit, ancestorID);
                                 if (!c || c->itemID == keepID) continue;

                                 // Sauf l'instrument de l'hôte : c'est lui qui joue la cible (E6).
                                 if (auto* pl = c->getPluginList())
                                     for (auto* p : *pl)
                                         if (!(hostInstrument.isValid() && p->itemID == hostInstrument))
                                             p->setEnabled(false);
                                 openContainer(c);
                             }
                         }
                            desc:desc
                       objectKey:key
                        fileSpec:fileSpec
                      completion:completion];
}

- (void)renderGroupToFileAsync:(NSString*)groupID
                      filePath:(NSString*)filePath
                         start:(double)startSecs
                           end:(double)endSecs
                    completion:(void(^)(BOOL ok))completion {
    [self renderObjectToFileAsync:groupID filePath:filePath start:startSecs end:endSecs
                             desc:groupID keepOwnTail:NO content:OBJContentRender{} fileSpec:OBJRenderFileSpec{} completion:completion];
}

- (void)renderClipToFileAsync:(NSString*)clipID
                     filePath:(NSString*)filePath
                        start:(double)startSecs
                          end:(double)endSecs
                   completion:(void(^)(BOOL ok))completion {
    [self renderObjectToFileAsync:clipID filePath:filePath start:startSecs end:endSecs
                             desc:clipID keepOwnTail:NO content:OBJContentRender{} fileSpec:OBJRenderFileSpec{} completion:completion];
}

// « Juste l'objet » : tout ce qui lui appartient (ses FX, son gain et son pan, ses fondus, sa
// fenêtre, sa vitesse, son contenu s'il est groupe ou MIDI) et RIEN de ce qui l'entoure — ni la
// chaîne de ses groupes parents (rendus transparents, @see renderObjectToFileAsync:), ni la
// chaîne du stem ni celle du master (la piste est détachée à la racine, `useMasterPlugins` faux),
// ni aux ni envois (leurs clips ne sont pas dans la liste blanche). À la différence d'un bake,
// la queue de chaîne de l'objet reste ACTIVE : le fichier qui le remplace n'a pas à la porter.
- (void)renderObjectAloneToFileAsync:(NSString*)objectID
                            filePath:(NSString*)filePath
                               start:(double)startSecs
                                 end:(double)endSecs
                          sampleRate:(double)sampleRate
                            bitDepth:(NSInteger)bitDepth
                          completion:(void(^)(BOOL ok))completion {
    OBJRenderFileSpec spec;
    spec.sampleRate  = sampleRate;
    spec.bitDepth    = (int)bitDepth;
    spec.strictRange = true;
    [self renderObjectToFileAsync:objectID filePath:filePath start:startSecs end:endSecs
                             desc:objectID keepOwnTail:YES content:OBJContentRender{} fileSpec:spec
                       completion:completion];
}

// Le CONTENU d'un objet consolidé : « juste l'objet » (keepOwnTail), plage stricte à la fréquence
// de la carte et en 32 bits flottant (les réglages d'un bake), et le mode contenu de
// `renderObjectToFileAsync:` — rien coupé sur la cible, étendue du container non ouverte, fader
// forcé aux valeurs du modèle. @see la déclaration dans OBJEngineCore.h pour le contrat.
- (void)renderConsolidateContentToFileAsync:(NSString*)objectID
                                   filePath:(NSString*)filePath
                                      start:(double)startSecs
                                        end:(double)endSecs
                                     faders:(NSArray<NSDictionary*>*)faders
                                 completion:(void(^)(BOOL ok))completion {
    OBJRenderFileSpec spec;               // sampleRate 0 = la carte, 32 bits flottant : ceux d'un bake
    spec.strictRange = true;
    OBJContentRender content;
    content.enabled = true;
    // Repérage sur le graphe VIVANT, ici, sur le thread principal : clip porteur et identifiant du
    // fader de chaque objet du contenu. Un objet inconnu du moteur est ignoré (un contenu peut
    // porter un objet pas encore posé) ; l'absence de la cible, elle, fait refuser le rendu.
    for (NSDictionary* d in faders) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;
        NSString* oid = d[@"id"];
        if (![oid isKindOfClass:[NSString class]]) continue;
        const std::string k([oid UTF8String]);
        te::Clip* clip = nullptr;
        if (auto cit = _containerClipMap.find(k); cit != _containerClipMap.end()) clip = cit->second;
        else if (auto it = _clipMap.find(k); it != _clipMap.end())                clip = it->second.get();
        auto fit = _faderGainMap.find(k);
        if (!clip || fit == _faderGainMap.end() || !fit->second) {
            NSLog(@"[OBJ] renderConsolidateContent: %@ sans clip ou sans fader — ignoré", oid);
            continue;
        }
        OBJForcedFader f;
        f.clipID  = clip->itemID;
        f.faderID = fit->second->itemID;
        f.gainDb  = [d[@"gainDb"] floatValue];
        f.pan     = [d[@"pan"] floatValue];
        f.muted   = [d[@"muted"] boolValue];
        if (NSNumber* mm = d[@"midiMuted"]; [mm isKindOfClass:[NSNumber class]])
            if (auto mit = _midiClipMap.find(k); mit != _midiClipMap.end()) {
                f.hasMidiMute = true;
                f.midiMuted   = [mm boolValue];
                f.midiClipID  = mit->second->itemID;
            }
        for (NSDictionary* p in (NSArray*)d[@"gainCurve"])
            if ([p isKindOfClass:[NSDictionary class]])
                f.gainCurve.push_back({ juce::jmax(0.0, [p[@"t"] doubleValue]),
                                        [p[@"v"] floatValue],
                                        juce::jlimit(-1.0f, 1.0f, [p[@"c"] floatValue]) });
        content.faders.push_back(std::move(f));
    }
    [self renderObjectToFileAsync:objectID filePath:filePath start:startSecs end:endSecs
                             desc:objectID keepOwnTail:YES content:content fileSpec:spec
                       completion:completion];
}

// Avancement d'un bake (0…1), lu dans le handle du job exactement comme `exportProgress` — le
// renderer tient déjà ce compte pour l'export, un bake passe par le même EditRenderer. Balayage
// linéaire plutôt qu'une seconde map objet → job : il n'y a jamais que quelques rendus en vol
// (les bakes d'une sélection passent EN SÉRIE), et une seconde map serait une seconde chose à
// garder en phase avec `_renderJobs`, effacé dans le callback de fin.
// -1 = aucun rendu de cet objet n'est connu du moteur : pas encore lancé (le clone se construit
// sur le thread principal AVANT le job), déjà fini, ou jamais demandé. L'appelant garde alors ce
// qu'il affichait — c'est ce qui distingue « rien à dire » de « 0 % ».
- (void)cancelRenderForObject:(NSString*)objectID {
    if (!objectID) return;
    const std::string key([objectID UTF8String]);
    for (auto& entry : _renderJobs)
        if (entry.second.objectKey == key) {
            entry.second.cancelled = true;                    // read if the render has not started yet
            if (entry.second.handle) entry.second.handle->cancel();
        }
}

- (float)renderProgressForObject:(NSString*)objectID {
    if (!objectID) return -1.0f;
    const std::string key([objectID UTF8String]);
    for (auto& entry : _renderJobs) {
        const OBJRenderJob& job = entry.second;
        if (job.objectKey != key || !job.handle) continue;
        const float p = job.handle->getProgress();
        return juce::jlimit(0.0f, 1.0f, p);
    }
    return -1.0f;
}

// MARK: - Export — ensemble de clips à charger (filtre IN-OUT)
//
// Un export SUR COPIE clone tout l'Edit, plugins compris ; la plage borne ce qu'on REND, pas ce
// qu'on CHARGE. Ici on décide, depuis l'Edit VIVANT (les identifiants sont ceux de la copie),
// quels CLIPS gardent leurs plugins externes. Règle, volontairement LARGE — un export muet est pire
// qu'un export lent :
//   • un clip est gardé si sa position réelle (moteur) rencontre
//     [début − queue, fin + pré-roll] ; queue = max(30 s, 1,5 × la plus longue queue déclarée par un
//     plugin vivant), pré-roll = 10 s ;
//   • TOUJOURS gardés : les aux, les groupes infinis (sans fenêtre au moteur), tout container
//     inconnu du registre et tout type de clip inconnu — le doute autorise ;
//   • tout ancêtre d'un clip gardé, et tout descendant d'un container gardé qui BOUCLE (ses enfants
//     sont dans le repère du motif, pas de la timeline) ou qui a une vitesse ≠ 1 ; dans un
//     container ordinaire (temps local = temps edit) les enfants se jugent un par un ;
//   • fermeture transitive sur les clés de sidechain : la source (objet) visée par un plugin
//     d'un clip gardé, ou d'une piste/du Main, est gardée avec ses ancêtres et ses descendants.
// Pistes (stems, pool) et chaîne Main ne sont pas des clips : le filtre les charge toujours
// (@see OBJRenderPluginFilter::ExportScope). Les envois vers un aux n'ajoutent rien : le plugin d'envoi
// vit sur l'émetteur, qui se juge comme tout clip, et l'aux est toujours gardé.
- (OBJExportLoadScope)exportLoadScopeFrom:(double)startSecs to:(double)endSecs
                              livePlugins:(const te::Plugin::Array&)livePlugins {
    OBJExportLoadScope out;
    if (!_edit) return out;

    constexpr double kMinTail = 30.0, kPreRoll = 10.0, kInfiniteTail = 120.0;
    double tail = kMinTail;
    for (auto* p : livePlugins) {
        if (!p) continue;
        double t = p->getTailLength();
        if (std::isinf(t)) t = kInfiniteTail;
        if (t > 0.0) tail = std::max(tail, t * 1.5);
    }
    out.tailMargin = tail;
    out.preRoll    = kPreRoll;
    const double reachStart = startSecs - tail;
    const double reachEnd   = endSecs + kPreRoll;

    // Copies locales : une lambda ne lit pas les ivars sans capturer self.
    std::map<te::EditItemID, std::string> keyOf;
    for (auto& kv : _containerClipMap) if (kv.second) keyOf[kv.second->itemID] = kv.first;
    const std::unordered_set<std::string> auxKeys = _auxKeys;
    std::unordered_set<std::string> midiKeys, boundedKeys;
    for (auto& kv : _midiClipMap)   midiKeys.insert(kv.first);
    for (auto& kv : _groupBoundsMap) boundedKeys.insert(kv.first);

    std::map<te::EditItemID, te::Clip*>        clipById;
    std::map<te::EditItemID, te::EditItemID>   parentOf;

    auto alwaysOn = [&](te::Clip& c) -> bool {
        if (auto* cc = dynamic_cast<te::ContainerClip*>(&c)) {
            if (cc->isObjAuxBus()) return true;
            auto it = keyOf.find(cc->itemID);
            if (it == keyOf.end()) return true;                  // inconnu : le doute autorise
            if (auxKeys.count(it->second)) return true;
            if (midiKeys.count(it->second)) return false;        // objet MIDI : borné par son enfant
            if (boundedKeys.count(it->second)) return false;     // groupe borné : sa fenêtre
            return true;                                         // groupe INFINI (bus)
        }
        if (dynamic_cast<te::WaveAudioClip*>(&c) || dynamic_cast<te::MidiClip*>(&c)) return false;
        return true;                                             // type inconnu
    };
    auto reaches = [&](te::Clip& c) -> bool {
        const auto t = c.getPosition().time;
        return t.getStart().inSeconds() < reachEnd && t.getEnd().inSeconds() > reachStart;
    };
    auto loops = [&](te::Clip& c) -> bool {
        if (auto* cc = dynamic_cast<te::ContainerClip*>(&c))
            return cc->isLooping() || !cc->getLoopRange().isEmpty() || cc->getSpeedRatio() != 1.0;
        return false;
    };

    std::function<bool(te::Clip&, bool, te::EditItemID)> visit;
    visit = [&](te::Clip& c, bool forced, te::EditItemID parentID) -> bool {
        ++out.clipsTotal;
        clipById[c.itemID] = &c;
        parentOf[c.itemID] = parentID;
        const bool self = forced || alwaysOn(c) || reaches(c);
        bool anyChild = false;
        if (auto* owner = dynamic_cast<te::ClipOwner*>(&c)) {
            const bool childForced = forced || (self && loops(c));
            for (auto* ch : owner->getClips())
                if (ch) anyChild |= visit(*ch, childForced, c.itemID);
        }
        if (self || anyChild) { out.clips.insert(c.itemID); return true; }
        return false;
    };
    for (auto* t : te::getClipTracks(*_edit))
        for (auto* c : t->getClips())
            if (c) visit(*c, false, te::EditItemID());

    // Sidechain : plugin (hôte = clip propriétaire, ou invalide pour une piste/le Main) → tap visé.
    struct Dep { te::EditItemID host, tap; };
    std::vector<Dep> deps;
    std::function<void(const juce::ValueTree&, te::EditItemID)> scan;
    scan = [&](const juce::ValueTree& v, te::EditItemID host) {
        if (te::Clip::isClipState(v))              host = te::EditItemID::fromID(v);
        else if (te::TrackList::isTrack(v))        host = te::EditItemID();
        if (v.hasProperty(te::IDs::sidechainSourceID)) {
            auto tap = te::EditItemID::fromVar(v[te::IDs::sidechainSourceID]);
            if (tap.isValid()) deps.push_back({ host, tap });
        }
        for (int i = 0; i < v.getNumChildren(); ++i) scan(v.getChild(i), host);
    };
    scan(_edit->state, te::EditItemID());

    std::map<te::EditItemID, std::string> tapSource;
    for (auto& kv : _bridgeTapMap) if (kv.second) tapSource[kv.second->itemID] = kv.first;

    std::function<void(te::Clip&)> addDown;
    addDown = [&](te::Clip& c) {
        out.clips.insert(c.itemID);
        if (auto* o = dynamic_cast<te::ClipOwner*>(&c))
            for (auto* ch : o->getClips()) if (ch) addDown(*ch);
    };
    for (int guard = 0; guard < 64; ++guard) {
        bool changed = false;
        for (auto& d : deps) {
            if (d.host.isValid() && out.clips.count(d.host) == 0) continue;   // hôte écarté
            auto ts = tapSource.find(d.tap);
            if (ts == tapSource.end()) continue;                              // source = stem/Main
            te::Clip* src = [self bridgeClipForKey:ts->second];
            if (!src || out.clips.count(src->itemID)) continue;
            for (auto cur = src->itemID; cur.isValid();) {                    // ancêtres
                out.clips.insert(cur);
                auto pit = parentOf.find(cur);
                cur = pit == parentOf.end() ? te::EditItemID() : pit->second;
            }
            if (auto cit = clipById.find(src->itemID); cit != clipById.end()) addDown(*cit->second);
            changed = true;
        }
        if (!changed) break;
    }
    return out;
}

// MARK: - Export — rendu du mix complet
//
// Sans aucune des restrictions du bake : ni `tracksToDo` (vide = toutes les pistes), ni
// `allowedClips`. C'est la sortie générale telle qu'on l'entend, chaîne de
// mastering et fader master inclus (`useMasterPlugins`).
//
// Deux régimes (@see OBJEngineCore.h, où l'arbitrage est expliqué) :
//
//   • SUR COPIE — même ossature qu'un bake : flush des états → copie de l'arbre → clone en rôle
//     forRendering → ré-affirmation des états. L'app reste pleinement utilisable pendant le
//     rendu, mais le clone instancie les AU sur le thread principal. Le bake ne charge que sa
//     chaîne ; l'export charge TOUT SAUF les plugins de clips que la plage IN-OUT ne fait pas
//     sonner (@see OBJRenderPluginFilter::ExportScope, -exportLoadScopeFrom:to:livePlugins:).
//     Les jalons [PERF] disent où part ce temps d'attente et combien d'AU sont écartés.
//
//   • DIRECT — on rend l'Edit vivant. Rien à cloner, rien à instancier, rien à flusher : les
//     plugins qui vont rendre sont exactement ceux qu'on entend, avec leur état courant. Le
//     démarrage est immédiat. On arrête le transport et on déinitialise les plugins avant
//     (comme le fait Renderer::renderToFile pour ses rendus sur Edit vivant), puis on rend la
//     lecture au projet une fois le rendu fini.
// Le rendu SUR COPIE se découpe en trois temps (le « pont » gel / clone / rendu), qui ne changent rien
// à l'ordre ni au résultat d'un export lancé d'un seul geste, mais que la file d'exports appelle à
// des moments différents :
//   1. -makeExportSnapshotForRanges: — le GEL. Seul moment où l'on LIT l'Edit vivant : vidage des états
//      de plugins, ensemble de clips à charger par plage, copie nettoyée de l'arbre, archives ARA, trims.
//   2. -cloneForExport:rangeIndex: — le CLONE. Part d'un createCopy() FRAIS de l'arbre figé (jamais
//      d'un clone réutilisé : un clone qui a rendu a ses plugins dans un état qui n'est plus le gel).
//      Ne lit JAMAIS _edit.
//   3. -startExportRender:… — le RENDU (renderer, sonde, rappel de fin). Ne lit _edit que pour le
//      régime direct.
- (std::shared_ptr<OBJExportSnapshot>)makeExportSnapshotForRanges:(const std::vector<std::pair<double, double>>&)ranges {
    if (!_edit || ranges.empty()) return nullptr;
    auto snap = std::make_shared<OBJExportSnapshot>();
    snap->ranges = ranges;
    const double tStart = juce::Time::getMillisecondCounterHiRes();

    // Le clone instancie les AU déclarés dans l'arbre ; la plage borne ce qu'on REND, pas ce
    // qu'on CHARGE. On restreint donc le chargement des plugins de CLIPS à ceux que la fenêtre
    // fait sonner, en filtrant LARGE (@see exportLoadScopeFrom:to:livePlugins:) : pistes, stems,
    // aux et Main restent chargés sans condition, et dans le doute un clip est gardé — un
    // export muet est pire qu'un export lent.

    // Sans ce flush, le clone partirait du dernier état SÉRIALISÉ des plugins et non de ce
    // qu'on entend — un réglage touché depuis l'ouverture du projet ne serait pas dans le
    // fichier exporté. @see renderTrackToFileAsync, même précaution.
    auto livePlugins = objAllPluginsDeep(*_edit);
    for (auto* p : livePlugins)
        if (p && objCanFlushPluginState(*p)) { p->flushPluginStateToValueTree(); ++snap->flushedCount; }
    snap->livePluginCount = (int) livePlugins.size();
    const double tFlush = juce::Time::getMillisecondCounterHiRes();
    snap->flushMs = tFlush - tStart;

    // Une portée par plage (un lot de régions = un gel, une plage par région) ; l'union sert au
    // tampon ARA, que le clone relit seul dans l'arbre.
    snap->unionFiltering = true;
    for (auto& r : ranges) {
        snap->scopes.push_back([self exportLoadScopeFrom:r.first to:r.second livePlugins:livePlugins]);
        const auto& sc = snap->scopes.back();
        if (sc.clips.empty()) snap->unionFiltering = false;   // aucun filtre sur cette plage : tout est chargé
        snap->unionClips.insert(sc.clips.begin(), sc.clips.end());
    }
    const double tScope = juce::Time::getMillisecondCounterHiRes();
    snap->scopeMs = tScope - tFlush;

    snap->state = _edit->state.createCopy();
    [self stripHiddenTracksFromRenderCopy:snap->state];
    {   // Source ARA : les retouches vivent dans l'instance, pas dans l'arbre (@see objStampARAArchives).
        // Un clip ARA écarté est hors plage (donc muet) : repassé en lecture fichier, sans Melodyne.
        int demoted = 0;
        const int stamped = objStampARAArchives(_clipMap, snap->state,
                                                snap->unionFiltering ? &snap->unionClips : nullptr, &demoted);
        if (stamped > 0 || demoted > 0)
            NSLog(@"[ARA] export : %d archive(s) transmise(s) au clone, %d source(s) repassée(s) en fichier",
                  stamped, demoted);
    }
    // Ce que l'arbre ne porte pas : les trims des plugins et les liens des envois. Lus ICI, une fois : le
    // clone ne lit plus rien du vivant (@see liveTrimTable, liveSendTable).
    snap->trims = [self liveTrimTable];
    snap->sends = [self liveSendTable];
    snap->copyMs = juce::Time::getMillisecondCounterHiRes() - tScope;
    NSLog(@"[PERF] export : gel — flush %d/%d plugin(s) %.0f ms | filtre %zu plage(s) %.0f ms | copie d'arbre %.0f ms "
          @"| %zu trim(s)",
          snap->flushedCount, snap->livePluginCount, snap->flushMs, ranges.size(), snap->scopeMs, snap->copyMs,
          snap->trims.size());
    return snap;
}

- (std::unique_ptr<te::Edit>)cloneForExport:(const OBJExportSnapshot&)snap rangeIndex:(size_t)rangeIndex {
    if (rangeIndex >= snap.scopes.size() || !snap.state.isValid() || !_engine) return nullptr;
    const OBJExportLoadScope& loadScope = snap.scopes[rangeIndex];
    const bool filtering = !loadScope.clips.empty();
    const double tStart = juce::Time::getMillisecondCounterHiRes();

    auto stateCopy = snap.state.createCopy();
    const double tCopy = juce::Time::getMillisecondCounterHiRes();
    int refusedAU = 0, consultedAU = 0;
    std::unique_ptr<te::Edit> clone;
    {
        std::optional<OBJRenderPluginFilter::ExportScope> pluginFilter;
        if (filtering) pluginFilter.emplace(loadScope.clips);
        clone = te::loadEditFromState(*_engine, stateCopy, te::Edit::EditRole::forRendering);
        refusedAU = OBJRenderPluginFilter::refused;
        consultedAU = OBJRenderPluginFilter::consulted;
    }
    const double tClone = juce::Time::getMillisecondCounterHiRes();
    const auto& range = snap.ranges[rangeIndex];
    if (filtering)
        NSLog(@"[PERF] export : filtre IN-OUT [%.2f s → %.2f s] : %d/%d clips gardés "
              @"(queue %.0f s, pré-roll %.0f s, calcul %.1f ms) | %d AU écartés / %d déclarés",
              range.first, range.second, (int)loadScope.clips.size(), loadScope.clipsTotal,
              loadScope.tailMargin, loadScope.preRoll, snap.scopeMs, refusedAU, consultedAU);
    else
        NSLog(@"[PERF] export : pas de filtre IN-OUT (aucun clip)");
    if (!clone) return nullptr;
    objUpgradeResamplingForRender(*clone);   // sincBest sur la copie ; le rendu DIRECT garde sincMedium

    [self forcePluginStatesForRenderClone:*clone];
    [self installTrimProbes:snap.trims onClone:*clone];
    [self installSendLinks:snap.sends onClone:*clone];
    const double tForce = juce::Time::getMillisecondCounterHiRes();

    const auto auCount = objCountExternalPlugins(*clone);
    NSLog(@"[PERF] export : flush %d/%d plugin(s) %.0f ms | copie d'arbre %.0f ms | "
          @"clone %.0f ms (%d/%d AU chargés) | ré-affirmation %.0f ms",
          snap.flushedCount, snap.livePluginCount, snap.flushMs, snap.copyMs + (tCopy - tStart),
          tClone - tCopy, auCount.loaded, auCount.declared, tForce - tClone);
    return clone;
}

- (void)exportMixToFileAsync:(NSString*)filePath
                       start:(double)startSecs
                         end:(double)endSecs
                  sampleRate:(double)sampleRate
                    bitDepth:(NSInteger)bitDepth
                   dithering:(BOOL)dithering
                  onEditCopy:(BOOL)onEditCopy
                  completion:(void(^)(BOOL ok, NSString* _Nullable errorMessage))completion {
    if (!_edit) { if (completion) completion(NO, @"Aucun projet chargé."); return; }
    if (!_exportJobID.empty()) {
        if (completion) completion(NO, @"Un export est déjà en cours.");
        return;
    }
    if (endSecs <= startSecs) {
        if (completion) completion(NO, @"La sélection temporelle est vide.");
        return;
    }

    const double tStart = juce::Time::getMillisecondCounterHiRes();

    // Edit à rendre : le clone en régime « sur copie » (gel local, puis clone), l'Edit vivant en direct.
    std::unique_ptr<te::Edit> clone;

    if (onEditCopy) {
        const std::vector<std::pair<double, double>> ranges { { startSecs, endSecs } };
        auto snap = [self makeExportSnapshotForRanges:ranges];
        if (!snap) { if (completion) completion(NO, @"Copie du projet impossible."); return; }
        clone = [self cloneForExport:*snap rangeIndex:0];
        if (!clone) { if (completion) completion(NO, @"Copie du projet impossible."); return; }
    } else {
        // Rendu direct. Le graphe de rendu va s'emparer des plugins vivants : on arrête d'abord
        // le transport, puis on déinitialise les plugins pour qu'ils soient repréparés à la
        // fréquence et à la taille de bloc du rendu (c'est la séquence de
        // Renderer::renderToFile). EditRenderer, lui, retirera l'Edit du device manager
        // (Edit::ScopedRenderStatus) — la lecture est rendue au projet dans le completion.
        _edit->getTransport().stop(false, false);
        te::Renderer::turnOffAllPlugins(*_edit);
        NSLog(@"[PERF] export direct : transport arrêté et plugins déinitialisés en %.0f ms "
              @"(pas de clone, pas d'instanciation)",
              juce::Time::getMillisecondCounterHiRes() - tStart);
    }

    [self startExportRender:clone filePath:filePath start:startSecs end:endSecs sampleRate:sampleRate
                   bitDepth:bitDepth dithering:dithering direct:!onEditCopy tStart:tStart completion:completion];
}

// Le RENDU d'un export : renderer, sonde de crêtes, rappel de fin, job. `clone` est l'Edit à rendre
// (null en régime direct : on rend alors l'Edit vivant) ; il est PRIS ici (le job le possède).
- (void)startExportRender:(std::unique_ptr<te::Edit>&)clone
                 filePath:(NSString*)filePath
                    start:(double)startSecs
                      end:(double)endSecs
               sampleRate:(double)sampleRate
                 bitDepth:(NSInteger)bitDepth
                dithering:(BOOL)dithering
                   direct:(BOOL)direct
                   tStart:(double)tStart
               completion:(void(^)(BOOL ok, NSString* _Nullable errorMessage))completion {
    auto& dm = _engine->getDeviceManager();
    te::Edit* renderEdit = direct ? _edit.get() : clone.get();
    te::Renderer::Parameters r(*renderEdit);
    // tracksToDo et allowedClips laissés VIDES : le renderer prend alors tout (@see
    // render_utils::createRenderTask, `allowedTracks = tracksToDo.isZero() ? nullptr : …`).
    r.destFile           = juce::File(juce::String::fromUTF8([filePath UTF8String]));
    if (!objClearRenderDestination(r.destFile)) {
        if (direct && _edit) _edit->getTransport().ensureContextAllocated();   // rendu direct : transport déjà arrêté
        if (completion) completion(NO, @"Le fichier de destination existe et ne peut pas être remplacé.");
        return;
    }
    // Format d'après l'extension (@see objIsFlacDestination). FLAC : 16 ou 24 bits entiers ; le
    // panneau ne propose pas le 32 flottant avec ce format, mais on borne ici aussi, un 32 faisant
    // échouer la création de l'écrivain donc tout l'export.
    if (objIsFlacDestination(r.destFile)) {
        r.audioFormat    = _flacFormat.get();
        r.bitDepth       = objFlacBitDepth((int)bitDepth);
    } else {
        r.audioFormat    = _wavFormat.get();   // @see OBJWavAudioFormat (bext : « created by objekat »)
        r.bitDepth       = (int)bitDepth;
    }
    r.sampleRateForAudio = sampleRate > 0 ? sampleRate : dm.getSampleRate();
    r.blockSizeForAudio  = dm.getBlockSize();
    r.time               = te::TimeRange(te::TimePosition::fromSeconds(startSecs),
                                         te::TimePosition::fromSeconds(endSecs));
    // Pas d'endAllowance : la fenêtre demandée est celle qu'on écrit, à la milliseconde près.
    // (C'est le sens de la remarque de Tracktion sur ce champ — utile aux freezes, pas aux
    // exports, où l'utilisateur a choisi ses bornes.)
    r.usePlugins         = true;
    r.useMasterPlugins   = true;   // chaîne de mastering + fader master
    r.canRenderInMono    = false;  // stéréo garantie, même si le mix est mono
    // Choix de l'appelant, pas déduction de la profondeur. En 32 bits flottant le renderer
    // n'écrit rien à quantifier : le drapeau est alors sans objet quoi qu'on demande.
    r.ditheringEnabled   = dithering;

    NSString* jobKey = [[NSUUID UUID] UUIDString];
    std::string jobID([jobKey UTF8String]);
    if (completion) _exportCompletions[jobKey] = [completion copy];
    juce::File outFile = r.destFile;
    __unsafe_unretained OBJEngineCore* weakSelf = self;

    // La sonde est refaite à chaque export : celle du précédent a fini son office au moment où
    // celui-ci commence. @see OBJExportTap
    _exportTap = std::make_shared<OBJExportTap>();

    const auto tap = _exportTap;
    // Ends the export without a render (nothing started, or the reversed sources never came).
    auto fail = [weakSelf, jobID, direct](NSString* message) {
        weakSelf->_renderJobs.erase(jobID);
        if (weakSelf->_exportJobID == jobID) weakSelf->_exportJobID.clear();
        // En direct, le transport a déjà été arrêté et les plugins déinitialisés : on remet le
        // projet en état de jouer avant de rendre la main sur l'échec.
        if (direct && weakSelf->_edit) weakSelf->_edit->getTransport().ensureContextAllocated();
        NSString* k = [NSString stringWithUTF8String:jobID.c_str()];
        void (^cb)(BOOL, NSString*) = [[weakSelf->_exportCompletions[k] retain] autorelease];
        [weakSelf->_exportCompletions removeObjectForKey:k];
        if (cb) cb(NO, message);
    };

    auto start = [weakSelf, r, jobID, outFile, direct, tap, fail](NSString* why) {
    if (why) { fail(why); return; }
    auto handle = te::EditRenderer::render(r,
        [weakSelf, jobID, outFile, direct](tl::expected<juce::File, std::string> res) {
            const bool ok = res.has_value() && outFile.existsAsFile();
            std::string err = res.has_value() ? std::string() : res.error();
            juce::MessageManager::callAsync([weakSelf, jobID, ok, err, direct] {
                // Détruit le clone (donc ferme tous ses AU) sur le message thread, comme pour
                // les bakes : c'est le second temps d'attente, celui d'après le rendu.
                //
                // En rendu direct il n'y a pas de clone à détruire, mais cet effacement compte
                // quand même : le destructeur du Handle JOINT le thread de rendu, donc à son
                // retour l'Edit::ScopedRenderStatus du renderer est défait et l'Edit n'est plus
                // « en rendu ». C'est la condition pour que ensureContextAllocated ci-dessous
                // fasse quelque chose (il ne fait rien tant que Edit::isRendering()).
                const double tDel = juce::Time::getMillisecondCounterHiRes();
                weakSelf->_renderJobs.erase(jobID);
                const double delMs = juce::Time::getMillisecondCounterHiRes() - tDel;
                if (delMs >= 1)
                    NSLog(@"[PERF] export : clone détruit en %.0f ms (thread principal)", delMs);
                if (weakSelf->_exportJobID == jobID) weakSelf->_exportJobID.clear();

                // Rendu direct : on rend sa lecture au projet. Les plugins sortent du graphe de
                // rendu préparés pour LUI (fréquence, taille de bloc) — on les déinitialise pour
                // que la réallocation les reprépare aux réglages de la carte son.
                if (direct && weakSelf->_edit) {
                    te::Renderer::turnOffAllPlugins(*weakSelf->_edit);
                    weakSelf->_edit->getTransport().ensureContextAllocated();
                }
                NSString* k = [NSString stringWithUTF8String:jobID.c_str()];
                void (^cb)(BOOL, NSString*) = [[weakSelf->_exportCompletions[k] retain] autorelease];
                [weakSelf->_exportCompletions removeObjectForKey:k];
                if (cb) cb(ok ? YES : NO,
                           ok ? nil : [NSString stringWithUTF8String:err.c_str()]);
            });
        }, tap);

    if (!handle) {
        NSLog(@"[OBJ] exportMixToFileAsync: EditRenderer::render a échoué");
        fail(@"Le moteur n'a pas pu préparer le rendu.");
        return;
    }
    weakSelf->_renderJobs[jobID].handle = handle;
    };

    // A direct render reads the live Edit, whose clips already point at their reversed copy: the renderer
    // waits for it by itself. Only a clone has to be given its sources.
    auto wait = direct ? nullptr : std::make_unique<OBJReversedSourceWait>(*clone, juce::Array<te::Clip*>());
    _renderJobs[jobID] = OBJRenderJob{ std::move(clone), nullptr, {}, std::move(wait) };   // clone nul en direct
    _exportJobID = jobID;
    [self whenReversedSourcesReadyForJob:jobID start:start];
    NSLog(@"[PERF] export : %.0f ms sur le thread principal avant de rendre la main",
          juce::Time::getMillisecondCounterHiRes() - tStart);
    NSLog(@"[OBJ] export %@ [%.2f s → %.2f s] %.0f Hz / %ld bits%s (job %s, %s)",
          filePath, startSecs, endSecs, sampleRate, (long)bitDepth,
          dithering ? " + dithering" : "", jobID.c_str(),
          direct ? "direct" : "sur copie");
}

// MARK: - Export — gels (copies figées du projet, rendues plus tard)
//
// Le gel prend, à UN instant, tout ce qu'un export lit de l'Edit vivant ; le rendu part ensuite de
// ce gel seul. C'est ce qui permet à la file d'exports de rendre un projet tel qu'il était à
// l'ajout alors que l'utilisateur l'a modifié depuis, ou a changé d'onglet. @see OBJExportSnapshot.

- (NSString* _Nullable)freezeExportSnapshotForRanges:(NSArray<NSArray<NSNumber*>*>*)ranges {
    if (!_edit || ranges.count == 0) return nil;
    std::vector<std::pair<double, double>> rs;
    for (NSArray<NSNumber*>* r in ranges) {
        if (r.count < 2) return nil;
        const double a = r[0].doubleValue, b = r[1].doubleValue;
        if (!(b > a)) return nil;
        rs.emplace_back(a, b);
    }
    auto snap = [self makeExportSnapshotForRanges:rs];
    if (!snap) return nil;
    NSString* key = [[NSUUID UUID] UUIDString];
    _exportSnapshots[std::string([key UTF8String])] = std::move(snap);
    return key;
}

- (void)releaseExportSnapshot:(NSString*)snapshotID {
    if (!snapshotID) return;
    _exportSnapshots.erase(std::string([snapshotID UTF8String]));
}

- (void)releaseAllExportSnapshots {
    _exportSnapshots.clear();
}

- (NSInteger)exportSnapshotCount { return (NSInteger) _exportSnapshots.size(); }

// Rendu d'UNE plage d'un gel : un clone FRAIS (createCopy() de l'arbre figé, plugins chargés selon la
// portée de CETTE plage), puis le rendu ordinaire. Ne lit jamais l'Edit vivant ; ne touche pas au gel
// (le libérer est l'affaire de l'appelant, un lot rendant plusieurs plages du même gel).
- (void)exportMixToFileAsync:(NSString*)filePath
                fromSnapshot:(NSString*)snapshotID
                  rangeIndex:(NSInteger)rangeIndex
                       start:(double)startSecs
                         end:(double)endSecs
                  sampleRate:(double)sampleRate
                    bitDepth:(NSInteger)bitDepth
                   dithering:(BOOL)dithering
                  completion:(void(^)(BOOL ok, NSString* _Nullable errorMessage))completion {
    if (!_exportJobID.empty()) {
        if (completion) completion(NO, @"Un export est déjà en cours.");
        return;
    }
    if (endSecs <= startSecs) {
        if (completion) completion(NO, @"La sélection temporelle est vide.");
        return;
    }
    auto it = snapshotID ? _exportSnapshots.find(std::string([snapshotID UTF8String])) : _exportSnapshots.end();
    if (it == _exportSnapshots.end() || !it->second) {
        if (completion) completion(NO, @"Copie figée du projet introuvable.");
        return;
    }
    if (rangeIndex < 0 || (size_t) rangeIndex >= it->second->scopes.size()) {
        if (completion) completion(NO, @"Plage inconnue dans la copie figée.");
        return;
    }
    // Un clone se fait sur le message thread ; on tient le gel le temps de l'appel (le rappel ne le
    // lit plus : le clone possède désormais sa propre copie de l'arbre).
    auto snap = it->second;
    const double tStart = juce::Time::getMillisecondCounterHiRes();
    std::unique_ptr<te::Edit> clone = [self cloneForExport:*snap rangeIndex:(size_t) rangeIndex];
    if (!clone) { if (completion) completion(NO, @"Copie du projet impossible."); return; }
    [self startExportRender:clone filePath:filePath start:startSecs end:endSecs sampleRate:sampleRate
                   bitDepth:bitDepth dithering:dithering direct:NO tStart:tStart completion:completion];
}

- (NSNumber*)takeRenderPeakForFilePath:(NSString*)filePath {
    const std::string key([filePath UTF8String]);
    auto it = _renderPeaks.find(key);
    if (it == _renderPeaks.end()) return nil;
    NSNumber* v = @(it->second);
    _renderPeaks.erase(it);
    return v;
}

- (float)exportProgress {
    if (_exportJobID.empty()) return 0.0f;
    auto it = _renderJobs.find(_exportJobID);
    if (it == _renderJobs.end() || !it->second.handle) return 0.0f;
    return it->second.handle->getProgress();
}

- (BOOL)isExporting { return !_exportJobID.empty(); }

+ (NSInteger)exportPeakResolution { return OBJExportTap::kBuckets; }

- (NSData*)exportPeaks {
    if (!_exportTap) return nil;
    const int n = juce::jlimit(0, OBJExportTap::kBuckets,
                               _exportTap->filled.load(std::memory_order_relaxed));
    if (n <= 0) return [NSData data];
    std::vector<float> out((size_t) n * 2);
    for (int i = 0; i < n; ++i) {
        out[(size_t) i * 2]     = _exportTap->lo[i].load(std::memory_order_relaxed);
        out[(size_t) i * 2 + 1] = _exportTap->hi[i].load(std::memory_order_relaxed);
    }
    return [NSData dataWithBytes:out.data() length:out.size() * sizeof(float)];
}

- (NSData*)exportLoudnessBlocksFrom:(NSInteger)from {
    if (!_exportTap) return nil;
    OBJExportTap::LoudSeries* series = _exportTap->loudSeries.load(std::memory_order_acquire);
    if (!series) return [NSData data];
    // Le compteur d'ABORD, en acquire : tout sous-bloc qu'il compte est entièrement écrit.
    const int n = juce::jlimit(0, series->capacity, _exportTap->loudBlocks.load(std::memory_order_acquire));
    const int start = (int) juce::jlimit<NSInteger>(0, (NSInteger) n, from);
    if (start >= n) return [NSData data];
    std::vector<double> out((size_t) (n - start) * 2);
    for (int i = start; i < n; ++i) {
        out[(size_t) (i - start) * 2]     = series->energy[(size_t) i].load(std::memory_order_relaxed);
        out[(size_t) (i - start) * 2 + 1] = (double) series->truePeak[(size_t) i].load(std::memory_order_relaxed);
    }
    return [NSData dataWithBytes:out.data() length:out.size() * sizeof(double)];
}

- (void)cancelExport {
    if (_exportJobID.empty()) return;
    auto it = _renderJobs.find(_exportJobID);
    if (it != _renderJobs.end()) {
        it->second.cancelled = true;                          // read if the render has not started yet
        if (it->second.handle) it->second.handle->cancel();
    }
    // Ni effacement du job ni appel de completion ici : le thread de rendu voit le drapeau,
    // s'arrête et appelle le callback avec « Cancelled » — c'est là que tout se nettoie.
}

// MARK: - AUX et sends — internes à un ContainerClip
//
// Un aux est un ContainerClip marqué `objAuxBus`, enfant du même container que ses émetteurs.
// Il ne joue pas de contenu : le graphe le sort des enfants avant de bâtir leur CombiningNode,
// et lui substitue un ObjAuxReturnNode qui somme les taps des envois, suivi de la chaîne de FX
// de l'aux et de ses fades. Le tout est sommé avec la sortie sèche du container.
//
// SCOPE — since patch 0039 (docs/plan_sends_rework.md) the engine keeps NO copy of the rule. The model
// (BridgeScope, `SendIndex`) decides which sends exist, at any group depth, and tells the engine through
// -ensureBridgeSendFrom:toAux:levelDb:gated: (an ObjBridgeSendPlugin, a tap on the audio bridge read by
// the aux's return). The first, pre-bridge implementation of sends was deleted in INC 2.
//
// Un envoi est un plugin moteur (ObjBridgeSendPlugin) posé par la transaction du pont, voir
// -ensureBridgeSendFrom:toAux:levelDb:gated: ; sa POSITION dans la chaîne de l'émetteur (post-fader par
// défaut) est celle que le modèle demande, voir -applySendPositionsForKey:.

static void logRoutingDisabledOnce(const char* what) {
    static std::unordered_set<std::string> seen;
    if (seen.insert(what).second)
        NSLog(@"[OBJ] %s : envoi non posé", what);
}

static std::string sendMapKey(const std::string& senderKey, const std::string& auxKey) {
    return senderKey + "|" + auxKey;
}

// Le graphe doit être rebâti : la liste des envois qui alimentent un retour est FIGÉE au build
// (ObjAuxReturnNode reçoit les plugins, il ne les cherche pas à chaque bloc), et l'ensemble des
// aux détermine la forme même du montage. Sans ça, poser un envoi pendant la lecture ne
// s'entendrait qu'au prochain changement qui reconstruit, par hasard.
- (void)rebuildGraphForAuxTopology {
    if (_edit) _edit->restartPlayback();
}

- (void)createAux:(NSString*)auxID lane:(NSInteger)lane {
    if (!_edit) return;
    std::string key([auxID UTF8String]);
    if (_containerClipMap.count(key)) return;   // idempotent

    // Posé sur la piste de son compartiment. Un aux ENFANT de groupe n'y passera qu'un instant :
    // l'appelant enchaîne aussitôt sur assignObject:, qui le déplace dans son container.
    te::ClipOwner* owner = [self clipOwnerForKey:key lane:(int)lane];
    if (!owner) return;

    te::TimeRange span(te::TimePosition::fromSeconds(0.0),
                       te::TimePosition::fromSeconds(kEmptyContainerSpanSecs));
    auto* raw = te::insertNewClip(*owner, te::TrackItem::Type::container, span);
    auto* cc  = dynamic_cast<te::ContainerClip*>(raw);
    if (!cc) { NSLog(@"[OBJ] createAux: création du container refusée (%@)", auxID); return; }

    juce::String shortID = juce::String::fromUTF8(key.c_str()).substring(0, 8);
    cc->setName("Aux " + shortID);
    cc->setAutoTempo(false);
    cc->setObjAuxBus(true);          // ce drapeau seul distingue un aux d'un groupe

    _containerClipMap[key] = cc;
    _auxKeys.insert(key);

    // Même chaîne de fin qu'un groupe : fader puis ObjWindowFade. La fenêtre de l'aux borne donc
    // aussi la QUEUE de ses propres FX — c'est la règle commune, et un bus de reverb qui doit
    // laisser sonner sa queue se déclare INFINI (updateAuxWindow: le ramène à kOpenWindowSecs).
    // À ne pas confondre avec le gate d'ObjAuxReturnNode, qui borne l'ENTRÉE du retour (les taps)
    // en amont des FX de l'aux.
    if (auto* pl = cc->getPluginList())
        [self installObjectChainTail:*pl forKey:key
                              volume:0.0f pan:0.0f
                              window:te::TimeRange(te::TimePosition::fromSeconds(0.0),
                                                   te::TimePosition::fromSeconds(kOpenWindowSecs))
                              fadeIn:0.0 fadeOut:0.0];

    // Un aux top-level ajoute une branche de retour à la racine de l'Edit → forme du graphe.
    [self rebuildGraphForAuxTopology];
    NSLog(@"[OBJ] createAux(container): %@ lane=%ld", auxID, (long)lane);
}

// Compat : ancienne signature sans lane (lane 0 par défaut).
- (void)createAux:(NSString*)auxID {
    [self createAux:auxID lane:0];
}

- (void)updateAuxWindow:(NSString*)auxID
                  start:(double)startSecs
                    end:(double)endSecs
                 fadeIn:(double)fadeInSecs
                fadeOut:(double)fadeOutSecs {
    if (!_edit) return;
    std::string key([auxID UTF8String]);
    if (!_containerClipMap.count(key)) return;

    // Un aux vivant DANS un groupe suit son parent et peut donc passer sous le zéro : même règle
    // de tête que partout, et ici elle ne porte que sur le fondu. @see _headCutMap
    [self noteHeadCutForKey:key modelStart:startSecs];

    // Contrairement à un groupe, un aux BORNE TOUJOURS son étendue par sa fenêtre : il n'a pas
    // d'enfants sur qui retomber, et l'enveloppe vide l'écraserait à kEmptyContainerSpanSecs.
    // Ça ne coûte rien : un aux ne passe jamais par le CombiningNode d'une lane (sans enfants,
    // createNodeForContainerClip ne produit aucun nœud) — c'est ObjAuxReturnNode qui lit ces bornes.
    //
    // Un aux INFINI est ramené à kOpenWindowSecs au lieu du 1e9 du modèle : l'étendue d'un clip
    // entre dans `Edit::getLength()`, et rien ne gagne à ce qu'une session dure mille ans.
    const double s = juce::jmax(0.0, startSecs);
    double e = (endSecs > s) ? endSecs : s + kEmptyContainerSpanSecs;
    if (e >= kInfiniteWindowThresholdSecs) e = s + kOpenWindowSecs;
    _groupBoundsMap[key] = te::TimeRange(te::TimePosition::fromSeconds(s),
                                         te::TimePosition::fromSeconds(e));

    // AVANT de poser les fondus : c'est ce recalage qui donne au container son étendue réelle.
    [self refreshContainerSpanForKey:key];

    auto it = _containerClipMap.find(key);
    if (it == _containerClipMap.end()) return;

    // Même fin de chaîne qu'un groupe : la fenêtre et les fondus sont ceux de l'ObjWindowFade,
    // et les fondus du clip restent à zéro. @see updateGroupWindow:
    const auto span = it->second->getPosition().time;
    [self setWindowForKey:key
                    start:span.getStart().inSeconds()
                      end:span.getEnd().inSeconds()
                   fadeIn:std::max(0.0, fadeInSecs)
                  fadeOut:std::max(0.0, fadeOutSecs)];

    it->second->setFadeIn (te::TimeDuration());
    it->second->setFadeOut(te::TimeDuration());
}

- (void)removeAux:(NSString*)auxID {
    if (!_edit) return;
    std::string key([auxID UTF8String]);
    auto cit = _containerClipMap.find(key);
    if (cit == _containerClipMap.end()) return;

    // Les envois qui visaient cet aux n'ont plus de destinataire : un envoi dont l'aux disparaît n'a plus de
    // lecteur, son tap écrirait pour rien.
    for (auto it = _bridgeSendMap.begin(); it != _bridgeSendMap.end(); ) {
        const std::string& k = it->first;
        const auto sep = k.find('|');
        if (sep != std::string::npos && k.compare(sep + 1, std::string::npos, key) == 0) {
            [self purgeSendChainOf:it->second.get()];     // the plugins it carries go with it (INC 3)
            if (it->second) it->second->removeFromParent();
            it = _bridgeSendMap.erase(it);
        } else {
            ++it;
        }
    }

    std::string parentKey;
    if (auto ow = _childOwnerMap.find(key); ow != _childOwnerMap.end()) parentKey = ow->second;

    [self closeEditorsAndPurgePluginsForObjectID:auxID];
    cit->second->removeFromParent();
    _auxKeys.erase(key);
    [self forgetObjectBookkeeping:key];
    if (!parentKey.empty()) [self refreshContainerSpanForKey:parentKey];
    [self pruneEmptyPoolTracks];
    [self rebuildGraphForAuxTopology];
    NSLog(@"[OBJ] removeAux(container): %@", auxID);
}

- (void)setSendLevel:(NSString*)senderID toAux:(NSString*)auxID levelDb:(float)levelDb {
    std::string sKey([senderID UTF8String]), aKey([auxID UTF8String]);
    // Hot (patch 0039): the plugin smooths the ramp, the graph is not rebuilt.
    if (auto bit = _bridgeSendMap.find(sendMapKey(sKey, aKey)); bit != _bridgeSendMap.end())
        if (auto* s = dynamic_cast<te::ObjBridgeSendPlugin*>(bit->second.get())) s->setLevelDb(levelDb);
}


// MARK: - The audio bridge (sidechain) — docs/plan_sidechain.md §5.8
//
// The model (EditViewModel+Bridge, from `BridgeScope.plan`) decides WHAT is routed; this section
// only lays it down, in ONE transaction per sync: beginBridgeSync, then the ensure/set calls for
// every active route, then commitBridgeSync, which clears what the sync did not touch and asks for
// ONE rebuild. Everything here runs on the main thread, and none of it is recorded anywhere the
// model does not know about: a tap is an engine-only plugin (the model never sees it), and the
// sidechain source / rank / wires on a model plugin are stripped from the state the model keeps
// (@see objStripBridgeState), so the model stays the sole authority and the undo snapshot never
// sees them.

static NSString* objNS(const juce::String& s);   // defined with the other debug helpers, below

// The clip (audio, container or MIDI) an object key names, or nullptr.
- (te::Clip*)bridgeClipForKey:(const std::string&)key {
    if (auto it = _containerClipMap.find(key); it != _containerClipMap.end()) return it->second;
    if (auto it = _clipMap.find(key); it != _clipMap.end())                    return it->second.get();
    if (auto it = _midiClipMap.find(key); it != _midiClipMap.end())            return it->second.get();
    return nullptr;
}

- (void)beginBridgeSync {
    _bridgeTouchedTaps.clear();
    _bridgeTouchedKeyed.clear();
    _bridgeTouchedRanked.clear();
    _bridgeTouchedSends.clear();
}

- (void)setBridgeRank:(NSInteger)rank forID:(NSString*)uuid {
    if (!_edit || !uuid) return;
    std::string key([uuid UTF8String]);
    if (rank > 0) { _bridgeRankedKeys.insert(key); _bridgeTouchedRanked.insert(key); }
    else          { _bridgeRankedKeys.erase(key); }

    te::Clip* clip = [self bridgeClipForKey:key];
    if (!clip) return;

    // A child of a group, and an aux: the rank is a property of its own clip, read by
    // createNodeForContainerClip (children) — nothing moves.
    if (_childOwnerMap.count(key) || _auxKeys.count(key)) {
        const int current = (int) clip->state.getProperty(te::objbridge_ids::rank, 0);
        if (current == (int) rank) return;
        if (rank > 0) clip->state.setProperty(te::objbridge_ids::rank, (int) rank, nullptr);
        else          clip->state.removeProperty(te::objbridge_ids::rank, nullptr);
        _bridgeDirty = true;
        return;
    }

    // Any other top-level object: it runs on the pool track of its (stem, lane, rank), so the rank
    // moves it to that track — the same gesture as a lane change.
    const OBJTrackSlot current = [self slotOfTrack:objOwningTrack(*clip)];
    if (current.lane < 0 || current.rank == (int) rank) return;
    auto* dest = [self trackForSlot:OBJTrackSlot{ current.stemKey, current.lane, (int) rank }];
    if (!dest || clip->getParent() == static_cast<te::ClipOwner*>(dest)) return;
    if (!moveClipToOwner(*clip, *dest)) {
        NSLog(@"[BRIDGE] setBridgeRank: move refused (%s)", key.c_str());
        return;
    }
    [self pruneEmptyPoolTracks];
    _bridgeDirty = true;
}

- (void)ensureBridgeTapForSource:(NSString*)sourceKey rank:(NSInteger)rank {
    if (!_edit || !sourceKey) return;
    std::string key([sourceKey UTF8String]);
    // The Main is never a source (D4); its list is the master chain.
    if (!_masterStemKey.empty() && key == _masterStemKey) return;
    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) return;

    _bridgeTouchedTaps.insert(key);

    if (auto it = _bridgeTapMap.find(key); it != _bridgeTapMap.end()) {
        // Still in the list? A recompile of the chain can have remade it (the same check ensureBridgeSend makes).
        bool stillInList = false;
        for (auto* p : *pl) if (p == it->second.get()) { stillInList = true; break; }
        if (stillInList) {
            if ((int) it->second->state.getProperty(te::objbridge_ids::rank, -1) != (int) rank) {
                it->second->state.setProperty(te::objbridge_ids::rank, (int) rank, nullptr);
                _bridgeDirty = true;
            }
            return;
        }
        _bridgeTapMap.erase(it);
    }

    // Adopt a tap already present in the chain but absent from the registry, never double it.
    for (auto* p : *pl) {
        if (dynamic_cast<te::BridgeTapSource*>(p) != nullptr) {
            _bridgeTapMap[key] = te::Plugin::Ptr(p);
            if ((int) p->state.getProperty(te::objbridge_ids::rank, -1) != (int) rank)
                p->state.setProperty(te::objbridge_ids::rank, (int) rank, nullptr);
            _bridgeDirty = true;
            return;
        }
    }

    // At the END of the chain: after the fader AND the window (post-fader, post-window — D1), for a
    // stem after the bus gain and the meter.
    te::Plugin::Ptr tap = pl->insertPlugin(te::ObjBridgeTapPlugin::create(), pl->size());
    if (!tap) { NSLog(@"[BRIDGE] ensureBridgeTap: insertion refused (%s)", key.c_str()); return; }
    tap->state.setProperty(te::objbridge_ids::rank, (int) rank, nullptr);
    tap->state.setProperty(te::objbridge_ids::source, juce::String(key), nullptr);
    _bridgeTapMap[key] = tap;
    _bridgeDirty = true;
}

// Removes a plugin's key: its source, its wires, the compressor's trigger flag, its rank.
// Returns YES if there was anything to remove.
- (BOOL)clearSidechainOnPlugin:(te::Plugin&)plugin {
    bool changed = false;
    if (plugin.state.hasProperty(te::IDs::sidechainSourceID)) {
        plugin.state.removeProperty(te::IDs::sidechainSourceID, nullptr);
        changed = true;
    }
    auto wires = plugin.state.getChildWithName(te::IDs::SIDECHAINCONNECTIONS);
    if (wires.isValid()) { plugin.state.removeChild(wires, nullptr); changed = true; }
    if (auto* comp = dynamic_cast<te::CompressorPlugin*>(&plugin))
        if (comp->useSidechainTrigger.get()) {
            plugin.state.setProperty(te::IDs::sidechainTrigger, false, nullptr);   // no undo manager
            changed = true;
        }
    if (plugin.state.hasProperty(te::objbridge_ids::rank)) {
        plugin.state.removeProperty(te::objbridge_ids::rank, nullptr);
        changed = true;
    }
    return changed;
}

// An external plugin still instantiating asynchronously does not know its buses yet.
static bool objPluginIsLoaded(te::Plugin& plugin) {
    if (auto* ext = dynamic_cast<te::ExternalPlugin*>(&plugin)) return !ext->isInitialisingAsync();
    return true;
}

// A local copy of Plugin::guessSidechainRouting's table (tracktion_Plugin.cpp), writing with NO undo
// manager: the original records into the Edit's UndoManager, where the app writes nothing else.
static void objLayBridgeWires(te::Plugin& plugin) {
    juce::StringArray ins;
    plugin.getChannelNames(&ins, nullptr);
    auto wire = [&](int src, int dst) { plugin.makeConnection(src, dst, nullptr); };

    if (ins.size() == 1)      { wire(0, 0); wire(1, 0); }
    else if (ins.size() == 2) { wire(0, 0); wire(1, 0); wire(2, 1); wire(3, 1); }
    else if (ins.size() == 3) { wire(0, 0); wire(1, 1); wire(2, 2); wire(3, 2); }
    else                      { wire(0, 0); wire(1, 1); wire(2, 2); wire(3, 3); }
}

- (void)setSidechainForPlugin:(NSString*)pluginKey source:(NSString* _Nullable)sourceKey rank:(NSInteger)rank {
    if (!_edit || !pluginKey) return;
    std::string pk([pluginKey UTF8String]);
    auto pit = _pluginMap.find(pk);
    if (pit == _pluginMap.end() || !pit->second) return;
    te::Plugin& plugin = *pit->second;

    te::EditItemID target;
    // A plugin with no sidechain input must never be wired: guessSidechainRouting on a plain stereo
    // plugin sends the key to its RIGHT input and sums the two inputs on the left. Cleared instead
    // (the branch below) — a hand-edited session, an AU that lost its bus, or a copy can get here.
    const bool mayBeKeyed = !objPluginIsLoaded(plugin) || plugin.canSidechain();
    if (sourceKey && mayBeKeyed) {
        if (auto tit = _bridgeTapMap.find(std::string([sourceKey UTF8String])); tit != _bridgeTapMap.end() && tit->second)
            target = tit->second->itemID;
    }

    if (!target.isValid()) {
        if ([self clearSidechainOnPlugin:plugin]) _bridgeDirty = true;
        _bridgeKeyedPlugins.erase(pk);
        _bridgePendingWires.erase(pk);
        return;
    }

    _bridgeKeyedPlugins.insert(pk);
    _bridgeTouchedKeyed.insert(pk);

    const bool sourceChanged = plugin.getSidechainSourceID() != target;
    if (sourceChanged) {
        // Written to the tree directly, with NO undo manager: the CachedValue (and
        // setSidechainSourceID) would record into the Edit's own UndoManager, where the app writes
        // nothing else — the model is the only undo.
        plugin.state.setProperty(te::IDs::sidechainSourceID, target.toVar(), nullptr);
        // The wires belong to a source: lay them again, never inherit the previous ones.
        auto wires = plugin.state.getChildWithName(te::IDs::SIDECHAINCONNECTIONS);
        if (wires.isValid()) plugin.state.removeChild(wires, nullptr);
        _bridgeDirty = true;
    }

    if (sourceChanged || plugin.getNumWires() == 0) {
        if (objPluginIsLoaded(plugin)) {
            objLayBridgeWires(plugin);
            _bridgePendingWires.erase(pk);
            _bridgeDirty = true;
        } else {
            _bridgePendingWires.insert(pk);    // @see layPendingBridgeWires
        }
    }

    if (auto* comp = dynamic_cast<te::CompressorPlugin*>(&plugin))
        if (!comp->useSidechainTrigger.get()) {
            plugin.state.setProperty(te::IDs::sidechainTrigger, true, nullptr);   // no undo manager
            _bridgeDirty = true;
        }

    if ((int) plugin.state.getProperty(te::objbridge_ids::rank, 0) != (int) rank) {
        if (rank > 0) plugin.state.setProperty(te::objbridge_ids::rank, (int) rank, nullptr);
        else          plugin.state.removeProperty(te::objbridge_ids::rank, nullptr);
        _bridgeDirty = true;
    }
}

// A SEND on the bridge (patch 0039, docs/plan_sends_rework.md §A.2): an engine-only plugin at the END
// of the sender's chain (post-fader, post-window — what is heard is what is sent) that carries the
// level and names the aux. Idempotent: called by every sync for every send that is alive OR carries
// plugins. The level and the gate are the HOT part (no rebuild); the plugin itself, its aux or its
// liveness changing is what marks the transaction dirty. The aux lists its ALIVE sends in
// `objBridgeSends` (@see commitBridgeSync).
//
// `alive` (INC 3, the materialisation rule — plan §D.2.A.g): a send that is NOT alive (switched off, at
// -inf without a curve) but carries plugins is laid all the same, DISABLED: its plugins stay loaded,
// their editors open, and nothing is processed (the builder makes no wet branch for a disabled tap, the
// aux has no reader for it). Becoming alive is a change of the graph's shape — one restart, no
// instantiation.
// Returns 0 = not laid (aux not born yet, sender without a chain), 1 = laid and already there,
// 2 = laid with a NEW plugin (its curve is gone: the caller pushes the automation again), -1 = list full.
- (NSInteger)ensureBridgeSendFrom:(NSString*)senderID toAux:(NSString*)auxID levelDb:(float)levelDb gated:(BOOL)gated
                        position:(NSInteger)position alive:(BOOL)alive {
    if (!_edit || !senderID || !auxID) return 0;
    std::string sKey([senderID UTF8String]), aKey([auxID UTF8String]);

    NSInteger outcome = 0;
    auto* send = [self bridgeSendFrom:sKey toAux:aKey create:YES outcome:&outcome];
    if (!send) {
        if (outcome == -1)
            // The list is full (the engine's limit counts the chain's fixed entries): not a transient
            // state, the model shows it as the send's refusal.
            NSLog(@"[BRIDGE] ensureBridgeSend: insertion refusée, liste pleine (%@ → %@)", senderID, auxID);
        return outcome;
    }
    _bridgeTouchedSends.insert(sendMapKey(sKey, aKey));

    if (std::fabs(send->getLevelDb() - levelDb) > 1.0e-4f) send->setLevelDb(levelDb);
    send->setGated(gated);
    send->setTapPosition((int)position);       // placed by the commit (-applySendPositionsForKey:)
    if (send->isEnabled() != (bool)alive) {
        send->setEnabled(alive);
        _bridgeDirty = true;
    }
    return outcome;
}

- (te::ObjBridgeSendPlugin*)bridgeSendFrom:(const std::string&)sKey toAux:(const std::string&)aKey
                                    create:(BOOL)create outcome:(NSInteger*)outcome {
    *outcome = 0;
    // An aux not born yet (a rebuild in progress): the next sync will come back when it is.
    auto ait = _containerClipMap.find(aKey);
    if (ait == _containerClipMap.end() || !_auxKeys.count(aKey)) return nullptr;

    te::PluginList* pl = [self userPluginListForKey:sKey];
    if (!pl) { logRoutingDisabledOnce("Send depuis un objet sans chaîne"); return nullptr; }

    const std::string mk = sendMapKey(sKey, aKey);
    const te::EditItemID auxItemID = ait->second->itemID;

    if (auto it = _bridgeSendMap.find(mk); it != _bridgeSendMap.end()) {
        // Still in the list? A recompile of the sender's chain can have remade it.
        bool stillInList = false;
        for (auto* p : *pl) if (p == it->second.get()) { stillInList = true; break; }
        if (stillInList) {
            if (auto* send = dynamic_cast<te::ObjBridgeSendPlugin*>(it->second.get())) {
                if (send->getBridgeTargetAuxClipID() != auxItemID) {
                    send->setTargetAuxClip(auxItemID);            // the aux clip was remade (an undo)
                    _bridgeDirty = true;
                }
                *outcome = 1;
                return send;
            }
        }
        [self purgeSendChainOf:it->second.get()];
        _bridgeSendMap.erase(it);
    }

    // Adopt a send already present in the chain but absent from the registry, never double it.
    for (auto* p : *pl) {
        auto* existing = dynamic_cast<te::ObjBridgeSendPlugin*>(p);
        if (existing && existing->getBridgeTargetAuxClipID() == auxItemID) {
            _bridgeSendMap[mk] = te::Plugin::Ptr(p);
            _bridgeDirty = true;
            *outcome = 2;
            return existing;
        }
    }
    if (!create) return nullptr;

    te::Plugin::Ptr p = pl->insertPlugin(te::ObjBridgeSendPlugin::create(), pl->size());
    auto* send = dynamic_cast<te::ObjBridgeSendPlugin*>(p.get());
    if (!send) { *outcome = -1; return nullptr; }
    send->setTargetAuxClip(auxItemID);
    // Born DISABLED and silent: whoever lays it says what it is — the sync its level, gate, position
    // and liveness; the compile only needs it to exist, to hold the plugins it carries.
    send->setEnabled(false);
    _bridgeSendMap[mk] = p;
    _bridgeDirty = true;
    *outcome = 2;
    return send;
}

// The plugins a send CARRIES are ordinary keyed instances (`_pluginMap`, `_pluginOwnerHost`, the SENDER's
// `pluginKeys`) living in the send plugin's own list. Whoever removes a send plugin calls this FIRST:
// links torn down, editors closed (an AudioProcessor destroyed with its editor open is a crash), keys
// forgotten. The instances die with the send plugin's tree. Idempotent. Four callers: the unconfirmed
// loop of commitBridgeSync, removeAux:, forgetObjectBookkeeping:, closeEditorsAndPurgePluginsForObjectID:.
- (void)purgeSendChainOf:(te::Plugin*)sendPlugin {
    auto* send = dynamic_cast<te::ObjBridgeSendPlugin*>(sendPlugin);
    if (!send) return;
    te::PluginList* list = send->getChainList();
    if (!list || list->size() == 0) return;

    std::vector<std::string> keys;
    for (auto* cp : *list)
        for (auto& [pk, p] : _pluginMap)
            if (p.get() == cp) keys.push_back(pk);

    for (auto& pk : keys) {
        [self teardownPluginLink:pk];
        _editorWindows.erase(pk);
        _bridgeKeyedPlugins.erase(pk);
        _bridgePendingWires.erase(pk);
        if (auto oit = _pluginOwnerHost.find(pk); oit != _pluginOwnerHost.end()) {
            if (auto cit = _objectChainMap.find(oit->second); cit != _objectChainMap.end()) {
                auto& v = cit->second.pluginKeys;
                v.erase(std::remove(v.begin(), v.end(), pk), v.end());
            }
            _pluginOwnerHost.erase(oit);
        }
        _pluginMap.erase(pk);
    }
}

// A send changes its AUX and keeps everything else — its plugin, its level curve, the plugins it
// carries (docs/plan_sends_rework.md §D.2.A.h): the registry is re-keyed IN PLACE, before the sync that
// follows, so that no instance is destroyed and re-created. NO = nothing to re-key (no such send in the
// engine, the new aux not born, or a send to the new aux already there): the sync then does what it
// always did (the old one is removed, the new one laid).
- (BOOL)retargetBridgeSendFrom:(NSString*)senderID oldAux:(NSString*)oldAuxID newAux:(NSString*)newAuxID {
    if (!_edit || !senderID || !oldAuxID || !newAuxID) return NO;
    const std::string sKey([senderID UTF8String]), oKey([oldAuxID UTF8String]), nKey([newAuxID UTF8String]);
    if (oKey == nKey) return NO;
    auto ait = _containerClipMap.find(nKey);
    if (ait == _containerClipMap.end() || !_auxKeys.count(nKey)) return NO;
    const std::string oldMk = sendMapKey(sKey, oKey), newMk = sendMapKey(sKey, nKey);
    auto it = _bridgeSendMap.find(oldMk);
    if (it == _bridgeSendMap.end() || _bridgeSendMap.count(newMk)) return NO;
    auto* send = dynamic_cast<te::ObjBridgeSendPlugin*>(it->second.get());
    if (!send) return NO;

    te::Plugin::Ptr keep = it->second;
    _bridgeSendMap.erase(it);
    _bridgeSendMap[newMk] = keep;
    send->setTargetAuxClip(ait->second->itemID);
    if (_bridgeTouchedSends.erase(oldMk)) _bridgeTouchedSends.insert(newMk);
    if (auto cit = _objectChainMap.find(sKey); cit != _objectChainMap.end())
        for (auto& e : cit->second.rootOrder)
            if (e == "@" + oldMk) e = "@" + newMk;
    _bridgeDirty = true;      // both auxes' lists change: the sync's commit rebuilds once
    return YES;
}

// The user segment's bounds in `pl`: its first and last entries PRESENT in the list, in the order of the
// root of the last compile (`chain.rootOrder`: plugins, gain stages, parallel-block carriers, and the
// `@sender|aux` tokens of the sends placed IN the chain — a token whose send is not a chain send, or not
// in this list, is skipped). Both null when the segment is empty or the host was never compiled. What
// replaced the old trims as the segment's frontier (format 25, plan_synoptic_rework B.0.4): read by
// -applySendPositionsForKey: and reported by -chainLayoutForObjectID: (`segment_start` / `segment_end`).
- (std::pair<te::Plugin::Ptr, te::Plugin::Ptr>)userSegmentBoundsForKey:(const std::string&)key
                                                                    in:(te::PluginList&)pl {
    te::Plugin::Ptr first, last;
    auto cit = _objectChainMap.find(key);
    if (cit == _objectChainMap.end()) return {first, last};
    for (const std::string& e : cit->second.rootOrder) {
        if (e.empty()) continue;
        te::Plugin::Ptr p;
        if (e[0] == '@') {
            auto bit = _bridgeSendMap.find(e.substr(1));
            if (bit == _bridgeSendMap.end()) continue;
            auto* bs = dynamic_cast<te::ObjBridgeSendPlugin*>(bit->second.get());
            if (!bs || bs->getTapPosition() != te::ObjBridgeSendPlugin::chain) continue;
            p = bit->second;
        } else if (auto pit = _pluginMap.find(e); pit != _pluginMap.end()) {
            p = pit->second;
        }
        if (!p || pl.indexOf(p.get()) < 0) continue;
        if (!first) first = p;
        last = p;
    }
    return {first, last};
}

// WHERE each send of `key` sits in the sender's plugin list — the one owner of that question
// (docs/plan_sends_rework.md §D.1.A.d). The list is
//     [ channel mode? | instrument? | user segment… | fader | window-fade | sends… ]
// (the user segment = the root of the last compile, gain stages and `@sender|aux` tokens included —
// format 25 has no trims around it any more: a pre / post trim became the segment's first / last
// gain stage, plan_synoptic_rework B.0.4) and the model asks, per send: post-fader (the end, after the
// window-fade — or, when the send CARRIES PLUGINS, between the fader and the window-fade, the envelope
// then coming on its copy), pre-fader (after the whole user segment, before the fader), input (before
// the segment's first entry; before the fader when the segment is empty — the same signal) or in the
// chain (between the plugins, as the last compile recorded the root order, tokens included). A send is moved ONLY when it is not where it should be
// (movePluginBefore detaches the plugin for the time of the move, which wakes its listeners), so that the
// common case — nothing to do — costs a few index reads. Returns YES when something moved: the caller
// owes a rebuild (compileUserRack and commitBridgeSync both restart).
//
// Called from compileUserRackForObjectID: (the compile has just put the plugins before the fader,
// possibly on the wrong side of a send), from commitBridgeSync (a send was laid or its position changed) and from
// installObjectChainTail: (a new fader / window were appended behind the sends). In any order: each call
// reads the whole truth, none depends on the others having run.
- (BOOL)applySendPositionsForKey:(const std::string&)key {
    if (!_edit) return NO;
    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) return NO;

    const std::string prefix = key + "|";
    std::vector<std::pair<std::string, te::Plugin::Ptr>> mine;
    for (auto& [mk, p] : _bridgeSendMap)
        if (p && mk.size() > prefix.size() && mk.compare(0, prefix.size(), prefix) == 0)
            mine.emplace_back(mk, p);
    if (mine.empty()) return NO;
    std::sort(mine.begin(), mine.end(), [](auto& a, auto& b) { return a.first < b.first; });

    auto inList = [&](const te::Plugin::Ptr& p) -> te::Plugin::Ptr {
        return (p && pl->indexOf(p.get()) >= 0) ? p : te::Plugin::Ptr();
    };
    te::Plugin::Ptr fader, window;
    const std::vector<std::string>* rootOrder = nullptr;
    if (auto it = _objectChainMap.find(key); it != _objectChainMap.end()) rootOrder = &it->second.rootOrder;
    if (auto it = _faderGainMap.find(key); it != _faderGainMap.end())   fader  = inList(it->second);
    if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end()) window = inList(it->second);
    // The user segment's first and last entries present in the list (nullptr = an empty segment). Read
    // ONCE, before anything moves: a send moved below is never one of them (a bound that is a chain
    // send is placed by the chain pass, which keeps it between its neighbours).
    const auto [segmentStart, segmentEnd] = [self userSegmentBoundsForKey:key in:*pl];
    const bool wetOnly = _wetOnlyKeys.count(key) > 0;

    bool moved = false;
    auto idx = [&](const te::Plugin::Ptr& p) { return pl->indexOf(p.get()); };
    auto moveBefore = [&](const te::Plugin::Ptr& p, const te::Plugin::Ptr& anchor) {
        movePluginBefore(*pl, p, anchor);
        moved = true;
    };
    auto sendAt = [&](const std::string& mk) -> te::Plugin::Ptr {
        auto it = _bridgeSendMap.find(mk);
        return it != _bridgeSendMap.end() ? inList(it->second) : te::Plugin::Ptr();
    };
    auto kindOf = [&](const te::Plugin::Ptr& p) {
        auto* s = dynamic_cast<te::ObjBridgeSendPlugin*>(p.get());
        return s ? s->getTapPosition() : (int)te::ObjBridgeSendPlugin::postFader;
    };

    // A send that CARRIES plugins (enabled or not: the place must not depend on a bypass, which does not
    // pass through here). @see ObjBridgeSendPlugin::setEnvelopeSource
    auto carriesPlugins = [](const te::Plugin::Ptr& p) {
        auto* s = dynamic_cast<te::ObjBridgeSendPlugin*>(p.get());
        auto* list = s ? s->getChainList() : nullptr;
        return list != nullptr && list->size() > 0;
    };

    // In the chain FIRST: the order of the root, tokens included. Before the three other places, so that
    // a chain send that closes the segment is already where it belongs when the pre-fader rule reads
    // the segment's end (one call is enough: nothing placed below moves a chain send).
    bool anyChain = false;
    for (auto& [mk, raw] : mine) if (kindOf(raw) == te::ObjBridgeSendPlugin::chain) { anyChain = true; break; }
    if (anyChain) {
        std::unordered_set<std::string> placed;
        const te::Plugin::Ptr endAnchor = fader;
        if (rootOrder) {
            te::Plugin::Ptr prev;
            for (size_t i = 0; i < rootOrder->size(); ++i) {
                const std::string& e = (*rootOrder)[i];
                if (e.empty()) continue;
                if (e[0] != '@') {
                    if (auto pit = _pluginMap.find(e); pit != _pluginMap.end()) {
                        if (auto q = inList(pit->second)) prev = q;
                    }
                    continue;
                }
                te::Plugin::Ptr p = sendAt(e.substr(1));
                if (!p || kindOf(p) != te::ObjBridgeSendPlugin::chain) continue;
                te::Plugin::Ptr anchor;
                for (size_t j = i + 1; j < rootOrder->size() && !anchor; ++j) {
                    const std::string& f = (*rootOrder)[j];
                    if (f.empty() || f[0] == '@') continue;
                    if (auto pit = _pluginMap.find(f); pit != _pluginMap.end()) anchor = inList(pit->second);
                }
                if (!anchor) anchor = endAnchor;
                const bool ok = (!anchor || idx(p) < idx(anchor)) && (!prev || idx(p) > idx(prev));
                if (!ok) moveBefore(p, anchor);
                prev = p;
                placed.insert(e.substr(1));
            }
        }
        // A chain send whose marker has not been compiled yet: the end of the chain (before the fader),
        // where it taps the whole of it, until the compile that carries the marker arrives. "In the
        // chain" is AFTER the segment's first entry as well: a send that comes from the input place sits
        // before it. An object whose chain is empty but whose SEND carries plugins has no compile to come
        // (the marker is alone in the chain: `recompileForSendMarker` has nothing to compile) — its
        // segment is empty, and before the fader is the same signal as the input. The mutual order with
        // a pre-fader send at the end boundary is inaudible (both copy the same signal).
        for (auto& [mk, raw] : mine) {
            if (placed.count(mk)) continue;
            te::Plugin::Ptr p = inList(raw);
            if (!p || kindOf(p) != te::ObjBridgeSendPlugin::chain || !endAnchor) continue;
            if (!(idx(p) < idx(endAnchor) && (!segmentStart || idx(p) > idx(segmentStart))))
                moveBefore(p, endAnchor);
        }
    }

    // The three places that do not depend on the chain's content.
    for (auto& [mk, raw] : mine) {
        te::Plugin::Ptr p = inList(raw);
        if (!p) continue;
        switch (kindOf(p)) {
            case te::ObjBridgeSendPlugin::preFader:
                // After every user entry (the post gain stage included), before the fader.
                if (!fader) break;
                if (!(idx(p) < idx(fader) && (!segmentEnd || idx(p) > idx(segmentEnd)))) moveBefore(p, fader);
                break;
            case te::ObjBridgeSendPlugin::input: {
                // Before the segment's first entry (the pre gain stage, when there is one); an empty
                // segment: before the fader, the same signal.
                const te::Plugin::Ptr anchor = segmentStart ? segmentStart : fader;
                if (!anchor) break;
                if (!(idx(p) < idx(anchor))) moveBefore(p, anchor);
                break;
            }
            case te::ObjBridgeSendPlugin::chain:
                break;                                                      // above
            default: {                                                      // post-fader
                // With plugins, OR while the sender is heard only through its sends (its window-fade
                // shuts the dry: a tap behind it would copy that silence — @see -setWetOnlyObjectIDs:).
                if ((carriesPlugins(p) || wetOnly) && window) {
                    // With plugins: after the fader, BEFORE the window-fade — the envelope is laid on
                    // the send's copy after its plugins, once (the tap must not carry it already).
                    if (!(idx(p) < idx(window) && (!fader || idx(p) > idx(fader)))) moveBefore(p, window);
                    break;
                }
                const int floor = juce::jmax(window ? idx(window) : -1, fader ? idx(fader) : -1);   // the end
                if (!(idx(p) > floor)) moveBefore(p, te::Plugin::Ptr());
                break;
            }
        }
    }

    // The envelope: a send that taps BEFORE the fader follows the sender's window and fades on its copy
    // (Q-U5); a post-fader one has them upstream already — UNLESS it carries plugins: it was laid before
    // the window-fade above, and the envelope comes on its copy, after its plugins (Q-U18: an effect's
    // tail on a send follows the fade-out and stops with the object). Never both: one envelope per send.
    // Set here, with the place, because both change together and every event that moves a send, fills or
    // empties its plugins, or rebuilds the tail passes through this function.
    auto* windowPlugin = dynamic_cast<te::ObjWindowFadePlugin*>(window.get());
    for (auto& [mk, raw] : mine) {
        auto* bs = dynamic_cast<te::ObjBridgeSendPlugin*>(raw.get());
        if (!bs) continue;
        const bool follows = bs->getTapPosition() != te::ObjBridgeSendPlugin::postFader || carriesPlugins(raw) || wetOnly;
        bs->setEnvelopeSource(follows ? te::ObjWindowFadePlugin::Ptr(windowPlugin) : te::ObjWindowFadePlugin::Ptr());
    }
    return moved;
}

// THE SOLO OF AN AUX — the objects heard ONLY through their sends (EditViewModel+Audibility,
// `wetOnlySenders`). For each: the window-fade's DRY GATE shut (the direct output cut at the tail of the
// chain, the fader left open so the sends keep tapping it), and its post-fader sends laid BEFORE that
// window-fade, with the envelope on their copy (-applySendPositionsForKey:) — behind it they would copy
// the silence. Muting the object would kill its sends, and its -96 dB fader sits upstream of a
// post-fader tap: the gate is the one place that cuts the dry and nothing else. Only the keys whose
// state CHANGES are touched; a send that moves costs ONE rebuild for the whole call. The gate itself is
// hot (a 5 ms ramp). Idempotent.
- (void)setWetOnlyObjectIDs:(NSArray<NSString*>*)ids {
    if (!_edit || !ids) return;
    std::unordered_set<std::string> wanted;
    for (NSString* s in ids) wanted.insert(std::string([s UTF8String]));
    if (wanted == _wetOnlyKeys) return;

    std::set<std::string> changed;
    for (auto& k : _wetOnlyKeys) if (!wanted.count(k)) changed.insert(k);
    for (auto& k : wanted)       if (!_wetOnlyKeys.count(k)) changed.insert(k);
    _wetOnlyKeys = std::move(wanted);

    bool moved = false;
    for (auto& key : changed) {
        [self applyDryGateForKey:key];
        if ([self applySendPositionsForKey:key]) moved = true;
    }
    if (moved) {
        _latencyResyncPending = true;
        _edit->restartPlayback();
    }
}

- (void)applyDryGateForKey:(const std::string&)key {
    if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end())
        if (auto* wf = dynamic_cast<te::ObjWindowFadePlugin*>(it->second.get()))
            wf->setDryGated(_wetOnlyKeys.count(key) > 0);
}

// The audibility gate of a send, hot: no rebuild, the plugin's smoother does the rest.
- (void)setSendGated:(BOOL)gated from:(NSString*)senderID toAux:(NSString*)auxID {
    std::string sKey([senderID UTF8String]), aKey([auxID UTF8String]);
    if (auto it = _bridgeSendMap.find(sendMapKey(sKey, aKey)); it != _bridgeSendMap.end())
        if (auto* s = dynamic_cast<te::ObjBridgeSendPlugin*>(it->second.get())) s->setGated(gated);
}

// Rewrites the list of sends on every aux clip (`objBridgeSends`, sorted, only on change). The engine
// writes it, never the model: the ids are the engine's.
- (void)writeBridgeSendLists {
    std::unordered_map<std::string, std::vector<te::EditItemID>> byAux;
    for (auto& [k, p] : _bridgeSendMap) {
        const auto sep = k.find('|');
        if (sep == std::string::npos || !p) continue;
        // A send that is laid but NOT alive (it only carries plugins — the materialisation rule,
        // docs/plan_sends_rework.md §D.2.A.g) has no reader: the aux does not list it.
        if (!p->isEnabled()) continue;
        byAux[k.substr(sep + 1)].push_back(p->itemID);
    }

    for (auto& auxKey : _auxKeys) {
        auto cit = _containerClipMap.find(auxKey);
        if (cit == _containerClipMap.end() || !cit->second) continue;

        juce::Array<te::EditItemID> ids;
        if (auto bit = byAux.find(auxKey); bit != byAux.end()) {
            auto sorted = bit->second;
            std::sort(sorted.begin(), sorted.end());
            for (auto id : sorted) ids.add(id);
        }
        const juce::String wanted = te::EditItemID::listToString(ids);
        auto& state = cit->second->state;
        if (state[te::objbridge_ids::sends].toString() == wanted) continue;
        if (wanted.isEmpty()) state.removeProperty(te::objbridge_ids::sends, nullptr);
        else                  state.setProperty(te::objbridge_ids::sends, wanted, nullptr);
        _bridgeDirty = true;
    }
}

// Wires that had to wait for an AU to finish loading: lay them as soon as it has, and rebuild once.
// Called by the latency tick (checkLatencyAndRebuild).
- (void)layPendingBridgeWires {
    if (_bridgePendingWires.empty() || !_edit) return;
    bool any = false;
    for (auto it = _bridgePendingWires.begin(); it != _bridgePendingWires.end(); ) {
        auto pit = _pluginMap.find(*it);
        if (pit == _pluginMap.end() || !pit->second) { it = _bridgePendingWires.erase(it); continue; }
        if (!objPluginIsLoaded(*pit->second)) { ++it; continue; }
        if (!pit->second->canSidechain()) {
            // It turned out to have no sidechain input: never wire it, take the key away.
            [self clearSidechainOnPlugin:*pit->second];
            _bridgeKeyedPlugins.erase(*it);
        } else if (pit->second->getNumWires() == 0) {
            objLayBridgeWires(*pit->second);
        }
        any = true;
        it = _bridgePendingWires.erase(it);
    }
    if (any) _edit->restartPlayback();
}

- (void)commitBridgeSync {
    if (!_edit) return;

    // Keyed plugins the sync did not touch lost their route: clear them.
    for (auto it = _bridgeKeyedPlugins.begin(); it != _bridgeKeyedPlugins.end(); ) {
        if (_bridgeTouchedKeyed.count(*it)) { ++it; continue; }
        if (auto pit = _pluginMap.find(*it); pit != _pluginMap.end() && pit->second)
            if ([self clearSidechainOnPlugin:*pit->second]) _bridgeDirty = true;
        _bridgePendingWires.erase(*it);
        it = _bridgeKeyedPlugins.erase(it);
    }

    // Ranked objects the sync did not touch go back to rank 0 (setBridgeRank erases from the set).
    const std::vector<std::string> ranked(_bridgeRankedKeys.begin(), _bridgeRankedKeys.end());
    for (auto& key : ranked)
        if (!_bridgeTouchedRanked.count(key))
            [self setBridgeRank:0 forID:[NSString stringWithUTF8String:key.c_str()]];

    // Taps nobody reads any more are removed (their keyed plugins were cleared first).
    for (auto it = _bridgeTapMap.begin(); it != _bridgeTapMap.end(); ) {
        if (_bridgeTouchedTaps.count(it->first)) { ++it; continue; }
        if (it->second) it->second->removeFromParent();
        it = _bridgeTapMap.erase(it);
        _bridgeDirty = true;
    }

    // Sends the sync did not confirm are gone from the model (or refused): remove them, then rewrite
    // each aux's list of sends. Before the rebuild below, so that ONE restartPlayback carries both.
    for (auto it = _bridgeSendMap.begin(); it != _bridgeSendMap.end(); ) {
        if (_bridgeTouchedSends.count(it->first)) { ++it; continue; }
        // The plugins it carries first (INC 3): their editors, links and keys, or an AU would be destroyed
        // with its editor open. The model never asks this for a send that still carries plugins and is
        // not refused (the sync confirms every send that is alive OR carries plugins).
        [self purgeSendChainOf:it->second.get()];
        if (it->second) it->second->removeFromParent();
        it = _bridgeSendMap.erase(it);
        _bridgeDirty = true;
    }
    [self writeBridgeSendLists];

    // Where each send sits in its sender's list: one owner (-applySendPositionsForKey:), called here for
    // every sender this sync touched and by every compile of a chain. A move that changed an index
    // rides the rebuild below.
    {
        std::set<std::string> senders;
        for (auto& mk : _bridgeTouchedSends) senders.insert(mk.substr(0, mk.find('|')));
        for (auto& sender : senders)
            if ([self applySendPositionsForKey:sender]) _bridgeDirty = true;
    }

    // ONE rebuild for the whole sync. `_latencyResyncPending`: the rebuild compensates the latency
    // that follows, the watcher must not ask for a second one.
    if (_bridgeDirty) {
        _bridgeDirty = false;
        _latencyResyncPending = true;
        _edit->restartPlayback();
    }
}

- (BOOL)pluginCanSidechain:(NSString*)pluginKey {
    if (!pluginKey) return NO;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end() || !it->second) return NO;
    return it->second->canSidechain() ? YES : NO;
}

- (BOOL)debugSetPluginProperty:(NSString*)property value:(double)v forPlugin:(NSString*)pluginKey {
    if (!property || !pluginKey) return NO;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end() || !it->second) return NO;
    it->second->state.setProperty(juce::Identifier(juce::String::fromUTF8([property UTF8String])), v, nullptr);
    return YES;
}

// The newest published build of the bridge, as plain data (field names of plan §4.8). Plugins are
// reported by their MODEL key (the `_pluginMap` key), found through the engine id.
- (NSDictionary<NSString*, id>* _Nullable)bridgeReport {
    if (!_edit) return nil;
    auto build = te::BridgeBuild::latestFor(*_edit);
    if (!build) return nil;
    const te::BridgeReport r = build->getReport();

    std::unordered_map<uint64_t, std::string> keyByItemID;
    for (auto& [k, p] : _pluginMap) if (p) keyByItemID[p->itemID.getRawID()] = k;
    // The parameter is NOT called `id`: in a trailing return type it would hide the ObjC type.
    auto pluginKeyFor = [&](te::EditItemID itemID) -> id {
        if (auto it = keyByItemID.find(itemID.getRawID()); it != keyByItemID.end())
            return [NSString stringWithUTF8String:it->second.c_str()];
        return [NSNull null];
    };

    NSMutableArray* taps = [NSMutableArray array];
    for (auto& t : r.taps) {
        NSMutableArray* runs = [NSMutableArray array];
        for (auto& run : t.runs) [runs addObject:@[ @(run.first), @(run.second) ]];
        const juce::String tapID = t.tap.toString();
        const juce::String source = t.source;
        [taps addObject:@{ @"tap": objNS(tapID), @"source": objNS(source), @"rank": @(t.rank),
                           @"age": @(t.age), @"cached_age": @(t.cachedAge),
                           @"ring_capacity": @(t.ringCapacity), @"ring_generation": @(t.ringGeneration),
                           @"latest_end": @(t.latestEnd), @"runs": runs }];
    }

    // The sends this engine lays, by plugin id: the readers of an aux name the SEND plugin that feeds
    // them, and a send is not in `_pluginMap`.
    std::unordered_map<uint64_t, std::string> sendKeyByItemID;
    for (auto& [mk, p] : _bridgeSendMap) if (p) sendKeyByItemID[p->itemID.getRawID()] = mk;

    NSMutableArray* readers = [NSMutableArray array];
    for (auto& rd : r.readers) {
        const juce::String tapID = rd.tap.toString();
        const juce::String inst = rd.destInstance, consumer = rd.consumer, status = rd.status;
        const juce::String auxItemID = rd.aux.isValid() ? rd.aux.toString() : juce::String();
        id sendKey = [NSNull null];
        if (auto sit = sendKeyByItemID.find(rd.plugin.getRawID()); sit != sendKeyByItemID.end())
            sendKey = [NSString stringWithUTF8String:sit->second.c_str()];
        [readers addObject:@{ @"plugin": pluginKeyFor(rd.plugin), @"send": sendKey, @"dest_instance": objNS(inst),
                              @"aux": rd.aux.isValid() ? (id) objNS(auxItemID) : (id) [NSNull null],
                              @"tap": objNS(tapID), @"consumer": objNS(consumer), @"rank": @(rd.rank),
                              @"l_ref": @(rd.lRef), @"declared": @(rd.declared),
                              @"source_age": @(rd.sourceAge), @"delay": @(rd.delay),
                              @"status": objNS(status),
                              @"alignment_error_samples": @(rd.alignmentErrorSamples),
                              @"blocks_read": @(rd.blocksRead), @"blocks_uncovered": @(rd.blocksUncovered),
                              @"blocks_torn": @(rd.blocksTorn) }];
    }

    // Per send: where it sits in its sender's list, the position the plugin was told, whether an
    // envelope source is set, and the AGE of its tap (what the graph believes the signal has
    // accumulated in latency at that point — 0 / 20 ms / … in the position proof).
    NSMutableArray* sends = [NSMutableArray array];
    {
        std::vector<std::string> mks;
        for (auto& [mk, p] : _bridgeSendMap) if (p) mks.push_back(mk);
        std::sort(mks.begin(), mks.end());
        for (auto& mk : mks) {
            auto sp = _bridgeSendMap[mk];
            const auto bar = mk.find('|');
            const std::string sender = mk.substr(0, bar), aux = mk.substr(bar + 1);
            te::PluginList* pl = [self userPluginListForKey:sender];
            id age = [NSNull null];
            for (auto& rd : r.readers) if (rd.plugin == sp->itemID) { age = @(rd.sourceAge); break; }
            auto* bs = dynamic_cast<te::ObjBridgeSendPlugin*>(sp.get());
            // The plugins the send carries (INC 3): their model keys in processing order, and the
            // latency they add — to the TAP's age, never to the signal that passes through.
            NSMutableArray* chainKeys = [NSMutableArray array];
            // ... and their IDENTITY, in the same order: the engine plugin's address and, for an
            // external plugin (AU / VST), the address of the hosted instance — what a scenario compares
            // before and after a retarget, a move or an undo to prove nothing was re-instantiated.
            NSMutableArray* chainInstances = [NSMutableArray array];
            if (bs)
                if (auto* list = bs->getChainList())
                    for (auto* cp : *list) {
                        [chainKeys addObject:pluginKeyFor(cp->itemID)];
                        auto* ext = dynamic_cast<te::ExternalPlugin*>(cp);
                        [chainInstances addObject:[NSString stringWithFormat:@"%p/%p", (void*)cp,
                                                   (void*)(ext ? ext->getAudioPluginInstance() : nullptr)]];
                    }
            const double chainLatency = bs ? bs->getLatencySeconds() : 0.0;
            [sends addObject:@{ @"sender": [NSString stringWithUTF8String:sender.c_str()],
                                @"aux": [NSString stringWithUTF8String:aux.c_str()],
                                @"list_index": @(pl ? pl->indexOf(sp.get()) : -1),
                                @"tap_position": @(bs ? bs->getTapPosition() : -1),
                                @"follows_envelope": @(bs ? bs->hasEnvelopeSource() : false),
                                @"enabled": @(sp->isEnabled() ? YES : NO),
                                @"chain_plugins": @((int)chainKeys.count),
                                @"chain_keys": chainKeys,
                                @"chain_instances": chainInstances,
                                @"chain_latency_samples": @((long long) std::llround(chainLatency * r.build.sampleRate)),
                                @"age_samples": age }];
        }
    }

    return @{ @"build": @{ @"id": @(r.build.id), @"passes": @(r.build.passes),
                           @"converged": @(r.build.converged), @"sample_rate": @(r.build.sampleRate),
                           @"block_size": @(r.build.blockSize), @"gate_edges": @(r.build.gateEdges),
                           @"gate_refused": @(r.build.gateRefused) },
              @"taps": taps, @"readers": readers, @"sends": sends };
}

// The sender's plugin list as ROLES, in order — what the audit and the position scenarios read. Each
// entry: {index, role, key?, aux?}. Roles: fader, windowFade, fx (a user plugin, a gain stage or a
// carrier: `key` = its model id), send (`aux`, `tap_position`), other (an instrument, a channel-mode
// plugin, anything the engine added on its own: `type`). The user segment's frontier (what the old
// pre / post trim roles marked until format 25) is told on its first and last entries:
// `segment_start: true` / `segment_end: true` (@see userSegmentBoundsForKey:in:; absent = empty segment).
- (NSArray<NSDictionary*>* _Nullable)chainLayoutForObjectID:(NSString*)uuid {
    if (!_edit || !uuid) return nil;
    const std::string key([uuid UTF8String]);
    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) return nil;
    std::unordered_map<te::Plugin*, std::string> userKey, sendKey;
    for (auto& [k, p] : _pluginMap) if (p) userKey[p.get()] = k;
    for (auto& [mk, p] : _bridgeSendMap) if (p) sendKey[p.get()] = mk;
    te::Plugin *fader = nullptr, *window = nullptr;
    const auto [segmentStart, segmentEnd] = [self userSegmentBoundsForKey:key in:*pl];
    if (auto it = _faderGainMap.find(key); it != _faderGainMap.end()) fader = it->second.get();
    if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end()) window = it->second.get();

    NSMutableArray* out = [NSMutableArray array];
    for (int i = 0; i < pl->size(); ++i) {
        te::Plugin* p = (*pl)[i];
        NSMutableDictionary* e = [NSMutableDictionary dictionaryWithObject:@(i) forKey:@"index"];
        // The engine object's identity (a scenario compares it before and after an undo: an instance
        // that is KEPT keeps its address, a rebuilt one is a new object).
        e[@"instance"] = [NSString stringWithFormat:@"%p", (void*)p];
        if (p == segmentStart.get()) e[@"segment_start"] = @YES;
        if (p == segmentEnd.get())   e[@"segment_end"] = @YES;
        if (p == fader)        e[@"role"] = @"fader";
        else if (p == window)  e[@"role"] = @"windowFade";
        else if (auto sit = sendKey.find(p); sit != sendKey.end()) {
            e[@"role"] = @"send";
            e[@"aux"] = [NSString stringWithUTF8String:sit->second.substr(sit->second.find('|') + 1).c_str()];
            if (auto* bs = dynamic_cast<te::ObjBridgeSendPlugin*>(p)) {
                e[@"tap_position"] = @(bs->getTapPosition());
                // How many plugins the send CARRIES: a post-fader send that carries any sits between
                // the fader and the window-fade (the envelope comes after its plugins), the audit
                // needs the engine's own count to judge the place.
                auto* list = bs->getChainList();
                e[@"chain_plugins"] = @(list ? list->size() : 0);
            }
        } else if (auto uit = userKey.find(p); uit != userKey.end()) {
            e[@"role"] = @"fx";
            e[@"key"] = [NSString stringWithUTF8String:uit->second.c_str()];
        } else {
            e[@"role"] = @"other";
            const juce::String type = p->getPluginType();
            e[@"type"] = objNS(type);
        }
        [out addObject:e];
    }
    return out;
}

// DEBUG. The engine's REAL chain of a host, nested: every entry of its plugin list in order, with what it is
// (`role`: fader, windowFade, send, pick, fold_in, fold_out, fx, gain, parallel, channel_mode, other), its
// model key when it has one, its engine type, whether it is on, and — for a pick — its mode (`left` / `right` /
// `sum`) and for a fold half its mode; a parallel block carries its branches (`branches`: one list per voice,
// the branch gain included, role `gain`). What a scenario reads to PROVE the order the compile laid (pick,
// IN fold, plugin, OUT fold, anchor) and the places of the folds' halves. nil if the host is unknown.
- (NSArray<NSDictionary*>* _Nullable)engineChainForObjectID:(NSString*)uuid {
    if (!_edit || !uuid) return nil;
    const std::string key([uuid UTF8String]);
    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) return nil;
    std::unordered_map<te::Plugin*, std::string> userKey, sendKey;
    for (auto& [k, p] : _pluginMap) if (p) userKey[p.get()] = k;
    for (auto& [mk, p] : _bridgeSendMap) if (p) sendKey[p.get()] = mk;
    te::Plugin *fader = nullptr, *window = nullptr, *channelMode = nullptr;
    if (auto it = _faderGainMap.find(key); it != _faderGainMap.end()) fader = it->second.get();
    if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end()) window = it->second.get();
    if (auto it = _channelModeMap.find(key); it != _channelModeMap.end()) channelMode = it->second.get();

    std::function<NSArray<NSDictionary*>*(te::PluginList&)> walk;
    walk = [&](te::PluginList& list) -> NSArray<NSDictionary*>* {
        NSMutableArray* out = [NSMutableArray array];
        for (int i = 0; i < list.size(); ++i) {
            te::Plugin* p = list[i];
            if (!p) continue;
            NSMutableDictionary* e = [NSMutableDictionary dictionaryWithObject:@(i) forKey:@"index"];
            const juce::String type = p->getPluginType();
            e[@"type"] = objNS(type);
            e[@"enabled"] = @(p->isEnabled());
            e[@"instance"] = [NSString stringWithFormat:@"%p", (void*)p];
            std::string k;
            if (auto uit = userKey.find(p); uit != userKey.end()) { k = uit->second; e[@"key"] = [NSString stringWithUTF8String:k.c_str()]; }
            if (p == fader)             e[@"role"] = @"fader";
            else if (p == window)       e[@"role"] = @"windowFade";
            else if (p == channelMode)  e[@"role"] = @"channel_mode";
            else if (sendKey.count(p))  e[@"role"] = @"send";
            else if (auto* cm = dynamic_cast<te::ObjChannelModePlugin*>(p)) {
                e[@"role"] = @"pick";
                static const char* const names[] = { "stereo", "left", "right", "sum" };
                e[@"mode"] = [NSString stringWithUTF8String:names[juce::jlimit(0, 3, cm->getMode())]];
            } else if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(p)) {
                e[@"role"] = f->getHalf() == (int)te::ObjMonoFoldPlugin::outHalf ? @"fold_out" : @"fold_in";
                static const char* const names[] = { "?", "right", "sum", "left" };
                e[@"mode"] = [NSString stringWithUTF8String:names[juce::jlimit(0, 3, f->getMode())]];
            } else if (auto* block = dynamic_cast<te::ObjParallelBlockPlugin*>(p)) {
                e[@"role"] = @"parallel";
                NSMutableArray* branches = [NSMutableArray array];
                for (int b = 0; b < block->getNumBranches(); ++b)
                    if (auto* branch = block->getBranch(b)) [branches addObject:walk(*branch)];
                e[@"branches"] = branches;
            } else if (!k.empty()) {
                e[@"role"] = k.find("#wet") != std::string::npos ? @"gain" : @"fx";   // a branch's end gain, or a plugin
            } else {
                e[@"role"] = @"other";
            }
            [out addObject:e];
        }
        return out;
    };
    return walk(*pl);
}

// MARK: - Bus de stem (FolderTrack submix par stem)
//
// Un stem = UN FolderTrack submix. Ses membres ne sont pas des objets mais des PISTES : les
// compartiments du pool alloués à ce stem (@see « Pool de pistes »). Tracktion fait le reste
// nativement — `createNodeForSubmixTrack` somme les pistes filles, applique la plugin-list du
// folder puis sa sortie, et `createNodeForTrack` rend {} pour une piste de submix afin qu'elle
// ne soit pas comptée une seconde fois à la racine.
//
// C'est ce que la bascule containerclip avait tué, et pour une raison précise : « une lane =
// une piste » faisait porter à une même piste des objets de stems différents, si bien que
// l'appartenance ne pouvait plus s'exprimer par un déplacement de piste. Le découplage lane /
// piste lève exactement cette prémisse — le compartiment devient (stem, lane), et changer un
// objet de stem, c'est déplacer son CLIP vers le compartiment de même lane dans l'autre stem.
//
// Ce que ce modèle donne gratuitement, et qu'aucun montage par taps ne donnerait sans le
// réécrire : la chaîne FX de bus (plugin-list du folder), le gain, le mute, le VU, le
// DÉTACHEMENT du Main (`getOutput()->setOutputToDeviceID({})` — un ContainerClip n'a pas de
// sortie), et « Σ stems = mix » vrai par construction puisqu'un objet n'emprunte qu'un chemin.
//
// Un ENFANT de groupe n'a pas de stem propre : il vit dans le container de son groupe, donc sur
// la piste du groupe, donc dans le stem du groupe. Le modèle Swift interdit déjà de lui en
// assigner un ; ici les déplacements le sautent explicitement.
//
// Un AUX, lui, en a un — et c'est le stem qui détermine où son retour est monté : dans le folder
// du stem qui porte son ContainerClip (@see createSubmixAuxReturns), à la racine s'il est au Main.
// D'où la portée d'un envoi top-level : mêmes stem. Changer de stem un aux OU un émetteur peut
// donc rompre des envois — c'est le modèle qui les voit (resyncAllSends → syncBridge).

- (void)createStemBus:(NSString*)stemID {
    if (!_edit) return;
    std::string sKey([stemID UTF8String]);
    if (_stemBusMap.count(sKey)) return;  // idempotent

    auto folderTrack = _edit->insertNewFolderTrack(
        te::TrackInsertPoint(nullptr, nullptr), nullptr, true);   // true = submix
    if (!folderTrack) { NSLog(@"[OBJ] createStemBus: création du folder refusée (%@)", stemID); return; }

    juce::String shortID = juce::String::fromUTF8(sKey.c_str()).substring(0, 8);
    // ASCII uniquement : String(const char*) assert sur du non-ASCII (cf piège JUCE).
    folderTrack->setName("Stem " + shortID);
    _stemBusMap[sKey] = folderTrack.get();

    // Mixer : ObjGain (niveau de bus) puis LevelMeter (VU sortie) en fin de chaîne du folder.
    // Les FX user du bus viendront s'insérer DEVANT le gain (@see userInsertIndexForKey:).
    auto& pl = folderTrack->pluginList;
    if (auto g = pl.insertPlugin(te::ObjGainPlugin::create(), pl.size()))
        _stemGainMap[sKey] = g;
    if (auto meter = pl.insertPlugin(te::LevelMeterPlugin::create(), pl.size())) {
        auto client = std::make_unique<te::LevelMeasurer::Client>();
        if (auto* lm = dynamic_cast<te::LevelMeterPlugin*>(meter.get())) {
            // Peak (et non RMS) : détecte le clipping même sur quelques samples. La balistique
            // (attaque rapide / release lent) est appliquée côté Swift dans le poll du VU.
            lm->measurer.setMode(te::LevelMeasurer::peakMode);
            lm->measurer.addClient(*client);
        }
        _stemMeterClients[sKey] = std::move(client);
    }
    NSLog(@"[OBJ] createStemBus: %@", stemID);
}

// Déplace l'objet `key` vers le compartiment de même lane du stem `stemKey` (vide = Main).
// C'est l'unique geste d'appartenance : le clip change de piste, la piste dit le stem.
- (void)moveObjectKey:(const std::string&)key toStemKey:(const std::string&)stemKey {
    if (!_edit) return;
    // Enfant de groupe : pas de stem propre, il suit son groupe.
    if (_childOwnerMap.count(key)) return;

    te::Clip* clip = nullptr;
    if (auto cit = _containerClipMap.find(key); cit != _containerClipMap.end())
        clip = cit->second;                       // groupe, aux ou objet MIDI
    else if (auto it = _clipMap.find(key); it != _clipMap.end())
        clip = it->second.get();
    if (!clip) return;

    // Un AUX se déplace comme les autres depuis que son retour est monté dans le folder du stem
    // qui le porte (@see createSubmixAuxReturns) : poser son ContainerClip sur une piste de ce
    // folder, c'est exactement ce qui décide du niveau de montage. Auparavant on sortait ici,
    // parce que le retour était bâti au-dessus de TOUTES les pistes et qu'un aux rangé dans un
    // folder n'y aurait ajouté qu'un nœud muet.

    // La lane est celle du compartiment actuel : changer de stem ne déplace pas l'objet dans
    // l'affichage, et ne doit donc pas changer sa répartition sur les pistes.
    const OBJTrackSlot current = [self slotOfTrack:objOwningTrack(*clip)];
    if (current.lane < 0) return;                 // pas sur une piste du pool : rien à faire

    auto* dest = [self trackForSlot:OBJTrackSlot{ stemKey, current.lane, current.rank }];
    if (!dest || clip->getParent() == static_cast<te::ClipOwner*>(dest)) return;

    if (!moveClipToOwner(*clip, *dest)) {
        NSLog(@"[OBJ] moveObjectKey: déplacement refusé (%s)", key.c_str());
        return;
    }
    [self pruneEmptyPoolTracks];

    // Reconstruire le graphe ne se justifie que si la TOPOLOGIE des aux a bougé : un aux qui
    // change de stem change le niveau où son retour est monté. Un simple clip qui change de bus, lui,
    // n'y touche pas — et le déplacement de piste déclenche déjà sa propre reconstruction. Les envois
    // que ce changement rend hors de portée sont ceux du modèle (resyncAllSends → syncBridge).
    if (_auxKeys.count(key))
        [self rebuildGraphForAuxTopology];
}

// MARK: - Mixer : gain + VU des stems et du master (increment 1)

// Niveau (0..1, -60..0 dB mappé) à la sortie du stem. Lit le LevelMeter du folder.
- (float)audioLevelForStem:(NSString*)stemID {
    auto it = _stemMeterClients.find(std::string([stemID UTF8String]));
    if (it == _stemMeterClients.end() || !it->second) return 0.0f;
    auto& client = *it->second;
    float dB = std::max(client.getAndClearAudioLevel(0).dB, client.getAndClearAudioLevel(1).dB);
    return std::max(0.0f, std::min(1.0f, (dB + 60.0f) / 60.0f));
}

- (void)setStemGain:(float)dB stemID:(NSString*)stemID {
    auto it = _stemGainMap.find(std::string([stemID UTF8String]));
    if (it == _stemGainMap.end()) return;
    if (auto* g = dynamic_cast<te::ObjGainPlugin*>(it->second.get())) g->setGainDb(dB);
}

// Détache / rattache la sortie du bus au Main. Le FolderTrack submix route par défaut vers le
// device de sortie (= sommé dans le master). routeToMain=NO → sortie sur un device ID vide :
// plus aucun signal n'atteint le Main. Le VU du bus (LevelMeter en amont dans le folder) reste
// alimenté quel que soit le routage.
//
// L'état est MÉMORISÉ (_stemRouteToMain) puis appliqué : @see applyStemRouting pour la raison,
// qui n'a rien d'anecdotique — le folder n'a pas de sortie à lui.
- (void)setStemRouteToMain:(BOOL)routeToMain stemID:(NSString*)stemID {
    std::string sKey([stemID UTF8String]);
    _stemRouteToMain[sKey] = (bool) routeToMain;
    [self applyStemRouting:sKey];
}

// Applique le routage mémorisé du stem à TOUTES les pistes audio de son folder.
//
// Un FolderTrack n'a PAS de TrackOutput à lui : `FolderTrack::getOutput()` renvoie celui de sa
// PREMIÈRE piste audio, et c'est cette sortie-là que le constructeur de graphe interroge pour
// décider si le submix est sommé dans le device (donc dans le Main) ou drainé dans un SinkNode.
//
// Deux conséquences, qui étaient exactement le bug : une piste fraîchement insérée s'initialise
// sur le device par défaut (TrackOutput::initialise), et `trackForSlot:` l'insère EN TÊTE du
// folder — le premier objet rangé dans un stem détaché fabriquait donc, sans le vouloir, une
// nouvelle sortie de bus rebranchée au Main. L'objet continuait de s'entendre dans le mix
// principal jusqu'à ce qu'on rebascule « route to main », qui réécrivait l'état sur le nouveau
// porteur. Le même piège vaut au chargement d'un projet (les bus sont créés avant les objets :
// le folder n'avait alors aucune piste, et le réglage tombait dans le vide).
//
// D'où l'invariant posé ici : toutes les pistes du folder portent le MÊME routage, donc peu
// importe laquelle `getOutput()` désigne. Aucune d'elles n'est routée pour son propre compte —
// une piste dans un submix est rendue par `createNodeForSubmixTrack`, jamais au niveau racine.
- (void)applyStemRouting:(const std::string&)stemKey {
    auto it = _stemBusMap.find(stemKey);
    if (it == _stemBusMap.end() || !it->second) return;

    auto rit = _stemRouteToMain.find(stemKey);
    const bool routeToMain = (rit == _stemRouteToMain.end()) ? true : rit->second;

    for (auto* track : it->second->getAllAudioSubTracks(true)) {
        if (!track) continue;
        auto& out = track->getOutput();
        if (routeToMain) out.setOutputToDefaultDevice(false);
        else             out.setOutputToDeviceID({});
    }
}

// Master : VU + gain sur la sortie générale (chaîne de mastering = getMasterPluginList).
- (void)ensureMasterMeter {
    if (_masterMeterClient || !_edit) return;
    auto& pl = _edit->getMasterPluginList();
    if (auto meter = pl.insertPlugin(te::LevelMeterPlugin::create(), pl.size())) {
        _masterMeterClient = std::make_unique<te::LevelMeasurer::Client>();
        if (auto* lm = dynamic_cast<te::LevelMeterPlugin*>(meter.get())) {
            // Peak (voir stem) : nécessaire pour capter les crêtes / clips brefs.
            lm->measurer.setMode(te::LevelMeasurer::peakMode);
            lm->measurer.addClient(*_masterMeterClient);
        }
    }
}

- (float)audioLevelForMaster {
    [self ensureMasterMeter];
    if (!_masterMeterClient) return 0.0f;
    float dB = std::max(_masterMeterClient->getAndClearAudioLevel(0).dB,
                        _masterMeterClient->getAndClearAudioLevel(1).dB);
    return std::max(0.0f, std::min(1.0f, (dB + 60.0f) / 60.0f));
}

- (void)setMasterGain:(float)dB {
    if (!_edit) return;
    if (auto vol = _edit->getMasterVolumePlugin())
        vol->setVolumeDb(dB);
}

- (void)disbandStemBus:(NSString*)stemID memberIDs:(NSArray<NSString*>*)memberIDs {
    if (!_edit) return;
    std::string sKey([stemID UTF8String]);
    auto it = _stemBusMap.find(sKey);
    if (it == _stemBusMap.end()) return;
    te::FolderTrack* folder = it->second;

    // Purge la chaîne FX user du bus (plugins + éditeurs ouverts) AVANT de détruire le folder,
    // comme pour un clip : sinon ~AudioProcessor assert sur un éditeur resté ouvert et
    // _pluginMap garde des Ptr détachées.
    [self closeEditorsAndPurgePluginsForObjectID:stemID];

    // Les membres retournent au Main, à lane égale.
    for (NSString* memberID in memberIDs)
        [self moveObjectKey:std::string([memberID UTF8String]) toStemKey:std::string()];

    // Déregistre le client de mesure AVANT que le LevelMeterPlugin ne soit détruit.
    if (auto cl = _stemMeterClients.find(sKey); cl != _stemMeterClients.end() && cl->second)
        for (auto* p : folder->pluginList)
            if (auto* lm = dynamic_cast<te::LevelMeterPlugin*>(p))
                lm->measurer.removeClient(*cl->second);
    _stemMeterClients.erase(sKey);
    _stemGainMap.erase(sKey);
    _stemBusMap.erase(sKey);
    _stemRouteToMain.erase(sKey);
    _objectChainMap.erase(sKey);

    // Les compartiments du stem sont vides une fois les membres partis : les ramasser AVANT de
    // supprimer le folder, sinon deleteTrack emporterait des pistes encore inscrites au pool.
    [self pruneEmptyPoolTracks];
    // Filet : un compartiment que le ramassage n'aurait pas vidé (objet resté sans membre
    // déclaré) doit quand même sortir du folder, pas disparaître avec lui. Sa sortie est
    // rebranchée au device : dans un folder DÉTACHÉ elle était vide (@see applyStemRouting), et
    // une piste à sortie vide posée à la racine n'est plus qu'un puits — ses objets seraient
    // devenus inaudibles au lieu de retomber sur le Main.
    for (auto& p : _poolTracks)
        if (p.stemKey == sKey) {
            _edit->moveTrack(p.track, te::TrackInsertPoint((te::Track*)nullptr, (te::Track*)nullptr));
            if (p.track) p.track->getOutput().setOutputToDefaultDevice(false);
            p.stemKey.clear();
        }

    _edit->deleteTrack(folder);
    NSLog(@"[OBJ] disbandStemBus: %@", stemID);
}

- (void)assignObjects:(NSArray<NSString*>*)objectIDs toStemID:(NSString*)stemID {
    if (!_edit || !stemID) return;
    std::string sKey([stemID UTF8String]);
    if (!_stemBusMap.count(sKey)) return;

    for (NSString* objID in objectIDs)
        [self moveObjectKey:std::string([objID UTF8String]) toStemKey:sKey];

    NSLog(@"[OBJ] assignObjects %lu → stem %@", (unsigned long)objectIDs.count, stemID);
}

- (void)moveObject:(NSString*)objectID
       fromStemID:(NSString* _Nullable)oldStemID
         toStemID:(NSString* _Nullable)newStemID {
    if (!_edit) return;
    // `oldStemID` est ignoré : d'où vient l'objet se lit sur son clip, pas sur un paramètre.
    // Le garder à la signature évite de toucher l'API et le modèle Swift.
    (void)oldStemID;
    std::string sKey = newStemID ? std::string([newStemID UTF8String]) : std::string();
    if (!sKey.empty() && !_stemBusMap.count(sKey)) return;

    [self moveObjectKey:std::string([objectID UTF8String]) toStemKey:sKey];
    NSLog(@"[OBJ] moveObject %@ → stem %@", objectID, newStemID ?: @"Main");
}

// MARK: - Ciseaux (split)

- (BOOL)splitSoundObjectWithID:(NSString*)uuid
                        atTime:(double)splitTime
                         newID:(NSString*)newID {
    if (!_edit) return NO;

    std::string key([uuid UTF8String]);
    auto clipIt  = _clipMap.find(key);
    if (clipIt == _clipMap.end()) return NO;

    auto clip    = clipIt->second;
    auto origPos = clip->getPosition();
    // Le fragment droit naît chez le MÊME propriétaire que l'original : sa piste porteuse,
    // ou le ContainerClip de son groupe.
    te::ClipOwner* owner = clip->getParent();
    if (!owner) return NO;
    const bool insideContainer = (_childOwnerMap.find(key) != _childOwnerMap.end());

    double origStart  = origPos.time.getStart().inSeconds();
    double origEnd    = origPos.time.getEnd().inSeconds();
    double origOffset = origPos.offset.inSeconds();
    // Sous boucle, l'offset du clip porte un décalage de phase (−loopStart, @see updatePosition:) :
    // le remettre à plat avant d'en dériver l'offset du fragment droit, sans quoi la moitié droite
    // d'un clip bouclé naîtrait ailleurs dans son fichier.
    if (auto* acbSrc = dynamic_cast<te::AudioClipBase*>(clip.get()))
        if (const auto lr = acbSrc->getLoopRange(); !lr.isEmpty())
            origOffset += lr.getStart().inSeconds();
    double splitRel   = splitTime - origStart;

    // Propriétés à préserver sur le fragment droit (varispeed / pitch / reverse)
    double origSpeed     = clip->getSpeedRatio();
    float  origPitch     = clip->getPitchChange();
    bool   origReversed  = clip->getIsReversed();

    // Sécurité : point de coupe doit être strictement à l'intérieur du clip
    if (splitRel <= 0.01 || splitRel >= (origEnd - origStart) - 0.01) return NO;

    // Réduire le clip original à la partie gauche
    te::ClipPosition leftPos;
    leftPos.time = te::TimeRange(
        te::TimePosition::fromSeconds(origStart),
        te::TimePosition::fromSeconds(splitTime)
    );
    leftPos.offset = te::TimeDuration::fromSeconds(origOffset);
    clip->setPosition(leftPos);
    [self setWindowForKey:key start:origStart end:splitTime fadeIn:0.0 fadeOut:0.0];

    // Fichier d'ORIGINE, et non `getAudioFile()` : un clip inversé pointe alors sur son PROXY
    // retourné (updateReversedState). Le fragment droit serait né sur ce proxy, puis
    // `configureFreshClip` lui aurait demandé d'inverser… le proxy — un retournement de plus,
    // dont le rendu échoue (ReverseRenderJob recopie alors la source telle quelle) : la moitié
    // droite d'un clip inversé se remettait à jouer À L'ENDROIT.
    juce::File audioFile = clip->getOriginalFile();
    // origOffset est en temps-clip (offsetClip), et le fragment droit garde la même vitesse :
    // son offsetClip avance simplement de splitRel (timeline). PAS de ×vitesse ici — la
    // conversion source↔clip se fait ailleurs (voir CONVENTION OFFSET dans updatePosition).
    // Vrai aussi en reverse : le proxy retourné se lit, lui, dans le sens des temps croissants.
    double rightClipOffset = juce::jmax(0.0, origOffset + splitRel);
    te::ClipPosition rightPos;
    rightPos.time = te::TimeRange(
        te::TimePosition::fromSeconds(splitTime),
        te::TimePosition::fromSeconds(origEnd)
    );
    rightPos.offset = te::TimeDuration::fromSeconds(rightClipOffset);

    auto newClip = te::insertWaveClip(*owner, audioFile.getFileNameWithoutExtension(),
                                      audioFile, rightPos, te::DeleteExistingClips::no);
    if (!newClip) {
        clip->setPosition(origPos);  // rollback
        return NO;
    }

    // INVARIANT « clip sans time-stretch » — voir addSoundObject.
    configureFreshClip(newClip, rightPos, origSpeed, origReversed);
    newClip->setPitchChange(origPitch);
    newClip->setPosition(rightPos);   // ré-affirmée en dernier (disableLooping rallonge le clip)

    // Reprendre le gain / pan du fader de l'original. Les FX user sont reconstruits côté modèle
    // via syncPlugins ; ici on ne pose que la queue de chaîne (fader + fenêtre/fades).
    float origGainDb = 0.0f, origPan = 0.0f;
    if (auto fit = _faderGainMap.find(key); fit != _faderGainMap.end())
        if (auto* g = dynamic_cast<te::ObjGainPlugin*>(fit->second.get())) {
            origGainDb = g->getGainDb();
            origPan    = g->getPan();
        }

    std::string newKey([newID UTF8String]);
    _clipMap[newKey] = newClip;
    // Le fragment droit est né chez `owner`, donc dans le même compartiment que l'original :
    // seule l'appartenance à un container reste à recopier, elle n'est pas déductible du clip.
    if (insideContainer) _childOwnerMap[newKey] = _childOwnerMap[key];

    if (auto* pl = newClip->getPluginList()) {
        [self installObjectChainTail:*pl forKey:newKey
                              volume:origGainDb pan:origPan
                              window:rightPos.time fadeIn:0.0 fadeOut:0.0];
        // Le fragment droit garde le choix de canal de l'original : c'est la même matière. Lu
        // ICI, sur le plugin vivant, pour que la moitié droite l'ait dès la naissance, sans
        // attendre que le modèle le repousse.
        if (auto cit = _channelModeMap.find(key); cit != _channelModeMap.end())
            if (auto* cm = dynamic_cast<te::ObjChannelModePlugin*>(cit->second.get()))
                [self applyChannelMode:cm->getMode() toList:*pl forKey:newKey];
    }

    // (Le split conserve l'étendue totale, mais on recale par principe : no-op si rien n'a bougé.)
    if (insideContainer) [self refreshOwnerContainerSpanFor:newKey];

    NSLog(@"[OBJ] split %@ at %.3fs → %s", uuid, splitTime, newKey.c_str());
    return YES;
}

// MARK: - Tempo et signature temporelle

- (double)getTempo {
    if (!_edit) return 120.0;
    return _edit->tempoSequence.getBpmAt(te::TimePosition::fromSeconds(0.0));
}

- (void)setTempo:(double)bpm {
    [self setTempo:bpm remap:YES];
}

- (void)setTempo:(double)bpm remap:(BOOL)remap {
    if (!_edit) return;
    double clamped = juce::jlimit(20.0, 300.0, bpm);
    auto& ts = _edit->tempoSequence.getTempoAt(te::TimePosition::fromSeconds(0.0));
    if (remap) {
        ts.setBpm(clamped);
    } else {
        ts.set(ts.startBeatNumber, clamped, ts.curve, false);
    }
}

- (double)getClipStartTimeForID:(NSString*)uuid {
    if (!_edit) return -1.0;
    std::string key([uuid UTF8String]);
    // Moins la tête passée sous le zéro : le moteur porte le clip ramené au-dessus, le MODÈLE
    // porte le début vrai, et c'est lui qu'on rend — `resyncPositionsFromTracktion` réécrit le
    // modèle avec cette valeur après un remap de tempo, et effacerait sinon le négatif.
    // @see _headCutMap
    if (auto it = _clipMap.find(key); it != _clipMap.end())
        return it->second->getPosition().time.getStart().inSeconds() - [self headCutForKey:key];
    if (auto it = _midiClipMap.find(key); it != _midiClipMap.end())
        return it->second->getPosition().time.getStart().inSeconds() - [self headCutForKey:key];
    // Groupe/aux : pas de clip moteur → -1 (la position est un fait modèle).
    return -1.0;
}

- (NSInteger)getTimeSigNumerator {
    if (!_edit) return 4;
    return (NSInteger)_edit->tempoSequence.getTimeSigAt(te::TimePosition::fromSeconds(0.0)).numerator;
}

- (NSInteger)getTimeSigDenominator {
    if (!_edit) return 4;
    return (NSInteger)_edit->tempoSequence.getTimeSigAt(te::TimePosition::fromSeconds(0.0)).denominator;
}

- (void)setTimeSig:(NSInteger)numerator denominator:(NSInteger)denominator {
    if (!_edit) return;
    auto& ts = _edit->tempoSequence.getTimeSigAt(te::TimePosition::fromSeconds(0.0));
    ts.numerator  = (int)numerator;
    ts.denominator = (int)denominator;
}

// MARK: - Transport

- (void)play {
    // Une carte/un buffer changé depuis la dernière lecture : recréer le contexte AVANT de jouer
    // (sinon les workers restent attachés à l'ancien workgroup). Coût nul si rien n'a changé.
    [self rebindAudioWorkgroupIfDeviceChanged];
    if (_edit) _edit->getTransport().play(false);
}

- (void)stop {
    if (_edit) _edit->getTransport().stop(false, false);
    // A recording ends with the transport: collect its takes now, in the same call (the stop is
    // synchronous), so whoever stopped can rely on them being delivered when this returns.
    if (_recordingActive) [self finishRecording];
    if (_wgRebindPending) [self rebindAudioWorkgroupIfDeviceChanged];
}

- (void)seekTo:(double)seconds {
    if (_recordingActive)
        NSLog(@"[REC] +%.1f ms seekTo %.3f while recording", objRecMs(), seconds);
    if (_edit)
        _edit->getTransport().setPosition(te::TimePosition::fromSeconds(seconds));
}

- (double)currentPlaybackPosition {
    return _edit ? _edit->getTransport().getPosition().inSeconds() : 0.0;
}

- (BOOL)isCurrentlyPlaying {
    return _edit ? (BOOL)_edit->getTransport().isPlaying() : NO;
}

// MARK: - Loop Tracktion
// Ces méthodes sont appelées depuis ContentView, pas depuis le ViewModel.
// loopModeEnabled (Objekat) et l'état Tracktion sont deux choses distinctes :
// le moteur ne sait rien du mode loop Objekat — il reçoit juste la région et un on/off.

- (void)setTracktionLoopRegionFrom:(double)start to:(double)end {
    if (!_edit) return;
    _edit->getTransport().setLoopRange(
        te::TimeRange(te::TimePosition::fromSeconds(start),
                      te::TimePosition::fromSeconds(end)));
}

- (void)activateTracktionLoop {
    if (_edit) _edit->getTransport().looping = true;
}

- (void)deactivateTracktionLoop {
    if (_edit) _edit->getTransport().looping = false;
}

// MARK: Loop Tracktion hors enregistrement — la tête ne bouge JAMAIS
//
// Comportement Ableton : modifier la boucle pendant la lecture ne déplace pas la tête, cela décide seulement du prochain
// retour. Le chemin stock (`setLoopRange` + `looping = true`, puis le passage périodique du timer du transport qui pousse
// `PlayHead::setLoopRange(..., updatePosition = true)`) recadre la tête dans la région — d'où le saut. On donne donc la boucle
// DIRECTEMENT à la tête du contexte par `PlayHead::setLoopRangeRollingIn` (patch 0050) : la tête est gardée, elle entre dans la
// région si elle est avant, ne boucle pas si elle est à la fin ou après (fin exclue).
//
// Le timer (TransportControl::timerCallback, un passage sur dix) re-pousse `setLoopTimes(transport.looping, plage)` :
// `PlayHead::setLoopRange` ne fait RIEN quand le drapeau et la plage sont déjà ceux de la tête. On les rend donc IDENTIQUES —
// `transport.looping` = ce que la tête fait réellement (armée ou non), plage convertie par la même formule que le timer
// (fin ≥ début + 1 ms, `toSamples` au taux du contexte) — et le passage périodique n'a plus rien à faire.
//
// Jamais pendant un enregistrement (le chemin de 0050 : `applyLoopToPlayHeadNow`, déjà conforme) : l'appelant s'en garde,
// et le pont refuse aussi.

/// Donne la boucle voulue à la tête du contexte. true = la tête la suit (armée, éventuellement « en entrée »).
static bool objApplyLoopToHead(te::Edit& edit, double start, double end, bool on) {
    auto& tc = edit.getTransport();
    auto* epc = edit.getCurrentPlaybackContext();
    auto* ph = epc != nullptr ? epc->getNodePlayHead() : nullptr;
    if (on) tc.setLoopRange(te::TimeRange(te::TimePosition::fromSeconds(start), te::TimePosition::fromSeconds(end)));
    bool armed = false;
    if (ph != nullptr && tc.isPlaying()) {
        if (on) {
            auto lr = tc.getLoopRange();
            lr = lr.withEnd(std::max(lr.getEnd(), lr.getStart() + te::TimeDuration::fromSeconds(0.001)));
            ph->setLoopRangeRollingIn(true, te::toSamples(lr, epc->getSampleRate()));
            armed = ph->isLooping();
        } else {
            // looping = false d'abord : la tête garde sa position, la plage est conservée telle quelle.
            ph->setLoopRangeRollingIn(false, ph->getLoopRange());
        }
    }
    tc.looping = armed;
    return armed;
}

- (BOOL)applyTracktionLoopFrom:(double)start to:(double)end enabled:(BOOL)on {
    if (!_edit || _recordingActive) return NO;
    return objApplyLoopToHead(*_edit, start, end, on) ? YES : NO;
}

- (BOOL)seekTo:(double)seconds keepingLoopFrom:(double)start to:(double)end enabled:(BOOL)on {
    if (!_edit) return NO;
    if (_recordingActive) { [self seekTo:seconds]; return NO; }
    auto& tc = _edit->getTransport();
    auto* epc = _edit->getCurrentPlaybackContext();
    auto* ph = epc != nullptr ? epc->getNodePlayHead() : nullptr;
    const bool live = ph != nullptr && tc.isPlaying();
    // 1. Désarmer : ni `performPositionChange` (qui recadre une nouvelle position quand `transport.looping`), ni le
    //    `overridePosition` de la tête (qui la recadre quand elle boucle) ne doivent toucher à la position demandée.
    if (live) {
        tc.looping = false;
        ph->setLoopRangeRollingIn(false, ph->getLoopRange());
    }
    // 2. Se déplacer. La position est postée au fil audio ; on la donne aussi à la tête TOUT DE SUITE, pour que l'armement
    //    qui suit décide d'après la vraie position (le même échantillon, ré-appliqué plus tard par le fil audio, est sans
    //    effet : armée comme il le faut, la tête n'est pas recadrée).
    tc.setPosition(te::TimePosition::fromSeconds(seconds));
    if (live) ph->setPosition(te::toSamples(te::TimePosition::fromSeconds(seconds), epc->getSampleRate()));
    // 3. Réarmer : « en entrée » si la tête est avant la région, dedans si elle y est, rien si elle est à la fin ou après.
    if (!live || !on) return NO;
    return objApplyLoopToHead(*_edit, start, end, true) ? YES : NO;
}

- (NSDictionary<NSString*, NSNumber*>*)tracktionLoopState {
    if (!_edit) return @{};
    auto& tc = _edit->getTransport();
    auto* epc = _edit->getCurrentPlaybackContext();
    auto* ph = epc != nullptr ? epc->getNodePlayHead() : nullptr;
    NSMutableDictionary<NSString*, NSNumber*>* d = [NSMutableDictionary dictionary];
    d[@"transportLooping"] = @((BOOL) tc.looping.get());
    d[@"transportPlaying"] = @((BOOL) tc.isPlaying());
    const auto lr = tc.getLoopRange();
    d[@"transportLoopStart"] = @(lr.getStart().inSeconds());
    d[@"transportLoopEnd"] = @(lr.getEnd().inSeconds());
    d[@"hasPlayHead"] = @(ph != nullptr);
    if (ph != nullptr) {
        const double sr = epc->getSampleRate();
        const auto r = ph->getLoopRange();
        d[@"isLooping"] = @((BOOL) ph->isLooping());
        d[@"isRollingIntoLoop"] = @((BOOL) ph->isRollingIntoLoop());
        d[@"loopStartSamples"] = @((long long) r.getStart());
        d[@"loopEndSamples"] = @((long long) r.getEnd());
        d[@"headSamples"] = @((long long) ph->getPosition());
        d[@"headSeconds"] = @(sr > 0.0 ? (double) ph->getPosition() / sr : 0.0);
        d[@"sampleRate"] = @(sr);
    }
    return d;
}

// MARK: - Plugins

NSArray<NSDictionary*>* objBuiltInPlugins() {
    return @[
        @{@"name": @"Equalizer",   @"manufacturer": @"Tracktion", @"identifier": @"4bandEq",     @"format": @"TracktionInternal"},
        @{@"name": @"Reverb",      @"manufacturer": @"Tracktion", @"identifier": @"reverb",       @"format": @"TracktionInternal"},
        @{@"name": @"Compressor",  @"manufacturer": @"Tracktion", @"identifier": @"compressor",   @"format": @"TracktionInternal"},
        @{@"name": @"Chorus",      @"manufacturer": @"Tracktion", @"identifier": @"chorus",       @"format": @"TracktionInternal"},
        @{@"name": @"Delay",       @"manufacturer": @"Tracktion", @"identifier": @"delay",        @"format": @"TracktionInternal"},
        @{@"name": @"Phaser",      @"manufacturer": @"Tracktion", @"identifier": @"phaser",       @"format": @"TracktionInternal"},
        @{@"name": @"Low Pass",    @"manufacturer": @"Tracktion", @"identifier": @"lowpass",      @"format": @"TracktionInternal"},
        @{@"name": @"Pitch Shift", @"manufacturer": @"Tracktion", @"identifier": @"pitchShifter", @"format": @"TracktionInternal"},
    ];
}

// MARK: ARA — qui sait en faire ? (jamais un binaire chargé pour répondre à l'affichage du « + »)
//
// Seul un VST3 sert de source ARA (décision Q2 : pas de jumelage AU → VST3, un AU reste un plugin
// normal, non-ARA). Le scan d'OBJEKAT fabrique des PluginDescription sans charger les binaires :
// `hasARAExtension` y est toujours faux, la VRAIE valeur ne vient que de findAllTypesForFile
// (resolveARAPluginInfo). Pour l'affichage, un VST3 est « ARA » si son moduleinfo.json déclare une
// classe « ARA Main Factory Class » ; sans moduleinfo.json (Melodyne), on cherche la chaîne
// « ARA Main Factory » dans l'exécutable (nom de classe de la fabrique VST3, en clair), par
// lecture mappée — le module n'est pas chargé. Résultat mémorisé par bundle.

static bool objVST3DeclaresARA(NSString* bundlePath) {
    static NSMutableDictionary<NSString*, NSNumber*>* memo = [NSMutableDictionary new];   // thread principal seulement
    NSNumber* known = memo[bundlePath];
    if (known) return known.boolValue;

    bool has = false;
    NSString* info = [bundlePath stringByAppendingPathComponent:@"Contents/Resources/moduleinfo.json"];
    NSString* text = [NSString stringWithContentsOfFile:info encoding:NSUTF8StringEncoding error:nil];
    if (text.length > 0) {
        has = [text rangeOfString:@"ARA Main Factory Class"].location != NSNotFound;
    } else {
        NSString* macOSDir = [bundlePath stringByAppendingPathComponent:@"Contents/MacOS"];
        NSString* exe = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:macOSDir error:nil].firstObject;
        if (exe) {
            NSData* data = [NSData dataWithContentsOfFile:[macOSDir stringByAppendingPathComponent:exe]
                                                  options:NSDataReadingMappedIfSafe error:nil];
            static const char needle[] = "ARA Main Factory";
            has = data.length > 0 && memmem(data.bytes, data.length, needle, sizeof(needle) - 1) != nullptr;
        }
    }
    memo[bundlePath] = @(has);
    return has;
}

// Les descriptions ARA RÉSOLUES (hasARAExtension vrai), par identifiant de fichier. Elles servent à
// la pose d'une source ARA sur un objet, qui a besoin de la description EXACTE du module.
static std::map<std::string, juce::PluginDescription>& objResolvedARADescriptions() {
    static std::map<std::string, juce::PluginDescription> m;
    return m;
}

// Les plugins externes scannés, tels que le catalogue de l'app les lit.
NSArray<NSDictionary*>* objExternalCatalogue(juce::KnownPluginList& kl) {
    NSMutableArray* result = [NSMutableArray array];

    for (int i = 0; i < kl.getNumTypes(); i++) {
        auto* d = kl.getType(i);
        if (!d) continue;
        juce::String nameStr = d->name;
        juce::String mfStr   = d->manufacturerName;
        juce::String idStr   = d->fileOrIdentifier;
        juce::String fmtStr  = d->pluginFormatName;
        NSString* idNS = [NSString stringWithUTF8String:idStr.toRawUTF8()];
        bool isARA = false;
        if (d->pluginFormatName == "VST3")
            isARA = d->hasARAExtension || objVST3DeclaresARA(idNS);
        [result addObject:@{
            @"name":         [NSString stringWithUTF8String:nameStr.toRawUTF8()],
            @"manufacturer": [NSString stringWithUTF8String:mfStr.toRawUTF8()],
            @"identifier":   idNS,
            @"format":       [NSString stringWithUTF8String:fmtStr.toRawUTF8()],
            @"isInstrument": @(d->isInstrument),
            @"isARA":        @(isARA)
        }];
    }
    return result;
}

- (NSArray<NSDictionary*>*)availablePlugins {
    return [objBuiltInPlugins() arrayByAddingObjectsFromArray:objExternalCatalogue(_engine->getPluginManager().knownPluginList)];
}

// Résout un plugin du catalogue vers sa description VST3 ARA (l'hôte ARA de Tracktion ne sait
// charger que du VST3 : tracktion_ARAPluginFactory.h, getFactoryForPlugin). Seul un VST3 est
// accepté (Q2 : un AU, même jumeau de Melodyne, n'est PAS une source ARA). Le module est chargé
// (findAllTypesForFile) pour lire le vrai `hasARAExtension` : JAMAIS sur un AU.
// nil = pas un VST3 ARA. `definitive` (facultatif) dit si ce « non » est un VERDICT : vrai seulement
// quand le module a été CHARGÉ et que ses types ne déclarent pas ARA (ou que le format n'est pas VST3) ;
// faux quand on n'a pas pu juger (bundle absent, module qui ne se charge pas) — un échec de ce genre ne
// doit jamais faire condamner le plugin (« pas ARA ») pour le reste de la session.
- (NSDictionary* _Nullable)resolveARAPluginInfo:(NSDictionary*)pluginInfo {
    return [self resolveARAPluginInfo:pluginInfo definitive:nullptr];
}

- (NSDictionary* _Nullable)resolveARAPluginInfo:(NSDictionary*)pluginInfo definitive:(BOOL*)definitive {
    if (definitive) *definitive = NO;
    if (!_engine) return nil;
    NSString* format     = pluginInfo[@"format"];
    NSString* identifier = pluginInfo[@"identifier"];
    NSString* name       = pluginInfo[@"name"];
    if (!format || !identifier) return nil;
    if (![format isEqualToString:@"VST3"]) { if (definitive) *definitive = YES; return nil; }

    juce::String wantedName = juce::String::fromUTF8([(name ?: @"") UTF8String]);
    NSString* bundlePath = identifier;
    if (![[NSFileManager defaultManager] fileExistsAtPath:bundlePath]) return nil;

    std::string cacheKey([bundlePath UTF8String]);
    auto& resolved = objResolvedARADescriptions();
    auto hit = resolved.find(cacheKey);
    if (hit == resolved.end()) {
        auto& fmgr = _engine->getPluginManager().pluginFormatManager;
        juce::OwnedArray<juce::PluginDescription> types;
        for (int fi = 0; fi < fmgr.getNumFormats(); fi++) {
            auto* fmt = fmgr.getFormat(fi);
            if (!fmt || fmt->getName() != "VST3") continue;
            fmt->findAllTypesForFile(types, juce::String::fromUTF8([bundlePath UTF8String]));
            break;
        }
        const juce::PluginDescription* best = nullptr;
        for (auto* t : types) {
            if (!t->hasARAExtension) continue;
            if (!best || t->name.equalsIgnoreCase(wantedName)) best = t;
        }
        if (!best) {
            if (definitive) *definitive = (types.size() > 0);   // chargé et sans ARA = verdict ; rien lu = pas jugé
            return nil;
        }
        hit = resolved.emplace(cacheKey, *best).first;
    }

    const auto& desc = hit->second;
    juce::String descName = desc.name, descMaker = desc.manufacturerName;
    return @{
        @"identifier":   bundlePath,
        @"format":       @"VST3",
        @"name":         [NSString stringWithUTF8String:descName.toRawUTF8()],
        @"manufacturer": [NSString stringWithUTF8String:descMaker.toRawUTF8()],
    };
}

// DEBUG (debug.ara_probe) : le module est chargé et sa fabrique ARA lue — c'est ce qui donne l'ID
// d'archive de document. La fabrique est GARDÉE pour la session, exprès et sans jamais être
// libérée : la rendre ferait uninitializeARA puis bundleExit en cours de route (Tracktion garde la
// sienne pour la même raison), et JUCE la partage tant qu'une référence vit.
- (NSDictionary<NSString*, id>*)debugARAProbe:(NSDictionary*)pluginInfo {
    NSMutableDictionary* out = [NSMutableDictionary dictionary];
    NSDictionary* resolved = [self resolveARAPluginInfo:pluginInfo];
    out[@"has_ara"] = @(resolved != nil);
    if (!resolved) return out;
    out[@"resolved_identifier"] = resolved[@"identifier"];
    out[@"resolved_format"]     = resolved[@"format"];
    out[@"resolved_name"]       = resolved[@"name"];

    auto& resolvedDescs = objResolvedARADescriptions();
    auto hit = resolvedDescs.find(std::string([resolved[@"identifier"] UTF8String]));
    if (hit == resolvedDescs.end()) return out;

    static auto* sessionFactories = new std::map<std::string, juce::ARAFactoryResult>();   // volontairement jamais détruit
    auto cached = sessionFactories->find(hit->first);
    if (cached == sessionFactories->end()) {
        juce::ARAFactoryResult result;
        _engine->getPluginManager().pluginFormatManager
            .createARAFactoryAsync(hit->second, [&result](juce::ARAFactoryResult r) { result = std::move(r); });
        cached = sessionFactories->emplace(hit->first, std::move(result)).first;
    }
    if (const auto* f = cached->second.araFactory.get()) {
        out[@"factory_archive_id"] = f->documentArchiveID ? [NSString stringWithUTF8String:f->documentArchiveID] : @"";
        out[@"factory_plugin_name"] = f->plugInName ? [NSString stringWithUTF8String:f->plugInName] : @"";
        out[@"api_generation_lowest"]  = @((int)f->lowestSupportedApiGeneration);
        out[@"api_generation_highest"] = @((int)f->highestSupportedApiGeneration);
        out[@"supports_timestretch"]   = @((f->supportedPlaybackTransformationFlags & ARA::kARAPlaybackTransformationTimestretch) != 0);
    } else {
        juce::String err = cached->second.errorMessage;
        out[@"factory_error"] = err.isEmpty() ? @"no ARA factory" : [NSString stringWithUTF8String:err.toRawUTF8()];
    }
    return out;
}

// MARK: - ARA (source Melodyne)
//
// Une SOURCE ARA remplace la lecture du fichier d'un objet audio par le plugin (Melodyne, VST3) :
// le clip passe en mode time-stretch `ara`, et le moteur (patch 0038) construit un ARANode qui
// joue la chaîne du clip comme un fichier. Le plugin n'est PAS dans _pluginMap : il appartient au
// proxy ARA du clip (te::ARAFileReader), qui possède son document, ses régions et son instance.
// Docs : docs/ara_melodyne_plan.md §2 et étape 3.

static double objResidentMB() {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1.0;
    return (double) info.resident_size / (1024.0 * 1024.0);
}

static juce::String objJuceString(NSString* s) { return juce::String::fromUTF8(s ? [s UTF8String] : ""); }
static NSString*    objNSString(const juce::String& s) { return [NSString stringWithUTF8String:s.toRawUTF8()]; }

// Retire d'un clip tout ce qui le désigne comme source ARA : la description (qui réinitialise le
// proxy), et les propriétés d'archive que tearDownARA / flushStateToValueTree y auraient posées.
static void objClearARAState(te::WaveAudioClip& clip) {
    clip.setTimeStretchMode(te::TimeStretcher::disabled);   // AVANT : la description ne rebâtit rien
    clip.state.removeProperty(te::IDs::araPluginDescription, nullptr);
    clip.state.removeProperty(te::IDs::araArchive, nullptr);
    clip.state.removeProperty(te::IDs::araArchiveSourceID, nullptr);
    clip.state.removeProperty(te::IDs::araArchiveModID, nullptr);
    clip.state.removeProperty(te::IDs::araDocumentArchiveID, nullptr);
    clip.state.removeProperty(te::IDs::araSourceID, nullptr);
    clip.state.removeProperty(te::IDs::araModID, nullptr);
}

// (Ré)installe l'écouteur sur le proxy COURANT du clip : Tracktion peut remplacer le proxy (changement
// de description, reconstruction), l'écouteur d'avant pointerait alors un lecteur mort.
- (void)araEnsureWatcherForKey:(const std::string&)key {
    auto cit = _clipMap.find(key);
    te::ARAFileReader::Ptr proxy = cit != _clipMap.end() ? cit->second->getARAProxy() : nullptr;
    auto wit = _araWatchers.find(key);
    if (!proxy || !proxy->isValid()) {
        if (wit != _araWatchers.end()) _araWatchers.erase(wit);
        return;
    }
    if (wit != _araWatchers.end() && wit->second->proxy.get() == proxy.get()) return;
    OBJEngineCore* rawSelf = self;
    std::string keyCopy = key;
    _araWatchers[key] = std::make_unique<OBJARAWatcher>(proxy, [rawSelf, keyCopy] {
        rawSelf->_araStale.insert(keyCopy);
        if (rawSelf.onARAContentChanged)
            rawSelf.onARAContentChanged([NSString stringWithUTF8String:keyCopy.c_str()]);
    });
}

- (NSString* _Nullable)setARASource:(NSDictionary*)pluginInfo
                            archive:(NSDictionary* _Nullable)archive
                        forObjectID:(NSString*)uuid {
    if (!_edit) return @"no_edit";
    std::string key([uuid UTF8String]);
    auto cit = _clipMap.find(key);
    if (cit == _clipMap.end()) return @"not_an_audio_clip";
    te::WaveAudioClip::Ptr clip = cit->second;

    if (clip->isUsingARA()) return @"already_ara";
    if (!clip->getOriginalFile().existsAsFile()) return @"source_file_missing";
    if (std::abs(clip->getSpeedRatio() - 1.0) > 1.0e-9) return @"speed_not_one";
    if (clip->getIsReversed()) return @"reversed";
    if (clip->isLooping()) return @"looping";   // v1 : boucles refusées (Q5)

    BOOL definitive = NO;
    NSDictionary* resolved = [self resolveARAPluginInfo:pluginInfo definitive:&definitive];
    // « not_ara_plugin » = le module chargé ne déclare pas ARA (verdict). Un module qu'on n'a pas pu
    // lire n'est PAS jugé : ara_setup_failed (le « + » le laisse alors réessayable).
    if (!resolved) return definitive ? @"not_ara_plugin" : @"ara_setup_failed";
    auto& descs = objResolvedARADescriptions();
    auto dit = descs.find(std::string([resolved[@"identifier"] UTF8String]));
    if (dit == descs.end()) return @"ara_setup_failed";

    const double t0 = juce::Time::getMillisecondCounterHiRes();
    const double rss0 = objResidentMB();

    // (1) L'archive attend dans l'arbre du clip : setupARA la lit à la création du proxy et la
    //     rend au plugin (restoreARAArchiveForPaste), puis retire les propriétés.
    if (archive) {
        NSString* data = archive[@"data"];
        if ([data isKindOfClass:[NSString class]] && data.length > 0) {
            clip->state.setProperty(te::IDs::araArchive, objJuceString(data), nullptr);
            clip->state.setProperty(te::IDs::araArchiveSourceID, objJuceString(archive[@"sourceID"]), nullptr);
            clip->state.setProperty(te::IDs::araArchiveModID, objJuceString(archive[@"modID"]), nullptr);
            clip->state.setProperty(te::IDs::araDocumentArchiveID, objJuceString(archive[@"docArchiveID"]), nullptr);
        }
    }
    // (2) La description AVANT le mode : sinon, à la reconstruction asynchrone, setupARA sans
    //     description prendrait ARAPluginFactory::getDefaultInstance (un autre plugin ARA).
    clip->araPluginDescription.setValue(dit->second, nullptr);
    // (3) Le mode, (4) la mise en place SYNCHRONE : le résultat est connu tout de suite.
    clip->setTimeStretchMode(te::TimeStretcher::ara);
    const bool ok = clip->setupARA(true);
    auto proxy = clip->getARAProxy();
    if (!ok || !proxy || !proxy->isValid()) {
        // (5) Échec : retour à la lecture fichier. L'objet sonne SEC, il ne devient jamais muet.
        objClearARAState(*clip);
        updateProxyUse(*clip);
        NSLog(@"[ARA] setARASource: échec pour %@", uuid);
        return @"ara_setup_failed";
    }
    // (6) Piège AU/JUCE : un plugin dont l'unité n'est pas préparée refuse ClassInfo et plante son
    //     GUI. Le graphe de lecture n'étant alloué qu'au premier play, on l'alloue ici.
    if (!_edit->getTransport().isPlayContextActive())
        _edit->getTransport().ensureContextAllocated();
    // (7) Les retouches (et la fin d'analyse) marquent l'archive périmée.
    _araStale.erase(key);
    [self araEnsureWatcherForKey:key];

    NSLog(@"[PERF] ara setARASource: %.0f ms, rss %.0f -> %.0f MB, instances=%d (%@)",
          juce::Time::getMillisecondCounterHiRes() - t0, rss0, objResidentMB(),
          (int) _araWatchers.size(), resolved[@"name"]);
    return nil;
}

- (void)removeARASourceForObjectID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto cit = _clipMap.find(key);
    // Dans tous les cas : l'éditeur d'abord (~AudioProcessor avec un éditeur ouvert), puis l'écouteur.
    [self closeARAEditorForObjectID:uuid];
    _araWatchers.erase(key);
    _araStale.erase(key);
    if (cit == _clipMap.end()) return;
    te::WaveAudioClip::Ptr clip = cit->second;
    objClearARAState(*clip);
    updateProxyUse(*clip);
}

- (NSDictionary* _Nullable)captureARAArchiveForObjectID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto cit = _clipMap.find(key);
    if (cit == _clipMap.end()) return nil;
    auto proxy = cit->second->getARAProxy();
    if (!proxy || !proxy->isValid()) return nil;

    const double t0 = juce::Time::getMillisecondCounterHiRes();
    juce::MemoryBlock block = proxy->storeARAArchiveForCopy();
    const double ms = juce::Time::getMillisecondCounterHiRes() - t0;
    if (block.getSize() == 0) return nil;

    _araStale.erase(key);
    NSLog(@"[PERF] ara capture: %.1f ms, %zu octets", ms, block.getSize());
    return @{
        @"data":         objNSString(block.toBase64Encoding()),
        @"sourceID":     objNSString(proxy->getAudioSourcePersistentID()),
        @"modID":        objNSString(proxy->getAudioModificationPersistentID()),
        @"docArchiveID": objNSString(proxy->getDocumentArchiveID()),
        @"bytes":        @((long long) block.getSize()),
        @"ms":           @(ms),
    };
}

- (BOOL)isARAArchiveStaleForObjectID:(NSString*)uuid {
    return _araStale.count(std::string([uuid UTF8String])) > 0;
}

#if DEBUG
// DEBUG: simulates what a retouch does (the stale flag of every named source set, the content-changed
// callback fired), for the cost measurements: a real retouch needs a hand.
- (void)debugMarkARAStale:(NSArray<NSString*>*)objectIDs {
    for (NSString* uuid in objectIDs) {
        std::string key([uuid UTF8String]);
        if (_araWatchers.find(key) == _araWatchers.end()) continue;
        _araStale.insert(key);
        if (self.onARAContentChanged) self.onARAContentChanged(uuid);
    }
}
#endif

- (NSDictionary*)araStatusForObjectID:(NSString*)uuid {
    std::string key([uuid UTF8String]);
    auto cit = _clipMap.find(key);
    if (cit == _clipMap.end()) return @{ @"valid": @NO, @"analysing": @NO, @"regions": @0, @"mode": @"none", @"plugin": @"" };
    auto& clip = *cit->second;
    auto proxy = clip.getARAProxy();
    const bool valid = proxy && proxy->isValid();
    juce::String pluginName;
    if (valid)
        if (auto* p = proxy->getPlugin())
            pluginName = p->getName();
    return @{
        @"valid":     @(valid),
        @"analysing": @(valid && proxy->isAnalysingContent()),
        @"regions":   @(valid ? proxy->getNumPlaybackRegions() : 0),
        @"mode":      clip.isUsingARA() ? @"ara" : @"disabled",
        @"plugin":    objNSString(pluginName),
    };
}

- (NSArray<NSDictionary*>*)araAnalysedNotesForObjectID:(NSString*)uuid {
    auto cit = _clipMap.find(std::string([uuid UTF8String]));
    if (cit == _clipMap.end()) return @[];
    auto proxy = cit->second->getARAProxy();
    if (!proxy || !proxy->isValid()) return @[];
    juce::MidiMessageSequence seq = proxy->getAnalysedMIDISequence();
    NSMutableArray* out = [NSMutableArray array];
    for (int i = 0; i < seq.getNumEvents(); ++i) {
        auto* ev = seq.getEventPointer(i);
        if (!ev->message.isNoteOn()) continue;
        const double start = ev->message.getTimeStamp();
        const double end   = ev->noteOffObject ? ev->noteOffObject->message.getTimeStamp() : start;
        [out addObject:@{ @"pitch":    @(ev->message.getNoteNumber()),
                          @"start":    @(start),
                          @"duration": @(end - start),
                          @"velocity": @(ev->message.getVelocity()) }];
    }
    return out;
}

- (void)openARAEditorForObjectID:(NSString*)uuid sourceKey:(NSString*)key colorHex:(NSInteger)colorHex {
    [self _doOpenEditorForKey:key araObjectID:uuid attempt:0 colorHex:colorHex];
}

- (void)closeARAEditorForObjectID:(NSString*)uuid {
    std::string id([uuid UTF8String]);
    std::vector<std::string> keys;
    for (auto& kv : _araEditorObjectByKey)
        if (kv.second == id) keys.push_back(kv.first);
    for (auto& k : keys) {
        _araEditorObjectByKey.erase(k);
        const bool closed = _editorWindows.erase(k) > 0;   // détache l'éditeur du processor
        if (closed && self.onEditorVisibilityChanged)
            self.onEditorVisibilityChanged([NSString stringWithUTF8String:k.c_str()], NO);
    }
}

- (void)notifyARASelection:(NSArray<NSString*>*)objectIDs {
    // Chaque proxy envoie SA sélection aux vues d'éditeur ouvertes : avec plusieurs objets, c'est
    // le dernier de la liste que Melodyne montre.
    for (NSString* uuid in objectIDs) {
        auto cit = _clipMap.find(std::string([uuid UTF8String]));
        if (cit == _clipMap.end()) continue;
        if (auto proxy = cit->second->getARAProxy(); proxy && proxy->isValid())
            proxy->notifyViewSelection();
    }
}

// Ferme tout ARA avant que l'Edit ne soit remplacé ou détruit : les fenêtres ET les écouteurs.
- (void)teardownAllARA {
    std::vector<std::string> keys;
    for (auto& kv : _araEditorObjectByKey) keys.push_back(kv.first);
    for (auto& k : keys) _editorWindows.erase(k);
    _araEditorObjectByKey.clear();
    _araWatchers.clear();
    _araStale.clear();
}

// Détecte si un bundle VST3 est un instrument (VSTi), SANS charger son binaire : lit
// Contents/Resources/moduleinfo.json (VST3 SDK ≥ 3.7) et cherche "Instrument" dans le tableau
// "Sub Categories" d'une classe. JSON relâché (virgules traînantes) → pas de parser strict :
// on scope la recherche à l'intérieur de chaque tableau "Sub Categories" pour éviter les faux
// positifs sur un nom de plugin contenant « Instrument ». Retourne NO si pas de moduleinfo.json
// (vieux plugins) — ils restent traités comme effets (limite connue).
static BOOL objVST3IsInstrument(NSURL* bundleURL) {
    NSURL* infoURL = [bundleURL URLByAppendingPathComponent:@"Contents/Resources/moduleinfo.json"];
    NSString* text = [NSString stringWithContentsOfURL:infoURL encoding:NSUTF8StringEncoding error:nil];
    if (text.length == 0) return NO;
    NSRange search = NSMakeRange(0, text.length);
    while (true) {
        NSRange key = [text rangeOfString:@"\"Sub Categories\"" options:0 range:search];
        if (key.location == NSNotFound) break;
        NSUInteger from = key.location + key.length;
        NSRange rest = NSMakeRange(from, text.length - from);
        NSRange close = [text rangeOfString:@"]" options:0 range:rest];
        NSUInteger end = (close.location == NSNotFound) ? text.length : close.location;
        NSRange arrRange = NSMakeRange(from, end - from);
        if ([text rangeOfString:@"\"Instrument\"" options:0 range:arrRange].location != NSNotFound)
            return YES;
        search = NSMakeRange(end, text.length - end);
    }
    return NO;
}

void objScanPlugins(juce::KnownPluginList& kl) {
    // ── AU : énumération via CoreAudio sans instanciation ─────────────────
    // AudioComponentFindNext + GetDescription + CopyName ne créent jamais
    // d'instance AU → aucun risque de crash AudioComponentInstanceDispose.
    {
        // Convertit un OSType en chaîne 4 caractères (format JUCE)
        auto fourCC = [](OSType t) -> juce::String {
            char s[5] = {
                (char)((t >> 24) & 0xFF), (char)((t >> 16) & 0xFF),
                (char)((t >>  8) & 0xFF), (char)(t & 0xFF), '\0'
            };
            return juce::String(s);
        };

        AudioComponentDescription search = {};  // zéro = wildcard tous types
        AudioComponent comp = nullptr;
        while ((comp = AudioComponentFindNext(comp, &search)) != nullptr) {
            AudioComponentDescription cd;
            if (AudioComponentGetDescription(comp, &cd) != noErr) continue;

            // Ne garder que les types pertinents pour une DAW
            OSType t = cd.componentType;
            if (t != kAudioUnitType_Effect       &&
                t != kAudioUnitType_MusicEffect   &&
                t != kAudioUnitType_MusicDevice   &&
                t != kAudioUnitType_MIDIProcessor) continue;

            CFStringRef nameRef = nullptr;
            if (AudioComponentCopyName(comp, &nameRef) != noErr) continue;
            NSString* fullName = (__bridge_transfer NSString*)nameRef;

            // Format standard CoreAudio : "Fabricant: NomPlugin"
            NSArray<NSString*>* parts = [fullName componentsSeparatedByString:@": "];
            NSString* manufacturer = (parts.count >= 2) ? parts[0] : @"";
            NSString* name        = (parts.count >= 2) ? parts[1] : fullName;

            // fileOrIdentifier au format JUCE AudioUnit : "xxxx,yyyy,zzzz"
            juce::String identifier = fourCC(cd.componentType)         + ","
                                    + fourCC(cd.componentSubType)      + ","
                                    + fourCC(cd.componentManufacturer);

            juce::PluginDescription pd;
            pd.name             = juce::String::fromUTF8([name UTF8String]);
            pd.pluginFormatName = "AudioUnit";
            pd.fileOrIdentifier = identifier;
            pd.manufacturerName = juce::String::fromUTF8([manufacturer UTF8String]);
            pd.numInputChannels  = 2;
            pd.numOutputChannels = 2;
            pd.isInstrument      = (t == kAudioUnitType_MusicDevice);
            pd.uniqueId          = (int)(cd.componentSubType ^ cd.componentManufacturer);
            kl.addType(pd);
            NSLog(@"[OBJ] AU trouvé: %@ / %@", name, manufacturer);
        }
    }

    // ── VST3 : lecture Info.plist — le binaire n'est jamais chargé ────────
    NSArray<NSString*>* vst3Dirs = @[
        @"/Library/Audio/Plug-Ins/VST3",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Plug-Ins/VST3"]
    ];
    NSFileManager* fm = [NSFileManager defaultManager];
    for (NSString* baseDir in vst3Dirs) {
        NSDirectoryEnumerator* enumerator =
            [fm enumeratorAtURL:[NSURL fileURLWithPath:baseDir]
            includingPropertiesForKeys:@[NSURLIsDirectoryKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles
            errorHandler:nil];
        for (NSURL* url in enumerator) {
            if (![url.pathExtension isEqualToString:@"vst3"]) continue;
            [enumerator skipDescendants];
            NSURL* plistURL = [url URLByAppendingPathComponent:@"Contents/Info.plist"];
            NSDictionary* plist = [NSDictionary dictionaryWithContentsOfURL:plistURL];
            NSString* bundleName = plist[@"CFBundleName"]
                ?: url.URLByDeletingPathExtension.lastPathComponent;
            NSString* bundleID = plist[@"CFBundleIdentifier"] ?: @"";
            juce::PluginDescription pd;
            pd.name             = juce::String::fromUTF8([bundleName UTF8String]);
            pd.pluginFormatName = "VST3";
            pd.fileOrIdentifier = juce::String::fromUTF8([url.path UTF8String]);
            pd.manufacturerName = juce::String::fromUTF8([bundleID UTF8String]);
            pd.numInputChannels  = 2;
            pd.numOutputChannels = 2;
            pd.isInstrument      = objVST3IsInstrument(url);
            // uniqueId dérivé du chemin pour distinguer les sub-plugins
            pd.uniqueId = (int)juce::String::fromUTF8([url.path UTF8String]).hashCode();
            kl.addType(pd);
            NSLog(@"[OBJ] VST3 trouvé: %@ (%@)%@", bundleName, url.lastPathComponent,
                  pd.isInstrument ? @" [instrument]" : @"");
        }
    }
}

- (void)scanPluginsWithCompletion:(void(^)(NSArray<NSDictionary*>*))completion {
    auto& kl = _engine->getPluginManager().knownPluginList;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        objScanPlugins(kl);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self savePluginCache];
            completion([self availablePlugins]);
        });
    });
}

- (NSString* _Nullable)addPlugin:(NSDictionary*)pluginInfo toObjectID:(NSString*)uuid {
    return [self addPlugin:pluginInfo toObjectID:uuid stateXML:nil];
}

- (NSString* _Nullable)addPlugin:(NSDictionary*)pluginInfo
                      toObjectID:(NSString*)uuid
                        stateXML:(NSString* _Nullable)stateXML {
    if (!_edit) return nil;
    std::string key([uuid UTF8String]);

    // PluginList unifiée sur la track de l'objet (clip → track dédiée, groupe → FolderTrack,
    // aux → AudioTrack). Voir -userPluginListForKey:.
    te::PluginList* pluginListPtr = [self userPluginListForKey:key];
    if (!pluginListPtr) {
        NSLog(@"[OBJ] addPlugin: objet '%@' introuvable", uuid);
        return nil;
    }
    te::PluginList* clipPlugins = pluginListPtr;

    NSString* pluginKey  = pluginInfo[@"pluginKey"];
    NSString* identifier = pluginInfo[@"identifier"];
    NSString* format     = pluginInfo[@"format"];
    NSString* pluginName = pluginInfo[@"name"] ?: @"?";
    if (!pluginKey || !identifier || !format) return nil;
    OBJ_DIAG_PLUG(@"pont : création « %@ » format=%@ chemin=%@ clé=%.8s état=%@",
                  pluginName, format, identifier, pluginKey.UTF8String,
                  stateXML.length > 0 ? @"restauré" : @"défaut");

    te::Plugin::Ptr ptr = nullptr;

    juce::String fmtStr(juce::String::fromUTF8([format UTF8String]));
    juce::String idStr(juce::String::fromUTF8([identifier UTF8String]));

    // ── Restauration directe depuis l'état sauvé (round-trip Tracktion) ──
    // Le ValueTree sauvé encode déjà la description résolue + les params/state,
    // donc on l'insère tel quel plutôt que de re-résoudre la PluginDescription.
    if (stateXML.length > 0) {
        if (auto xml = juce::parseXML(juce::String::fromUTF8([stateXML UTF8String]))) {
            juce::ValueTree savedTree = juce::ValueTree::fromXml(*xml);
            if (savedTree.isValid() && savedTree.hasType(juce::Identifier("PLUGIN"))) {
                const int at = [self userInsertIndexForKey:key in:*clipPlugins];
                // CONSIGNE, comme pour l'instrument : un FX qui vient d'être retiré à l'identique
                // se reprend vivant. Un aller-retour de chaîne recharge sinon chaque AU user.
                if (auto parked = [self takeParkedPluginMatching:savedTree]) {
                    ptr = clipPlugins->insertPlugin(parked->state, at);
                    if (ptr) {
                        [self reassertWantedState:savedTree onTakenPlugin:ptr];
                        NSLog(@"[PERF] plugin « %@ » repris de la consigne (aucun chargement)",
                              pluginName);
                    }
                }
                if (!ptr) {
                    [self freshenItemIDsInTree:savedTree];   // sinon on vole son id à l'instance source
                    ptr = clipPlugins->insertPlugin(savedTree, at);
                    NSLog(@"[OBJ] addPlugin: restauration état sauvé '%@' → %@",
                          pluginName, ptr ? @"OK" : @"ECHEC (fallback création standard)");
                }
            }
        }
    }

    if (!ptr) {
    NSLog(@"[OBJ] addPlugin: tentative ajout '%@' [%@] identifiant='%@'",
          pluginName, format, identifier);

    // Pour les plugins à chemin fichier (VST3), vérifier l'existence avant toute tentative
    if ([format isEqualToString:@"VST3"]) {
        BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:identifier];
        if (!exists) {
            NSLog(@"[OBJ] addPlugin: bundle introuvable — purge du cache UserDefaults : %@", identifier);
            // Retirer toutes les entrées pointant vers ce chemin disparu
            auto& kl = _engine->getPluginManager().knownPluginList;
            juce::String idStr(juce::String::fromUTF8([identifier UTF8String]));
            juce::Array<juce::PluginDescription*> toRemove;
            for (int i = 0; i < kl.getNumTypes(); i++) {
                auto* d = kl.getType(i);
                if (d && d->fileOrIdentifier == idStr)
                    toRemove.add(d);
            }
            for (auto* d : toRemove) kl.removeType(*d);
            if (!toRemove.isEmpty()) [self savePluginCache];
            return nil;
        }
    }

    if ([format isEqualToString:@"TracktionInternal"]) {
        juce::ValueTree pt("PLUGIN");
        pt.setProperty("type", idStr, nullptr);
        ptr = clipPlugins->insertPlugin(pt, [self userInsertIndexForKey:key in:*clipPlugins]);
        NSLog(@"[OBJ] addPlugin: built-in %@ → %@", pluginName, ptr ? @"OK" : @"ECHEC");

    } else {
        // ── Étape 1 : cherche dans knownPluginList (cache scan) ──
        auto& kl = _engine->getPluginManager().knownPluginList;
        NSLog(@"[OBJ] addPlugin: knownPluginList contient %d entrées", kl.getNumTypes());

        juce::PluginDescription foundDesc;
        bool found = false;
        for (int i = 0; i < kl.getNumTypes(); i++) {
            auto* d = kl.getType(i);
            if (!d || d->pluginFormatName != fmtStr) continue;
            // Match on exact identifier, or on the 4-char code part after the last ':' or '/'
            // so that "aumf,FQ3p,FabF" matches "AudioUnit:aufx/FQ3p,FabF" and vice-versa.
            bool match = (d->fileOrIdentifier == idStr);
            if (!match && fmtStr == "AudioUnit") {
                juce::String bare = d->fileOrIdentifier.fromLastOccurrenceOf(":", false, false)
                                                       .fromLastOccurrenceOf("/", false, false);
                juce::String queryBare = idStr.fromLastOccurrenceOf(":", false, false)
                                              .fromLastOccurrenceOf("/", false, false);
                match = (bare == queryBare && !bare.isEmpty());
            }
            if (match) {
                foundDesc = *d;
                found = true;
                NSLog(@"[OBJ] addPlugin: description trouvée dans cache — name='%s' uid=%d id='%s'",
                      d->name.toRawUTF8(), d->uniqueId, d->fileOrIdentifier.toRawUTF8());
                break;
            }
        }

        // ── Étape 2 : obtenir la vraie PluginDescription via findAllTypesForFile ──
        //
        // Toujours nécessaire pour AU et VST3 :
        // • Notre scan AU calcule uid = subType ^ manufacturer ≠ uid JUCE réel.
        // • Notre scan VST3 calcule uid = hashCode(path) ≠ hash(classCID) attendu par
        //   findClassMatchingDescription → VST3ModuleHandle::create retourne invalide.
        // findAllTypesForFile AU = requête CoreAudio (pas de binaire). VST3 = chargement
        // binaire unique, acceptable lors d'un addPlugin ponctuel.
        bool needsRealDesc = [format isEqualToString:@"AudioUnit"] ||
                              [format isEqualToString:@"VST3"];
        if (needsRealDesc) {
            auto& fmgr = _engine->getPluginManager().pluginFormatManager;
            for (int fi = 0; fi < fmgr.getNumFormats(); fi++) {
                auto* fmt = fmgr.getFormat(fi);
                if (!fmt || fmt->getName() != fmtStr) continue;

                // AU: JUCE's findAllTypesForFile requires "AudioUnit:" prefix.
                juce::String searchId = (fmtStr == "AudioUnit" && !idStr.startsWith("AudioUnit:"))
                                        ? "AudioUnit:" + idStr : idStr;
                NSLog(@"[OBJ] addPlugin: findAllTypesForFile('%s')", searchId.toRawUTF8());
                juce::OwnedArray<juce::PluginDescription> realTypes;
                fmt->findAllTypesForFile(realTypes, searchId);
                NSLog(@"[OBJ] addPlugin: findAllTypesForFile → %d type(s)", realTypes.size());

                if (!realTypes.isEmpty()) {
                    // For shell VST3 with multiple sub-plugins, match by name.
                    foundDesc = *realTypes[0];
                    juce::String targetName(juce::String::fromUTF8([pluginName UTF8String]));
                    for (auto* rd : realTypes) {
                        if (rd->name == targetName) { foundDesc = *rd; break; }
                    }
                    NSLog(@"[OBJ] addPlugin: vrai uid=%d name='%s' id='%s'",
                          foundDesc.uniqueId, foundDesc.name.toRawUTF8(),
                          foundDesc.fileOrIdentifier.toRawUTF8());
                    kl.addType(foundDesc);
                    [self savePluginCache];
                    found = true;
                } else if (fmtStr == "AudioUnit" && objAUv3Description(idStr, foundDesc)) {
                    // AUv3 : JUCE ne rend rien sur ce thread (@see objAUv3Description).
                    NSLog(@"[OBJ] addPlugin: AUv3 — description bâtie id='%s'",
                          foundDesc.fileOrIdentifier.toRawUTF8());
                    OBJ_DIAG_PLUG(@"pont : AUv3 « %@ » → %s", pluginName,
                                  foundDesc.fileOrIdentifier.toRawUTF8());
                    kl.addType(foundDesc);
                    [self savePluginCache];
                    found = true;
                }
                break;
            }
        }

        // ── Étape 3 : fallback ultime si toujours rien ──
        if (!found || foundDesc.fileOrIdentifier.isEmpty()) {
            NSLog(@"[OBJ] addPlugin: '%@' — fallback description minimale", pluginName);
            foundDesc.name             = juce::String::fromUTF8([pluginName UTF8String]);
            foundDesc.pluginFormatName = fmtStr;
            foundDesc.fileOrIdentifier = idStr;
            foundDesc.uniqueId         = 0;
            foundDesc.numInputChannels  = 2;
            foundDesc.numOutputChannels = 2;
        }

        auto tree = te::ExternalPlugin::create(*_engine, foundDesc);
        ptr = clipPlugins->insertPlugin(tree, [self userInsertIndexForKey:key in:*clipPlugins]);
        NSLog(@"[OBJ] addPlugin: insertPlugin → %@", ptr ? @"entrée créée" : @"ECHEC");
    }
    }  // fin if (!ptr) — création standard

    if (!ptr) {
        NSLog(@"[OBJ] addPlugin: ECHEC FINAL pour '%@' [%@]", pluginName, format);
        OBJ_DIAG_PLUG(@"pont : ÉCHEC création « %@ » [%@]", pluginName, format);
        return nil;
    }

    std::string pk([pluginKey UTF8String]);
    _pluginMap[pk] = ptr;
    [self attachProbeIfWanted:pk plugin:ptr];

    // Log état initial — l'instance se charge souvent en asynchrone
    auto* ext = dynamic_cast<te::ExternalPlugin*>(ptr.get());
    if (ext) {
        bool instanceReady = (ext->getAudioPluginInstance() != nullptr);
        juce::String err   = ext->getLoadError();
        NSLog(@"[OBJ] addPlugin OK: '%@' — instance=%s loadError='%s'",
              pluginName,
              instanceReady ? "prête" : "en cours",
              err.toRawUTF8());
        OBJ_DIAG_PLUG(@"pont : « %@ » inséré, instance=%s loadError='%s'", pluginName,
                      instanceReady ? "prête" : "en cours (asynchrone)", err.toRawUTF8());
        if (!instanceReady) {
            NSLog(@"[OBJ] addPlugin: chargement asynchrone en cours (normal pour VST3/AU)");
        }
    } else {
        NSLog(@"[OBJ] addPlugin OK: '%@' (built-in, instance synchrone)", pluginName);
    }
    return pluginKey;
}

- (NSArray<NSDictionary*>*)getPluginParams:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return @[];

    NSMutableArray* result = [NSMutableArray array];
    for (auto* param : it->second->getAutomatableParameters()) {  // NOLINT — copy intentional
        if (!param) continue;
        auto range = param->getValueRange();
        juce::String valStr = param->getCurrentValueAsString();
        [result addObject:@{
            @"name":          [NSString stringWithUTF8String:param->paramName.toRawUTF8()],
            @"paramID":       [NSString stringWithUTF8String:param->paramID.toRawUTF8()],
            @"value":         @(param->getCurrentValue()),
            @"curvePoints":   @(param->getCurve().getNumPoints()),   // what the ENGINE plays, model or not
            @"minValue":      @(range.getStart()),
            @"maxValue":      @(range.getEnd()),
            @"valueAsString": [NSString stringWithUTF8String:valStr.toRawUTF8()]
        }];
    }
    return result;
}

- (void)setPluginParam:(NSString*)pluginKey index:(int)index value:(float)value {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;

    const auto params = it->second->getAutomatableParameters();
    if (index >= 0 && index < params.size()) {
        // Une main : l'état qu'une ré-affirmation de changement de largeur attend encore est périmé.
        for (auto& pending : _pendingStateReasserts)
            if (pending.plugin == it->second && pending.touched) *pending.touched = true;
        // Une écriture de l'HÔTE (inspecteur, éditeur intégré, API) : c'est une main, le mirror
        // d'un groupe lié la rediffuse (@see -linkChangeIsUserOriginated:). La notification arrive
        // de façon asynchrone, d'où une fenêtre et pas un drapeau.
        if (_linkGroup.count(pk))
            _linkHostWriteUntil[pk] = juce::Time::getMillisecondCounterHiRes() + kObjLinkHostWriteMs;
        params[index]->setParameter(value, juce::sendNotification);
    }
}

- (float)pluginParamValue:(NSString*)pluginKey index:(int)index {
    if (!pluginKey || index < 0) return NAN;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end() || !it->second) return NAN;
    // Par valeur, comme partout : le tableau est une copie, jamais une référence sur l'état interne du plugin.
    const auto params = it->second->getAutomatableParameters();
    if (index >= (int) params.size() || params[(size_t) index] == nullptr) return NAN;
    return params[(size_t) index]->getCurrentValue();
}

// Retire les courbes d'automation d'un arbre de plugin — sur une COPIE, jamais sur l'arbre vivant.
// @see -getPluginStateXML:, qui dit pourquoi.
static void objStripAutomationCurves(juce::ValueTree& tree) {
    for (int i = tree.getNumChildren(); --i >= 0;) {
        juce::ValueTree child = tree.getChild(i);
        if (child.hasType(te::IDs::AUTOMATIONCURVE))
            tree.removeChild(i, nullptr);
        else
            objStripAutomationCurves(child);
    }
}

// The audio bridge's marks on a plugin — its sidechain source, the wires laid for it, its rank, and
// the compressor's trigger flag — are the ENGINE's, written by -setSidechainForPlugin:. The model is
// the sole authority on routes (ObjectPlugin.sidechain), so none of it may travel in the state the
// model keeps: it would make the undo snapshot compare differently across a route change and rebuild
// the object (and reload its AU). Strips a COPY, like objStripAutomationCurves.
static void objStripBridgeState(juce::ValueTree& tree) {
    tree.removeProperty(te::IDs::sidechainSourceID, nullptr);
    tree.removeProperty(te::objbridge_ids::rank, nullptr);
    if (auto wires = tree.getChildWithName(te::IDs::SIDECHAINCONNECTIONS); wires.isValid())
        tree.removeChild(wires, nullptr);
    if (tree[te::IDs::type].toString() == te::CompressorPlugin::xmlTypeName)
        tree.removeProperty(te::IDs::sidechainTrigger, nullptr);
}

// MARK: - A plugin's own programs (its factory presets)

// The external instance behind a key, loaded — nil for a built-in, an unknown key, or an instance
// still loading.
- (juce::AudioPluginInstance*)loadedExternalInstance:(NSString*)pluginKey {
    if (!pluginKey) return nullptr;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end() || !it->second) return nullptr;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    return ext ? ext->getAudioPluginInstance() : nullptr;
}

- (NSArray<NSString*>*)pluginProgramNames:(NSString*)pluginKey {
    NSMutableArray<NSString*>* out = [NSMutableArray array];
    auto* pi = [self loadedExternalInstance:pluginKey];
    if (!pi) return out;
    const int n = pi->getNumPrograms();
    // A plugin with no programs answers ONE nameless program (JUCE's convention): that is no list.
    if (n <= 1 && pi->getProgramName(0).trim().isEmpty()) return out;
    for (int i = 0; i < n; ++i) {
        juce::String name = pi->getProgramName(i);   // local nommé → toRawUTF8 sûr
        if (name.trim().isEmpty()) name = juce::String(i + 1);
        [out addObject:[NSString stringWithUTF8String:name.toRawUTF8()]];
    }
    return out;
}

- (int)pluginCurrentProgram:(NSString*)pluginKey {
    auto* pi = [self loadedExternalInstance:pluginKey];
    return pi ? pi->getCurrentProgram() : -1;
}

- (BOOL)setPluginProgram:(NSString*)pluginKey index:(int)index {
    auto* pi = [self loadedExternalInstance:pluginKey];
    if (!pi || index < 0 || index >= pi->getNumPrograms()) return NO;
    pi->setCurrentProgram(index);
    [self touchStateCacheForKey:pluginKey];
    // The instance's tree catches up with the chunk the program laid (a save or an undo point
    // taken next reads the tree through getPluginStateXML:, which flushes anyway).
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it != _pluginMap.end() && it->second && objCanFlushPluginState(*it->second))
        it->second->flushPluginStateToValueTree();
    return YES;
}

// MARK: Trims and gain match around a plugin (engine patch 0045, @see OBJPluginProbe.h)

static float objDbToLinear(double db) { return (float) std::pow(10.0, db / 20.0); }

- (std::shared_ptr<OBJProbeState>)probeStateForKey:(const std::string&)key create:(BOOL)create {
    auto it = _probeStates.find(key);
    if (it != _probeStates.end()) return it->second;
    if (!create) return nullptr;
    auto st = std::make_shared<OBJProbeState>();
    _probeStates[key] = st;
    return st;
}

// A probe is installed ONCE on an instance (the patch refuses a second one). Only when the key has a
// state — trims set or a measurement asked for —: a plugin nobody trims carries nothing.
- (void)attachProbeIfWanted:(const std::string&)key plugin:(const te::Plugin::Ptr&)plugin {
    if (!plugin) return;
    // An instance that ALREADY carries a probe may carry another key's: one taken back from the parking
    // under a new plugin (the match is by state, not by key). It must follow THIS key — neutral when this
    // key was never trimmed — or the previous plugin's trims go on applying here and this one's never do
    // (bug found 2026-12-12 while chasing « mono chain fed stereo »).
    if (auto* existing = dynamic_cast<OBJPluginProbe*>(plugin->objGetProbe())) {
        auto st = [self probeStateForKey:key create:YES];
        if (existing->stateForMainThread() != st.get()) {
            NSLog(@"[OBJ] sonde : instance reprise sous la clé %.8s — elle suit désormais ses trims", key.c_str());
            existing->retarget(st);
        }
        return;
    }
    auto st = [self probeStateForKey:key create:NO];
    if (!st) return;
    plugin->objInstallProbe(std::make_unique<OBJPluginProbe>(st, true));
}

- (void)attachProbeForKey:(const std::string&)key {
    auto it = _pluginMap.find(key);
    if (it != _pluginMap.end()) [self attachProbeIfWanted:key plugin:it->second];
}

- (void)setPluginTrims:(NSString*)pluginKey inputDb:(double)inputDb outputDb:(double)outputDb
        compensationDb:(double)compensationDb {
    if (!pluginKey) return;
    const std::string key([pluginKey UTF8String]);
    const bool neutral = inputDb == 0.0 && outputDb == 0.0 && compensationDb == 0.0;
    auto st = [self probeStateForKey:key create:!neutral];
    if (!st) return;                      // neutral and never trimmed: nothing to carry
    st->inGain.store(objDbToLinear(inputDb));
    st->outGain.store(objDbToLinear(outputDb));
    st->compGain.store(objDbToLinear(compensationDb));
    [self attachProbeForKey:key];
}

- (void)setPluginLoudnessMeasuring:(NSString*)pluginKey enabled:(BOOL)enabled {
    if (!pluginKey) return;
    const std::string key([pluginKey UTF8String]);
    auto st = [self probeStateForKey:key create:enabled];
    if (!st) return;
    if (enabled && !st->measuring.load()) st->resetGeneration.fetch_add(1);
    st->measuring.store(enabled);
    if (enabled) [self attachProbeForKey:key];
}

- (BOOL)refreshProbeBypass:(NSString*)pluginKey {
    if (!pluginKey) return NO;
    auto* pi = [self loadedExternalInstance:pluginKey];
    auto* bp = pi ? pi->getBypassParameter() : nullptr;
    const bool bypassed = bp != nullptr && bp->getValue() >= 0.5f;
    if (auto st = [self probeStateForKey:std::string([pluginKey UTF8String]) create:NO])
        st->pluginBypassed.store(bypassed, std::memory_order_relaxed);
    return bypassed ? YES : NO;
}

// The K-weighted loudness of the last `seconds` of measurement: what entered the plugin (before its
// input trim) and what left it (after its output trim, before the compensation), over the sub-blocks whose INPUT is above the
// absolute gate of BS.1770 (−70 LUFS) — silence says nothing about a gain. nil = nothing measured.
- (void)setPluginInputWatch:(NSString*)pluginKey enabled:(BOOL)enabled {
    if (!pluginKey) return;
    const std::string key([pluginKey UTF8String]);
    auto st = [self probeStateForKey:key create:enabled];
    if (!st) return;
    if (enabled) st->resetInputWatch();
    st->watchingInput.store(enabled);
    if (enabled) [self attachProbeForKey:key];
}

- (NSDictionary<NSString*, NSNumber*>* _Nullable)pluginInputWatchReading:(NSString*)pluginKey {
    if (!pluginKey) return nil;
    auto st = [self probeStateForKey:std::string([pluginKey UTF8String]) create:NO];
    if (!st) return nil;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    return @{ @"blocks": @(st->watchBlocks.load()),
              @"channels_min": @(st->watchChannelsMin.load()), @"channels_max": @(st->watchChannelsMax.load()),
              @"peak_l": @(st->watchPeakL.load()), @"peak_r": @(st->watchPeakR.load()),
              @"max_diff": @(st->watchMaxDiff.load()),
              @"probe_installed": @(it != _pluginMap.end() && it->second && it->second->objGetProbe() != nullptr) };
}

- (NSDictionary<NSString*, NSNumber*>* _Nullable)pluginLoudnessReading:(NSString*)pluginKey seconds:(double)seconds {
    if (!pluginKey) return nil;
    auto st = [self probeStateForKey:std::string([pluginKey UTF8String]) create:NO];
    if (!st) return nil;
    const uint64_t written = st->written.load(std::memory_order_acquire);
    const int want = std::clamp((int) std::lround(seconds / OBJLOUD_SUBBLOCK_SECONDS), 1, OBJProbeState::ringSize - 8);
    const uint64_t first = written > (uint64_t) want ? written - (uint64_t) want : 0;
    const double gate = std::pow(10.0, (-70.0 + 0.691) / 10.0);
    double sumIn = 0, sumOut = 0; int kept = 0;
    for (uint64_t i = first; i < written; ++i) {
        const int slot = (int) (i % OBJProbeState::ringSize);
        const double ei = st->energyIn[slot].load(std::memory_order_relaxed);
        const double eo = st->energyOut[slot].load(std::memory_order_relaxed);
        if (ei <= gate) continue;
        sumIn += ei; sumOut += eo; ++kept;
    }
    return @{ @"blocks": @(kept),
              @"total": @((long long) written),
              @"input_lufs":  kept > 0 ? @(objloud_lufs(sumIn / kept))  : @(-INFINITY),
              @"output_lufs": kept > 0 ? @(objloud_lufs(sumOut / kept)) : @(-INFINITY) };
}

// A render clone recreates its plugins from the tree: they carry no probe. Each one whose live twin
// (same EditItemID) has trims gets a probe on a COPY of the gains, which measures nothing.
// Two steps, because an export reads the live graph at the FREEZE and installs on a clone much later:
// -liveTrimTable (the only reader of `_probeStates` / `_pluginMap`) and -installTrimProbes:onClone:.
- (std::map<te::EditItemID, OBJTrimGains>)liveTrimTable {
    std::map<te::EditItemID, OBJTrimGains> table;
    for (auto& [key, st] : _probeStates) {
        if (!st || st->isNeutral()) continue;
        auto it = _pluginMap.find(key);
        if (it == _pluginMap.end() || !it->second) continue;
        table[it->second->itemID] = OBJTrimGains{ st->inGain.load(), st->outGain.load(), st->compGain.load() };
    }
    return table;
}

- (void)installTrimProbes:(const std::map<te::EditItemID, OBJTrimGains>&)table onClone:(te::Edit&)clone {
    if (table.empty()) return;
    int installed = 0;
    for (auto* p : objAllPluginsDeep(clone)) {
        if (!p || p->objGetProbe() != nullptr) continue;
        auto w = table.find(p->itemID);
        if (w == table.end()) continue;
        auto copy = std::make_shared<OBJProbeState>();
        copy->inGain.store(w->second.inGain);
        copy->outGain.store(w->second.outGain);
        copy->compGain.store(w->second.compGain);
        if (p->objInstallProbe(std::make_unique<OBJPluginProbe>(copy, false))) ++installed;
    }
    NSLog(@"[TRIM] rendu : %d plugin(s) avec trims sur le clone", installed);
}

// The bake's path: the live graph is read at the moment of the clone (its envelope reads the live twin).
- (void)installTrimProbesOnRenderClone:(te::Edit&)clone {
    [self installTrimProbes:[self liveTrimTable] onClone:clone];
}

// The same two steps for the sends' links. @see OBJSendLink
- (std::map<te::EditItemID, OBJSendLink>)liveSendTable {
    std::map<te::EditItemID, OBJSendLink> table;
    for (auto& [key, p] : _bridgeSendMap)
        if (auto* s = dynamic_cast<te::ObjBridgeSendPlugin*>(p.get()))
            table[s->itemID] = OBJSendLink{ s->isGated(), s->getEnvelopeSourceID() };
    return table;
}

- (void)installSendLinks:(const std::map<te::EditItemID, OBJSendLink>&)table onClone:(te::Edit&)clone {
    if (table.empty()) return;
    const auto all = objAllPluginsDeep(clone);
    std::map<te::EditItemID, te::ObjWindowFadePlugin*> windows;
    for (auto* p : all)
        if (auto* w = dynamic_cast<te::ObjWindowFadePlugin*>(p)) windows[w->itemID] = w;
    for (auto* p : all) {
        auto* s = dynamic_cast<te::ObjBridgeSendPlugin*>(p);
        if (!s) continue;
        auto it = table.find(s->itemID);
        if (it == table.end()) continue;
        s->setGated(it->second.gated);
        if (!it->second.envelope.isValid()) continue;
        if (auto w = windows.find(it->second.envelope); w != windows.end()) s->setEnvelopeSource(w->second);
        else NSLog(@"[SEND] render: a send's window-fade is missing from the clone, its fades are lost");
    }
}

- (NSString* _Nullable)getPluginStateXML:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return nil;

    // Pousse l'état courant (params built-in + chunk binaire externe) dans state — SAUF si le
    // plugin ne rend pas son état (AU pas encore initialisé) : Tracktion effacerait alors la
    // propriété `state`, et on renverrait un XML sans état qui écraserait le bon dans le modèle.
    // Dans ce cas on renvoie l'arbre tel quel : l'état déjà connu reste la meilleure réponse.
    const bool flushed = it->second && objCanFlushPluginState(*it->second);
    if (flushed)
        it->second->flushPluginStateToValueTree();

    // LES COURBES NE SORTENT PAS D'ICI. Une courbe de paramètre de plugin vit DANS l'arbre du
    // plugin : `AutomationCurve::checkParenthoodStatus` l'y accroche dès le premier point et l'en
    // détache au dernier retiré. Elle partait donc dans le `stateXML` que le modèle garde de
    // chaque plugin — alors que le modèle est la SEULE autorité sur les courbes (@see
    // EditViewModel+AutomationEngine : le moteur n'en porte qu'un reflet, repoussé en bloc).
    //
    // Ce que ça coûtait, et c'est la raison du retrait : l'instantané d'annulation compare les
    // objets champ à champ pour ne reconstruire que ceux qui diffèrent (@see
    // EditViewModel.isPatchable). Avec la courbe dans le `stateXML`, le moindre point posé,
    // déplacé ou supprimé sur un paramètre de plugin rendait l'objet NON RÉCUPÉRABLE : annuler ce
    // geste détruisait l'objet et rechargeait son plugin — 757 ms mesurées pour un UADx Anthem
    // Synth, à chaque ⌘Z, pour une courbe que `pushAutomation` repose de toute façon derrière
    // (`syncAdd` la repousse, `pushPatch` aussi).
    // Deux effets de bord, tous deux voulus : une courbe n'est plus écrite deux fois dans le
    // fichier de session, et un plugin copié n'emporte plus en douce une courbe que le modèle ne
    // voit pas (donc ne pourrait ni montrer ni effacer).
    juce::ValueTree tree = it->second->state.createCopy();
    objStripAutomationCurves(tree);
    objStripBridgeState(tree);
    juce::String xml = tree.toXmlString();  // local nommé → toRawUTF8 sûr

    // Toute lecture complète rafraîchit le cache de l'undo. Un état qui n'a pas pu être poussé
    // (AU pas encore initialisé) n'est PAS mis en cache : il sera relu au prochain instantané.
    if (flushed && !xml.isEmpty()) {
        auto& entry = _stateCache[pk];
        if (!entry || !entry->isFor(*it->second))
            entry = std::make_unique<OBJStateCacheEntry>(*it->second);
        entry->xml = xml;
        entry->dirty = false;   // après le flush, qui vient de marquer l'arbre
        if (_stateCache.size() > 2 * _pluginMap.size() + 64) [self pruneStateCache];
    } else {
        _stateCache.erase(pk);
    }

    if (xml.isEmpty()) return nil;
    return [NSString stringWithUTF8String:xml.toRawUTF8()];
}

- (NSString* _Nullable)getPluginStateXMLForUndo:(NSString*)pluginKey {
    if (_stateCacheDisabled) { ++_stateCacheMisses; return [self getPluginStateXML:pluginKey]; }
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end() || !it->second) return nil;
    auto ce = _stateCache.find(pk);
    const auto ed = _editorWindows.find(pk);
    const bool editorOpen = ed != _editorWindows.end() && ed->second != nullptr;
    if (ce != _stateCache.end() && ce->second && !ce->second->dirty && !editorOpen
        && ce->second->isFor(*it->second)) {
        ++_stateCacheHits;
        return [NSString stringWithUTF8String:ce->second->xml.toRawUTF8()];
    }
    ++_stateCacheMisses;
    return [self getPluginStateXML:pluginKey];
}

- (void)touchStateCache:(const te::Plugin*)plugin {
    if (!plugin) return;
    for (auto& kv : _stateCache)
        if (kv.second && kv.second->plugin == plugin) kv.second->dirty = true;
}

- (void)touchStateCacheForKey:(NSString*)pluginKey {
    auto ce = _stateCache.find(std::string([pluginKey UTF8String]));
    if (ce != _stateCache.end() && ce->second) ce->second->dirty = true;
}

- (void)pruneStateCache {
    for (auto ce = _stateCache.begin(); ce != _stateCache.end();) {
        auto it = _pluginMap.find(ce->first);
        const bool live = it != _pluginMap.end() && it->second && ce->second && ce->second->isFor(*it->second);
        ce = live ? std::next(ce) : _stateCache.erase(ce);
    }
}

- (void)resetStateCacheCounters { _stateCacheHits = 0; _stateCacheMisses = 0; }
- (int)stateCacheHits { return _stateCacheHits; }
- (int)stateCacheMisses { return _stateCacheMisses; }
- (BOOL)stateCacheEnabled { return !_stateCacheDisabled; }
- (void)setStateCacheEnabled:(BOOL)enabled {
    _stateCacheDisabled = !enabled;
    if (!enabled) _stateCache.clear();
}

// MARK: État des plugins externes — ré-affirmation différée
//
// Certains AudioUnits (Soundtoys : Devil-Loc…) REFUSENT `kAudioUnitProperty_ClassInfo` tant que
// l'unité n'a pas reçu `AudioUnitInitialize` (erreur -10867, en lecture comme en écriture). Or
// Tracktion restaure l'état d'un plugin dans `completePluginInstanceCreation`, donc AVANT
// `prepareToPlay` — le seul endroit où JUCE initialise l'AU. Le `setStateInformation` est alors un
// no-op SILENCIEUX (JUCE ignore le code de retour) et le plugin repart à ses réglages d'usine.
//
// Et le plugin n'est préparé qu'une fois le GRAPHE DE LECTURE alloué, ce qui n'arrivait qu'au
// premier play : un projet rouvert sans appuyer sur play gardait un Devil-Loc à zéro indéfiniment.
// (C'est le même verrou qui faisait planter son éditeur : son interface aussi présuppose une unité
// initialisée — clic sur un potard → déréférencement de NULL dans le plugin.)
//
// Corriger ça dans JUCE a été essayé et ANNULÉ. On reste donc côté objekat : on retient l'état
// voulu à la création, on force l'allocation du graphe, puis on relit l'état réel et on ré-applique
// UNE SEULE FOIS s'il diffère. Un plugin qui a correctement restauré sort de la file sans rien subir.

- (void)schedulePluginStateReassert:(te::Plugin::Ptr)plugin fromTree:(juce::ValueTree)tree {
    [self schedulePluginStateReassert:plugin fromTree:tree cancelOnUserEdit:NO];
}

- (void)schedulePluginStateReassert:(te::Plugin::Ptr)plugin fromTree:(juce::ValueTree)tree
                  cancelOnUserEdit:(BOOL)cancelOnUserEdit {
    if (!plugin) return;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(plugin.get());
    if (!ext) return;                                   // built-in Tracktion : jamais concerné

    juce::MemoryBlock desired = objDesiredStateFromTree(tree);
    if (desired.getSize() == 0) return;                 // plugin neuf : rien à restaurer

    juce::String name = ext->getName();                 // local nommé (getName renvoie par valeur)
    // Le DERNIER état voulu gagne : une ré-affirmation encore en attente pour la même instance (celle
    // du chargement, quand une réparation de FX link — F4 — ou une annulation suit de près) poserait
    // sinon l'ANCIEN état avant le nouveau, et sa baseline de synchro avec.
    _pendingStateReasserts.erase(std::remove_if(_pendingStateReasserts.begin(), _pendingStateReasserts.end(),
                                                [&](const OBJPendingStateReassert& r) { return r.plugin == plugin; }),
                                 _pendingStateReasserts.end());
    _pendingStateReasserts.push_back({ plugin, tree, std::move(desired), name, 0 });

    if (cancelOnUserEdit) {
        // Une MAIN, c'est : une écriture de l'hôte (-setPluginParam:, qui sert l'inspecteur, l'éditeur intégré
        // et l'API) ou la saisie d'un knob dans l'éditeur natif du plugin (début de geste, relayé par
        // Tracktion). Ce n'est PAS un changement de valeur vu sur le paramètre : un AU qui se ré-initialise
        // renormalise ses paramètres de lui-même (AULowpass : son Cutoff, 0,3158 → 0,2901 au premier bloc).
        auto touched = std::make_shared<bool>(false);
        _pendingStateReasserts.back().touched = touched;
        _pendingStateReasserts.back().touchMirror = std::make_shared<OBJParamMirror>(
            plugin, [](int, float) {}, [touched](int) { *touched = true; });
    }

    if (!_stateReassertTimer) {
        _stateReassertTimer = std::make_unique<OBJCallbackTimer>();
        __unsafe_unretained OBJEngineCore* rawSelf = self;  // self possède le timer → toujours vivant
        _stateReassertTimer->onTick = [rawSelf] { [rawSelf tickPluginStateReasserts]; };
    }
    if (!_stateReassertTimer->isTimerRunning())
        _stateReassertTimer->startTimer(kObjStateReassertIntervalMs);
}

- (void)tickPluginStateReasserts {
    // Pas pendant un chargement de projet : on attend -endBulkLoad. Les respirations du chargement
    // (EditViewModel+ProjectLoad) laissent tourner ce minuteur ENTRE deux instanciations, et
    // l'ensureContextAllocated ci-dessous préparait alors les plugins déjà créés en plein milieu du
    // chargement. Or UADx Opal ne s'instancie JAMAIS (boucle dans son propre code, thread principal
    // occupé à 100 %) quand un UADx PolyMAX est déjà préparé — reproduit hors chargement (PolyMAX,
    // play, puis Opal), y compris sur une version antérieure. PERREO WUB 3 restait donc bloqué
    // sur « UADx Opal ». Attendre la fin du chargement rétablit l'ordre d'avant les respirations :
    // tout est créé, PUIS tout est préparé. Les ticks ne sont pas décomptés pendant l'attente.
    if (_bulkLoadInhibitor) return;
    // Rien ne prépare les plugins tant que le graphe de lecture n'est pas alloué — et il ne l'est
    // qu'au premier play. Tant qu'on attend un état, on force l'allocation : c'est exactement ce
    // que fait `play`, sans démarrer le transport.
    if (!_pendingStateReasserts.empty() && _edit && !_edit->getTransport().isPlayContextActive())
        _edit->getTransport().ensureContextAllocated();

    for (auto it = _pendingStateReasserts.begin(); it != _pendingStateReasserts.end(); ) {
        auto* ext = dynamic_cast<te::ExternalPlugin*>(it->plugin.get());
        if (!ext) { it = _pendingStateReasserts.erase(it); continue; }

        // Plugin retiré du rack entre-temps (deleteFromParent détache son state) : il ne sera
        // jamais préparé. On le lâche tout de suite — notre Ptr est sa dernière référence.
        if (!ext->state.getParent().isValid()) { it = _pendingStateReasserts.erase(it); continue; }

        // Une main a réglé un paramètre depuis le changement de largeur : l'état voulu (celui d'AVANT) est
        // périmé, le ré-appliquer écraserait ce réglage. On renonce — sans toucher à l'instance — et la
        // suite (baseline des groupes liés) est celle d'une ré-affirmation réglée.
        const bool editedByHand = it->touched && *it->touched;
        if (editedByHand)
            NSLog(@"[OBJ] état plugin : '%s' retouché depuis le changement de largeur — ré-affirmation abandonnée",
                  it->name.toRawUTF8());

        auto* pi = ext->getAudioPluginInstance();
        juce::MemoryBlock now;
        if (pi && !editedByHand) now = objReadInstanceState(*pi);

        // Pas d'instance (formats à chargement async) ou état illisible (= unité pas encore
        // initialisée, exactement le symptôme qui nous intéresse) : on repassera.
        if (!editedByHand && (!pi || now.getSize() == 0)) {
            if (++it->ticks <= kObjStateReassertMaxTicks) { ++it; continue; }
            NSLog(@"[OBJ] état plugin : '%s' n'a jamais rendu son état — abandon",
                  it->name.toRawUTF8());
            OBJ_DIAG_PLUG(@"pont : « %s » n'a jamais rendu son état — abandon", it->name.toRawUTF8());
            it = _pendingStateReasserts.erase(it);
            continue;
        }

        if (!editedByHand && now != it->desired) {
            // La restauration de Tracktion n'a pas pris : on la refait maintenant que l'instance
            // est préparée. Une seule tentative, quel qu'en soit le résultat — pas de boucle qui
            // risquerait d'écraser un réglage fait entre-temps par l'utilisateur.
            ext->restorePluginStateFromValueTree(it->savedTree);
            [self touchStateCache:ext];
            juce::MemoryBlock after = objReadInstanceState(*pi);
            NSLog(@"[OBJ] état plugin ré-appliqué : %s → %s", it->name.toRawUTF8(),
                  (after == it->desired) ? "OK" : "toujours différent (état non bit-stable ?)");
            OBJ_DIAG_PLUG(@"pont : état de « %s » ré-appliqué → %s", it->name.toRawUTF8(),
                          (after == it->desired) ? "OK" : "toujours différent");
        }
        // L'état est posé : si cette instance appartient à un groupe lié, c'est maintenant que
        // son chunk devient la référence de la synchro d'état (avant, elle traversait ses
        // réglages d'usine et toute baseline lue alors aurait été fausse).
        te::Plugin::Ptr settled = it->plugin;
        it = _pendingStateReasserts.erase(it);
        if (!_linkGroup.empty())
            for (auto& kv : _pluginMap)
                if (kv.second == settled) {
                    // Écrase : une baseline lue avant la fin de la ré-affirmation est fausse.
                    _linkStateBaseline.erase(kv.first);
                    [self seedLinkStateBaseline:kv.first overwrite:NO];
                    break;
                }
    }
    if (_pendingStateReasserts.empty() && _stateReassertTimer)
        _stateReassertTimer->stopTimer();
}

#pragma mark - Consigne de plugins

// Met en consigne tous les plugins EXTERNES de la chaîne d'un objet, juste avant qu'il ne quitte
// le graphe. @see OBJParkedPlugin.
- (void)parkPluginsForObjectID:(NSString*)uuid {
    te::PluginList* pl = [self userPluginListForKey:std::string([uuid UTF8String])];
    if (!pl) return;
    for (auto* p : *pl)
        if (p) [self parkPlugin:*p];
}

- (void)parkPlugin:(te::Plugin&)plugin {
    auto* ext = dynamic_cast<te::ExternalPlugin*>(&plugin);
    if (!ext) return;   // un plugin interne se reconstruit pour rien du tout

    // On lit le chunk SUR L'ARBRE, sans flusher. Deux raisons, et la seconde est la vraie :
    //   • flusher coûterait un getStateInformation par plugin retiré ;
    //   • surtout, l'arbre porte le chunk que l'application a en modèle — c'est LUI qu'elle
    //     redemandera. Le relire sur l'instance donnerait un chunk qui, pour un AU dont l'état
    //     n'est pas bit-stable (UADx Opal, mesuré), ne coïnciderait avec rien.
    juce::MemoryBlock st = objDesiredStateFromTree(ext->state);
    if (st.getSize() == 0) return;   // sans état, rien à apparier

    [self sweepPluginParking];
    const bool held = !_parkingHoldTag.empty();
    _pluginParking.push_back({ te::Plugin::Ptr(ext), objPluginTreeTypeKey(ext->state),
                               std::move(st),
                               held ? std::numeric_limits<double>::infinity()
                                    : juce::Time::getMillisecondCounterHiRes() + kObjPluginParkingTtlMs,
                               _parkingHoldTag });

    if (!_pluginParkingTimer) {
        _pluginParkingTimer = std::make_unique<OBJCallbackTimer>();
        __unsafe_unretained OBJEngineCore* rawSelf = self;
        _pluginParkingTimer->onTick = [rawSelf] { [rawSelf sweepPluginParking]; };
    }
    if (!_pluginParkingTimer->isTimerRunning())
        _pluginParkingTimer->startTimer(kObjPluginParkingSweepMs);
}

// Reprend — et RETIRE de la consigne — un plugin de même modèle et de même état que l'arbre
// demandé. Nil si rien ne correspond : l'appelant charge alors normalement.
- (te::Plugin::Ptr)takeParkedPluginMatching:(const juce::ValueTree&)wantedTree {
    [self sweepPluginParking];
    const std::string typeKey = objPluginTreeTypeKey(wantedTree);
    const juce::MemoryBlock wanted = objDesiredStateFromTree(wantedTree);
    if (wanted.getSize() == 0) return nullptr;

    int sameTypeOtherState = 0;
    for (auto it = _pluginParking.begin(); it != _pluginParking.end(); ++it) {
        if (it->typeKey != typeKey) continue;
        if (it->state != wanted) { ++sameTypeOtherState; continue; }
        // The channel width is part of what is asked for, and it is NOT in the chunk: a parked
        // instance laid out otherwise (mono vs stereo, @see setChannelLayoutVariant:) would come back
        // in ITS width, and nothing downstream re-applies the layout of a taken instance. When the
        // wanted tree says a layout, the parked one must carry the same (an instance whose tree says
        // none is not taken either: a full load reads the layout from the tree, the safe way).
        //
        // BOTH ways (2026-12-12): a wanted tree with NO layout (a plugin whose default width was already the
        // one decided at its insertion — the common case, `setChannelVariant` writes nothing then — or a file
        // older than the width) takes only an instance with no layout either. It used to take ANY width: a
        // parked instance put in stereo came back under a mono plugin, and played stereo while the model,
        // the signal view and the file all said mono, for as long as the process lived.
        if (it->plugin->state.getProperty(te::IDs::layout) != wantedTree.getProperty(te::IDs::layout)) {
            ++sameTypeOtherState;
            continue;
        }
        te::Plugin::Ptr p = it->plugin;
        _pluginParking.erase(it);   // un exemplaire consigné ne sert qu'UNE fois
        // The match is on the CHUNK alone, and the instance's tree carries more than the chunk: what the
        // ENGINE laid on the previous plugin (2026-12-12). A fresh load reads the model's stateXML, which
        // never holds either (objStripBridgeState / objStripAutomationCurves); a taken instance must
        // arrive as bare, or it goes on doing for its new plugin what the model said for the old one:
        //   • its SIDECHAIN source and wires — a key from another object, heard as a signal of unknown
        //     origin; nothing clears it (the bridge sync forgets the old key, never sees the new one,
        //     and `compileRack` assumes « a recompiled AU is a new instance with its sidechain stripped »);
        //   • its AUTOMATION curves — pushAutomation only lays the curves the NEW plugin has.
        // The bridge sync and pushAutomation that follow every compile lay back what the model wants.
        [self clearSidechainOnPlugin:*p];
        auto params = p->getAutomatableParameters();   // par valeur (@see pièges JUCE)
        for (auto* ap : params)
            if (ap && ap->getCurve().getNumPoints() > 0) ap->getCurve().clear(nullptr);
        return p;
    }

    // Journalisé exprès : c'est LA mesure qui dira s'il faut aller plus loin. Un exemplaire du
    // bon modèle mais d'état différent pourrait être repris quand même, en lui ré-appliquant
    // l'état voulu — moins cher qu'un chargement, mais il faudrait alors recopier proprement le
    // reste de l'arbre (params, macro-paramètres, assignations de modifieurs), et ça ne se fait
    // pas à l'aveugle. Tant que ce compteur reste à zéro, la question ne se pose pas.
    if (sameTypeOtherState > 0)
        NSLog(@"[PERF] consigne : %d exemplaire(s) du bon modèle mais d'état différent — "
              @"chargement complet", sameTypeOtherState);
    return nullptr;
}

// Une instance reprise de la consigne est VIVANTE : son arbre porte le chunk d'il y a un instant
// (c'est ce qui l'a fait apparier), mais l'instance a pu bouger depuis — un réglage fait dans
// l'éditeur du plugin ne remonte dans l'arbre qu'à un flush, que la mise en consigne ne fait pas.
// Réinsérer l'instance telle quelle reprenait donc ces réglages d'AVANT au lieu de la consigne du
// modèle (un Pro-L laissé à +12 dB revenait à +12 dB). On ré-applique l'état demandé, comme
// `applyPluginStateXML:` : d'abord tout de suite, puis derrière la ré-affirmation (un AU pas
// encore initialisé refuse `setStateInformation` en silence). Rien à faire — et rien de coûteux —
// quand l'instance est déjà à l'état demandé (le cas ordinaire d'un aller-retour à l'identique).
- (void)reassertWantedState:(const juce::ValueTree&)wantedTree onTakenPlugin:(te::Plugin::Ptr)plugin {
    auto* ext = dynamic_cast<te::ExternalPlugin*>(plugin.get());
    if (!ext) return;
    const juce::MemoryBlock wanted = objDesiredStateFromTree(wantedTree);
    if (wanted.getSize() == 0) return;
    if (auto* pi = ext->getAudioPluginInstance())
        if (objReadInstanceState(*pi) == wanted) return;
    NSLog(@"[OBJ] consigne : instance reprise à un autre état que celui demandé — ré-application de '%s'",
          ext->getName().toRawUTF8());
    ext->restorePluginStateFromValueTree(wantedTree);
    [self touchStateCache:ext];
    [self schedulePluginStateReassert:plugin fromTree:wantedTree];
}

// ONGLETS INACTIFS. Quitter un onglet démonte son projet, donc ses plugins partent en consigne
// comme pour n'importe quel aller-retour — mais un retour sur l'onglet arrive bien après 20 s.
// Or ré-instancier les UADx dans la même session est lent, voire interminable : 37 à 97 s
// mesurées pour revenir sur PERREO WUB 3, 74 s pour WUB 3 → projet vide → WUB 3, y compris sur
// la version du 23/09 (le plugin attend UA Connect, qui gère ses licences). Tant que l'onglet
// existe, ses plugins restent donc vivants : hors du graphe, ils ne coûtent que de la mémoire,
// et le retour les reprend tous (0,6 s au lieu de ~10 s même quand UA répond bien).
- (void)beginHoldingParkedPluginsForTab:(NSString*)tag {
    _parkingHoldTag = tag ? std::string([tag UTF8String]) : std::string();
}

- (void)endHoldingParkedPlugins {
    _parkingHoldTag.clear();
}

// L'onglet est revenu au premier plan : ce qui n'a pas été repris (état changé entre-temps,
// plugin retiré du document) retrouve l'échéance ordinaire.
- (void)expireParkedPluginsForTab:(NSString*)tag {
    const std::string t([tag UTF8String]);
    const double deadline = juce::Time::getMillisecondCounterHiRes() + kObjPluginParkingTtlMs;
    for (auto& e : _pluginParking)
        if (e.holdTag == t) { e.holdTag.clear(); e.deadlineMs = deadline; }
}

// L'onglet est fermé : ses plugins n'ont plus de raison de vivre.
- (void)releaseParkedPluginsForTab:(NSString*)tag {
    const std::string t([tag UTF8String]);
    const size_t before = _pluginParking.size();
    _pluginParking.erase(std::remove_if(_pluginParking.begin(), _pluginParking.end(),
                                        [&t](const OBJParkedPlugin& e) { return e.holdTag == t; }),
                         _pluginParking.end());
    if (before != _pluginParking.size())
        NSLog(@"[OBJ] consigne : onglet fermé, %lu plugin(s) relâché(s)",
              (unsigned long)(before - _pluginParking.size()));
}

// Relâche les plugins dont le délai est passé. Lâcher le Ptr suffit : le PluginCache ramasse
// ceux que plus personne ne tient, et c'est là que l'instance AU se ferme réellement.
- (void)sweepPluginParking {
    const double now = juce::Time::getMillisecondCounterHiRes();
    const size_t before = _pluginParking.size();
    _pluginParking.erase(std::remove_if(_pluginParking.begin(), _pluginParking.end(),
                                        [now](const OBJParkedPlugin& e) {
                                            return e.plugin == nullptr || e.deadlineMs <= now;
                                        }),
                         _pluginParking.end());
    if (_pluginParking.empty() && _pluginParkingTimer && _pluginParkingTimer->isTimerRunning())
        _pluginParkingTimer->stopTimer();
    if (before != _pluginParking.size())
        NSLog(@"[OBJ] consigne : %lu plugin(s) relâché(s), %lu en attente",
              (unsigned long)(before - _pluginParking.size()), (unsigned long)_pluginParking.size());
}

- (void)forcePluginStatesForRenderClone:(te::Edit&)clone {
    auto& dm = _engine->getDeviceManager();
    const double sr = dm.getSampleRate() > 0 ? dm.getSampleRate() : 44100.0;
    const int    bs = dm.getBlockSize()  > 0 ? dm.getBlockSize()  : 512;

    int reasserted = 0;

    // Balayage PROFOND, comme le flush côté vivant : sans lui, l'AU d'un objet CONTENU dans le
    // groupe qu'on rend ne serait jamais ré-affirmé et cuirait à ses réglages d'usine.
    for (auto* p : objAllPluginsDeep(clone)) {
        auto* ext = dynamic_cast<te::ExternalPlugin*>(p);
        if (!ext) continue;
        juce::MemoryBlock desired = objDesiredStateFromTree(ext->state);
        if (desired.getSize() == 0) continue;

        auto* pi = ext->getAudioPluginInstance();
        if (!pi) continue;
        juce::MemoryBlock before = objReadInstanceState(*pi);
        if (before == desired) continue;   // déjà bon → on n'y touche pas

        // Certains AU ne rendent JAMAIS un état comparable au chunk sauvé (UADx Opal, mesuré) :
        // la comparaison ci-dessus les déclenche à chaque bake, pour 200 à 400 ms de
        // AudioUnitInitialize. On ne renonce pas sur cette seule présomption — on mesure : si la
        // ré-affirmation ne modifie EN RIEN l'état de l'instance, elle est inerte pour ce plugin
        // et on ne la retente plus. Une ré-affirmation qui produit un effet, elle, est toujours
        // faite. Même esprit que le « une seule tentative » du chemin live.
        const std::string key = objPluginTypeKey(*ext);
        if (_inertStateReasserts.count(key)) continue;

        // prepareToPlay force AudioUnitInitialize : l'unité accepte alors son état. Le renderer
        // rappellera prepareToPlay (releaseResources + init) — l'état survit à ce cycle.
        const double tP = juce::Time::getMillisecondCounterHiRes();
        pi->prepareToPlay(sr, bs);
        ext->restorePluginStateFromValueTree(ext->state);
        [self touchStateCache:ext];
        const juce::MemoryBlock after = objReadInstanceState(*pi);
        const double ms = juce::Time::getMillisecondCounterHiRes() - tP;
        ++reasserted;

        juce::String name = ext->getName();
        if (after == before) {
            _inertStateReasserts.insert(key);
            NSLog(@"[OBJ] rendu : ré-affirmation SANS EFFET sur %s (%.0f ms) — plus retentée "
                  @"pour ce plugin", name.toRawUTF8(), ms);
        } else {
            NSLog(@"[OBJ] rendu : état ré-appliqué sur le clone pour %s (%.0f ms)",
                  name.toRawUTF8(), ms);
        }
    }

    if (reasserted > 0)
        NSLog(@"[PERF] bake : %d AU ré-initialisé(s) sur le clone", reasserted);
}

// MARK: Écoute des params (objet consolidé ouvert)

- (void)beginConsolidateEditParamWatch:(NSArray<NSString*>*)objectKeys {
    _consolidateEditMirrors.clear();
    _consolidateEditProcWatchers.clear();
    _consolidateEditPlugins.clear();
    __unsafe_unretained OBJEngineCore* weakSelf = self;  // self possède les mirrors → toujours vivant
    for (NSString* k in objectKeys) {
        std::string key([k UTF8String]);
        te::PluginList* pl = [self userPluginListForKey:key];
        if (!pl) continue;
        for (auto* p : *pl) {
            if (!p) continue;
            // Plugins système : fader, fenêtre/fade et VU. Le VU change de valeur à chaque bloc
            // audio en lecture → l'inclure spammerait le preview en boucle.
            if (dynamic_cast<te::ObjGainPlugin*>(p)
                || dynamic_cast<te::ObjWindowFadePlugin*>(p)
                || dynamic_cast<te::LevelMeterPlugin*>(p))
                continue;
            te::Plugin::Ptr ptr(p);
            _consolidateEditPlugins.push_back(ptr);
            _consolidateEditMirrors.push_back(std::make_unique<OBJParamMirror>(ptr,
                [weakSelf](int, float) {
                    if (weakSelf->_onConsolidateEditParamChanged) weakSelf->_onConsolidateEditParamChanged();
                }));
            // Plugin externe : doubler d'un listener processor (capte la GUI native AU/VST).
            if (auto* ext = dynamic_cast<te::ExternalPlugin*>(p))
                if (auto* inst = ext->getAudioPluginInstance())
                    _consolidateEditProcWatchers.push_back(std::make_unique<OBJProcessorWatcher>(inst,
                        [weakSelf] {
                            if (weakSelf->_onConsolidateEditParamChanged) weakSelf->_onConsolidateEditParamChanged();
                        }));
        }
    }
    NSLog(@"[OBJ] beginConsolidateEditParamWatch : %lu plugin(s) surveillé(s), %lu externe(s)",
          (unsigned long)_consolidateEditPlugins.size(),
          (unsigned long)_consolidateEditProcWatchers.size());
}

- (void)endConsolidateEditParamWatch {
    _consolidateEditMirrors.clear();      // ~OBJParamMirror retire les listeners (params encore vivants)
    _consolidateEditProcWatchers.clear(); // ~OBJProcessorWatcher retire les listeners (processors vivants)
    _consolidateEditPlugins.clear();
}

- (void)flushConsolidateEditPluginStates {
    for (auto& p : _consolidateEditPlugins)
        if (p) p->flushPluginStateToValueTree();
}

// MARK: Dernier paramètre touché (éditeur ouvert)

// @see la déclaration dans OBJEngineCore.h pour le pourquoi de la portée.
- (void)beginPluginParamTouchWatch:(NSString*)pluginKey {
    if (!pluginKey) return;
    std::string pk([pluginKey UTF8String]);
    if (_paramTouchWatches.count(pk)) return;          // idempotent (ré-ouverture au premier plan)
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;                // instance pas (encore) créée

    // Ouvrir l'éditeur d'un membre lié : la référence de la synchro d'état est cet instant.
    [self seedLinkStateBaseline:pk overwrite:YES];

    __unsafe_unretained OBJEngineCore* weakSelf = self;  // self possède les watches → toujours vivant
    OBJTouchWatch w;
    w.plugin = it->second;
    w.mirror = std::make_unique<OBJParamMirror>(it->second,
        [weakSelf, pk](int index, float) { [weakSelf reportParamTouch:pk index:index]; },
        // La SAISIE compte autant que la modification : attraper un knob suffit à désigner le
        // paramètre, sans avoir à le dérégler d'abord pour qu'on le remarque.
        [weakSelf, pk](int index)         { [weakSelf reportParamTouch:pk index:index]; });
    _paramTouchWatches[pk] = std::move(w);
}

- (void)endPluginParamTouchWatch:(NSString*)pluginKey {
    if (!pluginKey) return;
    // ~OBJTouchWatch : ~OBJParamMirror retire les écouteurs (params encore vivants), puis la Ptr
    // est rendue — l'ordre de destruction des membres est l'inverse de leur déclaration.
    _paramTouchWatches.erase(std::string([pluginKey UTF8String]));
}

// Traduit un changement de valeur en « paramètre touché », ou l'écarte.
- (void)reportParamTouch:(const std::string&)pk index:(int)index {
    if (!_onPluginParamTouched) return;
    auto wit = _paramTouchWatches.find(pk);
    if (wit == _paramTouchWatches.end() || !wit->second.plugin) return;

    const auto params = wit->second.plugin->getAutomatableParameters();  // NOLINT — copy intentional
    if (index < 0 || index >= params.size() || !params[index]) return;
    te::AutomatableParameter* param = params[index];

    // Un paramètre DÉJÀ automatisé bouge tout seul en lecture : le signaler le remettrait en tête
    // à chaque bloc audio, pour proposer une ligne qu'il a déjà. On l'écarte à la source.
    if (param->getCurve().getNumPoints() > 0) return;

    // Valeur ramenée en 0…1 LINÉAIREMENT sur la plage annoncée — la convention du modèle
    // (@see ParamRef.valueRange), et celle que `getPluginParams:` emploie déjà pour ses
    // min/max. Passer par `getCurrentNormalisedValue` (qui suit le skew) donnerait un autre
    // chiffre que la dénormalisation faite côté Swift.
    const auto range = param->getValueRange();
    const float span = range.getLength();
    const float v01  = span > 0.0f
        ? juce::jlimit(0.0f, 1.0f, (param->getCurrentValue() - range.getStart()) / span)
        : 0.0f;

    const juce::String pid = param->paramID;   // local nommé → toRawUTF8 sûr
    NSString* nsKey = [NSString stringWithUTF8String:pk.c_str()];
    NSString* nsPID = [NSString stringWithUTF8String:pid.toRawUTF8()];
    _onPluginParamTouched(nsKey, nsPID, v01);
}

// MARK: LINK d'instances

- (std::unique_ptr<OBJParamMirror>)makeLinkMirrorForKey:(const std::string&)pk
                                                 plugin:(te::Plugin::Ptr)plugin {
    __unsafe_unretained OBJEngineCore* weakSelf = self;  // self possède _mirrors → toujours vivant
    std::string pkCopy = pk;
    return std::make_unique<OBJParamMirror>(plugin,
        [weakSelf, pkCopy](int index, float value) {
            [weakSelf propagateLinkedParamFromKey:pkCopy index:index value:value];
        },
        // Les gestes encadrent la synchro d'ÉTAT : un chunk lu main posée est un chunk en vol.
        [weakSelf, pkCopy](int) {
            auto& g = weakSelf->_linkStateGestureOpen[pkCopy];
            ++g.first;
            g.second = juce::Time::getMillisecondCounterHiRes();
        },
        [weakSelf, pkCopy](int) {
            [weakSelf linkedGestureEndedForKey:pkCopy];
        });
}

- (void)setPluginLinkGroup:(NSString*)pluginKey groupID:(NSString*)groupID {
    std::string pk([pluginKey UTF8String]);
    std::string gid([groupID UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;  // instance pas (encore) créée
    _linkGroup[pk] = gid;
    if (_mirrors.find(pk) == _mirrors.end())
        _mirrors[pk] = [self makeLinkMirrorForKey:pk plugin:it->second];
    // Le chunk d'aujourd'hui est la référence de la synchro d'état (sans effet tant que
    // l'instance n'est pas chargée ou que son état se pose : la baseline viendra plus tard).
    [self seedLinkStateBaseline:pk overwrite:NO];
    [self updateLinkStateTimer];
}

- (void)clearPluginLinkGroup:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    [self teardownPluginLink:pk];
}

// @see la déclaration (OBJEngineCore.h) pour le pourquoi de l'ordre copie-puis-armement.
- (void)relinkPluginAdoptingGroup:(NSString*)pluginKey groupID:(NSString*)groupID {
    std::string pk([pluginKey UTF8String]);
    std::string gid([groupID UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;   // instance pas (encore) créée

    // Le donneur : le membre qui fait autorité pour le groupe (celui qui a porté la dernière
    // modification), sinon le premier membre prêt dans l'ordre des clés. Jamais une instance qui
    // traverse encore ses réglages d'usine (ré-affirmation en attente), et jamais « le premier
    // trouvé » dans une table non ordonnée : le résultat ne doit pas dépendre du hachage.
    std::string donorKey;
    if (auto ait = _linkGroupAuthority.find(gid); ait != _linkGroupAuthority.end()
        && ait->second != pk && _linkGroup.count(ait->second) && _pluginMap.count(ait->second)
        && ![self isPluginStateSettling:ait->second])
        donorKey = ait->second;
    if (donorKey.empty()) {
        std::vector<std::string> candidates;
        for (auto& kv : _linkGroup)
            if (kv.second == gid && kv.first != pk && _pluginMap.count(kv.first)
                && ![self isPluginStateSettling:kv.first])
                candidates.push_back(kv.first);
        std::sort(candidates.begin(), candidates.end());
        if (!candidates.empty()) donorKey = candidates.front();
    }

    if (!donorKey.empty()) {
        te::Plugin::Ptr donor = _pluginMap[donorKey];
        // L'ÉTAT ENTIER quand les deux instances savent le lire et l'écrire : les réglages que
        // l'hôte ne voit pas (le « Spectral » d'une bande de Pro-Q 4) font partie des réglages du
        // groupe, et une copie des seuls paramètres les laissait à ceux de l'instance détachée.
        auto* src = [self linkStateExternalForKey:donorKey];
        auto* dst = [self linkStateExternalForKey:pk];
        bool laid = false;
        if (src && dst && objPluginTypeKey(*src) == objPluginTypeKey(*dst)) {
            juce::AudioPluginInstance& srcPI = *src->getAudioPluginInstance();
            const juce::MemoryBlock chunk = objReadInstanceState(srcPI);
            if (chunk.getSize() > 0) {
                const int program = srcPI.getNumPrograms() > 0 ? srcPI.getCurrentProgram() : -1;
                [self layLinkedState:chunk program:program onto:pk];
                laid = true;
            }
        }
        if (!laid) {
            const auto from = donor->getAutomatableParameters();     // NOLINT — copy intentional
            const auto to   = it->second->getAutomatableParameters();// NOLINT
            // Appariement par index, comme la propagation : ce sont des instances du MÊME plugin.
            const int n = juce::jmin(from.size(), to.size());
            for (int i = 0; i < n; ++i)
                if (from[i] != nullptr && to[i] != nullptr)
                    to[i]->setParameter(from[i]->getCurrentValue(), juce::sendNotification);
        }
    }

    // Armement APRÈS la copie : les notifications ci-dessus ne repartent donc pas vers le groupe.
    [self setPluginLinkGroup:pluginKey groupID:groupID];
}

// Retire un plugin de toute structure de link (listeners + appartenance au groupe).
// Nettoie la valeur canonique du groupe s'il ne reste plus aucun membre.
- (void)teardownPluginLink:(const std::string&)pk {
    _mirrors.erase(pk);  // ~OBJParamMirror retire les listeners (params encore vivants)
    _linkStateBaseline.erase(pk);
    _linkStateLastSeen.erase(pk);
    _linkStateEchoUntil.erase(pk);
    _linkStateGestureOpen.erase(pk);
    _linkStatePending.erase(pk);
    _linkHostWriteUntil.erase(pk);
    _linkGestureGraceUntil.erase(pk);
    auto git = _linkGroup.find(pk);
    if (git == _linkGroup.end()) { [self updateLinkStateTimer]; return; }
    std::string group = git->second;
    _linkGroup.erase(git);
    std::vector<std::string> remaining;
    for (auto& kv : _linkGroup)
        if (kv.second == group) remaining.push_back(kv.first);
    if (remaining.empty()) _groupCanonical.erase(group);
    // L'autorité quitte le groupe : elle passe à un membre qui reste — il a reçu la même
    // modification (mirror ou synchro d'état). Plus personne : elle RESTE sur ce membre. Une
    // reconstruction (annulation, groupement, déplacement) retire TOUS les membres puis les remet
    // sous la même clé ; effacer l'autorité ici faisait oublier la dernière modification, et la
    // sauvegarde suivante réécrivait l'ancien état comme définition du bac (1er décembre 2026).
    // Une clé qui ne revient jamais ne gêne personne : le donneur exige un membre présent
    // (-relinkPluginAdoptingGroup:), la sauvegarde un membre du modèle portant cet id.
    if (auto ait = _linkGroupAuthority.find(group); ait != _linkGroupAuthority.end() && ait->second == pk) {
        if (!remaining.empty()) { std::sort(remaining.begin(), remaining.end()); ait->second = remaining.front(); }
    }
    [self updateLinkStateTimer];
}

// Vrai tant que l'état d'un plugin fraîchement créé n'a pas été ré-affirmé : son instance est
// encore, potentiellement, à ses réglages d'USINE. @see schedulePluginStateReassert
- (BOOL)isPluginStateSettling:(const std::string&)pk {
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return NO;
    for (auto& pending : _pendingStateReasserts)
        if (pending.plugin == it->second) return YES;
    return NO;
}

// Répercute un changement de paramètre vers les autres instances du même groupe.
// Garde anti-boucle : on ignore un changement dont la valeur ≈ valeur canonique du
// groupe (= un écho de notre propre écriture, qui arrive de façon asynchrone).
- (void)propagateLinkedParamFromKey:(const std::string&)pk index:(int)index value:(float)value {
    auto git = _linkGroup.find(pk);
    if (git == _linkGroup.end()) return;
    const std::string group = git->second;

    // Une instance qui vient de naître traverse ses réglages d'usine avant que son état ne
    // soit (ré)appliqué — c'est tout l'objet de la ré-affirmation différée. Les notifications
    // de paramètre qu'elle émet pendant ce laps ne disent pas ce que l'utilisateur a réglé :
    // les diffuser écrasait les autres membres du groupe. Concrètement, dupliquer un objet
    // (un aux dans un groupe, par exemple) liait la copie à l'original par défaut, puis la
    // copie encore vierge remettait l'ORIGINAL à zéro pendant qu'elle-même finissait par
    // restaurer son état — l'original perdait son réglage, la copie l'avait.
    if ([self isPluginStateSettling:pk]) return;

    // Cette instance vient de recevoir un ÉTAT entier d'un autre membre (syncLinkedStateFrom:) :
    // les notifications de paramètres qui en découlent sont l'écho de cette écriture — et
    // certains plugins en émettent des valeurs intermédiaires qu'aucune garde canonique ne
    // reconnaît. Les rediffuser ferait revenir l'état sur celui qu'on vient de poser.
    {
        auto eit = _linkStateEchoUntil.find(pk);
        if (eit != _linkStateEchoUntil.end()
            && juce::Time::getMillisecondCounterHiRes() < eit->second) return;
    }

    // SEULE UNE MAIN PARLE POUR LE GROUPE. Tout le reste de ce qu'une instance annonce — l'état
    // qu'on vient de lui reposer (chargement, ré-affirmation, annulation), un programme qui change,
    // une liste de paramètres reconstruite, une courbe d'automation qui la pilote, un plugin qui
    // bouge ses propres paramètres — décrit CETTE instance et ne doit pas être écrit dans les
    // autres. C'est par là que les réglages d'usine d'une instance finissaient dans tout un bac :
    // ~2 500 rediffusions mesurées à la simple ouverture d'un vrai projet, sans que personne ne
    // touche à rien. @see -linkChangeIsUserOriginated:
    if (![self linkChangeIsUserOriginated:pk]) { ++_linkParamRefused; return; }

    auto& canon = _groupCanonical[group];
    auto cit = canon.find(index);
    if (cit != canon.end() && std::abs(cit->second - value) <= 1.0e-6f) return;  // écho
    canon[index] = value;

    // Ce membre porte désormais la dernière modification réelle du groupe : son état est celui que
    // la définition du bac doit retenir (@see -linkGroupAuthority:).
    _linkGroupAuthority[group] = pk;
    ++_linkParamPropagations;

    for (auto& kv : _linkGroup) {
        if (kv.second != group || kv.first == pk) continue;
        auto pit = _pluginMap.find(kv.first);
        if (pit == _pluginMap.end()) continue;
        const auto params = pit->second->getAutomatableParameters();  // NOLINT
        if (index >= 0 && index < params.size())
            params[index]->setParameter(value, juce::sendNotification);
    }
}

// Une main est-elle derrière ce que `pk` vient d'annoncer ? Un geste ouvert sur l'instance (ou sa
// traîne : les dernières valeurs d'un geste natif arrivent après sa fin), une écriture de l'hôte
// toute récente (setPluginParam:), ou l'éditeur natif de l'instance ouvert — certaines interfaces
// n'encadrent pas leurs gestes, et c'est là seulement qu'une main peut les toucher. Ce qui bouge
// sans aucune de ces trois raisons n'est pas rediffusé ; un réglage caché fait dans un éditeur
// reste porté, au repos, par la synchro d'état (@see -syncLinkedStateFrom:force:).
- (BOOL)linkChangeIsUserOriginated:(const std::string&)pk {
    const double now = juce::Time::getMillisecondCounterHiRes();
    if (auto h = _linkHostWriteUntil.find(pk); h != _linkHostWriteUntil.end() && now < h->second)
        return YES;
    if (auto g = _linkStateGestureOpen.find(pk); g != _linkStateGestureOpen.end()
        && g->second.first > 0 && (now - g->second.second) < kObjLinkStateGestureStaleMs)
        return YES;
    if (auto t = _linkGestureGraceUntil.find(pk); t != _linkGestureGraceUntil.end() && now < t->second)
        return YES;
    if (auto e = _editorWindows.find(pk); e != _editorWindows.end() && e->second)
        return YES;
    return NO;
}

- (NSString* _Nullable)linkGroupAuthority:(NSString*)groupID {
    auto it = _linkGroupAuthority.find(std::string([groupID UTF8String]));
    if (it == _linkGroupAuthority.end()) return nil;
    auto git = _linkGroup.find(it->second);
    if (git == _linkGroup.end() || git->second != it->first) return nil;
    return [NSString stringWithUTF8String:it->second.c_str()];
}

// MARK: État des instances liées — synchro AU REPOS
//
// Le mirror de paramètres (OBJParamMirror) ne porte que ce que l'hôte peut lire et écrire :
// les paramètres publiés par le plugin. Un plugin comme FabFilter Pro-Q 4 en garde d'autres
// — 86 paramètres non inscriptibles par l'hôte, dont le switch « Spectral » d'une bande
// dynamique — qui n'existent QUE dans son chunk d'état, et il en réécrit certains sans jamais
// notifier. Régler l'un d'eux sur le membre B d'un bin ne bougeait donc pas A.
//
// La synchro d'état compare des CHUNKS : le chunk lu sur l'instance qui vient de bouger est
// posé (`restorePluginStateFromValueTree`, PAS `applyPluginStateXML:` qui programmerait une
// ré-affirmation différée) sur chaque autre membre du groupe. Elle ne se déclenche jamais en
// pleine main : un chunk lu pendant un geste est un chunk en vol, et un plugin dont deux
// lectures successives diffèrent (horloge, analyseur dans le chunk) ne se pousse que sur
// demande explicite (`force` : fermeture d'éditeur, instantané d'annulation, sauvegarde).
//
// Le mirror de paramètres n'est pas remplacé pour autant : il reste le chemin rapide, image
// par image, de tout ce que l'hôte voit. Ceci est le filet du reste.

// (Constantes de la synchro au repos : en tête de fichier, avec celles de la garde du mirror.)

// L'instance externe d'une clé, seulement si elle est en état de LIRE et d'ÉCRIRE un chunk :
// instance chargée, état posé (pas de ré-affirmation en attente). nullptr sinon.
- (te::ExternalPlugin*)linkStateExternalForKey:(const std::string&)pk {
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end() || !it->second) return nullptr;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext || ext->getAudioPluginInstance() == nullptr) return nullptr;
    if ([self isPluginStateSettling:pk]) return nullptr;
    return ext;
}

// Pose la référence de la synchro : le chunk que l'instance a MAINTENANT. `overwrite` NON, on
// ne pose que si rien n'y est ; OUI, on écrase — sauf si l'instance a un changement en attente
// (l'écraser l'effacerait avant qu'il ait été poussé).
- (void)seedLinkStateBaseline:(const std::string&)pk overwrite:(BOOL)overwrite {
    if (_linkGroup.find(pk) == _linkGroup.end()) return;
    if (!overwrite && _linkStateBaseline.count(pk)) return;
    if (overwrite && _linkStatePending.count(pk)) return;
    auto* ext = [self linkStateExternalForKey:pk];
    if (!ext) return;
    juce::MemoryBlock cur = objReadInstanceState(*ext->getAudioPluginInstance());
    if (cur.getSize() == 0) return;
    _linkStateBaseline[pk] = std::move(cur);
    _linkStateLastSeen.erase(pk);
}

- (void)linkedGestureEndedForKey:(const std::string&)pk {
    auto git = _linkStateGestureOpen.find(pk);
    if (git != _linkStateGestureOpen.end() && git->second.first > 0) --git->second.first;
    if (_linkGroup.find(pk) == _linkGroup.end()) return;
    // La traîne : les dernières valeurs du geste sont encore en route (@see kObjLinkGestureGraceMs).
    _linkGestureGraceUntil[pk] = juce::Time::getMillisecondCounterHiRes() + kObjLinkGestureGraceMs;
    _linkStatePending.insert(pk);   // « à regarder » : la synchro dira s'il y a vraiment eu un écart
    __unsafe_unretained OBJEngineCore* rawSelf = self;   // le moteur vit autant que le process
    std::string pkCopy = pk;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kObjLinkStateGestureEndMs * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [rawSelf syncLinkedStateFrom:pkCopy force:NO];
    });
}

// Y a-t-il un éditeur ouvert sur un membre d'un groupe d'au moins deux instances ?
- (BOOL)linkStateWantsTimer {
    for (auto& ed : _editorWindows) {
        if (!ed.second) continue;
        auto git = _linkGroup.find(ed.first);
        if (git == _linkGroup.end()) continue;
        int members = 0;
        for (auto& kv : _linkGroup)
            if (kv.second == git->second) ++members;
        if (members >= 2) return YES;
    }
    return NO;
}

// Le minuteur ne tourne que tant qu'il y a quelque chose à surveiller : un éditeur ouvert sur
// un membre d'un groupe de deux instances ou plus. Sans éditeur, personne ne peut changer un
// paramètre que l'hôte ne voit pas — et les autres déclencheurs (fin de geste, fermeture,
// instantané, sauvegarde) couvrent le reste.
- (void)updateLinkStateTimer {
    const BOOL want = [self linkStateWantsTimer];
    if (want) {
        if (!_linkStateTimer) {
            _linkStateTimer = std::make_unique<OBJCallbackTimer>();
            __unsafe_unretained OBJEngineCore* rawSelf = self;   // self possède le timer
            _linkStateTimer->onTick = [rawSelf] { [rawSelf tickLinkedState]; };
        }
        if (!_linkStateTimer->isTimerRunning()) _linkStateTimer->startTimer(kObjLinkStateTimerMs);
    } else if (_linkStateTimer && _linkStateTimer->isTimerRunning()) {
        _linkStateTimer->stopTimer();
    }
}

- (void)tickLinkedState {
    if (![self linkStateWantsTimer]) { [self updateLinkStateTimer]; return; }
    // Copie des clés : la synchro modifie les maps qu'on parcourt.
    std::set<std::string> keys(_linkStatePending.begin(), _linkStatePending.end());
    for (auto& ed : _editorWindows)
        if (ed.second && _linkGroup.count(ed.first)) keys.insert(ed.first);
    for (auto& pk : keys) [self syncLinkedStateFrom:pk force:NO];
}

// Lit le chunk de `pk` et, s'il diffère de la référence, le pose sur les autres membres de son
// groupe. Rend les clés des instances réellement écrasées.
//
// `force` NO : exige la stabilité (aucun geste ouvert ET même chunk qu'à la lecture précédente,
// sinon l'instance reste « pending » et on repasse) et refuse les modèles instables.
// `force` OUI : pousse tel quel — fermeture d'éditeur, instantané, sauvegarde, ou l'API.
- (NSArray<NSString*>*)syncLinkedStateFrom:(const std::string&)pk force:(BOOL)force {
    NSMutableArray<NSString*>* pushed = [NSMutableArray array];
    auto git = _linkGroup.find(pk);
    if (git == _linkGroup.end()) return pushed;
    const std::string group = git->second;

    te::ExternalPlugin* src = [self linkStateExternalForKey:pk];
    if (!src) return pushed;
    const double now = juce::Time::getMillisecondCounterHiRes();

    // Pas de test de fenêtre d'écho ici (contrairement à propagateLinkedParamFromKey:) : ce qu'une
    // instance vient de RECEVOIR est déjà écarté par la baseline reposée après le push, par
    // l'exigence de stabilité et par le test bit-stable ci-dessous — et un réglage fait tout de
    // suite après une réception (ou un `force` : instantané, sauvegarde, fermeture d'éditeur)
    // doit être pris en compte, pas retardé.

    const std::string type = objPluginTypeKey(*src);

    std::vector<std::string> targets;
    for (auto& kv : _linkGroup) {
        if (kv.second != group || kv.first == pk) continue;
        auto* t = [self linkStateExternalForKey:kv.first];
        if (!t || objPluginTypeKey(*t) != type) continue;
        targets.push_back(kv.first);
    }
    if (targets.empty()) { _linkStatePending.erase(pk); return pushed; }

    juce::AudioPluginInstance& srcPI = *src->getAudioPluginInstance();
    juce::MemoryBlock cur = objReadInstanceState(srcPI);
    if (cur.getSize() == 0) return pushed;       // AU pas encore initialisé : rien à dire

    // Pas de référence : on n'a aucun moyen de savoir si ce chunk est un changement. On en fait
    // la référence — le pire cas est un premier changement manqué, jamais un écrasement à tort.
    auto bit = _linkStateBaseline.find(pk);
    if (bit == _linkStateBaseline.end()) {
        _linkStateBaseline[pk] = cur;
        _linkStatePending.erase(pk);
        return pushed;
    }
    if (cur == bit->second) {
        _linkStatePending.erase(pk);
        _linkStateLastSeen.erase(pk);
        return pushed;
    }

    if (!force) {
        if (_unstableStateTypes.count(type)) return pushed;
        bool gestureOpen = false;
        if (auto gi = _linkStateGestureOpen.find(pk); gi != _linkStateGestureOpen.end())
            gestureOpen = gi->second.first > 0 && (now - gi->second.second) < kObjLinkStateGestureStaleMs;
        auto ls = _linkStateLastSeen.find(pk);
        const bool stable = ls != _linkStateLastSeen.end() && ls->second == cur;
        _linkStateLastSeen[pk] = cur;
        if (gestureOpen || !stable) { _linkStatePending.insert(pk); return pushed; }
    }

    // Deux lectures d'affilée doivent rendre le même chunk : sinon le modèle de plugin n'est pas
    // bit-stable et « chunk différent » ne veut rien dire pour lui. On l'apprend une fois.
    if (objReadInstanceState(srcPI) != cur) {
        if (_unstableStateTypes.insert(type).second)
            NSLog(@"[OBJ] synchro d'état liée : '%s' n'est pas bit-stable — poussé sur demande seulement",
                  src->getName().toRawUTF8());
        if (!force) { _linkStatePending.insert(pk); return pushed; }
    }

    // Ce membre porte la dernière modification réelle du groupe (@see -linkGroupAuthority:).
    _linkGroupAuthority[group] = pk;

    // Pose de l'état sur chacun des autres membres.
    const int program = srcPI.getNumPrograms() > 0 ? srcPI.getCurrentProgram() : -1;
    for (const auto& tk : targets)
        if ([self layLinkedState:cur program:program onto:tk])
            [pushed addObject:[NSString stringWithUTF8String:tk.c_str()]];

    // Les valeurs canoniques du groupe deviennent celles de la source : un paramètre que les
    // cibles rapportent encore à retardement n'est plus pris pour un geste à rediffuser.
    {
        auto& canon = _groupCanonical[group];
        const auto sp = src->getAutomatableParameters();   // NOLINT — copy intentional
        for (int i = 0; i < sp.size(); ++i)
            if (sp[i]) canon[i] = sp[i]->getCurrentValue();
    }

    _linkStateBaseline[pk] = cur;
    _linkStateLastSeen.erase(pk);
    _linkStatePending.erase(pk);

    if (pushed.count > 0) {
        ++_linkStatePushCount[pk];
        ++_linkStatePushTotal;
        NSLog(@"[OBJ] synchro d'état liée : %s → %lu instance(s)", src->getName().toRawUTF8(),
              (unsigned long)pushed.count);
        if (_onLinkedPluginStateSynced)
            _onLinkedPluginStateSynced([NSString stringWithUTF8String:pk.c_str()], pushed);
    }
    return pushed;
}

// Pose un chunk sur l'instance `tk` d'un groupe (synchro d'état, adoption au retour dans le
// groupe). Rend NON si l'instance n'est pas prête ou porte déjà exactement ce chunk (sa référence
// est alors simplement remise à jour), OUI si elle a été écrasée.
- (BOOL)layLinkedState:(const juce::MemoryBlock&)cur program:(int)program onto:(const std::string&)tk {
    auto* t = [self linkStateExternalForKey:tk];
    if (!t) return NO;
    juce::AudioPluginInstance& tPI = *t->getAudioPluginInstance();
    const juce::MemoryBlock tCur = objReadInstanceState(tPI);
    if (tCur == cur) {   // déjà pareil
        _linkStateBaseline[tk] = tCur;
        _linkStateLastSeen.erase(tk);
        _linkStatePending.erase(tk);
        return NO;
    }

    // AVANT l'écriture : les notifications de paramètres qu'elle va provoquer arrivent
    // pendant ou juste après, et doivent être reconnues comme un écho.
    _linkStateEchoUntil[tk] = juce::Time::getMillisecondCounterHiRes() + kObjLinkStateEchoMs;

    // Une copie de l'arbre de la cible portant le chunk de la source : jamais l'arbre vivant
    // (identité, courbes d'automation) — `restorePluginStateFromValueTree` ne lit que
    // `state` et `programNum`.
    juce::ValueTree copy = t->state.createCopy();
    copy.setProperty(te::IDs::state, cur.toBase64Encoding(), nullptr);
    if (program >= 0) copy.setProperty(te::IDs::programNum, program, nullptr);
    t->restorePluginStateFromValueTree(copy);
    [self touchStateCache:t];

    // Le plugin change ses paramètres en interne sans le notifier : on relit les valeurs
    // que l'hôte voit, pour que `currentValue` (celui que l'audio et l'API lisent) suive.
    // (Ce que fait `ExternalAutomatableParameter::valueChangedByPlugin`, dont le type n'est
    // pas exposé hors du moteur : le paramètre hôte est retrouvé par le même identifiant
    // que celui que `ExternalPlugin::buildParameterList` lui donne — l'`paramID` du
    // paramètre JUCE, sinon son index.)
    {
        const auto& jparams = tPI.getParameters();
        for (int i = 0; i < jparams.size(); ++i) {
            auto* jp = jparams[i];
            if (!jp) continue;
            const juce::String pid = (dynamic_cast<juce::AudioProcessorParameterWithID*>(jp) != nullptr)
                ? static_cast<juce::AudioProcessorParameterWithID*>(jp)->paramID
                : juce::String(i);
            if (auto ap = t->getAutomatableParameterByID(pid))
                ap->setParameter(jp->getValue(), juce::sendNotification);
        }
    }

    // Un état peut changer la LISTE des paramètres (le mirror tient des pointeurs bruts et
    // un index par position) : on le reconstruit si le compte n'est plus le même.
    if (auto mit = _mirrors.find(tk); mit != _mirrors.end()
        && mit->second->params.size() != t->getAutomatableParameters().size()) {
        auto pit = _pluginMap.find(tk);
        mit->second.reset();          // retire les écouteurs AVANT d'en poser de nouveaux
        if (pit != _pluginMap.end())
            _mirrors[tk] = [self makeLinkMirrorForKey:tk plugin:pit->second];
    }

    _linkStateBaseline[tk] = objReadInstanceState(tPI);
    _linkStateLastSeen.erase(tk);
    _linkStatePending.erase(tk);
    return YES;
}

- (void)flushLinkedStateSync {
    // Ce qui attend (fin de geste, lecture instable) + tout membre lié dont un éditeur est ouvert :
    // c'est lui que la main peut avoir changé sans que rien ne l'ait encore constaté. Un modèle
    // instable n'est relu que s'il attend déjà — sinon chaque instantané le pousserait à vide.
    std::set<std::string> keys(_linkStatePending.begin(), _linkStatePending.end());
    for (auto& ed : _editorWindows) {
        if (!ed.second || !_linkGroup.count(ed.first)) continue;
        auto* ext = [self linkStateExternalForKey:ed.first];
        if (ext && _unstableStateTypes.count(objPluginTypeKey(*ext))) continue;
        keys.insert(ed.first);
    }
    for (auto& pk : keys) [self syncLinkedStateFrom:pk force:YES];
}

- (NSArray<NSString*>*)debugLinkStateTick:(NSString*)pluginKey force:(BOOL)force {
    return [self syncLinkedStateFrom:std::string([pluginKey UTF8String]) force:force];
}

// Réparation d'un groupe DÉJÀ en désaccord (session sauvée avant la synchro d'état) : le chunk de
// `pluginKey` fait foi, quoi qu'en dise sa référence. Une baseline VIDE n'égale aucun chunk lisible,
// donc le `force` pousse.
- (NSArray<NSString*>*)resyncLinkedStateFrom:(NSString*)pluginKey {
    const std::string pk([pluginKey UTF8String]);
    juce::MemoryBlock saved;
    const bool had = _linkStateBaseline.count(pk) > 0;
    if (had) saved = _linkStateBaseline[pk];
    _linkStateBaseline[pk] = juce::MemoryBlock();
    _linkStateEchoUntil.erase(pk);
    NSArray<NSString*>* pushed = [self syncLinkedStateFrom:pk force:YES];
    // Une demande explicite : cette instance fait foi pour le groupe, même si rien n'a dû bouger.
    if (auto git = _linkGroup.find(pk); git != _linkGroup.end() && [self linkStateExternalForKey:pk])
        _linkGroupAuthority[git->second] = pk;
    // La synchro a renoncé (pas de cible prête, chunk illisible) sans poser de référence : on
    // ne laisse pas derrière nous une baseline vide qui ferait pousser le prochain tick venu.
    auto it = _linkStateBaseline.find(pk);
    if (it != _linkStateBaseline.end() && it->second.getSize() == 0) {
        if (had) it->second = saved; else _linkStateBaseline.erase(it);
    }
    return pushed;
}

- (BOOL)isLinkStatePending:(NSString*)pluginKey {
    return _linkStatePending.count(std::string([pluginKey UTF8String])) > 0;
}

- (NSInteger)foreignPluginKeyRefusals {
    return _foreignKeyRefusals;
}

// Phase 0 of the sidechain work: a probe, nothing more. The question it answers is whether a given
// AU, as hosted here, really enables its sidechain bus — `ExternalPlugin` calls `enableAllBuses()`,
// but an AU may refuse it, expose it as mono, or have a saved `layout` that keeps it off.
// Read-only: no bus is enabled, no layout negotiated, nothing written into the plugin's tree.
static NSString* objNS(const juce::String& s) {
    return [NSString stringWithUTF8String:s.toRawUTF8()] ?: @"";
}

static NSArray* objStringArray(const juce::StringArray& a) {
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:(NSUInteger)a.size()];
    for (auto& s : a) [out addObject:objNS(s)];
    return out;
}

static NSArray* objBusList(juce::AudioProcessor& proc, bool isInput) {
    NSMutableArray* out = [NSMutableArray array];
    const int count = proc.getBusCount(isInput);
    for (int i = 0; i < count; ++i) {
        auto* bus = proc.getBus(isInput, i);
        if (!bus) continue;
        const juce::String layout = bus->getCurrentLayout().getDescription();
        const juce::String name   = bus->getName();
        [out addObject:@{
            @"index":              @(i),
            @"name":               objNS(name),
            @"channels":           @(bus->getNumberOfChannels()),
            @"enabled":            @(bus->isEnabled()),
            @"enabled_by_default": @(bus->isEnabledByDefault()),
            @"main":               @(bus->isMain()),
            @"layout":             objNS(layout),
        }];
    }
    return out;
}

- (NSDictionary<NSString*, id>*)pluginBusesInfo:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end() || !it->second) return nil;
    te::Plugin& plugin = *it->second;

    NSMutableDictionary* info = [NSMutableDictionary dictionary];
    const juce::String pluginName = plugin.getName();
    const juce::String pluginType = plugin.getPluginType();
    info[@"name"] = objNS(pluginName);
    info[@"type"] = objNS(pluginType);
    info[@"enabled"] = @(plugin.isEnabled());

    auto owner = _pluginOwnerHost.find(pk);
    info[@"host"] = owner != _pluginOwnerHost.end()
        ? (id)([NSString stringWithUTF8String:owner->second.c_str()] ?: @"")
        : (id)[NSNull null];

    auto* external = dynamic_cast<te::ExternalPlugin*>(&plugin);
    if (external) {
        const juce::String format = external->desc.pluginFormatName;
        info[@"format"] = objNS(format);
    }

    // Tracktion's view — what the graph builder will actually read.
    juce::StringArray ins, outs;
    plugin.getChannelNames(&ins, &outs);
    info[@"te_input_channels"]  = objStringArray(ins);
    info[@"te_output_channels"] = objStringArray(outs);
    info[@"can_sidechain"] = @(plugin.canSidechain());
    info[@"in_rack"] = @(plugin.isInRack());

    const juce::String sourceID = plugin.getSidechainSourceID().toString();
    info[@"sidechain_source"] = plugin.getSidechainSourceID().isValid() ? (id)objNS(sourceID)
                                                                         : (id)[NSNull null];
    NSMutableArray* wires = [NSMutableArray array];
    for (int i = 0; i < plugin.getNumWires(); ++i)
        if (auto* w = plugin.getWire(i))
            [wires addObject:@{ @"src": @(w->sourceChannelIndex.get()),
                                @"dst": @(w->destChannelIndex.get()) }];
    info[@"wires"] = wires;

    // JUCE's view — the buses as negotiated with the AU/VST3 itself.
    juce::AudioProcessor* proc = plugin.getWrappedAudioProcessor();
    info[@"loaded"] = @(external == nullptr || proc != nullptr);
    if (proc) {
        info[@"total_input_channels"]  = @(proc->getTotalNumInputChannels());
        info[@"total_output_channels"] = @(proc->getTotalNumOutputChannels());
        info[@"input_buses"]  = objBusList(*proc, true);
        info[@"output_buses"] = objBusList(*proc, false);
    } else {
        info[@"input_buses"]  = [NSNull null];
        info[@"output_buses"] = [NSNull null];
    }
    return info;
}

// MARK: Largeur de canaux d'un plugin (mono / mono→stéréo / stéréo) — lecture + changement
//
// Trois variantes, toutes sur le BUS PRINCIPAL (un éventuel bus de sidechain n'est jamais touché) :
//   "mono"        1 entrée → 1 sortie
//   "mono_stereo" 1 entrée → 2 sorties
//   "stereo"      2 entrées → 2 sorties
// La largeur que le graphe lit est celle du bus principal (`getBusses().inputs.front()` pour l'entrée,
// `getNumOutputChannelsGivenInputs` = max(1, sorties du bus principal) pour la sortie) : c'est elle
// qu'on rapporte, rien d'autre.

const char* objWidthVariantID(int nin, int nout) {
    if (nin == 1 && nout == 1) return "mono";
    if (nin == 1 && nout == 2) return "mono_stereo";
    if (nin == 2 && nout == 2) return "stereo";
    return nullptr;
}

bool objWidthVariantCounts(NSString* variant, int& nin, int& nout) {
    if ([variant isEqualToString:@"mono"])        { nin = 1; nout = 1; return true; }
    if ([variant isEqualToString:@"mono_stereo"]) { nin = 1; nout = 2; return true; }
    if ([variant isEqualToString:@"stereo"])      { nin = 2; nout = 2; return true; }
    return false;
}

// Les refus constatés À L'APPLICATION (setBusesLayout a répondu non), mémorisés par (clé, variante) :
// le sondage d'un VST3 actif n'est pas exact (voir plus bas), ce refus-là l'est.
static std::set<std::string>& objLayoutRefusals() {
    static std::set<std::string> refusals;
    return refusals;
}

// The layout a variant asks for: the MAIN buses in the variant's widths, and the auxiliary INPUT buses (a
// sidechain) in a width the plugin accepts WITH them. The auxiliary width is not free: FabFilter Pro-Q 3
// (AU), for one, refuses a mono main bus beside a STEREO sidechain bus and takes it beside a mono one —
// keeping the sidechain as it was (stereo, as `enableAllBuses` left it) greyed "mono" for good on any plugin
// with a sidechain input (found 20 October 2026, the Pro-Q 3 report). The candidates, in order:
//   1. the sidechain in the main input's width (mono beside mono, stereo beside stereo) — also what
//      `objLayBridgeWires` expects: its table reads the TOTAL input count, and a 1 + 2 = 3-input plugin
//      would wire the main's right channel into the key's left;
//   2. the sidechain as it is now;
//   3. the sidechain in the main OUTPUT's width;
//   4. the sidechain disabled (the plugin loses its key input in that variant, but keeps the variant).
// A plugin without an auxiliary input has one candidate. Empty = the variant is refused whatever the aux.
static std::vector<juce::AudioProcessor::BusesLayout> objLayoutCandidates(juce::AudioProcessor& proc, int nin, int nout) {
    auto base = proc.getBusesLayout();
    if (base.inputBuses.size() > 0)  base.inputBuses.getReference(0)  = juce::AudioChannelSet::canonicalChannelSet(nin);
    if (base.outputBuses.size() > 0) base.outputBuses.getReference(0) = juce::AudioChannelSet::canonicalChannelSet(nout);
    std::vector<juce::AudioProcessor::BusesLayout> out;
    auto push = [&](const juce::AudioProcessor::BusesLayout& l) {
        if (std::find(out.begin(), out.end(), l) == out.end()) out.push_back(l);
    };
    if (base.inputBuses.size() < 2) { push(base); return out; }
    auto withAux = [&](juce::AudioChannelSet set) {
        auto l = base;
        for (int i = 1; i < l.inputBuses.size(); ++i)
            if (!l.inputBuses.getReference(i).isDisabled() || set.isDisabled())
                l.inputBuses.getReference(i) = set;
        return l;
    };
    push(withAux(juce::AudioChannelSet::canonicalChannelSet(nin)));
    push(base);
    push(withAux(juce::AudioChannelSet::canonicalChannelSet(nout)));
    push(withAux(juce::AudioChannelSet::disabled()));
    return out;
}

// The first candidate the instance accepts (@see objLayoutCandidates). AU: exact and with no initialisation
// (JUCE compares with the layouts the unit declared once). VST3: exact only while it is not active
// (`isBusesLayoutSupported` then really tries the layout and comes back); active, JUCE answers "yes unless
// discrete" — hence the `exact` flag handed to the caller.
std::optional<juce::AudioProcessor::BusesLayout> objLayoutForVariant(juce::AudioProcessor& proc, int nin, int nout) {
    if (proc.getBusCount(true) < 1 || proc.getBusCount(false) < 1) return std::nullopt;
    for (auto& l : objLayoutCandidates(proc, nin, nout))
        if (proc.checkBusesLayoutSupported(l)) return l;
    return std::nullopt;
}

static bool objVariantSupported(juce::AudioProcessor& proc, int nin, int nout) {
    return objLayoutForVariant(proc, nin, nout).has_value();
}

// The probe's answer, kept per plugin key: a card's context menu is built with the view's body, so the
// probe can be asked for at every redraw — and a VST3's probe really TRIES each layout. The answer only
// changes with the instance, its current bus, or whether the probe is exact (a VST3 in an active
// context): those four are the cache's key, so nothing has to invalidate it by hand.
struct OBJWidthProbe {
    const juce::AudioProcessor* proc = nullptr;
    int nin = -1, nout = -1;
    bool exact = false;
    bool supported[3] = { false, false, false };
};
static std::map<std::string, OBJWidthProbe>& objWidthProbeCache() {
    static std::map<std::string, OBJWidthProbe> cache;
    return cache;
}

- (NSDictionary<NSString*, id>*)pluginChannelInfo:(NSString*)pluginKey probeVariants:(BOOL)probe {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end() || !it->second) return nil;
    te::Plugin& plugin = *it->second;

    NSMutableDictionary* info = [NSMutableDictionary dictionary];
    auto* external = dynamic_cast<te::ExternalPlugin*>(&plugin);
    info[@"external"] = @(external != nullptr);
    // The fold's two halves, when laid (@see OBJMonoFoldPlugin.h): whether each one acts, and its mode.
    for (int half : { (int)te::ObjMonoFoldPlugin::inHalf, (int)te::ObjMonoFoldPlugin::outHalf })
        if (auto fit = _pluginMap.find(monoFoldKey(pk, half)); fit != _pluginMap.end())
            if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(fit->second.get())) {
                NSString* k = half == (int)te::ObjMonoFoldPlugin::inHalf ? @"fold_in" : @"fold_out";
                info[k] = @{ @"active": @(f->isActive()),
                             @"mode": f->getMode() == (int)te::ObjMonoFoldPlugin::right ? @"right"
                                    : (f->getMode() == (int)te::ObjMonoFoldPlugin::left ? @"left" : @"sum") };
            }

    if (!external) {
        // Un plugin interne (Tracktion ou de la maison) : on rapporte ce que le graphe lit, sans menu.
        juce::StringArray ins, outs;
        plugin.getChannelNames(&ins, &outs);
        info[@"loaded"] = @YES;
        info[@"inputs"] = @(ins.size());
        info[@"outputs"] = @(std::max(1, outs.size()));
        return info;
    }

    juce::AudioProcessor* proc = external->getAudioPluginInstance();
    if (!objPluginIsLoaded(plugin) || !proc) {
        info[@"loaded"] = @NO;
        return info;
    }
    info[@"loaded"] = @YES;

    const int nin  = proc->getMainBusNumInputChannels();
    const int nout = proc->getMainBusNumOutputChannels();
    info[@"inputs"]  = @(nin);
    info[@"outputs"] = @(std::max(1, nout));
    info[@"format"]  = objNS(external->desc.pluginFormatName);
    if (const char* cur = objWidthVariantID(nin, nout)) info[@"current"] = [NSString stringWithUTF8String:cur];
    else                                                info[@"current"] = [NSNull null];

    if (probe) {
        const bool isVST3 = external->desc.pluginFormatName == "VST3";
        const bool isAU   = external->desc.pluginFormatName == "AudioUnit";
        // Exact : AU toujours ; VST3 hors contexte de lecture alloué ; tout autre format : non garanti.
        const bool exact = isAU || (isVST3 && !_edit->getTransport().isPlayContextActive());
        info[@"exact"] = @(exact);

        NSMutableArray* variants = [NSMutableArray array];
        static const char* kIDs[] = { "mono", "mono_stereo", "stereo" };
        auto& probeEntry = objWidthProbeCache()[pk];
        if (probeEntry.proc != proc || probeEntry.nin != nin || probeEntry.nout != nout || probeEntry.exact != exact) {
            probeEntry.proc = proc; probeEntry.nin = nin; probeEntry.nout = nout; probeEntry.exact = exact;
            for (int v = 0; v < 3; ++v) {
                int vin = 0, vout = 0;
                objWidthVariantCounts([NSString stringWithUTF8String:kIDs[v]], vin, vout);
                probeEntry.supported[v] = objVariantSupported(*proc, vin, vout);
            }
        }
        for (int v = 0; v < 3; ++v) {
            const char* vid = kIDs[v];
            NSString* variant = [NSString stringWithUTF8String:vid];
            int vin = 0, vout = 0;
            objWidthVariantCounts(variant, vin, vout);
            bool supported = probeEntry.supported[v];
            if (supported && objLayoutRefusals().count(pk + "|" + vid)) supported = false;
            [variants addObject:@{ @"id": variant, @"inputs": @(vin), @"outputs": @(vout),
                                   @"supported": @(supported),
                                   @"current": @(vin == nin && vout == nout) }];
        }
        info[@"variants"] = variants;
    }
    return info;
}

- (NSDictionary<NSString*, id>*)setChannelLayoutVariant:(NSString*)variant
                                              forPlugin:(NSString*)pluginKey
                                            forObjectID:(NSString*)hostKey {
    auto fail = [](NSString* reason) -> NSDictionary* { return @{ @"ok": @NO, @"reason": reason }; };
    if (!pluginKey || !variant || !_edit) return fail(@"bad_params");
    const std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end() || !it->second) return fail(@"unknown_plugin");
    if (hostKey && [self refuseForeignPluginKey:pk forHost:std::string([hostKey UTF8String])
                                      operation:"setChannelLayout"]) return fail(@"foreign_host");

    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext) return fail(@"not_external");
    int nin = 0, nout = 0;
    if (!objWidthVariantCounts(variant, nin, nout)) return fail(@"bad_variant");
    auto* proc = ext->getAudioPluginInstance();
    if (!objPluginIsLoaded(*ext) || !proc) return fail(@"not_loaded");

    // Déjà dans cette variante : rien à faire, et surtout rien à dérégler.
    if (proc->getMainBusNumInputChannels() == nin && proc->getMainBusNumOutputChannels() == nout)
        return @{ @"ok": @YES, @"changed": @NO, @"inputs": @(nin), @"outputs": @(nout), @"current": variant };

    // Le changement libère puis ré-alloue le contexte de lecture (ScopedRenderStatus) : en pleine
    // lecture il l'arrêterait. Pendant un ENREGISTREMENT on refuse (l'arrêter le terminerait) ; en
    // simple lecture il est accepté avec une brève coupure (voir PlaybackResume plus bas).
    auto& transport = _edit->getTransport();
    if (transport.isPlaying() && (_recordingActive || transport.isRecording()))
        return fail(@"recording");

    // Refus déjà constaté pour cette instance et cette variante : pas la peine d'insister.
    const std::string refusalKey = pk + "|" + std::string([variant UTF8String]);
    if (objLayoutRefusals().count(refusalKey) || !objVariantSupported(*proc, nin, nout))
        return fail(@"unsupported");

    // Changement de largeur EN LECTURE (menu Canaux, API, largeur décidée à l'insertion) : une brève
    // coupure. Le transport est arrêté, la largeur appliquée, puis la lecture reprend à la MÊME
    // position (garde RAII : toutes les sorties qui suivent, refus compris, relancent la lecture).
    struct PlaybackResume {
        te::TransportControl& tc;
        te::TimePosition pos;
        bool active = false;
        ~PlaybackResume() { if (active) { tc.setPosition(pos); tc.play(false); } }
    } resume { transport, transport.getPosition() };
    if (transport.isPlaying()) {
        transport.stop(false, false);
        resume.active = true;
    }

    // Un AU pas encore initialisé refuse son état ET certains changements de bus : on alloue le
    // graphe de lecture d'abord (ce que fait `play`, sans démarrer le transport).
    if (!transport.isPlayContextActive()) transport.ensureContextAllocated();

    // L'état AVANT le changement, tel que l'instance le rend : un AU peut le perdre en changeant de
    // bus, c'est la ré-affirmation ci-dessous qui le lui rend (le même mécanisme qu'au chargement).
    if (objCanFlushPluginState(*ext)) ext->flushPluginStateToValueTree();
    const juce::var stateBefore = ext->state.getProperty(te::IDs::state);

    const auto wantedLayout = objLayoutForVariant(*proc, nin, nout);
    if (!wantedLayout || !ext->setBusesLayout(*wantedLayout)) {
        objLayoutRefusals().insert(refusalKey);
        return fail(@"refused");
    }

    // `setBusesLayout` a déjà écrit le nouveau `layout` dans l'arbre (flushBusesLayoutToValueTree).
    // L'arbre à ré-affirmer porte ce layout ET le chunk d'avant : la ré-application ne ramène jamais
    // l'ancienne largeur. Une main qui règle un paramètre avant l'application (`cancelOnUserEdit`) ANNULE
    // cette ré-affirmation : l'état d'avant est alors périmé, et le ré-appliquer écraserait le réglage.
    if (stateBefore.toString().isNotEmpty()) {
        juce::ValueTree wanted = ext->state.createCopy();
        wanted.setProperty(te::IDs::state, stateBefore, nullptr);
        [self schedulePluginStateReassert:it->second fromTree:wanted cancelOnUserEdit:YES];
    }

    // Les fils de sidechain dépendent du nombre d'entrées : on les repose pour la nouvelle largeur.
    if (ext->getSidechainSourceID().isValid()) {
        auto wires = ext->state.getChildWithName(te::IDs::SIDECHAINCONNECTIONS);
        if (wires.isValid()) ext->state.removeChild(wires, nullptr);
        objLayBridgeWires(*ext);
    }

    transport.ensureContextAllocated();
    _edit->restartPlayback();
    [self refreshMonoFoldsForPluginKey:pk];   // a fold acts only beside ONE input

    return @{ @"ok": @YES, @"changed": @YES,
              @"inputs": @(proc->getMainBusNumInputChannels()),
              @"outputs": @(std::max(1, proc->getMainBusNumOutputChannels())),
              @"current": variant };
}


- (NSDictionary*)linkStateDebugInfo {
    NSMutableDictionary* pushes   = [NSMutableDictionary dictionary];
    NSMutableDictionary* baseline = [NSMutableDictionary dictionary];
    NSMutableDictionary* gestures = [NSMutableDictionary dictionary];
    NSMutableArray*      pending  = [NSMutableArray array];
    NSMutableArray*      unstable = [NSMutableArray array];
    for (auto& kv : _linkStatePushCount)
        pushes[[NSString stringWithUTF8String:kv.first.c_str()]] = @(kv.second);
    for (auto& kv : _linkStateBaseline)
        baseline[[NSString stringWithUTF8String:kv.first.c_str()]] = @((NSUInteger)kv.second.getSize());
    for (auto& kv : _linkStateGestureOpen)
        if (kv.second.first > 0)
            gestures[[NSString stringWithUTF8String:kv.first.c_str()]] = @(kv.second.first);
    for (auto& pk : _linkStatePending) [pending addObject:[NSString stringWithUTF8String:pk.c_str()]];
    for (auto& t : _unstableStateTypes) [unstable addObject:[NSString stringWithUTF8String:t.c_str()]];
    NSMutableDictionary* authority = [NSMutableDictionary dictionary];
    for (auto& kv : _linkGroupAuthority)
        authority[[NSString stringWithUTF8String:kv.first.c_str()]] = [NSString stringWithUTF8String:kv.second.c_str()];
    return @{ @"pushes_total": @(_linkStatePushTotal),
              @"param_propagations": @(_linkParamPropagations),
              @"param_refused": @(_linkParamRefused),
              @"authority": authority,
              @"pushes": pushes,
              @"baselines": baseline,
              @"gesture_open": gestures,
              @"pending": pending,
              @"unstable_types": unstable,
              @"timer_running": @(_linkStateTimer && _linkStateTimer->isTimerRunning()) };
}

- (NSString* _Nullable)pluginStateChunkBase64:(NSString*)pluginKey {
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end()) return nil;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    auto* pi = ext ? ext->getAudioPluginInstance() : nullptr;
    if (!pi) return nil;
    const juce::MemoryBlock mb = objReadInstanceState(*pi);
    if (mb.getSize() == 0) return nil;
    // Base64 STANDARD (RFC 4648), pas celui de JUCE (`toBase64Encoding`, préfixé de la taille et
    // d'un alphabet maison) : c'est pour un script, qui doit pouvoir le décoder avec n'importe
    // quelle bibliothèque et en modifier un octet.
    NSData* data = [NSData dataWithBytes:mb.getData() length:mb.getSize()];
    return [data base64EncodedStringWithOptions:0];
}

- (BOOL)debugInjectPluginStateChunk:(NSString*)base64 forPlugin:(NSString*)pluginKey {
    if (!pluginKey || base64.length == 0) return NO;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end()) return NO;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext || !ext->getAudioPluginInstance()) return NO;
    // Ni baseline ni synchro : c'est le geste de la main vu de l'extérieur, un changement d'état
    // que rien n'a annoncé — exactement ce que la synchro au repos est là pour rattraper.
    NSData* data = [[[NSData alloc] initWithBase64EncodedString:base64 options:0] autorelease];
    if (data.length == 0) return NO;
    const juce::MemoryBlock chunk(data.bytes, (size_t)data.length);
    juce::ValueTree copy = ext->state.createCopy();
    copy.setProperty(te::IDs::state, chunk.toBase64Encoding(), nullptr);   // l'encodage de JUCE, celui de l'arbre
    ext->restorePluginStateFromValueTree(copy);
    [self touchStateCache:ext];
    return YES;
}

- (BOOL)debugForcePluginProcessorChanged:(NSString*)pluginKey paramInfo:(BOOL)paramInfo {
    if (!pluginKey) return NO;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end()) return NO;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext) return NO;
    auto* pi = ext->getAudioPluginInstance();
    if (!pi) return NO;
    // Ce que fait JUCE quand un AU annonce un nouveau « present preset »
    // (AudioUnitPluginInstance::respondToPropertyChange) : DEUX temps, dans cet ordre.
    //  1. sendAllParametersChangedEvents() — le cache JUCE de chaque paramètre est relu dans l'AU
    //     et chaque paramètre notifie : les paramètres Tracktion portent alors les VRAIES valeurs
    //     (et le miroir d'un FX link diffuse ces vraies valeurs, sans dommage). La méthode est privée
    //     à JUCE ; on obtient le même effet en reposant à l'AU son propre état, ce que fait
    //     setStateInformation (SetProperty ClassInfo puis sendAllParametersChangedEvents).
    //  2. updateHostDisplay(programChanged) — la liste de paramètres n'a PAS changé
    //     (parameterInfoChanged faux). Tracktion en tire un updateFromPlugin() asynchrone.
    // Sans le temps 1, les caches Tracktion d'un AU fraîchement chargé valent encore le défaut et la
    // reconstruction de la liste ne change rien : on ne reproduirait pas le défaut du patch 0035.
    juce::MemoryBlock own;
    pi->getStateInformation(own);
    if (own.getSize() > 0)
        pi->setStateInformation(own.getData(), (int)own.getSize());
    [self touchStateCache:ext];
    // Les événements de paramètre de l'AU ne parviennent pas toujours jusqu'à Tracktion pendant
    // cette courte fenêtre ; on remonte donc nous-mêmes les valeurs que JUCE vient de relire
    // (ce que fait valueChangedByPlugin à chaque événement), pour que les caches Tracktion soient
    // VRAIS avant la notification de programme — c'est la condition de la course réelle.
    {
        // La liste Tracktion = quelques paramètres propres au plugin (dry/wet…) PUIS ceux de l'instance
        // JUCE : on aligne par la fin.
        auto aps = ext->getAutomatableParameters();
        auto& jp = pi->getParameters();
        const int off = (int)aps.size() - (int)jp.size();
        if (off >= 0)
            for (int i = 0; i < (int)jp.size(); ++i)
                aps[i + off]->setParameter(jp[i]->getValue(), juce::sendNotification);
    }
    // Temps 2 DIFFÉRÉ : les événements de paramètre de l'AU sont livrés par la run loop principale ;
    // dans la course réelle, ils précèdent la notification de programme. On rend donc la main
    // avant de la poster, puis on retrouve le plugin par sa clé (il a pu être détruit entre-temps).
    const std::string key([pluginKey UTF8String]);
    const bool withParamInfo = paramInfo;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        auto it2 = _pluginMap.find(key);
        if (it2 == _pluginMap.end()) return;
        auto* ext2 = dynamic_cast<te::ExternalPlugin*>(it2->second.get());
        auto* pi2 = ext2 ? ext2->getAudioPluginInstance() : nullptr;
        if (!pi2) return;
        auto details = juce::AudioProcessorListener::ChangeDetails{}.withProgramChanged(true);
        if (withParamInfo) details = details.withParameterInfoChanged(true);
        pi2->updateHostDisplay(details);
    });
    return YES;
}

- (void)removePlugin:(NSString*)pluginKey fromObjectID:(NSString*)uuid {
    std::string pk([pluginKey UTF8String]);
    if ([self refuseForeignPluginKey:pk forHost:std::string([uuid UTF8String]) operation:"removePlugin"]) return;
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;
    [self teardownPluginLink:pk];  // retire les listeners AVANT de détruire le plugin
    _editorWindows.erase(pk);   // ferme l'éditeur si ouvert
    it->second->deleteFromParent();
    _pluginMap.erase(it);
    _pluginOwnerHost.erase(pk);
    NSLog(@"[OBJ] removePlugin: %@ from %@", pluginKey, uuid);
}

- (void)setPlugin:(NSString*)pluginKey enabled:(BOOL)enabled forObjectID:(NSString*)uuid {
    std::string pk([pluginKey UTF8String]);
    if ([self refuseForeignPluginKey:pk forHost:std::string([uuid UTF8String]) operation:"setPlugin"]) return;
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;
    it->second->setEnabled(enabled);
    [self refreshMonoFoldsForPluginKey:pk];
}

- (void)movePlugin:(NSString*)pluginKey toIndex:(int)toIndex forObjectID:(NSString*)uuid {
    std::string pk([pluginKey UTF8String]);
    if ([self refuseForeignPluginKey:pk forHost:std::string([uuid UTF8String]) operation:"movePlugin"]) return;
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return;
    auto pluginState = it->second->state;
    auto parentState = pluginState.getParent();
    if (!parentState.isValid()) return;
    int fromIndex = parentState.indexOf(pluginState);
    if (fromIndex < 0 || fromIndex == toIndex) return;
    parentState.moveChild(fromIndex, toIndex, nullptr);
    // Déclenche un rebuild du graphe audio si la lecture est active.
    // (Sans ça, objectOrderChanged() dans PluginList est un no-op et le DSP garde l'ancien ordre.)
    if (_edit) _edit->restartPlayback();
}

- (BOOL)pluginHasEditor:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return NO;
    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext) return NO;
    auto* instance = ext->getAudioPluginInstance();
    return instance ? (BOOL)instance->hasEditor() : NO;
}

// Prépare À LA MAIN un plugin externe que le graphe de lecture n'a pas (encore) préparé, avant
// qu'on ouvre son éditeur. Les AU Soundtoys (DevilLoc, LittleRadiator…) construisent leur vue sur
// un état créé par AudioUnitInitialize : sans lui, un clic dans la fenêtre déréférence NULL, ou
// createView plante. Or le graphe ne prépare qu'un plugin qu'il contient ET dont le contexte de
// lecture est alloué : un plugin tout juste inséré (graphe reconstruit en différé), bypassé (exclu
// du graphe, EditNodeBuilder) ou sur un instrument de groupe à container vide n'est pas préparé.
// `baseClassNeedsInitialising()` = jamais initialisé par le graphe (compteur à 0). `initialise`
// est appelé en direct (pas `baseClassInitialise`) : le compteur du graphe reste intact, et
// ExternalPlugin::initialise ne refait le prepareToPlay que si la fréquence ou le bloc changent —
// idempotent, et sans double préparation quand le graphe prendra le relais.
// Retourne true si une préparation a été faite.
static bool objPrepareForEditor(te::ExternalPlugin& ext, te::Engine& engine) {
    if (!ext.getAudioPluginInstance() || !ext.baseClassNeedsInitialising()) return false;
    auto& dm = engine.getDeviceManager();
    ext.initialise({ te::TimePosition(), dm.getSampleRate() > 0 ? dm.getSampleRate() : 48000.0,
                     dm.getBlockSize() > 0 ? dm.getBlockSize() : 512 });
    return true;
}

// La fenêtre d'un éditeur natif, posée à l'écran (@see OBJEngineShared.h : les deux moteurs s'en servent).
juce::DocumentWindow* objMakePluginEditorWindow(const std::string& key, const juce::String& title, juce::AudioProcessorEditor* editor,
                                                bool isARA, bool floating, NSInteger colorHex,
                                                const std::vector<juce::Component*>& open, std::function<void()> onClose) {
    NSString* nsKey = [NSString stringWithUTF8String:key.c_str()];
    juce::Colour accent((juce::uint8)((colorHex >> 16) & 0xFF),
                        (juce::uint8)((colorHex >> 8) & 0xFF),
                        (juce::uint8)(colorHex & 0xFF));
    // La bande Sidechain (ou rien) : demandée MAINTENANT, l'instance étant chargée.
    NSView* accessory = gPluginEditorAccessoryProvider ? gPluginEditorAccessoryProvider(nsKey) : nil;
    // Le menu des presets (pas pour une source ARA : Melodyne n'est pas un réglage qu'on range).
    NSView* titleView = (!isARA && gPluginEditorTitleAccessoryProvider)
        ? gPluginEditorTitleAccessoryProvider(nsKey) : nil;
    auto* win = new OBJPluginEditorWindow(title, editor, accessory, titleView, std::move(onClose), floating, accent);
    win->editorKey = key;
    if (gPluginEditorLockViewProvider) win->setLockView(gPluginEditorLockViewProvider(nsKey));
    // Une fenêtre qui a déjà été ouverte rouvre OÙ ELLE ÉTAIT, sur le même écran (l'app rend un
    // cadre ramené dans une zone visible, et dit non pendant la pose d'une mosaïque : c'est elle
    // qui place alors, @see EditorTiling). Placée tout de suite, dans le tour de boucle qui la
    // crée : rien n'est encore peint à l'ancien endroit.
    bool placedFromMemory = false;
    if (gPluginEditorPlacementProvider) {
        if (auto* peer = win->getPeer()) {
            NSView* view = (__bridge NSView*) peer->getNativeHandle();
            NSWindow* nsw = view.window;
            NSPoint origin = NSZeroPoint;
            if (nsw && gPluginEditorPlacementProvider(nsKey, nsw.frame.size, &origin)) {
                [nsw setFrameOrigin:origin];
                placedFromMemory = true;
            }
        }
    }
    // Sinon, chaque fenêtre naît CENTRÉE : plusieurs éditeurs ouverts d'un coup (sélection multiple)
    // s'empileraient au même endroit. Celle qui tomberait pile sur une autre déjà ouverte (même
    // coin ou même centre) descend en cascade jusqu'à montrer sa propre barre de titre.
    if (!placedFromMemory) {
        auto overlaps = [&open](const juce::Rectangle<int>& r) {
            for (auto* w : open) {
                auto o = w->getBounds();
                if (o.getTopLeft().getDistanceFrom(r.getTopLeft()) < 2
                    || o.getCentre().getDistanceFrom(r.getCentre()) < 2) return true;
            }
            return false;
        };
        auto b = win->getBounds();
        for (int i = 0; i < 64 && overlaps(b); ++i) b.translate(24, 24);
        if (b != win->getBounds()) win->setBounds(b);
    }
    return win;
}

- (void)_doOpenPluginEditor:(NSString*)pluginKey attempt:(int)attempt colorHex:(NSInteger)colorHex {
    [self _doOpenEditorForKey:pluginKey araObjectID:nil attempt:attempt colorHex:colorHex];
}

// Ouvre l'éditeur natif d'un ExternalPlugin. `araObjectID` nil : plugin FX de _pluginMap (clé =
// ObjectPlugin.id). Sinon : la SOURCE ARA de l'objet — le plugin est celui du proxy ARA de son clip,
// la clé de fenêtre est celle que l'appelant a choisie, et le lien d'état (réservé aux plugins de
// _pluginMap) est sauté. @see -openARAEditorForObjectID:sourceKey:colorHex:
- (void)_doOpenEditorForKey:(NSString*)pluginKey araObjectID:(NSString* _Nullable)araObjectID
                    attempt:(int)attempt colorHex:(NSInteger)colorHex {
    std::string pk([pluginKey UTF8String]);
    const bool isARA = (araObjectID != nil);

    auto winIt = _editorWindows.find(pk);
    if (winIt != _editorWindows.end() && winIt->second) {
        winIt->second->toFront(true);
        return;
    }

    te::ExternalPlugin* ext = nullptr;
    if (isARA) {
        auto cit = _clipMap.find(std::string([araObjectID UTF8String]));
        if (cit == _clipMap.end()) return;
        auto proxy = cit->second->getARAProxy();
        if (!proxy || !proxy->isValid()) return;
        ext = proxy->getPlugin();
    } else {
        auto mapIt = _pluginMap.find(pk);
        if (mapIt == _pluginMap.end()) return;
        ext = dynamic_cast<te::ExternalPlugin*>(mapIt->second.get());
    }
    if (!ext) return;  // built-in → éditeur SwiftUI géré côté Swift

    // Le plugin doit être PRÉPARÉ avant qu'on ouvre son interface. Certains AU (Soundtoys :
    // Devil-Loc) construisent leur GUI sur des internes qui n'existent qu'après
    // AudioUnitInitialize : ouvrir l'éditeur avant ça donne une fenêtre qui déréférence NULL au
    // premier clic (crash dans le code du plugin, pas dans le nôtre). Or rien ne prépare les
    // plugins tant que le graphe de lecture n'est pas alloué — ce qui n'arrivait qu'au premier
    // play. On l'alloue donc ici, comme le ferait `play`, sans démarrer le transport.
    if (_edit && !_edit->getTransport().isPlayContextActive())
        _edit->getTransport().ensureContextAllocated();

    // Le plugin se charge de façon asynchrone : attendre que l'instance soit prête
    if (!ext->getAudioPluginInstance()) {
        if (attempt >= 20) {
            NSLog(@"[OBJ] openPluginEditor: timeout — instance jamais chargée pour %@", pluginKey);
            // Au journal aussi : sans ça, un plugin qui ne se charge pas donne un double-clic
            // qui n'ouvre rien et AUCUNE trace dans ~/Library/Logs/Objekat.
            OBJ_DIAG_PLUG(@"éditeur : abandon, instance jamais chargée — %@ (erreur : %s)",
                          pluginKey, ext->getLoadError().toRawUTF8());
            return;
        }
        NSLog(@"[OBJ] openPluginEditor: instance en cours de chargement, retry %d/20…", attempt + 1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            [self _doOpenEditorForKey:pluginKey araObjectID:araObjectID attempt:attempt + 1 colorHex:colorHex];
        });
        return;
    }

    auto* instance = ext->getAudioPluginInstance();
    if (!instance) {
        NSLog(@"[OBJ] openPluginEditor: instance nullptr après chargement pour %@", pluginKey);
        return;
    }

    if (!instance->hasEditor()) {
        NSLog(@"[OBJ] openPluginEditor: plugin sans éditeur GUI (%s)", instance->getName().toRawUTF8());
        return;
    }

    // Préparation à la main (cf. objPrepareForEditor) : tout plugin externe hors ARA — un instrument
    // de groupe à container vide, un plugin tout juste inséré, un plugin bypassé. Pas pendant un
    // chargement par lots (`_bulkLoadInhibitor`) : tout est créé, PUIS préparé — préparer un plugin
    // en plein chargement bloque UADx Opal (@see tickPluginStateReasserts). L'éditeur s'ouvre alors
    // comme avant ce correctif.
    if (!isARA && _engine && !_bulkLoadInhibitor && objPrepareForEditor(*ext, *_engine))
        NSLog(@"[OBJ] openPluginEditor: prepared by hand (%s)", instance->getName().toRawUTF8());

    auto* editor = instance->createEditorIfNeeded();
    if (!editor) {
        NSLog(@"[OBJ] openPluginEditor: createEditorIfNeeded → nil");
        return;
    }

    juce::String title = instance->getName();
    OBJEngineCore* rawSelf = self;
    std::vector<juce::Component*> open;
    for (auto& kv : _editorWindows) if (kv.second) open.push_back(kv.second.get());
    auto* win = static_cast<OBJPluginEditorWindow*>(objMakePluginEditorWindow(pk, title, editor, isARA, _pluginEditorsFloating, colorHex, open, [rawSelf, pk, isARA] {
        // « delete this » indirect (erase détruit la fenêtre + ce lambda + pk) :
        // on sort tout ce dont on a besoin sur la pile AVANT l'erase.
        OBJEngineCore* engineRef = rawSelf;
        std::string keyCopy = pk;
        NSString* nsKey = [NSString stringWithUTF8String:keyCopy.c_str()];
        // Dernière chance de la synchro d'état AVANT que la fenêtre ne parte : ce que la main
        // vient de régler dans l'éditeur (un switch que l'hôte ne voit pas) rejoint le groupe.
        if (!isARA) [engineRef syncLinkedStateFrom:keyCopy force:YES];
        engineRef->_araEditorObjectByKey.erase(keyCopy);
        engineRef->_editorWindows.erase(keyCopy);
        [engineRef updateLinkStateTimer];
        if (engineRef.onEditorVisibilityChanged) engineRef.onEditorVisibilityChanged(nsKey, NO);
    }));
    _editorWindows[pk].reset(win);
    if (isARA) {
        _araEditorObjectByKey[pk] = std::string([araObjectID UTF8String]);
        // La vue de l'éditeur suit l'objet : Melodyne montre CET objet, pas le dernier ouvert.
        if (auto cit = _clipMap.find(std::string([araObjectID UTF8String])); cit != _clipMap.end())
            if (auto proxy = cit->second->getARAProxy(); proxy && proxy->isValid())
                proxy->notifyViewSelection();
    } else {
        // Un éditeur ouvert sur un membre lié : la référence de la synchro d'état est ce que
        // l'instance a À L'OUVERTURE, et le minuteur se met à surveiller ce que la main va y changer.
        [self seedLinkStateBaseline:pk overwrite:YES];
    }
    [self updateLinkStateTimer];
    if (self.onEditorVisibilityChanged) self.onEditorVisibilityChanged(pluginKey, YES);
    NSLog(@"[OBJ] openPluginEditor: '%s' ouvert", title.toRawUTF8());
}

- (void)openPluginEditor:(NSString*)pluginKey colorHex:(NSInteger)colorHex {
    [self _doOpenPluginEditor:pluginKey attempt:0 colorHex:colorHex];
}

- (void)closePluginEditor:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    [self touchStateCacheForKey:pluginKey];   // réglé dans l'éditeur puis fermé avant le geste
    if (_editorWindows.count(pk) && !_araEditorObjectByKey.count(pk))
        [self syncLinkedStateFrom:pk force:YES];   // avant l'erase
    _araEditorObjectByKey.erase(pk);
    const bool closed = _editorWindows.erase(pk) > 0;
    [self updateLinkStateTimer];
    if (closed && self.onEditorVisibilityChanged)
        self.onEditorVisibilityChanged(pluginKey, NO);
}

- (nullable NSWindow*)pluginEditorNSWindow:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _editorWindows.find(pk);
    if (it == _editorWindows.end() || !it->second) return nil;
    auto* peer = it->second->getPeer();
    if (!peer) return nil;
    NSView* view = (__bridge NSView*)peer->getNativeHandle();
    return view.window;
}

- (BOOL)isPluginEditorOpen:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _editorWindows.find(pk);
    return it != _editorWindows.end() && it->second != nullptr;
}

- (int)pluginInstanceState:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return 0;

    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext) return 2;  // built-in = toujours prêt

    juce::String err = ext->getLoadError();
    if (!err.isEmpty()) return 3;  // erreur

    return ext->getAudioPluginInstance() ? 2 : 1;  // prêt ou en chargement
}

- (void)diagnosePlugin:(NSString*)identifier format:(NSString*)format name:(NSString*)name {
    auto& fmgr = _engine->getPluginManager().pluginFormatManager;
    juce::String idStr(juce::String::fromUTF8([identifier UTF8String]));
    juce::String fmtStr(juce::String::fromUTF8([format UTF8String]));

    NSLog(@"[DIAG-PLUG] ══════════════════════════════════════");
    NSLog(@"[DIAG-PLUG] Plugin : '%@' [%@] id='%@'", name, format, identifier);
    NSLog(@"[DIAG-PLUG] ──────────────────────────────────────");

    // ── Q1 : formats enregistrés ──────────────────────────────────────────
    NSLog(@"[DIAG-PLUG] Q1 — Formats dans PluginFormatManager : %d", fmgr.getNumFormats());
    bool formatFound = false;
    for (int i = 0; i < fmgr.getNumFormats(); i++) {
        auto* fmt = fmgr.getFormat(i);
        if (!fmt) continue;
        bool match = (fmt->getName() == fmtStr);
        NSLog(@"[DIAG-PLUG]   [%d] '%s' %s", i, fmt->getName().toRawUTF8(), match ? "← CHERCHÉ ✓" : "");
        if (match) formatFound = true;
    }
    if (!formatFound)
        NSLog(@"[DIAG-PLUG]   ⚠️  Format '%@' ABSENT du PluginFormatManager ← cause probable", format);

    // ── Q2 : findAllTypesForFile ──────────────────────────────────────────
    NSLog(@"[DIAG-PLUG] Q2 — findAllTypesForFile('%@')", identifier);
    juce::PluginDescription bestDesc;
    bool gotDesc = false;
    for (int i = 0; i < fmgr.getNumFormats(); i++) {
        auto* fmt = fmgr.getFormat(i);
        if (!fmt || fmt->getName() != fmtStr) continue;
        juce::OwnedArray<juce::PluginDescription> types;
        fmt->findAllTypesForFile(types, idStr);
        NSLog(@"[DIAG-PLUG]   → %d type(s)", types.size());
        for (auto* d : types) {
            NSLog(@"[DIAG-PLUG]     name='%s' uid=%d fmt='%s' id='%s'",
                  d->name.toRawUTF8(), d->uniqueId,
                  d->pluginFormatName.toRawUTF8(),
                  d->fileOrIdentifier.toRawUTF8());
            if (!gotDesc) { bestDesc = *d; gotDesc = true; }
        }
        if (types.isEmpty())
            NSLog(@"[DIAG-PLUG]   ⚠️  Aucun type retourné — identifiant non reconnu par ce format");
        break;
    }

    // ── Q3 : ValueTree produit par ExternalPlugin::create ────────────────
    NSLog(@"[DIAG-PLUG] Q3 — ValueTree ExternalPlugin::create");
    {
        juce::PluginDescription descForTree = gotDesc ? bestDesc : juce::PluginDescription{};
        if (!gotDesc) {
            descForTree.name             = juce::String::fromUTF8([name UTF8String]);
            descForTree.pluginFormatName = fmtStr;
            descForTree.fileOrIdentifier = idStr;
        }
        auto tree = te::ExternalPlugin::create(*_engine, descForTree);
        auto xmlStr = tree.toXmlString();
        NSLog(@"[DIAG-PLUG]   ValueTree:\n%s", xmlStr.toRawUTF8());
    }

    // ── Q4 : createPluginInstance direct ─────────────────────────────────
    NSLog(@"[DIAG-PLUG] Q4 — createPluginInstance direct (sans Tracktion)");
    if (gotDesc) {
        juce::String errMsg;
        auto instance = fmgr.createPluginInstance(bestDesc, 44100.0, 512, errMsg);
        if (instance) {
            NSLog(@"[DIAG-PLUG]   ✓ Instance créée directement : '%s' hasEditor=%s",
                  instance->getName().toRawUTF8(),
                  instance->hasEditor() ? "OUI" : "NON");
        } else {
            NSLog(@"[DIAG-PLUG]   ✗ Échec createPluginInstance : '%s'", errMsg.toRawUTF8());
        }
    } else {
        NSLog(@"[DIAG-PLUG]   — ignoré (pas de description valide depuis Q2)");
    }

    NSLog(@"[DIAG-PLUG] ══════════════════════════════════════");
}

- (void)diagnosVST3Load:(NSString*)bundlePath {
    NSLog(@"[DIAG-VST3] ── Diagnostic dlopen pour : %@", bundlePath);

    // 1. Bundle présent ?
    BOOL isDir = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:bundlePath isDirectory:&isDir];
    NSLog(@"[DIAG-VST3] Bundle existe=%@ isDir=%@", exists ? @"OUI" : @"NON", isDir ? @"OUI" : @"NON");
    if (!exists) return;

    // 2. Trouver le binaire dans Contents/MacOS/
    NSString* macosDir = [bundlePath stringByAppendingPathComponent:@"Contents/MacOS"];
    NSArray* binaries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:macosDir error:nil];
    NSLog(@"[DIAG-VST3] Contents/MacOS → %@", binaries ?: @"(dossier introuvable)");

    NSString* binaryPath = nil;
    if (binaries.count > 0) {
        binaryPath = [macosDir stringByAppendingPathComponent:binaries.firstObject];
    }

    if (!binaryPath) {
        NSLog(@"[DIAG-VST3] Aucun binaire trouvé dans Contents/MacOS");
        return;
    }

    // 3. Architecture du binaire
    NSTask* task = [NSTask new];
    task.launchPath = @"/usr/bin/file";
    task.arguments = @[binaryPath];
    NSPipe* pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError  = pipe;
    @try {
        [task launch];
        [task waitUntilExit];
        NSData* data = [[pipe fileHandleForReading] readDataToEndOfFile];
        NSString* output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        NSLog(@"[DIAG-VST3] file: %@", [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]);
    } @catch (NSException* e) {
        NSLog(@"[DIAG-VST3] Impossible d'exécuter 'file': %@", e.reason);
    }

    // 4. Tentative dlopen directe
    dlerror(); // clear
    void* handle = dlopen([binaryPath UTF8String], RTLD_LAZY | RTLD_LOCAL);
    if (handle) {
        NSLog(@"[DIAG-VST3] dlopen réussi ✓ — le binaire se charge correctement");
        // Vérifier la présence du symbole GetPluginFactory (requis VST3)
        void* factory = dlsym(handle, "GetPluginFactory");
        NSLog(@"[DIAG-VST3] GetPluginFactory=%s", factory ? "TROUVÉ ✓" : "ABSENT ✗");
        dlclose(handle);
    } else {
        const char* err = dlerror();
        NSLog(@"[DIAG-VST3] dlopen ÉCHEC ✗ — %s", err ? err : "(erreur inconnue)");
    }
    NSLog(@"[DIAG-VST3] ─────────────────────────────────────");
}

- (NSString* _Nullable)pluginLoadError:(NSString*)pluginKey {
    std::string pk([pluginKey UTF8String]);
    auto it = _pluginMap.find(pk);
    if (it == _pluginMap.end()) return nil;

    auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get());
    if (!ext) return nil;

    juce::String err = ext->getLoadError();
    if (err.isEmpty()) return nil;
    return [NSString stringWithUTF8String:err.toRawUTF8()];
}

// MARK: - ÉTAPE 2 : compilateur déclaratif

// Résout la PLUGIN ValueTree pour un descripteur d'inspecteur (même logique que -addPlugin:
// mais SANS insertion). Keeper : le compilateur s'en sert pour créer les Plugin::Ptr du rack.
- (juce::ValueTree)resolvedPluginTreeForInfo:(NSDictionary*)pluginInfo
                                    stateXML:(NSString* _Nullable)stateXML {
    NSString* identifier = pluginInfo[@"identifier"];
    NSString* format     = pluginInfo[@"format"];
    NSString* pluginName = pluginInfo[@"name"] ?: @"?";
    if (!identifier || !format) return {};

    juce::String fmtStr(juce::String::fromUTF8([format UTF8String]));
    juce::String idStr(juce::String::fromUTF8([identifier UTF8String]));

    // Restauration directe depuis l'état sauvé (round-trip Tracktion).
    if (stateXML.length > 0) {
        if (auto xml = juce::parseXML(juce::String::fromUTF8([stateXML UTF8String]))) {
            juce::ValueTree saved = juce::ValueTree::fromXml(*xml);
            [self freshenItemIDsInTree:saved];   // sinon on vole son id à l'instance source
            if (saved.isValid() && saved.hasType(juce::Identifier("PLUGIN")))
                return saved;
        }
    }

    if ([format isEqualToString:@"VST3"]) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:identifier]) {
            NSLog(@"[RACK] resolve: bundle VST3 introuvable: %@", identifier);
            return {};
        }
    }

    if ([format isEqualToString:@"TracktionInternal"]) {
        juce::ValueTree pt("PLUGIN");
        pt.setProperty("type", idStr, nullptr);
        return pt;
    }

    // External (AU/VST3) : cache knownPluginList → findAllTypesForFile → fallback minimal.
    auto& kl = _engine->getPluginManager().knownPluginList;
    juce::PluginDescription foundDesc;
    bool found = false;
    for (int i = 0; i < kl.getNumTypes(); i++) {
        auto* d = kl.getType(i);
        if (!d || d->pluginFormatName != fmtStr) continue;
        bool match = (d->fileOrIdentifier == idStr);
        if (!match && fmtStr == "AudioUnit") {
            juce::String bare = d->fileOrIdentifier.fromLastOccurrenceOf(":", false, false)
                                                   .fromLastOccurrenceOf("/", false, false);
            juce::String queryBare = idStr.fromLastOccurrenceOf(":", false, false)
                                          .fromLastOccurrenceOf("/", false, false);
            match = (bare == queryBare && !bare.isEmpty());
        }
        if (match) { foundDesc = *d; found = true; break; }
    }

    if ([format isEqualToString:@"AudioUnit"] || [format isEqualToString:@"VST3"]) {
        auto& fmgr = _engine->getPluginManager().pluginFormatManager;
        for (int fi = 0; fi < fmgr.getNumFormats(); fi++) {
            auto* fmt = fmgr.getFormat(fi);
            if (!fmt || fmt->getName() != fmtStr) continue;
            juce::String searchId = (fmtStr == "AudioUnit" && !idStr.startsWith("AudioUnit:"))
                                    ? "AudioUnit:" + idStr : idStr;
            juce::OwnedArray<juce::PluginDescription> realTypes;
            fmt->findAllTypesForFile(realTypes, searchId);
            if (!realTypes.isEmpty()) {
                foundDesc = *realTypes[0];
                juce::String targetName(juce::String::fromUTF8([pluginName UTF8String]));
                for (auto* rd : realTypes) if (rd->name == targetName) { foundDesc = *rd; break; }
                kl.addType(foundDesc);
                [self savePluginCache];
                found = true;
            } else if (fmtStr == "AudioUnit" && objAUv3Description(idStr, foundDesc)) {
                // AUv3 : JUCE ne rend rien sur ce thread (@see objAUv3Description).
                kl.addType(foundDesc);
                [self savePluginCache];
                found = true;
            }
            break;
        }
    }

    if (!found || foundDesc.fileOrIdentifier.isEmpty()) {
        foundDesc.name              = juce::String::fromUTF8([pluginName UTF8String]);
        foundDesc.pluginFormatName  = fmtStr;
        foundDesc.fileOrIdentifier  = idStr;
        foundDesc.uniqueId          = 0;
        foundDesc.numInputChannels  = 2;
        foundDesc.numOutputChannels = 2;
    }

    return te::ExternalPlugin::create(*_engine, foundDesc);
}

// MARK: - Sonde d'ordre de chaîne FX
//
// Ce que le modèle demande est une chose, ce que la plugin-list contient VRAIMENT en est une
// autre — et c'est là que se voit un décalage d'ordre : un FX passé derrière son gain de voie, la
// chaîne user passée derrière le fader. Le synoptique, lui, dessine le modèle : il ne peut pas
// démentir le moteur.
//
// Coupée par défaut, allumée par OBJ_FX_DUMP=1 dans l'environnement (Xcode : Run ▸ Arguments ▸
// Environment Variables). Lue par variable d'env et non par macro de compilation, exprès : c'est
// en Release qu'on écoute, et c'est là qu'il faut pouvoir regarder.
static bool objFxDumpEnabled() {
    static const bool on = juce::SystemStats::getEnvironmentVariable("OBJ_FX_DUMP", "0")
                             .trim().getIntValue() != 0;
    return on;
}

// Journalise une plugin-list dans l'ordre où le moteur la traversera, en descendant dans les
// branches d'un bloc parallèle. `role` nomme chaque plugin : pluginKey du modèle pour un FX user,
// rôle (fader/fenêtre/instrument/…) pour les plugins de service.
static void objDumpPluginList(te::PluginList& pl,
                              const std::unordered_map<const te::Plugin*, std::string>& role,
                              int depth) {
    const std::string pad(4 + depth * 4, ' ');
    int i = 0;

    for (auto p : pl) {
        if (!p) { ++i; continue; }

        juce::String line;
        line << pad.c_str() << i << "  " << p->getName() << " [" << p->getPluginType() << "]";

        if (auto* g = dynamic_cast<te::ObjGainPlugin*>(p))
            line << juce::String::formatted(" %+.1f dB", g->getGainDb());
        if (!p->isEnabled())
            line << " (bypass)";
        if (const double latency = p->getLatencySeconds(); latency > 0.0)
            line << juce::String::formatted(" +%.1f ms", latency * 1000.0);

        auto it = role.find(p);
        line << "  ← " << (it != role.end() ? it->second.c_str() : "(hors modèle)");
        NSLog(@"[FX] %s", line.toRawUTF8());

        if (auto* block = dynamic_cast<te::ObjParallelBlockPlugin*>(p)) {
            const int branches = block->getNumBranches();
            for (int b = 0; b < branches; ++b) {
                if (auto* branch = block->getBranch(b)) {
                    NSLog(@"[FX] %s  ├ branche %d/%d — %d plugin(s)",
                          pad.c_str(), b + 1, branches, branch->size());
                    objDumpPluginList(*branch, role, depth + 1);
                }
            }
        }

        ++i;
    }
}

// Compile une série de l'arbre modèle dans `pl`, juste avant `anchor` (la fin du segment user pour
// la chaîne hôte — @see userSegmentEndAnchorForKey:in: —, gain de voie pour une branche ; nullptr →
// en fin de liste). Réentrante : un bloc
// parallèle devient un ObjParallelBlockPlugin et la fonction se rappelle sur la PluginList de
// chacune de ses branches.
//
// `order` accumule TOUTES les clés posées, à tous les niveaux — c'est le bookkeeping qui
// permettra de retrouver et détruire ces plugins plus tard. Les enfants d'un bloc y sont
// poussés AVANT son porteur : la purge détruit ainsi le contenu avant le contenant.
- (void)compileSeries:(const CompileSeries&)series
                 into:(te::PluginList&)pl
               anchor:(te::Plugin::Ptr)anchor
                order:(std::vector<std::string>&)order
               failed:(NSMutableArray<NSString*>*)failed {
    std::vector<std::string> here;   // clés de CE niveau, dans l'ordre du modèle

    for (auto& n : series) {
        if (n.key.empty()) continue;

        // A key another host's live chain still holds (a duplicated plugin id): neither reuse nor
        // move it, and claim it neither in `order` nor in `here` — this host's cleanup must never
        // destroy the other host's instance. Not added to `failed` either: Swift would drop the
        // plugin from the model, and the model is what a repaired save should keep.
        if ([self isPluginKeyHeldByAnotherHost:n.key]) continue;

        // A choice of channel on a cable: an ObjChannelMode laid at its place, in the order of the model
        // (pick, then the plugin's IN fold, the plugin, its OUT fold). Created once, kept across compiles
        // (an undo patches the mode in place), switched off with its bin. A mode of 0 (an unknown word)
        // is the pass-through of the plugin itself.
        if (n.isPick) {
            te::Plugin::Ptr p;
            if (auto pit = _pluginMap.find(n.key); pit != _pluginMap.end()) p = pit->second;
            if (p && !dynamic_cast<te::ObjChannelModePlugin*>(p.get())) {
                // The key was a plugin's (a retouched file): never turn it into a pick under its feet.
                NSLog(@"[FX] compile: pick '%s' has the key of another plugin — ignored", n.key.c_str());
                continue;
            }
            if (!p) {
                p = pl.insertPlugin(te::ObjChannelModePlugin::create(), indexBefore(pl, anchor));
                if (!p) {
                    // Refused (the list is full): not `failed` — the model keeps the pick, the next
                    // compile lays it.
                    NSLog(@"[FX] compile: pick '%s' refused", n.key.c_str());
                    continue;
                }
                _pluginMap[n.key] = p;
            }
            if (auto* cm = dynamic_cast<te::ObjChannelModePlugin*>(p.get())) cm->setMode(n.pickMode);
            p->setEnabled(n.enabled);
            order.push_back(n.key);
            here.push_back(n.key);
            continue;
        }

        if (n.isRack) {
            te::Plugin::Ptr carrier;
            if (auto pit = _pluginMap.find(n.key); pit != _pluginMap.end()) carrier = pit->second;
            if (!carrier) {
                carrier = pl.insertPlugin(te::ObjParallelBlockPlugin::create(), indexBefore(pl, anchor));
                if (!carrier) {
                    NSLog(@"[FX] compile: bloc parallèle '%s' refusé", n.key.c_str());
                    [failed addObject:[NSString stringWithUTF8String:n.key.c_str()]];
                    continue;
                }
                _pluginMap[n.key] = carrier;
            }

            auto* block = dynamic_cast<te::ObjParallelBlockPlugin*>(carrier.get());
            if (!block) continue;

            const int wantedBranches = (int)n.voices.size();
            while (block->getNumBranches() < wantedBranches) block->addBranch();
            while (block->getNumBranches() > wantedBranches) block->removeBranch(block->getNumBranches() - 1);

            for (size_t i = 0; i < n.voices.size(); ++i) {
                te::PluginList* branch = block->getBranch((int)i);
                if (!branch) continue;

                // Gain de voie en FIN de branche : il sert aussi d'ancre d'insertion, ce qui
                // garde la chaîne de la voie devant lui sans avoir à compter les index.
                const std::string wk = voiceGainKey(n.key, i);
                te::Plugin::Ptr wet;
                if (auto wit = _pluginMap.find(wk); wit != _pluginMap.end()) wet = wit->second;
                if (!wet) {
                    wet = branch->insertPlugin(te::ObjGainPlugin::create(), branch->size());
                    if (wet) _pluginMap[wk] = wet;
                }
                if (auto* g = dynamic_cast<te::ObjGainPlugin*>(wet.get()))
                    g->setGainDb(i < n.wetDb.size() ? n.wetDb[i] : 0.0f);

                [self compileSeries:n.voices[i] into:*branch anchor:wet order:order failed:failed];

                if (wet) order.push_back(wk);
            }

            order.push_back(n.key);   // après son contenu
            here.push_back(n.key);
            continue;
        }

        const std::string& pk = n.key;
        if (_pluginMap.find(pk) == _pluginMap.end()) {
            juce::ValueTree vt = [self resolvedPluginTreeForInfo:n.info
                                                        stateXML:n.info[@"stateXML"]];
            if (!vt.isValid()) {
                NSLog(@"[FX] compile: '%s' non résolu — ignoré", pk.c_str());
                [failed addObject:[NSString stringWithUTF8String:pk.c_str()]];
                continue;
            }
            // CONSIGNE, comme pour addPlugin : un FX retiré à l'identique (retour sur un onglet,
            // aller-retour d'un geste) se reprend vivant au lieu d'être rechargé.
            te::Plugin::Ptr p;
            bool fromParking = false;
            if (auto parked = [self takeParkedPluginMatching:vt]) {
                p = pl.insertPlugin(parked->state, indexBefore(pl, anchor));
                if (p) {
                    fromParking = true;
                    // Ré-applique l'état demandé (et programme la ré-affirmation) : l'instance
                    // consignée peut avoir bougé depuis que son arbre a été lu.
                    [self reassertWantedState:vt onTakenPlugin:p];
                }
            }
            if (!p) p = pl.insertPlugin(vt, indexBefore(pl, anchor));
            OBJ_DIAG_PLUG(@"pont : chaîne « %@ » format=%@ chemin=%@ clé=%.8s → %s%s",
                          n.info[@"name"] ?: @"?", n.info[@"format"] ?: @"?",
                          n.info[@"identifier"] ?: @"?", pk.c_str(),
                          p ? "inséré" : "REFUSÉ", fromParking ? " (repris de la consigne)" : "");
            if (!p) {
                NSLog(@"[FX] compile: insertion refusée pour '%s'", pk.c_str());
                [failed addObject:[NSString stringWithUTF8String:pk.c_str()]];
                continue;
            }
            _pluginMap[pk] = p;
            [self attachProbeIfWanted:pk plugin:p];
            // Certains AU refusent leur état tant qu'ils ne sont pas préparés → on revérifie plus tard.
            // (Une instance reprise de la consigne l'a déjà fait dans reassertWantedState:.)
            if (!fromParking) [self schedulePluginStateReassert:p fromTree:vt];
        }
        if (auto pit = _pluginMap.find(pk); pit != _pluginMap.end())
            pit->second->setEnabled(n.enabled);

        // The fold (@see OBJMonoFoldPlugin.h): its IN half just before the plugin, its OUT half just after,
        // in the order `here` gives the reordering pass below — laid only where a half has something to
        // do (`objMonoFoldHalfFits`), removed where it no longer has. An instance still loading keeps what
        // it had and is looked at again once loaded (`_monoFoldPending`).
        if (n.fold != 0) _monoFoldWanted[pk] = n.fold;
        else             _monoFoldWanted.erase(pk);
        if (n.fold != 0) {
            const std::string inKey = monoFoldKey(pk, (int)te::ObjMonoFoldPlugin::inHalf);
            const std::string outKey = monoFoldKey(pk, (int)te::ObjMonoFoldPlugin::outHalf);
            te::Plugin* target = nullptr;
            if (auto pit = _pluginMap.find(pk); pit != _pluginMap.end()) target = pit->second.get();
            const bool loaded = target && objPluginIsLoaded(*target);
            if (target && !loaded) _monoFoldPending.insert(pk);
            else                   _monoFoldPending.erase(pk);
            for (const auto& [fk, half] : { std::make_pair(inKey, (int)te::ObjMonoFoldPlugin::inHalf),
                                            std::make_pair(outKey, (int)te::ObjMonoFoldPlugin::outHalf) }) {
                auto fit = _pluginMap.find(fk);
                if (loaded && !(target && objMonoFoldHalfFits(*target, half, n.fold))) {
                    if (fit != _pluginMap.end()) {
                        if (fit->second) fit->second->deleteFromParent();
                        _pluginOwnerHost.erase(fk);
                        _pluginMap.erase(fit);
                    }
                    continue;
                }
                if (fit == _pluginMap.end() && loaded)
                    if (auto f = pl.insertPlugin(te::ObjMonoFoldPlugin::create(half, n.fold), indexBefore(pl, anchor)))
                        _pluginMap[fk] = f;
                if (auto fit2 = _pluginMap.find(fk); fit2 != _pluginMap.end())
                    if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(fit2->second.get())) f->setMode(n.fold);
            }
            if (_pluginMap.count(inKey))  { order.push_back(inKey);  here.push_back(inKey); }
            order.push_back(pk);
            here.push_back(pk);
            if (_pluginMap.count(outKey)) { order.push_back(outKey); here.push_back(outKey); }
            continue;
        }

        // `left` (or no fold): the halves a previous fold laid go, here and now — a half laid lazily
        // (`syncMonoFoldHalvesForPluginKey:`) is in no chain's key list, so no orphan sweep would see it.
        _monoFoldPending.erase(pk);
        for (int half : { (int)te::ObjMonoFoldPlugin::inHalf, (int)te::ObjMonoFoldPlugin::outHalf }) {
            const std::string fk = monoFoldKey(pk, half);
            if (auto fit = _pluginMap.find(fk); fit != _pluginMap.end()) {
                if (fit->second) fit->second->deleteFromParent();
                _pluginOwnerHost.erase(fk);
                _pluginMap.erase(fit);
            }
        }

        order.push_back(pk);
        here.push_back(pk);
    }

    // Remettre CE niveau dans l'ordre du modèle : chaque plugin est reposé juste avant l'ancre,
    // dans l'ordre du modèle, ce qui restaure l'ordre voulu sans jamais détruire d'instance
    // (état, éditeur ouvert, link préservés). @see movePluginBefore, qui porte le décalage
    // d'index qu'il faut éviter ici.
    //
    // Rien n'est déplacé si l'ordre est DÉJÀ celui du modèle : un déplacement détache le plugin
    // de son arbre le temps de le reposer, ce qui réveille les listeners de Plugin (dont un
    // hideWindowForShutdown) et rebâtit son entrée de plugin-list. Le faire à chaque
    // recompilation pour rien, c'est du bruit sur le cas de loin le plus fréquent.
    if (![self plugins:here areInOrderIn:pl before:anchor])
        for (auto& pk : here)
            if (auto pit = _pluginMap.find(pk); pit != _pluginMap.end())
                movePluginBefore(pl, pit->second, anchor);

    // The folds read their neighbour: only now is it the right one.
    for (auto& pk : here)
        if (auto pit = _pluginMap.find(pk); pit != _pluginMap.end())
            if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(pit->second.get())) f->refreshActivity();
}

// A plugin's bypass changed, or its bus: the folds around it look again (@see OBJMonoFoldPlugin.h) —
// laid or removed (a bus that became mono-in, or stopped being), then their activity re-read.
- (void)refreshMonoFoldsForPluginKey:(const std::string&)pk {
    if ([self syncMonoFoldHalvesForPluginKey:pk] && _edit) _edit->restartPlayback();
    for (int half : { (int)te::ObjMonoFoldPlugin::inHalf, (int)te::ObjMonoFoldPlugin::outHalf })
        if (auto fit = _pluginMap.find(monoFoldKey(pk, half)); fit != _pluginMap.end())
            if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(fit->second.get())) f->refreshActivity();
}

// Lays or removes the halves of `pk`'s fold IN PLACE, beside the plugin, outside a compile (the compile
// does the same in its own pass). True when the list changed. An instance still loading is left alone.
- (bool)syncMonoFoldHalvesForPluginKey:(const std::string&)pk {
    auto pit = _pluginMap.find(pk);
    if (pit == _pluginMap.end() || !pit->second) return false;
    te::Plugin& target = *pit->second;
    const auto wit = _monoFoldWanted.find(pk);
    const int mode = wit == _monoFoldWanted.end() ? 0 : wit->second;
    if (mode != 0 && !objPluginIsLoaded(target)) { _monoFoldPending.insert(pk); return false; }
    _monoFoldPending.erase(pk);
    bool changed = false;
    for (int half : { (int)te::ObjMonoFoldPlugin::inHalf, (int)te::ObjMonoFoldPlugin::outHalf }) {
        const std::string fk = monoFoldKey(pk, half);
        auto fit = _pluginMap.find(fk);
        const bool need = mode != 0 && objMonoFoldHalfFits(target, half, mode);
        if (!need) {
            if (fit != _pluginMap.end()) {
                if (fit->second) fit->second->deleteFromParent();
                _pluginOwnerHost.erase(fk);
                _pluginMap.erase(fit);
                changed = true;
            }
            continue;
        }
        if (fit != _pluginMap.end()) {
            if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(fit->second.get())) f->setMode(mode);
            continue;
        }
        auto* list = target.getOwnerList();
        const int at = list ? list->indexOf(&target) : -1;
        if (at < 0) continue;
        if (auto f = list->insertPlugin(te::ObjMonoFoldPlugin::create(half, mode),
                                        half == (int)te::ObjMonoFoldPlugin::inHalf ? at : at + 1)) {
            _pluginMap[fk] = f;
            changed = true;
        }
    }
    return changed;
}

// Folds whose plugin was still loading at the compile: laid as soon as it has loaded, then ONE rebuild.
// Called by the latency tick, like the pending sidechain wires.
- (void)layPendingMonoFolds {
    if (_monoFoldPending.empty() || !_edit) return;
    bool any = false;
    const auto pending = _monoFoldPending;
    for (const auto& pk : pending) {
        auto pit = _pluginMap.find(pk);
        if (pit == _pluginMap.end() || !pit->second) { _monoFoldPending.erase(pk); continue; }
        if (!objPluginIsLoaded(*pit->second)) continue;
        if ([self syncMonoFoldHalvesForPluginKey:pk]) any = true;
        for (int half : { (int)te::ObjMonoFoldPlugin::inHalf, (int)te::ObjMonoFoldPlugin::outHalf })
            if (auto fit = _pluginMap.find(monoFoldKey(pk, half)); fit != _pluginMap.end())
                if (auto* f = dynamic_cast<te::ObjMonoFoldPlugin*>(fit->second.get())) f->refreshActivity();
    }
    if (any) _edit->restartPlayback();
}

// True when `pk` belongs to the live chain of a host OTHER than `hostKey`: its owner (the host that
// compiled it first, `_pluginOwnerHost`) is another one AND that owner's chain still lists it. A stale
// entry — owner gone, key dropped from its chain — answers NO, so the normal path runs exactly as it
// did before the guard existed. Only a duplicated plugin id (a file opened without repairing it) can
// make this answer YES: nothing else ever shares a key between two hosts.
- (BOOL)pluginKey:(const std::string&)pk isForeignTo:(const std::string&)hostKey {
    if (hostKey.empty()) return NO;
    auto oit = _pluginOwnerHost.find(pk);
    if (oit == _pluginOwnerHost.end() || oit->second == hostKey) return NO;
    auto cit = _objectChainMap.find(oit->second);
    if (cit == _objectChainMap.end()) return NO;
    const auto& keys = cit->second.pluginKeys;
    return std::find(keys.begin(), keys.end(), pk) != keys.end();
}

// The compile's own use of the test above: refuse (logged, counted) to reuse or move a key another
// host's live chain still holds. `_compilingHostKey` is the host being compiled.
- (BOOL)isPluginKeyHeldByAnotherHost:(const std::string&)pk {
    if (![self pluginKey:pk isForeignTo:_compilingHostKey]) return NO;
    NSLog(@"[FX] compile: '%s' already held by chain '%s' — duplicated plugin id, NOT moved",
          pk.c_str(), _pluginOwnerHost[pk].c_str());
    ++_foreignKeyRefusals;
    return YES;
}

// The same test for an operation addressed by (plugin key, host): when the key belongs to another
// host's chain, the operation must NOT reach its instance. In a project opened without repairing its
// duplicated plugin ids the key designates the instance of whichever host compiled it first, so
// removing, bypassing, moving or automating the "copy" of another host would act on the OWNER's
// plugin. Refused here instead: logged, counted (`foreignPluginKeyRefusals`), and the caller simply
// returns — the model keeps the user's intent, the owner's sound is never touched. Methods addressed
// by the key ALONE (`setPluginParam:`, `openPluginEditor:`, the link groups…) cannot tell the two
// apart and stay ambiguous on a duplicated id: documented, accepted.
- (BOOL)refuseForeignPluginKey:(const std::string&)pk
                       forHost:(const std::string&)hostKey
                     operation:(const char*)operation {
    if (![self pluginKey:pk isForeignTo:hostKey]) return NO;
    NSLog(@"[FX] %s: '%s' belongs to chain '%s' — duplicated plugin id, ignored",
          operation, pk.c_str(), _pluginOwnerHost[pk].c_str());
    ++_foreignKeyRefusals;
    return YES;
}

// Vrai si les plugins de `keys` occupent DÉJÀ `pl` dans cet ordre, tous devant `anchor` —
// l'invariant que la passe de remise en ordre doit établir. Les clés non résolues (plugin
// introuvable) sont sautées : elles n'ont rien à ordonner.
- (BOOL)plugins:(const std::vector<std::string>&)keys
   areInOrderIn:(te::PluginList&)pl
         before:(const te::Plugin::Ptr&)anchor {
    const int anchorIndex = anchor ? pl.indexOf(anchor.get()) : pl.size();
    int previous = -1;

    for (auto& pk : keys) {
        auto pit = _pluginMap.find(pk);
        if (pit == _pluginMap.end()) continue;

        const int i = pl.indexOf(pit->second.get());
        if (i < 0 || i <= previous) return NO;                 // absent de la liste, ou mal placé
        if (anchorIndex >= 0 && i > anchorIndex) return NO;    // passé derrière l'ancre
        previous = i;
    }

    return YES;
}

// Compile la chaîne FX user d'un objet dans sa plugin-list hôte.
//
// Disposition visée, de gauche à droite :
//   [ channel mode? | instrument? | FX… (étages de gain compris) | fader ObjGain | ObjWindowFade ]
// L'instrument (clip MIDI) et la queue (fader + fenêtre) sont posés ailleurs ; ici on ne
// touche qu'au segment user (devant le fader), qu'on réconcilie par pluginKey pour préserver les
// instances vivantes (état, éditeurs ouverts, paramètres, link), puis qu'on remet dans l'ordre.
// Plus de trims de début/fin depuis le format 25 : un gain avant/après les FX est un ÉTAGE DE GAIN
// du modèle, une feuille comme une autre (plan_synoptic_rework D1, B.0.3).
//
// `sendChains` (INC 3, docs/plan_sends_rework.md §D.2.A.h): the plugins each SEND of this object
// carries — `[{ "aux": <uuid>, "plugins": [<leaves>] }]`, one entry per send that carries some and is
// not refused. The compile owns that CONTENT (the bridge sync owns the route): it makes sure the send
// plugin exists (laid disabled if the sync has not come yet) and compiles the series INTO the send's
// own list, with the same reentrant code as a parallel branch. A send absent from `sendChains` has its
// list emptied by the clean-up pass (its keys are no longer wanted).
- (NSArray<NSString*>*)compileUserRackForObjectID:(NSString*)uuid
                                             tree:(NSArray<NSDictionary*>*)tree
                                       sendChains:(NSArray<NSDictionary*>*)sendChains {
    NSMutableArray<NSString*>* failed = [NSMutableArray array];  // pluginKeys non résolus
    if (!_edit) return failed;
    std::string key([uuid UTF8String]);

    te::PluginList* pl = [self userPluginListForKey:key];
    if (!pl) { NSLog(@"[FX] compile: objet '%@' introuvable", uuid); return failed; }

    auto& chain = _objectChainMap[key];

    CompileSeries root = parseCompileSeries(tree);

    // The sends' own plugins: leaves only (the model's rule — SendChain.sanitised; enforced here too,
    // a block in a send's list would be unfolded by the builder and nothing above knows it).
    std::vector<std::pair<std::string, CompileSeries>> sendSeries;
    for (NSDictionary* d in sendChains) {
        NSString* aux = d[@"aux"];
        if (![aux isKindOfClass:[NSString class]] || aux.length == 0) continue;
        CompileSeries leaves;
        for (auto& n : parseCompileSeries(d[@"plugins"] ?: @[]))
            if (!n.isRack && !n.isSend && !n.key.empty()) leaves.push_back(n);
        sendSeries.emplace_back(std::string([aux UTF8String]), std::move(leaves));
    }

    std::unordered_set<std::string> wantedKeys;
    collectCompileKeys(root, wantedKeys);
    for (auto& [aux, series] : sendSeries) collectCompileKeys(series, wantedKeys);

    // 1) Retirer les plugins qui ont disparu du modèle.
    for (auto& pk : chain.pluginKeys) {
        if (wantedKeys.count(pk)) continue;
        [self teardownPluginLink:pk];
        _editorWindows.erase(pk);
        if (auto pit = _pluginMap.find(pk); pit != _pluginMap.end()) {
            pit->second->deleteFromParent();
            _pluginMap.erase(pit);
        }
        // The fold halves of the plugin that goes (@see monoFoldKey) go with it. A half laid LAZILY
        // (`syncMonoFoldHalvesForPluginKey:`, once the plugin has loaded) is in no chain's key list, so
        // this pass would never have seen it: it stayed behind, orphan, until the project was reloaded.
        _monoFoldWanted.erase(pk);
        _monoFoldPending.erase(pk);
        for (int half : { (int)te::ObjMonoFoldPlugin::inHalf, (int)te::ObjMonoFoldPlugin::outHalf }) {
            const std::string fk = monoFoldKey(pk, half);
            if (auto fit = _pluginMap.find(fk); fit != _pluginMap.end()) {
                if (fit->second) fit->second->deleteFromParent();
                _pluginMap.erase(fit);
            }
            if (auto oit = _pluginOwnerHost.find(fk); oit != _pluginOwnerHost.end() && oit->second == key)
                _pluginOwnerHost.erase(oit);
        }
        if (auto oit = _pluginOwnerHost.find(pk); oit != _pluginOwnerHost.end() && oit->second == key)
            _pluginOwnerHost.erase(oit);
    }

    // 2) Créer / réutiliser / ordonner, récursivement : un bloc parallèle descend dans la
    //    PluginList de chacune de ses branches. Le segment user finit devant le fader (le gain de
    //    bus d'un stem, l'ancre du master ; en fin de liste avant que le fader n'existe).
    std::vector<std::string> newOrder;
    _compilingHostKey = key;
    [self compileSeries:root into:*pl anchor:[self userSegmentEndAnchorForKey:key in:*pl]
                  order:newOrder failed:failed];
    for (auto& [aux, series] : sendSeries) {
        if (series.empty()) continue;
        NSInteger outcome = 0;
        auto* send = [self bridgeSendFrom:key toAux:aux create:YES outcome:&outcome];
        if (!send) {
            // Not laid (the aux is not born yet, or the sender's list is full): nothing is
            // instantiated and nothing is reported as failed — the model keeps the plugins, the next
            // compile lays them. Instances that already exist keep their bookkeeping.
            NSLog(@"[FX] compile: send '%s' → '%s' not laid (%ld) — its %lu plugin(s) wait",
                  key.c_str(), aux.c_str(), (long)outcome, (unsigned long)series.size());
            for (auto& n : series) if (_pluginMap.count(n.key)) newOrder.push_back(n.key);
            continue;
        }
        [self compileSeries:series into:send->ensureChainList() anchor:te::Plugin::Ptr() order:newOrder failed:failed];
    }
    _compilingHostKey.clear();
    chain.pluginKeys = newOrder;
    for (auto& pk : newOrder) _pluginOwnerHost[pk] = key;

    // L'ordre de la racine, jetons d'envoi compris, puis la pose des envois : le compile vient de
    // reposer les plugins avant le fader, il a pu laisser un envoi du mauvais côté d'un voisin. Le
    // redémarrage ci-dessous porte ce déplacement éventuel.
    chain.rootOrder.clear();
    for (auto& n : root) {
        if (n.isSend) chain.rootOrder.push_back("@" + sendMapKey(key, n.sendAux));
        else if (!n.key.empty()) chain.rootOrder.push_back(n.key);
    }
    [self applySendPositionsForKey:key];

    NSLog(@"[FX] compile '%@' OK — %lu plugins", uuid, (unsigned long)newOrder.size());
    [self dumpChainOrderForKey:key in:*pl];

    // La reconstruction ci-dessous compense déjà la nouvelle latence : le veilleur ne doit pas
    // en redemander une seconde au tic suivant (cf. checkLatencyAndRebuild).
    _latencyResyncPending = true;
    _edit->restartPlayback();
    return failed;
}

// Journalise l'ordre RÉEL de la chaîne compilée d'un objet — à comparer au synoptique, qui montre
// le modèle. Coupée par défaut. @see objFxDumpEnabled.
- (void)dumpChainOrderForKey:(const std::string&)key in:(te::PluginList&)pl {
    if (!objFxDumpEnabled()) return;

    // Nommer chaque plugin : les FX user par leur pluginKey (la clé que le synoptique manipule),
    // les plugins de service par leur rôle. Ce qui reste anonyme n'appartient pas à cet objet.
    std::unordered_map<const te::Plugin*, std::string> role;
    for (auto& [pk, p] : _pluginMap)
        if (p) role[p.get()] = pk;

    if (auto it = _faderGainMap.find(key);  it != _faderGainMap.end()  && it->second)
        role[it->second.get()] = "fader";
    if (auto it = _windowFadeMap.find(key); it != _windowFadeMap.end() && it->second)
        role[it->second.get()] = "fenêtre + fades";
    if (auto it = _instrumentMap.find(key); it != _instrumentMap.end() && it->second)
        role[it->second.get()] = "instrument";

    NSLog(@"[FX] ── ordre réel de la chaîne '%s' — %d plugin(s) ──", key.c_str(), pl.size());
    objDumpPluginList(pl, role, 0);
}

// MARK: - VU par plugin (patch moteur 0042)

// Vu-mètre par plugin. Le rack d'autrefois câblait un LevelMeterPlugin derrière chaque plugin ; en
// chaîne linéaire cela doublait le nombre de plugins (et de nœuds) — d'où le bouchon d'un temps. La
// mesure est maintenant faite PAR le plugin (te::Plugin::objOutputMeasurer, RMS, en fin de
// PluginNode::process), seulement tant qu'un synoptique l'a demandée.
//
// `owner` = la vue qui s'enregistre ; elle donne l'ensemble COMPLET des clés qu'elle affiche (une liste
// vide la désenregistre). Ce qui est mesuré est l'union des ensembles de tous les propriétaires.
- (void)setMeteredPluginKeys:(NSArray<NSString*>*)keys forOwner:(NSString*)owner {
    if (!owner) return;
    const std::string o([owner UTF8String]);
    std::unordered_set<std::string> set;
    for (NSString* k in keys) if (k.length) set.insert(std::string([k UTF8String]));
    if (set.empty()) _meterOwners.erase(o);
    else             _meterOwners[o] = std::move(set);

    _meteredKeyUnion.clear();
    for (auto& [ow, ks] : _meterOwners) _meteredKeyUnion.insert(ks.begin(), ks.end());
    [self syncPluginMeters];
}

// Aligne les enregistrements de mesure sur (union des clés) × (_pluginMap). Idempotent, peu cher
// (quelques dizaines d'entrées). Un enregistrement est retiré quand sa clé n'est plus demandée, que
// la clé ne désigne plus de plugin, ou qu'elle en désigne un AUTRE (plugin remplacé, repris de la
// consigne sous une autre clé…) ; un enregistrement est créé pour toute clé demandée dont le plugin
// existe. Le drapeau du plugin n'est baissé que si plus aucun enregistrement ne le vise.
- (void)syncPluginMeters {
    std::vector<te::Plugin*> released;
    for (auto it = _pluginMeters.begin(); it != _pluginMeters.end(); ) {
        auto pit = _pluginMap.find(it->first);
        te::Plugin* cur = (pit != _pluginMap.end()) ? pit->second.get() : nullptr;
        te::Plugin* old = it->second.plugin.get();   // nul si le plugin est mort
        const bool keep = _meteredKeyUnion.count(it->first) && cur && old == cur;
        if (keep) { ++it; continue; }
        if (old) released.push_back(old);
        it = _pluginMeters.erase(it);                // le destructeur retire le Client
    }

    for (auto& pk : _meteredKeyUnion) {
        if (_pluginMeters.count(pk)) continue;
        auto pit = _pluginMap.find(pk);
        if (pit == _pluginMap.end() || !pit->second) continue;
        te::Plugin* p = pit->second.get();
        OBJPluginMeter rec;
        rec.plugin = p;
        rec.client = std::make_unique<te::LevelMeasurer::Client>();
        p->objOutputMeasurer.addClient(*rec.client);
        p->objOutputMeteringEnabled.store(true, std::memory_order_relaxed);
        _pluginMeters.emplace(pk, std::move(rec));
    }

    for (auto* old : released) {
        bool stillMetered = false;
        for (auto& [k, rec] : _pluginMeters) if (rec.plugin.get() == old) { stillMetered = true; break; }
        if (!stillMetered) old->objOutputMeteringEnabled.store(false, std::memory_order_relaxed);
    }
}

// Niveau (0..1) à la SORTIE d'un plugin, même échelle que les stems (max(L,R) en dB, -60..0 → 0..1).
// 0 quand : la clé n'est pas enregistrée, le plugin n'existe plus, appartient à la chaîne d'un autre
// hôte (id dupliqué), est désactivé / bypassé (rien n'est mesuré), ou que le transport est arrêté
// (sauf sur la piste cachée d'une ENTRÉE écoutée : elle vit à l'arrêt).
// La lecture VIDE le Client (getAndClear) : un cache de 15 ms par clé évite que deux vues qui
// interrogent la même clé ne se volent les crêtes.
- (float)audioLevelForPluginKey:(NSString*)pluginKey forObjectID:(NSString*)uuid {
    if (!_edit || !pluginKey) return 0.0f;
    const std::string pk([pluginKey UTF8String]);
    if (!_meteredKeyUnion.count(pk)) return 0.0f;
    // Test SILENCIEUX : refuseForeignPluginKey: journalise et compte à chaque appel, soit 30 fois par
    // seconde et par carte dans un projet à ids dupliqués.
    if (uuid && [self pluginKey:pk isForeignTo:std::string([uuid UTF8String])]) return 0.0f;

    auto pit = _pluginMap.find(pk);
    auto rit = _pluginMeters.find(pk);
    if (pit == _pluginMap.end() || !pit->second
        || rit == _pluginMeters.end() || rit->second.plugin.get() != pit->second.get()) {
        [self syncPluginMeters];     // plugin apparu ou remplacé depuis : attaché pour la prochaine lecture
        return 0.0f;
    }

    OBJPluginMeter& rec = rit->second;
    const double now = juce::Time::getMillisecondCounterHiRes();
    if (now - rec.lastReadMs < 15.0) return rec.lastValue;

    const float dB = std::max(rec.client->getAndClearAudioLevel(0).dB,
                              rec.client->getAndClearAudioLevel(1).dB);
    float v = std::max(0.0f, std::min(1.0f, (dB + 60.0f) / 66.0f));   // -60..+6 dBFS, @see VUScale.swift
    // The transport stopped means silence — except on an INPUT host's hidden track (a MIDI input heard through its
    // instrument, a card input monitored): it is live while the transport is stopped, that is the point of monitoring.
    // The host is the one the caller names (`uuid`); an instrument has no `_pluginOwnerHost` entry (it is not part of the
    // compiled series), so the owner map cannot be the test.
    BOOL live = [self isCurrentlyPlaying];
    if (!live && uuid) {
        const std::string hostKey([uuid UTF8String]);
        live = _midiInputTracks.count(hostKey) > 0 || _audioInputHosts.count(hostKey) > 0;
    }
    if (!pit->second->isEnabled() || !live) v = 0.0f;
    rec.lastReadMs = now;
    rec.lastValue  = v;
    return v;
}

// Ajuste à chaud le gain dB d'une voie de bloc parallèle, sans recompiler (pas de glitch en
// draguant, et c'est aussi ce qui porte le MUTE de voie : le modèle pousse un gain EFFECTIF).
//
// Le plugin visé est l'ObjGain de FIN de branche posé par compileSeries:, retrouvé par
// voiceGainKey() — l'id du bloc est unique dans l'Edit (hors projet à ids dupliqués : `uuid` sert
// alors à refuser un gain que la chaîne d'un AUTRE hôte tient — @see refuseForeignPluginKey:).
// Silencieux si le bloc n'a jamais été compilé ou si la voie n'existe pas : la valeur vit dans le
// modèle, la prochaine compilation la posera (cf. rackSpec / effectiveWetDb côté Swift).
- (void)setVoiceGain:(float)dB forBlockID:(NSString*)blockID voiceIndex:(int)vi objectID:(NSString*)uuid {
    if (!blockID || vi < 0) return;

    const std::string gk = voiceGainKey(std::string([blockID UTF8String]), (size_t)vi);
    if ([self refuseForeignPluginKey:gk forHost:std::string([uuid UTF8String]) operation:"setVoiceGain"]) return;
    auto it = _pluginMap.find(gk);
    if (it == _pluginMap.end()) return;

    if (auto* g = dynamic_cast<te::ObjGainPlugin*>(it->second.get()))
        g->setGainDb(dB);
}

// MARK: - Automations — courbes de paramètre
//
// @see la déclaration dans OBJEngineCore.h pour le contrat (remplacement en bloc, temps edit).

// MARK: Controller over automation (docs/plan_midi_mapping.md 2.9, INC 4)
//
// A MIDI controller that touches an automated parameter wins over its curve until the transport next STARTS rolling. No
// patch: Tracktion's own curve flag (`AutomationCurve::bypass`, an atomic) does it — `isEnabledAt` then answers false, the
// parameter keeps its EXPLICIT value (`currentParameterValue`, which the controller's write has just set through the
// ordinary setter) instead of reading the curve, both while rolling (`updateFromAutomationSources`) and at rest
// (`updateToFollowCurve`). The flag is a property of the curve's own tree: it survives `curve.clear()` (only the children go)
// but not a chain recompilation, hence the table `_automationOverrides` and its re-application at every push of a curve.
// It must never reach a RENDER (@see objClearCurveBypass), and never the model: it is a state of the session, not an edit.

static std::string objAutomationOverrideKey(NSString* uuid, OBJAutomationTarget target, NSString* targetKey, NSString* paramID) {
    return std::string(uuid ? [uuid UTF8String] : "") + "|" + std::to_string((int) target) + "|"
         + std::string(targetKey ? [targetKey UTF8String] : "") + "|" + std::string(paramID ? [paramID UTF8String] : "");
}

/// Raises or lowers the curve's `bypass`, writing only when it changes (a write is a tree notification). At REST the
/// parameter is then told to follow what it now follows — its explicit value (raised) or the curve at the head (lowered):
/// a write made just before can have been overtaken by a follow-the-curve pass that still saw the curve enabled, which
/// would leave `currentValue` on the curve's value while the flag says the controller rules (seen on a built-in's
/// parameter). Rolling, the audio thread does it at every block (`updateFromAutomationSources`).
static void objSetCurveBypass(te::Edit* edit, te::AutomatableParameter& param, bool on) {
    auto& curve = param.getCurve();
    if (curve.bypass.get() == on) return;
    curve.bypass = on;
    if (edit && !edit->getTransport().isPlaying())
        param.updateToFollowCurve(edit->getTransport().getPosition());
}

/// Removes the `bypass` of every curve of a COPY of the Edit's state — the render clones are made of `createCopy`, which
/// carries the flag a controller has raised. An export, a bake and a consolidation always render the automation.
static void objClearCurveBypass(juce::ValueTree& tree) {
    for (int i = tree.getNumChildren(); --i >= 0;) {
        juce::ValueTree child = tree.getChild(i);
        if (child.hasType(te::IDs::AUTOMATIONCURVE))
            child.removeProperty(te::IDs::bypass, nullptr);
        else
            objClearCurveBypass(child);
    }
}

// Retrouve le paramètre automatable visé par une cible d'automation. nil quand la chaîne n'a
// pas (encore) le plugin correspondant — fader d'un objet pas encore posé, envoi non câblé, plugin retiré depuis. Cas normal, pas une erreur : le modèle Swift fait foi
// et repoussera la courbe quand la cible existera (compileUserRack, syncBridge, syncAdd).
- (te::AutomatableParameter::Ptr)automatableParamForObject:(NSString*)uuid
                                                    target:(OBJAutomationTarget)target
                                                 targetKey:(NSString*)targetKey
                                                   paramID:(NSString*)paramID {
    if (!uuid) return {};
    const std::string key([uuid UTF8String]);

    te::Plugin::Ptr plugin;
    juce::String wantedID;

    switch (target) {
        case OBJAutomationTargetVolume:
        case OBJAutomationTargetPan:
            // Le fader mémorisé de l'objet — repère explicite, la chaîne porte d'autres ObjGain.
            if (auto it = _faderGainMap.find(key); it != _faderGainMap.end()) plugin = it->second;
            wantedID = (target == OBJAutomationTargetVolume) ? "gain" : "pan";
            break;

        case OBJAutomationTargetSend: {
            if (!targetKey) return {};
            const auto mk = sendMapKey(key, std::string([targetKey UTF8String]));
            if (auto bit = _bridgeSendMap.find(mk); bit != _bridgeSendMap.end()) plugin = bit->second;
            wantedID = "level";
            break;
        }

        case OBJAutomationTargetPlugin:
            // Étape 4 : les params de plugins USER. La cible est le plugin lui-même, pas l'objet
            // — le pluginKey est unique dans l'Edit, sauf dans un projet ouvert sans réparer ses
            // ids dupliqués : l'instance appartient alors à l'hôte qui l'a compilée d'abord, et la
            // courbe d'un autre objet ne doit jamais la piloter (@see refuseForeignPluginKey:).
            if (!targetKey || !paramID) return {};
            if ([self refuseForeignPluginKey:std::string([targetKey UTF8String]) forHost:key
                                   operation:"automation"]) return {};
            if (auto it = _pluginMap.find(std::string([targetKey UTF8String])); it != _pluginMap.end())
                plugin = it->second;
            wantedID = juce::String([paramID UTF8String]);
            break;
    }

    if (!plugin) return {};
    return plugin->getAutomatableParameterByID(wantedID);
}

- (void)setAutomationCurve:(NSArray<NSDictionary*>*)points
                 forObject:(NSString*)uuid
                    target:(OBJAutomationTarget)target
                 targetKey:(NSString*)targetKey
                   paramID:(NSString*)paramID {
    te::AutomatableParameter::Ptr param = [self automatableParamForObject:uuid
                                                                   target:target
                                                                targetKey:targetKey
                                                                  paramID:paramID];
    if (!param) return;

    // A controller holds over this parameter (INC 4): the flag is put back on whatever parameter this is NOW — a chain
    // recompiled since the controller moved has made a new one, whose curve reads again. Nothing to look up when no
    // controller holds anything, which is nearly always.
    if (!_automationOverrides.empty())
        objSetCurveBypass(_edit.get(), *param, _automationOverrides.count(objAutomationOverrideKey(uuid, target, targetKey, paramID)) > 0);

    auto& curve = param->getCurve();
    const int had = curve.getNumPoints();
    const NSUInteger want = points.count;

    // Le cas de TRÈS loin le plus fréquent : un paramètre sans automation, repoussé par une
    // resynchro de géométrie ou de mix. Sortir sec évite d'écrire dans le ValueTree — donc
    // d'armer le timer de recalcul de l'itérateur — pour rien.
    if (had == 0 && want == 0) return;

    // Remplacement EN BLOC : `clear` puis un `addPoint` par point. Pas de réconciliation fine —
    // une courbe fait quelques dizaines de points, et le moteur ne recalcule son itérateur
    // qu'une fois, sur un timer différé (@see AutomationCurveSource::triggerAsyncIteratorUpdate).
    // UndoManager NUL : l'annulation est tenue côté Swift, sur des instantanés du modèle.
    curve.clear(nullptr);

    const auto range = param->getValueRange();
    for (NSDictionary* p in points) {
        if (![p isKindOfClass:[NSDictionary class]]) continue;
        const double t = juce::jmax(0.0, [p[@"t"] doubleValue]);
        // Bornage sur la plage du PARAMÈTRE : le modèle Swift borne déjà sur la sienne, qui peut
        // être plus étroite (un envoi va de -60 à +6, le plugin de -96 à +12). C'est le garde-fou
        // du moteur, pas une conversion.
        const float v = juce::jlimit(range.getStart(), range.getEnd(), [p[@"v"] floatValue]);
        const float c = juce::jlimit(-1.0f, 1.0f, [p[@"c"] floatValue]);
        curve.addPoint(te::TimePosition::fromSeconds(t), v, c, nullptr);
    }

    // Courbe vidée : rien à forcer. L'itérateur tombe à nul au prochain tick et le paramètre
    // reprend sa valeur explicite — celle du dernier setGainDb/setLevelDb (@see
    // AutomatableParameter::updateToFollowCurve).
}

// A controller takes hold of an automated parameter (`on`), or lets go of it. Idempotent. The parameter is looked up NOW and
// the address is remembered, so a recompiled chain gets the flag back when its curve is next pushed.
- (void)setAutomationOverride:(BOOL)on
                    forObject:(NSString*)uuid
                       target:(OBJAutomationTarget)target
                    targetKey:(NSString*)targetKey
                      paramID:(NSString*)paramID {
    if (!uuid) return;
    const std::string key = objAutomationOverrideKey(uuid, target, targetKey, paramID);
    if (on) {
        OBJAutomationOverrideRec rec;
        rec.uuid = [uuid UTF8String];
        rec.target = target;
        rec.targetKey = targetKey ? [targetKey UTF8String] : "";
        rec.paramID = paramID ? [paramID UTF8String] : "";
        _automationOverrides[key] = rec;
    } else {
        _automationOverrides.erase(key);
    }
    if (auto param = [self automatableParamForObject:uuid target:target targetKey:targetKey paramID:paramID])
        objSetCurveBypass(_edit.get(), *param, on == YES);
}

// Every controller lets go: the curves rule again. What the transport's next start calls, and what a project load does.
- (void)clearAutomationOverrides {
    auto held = std::move(_automationOverrides);
    _automationOverrides.clear();
    for (auto& kv : held) {
        const auto& r = kv.second;
        NSString* uuid = [NSString stringWithUTF8String:r.uuid.c_str()];
        NSString* tk = r.targetKey.empty() ? nil : [NSString stringWithUTF8String:r.targetKey.c_str()];
        NSString* pid = r.paramID.empty() ? nil : [NSString stringWithUTF8String:r.paramID.c_str()];
        if (auto param = [self automatableParamForObject:uuid target:r.target targetKey:tk paramID:pid])
            objSetCurveBypass(_edit.get(), *param, false);
    }
}

- (NSInteger)automationOverrideCount { return (NSInteger) _automationOverrides.size(); }

// What the ENGINE holds for a parameter: its value now, its explicit (static) value, whether the curve is bypassed, how many
// points it carries. nil when the parameter does not exist on the engine's side. Debug reading (`mapping.debug.param_value`).
- (NSDictionary*)automationParamProbeForObject:(NSString*)uuid
                                        target:(OBJAutomationTarget)target
                                     targetKey:(NSString*)targetKey
                                       paramID:(NSString*)paramID {
    auto param = [self automatableParamForObject:uuid target:target targetKey:targetKey paramID:paramID];
    if (!param) return nil;
    auto& curve = param->getCurve();
    return @{ @"value":    @(param->getCurrentValue()),
              @"bypassed": @(curve.bypass.get() ? YES : NO),
              @"points":   @(curve.getNumPoints()) };
}

// The host-aware door of the same: the state is not applied when the key belongs to the chain of
// ANOTHER host (a duplicated plugin id — @see refuseForeignPluginKey:), so undoing an object never
// rewrites the instance of the host that owns the key.
- (BOOL)applyPluginStateXML:(NSString*)stateXML
                  forPlugin:(NSString*)pluginKey
                forObjectID:(NSString*)uuid {
    if (!pluginKey || !uuid) return NO;
    if ([self refuseForeignPluginKey:std::string([pluginKey UTF8String])
                             forHost:std::string([uuid UTF8String])
                           operation:"applyPluginState"]) return NO;
    return [self applyPluginStateXML:stateXML forPlugin:pluginKey];
}

- (BOOL)applyPluginStateXML:(NSString*)stateXML forPlugin:(NSString*)pluginKey {
    if (!pluginKey || stateXML.length == 0) return NO;
    auto it = _pluginMap.find(std::string([pluginKey UTF8String]));
    if (it == _pluginMap.end() || !it->second) return NO;

    auto xml = juce::parseXML(juce::String::fromUTF8([stateXML UTF8String]));
    if (!xml) return NO;
    juce::ValueTree saved = juce::ValueTree::fromXml(*xml);
    if (!saved.isValid() || !saved.hasType(juce::Identifier("PLUGIN"))) return NO;

    // Un plugin EXTERNE sait se faire ré-appliquer un état : c'est exactement ce que fait
    // `tickPluginStateReasserts` après un chargement. On programme la ré-affirmation derrière,
    // pour la même raison qu'elle existe : un AU pas encore initialisé refuse `setStateInformation`
    // EN SILENCE, et repartirait à ses réglages d'usine.
    if (auto* ext = dynamic_cast<te::ExternalPlugin*>(it->second.get())) {
        // The channel width travels with the state (the binary `layout` property): undoing a mono /
        // stereo change puts the buses back BEFORE the chunk, which was taken under that layout.
        // Writing the property on the live tree is the engine's own door (`valueTreePropertyChanged` →
        // `setBusesLayout`); it frees the playback context, so it is skipped in playback — the model
        // keeps the width it asked for, and the next load applies it.
        bool layoutMoved = false;
        if (saved.hasProperty(te::IDs::layout)
            && saved.getProperty(te::IDs::layout) != ext->state.getProperty(te::IDs::layout)
            && ext->getAudioPluginInstance() != nullptr && _edit
            && !_edit->getTransport().isPlaying()) {
            if (!_edit->getTransport().isPlayContextActive()) _edit->getTransport().ensureContextAllocated();
            ext->state.setProperty(te::IDs::layout, saved.getProperty(te::IDs::layout), nullptr);
            layoutMoved = true;
        }
        ext->restorePluginStateFromValueTree(saved);
        [self touchStateCache:ext];
        [self schedulePluginStateReassert:it->second fromTree:saved];
        if (layoutMoved) {
            // A keyed plugin's sidechain wires follow the number of inputs.
            if (ext->getSidechainSourceID().isValid()) {
                auto wires = ext->state.getChildWithName(te::IDs::SIDECHAINCONNECTIONS);
                if (wires.isValid()) ext->state.removeChild(wires, nullptr);
                objLayBridgeWires(*ext);
            }
            _edit->getTransport().ensureContextAllocated();
            _edit->restartPlayback();
        }
        return YES;
    }

    // Un plugin INTERNE n'a pas de chunk : ses paramètres SONT les propriétés de son arbre, que
    // des CachedValue suivent. On les recopie donc une à une — jamais l'arbre entier, qui
    // emporterait l'identité (`id`, l'EditItemID de l'instance vivante) et les enfants (les
    // courbes d'automation, qui appartiennent au modèle). `restorePluginStateFromValueTree` ne
    // sert à rien ici : la méthode de base est un `jassertfalse`, seuls quelques internes la
    // surchargent.
    juce::ValueTree live = it->second->state;
    if (!live.isValid()) return NO;
    static const juce::Identifier kID("id"), kType("type");
    // The audio bridge's marks are the engine's, never the model's (@see objStripBridgeState): a
    // state restore must neither carry them in nor remove them.
    auto isIdentity = [](const juce::Identifier& n) {
        return n == kID || n == kType
            || n == te::IDs::sidechainSourceID || n == te::objbridge_ids::rank || n == te::IDs::sidechainTrigger;
    };

    // REMPLACEMENT, pas recouvrement. Un `CachedValue` à valeur par défaut n'écrit rien tant que
    // personne ne l'a réglé : un paramètre encore à sa valeur d'usine est donc ABSENT de l'arbre,
    // et le seul fait de recopier les propriétés de l'état voulu laisserait en place celles qu'il
    // n'a pas — c'est-à-dire précisément les réglages qu'on annule. Retirer la propriété fait
    // retomber le CachedValue sur son défaut, ce qui EST la valeur à restaurer.
    for (int i = live.getNumProperties(); --i >= 0;) {
        const juce::Identifier name = live.getPropertyName(i);
        if (!isIdentity(name) && !saved.hasProperty(name))
            live.removeProperty(name, nullptr);
    }
    for (int i = 0; i < saved.getNumProperties(); ++i) {
        const juce::Identifier name = saved.getPropertyName(i);
        if (!isIdentity(name))
            live.setProperty(name, saved.getProperty(name), nullptr);
    }
    // Et on pousse les paramètres derrière l'arbre. Écrire la propriété ne suffit PAS : le
    // `CachedValue` se met bien à jour, mais `AutomatableParameter::valueTreePropertyChanged`
    // s'arrête là exprès — il ne recopie pas la valeur dans le paramètre, sous peine de boucle
    // avec la course inverse (@see AttachedValue::updateIfMatches). Le `currentValue` — celui que
    // lit l'audio, et celui que `getPluginParams` rapporte — ne suivrait donc pas. C'est
    // exactement ce que fait tout `restorePluginStateFromValueTree` d'interne (@see
    // EqualiserPlugin) après sa recopie de propriétés.
    for (auto* p : it->second->getAutomatableParameters())
        p->updateFromAttachedValue();

    return YES;
}

- (void)diagnosticScanPlugins {
    auto& pm   = _engine->getPluginManager();
    auto& fmgr = pm.pluginFormatManager;
    auto& kl   = pm.knownPluginList;

    NSLog(@"[DIAG] ============================================");
    NSLog(@"[DIAG] Formats enregistrés dans pluginFormatManager : %d", fmgr.getNumFormats());
    for (int fi = 0; fi < fmgr.getNumFormats(); fi++) {
        auto* fmt = fmgr.getFormat(fi);
        if (!fmt) continue;
        auto name = fmt->getName();
        NSLog(@"[DIAG]   Format[%d] = %s", fi, name.toRawUTF8());
    }

    NSLog(@"[DIAG] ---- Dossiers AU ----");
    NSArray* auDirs = @[
        @"/Library/Audio/Plug-Ins/Components",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Plug-Ins/Components"]
    ];
    for (NSString* dir in auDirs) {
        NSArray* contents = [[NSFileManager defaultManager]
                             contentsOfDirectoryAtPath:dir error:nil] ?: @[];
        NSLog(@"[DIAG] %@ → %lu items", dir, (unsigned long)contents.count);
        for (NSString* f in contents)
            NSLog(@"[DIAG]     %@", f);
    }

    NSLog(@"[DIAG] ---- Dossiers VST3 ----");
    NSArray* vst3Dirs = @[
        @"/Library/Audio/Plug-Ins/VST3",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Plug-Ins/VST3"]
    ];
    for (NSString* dir in vst3Dirs) {
        NSArray* contents = [[NSFileManager defaultManager]
                             contentsOfDirectoryAtPath:dir error:nil] ?: @[];
        NSLog(@"[DIAG] %@ → %lu items", dir, (unsigned long)contents.count);
        for (NSString* f in contents)
            NSLog(@"[DIAG]     %@", f);
    }

    NSLog(@"[DIAG] ---- Scan JUCE par format (AU seulement — VST3 via Info.plist) ----");
    for (int fi = 0; fi < fmgr.getNumFormats(); fi++) {
        auto* fmt = fmgr.getFormat(fi);
        if (!fmt) continue;
        auto fmtName = fmt->getName();
        // Ne scanner que AU ici : VST3 findAllTypesForFile charge les binaires → crash
        if (fmtName != "AudioUnit") {
            NSLog(@"[DIAG] Format '%s' — ignoré (scan binaire désactivé)", fmtName.toRawUTF8());
            continue;
        }
        auto paths = fmt->getDefaultLocationsToSearch();

        NSLog(@"[DIAG] Format '%s' — searchPaths:", fmtName.toRawUTF8());
        for (int pi = 0; pi < paths.getNumPaths(); pi++)
            NSLog(@"[DIAG]   path[%d] = %s", pi, paths[pi].getFullPathName().toRawUTF8());

        juce::StringArray files = fmt->searchPathsForPlugins(paths, true, false);
        NSLog(@"[DIAG]   → searchPathsForPlugins() a retourné %d entrées", files.size());
        for (auto& f : files) {
            NSLog(@"[DIAG]     file: %s", f.toRawUTF8());
            juce::OwnedArray<juce::PluginDescription> types;
            fmt->findAllTypesForFile(types, f);
            NSLog(@"[DIAG]       → findAllTypesForFile: %d type(s)", types.size());
            for (auto* d : types)
                NSLog(@"[DIAG]         • %s / %s",
                      d->name.toRawUTF8(), d->manufacturerName.toRawUTF8());
        }
    }

    NSLog(@"[DIAG] ---- knownPluginList actuelle ----");
    NSLog(@"[DIAG] %d plugin(s) en cache", kl.getNumTypes());
    for (int i = 0; i < kl.getNumTypes(); i++) {
        auto* d = kl.getType(i);
        if (d)
            NSLog(@"[DIAG]   [%s] %s — %s",
                  d->pluginFormatName.toRawUTF8(),
                  d->name.toRawUTF8(),
                  d->fileOrIdentifier.toRawUTF8());
    }
    NSLog(@"[DIAG] ============================================");
}

// MARK: - Device

// Trace au démarrage le device de sortie retenu et son nombre de canaux. Une sortie tombée en
// MONO ne s'entend pas comme une panne — le master reste stéréo, les vu-mètres bougent, seul un
// canal atteint les enceintes. Sans cette ligne, rien dans l'app ne le dit.
- (void)logDefaultWaveOutput {
    auto& dm = _engine->getDeviceManager();
    // La liste est bâtie en ASYNCHRONE (deviceListChanged → triggerAsyncUpdate) : juste après
    // initialise, elle est encore vide et le device par défaut nul. getWaveOutputDevices force
    // le dispatch — et donc aussi le checkDefaultDevicesAreValid qui choisit le défaut.
    const auto outs = dm.getWaveOutputDevices();
    auto* wo = dm.getDefaultWaveOutDevice();
    if (wo == nullptr) { NSLog(@"[OBJ] Sortie : AUCUN device wave par défaut"); return; }

    const int numChans = wo->getChannels().getNumChannels();
    juce::String name  = wo->getName();
    NSLog(@"[OBJ] Sortie : « %s » — %d %s%s (%d devices wave)",
          name.toRawUTF8(), numChans, numChans > 1 ? "canaux" : "canal",
          numChans < 2 ? "  ⚠️ MONO" : "", (int) outs.size());
}

- (NSArray<NSString*>*)availableOutputDevices {
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& jdm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
    NSMutableArray* result = [NSMutableArray array];
    if (auto* dev = dm.getCurrentAudioDevice())
        for (double r : dev->getAvailableSampleRates())
            [result addObject:@(r)];
    return result;
}

- (double)currentSampleRate {
    auto& dm = _engine->getDeviceManager().deviceManager;
    if (auto* dev = dm.getCurrentAudioDevice())
        return dev->getCurrentSampleRate();
    return 0;
}

- (void)setSampleRate:(double)rate {
    NSLog(@"[OBJ] setSampleRate: %.0f", rate);
    BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
    NSMutableArray* result = [NSMutableArray array];
    if (auto* dev = dm.getCurrentAudioDevice())
        for (int b : dev->getAvailableBufferSizes())
            [result addObject:@(b)];
    return result;
}

- (NSInteger)currentBufferSize {
    auto& dm = _engine->getDeviceManager().deviceManager;
    if (auto* dev = dm.getCurrentAudioDevice())
        return dev->getCurrentBufferSizeSamples();
    return 0;
}

- (void)setBufferSize:(NSInteger)frames {
    NSLog(@"[OBJ] setBufferSize: %ld", (long)frames);
    BOOL wasPlaying = [self isCurrentlyPlaying];
    [self stop];

    auto& dm = _engine->getDeviceManager().deviceManager;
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

NSString* const OBJInputsSeparateDeviceReason =
    @"the inputs of this device are a separate device (e.g. AirPods): not supported";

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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto* dev = _engine->getDeviceManager().deviceManager.getCurrentAudioDevice();
    return dev != nullptr && dev->isOpen() && !dev->getActiveInputChannels().isZero();
}

- (void)ensureInputMeter {
    if (_inputMeter != nullptr) return;
    _inputMeter = std::make_unique<OBJInputMeter>();
    _engine->getDeviceManager().deviceManager.addAudioCallback(_inputMeter.get());
}

- (void)releaseInputMeter {
    if (_inputMeter == nullptr) return;
    _engine->getDeviceManager().deviceManager.removeAudioCallback(_inputMeter.get());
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
    auto& dm = _engine->getDeviceManager().deviceManager;
    auto* type = dm.getCurrentDeviceTypeObject();
    const juce::String outName = objRealOutputName(dm.getAudioDeviceSetup());
    if (type == nullptr || outName.isEmpty()) return {};
    if (type->getTypeName() == objvirtual::cardName()) return objvirtual::cardName();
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
    auto& dm = _engine->getDeviceManager().deviceManager;
    auto* type = dm.getCurrentDeviceTypeObject();
    if (type == nullptr) return result;
    const std::string outUID = [self outputCardUID];

    if (type->getTypeName() == objvirtual::cardName()) {
        auto& cfg = objvirtual::state().config;
        if (cfg.numIn > 0)
            [result addObject:@{ @"uid": @(objvirtual::cardName()), @"name": @(objvirtual::cardName()),
                                 @"channels": @(cfg.numIn), @"same_as_output": @YES }];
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
    return objOutputInputsAreSeparate(_engine->getDeviceManager().deviceManager);
}

- (NSString* _Nullable)openAudioInputs {
    if (gOBJAudioDisabled) return @"audio is disabled (--no-audio)";
    auto& dm = _engine->getDeviceManager().deviceManager;
    auto* dev = dm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return @"no audio device is open";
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto* type = _engine->getDeviceManager().deviceManager.getCurrentDeviceTypeObject();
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    __unsafe_unretained OBJEngineCore* me = self;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto& dm = _engine->getDeviceManager().deviceManager;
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
    auto* dev = _engine->getDeviceManager().deviceManager.getCurrentAudioDevice();
    const int window = objInputWindowCount(*dev);
    int i = 0;
    for (auto& n : dev->getInputChannelNames()) {
        if (i++ >= window) break;       // on the aggregate: the input card's channels, not the output card's
        juce::String name = n;      // named local (toRawUTF8 trap)
        [result addObject:[NSString stringWithUTF8String:name.toRawUTF8()]];
    }
    return result;
}

- (NSArray<NSDictionary<NSString*, id>*>*)audioInputDevices {
    NSMutableArray* result = [NSMutableArray array];
    if (![self audioInputsOpen]) return result;
    // getWaveInputDevices() flushes a pending rebuild first, so this never reads a stale list.
    for (auto* wi : _engine->getDeviceManager().getWaveInputDevices()) {
        const auto& ch = wi->getChannels();
        if (ch.isEmpty()) continue;
        juce::String name = wi->getName();
        [result addObject:@{ @"name": [NSString stringWithUTF8String:name.toRawUTF8()],
                             @"first": @(ch[0].indexInDevice),
                             @"count": @(ch.getNumChannels()),
                             @"enabled": @(wi->isEnabled()) }];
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

- (void)setAudioInputStereoPairs:(NSArray<NSNumber*>*)firstChannels {
    std::vector<int> pairs;
    for (NSNumber* n in firstChannels) pairs.push_back(n.intValue);
    static_cast<OBJEngineBehaviour&>(_engine->getEngineBehaviour()).inputPairs = pairs;
    // The list is only described again when the card's channel names change: force it. Nothing to
    // do while the inputs are closed (they will be described with these pairs when they open).
    if (![self audioInputsOpen]) return;
    auto& tdm = _engine->getDeviceManager();
    tdm.applyWaveDeviceLayout(tdm.getCurrentWaveDeviceLayout());
    tdm.dispatchPendingUpdates();
    [self syncInputMonitors];       // a monitored pair may be gone (or a declared one now exists)
}

- (NSArray<NSNumber*>*)audioInputStereoPairs {
    NSMutableArray* result = [NSMutableArray array];
    auto* dev = _engine->getDeviceManager().deviceManager.getCurrentAudioDevice();
    const int n = dev != nullptr ? objInputWindowCount(*dev) : 0;
    const auto& requested = static_cast<OBJEngineBehaviour&>(_engine->getEngineBehaviour()).inputPairs;
    for (int first : objinput::validPairs(n, requested)) [result addObject:@(first)];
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
    auto* type = _engine->getDeviceManager().deviceManager.getCurrentDeviceTypeObject();
    if (type == nullptr) return uids;
    if (type->getTypeName() == objvirtual::cardName()) {
        uids.push_back(objvirtual::cardName());
        if (objvirtual::state().config.numIn2 > 0 && objvirtual::state().secondPresent)
            uids.push_back(objvirtual::secondCardName());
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
        __unsafe_unretained OBJEngineCore* me = self;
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

// MARK: Input monitoring
//
// Hearing an input = a hidden AudioTrack of the Edit that the input device is TARGETED at, with the
// device's monitor mode ON (Tracktion plays a live input through the track it targets when the mode
// is `on`, recording or not, stopped or playing). The track lives outside `_poolTracks`, so no
// pruning or counting of the pool ever sees it, and outside the model, so the app's solo (a matter of
// the model's gains, not Tracktion's solo) does not silence it: the monitored sound stays audible
// whatever is soloed. It plays to the master like any track, so the Main's FX are on it.
//
// `-syncInputMonitors` is the only place that touches any of this and it is idempotent: it is called
// after every change of the wanted set, of the pairs, and of the device. It first forgets what no
// longer exists, then attaches each wanted input to its track, then drops the tracks nobody wants.

- (te::AudioTrack*)hiddenInputTrackForKey:(std::pair<int, int>)key create:(BOOL)create {
    if (!_edit) return nullptr;
    if (auto it = _inputTrackIDs.find(key); it != _inputTrackIDs.end())
        if (auto* t = dynamic_cast<te::AudioTrack*>(te::findTrackForID(*_edit, it->second)))
            return t;
    if (!create) return nullptr;
    auto track = _edit->insertNewAudioTrack(te::TrackInsertPoint(nullptr, nullptr), nullptr);
    if (!track) return nullptr;
    track->setName(juce::String("Input ") + juce::String(key.first + 1)
                   + (key.second == 2 ? juce::String("-") + juce::String(key.first + 2) : juce::String()));
    _inputTrackIDs[key] = track->itemID;
    return track.get();
}

- (void)syncInputMonitors {
    if (!_edit) return;
    // Which inputs exist now. `getWaveInputDevices()` flushes a pending rebuild first.
    std::set<std::pair<int, int>> live;
    std::map<std::pair<int, int>, te::WaveInputDevice*> deviceOf;
    if ([self audioInputsOpen])
        for (auto* wi : _engine->getDeviceManager().getWaveInputDevices()) {
            const auto& ch = wi->getChannels();
            if (ch.isEmpty() || !wi->isEnabled()) continue;
            const std::pair<int, int> key { ch[0].indexInDevice, ch.getNumChannels() };
            live.insert(key);
            deviceOf[key] = wi;
        }
    for (auto it = _monitoredInputs.begin(); it != _monitoredInputs.end(); )
        it = live.count(*it) ? std::next(it) : _monitoredInputs.erase(it);
    for (auto it = _armedInputs.begin(); it != _armedInputs.end(); )
        it = live.count(*it) ? std::next(it) : _armedInputs.erase(it);
    for (auto it = _inputMonitorGains.begin(); it != _inputMonitorGains.end(); )
        it = live.count(it->first) ? std::next(it) : _inputMonitorGains.erase(it);

    // A hidden track serves an input that is heard OR armed to record (and one being recorded keeps its
    // track whatever happens: the target cannot change while Tracktion records into it).
    std::set<std::pair<int, int>> wanted = _monitoredInputs;
    wanted.insert(_armedInputs.begin(), _armedInputs.end());
    // An input that carries a MOUNTED chain keeps its hidden track (the chain lives on it), heard or not: when it is
    // not heard its monitor mode is `off`, like an armed one's.
    for (auto& kv : _audioInputHosts)
        if (live.count(kv.second)) wanted.insert(kv.second);

    if (!wanted.empty()) _edit->getTransport().ensureContextAllocated();
    auto* epc = _edit->getCurrentPlaybackContext();

    // Attach what is wanted. Heard = monitor mode `on`; armed only = `off` (a recording is NOT heard
    // unless the hand asked to hear the input: with a microphone and speakers that would be feedback).
    for (auto& key : wanted) {
        auto* wi = deviceOf[key];
        auto* track = [self hiddenInputTrackForKey:key create:YES];
        if (!wi || !track) continue;
        wi->setMonitorMode(_monitoredInputs.count(key) ? te::InputDevice::MonitorMode::on
                                                       : te::InputDevice::MonitorMode::off);
        // The listening level: an ObjGain at the end of the track's chain (a true dB gain, unlike the track's
        // own fader which stops at +6). The recording is taken from the device, before the track.
        const float gainDb = _inputMonitorGains.count(key) ? _inputMonitorGains[key] : 0.0f;
        auto* gain = track->pluginList.findFirstPluginOfType<te::ObjGainPlugin>();
        if (gain == nullptr && gainDb != 0.0f)
            gain = dynamic_cast<te::ObjGainPlugin*>(insertObjGain(track->pluginList).get());
        if (gain != nullptr) gain->setGainDb(gainDb);
        if (auto* inst = epc ? epc->getInputFor(wi) : nullptr) {
            if (!inst->getTargets().contains(track->itemID)) {
                auto res = inst->setTarget(track->itemID, true, nullptr);
                if (!res) NSLog(@"[OBJ] input monitoring: %s", res.error().toRawUTF8());
            }
        }
    }

    // Let go of what is not wanted any more: the target, the monitor mode, the track.
    for (auto it = _inputTrackIDs.begin(); it != _inputTrackIDs.end(); ) {
        if (wanted.count(it->first) || _recordFiles.count(it->first)) { ++it; continue; }
        const auto key = it->first;
        if (auto dv = deviceOf.find(key); dv != deviceOf.end()) {
            if (auto* inst = epc ? epc->getInputFor(dv->second) : nullptr)
                [[maybe_unused]] auto res = inst->removeTarget(it->second, nullptr);
            dv->second->setMonitorMode(te::InputDevice::MonitorMode::automatic);   // the engine's default
        }
        // The chains living on this track go with it: their editors closed and their keys forgotten FIRST.
        for (auto& hk : _audioInputHosts)
            if (hk.second == key)
                [self closeEditorsAndPurgePluginsForObjectID:[NSString stringWithUTF8String:hk.first.c_str()]];
        if (auto* t = te::findTrackForID(*_edit, it->second)) _edit->deleteTrack(t);
        it = _inputTrackIDs.erase(it);
    }
    [self syncGroupMonitors];       // an audio input came, went, or is another device now
}

- (BOOL)isLiveInputFirst:(NSInteger)first count:(NSInteger)count {
    if (![self audioInputsOpen]) return NO;
    for (auto* wi : _engine->getDeviceManager().getWaveInputDevices()) {
        const auto& ch = wi->getChannels();
        if (!ch.isEmpty() && wi->isEnabled() && ch[0].indexInDevice == first && ch.getNumChannels() == count)
            return YES;
    }
    return NO;
}

- (NSString* _Nullable)setAudioInputMonitor:(BOOL)on first:(NSInteger)first count:(NSInteger)count {
    const std::pair<int, int> key { (int) first, (int) count };
    if (on) {
        if (![self audioInputsOpen]) return @"the inputs are closed";
        if (![self isLiveInputFirst:first count:count]) return @"no such input";
        _monitoredInputs.insert(key);
    } else {
        _monitoredInputs.erase(key);
    }
    [self syncInputMonitors];
    return nil;
}

- (NSString* _Nullable)setAudioInputMonitorGain:(float)db first:(NSInteger)first count:(NSInteger)count {
    if (![self audioInputsOpen]) return @"the inputs are closed";
    if (![self isLiveInputFirst:first count:count]) return @"no such input";
    _inputMonitorGains[{ (int) first, (int) count }] = db;
    [self syncInputMonitors];
    return nil;
}

- (float)audioInputMonitorGainFirst:(NSInteger)first count:(NSInteger)count {
    const auto it = _inputMonitorGains.find({ (int) first, (int) count });
    return it == _inputMonitorGains.end() ? 0.0f : it->second;
}

- (NSArray<NSDictionary<NSString*, NSNumber*>*>*)audioInputMonitors {
    NSMutableArray* result = [NSMutableArray array];
    for (auto& key : _monitoredInputs)
        [result addObject:@{ @"first": @(key.first), @"count": @(key.second) }];
    return result;
}

// MARK: Group monitoring
//
// A group that has an input can play it LIVE through its own chain: FX or instrument, fader, window, stem, Main — the
// session's ordinary latency. The devices are handed to the group's ContainerClip (engine patch 0059), which sums them
// with its content in front of its plugins, only while the playhead is inside the group (playing or stopped). Nothing is
// targeted and no monitor mode is touched, so the Inputs tab's listening and the recording go on as they were, and a
// device can feed several groups. The engine finds the device again by itself when its input instances are rebuilt; this
// only has to say WHICH, and again when a group's container is a new one or its window changes kind.

- (void)setMonitoredGroups:(NSArray<NSDictionary<NSString*, id>*>*)groups {
    _groupMonitors.clear();
    for (NSDictionary* d in groups) {
        NSString* group = d[@"group"]; NSString* device = d[@"device"];
        if (group.length == 0) continue;
        OBJGroupMonitorSource s;
        if (device.length > 0) s.midiDevice = [device UTF8String];
        else                   s.audio = { [d[@"first"] intValue], [d[@"count"] intValue] };
        _groupMonitors[[group UTF8String]] = s;
    }
    [self syncGroupMonitors];
}

- (NSArray<NSString*>*)monitoredGroupsLive {
    NSMutableArray* r = [NSMutableArray array];
    for (auto& kv : _groupMonitors)
        if (auto it = _containerClipMap.find(kv.first); it != _containerClipMap.end() && !it->second->getObjLiveInputs().isEmpty())
            [r addObject:[NSString stringWithUTF8String:kv.first.c_str()]];
    return r;
}

- (void)syncGroupMonitors {
    if (!_edit) return;
    std::map<std::pair<int, int>, juce::String> waveIDs;
    if (!_groupMonitors.empty() && [self audioInputsOpen])
        for (auto* wi : _engine->getDeviceManager().getWaveInputDevices())
            if (const auto& ch = wi->getChannels(); !ch.isEmpty() && wi->isEnabled())
                waveIDs[{ ch[0].indexInDevice, ch.getNumChannels() }] = wi->getDeviceID();

    bool changed = false;
    for (auto& kv : _containerClipMap) {
        if (!kv.second) continue;
        juce::StringArray wanted;
        // A looping group and an infinite one cannot record: they have no monitoring either.
        if (auto it = _groupMonitors.find(kv.first); it != _groupMonitors.end()
                && _groupBoundsMap.count(kv.first) && !_groupLoopRangeMap.count(kv.first)) {
            if (!it->second.midiDevice.empty())
                wanted.add(juce::String::fromUTF8(it->second.midiDevice.c_str()));
            else if (auto w = waveIDs.find(it->second.audio); w != waveIDs.end())
                wanted.add(w->second);
        }
        if (kv.second->getObjLiveInputs() == wanted) continue;
        kv.second->setObjLiveInputs(wanted);
        changed = true;
    }
    if (!changed) return;
    _edit->getTransport().ensureContextAllocated();
    _edit->restartPlayback();
}

// MARK: Input chains
//
// FX on an audio input, an instrument on a MIDI input (plan_groupes_midi.md, E8). A host id names the chain; the
// ordinary plugin calls reach it through -userPluginListForKey:. Audio: the FX sit on the input's hidden track in
// front of the listening ObjGain, so they colour what is HEARD and never what is recorded (the device is read before
// the track). MIDI: the device is targeted at a hidden track holding the instrument, ONLY while the input is heard —
// the target is the switch, the instrument stays loaded. Both tracks live outside the pool, the census, the stems and
// the solo, and the render clones are stripped of them (-stripHiddenTracksFromRenderCopy:).

- (BOOL)registerAudioInputHost:(NSString*)hostID first:(NSInteger)first count:(NSInteger)count {
    if (!_edit || hostID.length == 0) return NO;
    const std::string host([hostID UTF8String]);
    const std::pair<int, int> key { (int) first, (int) count };
    if (auto it = _audioInputHosts.find(host); it != _audioInputHosts.end() && it->second != key)
        [self unregisterInputHost:hostID];                    // moved to another input: the old chain goes
    _audioInputHosts[host] = key;
    [self syncInputMonitors];
    return [self inputHostIsLive:hostID];
}

- (BOOL)registerMidiInputHost:(NSString*)hostID device:(NSString*)deviceID {
    if (!_edit || hostID.length == 0 || deviceID.length == 0) return NO;
    const std::string host([hostID UTF8String]);
    const std::string device([deviceID UTF8String]);
    if (auto it = _midiInputTracks.find(host); it != _midiInputTracks.end() && it->second.deviceID != device)
        [self unregisterInputHost:hostID];
    auto& entry = _midiInputTracks[host];
    entry.deviceID = device;
    if (!dynamic_cast<te::AudioTrack*>(te::findTrackForID(*_edit, entry.track))) {
        auto track = _edit->insertNewAudioTrack(te::TrackInsertPoint(nullptr, nullptr), nullptr);
        if (!track) { _midiInputTracks.erase(host); return NO; }
        track->setName(juce::String("MIDI in ") + juce::String::fromUTF8(device.c_str()).substring(0, 12));
        entry.track = track->itemID;
    }
    [self syncMidiInputMonitors];
    return YES;
}

- (void)unregisterInputHost:(NSString*)hostID {
    if (!_edit || hostID.length == 0) return;
    const std::string host([hostID UTF8String]);
    const bool audio = _audioInputHosts.count(host) > 0;
    const bool midi  = _midiInputTracks.count(host) > 0;
    if (!audio && !midi) return;
    // Editors and keys first, while the list still resolves.
    [self closeEditorsAndPurgePluginsForObjectID:hostID];
    if (midi) {
        [self removeInstrumentForObjectID:hostID];
        _objectChainMap.erase(host);                          // the FX compiled behind the instrument (their keys are gone)
        _midiListenGain.erase(host);                          // its track goes; the level stays for the next mount
        auto entry = _midiInputTracks[host];
        _midiInputTracks.erase(host);
        _edit->getTransport().ensureContextAllocated();
        auto* epc = _edit->getCurrentPlaybackContext();
        if (auto device = [self midiDeviceForID:entry.deviceID])
            if (auto* in = epc ? epc->getInputFor(device.get()) : nullptr)
                [[maybe_unused]] auto res = in->removeTarget(entry.track, nullptr);
        if (auto* t = te::findTrackForID(*_edit, entry.track)) _edit->deleteTrack(t);
        [self syncMidiInputMonitors];
    }
    if (audio) {
        // Its FX are parked; the ObjGain of the listening level stays with the track for syncInputMonitors to judge.
        _audioInputHosts.erase(host);
        _objectChainMap.erase(host);
        [self syncInputMonitors];
    }
    [self syncPluginMeters];
}

- (BOOL)inputHostIsLive:(NSString*)hostID {
    if (hostID.length == 0) return NO;
    return [self userPluginListForKey:std::string([hostID UTF8String])] != nullptr;
}

- (void)syncMidiInputMonitors {
    if (!_edit || _recordingActive) return;
    // Heard = the device is wanted AND the host holds an instrument: the target is added / removed, nothing else.
    _edit->getTransport().ensureContextAllocated();
    auto* epc = _edit->getCurrentPlaybackContext();
    for (auto& kv : _midiInputTracks) {
        auto& entry = kv.second;
        auto* track = dynamic_cast<te::AudioTrack*>(te::findTrackForID(*_edit, entry.track));
        auto device = [self midiDeviceForID:entry.deviceID];
        if (!track || !device) continue;
        [self syncMidiListenGainOfHost:kv.first track:*track deviceID:entry.deviceID];
        auto* in = epc ? epc->getInputFor(device.get()) : nullptr;
        if (!in) continue;
        const bool heard = _monitoredMidiInputs.count(entry.deviceID) > 0 && _instrumentMap.count(kv.first) > 0
                           && device->isEnabled();
        const bool targeted = in->getTargets().contains(track->itemID);
        if (heard && !targeted) {
            device->setMonitorMode(te::InputDevice::MonitorMode::on);
            auto res = in->setTarget(track->itemID, false, nullptr);   // no `move`: a zone may use the same device
            if (!res) NSLog(@"[OBJ] MIDI input chain: %s", res.error().toRawUTF8());
        } else if (!heard && targeted) {
            [[maybe_unused]] auto res = in->removeTarget(track->itemID, nullptr);
        }
    }
    [self syncPluginMeters];
}

// The listening level of a MIDI input: an ObjGain at the END of the host's hidden track (after the instrument and the FX
// behind it — a true dB gain, like an audio input's). Laid when the level leaves 0 dB, kept afterwards; the user's chain is
// compiled in front of it (@see userSegmentEndAnchorForKey:in:).
- (void)syncMidiListenGainOfHost:(const std::string&)host track:(te::AudioTrack&)track deviceID:(const std::string&)device {
    const float db = _midiMonitorGains.count(device) ? _midiMonitorGains[device] : 0.0f;
    te::Plugin::Ptr gain;
    if (auto it = _midiListenGain.find(host); it != _midiListenGain.end() && track.pluginList.indexOf(it->second.get()) >= 0)
        gain = it->second;
    if (!gain && db != 0.0f) {
        gain = insertObjGain(track.pluginList);
        _midiListenGain[host] = gain;
    }
    if (auto* g = dynamic_cast<te::ObjGainPlugin*>(gain.get())) g->setGainDb(db);
}

- (NSString* _Nullable)setMidiInputMonitorGain:(float)db device:(NSString*)deviceID {
    if (!_edit || deviceID.length == 0) return @"no such MIDI input";
    const std::string device([deviceID UTF8String]);
    if (![self midiDeviceForID:device]) return @"no such MIDI input";
    _midiMonitorGains[device] = db;
    [self syncMidiInputMonitors];
    return nil;
}

- (float)midiInputMonitorGainDevice:(NSString*)deviceID {
    const auto it = _midiMonitorGains.find(std::string([deviceID UTF8String]));
    return it == _midiMonitorGains.end() ? 0.0f : it->second;
}

- (NSString* _Nullable)setMidiInputMonitor:(BOOL)on device:(NSString*)deviceID {
    if (!_edit || deviceID.length == 0) return @"no such MIDI input";
    const std::string device([deviceID UTF8String]);
    if (on) {
        if (![self midiDeviceForID:device]) return @"no such MIDI input";
        bool has = false;
        for (auto& kv : _midiInputTracks)
            if (kv.second.deviceID == device && _instrumentMap.count(kv.first)) has = true;
        if (!has) return @"this MIDI input has no instrument";
        _monitoredMidiInputs.insert(device);
    } else {
        _monitoredMidiInputs.erase(device);
    }
    [self syncMidiInputMonitors];
    return nil;
}

- (NSArray<NSString*>*)midiInputMonitors {
    NSMutableArray* r = [NSMutableArray array];
    for (auto& d : _monitoredMidiInputs) [r addObject:[NSString stringWithUTF8String:d.c_str()]];
    return r;
}

// The render clones are made of the Edit's state (`createCopy`), which carries the hidden tracks too. Whatever is on
// them (an input's FX, an instrument) must never be instantiated again for a render: the tracks are cut out of the
// copy before it is loaded.
- (void)stripHiddenTracksFromRenderCopy:(juce::ValueTree&)state {
    // A render ALWAYS plays the automation: the flag a controller raised on a curve (docs/plan_midi_mapping.md 2.9) is a
    // state of the live session and must not travel into the clone. Every render copy goes through here.
    objClearCurveBypass(state);
    std::set<te::EditItemID> hidden;
    for (auto& kv : _inputTrackIDs)    hidden.insert(kv.second);
    for (auto& kv : _midiZoneTracks)   hidden.insert(kv.second.track);
    for (auto& kv : _midiInputTracks)  hidden.insert(kv.second.track);
    if (hidden.empty()) return;
    for (int i = state.getNumChildren(); --i >= 0; ) {
        auto child = state.getChild(i);
        if (hidden.count(te::EditItemID::fromProperty(child, te::IDs::id))) state.removeChild(i, nullptr);
    }
}

// MARK: Recording
//
// The inputs that record are the ones that already have a hidden track (@see "Input monitoring"): the input
// device is targeted at its track, the destination is armed (`setRecordingEnabled`), and Tracktion's own
// transport does the rest — `record` (from the position when stopped, punch-in at the position when playing),
// the latency compensation (device + graph), the file written on a thread of its own, `stop`. What it hands
// back is a clip of the recorded file on the hidden track; the app has no use for it (a take is a child of a
// GROUP, made by Swift from the facts below), so it is read and removed, the file staying where it is.
//
// The file is chosen here, not by Tracktion: `OBJEngineBehaviour::getFileForNewAudioRecording` answers from
// `recordFiles`, filled for the length of one recording.

- (NSArray<NSDictionary<NSString*, NSNumber*>*>*)lastRecordJournal { return _lastRecordJournal ?: @[]; }

- (NSDictionary<NSString*, NSNumber*>*)recordPassNow {
    if (_edit && _recordListener)
        if (auto* epc = _edit->getCurrentPlaybackContext()) {
            const auto journal = epc->getRecordJournal();
            if (! journal.empty())
                return @{ @"start": @((double) journal.back().timelineSample / epc->getSampleRate()),
                          @"clock": @((double) journal.back().clockSample / epc->getSampleRate()),
                          @"laps": @((NSInteger) journal.size() - 1) };
        }
    return nil;
}

- (NSArray<NSDictionary<NSString*, NSNumber*>*>*)recordJournalNow {
    NSMutableArray* all = [NSMutableArray array];
    if (_edit && _recordListener)
        if (auto* epc = _edit->getCurrentPlaybackContext()) {
            const double sr = epc->getSampleRate();
            for (auto& p : epc->getRecordJournal())
                [all addObject:@{ @"clock": @((double) p.clockSample / sr), @"timeline": @((double) p.timelineSample / sr) }];
        }
    return all;
}

- (BOOL)isRecordingNow { return _recordingActive; }

- (void)setAudioInputsArmed:(NSArray<NSDictionary<NSString*, NSNumber*>*>*)inputs {
    std::set<std::pair<int, int>> wanted;
    for (NSDictionary* d in inputs)
        wanted.insert({ (int) [d[@"first"] integerValue], (int) [d[@"count"] integerValue] });
    if (_recordingActive || wanted == _armedInputs) return;     // never reshuffled under a recording
    _armedInputs = wanted;
    [self syncInputMonitors];
}

- (NSString* _Nullable)startRecordingInputs:(NSArray<NSDictionary<NSString*, id>*>*)inputs {
    if (!_edit) return @"no edit";
    if (_recordingActive) return @"already recording";
    if (inputs.count == 0) return @"no input to record";
    objRecMarkPress();
    const NSInteger stallMs = _debugRecordStallMs;     // test hook (rec.start debug_stall_ms), one shot
    _debugRecordStallMs = 0;

    // Audio inputs `{first, count, path}` and MIDI zones `{midi: deviceID, zone: uuid}` may come together.
    std::map<std::pair<int, int>, juce::File> files;
    std::vector<std::pair<std::string, std::string>> midiZones;      // (zone, device)
    for (NSDictionary* d in inputs) {
        if (NSString* dev = d[@"midi"]) {
            NSString* zone = d[@"zone"];
            if (zone.length == 0) return @"a MIDI input has no zone";
            midiZones.push_back({ std::string([zone UTF8String]), std::string([dev UTF8String]) });
            continue;
        }
        const std::pair<int, int> key { (int) [d[@"first"] integerValue], (int) [d[@"count"] integerValue] };
        NSString* path = d[@"path"];
        if (path.length == 0) return @"an input has no file";
        files[key] = juce::File(juce::String::fromUTF8([path UTF8String]));
    }
    if (!files.empty() && ![self audioInputsOpen]) return @"the inputs are closed";

    // A card change seen since the last play re-creates the playback context. It must happen BEFORE the
    // input instances are collected below: freePlaybackContext destroys every InputDeviceInstance.
    if (!_edit->getTransport().isPlaying()) [self rebindAudioWorkgroupIfDeviceChanged];

    // Prepare the tracks and targets (a no-op for the ones the arming already prepared).
    if (!files.empty()) {
        _armedInputs.clear();
        for (auto& kv : files) _armedInputs.insert(kv.first);
        [self syncInputMonitors];
    }
    if (!midiZones.empty()) {
        for (auto& mz : midiZones)
            if (!_midiZoneTracks.count(mz.first) || _midiZoneTracks[mz.first].deviceID != mz.second)
                return @"a MIDI zone is not armed on its input";
    }
    _edit->getTransport().ensureContextAllocated();
    auto* epc = _edit->getCurrentPlaybackContext();
    if (epc == nullptr) return @"no playback context";

    auto& behaviour = static_cast<OBJEngineBehaviour&>(_engine->getEngineBehaviour());
    std::vector<std::pair<te::InputDeviceInstance*, te::EditItemID>> armed;
    if (!files.empty()) {
        for (auto* wi : _engine->getDeviceManager().getWaveInputDevices()) {
            const auto& ch = wi->getChannels();
            if (ch.isEmpty() || !wi->isEnabled()) continue;
            const std::pair<int, int> key { ch[0].indexInDevice, ch.getNumChannels() };
            if (!files.count(key)) continue;
            auto* inst = epc->getInputFor(wi);
            auto it = _inputTrackIDs.find(key);
            if (inst == nullptr || it == _inputTrackIDs.end() || !inst->getTargets().contains(it->second))
                return @"an input has no track";
            // WAV, 32 bits: JUCE writes float at that depth (the header says so: format 3).
            wi->setOutputFormat("WAV");
            wi->setBitDepth(32);
            armed.push_back({ inst, it->second });
            behaviour.recordFiles[it->second.getRawID()] = files[key];
        }
        if (armed.size() != files.size()) {
            behaviour.recordFiles.clear();
            return @"an input is not on the card";
        }
    }
    std::vector<std::pair<te::InputDeviceInstance*, te::EditItemID>> midiArmed;
    for (auto& mz : midiZones) {
        auto device = [self midiDeviceForID:mz.second];
        auto* inst = device ? epc->getInputFor(device.get()) : nullptr;
        auto& z = _midiZoneTracks[mz.first];
        if (inst == nullptr || !inst->getTargets().contains(z.track)) {
            behaviour.recordFiles.clear();
            return @"a MIDI zone has no track";
        }
        midiArmed.push_back({ inst, z.track });
    }

    // A note played when its sound is HEARD at T is recorded at T: Tracktion stamps a message with the time
    // the engine is rendering when it arrives, and the sound of that time leaves the card one output
    // latency later (it already takes the graph's own latency off). The MIDI devices carry that correction
    // for the length of the recording; the setting is not persisted (OBJPropertyStorage).
    _midiAdjustBeforeRecord.clear();
    if (!midiZones.empty()) {
        auto& jdm = _engine->getDeviceManager().deviceManager;
        auto* dev = jdm.getCurrentAudioDevice();
        const double sr = dev != nullptr ? dev->getCurrentSampleRate() : 0.0;
        const double outMs = (dev != nullptr && sr > 0.0) ? 1000.0 * dev->getOutputLatencyInSamples() / sr : 0.0;
        for (auto& mz : midiZones)
            if (auto device = [self midiDeviceForID:mz.second]) {
                const std::string id(device->getDeviceID().toRawUTF8());
                if (_midiAdjustBeforeRecord.count(id)) continue;
                _midiAdjustBeforeRecord[id] = device->getManualAdjustmentMs();
                device->setManualAdjustmentMs(_midiAdjustBeforeRecord[id] - outMs);
            }
    }
    // The device list is not rescanned while a take runs: a rescan that finds a change rebuilds every input
    // instance, the audio ones too, and the take would be lost. Taken up again at the end.
    _midiScanBeforeRecord = _engine->getDeviceManager().getMidiDeviceScanIntervalSeconds();
    _engine->getDeviceManager().setMidiDeviceScanIntervalSeconds(0);

    _recordFiles = files;
    _recordListener = std::make_unique<OBJRecordListener>();
    _recordListener->edit = _edit.get();
    _recordListener->onStopped = [self] {
        // A stop Tracktion decided itself (a position change under recording, say): collect the takes
        // as soon as it has returned. `-stop` collects first when it is the one stopping.
        dispatch_async(dispatch_get_main_queue(), ^{ if (self->_recordingActive) [self finishRecording]; });
    };
    auto& transport = _edit->getTransport();
    transport.addListener(_recordListener.get());
    _recordingActive = true;
    // The picture of the take (L11): the MIDI devices this recording listens to keep their note events from now on.
    // The recording itself does not depend on it.
    for (auto& mz : midiZones)
        if (auto it = _midiActivity.find(mz.second); it != _midiActivity.end()) it->second->setCapturing(true);
    if (!files.empty()) [self audioInputRecordPeaksDb];     // the first read starts from silence, not from before the press
    _recordCardSignature = objRecordCardSignature(_engine->getDeviceManager().deviceManager);
    NSLog(@"[REC] +%.1f ms press: %d input(s), playing=%d pos=%.6f card=%s", objRecMs(), (int) armed.size(),
          (int) transport.isPlaying(), transport.getPosition().inSeconds(), _recordCardSignature.toRawUTF8());
    for (auto& a : armed) a.first->setRecordingEnabled(a.second, true);
    for (auto& a : midiArmed) a.first->setRecordingEnabled(a.second, true);
    transport.record(false);
    if (!transport.isRecording()) {
        [self finishRecording];
        return @"the transport could not start recording";
    }
    NSLog(@"[REC] +%.1f ms record() returned", objRecMs());
    if (stallMs > 0) {                                 // test hook: the main thread is late for the next turn
        NSLog(@"[REC] debug stall of the main thread: %ld ms", (long) stallMs);
        usleep((useconds_t) stallMs * 1000);
    }
    return nil;
}

- (void)stopRecordingKeepingPlayback {
    if (!_edit || !_recordingActive) return;
    // Synchronous, like -stop: Tracktion closes the files and hands the clips over inside the call.
    _edit->getTransport().stopRecording(false);
    if (_recordingActive) [self finishRecording];
}

- (void)stopRecordingIfActive {
    if (_recordingActive) [self stop];
}

/// The watcher's door: a broadcast from juce::AudioDeviceManager says "something changed", not "the card
/// changed" (a CoreAudio device list, a MIDI list, a start/stop of the same device all send one). The
/// recording ends only when the card it started on is no longer the one that is open.
- (void)stopRecordingIfCardChanged {
    if (!_recordingActive) return;
    const juce::String now = objRecordCardSignature(_engine->getDeviceManager().deviceManager);
    const bool changed = now != _recordCardSignature;
    NSLog(@"[REC] +%.1f ms device-change broadcast: was [%s] now [%s] -> %s", objRecMs(),
          _recordCardSignature.toRawUTF8(), now.toRawUTF8(), changed ? "STOP" : "keep recording");
    if (changed) [self stop];
}

/// Test hook (audio.debug.broadcast_change): the same broadcast CoreAudio would send, with no change.
- (void)debugBroadcastAudioDeviceChange {
    if (_engine) _engine->getDeviceManager().deviceManager.sendChangeMessage();
}

- (void)finishRecording {
    if (!_recordingActive) return;
    _recordingActive = false;
    for (auto& kv : _midiActivity) kv.second->setCapturing(false);     // L11: nothing is kept outside a recording
    auto listener = std::move(_recordListener);
    if (_edit && listener) _edit->getTransport().removeListener(listener.get());

    // What was recorded: the file, where its first sample sits on the timeline, how long it is.
    NSMutableArray* takes = [NSMutableArray array];
    if (listener)
        for (auto& cap : listener->captures) {
            // A MIDI zone's take: its notes, in seconds on the timeline, read off the clip before it goes.
            if (auto* mc = dynamic_cast<te::MidiClip*>(cap.clip.get())) {
                std::string zone, device;
                for (auto& kv : _midiZoneTracks) if (kv.second.track == cap.target) { zone = kv.first; device = kv.second.deviceID; }
                if (zone.empty()) continue;
                auto& tempo = _edit->tempoSequence;
                const auto clipStartBeat = mc->getStartBeat();
                NSMutableArray* notes = [NSMutableArray array];
                for (auto* n : mc->getSequence().getNotes()) {
                    const auto b0 = clipStartBeat + te::BeatDuration::fromBeats(n->getStartBeat().inBeats());
                    const auto b1 = b0 + n->getLengthBeats();
                    [notes addObject:@{ @"pitch": @(n->getNoteNumber()),
                                        @"start": @(tempo.toTime(b0).inSeconds()),
                                        @"end": @(tempo.toTime(b1).inSeconds()),
                                        @"velocity": @(n->getVelocity()) }];
                }
                // What was sent besides the notes. Left out: the program and its bank (which sound plays is the
                // instrument's business) and the channel-mode messages (all notes off…).
                NSMutableArray* expressions = [NSMutableArray array];
                for (auto* ev : mc->getSequence().getControllerEvents()) {
                    const int type = ev->getType();
                    int value = ev->getControllerValue() >> 7;
                    NSString* kind = nil;
                    if (type == te::MidiControllerEvent::pitchWheelType) { kind = @"bend"; value = ev->getControllerValue(); }
                    else if (type == te::MidiControllerEvent::channelPressureType) kind = @"pressure";
                    else if (type == te::MidiControllerEvent::aftertouchType) kind = [NSString stringWithFormat:@"poly%d", ev->getMetadata()];
                    else if (type > 0 && type < 120 && type != 32) kind = [NSString stringWithFormat:@"cc%d", type];
                    if (kind == nil) continue;
                    const auto b = clipStartBeat + te::BeatDuration::fromBeats(ev->getBeatPosition().inBeats());
                    [expressions addObject:@{ @"kind": kind, @"time": @(tempo.toTime(b).inSeconds()), @"value": @(value) }];
                }
                [takes addObject:@{ @"zone": [NSString stringWithUTF8String:zone.c_str()],
                                    @"device": [NSString stringWithUTF8String:device.c_str()],
                                    @"origin": @(mc->getPosition().getStart().inSeconds()),
                                    @"length": @(mc->getPosition().getLength().inSeconds()),
                                    @"notes": notes, @"expressions": expressions }];
                continue;
            }
            std::pair<int, int> key { -1, 0 };
            for (auto& kv : _inputTrackIDs) if (kv.second == cap.target) key = kv.first;
            if (key.first < 0 || !cap.file.existsAsFile()) continue;
            te::AudioFile af(*_engine, cap.file);
            const double length = af.getLength();
            if (length <= 0.0) continue;
            juce::String path = cap.file.getFullPathName();
            [takes addObject:@{ @"first": @(key.first), @"count": @(key.second),
                                @"path": [NSString stringWithUTF8String:path.toRawUTF8()],
                                @"origin": @(cap.origin), @"length": @(length),
                                @"sampleRate": @(af.getSampleRate()) }];
        }

    // A MIDI zone where nothing was played is a take all the same, empty: Tracktion made no clip, the clock says its length.
    if (listener && listener->clockAtEnd > 0.0 && _edit)
        if (auto* epc = _edit->getCurrentPlaybackContext()) {
            const auto journal = epc->getRecordJournal();
            const double origin = journal.empty() ? 0.0 : (double) journal.front().clockSample / epc->getSampleRate();
            if (!journal.empty() && listener->clockAtEnd > origin)
                for (auto& target : listener->empties)
                    for (auto& kv : _midiZoneTracks)
                        if (kv.second.track == target)
                            [takes addObject:@{ @"zone": [NSString stringWithUTF8String:kv.first.c_str()],
                                                @"device": [NSString stringWithUTF8String:kv.second.deviceID.c_str()],
                                                @"origin": @(origin), @"length": @(listener->clockAtEnd - origin),
                                                @"notes": @[], @"expressions": @[] }];
        }

    // The journal of the passes (engine patch 0050): where the timeline was, from where the recording clock started.
    // Kept for the host (`lastRecordJournal`), and a quiet trace: one line per recording (the first 200 points).
    _lastRecordJournal = @[];
    if (_edit)
        if (auto* epc = _edit->getCurrentPlaybackContext()) {
            const auto journal = epc->getRecordJournal();
            const double sr = epc->getSampleRate();
            NSMutableArray* all = [NSMutableArray arrayWithCapacity:journal.size()];
            for (auto& p : journal)
                [all addObject:@{ @"clock": @((double) p.clockSample / sr), @"timeline": @((double) p.timelineSample / sr) }];
            _lastRecordJournal = all;
            NSMutableString* pts = [NSMutableString string];
            for (size_t i = 0; i < journal.size() && i < 200; ++i)
                [pts appendFormat:@" (%.6f,%.6f)", (double) journal[i].clockSample / sr, (double) journal[i].timelineSample / sr];
            const auto rb = epc->getRecordClockRebaseStats();
            NSLog(@"[REC] +%.1f ms journal: %zu point(s)%s, stock-clock rebases %d (last %lld samples) (clock,timeline):%@",
                  objRecMs(), journal.size(), epc->didRecordJournalOverflow() ? " OVERFLOW" : "",
                  rb.first, (long long) rb.second, pts);
        }

    // The clips Tracktion made on the hidden tracks go (the files stay), and the destinations are
    // disarmed so that the next playback is just playback.
    if (listener)
        for (auto& cap : listener->captures) if (cap.clip != nullptr) cap.clip->removeFromParent();
    if (_edit)
        if (auto* epc = _edit->getCurrentPlaybackContext()) {
            for (auto* wi : _engine->getDeviceManager().getWaveInputDevices())
                if (auto* inst = epc->getInputFor(wi))
                    for (auto& kv : _inputTrackIDs) inst->setRecordingEnabled(kv.second, false);
            for (auto& kv : _midiZoneTracks)
                if (auto device = [self midiDeviceForID:kv.second.deviceID])
                    if (auto* inst = epc->getInputFor(device.get())) inst->setRecordingEnabled(kv.second.track, false);
        }
    // What the recording changed on the MIDI side goes back: the output-latency correction, the rescan.
    for (auto& kv : _midiAdjustBeforeRecord)
        if (auto device = [self midiDeviceForID:kv.first]) device->setManualAdjustmentMs(kv.second);
    _midiAdjustBeforeRecord.clear();
    _engine->getDeviceManager().setMidiDeviceScanIntervalSeconds(_midiScanBeforeRecord);
    _recordFiles.clear();
    static_cast<OBJEngineBehaviour&>(_engine->getEngineBehaviour()).recordFiles.clear();
    [self syncInputMonitors];
    [self syncMidiZoneMonitors];

    if (self.onRecordingFinished) self.onRecordingFinished(takes);
}

// MARK: MIDI inputs (rec3-midi)
//
// The MIDI inputs are Tracktion's own devices (physical ones, "All MIDI Ins", and under --virtual-midi
// "OBJ Virtual MIDI"). They do not depend on the audio inputs being open. What the app adds:
//  - every device is ENABLED here (a virtual one is born disabled, and the per-device settings are not
//    persisted: OBJPropertyStorage), once, whenever the list changes and no recording runs;
//  - an ARMED MIDI zone owns a hidden track — instrument on it, the device targeted at it with monitor mode
//    `on` — so the zone is played live while armed; a device may feed several zones (setTarget without
//    `move`), and the track is outside `_poolTracks`, the census, the stems and the solo, like the audio
//    inputs' (@see "Input monitoring");
//  - a recording (@see -startRecordingInputs:) arms those same destinations and reads the notes of the MIDI
//    clip Tracktion makes, then removes it.
// The hot-plug danger: Tracktion rescans the MIDI list on a timer and, when it changed, destroys and
// rebuilds EVERY input instance — the audio ones too. A recording therefore suspends the rescan.

- (std::shared_ptr<te::MidiInputDevice>)midiDeviceForID:(const std::string&)deviceID {
    for (auto& d : _engine->getDeviceManager().getMidiInDevices())
        if (d && !d->isTrackDevice() && std::string(d->getDeviceID().toRawUTF8()) == deviceID) return d;
    return nullptr;
}

- (NSArray<NSDictionary<NSString*, id>*>*)midiInputDevices {
    NSMutableArray* result = [NSMutableArray array];
    for (auto& d : _engine->getDeviceManager().getMidiInDevices()) {
        if (!d || d->isTrackDevice()) continue;
        juce::String id = d->getDeviceID(), name = d->getName();
        [result addObject:@{ @"id": [NSString stringWithUTF8String:id.toRawUTF8()],
                             @"identifier": [NSString stringWithUTF8String:id.toRawUTF8()],
                             @"name": [NSString stringWithUTF8String:name.toRawUTF8()],
                             @"virtual": @(d->getDeviceType() == te::InputDevice::virtualMidiDevice),
                             @"computerKeyboard": @(name == kOBJComputerKeyboardMidiName),
                             @"enabled": @(d->isEnabled()) }];
    }
    return result;
}

// Feedback outputs (MIDI mapping, step 2). Main thread only: no lock.
static std::map<juce::String, std::unique_ptr<juce::MidiOutput>>& objFeedbackOutputs() {
    static std::map<juce::String, std::unique_ptr<juce::MidiOutput>> outs;
    return outs;
}

- (NSArray<NSDictionary<NSString*, NSString*>*>*)midiOutputDevices {
    NSMutableArray* result = [NSMutableArray array];
    for (const auto& d : juce::MidiOutput::getAvailableDevices())
        [result addObject:@{ @"identifier": [NSString stringWithUTF8String:d.identifier.toRawUTF8()],
                             @"name": [NSString stringWithUTF8String:d.name.toRawUTF8()] }];
    return result;
}

- (BOOL)sendMidiToOutput:(NSString*)identifier status:(int)status data1:(int)data1 data2:(int)data2 {
    const juce::String key (identifier.UTF8String);
    auto& outs = objFeedbackOutputs();
    auto it = outs.find (key);
    if (it == outs.end() || it->second == nullptr) {
        auto out = juce::MidiOutput::openDevice (key);
        if (out == nullptr) return NO;
        it = outs.insert_or_assign (key, std::move (out)).first;
    }
    it->second->sendMessageNow (juce::MidiMessage (juce::jlimit (0x80, 0xEF, status),
                                                   juce::jlimit (0, 127, data1), juce::jlimit (0, 127, data2)));
    return YES;
}

- (void)closeMidiOutputs {
    objFeedbackOutputs().clear();
}

- (NSDictionary<NSString*, NSNumber*>*)midiInputActivity {
    NSMutableDictionary* result = [NSMutableDictionary dictionary];
    for (auto& kv : _midiActivity) {
        const int v = kv.second->peak.exchange(0);
        if (v > 0) result[[NSString stringWithUTF8String:kv.first.c_str()]] = @(v);
    }
    return result;
}

// The note events of the MIDI devices a recording listens to, since the last drain (L11): per device id, oldest first,
// each `{pitch, velocity, on, age_ms}` — the age is counted at THIS call, so that the receiver dates them from its own
// clock. Empty unless a recording is running (the listeners keep nothing otherwise). Main thread; the producers only
// ever try the lock (@see OBJMidiActivity), so a drain cannot make a MIDI thread wait.
- (NSDictionary<NSString*, NSArray<NSDictionary<NSString*, NSNumber*>*>*>*)drainLiveRecordMidi {
    NSMutableDictionary* result = [NSMutableDictionary dictionary];
    // Reserved here, once, so that `drain` never reallocates while it holds the spin lock (a producer that finds the
    // lock busy drops its event).
    std::vector<OBJLiveMidiEvent> events;
    events.reserve(OBJMidiActivity::kLiveRing);
    const double now = juce::Time::getMillisecondCounterHiRes();
    for (auto& kv : _midiActivity) {
        if (!kv.second->capturing.load(std::memory_order_relaxed)) continue;
        kv.second->drain(events);
        if (events.empty()) continue;
        NSMutableArray* list = [NSMutableArray arrayWithCapacity:events.size()];
        for (const auto& e : events)
            [list addObject:@{ @"pitch": @((int) e.pitch), @"velocity": @((int) e.velocity), @"on": @(e.on),
                               @"age_ms": @(std::max(0.0, now - e.ms)) }];
        result[[NSString stringWithUTF8String:kv.first.c_str()]] = list;
    }
    return result;
}

// The list changed (or was first read): enable what is disabled, listen to the new devices, put the
// attachments that the rebuild of the input instances dropped back, tell Swift.
- (void)midiDevicesChanged {
    if (!_engine) return;
    auto devices = _engine->getDeviceManager().getMidiInDevices();
    // Enabling one asks Tracktion for another rescan (a forced one: it harvests the objects, so the second
    // pass finds them enabled and stops). Never during a recording, whose instances it would destroy.
    if (!_recordingActive) {
        for (auto& d : devices)
            if (d && !d->isTrackDevice() && !d->isEnabled()) d->setEnabled(true);
    }
    std::set<std::string> present;
    for (auto& d : devices) {
        if (!d || d->isTrackDevice()) continue;
        const std::string id(d->getDeviceID().toRawUTF8());
        present.insert(id);
        auto it = _midiActivity.find(id);
        if (it == _midiActivity.end() || it->second->device != d)
            _midiActivity[id] = std::make_unique<OBJMidiActivity>(d);
    }
    for (auto it = _midiActivity.begin(); it != _midiActivity.end(); )
        it = present.count(it->first) ? std::next(it) : _midiActivity.erase(it);

    if (!_recordingActive) {
        [self syncInputMonitors];
        [self syncMidiZoneMonitors];
        [self syncMidiInputMonitors];
    }
    if (self.onMidiDevicesChanged) self.onMidiDevicesChanged();
}

- (te::AudioTrack*)hiddenMidiTrackForZone:(const std::string&)zone {
    if (auto it = _midiZoneTracks.find(zone); it != _midiZoneTracks.end())
        if (auto* t = dynamic_cast<te::AudioTrack*>(te::findTrackForID(*_edit, it->second.track)))
            return t;
    auto track = _edit->insertNewAudioTrack(te::TrackInsertPoint(nullptr, nullptr), nullptr);
    if (!track) return nullptr;
    track->setName(juce::String("MIDI ") + juce::String::fromUTF8(zone.c_str()).substring(0, 8));
    _midiZoneTracks[zone].track = track->itemID;
    return track.get();
}

- (void)setMidiZones:(NSArray<NSDictionary<NSString*, id>*>*)zones {
    if (_recordingActive) return;      // never reshuffled under a recording
    _midiZonesWanted = [zones copy];
    [self syncMidiZoneMonitors];
}

- (NSArray<NSString*>*)midiZonesLive {
    NSMutableArray* r = [NSMutableArray array];
    for (auto& kv : _midiZoneTracks)
        if (_edit && te::findTrackForID(*_edit, kv.second.track))
            [r addObject:[NSString stringWithUTF8String:kv.first.c_str()]];
    return r;
}

// Idempotent, like -syncInputMonitors: forgets what is gone, builds what is wanted, drops what is not.
- (void)syncMidiZoneMonitors {
    if (!_edit || _recordingActive) return;
    std::map<std::string, NSDictionary*> wanted;
    for (NSDictionary* d in _midiZonesWanted) {
        NSString* zone = d[@"zone"]; NSString* dev = d[@"device"];
        if (zone.length == 0 || dev.length == 0) continue;
        const std::string deviceID([dev UTF8String]);
        auto device = [self midiDeviceForID:deviceID];
        if (!device || !device->isEnabled()) continue;        // an absent device: nothing to capture
        wanted[std::string([zone UTF8String])] = d;
    }
    if (!wanted.empty()) _edit->getTransport().ensureContextAllocated();
    auto* epc = _edit->getCurrentPlaybackContext();

    // Release what is not wanted any more.
    for (auto it = _midiZoneTracks.begin(); it != _midiZoneTracks.end(); ) {
        if (wanted.count(it->first)) { ++it; continue; }
        auto& z = it->second;
        if (auto device = [self midiDeviceForID:z.deviceID])
            if (auto* inst = epc ? epc->getInputFor(device.get()) : nullptr)
                [[maybe_unused]] auto res = inst->removeTarget(z.track, nullptr);
        if (auto* t = te::findTrackForID(*_edit, z.track)) _edit->deleteTrack(t);
        it = _midiZoneTracks.erase(it);
    }

    // Build or update what is wanted.
    for (auto& kv : wanted) {
        NSDictionary* d = kv.second;
        const std::string deviceID([d[@"device"] UTF8String]);
        auto device = deviceID.empty() ? nullptr : [self midiDeviceForID:deviceID];
        auto* track = [self hiddenMidiTrackForZone:kv.first];
        if (!track || (!device && !deviceID.empty())) continue;
        auto& z = _midiZoneTracks[kv.first];
        // A zone that changed device lets go of its former target first.
        if (z.deviceID != deviceID && !z.deviceID.empty()) {
            if (auto old = [self midiDeviceForID:z.deviceID])
                if (auto* oldIn = epc ? epc->getInputFor(old.get()) : nullptr)
                    [[maybe_unused]] auto res = oldIn->removeTarget(z.track, nullptr);
        }
        z.deviceID = deviceID;
        if (!device) continue;
        device->setMonitorMode(te::InputDevice::MonitorMode::on);
        if (auto* in = epc ? epc->getInputFor(device.get()) : nullptr) {
            if (!in->getTargets().contains(track->itemID)) {
                // No `move`: another zone (or the audio side) may use the same input.
                auto res = in->setTarget(track->itemID, false, nullptr);
                if (!res) NSLog(@"[OBJ] MIDI zone monitoring: %s", res.error().toRawUTF8());
            }
        }
    }
    // (A device nobody plays any more keeps its monitor mode: with no target it plays nothing.)
    if (wanted.empty() && _midiZoneTracks.empty()) return;
    [self syncPluginMeters];
}

// --virtual-midi ---------------------------------------------------------------------------------

- (NSDictionary<NSString*, id>*)virtualMidiStatus {
    if (!OBJPropertyStorage::virtualMidiOn()) return @{ @"active": @NO };
    NSString* id = @"";
    for (auto& d : _engine->getDeviceManager().getMidiInDevices())
        if (d && d->getName() == "OBJ Virtual MIDI") id = [NSString stringWithUTF8String:d->getDeviceID().toRawUTF8()];
    return @{ @"active": @YES, @"device_id": id, @"name": @"OBJ Virtual MIDI",
              @"sent": @(_virtualMidiSent.load()), @"pending": @(_virtualMidiPending.load()) };
}

- (NSString*)sendVirtualMidiEvents:(NSArray<NSDictionary<NSString*, id>*>*)events device:(NSString*)deviceID {
    if (!OBJPropertyStorage::virtualMidiOn()) return @"the virtual MIDI input is not active (launch with --virtual-midi)";
    std::shared_ptr<te::MidiInputDevice> target, all;
    for (auto& d : _engine->getDeviceManager().getMidiInDevices()) {
        if (!d || d->isTrackDevice()) continue;
        if (deviceID.length > 0 ? d->getDeviceID() == juce::String::fromUTF8([deviceID UTF8String])
                                : d->getName() == "OBJ Virtual MIDI")
            target = d;
        if (d->getDeviceID() == "all_midi_in") all = d;
    }
    if (!target) return @"no such MIDI input";
    const bool viaAll = target->getName() == "OBJ Virtual MIDI" && all != nullptr;
    // The events are played by ONE thread sleeping to each deadline: `dispatch_after` has a leeway of ~10 % of the
    // delay (a note asked 2 s ahead came 0.2 s late), which a timing test cannot live with.
    struct Ev { double ms; juce::MidiMessage m; };
    std::vector<Ev> plan;
    for (NSDictionary* e in events) {
        const bool on = [e[@"kind"] isEqual:@"on"];
        const bool cc = [e[@"kind"] isEqual:@"cc"];   // a controller (the sustain pedal is 64): note = controller, velocity = value
        const bool bend = [e[@"kind"] isEqual:@"bend"], pressure = [e[@"kind"] isEqual:@"pressure"], poly = [e[@"kind"] isEqual:@"poly"];
        if (!on && !cc && !bend && !pressure && !poly && ![e[@"kind"] isEqual:@"off"]) return @"unknown kind of event";
        const int note = [e[@"note"] intValue], vel = e[@"velocity"] ? [e[@"velocity"] intValue] : 100;
        const int ch = e[@"channel"] ? [e[@"channel"] intValue] : 1;
        if (note < 0 || note > 127 || vel < 0 || vel > (bend ? 16383 : 127) || ch < 1 || ch > 16) return @"note, velocity or channel out of range";
        const double delayMs = e[@"delay_ms"] ? [e[@"delay_ms"] doubleValue] : 0.0;
        plan.push_back({ std::max(0.0, delayMs),
                         bend ? juce::MidiMessage::pitchWheel(ch, vel)
                            : pressure ? juce::MidiMessage::channelPressureChange(ch, vel)
                            : poly ? juce::MidiMessage::aftertouchChange(ch, note, vel)
                            : cc ? juce::MidiMessage::controllerEvent(ch, note, vel)
                            : on ? juce::MidiMessage::noteOn(ch, note, (juce::uint8) vel)
                                 : juce::MidiMessage::noteOff(ch, note, (juce::uint8) vel) });
    }
    std::stable_sort(plan.begin(), plan.end(), [](const Ev& a, const Ev& b) { return a.ms < b.ms; });
    _virtualMidiPending += (int) plan.size();
    __unsafe_unretained OBJEngineCore* me = self;
    std::thread([me, target, all, viaAll, plan = std::move(plan)] {
        const auto t0 = std::chrono::steady_clock::now();
        for (auto& ev : plan) {
            std::this_thread::sleep_until(t0 + std::chrono::duration_cast<std::chrono::steady_clock::duration>(
                                                   std::chrono::duration<double, std::milli>(ev.ms)));
            // Timestamp 0 = "now" for Tracktion (MidiInputDevice::handleIncomingMessage). The same road as a physical
            // device's message, filter included (patch 0052): the filter is asked ONCE, by the target's own door, and a
            // message it consumed reaches neither the target nor the "All MIDI Ins" mirror.
            const bool consumed = target->handleIncomingMidiMessageReportingConsumption(nullptr, ev.m);
            if (viaAll && !consumed) all->handleIncomingMidiMessage(nullptr, ev.m);
            me->_virtualMidiSent++;
            me->_virtualMidiPending--;
        }
    }).detach();
    return nil;
}

// The computer keyboard ------------------------------------------------------------------------

// ONE note of the « Computer Keyboard » input, straight into its device (Tracktion timestamps 0 = now). Channel 1.
// Deliberately NOT through "All MIDI Ins": that one is the physical devices' (@see VirtualMidiInputDevice::
// handleMessageFromPhysicalDevice), and the keyboard must not leak into a take that listens to "all". The
// device is looked up at each call — the list may have been rebuilt — and a note with no device is dropped.
// Main thread (the key monitor's).
- (BOOL)sendComputerKeyboardNote:(NSInteger)note velocity:(NSInteger)velocity on:(BOOL)on {
    if (!_engine || note < 0 || note > 127) return NO;
    for (auto& d : _engine->getDeviceManager().getMidiInDevices()) {
        if (!d || d->isTrackDevice() || d->getName() != kOBJComputerKeyboardMidiName) continue;
        const auto m = on ? juce::MidiMessage::noteOn(1, (int) note, (juce::uint8) std::clamp<NSInteger>(velocity, 1, 127))
                          : juce::MidiMessage::noteOff(1, (int) note);
        d->handleIncomingMidiMessage(nullptr, m);
        return YES;
    }
    return NO;
}

// MARK: Control mapping — MIDI (docs/plan_midi_mapping.md 2.3 / 2.4, increment 2)
//
// The filter itself is `OBJControlMidiFilter` (above, the adapter of engine patch 0052) over `objctl::FilterCore`
// (OBJControlMidiFilter.h, where the rules are). What is here is the main thread's half: the snapshot that says which
// sources are mapped, and the drain that hands the consumed messages to Swift.

- (void)setControlMidiSnapshot:(NSArray<NSDictionary<NSString*, id>*>*)entries learning:(BOOL)learning {
    if (!_controlFilter) return;
    auto snap = std::make_shared<objctl::Snapshot>();
    snap->learning = learning;
    auto fill = [](std::bitset<objctl::kSlots>& bits, id list) {
        if (![list isKindOfClass:[NSArray class]]) return;
        for (id n in (NSArray*)list) {
            if (![n isKindOfClass:[NSNumber class]]) continue;
            const NSInteger slot = [n integerValue];
            if (slot >= 0 && slot < objctl::kSlots) bits.set((size_t) slot);
        }
    };
    for (NSDictionary* e in entries) {
        NSString* dev = e[@"device"];
        if (![dev isKindOfClass:[NSString class]] || dev.length == 0) continue;
        objctl::DeviceSources s;
        s.id = std::string([dev UTF8String]);
        fill(s.cc, e[@"cc"]);
        fill(s.notes, e[@"notes"]);
        _controlFilter->core.prepareDevice(s.id);          // so that the message thread never makes a state
        snap->devices.push_back(std::move(s));
    }
    _controlFilter->core.setSnapshot(snap);
}

- (void)drainControlMidi {
    if (!_controlFilter) return;
    auto& core = _controlFilter->core;
    auto& events = core.takePending();
    if (events.empty()) { core.releasePending(); return; }
    core.coalesce(events);
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:events.size()];
    for (const auto& e : events) {
        NSString* kind = e.kind == objctl::Kind::cc ? @"cc" : e.kind == objctl::Kind::noteOn ? @"on" : @"off";
        [out addObject:@{ @"device": [NSString stringWithUTF8String:e.device->id.c_str()],
                          @"kind": kind,
                          @"channel": @((int) e.channel),
                          @"number": @((int) e.number),
                          @"value": @((int) e.value),
                          @"t": @((double) e.timeNs / 1.0e9) }];
    }
    core.noteDelivered(events.size());
    core.releasePending();
    if (self.onControlMidiEvents) self.onControlMidiEvents(out);
}

- (NSDictionary<NSString*, id>*)controlMidiFilterStatus {
    if (!_controlFilter) return @{ @"installed": @NO };
    auto& core = _controlFilter->core;
    const auto snap = core.currentSnapshot();
    NSMutableArray* devices = [NSMutableArray array];
    for (const auto& d : snap->devices)
        [devices addObject:@{ @"id": [NSString stringWithUTF8String:d.id.c_str()],
                              @"cc": @((int) d.cc.count()), @"notes": @((int) d.notes.count()) }];
    NSMutableArray* helds = [NSMutableArray array];
    for (const auto& s : core.devicesSeen())
        if (s.second > 0) [helds addObject:@{ @"id": [NSString stringWithUTF8String:s.first.c_str()], @"held": @(s.second) }];
    const auto c = core.counters();
    return @{ @"installed": @YES, @"learning": @(snap->learning), @"devices": devices, @"held_notes": helds,
              @"consumed": @(c.consumed), @"passed": @(c.passed), @"ignored": @(c.ignored), @"dropped": @(c.dropped),
              @"coalesced": @(c.coalesced), @"delivered": @(c.delivered), @"queued": @(core.queued()) };
}

- (void)resetControlMidiCounters {
    if (_controlFilter) _controlFilter->core.resetCounters();
}

// MARK: Virtual card (--virtual-audio)

- (NSDictionary<NSString*, id>*)virtualAudioStatus {
    auto& st = objvirtual::state();
    if (!st.active) return @{ @"active": @NO };

    auto& dm = _engine->getDeviceManager().deviceManager;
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

@end
