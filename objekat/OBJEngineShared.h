//
//  OBJEngineShared.h
//  objekat
//
//  What the engine's files share (defined in OBJEngineShared.mm): the plugin catalogue, the
//  widths a plugin accepts, and the native editor's window. Nothing here knows an engine. C++ only.
//

#pragma once
#import <AppKit/AppKit.h>
#include <juce_audio_processors/juce_audio_processors.h>
#include <juce_gui_basics/juce_gui_basics.h>
#include <functional>
#include <optional>
#include <string>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

/// The scan's result, in the user defaults (an XML of `juce::KnownPluginList`).
extern NSString* const kOBJPluginCacheKey;

/// The effects the app carries itself, in the catalogue's order.
NSArray<NSDictionary*>* objBuiltInPlugins();
/// The external plugins of a list, as the app's catalogue reads them (@see -availablePlugins).
NSArray<NSDictionary*>* objExternalCatalogue(juce::KnownPluginList& known);
/// Finds the AUs and VST3s installed, no binary loaded. Any thread.
void objScanPlugins(juce::KnownPluginList& known);

/// The same, telling as it goes the plugin being read, how many are done and how many there are (the count is known before
/// the first is read). Called on the scan's own thread: `objOnMain` carries it to the main one.
using OBJScanProgress = std::function<void(const juce::String& name, int done, int total)>;
void objScanPlugins(juce::KnownPluginList& known, const OBJScanProgress& progress);
/// A block the scan's window can follow, called on the main thread at most 25 times a second.
OBJScanProgress objScanOnMain(void (^_Nullable progress)(NSString* _Nonnull name, NSInteger done, NSInteger total));

/// "mono", "mono_stereo", "stereo" <-> the main buses' channel counts (@see -pluginChannelInfo:probeVariants:).
const char* _Nullable objWidthVariantID(int nin, int nout);
bool objWidthVariantCounts(NSString* variant, int& nin, int& nout);
/// The layout an instance accepts for that width, its sidechain bus included; none = refused.
std::optional<juce::AudioProcessor::BusesLayout> objLayoutForVariant(juce::AudioProcessor& proc, int nin, int nout);

/// A native editor in its window, on screen where it last was, else centred and cascaded below `open`. The window
/// owns `editor`. `onClose` is its close button's; it may destroy the window.
juce::DocumentWindow* objMakePluginEditorWindow(const std::string& key, const juce::String& title,
                                                juce::AudioProcessorEditor* editor, bool isARA, bool floating, NSInteger colorHex,
                                                const std::vector<juce::Component*>& open, std::function<void()> onClose);

/// Editors' windows are made and never shown: a host launched with no interface (the scenarios).
void objKeepPluginEditorsUnseen();
/// Where the pieces of an editor's window are, in the window: "window", "bar", "editor", "leading", "trailing", "under", each
/// [x, y, w, h] from the bottom left; "one": every view of ours is in that very window.
NSDictionary* objPluginEditorLayout(juce::DocumentWindow& window);

/// What the app gives the editors' windows, once for the process (@see the setters of OBJEngineCore.h).
void objSetPluginKeyFallback(BOOL (^ _Nullable b)(NSEvent* _Nonnull));
void objSetPluginEditorAccessoryProvider(NSView* _Nullable (^ _Nullable b)(NSString* _Nonnull));
void objSetPluginEditorTitleAccessoryProvider(NSView* _Nullable (^ _Nullable b)(NSString* _Nonnull));
void objSetPluginEditorLockViewProvider(NSView* _Nullable (^ _Nullable b)(NSString* _Nonnull));
void objSetPluginEditorPlacementProvider(BOOL (^ _Nullable b)(NSString* _Nonnull, NSSize, NSPoint* _Nonnull));
void objSetPluginEditorFrameRecorder(void (^ _Nullable b)(NSString* _Nonnull, NSRect));

/// The same, asked for a window that lives in another process (@see RustEngine/OBJRustIsolated.h).
BOOL objPluginKeyFallback(NSEvent* e);
BOOL objPlacePluginEditor(NSString* key, NSSize size, NSPoint* origin);
void objRecordPluginEditorFrame(NSString* key, NSRect frame);

NS_ASSUME_NONNULL_END
