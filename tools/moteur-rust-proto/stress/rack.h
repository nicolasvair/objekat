// `op-proto rack` : les plugins en attente s'ouvrent dans l'ordre où le projet les déclare, jamais dans celui de leurs identifiants, tirés au hasard.
// Certains synthés (DLSMusicDevice d'Apple) ne sonnent pas pareil selon qu'ils s'ouvrent les premiers du processus ou non. Inclus par host.cpp, hors de l'app.
#pragma once
#include "../rack.h"
static int rackBench() {
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread(); juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm); juce::KnownPluginList known; int bad = 0;
    Rack r (fm, known); const char* keys[] = { "z", "m", "a", "k" }; const juce::String kind = "lowpass";
    for (auto* k : keys) if (! r.hold (k, "objet", kind, "TracktionInternal", "x", "<PLUGIN type=\"" + kind + "\"/>", false)) { printf ("refusé : %s\n", k); return 2; }
    juce::StringArray got; while (auto h = r.next()) { r.open (*h); if (! h->p) { printf ("pas ouvert : %s\n", h->error.toRawUTF8()); return 2; } got.add (h->key); }
    const auto o = got.joinIntoString (" "); if (o != "z m a k") ++bad;
    printf ("%s ouverture dans l'ordre du projet : %s\n", bad ? "ÉCHEC" : "ok   ", o.toRawUTF8()); return bad;
}
