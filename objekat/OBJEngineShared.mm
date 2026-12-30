//
//  OBJEngineShared.mm
//  objekat
//
//  @see OBJEngineShared.h: the plugin catalogue and its scan, the widths a plugin accepts, the native editors' windows, and
//  the small data classes of OBJEngineCore.h. (MRC)
//

#import "OBJEngineCore.h"
#include "OBJEngineShared.h"
#import <AudioUnit/AudioUnit.h>
#include <juce_gui_extra/juce_gui_extra.h>   // NSViewComponent
#include <algorithm>
#include <map>
#include <memory>

// MARK: - The small data classes

@implementation OBJSoundObjectData
@end

@implementation OBJAudioDeviceSnapshot
@end

NSString* const OBJInputCardAwaitedReason = @"the input card locked to the project is not there";
NSString* const OBJInputsOutputIsGroupReason = @"the output is a group of devices (AirPlay, multi-output): the inputs of another card cannot be added to it";
NSString* const OBJInputsInputIsGroupReason = @"this input card is a group of devices: it cannot be used with another output card";
NSString* const OBJInputsSeparateDeviceReason =
    @"the inputs of this device are a separate device (e.g. AirPods): not supported";

NSString* const kOBJPluginCacheKey = @"OBJPluginListXMLCache";

// MARK: - The native editors' windows

// Composant intermédiaire entre l'AudioProcessorEditor du plugin et la DocumentWindow.
// INDISPENSABLE : poser l'éditeur directement comme contenu de la fenêtre fait que
// certains plugins (AU/VST3 qui se redimensionnent de façon ASYNCHRONE après l'ouverture)
// s'étendent sur toute la fenêtre et recouvrent la barre de titre (plus de titre ni de
// bouton fermer ; le titre ne réapparaît qu'au resize manuel, qui force un relayout).
// Le wrapper recale toujours l'éditeur dans son repère local (sous la barre de titre) et
// propage les changements de taille de l'éditeur vers la fenêtre, qui conserve sa barre.
//
// Une BANDE optionnelle sous l'éditeur (la bande Sidechain, une vue SwiftUI fournie par l'app,
// @see -setPluginEditorAccessoryProvider:) : hauteur fixe, largeur de l'éditeur. Le wrapper fait
// alors éditeur + bande ; l'éditeur garde exactement sa taille à lui.
struct OBJEditorHolder : public juce::Component {
    std::unique_ptr<juce::AudioProcessorEditor> editor;
    std::unique_ptr<juce::NSViewComponent> band;
    int bandHeight = 0;

    OBJEditorHolder(juce::AudioProcessorEditor* ed, NSView* accessory) : editor(ed) {
        if (editor) addAndMakeVisible(*editor);
        if (accessory) {
            bandHeight = juce::jmax(1, (int) accessory.frame.size.height);
            band = std::make_unique<juce::NSViewComponent>();
            addAndMakeVisible(*band);
            band->setView(accessory);
        }
        setSize(juce::jmax(8, editor ? editor->getWidth()  : 0),
                juce::jmax(8, (editor ? editor->getHeight() : 0) + bandHeight));
    }
    ~OBJEditorHolder() override {
        // La vue AppKit d'abord : elle peut encore être dans la fenêtre au moment où l'éditeur part.
        if (band) band->setView(nullptr);
    }
    void resized() override {
        auto r = getLocalBounds();
        if (band) band->setBounds(r.removeFromBottom(bandHeight));
        if (editor) editor->setBounds(r);
    }
    void childBoundsChanged(juce::Component* c) override {
        if (c == editor.get())
            setSize(juce::jmax(8, editor->getWidth()),
                    juce::jmax(8, editor->getHeight() + bandHeight));
    }
};

// Fenêtre JUCE autonome pour les éditeurs VST3/AU.
// Gère sa propre destruction : le bouton de fermeture appelle onClose,
// qui supprime le unique_ptr dans _editorWindows.
// Relais clavier des fenêtres d'éditeur : @see -setPluginKeyFallback: (OBJEngineCore.h).
// Global et non par-fenêtre — il n'y a qu'un seul destinataire, la timeline.
static BOOL (^gPluginKeyFallback)(NSEvent*) = nil;
// La bande posée sous un éditeur natif (@see -setPluginEditorAccessoryProvider:). Global comme le
// relais clavier : un seul fournisseur, l'app.
static NSView* (^gPluginEditorAccessoryProvider)(NSString*) = nil;
// La vue posée à DROITE de la barre de titre d'un éditeur natif (le menu des presets, @see
// -setPluginEditorTitleAccessoryProvider:). Même régime : un seul fournisseur, l'app.
static NSView* (^gPluginEditorTitleAccessoryProvider)(NSString*) = nil;
// La vue posée à côté de la croix (le cadenas, @see -setPluginEditorLockViewProvider:). Même régime.
static NSView* (^gPluginEditorLockViewProvider)(NSString*) = nil;
// Où une fenêtre d'éditeur ROUVRE (@see -setPluginEditorPlacementProvider:) et où elle s'est
// fermée (@see -setPluginEditorFrameRecorder:). Même régime : un seul destinataire, l'app.
static BOOL (^gPluginEditorPlacementProvider)(NSString*, NSSize, NSPoint*) = nil;
static void (^gPluginEditorFrameRecorder)(NSString*, NSRect) = nil;

// Les deux moteurs les posent (@see OBJEngineShared.h).
void objSetPluginKeyFallback(BOOL (^b)(NSEvent*)) { auto old = gPluginKeyFallback; gPluginKeyFallback = [b copy]; [old release]; }
void objSetPluginEditorAccessoryProvider(NSView* (^b)(NSString*)) { auto old = gPluginEditorAccessoryProvider; gPluginEditorAccessoryProvider = [b copy]; [old release]; }
void objSetPluginEditorTitleAccessoryProvider(NSView* (^b)(NSString*)) { auto old = gPluginEditorTitleAccessoryProvider; gPluginEditorTitleAccessoryProvider = [b copy]; [old release]; }
void objSetPluginEditorLockViewProvider(NSView* (^b)(NSString*)) { auto old = gPluginEditorLockViewProvider; gPluginEditorLockViewProvider = [b copy]; [old release]; }
void objSetPluginEditorPlacementProvider(BOOL (^b)(NSString*, NSSize, NSPoint*)) { auto old = gPluginEditorPlacementProvider; gPluginEditorPlacementProvider = [b copy]; [old release]; }
void objSetPluginEditorFrameRecorder(void (^b)(NSString*, NSRect)) { auto old = gPluginEditorFrameRecorder; gPluginEditorFrameRecorder = [b copy]; [old release]; }
BOOL objPluginKeyFallback(NSEvent* e) { return gPluginKeyFallback ? gPluginKeyFallback(e) : NO; }
BOOL objPlacePluginEditor(NSString* key, NSSize size, NSPoint* origin) { return gPluginEditorPlacementProvider ? gPluginEditorPlacementProvider(key, size, origin) : NO; }
void objRecordPluginEditorFrame(NSString* key, NSRect frame) { if (gPluginEditorFrameRecorder) gPluginEditorFrameRecorder(key, frame); }

static bool gPluginEditorsUnseen = false;
void objKeepPluginEditorsUnseen() { gPluginEditorsUnseen = true; }

struct OBJPluginEditorWindow : public juce::DocumentWindow {
    std::function<void()> onClose;
    // La clé de CE plugin (l'UUID en chaîne), posée par l'ouvreur juste après la construction :
    // c'est elle que le destructeur rend à l'app avec le cadre où la fenêtre se ferme.
    std::string editorKey;
    juce::Colour accentColour;
    // LookAndFeel dédié à CETTE fenêtre (la barre de titre JUCE ne lit pas la
    // `backgroundColour` du constructeur, elle vient du LookAndFeel actif) — teint la barre de
    // titre avec la couleur d'identité du plugin sans affecter les autres fenêtres/éditeurs.
    std::unique_ptr<juce::LookAndFeel_V4> accentLookAndFeel;

    // Bout de chaîne des répondants. AppKit envoie un keyDown au PREMIER RÉPONDANT ; il ne
    // remonte jusqu'à la fenêtre que si personne en dessous ne l'a voulu. Arriver ici signifie
    // donc exactement une chose : la GUI du plugin a décliné la touche. C'est l'unique façon
    // fiable de distinguer « l'utilisateur tape dans un champ du plugin » de « l'utilisateur
    // veut un raccourci de la timeline » — aucune inspection du plugin ne le dirait, sa vue
    // étant opaque (@see isPluginEditorWindowKey). Les hôtes du marché ne font pas autrement.
    bool keyPressed (const juce::KeyPress&) override {
        if (!gPluginKeyFallback) return false;
        // JUCE ne transporte pas le NSEvent d'origine, mais on est appelé SYNCHRONEMENT depuis
        // le `keyDown:` qui l'a produit : c'est l'événement courant de l'application.
        NSEvent* e = [NSApp currentEvent];
        if (!e || e.type != NSEventTypeKeyDown) return false;
        return gPluginKeyFallback(e) ? true : false;
    }

    // Le menu des presets, à droite de la barre de titre (dessinée par JUCE : c'est un enfant de
    // la fenêtre, recalé à chaque `resized`). La largeur est celle que la vue a demandée.
    std::unique_ptr<juce::NSViewComponent> titleAccessory;
    int titleAccessoryWidth = 0;

    // Le cadenas, juste à côté de la croix.
    std::unique_ptr<juce::NSViewComponent> lockAccessory;
    juce::Point<int> lockAccessorySize;

    void setLockView(NSView* view) {
        if (!view) return;
        lockAccessorySize = { (int) view.frame.size.width, (int) view.frame.size.height };
        lockAccessory = std::make_unique<juce::NSViewComponent>();
        Component::addAndMakeVisible(*lockAccessory);
        lockAccessory->setView(view);
        resized();
    }

    void resized() override {
        juce::DocumentWindow::resized();
        auto bar = getTitleBarArea();
        if (lockAccessory) {
            auto* close = getCloseButton();
            const int h = juce::jmin(bar.getHeight(), lockAccessorySize.y);
            lockAccessory->setBounds(close ? close->getRight() : bar.getX() + 4,
                                     bar.getY() + (bar.getHeight() - h) / 2, lockAccessorySize.x, h);
        }
        if (!titleAccessory) return;
        const int h = juce::jmin(bar.getHeight() - 2, 22);
        const int w = juce::jmin(titleAccessoryWidth, juce::jmax(0, bar.getWidth() / 2 - 8));
        titleAccessory->setBounds(bar.getRight() - w - 6, bar.getY() + (bar.getHeight() - h) / 2, w, h);
        titleAccessory->setVisible(w >= 60);
    }

    OBJPluginEditorWindow(const juce::String& name,
                          juce::AudioProcessorEditor* editor,
                          NSView* accessory,
                          NSView* titleView,
                          std::function<void()> closeCb,
                          bool floating,
                          juce::Colour accent)
        : juce::DocumentWindow(name,
                               juce::Colours::darkgrey,
                               juce::DocumentWindow::closeButton,
                               true),
          onClose(std::move(closeCb)),
          accentColour(accent)
    {
        accentLookAndFeel = std::make_unique<juce::LookAndFeel_V4>(juce::LookAndFeel_V4::getDarkColourScheme());
        accentLookAndFeel->getCurrentColourScheme().setUIColour(
            juce::LookAndFeel_V4::ColourScheme::widgetBackground, accentColour.darker(0.45f));
        setLookAndFeel(accentLookAndFeel.get());

        const bool resizable = editor->isResizable();
        // La fenêtre possède le wrapper (qui possède l'éditeur) ; resizeToFit=true pour
        // que les redimensionnements asynchrones du plugin remontent à la fenêtre.
        setContentOwned(new OBJEditorHolder(editor, accessory), true);
        if (titleView) {
            titleAccessoryWidth = juce::jmax(60, (int) titleView.frame.size.width);
            titleAccessory = std::make_unique<juce::NSViewComponent>();
            Component::addAndMakeVisible(*titleAccessory);
            titleAccessory->setView(titleView);
        }
        setResizable(resizable, false);
        centreWithSize(juce::jmax(400, getWidth()),
                       juce::jmax(200, getHeight()));
        setVisible(!gPluginEditorsUnseen);
        // Premier plan par défaut, mais pas inconditionnel : l'explorateur de plugins doit
        // pouvoir passer devant (cf. setPluginEditorsFloating:).
        setAlwaysOnTop(floating);
    }

    ~OBJPluginEditorWindow() override {
        // Le cadre où la fenêtre PART, rendu à l'app pour qu'elle rouvre au même endroit. Ici et
        // non dans le callback de fermeture : une fenêtre s'en va aussi sans lui (un plugin
        // retiré, un onglet quitté, l'effacement direct de `_editorWindows`), et c'est le
        // destructeur que tous ces chemins ont en commun. Le pair natif existe encore à ce stade
        // (le corps du destructeur dérivé tourne AVANT celui de Component).
        if (gPluginEditorFrameRecorder && !editorKey.empty()) {
            if (auto* peer = getPeer()) {
                NSView* view = (__bridge NSView*) peer->getNativeHandle();
                NSWindow* nsw = view.window;
                if (nsw) gPluginEditorFrameRecorder([NSString stringWithUTF8String:editorKey.c_str()], nsw.frame);
            }
        }
        if (titleAccessory) titleAccessory->setView(nullptr);
        if (lockAccessory) lockAccessory->setView(nullptr);
        // Le LookAndFeel dédié se détruit avant le sous-objet Component (ordre C++ : membres
        // avant bases) — le détacher ici évite que Component ne garde un pointeur pendouillant
        // pendant sa propre destruction.
        setLookAndFeel(nullptr);
    }

    // paintOverChildren (pas paint) : l'UI du plugin est un enfant qui se peint PAR-DESSUS le
    // paint() de la fenêtre, quel que soit l'ordre du code — un liseret dessiné dans paint() se
    // retrouve donc recouvert partout où le contenu touche les bords. paintOverChildren est le
    // point d'accroche JUCE prévu pour dessiner par-dessus les enfants une fois peints.
    void paintOverChildren(juce::Graphics& g) override {
        // Cadre fin reprenant la couleur d'identité, tout autour de la fenêtre — même repère
        // visuel que le halo/bordure de la carte dans le synoptique (@see SynopticView).
        g.setColour(accentColour);
        g.drawRect(getLocalBounds(), 2);
    }

    void closeButtonPressed() override {
        if (onClose) onClose();
    }
};

// La fenêtre d'un éditeur natif, posée à l'écran (@see OBJEngineShared.h : les deux moteurs s'en servent).
juce::DocumentWindow* objMakePluginEditorWindow(const std::string& key, const juce::String& title, juce::AudioProcessorEditor* editor,
                                                bool isARA, bool floating, NSInteger colorHex,
                                                const std::vector<juce::Component*>& open, std::function<void()> onClose) {
    NSString* nsKey = [NSString stringWithUTF8String:key.c_str()];
    juce::Colour accent((juce::uint8)((colorHex >> 16) & 0xFF),
                        (juce::uint8)((colorHex >> 8) & 0xFF),
                        (juce::uint8)(colorHex & 0xFF));
    // La bande Sidechain (ou rien) : demandée MAINTENANT, l'instance étant chargée.
    NSView* accessory = gPluginEditorAccessoryProvider ? gPluginEditorAccessoryProvider(nsKey) : nil;
    // Le menu des presets (pas pour une source ARA : Melodyne n'est pas un réglage qu'on range).
    NSView* titleView = (!isARA && gPluginEditorTitleAccessoryProvider)
        ? gPluginEditorTitleAccessoryProvider(nsKey) : nil;
    auto* win = new OBJPluginEditorWindow(title, editor, accessory, titleView, std::move(onClose), floating, accent);
    win->editorKey = key;
    if (gPluginEditorLockViewProvider) win->setLockView(gPluginEditorLockViewProvider(nsKey));
    // Une fenêtre qui a déjà été ouverte rouvre OÙ ELLE ÉTAIT, sur le même écran (l'app rend un
    // cadre ramené dans une zone visible, et dit non pendant la pose d'une mosaïque : c'est elle
    // qui place alors, @see EditorTiling). Placée tout de suite, dans le tour de boucle qui la
    // crée : rien n'est encore peint à l'ancien endroit.
    bool placedFromMemory = false;
    if (gPluginEditorPlacementProvider) {
        if (auto* peer = win->getPeer()) {
            NSView* view = (__bridge NSView*) peer->getNativeHandle();
            NSWindow* nsw = view.window;
            NSPoint origin = NSZeroPoint;
            if (nsw && gPluginEditorPlacementProvider(nsKey, nsw.frame.size, &origin)) {
                [nsw setFrameOrigin:origin];
                placedFromMemory = true;
            }
        }
    }
    // Sinon, chaque fenêtre naît CENTRÉE : plusieurs éditeurs ouverts d'un coup (sélection multiple)
    // s'empileraient au même endroit. Celle qui tomberait pile sur une autre déjà ouverte (même
    // coin ou même centre) descend en cascade jusqu'à montrer sa propre barre de titre.
    if (!placedFromMemory) {
        auto overlaps = [&open](const juce::Rectangle<int>& r) {
            for (auto* w : open) {
                auto o = w->getBounds();
                if (o.getTopLeft().getDistanceFrom(r.getTopLeft()) < 2
                    || o.getCentre().getDistanceFrom(r.getCentre()) < 2) return true;
            }
            return false;
        };
        auto b = win->getBounds();
        for (int i = 0; i < 64 && overlaps(b); ++i) b.translate(24, 24);
        if (b != win->getBounds()) win->setBounds(b);
    }
    return win;
}

NSDictionary* objPluginEditorLayout(juce::DocumentWindow& window) {
    auto* win = dynamic_cast<OBJPluginEditorWindow*>(&window); if (!win || !win->getPeer()) return @{};
    NSWindow* n = [(__bridge NSView*) win->getPeer()->getNativeHandle() window];
    NSMutableDictionary* out = [NSMutableDictionary dictionary]; BOOL one = YES;
    const int high = win->getHeight();
    auto put = [&](NSString* name, juce::Rectangle<int> r) { out[name] = @[ @(r.getX()), @(high - r.getBottom()), @(r.getWidth()), @(r.getHeight()) ]; };
    auto view = [&](NSString* name, juce::NSViewComponent* c) {
        if (!c) return;
        put(name, win->getLocalArea(c, c->getLocalBounds()));
        NSWindow* in = [(__bridge NSView*) c->getView() window];      // JUCE attaches a view the first time its window shows
        one = one && c->getPeer() == win->getPeer() && (in == n || (!in && !n.visible));
    };
    put(@"window", win->getLocalBounds()); put(@"bar", win->getTitleBarArea());
    if (auto* h = dynamic_cast<OBJEditorHolder*>(win->getContentComponent())) {
        if (h->editor) put(@"editor", win->getLocalArea(h->editor.get(), h->editor->getLocalBounds()));
        view(@"under", h->band.get());
    }
    view(@"leading", win->lockAccessory.get()); view(@"trailing", win->titleAccessory.get());
    out[@"one"] = @(one); out[@"shown"] = @((BOOL) n.visible);
    return out;
}

// MARK: - The catalogue

NSArray<NSDictionary*>* objBuiltInPlugins() {
    return @[
        @{@"name": @"Equalizer",   @"manufacturer": @"Tracktion", @"identifier": @"4bandEq",     @"format": @"TracktionInternal"},
        @{@"name": @"Reverb",      @"manufacturer": @"Tracktion", @"identifier": @"reverb",       @"format": @"TracktionInternal"},
        @{@"name": @"Compressor",  @"manufacturer": @"Tracktion", @"identifier": @"compressor",   @"format": @"TracktionInternal"},
        @{@"name": @"Chorus",      @"manufacturer": @"Tracktion", @"identifier": @"chorus",       @"format": @"TracktionInternal"},
        @{@"name": @"Delay",       @"manufacturer": @"Tracktion", @"identifier": @"delay",        @"format": @"TracktionInternal"},
        @{@"name": @"Phaser",      @"manufacturer": @"Tracktion", @"identifier": @"phaser",       @"format": @"TracktionInternal"},
        @{@"name": @"Low Pass",    @"manufacturer": @"Tracktion", @"identifier": @"lowpass",      @"format": @"TracktionInternal"},
        @{@"name": @"Pitch Shift", @"manufacturer": @"Tracktion", @"identifier": @"pitchShifter", @"format": @"TracktionInternal"},
    ];
}

// MARK: ARA — qui sait en faire ? (jamais un binaire chargé pour répondre à l'affichage du « + »)
//
// Seul un VST3 sert de source ARA (décision Q2 : pas de jumelage AU → VST3, un AU reste un plugin
// normal, non-ARA). Le scan d'OBJEKAT fabrique des PluginDescription sans charger les binaires :
// `hasARAExtension` y est toujours faux, la VRAIE valeur ne vient que de findAllTypesForFile
// (resolveARAPluginInfo). Pour l'affichage, un VST3 est « ARA » si son moduleinfo.json déclare une
// classe « ARA Main Factory Class » ; sans moduleinfo.json (Melodyne), on cherche la chaîne
// « ARA Main Factory » dans l'exécutable (nom de classe de la fabrique VST3, en clair), par
// lecture mappée — le module n'est pas chargé. Résultat mémorisé par bundle.

static bool objVST3DeclaresARA(NSString* bundlePath) {
    static NSMutableDictionary<NSString*, NSNumber*>* memo = [NSMutableDictionary new];   // thread principal seulement
    NSNumber* known = memo[bundlePath];
    if (known) return known.boolValue;

    bool has = false;
    NSString* info = [bundlePath stringByAppendingPathComponent:@"Contents/Resources/moduleinfo.json"];
    NSString* text = [NSString stringWithContentsOfFile:info encoding:NSUTF8StringEncoding error:nil];
    if (text.length > 0) {
        has = [text rangeOfString:@"ARA Main Factory Class"].location != NSNotFound;
    } else {
        NSString* macOSDir = [bundlePath stringByAppendingPathComponent:@"Contents/MacOS"];
        NSString* exe = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:macOSDir error:nil].firstObject;
        if (exe) {
            NSData* data = [NSData dataWithContentsOfFile:[macOSDir stringByAppendingPathComponent:exe]
                                                  options:NSDataReadingMappedIfSafe error:nil];
            static const char needle[] = "ARA Main Factory";
            has = data.length > 0 && memmem(data.bytes, data.length, needle, sizeof(needle) - 1) != nullptr;
        }
    }
    memo[bundlePath] = @(has);
    return has;
}

// Les plugins externes scannés, tels que le catalogue de l'app les lit.
NSArray<NSDictionary*>* objExternalCatalogue(juce::KnownPluginList& kl) {
    NSMutableArray* result = [NSMutableArray array];

    for (int i = 0; i < kl.getNumTypes(); i++) {
        auto* d = kl.getType(i);
        if (!d) continue;
        juce::String nameStr = d->name;
        juce::String mfStr   = d->manufacturerName;
        juce::String idStr   = d->fileOrIdentifier;
        juce::String fmtStr  = d->pluginFormatName;
        NSString* idNS = [NSString stringWithUTF8String:idStr.toRawUTF8()];
        bool isARA = false;
        if (d->pluginFormatName == "VST3")
            isARA = d->hasARAExtension || objVST3DeclaresARA(idNS);
        [result addObject:@{
            @"name":         [NSString stringWithUTF8String:nameStr.toRawUTF8()],
            @"manufacturer": [NSString stringWithUTF8String:mfStr.toRawUTF8()],
            @"identifier":   idNS,
            @"format":       [NSString stringWithUTF8String:fmtStr.toRawUTF8()],
            @"isInstrument": @(d->isInstrument),
            @"isARA":        @(isARA)
        }];
    }
    return result;
}

// Détecte si un bundle VST3 est un instrument (VSTi), SANS charger son binaire : lit
// Contents/Resources/moduleinfo.json (VST3 SDK ≥ 3.7) et cherche "Instrument" dans le tableau
// "Sub Categories" d'une classe. JSON relâché (virgules traînantes) → pas de parser strict :
// on scope la recherche à l'intérieur de chaque tableau "Sub Categories" pour éviter les faux
// positifs sur un nom de plugin contenant « Instrument ». Retourne NO si pas de moduleinfo.json
// (vieux plugins) — ils restent traités comme effets (limite connue).
static BOOL objVST3IsInstrument(NSURL* bundleURL) {
    NSURL* infoURL = [bundleURL URLByAppendingPathComponent:@"Contents/Resources/moduleinfo.json"];
    NSString* text = [NSString stringWithContentsOfURL:infoURL encoding:NSUTF8StringEncoding error:nil];
    if (text.length == 0) return NO;
    NSRange search = NSMakeRange(0, text.length);
    while (true) {
        NSRange key = [text rangeOfString:@"\"Sub Categories\"" options:0 range:search];
        if (key.location == NSNotFound) break;
        NSUInteger from = key.location + key.length;
        NSRange rest = NSMakeRange(from, text.length - from);
        NSRange close = [text rangeOfString:@"]" options:0 range:rest];
        NSUInteger end = (close.location == NSNotFound) ? text.length : close.location;
        NSRange arrRange = NSMakeRange(from, end - from);
        if ([text rangeOfString:@"\"Instrument\"" options:0 range:arrRange].location != NSNotFound)
            return YES;
        search = NSMakeRange(end, text.length - end);
    }
    return NO;
}

void objScanPlugins(juce::KnownPluginList& kl) { objScanPlugins(kl, {}); }

OBJScanProgress objScanOnMain(void (^progress)(NSString*, NSInteger, NSInteger)) {
    if (progress == nil) return {};
    auto last = std::make_shared<CFAbsoluteTime>(0);
    // The caller's own block keeps `progress` alive for as long as the scan runs.
    return [progress, last](const juce::String& name, int done, int total) {
        const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (done > 0 && now - *last < 0.04) return;
        *last = now;
        const juce::String kept = name;
        NSString* text = [NSString stringWithUTF8String:kept.toRawUTF8()] ?: @"";
        dispatch_async(dispatch_get_main_queue(), ^{ progress(text, done, total); });
    };
}

void objScanPlugins(juce::KnownPluginList& kl, const OBJScanProgress& progress) {
    // What there is to read, counted first: the AudioUnits of a kind a DAW hosts, and the VST3 bundles.
    std::vector<std::function<void()>> toRead;
    std::vector<juce::String> names;
    // ── AU : énumération via CoreAudio sans instanciation ─────────────────
    // AudioComponentFindNext + GetDescription + CopyName ne créent jamais
    // d'instance AU → aucun risque de crash AudioComponentInstanceDispose.
    {
        // Convertit un OSType en chaîne 4 caractères (format JUCE)
        auto fourCC = [](OSType t) -> juce::String {
            char s[5] = {
                (char)((t >> 24) & 0xFF), (char)((t >> 16) & 0xFF),
                (char)((t >>  8) & 0xFF), (char)(t & 0xFF), '\0'
            };
            return juce::String(s);
        };

        AudioComponentDescription search = {};  // zéro = wildcard tous types
        AudioComponent comp = nullptr;
        while ((comp = AudioComponentFindNext(comp, &search)) != nullptr) {
            AudioComponentDescription cd;
            if (AudioComponentGetDescription(comp, &cd) != noErr) continue;

            // Ne garder que les types pertinents pour une DAW
            OSType t = cd.componentType;
            if (t != kAudioUnitType_Effect       &&
                t != kAudioUnitType_MusicEffect   &&
                t != kAudioUnitType_MusicDevice   &&
                t != kAudioUnitType_MIDIProcessor) continue;

            CFStringRef nameRef = nullptr;
            if (AudioComponentCopyName(comp, &nameRef) != noErr) continue;
            NSString* fullName = (__bridge_transfer NSString*)nameRef;

            // Format standard CoreAudio : "Fabricant: NomPlugin"
            NSArray<NSString*>* parts = [fullName componentsSeparatedByString:@": "];
            NSString* manufacturer = (parts.count >= 2) ? parts[0] : @"";
            NSString* name        = (parts.count >= 2) ? parts[1] : fullName;

            // fileOrIdentifier au format JUCE AudioUnit : "xxxx,yyyy,zzzz"
            juce::String identifier = fourCC(cd.componentType)         + ","
                                    + fourCC(cd.componentSubType)      + ","
                                    + fourCC(cd.componentManufacturer);

            juce::PluginDescription pd;
            pd.name             = juce::String::fromUTF8([name UTF8String]);
            pd.pluginFormatName = "AudioUnit";
            pd.fileOrIdentifier = identifier;
            pd.manufacturerName = juce::String::fromUTF8([manufacturer UTF8String]);
            pd.numInputChannels  = 2;
            pd.numOutputChannels = 2;
            pd.isInstrument      = (t == kAudioUnitType_MusicDevice);
            pd.uniqueId          = (int)(cd.componentSubType ^ cd.componentManufacturer);
            names.push_back(pd.name);
            toRead.push_back([&kl, pd] { kl.addType(pd); });
            NSLog(@"[OBJ] AU trouvé: %@ / %@", name, manufacturer);
        }
    }

    // ── VST3 : lecture Info.plist — le binaire n'est jamais chargé ────────
    NSArray<NSString*>* vst3Dirs = @[
        @"/Library/Audio/Plug-Ins/VST3",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Plug-Ins/VST3"]
    ];
    NSFileManager* fm = [NSFileManager defaultManager];
    for (NSString* baseDir in vst3Dirs) {
        NSDirectoryEnumerator* enumerator =
            [fm enumeratorAtURL:[NSURL fileURLWithPath:baseDir]
            includingPropertiesForKeys:@[NSURLIsDirectoryKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles
            errorHandler:nil];
        for (NSURL* url in enumerator) {
            if (![url.pathExtension isEqualToString:@"vst3"]) continue;
            [enumerator skipDescendants];
            const juce::String path = juce::String::fromUTF8([url.path UTF8String]);
            names.push_back(juce::File(path).getFileNameWithoutExtension());
            toRead.push_back([&kl, path] { @autoreleasepool {
            NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.toRawUTF8()]];
            NSURL* plistURL = [url URLByAppendingPathComponent:@"Contents/Info.plist"];
            NSDictionary* plist = [NSDictionary dictionaryWithContentsOfURL:plistURL];
            NSString* bundleName = plist[@"CFBundleName"]
                ?: url.URLByDeletingPathExtension.lastPathComponent;
            NSString* bundleID = plist[@"CFBundleIdentifier"] ?: @"";
            juce::PluginDescription pd;
            pd.name             = juce::String::fromUTF8([bundleName UTF8String]);
            pd.pluginFormatName = "VST3";
            pd.fileOrIdentifier = juce::String::fromUTF8([url.path UTF8String]);
            pd.manufacturerName = juce::String::fromUTF8([bundleID UTF8String]);
            pd.numInputChannels  = 2;
            pd.numOutputChannels = 2;
            pd.isInstrument      = objVST3IsInstrument(url);
            // uniqueId dérivé du chemin pour distinguer les sub-plugins
            pd.uniqueId = (int)juce::String::fromUTF8([url.path UTF8String]).hashCode();
            kl.addType(pd);
            NSLog(@"[OBJ] VST3 trouvé: %@ (%@)%@", bundleName, url.lastPathComponent,
                  pd.isInstrument ? @" [instrument]" : @"");
            } });
        }
    }

    const int total = (int) toRead.size();
    for (int i = 0; i < total; ++i) {
        if (progress) progress(names[(size_t) i], i, total);
        toRead[(size_t) i]();
    }
}

// MARK: - The widths
//
// Trois variantes, toutes sur le BUS PRINCIPAL (un éventuel bus de sidechain n'est jamais touché) :
//   "mono"        1 entrée → 1 sortie
//   "mono_stereo" 1 entrée → 2 sorties
//   "stereo"      2 entrées → 2 sorties
// La largeur que le graphe lit est celle du bus principal (`getBusses().inputs.front()` pour l'entrée,
// `getNumOutputChannelsGivenInputs` = max(1, sorties du bus principal) pour la sortie) : c'est elle
// qu'on rapporte, rien d'autre.

const char* objWidthVariantID(int nin, int nout) {
    if (nin == 1 && nout == 1) return "mono";
    if (nin == 1 && nout == 2) return "mono_stereo";
    if (nin == 2 && nout == 2) return "stereo";
    return nullptr;
}

bool objWidthVariantCounts(NSString* variant, int& nin, int& nout) {
    if ([variant isEqualToString:@"mono"])        { nin = 1; nout = 1; return true; }
    if ([variant isEqualToString:@"mono_stereo"]) { nin = 1; nout = 2; return true; }
    if ([variant isEqualToString:@"stereo"])      { nin = 2; nout = 2; return true; }
    return false;
}

// The layout a variant asks for: the MAIN buses in the variant's widths, and the auxiliary INPUT buses (a
// sidechain) in a width the plugin accepts WITH them. The auxiliary width is not free: FabFilter Pro-Q 3
// (AU), for one, refuses a mono main bus beside a STEREO sidechain bus and takes it beside a mono one —
// keeping the sidechain as it was (stereo, as `enableAllBuses` left it) greyed "mono" for good on any plugin
// with a sidechain input (found 20 October 2026, the Pro-Q 3 report). The candidates, in order:
//   1. the sidechain in the main input's width (mono beside mono, stereo beside stereo) — also what
//      `objLayBridgeWires` expects: its table reads the TOTAL input count, and a 1 + 2 = 3-input plugin
//      would wire the main's right channel into the key's left;
//   2. the sidechain as it is now;
//   3. the sidechain in the main OUTPUT's width;
//   4. the sidechain disabled (the plugin loses its key input in that variant, but keeps the variant).
// A plugin without an auxiliary input has one candidate. Empty = the variant is refused whatever the aux.
static std::vector<juce::AudioProcessor::BusesLayout> objLayoutCandidates(juce::AudioProcessor& proc, int nin, int nout) {
    auto base = proc.getBusesLayout();
    if (base.inputBuses.size() > 0)  base.inputBuses.getReference(0)  = juce::AudioChannelSet::canonicalChannelSet(nin);
    if (base.outputBuses.size() > 0) base.outputBuses.getReference(0) = juce::AudioChannelSet::canonicalChannelSet(nout);
    std::vector<juce::AudioProcessor::BusesLayout> out;
    auto push = [&](const juce::AudioProcessor::BusesLayout& l) {
        if (std::find(out.begin(), out.end(), l) == out.end()) out.push_back(l);
    };
    if (base.inputBuses.size() < 2) { push(base); return out; }
    auto withAux = [&](juce::AudioChannelSet set) {
        auto l = base;
        for (int i = 1; i < l.inputBuses.size(); ++i)
            if (!l.inputBuses.getReference(i).isDisabled() || set.isDisabled())
                l.inputBuses.getReference(i) = set;
        return l;
    };
    push(withAux(juce::AudioChannelSet::canonicalChannelSet(nin)));
    push(base);
    push(withAux(juce::AudioChannelSet::canonicalChannelSet(nout)));
    push(withAux(juce::AudioChannelSet::disabled()));
    return out;
}

// The first candidate the instance accepts (@see objLayoutCandidates). AU: exact and with no initialisation
// (JUCE compares with the layouts the unit declared once). VST3: exact only while it is not active
// (`isBusesLayoutSupported` then really tries the layout and comes back); active, JUCE answers "yes unless
// discrete" — hence the `exact` flag handed to the caller.
std::optional<juce::AudioProcessor::BusesLayout> objLayoutForVariant(juce::AudioProcessor& proc, int nin, int nout) {
    if (proc.getBusCount(true) < 1 || proc.getBusCount(false) < 1) return std::nullopt;
    for (auto& l : objLayoutCandidates(proc, nin, nout))
        if (proc.checkBusesLayoutSupported(l)) return l;
    return std::nullopt;
}
