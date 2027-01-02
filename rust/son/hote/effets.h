// Les effets d'Objekat : égaliseur, réverbe, chorus, delay, phaser, filtre, et les plugins de mesure des essais. Mêmes formules que l'app Swift
// (tools/moteur-rust-proto/effects.h) : un projet y garde son son. Leurs réglages, leurs noms et leurs bornes sont en Rust (modele/src/internes.rs) ;
// ici, des valeurs, dans le même ordre. Compresseur et étages de gain n'y sont pas : le graphe les calcule. `pitchShifter` ne fait rien, comme toujours.
#pragma once
#include <juce_audio_basics/juce_audio_basics.h>

struct Effet {
    static constexpr int kReglages = 13;
    const juce::String nom; std::atomic<float> reglages[kReglages] {}; double sr = 48000; int latence = 0;
    explicit Effet (const juce::String& n) : nom (n) {}
    float at (int i) const { return reglages[i].load (std::memory_order_relaxed); }
    void poser (int i, float v) { if (i >= 0 && i < kReglages) reglages[i].store (v, std::memory_order_relaxed); }

    // ---- le calcul
    juce::IIRFilter low[2], mid1[2], mid2[2], high[2]; std::array<float, 12> laid; juce::Reverb reverb; bool quiet = true;
    std::vector<float> line[2]; int pos = 0; float phase = 0; double cells[2][8] {}, sweep = 0, least = 0; bool up = true; juce::SpinLock lock;
    bool is (const char* s) const { return nom == s; }
    int length() const { return is ("latencyTester") ? juce::roundToInt (at (0) * sr) + 1 : is ("delay") ? std::max (1, (int) (at (2) * sr / 1000.0)) : is ("chorus") ? juce::roundToInt ((1 + juce::roundToInt (20.0f + at (0))) * sr / 1000.0) : 0; }
    // La place d'un retard plus long se prend sur le fil principal ; le fil audio laisse passer le son le temps de l'échange.
    void room() { const int n = length(); if (is ("latencyTester")) latence = n - 1; if ((int) line[0].size() >= n) return; std::vector<float> a ((size_t) n), b ((size_t) n); const juce::SpinLock::ScopedLockType s (lock); line[0].swap (a); line[1].swap (b); pos = 0; }
    void reset() { for (auto* f : { low, mid1, mid2, high }) for (int c = 0; c < 2; ++c) f[c].reset(); laid.fill (NAN); reverb.reset(); quiet = true; for (auto& l : line) std::fill (l.begin(), l.end(), 0.0f); pos = 0; phase = 0; memset (cells, 0, sizeof cells); sweep = least = juce::MathConstants<double>::pi * 100.0 / sr; up = true; }
    // Une réverbe prête à jouer glisse de ses réglages d'usine aux siens sur 10 ms, comme chez Tracktion : à chaque fois, pour que deux départs se valent.
    void preparer (double rate) { sr = rate; reverb.setParameters ({}); reverb.setSampleRate (rate); room(); reset(); }
    static float convex (float a) { return std::sin (a * juce::MathConstants<float>::halfPi); }
    static bool silent (const float* d, int n) { constexpr float z = 1.0f / 8000.0f; const auto r = juce::FloatVectorOperations::findMinAndMax (d, n); return r.getStart() >= -z && r.getEnd() <= z; }

    void calculer (juce::AudioBuffer<float>& b) {
        const juce::SpinLock::ScopedTryLockType held (lock); if (! held.isLocked()) return;
        const int n = b.getNumSamples(); float* ch[2] = { b.getWritePointer (0), b.getWritePointer (1) };
        if (is ("latencyTester")) { late (ch, n); return; }
        if (is ("gainTester")) { b.applyGain (juce::Decibels::decibelsToGain (at (0))); return; }
        if (is ("clipTester")) { const float c = juce::Decibels::decibelsToGain (at (0)); for (auto* d : ch) juce::FloatVectorOperations::clip (d, d, -c, c, n); return; }
        if (is ("objKeyProbe")) { if (b.getNumChannels() > 2) b.copyFrom (1, 0, b, 2, 0, n); return; }
        switch (nom[0]) { case '4': eq (ch, n); break; case 'r': verb (ch, n); break; case 'c': chorus (ch, n); break; case 'd': delay (ch, n); break; case 'l': filter (ch, n); break; case 'p': if (nom[1] == 'h') phaser (ch, n); break; default: break; }
    }
    void late (float* const* ch, int n) {
        const int len = std::min (length(), (int) line[0].size()); if (len < 2) return; pos %= len;
        for (int c = 0; c < 2; ++c) for (int i = 0, k = pos; i < n; ++i) { line[c][(size_t) k] = ch[c][i]; if (++k == len) k = 0; ch[c][i] = line[c][(size_t) k]; }
        pos = (pos + n) % len;
    }
    void eq (float* const* ch, int n) {
        using C = juce::IIRCoefficients; juce::IIRFilter* bands[] = { low, mid1, mid2, high };
        for (int k = 0; k < 4; ++k) {
            const float f = at (3 * k), g = at (3 * k + 1), q = at (3 * k + 2); float* was = &laid[(size_t) (3 * k)];
            if (was[0] != f || was[1] != g || was[2] != q) {
                was[0] = f; was[1] = g; was[2] = q; const float level = (float) pow (10.0, g / 20.0), rate = (float) sr;
                const auto c = k == 0 ? C::makeLowShelf (rate, f, q, level) : k == 3 ? C::makeHighShelf (rate, f, q, level) : C::makePeakFilter (rate, f, q, level); for (int i = 0; i < 2; ++i) bands[k][i].setCoefficients (c);
            }
            if (g != 0) for (int i = 0; i < 2; ++i) bands[k][i].processSamples (ch[i], n);
        }
        if (at (12) != 0) for (int i = 0; i < 2; ++i) juce::FloatVectorOperations::multiply (ch[i], -1.0f, n);
    }
    void verb (float* const* ch, int n) {
        juce::Reverb::Parameters q; q.roomSize = at (0); q.damping = at (1); q.wetLevel = at (2); q.dryLevel = at (3); q.width = at (4); q.freezeMode = at (5);
        if (memcmp (&q, &reverb.getParameters(), sizeof q) != 0) reverb.setParameters (q);
        if (quiet && silent (ch[0], n) && silent (ch[1], n)) return;
        reverb.processStereo (ch[0], ch[1], n); quiet = silent (ch[0], n) && silent (ch[1], n);
    }
    void chorus (float* const* ch, int n) {
        const float depth = at (0), least_ = (float) (20.0 * sr / 1000.0), most = (float) ((20.0 + depth) * sr / 1000.0), speed = (float) (juce::MathConstants<double>::twoPi / (sr / at (1))), half = 0.5f * (most - least_), mid = least_ + half, wet = convex (at (3)), dry = convex (1.0f - at (3));
        const int len = std::min (length(), (int) line[0].size()); if (len < 2) return; float ph = phase; int at_ = pos;
        for (int c = 1; c >= 0; --c) {
            auto* buf = line[c].data(); ph = phase + (c > 0 ? juce::MathConstants<float>::pi * at (2) : 0.0f); at_ = pos % len;
            for (int i = 0; i < n; ++i) {
                const float in = ch[c][i], s = mid + half * sinf (ph); ph += speed; int k = juce::roundToInt (s); const float f = s - (float) k; k = at_ + len - k;
                const float out = buf[(k - 1 + len) % len] * f + buf[(k + len) % len] * (1.0f - f); buf[at_] = in; ch[c][i] = out * wet + in * dry; at_ = (at_ + 1) % len;
            }
        }
        phase = ph >= juce::MathConstants<float>::twoPi ? ph - juce::MathConstants<float>::twoPi : ph; pos = at_;
    }
    void delay (float* const* ch, int n) {
        const float back = at (0) > -30.0f ? juce::Decibels::decibelsToGain (at (0)) : 0.0f, wet = convex (at (1)), dry = convex (1.0f - at (1)); const int len = std::min (length(), (int) line[0].size()); if (len < 1) return;
        for (int c = 0; c < 2; ++c) for (int i = 0; i < n; ++i) { float& b = line[c][(size_t) ((i + pos) % len)]; const float in = ch[c][i]; ch[c][i] = dry * in + wet * b; b = in + b * back; }
        pos = (pos + n) % len;
    }
    void filter (float* const* ch, int n) {
        if (laid[0] != at (0) || laid[1] != at (1)) { laid[0] = at (0); laid[1] = at (1); const auto c = laid[1] == 0 ? juce::IIRCoefficients::makeLowPass (sr, laid[0]) : juce::IIRCoefficients::makeHighPass (sr, laid[0]); for (auto& f : low) f.setCoefficients (c); }
        for (int c = 0; c < 2; ++c) { low[c].processSamples (ch[c], n); for (int i = 0; i < n; ++i) ch[c][i] = std::abs (ch[c][i]) < 1.0f / 262144.0f ? 0.0f : juce::jlimit (-3.0f, 3.0f, ch[c][i]); }
    }
    void phaser (float* const* ch, int n) {
        const double range = pow (2.0, (double) at (0)), rise = pow (range, at (1) / (sr / 2)), fall = 1.0 / rise; const float most = (float) (juce::MathConstants<double>::pi * 100.0 * range / sr), back = at (2);
        double s = sweep, f = up ? rise : fall;
        for (int c = 1; c >= 0; --c) {
            s = sweep; auto* v = cells[c];
            for (int i = 0; i < n; ++i) {
                const double k = (1.0 - s) / (1.0 + s); double t = ch[c][i] + back * v[7];
                for (int j = 0; j < 8; j += 2) { v[j + 1] = k * (v[j + 1] + t) - v[j]; v[j] = t; t = v[j + 1]; }
                ch[c][i] += (float) v[7]; s *= f; if (s > most) f = fall; else if (s < least) f = rise;
            }
        }
        sweep = s; up = f > 1.0;
    }
};
