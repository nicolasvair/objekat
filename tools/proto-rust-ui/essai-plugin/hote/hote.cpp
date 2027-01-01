// L'hôte : le minimum de JUCE derrière une interface C. Tout s'appelle depuis le fil principal.
#include <juce_audio_processors/juce_audio_processors.h>

#if JUCE_LINUX || JUCE_BSD
namespace juce::detail { bool dispatchNextMessageOnSystemQueue (bool returnIfNoPendingMessages); }
#endif

#if JUCE_WINDOWS
 #define HOTE extern "C" __declspec (dllexport)
#else
 #define HOTE extern "C" __attribute__ ((visibility ("default")))
#endif

using namespace juce;

namespace
{
struct Window : DocumentWindow
{
    std::function<void()> closed;
    explicit Window (const String& name) : DocumentWindow (name, Colours::black, DocumentWindow::closeButton)
    {
        setUsingNativeTitleBar (true);
    }
    void closeButtonPressed() override { if (closed) closed(); }
};

/// L'éditeur posé dans la fenêtre d'un autre : il suit sa taille.
struct Frame : Component
{
    AudioProcessorEditor* editor;
    explicit Frame (AudioProcessorEditor* e) : editor (e)
    {
        addAndMakeVisible (e);
        setSize (e->getWidth(), e->getHeight());
    }
    void childBoundsChanged (Component*) override { setSize (editor->getWidth(), editor->getHeight()); }
};

struct Plugin
{
    std::unique_ptr<AudioPluginInstance> instance;
    std::unique_ptr<AudioProcessorEditor> editor;
    std::unique_ptr<Window> window;
    std::unique_ptr<Frame> frame;
    bool crossed = false;

    void hide()
    {
        if (window) window->clearContentComponent();
        window.reset();
        frame.reset();
        editor.reset();
    }
    ~Plugin() { hide(); }
};

std::unique_ptr<AudioPluginFormatManager> formats;

void say (const String& s, char* out, int size) { if (out != nullptr && size > 0) s.copyToUTF8 (out, (size_t) size); }
}

HOTE void hote_start()
{
    initialiseJuce_GUI();
    formats = std::make_unique<AudioPluginFormatManager>();
    addDefaultFormatsToManager (*formats);
}

HOTE void hote_stop()
{
    formats.reset();
    shutdownJuce_GUI();
}

/// Mac et Windows : JUCE est servi par la boucle du système, que winit fait déjà tourner. Linux : à nous de le servir.
HOTE void hote_pump()
{
   #if JUCE_LINUX || JUCE_BSD
    for (int i = 0; i < 200 && juce::detail::dispatchNextMessageOnSystemQueue (true); ++i) {}
   #endif
}

/// `file` : un .vst3, un .component, ou un identifiant d'AudioUnit (« AudioUnit:Effects/aufx,dely,appl »).
HOTE Plugin* hote_open (const char* file, char* message, int size)
{
    const auto path = String::fromUTF8 (file);
    OwnedArray<PluginDescription> found;
    for (auto* f : formats->getFormats())
        if (f->fileMightContainThisPluginType (path))
            f->findAllTypesForFile (found, path);
    if (found.isEmpty()) { say ("aucun plugin reconnu", message, size); return nullptr; }

    String error;
    auto p = std::make_unique<Plugin>();
    p->instance = formats->createPluginInstance (*found[0], 48000.0, 512, error);
    if (p->instance == nullptr) { say (error, message, size); return nullptr; }
    p->instance->prepareToPlay (48000.0, 512);
    say (p->instance->getName() + " (" + found[0]->pluginFormatName + ")", message, size);
    return p.release();
}

HOTE void hote_close (Plugin* p) { delete p; }

/// `parent` nul : une fenêtre à part. Sinon l'éditeur devient une vue de cette fenêtre (NSView*, HWND, Window X11).
HOTE int hote_show (Plugin* p, void* parent)
{
    p->hide();
    p->crossed = false;
    p->editor.reset (p->instance->hasEditor() ? p->instance->createEditorIfNeeded()
                                              : new GenericAudioProcessorEditor (*p->instance));
    if (p->editor == nullptr) return 0;
    if (parent != nullptr)
    {
        p->frame = std::make_unique<Frame> (p->editor.get());
        p->frame->addToDesktop (0, parent);
        p->frame->setVisible (true);
        return p->frame->getPeer() != nullptr;
    }
    p->window = std::make_unique<Window> (p->instance->getName());
    p->window->setContentNonOwned (p->editor.get(), true);
    p->window->setResizable (p->editor->isResizable(), false);
    // La croix est lue par la boucle egui : fermer ici détruirait la fenêtre pendant son propre appel.
    p->window->closed = [p] { p->crossed = true; };
    p->window->setTopLeftPosition (120, 160);
    p->window->setVisible (true);
    p->window->toFront (true);
    return 1;
}

HOTE void hote_hide (Plugin* p) { p->hide(); }
HOTE int hote_crossed (const Plugin* p) { return p->crossed; }

/// 0 : rien. 1 : l'éditeur existe. 2 : sa fenêtre native existe. 3 : elle est à l'écran.
HOTE int hote_state (const Plugin* p)
{
    if (p->editor == nullptr) return 0;
    auto* peer = p->editor->getPeer();
    return peer == nullptr ? 1 : (p->editor->isShowing() ? 3 : 2);
}

/// Coin et taille de l'éditeur incrusté, en points depuis le coin haut gauche du contenu de la fenêtre.
HOTE void hote_place (Plugin* p, int x, int y) { if (p->frame) p->frame->setTopLeftPosition (x, y); }
HOTE void hote_size (const Plugin* p, int* w, int* h)
{
    *w = p->editor ? p->editor->getWidth() : 0;
    *h = p->editor ? p->editor->getHeight() : 0;
}
HOTE void hote_resize (Plugin* p, int w, int h) { if (p->editor) p->editor->setSize (w, h); }

HOTE float hote_get (const Plugin* p) { auto& a = p->instance->getParameters(); return a.isEmpty() ? 0.0f : a[0]->getValue(); }
HOTE void hote_set (Plugin* p, float v) { auto& a = p->instance->getParameters(); if (! a.isEmpty()) a[0]->setValueNotifyingHost (v); }
