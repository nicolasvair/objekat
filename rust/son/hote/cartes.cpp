// Les vraies cartes son, avec JUCE. Rien d'autre : ce qui décide est en Rust (src/vraies.rs).
// JUCE veut un fil de messages, qui est le fil principal : `hote_boucle` l'occupe, et chaque appel d'ailleurs y passe.
#include <juce_audio_devices/juce_audio_devices.h>
#include "fil.h"
#if JUCE_MAC
 #include <CoreAudio/CoreAudio.h>
 #include <CoreFoundation/CoreFoundation.h>
#endif

std::atomic<bool> hote::enBoucle { false };

namespace {
using Averti = void (*) (void*);
using Rappel = void (*) (void*, float* const*, int32_t, int32_t);
using Nomme = void (*) (void*, const char* nom, const char* uid, int32_t canaux);
constexpr int kCanaux = 64;
std::atomic<bool> fini { false };

// JUCE ne sait pas créer un objet dont la destruction viendrait du mauvais fil : tout naît et meurt sur le fil principal.
struct Machine : juce::AudioIODeviceType::Listener {
    std::unique_ptr<juce::AudioIODeviceType> type; Averti averti; void* qui;
    void audioDeviceListChanged() override { averti (qui); }
};
struct Etat { double frequence; int32_t bloc, sorties, latence, marche; };

struct Carte : juce::AudioIODeviceCallback {
    std::unique_ptr<juce::AudioIODevice> d; Averti averti = nullptr; void* qui = nullptr;
    Rappel rappel = nullptr; void* sortie = nullptr; double frequence = 0; int bloc = 0; std::atomic<bool> juste { false };
    std::vector<float> perdu;
    void audioDeviceIOCallbackWithContext (const float* const*, int, float* const* vers, int n, int images, const juce::AudioIODeviceCallbackContext&) override {
        if (! juste.load (std::memory_order_acquire) || (size_t) images > perdu.size()) {
            for (int c = 0; c < n; ++c) if (vers[c]) juce::FloatVectorOperations::clear (vers[c], images);
            return;
        }
        // Deux canaux au moins : une carte à une seule sortie laisse tomber le second.
        float* la[kCanaux]; const int m = std::min (kCanaux, std::max (2, n + (n & 1)));
        for (int c = 0; c < m; ++c) la[c] = c < n && vers[c] ? vers[c] : perdu.data();
        rappel (sortie, la, m, images);
        for (int c = m; c < n; ++c) if (vers[c]) juce::FloatVectorOperations::clear (vers[c], images);
    }
    // Sa fréquence ou son bloc a changé ailleurs : ce qui la nourrit n'est plus à sa mesure, elle se tait en attendant.
    void audioDeviceAboutToStart (juce::AudioIODevice* x) override {
        perdu.assign ((size_t) std::max (8192, x->getCurrentBufferSizeSamples()), 0.0f);
        const bool bon = std::abs (x->getCurrentSampleRate() - frequence) < 1.0 && x->getCurrentBufferSizeSamples() == bloc;
        juste.store (bon, std::memory_order_release);
        if (! bon) averti (qui);
    }
    void audioDeviceStopped() override { if (rappel) averti (qui); }
    void audioDeviceError (const juce::String&) override { averti (qui); }
};
#if JUCE_MAC
AudioObjectPropertyAddress adresse (AudioObjectPropertySelector s, AudioObjectPropertyScope ou = kAudioObjectPropertyScopeGlobal) { return { s, ou, kAudioObjectPropertyElementMain }; }
juce::String mot (AudioObjectID d, AudioObjectPropertySelector s) {
    auto a = adresse (s); CFStringRef v = nullptr; UInt32 n = sizeof (v);
    if (AudioObjectGetPropertyData (d, &a, 0, nullptr, &n, &v) != noErr || v == nullptr) return {};
    const auto t = juce::String::fromCFString (v); CFRelease (v); return t;
}
int canaux (AudioObjectID d, AudioObjectPropertyScope ou) {
    auto a = adresse (kAudioDevicePropertyStreamConfiguration, ou); UInt32 n = 0; int total = 0;
    if (AudioObjectGetPropertyDataSize (d, &a, 0, nullptr, &n) != noErr || n == 0) return 0;
    std::vector<char> m (n); auto* l = reinterpret_cast<AudioBufferList*> (m.data());
    if (AudioObjectGetPropertyData (d, &a, 0, nullptr, &n, l) != noErr) return 0;
    for (UInt32 i = 0; i < l->mNumberBuffers; ++i) total += (int) l->mBuffers[i].mNumberChannels;
    return total;
}
#endif
}

extern "C" {
// À appeler sur le fil principal, avant que quoi que ce soit d'autre ne serve ici.
void hote_boucle_preparer (void) { juce::MessageManager::getInstance(); hote::enBoucle = true; }
void hote_boucle (void) {
   #if JUCE_MAC
    while (! fini.load()) if (CFRunLoopRunInMode (kCFRunLoopDefaultMode, 1e9, false) == kCFRunLoopRunFinished) juce::Thread::sleep (20);
   #else
    juce::MessageManager::getInstance()->runDispatchLoop();
   #endif
    hote::enBoucle = false; juce::DeletedAtShutdown::deleteAll(); juce::MessageManager::deleteInstance();
}
void hote_boucle_finir (void) {
   #if JUCE_MAC
    fini = true; juce::MessageManager::callAsync ([] { CFRunLoopStop (CFRunLoopGetMain()); });
   #else
    juce::MessageManager::getInstance()->stopDispatchLoop();
   #endif
}

/// Fait `f` sur le fil principal. `attendre` : et ne rend la main qu'après.
void hote_fil (void (*f) (void*), void* quoi, int32_t attendre) {
    if (attendre || ! hote::enBoucle.load()) hote::surLeFil ([&] { f (quoi); });
    else juce::MessageManager::callAsync ([f, quoi] { f (quoi); });
}

void* hote_machine_ouvrir (Averti averti, void* qui) {
    Machine* m = nullptr;
    hote::surLeFil ([&] {
        std::unique_ptr<juce::AudioIODeviceType> t;
       #if JUCE_MAC
        t.reset (juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio());
       #elif JUCE_WINDOWS
        t.reset (juce::AudioIODeviceType::createAudioIODeviceType_WASAPI (juce::WASAPIDeviceMode::shared));
       #else
        t.reset (juce::AudioIODeviceType::createAudioIODeviceType_ALSA());
       #endif
        if (! t) return;
        t->scanForDevices();
        m = new Machine(); m->type = std::move (t); m->averti = averti; m->qui = qui; m->type->addListener (m);
    });
    return m;
}
void hote_machine_fermer (void* p) { hote::surLeFil ([&] { auto* m = static_cast<Machine*> (p); m->type->removeListener (m); delete m; }); }

/// Ses sorties ; rend le rang de celle que le système prendrait, -1 sans aucune.
int32_t hote_sorties (void* p, void* qui, Nomme dire) {
    int32_t d = -1;
    hote::surLeFil ([&] {
        auto& t = *static_cast<Machine*> (p)->type; t.scanForDevices();
        const auto noms = t.getDeviceNames (false);
        for (const auto& n : noms) dire (qui, n.toRawUTF8(), n.toRawUTF8(), 0);
        if (! noms.isEmpty()) d = juce::jlimit (0, noms.size() - 1, t.getDefaultDeviceIndex (false));
    });
    return d;
}
/// Les cartes qui ont des entrées, et l'identifiant de celle dont `sortie` est le nom (rang rendu, -1 si aucune).
int32_t hote_entrees (void* p, const char* sortie, void* qui, Nomme dire) {
    int32_t meme = -1, k = 0; const auto voulue = juce::String::fromUTF8 (sortie);
   #if JUCE_MAC
    juce::ignoreUnused (p);
    auto a = adresse (kAudioHardwarePropertyDevices); UInt32 n = 0;
    if (AudioObjectGetPropertyDataSize (kAudioObjectSystemObject, &a, 0, nullptr, &n) != noErr) return -1;
    std::vector<AudioObjectID> ids (n / sizeof (AudioObjectID));
    if (ids.empty() || AudioObjectGetPropertyData (kAudioObjectSystemObject, &a, 0, nullptr, &n, ids.data()) != noErr) return -1;
    ids.resize (n / sizeof (AudioObjectID));
    for (auto id : ids) {
        const int c = canaux (id, kAudioObjectPropertyScopeInput); const auto uid = mot (id, kAudioDevicePropertyDeviceUID), nom = mot (id, kAudioObjectPropertyName);
        if (c <= 0 || uid.isEmpty()) continue;
        if (meme < 0 && nom == voulue && canaux (id, kAudioObjectPropertyScopeOutput) > 0) meme = k;
        dire (qui, nom.toRawUTF8(), uid.toRawUTF8(), c); ++k;
    }
   #else
    hote::surLeFil ([&] { for (const auto& nom : static_cast<Machine*> (p)->type->getDeviceNames (true)) { if (nom == voulue) meme = k; dire (qui, nom.toRawUTF8(), nom.toRawUTF8(), 0); ++k; } });
   #endif
    return meme;
}

/// Ouvre ses `canaux` premières sorties, sans rien jouer encore. 0 : la fréquence, ou le bloc, qu'elle a déjà. Rien : `pourquoi` le dit.
void* hote_carte_ouvrir (void* p, const char* nom, int32_t sorties, double frequence, int32_t bloc, Averti averti, void* qui, char* pourquoi, int32_t place) {
    Carte* c = nullptr;
    hote::surLeFil ([&] {
        juce::String faute; auto x = std::make_unique<Carte>(); const auto n = juce::String::fromUTF8 (nom);
        auto& t = *static_cast<Machine*> (p)->type; t.scanForDevices();
        if (t.getDeviceNames (false).contains (n)) x->d.reset (t.createDevice (n, {}));
        if (! x->d) faute = "no such output device";
        else {
            juce::BigInteger la; la.setRange (0, std::min (sorties, x->d->getOutputChannelNames().size()), true);
            const auto blocs = x->d->getAvailableBufferSizes(); const auto frequences = x->d->getAvailableSampleRates();
            if (bloc <= 0 || ! blocs.contains (bloc)) bloc = x->d->getDefaultBufferSize();
            if (frequence <= 0) frequence = x->d->getCurrentSampleRate();
            if (frequence <= 0 && ! frequences.isEmpty()) frequence = frequences.contains (48000.0) ? 48000.0 : frequences[0];
            faute = x->d->open ({}, la, frequence, bloc);
            if (faute.isEmpty() && (! x->d->isOpen() || x->d->getActiveOutputChannels().isZero())) faute = "the device does not open";
        }
        if (faute.isNotEmpty()) { faute.copyToUTF8 (pourquoi, (size_t) place); return; }
        x->averti = averti; x->qui = qui; x->frequence = x->d->getCurrentSampleRate(); x->bloc = x->d->getCurrentBufferSizeSamples();
        c = x.release();
    });
    return c;
}
void hote_carte_jouer (void* p, Rappel rappel, void* sortie) {
    hote::surLeFil ([&] { auto& c = *static_cast<Carte*> (p); c.rappel = rappel; c.sortie = sortie; c.d->start (&c); });
}
/// Plus aucun appel n'est en cours quand ceci rend la main.
void hote_carte_fermer (void* p) {
    hote::surLeFil ([&] { auto* c = static_cast<Carte*> (p); c->rappel = nullptr; c->d->stop(); c->d->close(); delete c; });
}
void hote_carte_etat (void* p, Etat* e) {
    hote::surLeFil ([&] { auto& d = *static_cast<Carte*> (p)->d; *e = { d.getCurrentSampleRate(), d.getCurrentBufferSizeSamples(), d.getActiveOutputChannels().countNumberOfSetBits(), d.getOutputLatencyInSamples(), d.isOpen() && d.isPlaying() }; });
}
/// Ce qu'elle offre : le nom de chaque canal (`dire`), puis les fréquences et les blocs, `place` au plus.
void hote_carte_offre (void* p, void* qui, Nomme dire, double* frequences, int32_t* nf, int32_t* blocs, int32_t* nb, int32_t place) {
    hote::surLeFil ([&] {
        auto& d = *static_cast<Carte*> (p)->d; *nf = *nb = 0;
        for (const auto& n : d.getOutputChannelNames()) dire (qui, n.toRawUTF8(), "", 0);
        for (double f : d.getAvailableSampleRates()) if (*nf < place) frequences[(*nf)++] = f;
        for (int b : d.getAvailableBufferSizes()) if (*nb < place) blocs[(*nb)++] = b;
    });
}
}
