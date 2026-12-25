// Ce qu'une app fait à ses instruments AudioUnit, sans la recompiler : ouverture, état, remise à zéro, messages et leur échantillon, blocs rendus.
//   clang -dynamiclib -w espion_au.c -framework AudioToolbox -framework CoreFoundation -o /tmp/espion.dylib
//   AU_LOG=/tmp/journal DYLD_INSERT_LIBRARIES=/tmp/espion.dylib objekat.app/Contents/MacOS/objekat --headless …      un fichier par processus
// Écrit depuis le fil audio : diagnostic seulement. Deux moteurs qui donnent le même journal donnent la même chose au synthé, qu'il se répète ou non.
#include <AudioToolbox/AudioToolbox.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <mach/mach_time.h>
static int fd = -1; static void say (const char* f, ...) { if (fd < 0) { const char* p = getenv ("AU_LOG"); if (! p) return; char n[600]; snprintf (n, sizeof n, "%s.%d", p, getpid()); fd = open (n, O_CREAT | O_WRONLY | O_APPEND, 0600); }
    char b[3000]; int k = snprintf (b, sizeof b, "%llu %d ", mach_absolute_time() / 24, pthread_main_np()); va_list a; va_start (a, f); k += vsnprintf (b + k, sizeof b - k, f, a); va_end (a); b[k++] = '\n'; write (fd, b, k); }
static int dls (AudioUnit u) { AudioComponentDescription d; return AudioComponentGetDescription (AudioComponentInstanceGetComponent (u), &d) == 0 && d.componentType == 'aumu'; }
static void who (void) { void* p[14]; int n = backtrace (p, 14); char** s = backtrace_symbols (p, n); for (int i = 2; i < n; ++i) { char* q = s[i]; for (int c = 0; *q && c < 1; ++q) if (*q == '0' && q[1] == 'x') ++c; say ("     %.110s", q); } free (s); }
#define I(n) __attribute__ ((used, section ("__DATA,__interpose"))) static struct { const void* a; const void* b; } i_##n = { (void*) my_##n, (void*) n };
static OSStatus my_AudioUnitReset (AudioUnit u, AudioUnitScope s, AudioUnitElement e) { OSStatus r = AudioUnitReset (u, s, e); if (dls (u)) { say ("%p Reset scope %u el %u -> %d", u, s, e, (int) r); if (s == 0) who(); } return r; } I (AudioUnitReset)
static OSStatus my_AudioUnitInitialize (AudioUnit u) { int d = dls (u); if (d) say ("%p Initialize…", u); OSStatus r = AudioUnitInitialize (u); if (d) say ("%p Initialize -> %d", u, (int) r); return r; } I (AudioUnitInitialize)
static OSStatus my_AudioUnitUninitialize (AudioUnit u) { int d = dls (u); OSStatus r = AudioUnitUninitialize (u); if (d) say ("%p Uninitialize -> %d", u, (int) r); return r; } I (AudioUnitUninitialize)
static OSStatus my_AudioUnitSetProperty (AudioUnit u, AudioUnitPropertyID p, AudioUnitScope s, AudioUnitElement e, const void* v, UInt32 n) { int d = dls (u); OSStatus r = AudioUnitSetProperty (u, p, s, e, v, n); if (d && p == 0) { CFDataRef x = CFPropertyListCreateData (0, *(CFPropertyListRef*) v, kCFPropertyListXMLFormat_v1_0, 0, 0); unsigned long long h = 1469598103934665603ull; for (long i = 0; i < CFDataGetLength (x); ++i) h = (h ^ CFDataGetBytePtr (x)[i]) * 1099511628211ull; say ("%p Get etat donne %ld octets %llx", u, CFDataGetLength (x), h); CFRelease (x); } if (d) say ("%p SetProperty %u scope %u el %u n %u [%x] -> %d", u, p, s, e, n, v && n >= 4 && p != 0 ? *(const unsigned*) v : 0, (int) r); return r; } I (AudioUnitSetProperty)
static OSStatus my_AudioUnitGetProperty (AudioUnit u, AudioUnitPropertyID p, AudioUnitScope s, AudioUnitElement e, void* v, UInt32* n) { OSStatus r = AudioUnitGetProperty (u, p, s, e, v, n); if (p == 0 && dls (u)) say ("%p Get ClassInfo -> %d", u, (int) r); return r; } I (AudioUnitGetProperty)
static OSStatus my_AudioUnitSetParameter (AudioUnit u, AudioUnitParameterID p, AudioUnitScope s, AudioUnitElement e, AudioUnitParameterValue v, UInt32 o) { OSStatus r = AudioUnitSetParameter (u, p, s, e, v, o); if (dls (u)) say ("%p SetParameter %u scope %u el %u = %g", u, p, s, e, v); return r; } I (AudioUnitSetParameter)
static OSStatus my_MusicDeviceMIDIEvent (AudioUnit u, UInt32 a, UInt32 b, UInt32 c, UInt32 o) { OSStatus r = MusicDeviceMIDIEvent (u, a, b, c, o); if (dls (u)) say ("%p MIDI %x %u %u @%u", u, a, b, c, o); return r; } I (MusicDeviceMIDIEvent)
static OSStatus my_AudioUnitRender (AudioUnit u, AudioUnitRenderActionFlags* f, const AudioTimeStamp* t, UInt32 b, UInt32 n, AudioBufferList* l) { if (dls (u)) say ("%p Render t %g fl %x n %u", u, t->mSampleTime, t->mFlags, n); return AudioUnitRender (u, f, t, b, n, l); } I (AudioUnitRender)
static OSStatus my_AudioComponentInstanceNew (AudioComponent c, AudioComponentInstance* u) { OSStatus r = AudioComponentInstanceNew (c, u); AudioComponentDescription d; AudioComponentGetDescription (c, &d); if (r == 0 && dls (*u)) say ("%p New", *u); else { say ("AUTRE %.4s %.4s %.4s", (char*) &d.componentType, (char*) &d.componentSubType, (char*) &d.componentManufacturer); who(); } return r; } I (AudioComponentInstanceNew)
static OSStatus my_AudioComponentInstanceDispose (AudioComponentInstance u) { if (dls (u)) say ("%p Dispose", u); return AudioComponentInstanceDispose (u); } I (AudioComponentInstanceDispose)
static void my_AudioComponentInstantiate (AudioComponent c, AudioComponentInstantiationOptions o, void (^h) (AudioComponentInstance, OSStatus)) { AudioComponentDescription d; AudioComponentGetDescription (c, &d); say ("INSTANTIATE %.4s %.4s", (char*) &d.componentType, (char*) &d.componentSubType); AudioComponentInstantiate (c, o, h); } I (AudioComponentInstantiate)
