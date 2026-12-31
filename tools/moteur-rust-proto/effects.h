// Les effets internes de l'app (égaliseur, réverbe, chorus, delay, phaser, filtre), refaits sans Tracktion : mêmes formules, mêmes réglages, mêmes noms.
// Chacun est une instance de plugin comme une autre ; ses paramètres portent la valeur réelle (des hertz, des décibels), pas 0..1. Compresseur et étages de
// gain n'en sont pas : le graphe les calcule. `Pitch Shift` ne fait rien, comme aujourd'hui : l'app est compilée sans aucun étireur.
#pragma once

struct Effect : juce::AudioPluginInstance {
    // Dans l'ordre de Tracktion : l'app désigne un réglage par son rang. `id` vide : réglable par son état seulement, jamais montré.
    struct Knob { const char *name, *id, *prop; float lo, hi, def; char unit; };
    struct Kind { const char *id, *name; std::vector<Knob> knobs; };
    static const std::vector<Kind>& kinds() {
        static const std::vector<Kind> k {
            { "4bandEq", "Equalizer", {
                { "Low-shelf freq", "Low-pass freq", "loFreq", 20, 20000, 80, 'H' }, { "Low-shelf gain", "Low-pass gain", "loGain", -20, 20, 0, 'd' }, { "Low-shelf Q", "Low-pass Q", "loQ", 0.1f, 4, 0.5f, '3' },
                { "Mid freq 1", "Mid freq 1", "midFreq1", 20, 20000, 3000, 'H' }, { "Mid gain 1", "Mid gain 1", "midGain1", -20, 20, 0, 'd' }, { "Mid Q 1", "Mid Q 1", "midQ1", 0.1f, 4, 0.5f, '3' },
                { "Mid freq 2", "Mid freq 2", "midFreq2", 20, 20000, 5000, 'H' }, { "Mid gain 2", "Mid gain 2", "midGain2", -20, 20, 0, 'd' }, { "Mid Q 2", "Mid Q 2", "midQ2", 0.1f, 4, 0.5f, '3' },
                { "High-shelf freq", "High-pass freq", "hiFreq", 20, 20000, 17000, 'H' }, { "High-shelf gain", "High-pass gain", "hiGain", -20, 20, 0, 'd' }, { "High-shelf Q", "High-pass Q", "hiQ", 0.1f, 4, 0.5f, '3' },
                { "", "", "phaseInvert", 0, 1, 0, 0 } } },
            { "reverb", "Reverb", { { "Room Size", "room size", "roomSize", 0, 1, 0.3f, 'r' }, { "Damping", "damping", "damp", 0, 1, 0.5f, '%' }, { "Wet Level", "wet level", "wet", 0, 1, 1.0f / 3, 'w' },
                { "Dry Level", "dry level", "dry", 0, 1, 0.5f, 'y' }, { "Width", "width", "width", 0, 1, 1, '%' }, { "Freeze", "mode", "mode", 0, 1, 0, 'f' } } },
            { "chorus", "Chorus", { { "", "", "depthMs", 0, 1000, 3, 0 }, { "", "", "speedHz", 0, 1000, 1, 0 }, { "", "", "width", 0, 100, 0.5f, 0 }, { "", "", "mixProportion", 0, 1, 0.5f, 0 } } },
            { "delay", "Delay", { { "Feedback", "feedback", "feedback", -30, 0, -6, 'd' }, { "Mix proportion", "mix proportion", "mix", 0, 1, 0.3f, 'm' }, { "", "", "length", 1, 60000, 150, 0 } } },
            { "phaser", "Phaser", { { "", "", "depth", 0, 100, 5, 0 }, { "", "", "rate", 0, 1000, 0.4f, 0 }, { "", "", "feedback", -10, 10, 0.7f, 0 } } },
            { "lowpass", "Low/High-Pass Filter", { { "Frequency", "frequency", "frequency", 10, 22000, 4000, 'H' }, { "", "", "mode", 0, 1, 0, 0 } } },
            { "pitchShifter", "Pitch Shifter", { { "Semitones", "semitones up", "semitonesUp", -24, 24, 0, 's' } } },
            // Les plugins de mesure des scénarios (`debug.add_test_plugin`), jamais proposés par l'interface : un retard déclaré, un gain, un écrêteur, et une
            // sonde qui rend à droite la clé qu'elle reçoit.
            { "latencyTester", "Latency Tester", { { "", "", "time", 0, 5, 0, 0 } } },
            { "gainTester", "Gain Tester", { { "", "", "gainDb", -200, 200, 0, 0 } } },
            { "clipTester", "Clip Tester", { { "", "", "ceilingDb", -200, 200, 0, 0 } } },
            { "objKeyProbe", "Key Probe", {} },
            // Ce que le plugin apprend de la carte, en son : le tempo et la position (/ 1000), ou le début de sa mesure (/ 1000) et sa mesure (3/4 = 0,0304).
            { "beatProbe", "Beat Probe", { { "", "", "what", 0, 1, 0, 0 } } },
        };
        return k;
    }
    static const Kind* kind (const juce::String& id) { for (auto& k : kinds()) if (id == k.id) return &k; return nullptr; }
    static float real (const Knob& k, const juce::String& s) { return juce::jlimit (k.lo, k.hi, juce::String (k.prop) == "mode" && ! k.id[0] ? (float) (s.isNotEmpty() && s != "lowpass") : s.isEmpty() ? k.def : s.getFloatValue()); }
    static juce::String text (const Knob& k, float v) {
        using S = juce::String; using D = juce::Decibels; const auto gain = [] (float g) { return D::toString (D::gainToDecibels (g)); };
        switch (k.unit) { case 'H': return S (juce::roundToInt (v)) + " Hz"; case 'd': return D::toString (v); case 'r': return S (1 + (int) (10.0f * v)); case '%': return S ((int) (100.0f * v)) + "%"; case 'w': return gain (3 * v); case 'y': return gain (2 * v);
            case 'f': return v >= 0.5f ? "On" : "Off"; case 'm': return S (juce::roundToInt (v * 100.0f)) + "% wet"; case 's': return std::abs (v) < 0.01f ? S ("(Original pitch)") : S (v > 0 ? "+" : "") + S (v, 2) + " semitones"; default: return S (v, 3); }
    }

    struct Value : HostedParameter {
        const Knob& k; std::atomic<float> v; Value (const Knob& x) : k (x), v (x.def) {}
        juce::String getParameterID() const override { return k.prop; } float getDefaultValue() const override { return k.def; } bool isAutomatable() const override { return k.id[0] != 0; }
        float getValue() const override { return v.load (std::memory_order_relaxed); } void setValue (float x) override { v.store (juce::jlimit (k.lo, k.hi, x), std::memory_order_relaxed); }
        juce::String getName (int n) const override { return juce::String (k.name).substring (0, n); } juce::String getLabel() const override { return {}; }
        juce::String getText (float x, int) const override { return Effect::text (k, x); } float getValueForText (const juce::String& s) const override { return s.getFloatValue(); }
    };
    const Kind& what; std::vector<Value*> all; double sr = 48000;
    static BusesProperties buses (const Kind& k) { auto b = BusesProperties().withInput ("in", juce::AudioChannelSet::stereo()); return strcmp (k.id, "objKeyProbe") == 0 ? b.withInput ("key", juce::AudioChannelSet::stereo()) : b; }
    Effect (const Kind& k) : juce::AudioPluginInstance (buses (k).withOutput ("out", juce::AudioChannelSet::stereo())), what (k) { for (auto& x : k.knobs) { auto v = std::make_unique<Value> (x); all.push_back (v.get()); addHostedParameter (std::move (v)); } }
    float at (int i) const { return all[(size_t) i]->getValue(); }

    // Son état : une ligne « réglage=valeur » par réglage écrit. Un réglage absent revient à son défaut.
    template <typename F> static juce::String pack (const Kind& k, F&& get) { juce::StringArray a; for (auto& x : k.knobs) if (const juce::String s = get (x.prop); s.isNotEmpty()) a.add (juce::String (x.prop) + "=" + s); return a.joinIntoString (";"); }
    void lay (const juce::String& s) { juce::StringPairArray m; for (auto& l : juce::StringArray::fromTokens (s, ";", {})) m.set (l.upToFirstOccurrenceOf ("=", false, false), l.fromFirstOccurrenceOf ("=", false, false)); for (auto* v : all) v->setValue (real (v->k, m[v->k.prop])); room(); }

    const juce::String getName() const override { return what.name; } double getTailLengthSeconds() const override { return 0; } bool acceptsMidi() const override { return false; } bool producesMidi() const override { return false; }
    juce::AudioProcessorEditor* createEditor() override { return nullptr; } bool hasEditor() const override { return false; } int getNumPrograms() override { return 1; } int getCurrentProgram() override { return 0; } void setCurrentProgram (int) override {}
    const juce::String getProgramName (int) override { return {}; } void changeProgramName (int, const juce::String&) override {} void getStateInformation (juce::MemoryBlock&) override {} void setStateInformation (const void*, int) override {}
    bool isBusesLayoutSupported (const BusesLayout& l) const override { return l.getMainInputChannelSet() == juce::AudioChannelSet::stereo() && l.getMainOutputChannelSet() == juce::AudioChannelSet::stereo(); }
    void fillInPluginDescription (juce::PluginDescription& d) const override { d.name = what.name; d.fileOrIdentifier = what.id; d.pluginFormatName = "TracktionInternal"; d.manufacturerName = "Tracktion"; }

    // ---- le calcul
    juce::IIRFilter low[2], mid1[2], mid2[2], high[2]; std::array<float, 12> laid; juce::Reverb reverb; bool quiet = true;
    std::vector<float> line[2]; int pos = 0; float phase = 0; double cells[2][8] {}, sweep = 0, least = 0; bool up = true; juce::SpinLock lock;
    bool is (const char* s) const { return strcmp (what.id, s) == 0; }
    int length() const { return is ("latencyTester") ? juce::roundToInt (at (0) * sr) + 1 : is ("delay") ? std::max (1, (int) (at (2) * sr / 1000.0)) : is ("chorus") ? juce::roundToInt ((1 + juce::roundToInt (20.0f + at (0))) * sr / 1000.0) : 0; }
    // La place d'un retard plus long se prend sur le fil principal ; le fil audio laisse passer le son le temps de l'échange.
    void room() { const int n = length(); if (is ("latencyTester")) setLatencySamples (n - 1); if ((int) line[0].size() >= n) return; std::vector<float> a ((size_t) n), b ((size_t) n); const juce::SpinLock::ScopedLockType s (lock); line[0].swap (a); line[1].swap (b); pos = 0; }
    void reset() override { for (auto* f : { low, mid1, mid2, high }) for (int c = 0; c < 2; ++c) f[c].reset(); laid.fill (NAN); reverb.reset(); quiet = true; for (auto& l : line) std::fill (l.begin(), l.end(), 0.0f); pos = 0; phase = 0; memset (cells, 0, sizeof cells); sweep = least = juce::MathConstants<double>::pi * 100.0 / sr; up = true; }
    // Une réverbe prête à jouer glisse de ses réglages d'usine aux siens sur 10 ms, comme chez Tracktion : à chaque fois, pour que deux départs se valent.
    void prepareToPlay (double rate, int) override { sr = rate; reverb.setParameters ({}); reverb.setSampleRate (rate); room(); reset(); }
    void releaseResources() override {}
    static float convex (float a) { return std::sin (a * juce::MathConstants<float>::halfPi); }
    static bool silent (const float* d, int n) { constexpr float z = 1.0f / 8000.0f; const auto r = juce::FloatVectorOperations::findMinAndMax (d, n); return r.getStart() >= -z && r.getEnd() <= z; }

    void processBlock (juce::AudioBuffer<float>& b, juce::MidiBuffer&) override {
        const juce::SpinLock::ScopedTryLockType held (lock); if (! held.isLocked()) return;
        const int n = b.getNumSamples(); float* ch[2] = { b.getWritePointer (0), b.getWritePointer (1) };
        if (is ("latencyTester")) { late (ch, n); return; }
        if (is ("gainTester")) { b.applyGain (juce::Decibels::decibelsToGain (at (0))); return; }
        if (is ("clipTester")) { const float c = juce::Decibels::decibelsToGain (at (0)); for (auto* d : ch) juce::FloatVectorOperations::clip (d, d, -c, c, n); return; }
        if (is ("beatProbe")) {
            const auto at0 = getPlayHead() ? getPlayHead()->getPosition() : juce::Optional<juce::AudioPlayHead::PositionInfo>(); if (! at0) { b.clear(); return; }
            const auto s = at0->getTimeSignature().orFallback (juce::AudioPlayHead::TimeSignature {}); const bool bar = at (0) > 0.5f;
            juce::FloatVectorOperations::fill (ch[0], (float) ((bar ? at0->getPpqPositionOfLastBarStart().orFallback (0) : at0->getBpm().orFallback (0)) / 1000), n);
            juce::FloatVectorOperations::fill (ch[1], bar ? (float) (s.numerator * 100 + s.denominator) / 10000 : (float) (at0->getPpqPosition().orFallback (0) / 1000), n); return;
        }
        if (is ("objKeyProbe")) { if (b.getNumChannels() > 2) b.copyFrom (1, 0, b, 2, 0, n); return; }
        switch (what.id[0]) { case '4': eq (ch, n); break; case 'r': verb (ch, n); break; case 'c': chorus (ch, n); break; case 'd': delay (ch, n); break; case 'l': filter (ch, n); break; case 'p': if (what.id[1] == 'h') phaser (ch, n); break; default: break; }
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
