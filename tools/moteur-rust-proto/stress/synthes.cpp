// Un synthé AudioUnit SANS moteur : se répète-t-il, et sonne-t-il pareil premier ou deuxième ouvert du processus ? Les deux instances reçoivent la même partition.
//   clang++ -std=c++17 -O2 synthes.cpp -framework AudioToolbox -framework CoreFoundation -o /tmp/synthes && /tmp/synthes b "dls " appl
// À lancer plusieurs fois (processus neuf) : A ou B change = il ne se répète pas ; A et B diffèrent = l'ordre d'ouverture s'entend.
#include <AudioToolbox/AudioToolbox.h>
#include <vector>
#include <cstdio>
#include <cstring>
#include <thread>
#include <atomic>
#include <string>
#include <map>
#include <cmath>
using V = std::vector<float>; constexpr int N = 512, BLOCKS = 280;
struct Ev { long at; int s, a, b; };
static AudioUnit make (AudioComponent c) { AudioUnit u; AudioComponentInstanceNew (c, &u); AudioStreamBasicDescription f { 48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked, 4, 1, 4, 2, 32, 0 };
    AudioUnitSetProperty (u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f); UInt32 m = 4096; AudioUnitSetProperty (u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &m, sizeof m); AudioUnitInitialize (u); return u; }
static void block (AudioUnit u, long b, const std::vector<Ev>& ev, float* l, float* r) {
    for (auto& e : ev) if (e.at / N == b) MusicDeviceMIDIEvent (u, e.s, e.a, e.b, (UInt32) (e.at % N));
    struct { AudioBufferList l; AudioBuffer more; } bl; bl.l.mNumberBuffers = 2; bl.l.mBuffers[0] = { 1, N * 4, l }; bl.l.mBuffers[1] = { 1, N * 4, r };
    AudioTimeStamp t {}; t.mSampleTime = (double) b * N; t.mFlags = kAudioTimeStampSampleTimeValid; AudioUnitRenderActionFlags f = 0; AudioUnitRender (u, &f, &t, 0, N, &bl.l); { float a[N], c[N]; bl.l.mBuffers[0] = { 1, N * 4, a }; bl.l.mBuffers[1] = { 1, N * 4, c }; AudioUnitRender (u, &f, &t, 1, N, &bl.l); }
}

#include <unistd.h>
#include <signal.h>
#include <sys/time.h>
#include <mach/mach_time.h>
#include <math.h>
static const long o = 34816;
static const std::vector<Ev> EB { { 48542 - o, 0x90, 72, 62 }, { 65342 - o, 0x80, 72, 0 }, { 72542 - o, 0x90, 48, 98 }, { 143999 - o, 0x80, 48, 0 } };
static const std::vector<Ev> EA { { 46114 - o, 0x90, 67, 57 }, { 53314 - o, 0x80, 67, 0 }, { 53314 - o, 0x90, 67, 57 }, { 77314 - o, 0x80, 67, 0 }, { 86914 - o, 0x90, 55, 105 }, { 102388 - o, 0x80, 55, 0 } };

// juce MODE : la suite exacte de JUCE, processus neuf. Rend le son de la 1re instance (A) et de la 2e (B, même partition). Tas brouillé au hasard : h. Fils : t. Instances d'avant, qui ont joué : p. Notes de B en même temps : b
static AudioUnit open (AudioComponent c, bool st) { AudioUnit u; AudioComponentInstanceNew (c, &u); Float64 sr = 48000; UInt32 m = 512;
    if (st) { static CFPropertyListRef p = nullptr; if (! p) { AudioUnit x; AudioComponentInstanceNew (c, &x); UInt32 n = sizeof p; AudioUnitGetProperty (x, 0, 0, 0, &p, &n); AudioComponentInstanceDispose (x); } AudioUnitSetProperty (u, 0, 0, 0, &p, sizeof p); }
    for (int e = 0; e < 2; ++e) AudioUnitSetProperty (u, kAudioUnitProperty_SampleRate, 2, e, &sr, 8); AudioUnitSetProperty (u, 14, 0, 0, &m, 4); AudioUnitReset (u, 2, 0); AudioUnitReset (u, 2, 1); AudioUnitInitialize (u); CFPropertyListRef q; UInt32 n = sizeof q; AudioUnitGetProperty (u, 0, 0, 0, &q, &n); return u; }
int main (int argc, char** argv) {
    const std::string md = argv[1]; auto has = [&] (char c) { return md.find (c) != std::string::npos; }; srand ((unsigned) getpid());
    auto cc = [] (const char* t) { return ((UInt32) t[0] << 24) | ((UInt32) t[1] << 16) | ((UInt32) t[2] << 8) | (UInt32) t[3]; }; AudioComponentDescription d { kAudioUnitType_MusicDevice, cc (argv[2]), cc (argv[3]), 0, 0 }; auto c = AudioComponentFindNext (nullptr, &d);
    std::vector<void*> keep; auto mess = [&] { if (has ('h')) for (int i = 0; i < 30000; ++i) { void* p = malloc ((size_t) (16 << (rand() % 11)) + (size_t) (rand() % 99)); memset (p, rand(), 16); keep.push_back (p); if (rand() % 2) { std::swap (keep[(size_t) rand() % keep.size()], keep.back()); free (keep.back()); keep.pop_back(); } } };
    auto play = [&] (AudioUnit u, V& out) { for (long i = 0; i < BLOCKS; ++i) { block (u, i, EA, &out[(size_t) (i * N * 2)], &out[(size_t) (i * N * 2 + N)]); if (has ('c')) usleep ((useconds_t) (rand() % 4000)); } };
    if (has ('p')) { auto x = open (c, has ('e')); V o1 (N * BLOCKS * 2); play (x, o1); AudioComponentInstanceDispose (x); }
    mess(); auto a = open (c, has ('e')); mess(); auto b = has ('b') ? open (c, has ('e')) : nullptr; mess(); V oa (N * BLOCKS * 2), ob (oa);
    if (b) { std::thread t ([&] { play (b, ob); }); play (a, oa); t.join(); } else if (has ('t')) { std::thread t ([&] { play (a, oa); }); t.join(); } else play (a, oa);
    if (getenv ("SORTIE")) { FILE* f = fopen (getenv ("SORTIE"), "wb"); fwrite (oa.data(), 4, oa.size(), f); fclose (f); } auto H = [] (const V& v) { uint64_t h = 1469598103934665603ull; for (float x : v) { uint32_t w; memcpy (&w, &x, 4); h = (h ^ w) * 1099511628211ull; } return h; }; printf ("%-7s A %llx", argv[1], H (oa)) ; float pk = 0; for (float x : oa) pk = std::max (pk, std::fabs (x)); printf ("  crete %.1f", 20 * log10 (pk + 1e-12)); if (b) printf ("  B %llx", H (ob)); puts ("");
}
