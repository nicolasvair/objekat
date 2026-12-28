//
//  OBJWindowFadePlugin.h
//  objekat
//
//  Enveloppe « fenêtre + fade » de groupe, posée en DERNIER dans la plugin-list
//  du FolderTrack submix d'un groupe (après l'ObjGain de bus).
//
//  Modèle folder : un groupe est un FolderTrack SANS bornes temporelles ; ses
//  enfants jouent toute leur étendue. Ce plugin restitue le « fenêtrage » que
//  l'ancien ContainerClip offrait gratuitement :
//   - coupe la sortie du bus hors de [windowStart, windowEnd] (bornes du groupe),
//   - applique fadeIn au bord gauche et fadeOut au bord droit.
//  Non-destructif (ré-élargir les bornes révèle l'audio à nouveau) et POST-bus
//  (le fade inclut les returns/reverb du groupe). Le temps d'edit absolu de
//  chaque bloc vient de PluginRenderContext::editTime.
//
//  Paramètres pilotés par le modèle Swift (pas de knobs utilisateur), donc pas
//  d'AutomatableParameter : on les recalcule depuis le modèle à chaque
//  create/move/resize/fade et au chargement de projet.
//

#pragma once

#include <tracktion_engine/tracktion_engine.h>
#include "OBJListeningHold.h"

namespace tracktion { inline namespace engine {

//==============================================================================
class ObjWindowFadePlugin  : public Plugin
{
public:
    ObjWindowFadePlugin (PluginCreationInfo info)
        : Plugin (info)
    {
        auto um = getUndoManager();
        windowStart.referTo (state, juce::Identifier ("winStart"), um, 0.0);
        windowEnd.referTo   (state, juce::Identifier ("winEnd"),   um, 0.0);
        fadeIn.referTo      (state, juce::Identifier ("fadeIn"),   um, 0.0);
        fadeOut.referTo     (state, juce::Identifier ("fadeOut"),  um, 0.0);
        fadeInCurve.referTo (state, juce::Identifier ("fadeInCv"), um, 0);
        fadeOutCurve.referTo(state, juce::Identifier ("fadeOutCv"),um, 0);
        // Le PLI par défaut est PLEIN : un état qui porte une forme sans dire de combien vient
        // de la première version de la fonctionnalité, où la forme était tout ou rien — et c'est
        // à plein pli qu'il a été entendu. Sur un plugin neuf la forme vaut `linear`, donc ce 1
        // ne courbe rien.
        fadeInAmount.referTo (state, juce::Identifier ("fadeInAmt"), um, 1.0f);
        fadeOutAmount.referTo(state, juce::Identifier ("fadeOutAmt"),um, 1.0f);
        // NO undo manager: a listening state of the session (the solo of an aux), never an edit.
        // In the tree all the same, so that a render on a COPY of the Edit hears it too.
        dryGate.referTo      (state, juce::Identifier ("dryGate"),   nullptr, false);
    }

    ~ObjWindowFadePlugin() override                         { notifyListenersOfDeletion(); }

    using Ptr = juce::ReferenceCountedObjectPtr<ObjWindowFadePlugin>;

    static const char* getPluginName()                      { return NEEDS_TRANS("Group Window"); }
    static const char* xmlTypeName;

    static juce::ValueTree create()
    {
        juce::ValueTree v (IDs::PLUGIN);
        v.setProperty (IDs::type, xmlTypeName, nullptr);
        return v;
    }

    //==============================================================================
    /// La FAMILLE d'un fondu : de quel côté il quitte la droite. De COMBIEN il la quitte est à
    /// part (`fadeInAmount` / `fadeOutAmount`), et les deux ensemble font une forme. Codes miroir
    /// de `FadeShape.engineCode` côté Swift — figés une fois pour toutes : ils s'écrivent dans
    /// l'état du plugin, donc dans les projets enregistrés.
    enum Curve { linear = 0, convex = 1, concave = 2, sCurve = 3, sCurveInverse = 4 };

    /// Le pli au BOUT de la course, en exposant. Miroir de `FadeCurve.maxExponent` côté Swift.
    static constexpr float maxExponent = 8.0f;

    /// L'exposant que vaut un pli `amount` (0…1) : 1 (la droite) … `maxExponent`. Géométrique et
    /// non proportionnel — c'est ce que l'œil et l'oreille lisent comme une progression régulière.
    /// À calculer UNE fois par bloc, jamais par échantillon (@see applyToBuffer).
    static inline float bendExponent (float amount) noexcept
    {
        return std::pow (maxExponent, juce::jlimit (0.0f, 1.0f, amount));
    }

    /// Le gain (0…1) à une PROGRESSION `a` (0 = silence, 1 = plein niveau), pour un pli donné en
    /// EXPOSANT `p` ≥ 1 (1 = la droite, et plus il est grand plus c'est courbé). Un fondu sortant
    /// lit la même famille à l'envers, si bien qu'« bombé » désigne la courbe au-dessus de la
    /// diagonale des deux côtés. Miroir de `FadeShape.gain(_:exponent:)` côté Swift.
    ///
    /// Formes closes, jamais de points : une courbe s'évalue par échantillon. Une PUISSANCE plutôt
    /// que le quart de sinusoïde du début : `a^p` est toute une famille là où la sinusoïde était
    /// une forme unique, si bien que le pli a où aller — le pli de la sinusoïde tient maintenant
    /// dans le premier tiers de la course, et le reste de la course continue de courber. Elle
    /// garde ce qui faisait préférer la sinusoïde au logarithme : elle atteint exactement 0 et 1 à
    /// ses bords, sans borne arbitraire du côté du silence. Et `a^p` / `a^(1/p)` sont des reflets
    /// exacts l'un de l'autre dans la diagonale, ce que la paire de sinusoïdes n'était pas.
    ///
    /// Les deux S sont la « gain function » classique : la même puissance sur chaque moitié, la
    /// seconde retournée. Continue et C¹ au milieu (les deux moitiés y ont la pente `p`), ce qui
    /// évite l'angle à mi-course.
    static inline float curveGain (int curve, float p, float a) noexcept
    {
        a = juce::jlimit (0.0f, 1.0f, a);
        if (curve == linear || p <= 1.0f) return a;
        // Les deux familles qui COMMENCENT par se retenir prennent l'exposant tel quel ; les deux
        // autres prennent son inverse — c'est ce qui fait des paires des reflets exacts.
        const bool  hollow = (curve == concave || curve == sCurve);
        const float e = hollow ? p : 1.0f / p;
        if (curve == convex || curve == concave)
            return std::pow (a, e);
        return a < 0.5f ? 0.5f * std::pow (2.0f * a, e)
                        : 1.0f - 0.5f * std::pow (2.0f - 2.0f * a, e);
    }

    /// Fenêtre = bornes du groupe (secondes edit) + durées de fade (secondes).
    void setWindow (double startSecs, double endSecs, double fadeInSecs, double fadeOutSecs)
    {
        setIfChanged (windowStart, startSecs);
        setIfChanged (windowEnd,   juce::jmax (startSecs, endSecs));
        setIfChanged (fadeIn,      juce::jmax (0.0, fadeInSecs));
        setIfChanged (fadeOut,     juce::jmax (0.0, fadeOutSecs));
    }

    /// Les LONGUEURS seules, la fenêtre laissée intacte : l'aperçu d'un fondu pendant qu'une main
    /// le tire (@see previewFadesIn:out:forID:). Le geste ne touche pas encore au modèle, donc
    /// les bornes n'ont pas bougé — les reposer ici demanderait de les relire sur le clip pour
    /// rien, à chaque image.
    void setFades (double fadeInSecs, double fadeOutSecs)
    {
        setIfChanged (fadeIn,  juce::jmax (0.0, fadeInSecs));
        setIfChanged (fadeOut, juce::jmax (0.0, fadeOutSecs));
    }

    /// Les FORMES, posées à part des longueurs : tous les sites qui déplacent ou redimensionnent
    /// un objet reposent la fenêtre (@see setWindowForKey:), et n'ont rien à dire de la forme —
    /// la laisser à `setWindow` l'aurait remise à zéro à chaque geste.
    /// `amountIn` / `amountOut` (0…1) disent de COMBIEN, la forme disant de quel côté.
    void setCurves (int curveIn, float amountIn, int curveOut, float amountOut)
    {
        setIfChanged (fadeInCurve,   curveIn);
        setIfChanged (fadeOutCurve,  curveOut);
        setIfChanged (fadeInAmount,  juce::jlimit (0.0f, 1.0f, amountIn));
        setIfChanged (fadeOutAmount, juce::jlimit (0.0f, 1.0f, amountOut));
    }

    /// Writes a property only when its value CHANGES — the rule `setDryGated` already follows.
    /// A `CachedValue` still on its default writes the tree even for an equal value, and every
    /// write runs the parents' listeners, `Plugin::changed()` and the Edit's mirrored-plugin
    /// timer (a linear search): at load, 8 writes per object (audit perf 2026-11-16, item 5).
    template <typename T, typename V>
    static void setIfChanged (juce::CachedValue<T>& value, V newValue)
    {
        if (value.get() != static_cast<T> (newValue)) value = static_cast<T> (newValue);
    }

    /// THE DRY GATE — "only what this object SENDS is heard" (the solo of an aux it feeds, @see
    /// EditViewModel+Audibility, `wetOnlySenders`). It cuts the object's DIRECT output, here at the
    /// tail of its chain, and nothing upstream: the object's fader stays open, so a send keeps
    /// tapping it. Two consequences the engine owns (-applySendPositionsForKey:): a post-fader send
    /// of a gated object is laid BEFORE this plugin (after the fader) and lays the envelope on its
    /// copy itself, as a post-fader send that carries plugins always does — otherwise it would tap
    /// the silence this gate makes. And the gate is applied in `applyToBuffer` ONLY, never in
    /// `applyEnvelope`, which is the envelope a send reads for its copy.
    /// A mute was not an option: muting the object's track kills its sends, and a -96 dB fader is
    /// upstream of a post-fader tap. Smoothed over `dryGateRampSeconds` (the fader's own cut ramp).
    void setDryGated (bool g)                               { if (dryGate.get() != g) dryGate = g; }
    bool isDryGated() const                                 { return dryGate.get(); }

    static constexpr double dryGateRampSeconds = 0.005;

    //==============================================================================
    juce::String getName() const override                   { return TRANS("Group Window"); }
    juce::String getPluginType() override                   { return xmlTypeName; }
    juce::String getShortName (int) override                { return "Window"; }
    juce::String getSelectableDescription() override        { return getName(); }
    bool shouldMeasureCpuUsage() const noexcept final       { return false; }

    int getNumOutputChannelsGivenInputs (int numInputs) override
    {
        // Relevé au passage (comme ObjGain) : combien de canaux arrivent RÉELLEMENT ici. Ce plugin
        // déclare au moins 2 canaux en sortie : sur un signal mono il élargit 1 -> 2 et doit
        // recopier lui-même le gauche à droite (voir applyToBuffer) — personne en aval ne devine
        // plus « le fichier est mono » (2026-11-27).
        inputWasMono.store (numInputs == 1);
        return juce::jmax (2, numInputs);
    }

    // Un bus audio de chaque côté, sans exigence de nombre de canaux : comme VCA,
    // LevelMeter ou AuxSend. Pur virtuel depuis tracktion 3.5.
    BusLayout getBusses() const override                            { return BusLayout::singlePassThrough(); }

    // The rate the object's window is counted in SAMPLES at, the clip's own rule (@see applyToBuffer).
    // Atomic: `initialise` runs on the thread that prepares the graph, `applyToBuffer` on the audio one.
    void initialise (const PluginInitialisationInfo& info) override
    {
        if (info.sampleRate > 0.0)
            renderSampleRate.store (info.sampleRate);
        dryLevel.reset (info.sampleRate > 0.0 ? info.sampleRate : 44100.0, dryGateRampSeconds);
        dryLevel.setCurrentAndTargetValue (dryGate.get() ? 0.0f : 1.0f);
    }
    void deinitialise() override {}

    void applyToBuffer (const PluginRenderContext& fc) override
    {
        SCOPED_REALTIME_CHECK

        if (fc.destBuffer == nullptr)
            return;

        // Élargissement 1 -> 2 : le canal droit est vide, on y recopie le gauche AVANT l'enveloppe
        // (jamais dans applyEnvelope, que l'envoi appelle sur sa propre copie déjà stéréo).
        if (inputWasMono.load() && isEnabled() && fc.destBuffer->getNumChannels() > 1)
            fc.destBuffer->copyFrom (1, fc.bufferStartSample, *fc.destBuffer, 0, fc.bufferStartSample,
                                     fc.bufferNumSamples);

        // STOPPED on the head of an object whose chain has latency: the time given to the plugins is set
        // back by that latency, hence before the window although the playhead is inside (what is upstream
        // is already gated on the playhead). It reads the window's edge, or a live input played through a
        // group (engine patch 0059) would be silent over that stretch.
        auto editTime = fc.editTime;
        const double from = shape().start;

        if (! fc.isPlaying && ! fc.isRendering && editTime.getStart().inSeconds() < from)
            editTime = TimeRange (TimePosition::fromSeconds (from), editTime.getLength());

        applyEnvelope (*fc.destBuffer, fc.bufferStartSample, fc.bufferNumSamples, editTime);
        applyDryGate  (*fc.destBuffer, fc.bufferStartSample, fc.bufferNumSamples);
    }

    /// The window and the fades, applied to `buffer[start … start + n)` whose first sample sits at the
    /// start of `editTime`. EXACTLY what `applyToBuffer` has always done, lifted out so that a SEND
    /// that taps its sender before the fader can follow the sender's fades and window on its COPY of
    /// the signal (ObjBridgeSendPlugin::setEnvelopeSource, docs/plan_sends_rework.md §D.1.A.g): the
    /// same function, the same rounding of the window in samples, the same curves — one envelope, two
    /// readers. Pass-through when the plugin is bypassed or the window is not defined yet.
    void applyEnvelope (juce::AudioBuffer<float>& buffer, int startSample, int n, TimeRange editTime) const
    {
        if (! isEnabled())
            return;

        if (n <= 0)
            return;

        const Shape s = shape();
        const double ws = s.start, we = s.end;

        // Fenêtre non définie / dégénérée → pass-through (jamais de silence accidentel
        // avant que updateGroupWindow: n'ait posé les vraies bornes).
        if (we <= ws)
            return;

        const double blockStart = editTime.getStart().inSeconds();
        const double blockEnd   = editTime.getEnd().inSeconds();

        // THE WINDOW COUNTS IN SAMPLES, THE WAY THE CLIP DOES. The clip (Tracktion) cuts on a ROUNDED
        // sample index — `toSamples` is `t*sr + 0.5` truncated, and `zeroSamplesOutsideClipRange`
        // rounds too. The window used to compare CONTINUOUS times sample by sample, so at a cut
        // whose position in samples has a fractional part in (0 ; 0.5) the sample floor(c·sr) was
        // dropped by the left clip (its range ends at round(c·sr)) AND killed by the right
        // object's window (t_k < c): one sample at zero, on about half of all cuts. One rule now,
        // read from the same function: a sample k is inside iff toSamples(ws) <= k < toSamples(we).
        // The fades keep reading `t` — a length is a duration, not a boundary.
        const double sr = renderSampleRate.load();
        const auto sIn  = toSamples (TimePosition::fromSeconds (ws), sr);
        const auto sOut = toSamples (TimePosition::fromSeconds (we), sr);
        const auto k0   = toSamples (TimePosition::fromSeconds (blockStart), sr);

        // Bloc entièrement hors fenêtre → silence rapide.
        if (k0 + n <= sIn || k0 >= sOut)
        {
            buffer.clear (startSample, n);
            return;
        }

        const double dt = (blockEnd - blockStart) / juce::jmax (1, n);
        const int numChans = buffer.getNumChannels();

        // Les deux exposants UNE fois par bloc : `std::pow` par échantillon pour une valeur qui ne
        // change pas d'un échantillon à l'autre serait payer la forme au prix du fondu.
        const float pIn  = bendExponent (s.amountIn);
        const float pOut = bendExponent (s.amountOut);

        for (int i = 0; i < n; ++i)
        {
            const auto k = k0 + i;
            float g = 0.0f;
            if (k >= sIn && k < sOut)
            {
                // `t` clamped INTO the window: a sample the rounding keeps inside can sit a
                // fraction of a sample outside [ws, we) in continuous time, and must not be zeroed
                // there (that is the hole this exists to close) — it reads the fade's edge value.
                const double t = juce::jlimit (ws, we, blockStart + i * dt);
                g = envelopeGain (t, s, pIn, pOut);
            }
            if (g == 1.0f) continue;
            for (int c = 0; c < numChans; ++c)
                buffer.getWritePointer (c, startSample)[i] *= g;
        }
    }

    void restorePluginStateFromValueTree (const juce::ValueTree& v) override
    {
        copyPropertiesToCachedValues (v, windowStart, windowEnd, fadeIn, fadeOut,
                                      fadeInCurve, fadeOutCurve, fadeInAmount, fadeOutAmount);
    }

    //==============================================================================
    juce::CachedValue<double> windowStart, windowEnd, fadeIn, fadeOut;
    juce::CachedValue<int>    fadeInCurve, fadeOutCurve;
    juce::CachedValue<float>  fadeInAmount, fadeOutAmount;
    juce::CachedValue<bool>   dryGate;

    /// What the plugin plays: the tree's values, or, while the listening is held, those it had when the hold began.
    struct Shape
    {
        double start = 0, end = 0, in = 0, out = 0;
        int    curveIn = 0, curveOut = 0;
        float  amountIn = 0, amountOut = 0;
        bool   dryGated = false;
    };

    /// Main thread, BEFORE `objListeningIsHeld` goes up: the shape to go on playing. @see OBJListeningHold.h
    void rememberShape()                                    { remembered = treeShape(); }

private:
    Shape remembered;

    Shape treeShape() const
    {
        return { windowStart, windowEnd, fadeIn, fadeOut, fadeInCurve, fadeOutCurve, fadeInAmount, fadeOutAmount, dryGate };
    }

    Shape shape() const                                     { return objListeningIsHeld.load (std::memory_order_acquire) ? remembered : treeShape(); }

    std::atomic<bool> inputWasMono { false };   // relevé par getNumOutputChannelsGivenInputs (graphe)
    std::atomic<double> renderSampleRate { 44100.0 };
    juce::SmoothedValue<float> dryLevel { 1.0f };   // audio thread only (initialise / applyToBuffer)

    /// The dry gate on the DIRECT path (@see setDryGated). Pass-through, at no cost, while open.
    void applyDryGate (juce::AudioBuffer<float>& buffer, int startSample, int n)
    {
        if (n <= 0)
            return;

        dryLevel.setTargetValue (shape().dryGated ? 0.0f : 1.0f);

        if (! dryLevel.isSmoothing())
        {
            if (dryLevel.getTargetValue() == 0.0f)
                buffer.clear (startSample, n);
            return;
        }

        const int numChans = buffer.getNumChannels();
        for (int i = 0; i < n; ++i)
        {
            const float g = dryLevel.getNextValue();
            for (int c = 0; c < numChans; ++c)
                buffer.getWritePointer (c, startSample)[i] *= g;
        }
    }

    float envelopeGain (double t, const Shape& s, float pIn, float pOut) const
    {
        float g = 1.0f;
        const double ws = s.start, we = s.end, fi = s.in, fo = s.out;
        // `a` est la PROGRESSION du fondu, 0 = silence et 1 = plein niveau, des deux côtés : le
        // fondu sortant lit le temps qui lui RESTE. Une seule famille de formules pour les deux
        // bords, et « bombé » veut dire la même chose sur l'un comme sur l'autre.
        if (fi > 0.0 && t < ws + fi)   g *= curveGain (s.curveIn,  pIn,  (float) ((t - ws) / fi));
        if (fo > 0.0 && t > we - fo)   g *= curveGain (s.curveOut, pOut, (float) ((we - t) / fo));
        return juce::jlimit (0.0f, 1.0f, g);
    }

    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR (ObjWindowFadePlugin)
};

inline const char* ObjWindowFadePlugin::xmlTypeName = "objWindowFade";

}} // namespace tracktion { inline namespace engine }
