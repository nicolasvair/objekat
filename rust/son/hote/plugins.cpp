// Une instance de plugin : la créer, lire et poser ses réglages, son état, sa largeur, la fermer. Rien d'autre : qui vit, qui part et qui suit qui
// est en Rust (src/plugins.rs). Tout se passe sur le fil principal (`hote_fil`), sauf `hote_plugin_nouvelles`.
#ifdef __clang__
#pragma STDC FP_CONTRACT OFF      // les effets se calculent comme dans l'app Swift, au bit près ; le reste de JUCE garde ses fusions, comme là-bas
#endif
#include <juce_data_structures/juce_data_structures.h>
#include <juce_audio_processors_headless/juce_audio_processors_headless.h>
#include <set>
#include "fil.h"
#include "effets.h"
#if JUCE_MAC
 #include <AudioToolbox/AudioToolbox.h>
 #include <CoreFoundation/CoreFoundation.h>
#endif

namespace {
using Octets = void (*) (void*, const void*, int64_t);
using Attribut = void (*) (void*, const char* cle, const char* valeur);
using Reglage = void (*) (void*, int32_t rang, const char* nom, float valeur, float defaut, const char* texte);
using Trouve = void (*) (void*, const char* nom, const char* fabricant, const char* identifiant, int32_t instrument);

enum Nouvelle : uint32_t { Etat = 1, Regle = 2, Forme = 4, Main = 8 };

struct Demande {
    const char *format, *identifiant, *nom;
    int32_t unique, ancien, instrument, programme, horsTemps, bloc;
    double frequence;
    const void *etat, *largeur; int64_t nEtat, nLargeur;
    const float* reglages; int32_t nReglages;
};
struct Fiche { double queue; int32_t latence, entrees, sorties, entreesPrincipales, sortiesPrincipales, programmes, programme, reglages; };

/// Le tempo et la tête, tels qu'un plugin les demande : ceux du bloc en cours sur ce fil, sinon à l'arrêt. `noire`, `mesure` : où il en est, et où sa
/// mesure a commencé, en noires (src/graphe.rs).
struct Moment { double tempo = 120, secondes = 0, noire = 0, mesure = 0; int64_t image = 0; int32_t temps = 4, unite = 4, joue = 0, rien = 0; };
thread_local const Moment* ici = nullptr;
std::atomic<double> auRepos { 120 };

struct Tete : juce::AudioPlayHead {
    juce::Optional<PositionInfo> getPosition() const override {
        Moment repos; if (! ici) repos.tempo = auRepos.load(); const auto& m = ici ? *ici : repos;
        PositionInfo r;
        r.setIsPlaying (m.joue != 0); r.setIsRecording (false); r.setIsLooping (false); r.setTimeInSeconds (m.secondes); r.setTimeInSamples (m.image); r.setBpm (m.tempo);
        r.setTimeSignature (TimeSignature { m.temps, m.unite }); r.setPpqPosition (m.noire); r.setPpqPositionOfLastBarStart (m.mesure); r.setFrameRate (juce::AudioPlayHead::fps25);
        return r;
    }
};
Tete tete;

using Appel = void (*) ();
std::atomic<Appel> formeChangee { nullptr };

struct Instance : juce::AudioProcessorListener, juce::AsyncUpdater {
    std::unique_ptr<juce::AudioPluginInstance> p; std::unique_ptr<Effet> e;
    std::atomic<uint32_t> nouvelles { 0 }; std::atomic<int32_t> saisi { -1 };
    /// Jusqu'à quand ce qu'il redit de ce qu'on lui a posé n'est un geste de personne (millisecondes, zéro : tout compte).
    std::atomic<uint32_t> echo { 0 };
    /// Quelqu'un le tient : sans main, ce qu'un plugin annonce (à l'ouverture, parfois des secondes après) n'est un geste de personne.
    std::atomic<bool> tenu { false };
    void onPose() { echo.store (juce::Time::getMillisecondCounter() + 300); }
    uint32_t geste() const { if (! tenu.load()) return Etat; const auto e = echo.load(); return e != 0 && (int32_t) (e - juce::Time::getMillisecondCounter()) > 0 ? Etat : Etat | Regle; }
    /// Le plus gros bloc qu'il sait prendre d'un coup, et les gains d'entrée, de sortie, sec et mouillé du bloc d'avant, d'où glisser.
    int bloc = 512; std::array<float, 4> avant { NAN, NAN, NAN, NAN };
    /// Combien de courbes mènent chaque réglage : ce qu'elles changent n'est un geste de personne.
    static constexpr int kMenes = 4096; std::array<std::atomic<uint8_t>, kMenes> menes {}; std::array<std::atomic<float>, Effet::kReglages> voulu {};
    ~Instance() override { cancelPendingUpdate(); if (p) p->removeListener (this); }
    void dire (uint32_t n) { nouvelles.fetch_or (n, std::memory_order_acq_rel); }
    bool mene (int i) const { return i >= 0 && i < kMenes && menes[(size_t) i].load (std::memory_order_relaxed) > 0; }
    void handleAsyncUpdate() override { if (auto f = formeChangee.load()) f(); }
    void audioProcessorParameterChanged (juce::AudioProcessor*, int i, float) override { if (mene (i)) return; saisi.store (i); dire (geste()); }
    void audioProcessorChanged (juce::AudioProcessor*, const ChangeDetails& d) override { dire (d.latencyChanged ? Etat | Forme : Etat); if (d.latencyChanged) triggerAsyncUpdate(); }
    void audioProcessorParameterChangeGestureBegin (juce::AudioProcessor*, int i) override { echo.store (0); tenu.store (true); saisi.store (i); dire (Main); }
    void audioProcessorParameterChangeGestureEnd (juce::AudioProcessor*, int) override { tenu.store (false); }
};

juce::AudioPluginFormatManager& formats() {
    static auto* f = [] { auto* m = new juce::AudioPluginFormatManager(); juce::addHeadlessDefaultFormatsToManager (*m); return m; }();
    return *f;
}
void programme (juce::AudioPluginInstance& p, int k) { if (const int n = p.getNumPrograms(); n > 1) { k = juce::jlimit (0, n - 1, k); if (k != p.getCurrentProgram()) p.setCurrentProgram (k); } }

// Les entrées et les sorties, telles que les projets les gardent depuis toujours : un arbre de JUCE en binaire.
juce::MemoryBlock largeur (const juce::AudioProcessor::BusesLayout& l) {
    juce::ValueTree v ("LAYOUT");
    for (bool entree : { true, false }) {
        juce::ValueTree s (entree ? "INPUTS" : "OUTPUTS"); const auto& b = entree ? l.inputBuses : l.outputBuses;
        for (int i = 0; i < b.size(); ++i) {
            juce::ValueTree un ("BUS"); const auto& c = b.getReference (i);
            un.setProperty ("index", i, nullptr); un.setProperty ("layout", c.isDisabled() ? juce::String ("disabled") : c.getSpeakerArrangementAsString(), nullptr); s.addChild (un, -1, nullptr);
        }
        if (s.getNumChildren() > 0) v.addChild (s, -1, nullptr);
    }
    juce::MemoryBlock m; if (v.getNumChildren() > 0) { juce::MemoryOutputStream o (m, false); v.writeToStream (o); } return m;
}
juce::AudioProcessor::BusesLayout relire (juce::AudioPluginInstance& p, const void* octets, size_t n) {
    auto l = p.getBusesLayout(); const auto v = juce::ValueTree::readFromData (octets, n);
    for (bool entree : { true, false }) {
        const auto voulus = v.getChildWithName (entree ? "INPUTS" : "OUTPUTS"); auto& vers = entree ? l.inputBuses : l.outputBuses; int plus = 0;
        for (auto b : voulus) {
            const int k = b["index"]; while (p.getBusCount (entree) <= k && p.addBus (entree)) {}
            if (k < 0 || k >= p.getBusCount (entree)) continue;
            plus = std::max (plus, k + 1); while (vers.size() <= k) vers.add (p.getChannelLayoutOfBus (entree, vers.size()));
            if (const auto s = b["layout"].toString(); s.isNotEmpty()) vers.getReference (k) = juce::AudioChannelSet::fromAbbreviatedString (s);
        }
        while (p.getBusCount (entree) > plus && p.removeBus (entree)) {}
        while (vers.size() > p.getBusCount (entree)) vers.removeLast();
        while (vers.size() < p.getBusCount (entree)) vers.add (p.getChannelLayoutOfBus (entree, vers.size()));
    }
    return l;
}

/// Les bus d'une autre largeur, s'il l'accepte. Le bus de clé n'est pas libre : certains refusent un principal mono à côté d'une clé stéréo. On
/// l'essaie à la largeur de l'entrée, telle quelle, à celle de la sortie, puis éteinte.
std::optional<juce::AudioProcessor::BusesLayout> variante (juce::AudioProcessor& p, int in, int out) {
    if (p.getBusCount (true) < 1 || p.getBusCount (false) < 1) return {};
    const auto de = [] (int n) { return juce::AudioChannelSet::canonicalChannelSet (n); };
    auto base = p.getBusesLayout(); if (base.inputBuses.size() > 0) base.inputBuses.getReference (0) = de (in); if (base.outputBuses.size() > 0) base.outputBuses.getReference (0) = de (out);
    if (base.inputBuses.size() < 2) { if (p.checkBusesLayoutSupported (base)) return base; return {}; }
    const auto avec = [&] (juce::AudioChannelSet cle) { auto l = base; for (int i = 1; i < l.inputBuses.size(); ++i) { auto& b = l.inputBuses.getReference (i); if (! b.isDisabled() || cle.isDisabled()) b = cle; } return l; };
    for (const auto& l : { avec (de (in)), base, avec (de (out)), avec (juce::AudioChannelSet::disabled()) }) if (p.checkBusesLayoutSupported (l)) return l;
    return {};
}

// Ceux qui réécrivent leur état à leur façon, et glissent si on le leur redonne : on ne le refait plus.
std::set<juce::String> reticents;

std::unique_ptr<juce::AudioPluginInstance> ouvrir (const Demande& d, juce::String& faute) {
    const auto format = juce::String::fromUTF8 (d.format), identifiant = juce::String::fromUTF8 (d.identifiant);
    juce::PluginDescription quoi; quoi.pluginFormatName = format; quoi.uniqueId = d.unique; quoi.deprecatedUid = d.ancien; quoi.name = juce::String::fromUTF8 (d.nom);
    quoi.fileOrIdentifier = format != "AudioUnit" || identifiant.startsWith ("AudioUnit:") ? identifiant : "AudioUnit:Effects/" + identifiant;      // les vieux projets n'ont que « aumf,FQ4p,FabF »
    auto& f = formats(); auto p = f.createPluginInstance (quoi, d.frequence, d.bloc, faute);
   #if JUCE_MAC
    if (! p && faute.containsIgnoreCase ("synchronously")) {      // certains ne s'ouvrent qu'en rendant la main au fil principal
        struct Attente { bool fini = false; std::unique_ptr<juce::AudioPluginInstance> p; juce::String faute; }; auto a = std::make_shared<Attente>();
        f.createPluginInstanceAsync (quoi, d.frequence, d.bloc, [a] (std::unique_ptr<juce::AudioPluginInstance> x, const juce::String& e) { a->p = std::move (x); a->faute = e; a->fini = true; });
        for (const auto t = juce::Time::getMillisecondCounter(); ! a->fini && juce::Time::getMillisecondCounter() - t < 20000;) CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.005, true);
        p = std::move (a->p); faute = a->fini ? a->faute : juce::String ("the plugin does not open");
    }
   #endif
    if (! p) return {};
    p->enableAllBuses(); p->setPlayHead (&tete); p->setNonRealtime (d.horsTemps != 0); p->setPlayConfigDetails (d.instrument ? 0 : 2, 2, d.frequence, d.bloc);
    const int n = (int) d.nEtat; auto poser = [&] { programme (*p, d.programme); p->setStateInformation (d.etat, n); };
    if (n > 0) poser();
    if (d.nLargeur > 0 && ! d.instrument) p->setBusesLayout (relire (*p, d.largeur, (size_t) d.nLargeur));
    p->prepareToPlay (d.frequence, d.bloc);
    // Certains n'acceptent leur état qu'une fois préparés : relu, et redonné s'il n'a pas pris. S'il n'est toujours pas pris tel quel, c'est qu'ils
    // l'écrivent autrement : on rouvre à neuf.
    if (n > 0 && ! reticents.count (identifiant)) {
        const juce::MemoryBlock voulu (d.etat, (size_t) n); juce::MemoryBlock lu; p->getStateInformation (lu);
        if (lu != voulu) {
            poser(); juce::MemoryBlock encore; p->getStateInformation (encore);
            if (encore != voulu) { reticents.insert (identifiant); p.reset(); return ouvrir (d, faute); }
            p->releaseResources(); p->prepareToPlay (d.frequence, d.bloc);
        }
    }
    p->refreshParameterList();      // la plage d'un réglage peut dépendre de la fréquence
    return p;
}
Instance& de (void* i) { return *static_cast<Instance*> (i); }

// ---- le calcul, sur les fils audio. Mêmes opérations, dans le même ordre, que l'app Swift (tools/moteur-rust-proto/host.cpp).
// Ce que le moteur donne (objproto.h).
struct Pas { int64_t t; int32_t off, len, turn, run, into, playing; };
struct Message { int64_t at; uint8_t b[3], live; uint32_t src; };
struct Courbe { int32_t rang, n; const void* points; };
using Valeur = float (*) (const void* points, int32_t n, double t);

constexpr int kCanaux = 16, kImages = 4096;
struct Tampons {
    juce::MidiBuffer notes, tranche, morceau; float plus[kCanaux - 2][kImages], sec[2][kImages];
    Tampons() { for (auto* m : { &notes, &tranche, &morceau }) m->ensureSize (32768); }
};
Tampons& tampons() { static thread_local std::unique_ptr<Tampons> t; if (! t) t = std::make_unique<Tampons>(); return *t; }

struct ReglageDeVoie { float entreeDb, sortieDb, sec, mouille; int32_t instrument, repli, courbes, rien; const Courbe* suite; Valeur valeur; double frequence; };
/// Un plugin à sa place dans une chaîne : ce qui l'entoure, et les courbes qui le mènent.
struct Voie {
    Instance& i; float in, out, dry, wet; int foldIn = 0; bool foldOut = false; double sr; Valeur valeur;
    struct Mene { juce::AudioProcessorParameter* q; int rang; const void* points; int n; float last; }; std::vector<Mene> autos;

    Voie (Instance& x, const ReglageDeVoie& r) : i (x), in (juce::Decibels::decibelsToGain (r.entreeDb)), out (juce::Decibels::decibelsToGain (r.sortieDb)), dry (r.sec), wet (r.mouille), sr (r.frequence), valeur (r.valeur) {
        if (i.p && ! r.instrument && i.p->getMainBusNumInputChannels() == 1) { foldIn = r.repli > 1 ? r.repli : 0; foldOut = i.p->getMainBusNumOutputChannels() <= 1; }
        for (int k = 0; k < r.courbes; ++k) {
            const auto& c = r.suite[k]; juce::AudioProcessorParameter* q = nullptr;
            if (i.p && c.rang >= 0) { const auto& tous = i.p->getParameters(); if (c.rang >= tous.size()) continue; q = tous[c.rang]; }
            autos.push_back ({ q, c.rang, c.points, c.n, NAN }); if (c.rang >= 0 && c.rang < Instance::kMenes) ++i.menes[(size_t) c.rang];
        }
    }
    // Sans sa courbe, un effet d'Objekat reprend la valeur du projet ; un plugin externe reste où elle l'a laissé.
    ~Voie() { for (auto& a : autos) if (a.rang >= 0 && a.rang < Instance::kMenes && --i.menes[(size_t) a.rang] == 0 && i.e) i.e->poser (a.rang, i.voulu[(size_t) a.rang]); }

    // Un plugin de mesure : le tempo et la position qu'on lui dit, ou sa mesure, écrits dans le son.
    void battue (juce::AudioBuffer<float>& b) {
        if (! ici) { b.clear(); return; }
        const auto& q = *ici; const bool mesure = i.e->at (0) > 0.5f; const int n = b.getNumSamples();
        juce::FloatVectorOperations::fill (b.getWritePointer (0), (float) ((mesure ? q.mesure : q.tempo) / 1000), n);
        juce::FloatVectorOperations::fill (b.getWritePointer (1), mesure ? (float) (q.temps * 100 + q.unite) / 10000 : (float) (q.noire / 1000), n);
    }
    void traiter (juce::AudioBuffer<float>& b, juce::MidiBuffer& m) {
        if (i.e) { if (i.e->is ("beatProbe")) battue (b); else i.e->calculer (b); return; }
        const int n = b.getNumSamples(); if (n <= i.bloc) { i.p->processBlock (b, m); return; }
        auto& un = tampons().morceau;      // « Latence complexe » a de plus gros blocs que ce qu'on lui a annoncé
        for (int k = 0; k < n; k += i.bloc) { const int l = std::min (i.bloc, n - k); juce::AudioBuffer<float> part (b.getArrayOfWritePointers(), b.getNumChannels(), k, l); un.clear(); un.addEvents (m, k, l, -k); i.p->processBlock (part, un); }
    }
    // Un plugin à clé garde ce bus ouvert et lit au-delà de la stéréo : il y trouve sa clé, ou du silence. Une entrée de clé mono reçoit la somme des deux côtés.
    void instance (juce::AudioBuffer<float>& b, juce::MidiBuffer& m, const float* const* key) {
        const bool sonde = i.e && i.e->is ("objKeyProbe"); const int n = b.getNumSamples(), in_ = i.p ? i.p->getTotalNumInputChannels() : sonde ? 4 : 2, c = i.p ? std::max (in_, i.p->getTotalNumOutputChannels()) : in_;
        auto somme = [&] (float* d) { for (int k = 0; k < n; ++k) d[k] = key[0][k] + key[1][k]; };
        if (key && in_ == 2 && i.p && i.p->getMainBusNumInputChannels() == 1) somme (b.getWritePointer (1));
        if (c == 2) { traiter (b, m); return; }
        if (c > kCanaux) return;      // il a changé de largeur entre-temps
        if (c < 2) { float* un[1] = { b.getWritePointer (0) }; juce::AudioBuffer<float> w (un, 1, n); traiter (w, m); return; }
        float* ch[kCanaux] = { b.getWritePointer (0), b.getWritePointer (1) };
        for (int k = 2; k < c; ++k) memset (ch[k] = tampons().plus[k - 2], 0, sizeof (float) * (size_t) n);
        if (key && in_ == 3) somme (ch[2]); else if (key && in_ > 3) for (int k = 0; k < 2; ++k) memcpy (ch[2 + k], key[k], sizeof (float) * (size_t) n);
        juce::AudioBuffer<float> w (ch, c, n); traiter (w, m);
    }
    void glisser (juce::AudioBuffer<float>& b, int k, float vers) { const float de = std::exchange (i.avant[(size_t) k], vers); if (std::isnan (de) || de == vers) { if (vers != 1) b.applyGain (vers); } else b.applyGainRamp (0, b.getNumSamples(), de, vers); }
    void mele (juce::AudioBuffer<float>& b, juce::MidiBuffer& m, const float* const* key) {
        const size_t octets = sizeof (float) * (size_t) b.getNumSamples(); const float dry0 = std::exchange (i.avant[2], dry), dry1 = std::isnan (dry0) ? dry : dry0; const bool sec = dry > 0.00004f || dry1 > 0.00004f; auto& t = tampons();
        if (sec) for (int c = 0; c < 2; ++c) memcpy (t.sec[c], b.getReadPointer (c), octets);
        instance (b, m, key);
        glisser (b, 3, wet < 0.999f ? wet : 1.0f);
        if (sec) for (int c = 0; c < 2; ++c) { if (dry1 == dry) b.addFrom (c, 0, t.sec[c], b.getNumSamples(), dry); else b.addFromWithRamp (c, 0, t.sec[c], b.getNumSamples(), dry1, dry); }
    }
    // Un plugin mené par des courbes tourne par tranches : ses réglages ne changent qu'entre deux.
    void jouer (juce::AudioBuffer<float>& b, juce::MidiBuffer& m, const Pas* pas, int nPas, const float* const* key) {
        float *l = b.getWritePointer (0), *r = b.getWritePointer (1); const int n = b.getNumSamples();
        if (foldIn == 2) memcpy (l, r, sizeof (float) * (size_t) n); else if (foldIn == 3) for (int k = 0; k < n; ++k) l[k] = 0.5f * (l[k] + r[k]);
        glisser (b, 0, in);
        if (autos.empty() || nPas == 0) mele (b, m, key);
        else for (int k = 0; k < nPas; ++k) {
            for (auto& a : autos) {
                const float v = valeur (a.points, a.n, (double) pas[k].t / sr);
                if (a.rang == -1) dry = v; else if (a.rang == -2) wet = v; else if (v != a.last) { if (a.q) a.q->setValue (v); else i.e->poser (a.rang, v); }
                a.last = v;
            }
            float* ch[2] = { l + pas[k].off, r + pas[k].off }; juce::AudioBuffer<float> part (ch, 2, pas[k].len);
            const float* cote[2] = { key ? key[0] + pas[k].off : nullptr, key ? key[1] + pas[k].off : nullptr }; const auto de = key ? cote : nullptr;
            if (nPas == 1) { mele (part, m, de); break; }
            auto& tranche = tampons().tranche; tranche.clear(); if (! m.isEmpty()) tranche.addEvents (m, pas[k].off, pas[k].len, -pas[k].off);
            mele (part, tranche, de);
        }
        glisser (b, 1, out);
        if (foldOut) memcpy (r, l, sizeof (float) * (size_t) n);
    }
};
}

extern "C" {
/// Les Audio Units de la machine, sans en ouvrir une seule.
void hote_audio_units (void* qui, Trouve dire) {
   #if JUCE_MAC
    AudioComponentDescription tout {}; AudioComponent c = nullptr;
    while ((c = AudioComponentFindNext (c, &tout)) != nullptr) {
        AudioComponentDescription d; CFStringRef nom = nullptr; if (AudioComponentGetDescription (c, &d) != noErr) continue;
        const auto t = d.componentType; if (t != kAudioUnitType_Effect && t != kAudioUnitType_MusicEffect && t != kAudioUnitType_MusicDevice && t != kAudioUnitType_MIDIProcessor) continue;
        if (AudioComponentCopyName (c, &nom) != noErr || nom == nullptr) continue;
        const auto entier = juce::String::fromCFString (nom); CFRelease (nom);
        juce::String id; for (auto x : { d.componentType, d.componentSubType, d.componentManufacturer }) { const char s[5] = { (char) (x >> 24), (char) (x >> 16), (char) (x >> 8), (char) x, 0 }; id << (id.isEmpty() ? "" : ",") << s; }
        const bool deux = entier.contains (": "); const auto court = deux ? entier.fromFirstOccurrenceOf (": ", false, false).upToFirstOccurrenceOf (": ", false, false) : entier, maison = deux ? entier.upToFirstOccurrenceOf (": ", false, false) : juce::String();
        dire (qui, court.toRawUTF8(), maison.toRawUTF8(), id.toRawUTF8(), t == kAudioUnitType_MusicDevice);
    }
   #else
    juce::ignoreUnused (qui, dire);
   #endif
}
/// Ce que dit le `Info.plist` d'un paquet : son nom, puis son identifiant. Ailleurs que sur Mac, rien.
void hote_paquet (const char* chemin, void* qui, Trouve dire) {
   #if JUCE_MAC
    const auto c = juce::String::fromUTF8 (chemin).toCFString(); auto u = CFURLCreateWithFileSystemPath (nullptr, c, kCFURLPOSIXPathStyle, true); CFRelease (c); if (! u) return;
    auto info = CFBundleCopyInfoDictionaryInDirectory (u); CFRelease (u); if (! info) return;
    auto mot = [&] (CFStringRef k) { auto v = (CFStringRef) CFDictionaryGetValue (info, k); return v && CFGetTypeID (v) == CFStringGetTypeID() ? juce::String::fromCFString (v) : juce::String(); };
    const auto nom = mot (kCFBundleNameKey), id = mot (kCFBundleIdentifierKey); CFRelease (info);
    dire (qui, nom.toRawUTF8(), id.toRawUTF8(), "", 0);
   #else
    juce::ignoreUnused (chemin, qui, dire);
   #endif
}
/// Les dossiers où les VST3 s'installent, un par appel.
void hote_dossiers_vst3 (void* qui, Octets dire) {
    juce::VST3PluginFormatHeadless f; const auto l = f.getDefaultLocationsToSearch();
    for (int i = 0; i < l.getNumPaths(); ++i) { const auto c = l[i].getFullPathName(); dire (qui, c.toRawUTF8(), (int64_t) c.getNumBytesAsUTF8()); }
}
/// La description exacte d'un plugin qu'on pose pour la première fois, sans l'ouvrir. Un format inconnu ici, ou un fichier absent : 0.
int32_t hote_plugin_decrire (const char* format, const char* identifiant, const char* nom, void* qui, Attribut dire) {
    const auto f = juce::String::fromUTF8 (format), id = juce::String::fromUTF8 (identifiant), n = juce::String::fromUTF8 (nom);
    if (f == "VST3" && ! juce::File (id).exists()) return 0;
    juce::PluginDescription d; d.name = n; d.fileOrIdentifier = id; d.pluginFormatName = f; bool la = false;
    for (auto* x : formats().getFormats()) if (x->getName() == f) {
        la = true; juce::OwnedArray<juce::PluginDescription> types; x->findAllTypesForFile (types, f == "AudioUnit" && ! id.startsWith ("AudioUnit:") ? "AudioUnit:" + id : id);
        if (! types.isEmpty()) { d = *types[0]; for (auto* t : types) if (t->name == n) { d = *t; break; } }
    }
    if (! la) return 0;
    const juce::String unique = juce::String::toHexString (d.uniqueId), ancien = juce::String::toHexString (d.deprecatedUid);
    dire (qui, "type", "vst"); dire (qui, "uniqueId", unique.toRawUTF8()); dire (qui, "uid", ancien.toRawUTF8()); dire (qui, "filename", d.fileOrIdentifier.toRawUTF8()); dire (qui, "name", d.name.toRawUTF8()); dire (qui, "manufacturer", d.manufacturerName.toRawUTF8());
    return 1;
}
/// Le même plugin, sans format : un effet d'Objekat. Rien : `pourquoi` le dit.
void* hote_plugin_ouvrir (const Demande* d, char* pourquoi, int32_t place) {
    auto i = std::make_unique<Instance>();
    if (d->format[0] == 0) {
        i->e = std::make_unique<Effet> (juce::String::fromUTF8 (d->identifiant));
        for (int k = 0; k < std::min (d->nReglages, Effet::kReglages); ++k) { i->e->poser (k, d->reglages[k]); i->voulu[(size_t) k] = d->reglages[k]; }
        i->e->preparer (d->frequence); return i.release();
    }
    juce::String faute; i->p = ouvrir (*d, faute);
    if (! i->p) { if (faute.isEmpty()) faute = "ERROR! - This plugin couldn't be loaded!"; faute.copyToUTF8 (pourquoi, (size_t) place); return nullptr; }
    i->bloc = d->bloc; i->onPose(); i->p->addListener (i.get()); return i.release();
}
void hote_plugin_fermer (void* i) { delete &de (i); }
/// Ce qui est arrivé depuis la dernière fois. De n'importe quel fil.
uint32_t hote_plugin_nouvelles (void* i) { return de (i).nouvelles.exchange (0, std::memory_order_acq_rel); }

void hote_plugin_fiche (void* i, Fiche* f) {
    if (auto* e = de (i).e.get()) { *f = { 0, e->latence, 2, 2, 2, 2, 0, 0, Effet::kReglages }; return; }
    auto& p = *de (i).p;
    *f = { p.getTailLengthSeconds(), p.getLatencySamples(), p.getTotalNumInputChannels(), p.getTotalNumOutputChannels(), p.getMainBusNumInputChannels(), p.getMainBusNumOutputChannels(), p.getNumPrograms(), p.getCurrentProgram(), p.getParameters().size() };
}
/// Ses réglages pilotables, avec leur texte ou non.
void hote_plugin_reglages (void* i, int32_t textes, void* qui, Reglage dire) {
    if (! de (i).p) return; const auto& q = de (i).p->getParameters();
    for (int k = 0; k < q.size(); ++k) if (q[k]->isAutomatable()) {
        const auto nom = q[k]->getName (1024), texte = textes ? q[k]->getCurrentValueAsText() : juce::String();
        dire (qui, k, nom.toRawUTF8(), q[k]->getValue(), q[k]->getDefaultValue(), texte.toRawUTF8());
    }
}
/// De 0 à 1 ; d'un effet d'Objekat, sa vraie valeur.
float hote_plugin_lire (void* i, int32_t k) {
    if (de (i).e) return de (i).voulu[(size_t) juce::jlimit (0, Effet::kReglages - 1, k)];
    auto* q = de (i).p->getParameters()[k]; return q ? q->getValue() : 0.0f;
}
void hote_plugin_poser (void* i, int32_t k, float v) {
    if (auto* e = de (i).e.get()) { if (k < 0 || k >= Effet::kReglages) return; de (i).voulu[(size_t) k] = v; if (! de (i).mene (k)) { e->poser (k, v); e->room(); } return; }
    de (i).onPose(); if (auto* q = de (i).p->getParameters()[k]; q && q->getValue() != v) q->setValue (v);
    de (i).dire (Etat | Regle);
}
void hote_plugin_etat (void* i, void* qui, Octets dire) { if (auto* p = de (i).p.get()) { juce::MemoryBlock m; p->getStateInformation (m); dire (qui, m.getData(), (int64_t) m.getSize()); } }
/// Vrai s'il en a changé : un état qu'il a déjà n'est pas reposé.
int32_t hote_plugin_etat_poser (void* i, const void* octets, int64_t n, int32_t avecProgramme, int32_t k) {
    auto* p = de (i).p.get(); if (! p || n <= 0) return 0;
    juce::MemoryBlock m; p->getStateInformation (m); if (m == juce::MemoryBlock (octets, (size_t) n)) return 0;
    de (i).onPose(); if (avecProgramme) programme (*p, k); p->setStateInformation (octets, (int) n); de (i).dire (Etat | Regle); return 1;
}
/// Pour les essais : il reprend son propre état et s'annonce changé, comme un Audio Unit le fait de lui-même.
void hote_plugin_redire (void* i, int32_t reglages) {
    auto* p = de (i).p.get(); if (! p) return;
    juce::MemoryBlock m; p->getStateInformation (m); if (m.getSize() > 0) p->setStateInformation (m.getData(), (int) m.getSize());
    p->updateHostDisplay (juce::AudioProcessorListener::ChangeDetails{}.withProgramChanged (true).withParameterInfoChanged (reglages != 0));
}
void hote_plugin_largeur (void* i, void* qui, Octets dire) { if (auto* p = de (i).p.get()) { const auto m = largeur (p->getBusesLayout()); dire (qui, m.getData(), (int64_t) m.getSize()); } }
/// Cette largeur-là, s'il l'accepte ; sinon rien n'est dit. Lui ne change pas.
void hote_plugin_variante (void* i, int32_t in, int32_t out, void* qui, Octets dire) {
    auto* p = de (i).p.get(); if (! p) return;
    if (const auto l = variante (*p, in, out)) { const auto m = largeur (*l); dire (qui, m.getData(), (int64_t) m.getSize()); }
}
/// Ses bus, d'un côté : rang, canaux, allumé, allumé d'usine, nom, disposition.
void hote_plugin_bus (void* i, int32_t entrees, void* qui, void (*dire) (void*, int32_t, int32_t, int32_t, int32_t, const char*, const char*)) {
    auto* p = de (i).p.get(); if (! p) return;
    for (int k = 0; k < p->getBusCount (entrees != 0); ++k) {
        auto* b = p->getBus (entrees != 0, k); const auto nom = b->getName(), forme = b->getCurrentLayout().getDescription();
        dire (qui, k, b->getNumberOfChannels(), b->isEnabled(), b->isEnabledByDefault(), nom.toRawUTF8(), forme.toRawUTF8());
    }
}
/// Vrai si son propre interrupteur le contourne.
int32_t hote_plugin_contourne (void* i) { auto* p = de (i).p.get(); auto* q = p ? p->getBypassParameter() : nullptr; return q && q->getValue() >= 0.5f; }
/// Le nom et la maison qu'il se donne.
void hote_plugin_nom (void* i, void* qui, Attribut dire) { if (auto* p = de (i).p.get()) { const auto d = p->getPluginDescription(); dire (qui, d.name.toRawUTF8(), d.manufacturerName.toRawUTF8()); } }
/// Une autre carte : la même instance, à une autre fréquence ou un autre bloc. Plus personne ne la joue à cet instant.
void hote_plugin_preparer (void* i, double frequence, int32_t bloc) {
    if (auto* e = de (i).e.get()) { e->preparer (frequence); return; }
    auto& p = *de (i).p; p.releaseResources(); p.setRateAndBufferSizeDetails (frequence, bloc); p.prepareToPlay (frequence, bloc); p.reset(); de (i).bloc = bloc; de (i).avant.fill (NAN);
}
void hote_tempo (double t) { auRepos.store (t); }
/// `f` : la latence d'un plugin a changé. Appelé sur le fil principal.
void hote_forme (Appel f) { formeChangee.store (f); }

/// Une place dans une chaîne. L'instance et les points vivent plus longtemps qu'elle.
void* hote_voie (void* i, const ReglageDeVoie* r) { return new Voie (de (i), *r); }
void hote_voie_fermer (void* v) { delete static_cast<Voie*> (v); }
/// Un bloc, sur un fil audio.
void hote_voie_jouer (void* v, const Moment* quand, float* const* ch, const float* const* key, int32_t n, const Message* notes, int32_t nNotes, const Pas* pas, int32_t nPas) {
    auto& m = tampons().notes; m.clear(); ici = quand;
    for (int k = 0; k < nNotes; ++k) { const auto* b = notes[k].b; const int haut = b[0] & 0xf0; m.addEvent (b, haut == 0xc0 || haut == 0xd0 ? 2 : 3, (int) notes[k].at); }
    juce::AudioBuffer<float> b (const_cast<float**> (ch), 2, n); static_cast<Voie*> (v)->jouer (b, m, pas, nPas, key); ici = nullptr;
}
}
