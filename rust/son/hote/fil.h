// Le fil principal, que JUCE appelle fil de messages : tout ce qui est à JUCE y naît, y change et y meurt (`cartes.cpp` le tient).
#pragma once
#include <juce_events/juce_events.h>

namespace hote {
/// Vrai pendant que `hote_boucle` l'occupe. Sinon (un essai), on fait les choses sur place, une à la fois.
extern std::atomic<bool> enBoucle;
template <typename F> void surLeFil (F f) {
    if (! enBoucle.load()) { static juce::CriticalSection tour; const juce::ScopedLock l (tour); f(); return; }
    auto* m = juce::MessageManager::getInstance();
    if (m->isThisTheMessageThread()) f(); else m->callSync (f);
}
}
