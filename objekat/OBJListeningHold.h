//
//  OBJListeningHold.h
//  objekat
//
//  "What is heard does not move" — held for the few milliseconds during which an export copies the project's tree.
//
//  A file ignores the solo (docs/spec, S-EXP-04), and the tree IS what the solo wrote into: to copy it without the
//  solo, the app lifts the solo, copies, and puts it back, all in one stretch of the main thread. The project may be
//  playing meanwhile (M-EXP-08): while this flag is up, the faders, the windows and the sends' gates play the last
//  values they were given, and the tree can change under them unheard.
//  @see OBJEngineCore -copyTreeWithoutSoloInto:
//

#pragma once
#include <atomic>

/// Written by the main thread, read once per block by the audio thread.
inline std::atomic<bool> objListeningIsHeld { false };
