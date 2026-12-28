# Continuity memo — OBJEKAT

Loaded automatically at the start of every session, so it stays SHORT: the current state, the rules, the
traps. The story of each feature is not here.

| To know | Open |
|---|---|
| the project, its concept | `README.md` |
| why a feature is built the way it is | `OBJEKAT - claude project/docs/architecture_decisions.md` |
| commands, launch arguments, scripts | `OBJEKAT - claude project/docs/command_api.md` |
| a language of image effects as an extension (Hydra) | `tools/scripts/hydra/README.md` |
| the vocabulary, FR → EN → ES | `OBJEKAT - claude project/docs/glossary.md` |
| the engine patches | `engine-patches/3.5/README.md` |
| a feature's plan and journal | `docs/plan_*.md`, `OBJEKAT - claude project/docs/plan_*.md` |
| the dated history of every change (July → December 2026) | `OBJEKAT - claude project/docs/continuity_memo_history.md` |

**Before touching a feature, `grep` the history for it** (its name, its main function): it holds the traps
found on the way, the measurements and what was never seen or heard. Never load it whole (370 KB). Its
entries are true for THEIR date only. When a note and the code disagree, the code wins.

**Keeping this memo short**: a finished piece of work adds here ONE line at most, and only if it leaves a
rule or a trap that applies beyond itself. Its story goes to the commit message, its plan, and
`architecture_decisions.md` when a decision was made.

---

## Current state (checked 22 December 2026)

- `main`, open source at `github.com/nicolasvair/objekat`. Session format **57**
  (`SessionSchema.formatVersion`), waveform cache `.wfc` format 4.
- Engine: Tracktion 3.5 + JUCE 8 in the submodule `tracktion_engine/`, pointing at the fork
  `nicolasvair/tracktion_engine_for_objekat`, branch `objekat-patches-3.5` (`f8e9fefeb61`, up to `0067`). 64 patches in `engine-patches/3.5/`, `0001` → `0067` (`0004` and `0010` are set aside in
  `pending/`; `0063` was never published: it became `0067`; `0067` is NOT on the fork yet).
- The next free number is `0068`. Publish a new patch on the fork before pushing a `main` that points at it.
- **Never `git push --mirror`**: a local graft (`refs/replace/`) hangs the private pre-publication history
  under the public first commit. A copy is in `../objekat-historique-avant-greffe-2026-09-04.bundle`.
- In the local clone `tracktion_engine/`, never delete the branch `objekat-patches` (old 3.2 base): it is its
  only copy.

- **Two engines: Rust by DEFAULT**, Tracktion by the switch in Settings (⌘,), read at launch (`AudioEngineChoice`). `--engine=rust|tracktion` wins over
  the setting: a test always says its engine, or it follows the user's. The Rust one: `tools/moteur-rust-proto/` + `objekat/RustEngine/`, built by `cargo` in the Xcode build.
  It reads the DOCUMENT, not the calls: a state the model does not carry must be laid on its copy (`EditViewModel+RustEngine`).
  Follow-up and tests: `OBJEKAT - claude project/docs/branchement_moteur_rust.md`. A change of sound is made in BOTH engines.

## Working rules

- **Seeing and hearing belong to the user.** Verify what can be verified with no screen (a build, a headless
  scenario, an export re-read), then say explicitly what has NOT been seen or heard. No testing by screenshot.
- **Crash or reported problem**: `python3 tools/diag_latest.py` first (sessions in
  `~/Library/Logs/Objekat/sessions/`; `list`, `show <session>`, `--oslog`). The journal is off by default
  (menu OBJEKAT ▸ Diagnostic).
- Only `xcodebuild` is the authority; SourceKit's "Cannot find type … in scope" is noise.
  `xcodebuild -project objekat.xcodeproj -scheme objekat -configuration Debug -skipMacroValidation build`
- **AGPLv3** (inherited through JUCE): every new dependency must be compatible. In doubt, ask. The legal text
  in `objekat/Resources/Credits.rtf` stays in English and in step with `NOTICE`.
- **Ad-hoc signature, no team, on purpose** (`CODE_SIGN_IDENTITY = "-"`, `DEVELOPMENT_TEAM` empty). If Xcode
  writes a team back into `project.pbxproj`, do not commit it. Side effect: macOS asks for folder access again
  after every rebuild.
- **After any engine commit**: export the patch, push the branch to the fork (`tools/publish-engine-forks.sh`)
  BEFORE pushing a `main` whose gitlink points at it, or every clone breaks. Procedure: `INSTALL.md`.
- A perf patch with no measured win is not kept.

## Testing

- **Every test launch uses `--no-recent`**, and writes nothing into the user's settings. `app.info` answers
  `records_recent_projects`.
- Launch arguments as `--key=value` only: an orphan argument starts the app with NO window, silently.
- **With `--headless`, nothing may open a window**, and opening one is often a side effect (adding a plugin
  opens its editor). The guard sits in the function that opens (`EditViewModel.hasInterface`), not in its callers.
  Check: `CGWindowListCopyWindowInfo` on the pid returns nothing.
- One FRESH instance per scenario: a reused one leaks state into the next.
- `--headless` proves nothing about drawing or the waveform cache (no Canvas, so nothing is loaded): use a UI
  instance for `perf.*`, `view.*`, `waveform.preload`, `tools/bench_*.py`.
- **Performance is measured in Release**: Debug draws up to ×40 slower. In Debug, the first `tab.new` of a
  process can take minutes.
- An export is re-read in **24 bits**: read as `int16`, it looks time-stretched by 1.5.
- A model that is right proves nothing about the engine: prove it with an export re-read at RMS.
- `--no-audio` may still open the device. Anything that touches a real card or its settings runs under
  `tools/audio_state_guard.py run -- CMD`.
- A ripple with no container reaches the WHOLE timeline: put a test fixture in its own group.
- Pure logic lives in units that compile alone (`tools/test_*.swift`, compile line in the header; some of these
  lines are stale).

## Interface text

- **No visible sentence in a `.swift`**: `L("key")`, or `Ln("key", n, …)` for plurals, symbolic keys, values in
  `objekat/Resources/Localizable.xcstrings` (fr, en, es). `tools/i18n/xcstrings.py check` and `orphans`.
- **`Text("…")` with a literal is a translation key**, and Xcode pours it into the catalogue at build. Use
  `L()` for words, `Text(verbatim:)` for glyphs, units and numbers, `noLabel` for a deliberately empty label.
- Not translated: logs, the session file's header, everything the command API returns (English, a contract).
- `--language=fr|en|es` forces the language for one launch.

## macOS 12 (deployment target 12.0, universal)

These mistakes are SILENT on a recent Mac. Run `tools/check_macos12_compat.sh` before committing UI code.

- Observation is **`Perception`**: `import Perception` in the file, `@Perceptible`, `@PerceptionIgnored`,
  `@Perception.Bindable`. Never `@Observable`, `@Bindable`, `@ObservationIgnored`.
- Every `body` that reads a Perceptible object is wrapped in `WithPerceptionTracking { … }`, and so is every
  closure evaluated outside the body: `GeometryReader`, rows of a lazy `ForEach`, `.popover`, `.sheet`,
  `.contextMenu`, `ScrollViewReader`. A `Canvas`, or a `Binding(get:)` for a popover, captures VALUES read in the body.
- A SwiftUI API newer than 12 goes through `objekat/Shared/Compat/` (`onChangeCompat`, `KeyCompat`,
  `CompatSymbols.name`…). Never shadow a SwiftUI name. Never compare `press.key ==` on a native `KeyPress`.
- Video: no `Synchronization` / `Atomic`; `CAMetalDisplayLink` only from 14; a Metal texture is `.managed` plus a
  blit `synchronize`, never `.shared`.

## Threads, engine, C++

- Tracktion mutations on the MAIN thread only. Never modify the Edit during a render of the live Edit.
- On the audio thread: no allocation, no blocking lock, no unbounded work.
- **There is ONE `OBJEngineCore` per process**, never destroyed nor duplicated. A tab is a parked document, not a
  second session (`App/Workspace.swift`).
- **The number of engine tracks is never proportional to the number of objects.** A group is ONE clip
  (`ContainerClip`).
- `OBJEngineCore.mm` is **MRC**: a block stored in C++ needs `Block_copy`, dispatch objects `dispatch_release`.
  A header both engines include shares its state through `inline`, never `static`: each engine would have its own copy.
  Anything new in `OBJEngineCore.h` carries full nullability annotations.
- `toRawUTF8()` on a local `juce::String` variable, never on a temporary.
- An AudioUnit can only be instantiated on the main thread: it is the usual cause of a slow gesture. Do not
  rebuild an object for a value that can be pushed.
- Memory-mapping a file outside the boot disk = `SIGBUS` when the volume goes. Never widen
  `canMemoryMapAudioFile`. An object whose volume is offline has NO engine clip (`EditViewModel+VolumeEject`).
- A file that cannot be opened leaves the object with no engine clip: repairing it CREATES the clip.
- Clips resample in sinc, never Lagrange.
- A render starts by clearing its destination: Tracktion appends otherwise.
- A render clone is made from the TREE: a live link held outside it (trims, a send's gate and envelope) must be put
  in the export's snapshot (`OBJExportSnapshot`) and laid again on the clone, or the export silently loses it.
- A file ignores the solo: a scenario that reads the solo back from an export asks for `debug.export_keeps_solo`.

## Model rules

**Undo**
- `pushUndo` BEFORE the first change, popped if nothing moved; one gesture = one step.
- What changes the sound is undoable, a bypass included.
- Anything persisted but recorded OUTSIDE the undo (`automationTouchOrder`) must be excluded from the snapshot
  comparison, or every undo rebuilds the objects and reloads their plugins.

**Plugins**
- **A plugin id is unique in the project**: it is the engine's key for ONE instance. Every copy, and every
  session JSON edited outside the app, mints fresh ids. Duplicates are detected at load and repaired only on request.
  Check: `debug.plugin_id_audit`.
- **An object's plugins have THREE roots**: `plugins`, `instruments`, each send's `plugins`. Walk them through
  `SendChain.allRoots`. An engine call that receives a chain host goes through `engineHostKey`.
- A walker that rebuilds an `ObjectPlugin` field by field must carry the trims (`withTrims(of:)`), the
  sidechain, the link, and keep or deliberately drop a `SendMarker` (`debug.send_marker_audit`).
- A nested `PluginList` keeps RAW owner pointers: refresh them when a clip changes track.
- The model is the only authority on automation curves: they are stripped from a plugin's saved state.
- A built-in's state is a REPLACEMENT: a property missing from the saved state goes back to its default.
- FX link: a gesture on an attached instance is a gesture on the bin's definition.

**Time**
- An object can start before 0. `sourceOffset` is in SOURCE seconds; the file range read is
  `[offset, offset + duration × speed]`, reversed or not.
- Curves and marks are stored RELATIVE to their object and may lie behind an edge: never clamp a whole lane to 0,
  only what the hand moves.
- A LOOPING group is a window onto a pattern, it has no edge.
- The stored window of an INFINITE bus means nothing: never read it as a passage or an overlap.
- `lane` in the model is a BASE row; an open group shifts the DISPLAY row. Convert with
  `displayLane(forBase:)` / `baseLaneForDisplay`. Confusing them is the project's most frequent bug.
- Moving an EDGE keeps a fade's size; REMOVING matter anchors it (`fadeOutAnchoredAtStart`). The faces a cut
  opens are born with no fade.

**Sound**
- Every fade lives in `ObjWindowFadePlugin`, at the end of the object's chain. Tracktion's own clip fades stay at 0.
- An object's window cuts its chain, tails included. A bus that must ring is declared infinite.
- Send scope, cycles and ranks are decided in ONE pure unit, `Shared/BridgeScope.swift`. An object reaches the
  auxes of its stem or of the Main; a refused send stays in the model, silent, with its reason.
- Solo, mute and stem mute silence an object's sends whatever their position.

**MIDI**
- Every piece of a MIDI clip goes through `EditViewModel.midiPiece`: it keeps ALL the notes and expressions,
  masked outside its window. Never cut them elsewhere.
- The `midiNotes` setter detaches a loop take from its shared sequence (`liveMidiSequence`).

**Files**
- JSON keys never change with a rename: `consolidateID` is still written `definitionID`, and the registry
  `objectDefinitions`.
- `project.save_as` takes its path literally. Media is never copied by a paste between projects.
- A paste between tabs never reads the target through an id of the source: two versions of a project share
  their ids (`CrossProjectImport`).

## Interface rules

- Timeline blocks are pure presentation: tap, drag and hover are resolved geometrically by the canvas. The
  drawing and the hit-test read ONE definition of the geometry.
- **What a frame reads costs in proportion to what is SHOWN, not to what is held.** No disk access while drawing
  (`URL(fileURLWithPath:)` without `isDirectory:` does a `stat()`). Beyond ~100 objects, a `Canvas`.
- A comment follows the objects' rules for space and time, but never enters `selectedIDs`.
- Modifiers: **⇧ = fine**, **⌘ = the other side** (snap inverted, zoom, big step), **⌥ = copy**. The snap is for
  TIME; a value's detent does not depend on it.
- What a HAND sets is rounded; the API's setters stay exact (`setPanFromHand` / `updatePan`).
- The selection follows the matter after a cut; it is never re-aimed.
- Concurrent `DragGesture`s fire about half the time: one gesture with modes.

AppKit traps:
- `event.characters` loses a letter under ⌥ (`ç` for C). Read a LETTER without its modifiers, PUNCTUATION with
  them, a DIGIT by its physical keyCode.
- An arrow key always carries `.function` + `.numericPad`: test
  `flags.intersection(heldModifiers).isEmpty`, never `flags.isEmpty`.
- A key that BEEPS was consumed by nobody: read the condition before the body.
- Never `NSCursor.set()` / `push()` / `pop()`: `Shared/CursorClaim.swift`.
- `addLocalMonitorForEvents` is app-wide: check the event's window, keep the token in `@State`, remove it in
  `.onDisappear`, and read live values (never captured ones). It sees a right click BEFORE the views.
- A click that makes a window key is thrown away by SwiftUI views; `Shared/FirstClickThrough.swift` handles it
  for the whole app.
- A drop target carries its own feedback, in its own window: nothing drawn below shows above a popover.

## Known debts

- Listening and looking: most features were verified with no screen. The list is the history's "Not seen, not
  heard" paragraphs and, up to September 2026, the private memory note `validations-en-attente`.
- The history's `[[name]]` links are private memory notes, not files of this repository.
- `ContainerClipNode` cuts the AUDIO at its bounds, not the MIDI: listen before fixing.
- A `.wfc` is named by the file's basename: two sources of the same name invalidate each other's cache.
