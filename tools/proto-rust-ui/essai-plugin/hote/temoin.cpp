// Le plugin témoin : un réglage et un champ de texte, de quoi vérifier la souris, le clavier et l'aller-retour.
#include <juce_audio_processors/juce_audio_processors.h>

struct Temoin : juce::AudioProcessor
{
    juce::AudioParameterFloat* gain;
    Temoin() { addParameter (gain = new juce::AudioParameterFloat ({ "gain", 1 }, "Gain", 0.0f, 1.0f, 0.5f)); }

    const juce::String getName() const override { return "Temoin"; }
    void prepareToPlay (double, int) override {}
    void releaseResources() override {}
    void processBlock (juce::AudioBuffer<float>& b, juce::MidiBuffer&) override { b.applyGain (gain->get()); }
    double getTailLengthSeconds() const override { return 0; }
    bool acceptsMidi() const override { return false; }
    bool producesMidi() const override { return false; }
    int getNumPrograms() override { return 1; }
    int getCurrentProgram() override { return 0; }
    void setCurrentProgram (int) override {}
    const juce::String getProgramName (int) override { return {}; }
    void changeProgramName (int, const juce::String&) override {}
    void getStateInformation (juce::MemoryBlock&) override {}
    void setStateInformation (const void*, int) override {}
    bool hasEditor() const override { return true; }
    juce::AudioProcessorEditor* createEditor() override;
};

struct Editeur : juce::AudioProcessorEditor, private juce::Timer
{
    Temoin& p;
    juce::Slider slider;
    juce::TextEditor text;
    juce::SliderParameterAttachment link { *p.gain, slider };
    int ticks = 0;

    explicit Editeur (Temoin& t) : AudioProcessorEditor (t), p (t)
    {
        addAndMakeVisible (slider);
        addAndMakeVisible (text);
        text.setTextToShowWhenEmpty ("Taper ici", juce::Colours::grey);
        setResizable (true, true);
        setResizeLimits (240, 140, 1200, 900);
        setSize (420, 220);
        startTimerHz (30);
    }
    void timerCallback() override { ++ticks; repaint(); }
    void resized() override
    {
        auto r = getLocalBounds().reduced (16).withTrimmedTop (40);
        slider.setBounds (r.removeFromTop (40));
        r.removeFromTop (10);
        text.setBounds (r.removeFromTop (28));
    }
    void paint (juce::Graphics& g) override
    {
        g.fillAll (juce::Colour (0xff1d3b53));
        g.setColour (juce::Colours::white);
        g.setFont (18.0f);
        g.drawText ("Plugin temoin", 16, 12, 200, 24, juce::Justification::left);
        // Une aiguille qui tourne : elle s'arrête si la boucle d'événements de JUCE n'est plus servie.
        const auto c = juce::Point<float> ((float) getWidth() - 30.0f, 26.0f);
        g.drawLine ({ c, c.getPointOnCircumference (14.0f, (float) ticks * 0.1f) }, 3.0f);
    }
};

juce::AudioProcessorEditor* Temoin::createEditor() { return new Editeur (*this); }
juce::AudioProcessor* JUCE_CALLTYPE createPluginFilter() { return new Temoin(); }
