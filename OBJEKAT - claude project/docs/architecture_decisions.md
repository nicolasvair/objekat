# OBJEKAT — architecture decisions

*A living document. Updated at every phase.*

*Until December 2026 the engine was Tracktion: what the entries before that date say of its insides (Edit, tracks, `ContainerClip`, patches,
`OBJEngineCore.mm`) is history. See « Tracktion removed ».*

---

## Phase 0 — Toolchain & the audio bridge (May 2026)

### Integrating the Tracktion Engine

**Decision: JUCE modules compiled by hand in Xcode, with no CMake.**

Tracktion Engine 3.2.0 is vendored into `tracktion_engine/`. JUCE (commit `19edd538`, required by Tracktion 3.2.0 — master is incompatible) is in `tracktion_engine/modules/juce/`.

Rather than going through CMake (which would have generated a parallel Xcode project, hard to maintain), each JUCE/Tracktion module is compiled as an independent translation unit inside a `JUCEModules/` folder of the Xcode target.

**Why:** JUCE forbids unity builds (each module must be its own TU). CMake would have added a layer of complexity to a project that does not need one at this stage.

**The key configuration entries in `objekat.xcodeproj/project.pbxproj`:**

- `CLANG_ENABLE_OBJC_ARC = NO` — JUCE uses MRC (manual retain/release), ARC is incompatible
- `ENABLE_APP_SANDBOX = NO` — required for access to local audio files
- `GCC_PREPROCESSOR_DEFINITIONS`: `JUCE_GLOBAL_MODULE_SETTINGS_INCLUDED=1`, `JUCE_STANDALONE_APPLICATION=1`
- `HEADER_SEARCH_PATHS`: `$(SRCROOT)/../tracktion_engine/modules` and `.../juce/modules`
- `OTHER_LDFLAGS`: CoreAudio, AudioToolbox, CoreMIDI, AVFoundation, Accelerate, CoreServices, IOKit, AppKit, QuartzCore, CoreGraphics, CoreFoundation, Foundation, CoreAudioKit, WebKit

**The modules compiled in `JUCEModules/`:**

JUCE (13 .mm): `juce_core`, `juce_events`, `juce_data_structures`, `juce_graphics`, `juce_gui_basics`, `juce_gui_extra`, `juce_audio_basics`, `juce_audio_formats`, `juce_audio_devices`, `juce_audio_processors`, `juce_audio_utils`, `juce_dsp`, `juce_osc`

JUCE extras: `juce_core_compilationtime_impl.mm` (the `juce_compilationDate` symbol), `juce_graphics_harfbuzz_impl.mm`, `juce_graphics_sheenbidi_impl.c` (**.c** is mandatory — SheenBidi must be compiled as pure C, not C++)

Tracktion (11 .mm): `tracktion_graph`, `tracktion_engine_utils`, `tracktion_engine_audio_files`, `tracktion_engine_model_1`, `tracktion_engine_model_2`, `tracktion_engine_playback`, `tracktion_engine_plugins`, `tracktion_engine_timestretch`, `tracktion_engine_airwindows_1/2/3`

---

### The Swift ↔ Tracktion bridge

**Decision: an Objective-C++ wrapper (`OBJEngineCore.mm`) + a bridging header. Zero JUCE/Tracktion type visible in Swift.**

```
Swift (ContentView) → OBJEngineCore (an ObjC interface) → OBJEngineCore.mm (C++) → Tracktion Engine
```

`OBJEngineCore.h` exposes only Foundation types (`NSString`, `NSArray`). Swift does not know JUCE exists.

**Naming:** the `OBJ` prefix for the ObjC++ bridge's classes. The `OBJEKAT` prefix is reserved for the Swift types exposed in the following phases.

---

### Initialising the engine

**Decision: `initialise()` called in `init`, not in `startAudio`.**

`DeviceManager::initialise()` triggers an asynchronous rebuild of the wave device list (through `prepareToStartCaller->triggerAsyncUpdate()`). If `initialise()` is called and then `transport.play()` in the same frame (the same button), `waveOutputs` is empty at the moment Tracktion builds the audio graph → silence.

By initialising the device in the constructor (`init`), the rebuild has time to finish before the first user interaction.

```objc
- (instancetype)init {
    juce::initialiseJuce_GUI();        // initialises JUCE's MessageManager
    _engine = make_unique<Engine>();
    _engine->getDeviceManager().initialise(0, 2);  // here, not at Play
}
```

---

### Choosing the sound card

**Decision: the UI picker calls `setOutputDevice:` directly. Play does not touch it.**

`setAudioDeviceSetup` restarts the device asynchronously. If Play calls `setOutputDevice` immediately before `playHardcodedFile`, the same race condition as at startup → silence.

The device is configured through the picker (onChange). Playback only has to play. If the device changes mid-playback, the edit is destroyed then relaunched through `dispatch_async` (two run loop cycles to let `prepareToStart` finish).

**A known limitation (to be addressed in Phase 1):** changing device during playback interrupts the sound. Workaround: Stop → change device → Play.

---

### Mapping `SoundObject` ↔ Tracktion (settled in Phase 2)

**Decision: 1 AudioTrack + 1 WaveAudioClip per sound object. A single global Edit.**

The Edit is rebuilt entirely on every press of Play (`playSoundObjects:`). No session file — everything is in memory. This approach is simple and leaves no residual state between sessions.

Benchmarking 100/500/1000 objects deferred to Phase 3+.

---

## Phase 2 — Wiring the audio (May 2026)

### The Swift ↔ Tracktion bridge API

**Decision: an `OBJSoundObjectData` transfer class (ObjC) as the serialisation layer.**

Swift builds `OBJSoundObjectData`s in `ContentView.handlePlay()` and passes them to `playSoundObjects:`. No JUCE/Tracktion type comes back up into Swift.

```
Swift SoundObject → OBJSoundObjectData → playSoundObjects: → AudioTrack + WaveAudioClip
```

### The playhead

**Decision: a SwiftUI Timer polling `currentPlaybackPosition` at 50 ms.**

The alternative (KVO or a Tracktion callback) set aside — more complex for Phase 2, unnecessary at 50 ms. If the precision becomes insufficient for Phase 5 (automation), move to a Tracktion callback.

### Drag and drop

**Decision: a SwiftUI `.onDrop` on the timeline's ZStack, the duration through AVFoundation.**

The duration is read with `AVURLAsset.duration` (synchronous for local files). A fallback to 5.0 s if the duration is null or invalid.

### stopPlayback vs stopAudio

**Decision: two levels of stop.**

- `stopPlayback` — a soft stop: stop the transport + reset the edit, with the devices left open. Used by the Stop button.
- `stopAudio` — a full teardown: the above + `closeDevices()`. Kept for Phase 0 compatibility and for an emergency stop.

### Volume / pan through VolumeAndPanPlugin (settled in Phase 2)

Every Tracktion `AudioTrack` automatically has a `VolumeAndPanPlugin` at the head of its chain. Access:

```cpp
for (auto* p : track->pluginList) {
    if (auto* vap = dynamic_cast<te::VolumeAndPanPlugin*>(p)) {
        vap->volParam->setParameter((double)volume, juce::dontSendNotification);
        vap->panParam->setParameter((double)pan,    juce::dontSendNotification);
        break;
    }
}
```

Called on adding and on every `updateVolume:pan:forID:`.

### A live Edit vs a rebuild (settled in Phase 2)

**Decision: a persistent Tracktion Edit, mutated incrementally.**

The "rebuild on every Play" approach was rejected: jarring (the playhead resets), and it makes hearing changes in real time impossible.

The architecture kept:
- the Edit created in `init`, never destroyed (except in `dealloc`)
- `std::unordered_map<std::string, te::AudioTrack*>` + `std::unordered_map<std::string, te::WaveAudioClip::Ptr>` in `OBJEngineCore`
- the key = the `SoundObject`'s UUID string
- `addSoundObject:withID:` — idempotent (removes it if it already exists)
- `removeSoundObjectWithID:` — `deleteTrack` + erasing from the maps
- `updatePosition:duration:forID:` — `clip->setPosition(ClipPosition)`
- `updateVolume:pan:forID:` — `VolumeAndPanPlugin`
- `play` / `stop` / `seekTo:` — the transport only

`setOutputDevice:`: stop the transport → change the device → restart the transport. The Edit stays intact.

### The `toRawUTF8()` trap (solved in Phase 2)

`juce::String::toRawUTF8()` returns a `const char*` pointing at the String's internal buffer. On a temporary, that pointer is dangling as soon as the expression ends → `EXC_BAD_ACCESS`.

**The rule:** always store the `juce::String` in a local variable before `toRawUTF8()`.

```cpp
// ❌ crashes
NSLog(@"%s", audioFile.getFileName().toRawUTF8());

// ✅ correct
auto name = audioFile.getFileName();
NSLog(@"%s", name.toRawUTF8());
```

### The lane (settled in Phase 1-2)

The `lane` is a pure Swift property — with no Tracktion counterpart. It serves only the 2D visual placement in `TimelineView`. Tracktion ignores the order of the tracks for playback.

---

## Phase 3 — Loose selection + the tool system (May 2026)

### Multiple selection (`Set<UUID>`)

**Decision: `selectedIDs: Set<UUID>` in `EditViewModel` (replacing `selectedID: UUID?`).**

`selectedID: UUID?` is kept as a computed property (`selectedIDs.first`) for inspector compatibility. `isSelected(_ id:)` is used by `SoundBlockView`.

### The rubber band

**Decision: a DragGesture on the container ZStack (not on a dedicated child).**

In SwiftUI, gestures on the children of a ZStack take priority over those of the container. So the rubber band on the ZStack only activates over empty space. No dedicated background layer is needed.

`DragGesture(minimumDistance: 0)` with a manual check at 4 px — unifying the tap (deselect) and the drag (rubber band) into a single gesture.

### Moving as a group

**Decision: `groupDragOffset: CGSize` as `@State` in TimelineView, shared visually across every selected block.**

When a selected block is dragged and `selectedCount > 1`, it calls `onGroupDrag(offset)` → TimelineView updates `groupDragOffset` → every selected block uses it for its visual offset. At the end of the drag, `viewModel.moveSelected(deltaTime:deltaLane:)` commits the positions.

### Keyboard shortcuts

**Decision: a global `NSEvent.addLocalMonitorForEvents` registered in TimelineView's `.onAppear`.**

The `.onKeyPress` alternative (macOS 14+) was set aside — it requires explicit focus. The event monitor is global within the window, which is the expected behaviour for a DAW (shortcuts active without having to click the timeline).

The token is stored in `@State private var keyMonitor: Any?`, and removed in `.onDisappear`.

### The active tool

**Decision: `activeTool: ActiveTool` in `EditViewModel` (not in TimelineView).**

Reachable from any view. The tool is a global session state, not a purely visual one.

---

## Phase 4 — Scissors + Groups (May 2026)

### The Scissors tool — splitting `ClipPosition.offset`

**Decision: use `ClipPosition.offset` (a TimeDuration) to position the right-hand clip inside the file.**

`ClipPosition` has two fields: `time` (a TimeRange on the timeline) and `offset` (a TimeDuration — the offset inside the source file). The right-hand clip gets `offset = origOffset + splitRel` so as to play the right portion of the file.

A rollback is implemented: if `insertNewAudioTrack` or `insertWaveClip` fails, `setPosition(origPos)` restores the original clip.

```cpp
rightPos.time   = te::TimeRange(fromSeconds(splitTime), fromSeconds(origEnd));
rightPos.offset = te::TimeDuration::fromSeconds(origOffset + splitRel);
```

### Groups — a pure Swift model (Phase 4)

**Decision: groups as a Swift/UI model only, with no Tracktion routing.**

`SoundObjectGroup` (id, name, memberIDs, colorIndex) in `SoundObject.swift`. Tracktion bus routing (a subgroup) is deferred to Phase 5 — too complex for no immediate added value to the interface.

A corollary: a group can hold objects from different lanes. The group's audio coherence (a common gain, and so on) is Phase 5's business.

### A scissors tap with a local position

**Decision: `onTapGesture(count:coordinateSpace: .local)` to recover the click's position inside the block.**

The `.local` coordinate space gives `location.x` in pixels from the block's left edge (0 = the start of the clip). `splitTime = object.startTime + location.x / pixelsPerSecond`.

---

## Consolidated objects (called "sound objects" until 23 September 2026) — reworking the paradigm (July 2026)

A **consolidated object** = a group that can be instantiated in N places on the timeline, recorded as a `ConsolidateDefinition` (in the project registry `objectDefinitions` — the key keeps its historical name). The baked wave lives in `samples/consolidate/` (a project saved before 24 September 2026 keeps it in `samples/objects/`, still read), the original editable sub-tree in a sidecar `<wave>_objectstate.json` beside it. An automatic transitive cascade when A ⊂ B ⊂ C (a fixed point over freshness).

### Decision: two regimes, live and baked (August 2026, the containerclip branch)

A consolidated object exists in one regime or the other, never in both.

- **Baked** — the object is CLOSED. Each instance is a `.clip` placement (`SoundObject.consolidateID`, the JSON key still `definitionID`) that reads the definition's wave. N instances cost N file reads, nothing more.
- **Live** — the object is OPEN. The content is materialised on the instance opened, and the OTHERS become **mirrors** of it: the same sub-tree, put back at their position, with their mix and their window. They all refer to the same origin, **with no render at all**.

The live → baked passage is the CLOSING (`closeConsolidate`: one single render, then every instance comes back to the wave). Cancelling (`cancelConsolidateEdit`) brings each one back to its snapshot from before the session.

What this replaces: the debounced live preview, which re-rendered the sub-tree offline every 300 ms to hot-swap the other instances onto throwaway waves (`samples/temp/`). No more temporary files, no more generations to invalidate, no more rendering while you edit.

What makes it possible: the **ContainerClip**. On the folder model, a group was a FolderTrack + N AudioTracks — there was no single node to lay down elsewhere, hence the detour through baking. A group is now ONE clip, hence a content that can be laid down identically.

The CPU cost holds because only one consolidated object is open at a time, and because a track's `CombiningNode` only handles a container where it crosses the current block.

Details that matter:

- A mirror is **folded**: `buildLaneEntries` only descends into open groups, so its content is neither visible nor hit-testable, and nothing in it is modified behind the origin's back. It is neither editable nor detachable (`isLiveMirror`).
- The re-mirroring is **debounced at 0.6 s and conditioned on the signature** of the content: laying a mirror again rebuilds its engine sub-tree, hence re-instantiates its plugins.
- Each mirror aligns on its **snapshot** from before the session, never on its current state: once mirrored it is a group, it no longer has a `sourceOffset` or a `speedRatio` to question, and the alignment would drift on every pass.
- The mirrors become baked clips again **before the closing's `pushUndo`**: otherwise, undoing a closing would resurrect N live copies of the content, orphans of any session.

**The undo and an open object (December 2026).** ⌘Z takes back one step and leaves the object open (it used to abandon the whole
edit, like Esc). What makes it sound: **an undo point carries what was open** (`EditSnapshot.sessions`, the session stack as it was),
and `applySnapshot` restores it with the items. A point of the content therefore never comes back without its session, and
crossing an opening or a closing, either way, is a step like another. The rest follows:

- The points of a session are FOUND, not counted: those that carry its `token` (`sessionUndoDepth`). The cap of 50 can drop the
  opening's own point; the session keeps it (`openingPoint`), so undoing the closing still gives the object as it was before.
- A point taken right after a gesture carries mirrors one step late. They are laid again by the usual wait, on the signature.
- Comparing two points (a gesture that changes nothing leaves no step) ignores what the mirrors hold: new ids at every laying.
- While the closing is being rendered, ⌘Z stops the render: that is the step.

The key files: `EditViewModel+Consolidate.swift`, `EditViewModel+Bake.swift` (the bake primitives: the render span, the copy with fresh ids, realigning a restored sub-tree), `SoundObject/ConsolidateDefinition.swift`, `Timeline/SoundBlockView.swift` / `GroupBlockView.swift`, `Timeline/TimelineView+TapHandler.swift`, `Timeline/TimelineKeyHandler.swift`, `Inspector/Synoptic/SynopticView.swift`.

### Decision: the render isolates through `allowedClips`, no longer by amputating the clone (August 2026)

`renderObjectToFileAsync` isolated the object to be baked by removing every other clip from the cloned track. A track's clip list holds only its **direct** clips: for an object living inside a group, that loop removed the ancestor carrying it and rendered an empty track — a silent wave, published with no error since the file existed. Every bake of a nested object was silent: a consolidated object created from a sub-group, closing a nested instance, re-baking a child of a group.

The isolation is now **declared to the renderer**: `Renderer::Parameters::allowedClips` receives the target **and its chain of ancestor containers** (`renderChainForKey:`). The ancestors are indispensable — `createNodeForContainerClip` passes the same `CreateNodeParams` to `createNodeForClips`, so the filter also applies *inside* the container: a container not allowed has no node, and its content does not exist.

The clone is now touched only for what the renderer cannot know: bypassing the target's chain tail (the fader + window/fades, kept live on the baked clip), and making the **ancestors transparent** — their window opened over the render range, their fades cancelled, their whole chain disabled. Without this the parent's window would trim the target, and the parent's processing would be baked into the wave *and then* reapplied on playback.

### A corollary: the target's content is NOT an ancestor

`renderChainForKey:` returns **two** lists, not one. The renderer's allow list (`allowed`) carries the target, **all of its content** *and* its ancestors — it needs all three, for the reason above. But only the **ancestors** (`ancestors`) are made transparent on the clone. As long as the chain arrived flattened, `prepare` treated "everything that is not the target" as an ancestor, so it also disabled the plugins **of the content** — that is to say, exactly what is being baked:

- **a MIDI object**: its instrument is a plugin of its `ContainerClip` (@see "MIDI inside a `ContainerClip`"). Wrapped in the group of one that "Consolidate" creates, it became content — its instrument disabled, not a single source of audio left in the group, and the renderer failed on *Didn't find any audio to render*;
- **a group**: the fader / window / FX of its children went to bypass and the sub-groups' bounds opened over the whole range, against the rule above (sub-groups keep their bounds and fades: they are part of the content being baked).

The same blind spot, the same campaign: flushing the plugins' state before cloning and re-asserting it on the clone (`forcePluginStatesForRenderClone:`) went through `te::getAllPlugins`, which sweeps only a track's **direct** clips. Every plugin living inside a container — hence of every grouped object, MIDI instruments included — started again from its last serialised state, often the factory settings. Hence `objAllPluginsDeep`, which descends into the `ClipOwner`s.

### Decision: instantiating an AudioUnit is THE cost, and it can be counted (August 2026)

A measuring campaign on a bake that froze the interface for 6.9 s showed that 5.9 s went into building the clone. The decisive figure: **6 AudioUnits instantiated, only one of them useful**. Two fixes came out of it, and one rule.

**The clone loads only what it renders.** `Edit::EditRole::forRendering` only means `playDisabled` — it is `forExporting` that carries `pluginsDisabled` — so a render clone loads *every* plugin of the Edit, and `ExternalPlugin`'s constructor calls `callBlocking (startPluginInstanceCreation)`: on the main thread, at ~2.4 s per instance for a UADx. Yet the target track is detached at the root and `useMasterPlugins` is false: stem plugins and other objects' plugins cannot enter the wave. So `OBJEngineBehaviour::shouldLoadPlugin` filters the loading during the building of the clone alone, by walking up the PLUGIN node's ancestors to the first CLIP or TRACK. Walking up, and not looking at the direct parent: a parallel-block plugin lives under the PLUGIN that hosts it.

**A removed plugin is put in storage instead of being reloaded.** Many gestures take an object out of the graph to put an identical one back: opening a consolidated object, wrapping a MIDI clip, cut/paste, undoing. The mechanism for avoiding that is already native — `PluginList::insertPlugin (ValueTree)` goes through `PluginCache::getOrCreatePluginFor`, which returns the **already live** plugin whose state it is, and the cache only releases a plugin when nobody else holds it any more. Detaching a plugin does not destroy its instance. So keeping a `Plugin::Ptr` for the length of the round trip is enough: it is `moveClipToOwner` applied to plugins. Paired on the model + the state chunk, with a 20 s TTL.

What the storage cannot serve: a real duplication (two simultaneous instances = two instances, that is DSP physics) and the render clone, which is another Edit.

**Measured, to close the question: an AudioUnit CANNOT be instantiated off the main thread.** This is not caution, it is a JUCE constraint, verified on two UADx. `AudioPluginFormat::createInstanceFromDescription` tests the calling thread: called from a background thread, it routes to `createPluginInstanceAsync`, which does `postMessage (new AsyncCreateMessage (…))` — so the creation runs on the **message thread** whatever the caller, and the caller waits on its `WaitableEvent`. Recorded with a 10 ms timer as a responsiveness probe: creating a UADx Opal from a background thread blocked the main thread for **1497 ms, that is to say exactly the duration of the creation**. The destructor does the same in reverse (an `AUDeleter` posted to the message thread, and waited on) — an AU destroyed off the message thread deadlocks if JUCE's queue is not being served.

The consequence: moving the clone's construction into a thread removes nothing, it moves the freeze. The only way to stop freezing is to **have no AU to instantiate** — that is to say, to render from the live graph, as `AudioTrack::freezeTrack` does natively.

**The rule that comes out of it, to be applied before accusing anything else:** in this application, a slow gesture is almost always an AudioUnit instantiation on the main thread — not the view, not the graph, not the undo capture. All three were measured innocent here (a frame of 63 to 481 ms against 3000 to 6800 ms of model; graph rebuilds at 2 ms; a snapshot at 15 ms). `UIPerf.measure` separates the model's cost from the frame's, and `renderTrackToFileAsync`'s milestones break the bake down: start there.

### Decision: a consolidated object is ALWAYS a group

"Consolidate" is only offered on a group. On a lone clip/MIDI, `consolidateWrappingClip` first wraps it in a **group of one** (the existing grouping primitive, with the nesting preserved: a sub-group if it is already inside a group) and then makes a consolidated object of it.

### Decision: editing on a double-click (right-clicking no longer modifies anything)

- **Double-click** on a consolidated object = OPEN; **double-clicking again** on the open object = CLOSE (a new bake). It takes priority over unfolding a group and over the MIDI piano roll; resolved geometrically in `handleCanvasTap` (the block stays pure presentation). The children keep their double-click once the object is open.
- **Cancelling with a rollback**: `Esc` or the arrow button (`arrow.uturn.backward.circle.fill`) at the top right of the block being edited (the click detected geometrically, in the top-right zone).
- **Right-click**: keeps only "Consolidate" (an ordinary group/clip) and "Deconsolidate" (an instance). No "Open" / "Close" / "Cancel" entry.

### Decision: explicit states on the block

A discreet spinner during the automatic re-bake (`recomputingConsolidateIDs`), then a **transient green ✓ for 15 s** when an instance is resynchronised (a timestamped `resyncedBadgeDeadline`, robust to overlapping re-bakes). For as long as an object is open, it carries the "other instances are following me live" indicator (`hasLiveMirrors`).

### Decision: the synoptic's FX are read-only outside an edit

On a **closed** consolidated object, the synoptic's FX (cards, "+" inserts, parallel branchings, branch/chain gains) are greyed out/disabled with an "Open to edit" tooltip (`SynopticView.fxReadOnly`). The mix (volume/pan/mute), the source and the stems stay interactive. Once the object is open, the instance is materialised (it is no longer `isConsolidateInstance`) → the FX are fully interactive, with no dedicated code.

### A fix: the "digit → Search field" bug (editing volume/pan)

Typing a digit into a `DragValueBox` while a search/filter field ("Search…" / "Filter…") kept the **AppKit first responder** sent the keystroke into that field: SwiftUI only gave the box a visual focus, and the global keyboard monitor (`TimelineKeyHandler`) bails as soon as the first responder is an `NSTextView`. `grabKeyFocus()` (on tap / at the start of a drag) takes the first responder away from the third-party field so that the keystroke does start the input in the box. Temporary `[MIXFOCUS]` diagnostic logs are in place until the fix is validated at runtime.

---

## Decoupling lane from track (August 2026)

### Decision: the lane is a fact of display, the track a scheduling resource

"A lane = a track" is **abandoned** as an invariant. It never aimed at the lanes: it served as a proxy for "few tracks", after the "1 object = 1 AudioTrack" model had shown that the graph's cost must not follow the number of objects. The proxy was a bad one — 30 visible lanes = 30 tracks even if three objects are playing — and it bounded nothing, since each MIDI clip added its dedicated track.

What a track **is** in this model, and nothing else:

- the only unit the root player parallelises (`numCPUs − 1` threads) — a `CombiningNode` serialises all of its `TimedNode`s onto the thread that handles it;
- two virtual input devices Tracktion creates behind its back, whose aliases swelled `Settings.xml` (see the 50 s startup);
- the only object in the engine that has an **output** (`getOutput()`), and the target of an offline render.

So it carries no identity, no shown name, no plugin, no setting.

**A single decision point: `trackSlotForKey:lane:`** (`OBJEngineCore.mm`). The policy in force is still "one compartment per lane", so the behaviour is unchanged — the decoupling is a refactor at constant behaviour, validated as such (a build + no difference in the number of tracks). Changing it (one compartment per stem, a pool bounded by the cores, a compartment reserved for high-latency objects) touches only that method.

**The constraint that does remain:** no policy may make the number of tracks proportional to the number of **objects**.

### Decision: an object's carrying track is DEDUCED, no longer remembered

`_objectLaneMap` (object → engine lane) is removed. `trackForKey:` walks the clip up from container to container to its track (`objOwningTrack`; a `ContainerClip` is both a `Clip` and a `ClipOwner`, and `Clip::getTrack()` only answers for a clip laid directly on a track). The graph is the only truth: a parallel table was only an opportunity to drift — and it drifted already, a detached object still being able to resolve there to a track it no longer lived on.

The direct consequences: `setLane:forID:` becomes "re-evaluate the allocation" (an early-out on the clip's real parent, no longer on a remembered lane); `disbandGroupFolder:` no longer has a destination lane to reconstitute, and the members come out at the container's owner; the split now only copies membership of a container, the only thing that cannot be deduced.

### What it reopens: the stems

The decoupling also removes the one reason that made the number of tracks grow with the number of objects: a **MIDI clip's dedicated track** (@see "MIDI inside a ContainerClip" below).

The stem buses have been no-ops since the containerclip switch **because** membership was expressed by moving a track, which "a lane = a track" made impossible (one track carried objects of different stems). The premise falls: "an object's track is that of its stem" becomes the natural expression again, and with it the bus FX chain, the gain, the mute, the meter, **detaching from the Main** (`setOutputToDeviceID({})`) and the stem render — all native, all already written in the disabled code. The alternative (stems = root buses fed by taps, a generalisation of the top-level aux) keeps a finer parallelism and would allow a group child's own stem, but it takes a new mechanism and makes "Σ stems = mix" rest on the PDC alignment of the taps. The arbitration was settled in favour of the first branch: @see "The stems rewired" below.

---

## MIDI inside a ContainerClip (August 2026)

### Decision: a MIDI object = a ContainerClip whose only child is its MidiClip

A MIDI clip used to live on a dedicated `AudioTrack`. That was not a choice: a `MidiClip` is not an `AudioClipBase`, it has **neither a plugin list nor fades** — so the object's chain had to live elsewhere, and "elsewhere" could only be a track, a `ContainerClip` refusing MIDI (`canContainMIDI`, `tracktion_ClipOwner.cpp`).

That refusal was the **only** lock: `createNodeForClip` already dispatches `MidiClip` from a container's internal `CombiningNode`, and `ContainerClipNode::process` passes `pc.buffers.midi` to its local player — so the MIDI does come out of the container and cross its plugin list. The engine patch `0021` lifts it in one line, in the image of `canContainAudio` just below. (The app comment "the container cannot host a MIDI clip" was **out of date**: it described the `USE_DYNAMIC_OFFSET_CONTAINER_CLIP` branch, since abandoned.)

What that passage did not say: that `pc.buffers.midi` is **the node's member buffer**, and it is the node's job to clear it. `ContainerClipNode` declares `ClearBuffers::no` — so `Node::process` clears neither its audio buffer nor its MIDI one — and its local player only *adds* into it (`NodePlayer`: `mergeFrom`). For the audio the contract is picked up downstream (`CombiningNode`, `TimedNode`), never for the MIDI: the previous block's messages left again on the next block, timestamp included, and the instrument received the same note-on on every block until it saturated. The engine patch `0026` adds the missing `clear()`, before the window guard. That defect is as old as the node; `0021` is simply what made it audible, by making the container the first thing to produce MIDI.

A MIDI object is now a `ContainerClip` with, as its only child, its `MidiClip`, and **the virtual instrument at index 0 of the container's plugin list**.

**One container per MIDI object**, and not the instrument laid on a group's container: a VSTi *writes* its buffer, it does not add into it — it would crush the sum of the group's audio children.

**The chain keeps its `ObjWindowFade`**, unlike a group's: it is what cuts the instrument's tail at the end of the object, exactly as the track's chain used to. A group, for its part, deliberately lets its FX tail ring on.

### What it repairs (silent until now)

`assignObject:toGroupFolder:` left a MIDI clip on its track: audible, but **outside the group's bus**. Consequences never reported to the user:

- baking a group that held a MIDI clip **lost the MIDI** (`renderChainForKey` only collects the container's clips) — the same for a consolidated object built on such a group;
- a send from a MIDI clip that was a child of a group was refused (its chain was not swept by the container's aux return).

### What it gains

One track fewer per MIDI clip — the last thing making the number of tracks proportional to the number of objects — and an instrument that no longer runs on **every block** of the session (as a track plugin) but only within its object's activation window. Incidentally, a MIDI object becomes an object like any other: chain, window, fades, lane, group, aux, consolidated object. **Every object in Objekat is now a clip, and only a clip.**

### Still open

**Real-time MIDI recording**: a `ContainerClip` is not an input destination. It will take recording onto a buffer track then moving the resulting clip into its container.

---

## The stems rewired (August 2026)

### Decision: a stem = a submix `FolderTrack`, membership = the track

The stem buses had been **no-ops** since the containerclip switch. The reason was single and well identified: membership was expressed by moving an object's track into the stem's folder, and "a lane = a track" made one and the same track carry objects of different stems. The lane / track decoupling lifts exactly that premise — the pool's compartment becomes **(stem, lane)**, and moving an object to another stem means moving its **clip** to the compartment of the same lane in the other stem.

The arbitration against the "stems = root buses fed by taps" alternative: its only advantage of its own (a group child's stem, independent of its group) is **moot** — the Swift model already forbids assigning a stem to a child (`assignStem` bails on `parentGroup != nil`), a child feeding its group's submix. So what was left was a comparison of costs, which the submix wins: the bus FX chain, gain, mute, meter, detaching from the Main and rendering per track are **native**, where the taps took a new mechanism whose correctness would rest on the PDC alignment.

What Tracktion does on its own: `createNodeForSubmixTrack` sums the child tracks then applies the folder's plugin list and its output; `createNodeForTrack` returns `{}` for a track that `isPartOfSubmix()`, so nothing is counted twice. **"Σ stems = mix" is true by construction**: an object takes only one path, there is no parallel branch to realign.

### Three points of implementation

- **The stem is not remembered, it is deduced** (`stemKeyForKey:`): the folder carrying the object's track **is** its stem. The same doctrine as the carrying track (@see "the carrying track is DEDUCED") — a parallel table would only be an opportunity to drift. A useful consequence: changing lane keeps the object in its stem, and an object created before its bus exists is born at the Main, where `assignObjects:toStemID:` comes to fetch it.
- **A single gesture of membership**, `moveObjectKey:toStemKey:`; `assignObjects:`, `moveObject:fromStemID:toStemID:` and `disbandStemBus:` all come back to it. `fromStemID` is ignored: where an object comes from is read off its clip, not off a parameter.
- **Detaching a stem from the Main** = `getOutput()->setOutputToDeviceID({})`. The track stays **processed** (the graph wraps it in a `SinkNode`): its meter goes on living although nothing reaches the master any more.

### What has no stem

- **A child of a group**: it lives inside the container, hence on the group's track, hence in the group's stem. Explicitly skipped by the moves.
- **An AUX**: its return is built **above every track** (`createTopLevelAuxReturns`), not inside a bus's submix — laying it in a folder would send nothing there, it would only add a silent node. Refused on the model side **and** on the engine side rather than showing a membership the audio would not follow.

### The undo hole, plugged along the way

`applySnapshot` recreated the stems' model but **never their buses**: for as long as the stems were no-ops, it did not show. Now the order matters — the buses first, the objects after, otherwise `syncAdd` assigns towards a bus that does not exist and the objects of a restored stem come out at the Main in silence. Symmetrically, a bus absent from the snapshot (undoing an "add a stem") is undone, otherwise orphan `FolderTrack`s pile up.

### What it bounds

The pool goes from "occupied lanes" to "stems × occupied lanes" — and the empty compartments are collected (`pruneEmptyPoolTracks`), so the factor is only paid where objects really live. The underlying constraint still holds: **no policy may make the number of tracks proportional to the number of objects.**

---

## Latency: the numbers are read off the graph (August 2026)

### Decision: what delays is the NODE — never a reconstitution on the model side

Two PDC bugs found a few hours apart, of different families, with the **same** cause: an alignment computed from a **model** value where the real delay is produced by the **graph**. The rule that comes out of it: every compensation is computed on `node->getNodeProperties().latencyNumSamples`, read off the node concerned once it is built.

**Patch `0022` — the send taps.** A tap is taken in the *middle* of the graph (the end of its sender's chain), whereas all the equalisation happens downstream. So the wet copy lacked that delay, and **by an amount different per sender**. The rule of the fix: delay tap `i` by `reference − tapLatency_i` and **declare** `reference` (the latency of the content node the return will be summed with); it is enough for `tapLatency_i + delay_i` to equal the declared latency for the downstream equalisation to land right, whatever the correctness of the upstream PDC.

**Patch `0023` — the lane equalisation.** `createNodeForClips` used `Clip::getPluginLatencySeconds()`, which counts only **the clip's** plugin list. Exact as long as a clip was only a source and its chain; wrong ever since a `ContainerClip` also declares the latency of its **content**. A group carrying a latency plugin was therefore not equalised with its track siblings — and since the `CombiningNode` does report the real max, it is the sibling **without** latency that came out early (≈ 21 ms at 48 kHz for 1000 samples, audible on a transient). The nodes are now built first, `laneLatency` is the max of their latencies, and each branch is padded by `lane − its own node latency`.

**Why the duplication existed**: `getPluginLatencySeconds()` is *available before* the graph is built, hence convenient. That does not make it the same quantity — and the day a clip stopped being a plain source, the two diverged in silence. The fix costs nothing: `PluginNode` knows its latency from its constructor onwards (`initialisePlugin`), so a node's properties are readable as soon as it is built.

**A consequence for what follows**: "Σ stems = mix, to the sample" rests on neither of those two alignments — an object takes only one path inside a submix. Those fixes serve the **dry vs wet** (the auxes) and **the clips of one and the same track against one another**.

---

## Automation (August 2026)

### Decision: the points are in time RELATIVE to the start of the object

`AutomationPoint = { t (seconds since the start of the object), v, c }` — the exact counterpart of MIDI
notes in relative beats. So moving or trimming an object touches **no** point.

**Why it is the structuring decision**: it is what makes the automation travel with the sound
object. An object is a thing you move, not a position on a tape — a curve in absolute time
would have made automation a property of the timeline, against the whole paradigm.

**What it costs, and it is the only cost**: every site that CHANGES the start or CUTS an object has to
realign and trim the points itself. `derivedCopy` inherits `automation` as it is — right for
copies with identical geometry (copy/paste, duplicate), wrong for the right-hand half of a cut.

### Decision: "no point = no automation", and an empty row is a FADER

A row with no point is neither stored nor encoded: the model's static value goes on ruling
alone, and the "automation to come" row is COMPUTED, not reserved. The obligatory ergonomic
corollary: a drag on a row with no point sets the **static** value and creates no
point; only a double-click creates one. Without this, "no point" would become a state impossible to
get back to the moment a row is brushed.

### Decision: the band REPLACES the content

`expandedSpan` becomes dynamic (= the number of rows shown), and automation takes precedence over a
group's children as over a MIDI clip's piano roll. The switch goes through
**`showsChildrenInline` / `showsPianoRollInline`**, not through `isExpanded` / `pianoRollOpen`.

**Why that lever**: `laneEntries` no longer emits the children of a group in automation mode, which
removes them at a stroke from ALL the geometry — rendering, hover, tap, drag, keyboard, cut, drop
target. Neutralising their hit-testing any other way would have meant touching the four handlers one by
one. **Every new layout site must test `showsChildrenInline`**; testing `isExpanded` there
names objects that are no longer on screen.

### Decision: a curve is pushed WHOLESALE, and the model is the authority

`AutomationCurve::clear` + one `addPoint` per point, with a null `UndoManager` (the undoing is held on the
Swift side); an empty list = erase the curve. A fine-grained reconciliation would cost more than
replacement for curves of a few dozen points. **Measured**: 200 complete pushes =
31–48 ms in Debug, and **zero** extra `restartPlayback` — editing a plugin's ValueTree does not
rebuild the graph.

The single wiring point is `syncPosition`, the one way through for every geometry change (a move,
a trim, a lane, entering/leaving a group). The relative time → edit time conversion is `startTime + t`
**at any depth**: a group's ContainerClip carries an offset equal to its start, so local time
= edit time.

### Decision: the curvature `c` is a PORT of the engine's, not an imitation

`AutomationCurveMath` (Swift) is the line-by-line translation of `tracktion_Bezier.h` +
`AutomationCurve::getValueAt`, checked against a C++ binary built on the engine's header. So what
the editor draws is what the engine plays, and `c` goes into the parameter curve as it is.
A consequence worth knowing: a FLAT segment does not curve (the engine returns a straight line whatever
`c` is) — the gesture refuses it rather than store an invisible curvature.

### Decision: plugin parameter curves are normalised 0…1 — a convention of OURS

Tracktion normalises the parameters of an **external** plugin, not those of a **built-in** (a
`lowpass` runs from 10 to 22000 Hz, and the engine clamps to it: a 0…1 curve would be crushed there onto
10 Hz). Hence a denormalisation at push time, against the range the engine announces, through a
cache per plugin. It is the most exposed point of the project and **it has never been heard**.

### Decision: the composed silence wins over the curve

On an object muted or left out by a solo, an EMPTY curve is pushed: the fader stays at -96 dB, and
the curve comes back as it is when the object becomes audible again. Everywhere else it is the opposite —
the curve is the authority and the static setting is neutralised, greyed out in the synoptic.

### What the project did NOT need to do

No `AutomationCurveModifier` is instantiated: the project writes straight into the parameter
curves. So the engine fix considered as a prerequisite (making `visitAllTrackItems` /
`findClipForState` recursive inside containers) was **abandoned**, for want of a consumer —
a vendored patch that is not exercised is a debt paid at the next bump, not a safeguard.

---

## An object's loop (August 2026)

### Decision: a looping group no longer has an edge — its window is a PORTHOLE onto a pattern

This is the rule everything else follows from. A looping group no longer reads as "a content with
bounds" but as "a window open onto a pattern that repeats indefinitely". So cutting such a
group gives **two portholes onto the same pattern**, not two halves of content; and a time
selection copied over it copies the content shifted by a **whole** number of periods, with the
IN/OUT bounds rebased (often negative).

**What not seeing this straight away cost**: the rule at first held only for the cut.
The time selection ignored it — copying a selection laid over a looping group gave a group whose
content was OUTSIDE its bounds, hence silent; cutting it emptied it. When the left edge advances, the
local bounds rebase by `−delta` so as to leave the IN point at its **absolute** place: that is what
keeps the phase, the engine reading `loopStart` in edit seconds.

### Decision: an audio clip loops, plays backwards and carries a speed curve, in any combination (27 December 2026)

Reverse was EXCLUDED at first, "repairable by giving the anchor a fixed point independent of
`duration`". That fixed point is the clip's ENTRY: the place of the file read at its left edge
(`sourceOffset` forwards, `sourceOffset + W(duration)` backwards). The pattern [IN, OUT] is folded in
**source seconds consumed since the edge**, `x = W(t)`, never in clip time: a speed curve then runs over
the laps without cutting them, and the laps of a reversed clip go from the pattern's end to its start.
One unit says it all, `Shared/ClipReading.swift` (pure, `tools/test_clip_reading.swift`), read by the
drawing, the trims, the cuts, the overwrites, the consolidation; the two engines have their own copy
of the same arithmetic, held to it by `tools/scenario_loop_reverse_speed.py`.

Three things follow:

- **`sourceOffset` may be negative** on a looping reversed clip: the window is longer than what
  precedes its entry. Only the pattern has to be inside the file.
- **Turning a looping clip round turns each lap in its place**: edges, seams, curves and marks do
  not move. (Without a loop, the whole window is mirrored, its curves and marks with it.)
- **The curve belongs to the window, not to the pattern**: each lap has the speed of the moment it
  is played at, and two laps may not last the same time.

### The engine patch that came out of it (`0030`)

`ContainerClipNode::process()` only knew how to ARM the local playhead's loop, never to disarm it.
Since the `PlayerContext` is taken over from one graph to the next by `prepareToPlay`, cutting a group's
loop left the container folding indefinitely. **The general rule to remember**: faced with an engine
symptom that "stays stuck" after a model change, look first at what a container's
`PlayerContext` keeps from one graph to the next.

---

## External driving (August 2026)

### Decision: the API is not a parallel layer, it calls the same methods as the interface

A UNIX socket speaking JSON-lines exposes ~105 commands. Every command calls the method the
corresponding button already calls — that is the condition for it never to lie: there are
not two paths to keep in agreement. The corollary imposed on the app's code: **not a single `NSAlert`
left outside the dialogue module**, otherwise a headless command would freeze on a window
nobody can close.

It is also what makes the API the **project's test harness**: a render through `export.run`
analysed in the CLI replaces reading meters and taking screenshots.

### Decision: the API neither READS nor WRITES the user's preferences

A script must be reproducible, and a test must leave no trace in somebody's working
session. Hence: the export no longer picks up the last manual setting and no longer persists
its own (`runExport(_:persistingPreferences:)`, false from a command); `--api` forces the server
without touching the preference; `--no-recent` stops a throwaway project entering "Recent
projects", which keeps only ten.

### Two platform traps, paid for once

- **An orphan launch argument opens the app with NO window**, silently: `NSUserDefaults`
  pairs each token starting with "-" with the next, and AppKit takes the leftover for a
  file to open. Hence the **`--key=value`** form everywhere. The behaviour predates the API
  project.
- **A socket path under 104 bytes** (`sun_path`): beyond that, `NWListener` raises nothing and no
  socket appears.

---

## The audio bridge: a sidechain across containers (October 2026)

*Branch `feature/sidechain`, engine patch `0037`. The plan, with every number and every ruling, is
`plan_sidechain.md`; this is the decision and its reasons.*

**The problem.** A plugin's sidechain input keyed by another object or stem, across stems and groups.
Tracktion's native sidechain cannot do it here: its sources are tracks (ours are scheduling
compartments with no plugins), and it travels through `SendNode`/`ReturnNode` EDGES — which a
`ContainerClipNode`, a closed local graph with its own player, lets neither in nor out.

**Decision: carry the key in a buffer that outlives the graph, not along an edge.**
- A TAP (an engine-only plugin the builder replaces by a node) records the end of the source's chain —
  post-fader, post-window, so the key is what is HEARD of the source — into a ring indexed by STREAM
  sample, the one clock every graph shares, containers' local players included. The ring is the delay
  line. It lives on the tap PLUGIN so it survives rebuilds. The tap is never a model plugin: the
  model never sees it, so the plugin-id uniqueness rule is not concerned.
- A READER replaces the `ReturnNode` at the plugin's sidechain input, reads `D` samples back and
  DECLARES a latency `X`. A source naming a track keeps the native path.
- ORDER by ranks, not by edges to taps (a tap lives inside a `TimedNode`: the trap that killed
  `LatencyMaskingNode`): each unit — a top-level object, an aux, a stem's bus, a container's child —
  gets the longest key-path below it (key = 1, data = 0); a `CombiningNode` per rank carries it, and a
  gate makes a unit of rank r wait for every ranked node of a lower rank. Pool tracks become
  `(stem, lane, rank)`, bounded by stems × lanes × ranks — never by the number of objects.
- LATENCY both ways, from the declared latencies of the graph (the node is the source of truth, patch
  `0023`): `X = max(L_d, L_s)`, `D = X − L_s`. Because `X` must be known when the reader is built and
  the tap's age only once the tap is, each tap caches the age of the previous build, the end of the
  pass checks the true ages, and `createNodeForEdit` builds again when a reader is late or
  over-declared (≤ 8 passes; none in steady state; a render converges inside its own call).

**The model stays the authority.** The key is `ObjectPlugin.sidechain` (format 19), compared and
patched on undo like a plugin's state; everything derived — validity, ranks, taps — comes from
`BridgeScope.plan` at every sync and is never stored or snapshotted. The engine's marks on a plugin
are stripped from the state the model keeps.

**The rules are one pure unit** (`Shared/BridgeScope.swift` + a JSON case table read by a Swift and a
Python test), because the user has not yet confirmed them: scope (all but ancestors, aux, Main), cycles
per scheduling unit, key edges the data order already implies are not laid, a deleted source keeps its
key, inactive.

**Not decided here, left open in the plan**: a muted group or stem still keys (Q6), keys with a delay go
silent under speed compensation (Q7), sends across boundaries (phase 2) and bakes with key sources
(phase 3) are the same bridge, not started.

---

## An ARA source: Melodyne on an audio object (October 2026)

*Branch `feature/ara-melodyne`, engine patch `0038`. The plan, with its questions and rulings, is
`ara_melodyne_plan.md`; this is the decision and its reasons.*

**The problem.** Letting the user retouch the notes of a monophonic audio object with Melodyne, inside
OBJEKAT, with the result heard in the timeline, in the bakes and in the exports.

**Decision: the ARA plugin is the clip's SOURCE, not an insert.** ARA is a protocol in which the plugin
reads the audio itself (a document, a source, a playback region) and renders it. Tracktion already models
that as an audio clip in `ara` time-stretch mode whose proxy reader owns the plugin instance. So:
- the model carries `SoundObject.araSource` (a plugin and its archive), separate from `plugins` (the FX
  chain): the chain keeps working AFTER the source, unchanged;
- ONE instance per object (Q3). An instance per sequence would have been cheaper but cannot be edited
  independently; the measured cost (about 20 MB and 70 ms per object) settles it for v1;
- the retouches live in an ARCHIVE captured from the live plugin on demand (save, copy, undo push,
  render) and written into the session (format 20). Undo never rewinds a live retouch (Q1): the archive is
  only used to re-create an instance (`ARAUndoPolicy.adoptingLive`);
- only the VST3 is an ARA source (Q2); no AU-to-VST3 twin;
- a copy gets a FRESH plugin id and is never linked (the plugin link would try to share parameters of an
  instance that has no parameters to share);
- loops are refused on such an object and on a group that loops one (Q5), because the ARA node would have
  to follow a container's local process state (the engine patch's option D, left for later); a
  consolidated object cannot carry one, because its instances share a wave that one instance's retouches
  could not leave alone.

**Renders go through the same source.** A bake, a targeted render or an export works on a CLONE of the
edit; the archive is stamped on the clone's clip (the ARADOCUMENT child of the copy is removed) and the
clone's `setupARA` restores from it, so the render hears the retouches without ever touching the live
instance.

**Offering the plugins.** The app's plugin scan reads Info.plist only and never loads a VST3 binary, so it
cannot know `hasARAExtension`. The picker therefore lists the VST3 that a file-only PRE-FILTER marks
(moduleinfo.json category "ARA Main Factory Class", else the string in the executable), and confirms at
placement by resolving the plugin in-process. A false positive (RX, Ozone, Trash, WaveShell) is refused
with a reason. Left to the user: fall back to an ordinary FX insert instead of refusing, or probe in a
child process at scan time (heavier, protects against a plugin that kills the process).

**What this costs, and what was not done.** Archives weigh about 650 KB per minute of melody; a project
with 40 sources is ~18 MB of JSON. No note overlay on the timeline, no source dragging, no waveform of the
Melodyne render (the displayed wave is the original). Reopening an inactive tab re-instantiates its
plugins from the archives.

---

## Sends on the audio bridge: one path, one rule (October 2026)

### Decision: every send is a bridge route — a tap per send, read by the aux's return

A send used to be a plugin (`ObjAuxSendPlugin`) writing into ITS OWN buffer, read by the aux's return
node: it worked for siblings of one container or one stem, and nowhere else. Widening the scope (any
object reaches any aux of its stem or of the Main, at any group depth) needs what the sidechain already
has — a buffer that outlives the graph, an order between graphs, a declared latency — so a send became a
route on the same bridge: an engine-only `ObjBridgeSendPlugin` at the end of the sender's chain, turned
into a `BridgeTapNode` in COPY mode (the node runs the plugin on its copy once per block, then writes the
ring; the signal passing through is never touched); the aux's return reads one `BridgeReader` per send, all
sharing one declared latency (`X = max(reference, oldest cached age)`, each reader delaying by `X - age`).
The aux clip lists its sends in `objBridgeSends`, written by the APP in the bridge transaction — the engine
scans nothing. Engine patch `0039`.

Why not two paths (in-scope sends on the old plugin, only the new routes on the bridge): a container's
local player splits a block at a loop end, so the old plugin's block-relative buffer is overwritten by the
last fragment (the same family as the automated-send defect, measured at -6 dB on `main`); two plugin types,
two registries and a send that CHANGES mechanism when a regrouping moves it across the old boundary would
have doubled every later increment. The price — every existing session's sends move to a new path — was
paid with a null test: the same sessions exported with `OBJ_SENDS_LEGACY=1` and normally subtract to 0 LSB.
The legacy path is deleted in INC 2.

### Decision: the scope rule lives in one pure unit, and the engine keeps no copy of it

`Shared/BridgeScope.swift` (static refusals for an `auxInput` route: `hostNotAux`, `selfSource`,
`auxSource`, `mainSource`/`stemSource`, `ancestorSource`, `outOfStem`; then the scheduling-cycle check shared
with the sidechain's keys) is read by every site through one cached index (`SendIndex`): the tools' offer,
`canRouteSend`, the inspector, the solo closure, the API. Sends and keys share ONE plan, so a send can be
refused `cycle` because of a key and the reverse. A refused send STAYS in the model (level, curve), shown
inactive with its reason; nothing is deleted by a scope change. Dangling sends (the aux was deleted) are the
one exception: purged with their automation, in the same undo point.

### Decisions of the user that shaped it

An older session's sends once silent because out of scope are LEFT TO SOUND (no migration, no
`enabled = false`). A group's mute silences its children's sends to an aux outside the group (the send's
gate is folded from the audibility composition); the group's fader, FX and fades do not act on them — the
tap is upstream, the classic "post-fader send to a subgroup". The tools offer ALL reachable auxes (still
filtered by time overlap), same group first, then the rest of the stem, then the Main. A new send starts
at -inf. A scheduling loop between two groups is refused, the reason shown. A stem detached from the Main
still feeds a Main aux.

## A send is positionable, and its place is a MARKER, not a plugin (sends rework, INC 2)

Branch `feature/sends-inc2-position` (stacked on `feature/sends-inc1-scope`, session format 22, no engine
patch). A send taps its sender's signal at one of four places: `input`, `chain` (between two plugins of the
trunk), `pre_fader`, `post_fader` (the default, and the INC 1 behaviour). Authority for the numbers:
`plan_sends_rework.md` D.1.

### Decision: a position is a marker in the chain, and the engine plugin is an anchor it follows

The trunk position is held in the MODEL by a `SendMarker {auxID}` entry in `ObjectPlugin`s (a third container
kind beside the parallel block and the FX link bin: `isContainer`, no child series, no rack, no plugin identity).
It is not an engine plugin: the engine's list held `[channelMode?|instrument?|trimIn|FX...|trimOut|fader|
ObjWindowFade|sends...]` (no trims since format 25, see "The signal view rework" below) and the one place that decides where a send plugin sits is
`applySendPositionsForKey:` (OBJEngineCore), told a position code per send (0 post, 1 pre, 2 input, 3 chain).
Why a marker and not a field on the neighbouring plugin ("after plugin X"): a marker rides every transformation of
the array (drag, delete a neighbour, copy, split, group, undo) for free, where an id reference dangles the day
the neighbour is deleted or re-keyed; and the array order IS the signal order the user sees. The price is that
every hand-rolled walk of a chain must be taught the marker (inventory in the plan, 2.0; `SendMarkerAudit` is the
net that reports an orphan, a duplicate, a nested one or one rebuilt as a phantom plugin).
`AuxSend.tap` (`SendTapPoint`) says the three fixed slots; a marker wins over `tap`; `chain(i)` counts top-level
non-marker entries; `sanitisingSends()` makes the pair consistent at load and after a delete. `tap` is encoded only
when it is not post-fader, so a format-21 object re-encodes without the new keys. A marker is top-level only: never
inside a parallel block or a bin (the bins split around it; it is not FX-link eligible).

### Decision: one owner for the position, and the envelope goes on the COPY

The position is decided in ONE place on each side (Swift `setSendPosition` / `SendPosition`; engine
`applySendPositionsForKey:`); a plugin is moved only when it is not where it should be, so a re-sync is free.
A send that taps before the fader must follow the sender's window and fades (Q-U5; its volume and pan since E-MIX-18, below): the
`ObjBridgeSendPlugin` gets an envelope source (`ObjWindowFadePlugin::applyEnvelope`, the same function, the same
sample rounding) and applies it to the node's COPY of the signal before the level; the direct signal is never
written. A rebuilt chain tail re-arms it. A sender silenced by mute, solo or a stem mute feeds no aux whatever its
tap (Q-U12): the mute is a -96 dB push onto the fader, which sits downstream of a non-post-fader tap, so
`sendIsGated` also fires for the sender itself.

### Decision: a send follows the volume and the pan, its groups' included (E-MIX-18, E-MIX-19, December 2026)

Replaces Q-U5 and Q-U1b (« neither its volume nor its pan », « the group's fader does not act »). Three tap points are left (input, a point of
the chain, the end), and a switch, `AuxSend.followsMix`. The plain case (end, following, no plugin) is still taken after the
fader, to the sample. Every other send does the work on its copy, from the MODEL's values (`OBJFollowMix.h`) and never from
the objects' faders: a fader also carries the listening, and a solo of the aux pushes the groups to -96 dB while their
children's sends must go on. One step per group on the way: its window, its fades, then its volume and pan; the group's time is
the container's own (engine patch 0064), not the folded one its child reads. In the Rust engine the same way is a chain of
`OP_SEND` nodes. An old session keeps its sound for the sends taken before the fader (they open cut); what does change
(a group on the way with a mix, a fade or an edge; plugins on a send, now before the volume) is listed at opening.

### Decision: consolidating asks about the sends that tap inside the chain (Q-U6)

A bake renders the chain: a send at `input` or in the chain would be silently destroyed. `SendBakePolicy` (pure)
names the concerned sends; the hand gets an alert (Fold to post-fader / Delete / Cancel), the API a
`mid_chain_sends` parameter (`refuse` by default). Fold and delete are an undo point of their own, taken before the
first mutation. Post-fader sends are not concerned.

Since E-MIX-08 / E-MIX-17 (December 2026) a PRE-FADER send is concerned like the others (the bake renders the fader into
the wave, the send would no longer hear the same level); it used to forbid the bake. For a GROUP the question also lists
what its children send to an aux outside it: those sends are LOST with the children, whatever the choice, so going on is
accepting it. An instance is not baked: nothing is concerned.

### Decision: every outgoing send is a card in the signal view, in a side column

Q-U7/Q-U13: the signal view draws only EXISTING sends as cards; the others are reached by "Send to..." (a menu at
a trunk insertion point, a "+" button in the post-fader slot, the timeline's "choose an object" mode). The cards
sit in a column to the right of the trunk (not stacked on the axis: three positions plus N cards would otherwise
fight for the trunk's vertical room), each wired to its anchor (input wire, a root insertion point, the pre-fader
wire, the post-fader wire). Layout is a pure function (`SynopticLayout`, tested), cards packed top to bottom
without overlap. A move is a drag of the card onto an insertion point or one of the three fixed slots; the
decision table is pure (`SendDrop`) and feeds the cursor, the band and the drop through the same
`PluginDropOutcome`. A card whose aux no longer overlaps in time stays, greyed with the reason (Q-U15). "Change
target..." re-aims a card (`send.retarget`: level, switch, position, marker, curve all move).

### Decision: the timeline's pick mode is a `RoutePick`, the sidechain pick being one case

The "choose an object" mode (sidechain source) became `RoutePick { sidechain, send }`, stored on the view-model;
`sidechainPick` is a computed shim so the sidechain strip did not move. The timeline's readers (tap, Esc, hover
veil, HUD) switch on the case. One mode, one place that arms it, one that ends it.

## Plugins on a send: a wet branch between the tap and its level (sends rework, INC 3)

Authority: `plan_sends_rework.md` D.2 (design, steps 3.0-3.12, journal). Engine patch `0040`, session format 23.

### Decision: the mini-chain lives INSIDE the send's engine plugin, and its latency ages the tap (P6 revised)

A send's plugins process the sent signal only. They are a nested `PluginList` owned by the sender's
`ObjBridgeSendPlugin`, played by a side branch of the node builder (`BridgeTapHeadNode` -> the plugins -> the
priming of the tap) between the tap and the send's level: the level acts after them (Q-U17). The dry signal passes
through the send plugin untouched, so a latent plugin on a send does NOT delay its object: the branch's latency P
is added to the tap's age (`registerTap` receives L + P) and the aux's reader, like any bridge reader, catches up.
Measured at step 3.0 (probe b) before anything else was written: with 20 ms in the mini-chain the whole export is
identical sample for sample to the export without it. A tap without a chain builds exactly INC 2's node — the
parity of every INC 2 export is section P3 of the scenario.
Why not delay the dry to match (the first sketch): every sender with a latent send plugin would have shifted its
whole stem's compensation for a signal that is not even its own.

### Decision: a send that carries plugins is materialised even when silent

INC 2 lays a send in the engine only when it is alive (enabled, above -inf or automated). A plugin needs an
instance to open its editor and hold its state, so a send that carries plugins is laid whatever its level, as a
disabled carrier that writes nothing on the bridge. Compile owns the content (which plugins, in which order), the
bridge sync owns the route; a retarget re-keys the engine plugin in place when the send carries plugins, so the
instances and their live state survive it.

### Decision: a third chain HOST, and a third ROOT walked in one place

A send's mini-chain is addressed like an object's or a stem's chain: `SendChain.hostID(sender:aux:)` is a derived,
stable id, and `chainPlugins` / `updateChainPlugins` / the selection / the drop resolver / the command API accept
it. The engine never sees it: `engineHostKey` maps it back to the SENDER, which owns the instances. An object's
plugins therefore have THREE roots — `plugins`, `instruments`, each send's `plugins` — and every walker (state
capture, undo patching, id audit and repair, automation targets, sidechain topology, copies) goes through
`SendChain.allRoots` rather than naming the roots by hand.

### Decision: leaves only, never linked, twenty

A send takes plain plugins: no instrument, no parallel block (Q-U9), no FX link bin, no send marker;
`SendChain.sanitised` enforces it at load and at every write. A send's plugin is NEVER linked (user decision of
10 October 2026): no manual link, no bin, a ⌘-drag to or from a send is a plain copy, `rewireLinkGroups` does not
walk the third root, and every copy of a sender re-keys the send's plugins. Twenty plugins per send, its own limit.

### A defect of ownership found on the way: the nested list's owner track

`PluginList::setTrackAndClip` keeps RAW owner pointers. The pool track of a clip changes when its rank changes (a
sidechain key laid on it, a stem or lane change): the mini-chain's list kept the old, pruned track and the next
insertion crashed (`dynamic_cast` on a dead pointer). `ObjBridgeSendPlugin::refreshChainOwners` is called at every
access and by `moveClipToOwner`. `OBJParallelBlockPlugin` sets its owners once in the same way and was NOT touched.

### The tail of an effect on a send follows the object's fade (Q-U18, 10 October)

Decided: the tail of an effect laid on a send behaves as on the object's chain — it follows the fade-out and is
silent past the window's end. The first build did not do it (the wet branch is processed past the clip's end and
the envelope was laid BEFORE the send's plugins: a delay rang its whole tail). The order on a send's copy is now
**plugins → envelope → level / gate → ring**, the envelope (`ObjWindowFade`'s, the one definition) being laid by the
tap node at the time the signal was made (the mini-chain's latency included).

*One envelope on every path.* Pre-fader, input and in-chain copies are taken before the object's window-fade: the
send lays the envelope. A post-fader send WITHOUT plugins stays at the end of the list, after the window-fade, and
lays nothing (INC 2 to the sample: 517 reference exports, 0 difference). A post-fader send that CARRIES plugins is
laid by `-applySendPositionsForKey:` before the fader (since E-MIX-18: its volume comes after them) and lays the envelope itself. "Carries"
= the engine's list is not empty, enabled or not: bypassing the last plugin does not go through the positioning
and must not leave a copy without envelope. `debug.send_marker_audit` knows the rule (`chain_plugins` in the layout).

*What it costs:* a send's plugins see the signal BEFORE the object's fades, like the object's own plugins (a
compressor on a send is driven by the un-faded signal). Without a fade-out the tail is cut dead at the window's
end, exactly as a trunk plugin's is — a fade-out is what makes it die smoothly.

### The cut of an aux duplicates the send's curves (10 October)

Both halves of a cut aux must sound the same: `SoundObject.duplicatingSend` copies, with the send and its plugins,
the lane of the send's LEVEL and the lanes aimed at its plugins, re-aimed at the COPIES' ids (by rank; never a
shared id, never a link). Pure; inside the cut's undo point. Before, the new half was fed at the static level and
through un-automated copies.

## The signal view rework: no trims, no FX output — a gain stage is a LEAF (October 2026)

Branch `feat/synoptic-rework` (session format **25**, engine patch `0041` on the local engine branch
`objekat-gainstage-0041`). Authority for the design, the lots and the numbers: `plan_synoptic_rework.md`.

### Decision: the chain's trims and the FX link's output section are gone

`ObjectChain.trimIn` / `trimOut` (the two `ObjGain`s that framed every user segment), their automation targets,
`debug.set_chain_gain`, and an FX link's output section (`gainDb` / `pan` / `muted`, a detached block's `local`
levels, `fxlink.set_output`) no longer exist, in the model or in the engine. Why: two fixed gain slots per chain,
drawn as boxes of their own, were the one part of the signal view the hand could neither move, copy, remove nor
put where it wanted — and the FX output was a second, different gain control living on a bin. One mechanism
replaces both.

### Decision: a gain stage is an ordinary plugin leaf

`ObjGainStagePlugin` (`objekat/OBJGainStagePlugin.h`, app code, no engine patch for it) is registered under two
type names, `objGainStage` (face "gain") and `objGainPanMute` (face "gain · pan"), with ONE parameter list
(0 gain −24…+24 dB linear, 1 pan, 2 mute) so the link mirror's match by index can never mismatch. In the model
it is a plain `ObjectPlugin` leaf (`TracktionInternal`), so every existing walker carries it with no new code:
copies, cut, FX link auto-creation and mirroring, cross-project paste, consolidate / bake, undo patching, the id
audit, the sends' mini-chains, automation (`ParamRef.plugin`). What sets it apart is only what it refuses: it is
never in the browser, has no editor and NO bypass (`gain_stage_no_bypass`; a bin's common on/off still bypasses
it with the rest of the bin), and the hand is clamped to ±20 dB. It counts in the 20-entry engine list.
An old file is migrated at load by ONE pure function (`LegacyGainMigration`): a non-neutral trim (or one with a
curve) becomes a stage at index 0 / at the end of `plugins`, an FX output a `gain · pan` stage in the bin's
definition plus one mirrored instance per attached member; presence-driven and idempotent, the load stays clean.
Proven by a null test against the format-24 build (`scenario_gain_migration.py`: every section 0 LSB).

### Decision: the send anchors are the user segment's bounds

With no trims to anchor them, the positions that used to say "before trimIn" / "after trimOut" are the bounds of
the user segment: `input` sits immediately before its first entry, `pre_fader` immediately before the fader
(after every user entry, a trailing stage included), `chain(i)` unchanged; the engine's insertion anchor is
`userSegmentEndAnchorForKey:in:` (fader → stem gain → master anchor → end). Migration lays the stages at array
INDEX 0 / the end, so a marker keeps its side of each former trim — the same signal at every tap. The roles
audit reports `segmentStart` / `segmentEnd` instead of the trims. The engine bug this exposed (a mono chain
doubled once the first `ObjGain` was gone: `ChannelRemappingNode` adding into its own input) is patch `0041`.

## The plugin editor's expert functions: presets, trims, gain match (October 2026)

Branch `feat/plugin-expert` (session format **27**, engine patch `0045` on the local engine branch
`objekat-probe-0045`). Authority for the requests and the answers: the side-session note
`plugins-expert-plan.md`; the API in `command_api.md` ("Plugin presets", "The editor's expert bar").

### Decision: presets are OBJEKAT's, per plugin TYPE, in one global library

A preset is the plugin's state XML stored under its type (format + identifier), so it works for every
format, a built-in included, without asking the plugin's own preset system. The plugin's factory programs
are offered beside them, read-only. A type's default is laid on a FRESH insertion only (an insertion that
carries a state — copy, duplicate, paste, link — keeps it). A load is a state change on the live instance
(the patched-undo path, no rebuild) propagated to every instance ACTIVELY linked to it.

### Decision (withdrawn 21 Oct 2026): no gain-reduction meter

A read-only gain-reduction display (the plugin's own meter parameter) was built, then removed at the user's
request: the bar keeps trims, compensation and gain match only.

### Decision: trims are a PROBE around the plugin, inside its node (option A)

Two gains per plugin, applied by `te::Plugin::ObjProbe` (patch `0045`), which `PluginNode::process` calls
just before and just after the plugin and only while the plugin really processes — so a bypass bypasses the
trims for free, and they are heard live and in every render with no extra node in the graph (the
alternative, two `ObjGain` leaves around every plugin, would have doubled the engine list's 20 entries and
every walker's work). The engine keeps one `OBJProbeState` per plugin KEY, shared by whatever instance
carries the key now: a rebuilt instance gets a new probe on the same state, so its trims hold; a render clone
gets a probe on a COPY of the gains (found by `EditItemID`), measuring nothing. In the model they are two
optional fields of `ObjectPlugin` (absent when 0): every copy that rebuilds a plugin field by field carries
them through `withTrims(of:)`; an undo that differs only by trims is patched. Not automatable (asked).

### Decision: the gain match measures what was PLAYED, K-weighted, and moves the COMPENSATION only

The same probe accumulates the K-weighted energy (BS.1770, the coefficients of `OBJLoudness.h`) of what enters
the plugin before its input trim and what leaves it AFTER its output trim, in 100 ms sub-blocks into a
lock-free ring, only while the editor bar is shown, only while the plugin really processes (not in OBJEKAT's
bypass, not while its own bypass parameter is on) and never in an offline render. The match is one click
during playback: compensation = Lin − Lout over the last 5 s (gated at −70 LUFS, at least 1 s of signal).

Revised on 20 October 2026 (format 30): the match used to set the OUTPUT trim, so the coupled gesture made
afterwards fought it. There are now THREE separate gains — input, output, and a compensation after the output
trim (`compensationDb`) — the coupled gesture moves the first two and keeps the third, the match sets the third
and nothing else. A bypassed moment adds nothing to the window rather than resetting it (asked: no reset). Measuring what was played rather than rendering
offline keeps it instant and honest about the material the hand is actually listening to.

## A channel choice on each cable (October 2026, session format 31)

The stereo → mono fold used to be a property of the one-input plugin it fed (`ObjectPlugin.monoFold`): one
choice per plugin, drawn on the wire in front of it, and nowhere to say it on any other cable. It is now a
choice of the CABLE.

### Decision: the choice is an entry of the series, not a field of a plugin

A **pick** (`ObjectPlugin.channelPick`, `ChannelPick {mode}`) is a fourth container entry beside a parallel
block, an FX bin and a send marker: it has an id of its own (the engine's key) and no plugin identity, so it
is never compiled as a plugin, never listed, never counted as a card. It stands in the GAP before the card of
visible index `i` (`ChannelPicks`), ahead of the send markers. Reading rule for the cable entering plugin
`P`: the pick of the gap, else the inherited `monoFold` of `P` (read only), else `MonoFold.whenUnset`. A format
30 file opens as before; a plugin's key is only ever cleared when a pick takes over.

### Decision: one pick per cable, the upstream one wins, the head of a stereo clip is the file's

Gaps merge when a card goes: the upstream pick stays (`ChannelPicks.sanitised`). A pick at the head of a
stereo audio clip's root is turned into `channelMode` (one menu, not two). A pick on a cable already made mono
is kept silently (inert). A one-input plugin right after a pick is told `left` by `ChannelPicks.engineFold`,
so the engine lays only the OUT half of its fold (L = R already).

### Decision: the widths are computed once, the signal view and the API read the same numbers

`SynopticWidthFlow` records `widthAt` / `pickAt` per `CablePoint` (series id, index);
`EditViewModel.widthFlow` is the single computation the bound view and `chain.cables` use. FX bins carry their
picks in the DEFINITION and every instance; a cable inside an attached bin is written through the definition
(`reconcileFXLinkMembers`), a manual ⌘-link does not carry a cable's choice (Q4).

### Decision: the signal view names a cable point on each segment, and draws a pick on ONE of them

`SynopticLayout.Cable` carries an explicit `point: CablePoint?` (hover → the right-click menu,
`SynopticWidthFlow.menuAt`: nothing on a mono cable, Left / Right / Sum into a one-input plugin, the four
elsewhere) and `drawsPick`. Several segments can name the same point (the fork and the head of a branch, a
tail and the merge, the cable into a bin and the bin's own head); exactly one draws its pick, so the shape
(the sum's V, the cross on the channel not kept) is never doubled. That segment is the one that ENTERS the
element the point stands before; at a series' TAIL it is the one that LEAVES the last element, so that the
mixer's own copy to stereo (`.trunk`) can still be drawn on the wire after it. A pick right before a plugin
that takes a pair draws both changes on its one segment (`WireLook.splitsAfter`). The head of a stereo audio
clip keeps the file's menu (`fileLevelPoint`).

## MIDI groups and the chains of the inputs (October 2026, session format 36)

Plan and the step-by-step record: `docs/plan_groupes_midi.md` (E0-E12, with every divergence).

### Decision: a group is the instrument host, and the notes rise to it

A GROUP can carry an instrument. The notes of an EMPTY MIDI clip (no instrument of its own) rise to the first ancestor
group that carries one; with no such ancestor they are silent. This is the engine's natural behaviour (the instrument sits
at the head of the container's chain), so there is no routing to write. Consequences, all enforced by ONE pure rule
(`GroupInstrumentRule`) behind ONE door in the view-model (`EditViewModel+GroupInstrument`): below an instrument group
there is no audio clip, consolidated instance, aux, second instrument or audio input — the aux because
`createAuxReturns` sums the return into the container where the instrument would overwrite it. A refused gesture
is refused WHOLE, before its undo point (`invalid_state`, `details.reason` on the API). There is no migration and no
dormant instrument: no project recorded MIDI before this, and a file that breaks the rule is not repaired on read — the rule
governs gestures, not reading.

An empty clip is muted by the clip's NATIVE mute, not by a fader (a group's fader would not stop the MIDI crossing a
sub-group): silence is effective when the clip OR a group between it and its host is silenced. Its FX are compiled but
DISABLED on the engine side (an external FX erases the MIDI buffer after processing and could eat the notes before the
host); the model keeps the user's choice (`isChainPassive`, `engineEnabled(_:onHost:)`). The engine patch `0049` closes the
notes that outlive a window or a mute. A zone no longer plays its own take through a hidden-track instrument: the take is an
empty clip heard through the zone's instrument, like any other.

### Decision: an input's chain is heard, never recorded — and it is mounted only while it matters

The recording is taken from the device, BEFORE the input's hidden track, so FX there are listening-only by construction. An
input's chain (`InputChains`: FX for a card input, one instrument for a MIDI input) is a PROJECT setting, an optional
key of format 36 (no bump: an older build ignores it), in the undo and parked with a tab. It is addressed by a stable
host id like a stem's, so `plugin.*`, the signal view and the editors take it with no new family.

The cost rule is **lazy mounting**: the engine instantiates a chain only while its input is heard or the chain is open (a
popover, an editor, a script). `syncInputChains` is the one function that decides, idempotent, called by every event that
can change the answer; unmounting first CAPTURES the live states into the model. A project with five input instruments
does not load five instruments. A MIDI device is targeted at the hidden track only while heard, because a device has one global
monitor mode and several targets are allowed (a zone and an input can use the same device). An absent input keeps its chain,
dormant. The render clones are stripped of the hidden tracks (`stripHiddenTracksFromRenderCopy:`), so no render ever
reinstantiates them.

The engine's Edit outlives the project, so session state it holds (which MIDI inputs are heard) is cleared by the
load door (`setInputChains`), not left to the next project.

### Decision: a chain is COPIED by the drag-and-drop of an input, nowhere else

Dropping an input on empty room makes a zone with an independent copy of the input's FX or instrument and the FX behind it
(new ids, live state or the model's, no parameter link, a FX link bin flattened). Dropping it on an existing group, even an
empty one, only changes its source (M-MID-11, December 2026: before, an entirely empty group took the copy too). Choosing the source in the synoptic's menu copies nothing, and
recording never does. Changing one side afterwards leaves the other alone: the input is the model of a setup, the zone is a take of it.

### Decision: a MIDI input's chain is [instrument, FX]; no engine patch

The FX behind an instrument are `MidiInputChain.plugins` (optional key of format 36, read leniently), mounted by the same
compile after the instrument; the order was proved by measure (scenario M7) so no patch was needed. The instrument is read by
HOST (`chainPlugins` / the instrument slot), so the synoptic, the editors and the drop doors see an input like a stem.
Moving the instrument off an input cuts its listening. The MIDI listening level is an ObjGain after the chain, remembered by
identity, not saved.

### Decision: inputs are rectangles like the stems, one popup at a time

The Inputs tab draws every input as a strip sharing `StripStyle` with the stem strips; the old « FX » button and instrument
button are gone. A click opens a popup (`openInputStrip`, one at a time, closed with the tab) holding the synoptic of the
chain; the open chain is held mounted (lazy mounting is unchanged). `PluginStripDropDelegate` is the one drop delegate of the
stems and the inputs. `InputsPanelView.enableBar` is kept (lot D).

### Decision: the computer keyboard is a real MIDI input, created once; the MODE only decides who feeds it

« Computer Keyboard » is a Tracktion virtual MIDI device created at launch and never again: a change of the device list
destroys and rebuilds every input instance (`midiDevicesChanged`), which would cut a live monitor or a recording, so the mode
(keys = notes) is a flag of the app and never touches the engine. Being a device, it needs no special case anywhere downstream:
the Inputs row, the drag onto the timeline, arming, recording, the instrument and the speaker are the existing ones. The
virtual device list now lives in memory unconditionally (`OBJPropertyStorage`), so the device leaves nothing in
`Settings.xml`; its internal name is a constant, never shown (`MidiInputInfo.displayName` localises it). Notes go straight into
the device, never through "All MIDI Ins" (which is the physical devices').

The routing is a PURE function (`ComputerKeyboardMap.route`: keyCode, modifiers, repeat, mode, held notes, octave → pass
through / swallow / note on / octave), called by the key monitor and by `midi.keyboard.key` alike. Three rules: keys are read
by PHYSICAL keyCode (what a key means and what it types are two questions); a key is taken only with no ⌘⌃⌥⇧, which is what
keeps ⇧ + letter free for the tools; the note-off comes from the table filled at the press, never from the octave of the
moment. The monitor takes these keys BEFORE a plugin window is served (one plays from a plugin window in front), but after our
text fields, the claimants of the keyboard and the plugin browser, synchronously (no run-loop turn of latency), and the release
is read first of all so no early exit can hang a note. Cost accepted: with the mode on, `s f e p t m` need ⇧ (a tool taken with
⇧ is the LOCKED one) and `l` is the loop button or ⌘L; no keyboard shortcut turns the mode on, because the letters are what it
takes.

## Recording through a loop (November 2026, engine patch 0050, session format 37)

Plan, decisions and the step-by-step record: `docs/plan_enregistrement_audio.md` §6. What follows is WHY.

### Decision: the recording has its own clock, and the loop is not allowed to touch it

A recording is a file (or a MIDI capture) written against a time axis. Stock Tracktion writes it against the play head's
UNLOOPED clock and rebases that clock whenever the loop changes, so a loop switched on under a recording either ended it or
shifted everything after the change, and a punch-in during a play that was already looping got the unlooped clock N laps ahead of
the looped position it was told (a file entirely silent for the length of the press). The patch gives the recording a clock of
its own: armed at the press, anchored by the AUDIO thread at the first block played from then on (to the head's looped position),
then one sample per sample of the reference stream, whatever the loop does. What the head did is a JOURNAL of
`(clock, timeline)` pairs, one per discontinuity, written in the process callback into a lock-free fifo and drained on the message
thread. The file, the MIDI stamps and the journal are in one domain, so "what was recorded where" is arithmetic on the journal and
never a measurement. The punch-in defect is therefore fixed de facto by the clock and by one more line (a take no longer starts at
the loop's start); there is no dedicated punch-in fix.

### Decision: one file, many takes — the takes differ by `sourceOffset`, never by cutting

An audio recording through a loop is still one continuous file per input. Each pass that crosses a zone's window becomes a clip with
its own `sourceOffset` on that one file. Nothing is cut, nothing is renamed, and the arithmetic is the same as the linear take's
(`RecordLoopPlanner` is `RecordTakePlanner` with one segment per pass; with one segment it IS `RecordTakePlanner`, asserted).
The group is never extended: the window is the zone, and the loop is independent of it.

### Decision: MIDI gets the same shape — one immutable sequence, a window per take

The MIDI counterpart of "one file" is ONE sequence of the whole capture (`MidiSequence`, kept in `EditViewModel.midiSequences`, outside
the undo, written only while a clip names it). A take is an ordinary `.midiClip` holding only the notes of its window plus a
`MidiSequenceRef {id, offsetBeats}`. The window resolves again ONLY when the clip's edges move (`applyTrim`, `updateDuration`), which
is what an audio clip's edges do to its file. The alternative — every take owning all the capture's notes with handles — multiplies the
notes by the number of passes; the alternative of cutting the notes per pass loses what an edge pulled out should reveal.
**The first edit of the notes detaches the take** (the `midiNotes` setter): a take that was edited is the user's own and must never
change because another take is trimmed. A reference also carries a transient `signature` of the notes it resolved to
(`SoundObject.liveMidiSequence`), so any site that rebuilds notes without knowing about sequences (a delete of a time range, a heal,
a bake) degrades to a classic clip by itself instead of resolving a stale window; the signature is not written, it is recomputed at the
load. Only the two cut sites of `Cut` keep an exact offset (the right half looks through the same sequence from `offset + cut`).

### Decision: the loop under a recording is applied at once, except the ruler's bound drag

A loop edit made during a recording used to stop it. It now goes to the engine immediately (⌘L, the loop button, the API), with the
exception of dragging a bound on the ruler, applied on RELEASE: a drag produces one value per mouse move, and each would put a jump into
the journal. A region under 250 ms is ignored (the last valid bounds are kept) and a loop shorter than that records linearly. The loop never
enters the undo (it did not before, and a recording that undid a loop would be incoherent). The relay is a hook on the model
(`loopRelay`), not a SwiftUI `.onChange`, because the headless mode has no view.

## An input card other than the output card (November 2026, no engine patch, lot D)

Branch `main`, nine commits (steps 0-8; `8815a3c5` is step 0). What follows is WHY.

### Decision: ONE private aggregate, built by us — never JUCE's combiner

JUCE can already aggregate an input and an output device (`AudioIODeviceCombiner`), and that is what crashed with AirPods: the switch to the
call profile makes CoreAudio retire and republish both devices while the combiner's own thread is inside the opening. Choosing an input card
therefore never reaches it. The engine creates a PRIVATE aggregate (`Shared/OBJAggregateDevice.h`) — the input card FIRST, so the input
window is `[0, N)` and the output starts at the input card's own output channel count `J`; the output card is the master clock, the input
card drift-compensated — and hands JUCE ONE CoreAudio device. Probed on real cards before anything was built
(`tools/audio_aggregate_probe.m`, `tools/probe_aggregate_real_cards.py`: 11 properties verified, 900 s with no glitch; NOT proven: the
signal through it, the latency — the microphone permission is the user's). Consequence accepted: JUCE hands the callback PACKED active
channels and Tracktion indexes by packed position, so an aggregate with `J > 0` describes its outputs over the packed range.

### Decision: the aggregate has no name, anywhere

Every surface says the OUTPUT card's name (lists, `audio.status`, the title bar, the channel names), `Settings.xml` is filtered at
`OBJPropertyStorage::setXmlProperty` (a launch must never find a device that exists only while the app runs), and a recording's card
signature carries the REAL UIDs. It is created PRIVATE (not published to other applications) and destroyed on every exit path.

### Decision: the output decides the frequency; the input follows or is refused

Same doctrine as the project's sample-rate policy: the card the user listens on decides. The input card is asked to align (a CoreAudio
nominal rate is the card's for every application — the cost the output's own change already has) or the choice is refused with a message
naming both rates. Never a silent resampling, never the output following the microphone. Pure, `objDecideInputRate`.

### Decision: a Bluetooth microphone is a state machine, and absence is judged by UID after a quiet second

Opening a headset's microphone provokes CoreAudio into retiring and republishing its devices in bursts: an aggregate built during that
holds devices about to vanish. `OBJBluetoothInputMachine` (closed, stabilising, open, failed: 1 s of calm, 6 s cap) waits, the engine
provoking the switch with a throw-away IOProc. For the same reason a card is "gone" only when its UID is missing from a list that has
been stable for a second (`OBJAbsenceJudge`); a card that leaves during a recording ends it with the take KEPT, one notification, and
the choice goes back to the output card's own. Nothing switches back when it returns: the user chose once, the machine does not guess.
Both pure, in `Shared/OBJInputCardPolicy.h`, driven by a fake clock in `tools/test_input_card_policy.cpp`.

### Decision: the choice is a UID, remembered by the menu and never by a script

`pref.inputDevice` (`AudioInputDevice`) holds the user's choice; the API's `audio.set_input_device` never writes it, as for the output
(`AudioOutputDevice`) — a script must not change what the next launch does. `--virtual-audio` never becomes the remembered choice either.
The menu is the shared `TreePickerPopover` (a native `Menu` closes on every click and one sets a card, then a rate, then a buffer), its
rows pure (`Shared/AudioMenuModel.swift`). The title bar says nothing of the input card: it carries the device in use, the input is not.

## The feedback of 4 November 2026 (lots L1-L11, no engine patch; plan: `docs/plan_retours_2026-11-04.md`)

### Decision: the audio menu is a tree whose branches open INLINE, one at a time

The wrench's menu was a flat list of always-open sections, one long column with many cards. The shared `TreePickerPopover` (the
sidechain picker's) gains BRANCHES: a row that only opens and closes its children and is never chosen, showing the current value
at its right (`TreePickerNode.branch(…, detail:, startsOpen:, children:)`), with an accordion (`TreePickerModel.toggled`) and the
choice not to open the branches that hold a ticked row (`opensCheckedBranches: false`, which the sidechain never passes, so it is
unchanged). Four folded lines: output, input, sample rate, buffer. Not cascading flyouts: a popover is ONE window, child popovers
would need hover timing and close on focus changes, and inline keeps the scroll and the row style. A choice keeps the popover and
its branch open, which is why the shared picker replaced the native `Menu`. A note (no card, rate not available) opens its branch.

### Decision: during a recording, the zone's previous takes are REALLY one lane down

The take being recorded needs an empty lane to be drawn on. A display-only offset would be a transient lane per zone inside
`buildLaneEntries` and `childLaneCount`, read in 64 places; so the shift is a model change, made at the press inside the undo
point `beginRecording` already pushes for the mutes (⌘Z after the stop takes it back with the rest; a recording with no take gives
it back). Through a loop each finished pass that crossed the window pushes the takes one more lane down and leaves a GHOST of the
pass, so the layout is the final one, built as it grows; a ghost shows only on a row the open zone reserves. The planners read the
children with the shift taken off. Undo is refused while recording (the bookkeeping counts on the stack not moving).

### Decision: a loop recording leaves one undo step per pass

The file (or the MIDI sequence) is one for the whole recording and every take only names a window of it, so removing a pass's lane
loses nothing: ⌘Z takes the LAST pass away and leaves the zone as it was when the pass before was the last one, the next ⌘Z the
one before, and the remaining takes can still be trimmed into the rest. The undo stack holds 50 points: the passes beyond 16 merge
into the first step (`RecordLoopPlanner.passSteps`). A recording with one pass stays ONE point.

### Decision: the picture of the take in progress is simplified, and cannot touch the recording

The red block shows what the take has drawn so far — the notes played (a MIDI zone), the loudness of the input (an audio zone).
Not the file's waveform: the file is not readable until its header is rewritten, and a precise display is not worth a risk to the
take. The engine keeps a fixed ring of note events per MIDI device while a recording runs (producers only TRY the lock and drop
the event if it is busy, so a MIDI thread never waits) and a separate peak accumulator per input channel (reading it takes
nothing from the Inputs tab's meters); the tick drains both at 30 Hz into a pure `RecordLiveCapture` per zone. A pass that leaves
a ghost keeps its capture with it. If a tick is missed, a pixel is missing; the recording does not know the picture exists.

### Decision: a MIDI input's meter says the notes in blue and, with an instrument, the instrument's output

A MIDI input carries notes, not a level: without an instrument the row shows a few pixels of the keyboard button's blue while
notes arrive (never a bar that fills); with one, the bar is the instrument's OUTPUT (before its FX and the listening gain) with
the same mark above it. The engine's per-plugin level read 0 whenever the transport was stopped; an input's hidden track is live
while it is stopped, so the condition is skipped for an input host (the host the caller names — an instrument has no owner entry).

### Decision: an aux sends, to an aux of its own level or above (lot C, 6 December 2026)

An aux may send to another aux (a reverb into a delay). The scope is the one of any send (its stem or the Main, any
depth) with ONE added refusal, `auxDescends`: an aux does not send into an aux that sits in a group of its own level
or deeper (the group would have to run before the aux, and in its scope an aux runs after every non-aux unit, so the
send would always close a loop). A sender at the top level is looked at within its own stem (an aux of a stem reaches
the aux of a group of the Main, which runs after it). Everything else — a loop, a stem, a send in a closed group —
is judged by the same `BridgeScope` as for an object.

**Why no rank.** Between two auxes of one level the order is implied by the data (a send from A to B means B reads
A's output): the plan gives it NO rank and NO gate edge (weight 0), so a chain of auxes never costs a rank, a gate or
a pass. What the plan cannot give is the order of the two RETURNS in the engine's graph: both are sibling branches of
one summing node. That is the job of the engine patch **0053**: an aux return takes the auxes of its level that feed
it as ORDERING inputs (awaited, not consumed) and `createAuxReturns` mounts the returns in a stable topological order.
A loop that the plan never lets through is ignored there (never a blocked graph). With no aux-to-aux send the graph is
the one of 0039, node for node.

**Why a refusal of its own.** The old `auxSource` refused any aux sender; it stays for the KEYS of a sidechain (an aux
is not the source of a key), but a send from an aux that would descend into a group needs a reason the user can read:
`auxDescends` (fr / en / es texts, `send.reason.auxDescends`). The text of `send.reason.auxSource` went away.

**Solo.** An audible sender opens the auxes it sends to, an aux included, a directly soloed aux too (a fixed point
over the chain): soloing A also lets B be heard, and what B feeds in turn (the user's decision of 7 December, replacing
an earlier reading where A alone was heard). The solo DIRECT of an aux also hears the whole chain that ends in it, wet
only: the auxes that feed it and their senders are heard through the send that leads to it, never dry.

**The Aux tool and the aux.** By default an aux block has NO send button under the Aux tool (a rare use must not
overload it). As soon as the aux holds a send entry — made from "Send to…" in its signal view, where its departures
live (cards, position, plugins on the send, offered by `sendOfferAuxes`) — the buttons appear on it and the aux-to-aux
wire leaves the first one, exactly as for any object; with the last send removed they disappear
(`SoundObject.showsSendButtons`). Session format **42**, no migration (a build before 42 keeps such sends written and
silent).

### Decision: what stays of an extension is still a process, and the project only names it

An extension's tool is one launch per click, its permanent panel one process for as long as it is open: the socket, the
declared panels and the menu's launcher serve them, nothing is run inside the app. What an extension keeps in a project goes
through the app (`extension.data.set`), so that it is undone with the objects and written back untouched when the extension is
not there. A project holds a folder's NAME, looked up among the installed extensions, never a path. A process shows a token to
reach its data; when the document changes its token is void and its connections are cut, so that a late write cannot land in
another project. The key `extensions` was added within format 57: a build before it ignores the key and loses it at its next save.

### Decision: the Rust engine by default, Tracktion behind a switch (27 December 2026)

Asked by the user, before the listening was done. The switch is the MACHINE's, never the project's: a session file says nothing of an engine, and
both open it the same way. It is read once, when the session is built (`AudioEngineChoice`), because there is one engine per process and nothing moves a live
document from one to the other: hence "at the next launch". Only a choice made by hand is written, so the default can change again
without a migration. `--headless` follows the setting too (M-APP-12: an export without interface gives the window's file), which is why every
test tool says `--engine=`: without it, a scenario would follow the user's setting. A build whose Rust engine would not start is still reached
with `--engine=tracktion`.

### Decision: Tracktion removed (28 December 2026)

Asked by the user. OBJEKAT's own engine is the only one: no switch, no Settings window (it held nothing else), no `--engine`. JUCE becomes a direct
submodule (`JUCE/`), at the same official commit; the series of engine patches, the fork's tooling and every test that read the inside of Tracktion
are gone. `OBJEngineCore` keeps its name and its interface, now implemented by `RustEngine/OBJRustEngine.mm`; what the catalogue, the plugin windows and
the engine share is in `OBJEngineShared.mm`. Every call that only pushed a value of the model to Tracktion was removed from the view-model: the engine reads
the document.

Kept on purpose: the names Tracktion left in the session files (`TracktionInternal`, `4bandEq`, `objGainStage`…), which are data, and the engine's rules that
reproduce its sound. The tag `avec-tracktion` is the last commit that builds with it; it points at an engine commit the public fork does not have
(patch `0067`), whose sources are kept by the author.

### Decision: a shader engine in the app, its languages in extensions (28 December 2026)

Asked by the user: Hydra is an extension, and another shader language can come the same way. Unlike the other extensions this one is
not a process: a card asks for its uniforms at every frame, and an exchange between two programs per frame and per card would cost
the frame rate. The app reads a JavaScript compiler and shuts it in JavaScriptCore, with no file, network, page or API, one world per
card, one second at most. Everything that must be the same in the preview and the export (the Metal drawing, the image memory, the
knobs, the curves) stays in the app; what depends on the syntax (has it a memory, can two codes be joined or mixed) is asked of the
language. The session format does not move: the case is still written `hydra`, with its key and `hydra.mix`; a card of another
language carries `language`. Without its language a card is kept whole, greyed, and lets the picture through; it is never replaced by a
baked image, which would hide that something is missing. The user's own models stay in the app's preset folder, out of the extension's
reach.

### Decision: one engine, several advances, and outputs by pair (« Latence complexe », 29 December 2026)

Asked by the user (E-AUD-07; the rules are in `docs/spec`). The engine already had a direct path (what is heard live, at the card's
block) and one session computed ahead. It now has one stage per latency chosen: a stem that leaves by the card is a root of its own,
read at its own advance, and the callback adds up the roots by pair at the same instant of the project. So a latency is only WHEN a
sample is computed, never which sample: the stems stay aligned, a take keeps its place, an export knows nothing of it. A stem whose
latency is under the inputs' is computed with them, at the earliest. Changing a latency or the option makes another player: the sound
goes down and comes back up in a few milliseconds, tails cut. A pair is opened the first time a project goes to it, and never closed
again: opening a card's every output for the sake of one would cost the many-channel cards of those who never use it. A stem out of
the Main stays in an export, as before.

## MPE: the curves are on the notes, the channels nowhere (31 December 2026, session format 60)

Asked by the user (rules M-MID-31 to 34). Built in, not an extension: an extension is a process apart, too slow for the sound,
and cannot add to a note. A note carries its bend, pressure and timbre as `AutomationPoint`s, in beats from its own start, and a
clip an on/off flag. **No channel is written**: it is a means of transport, not something the user decides. They are handed out
twice, as Tracktion does: within a clip when the document is read (`midiNode`: the channel silent for longest, so that the tail
of a note is not bent by the next), then at the instrument (`Player::seat`), which alone knows that two clips sound together.
Beyond fifteen notes the oldest stops, where Tracktion makes two share a channel: a note cut short is better than two that bend
each other. Objekat sends the bend range (RPN 0, 48 semitones) on each channel at its first use after a start, but NOT the MPE
zone message: a synth that receives it lets go of every note, tails and live playing included. So the instrument has to be in
MPE mode by itself. The curves are sampled when the document is read, 3 ms at the closest for the bend, 6 for the other two.

## Tempo: a map in the model, one tempo for the notes, the map for the plugins (31 December 2026, session format 61)

The project carries a `TempoMap`, a group may carry its own (`SoundObject.ownTempo`: the map and the absolute instant of its
bar 1). A MIDI note stays in crotchets; what it is counted in is the frame of the nearest group above that has a tempo, or
the project's (`tempoFrame(of:)`). The engine counts the notes at ONE tempo: the document laid for it has each note at the
instant its map gives, the turns of a looping MIDI clip written one by one.

The map itself goes along for what READS the tempo (`ProjectDocument.heardTempo`, never saved, and each group's `ownTempo`).
In the engine each plugin instance holds the map of its object (`Plug::tempo`, `tools/moteur-rust-proto/tempo.h`), and the playhead
answers from it: position, bar and tempo at the start of the block. The time in seconds and in samples stays the project's. The loops of a
group that has its own tempo, and of those above it, fold the position back; the loop of a group without one does not. A plugin
in another process has no map: the app sends it the answer with each block. Melodyne has one musical context per map. A render of an object
alone carries the map of its place (`rustRenderContent`). With one tempo and no group tempo, no map is laid.

For the picture, a code computes its beats as `time * bpm / 60`. With the tempo of the instant, a ramp would make them skip: `bpm` is
the mean since the code's `time` 0, so the beats fall right (`VideoBeats.bpm`).

A consolidated content keeps the map it was rendered with (`countedIn`, in its sidecar):
opened elsewhere it gives the same sound. Proofs: `tools/scenario_tempo_map.py`, `tools/scenario_group_tempo.py`,
`tools/scenario_tempo_plugins.py` (a probe writes what it is told into an export), `tools/test_video_time_map.swift`.

## The phases to come — decisions to take

*The three entries that stood here are settled and were removed on 2026-08-31: fades and automation
are delivered (the sections above), `AVURLAsset.duration` moved to an async `asset.load(.duration)`,
and the rendering of the timeline blocks moved to SwiftUI's `Canvas`.*

- **Real-time MIDI recording** — a `ContainerClip` is not an input destination: it
  will take a buffer track then a move of the clip. It is the only step of the MIDI plan left
  open.
- **Multi-threading the containers** — feasible, set aside. Three obstacles not to underestimate: a
  pool of real threads per container (unthinkable with "1000 groups"), nested pools,
  and propagating the sound card's `AudioWorkgroup`. Only to be reopened if a profile shows
  that a GROUP is saturating a core.
- **Rendering from the live graph** — the only way to stop freezing the interface at bake time, since
  the cost is the instantiation of AudioUnits and it cannot leave the main thread
  (see "instantiating an AudioUnit is THE cost"). It is what `freezeTrack` does natively.
