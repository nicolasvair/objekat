// Prototype du moteur Rust — le côté C++ : JUCE pour les fichiers, les plugins et la carte, rien d'autre.
//   op-proto render PROJET SORTIE.wav [--seconds=5] [--block=256] [--workers=7] [--hosts=0]
//   op-proto live   PROJET [--seconds=10] [--from=0] [--block=64] [--device=paced|real] [--hosts=G] [--kill-after=S] [--count-allocs]
//   op-proto session PROJET ...   (session.h : transport, écoute en direct, enregistrement)
//   op-proto plughost ...            (lancé par les deux premiers quand --hosts > 0)
// Lit un .objekat (format 55). Hors du périmètre du prototype, donc ignorés et COMPTÉS dans le JSON rendu :
// clips inversés, courbes de vitesse, plugins internes autres que le compresseur.
#import <AppKit/AppKit.h>
#include "objproto.h"
#include "../moteur-rust-bench/common.h"
#include <juce_audio_devices/juce_audio_devices.h>
#include <juce_audio_formats/juce_audio_formats.h>
#include <juce_audio_processors_headless/juce_audio_processors_headless.h>
#include <juce_audio_processors/juce_audio_processors.h>      // les fenêtres des plugins, dans l'hôte seulement
#include <juce_data_structures/juce_data_structures.h>
#include <CoreAudio/CoreAudio.h>
#include <execinfo.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <condition_variable>
#include <mutex>
#include <sys/wait.h>
#include <algorithm>
#include <cmath>
#include <bitset>
#include <set>
#include <deque>
#include <future>
#include <map>
#include <thread>
using namespace mrb;
#ifdef OP_EMBED      // dans l'app : rien de ce fichier ne sort de cet espace, et ni `main` ni les bancs
namespace oprust {
#endif
extern "C" char** environ;
// Avant macOS 14.4, os_sync_* n'existe pas : __ulock (privé), comme le fait le côté Rust.
static const int kWait = [] { if (__builtin_available (macOS 14.4, *)) return 0; return 1; }();
extern "C" { extern void (*malloc_logger) (uint32_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t); }

// ---------------------------------------------------------------- allocations dans les fils audio
static pthread_key_t gRole;                       // 0 = autre fil, 1 = moteur, 2 = dans un plugin
static void (*gSpyRole) (int) = (void (*) (int)) dlsym (RTLD_DEFAULT, "spy_role");      // spy.c, s'il est chargé
static void setRole (intptr_t r) { if (gSpyRole) gSpyRole ((int) r); pthread_setspecific (gRole, (void*) r); }     // l'espion d'abord : sa variable par fil s'alloue ici
static std::atomic<long> gAllocEngine { 0 }, gAllocPlugin { 0 };
static std::atomic<bool> gCounting { false };
static void count (bool on) { if (auto f = (void (*) (int)) dlsym (RTLD_DEFAULT, "spy_on")) f (on); gCounting.store (on); }
static const bool gTrace = getenv ("OP_ALLOC_TRACE") != nullptr;
static void onMalloc (uint32_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t) {
    if (! gCounting.load (std::memory_order_relaxed)) return;
    const auto role = (intptr_t) pthread_getspecific (gRole);
    // OP_ALLOC_TRACE : d'où vient chaque allocation du moteur.
    if (role == 1 && gTrace) { setRole (0); void* pc[14]; const int n = backtrace (pc, 14); backtrace_symbols_fd (pc + 1, n - 1, 2); (void) ::write (2, "--\n", 3); setRole (1); }
    if (role) (role == 2 ? gAllocPlugin : gAllocEngine).fetch_add (1, std::memory_order_relaxed);
}
static double cpuOf (pid_t pid) {
    rusage_info_v4 ri {};
    if (proc_pid_rusage (pid, RUSAGE_INFO_V4, (rusage_info_t*) &ri) != 0) return 0;
    return ticksToMs (ri.ri_user_time + ri.ri_system_time) / 1000.0;
}

// ---------------------------------------------------------------- mémoire partagée avec un hôte
constexpr int kHostBlock = 1024, kMaxAutos = 16;     // plugins automatisés par chaîne isolée
struct alignas (64) PSlot {
    alignas (64) std::atomic<uint32_t> sreq { 0 };
    alignas (64) std::atomic<uint32_t> sdone { 0 };
    alignas (64) std::atomic<uint32_t> claimed { 0 };
    int32_t latency = 0, keyed = 0;        // keyed : le moteur dépose une clé
    alignas (64) float in[2][kHostBlock];
    float out[2][kHostBlock], key[2][kHostBlock];
    int32_t numLags = 0, lags[kMaxAutos] {}, numTicks[kMaxAutos] {};
    OPTick ticks[kMaxAutos][OP_TICKS] {};
    double tail = 0; int32_t numMidi = 0; std::atomic<int32_t> held { 0 }; OPMidi midi[OP_POST];      // la queue de l'instrument, ses messages, les notes qu'il tient
};
struct PRegion {
    std::atomic<int32_t> ready { 0 }, quit { 0 }, dead { 0 };
    char error[256] = {};
    alignas (64) std::atomic<uint32_t> req { 0 };
    alignas (64) PSlot slots[1];
};
static size_t pregionBytes (int n) { return offsetof (PRegion, slots) + sizeof (PSlot) * (size_t) std::max (1, n); }

#include "effects.h"
// ---------------------------------------------------------------- le projet
struct ParamDef { int index; OPCurve curve; };      // -1 : le son sec, -2 : le son traité
// La source ARA d'un objet (ara.h) : le fichier et la fenêtre qu'elle joue, et l'archive de ses retouches (un rendu seul la lit : en lecture, l'instance fait foi).
struct AraDef { juce::String file, identifier, name; double start = 0, duration = 0, offset = 0; juce::String data, sourceID, modID, docArchiveID; std::shared_ptr<const struct Tempo> tempo {}; };
struct PluginDef { juce::String identifier, state, name; bool instrument = false; juce::String layout {}; float undo = 1; float in = 1, out = 1, dry = 0, wet = 1; int fold = 3; std::vector<ParamDef> autos {}; bool picked = false; juce::String uid {}; int hash = 0, oldHash = 0; const juce::MemoryBlock* bytes = nullptr; int program = 0; juce::String base {}, key {}; std::shared_ptr<AraDef> ara {}; std::shared_ptr<const struct Tempo> tempo {}; };   // tempo : la carte que suit son objet, nulle si le projet n'a qu'un tempo ; trims, et ce qu'une paire devient pour une entrée mono (1 L, 2 R, 3 somme)
struct FxDef { int kind = OP_FX_PLUGIN, id = 0, key = 0; float p[6] {}; std::vector<OPCurve> curves; std::vector<int> plugins; std::vector<std::vector<FxDef>> voices; juce::String uid {}; juce::String metered {}, heardIn {}, heardOut {}; float undo = 1; bool isPlugins() const { return kind == OP_FX_PLUGIN || kind == OP_FX_INSTRUMENT; } };        // une suite de plugins = une chaîne
// Un fichier son : entier dans `data`, ou lu par pages. version : combien de fois son fichier a changé sous l'app.
struct Sound {
    juce::AudioBuffer<float> data; double sr = 0; int version = 0; int64_t frames = 0; const void* stream = nullptr;
    Sound() = default; Sound (const Sound&) = delete; ~Sound() { if (stream) op_stream_release (stream); }
    OPSource source() const { const int ch = data.getNumChannels(); return { { ch > 0 ? data.getReadPointer (0) : nullptr, ch > 1 ? data.getReadPointer (1) : nullptr }, frames, sr, stream }; }
};
// Le lecteur d'un long fichier. Son descripteur reste ouvert : un fichier effacé ou remplacé garde le son qu'il avait, jusqu'à ce que l'app le relise.
struct DiskFile {
    juce::File file; int ch = 0; std::mutex lock; juce::FileInputStream* in = nullptr; std::unique_ptr<juce::AudioFormatReader> r; struct stat was {};
    bool open() {
        r.reset(); in = nullptr; if (::stat (file.getFullPathName().toRawUTF8(), &was) != 0) return false;
        // Le nom du fichier ne compte pas : le contenu dit lequel des deux formats c'est.
        for (int k = 0; k < 2 && ! r; ++k) {
            auto s = std::make_unique<juce::FileInputStream> (file); if (! s->openedOk()) return false; auto* p = s.get();
            std::unique_ptr<juce::AudioFormat> f; if (k == 0) f = std::make_unique<juce::WavAudioFormat>(); else f = std::make_unique<juce::AiffAudioFormat>();
            r.reset (f->createReaderFor (s.release(), true)); if (r) in = p;
        }
        return r != nullptr;
    }
    // Réécrit sur place (même fichier, autre date) : la taille des échantillons a pu changer, on relit l'en-tête avant de lire la suite.
    bool fresh() {
        struct stat s {}; if (::stat (file.getFullPathName().toRawUTF8(), &s) != 0 || s.st_ino != was.st_ino || s.st_dev != was.st_dev) return r != nullptr;
        if (r && s.st_size == was.st_size && s.st_mtimespec.tv_sec == was.st_mtimespec.tv_sec && s.st_mtimespec.tv_nsec == was.st_mtimespec.tv_nsec) return true;
        return open() && std::min (2, (int) r->numChannels) == ch;
    }
    bool read (int64_t from, int n, float* const* out) {
        static const int slow = [] { const char* e = getenv ("OP_DISK_MS"); return e ? atoi (e) : 0; }(); if (slow) usleep ((useconds_t) slow * 1000);      // un disque lent, pour les essais
        std::lock_guard<std::mutex> g (lock); if (! fresh()) return false;
        juce::AudioBuffer<float> b (const_cast<float**> (out), ch, n); r->read (&b, 0, n, from, true, true);
        return ! in->getStatus().failed();
    }
};
// Plus gros que ça une fois décodé, un WAV ou un AIFF reste sur le disque. Les autres formats ne se lisent pas par morceaux au bon échantillon.
static int64_t streamFrom() { static const int64_t b = [] { const char* e = getenv ("OP_STREAM_MB"); return (int64_t) ((e ? atof (e) : 4.0) * 1048576); }(); return b; }
static bool stream (Sound& s, const juce::File& file, const juce::AudioFormatReader& r) {
    const int ch = std::min (2, (int) r.numChannels); const auto name = r.getFormatName();
    if (r.lengthInSamples * ch * 4 < streamFrom() || r.lengthInSamples > (int64_t (1) << 36) || ch < 1 || ! (name.startsWith ("WAV") || name.startsWith ("AIFF"))) return false;
    // Un descripteur par long fichier : la limite d'une app Mac est de 256.
    static const bool room = [] { rlimit l; if (getrlimit (RLIMIT_NOFILE, &l) == 0 && l.rlim_cur < 10240) { l.rlim_cur = std::min<rlim_t> (l.rlim_max, 10240); setrlimit (RLIMIT_NOFILE, &l); } return true; }(); (void) room;
    auto f = std::make_unique<DiskFile>(); f->file = file; f->ch = ch;
    if (! f->open() || f->r->lengthInSamples != r.lengthInSamples || f->r->numChannels != r.numChannels || f->r->sampleRate != r.sampleRate) return false;
    s.frames = r.lengthInSamples; s.sr = r.sampleRate; const auto dev = (int64_t) f->was.st_dev;
    s.stream = op_stream_create (s.frames, ch, dev, [] (void* c, int64_t from, int32_t n, float* const* out) { return (int32_t) ((DiskFile*) c)->read (from, n, out); }, [] (void* c) { delete (DiskFile*) c; }, f.release());
    return true;
}
struct SendDef { OPSend s; juce::String to; bool wet = false, follows = true; OPNode node {}; std::vector<FxDef> fx {}; };
// Le tempo et la tête de lecture, comme les donne Tracktion : la position du bloc en cours sur ce fil, sinon la dernière connue.
struct Head { int64_t time = 0; int32_t playing = 0; }; static thread_local Head tlHead;
#include "tempo.h"
// Un rendu a le sien : il tourne pendant la lecture, à une autre fréquence.
struct Transport : juce::AudioPlayHead {
    std::atomic<double> bpm { 120 }, sr { 48000 }; std::atomic<int> num { 4 }, den { 4 };
    Beat beat() const {
        if (tlBeat) return *tlBeat; const double t = (double) tlHead.time / sr.load(); if (tlTempo) return tlTempo->beat (t);
        const double q = t * bpm.load() / 60.0, bar = 4.0 * num.load() / den.load(); return { bpm.load(), q, std::floor (q / bar) * bar, num.load(), den.load() };
    }
    juce::Optional<PositionInfo> getPosition() const override {
        PositionInfo r; const double t = (double) tlHead.time / sr.load(); const auto b = beat();
        r.setIsPlaying (tlHead.playing != 0); r.setIsRecording (false); r.setIsLooping (false); r.setTimeInSeconds (t); r.setTimeInSamples (tlHead.time); r.setBpm (b.bpm); r.setTimeSignature (TimeSignature { b.num, b.den });
        r.setPpqPosition (b.ppq); r.setPpqPositionOfLastBarStart (b.bar); r.setFrameRate (juce::AudioPlayHead::fps25); return r;
    }
};
static Transport gTransport;
struct Plan {
    Transport* transport = &gTransport;
    // Sous un solo, l'app a déjà composé qui se tait (« listening ») : les muets et les envois du document sont le dernier mot.
    bool listened = false, detach = false; juce::StringArray wetOnly, shutKeys;      // detach : un stem détaché du Main ne s'y entend pas (en lecture ; un export le garde, comme sous Tracktion)
    const std::map<juce::String, juce::XmlElement>* living = nullptr;      // dans l'app : les états que les instances tiennent, à la place de ceux du document
    std::vector<OPNode> nodes; std::vector<OPSend> sends; std::vector<std::vector<FxDef>> fx;
    std::vector<PluginDef> plugins; std::vector<std::vector<int>> chains;
    std::vector<std::shared_ptr<Sound>> sounds; std::map<juce::String, std::shared_ptr<Sound>>* cache = nullptr; std::vector<juce::String> names;   // names : ce qui reconnaît un nœud d'un projet modifié à l'autre
    std::map<juce::String, int> soundIndex, stems, ids;
    std::map<juce::String, int> skipped; std::map<juce::String, juce::var> links; std::vector<std::unique_ptr<std::vector<OPNote>>> notes; std::vector<int> tails; double sr = 48000, tempo = 120;
    std::vector<SendDef> pending; std::vector<juce::String> keySources; std::map<juce::String, int> marks;     // la source de chaque clé (numéro - 1), un numéro par aux visé d'un marqueur
    std::deque<std::vector<OPPoint>> points; std::deque<std::vector<OPCurve>> curves; std::deque<std::vector<OPKnot>> warps; std::deque<std::vector<OPFold>> folds; std::deque<std::vector<OPPass>> passes; juce::var tuning, lanes, turns; TempoRef clock; double origin = 0; bool compat = false;   // lanes, origin, clock (sa carte de tempo), turns (une boucle que la copie d'un rendu a perdue) : ceux de l'objet en cours
    juce::File folder; bool loadAudio = true, ara = false;      // ara : l'app sait ouvrir une source ARA ; sinon l'objet joue son fichier
    // Ce qui sort droit sur la carte : le Main, et chaque stem qui a une paire à lui. `pair` -1 : la carte ne l'a pas, il joue sans s'entendre. `latency` : échantillons, 0 = celle de la carte.
    struct Root { int node, pair, latency; }; std::vector<Root> roots; int pairs = 1;      // pairs : combien la carte en a d'ouvertes
    std::set<juce::String> played, onObjects;      // un id de plugin = une instance : en double (projet abîmé), seul le premier hôte du fichier l'a
};
// Les plugins que portent les objets : ils passent avant ceux des stems, posés les premiers dans le graphe mais écrits après.
static void pluginsOf (const juce::var& list, std::set<juce::String>& out) {
    for (int i = 0; i < list.size(); ++i) {
        const auto& q = list[i];
        if (q["rack"].isObject()) { for (int v = 0; v < q["rack"]["voices"].size(); ++v) pluginsOf (q["rack"]["voices"][v], out); }
        else if (q["fxBlock"].isObject()) pluginsOf (q["fxBlock"]["plugins"], out);
        else out.insert (q["id"].toString());
    }
}
static void pluginsOnObjects (const juce::var& items, std::set<juce::String>& out) {
    for (int i = 0; i < items.size(); ++i) {
        const auto& it = items[i]; pluginsOf (it["instruments"], out); pluginsOf (it["plugins"], out);
        for (int k = 0; k < it["sends"].size(); ++k) pluginsOf (it["sends"][k]["plugins"], out);
        pluginsOnObjects (it["kind"]["children"], out);
    }
}
static double num (const juce::var& v, const char* k, double d = 0) { auto x = v[k]; return x.isVoid() ? d : (double) x; }
static int curveOf (const juce::var& v) {
    return std::max (0, juce::StringArray { "linear", "convex", "concave", "sCurve", "sCurveInverse" }.indexOf (v["shape"].toString()));
}
// ---------------- les courbes d'un objet
// Comme l'app avant l'envoi à Tracktion (AutomationCurveShape.engineSegments, clippedAtZero) : pour la comparaison seulement.
static double bendAt (double u, double c) { return u * (1 - c) / (1 + c - 2 * c * u); }
static std::vector<OPPoint> asTracktion (const std::vector<OPPoint>& in, double span, double origin) {
    std::vector<OPPoint> out;
    for (size_t i = 0; i < in.size(); ++i) {
        const auto p = in[i]; if (i + 1 == in.size()) { out.push_back ({ p.t, p.v, std::abs (p.c) >= 1 ? p.c : 0 }); break; }
        const auto q = in[i + 1]; const double c = p.c;
        if (std::abs (c) >= 1 || c == 0 || p.v == q.v || q.t <= p.t) { out.push_back ({ p.t, p.v, std::abs (c) >= 1 && p.v != q.v ? p.c : 0 }); continue; }
        out.push_back ({ p.t, p.v, 0 });
        const double dur = q.t - p.t, tol = 0.001 * span / std::abs ((double) (q.v - p.v)), least = 0.001 / dur, r = (1 + c) / (1 - c);
        std::function<void (double, double, int)> cut = [&] (double a, double b, int depth) {
            if (depth >= 12 || b - a <= least) return;
            auto f = [&] (double u) { return u / (u + (1 - u) * r); }; const double slope = (f (b) - f (a)) / (b - a); double u = (a + b) / 2, err = 0;
            if (slope > 0) { u = (std::sqrt (r / slope) - r) / (1 - r); if (! (u > a && u < b)) u = (a + b) / 2; err = std::abs (f (u) - (f (a) + slope * (u - a))); }
            if (err <= tol) return;
            cut (a, u, depth + 1); out.push_back ({ p.t + u * dur, (float) (p.v + (double) (q.v - p.v) * bendAt (u, c)), 0 }); cut (u, b, depth + 1);
        };
        cut (0, 1, 0);
    }
    for (auto& p : out) p.t += origin;
    if (! out.empty() && out[0].t < 0) {
        size_t k = 0; while (k < out.size() && out[k].t < 0) ++k;
        OPPoint z { 0, op_curve_value (out.data(), (int) out.size(), 0), k < out.size() ? (out[k].t > 0 ? out[k - 1].c : out[k].c) : out.back().c };
        while (k < out.size() && out[k].t <= 0) ++k;
        out.erase (out.begin(), out.begin() + (long) k); out.insert (out.begin(), z);
    }
    return out;
}
// Les points de `lane`, en temps du projet. `lo`, `hi` : la plage du modèle ; `to0`, `to1` : celle du paramètre.
static bool curveFrom (Plan& p, const juce::var& lane, float lo, float hi, float to0, float to1, int param, OPCurve& c) {
    std::vector<OPPoint> v; const auto& q = lane["points"];
    for (int i = 0; i < q.size(); ++i) v.push_back ({ num (q[i], "t"), juce::jlimit (lo, hi, (float) num (q[i], "v")), juce::jlimit (-1.0f, 1.0f, (float) num (q[i], "c")) });
    if (v.empty()) return false;
    std::stable_sort (v.begin(), v.end(), [] (auto& a, auto& b) { return a.t < b.t; });
    if (p.compat) v = asTracktion (v, hi - lo, p.origin); else for (auto& x : v) x.t += p.origin;
    if (lo != to0 || hi != to1) for (auto& x : v) x.v = to0 + (x.v - lo) / (hi - lo) * (to1 - to0);
    p.points.push_back (std::move (v)); c = { param, (int32_t) p.points.back().size(), p.points.back().data() }; return true;
}
static juce::var laneOf (const Plan& p, const char* type, const char* key = nullptr, const juce::String& id = {}, const juce::String& paramID = {}) {
    for (int i = 0; i < p.lanes.size(); ++i) { const auto q = p.lanes[i]["param"]; if (q["type"].toString() == type && (! key || q[key].toString() == id) && (paramID.isEmpty() || q["paramID"].toString() == paramID)) return p.lanes[i]; }
    return {};
}
struct Knob { const char* id; float lo, hi; int index; };
static void addKnobs (Plan& p, FxDef& f, const juce::String& plugin, std::initializer_list<Knob> knobs) {
    OPCurve c; for (auto& k : knobs) if (curveFrom (p, laneOf (p, "plugin", "pluginKey", plugin, k.id), 0, 1, k.lo, k.hi, k.index, c)) f.curves.push_back (c);
}
static FxDef gainFx (float db, float pan = 0, bool muted = false) { FxDef f; f.kind = OP_FX_GAIN; f.p[0] = db; f.p[1] = pan; f.p[2] = muted; return f; }
static int foldOf (const juce::String& m) { return 1 + std::max (0, juce::StringArray { "left", "right", "sum" }.indexOf (m)); }
// Une série du projet. Les racks gardent leur forme ; un bac FX est déplié à sa place, éteint d'un coup par son propre interrupteur.
// `heads` : les instruments de l'objet. Les branches qui les portent (`instrumentSlots`) commencent chacune par le sien ; une branche vide reste muette.
static void addPlugins (Plan& p, std::vector<FxDef>& out, const juce::var& list, bool instrument = false, const juce::var* heads = nullptr) {
    bool picked = false;                            // un choix de canal juste avant : la paire est déjà L = R
    for (int i = 0; i < list.size(); ++i) {
        const auto& q = list[i];
        if (q["channelPick"].isObject()) { if ((bool) q["isEnabled"]) { FxDef f; f.kind = OP_FX_PICK; f.uid = q["id"].toString(); f.id = foldOf (q["channelPick"]["mode"].toString()); out.push_back (f); picked = true; } continue; }
        if (q["sendMarker"].isObject()) { FxDef f; f.kind = OP_FX_MARK; f.id = p.marks.emplace (q["sendMarker"]["auxID"].toString(), (int) p.marks.size() + 1).first->second; out.push_back (f); continue; }
        const bool after = std::exchange (picked, false);
        if (const auto r = q["rack"]; r.isObject()) {
            FxDef f; f.kind = OP_FX_RACK; f.uid = q["id"].toString();
            int head = 0;
            for (int v = 0; v < r["voices"].size(); ++v) {
                f.voices.emplace_back(); if (heads && (bool) r["instrumentSlots"][v]) addPlugins (p, f.voices.back(), juce::Array<juce::var> ((*heads)[head++]), true);
                addPlugins (p, f.voices.back(), r["voices"][v], instrument);
                const bool m = v < r["voiceMutes"].size() && (bool) r["voiceMutes"][v];
                f.voices.back().push_back (gainFx (m ? -96.0f : v < r["wetDb"].size() ? (float) (double) r["wetDb"][v] : 0.0f));
            }
            out.push_back (std::move (f)); continue;
        }
        if (const auto b = q["fxBlock"]; b.isObject()) {
            const auto def = p.links.find (b["linkID"].toString());
            const juce::var o = (bool) b["isDetached"] ? b["local"] : def == p.links.end() ? juce::var() : def->second;
            if (o["isEnabled"].isVoid() || (bool) o["isEnabled"]) addPlugins (p, out, b["plugins"], instrument);
            continue;
        }
        if (const auto uid = q["id"].toString(); uid.isNotEmpty() && (p.onObjects.count (uid) > 0 || ! p.played.insert (uid).second)) continue;
        if (! (bool) q["isEnabled"]) continue;
        const auto id = q["identifier"].toString();
        std::unique_ptr<juce::XmlElement> xml;
        if (p.living) if (auto it = p.living->find (q["id"].toString()); it != p.living->end()) xml = std::make_unique<juce::XmlElement> (it->second);
        if (! xml) xml = juce::parseXML (q["stateXML"].toString());
        auto a = [&] (const char* n, double d) { return (float) (xml ? xml->getDoubleAttribute (n, d) : d); };
        const float in = (float) num (q, "inputTrimDb"), end = (float) (num (q, "outputTrimDb") + num (q, "compensationDb"));
        const auto source = q["sidechain"]["sourceID"].toString();
        auto key = [&] { if (source.isEmpty()) return 0; p.keySources.push_back (source); return (int) p.keySources.size(); };
        if (const auto fmt = q["formatName"].toString(); fmt == "AudioUnit" || fmt == "VST3" || Effect::kind (id)) {
            const auto* inside = fmt == "AudioUnit" || fmt == "VST3" ? nullptr : Effect::kind (id);
            PluginDef d { id, xml ? xml->getStringAttribute ("state") : juce::String(), q["name"].toString(), instrument }; d.tempo = p.clock;
            if (inside) d.state = Effect::pack (*inside, [&] (const char* n) { return xml ? xml->getStringAttribute (n) : juce::String(); }); else if (xml) d.layout = xml->getStringAttribute ("base64:layout");
            d.undo = juce::Decibels::decibelsToGain ((float) num (q, "compensationDb")); d.in = juce::Decibels::decibelsToGain (in); d.out = juce::Decibels::decibelsToGain (end);
            if (! inside) { d.dry = a ("dry", 0); d.wet = a ("wet", 1); }
            for (int k = 0; k < p.lanes.size(); ++k) if (const auto t = p.lanes[k]["param"]; t["type"].toString() == "plugin" && t["pluginKey"].toString() == q["id"].toString()) {
                const auto n = t["paramID"].toString(); OPCurve c;
                if (inside) { for (size_t i = 0; i < inside->knobs.size(); ++i) if (const auto& kn = inside->knobs[i]; n.isNotEmpty() && n == kn.id && curveFrom (p, p.lanes[k], 0, 1, kn.lo, kn.hi, 0, c)) d.autos.push_back ({ (int) i, c }); }
                else if (curveFrom (p, p.lanes[k], 0, 1, 0, 1, 0, c)) d.autos.push_back ({ n == "dry level" ? -1 : n == "wet level" ? -2 : n.getIntValue(), c });
            }
            d.picked = after; d.fold = after ? 1 : q["monoFold"].isVoid() ? 3 : foldOf (q["monoFold"].toString());
            d.uid = q["id"].toString(); if (xml) { d.hash = xml->getStringAttribute ("uniqueId").getHexValue32(); d.oldHash = xml->getStringAttribute ("uid").getHexValue32(); d.program = xml->getIntAttribute ("programNum"); if (fmt == "VST3" && xml->hasAttribute ("name")) d.name = xml->getStringAttribute ("name"); }
            p.plugins.push_back (d); const int k = (int) p.plugins.size() - 1;
            if (out.empty() || out.back().kind != OP_FX_PLUGIN || instrument || source.isNotEmpty()) { out.push_back ({}); if (instrument) out.back().kind = OP_FX_INSTRUMENT; }
            if (source.isNotEmpty()) out.back().key = key();
            out.back().plugins.push_back (k);
        } else if (id == "compressor") {
            FxDef f; f.kind = OP_FX_COMPRESSOR; f.uid = q["id"].toString();
            f.p[0] = a ("threshold", juce::Decibels::decibelsToGain (-6.0f)); f.p[1] = a ("ratio", 0.5); f.p[2] = a ("attack", 100); f.p[3] = a ("release", 100); f.p[4] = a ("outputDb", 0); f.p[5] = a ("inputDb", 0); f.key = key();
            addKnobs (p, f, q["id"].toString(), { { "threshold", 0.01f, 1, 0 }, { "ratio", 0, 0.95f, 1 }, { "attack", 0.3f, 200, 2 }, { "release", 10, 300, 3 }, { "output gain", -10, 24, 4 }, { "input gain", -24, 24, 5 } });
            // Trois effets pour le moteur, un seul plugin pour l'app : on le mesure après le dernier, on l'écoute autour des trois.
            std::vector<FxDef> all; if (in != 0) all.push_back (gainFx (in)); all.push_back (f); if (end != 0) all.push_back (gainFx (end));
            all.front().heardIn = all.back().heardOut = all.back().metered = f.uid; all.back().undo = juce::Decibels::decibelsToGain ((float) num (q, "compensationDb"));
            for (auto& g : all) out.push_back (std::move (g));
        } else if (id == "objGainStage" || id == "objGainPanMute") {
            auto f = gainFx (a ("gainDb", 0), a ("pan", 0), a ("muted", 0) != 0); f.uid = f.metered = q["id"].toString();
            addKnobs (p, f, q["id"].toString(), { { "gain", -24, 24, 0 }, { "pan", -1, 1, 1 }, { "mute", 0, 1, 2 } }); out.push_back (std::move (f));
        }
        else p.skipped["plugin " + id]++;
    }
}
// Les chaînes isolables, dans l'ordre où `FxBuild` les rencontre.
static void collectChains (Plan& p, const std::vector<FxDef>& list) {
    for (auto& f : list) { for (auto& v : f.voices) collectChains (p, v); if (f.isPlugins()) p.chains.push_back (f.plugins); }
}
// Des définitions à la forme du moteur. `leaf (f, out)` pose les effets d'une suite de plugins, et rend faux pour tout arrêter.
struct Taps { virtual ~Taps() = default; virtual void* meter (const juce::String& plugin) = 0; virtual void* stem (const juce::String& node) = 0; virtual void* ear (const juce::String& plugin) = 0; };      // les vu-mètres et les oreilles de l'app
struct FxBuild {
    Taps* taps = nullptr;
    void tap (OPFx& o, const juce::String& metered, const juce::String& in, const juce::String& out, float undo) { if (! taps) return; if (metered.isNotEmpty()) o.meter = taps->meter (metered); if (in.isNotEmpty()) o.ear_in = taps->ear (in); if (out.isNotEmpty()) { o.ear_out = taps->ear (out); o.ear_gain = undo; } }
    std::deque<std::vector<OPFx>> fx; std::deque<std::vector<int32_t>> counts;
    template <typename P> void lag (OPFx& o, const P& p) { o.lags = nullptr; o.num_lags = 0; if (p.autos.empty() && ! p.placed) return; counts.push_back ({ o.latency }); o.lags = counts.back().data(); o.num_lags = 1; }
    void (*stamp) (std::vector<OPFx>&) = nullptr;
    template <typename Leaf> bool make (const std::vector<FxDef>& list, std::vector<OPFx>& out, Leaf&& leaf) {
        for (auto& f : list) {
            if (f.isPlugins()) { if (! leaf (f, out)) return false; continue; }
            OPFx o {}; o.kind = f.kind; o.host = -1; o.id = f.id; o.key = f.key; memcpy (o.p, f.p, sizeof f.p); o.curves = f.curves.data(); o.num_curves = (int32_t) f.curves.size();
            if (f.kind == OP_FX_RACK) {
                std::vector<OPFx> all; std::vector<int32_t> n;
                for (auto& v : f.voices) { std::vector<OPFx> one; if (! make (v, one, leaf)) return false; if (stamp) stamp (one); n.push_back ((int32_t) one.size()); all.insert (all.end(), one.begin(), one.end()); }
                fx.push_back (std::move (all)); counts.push_back (std::move (n)); o.voices = fx.back().data(); o.counts = counts.back().data(); o.num_voices = (int32_t) f.voices.size();
            }
            tap (o, f.metered, f.heardIn, f.heardOut, f.undo); out.push_back (o);
        }
        return true;
    }
};
// Les instruments d'une chaîne, ceux des branches compris.
template <typename F> static void eachInstrument (const OPFx* f, int n, F&& see) {
    for (int i = 0; i < n; ++i) {
        if (f[i].kind == OP_FX_INSTRUMENT) see (f[i]);
        const OPFx* v = f[i].voices; for (int k = 0; k < f[i].num_voices; v += f[i].counts[k++]) eachInstrument (v, f[i].counts[k], see);
    }
}
static bool holdsInstrument (const std::vector<FxDef>& l) { for (auto& f : l) { if (f.kind == OP_FX_INSTRUMENT) return true; for (auto& v : f.voices) if (holdsInstrument (v)) return true; } return false; }
static bool onHost (const OPFx* f, int n, int host) {
    for (int i = 0; i < n; ++i) {
        if (f[i].host == host) return true;
        const OPFx* v = f[i].voices; for (int k = 0; k < f[i].num_voices; v += f[i].counts[k++]) if (onHost (v, f[i].counts[k], host)) return true;
    }
    return false;
}
static int addNode (Plan& p, OPNode n) {
    if (n.parent >= 0) {
        const auto& g = p.nodes[(size_t) n.parent]; n.folds = g.folds; n.num_folds = g.num_folds;
        if (g.kind == OP_GROUP && g.duration < 1e5) { std::vector<OPFold> f (g.folds, g.folds + g.num_folds); f.push_back ({ g.start, g.start + g.duration, g.loop_in, g.loop_out }); p.folds.push_back (std::move (f)); n.folds = p.folds.back().data(); n.num_folds = (int32_t) p.folds.back().size(); }
    }
    p.nodes.push_back (n); p.fx.push_back ({}); p.names.push_back ({}); return (int) p.nodes.size() - 1; }

// La courbe d'une note MPE : bend en demi-tons, pression et timbre de 0 à 1 ; [t, v, c, ...], temps en beats depuis le début de la note, mêmes points et même
// courbure qu'une automation. Rend ses valeurs entre `a` et `b` : celle de l'attaque, puis chaque valeur nouvelle, un pas au plus toutes les `step`.
template <typename Q, typename F> static void noteCurve (const juce::var& q, double a, double b, double step, double rest, Q&& quantised, F&& put) {
    std::vector<OPPoint> v; for (int j = 0; j + 2 < q.size(); j += 3) v.push_back ({ (double) q[j], (float) (double) q[j + 1], (float) (double) q[j + 2] });
    std::stable_sort (v.begin(), v.end(), [] (auto& x, auto& y) { return x.t < y.t; });
    size_t k = 0; int last = -1;
    auto at = [&] (double t) {
        while (k < v.size() && v[k].t <= t) ++k;
        double y = rest; if (! v.empty()) {
            if (k == 0) y = v[0].v; else if (k == v.size()) y = v.back().v;
            else { const auto &p = v[k - 1], &n = v[k]; const double u = (t - p.t) / (n.t - p.t), c = p.c; y = p.v + ((double) n.v - p.v) * (c >= 1 ? 0 : c <= -1 ? (u > 0 ? 1 : 0) : bendAt (u, c)); }
        }
        if (const int x = quantised (y); x != last) { last = x; put (t, x); }
    };
    at (a); if (v.size() < 2) return;
    double t = a; for (size_t j = 0; j < v.size(); ++j) {
        const double end = std::min (b, v[j].t); if (end <= t) continue;
        if (j > 0 && v[j].v != v[j - 1].v) for (double u = std::max (t, v[j - 1].t) + step; u < end - step * 0.5; u += step) at (u);
        if (v[j].t < b) at (v[j].t); t = end;
    }
}

// Un clip MIDI, réduit à ce qu'il JOUE. Les règles sont celles de l'app (syncMidiNotes, MidiContentWindow, MidiExpressions.played) : une note
// commencée avant le bord gauche est masquée, une note à cheval sur IN part de IN ; une expression entre avec sa valeur en cours et sort au repos.
//
// Un clip qui suit la référence d'accordage (`tuning` du document, posé par l'app) : pour chaque tour qui ne sonne pas pareil, son début sur la
// timeline puis, note par note, ce qui s'ajoute à son bend. Un tour = une liste de messages, les mêmes aux mêmes instants, au bend près.
static OPNode midiNode (Plan& p, const juce::var& it, OPNode n) {
    const auto kind = it["kind"]; const double beat = 60.0 / p.tempo, eps = 1e-9; auto ev = std::make_unique<std::vector<OPNote>>();
    OPNode m {}; m.kind = OP_MIDI; m.start = n.start; m.duration = n.duration; m.speed = 1; m.muted = n.muted == 1;
    double from = 0, to = n.duration / beat; const double in = num (it, "loopRangeStart") / beat, out = num (it, "loopRangeEnd", n.duration) / beat; const bool loop = (bool) it["loopEnabled"] && out - in > 1e-6;
    if (loop) { from = in; to = out; m.loop_out = (out - in) * beat; m.offset = in < 0 ? std::fmod (-in, out - in) * beat : 0; }
    auto add = [&] (double b, int x, int y, int z) { ev->push_back ({ (b - from) * beat, { (uint8_t) x, (uint8_t) y, (uint8_t) z }, {} }); };
    for (int i = 0; i < it["midiExpressions"].size(); ++i) {
        const auto& e = it["midiExpressions"][i]; const auto k = e["kind"].toString(); const auto& q = e["points"]; const int number = juce::jlimit (0, 127, k.retainCharacters ("0123456789").getIntValue());
        const int status = k == "bend" ? 0xe0 : k == "pressure" ? 0xd0 : k.startsWith ("cc") ? 0xb0 : k.startsWith ("poly") ? 0xa0 : 0; if (status == 0) { p.skipped["expression " + k]++; continue; }
        const int rest = status == 0xe0 ? 8192 : status != 0xb0 || number == 1 || (number >= 64 && number <= 69) ? 0 : -1;
        std::vector<std::pair<double, int>> all, v; for (int j = 0; j + 1 < q.size(); j += 2) all.push_back ({ (double) q[j], juce::jlimit (0, status == 0xe0 ? 16383 : 127, (int) q[j + 1]) });
        std::stable_sort (all.begin(), all.end(), [] (auto& a, auto& b) { return a.first < b.first; });
        int now = -1; for (auto& x : all) { if (x.first <= from + eps) now = x.second; else if (x.first < to) v.push_back (x); }
        if (now >= 0) v.insert (v.begin(), { from, now }); if (v.empty()) continue;
        if (const double end = std::max (from, to - 0.002); rest >= 0 && v.back().second != rest) { while (! v.empty() && v.back().first >= end) v.pop_back(); v.push_back ({ end, rest }); }
        for (auto& [b, x] : v) if (status == 0xe0) add (b, status, x & 127, x >> 7); else if (status == 0xd0) add (b, status, x, 0); else add (b, status, number, x);
    }
    const bool mpe = (bool) it["mpe"]; if (mpe) m.source = it["id"].toString().hashCode() | 1;
    struct N { double a, b; int pitch, vel, index; double origin; int ch; }; std::vector<N> l;
    for (int i = 0; i < kind["notes"].size(); ++i) {
        const auto& q = kind["notes"][i]; if ((bool) q["disabled"]) continue; double a = num (q, "startBeat"); const double origin = a, b = a + num (q, "lengthBeats");
        if (loop ? a >= out - eps || b <= in + eps : a < 0 || a >= to - 1e-6) continue;
        if (loop) a = std::max (a, in);
        if (b - a > 1e-5) l.push_back ({ a, b, juce::jlimit (0, 127, (int) num (q, "pitch")), juce::jlimit (0, 127, (int) num (q, "velocity")), i, origin, 0 });
    }
    std::stable_sort (l.begin(), l.end(), [] (auto& x, auto& y) { return x.a < y.a; });
    // Une note que la suivante, à la même hauteur, vient recouvrir ne s'éteint pas elle-même. Tracktion éteint les autres 0,1 ms trop tôt
    // (MidiNote::getPlaybackTime) : inaudible, mais un synthé qui range ses messages par bloc le montre.
    const double early = p.compat ? 0.0001 / beat : 0;
    // MPE : chaque note sur le canal qui se tait depuis le plus longtemps, sa fin n'est pas tordue par la suivante ; à quinze notes, la plus ancienne s'arrête.
    const auto tours = mpe && p.tuning.isObject() ? p.tuning[juce::Identifier (it["id"].toString())] : juce::var();
    std::vector<std::unique_ptr<std::vector<OPNote>>> turns;
    if (mpe) {
        struct Seat { double free = -1e300; int note = -1; } seats[16];
        for (size_t i = 0; i < l.size(); ++i) {
            int c = 1; for (int k = 2; k < 16; ++k) if (seats[k].free < seats[c].free) c = k;
            if (seats[c].free > l[i].a + eps) { c = 1; for (int k = 2; k < 16; ++k) if (l[(size_t) seats[k].note].a < l[(size_t) seats[c].note].a) c = k; auto& was = l[(size_t) seats[c].note]; was.b = l[i].a; }
            l[i].ch = c; seats[c] = { std::min (l[i].b, to), (int) i };
        }
        const auto shared = *ev;
        for (int tour = 0; tour < std::max (1, tours.size()); ++tour) {
        if (tour > 0) { turns.push_back (std::move (ev)); ev = std::make_unique<std::vector<OPNote>> (shared); }
        for (auto& x : l) {
            const double lift = tours.size() > 0 ? (double) tours[tour][x.index + 1] : 0;
            const auto& q = kind["notes"][x.index]; const double end = std::min (x.b, to); if (end <= x.a) continue;
            const double a = x.a - x.origin, b = end - x.origin, step = 0.003 / beat; const int c = x.ch;
            noteCurve (q["bend"], a, b, step, 0, [lift] (double y) { return juce::jlimit (0, 16383, (int) std::lround (8192 + (y + lift) / 48 * 8192)); }, [&] (double t, int v) { add (x.origin + t, 0xe0 | c, v & 127, v >> 7); });
            const auto seven = [] (double y) { return juce::jlimit (0, 127, (int) std::lround (y * 127)); };
            noteCurve (q["pressure"], a, b, step * 2, 0, seven, [&] (double t, int v) { add (x.origin + t, 0xd0 | c, v, 0); });
            noteCurve (q["timbre"], a, b, step * 2, 0.5, seven, [&] (double t, int v) { add (x.origin + t, 0xb0 | c, 74, v); });
            add (x.a, 0x90 | c, x.pitch, x.vel); if (! loop || end < out) add (end, 0x80 | c, x.pitch, 0);
        }
        }
        turns.push_back (std::move (ev)); ev = std::move (turns.front());
    }
    else for (size_t i = 0; i < l.size(); ++i) {
        bool covered = false; for (size_t j = i + 1; j < l.size() && l[j].a < l[i].b && ! covered; ++j) covered = l[j].pitch == l[i].pitch;
        const double off = std::min (l[i].b, to) - early; if (! covered && off <= l[i].a) continue;
        add (l[i].a, 0x90, l[i].pitch, l[i].vel); if (! covered && (! loop || off < out)) add (off, 0x80, l[i].pitch, 0);
    }
    // Tracktion retranche IN deux fois aux contrôleurs d'un clip bouclé (MidiControllerEvent::getEditBeats) : ils jouent en avance de IN sur les notes.
    if (p.compat && loop && in > 0) {
        std::vector<OPNote> all; const double per = m.loop_out;
        for (int k = 0; k < (int) std::ceil (n.duration / per); ++k) for (auto x : *ev) { const bool note = (x.b[0] & 0xe0) == 0x80; x.t += k * per; if (! note) x.t = std::max (0.0, x.t - in * beat); all.push_back (x); }
        *ev = std::move (all); m.loop_out = 0;
    }
    // MPE : l'extinction d'abord, les valeurs de la note suivante ne touchent pas celle qui finit.
    auto rank = [mpe] (const OPNote& x) { const int k = x.b[0] & 0xf0; return k == 0x80 ? (mpe ? 0 : 1) : k == 0x90 ? 2 : mpe ? 1 : 0; };
    auto order = [&] (std::vector<OPNote>& v) { std::stable_sort (v.begin(), v.end(), [&] (auto& a, auto& b) { return a.t != b.t ? a.t < b.t : rank (a) < rank (b); }); };
    order (*ev);
    if (turns.size() > 1) {
        std::vector<OPPass> v; for (size_t k = 0; k < turns.size(); ++k) { if (k > 0) order (*turns[k]); const auto& t = k > 0 ? *turns[k] : *ev; v.push_back ({ (double) tours[(int) k][0], t.data(), (int32_t) t.size(), 0 }); }
        p.passes.push_back (std::move (v)); m.passes = p.passes.back().data(); m.num_passes = (int32_t) turns.size();
        for (size_t k = 1; k < turns.size(); ++k) p.notes.push_back (std::move (turns[k]));
    }
    m.midi = ev->data(); m.num_midi = (int) ev->size(); p.notes.push_back (std::move (ev)); return m;
}

// La queue d'un objet MIDI (règle de l'app, midiTailForKey:) : le synthé sonne encore après la fin, 3 s s'il n'annonce rien, 10 au plus, et 50 ms pour fermer.
// La fenêtre du nœud s'allonge, celle de ses notes non. `tailOf (i, a)` : `a` reçoit ce qu'annonce chaque instrument du nœud i, la plus longue queue l'emporte.
template <typename F> static void openTails (Plan& p, F&& tailOf) {
    for (int i : p.tails) {
        double tail = 0; tailOf (i, [&] (double said) { tail = std::max (tail, said > 0 && std::isfinite (said) ? std::min (10.0, said) : 3.0); }); if (tail <= 0) tail = 3.0;
        auto longer = [&] (OPNode& n) { n.duration += tail; n.fade_out = std::min (0.05, tail); n.curve_out = 0; };
        longer (p.nodes[(size_t) i]); for (auto& s : p.sends) if (s.from == i && s.bare) longer (p.nodes[(size_t) s.to]);
    }
    p.tails.clear();
}

// Les nœuds de l'app (SpeedWarp.swift) : 32 morceaux par segment courbe, 3 par marche. La durée des objets en dépend : ne pas affiner.
static std::vector<OPKnot> speedKnots (const juce::var& lane) {
    std::vector<OPPoint> in; std::vector<OPKnot> out; if (auto* a = lane["points"].getArray()) for (auto& q : *a) in.push_back ({ num (q, "t"), (float) num (q, "v"), (float) num (q, "c") });
    std::stable_sort (in.begin(), in.end(), [] (auto& a, auto& b) { return a.t < b.t; });
    auto push = [&] (double t, double v) { v = juce::jlimit (-48.0, 48.0, v); if (! out.empty() && t <= out.back().t) { if (t == out.back().t) out.back().st = v; return; } out.push_back ({ t, v }); };
    for (size_t i = 0; i < in.size(); ++i) {
        const auto p = in[i]; push (p.t, p.v); if (i + 1 == in.size()) break;
        const auto q = in[i + 1]; const double c = p.c; if (c == 0 || p.v == q.v || q.t <= p.t) continue;
        auto at = [&] (double u) { push (p.t + u * (q.t - p.t), p.v + ((double) q.v - p.v) * (c >= 1 ? 0 : c <= -1 ? 1 : bendAt (u, c))); };
        if (std::abs (c) >= 1) { at (1e-6); at (1 - 1e-6); } else for (int k = 1; k < 32; ++k) at (k / 32.0);
    }
    return out;
}

// Un groupe range le sien sous une autre clé.
static juce::var instrumentsOf (const juce::var& it) { const auto a = it["instruments"]; return a.size() > 0 ? a : it["zoneInstruments"]; }
static bool hasInstrumentBranches (const juce::var& plugins) { for (int i = 0; i < plugins.size(); ++i) if (plugins[i]["rack"]["instrumentSlots"].isArray()) return true; return false; }
// Un objet enregistré deux fois au même endroit sous le même identifiant (vu dans un vrai projet) n'est joué qu'une fois, comme sous Tracktion.
static bool isRepeated (const juce::var& it, std::set<juce::String>& heard) { const auto id = it["id"].toString(); return id.isNotEmpty() && ! heard.insert (id).second; }

// Un maillon d'un envoi : la fenêtre et les fondus de `o`, objet ou groupe, et son volume et son pan si l'envoi les suit (`source` = 1 : un fader, pas un niveau).
static OPNode sendNode (const OPNode& o, bool follows) {
    OPNode w {}; w.kind = OP_SEND; w.speed = 1; w.start = o.start; w.duration = o.duration; w.fade_in = o.fade_in; w.fade_out = o.fade_out; w.curve_in = o.curve_in; w.curve_out = o.curve_out;
    w.bend_in = o.bend_in; w.bend_out = o.bend_out; w.folds = o.folds; w.num_folds = o.num_folds; w.source = 1;
    if (follows) { w.gain_db = o.gain_db; w.pan = o.pan; w.curves = o.curves; w.num_curves = o.num_curves; }
    return w;
}

static void addItem (Plan& p, const juce::var& it, int parent, bool underHost = false) {
    const auto kind = it["kind"]; const auto type = kind["type"].toString();
    if (it["video"].isObject() && ! it.hasProperty ("definitionID")) return;     // l'IMAGE d'une vidéo : son fichier porte aussi du son (.mp4), que l'import a déjà extrait à côté. Un consolidé qui montre une image joue sa wave
    OPNode n {};
    n.parent = parent; n.start = num (it, "startTime"); n.duration = num (it, "duration");
    n.muted = (bool) it["isMuted"] ? 1 : p.wetOnly.contains (it["id"].toString()) ? 2 : 0; n.gain_db = (float) num (it, "volume"); n.pan = (float) num (it, "pan");
    n.fade_in = num (it, "fadeIn"); n.fade_out = num (it, "fadeOut");
    n.curve_in = curveOf (it["fadeInCurve"]); n.curve_out = curveOf (it["fadeOutCurve"]);
    n.bend_in = (float) num (it["fadeInCurve"], "amount", 1); n.bend_out = (float) num (it["fadeOutCurve"], "amount", 1);
    n.speed = 1;
    p.lanes = it["automation"]; p.origin = (bool) it["isInfinite"] ? 0 : n.start;
    { std::vector<OPCurve> v; OPCurve c; if (curveFrom (p, laneOf (p, "volume"), -96, 40, -96, 40, 0, c)) v.push_back (c); if (curveFrom (p, laneOf (p, "pan"), -1, 1, -1, 1, 1, c)) v.push_back (c);
      if (! v.empty()) { p.curves.push_back (std::move (v)); n.curves = p.curves.back().data(); n.num_curves = (int32_t) p.curves.back().size(); } }
    if ((bool) it["isInfinite"]) { n.start = -1e5; n.duration = 2e5; }
    if (type == "clip") {
        n.kind = OP_CLIP; n.offset = num (kind, "sourceOffset"); n.speed = num (kind, "speedRatio", 1); n.reversed = (bool) kind["isReversed"];
        if (auto k = speedKnots (laneOf (p, "speed")); ! k.empty()) { p.warps.push_back (std::move (k)); n.warp = p.warps.back().data(); n.num_warp = (int32_t) p.warps.back().size(); n.speed = 1; }
        // La source parcourue depuis le bord gauche, courbe de vitesse comprise.
        auto travelled = [&n] (double t) { return n.num_warp ? op_warp_source (n.warp, n.num_warp, t) : t * n.speed; };
        const bool looped = (bool) it["loopEnabled"]; const double from = n.offset;
        if (looped && ! n.reversed) {
            // Bornes en secondes LOCALES à l'objet dans le projet, en secondes du FICHIER dans le moteur
            // (même conversion que EditViewModel.clipLoopFileBounds) ; la phase au bord gauche est offset - IN.
            const double len = num (kind, "fileDuration", 1e9);
            n.loop_in = std::max (0.0, from + travelled (num (it, "loopRangeStart")));
            n.loop_out = std::min (len, from + travelled (num (it, "loopRangeEnd", n.duration)));
            if (n.loop_out > n.loop_in) n.offset = std::max (0.0, from - n.loop_in);
        }
        const auto path = kind["filePath"].toString();
        auto found = p.soundIndex.find (path);
        if (found == p.soundIndex.end()) {
            std::shared_ptr<Sound> s; if (p.cache) if (auto c = p.cache->find (path); c != p.cache->end()) s = c->second;
            if (! s) s = std::make_shared<Sound>();
            if (p.loadAudio && s->sr <= 0) {
                juce::AudioFormatManager fm; fm.registerBasicFormats();
                const auto f = juce::File::isAbsolutePath (path) ? juce::File (path) : p.folder.getChildFile (path);
                std::unique_ptr<juce::AudioFormatReader> r (fm.createReaderFor (f));
                if (r && r->lengthInSamples > 0 && stream (*s, f, *r)) {}
                else if (r && r->lengthInSamples > std::numeric_limits<int>::max()) p.skipped["fichier trop long"]++;     // plus de 2^31 images : un tampon JUCE ne les compte pas
                else if (r && r->lengthInSamples > 0) {
                    s->sr = r->sampleRate; s->frames = r->lengthInSamples; const int ch = std::min (2, (int) r->numChannels);
                    s->data.setSize (ch, (int) r->lengthInSamples);
                    r->read (&s->data, 0, (int) r->lengthInSamples, 0, true, true);
                    // Un NaN ou un infini dans le fichier passerait pour toujours dans l'état des effets.
                    for (int c = 0; c < ch; ++c) for (auto *x = s->data.getWritePointer (c), *e = x + s->data.getNumSamples(); x != e; ++x) if (! std::isfinite (*x)) *x = 0;
                } else p.skipped["fichier illisible"]++;
            }
            if (p.cache && s->sr > 0) (*p.cache)[path] = s;
            p.sounds.push_back (std::move (s));
            found = p.soundIndex.emplace (path, (int) p.sounds.size() - 1).first;
        }
        n.source = found->second;
        if (p.loadAudio && p.sounds[(size_t) n.source]->sr <= 0) return;
        // À rebours, l'entrée se compte depuis la fin du fichier, et c'est le bord DROIT de l'objet qui la fixe.
        if (n.reversed && p.loadAudio) {
            const auto& s = *p.sounds[(size_t) n.source];
            const double len = (double) s.frames / s.sr, entry = from + travelled (n.duration);
            n.offset = std::max (0.0, len - entry);
            // Bouclé, le motif est joué depuis sa fin : compté de là, il va de len - OUT à len - IN, et la phase est OUT - entrée.
            if (looped) {
                const double in = std::max (0.0, entry - travelled (num (it, "loopRangeEnd", n.duration))), out = std::min (len, entry - travelled (num (it, "loopRangeStart")));
                if (out > in) { n.loop_in = len - out; n.loop_out = len - in; n.offset = std::max (0.0, out - entry); }
            }
        }
    } else if (type == "group") {
        n.kind = OP_GROUP;
        // Le contenu garde ses positions de projet : la boucle aussi. Un groupe infini n'a pas de fenêtre à répéter.
        if ((bool) it["loopEnabled"] && ! (bool) it["isInfinite"]) { n.loop_in = n.start + num (it, "loopRangeStart"); n.loop_out = n.start + num (it, "loopRangeEnd", n.duration); }
    } else if (type == "midiClip") {
        // Avec son propre instrument, c'est un groupe d'un seul clip ; sans, ses notes vont à celui du parent.
        if (instrumentsOf (it).size() == 0) { auto m = midiNode (p, it, n); m.parent = parent; p.names[(size_t) addNode (p, m)] = it["id"].toString() + "/midi"; return; }
        n.kind = OP_GROUP; n.loop_in = n.loop_out = 0;
    } else if (type == "aux") n.kind = OP_AUX;
    else { p.skipped[type]++; return; }
    const int me = addNode (p, n);
    // Un groupe qui a son tempo le donne à ses plugins, à ses envois et à tout ce qu'il contient ; ses boucles, et celles d'au-dessus, y ramènent la position.
    struct Keep { TempoRef &at, was; ~Keep() { at = std::move (was); } } keep { p.clock, p.clock };
    if (type == "group" && it["ownTempo"].isObject()) if (auto own = Tempo::read (it["ownTempo"]["map"], num (it["ownTempo"], "origin"))) {
        const auto& g = p.nodes[(size_t) me]; for (int k = 0; k < g.num_folds; ++k) if (g.folds[k].loop_out > g.folds[k].loop_in) own->turns.push_back ({ g.folds[k].start, g.folds[k].loop_in, g.folds[k].loop_out });
        if (g.loop_out > g.loop_in) own->turns.push_back ({ g.start, g.loop_in, g.loop_out });
        if (const auto lost = p.turns[it["id"].toString().toRawUTF8()]; lost.size() == 3) own->turns.push_back ({ lost[0], lost[1], lost[2] });
        p.clock = std::move (own);
    }
    p.ids[it["id"].toString()] = me; p.names[(size_t) me] = it["id"].toString();
    auto& fx = p.fx[(size_t) me]; const bool host = instrumentsOf (it).size() > 0;
    if (const auto src = it["araSource"]; p.ara && n.kind == OP_CLIP && src.isObject() && (src["plugin"]["isEnabled"].isVoid() || (bool) src["plugin"]["isEnabled"]) && n.speed == 1 && ! n.num_warp && ! n.reversed && ! (bool) it["loopEnabled"]) {
        const auto path = kind["filePath"].toString(); const auto& a = src["archive"]; PluginDef d; d.identifier = "ara"; d.name = src["plugin"]["name"].toString(); d.tempo = p.clock; d.uid = it["id"].toString() + "/ara";
        d.ara = std::make_shared<AraDef> (AraDef { juce::File::isAbsolutePath (path) ? path : p.folder.getChildFile (path).getFullPathName(), src["plugin"]["identifier"].toString(), d.name, n.start, n.duration, n.offset, a["data"].toString(), a["sourceID"].toString(), a["modificationID"].toString(), a["documentArchiveID"].toString(), p.clock });
        p.plugins.push_back (d); FxDef f; f.plugins.push_back ((int) p.plugins.size() - 1); fx.push_back (f);
    }
    if (const int m = juce::StringArray { "l", "r", "c" }.indexOf (it["channelMode"].toString()); m >= 0) { FxDef f; f.kind = OP_FX_PICK; f.id = m + 1; fx.push_back (f); }
    const auto heads = instrumentsOf (it); const bool branched = hasInstrumentBranches (it["plugins"]);
    if (! branched) addPlugins (p, fx, heads, true);
    // Un sous-groupe sous un instrument ne porte que des notes : ses effets dorment.
    if (type != "group" || host || ! underHost) addPlugins (p, fx, it["plugins"], false, branched ? &heads : nullptr);
    if (type == "midiClip") { auto m = midiNode (p, it, n); m.parent = me; p.names[(size_t) addNode (p, m)] = it["id"].toString() + "/midi"; if (n.fade_out <= 0) p.tails.push_back (me); }
    for (int i = 0; i < it["sends"].size(); ++i) {
        const auto& s = it["sends"][i]; const auto tap = s["tap"].toString();
        if (! s["enabled"].isVoid() && ! (bool) s["enabled"]) continue;
        const int t = tap == "input" ? OP_TAP_INPUT : OP_TAP_POST;
        if (tap.isNotEmpty() && ! juce::StringArray { "end", "input", "preFader", "postFader" }.contains (tap)) p.skipped["envoi " + tap]++;
        const OPCurve* level = nullptr; if (OPCurve c; curveFrom (p, laneOf (p, "send", "auxID", s["auxID"].toString()), -60, 6, -60, 6, 0, c)) { p.curves.push_back ({ c }); level = p.curves.back().data(); }
        const float db = (float) num (s, "levelDb"); if (db <= -60 && ! level) continue;
        SendDef d { { me, 0, t, db, level }, s["auxID"].toString() };
        if (const auto m = p.marks.find (d.to); m != p.marks.end() && std::any_of (p.fx[(size_t) me].begin(), p.fx[(size_t) me].end(), [&] (auto& f) { return f.kind == OP_FX_MARK && f.id == m->second; })) { d.s.tap = OP_TAP_MARK; d.s.mark = m->second; }
        addPlugins (p, d.fx, s["plugins"]);
        // Sans la clé, le projet est d'avant le format 57 : seul un envoi pris après le fader suivait le volume.
        d.follows = s["followsMix"].isVoid() ? t == OP_TAP_POST && tap != "preFader" && d.s.tap != OP_TAP_MARK : (bool) s["followsMix"];
        // Le volume passe après les plugins de l'envoi : pris au fader, il n'en a pas et le suit. Sinon un nœud à lui (OP_SEND) porte ses plugins,
        // la fenêtre de l'émetteur, et son volume s'il le suit.
        if (d.s.tap == OP_TAP_POST && ! (d.follows && d.fx.empty())) d.s.tap = OP_TAP_PRE;
        if ((d.wet = ! d.fx.empty() || (d.follows && d.s.tap != OP_TAP_POST))) d.node = sendNode (p.nodes[(size_t) me], d.follows);
        p.pending.push_back (std::move (d));
    }
    if (type == "group") { std::set<juce::String> heard; for (int i = 0; i < kind["children"].size(); ++i) if (const auto& c = kind["children"][i]; ! isRepeated (c, heard)) addItem (p, c, me, underHost || host); }
}

static bool loadPlan (Plan& p, const juce::var& d, const juce::File& folder, bool audio) {
    p.folder = folder; p.loadAudio = audio; p.tuning = d["tuning"]; p.listened = d["listening"].isObject(); if (auto* w = d["listening"]["wetOnly"].getArray()) for (auto& x : *w) p.wetOnly.add (x.toString()); if (auto* w = d["listening"]["shutKeys"].getArray()) for (auto& x : *w) p.shutKeys.add (x.toString());
    if (! d.isObject()) return false;
    for (int i = 0; i < d["fxLinks"].size(); ++i) p.links[d["fxLinks"][i]["id"].toString()] = d["fxLinks"][i];
    p.tempo = num (d, "tempo", 120); auto& clock = *p.transport; clock.bpm = p.tempo; clock.sr = p.sr; clock.num = (int) num (d, "timeSigNumerator", 4); clock.den = std::max (1, (int) num (d, "timeSigDenominator", 4)); const auto stems = d["stems"]; int master = -1;
    // heardTempo : la carte sur la copie que lit le moteur (un objet rendu seul a celle de sa place) ; tempoMap : un fichier.
    if (const auto h = d["heardTempo"]; h.isObject()) { p.clock = Tempo::read (h["map"], num (h, "origin")); p.turns = h["turns"]; } else p.clock = Tempo::read (d["tempoMap"], 0);
    auto stem = [&] (const juce::var& s, int parent) {
        OPNode n {}; n.kind = parent < 0 ? OP_MASTER : OP_STEM; n.parent = parent; n.speed = 1; const bool away = parent >= 0 && ! s["routeToMain"].isVoid() && ! (bool) s["routeToMain"], out = p.detach && away && ! s["outputPair"].isVoid();
        n.muted = (bool) s["muted"] ? 1 : p.wetOnly.contains (s["id"].toString()) || p.detach && away && ! out ? 2 : 0; if (out) n.parent = -1;
        const int k = addNode (p, n); addPlugins (p, p.fx[(size_t) k], s["plugins"]); p.stems[s["id"].toString()] = k; p.names[(size_t) k] = "stem " + s["id"].toString();
        if (out || parent < 0) { const int q = s["outputPair"].isVoid() ? 0 : (int) s["outputPair"]; p.roots.push_back ({ k, q >= 0 && q < p.pairs ? q : parent < 0 ? 0 : -1, s["latency"].isVoid() ? 512 : std::max (0, (int) s["latency"]) }); }
        return k;
    };
    pluginsOnObjects (d["items"], p.onObjects);
    for (int i = 0; i < stems.size(); ++i) if (stems[i]["name"].toString() == "Main") master = stem (stems[i], -1);
    if (master < 0) return false;
    for (int i = 0; i < stems.size(); ++i) if (stems[i]["name"].toString() != "Main") stem (stems[i], master);
    p.onObjects.clear(); std::set<juce::String> onRoot;
    for (int i = 0; i < d["items"].size(); ++i) {
        const auto it = d["items"][i]; if (isRepeated (it, onRoot)) continue;
        auto s = p.stems.find (it["stemID"].toString());
        const int to = s == p.stems.end() ? master : s->second; const size_t me = p.nodes.size(); addItem (p, it, to);
        if (to != master && p.nodes[(size_t) to].muted == 1 && me < p.nodes.size()) p.nodes[me].muted = 1;      // le muet d'un stem est celui de chacun de ses objets
    }
    // Les chaînes des entrées écoutées (l'app les ajoute au document) : sans fenêtre, dans le Main, ou dans le groupe d'entrées
    // qui les tient (il vient avant elles). L'écoute les branche (session.h).
    p.lanes = juce::var(); std::map<juce::String, int> inputGroups;
    for (int i = 0; i < d["inputHosts"].size(); ++i) {
        const auto h = d["inputHosts"][i]; OPNode n {}; n.kind = OP_GROUP; n.parent = master; n.speed = 1; n.start = -1e5; n.duration = 2e5; n.gain_db = (float) num (h, "gainDb");
        if (auto g = inputGroups.find (h["parent"].toString()); g != inputGroups.end()) n.parent = g->second;
        const int k = addNode (p, n); addPlugins (p, p.fx[(size_t) k], h["instruments"], true); addPlugins (p, p.fx[(size_t) k], h["plugins"]); p.names[(size_t) k] = h["id"].toString(); inputGroups[h["id"].toString()] = k;
    }
    // Une route qui fermerait une boucle est refusée, dans l'ordre du projet.
    auto reaches = [&] (int a, int b) {
        std::vector<char> seen (p.nodes.size()); std::vector<int> todo { a };
        while (! todo.empty()) { const int i = todo.back(); todo.pop_back(); if (i < 0 || seen[(size_t) i]) continue; if (i == b) return true; seen[(size_t) i] = 1; todo.push_back (p.nodes[(size_t) i].parent); for (auto& s : p.sends) if (s.from == i) todo.push_back (s.to); }
        return false;
    };
    for (auto& d : p.pending) {
        auto t = p.ids.find (d.to); if (t == p.ids.end() || p.nodes[(size_t) t->second].kind != OP_AUX) { p.skipped["envoi sans cible"]++; continue; }
        if (reaches (t->second, d.s.from)) { p.skipped["envoi en boucle"]++; continue; }
        auto holds = [&] (int g, int i) { while (i >= 0 && i != g) i = p.nodes[(size_t) i].parent; return i == g; };
        // Le trajet : l'émetteur, puis chaque groupe qui ne contient pas l'aux (S-MIX-16), puis le niveau. Un groupe muet y coupe l'envoi ; une clé, elle, passe (règle de l'app).
        const auto name = p.names[(size_t) d.s.from] + "/" + d.to; struct Hop { OPNode n; juce::String name; bool own; }; std::vector<Hop> way;
        if (d.wet) way.push_back ({ d.node, name, true });
        for (int g = p.nodes[(size_t) d.s.from].parent; g >= 0 && p.nodes[(size_t) g].kind == OP_GROUP && ! holds (g, t->second); g = p.nodes[(size_t) g].parent) { way.push_back ({ sendNode (p.nodes[(size_t) g], d.follows), name + "/" + p.names[(size_t) g], false }); way.back().n.muted = ! p.listened && p.nodes[(size_t) g].muted; }
        if (! way.empty()) {
            auto level = [&] (OPNode& n) { n.source = 0; n.gain_db = d.s.level_db; n.pan = 0; n.curves = d.s.curve; n.num_curves = d.s.curve ? 1 : 0; };
            if (way.size() == 1 && ! d.follows) level (way[0].n);      // rien d'autre à y faire : le niveau est son fader
            else { OPNode n {}; n.kind = OP_SEND; n.speed = 1; n.start = -1e5; n.duration = 2e5; level (n); way.push_back ({ n, name + "/niveau", false }); }
            int to = t->second;
            for (size_t k = way.size(); k-- > 0;) {
                auto w = way[k].n; w.parent = to; to = addNode (p, w); p.nodes.back().folds = w.folds; p.nodes.back().num_folds = w.num_folds; p.names.back() = way[k].name;
                if (way[k].own) p.fx.back() = std::move (d.fx);
            }
            d.s.to = to; d.s.bare = d.wet; d.s.level_db = 0; d.s.curve = nullptr;
        } else d.s.to = t->second;
        p.sends.push_back (d.s);
    }
    // Une clé est un envoi après fader, à 0 dB, vers l'entrée latérale d'un effet.
    std::function<void (int, std::vector<FxDef>&)> keys = [&] (int host, std::vector<FxDef>& list) {
        for (auto& f : list) {
            for (auto& v : f.voices) keys (host, v);
            if (f.key <= 0) continue;
            const auto& id = p.keySources[(size_t) f.key - 1]; int from = -1; if (auto a = p.ids.find (id); a != p.ids.end()) from = a->second; else if (auto b = p.stems.find (id); b != p.stems.end()) from = b->second;
            const char* why = from < 0 ? "clé sans source" : p.nodes[(size_t) from].kind == OP_AUX || p.nodes[(size_t) from].kind == OP_MASTER ? "clé refusée" : reaches (host, from) ? "clé en boucle" : nullptr;
            if (why) { p.skipped[why]++; f.key = 0; continue; }
            OPSend s {}; s.from = from; s.to = host; s.tap = OP_TAP_POST; s.key = f.key;
            // Un groupe muet au-dessus de la source coupe sa clé, pas un groupe que le solo laisse seulement de côté.
            bool cut = p.shutKeys.contains (id); for (int g = p.nodes[(size_t) from].parent; g >= 0 && p.nodes[(size_t) g].kind == OP_GROUP; g = p.nodes[(size_t) g].parent) cut = cut || (! p.listened && p.nodes[(size_t) g].muted == 1);
            if (cut) s.level_db = -100;
            p.sends.push_back (s);
        }
    };
    for (size_t i = 0; i < p.fx.size(); ++i) keys ((int) i, p.fx[i]);
    for (auto& list : p.fx) collectChains (p, list);
    return true;
}

static bool loadPlan (Plan& p, const juce::File& f, bool audio) { return loadPlan (p, juce::JSON::parse (f), f.getParentDirectory(), audio); }

// L'empreinte de chaque nœud : sa source, sa fenêtre, ses courbes. Le reste a la sienne (effets, envois) ou glisse (gain, pan, niveaux) : morph.rs.
// Un groupe qui ne le coupe ni ne le boucle ne change rien à ce qu'il joue.
struct Hash {
    uint64_t h = 0xcbf29ce484222325ull;
    void raw (const void* d, size_t n) { for (size_t i = 0; i < n; ++i) h = (h ^ ((const uint8_t*) d)[i]) * 0x100000001b3ull; }
    template <typename T> void num (T v) { raw (&v, sizeof v); }
    template <typename... T> void nums (T... v) { (num (v), ...); }
    void str (const juce::String& s) { raw (s.toRawUTF8(), s.getNumBytesAsUTF8()); num ('|'); }
    void curve (const OPCurve& c) { nums (c.param, c.num); raw (c.points, sizeof (OPPoint) * (size_t) c.num); }
};
static void printSends (Plan& p) {
    for (auto& s : p.sends) {
        int rank = 0; for (auto& f : p.fx[(size_t) s.from]) { if (f.kind == OP_FX_MARK && f.id == s.mark) break; rank += f.kind == OP_FX_MARK; }
        Hash h; h.str (p.names[(size_t) s.to]); h.str (s.key > 0 ? p.keySources[(size_t) s.key - 1] : juce::String()); h.nums (s.tap, rank, s.bare); s.print = h.h;
    }
}
// Un gain glisse d'une valeur à l'autre ; un compresseur réglé autrement en est un autre ; un rack vaut ce que valent ses voix.
static void printFx (std::vector<OPFx>& v) {
    for (auto& o : v) { if (o.kind == OP_FX_PLUGIN || o.kind == OP_FX_INSTRUMENT) continue; Hash h; h.num (o.kind);
        if (o.kind == OP_FX_PICK) h.num (o.id);
        if (o.kind == OP_FX_COMPRESSOR && o.num_curves == 0) h.raw (o.p, sizeof o.p);
        const OPFx* f = o.voices; for (int k = 0; k < o.num_voices; ++k) { h.num (o.counts[k]); for (int q = 0; q < o.counts[k]; ++q) h.num ((f++)->print); }
        o.print = h.h; }
}
static std::vector<uint64_t> prints (const Plan& p) {
    std::vector<uint64_t> out (p.nodes.size());
    for (size_t i = 0; i < p.nodes.size(); ++i) {
        const auto& n = p.nodes[i]; Hash h;
        if (n.kind == OP_CLIP) for (auto& [path, k] : p.soundIndex) if (k == n.source) { h.str (path); h.num (p.sounds[(size_t) k]->version); }
        if (n.kind == OP_SEND) h.num (n.source); h.nums (n.kind, n.muted, n.start, n.duration, n.offset, n.speed, n.loop_in, n.loop_out, n.fade_in, n.fade_out, n.curve_in, n.curve_out, n.bend_in, n.bend_out, n.channels, n.reversed, n.num_midi, n.num_warp, n.num_curves);
        for (int k = 0; k < n.num_midi; ++k) { h.num (n.midi[k].t); h.raw (n.midi[k].b, 3); }
        for (int k = 1; k < n.num_passes; ++k) { h.num (n.passes[k].at); for (int j = 0; j < n.passes[k].num; ++j) h.raw (n.passes[k].midi[j].b, 3); }
        for (int k = 0; k < n.num_warp; ++k) h.nums (n.warp[k].t, n.warp[k].st);
        for (int k = 0; k < n.num_folds; ++k) if (n.folds[k].loop_out > n.folds[k].loop_in || n.folds[k].start > n.start || n.folds[k].end < n.start + n.duration) h.nums (n.folds[k].start, n.folds[k].end, n.folds[k].loop_in, n.folds[k].loop_out);
        for (int k = 0; k < n.num_curves; ++k) h.curve (n.curves[k]);
        out[i] = h.h;
    }
    return out;
}

// ---------------------------------------------------------------- plugins
struct Plug {
    std::shared_ptr<juce::AudioPluginInstance> p; float in = 1, out = 1; int foldIn = 0; bool foldOut = false; float dry = 0, wet = 1; double sr = 48000; int node = -1;
    struct Param { juce::AudioProcessorParameter* p; int index; OPCurve c; float last; }; std::vector<Param> autos {}; std::shared_ptr<std::array<float, 4>> last {}; int serial = 0; bool placed = false; TempoRef tempo {};     // placed : il joue à un endroit précis (ARA), et veut l'instant exact de chaque tranche ; last : les gains d'entrée, de sortie, sec et mouillé du bloc d'avant, d'où glisser ; serial : l'instance, quel que soit le projet qui l'emploie
    juce::AudioPluginInstance* operator->() const { return p.get(); } explicit operator bool() const { return p != nullptr; }
};
// La largeur enregistrée avec le plugin, comme la relit Tracktion.
static juce::AudioProcessor::BusesLayout readLayout (juce::AudioPluginInstance& p, const juce::String& base64) {
    juce::AudioProcessor::BusesLayout l = p.getBusesLayout(); juce::MemoryBlock mb; if (! mb.fromBase64Encoding (base64)) return l;
    const auto v = juce::ValueTree::readFromData (mb.getData(), mb.getSize());
    for (bool in : { true, false }) {
        const auto buses = v.getChildWithName (in ? "INPUTS" : "OUTPUTS"); auto& to = in ? l.inputBuses : l.outputBuses; int most = 0;
        for (auto b : buses) {
            const int k = b["index"]; while (p.getBusCount (in) <= k && p.addBus (in)) {}
            if (k >= p.getBusCount (in)) continue;
            most = std::max (most, k + 1); while (to.size() <= k) to.add (p.getChannelLayoutOfBus (in, to.size()));
            if (const auto s = b["layout"].toString(); s.isNotEmpty()) to.getReference (k) = juce::AudioChannelSet::fromAbbreviatedString (s);
        }
        while (p.getBusCount (in) > most && p.removeBus (in)) {}
        while (to.size() > p.getBusCount (in)) to.removeLast();
        while (to.size() < p.getBusCount (in)) to.add (p.getChannelLayoutOfBus (in, to.size()));
    }
    return l;
}
// Un plugin à sidechain garde ce bus ouvert et lit au-delà de la stéréo : il y trouve sa clé, ou du silence.
// Une entrée latérale mono reçoit la somme des deux côtés, comme chez Tracktion.
constexpr int kMaxChannels = 16, kMaxLen = 4096;
static thread_local float tlExtra[kMaxChannels - 2][kMaxLen];
static void runInstance (juce::AudioPluginInstance& p, juce::AudioBuffer<float>& b, juce::MidiBuffer& m, const float* const* key) {
    const int n = b.getNumSamples(), in = p.getTotalNumInputChannels(), c = std::max (p.getTotalNumInputChannels(), p.getTotalNumOutputChannels());
    auto sum = [&] (float* d) { for (int i = 0; i < n; ++i) d[i] = key[0][i] + key[1][i]; };
    if (key && in == 2 && p.getMainBusNumInputChannels() == 1) sum (b.getWritePointer (1));
    if (c == 2) { p.processBlock (b, m); return; }
    if (c < 2) { float* one[1] = { b.getWritePointer (0) }; juce::AudioBuffer<float> w (one, 1, n); p.processBlock (w, m); return; }
    float* ch[kMaxChannels] = { b.getWritePointer (0), b.getWritePointer (1) };
    for (int k = 2; k < c; ++k) memset (ch[k] = tlExtra[k - 2], 0, sizeof (float) * (size_t) n);
    if (key && in == 3) sum (ch[2]); else if (key && in > 3) for (int k = 0; k < 2; ++k) memcpy (ch[2 + k], key[k], sizeof (float) * (size_t) n);
    juce::AudioBuffer<float> w (ch, c, n); p.processBlock (w, m);
}
static thread_local juce::MidiBuffer* tlSlice = nullptr;
static thread_local float tlDry[2][kMaxLen];
static void glide (juce::AudioBuffer<float>& b, Plug& q, int k, float to) { const float from = q.last ? std::exchange ((*q.last)[(size_t) k], to) : to; if (std::isnan (from) || from == to) { if (to != 1) b.applyGain (to); } else b.applyGainRamp (0, b.getNumSamples(), from, to); }
static void runMixed (Plug& q, juce::AudioBuffer<float>& b, juce::MidiBuffer& m, const float* const* key) {
    const size_t bytes = sizeof (float) * (size_t) b.getNumSamples(); const float dry0 = q.last ? std::exchange ((*q.last)[2], q.dry) : q.dry, dry1 = std::isnan (dry0) ? q.dry : dry0; const bool dry = q.dry > 0.00004f || dry1 > 0.00004f;
    if (dry) for (int c = 0; c < 2; ++c) memcpy (tlDry[c], b.getReadPointer (c), bytes);
    runInstance (*q.p, b, m, key);
    glide (b, q, 3, q.wet < 0.999f ? q.wet : 1.0f);
    if (dry) for (int c = 0; c < 2; ++c) { if (dry1 == q.dry) b.addFrom (c, 0, tlDry[c], b.getNumSamples(), q.dry); else b.addFromWithRamp (c, 0, tlDry[c], b.getNumSamples(), dry1, q.dry); }
}
// Un plugin automatisé tourne par tranches : ses paramètres ne changent qu'entre deux.
static void runPlugin (Plug& q, juce::AudioBuffer<float>& b, juce::MidiBuffer& m, const OPTick* ticks = nullptr, int numTicks = 0, const float* const* key = nullptr) {
    struct Follow { ~Follow() { tlTempo = nullptr; } } follow; tlTempo = q.tempo.get();
    float *l = b.getWritePointer (0), *r = b.getWritePointer (1); const int n = b.getNumSamples();
    if (q.foldIn == 2) memcpy (l, r, sizeof (float) * (size_t) n); else if (q.foldIn == 3) for (int i = 0; i < n; ++i) l[i] = 0.5f * (l[i] + r[i]);
    glide (b, q, 0, q.in);
    if (q.placed && numTicks > 0) {      // les tranches de la grille se recollent : une seule par tour de boucle
        const auto was = tlHead;
        for (int k = 0, j; k < numTicks; k = j) {
            int len = 0; for (j = k; j < numTicks && ticks[j].run == ticks[k].run; ++j) len += ticks[j].len;
            float* ch[2] = { l + ticks[k].off, r + ticks[k].off }; juce::AudioBuffer<float> part (ch, 2, len); tlHead = { ticks[k].t + ticks[k].into, ticks[k].playing }; tlSlice->clear(); q.p->processBlock (part, *tlSlice);
        }
        tlHead = was;
    }
    else if (q.autos.empty() || numTicks == 0) runMixed (q, b, m, key);
    else for (int k = 0; k < numTicks; ++k) {
        for (auto& a : q.autos) {
            const float v = op_curve_value (a.c.points, a.c.num, (double) ticks[k].t / q.sr);
            if (a.index == -1) q.dry = v; else if (a.index == -2) q.wet = v; else if (v != a.last) a.p->setValue (v);
            a.last = v;
        }
        float* ch[2] = { l + ticks[k].off, r + ticks[k].off }; juce::AudioBuffer<float> part (ch, 2, ticks[k].len);
        const float* side[2] = { key ? key[0] + ticks[k].off : nullptr, key ? key[1] + ticks[k].off : nullptr }; const auto from = key ? side : nullptr;
        if (numTicks == 1) { runMixed (q, part, m, from); break; }
        tlSlice->clear(); if (! m.isEmpty()) tlSlice->addEvents (m, ticks[k].off, ticks[k].len, -ticks[k].off);
        runMixed (q, part, *tlSlice, from);
    }
    glide (b, q, 1, q.out);
    if (q.foldOut) memcpy (r, l, sizeof (float) * (size_t) n);
}
static void setProgram (juce::AudioPluginInstance& p, int k) { if (const int n = p.getNumPrograms(); n > 1) { k = juce::jlimit (0, n - 1, k); if (k != p.getCurrentProgram()) p.setCurrentProgram (k); } }
static int gProg = 1, gTrip = 0, gEtat = 1; static bool gOffline = false;      // un rendu : certains plugins calculent alors plus finement (Tracktion le leur dit aussi)
static std::unique_ptr<juce::AudioPluginInstance> openInstance (juce::AudioPluginFormatManager& fm, const PluginDef& d, double sr, int block, juce::String& err, Transport& clock = gTransport, bool offline = gOffline) {
    if (const auto* k = Effect::kind (d.identifier)) { auto e = std::make_unique<Effect> (*k); e->lay (d.state); e->setPlayHead (&clock); e->setNonRealtime (offline); e->setRateAndBufferSizeDetails (sr, block); e->prepareToPlay (sr, block); return e; }
    juce::PluginDescription desc; const bool vst = d.identifier.endsWith (".vst3"); desc.pluginFormatName = vst ? "VST3" : "AudioUnit"; desc.uniqueId = d.hash; desc.deprecatedUid = d.oldHash;
    desc.fileOrIdentifier = vst || d.identifier.startsWith ("AudioUnit:") ? d.identifier : "AudioUnit:Effects/" + d.identifier;      // les vieux projets n'ont que « aumf,FQ4p,FabF »
    desc.name = d.name;
    auto p = fm.createPluginInstance (desc, sr, block, err);
    if (! p && err.containsIgnoreCase ("synchronously")) {      // un AUv3 ne s'ouvre qu'en rendant la main au fil principal
        bool done = false; err = {};
        fm.createPluginInstanceAsync (desc, sr, block, [&] (std::unique_ptr<juce::AudioPluginInstance> x, const juce::String& e) { p = std::move (x); err = e; done = true; });
        for (const auto t = juce::Time::getMillisecondCounter(); ! done && juce::Time::getMillisecondCounter() - t < 20000;) CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.005, true);
    }
    if (! p) return {};
    p->enableAllBuses(); p->setPlayHead (&clock); p->setNonRealtime (offline);
    p->setPlayConfigDetails (d.instrument ? 0 : 2, 2, sr, block);
    juce::MemoryBlock mb; if (d.bytes ? d.bytes->getSize() > 0 : d.state.isNotEmpty() && mb.fromBase64Encoding (d.state)) { const auto& b = d.bytes ? *d.bytes : mb;
        if (gProg) setProgram (*p, d.program);
        p->setStateInformation (b.getData(), (int) b.getSize());
        if (gTrip) { juce::MemoryBlock x; if (gTrip > 1) p->prepareToPlay (sr, block); p->getStateInformation (x); auto q = fm.createPluginInstance (desc, sr, block, err); q->enableAllBuses(); q->setPlayHead (&clock); q->setNonRealtime (offline); if (gProg) setProgram (*q, d.program); q->setPlayConfigDetails (d.instrument ? 0 : 2, 2, sr, block); q->setStateInformation (x.getData(), (int) x.getSize()); p = std::move (q); } }
    if (d.layout.isNotEmpty() && ! d.instrument) p->setBusesLayout (readLayout (*p, d.layout));
    p->prepareToPlay (sr, block);
    // Certains (Devil-Loc) n'acceptent leur état qu'une fois préparés : relu, et redonné s'il n'a pas pris. D'autres (ValhallaDelay) réécrivent leur
    // état à leur façon et glissent si on le leur redonne : quand l'état demandé n'est toujours pas pris tel quel, on rouvre à neuf et on ne le refait plus pour ce plugin.
    static std::set<juce::String> inert;
    if (const auto& want = d.bytes ? *d.bytes : mb; gEtat && want.getSize() > 0 && ! inert.count (d.identifier)) {
        juce::MemoryBlock got, now; p->getStateInformation (got);
        if (got != want) {
            if (gProg) setProgram (*p, d.program);
            p->setStateInformation (want.getData(), (int) want.getSize()); p->getStateInformation (now);
            if (const char* o = getenv ("OP_ETAT")) { int k = 0; for (const auto* x : { &want, static_cast<const juce::MemoryBlock*> (&got), static_cast<const juce::MemoryBlock*> (&now) }) juce::File (o).getChildFile (d.name + "_" + juce::String (k++)).replaceWithData (x->getData(), x->getSize()); }
            if (now != want) { inert.insert (d.identifier); p.reset(); return openInstance (fm, d, sr, block, err, clock, offline); }
            p->releaseResources(); p->prepareToPlay (sr, block);
        }
    }
    // La plage d'un paramètre peut dépendre de la fréquence (la coupure d'un filtre d'Apple va à sr / 2) : relue une fois préparé.
    p->refreshParameterList(); return p;
}
#include "remote.h"
static std::unique_ptr<Hosts> gHosts;      // --isole=G : les plugins s'ouvrent ailleurs
static Hosts* gAway = nullptr;             // les hôtes de l'écoute, ceux du banc ou de l'app : ce que les fils audio attendent d'eux (budget, réveil)
// `have` : une instance déjà ouverte, qui joue peut-être ; on ne fait que la rebrancher.
static Plug makePlugin (juce::AudioPluginFormatManager& fm, const PluginDef& d, double sr, int block, juce::String& err, std::shared_ptr<juce::AudioPluginInstance> have = {}) {
    std::shared_ptr<juce::AudioPluginInstance> p = std::move (have); if (! p) p = gHosts && ! Effect::kind (d.identifier) ? gHosts->open (d, err) : openInstance (fm, d, sr, block, err);
    if (! p) return {};
    if (p->getTotalNumInputChannels() > kMaxChannels || p->getTotalNumOutputChannels() > kMaxChannels) { err = d.name + " : " + juce::String (p->getTotalNumInputChannels()) + " entrées, " + juce::String (p->getTotalNumOutputChannels()) + " sorties"; return {}; }
    const bool mono = ! d.instrument && p->getMainBusNumInputChannels() == 1, monoOut = p->getMainBusNumOutputChannels() <= 1;
    Plug q { std::move (p), d.in, d.out, mono && d.fold > 1 ? d.fold : 0, mono && monoOut, d.dry, d.wet, sr }; q.placed = d.ara != nullptr; q.tempo = d.tempo;
    const auto& all = q.p->getParameters();
    for (auto& a : d.autos) if (a.index < all.size()) q.autos.push_back ({ a.index < 0 ? nullptr : all[a.index], a.index, a.curve, NAN });
                            else fprintf (stderr, "%s : paramètre %d absent\n", d.name.toRawUTF8(), a.index);
    return q;
}

struct Ctx { std::vector<Plug> plugins; double periodMs = 0, budgetMs = 0, wakeMs = 1e9; bool rt = false; os_workgroup_t wg = nullptr; std::atomic<int> joinFailures { 0 }; };
static thread_local juce::MidiBuffer* tlMidi = nullptr;
static thread_local os_workgroup_join_token_s tlToken;
static thread_local bool tlJoined = false;
static void threadStart (void* c, int32_t) {
    auto& x = *(Ctx*) c;
    if (x.rt) makeRealtime (std::min (x.periodMs, x.wakeMs));
    tlBudgetMs = x.budgetMs; tlAudio = true; flushDenormals();
    if (x.wg) { tlJoined = os_workgroup_join (x.wg, &tlToken) == 0; if (! tlJoined) x.joinFailures++; }
    tlMidi = new juce::MidiBuffer(); tlMidi->ensureSize (32768); tlSlice = new juce::MidiBuffer(); tlSlice->ensureSize (32768); setRole (1);
}
static void threadStop (void* c, int32_t) {
    setRole (0); tlAudio = false; delete tlMidi; delete tlSlice; tlMidi = tlSlice = nullptr;
    if (tlJoined) { os_workgroup_leave (((Ctx*) c)->wg, &tlToken); tlJoined = false; }
}
// Les notes qui sonnent dans chaque instrument, vues d'ici : à la fin il ne doit en rester aucune.
struct Tally { std::bitset<2048> on; std::atomic<int> now { 0 }; }; static Tally gTally[256]; static std::atomic<int> gHeld { 0 }, gHeldMax { 0 };
static void letGo (int serial) { if (serial >= 256) return; auto& t = gTally[serial]; gHeld.fetch_sub (t.now.exchange (0)); t.on.reset(); }      // une instance s'en va avec les notes qu'elle tenait
static FILE* gMidiLog = nullptr; static int64_t gClock = 0;      // --midi-log : chaque message donné à un instrument, à son horloge
static void fillMidi (int32_t id, const OPMidi* ev, int32_t nev) {
    tlMidi->clear();
    for (int i = 0; i < nev; ++i) {
        const auto* b = ev[i].b; const int hi = b[0] & 0xf0; if (gMidiLog) fprintf (gMidiLog, "%lld %d %02x %d %d\n", (long long) (gClock + ev[i].at), id, b[0], b[1], b[2]); tlMidi->addEvent (b, hi == 0xc0 || hi == 0xd0 ? 2 : 3, (int) ev[i].at);
        if ((hi == 0x90 || hi == 0x80) && id < 256) { auto& t = gTally[id]; const bool on = hi == 0x90 && b[2] > 0; const size_t k = (size_t) (b[0] & 15) << 7 | b[1]; if (t.on[k] != on) { t.on[k] = on; t.now += on ? 1 : -1; const int h = gHeld.fetch_add (on ? 1 : -1) + (on ? 1 : -1); if (h > gHeldMax.load()) gHeldMax.store (h); } }
    }
}
static void processCb (void* c, int32_t id, float* const* ch, const float* const* key, int32_t n, const OPMidi* ev, int32_t nev, const OPTick* ticks, int32_t nticks, int64_t time, int32_t playing) {
    setRole (2); tlHead = { time, playing };
    juce::AudioBuffer<float> b (const_cast<float**> (ch), 2, n);
    fillMidi (id, ev, nev); runPlugin (((Ctx*) c)->plugins[(size_t) id], b, *tlMidi, ticks, nticks, key);
    setRole (1);
}

// ---------------------------------------------------------------- l'hôte isolé
static int plughost (std::map<std::string, std::string>& a) {
    const int index = atoi (a["index"].c_str()), total = atoi (a["hosts"].c_str()), block = atoi (a["block"].c_str()), threads = atoi (a["threads"].c_str());
    const double sr = atof (a["sr"].c_str());
    Plan plan; plan.sr = sr; plan.compat = a["compat"] == "1"; if (! loadPlan (plan, juce::File (a["project"]), false)) return 2;
    std::vector<std::vector<int>> mine;
    for (size_t k = 0; k < plan.chains.size(); ++k) if ((int) k % total == index) mine.push_back (plan.chains[k]);
    const int fd = shm_open (a["shm"].c_str(), O_RDWR, 0600);
    if (fd < 0) return 2;
    auto* r = (PRegion*) mmap (nullptr, pregionBytes ((int) mine.size()), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close (fd);
    if (r == MAP_FAILED) return 2;
    os_workgroup_t wg = nullptr;
    { mach_port_array_t ports = nullptr; mach_msg_type_number_t n = 0;
      if (mach_ports_lookup (mach_task_self(), &ports, &n) == KERN_SUCCESS && n > 0 && MACH_PORT_VALID (ports[0])) wg = os_workgroup_create_with_port ("op", ports[0]); }
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();
    juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm);
    std::vector<std::vector<Plug>> chains (mine.size());
    for (size_t s = 0; s < mine.size(); ++s) {
        for (int k : mine[s]) {
            juce::String err; auto p = makePlugin (fm, plan.plugins[(size_t) k], sr, block, err);
            if (! p) { snprintf (r->error, sizeof r->error, "%s", err.toRawUTF8()); r->ready.store (-1); return 3; }
            chains[s].push_back (std::move (p));
        }
    }
    for (size_t s = 0; s < mine.size(); ++s) for (auto& p : chains[s]) {
        auto& x = r->slots[s]; x.latency += p->getLatencySamples(); if (&p == &chains[s][0]) x.tail = p->getTailLengthSeconds(); if (p.autos.empty()) continue;
        if (x.numLags < kMaxAutos) x.lags[x.numLags++] = x.latency; else { p.autos.clear(); fprintf (stderr, "trop de plugins automatisés dans une chaîne\n"); }
    }
    const int stall = atoi (a["stall"].c_str()), warm = atoi (a["warm"].c_str()), extra = atoi (a["warm-samples"].c_str());
    for (auto& c : chains) for (auto& p : c) for (int k = 0; k <= warm; ++k) if (const int len = k < warm ? block : extra) { juce::MidiBuffer m; juce::AudioBuffer<float> z (2, len); z.clear(); runPlugin (p, z, m); }
    std::vector<std::thread> pool;
    for (int t = 0; t < threads; ++t) pool.emplace_back ([&] {
        if (a["rt"] == "1") makeRealtime (1000.0 * block / sr);
        flushDenormals();
        os_workgroup_join_token_s token; const bool joined = wg && os_workgroup_join (wg, &token) == 0;
        juce::MidiBuffer midi, slice; midi.ensureSize (32768); slice.ensureSize (32768); uint32_t seen = 0; tlSlice = &slice; tlMidi = &midi;
        while (! r->quit.load (std::memory_order_relaxed)) {
            const uint32_t e = r->req.load (std::memory_order_acquire);
            bool did = false;
            for (size_t s = 0; s < mine.size(); ++s) {
                auto& x = r->slots[s]; uint32_t c = x.claimed.load (std::memory_order_acquire); const uint32_t q = x.sreq.load (std::memory_order_acquire);
                if (q == c || ! x.claimed.compare_exchange_strong (c, q, std::memory_order_acq_rel)) continue;
                did = true;
                for (int k = 0; k < 2; ++k) memcpy (x.out[k], x.in[k], sizeof (float) * (size_t) block);
                float* ch[2] = { x.out[0], x.out[1] }; juce::AudioBuffer<float> b (ch, 2, block);
                const float* kc[2] = { x.key[0], x.key[1] }; const float* const* key = x.keyed ? kc : nullptr;
                if (stall > 0 && q % (uint32_t) stall == 0) usleep (20000);
                fillMidi ((int32_t) s, x.midi, x.numMidi); if (s < 64) x.held.store (gTally[s].now.load());
                int at = 0; for (auto& p : chains[s]) { if (&p != &chains[s][0]) midi.clear(); if (p.autos.empty()) runPlugin (p, b, midi, nullptr, 0, key); else { runPlugin (p, b, midi, x.ticks[at], x.numTicks[at], key); ++at; } key = nullptr; }
                x.sdone.store (q, std::memory_order_release); wakeShared (x.sdone, kWait);
            }
            if (! did && e == seen) waitChangeShared (r->req, e, 0, kWait);
            seen = e;
        }
        if (joined) os_workgroup_leave (wg, &token);
    });
    r->ready.store (1);
    while (! r->quit.load()) { CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.05, true); if (getppid() == 1) _exit (0); }
    for (auto& t : pool) t.join();
    return 0;
}
struct HostProc { std::string name; PRegion* r = nullptr; pid_t pid = -1; std::vector<OPSlot> slots; bool reaped = false; };

// ---------------------------------------------------------------- WAV 24 bits
static bool writeWav (const std::string& path, const std::vector<float>& l, const std::vector<float>& r, double sr) {
    if (juce::String (path).endsWith (".f32")) { FILE* f = fopen (path.c_str(), "wb"); if (! f) return false; for (size_t i = 0; i < l.size(); ++i) { const float v[2] = { l[i], r[i] }; fwrite (v, 4, 2, f); } return fclose (f) == 0; }
    FILE* f = fopen (path.c_str(), "wb"); if (! f) return false;
    const uint32_t bytes = (uint32_t) l.size() * 6, rate = (uint32_t) sr, bps = rate * 6, riff = 36 + bytes, fmt = 16; const uint16_t pcm = 1, ch = 2, al = 6, bits = 24;
    fwrite ("RIFF", 1, 4, f); fwrite (&riff, 4, 1, f); fwrite ("WAVEfmt ", 1, 8, f); fwrite (&fmt, 4, 1, f); fwrite (&pcm, 2, 1, f); fwrite (&ch, 2, 1, f);
    fwrite (&rate, 4, 1, f); fwrite (&bps, 4, 1, f); fwrite (&al, 2, 1, f); fwrite (&bits, 2, 1, f); fwrite ("data", 1, 4, f); fwrite (&bytes, 4, 1, f);
    std::vector<uint8_t> out; out.reserve (bytes);
    for (size_t i = 0; i < l.size(); ++i) for (float v : { l[i], r[i] }) {
        const int x = (int) juce::jlimit (-8388608.0, 8388607.0, std::round ((double) v * 8388608.0)); out.push_back ((uint8_t) x); out.push_back ((uint8_t) (x >> 8)); out.push_back ((uint8_t) (x >> 16)); }
    fwrite (out.data(), 1, out.size(), f); return fclose (f) == 0;
}

struct DeviceCb : juce::AudioIODeviceCallback {
    std::function<void (int, os_workgroup_t)> fn; os_workgroup_t wg = nullptr;
    void audioDeviceIOCallbackWithContext (const float* const*, int, float* const* out, int nOut, int n, const juce::AudioIODeviceCallbackContext&) override {
        fn (n, wg);
        for (int c = 0; c < nOut; ++c) if (out[c]) memset (out[c], 0, sizeof (float) * (size_t) n);      // toujours MUET
    }
    void audioDeviceAboutToStart (juce::AudioIODevice* d) override { d->getWorkgroup(); }
    void audioDeviceStopped() override {}
};

static std::vector<AudioObjectID> deviceIDs() {
    AudioObjectPropertyAddress at { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain }; UInt32 sz = 0;
    AudioObjectGetPropertyDataSize (kAudioObjectSystemObject, &at, 0, nullptr, &sz); std::vector<AudioObjectID> v (sz / sizeof (AudioObjectID));
    AudioObjectGetPropertyData (kAudioObjectSystemObject, &at, 0, nullptr, &sz, v.data()); return v;
}
#include "session.h"

#ifndef OP_EMBED
#include "stress/app.h"
#include "stress/rack.h"
int main (int argc, char** argv) {
    pthread_key_create (&gRole, nullptr);
    std::map<std::string, std::string> a; std::vector<std::string> pos;
    for (int i = 1; i < argc; ++i) { std::string s = argv[i];
        if (s.rfind ("--", 0) == 0) { auto e = s.find ('='); a[s.substr (2, e == s.npos ? s.npos : e - 2)] = e == s.npos ? "1" : s.substr (e + 1); } else pos.push_back (s); }
    auto opt = [&] (const char* k, double d) { return a.count (k) ? atof (a[k].c_str()) : d; };
    if (pos.empty()) { fprintf (stderr, "op-proto render|live PROJET ...\n"); return 2; }
    if (pos[0] == "app") return appBench (a, pos);
    if (pos[0] == "rack") return rackBench();
    if (pos[0] == "plughost") return plughost (a);
    if (pos[0] == "pluginhost") return pluginHost (a);
    if (pos[0] == "editeurs" && pos.size() > 1) {
        Plan plan; if (! loadPlan (plan, juce::File::getCurrentWorkingDirectory().getChildFile (pos[1]), false)) return 2; juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();
        juce::AudioPluginFormatManager fm; char exe[4096]; uint32_t len = sizeof exe; _NSGetExecutablePath (exe, &len); Hosts hs (exe, (int) opt ("isole", 1), 48000, 512, false, MACH_PORT_NULL, 30000); return editors (fm, hs, plan.plugins);
    }
    if (pos[0] == "session" && pos.size() > 1) return session (a, pos);
    const bool render = pos[0] == "render";
    if (pos.size() < (render ? 3u : 2u)) return 2;
    const int block = (int) opt ("block", render ? 256 : 64); int hosts = (int) opt ("hosts", 0); const double sr = opt ("sr", 48000), seconds = opt ("seconds", render ? 5 : 10);
    const bool best = opt ("best", render), real = a["device"] == "real", countAllocs = a.count ("count-allocs"); const double periodMs = 1000.0 * block / sr;
    if (block > kHostBlock) return 2; gOffline = render && ! a.count ("realtime"); gProg = (int) opt ("prog", 1); gTrip = (int) opt ("trip", 0); gEtat = (int) opt ("etat", 1);
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();
    juce::ScopedNoDenormals nd;
    const auto project = juce::File::getCurrentWorkingDirectory().getChildFile (pos[1]);
    Plan plan; plan.sr = sr; plan.compat = a.count ("compat"); if (! loadPlan (plan, project, true)) { fprintf (stderr, "projet illisible\n"); return 2; }

    // --- la carte, ou une horloge
    std::unique_ptr<juce::AudioIODeviceType> type; std::unique_ptr<juce::AudioIODevice> dev;
    Ctx ctx; ctx.periodMs = periodMs; ctx.rt = ! render; os_workgroup_interval_t wgi = nullptr; mach_port_t wgPort = MACH_PORT_NULL;
    if (real) {
        type.reset (juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio()); type->scanForDevices();
        const auto names = type->getDeviceNames (false); const auto want = a.count ("name") ? juce::String (a["name"]) : names[type->getDefaultDeviceIndex (false)];
        dev.reset (type->createDevice (want, {}));
        if (! dev) { fprintf (stderr, "carte introuvable\n"); return 4; }
        juce::BigInteger outs; outs.setRange (0, 2, true);
        const auto err = dev->open ({}, outs, sr, block);
        if (err.isNotEmpty() || dev->getCurrentBufferSizeSamples() != block || dev->getCurrentSampleRate() != sr) { fprintf (stderr, "carte: %s %d %f\n", err.toRawUTF8(), dev->getCurrentBufferSizeSamples(), dev->getCurrentSampleRate()); return 4; }
        // Le groupe temps réel de la carte : nos fils et les hôtes le rejoignent, comme ceux de Tracktion.
        for (auto id : deviceIDs()) {
            CFStringRef nm = nullptr; UInt32 sz = sizeof nm; AudioObjectPropertyAddress at { kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
            if (AudioObjectGetPropertyData (id, &at, 0, nullptr, &sz, &nm) != 0 || ! nm) continue;
            const bool same = juce::String::fromCFString (nm) == want; CFRelease (nm);
            at.mSelector = kAudioDevicePropertyIOThreadOSWorkgroup; sz = sizeof ctx.wg;
            if (same && AudioObjectGetPropertyData (id, &at, 0, nullptr, &sz, &ctx.wg) == 0) break;
        }
        if (! ctx.wg || os_workgroup_copy_port (ctx.wg, &wgPort) != 0) { fprintf (stderr, "pas de groupe temps réel\n"); return 4; }
    } else if (! render) {
        wgi = AudioWorkIntervalCreate ("op", OS_CLOCK_MACH_ABSOLUTE_TIME, nullptr);
        if (! wgi || os_workgroup_copy_port (wgi, &wgPort) != 0) { fprintf (stderr, "no audio workgroup\n"); return 4; }
        ctx.wg = wgi;
    }

    // --- les hôtes
    hosts = std::min (hosts, (int) plan.chains.size());
    std::vector<HostProc> hp ((size_t) hosts);
    auto cleanup = [&] { for (auto& h : hp) if (h.r) { h.r->quit.store (1); h.r->req++; for (int i = 0; i < 8; ++i) wakeShared (h.r->req, kWait); shm_unlink (h.name.c_str()); }
                         for (auto& h : hp) if (h.pid > 0 && ! h.reaped) { int st; waitpid (h.pid, &st, 0); } };
    for (int g = 0; g < hosts; ++g) {
        auto& h = hp[(size_t) g]; const int n = (int) plan.chains.size() / hosts + (g < (int) plan.chains.size() % hosts ? 1 : 0);
        h.name = "/op." + std::to_string (getpid()) + "." + std::to_string (g);
        const int fd = shm_open (h.name.c_str(), O_RDWR | O_CREAT | O_EXCL, 0600);
        if (fd < 0 || ftruncate (fd, (off_t) pregionBytes (n)) != 0) { perror ("shm"); cleanup(); return 4; }
        void* m = mmap (nullptr, pregionBytes (n), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close (fd);
        if (m == MAP_FAILED) { cleanup(); return 4; }
        h.r = new (m) PRegion();
        for (int s = 0; s < n; ++s) { auto* x = new (h.r->slots + s) PSlot(); h.slots.push_back ({ (uint32_t*) &x->sreq, (uint32_t*) &x->sdone, { x->in[0], x->in[1] }, { x->out[0], x->out[1] }, { x->key[0], x->key[1] }, x->ticks[0], x->numTicks, x->midi, &x->numMidi }); }
        std::vector<std::string> v = { argv[0], "plughost", "--project=" + project.getFullPathName().toStdString(), "--shm=" + h.name, "--index=" + std::to_string (g), "--hosts=" + std::to_string (hosts),
            "--block=" + std::to_string (block), "--sr=" + std::to_string ((int) sr), "--threads=" + std::to_string ((int) opt ("host-threads", 2)), std::string ("--rt=") + (render ? "0" : "1"), std::string ("--compat=") + (a.count ("compat") ? "1" : "0"), "--warm=" + std::to_string ((int) opt ("warm", 0)), "--warm-samples=" + std::to_string ((int) opt ("warm-samples", 0)), "--stall=" + std::to_string ((int) opt ("stall", 0)) };
        std::vector<char*> av; for (auto& s : v) av.push_back (s.data()); av.push_back (nullptr);
        if (wgPort != MACH_PORT_NULL) mach_ports_register (mach_task_self(), &wgPort, 1);
        if (posix_spawn (&h.pid, argv[0], nullptr, nullptr, av.data(), environ) != 0) { perror ("spawn"); cleanup(); return 5; }
    }
    for (auto& h : hp) while (h.r->ready.load() != 1) {
        int st; if (h.r->ready.load() < 0 || waitpid (h.pid, &st, WNOHANG) == h.pid) { fprintf (stderr, "hôte: %s\n", h.r->error); h.reaped = true; cleanup(); return 6; }
        usleep (1000); }

    // --- les plugins d'ici, puis le graphe
    juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm);
    if (const int g = (int) opt ("isole", 0)) { gHosts = std::make_unique<Hosts> (argv[0], g, sr, block, ! render, wgPort, opt ("hang-ms", render ? 20000 : 1500)); gAway = gHosts.get(); gHosts->prefetch (plan.plugins, [] (auto&) { return true; }); }
    std::vector<std::vector<OPFx>> fx (plan.nodes.size()); FxBuild built; int chain = 0; std::vector<std::unique_ptr<juce::AudioPluginInstance>> older;
    int nodeNow = 0;
    auto leaf = [&] (const FxDef& f, std::vector<OPFx>& to) {
        OPFx o {}; o.kind = f.kind;
        if (hosts > 0) { o.host = chain % hosts; o.slot = chain / hosts; o.key = f.key; { auto& x = hp[(size_t) o.host].r->slots[o.slot]; o.latency = x.latency; o.lags = x.lags; o.num_lags = x.numLags; x.keyed = f.key > 0; } to.push_back (o); ++chain; return true; }
        for (int k : f.plugins) {
            // `--before=N` : l'app ouvre le projet avant sa copie d'export ; un hasard tiré du rang de l'instance dans le processus en dépend.
            juce::String err; for (int q = 0; q < (int) opt ("before", 0); ++q) older.push_back (openInstance (fm, plan.plugins[(size_t) k], sr, block, err));
            auto p = makePlugin (fm, plan.plugins[(size_t) k], sr, block, err);
            if (! p) { fprintf (stderr, "plugin %s: %s\n", plan.plugins[(size_t) k].name.toRawUTF8(), err.toRawUTF8()); return false; }
            o.host = -1; o.key = k == f.plugins[0] ? f.key : 0; o.id = (int) ctx.plugins.size(); o.latency = p->getLatencySamples(); built.lag (o, p); p.node = nodeNow; to.push_back (o); ctx.plugins.push_back (std::move (p));
        }
        return true;
    };
    for (size_t i = 0; i < plan.nodes.size(); ++i) {
        nodeNow = (int) i;
        if (! built.make (plan.fx[i], fx[i], leaf)) { cleanup(); return 3; }
        plan.nodes[i].fx = fx[i].data(); plan.nodes[i].num_fx = (int) fx[i].size();
    }
    openTails (plan, [&] (int i, auto&& say) { auto& l = fx[(size_t) i]; eachInstrument (l.data(), (int) l.size(), [&] (const OPFx& f) { say (f.host >= 0 ? hp[(size_t) f.host].r->slots[f.slot].tail : ctx.plugins[(size_t) f.id]->getTailLengthSeconds()); }); });
    if (a.count ("params")) for (auto& p : ctx.plugins) if (p.p) { printf ("PARAMS prog %d/%d lat %d in %d out %d", p.p->getCurrentProgram(), p.p->getNumPrograms(), p.p->getLatencySamples(), p.p->getTotalNumInputChannels(), p.p->getTotalNumOutputChannels()); for (auto* q : p.p->getParameters()) printf (" | %s=%.5f", q->getName (24).toRawUTF8(), q->getValue()); printf ("\n"); }
    // `--pump=MS` : la boucle d'événements du fil principal, où certains plugins finissent d'appliquer leur état.
    if (const double ms = opt ("pump", a.count ("amorce") ? 300 : 0)) CFRunLoopRunInMode (kCFRunLoopDefaultMode, ms / 1000, false);
    // `--warm=N` : N blocs de silence dans chaque plugin. Une réverb à modulation interne n'est pas invariante
    // dans le temps : pour la comparer à Tracktion, il faut l'amorcer aussi longtemps que lui.
    { juce::MidiBuffer m; juce::AudioBuffer<float> z (2, block); for (int k = 0; k < (int) opt ("warm", 0); ++k) for (auto& p : ctx.plugins) { z.clear(); m.clear(); runPlugin (p, z, m); }
      if (const int x = (int) opt ("warm-samples", 0)) for (auto& p : ctx.plugins) { juce::AudioBuffer<float> y (2, x); y.clear(); m.clear(); runPlugin (p, y, m); } }
    // Preuve d'isolement (render) : `--dead=G` déclare l'hôte G mort d'avance, `--mute-host=G` rend muets les nœuds dont il
    // tient une chaîne. Les deux rendus doivent être identiques : la mort ne touche rien d'autre.
    if (const int g = (int) opt ("dead", -1); g >= 0 && g < hosts) hp[(size_t) g].r->dead.store (1);
    if (const int g = (int) opt ("mute-host", -1); g >= 0) for (size_t i = 0; i < fx.size(); ++i) if (onHost (fx[i].data(), (int) fx[i].size(), g)) plan.nodes[i].muted = 1;
    std::vector<OPSource> src;
    for (auto& s : plan.sounds) src.push_back (s->source());
    std::vector<OPHost> oh; for (auto& h : hp) oh.push_back ({ (uint32_t*) &h.r->req, (int32_t*) &h.r->dead, h.slots.data(), (int) h.slots.size(), 0 });
    OPConfig c {}; c.sr = sr; c.block = block; c.workers = (int) opt ("workers", 7); c.spin = (int) opt ("spin", 1000); c.offline = render; c.compat = a.count ("compat");
    c.nodes = plan.nodes.data(); c.num_nodes = (int) plan.nodes.size(); c.sends = plan.sends.data(); c.num_sends = (int) plan.sends.size();
    c.sources = src.data(); c.num_sources = (int) src.size(); c.hosts = oh.data(); c.num_hosts = (int) oh.size();
    c.sinc = op_sinc_table (best, &c.sinc_len, &c.sinc_inc); c.ctx = &ctx; c.process = processCb; c.thread_start = threadStart; c.thread_stop = threadStop;
    if (countAllocs) malloc_logger = onMalloc;
    void* eng = op_create (&c);
    // `--start=S` (render) : la timeline est arrêtée jusqu'à l'horloge 0, puis part de S. `--from`, lui, joue aussi l'amorce.
    void* map = nullptr; if (render && a.count ("start")) { map = op_map_create(); const int64_t t = std::llround (opt ("start", 0) * sr); OPSeg g { -(int64_t (1) << 40), t, 0, 0, 0, 0 }; op_map_push (map, &g); g.clock = 0; g.playing = 1; op_map_push (map, &g); op_set_map (eng, map); }
    if (render && a.count ("midi-log")) gMidiLog = fopen (a["midi-log"].c_str(), "w");
    const int pre = op_preroll (eng); const long from = std::lround (opt ("from", 0) * sr / block);
    // `--amorce` : ce que l'export de Tracktion joue dans un plugin avant le premier son : reset, silence jusqu'à ce qu'il se taise, une demi-seconde d'avance.
    // Seuls un stem, le Main, un aux et un objet infini y passent ; l'effet d'un clip ou d'un groupe part à neuf à l'ouverture de l'objet. L'aux de Tracktion
    // tourne aussi avant son ouverture, le nôtre non : ces blocs-là sont ajoutés. Ceux que le moteur joue lui-même d'avance, pour la latence, sont retirés.
    if (a.count ("amorce")) {
        juce::AudioBuffer<float> z (2, block); juce::MidiBuffer m; const int half = (int) (sr / 2 / block + 1); const int64_t start = (int64_t) (opt ("from", 0) * sr);
        for (auto& p : ctx.plugins) if (p.p && p.p->getTotalNumInputChannels() > 0) {      // un synthé n'y passe pas : ses oscillateurs partent d'ailleurs, vérifié sur Prophet-VS et CMI
            const auto& n = plan.nodes[(size_t) p.node]; const bool always = n.kind == OP_STEM || n.kind == OP_MASTER || n.start < -1000;
            if (! always && (n.kind != OP_AUX || plan.nodes[(size_t) std::max (0, n.parent)].kind == OP_GROUP)) continue;
            const int before = always ? 0 : std::max (0, (int) std::floor ((n.start * sr - (double) start) / block)), first = always ? pre : 0;
            auto run = [&] (int64_t t, int on) { tlHead = { t, on }; z.clear(); m.clear(); runInstance (*p.p, z, m, nullptr); };
            p.p->reset();
            for (int k = 0; k <= (int) (20 * sr / block); ++k) { run (0, 0); const auto* d = z.getReadPointer (0); const float e = 1.0f / 8000; if (z.getMagnitude (0, 0, block) <= e && std::abs (d[0]) <= e) break; }
            for (int k = half; k > first - before; --k) run (start - (int64_t) k * block, k <= half / 2);
        }
        // Chez Tracktion, un plugin attend en silence toute la latence de son objet (ou de son bus) ; le nôtre joue en avance. Pro-Q 4 en phase linéaire (trame de
        // 5120) et Studio D l'entendent : -66 → -120 dBFS avec ces échantillons-là. Un rack compte toutes ses voix : approché.
        std::vector<int> own (plan.nodes.size()), below (plan.nodes.size()); auto bus = [&] (int k) { const auto t = plan.nodes[(size_t) k].kind; return t == OP_STEM || t == OP_MASTER || t == OP_AUX; };
        for (auto& p : ctx.plugins) if (p.p) own[(size_t) p.node] += p.p->getLatencySamples();
        for (int round = 0; round < 16; ++round) for (size_t k = 0; k < own.size(); ++k) if (const int up = plan.nodes[k].parent; ! bus ((int) k) && up >= 0 && ! bus (up)) below[(size_t) up] = std::max (below[(size_t) up], own[k] + below[k]);
        for (auto& p : ctx.plugins) if (p.p && p.p->getTotalNumInputChannels() > 0) {
            int k = p.node; if (! bus (k)) while (plan.nodes[(size_t) k].parent >= 0 && ! bus (plan.nodes[(size_t) k].parent)) k = plan.nodes[(size_t) k].parent;
            for (int left = own[(size_t) k] + below[(size_t) k]; left > 0; left -= block) { juce::AudioBuffer<float> y (2, std::min (left, block)); y.clear(); m.clear(); runInstance (*p.p, y, m, nullptr); }
        }
        tlHead = {};
    }
    std::string skipped; for (auto& [k, v] : plan.skipped) skipped += (skipped.empty() ? "\"" : ",\"") + k.toStdString() + "\":" + std::to_string (v);
    auto head = [&] { printf ("{\"nodes\":%zu,\"plugins\":%zu,\"chains\":%zu,\"sends\":%zu,\"hosts\":%d,\"block\":%d,\"preroll\":%d,\"skipped\":{%s}", plan.nodes.size(), plan.plugins.size(), plan.chains.size(), plan.sends.size(), hosts, block, pre, skipped.c_str()); };

    if (render) {
        threadStart (&ctx, -1);
        const size_t total = (size_t) (seconds * sr); std::vector<float> L (total + (size_t) block), R (total + (size_t) block), jl ((size_t) block), jr ((size_t) block);
        const double t0 = ticksToMs (mach_absolute_time()); long missed = 0;
        for (long b = -pre; b < 0; ++b) gClock = (from + b) * block, missed += op_process (eng, (from + b) * block, jl.data(), jr.data(), 0);
        for (size_t p = 0; p < total; p += (size_t) block) gClock = from * block + (long) p, missed += op_process (eng, from * block + (long) p, L.data() + p, R.data() + p, 0);
        const double ms = ticksToMs (mach_absolute_time()) - t0;
        L.resize (total); R.resize (total); threadStop (&ctx, -1);
        head(); printf (",\"render_ms\":%.1f,\"missed\":%ld}\n", ms, missed);
        op_destroy (eng); cleanup(); ctx.plugins.clear(); gAway = nullptr; gHosts.reset(); if (map) op_map_destroy (map); if (gMidiLog) fclose (gMidiLog);
        return writeWav (pos[2], L, R, sr) ? 0 : 7;
    }

    const long total = (long) (seconds * sr / block), warm = (long) (0.5 * sr / block);
    std::vector<double> pct; pct.reserve ((size_t) total + 8);
    std::vector<float> l ((size_t) block), r ((size_t) block);
    long b = 0, over = 0, late = 0, lateGaps = 0, afterDeath = 0, badAfter = 0, xrun0 = 0, xrun1 = 0; double cpu0 = 0, cpu1 = 0, w0 = 0, w1 = 0, energy = 0; uint64_t last = 0; const uint64_t period = msToTicks (periodMs);
    std::vector<double> hc0 (hp.size()), hc1 (hp.size()); std::atomic<bool> finished { false }; long selfTest = -1; std::vector<char> onDead (plan.nodes.size());
    if (hosts) for (size_t i = 0; i < fx.size(); ++i) if (onHost (fx[i].data(), (int) fx[i].size(), 0)) onDead[i] = 1;
    std::vector<long> lostOther (1);
    auto step = [&] {
        if (b >= total) { return; }
        if (b == warm) { w0 = ticksToMs (mach_absolute_time()); cpu0 = cpuOf (getpid()); for (size_t g = 0; g < hp.size(); ++g) hc0[g] = cpuOf (hp[g].pid); gCounting.store (countAllocs); if (dev) xrun0 = dev->getXRunCount(); }
        const uint64_t t0 = mach_absolute_time();
        if (b > warm && last && t0 - last > period * 3 / 2) ++lateGaps;
        last = t0;
        const int m = op_process (eng, (from + b) * block, l.data(), r.data(), b < warm ? t0 + msToTicks (500) : t0 + period / 2);
        const uint64_t t1 = mach_absolute_time();
        if (b >= warm) {
            const double p = 100.0 * (double) (t1 - t0) / (double) period; pct.push_back (p); over += p > 100;
            const bool dead = ! hp.empty() && hp[0].r->dead.load();
            if (dead) { ++afterDeath; bool bad = p > 100; for (size_t i = 0; i < onDead.size(); ++i) if (! onDead[i] && op_node_silent (eng, (int) i)) bad = true; badAfter += bad; }
            else late += m > 0;
            for (size_t i = 0; i < l.size(); ++i) energy += l[i] * l[i] + r[i] * r[i];
        }
        if (++b == total) { gCounting.store (false); w1 = ticksToMs (mach_absolute_time()); cpu1 = cpuOf (getpid()); for (size_t g = 0; g < hp.size(); ++g) hc1[g] = cpuOf (hp[g].pid); if (dev) xrun1 = dev->getXRunCount(); finished.store (true); }
    };
    auto selfCheck = [&] { if (! countAllocs) return; gCounting.store (true); void* volatile p[5]; for (auto& q : p) q = malloc (100); selfTest = gAllocEngine.exchange (0); gCounting.store (false); for (auto& q : p) free (q); };
    for (long k = -pre; k < 0; ++k) { if (! tlMidi) threadStart (&ctx, -1); op_process (eng, (from + k) * block, l.data(), r.data(), mach_absolute_time() + msToTicks (500)); }
    if (tlMidi) threadStop (&ctx, -1);
    std::thread rt; DeviceCb cb; std::atomic<bool> started { false }; Ctx dctx; dctx.periodMs = periodMs;
    if (real) {
        cb.fn = [&] (int n, os_workgroup_t) { if (! started.exchange (true)) { flushDenormals(); tlMidi = new juce::MidiBuffer(); setRole (1); selfCheck(); } if (n == block) step(); };
        dev->start (&cb);
    } else rt = std::thread ([&] {
        threadStart (&ctx, -1); selfCheck();
        uint64_t next = mach_absolute_time() + period;
        while (! finished.load()) {
            mach_wait_until (next); os_workgroup_interval_start (wgi, next, next + period, nullptr);
            step(); os_workgroup_interval_finish (wgi, nullptr); next += period; if (mach_absolute_time() > next) next = mach_absolute_time();
        }
        threadStop (&ctx, -1);
    });
    const double kill0 = opt ("kill-after", -1), start = ticksToMs (mach_absolute_time()); bool killed = false;
    while (! finished.load()) {
        CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.002, true);
        if (kill0 >= 0 && ! killed && ! hp.empty() && ticksToMs (mach_absolute_time()) - start > kill0 * 1000) { kill (hp[0].pid, SIGKILL); killed = true; }
        for (auto& h : hp) { int st; if (! h.reaped && waitpid (h.pid, &st, WNOHANG) == h.pid) { h.reaped = true; h.r->dead.store (1); } }
        if (ticksToMs (mach_absolute_time()) - start > (seconds + 20) * 1000) { fprintf (stderr, "la carte n'avance pas\n"); break; }
    }
    if (rt.joinable()) rt.join();
    if (dev) { dev->stop(); dev->close(); }
    int held = gHeld.load(); for (auto& h : hp) for (size_t k = 0; k < h.slots.size(); ++k) held += h.r->slots[k].held.load();
    op_destroy (eng); malloc_logger = nullptr; cleanup();
    if (pct.empty()) return 8;
    std::sort (pct.begin(), pct.end()); auto q = [&] (double f) { return pct[(size_t) std::min ((double) pct.size() - 1, f * (double) pct.size())]; };
    double hostCpu = 0; for (size_t g = 0; g < hp.size(); ++g) if (! hp[g].reaped || ! killed) hostCpu += hc1[g] - hc0[g];
    const double wall = (w1 - w0) / 1000; head();
    printf (",\"device\":\"%s\",\"budget_ms\":%.3f,\"blocks\":%zu,\"p50\":%.1f,\"p99\":%.1f,\"p999\":%.1f,\"max\":%.1f,\"over_budget\":%ld,\"late_chains_blocks\":%ld,\"late_callbacks\":%ld,\"xruns\":%ld,\"cores_app\":%.3f,\"cores_hosts\":%.3f,\"rms\":%.6f,\"join_failures\":%d,\"held\":%d",
            real ? dev->getName().toRawUTF8() : "paced", periodMs, pct.size(), q (.5), q (.99), q (.999), pct.back(), over, late, lateGaps, xrun1 - xrun0, (cpu1 - cpu0) / wall, hostCpu / wall, std::sqrt (energy / (2.0 * block * (double) pct.size())), ctx.joinFailures.load(), held);
    if (countAllocs) printf (",\"alloc_selftest\":%ld,\"alloc_engine\":%ld,\"alloc_plugin\":%ld", selfTest, gAllocEngine.load(), gAllocPlugin.load());
    if (killed) printf (",\"blocks_after_death\":%ld,\"other_chains_bad_blocks\":%ld", afterDeath, badAfter);
    printf ("}\n"); ctx.plugins.clear(); gAway = nullptr; gHosts.reset();
    return 0;
}
#endif
#ifdef OP_EMBED
}
#endif
