<!-- ARCHIVE. Full copy of CLAUDE.md as it stood on 22 December 2026, before it was reduced to the
current state and the permanent traps. Not loaded automatically: search it (grep a feature, a function,
a date). Entries are DATED: "next patch", "not merged", "not pushed", format numbers hold only for their
day. The code is the authority. The original text follows, unchanged. -->

# Continuity memo — OBJEKAT

The crossing point between Claude Code sessions. Under this name and at the root, it is **loaded
automatically** at the start of a session: no more hoping somebody thinks to open it.

The documents that are the authority, to be opened as needed:

- `README.md` (at the root, and what GitHub shows) — the project, its concept, its progress.
- `OBJEKAT - claude project/docs/architecture_decisions.md` — the architecture decisions.
- `OBJEKAT - claude project/docs/command_api.md` — the command API, the launch arguments,
  driving by script.
- `OBJEKAT - claude project/docs/glossary.md` — the vocabulary, FR → EN → ES.

And the session memory (`MEMORY.md` + the notes), which carries the detail of the projects: this
memo keeps only the state and the traps.

---

## Current state (19 September 2026)

Branch: `main`, and **the repository is open source** at `github.com/nicolasvair/objekat`.
What the public sees is **ONE commit** (`c89bfb0`): on 4 September 2026 the history was
squashed for publication. It is not lost — it is here, and only here. `git log` shows 728
commits on this machine because a **graft** (`git replace`, `refs/replace/`) hangs the old
history under the initial commit. That graft is local by nature and is NEVER pushed; the
branch `history` holds the old tip so that a `git gc` cannot take it. The consequence for a
session: **never `git push --mirror`** on this repository — it would send the graft, hence the
whole history. A second copy lives outside the repository, in
`../objekat-historique-avant-greffe-2026-09-04.bundle`.
Four local branches are published NOWHERE and must stay that way: `history`,
`sav-moteur-en-pistes`, `claude/tracktion-au-seamless-swap-j2t708` and
`claude/multilingual-ui-translation-1x8d35` (the last two are stale, the first two are not).
Engine base **tracktion 3.5**, in `tracktion_engine/` — the folder carried the version in its
name until 3 September 2026 (`tracktion_engine-3.2.0/`, wrong since the 3.5 bump); it no
longer does, so it can no longer go stale. The fork's branch `objekat-patches-3.5` is at
`ccb20147613` (series up to `0058`, published 22 December 2026); `494e91d2ff5` is still its ancestor.
An engine series of **56** patches on `main` in `engine-patches/3.5/`, numbered `0001`→`0058` with two
holes: `0004` and `0010`, the only JUCE ones, were set aside on 3 September 2026 into `pending/`
(see its README). It is also `main`'s gitlink. **The next free number is `0059`; publish a new
patch on the fork before pushing a `main` whose gitlink points at it.** The entries below say "next free" and "published" as of THEIR date:
this paragraph and `engine-patches/3.5/README.md` are the current state. It is the ONLY series left: the four archives of
the 3.2 base went out on 4 September and were DELETED the same day, archive folder included —
they insured only `sav-moteur-en-pistes`, which is published nowhere. Nothing is lost for all
that: the engine branch they rebuilt, `objekat-patches` (head `8d4f23711df`, base Tracktion
v3.2.0), is still in the local clone `tracktion_engine/` of this machine, and that clone is now
its ONLY copy — a `git branch -D objekat-patches` there would be the point of no return.

What has landed since mid-August, in order:

- **The command API** (18 August) — a JSON-lines UNIX socket, ~105 commands, the windowless mode
  (`--headless --api --socket=`), third-party scripts, MCP. It is the test harness for everything else.
  The contract: `docs/command_api.md`. The details and traps: [[objekat-commands-api]].
- **Automation** (19 August, 5 steps) — a `ParamRef` model + points in time RELATIVE to the object,
  a curve editor in a band that REPLACES the content, pushed to the engine wholesale, a target
  selector founded on "touching = grabbing", and the curves surviving a cut / reverse /
  varispeed / copy / bake. Verified through an export + RMS, **not by ear**.
  The complete design: [[automations-conception-socle]].
- **An object's loop** (20 → 25 August, 4 rounds) — non-reversed audio clips, bounded groups,
  MIDI clips; IN/OUT bounds; a folded waveform and a dedicated cursor; the engine patch `0030` to
  disarm the local playhead's loop. The rule that comes out of it: **a looping group no longer has an
  edge, its window is a porthole onto a pattern** — the cut AND the time selection respect it.
  [[loop-item-plan]].
- **Time-selection gestures** (24 August) — ⌥ copies the SELECTION and not the whole object, and it is what
  you GRAB that decides; ⌥ pressed mid-drag flips the gesture; slipping no longer asks
  for a selection; dissolving a group makes room for its content; a direct solo pierces the
  muted groups it goes through.
- **The sound library** (24 August) — multiple import repaired: the batch goes through `public.json` and is laid down by
  the files' paths, with a single drop path (the Finder's).
- **Plugins** (19 → 25 August) — a plugin really does leave a stem's bus; an instrument
  bypasses, drags and links like any other plugin; the editor opens on adding; a
  movable window for the built-ins; reworked colours and plugin identity.
- **`--no-recent`** (30 August) — a test session no longer enters "Recent projects".
- **The timeline's hem** (30 August) and **a cursor that holds during playback** (31 August) —
  the latter with an expensive AppKit lesson, to be read before touching the cursor:
  [[curseur-timeline-appkit]].
- **The three languages, then English everywhere** (1 September) — the interface is localised in
  French, English and Spanish through a String Catalog with SYMBOLIC keys (see the permanent
  points below). Then the whole repository moved to English with a view to open sourcing it: Swift
  comments, tooling, documentation, this memo. The file and folder names followed
  (`OBJEKAT - claude project/`, `docs/command_api.md`, `tools/scenario_families.py`,
  `tools/example-script/`). The vocabulary is fixed by `docs/glossary.md`, which keeps its
  three columns — the French column stays the source, since that is where the vocabulary was born.
  **Nothing has been seen or heard**: the change touches only comments, documentation and
  the catalogue, and the machine that did it had no compiler.
- **Every hardcoded label routed into the catalogue** (2 September) — the 31 literals Xcode's
  extraction had poured into `Localizable.xcstrings` were sorted: real words through `L()`
  (9 new keys, values from `docs/glossary.md`), glyphs / units / numbers through
  `Text(verbatim:)`, deliberately empty labels through the new `noLabel`. Not one literal
  `Text("…")` is left in the project, and `check` answers `357 keys, 3 languages, nothing
  missing` again — which is the point: saturated, it could no longer say what was really
  missing. The trap itself is written up in the permanent points below, because it comes back
  at every build launched from the IDE.
  **This machine HAS a compiler** (Xcode 26.2): a build is from now on part of what can be
  verified with no screen, and it was run. Seen on screen: still nothing.
- **A first public release, `v0.1.0-alpha`** (5 September) — and the build settings it forced out
  into the open. The `Release` configuration carried NO optimisation level at all: neither
  `GCC_OPTIMIZATION_LEVEL` nor `SWIFT_OPTIMIZATION_LEVEL` was set, so the compilers fell back on
  their own defaults — `-O0` and `-Onone`. A "Release" that ran at Debug's pace. `NDEBUG` was
  missing too, and JUCE draws a precise conclusion from that: without it `juce_TargetPlatform.h`
  sets `JUCE_DEBUG = 1`, so the whole engine believed it was a debug build in the configuration
  meant for distribution. Now `-O3` / `-O` / `NDEBUG=1`, `wholemodule` having been there already.
  `MARKETING_VERSION` went from `1.0` to `0.1.0`, which is what the debt below actually deserves.
  Two ZIPs on the release, one slice each (arm64, x86_64), signed ad hoc and NOT notarised — the
  notes carry the `xattr -dr com.apple.quarantine` without which macOS says "damaged".
  Verified with no screen on the optimised binary: `tools/smoke.jsonl` passes whole, and a
  48 kHz / 24-bit WAV export re-read at RMS gives real signal. **Nothing has been seen or heard**
  of this build either. The procedure and its traps: [[publication-release-github]].

- **Ripple editing, bounded by the container** (9 September 2026) — ⌥⌫ over a time selection, and
  ⌥ + the Cut tool's drag: the passage goes AND the time it took goes with it, what followed
  sliding back. Its whole point is the SCOPE, which is the container and nothing wider: done
  inside a group it moves that group's objects, shrinks the group's own window by as much, and
  leaves the neighbours, the parent and the rest of the timeline where they were. Three rules that
  are not obvious and are written above `EditViewModel+Ripple`: EVERY lane of the scope is hollowed
  out (otherwise the internal synchronisation goes, which is ripple's whole reason for existing —
  so the gesture destroys matter the selection never named, and `timesel.delete` stays the one that
  does not); the scope is the SHALLOWEST container touched; a LOOPING container refuses the gesture
  (its window is a porthole onto a pattern). `deleteTimeSelection` was split in two for it —
  `carveTimeRange` removes the matter, the caller owns the transaction. Verified with no screen:
  build, eight cases through the API, and an export re-read at RMS proving the ENGINE followed and
  not just the model. Commands: `timesel.ripple_delete`, `object.ripple_cut`.
  **Not seen on screen**: the ⌥ preview band of the cut by dragging, and the two new cheat-sheet rows.
  Completed the same day by the ripple one reaches for FIRST: ⌥⌫ with OBJECTS selected and no range
  traced — an object is a passage one can see, so one selects it rather than tracing over it. It was
  falling back on the plain delete, which takes the matter and leaves the hole gaping. Same doctrine
  throughout, plus two rules of its own: the objects are rippled from the LAST to the FIRST (closing
  a gap only moves what comes after, so those still to do keep the position just read), and the
  selection is read through `effectiveSelectedIDs` (a child whose parent is selected too is dropped,
  otherwise the same gap closes twice). ⌥ wins over the Volume/Pan tools there — the modifier is an
  explicit demand, whereas resetting a value is what the BARE ⌫ means.
  Command: `object.ripple_delete`.

- **Shaped fades** (9 September 2026) — a fade now has a SHAPE beside its length: a FAMILY —
  straight, bulged, hollowed, and the two S's — and a BEND saying how far it leaves the straight
  line. One gesture carries all of it: the fade handle's HORIZONTAL travel says how long, its
  VERTICAL says how bent, and the origin is the object's own ROW rather than a number of pixels —
  while the hand stays on the block the fade is straight, leaving the row upwards bulges it and
  downwards hollows it, ⌥ turning the chosen family into the S that STARTS with it. A gesture whose
  limit one can SEE beats one calibrated in pixels.
  The bend is CONTINUOUS, and that is the point (it was five fixed shapes for a few hours on
  9 September, and snapping threw away everything the hand said past the first pixel outside the
  row): the first pixel outside barely departs from the line, the whole bend axis spans one
  block-height of travel, and the drag HUD reads the percentage so one can come back to the same
  curve twice. It is also RELATIVE — the vertical ADDS to the bend the fade already had, frozen at
  the gesture's start — so lengthening a bulged fade leaves it bulged, and only a hand that leaves
  the row touches the shape at all. ⌥ FLIPS the S rather than imposing it, since an anchored bend
  starts as often as not from a curve that is already one. And the double click that erased a
  fade's length erases its SHAPE with it — with the bend anchored, nothing else in the gesture
  brings a curve back to the straight line, and a bend left behind a cleared fade would lie in wait
  for the next time one pulled that edge. The same reasoning reaches every edge a CUT opens —
  the scissors, the cut by dragging, a hole pierced by a time selection or by an object dropped
  over another (`EditViewModel.freshCutCurve`, 21 September 2026): each half keeps the edge it
  already had, fade AND shape, and the two faces of the cut are born bare, the shape cleared with
  the length. A fade merely SHORTENED by matter going is not one of them — there the edge is the
  old one with less room, and it keeps its curve. What
  gives the travel somewhere to GO is the family being a power `a^p` and not the quarter-sine it
  started with: `bend` maps to the exponent as `8 ^ bend` — geometric, which is what the eye and the
  ear read as an even progression — so the sine's whole bend now sits at about a third of the
  travel. The power keeps what made the sine beat a logarithm (it reaches exactly 0 and 1 at its
  ends, no clamp pulled out of nowhere at the silent end) and adds what the sine did not have:
  `a^p` and `a^(1/p)` are exact reflections through the diagonal, so bulged and hollowed are the
  same amount of bend seen from either side.
  The fact that makes this cheap, and that is worth knowing before touching a fade anywhere:
  **every fade in OBJEKAT already lives in `ObjWindowFadePlugin`** at the tail of the object's
  chain — clip, MIDI, group and aux alike — and Tracktion's own clip fades are held at zero on
  purpose (`OBJEngineCore.mm`, `updateGroupWindow:`), otherwise the graph's `FadeInOutNode` would
  apply them a second time. So the shape went into ONE `envelopeGain`, with no engine patch and no
  second implementation. Closed forms per sample, never automation points — and the exponent is
  computed once per BLOCK, never per sample. `FadeCurve.gain` and `ObjWindowFadePlugin::curveGain`
  are mirrors, and `WaveformShaping.fadeEnvelope` reads the first: the drawn waveform, the veil on
  the block and what is heard all come from one definition — so "is it only the display?" always
  has the same answer, no.
  Verified with no screen: **a build, and nothing more** — the five shapes at full bend had been
  rendered and measured against independent formulas before the bend became continuous, but the
  power family that replaced them has been HEARD by nobody and MEASURED nowhere. Command:
  `object.set_fade_curve` (`in` / `out` for the family, `in_bend` / `out_bend` 0…1).
  **Not seen on screen**: the veil bent to the curve, the drag HUD naming the shape and its
  percentage, the cheat-sheet row.

- **Markers, regions and comments** (14 September 2026) — three levels of mark, and one type behind
  two of them: a marker and a region are the SAME `Marker`, `duration == 0` making it a point. That
  is what keeps the drawing, the hit-testing, the renaming, the deletion, the persistence and the
  API surface single instead of doubled. A band under the ruler holds the lane marks, one row per
  MARKER LANE, shown and hidden one by one from the clamp at its right — so each person passing
  through a project can have their own row without hiding anyone else's. An object carries its own
  markers, and they are stored in the object's frame like automation points, so they go through the
  same five primitives (`shiftedInTime`, `timeScaled`, `mirroredInTime`, `splitInTime`,
  `splicedInTime`) and survive a cut, a reverse, a varispeed, a copy and a bake. A comment is a text
  laid on the timeline with NO engine object at all — the first item in OBJEKAT with none, which is
  why it went into a separate annotation layer rather than becoming a `SoundObject.Kind` (measured:
  `case .aux` reaches 22 files / 62 sites, and an aux still has an engine object). The accepted cost
  is written above `TimelineComment`: a comment inherits nothing from the gestures.
  Three rules worth knowing. Creation is the RIGHT CLICK's alone — a band that laid a marker at every
  click would fill with marks nobody meant; a region and a comment take their span from the TIME
  SELECTION, because the timeline already has a way of saying "this passage" and no second gesture
  was invented for it; and the selection is ONE slot (`AnnotationSel`), held exclusive by a `didSet`
  on `selectedIDs`, so ⌫ and ⌘R gain one branch each rather than three.
  The trap it had to fix, which will come back for anything else laid in the header: both AppKit
  monitors captured `rulerHeight` ONCE at registration, and that height now GROWS with the rows
  shown. They read it live, through an allocation-free `visibleMarkerLaneCount`.
  Verified with no screen: a build, 21 assertions on `Marker.swift` compiled standalone, and the 39
  assertions of `tools/scenario_markers.py` against a headless instance. Session format 10 → 11.
  Commands: `marker_lane.*`, `marker.*`, `object.*_marker*`, `comment.*`.
  **Not seen on screen**: the band itself and every pixel of it — the rows, the clamp menu, the
  markers on the blocks, the comments and their markdown, and the eleven new labels in three
  languages.

- **The marks answer to the hand** (14 September 2026, the same day, after a first reading on
  screen) — six things the band was missing once one had actually used it. **Deselecting leaves the
  inline field**: it hangs off a `didSet` on `selectedAnnotation` rather than off the dozen places
  that deselect, and leaving COMMITS what was typed rather than dropping it (a latch in the two
  field views, since Esc, Return and the field's disappearance all end the edit and the last fires
  on the way out of the other two). **A mark of the band is dragged**, on ONE AXIS at a time — the
  first few pixels say which, and it does not change for the rest of the gesture: a row is 17 px
  tall and a marker is a hairline, so a hand aiming sideways would cross two rows on its way.
  Left/right moves it in time (on the timeline's own snap), up/down changes ROW — a real move,
  `moveMarkerToLane`, keeping the id so the selection and the undo follow. **Colour**: a mark, a
  region and a comment each take a hue by right click, and the hue is INHERITED until it is asked
  for — a mark of the band takes its ROW's (so a right click on the row's colour DOT recolours the
  whole layer), a comment and a mark on an object are WHITE. White for a comment is the point of
  it: it is not in the object palette, so a note never reads as one more object on the lane.
  **A comment is dragged and cropped** like a clip — body moves, the two ends crop, the same
  cursors. **Creating a row left the band's menu**: it belongs to the lanes' button and there only.
  And that button is now a flag (`flag.square.fill`) rather than a filter glyph that said 'narrow a
  list down'.
  The trap, and it is general: an AppKit LOCAL monitor sees a right click BEFORE the view hierarchy
  does, so an `NSView` overlay laid on the lane's colour dot would never be reached — the dot is
  hit-tested geometrically like everything else in the canvas (`markerLaneDotHit`), against a
  `dotXRange` the header view declares and both places read.
  Verified with no screen: a build, and the API suites — `scenario_markers.py` grown to 57
  assertions (all pass), `smoke.jsonl` and `scenario_families.py` (74 OK) clean. New commands:
  `marker_lane.set_color`, `marker.set_color`, `marker.set_lane`, `object.set_marker_color`,
  `comment.set_color`; `color_index: null` in an answer means 'inherited'.
  **Not seen on screen, nor felt**: every one of the gestures — the axis lock, the snap under the
  hand, the row change, the comment's crop handles and their cursors — and every colour they lay
  down, the white of a comment included.

- **A comment follows its lane** (14 September 2026) — it stored the DISPLAY row it was drawn on,
  so opening a group, a piano roll or an automation band above it pushed every lane down and left
  the note behind, beside somebody else's material. It stores a BASE row now — `SoundObject.lane`'s
  own frame — and the conversion happens at the three places that need it: the drawing, the
  hit-testing and the vertical half of its drag (where the hand travels in DISPLAY rows and the
  result is converted back, otherwise the note jumps over as many rows as an open group has
  children). It is one more case of the project's oldest recurring bug, so the forward conversion
  moved into the view-model beside its own inverse — `displayLane(forBase:)` next to
  `baseLaneForDisplay` — where the two cannot drift apart. Verified with no screen, which it can now
  be: `comment.list` answers with `display_lane` beside `lane`, and three assertions of
  `scenario_markers.py` open a group and watch the comment move down and come back.

- **Right widens, and the selection walks** (14 September 2026) — three small things read off the
  same day's use. **A crossfade's top triangle now has ONE meaning**: to the right widens the fade,
  to the left narrows it, wherever inside the zone the hand came down. It used to push the NEARER
  EDGE outwards, so the gesture's meaning flipped at the zone's midline and the same travel
  widened or narrowed depending on where one had taken hold — a gesture whose direction one has to
  work out is a gesture one does not trust. The symmetric widening is what it always was, both
  edges moving by `dx` each, so only the sign changed: `rawWidth = anchorWidth + 2 * dx`, and
  `widenSign` (with the `alpha` that fed it) is gone from the drag state.
  **↑ / ↓ move the TIME SELECTION and not the matter** — the traced passage slides onto the lane
  above or below, keeping its span of time and its height, and not one object changes lane. No undo
  step: nothing moved. (Written for the OBJECT selection first, on a misreading; and then, once
  re-aimed, the arrows still beeped because their condition was `flags.isEmpty` — see the permanent
  point below, an arrow is never bare. Both times the symptom was the same beep, and both times it
  said the same thing: the key had fallen THROUGH every branch, so what to read was the condition,
  not the body.) An EMPTY row is a row like any other here, unlike an object selection:
  a range on an empty lane means something, it is where a paste lands and where a comment is laid.
  At row 0 and at the last row the timeline draws it stops, keeping the selection whole rather than
  clipping it.
  **And the marks entered the notice the session file carries**, which is the whole point of that
  notice — the format was writing `markerLanes` and `comments` that nothing described. Format 11 →
  12, the rows and the marks with their field lists, the two frames of reference (the band's times
  are ABSOLUTE, an object's are RELATIVE to it and can go negative behind an edge), and the two
  exceptions worth a line each: a mark's `colorIndex` is written ONLY when it was asked for
  (no key = inherited), and a comment's `lane` is a BASE row.
  Verified with no screen: a build, `scenario_markers.py` (60 assertions, all pass, the format one
  now reading 12), `smoke.jsonl` clean, `scenario_families.py` 81 OK with five new assertions on
  the arrows — including that **not one object moved** while the passage travelled.
  New command: `timesel.step_lane`.
  The arrows were FELT on 15 September and they work — the one thing still unseen there is the
  bottom stop, whose ceiling `displayLane(forBase: maxLane + 1)` is the model's half of
  `TimelineView.visibleLanes`, two calculations nothing compares (and a range traced BELOW the
  lowest object used to send ↓ upwards, the ceiling having gone negative — clamped at zero since).
  **Not felt**: the crossfade gesture under the hand.

- **The snap belongs to the project, and the pan gets its detent back** (15 September 2026) — two
  things read off the same session's use. **The snap is saved with the file**: it starts ON (the
  app's start and a fresh project both), but a session built OFF the grid reopens off it, instead of
  asking for the same toggle at every open. It is a PROJECT's setting and not a preference of the
  app, which is why it went into the document (`snapEnabled`, format 12 → 13) rather than into
  `UserDefaults` — and a file written before that has no key, so it opens with the snap, the default
  and not a decision.
  **The pan clicks onto the tenths again — for any number of objects.** Taking the quantum out of
  the model on 12 September was right, but it took the DETENT away with it, and the detent is what
  one aims the centre and the two edges with. It comes back in the GESTURE and not in the model:
  `applyPanDelta` rounds when the snap is on, ⌘ (or the snap off) giving the fine adjustment back.
  What made the old quantum cancel a multiple drag outright was not the rounding, it was
  COMPOUNDING: each ~0.0125 delta was added to the STORED value and rounded straight back onto the
  tenth it came from, so the travel was thrown away on every frame and the gesture moved nothing,
  for ever. The gesture holds ANCHORS and hands over its TOTAL travel since, so the rounding lands
  on the result and never feeds the next frame — a slow drag simply waits until the total crosses
  the half-step, which is what a detent IS. Accepted cost, and it is the reason the first version of
  this kept multiple selections continuous: an object whose pan was not on a tenth is brought onto
  one, so the spread can shift by up to half a step. Round values won that one. The Pan TOOL's drag
  was running its own loop beside all this: it goes through `applyPanDelta` now, which is how the
  tool and the inspector's box came to disagree in the first place.
  Verified with no screen: a build, `scenario_markers.py` (63 assertions — the snap written into
  the file, a new project back on the grid, the project reopening off it),
  `scenario_families.py` 90 OK, `smoke.jsonl` clean, i18n 393 keys. What no suite can reach is the
  drag's own invariant — one anchor held for the whole gesture, the total travel handed over each
  frame — since every call of `object.adjust_pan` takes a fresh anchor. Only the hand sees that one.
  New commands: `project.set_snap`, `object.adjust_pan`.

- **And the pan's detent is UNCONDITIONAL** (15 September 2026, the same day, read off the hand) —
  hanging it on the grid's snap was wrong twice over. A session built OFF the grid — which the same
  day's other change made persistent — had no detent at all; and the snap never reached the control
  one actually pans a SINGLE object with, the synoptic's box, which SETS an absolute value through
  `updatePan` instead of adding a delta. So a lone object slid continuously, 13 %, 17 %, and its
  ↑ / ↓ arrows walked in HALF-tenths (`keyStep: 0.05`) besides. The rule now: **a pan a hand lays
  down is on a tenth, always** — no snap, no ⌘ escape, since a modifier that leaves 13 % behind in
  the file is the intermediate value under another name. (**One exception since 22 October 2026: ⇧ lifts the
  detent** — it is the fine adjustment of every value now, the pan's included, down to the percent; ⌘ still does
  nothing there. See the entry on the modifiers rework.) It lives at the two doors a hand comes in
  by, both of them going through one definition (`EditViewModel.detentedPan`): `applyPanDelta` for
  everything that ADDS (the Pan tool, the inspector's box, the ±0.1 arrows, the wheel) and
  `setPanFromHand` for what SETS (the synoptic's box). `updatePan` stays exact, because it is the
  machine's door (`object.set_pan`) and the automation's — a script asking for 0.37 gets 0.37, a
  curve plays what it draws. The inspector's box quantises its own displayed value too: `relPan` is
  a local accumulator nothing reads back from the objects, so a display left continuous would read
  13 % over a model sitting on 10 %.
  Two things the inspector's box was reading wrong, found on the same reading. In RELATIVE mode (a
  selection whose pans differ, so the box shows a travel and not a position) it dropped the unit and
  printed `-0.50` — where the row above it says `+3 dB`, and where the direct entry parses a
  PERCENTAGE, one typing 50 for a half. It reads `-50%` now. And the absolute label TRUNCATED
  instead of rounding (`Int(-p*100)`): a tenth held as a `Float` is 0.69999…, so a pan set to 70 %
  displayed `R 69%` — the synoptic's own label had been rounding all along, which is why only one of
  the two lied.
  Verified with no screen: a build, `scenario_families.py` 92 OK (the tenth with the snap ON and the
  snap OFF, `object.set_pan` still exact, several objects, and ten steps landing on the edge),
  `scenario_markers.py` ALL PASS, `scenario_plugin_selection.py` 48 assertions, `smoke.jsonl` clean,
  i18n 393 keys.
  **Not felt**: the detent under the hand in the synoptic's box and under the Pan tool, and whether
  losing the fine adjustment is ever missed.

- **Several plugin cards at once** (15 September 2026) — the signal view held ONE selected card, in
  a `@State` of its own view. It holds a SET now, and that set lives in the VIEW-MODEL
  (`selectedPluginIDs` + `selectedPluginHostID`), for two reasons that are the whole design: every
  batch gesture needs the chain's READING ORDER, which only the model knows — a `Set` has none, and
  plugins laid down in the wrong order are a different sound — and a selection nothing can drive is
  a selection nothing can verify with no screen. On the lot: ⌫, on/off, ⌘D, ⌘C/⌘V, and the drag
  onto another object speaking the same three gestures it always did (nothing = move, ⌥ = an
  independent copy, ⌘ = a copy that stays linked). An object and a STEM are the same host
  throughout — free, everything going through `chainPlugins`/`updateChainPlugins`.
  **One undo per gesture, not per card**, which is what forced the shape: `transferPlugins` is the
  real implementation and `movePlugin` / `copyPlugin` / `linkAcrossObjects` are now three one-line
  doors onto it, rather than two places for the link, the colour and the live state to be got
  subtly wrong. A link of several ties each card to its OWN group (an EQ and a reverb dragged
  together must not come to share their parameters).
  Picking cards is GEOMETRY, and it went into a unit that knows nothing else —
  `SynopticMarquee`, an id and a rectangle, no view, no model, no layout — precisely so that the
  half of the feature with nothing behind it can be compiled alone and asserted:
  `tools/test_synoptic_marquee.swift`. Two rules, and they deliberately DIFFER: a marquee takes
  what it contains ENTIRELY (the clips' rubber band, word for word — on a canvas where branches sit
  side by side, taking what one merely brushed sweeps up the neighbouring branch), while ⇧ takes
  what its box INTERSECTS (the clips' `extendSelectionTo`, word for word too — a box deduced from
  cards has its edges ON them, never around them). ⇧ adds during a drag, ⌘ flips, and the three
  things a marquee decides — whether there is one at all, what the modifiers mean, and what was
  already held — are decided at the FIRST pixel and never again.
  The trap, and it is the one this whole feature had to answer: **the keyboard**. ⌫ ⌘C ⌘V ⌘D
  were the timeline's, and the objects' selection is what SHOWS the signal view — so the usual
  exclusivity (`selectedAnnotation`) was not available, clearing it would have taken the chain off
  the screen under the hand. The rule is the SELECTION ITSELF as the claim, with no separate focus
  flag: a host recorded (a card clicked, or merely the view's empty space) takes the four keys, and
  the FIRST click back in the timeline gives them all back — `clearPluginSelection`, called at the
  door of the tap and drag handlers rather than in their dozen branches. The host is kept EVEN FOR
  AN EMPTY SET, so ⌘V can land in a chain that has no card yet to click on; the price is a handful
  of keys that do nothing while the view holds them with no card chosen, which is the harmless half
  of the alternative — the other half was ⌫ deleting the OBJECT with the hand plainly elsewhere.
  An INSTRUMENT is not in this selection: it lives in `SoundObject.instruments`, not one batch
  gesture can touch it, and letting it into the set would arm them all over something they cannot
  reach. It keeps a highlight slot of its own.
  Three things came out of USING it, the same day. The power button and the ✕ of a card that is IN
  the selection now speak for the WHOLE selection (a card outside it still speaks for itself — the
  drag's rule, and the clips' before it): without that the batch on/off existed in the model and in
  the API and was **unreachable from the hand**, which is its own lesson — a model function with no
  door onto it reads as finished and is not. And **a bypass became undoable**, all three of them:
  one card, the instrument, a whole selection (ONE point for the batch). None of them pushed one,
  on the reasoning that a realtime flag honoured by `PluginNode` is not an edit — nothing is
  recompiled, the graph keeps its shape. Wrong reasoning, and the test is the ear: a bypass CHANGES
  WHAT IS HEARD, which is the only thing that qualifies a gesture for ⌘Z. `plugin.toggle` and
  `plugin.toggle_selected` moved from `undo: .bus` to `.handled` with it — the bus used to push the
  point the method lacked, so the API path had a ⌘Z the BUTTON never had.
  And **a card is dropped on a BUS's strip** in the toolbar. A stem has no block of its own in the
  timeline — its band is infinite and belongs to a group or an aux, the Main has nothing drawn at
  all — so the strip is the only thing a hand can aim a bus with, and without it the whole drag
  vocabulary stopped at the objects: a chain built on an object could not be carried up onto a bus,
  which is half of what one builds stems FOR. What a drop DOES is now one function,
  `acceptPluginDrop` (+ `PluginDrop.receive` for the pasteboard half), the timeline's own branch
  having moved into it rather than being copied — the modifiers are read at the drop and carried
  into the async load, because a payload arrives after the hand has let go of ⌥. An instrument
  dropped on a strip does nothing, and needs no guard of its own: `transferInstrument` already asks
  for a MIDI object. `plugin.drop` is the same door for a script, which is what makes any of this
  assertable with no screen — `plugin.move|copy|link` reach the transfer directly and never touch it.
  Read off the hand straight after, and it is the general lesson of the whole thing: **a drop
  target carries its own feedback, in its own layer.** The strip first used SwiftUI's convenience
  `.onDrop(of:isTargeted:perform:)`, which proposes `.copy` to everything — so it badged a '+' on a
  MOVE, where the timeline shows none, and the same gesture read differently depending on where the
  hand was taking it. Only a `DropDelegate`'s `dropUpdated`, called again on every movement, can
  say what the cursor shows; the rule itself is now one function both doors read
  (`PluginDrop.operation`). And the ⌘ maillon is drawn BY THE STRIP rather than by the timeline's
  canvas: the timeline's `pluginLinkDropLocation` badge lives in the main window, and a popover is
  another WINDOW above it — nothing drawn down there can come in front, which is exactly what the
  stem's own FX popover was hiding it behind. Same glyph, same `LinkColor.plugin`, and it FOLLOWS
  THE CURSOR as the timeline's does: `DropInfo.location` is already in the drop view's own
  coordinates, so the strip draws it with nothing converted — which is the whole reason it is the
  strip that draws it and not the bar. The one difference is a clamp, and it comes from the size of
  the thing: a strip is some 23 pt tall, so the timeline's (+18, −18) would put the maillon over
  the window's chrome instead of beside the pointer. Inside those bounds it still tracks the
  horizontal, which is the axis one travels along a bar of buses, and the clamp lets go by itself
  if a strip ever grows. The border turns that yellow with it.
  **And the marquee takes what it TOUCHES**, not what it contains. Containment was the clips' rule
  carried over, and the reasoning for it (a rectangle down one branch would sweep up the neighbour
  it grazes) lost to the hand on the first day: a card is 124 pt wide in a narrow column, so asking
  for the whole of it means drawing AROUND it, and a short drag over one card chose nothing at all.
  A brushed neighbour costs one ⌘+click. The two rules of `SynopticMarquee` agree now, and the only
  difference left between them is where the rectangle comes from.
  Verified with no screen: a build, 21 standalone assertions on the geometry, 58 on
  `tools/scenario_plugin_selection.py` against a headless instance (order, one undo per batch,
  stems, move/copy/link, the drop onto a bus and back off it, what a batch refuses, the ⌘Z of a
  bypass), `smoke.jsonl` clean, `scenario_families.py` 92 OK,
  `scenario_markers.py` ALL PASS, i18n 393 keys, and `CGWindowListCopyWindowInfo` on the headless
  pid: no window.
  Commands: `plugin.select` / `selection` / `deselect` / `remove_selected` / `toggle_selected` /
  `duplicate_selected` / `copy_selected` / `paste` / `drop`; `plugin.move|copy|link` take `plugins`
  (a list) in place of `plugin`.
  **Not seen on screen, nor felt**: the rectangle's veil under the hand and the accent border a
  strip takes while a card hovers over it; ⇧'s box and whether what it sweeps up across two
  branches is what one meant; ⌘ one by one; and above all the hand-over of the keyboard between
  the two surfaces — whether a click in the timeline really does feel like giving it back.

- **Five things read off one session's use** (15 September 2026) — four gestures and a label, each
  small, and each one a place where what was drawn and what answered the hand had come apart.
  **A crossfade no longer hides the send knobs.** The Send tool lays its columns at the block's
  LEFT EDGE, and a crossfade zone is the span two objects SHARE — so the right-hand one's knobs
  were drawn over pixels its neighbour occupies too, and the click went to whichever of the pair
  the hit-test met first. They start after the shared span now, on the first pixel that belongs to
  this object alone. The geometry moved out into a unit of its own (`SendColumns.swift`,
  `sendColumnIndex`) so the display and the hit-testing read ONE definition — a knob one can see
  and cannot turn is what happens the day those two drift — and it can be asserted with no screen:
  `tools/test_send_columns.swift`, 22 assertions (written, never run — see below). The hit-test also asks EVERY candidate under the
  point instead of the first: over a zone there are two, and `first(where:)` was picking by the
  model's own order.
  **An infinite bus is carried to another row.** Its band has neither start nor end, so a drag on
  it did nothing but select; what it does have is a ROW, and that is the gesture — vertical only,
  the horizontal travel read by nobody. The rule is the band's own, and it is ONE definition
  (`infiniteBusLanding`) that the drag and `object.move` both go through: an empty row takes it, a
  row holding ONE other infinite bus SWAPS with it (reordering a stack of buses needs no free row
  to shuffle through), any other occupied row refuses it — a full-width band set down on a clip
  would cover it whole, which is what `moveInfiniteBusToOwnLane` exists to avoid at creation. The
  preview band says the refusal while the hand can still go elsewhere, and the ↕ cursor over a bus
  replaces the trim/fade/move zones `selectionZoneHover` was carving its stored window into —
  three gestures the drag never performed. New command: `object.set_infinite` (there was no door
  onto the infinite at all, so none of this could be verified with no screen).
  **The view goes past the last object, by 40 %.** Downwards: empty ROWS and not a padding, so
  many that the lowest row can be scrolled up to 40 % of the lane area — they take their
  alternating band, they can be aimed at, a range traced on them means something. Rightwards: the
  canvas keeps 60 % of the window empty after the last object, and the same number bounds the zoom
  out — `minZoom = viewportWidth / totalDuration` has a fixed point at `0.4 · viewportWidth /
  contentEnd`, the scale at which the project fills the first 40 % of the screen, which is the rule
  asked for falling out of the arithmetic rather than being clamped on top of it. The headroom is
  added to `totalDuration` and NOT to `contentDuration`: the sticky length goes on answering to the
  objects alone, otherwise it would grow and shrink at every wheel notch. The 60 s floor keeps its
  say for a short project.
  **↑ / ↓ read an object selection too.** They moved the traced passage and nothing else; with
  objects selected and no range traced the key fell through every branch unconsumed, which is the
  arrow that beeps, one family of bug up. The frame the objects FILL is
  adopted now — an object is a passage one can SEE, so one selects it rather than tracing over it,
  the same reading ⌥⌫ makes — and that first press materialises the frame AND moves it in one
  step, the objects being let go of as it leaves them (objects still selected under a range lying
  elsewhere would give ⌫ two answers). At an end it still touches NOTHING, the object selection
  included. An infinite bus is left out of the frame: its stored window is not a passage anybody
  traced.
  And the export's **"Reveal" became "Show in Finder"** in the three languages.
  Verified with no screen: **nothing was built or run** — this machine has no compiler and no
  macOS. `tools/i18n/xcstrings.py check` answers `393 keys, 3 languages, nothing missing` and
  `orphans` is empty; that is the whole of it.
  **Not seen, not heard, not felt, not compiled**: every line above. The send columns under a real
  crossfade; the bus's vertical drag, its preview band and its refusal; the swap; whether 40 % of
  empty room below and 60 % to the right is the right amount under the hand; the arrows on an
  object selection; and "Montrer dans le Finder" in a `.controlSize(.small)` button of the export
  bar, which is a long label for a narrow row.

- **Four things read off the hand** (16 September 2026) — three gestures that answered late or not
  at all, and one click that was being spent on nothing.
  **An infinite bus is carried like everything else.** Its band stayed at its row while an empty
  rectangle was drawn at the target one: the only gesture of the canvas one had to READ rather than
  recognise. The band travels under the hand now (`infiniteBusPreviewDY`, the counterpart of
  `previewOffset`), and `clipRect` follows it — everything hung off that rect, the send links first
  of all, was staying at the row the bus had just left. What a block has NO equivalent of is the
  refusal (an overlap is resolved at the drop, whereas a full-width band set down on somebody's
  matter would cover it whole), so the refusal is said ON the band, in red, where the eye already is.
  And the cursor over a bus is the OPEN HAND, a block's own, in place of the ↕ put there the day
  before: the ↕ named the one axis the gesture has, which is true and is not what a hand arriving
  asks — it asks whether this can be taken hold of at all, and a resize cursor on a full-width band
  reads as an edge one could pull. Never `dragCopy` under ⌥ though: there is no copy of a bus at the
  end of that gesture.
  **The click that comes home from a plugin's window.** Touching a plugin's UI takes the key away
  from the main window — an AU/VST editor is JUCE's own window, a built-in one is an NSWindow of
  ours — and AppKit then treats the next click down here as a FIRST MOUSE: it makes the window key
  and THROWS THE EVENT AWAY unless the view under the point accepts it, which no SwiftUI view does.
  Every gesture had to be made twice, all day, for anyone working with a plugin open. The fix is one
  local monitor (`Shared/FirstClickThrough.swift`): monitors run inside `NSApp.sendEvent`, ahead of
  the window's own `sendEvent:`, so making the clicked window key THERE means the first-mouse
  question no longer has anything to ask by the time it is put — and the event is returned, not
  consumed, so it goes on to whoever was going to get it. Bounded on purpose: only while this app is
  ACTIVE (the click that activates an app from another one is a system convention, not our
  business), never a panel (popovers, menus and tool windows choose their own key policy) and never
  under a modal. Worth knowing generally — ANY window of ours opened beside the main one puts this
  trap back, and it is not the window's fault but the hit view's.
  **A fade is HEARD while it is being made.** The drag drew the curve on every frame and pushed it
  to the engine only at the drop, so one was adjusting a fade from the memory of what the last
  attempt sounded like. It previews live now, and it costs almost nothing for the reason that makes
  everything about fades cheap here: they all live in ONE plugin at the tail of the chain, so a
  preview is two doubles written into it (`setFades`, `previewFadesIn:out:forID:`) — no clip moved,
  no window reposed, no graph recompiled, where the committing path re-reads the clip's position
  and, for a group, lays the whole window down again. The MODEL is not touched (@see
  `EditViewModel.previewFade`): no undo point, no dirty flag, the gesture still commits once at the
  end. And the preview is bounded by the object's CURRENT window — a fade pulled out past its edge
  will grow the object at the drop, but until then that matter does not exist and a fade longer than
  the window would open part-way down its own curve.
  **Deleting the end no longer deletes the fade.** ONE rule — `fadeOutAnchoredAtStart` — at the
  three doors where an end goes: the crop (`updateDuration`), a time selection deleted off the tail
  (`carveTimeRange`) and the Cut tool's keep-the-left. A fade-out starts at a point IN the sound,
  not at a distance from the edge: its start stays put and the fade ends earlier with the edge,
  still reaching silence. A crop PAST that start leaves no fade at all (the whole curve was in the
  piece that went), and pulling the end back OUT leaves the fade alone — what is revealed is matter
  the fade never covered, and a fade that grew with it would be a shape nobody drew. A plain SPLIT
  keeps the old rule and must: the fade goes with the RIGHT-hand half, the one that still ends where
  it ended.
  **CORRECTED on 21 September 2026 — the crop is NOT one of those doors.** Read on screen: moving an
  EDGE and taking MATTER away are two gestures, and only the second shortens a fade. Under the hand
  on a trim handle (`updateDuration` / `updateTrim`, hence `object.resize` / `object.trim` and the
  crossfade's edge travel) a fade keeps its SIZE and travels with the edge it is anchored to — the
  clamps against the object's own length stay the last word, and that is a physical limit, not a
  rule. `fadeOutAnchoredAtStart` and `fadeInAnchoredAtEnd` are now reserved for matter REMOVED:
  `carveTimeRange`, the Cut tool's keep-the-left, a relink onto a shorter file. The fade-in half of
  the 21 September morning's `adfa52d8` was undone in `updateTrim` for the same reason, and kept in
  `carveTimeRange`, which is where it was asked for.
  Verified with no screen: a build; `scenario_families.py` 127 OK, with nine new assertions on the
  four doors (crop, lengthen, crop past the start, tail deleted, cut keeping the left, plain split);
  `scenario_markers.py` ALL PASS; `scenario_plugin_selection.py` 58; `smoke.jsonl` clean; i18n 393
  keys; no window on the headless pid. And an export re-read at RMS, which is what proves the ENGINE
  followed and not just the model: an object cropped so that its fade-out is halved renders a tail
  8.6 × quieter than the same render with that fade cleared by hand.
  Three debts of 15 September were paid along the way, that day's machine having had no compiler:
  everything written then COMPILES, `test_send_columns.swift` (22 assertions) was RUN for the first
  time and passes, and so was the infinite-bus block of `scenario_families.py` — the empty row, the
  swap, and the refusal that moves nothing.
  **Not seen, not heard, not felt**: the band travelling under the hand and its red refusal; the
  click that comes home (AppKit's rule is certain, the feel of it is not); and above all the fade
  heard while it is being drawn, which is the whole point of that change — including whether the
  preview stopping at the object's edge, while the block itself grows past it, reads as a limit or
  as a fault.

- **Seven things read off one session's use, and one question answered** (16 September 2026) —
  clicks that did the wrong thing, names that ran over their neighbours, and a rule that was written
  down but only half applied.
  **The marks became snap targets, and the guide always shows.** That one is two changes, and the
  second is why the first was invisible: `snappedTimePure` knew the grid and the objects' edges and
  nothing else, so an edge had to be eyeballed onto a marker — a mark naming an instant, with
  nothing able to land on it, is a mark doing half its job. A marker's instant, a region's BOTH
  bounds, and the marks an object carries (converted into edit time) are all targets now, through
  one list, `snapTargets`. Two exclusions, and they say the same thing: a HIDDEN row pulls nothing
  (it keeps its content but has stopped saying anything) and neither does a mark pushed behind an
  edge by a trim (it is not drawn — the very bound `ObjectMarkersOverlay` draws by). And the guide
  line, which existed already and only lit up when a snap landed on an object's edge, is now drawn
  for the WHOLE of a move / crop / trim: what one wants to know while pulling an edge is precisely
  whether one is aligned YET, and a line that appears only once the answer is yes cannot be asked
  the question. The colour carries the answer — **dashed grey** while the edge merely follows the
  hand or the grid, **solid yellow** the moment it lands on a mark. Dashed and not merely grey
  because the selection cursor is grey too and one pixel wider: two grey hairlines on one canvas,
  one of them moving under the hand, is a reading nobody should have to make. `snappedTime` returns
  the pair (`time`, `onTarget`), a grid line that FALLS on a mark counting as landing on it —
  the eye sees an alignment there and a guide staying grey over it would be lying.
  **An automated send no longer answers the hand** — which was the question asked, "who wins?".
  The answer was already written: as soon as a parameter carries a point the curve is the authority
  and the static value is no longer heard, no offset and no composition. The signal view had been
  applying it (`automationLocked` greys the knob), the TIMELINE had not: the Send tool's knob, the
  wheel and the inspector's box all went on lowering a send that could not be heard to move. The
  rule now lives at the hand's doors and only there — `selectedSendersWithFreeLevel`, which
  `adjustSendLevelSelected` / `setSendLevelSelected` and the knob's drag read — while
  `setSendLevel(from:to:)` stays exact, being the machine's door and the one an automation writes
  its own static value through. The same split as `updatePan` / `setPanFromHand`. The on/off SWITCH
  is deliberately left out: cutting a send is an explicit intention of silence and keeps the last
  word over any curve (@see `syncSendEngine`). New in the API: `send.list` carries `automated`, and
  `send.adjust_level` is the hand's own door, naming what it `moved` and what it left `locked`.
  **The piano roll opens on its own notes.** It opened on C3 whatever the clip held, so a roll
  written two octaves up looked EMPTY and the first thing one did was hunt for one's own material
  with oct +/-. The notes are centred when they fit in the height available, and otherwise read
  from a semitone under the lowest — a span taller than the window has to be read from somewhere,
  and one reads a keyboard upwards from the bass. An empty clip keeps C3, there being nothing to
  frame. The framing is WRITTEN DOWN on appearing, and that is not an optimisation: oct +/- adds an
  octave to the STORED value, so a window only ever computed would have sent the first press back
  to C3 — a jump away from what one is looking at, made by the one button whose whole promise is a
  single octave.
  **A click in an automation band moves the cursor**, as a click on a lane does. The band was inert
  — a hole in the canvas, the same gesture one row lower doing nothing — and a curve is read against
  the moment it plays at, so going to listen at that instant is the one thing a bare click there is
  for. It follows the RULER's contract and not a lane's: the grey line over its whole height, no
  caret (`caretLane = nil`), the click having been aimed at a curve and not at a row. Anywhere in
  the band, the dead space between the rows included.
  **And a click on a FADE moves nothing at all.** A fade handle falls in the block's upper half,
  where a bare click deselects and sends the cursor away — so a gesture begun a pixel short of
  moving took the cursor off what one was listening to. The same reading the crossfade's three
  gesture parts already had: a click that merely lands on a gesture is not an order.
  **A mark's name takes the room available and not one pixel more.** Zoomed out far enough two
  marks come within a few pixels of each other, and the first name lay straight across the second
  mark, its flag and its own name. Each name now stops at the next mark on its row (or the row's
  end; on an object, at the block's own right edge) and is cut to fit with an ellipsis — measured
  with `GraphicsContext.resolve(_:).measure(in:)` rather than guessed, `MarkerBandGeometry.labelWidth`
  being an approximation that is fine for a grab zone and shows in a drawing. One function,
  `fittedMarkerLabel`, shared by the band and by the marks carried on an object: the same drawing,
  hence the same bug, hence one fix.
  **And a click in the timeline leaves an inline rename.** The one rename nothing closed was a
  marker ROW's name: the annotation selection carries the others out with it through
  `selectedAnnotation`'s `didSet`, but a row is not an annotation and its field stayed open under
  every later click. `renamingID = nil` at the DOOR of `handleCanvasTap`, beside
  `clearPluginSelection` and for the same reason — a guard in the dozen branches below is a guard
  the next branch forgets — and before them, the marker band's own double click setting it again a
  few lines down. Leaving is not cancelling: what was typed is committed on the way out.
  **The question about the Documents prompt, answered: it is per BUILD, not per launch, and it is
  the ad-hoc signature.** `codesign -d -r-` on the built app prints `designated => cdhash H"…"` —
  with no team, the designated requirement IS the hash of that exact binary, and TCC keys its grant
  to the requirement. Every rebuild is therefore a different app as far as macOS is concerned, and
  the same binary relaunched never asks twice. It is the price of `CODE_SIGN_IDENTITY = "-"` and an
  empty `DEVELOPMENT_TEAM`, which are deliberate (see the permanent points) — so it is not a bug to
  fix in the repository. Whoever is tired of the prompt signs locally with their own team ID and
  **does not commit it**.
  Verified with no screen: a build; `scenario_markers.py` 70 assertions all pass, with seven new
  ones on the snap targets (the grid still winning with nothing there, a marker beating the grid
  line beside it, out of reach pulling nothing, a region's start AND its end, a hidden row catching
  nothing, an object's mark pulling at its EDIT time); `scenario_families.py` 131 OK with the send
  block grown; `scenario_plugin_selection.py` 58; `test_send_columns.swift` 22 and
  `test_synoptic_marquee.swift` 21; `smoke.jsonl` clean; i18n 393 keys, no orphans; and
  `CGWindowListCopyWindowInfo` on the headless pid: no window.
  **What no suite could reach, and it is worth knowing why**: the send LOCK itself. The command API
  has no door onto the automations at all — there is no `automation.*` family — so nothing headless
  can lay the point that would close the lock. `send.list`'s `automated` and `send.adjust_level`'s
  `locked` are asserted in their FREE state only. An automation door is the debt that pays this one.
  **Not seen, not heard, not felt**: every pixel of it — the dashed grey guide and the moment it
  turns yellow on a marker; the greyed knob and its automation glyph under the Send tool; the roll
  opening on its own octave; the cursor answering in an automation band; a fade handle that now
  swallows a click; the names cut with an ellipsis; and whether a click in the canvas really does
  read as leaving a rename rather than as losing what one typed.

- **A render one can watch, and hear while it is being made** (16 September 2026) — four things
  asked of the export, and one fact that made three of them cheap. **A DIRECT render stays in the
  window that launched it**: it used to close on the Export button and hand everything to a
  one-line strip — a percentage, and nothing of what was coming out. The settings grey out, the
  waveform grows at the bottom, the progress runs along the bottom edge. The strip becomes the
  FALLBACK and not a second display: it shows whenever a job exists with no window to show it in —
  a background render (which closes the window, as the setting says) or a direct one whose window
  was closed by hand. And `export.run` KEEPS a window, it never OPENS one: same doctrine as
  `hasInterface` guarding the plugin editors, an export driven by a script must not put a window on
  the screen of whoever is working.
  **The waveform grows as it is made**, at no cost to the engine: `EditRenderer::render` already
  takes an `IncomingDataReceiver` and `NodeRenderContext` hands it EVERY rendered block, after
  dithering and just before the write. `OBJExportTap` takes min/max from it into a FIXED number of
  buckets (1024, whatever the length — the memory does not depend on the duration), through relaxed
  atomics and no lock: a lock would make the render wait for a drawing. It is the data's LENGTH
  that says how far the drawing has got, so nothing has to be kept in step with a second number.
  **And the file is LISTENED to while it is written** — the fact that makes this cheap, and worth
  knowing before touching a render anywhere: the engine's temporary wave is a VALID wave from end
  to end. Tracktion's `AudioFileWriter` rewrites its header with the current length every six
  seconds of audio (`numSamplesPerFlush = 48000 * 6`) and seeks back to go on writing, so an
  `AVAudioFile` opened on the file in progress reads exactly what has been flushed, and opening it
  again later sees more. No engine patch, no partial-header parsing, no second copy of the audio in
  memory: **the file IS the buffer**. The price is granularity (nothing before the first flush) and
  starving (a render slower than real time lets the play head catch the writer up — said on screen
  rather than hidden). A separate `AVAudioEngine`, never the project's own. `audible_seconds` is
  deliberately NOT the progress: the render runs ahead of the flush.
  **The trap it turned up, and it is general**: the engine's tap is only remade when the render is
  really launched, and only zeroed by its `reset`, at the end of the graph's construction. Read in
  between, it answers the PREVIOUS render's shape, whole — a second export flashed the first one's
  waveform for some 600 ms. The PHASE is what knows there is nothing of this render yet, so it is
  what says so: `readExportPeaks` answers empty throughout `.preparing`.
  The strip's icon is `waveform` rather than `square.and.arrow.up`, which is macOS's word for 'hand
  this to another app' and not for 'make a sound', and it now names what is being made — "Rendering
  “session”" — since with the window closed nothing else on screen says so.
  Verified with no screen: a build, and `tools/scenario_export_preview.py`, 35 assertions all
  passing — the window kept by a direct render and given up by a background one, a script opening
  none, the waveform caught IN FLIGHT (strictly between nothing and all of it) and never going
  back, nothing shown while preparing, something audible before the end and never past the render,
  the flush lagging the render, a silent render drawing flat, and **the peaks checked against the
  FILE re-read** (the tap's peak against the 24-bit WAV's, under 0.01 apart). Plus
  `scenario_families.py` 131 OK, `scenario_markers.py` ALL PASS, `scenario_plugin_selection.py` 58,
  the two standalone Swift suites 22 and 21, `smoke.jsonl` clean, i18n 397 keys with no orphans,
  and no window on the headless pid. New commands: `export.panel`, `export.preview`;
  `export.status` answers `panel_open`.
  **Not seen, not heard, not felt**: every pixel and every second of it — the waveform growing and
  whether 1024 buckets read well across 420 px, the veil over what is not yet audible, the play
  head, the click and drag that go and listen elsewhere; and above all THE LISTENING itself —
  whether the sound comes out, whether the first flush is long enough to annoy, whether the
  hand-over from the temporary wave to the final file can be heard (in MP3 above all, where it is
  not the same file), and whether "waiting for the render" reads as an explanation or as a fault.

- **Internal renders are FLAC (18 October 2026, branch `feat/flac-renders`).** The engine has two
  render entry points (`renderTrackToFileAsync`: every bake and consolidation; `exportMixToFileAsync`:
  the mix export) and the FORMAT IS CHOSEN BY THE EXTENSION of the destination (`.flac` → JUCE
  `FlacAudioFormat`, anything else → the WAV with the « created by objekat » bext). No engine patch.
  FLAC is **integer, 16 or 24 bits only** (any other depth makes the writer, hence the render, fail:
  `objFlacBitDepth` maps everything but 16 to 24): the 32-bit float WAVs the bakes used to be kept
  whatever went past 0 dBFS, a FLAC clips it at the writer. Nothing may clip in silence, so a render to
  a `.flac` is measured by an `IncomingDataReceiver` (`OBJRenderPeakProbe`, passed to
  `EditRenderer::render` like `OBJExportTap`) and `takeRenderPeak(forFilePath:)` hands the peak back once:
  a consolidation above 0 dBFS raises a dialogue naming it (`warnIfConsolidateRenderClipped`, through
  `notify` so a headless run journals it), `object.render_isolated` into a `.flac` answers
  `peak_linear`/`clipped`. New consolidated waves are `.flac` (`ConsolidateFolders.renderExtension`);
  a definition stores its wave by NAME, so old `.wav` waves load as ever, are never migrated, and the
  sidecar is always derived by `deletingPathExtension` (never `[:-4]` — `.flac` is five characters).
  Export: `ExportSettings.FileFormat.flac` beside WAV and MP3, same rates as WAV, 16/24 + dithering
  (`isIntegerPCM`). **Not converted**: the engine's own derived files (`.wf` proxies, reversed renders),
  the `.wfc` caches (not audio), the MP3's intermediate WAV (32-bit float, deleted after encoding),
  and `render_isolated` into any path that does not end in `.flac` (the caller's choice).
  **A FLAC in progress cannot be listened to**: it has no length before it is closed (the WAV rewrites
  its header every six seconds), so `export.preview`'s `audible_seconds` stays 0 during a FLAC export and
  `ExportAudition` simply finds nothing to play until the end — graceful, not a fault.
  `tools/scenario_flac_renders.py` asserts all of it (decoding through `afconvert`).
  **TAKEN BACK the same day (branch `feat/flac-archive`)**: internal renders (consolidations, bakes,
  re-bakes) are 32-bit FLOAT WAVs again (`ConsolidateFolders.renderExtension = "wav"`), the « clipped »
  dialogue is gone, and the `.flac` waves already written keep loading (a definition names its wave).
  FLAC lives at two doors only, both through `Shared/FlacConverter.swift` (CoreAudio, read back and compared
  before anything points at it): the EXPORT (the engine renders a WAV of the depth asked for — listenable
  while it grows — then converts it, like the MP3) and the ARCHIVE of the clean-up popover
  (« Convert audio files to FLAC », `project.convert_to_flac`, `EditViewModel+FlacArchive`): the WAVs of
  the project folder the project reads → FLAC (integer 16/24 → same depth, exact; float → 24 only if its
  peak is ≤ 0 dBFS; otherwise stays a WAV, reported), paths re-aimed, project modified; the original WAVs
  are left for the clean-up after a save. **The 2-sample lag of a FLAC is FIXED (engine patch `0043`, 18 October
  2026)**: it was not the decoder (JUCE's FlacReader and the proxy WAV are exact) but the node. A clip with
  `canUseProxy()` — every compressed source (FLAC, MP3, OGG) and every REVERSED clip, @see `updateProxyUse` —
  was built as the LEGACY `WaveNode`, whose `LagrangeInterpolator` is never compensated for its 2-sample base
  latency, and which ignored `ResamplingQuality` (those clips were still Lagrange). They play through
  `WaveNodeRealTime` now, like every other clip; no legacy wave node is built outside the engine's tests.
  Measured with an impulse at 4800: exact at every rate pair, WAV and FLAC alike; `scenario_flac_archive.py`
  C3/C5 pass (they were the known failure). A render to an EXISTING path used to APPEND a second RIFF
  (Tracktion's writer opens with `createOutputStream()`, positioned at the end, and expects the caller to
  delete first); both render entry points of the bridge now clear the destination (`objClearRenderDestination`). A reversed clip in a render (`render_isolated`, export on a
  copy) read the ORIGINAL file and played forward: engine patch `0044` makes the render clone adopt the
  reversed file the live Edit already rendered (a clone made before that render ends still plays forward).

- **Four corrections read off the hand** (16 September 2026, the same day, after the seven above had
  been used) — each one a place where the answer given that morning was right about the problem and
  wrong about the remedy.
  **A click on a FADE goes back to moving the cursor.** Swallowing it was the morning's reading, and
  it took one session to see the cost: a fade handle sits in the block's upper half, which is TIME
  like every other pixel of the canvas, and a click there had always meant "listen from here". Over
  a strip nothing announces as special, the one gesture the whole timeline shares stopped answering.
  What made the swallowing unnecessary is already in the wiring: the tap is an `onTapGesture` beside
  a `DragGesture(minimumDistance: 3)`, so a hand that TRAVELS never fires the tap at all — pulling a
  fade has never moved the cursor, and only a hand that changed nothing was being punished. The
  crossfade's three parts keep their return, and for a reason of their own: they carry a SELECTION.
  **A piano roll opens on a C.** The framing added that morning showed the notes and put the bottom
  row wherever the arithmetic landed — G♯2, D4 — so the octave labels named no octave, the black
  keys fell in a pattern nobody recognises, and oct +/- carried the offset for the rest of the
  session. The reference beats the perfect centring: the ideal window is snapped onto one of the two
  C's framing it, and **the one showing more of the notes wins** (a tie to the lower, one reads a
  keyboard upwards from the bass). The ceiling is the subtle half and it rounds UPWARDS — the lowest
  C from which the window still reaches 127, not the highest whose window fits underneath, which
  looks tidier and puts the last eight semitones out of reach for ever; the keyboard simply ENDS, and
  `normalRowPitches` draws no row past 127. It went into a unit of its own, `PianoRollFraming`, for
  the reason `SendColumns` and `SynopticMarquee` are units: it is the half of the feature with
  nothing behind it, so it can be compiled alone and asserted — `tools/test_piano_roll_framing.swift`,
  31 assertions. `EditViewModel.basePitchOnC` is the door the octave buttons and the display's own
  clamp go through, which is what keeps the reference once it has been found.
  **The dashed guide follows a MARK too, and a region crops.** The guide was lit for a move, a crop
  and a trim, and not for the band's own drag — yet a marker and a region are placed against the
  same material an object's edge is placed against. `dragActive` takes `markerBandDrag` and
  `commentDrag` now. The half of it that only shows once a mark is DRAGGED: the band's drag writes
  into the model on every frame, so the mark stands where the hand last put it, and left in its own
  target list it was its own magnet — inside the eight pixels of tolerance, winning every time, the
  mark refusing to move until the hand tore it away. `snapTargets(excluding:)` takes a mark's id as
  readily as an object's since. And a REGION can be cropped at last, by either end, the far one
  anchoring: it is a passage, and a passage whose bounds can only be set at the moment it is created
  is a passage one re-creates rather than adjusts. No vertical for it — cropping is an edge
  travelling in time, and a hand that changed row mid-crop would be answering two questions at once.
  The floor of 0.05 s is not cosmetic: `duration == 0` is what MAKES a point marker, so a region
  cropped to nothing would silently become another kind of mark. `marker.move` gained `snap`, which
  is what makes any of this assertable with no screen.
  **And a row's NAME gives way to the marks.** Capping each mark's own label at the next mark
  (that morning's fix) left the collision that actually shows: the row names are PINNED to the
  viewport while the band scrolls under them, so zooming out piles every mark against the left edge
  under the name that says whose row it is. The name gives way — it is the one thing there that can
  be read from a fragment — and progressively: the room there is, then an ellipsis, then nothing at
  all. The dot stays whatever happens, being the row's colour and the target of the right click that
  changes it. The trap worth knowing: the header needs the LIVE scroll, which no view body may read
  (`cullScrollX` moves in notches of 512 px, far too coarse here). It takes the `TimelineScrollAnchor`
  as an OBJECT and touches `.x` inside its own body — exactly what `StickyToViewportTop` does with
  the vertical — so a scrolling frame invalidates those few rows and not the timeline.
  Verified with no screen: a build; `scenario_markers.py` 78 assertions all pass, seven of them new
  (a marker that does not catch on itself, that still catches on somebody else's mark, a region's
  two ends pulled, both bounds snapped, and the crop as ONE undo); `test_piano_roll_framing.swift`
  31; `scenario_families.py` 131 OK; `scenario_export_preview.py` 35; `scenario_plugin_selection.py`
  58; `test_send_columns.swift` 22 and `test_synoptic_marquee.swift` 21; `smoke.jsonl` clean; i18n
  397 keys, no orphans; and no window on the headless pid.
  **Not seen on screen, nor felt**: every pixel of it — the fade click that gives the cursor back and
  the drag that still leaves it alone; the roll opening on a C, and whether losing the exact centring
  is ever noticed; the dashed line under a mark being dragged and the moment it turns yellow; the
  region's two crop handles, their cursor and the floor they stop at; and the row name shrinking,
  ellipsising and disappearing as one zooms out — including whether a name that vanishes reads as
  making room or as a row that has lost its label.

- **Two faults behind one crash, on undoing an automation** (17 September 2026) — ⌘Z over a curve
  drawn on a PLUGIN parameter was killing the app. Two independent defects came out of the log,
  and only one of them is proven to be lethal.
  **The graph probe was corrupting the heap** (engine patch `0032`). `prepareToPlay` runs on
  SEVERAL threads at once — one Edit rebuilding its graph while another player rebuilds its own —
  and the probe's own journal has always said so: the indices come out in disorder, a heavy `#145`
  finishing after the `#146`…`#162` that overtook it. Its state, though, lives in FUNCTION
  statics, hence shared: `objPreviousCensus` is a `std::map` one thread assigns while another
  reads it. A measuring probe that kills the process it measures — and the plantage is not even
  the worst of it, since it lands anywhere, long afterwards, and poisons the diagnosis of every
  other Debug crash (the `SIGABRT` of 15 September, in `tiny_free_list_remove_ptr` on the way out,
  has that signature). A mutex covers the statics AND the two writes. Debug only, so a Release was
  never concerned — which is also how to test it: if a crash survives in Release, it is not this.
  **And a curve was travelling inside its plugin's state.** A plugin-parameter curve lives IN the
  plugin's tree (`AutomationCurve::checkParenthoodStatus` hangs it there at the first point), so it
  went out in the `stateXML` the model keeps of every plugin — while the model is the SOLE
  authority on curves. The cost was not tidiness: the undo snapshot compares field by field to
  rebuild only what differs (@see `isPatchable`), so the least point laid, moved or deleted made
  the object UNRECOVERABLE — the ⌘Z destroyed it and reloaded its plugin, 757 ms measured for a
  UADx Anthem Synth, for a curve `pushAutomation` lays down again anyway. `getPluginStateXML` now
  strips the `AUTOMATIONCURVE` children from a COPY. Two side effects, both wanted: a curve is no
  longer written twice into the session file, and a copied plugin no longer smuggles a curve the
  model cannot see.
  Measured on the way, and it is what pins the cause: two hammers of 25 undos on the same AU, the
  only difference being the ORDER. State changed INSIDE the snapshot's window → 25 patched, no
  reload. State differing ACROSS it — a curve's own order — → 25 rebuilds, 26 instantiations. And
  those 25 teardowns did NOT crash: headless, with no audio device and no interface, on a 22-node
  graph where the crashing session had 111. So the AU's teardown is not suicidal by itself, and
  what the crash owes to the probe's race cannot be settled from here.
  Verified with no screen: a build; `scenario_families.py` 131 OK, `scenario_plugin_selection.py`
  58, `scenario_markers.py` ALL PASS, `scenario_export_preview.py` 35 OK, `smoke.jsonl` clean; and
  a plugin-state round trip written for the occasion (a param set, saved, reopened: identical).
  **Not proven**: that the crash is gone. Neither fix can be asserted on the gesture itself — the
  API still has no `automation.*` door, which is the debt that would pay this one. In the app it
  reads in one line: after ⌘Z on a plugin curve, `[UNDO]` must say `1 patched` and no
  `[PERF] instrument … instantiated` may follow.
  **Left standing for an hour, then taken down too**: undoing a plugin's parameter VALUE still
  rebuilt the object and reloaded the AU, the state there really having to be restored. That is
  the entry below.

- **A plugin's state is put back, the plugin is not put back together** (17 September 2026, the
  same day) — the question that ended the entry above, asked as it should be: why rebuild an
  object whose plugin nobody deleted, when all that has to travel is a value? Undoing any setting
  of any plugin destroyed the object and reloaded its instance — 757 ms of AU for a knob — to end
  up, at the end of that load, applying exactly the state one could have handed it on its own.
  Three pieces. An engine door, `applyPluginStateXML:forPlugin:`, the counterpart of
  `getPluginStateXML:`; `isPatchable` accepting a difference CONFINED to the states
  (@see `adoptingPluginStates`, which refuses as soon as the chain's shape moves — a plugin
  added, removed, reordered, a rack facing a plain plugin — so the strict equality by subtraction
  closes on everything else as before); and `pushPatch` pushing the state of the leaves whose
  chunk has actually moved, and of those only.
  The two traps were where they were expected, and a third was not.
  **An EXTERNAL plugin already knows how**: `restorePluginStateFromValueTree` on the live
  instance, plus the reassert the reloading path already schedules, an AU not yet initialised
  refusing `setStateInformation` in silence.
  **A BUILT-IN wants its properties copied**, and copying them is not enough: it must be a
  REPLACEMENT. A `CachedValue` with a default writes NOTHING until somebody sets it, so a
  parameter still at its factory value is ABSENT from the saved tree — recopying what the tree
  HAS would leave standing precisely the settings being undone. A property the saved state lacks
  is therefore REMOVED, which drops the `CachedValue` back onto its default, which IS the value to
  restore. Never the whole tree: that would carry the identity (`id`, the live instance's
  EditItemID) and the children (the automation curves, which belong to the model).
  **And writing the property does not move the parameter.** `AutomatableParameter::valueTreePropertyChanged`
  refreshes the `CachedValue` and stops there on purpose, to avoid a loop with the reverse race —
  so `currentValue`, the one the audio reads and `getPluginParams` reports, stayed where it was.
  `updateFromAttachedValue()` on every automatable parameter is the door, and it is what every
  internal `restorePluginStateFromValueTree` does after its own copy (@see `EqualiserPlugin`).
  The one that cost the most to find has nothing to do with plugins: `automationTouchOrder`. It is
  a UI memory the engine knows nothing about, persisted, and recorded WITHOUT an undo point on
  purpose — touching a fader is not an edit. So it moves between two undo points, and left out of
  the probe's whitelist it alone made every object unrecoverable: the object was rebuilt for the
  MEMORY of having touched a parameter. Anything else recorded outside the undo stack will do the
  same, and the symptom says nothing — it is a rebuild, not an error.
  Verified with no screen: a build; `tools/scenario_plugin_state_undo.py`, 10 assertions, written
  for this and passing for a built-in AND for a real AU (`--external=aumu,UI15,UADx`) — the value
  comes back, the plugin answers straight away (a rebuilt object's does not, it reloads
  asynchronously), the object is back where it was, and the undo takes **1 ms and 3 ms** where
  every measurement of the old path sat between 590 and 760 ms. The engine log says the rest:
  `0 rebuilt, 1 patched`, and not one `instantiated` after the first. Plus `scenario_families.py`
  131 OK, `scenario_markers.py` ALL PASS, `scenario_plugin_selection.py` 58,
  `scenario_export_preview.py` 35 OK, the three standalone Swift suites 22 / 21 / 31,
  `smoke.jsonl` clean, i18n 397 keys.
  **Still not proven, and it is the same debt**: the GESTURE this was written for. The command API
  has no `automation.*` door, so the scenario takes the same road by the other end — a parameter
  set outside the snapshot's window moves exactly what a curve moves, the plugin's tree. In the
  app it reads in one line, as above: `[UNDO] … 1 patched`, and no `[PERF] … instantiated` behind it.

- **The sound list becomes a table of contents, and a lost file can be found again**
  (19 September 2026, ON THE BRANCH `claude/sound-list-left-panel-tz0nww`, NOT on `main`;
  written blind, COMPILED AND RUN the same day — see the last paragraph) — the left panel had columns saying in figures what the timeline says in
  pixels one row further right, and the app had no word at all for the thing that actually breaks
  a session: a wav that is no longer where it was.
  **The list.** No more columns, no more sort headers — a sort one can change is a sort one has to
  re-establish. What is left is the order things HAPPEN in and the shape the project really has:
  the tree of its groups, sorted PER LEVEL OF SIBLINGS (earliest first, the higher row winning a
  tie, the original index settling the last one — `sort` is not stable in Swift and two objects at
  the same instant on the same lane would swap places from one recomputation to the next). The
  chevron IS the timeline's fold: one state, two views. An icon per kind, a sound object being a
  `.clip` that carries a `definitionID` and nothing else telling it from an ordinary sound.
  Colours are the BLOCK's rule turned through 90° — a 3 px strip down the left edge in
  `customColor ?? stemColor` where the block puts its name band, the row's ground in the stem at
  the block's own opacities to the digit. `soundListRows` sits beside `buildLaneEntries` and the
  head of the file names their divergence rather than hiding it: two walks of one tree drift
  unless they are read together.
  **A missing file is a GHOST, and that is the fact everything else follows from**: a file it
  cannot open makes `addSoundObject` give up BEFORE the clip exists (`OBJEngineCore.mm:1634`), so
  the object sits in the model with no clip, no chain, no fades, no sends and no plugins — and
  until now, with nothing said about it anywhere. Hence a repair CREATES the object rather than
  correcting a path: `rebuildClip` is `applyDefinitionWave`'s sequence word for word, plus
  `pushFadeCurveTree`; the plugins come back on their own, `engineAddClip` ending by compiling the
  chain of any object that has one.
  **The trap the detection is built around**: the predicate is read by the canvas once per block
  per frame, so a `FileManager` call in `isMissing` would put a stat() — on a network volume, a
  stat() that BLOCKS for seconds — inside the drawing pass. The disk is read in ONE function,
  `rescanMissingFiles()`, at the doors where the answer can have changed; everything that draws
  reads a dictionary keyed by PATH, deduplicated before the stat and written back only if it
  DIFFERS (the property is observed — an equal dictionary reassigned on every mount notification
  would invalidate the timeline for nothing).
  **An unmounted volume is not a lost file.** `/Volumes/<name>` missing as a directory answers
  `volumeOffline`, the menu names the drive instead of offering a search, and a watch on
  NSWorkspace's mount notifications makes the state mend itself.
  **Accidents come by packets**, which is the whole of `PathRelink`: repairing one path teaches a
  prefix, compared BY COMPONENTS with the longest common suffix taken away, and taken as far as it
  goes so the rule holds for the file's siblings and not for that one file. Applied on a COMPONENT
  BOUNDARY, never on the raw string — `hasPrefix` would match `/Users/n/Sons2` under
  `/Users/n/Sons` and rewrite a folder nobody named. Only what resolves onto a file that EXISTS is
  kept, so the count offered is a count of things that will work. **The question comes BEFORE the
  repair** (`resolvableByPropagation` changes nothing), then ONE `repairPath(…, propagate:)`:
  asking afterwards would put two undo points where the hand made one gesture.
  **Repairing is not replacing**, and they are two menu entries because they are two intentions —
  replacing is deliberate, acts on one object, propagates nothing, and is offered whether or not
  anything is missing.
  **The clamp**, when the new file is shorter: the window SLIDES BACK first (the length one chose
  is worth more than the exact place it was taken from), and only a window longer than the whole
  file has its LENGTH cut. Shorter beats reading emptiness, and one ⌘Z gives back what there was.
  The file range a clip consumes is `[offset, offset + duration × speed]` whether it plays
  forwards or in reverse — reversing decides where the material is heard, not how much there is.
  **The red is drawn in FOUR places**, which is what the search for it turned up: the two rich
  views, the batched `Canvas` past a hundred objects, and `InfiniteBusBandView`, which REPLACES a
  group's block once the bus is infinite and would have dropped the red the day one was. Hence
  `Shared/MissingFileLabel`, which the four read and the sound list makes a fifth reader of. And
  the red alone was NOT legible: a name band is white plus a tint, one of the ten stems IS red
  (≈1.3:1, which is not a poor contrast but none at all) and the object pastels include salmon —
  so a white halo, the band's base being white whatever the tint, and the only remedy that costs
  no layout.
  Session format 13 → 14 (`fileSize` on a clip, read BY PATH because the sites that copy a clip
  rebuild it field by field and would drop it). i18n 421 keys, three languages, no orphan.
  New commands: `project.missing_files`, `project.rescan_missing`, `object.replace_source`,
  `project.relink_path`, `project.relink_preview`, `project.relink_folder`; `object.get` /
  `object.list` gain `missing` and `missing_reason`.
  **Written with no compiler, no macOS and no screen** — the only thing executed at the time was
  `python3 -m py_compile` on `tools/scenario_relink.py`, a syntax check that proves nothing about
  what it asserts. **Settled since, on a machine that has all three** (19 September, the entry
  below): it COMPILES, in Debug and in Release, with no new warning; `tools/test_path_relink.swift`
  passes its 36 assertions and `tools/scenario_relink.py` its 46, both run for the first time.
  Two of those assertions could not pass as written, and both are worth knowing: the marker suite
  still pinned session format 13 against the 14 this branch bumps to, and the relink suite compared
  a path the app DISCOVERED (resolved by `FileManager`, `/private/var`) against its own `mkdtemp`
  root (`/var`) — the macOS symlink, failing on a thing that says nothing about the relink. The app
  was right in both cases; the suites were fixed.
  **Still not settled, and it is the whole design**: whether a relinked object actually SOUNDS.
  Nothing here proves the ENGINE followed rather than the model alone — the export re-read at RMS
  is what would, and it has not been written. Then every pixel: the strip and the indentation, the
  badge in three languages in a 240 pt panel, the red on a red stem band and on a salmon pastel
  with its halo, the two context menus, the three panels and the propagation alert.
  One reading left open on purpose: in the list, a double click on a sound object OPENS it for
  editing (the timeline's own gesture). It could instead mean "show me its N placements", which is
  what the request literally said. Cheap to change, and the eye decides.

- **The list and the timeline say the same thing, and a group says what it holds**
  (19 September 2026, ON THE SAME BRANCH, after the entry above had been used for the first time)
  — six things read off the hand, and one owed for a while.
  **A glyph per kind, on BOTH sides of the window.** The list had icons and the timeline had none,
  so nothing tied a row to the block it names. One definition for FIVE readers,
  `Shared/ObjectKindIcon` — the four places a block's name is drawn (`SoundBlockView`,
  `GroupBlockView`, `InfiniteBusBandView`, the batched `Canvas`) plus the list — for exactly the
  reason `MissingFileLabel` sits beside it. In the `Canvas` the glyph travels INSIDE the resolved
  text (`Text(Image(systemName:))` lays out as a character): one resolve, one cache entry, one
  draw, cropped with the name, where a second image would need its own width and its own clip per
  block per frame — in the regime that exists because there are too many blocks to afford that.
  The cache key carries the icon AND the name, two clips being able to share a name and not a kind.
  **A sound object is a waveform in a circle, and STAYS one while open.** That is the subtle half
  and the trap worth keeping: opening one materialises its content, so its `kind` genuinely becomes
  `.group` and `restoredSubtree` clears its `definitionID` ON PURPOSE. Nothing on the object can
  tell it from a plain group, so the glyph turned into a folder on the double click and back on
  closing. Only the view model knows (`isInObjectEditStack`), so it is passed in — a block is pure
  presentation and is told.
  **The colour strip is 16 px and not 3.** A hairline separates two rows, which is not the job: it
  must name a colour one RECOGNISES against the ten stems and the object pastels, and 3 px of
  salmon and 3 px of pink are the same stripe.
  **Selecting an object brings it into view in the list** — a table of contents that does not
  follow the hand stops being one. Anchored CENTRE (what one wants is what sits AROUND the thing
  selected), and three deliberate silences: only when the object to look at CHANGES, so ⇧ and ⌘
  leave the view where the eye is; never for a selection of several, there being no one row to show
  and no right to choose one; never while one is typing in the search field.
  **A group takes the name of what it holds** — `Kick + Snare + Hat`, read from the HIGHEST lane
  downwards, which is the order the eye takes a stack of lanes in. "Group" says what a thing IS and
  never which one; thirty groups were thirty rows carrying one word. A MIDI clip takes its
  INSTRUMENT's name. A name somebody typed always wins, and clearing the label gives the composed
  name back. The arithmetic is its own unit, `ComposedName` — the half with nothing behind it,
  hence assertable with no screen (`tools/test_composed_name.swift`, 27). Fifty characters, at most
  five names, then `+3` (how many are not shown, not merely that some are not). `50/N` is a FLOOR
  and not a rule: a name shorter than its share hands the remainder back and the surplus goes round
  again, so `Kick` pays for `Contrabass_ambiance` instead of spending ten characters on blanks —
  repeated until nothing more can be given back, one pass leaving the second-longest cropped while
  the shortest's budget sits unused. The ellipsis is counted INSIDE the limit, which is what makes
  the budget honest. The sort is TOTAL — lane, then instant, then stored order — the same trap
  `soundListRows` carries a comment about: `sort` is not stable in Swift, and a group that renamed
  itself between two recomputations would be worse than one called "Group".
  **And the list has a right click → Show in Finder**, reusing `export.reveal` — the same sentence
  about the same gesture, already in three languages. Withheld where it would lie: a group, an aux
  and a MIDI clip own no file, and a MISSING one would open the Finder on the folder that no longer
  holds it, contradicting the relink entries just above it in the same menu.
  Verified with no screen: Debug AND Release build, no new warning (the nine non-nullability ones
  in touched files were blamed to their origin commits and all pre-date the branch);
  `test_composed_name.swift` 27, including a sweep over 72 input shapes proving the 50-character
  budget is never overrun (worst case exactly 50); the naming driven end to end through the API —
  three sounds on lanes 2/0/1 grouped reading top-down with the long name absorbing what the short
  ones returned, a manual name winning, a 57-character instrument cropped to exactly 50. Plus every
  suite: relink 46, markers 78, families 131, plugin-selection 58, export-preview 35,
  plugin-state-undo 5, the four other standalone Swift suites 36/22/21/31, `smoke.jsonl` clean,
  i18n 421 keys, no window on the headless pid.
  **The MIDI half could not be driven the ordinary way**, and it is a debt of the same shape the
  repo already knows: `setInstrument` exists in the view model with NO API door onto it, so nothing
  headless can put an instrument on a clip. It was verified through the door that does exist — a
  session saved, an instrument injected into the file, the project reopened — which works and is
  not the gesture. A `midi.set_instrument` would pay it.
  **Not seen on screen**: every pixel — the 16 px strip against the pastels and the ten stems, the
  glyphs at 9 pt in BOTH drawing regimes (the rich views and the `Canvas`, which is where a glyph
  silently differing would show), the scroll that follows the selection, the composed names on real
  material, and the Finder entry in a narrow menu in three languages.
  **One cost measured nowhere**: `displayName` on a group now sorts its children and builds a
  string on every read, and it is read while drawing. Groups are far fewer than the hundred-object
  threshold so it is expected to be invisible, but no screen here could measure it. Left UNCACHED
  deliberately — a second cache is above all a second cache to invalidate (@see the head of
  `EditViewModel+ListRows`).

- **The snap is the grid's, the detent is the value's** (19 September 2026) — read off the hand: an
  automation value landed on whole dB only when the SNAP was on, which was a misreading of what was
  asked for. The two are not one switch. The snap is the GRID, hence TIME: it says where a thing is
  PLACED — an object, a mark, an automation point — and turning it off is how one places something
  between the lines. A DETENT says what a thing is WORTH, and it exists to lower the precision, so
  that one does not have to decide between -3.0 and -3.4 dB. That is wanted whether or not one is
  working on the grid, so it answers to nothing: not the snap button, not ⌘. Exactly the rule the
  pan was given on 15 September, and it was already written down there — the automation band simply
  had not read it. `snappedV` / `snappedStep` became `detentedValue` / `detentedDelta` and lost
  their `snapOn` guard; `snappedT` keeps it, being the axis the grid is actually about. A plugin
  parameter still has no detent at all, and that is not an oversight: its 0…1 is normalised, so
  there is no unit to round to (@see ParamRef.valueStep).
  **The sweep the correction asked for**: every reader of `snapEnabled` / `effectiveSnapEnabled` /
  `effectiveSnapGrid` in the app was read, and the automation band's vertical axis was the ONLY
  non-temporal one. The rest are the ruler, the timeline's drag and guide, the piano roll (its
  PITCH never having been snapped), the paste position, and the persistence. The inspector's and
  the synoptic's boxes have their own always-on rounding (`DragValueBox.snap`), which never was the
  grid's.
  One adjacent gap came out of it and is fixed here: the **Send tool's knob** was the only hand
  laying down a dB with no step at all — `setSendLevel` being the machine's door — while the
  inspector's box for the same send rounds and `ParamRef.valueStep` declares a whole dB for its
  curve. One send, three controls, two answers. `setSendLevelFromHand` is the door now, and the
  drag works from anchors, which is what makes rounding the result safe (@see EditViewModel+Pan for
  the day compounding cost a whole gesture). `adjustSendLevelSelected` deliberately stays exact: it
  READS the stored value and adds, so rounding there would throw away every delta smaller than half
  a step and freeze the ⌘-fine of the inspector's box.
  Verified with no screen: a build; `scenario_families.py` 131 OK, `scenario_markers.py` ALL PASS,
  `scenario_plugin_selection.py` 58, `scenario_export_preview.py` 35 OK, `scenario_relink.py` ALL
  PASS, `scenario_plugin_state_undo.py` 5, the three geometry suites 22 / 21 / 31, `smoke.jsonl`
  clean, i18n 421 keys with no orphans, and no window on the headless pid.
  **What no suite can reach, and it is the same debt as ever**: the command API has no
  `automation.*` family, so nothing headless can lay a point and read back what it is worth. Nor
  can it drive the Send tool's knob — `send.adjust_level` goes through the door that stays exact.
  Both changes are the HAND's doors, and only the hand sees them.
  **Not felt**: a curve dragged with the snap OFF and landing on whole dB all the same; the Send
  tool's knob clicking from dB to dB; and whether the dB still left between the steps by ⌘ in the
  inspector's and the synoptic's boxes is wanted or is one more value nobody meant to type.

- **A cut does not re-aim the selection: the selection follows the matter** (22 September 2026) —
  `EditViewModel+Cut.swift:116` used to write `selectedIDs = result` outright, `result` being BOTH
  halves of a plain division (or the survivor, for an oriented one). So cutting with nothing
  selected left two objects selected out of nowhere, and cutting object B while A was selected
  quietly took A off the selection. The rule now: an object never selected keeps none of its
  pieces selected; an object that WAS selected hands its selection to whichever piece survives it,
  and to the SHORTER one when both do (a plain division) — cutting is most often done to throw a
  small scrap away (a breath, a click, a count-in), and pre-selecting that scrap saves the click
  that follows. A tie goes LEFT, and costs nothing: the left half always keeps the object's own id
  (every branch of `_splitInternal` hands the fresh UUID to the right piece, never the left), so
  "equal duration → left" does not even touch `selectedIDs`. An object selected but not itself cut
  is left exactly as it was — read off `selectedIDs` BRUT, before the split, which is what the eye
  actually sees in surbrillance.
  The arithmetic went into its own unit, `Shared/CutSelection.swift` (`cutSelectionSide`), for the
  reason `SendColumns` / `SynopticMarquee` / `PianoRollFraming` / `ComposedName` are units: it has
  no model behind it, so it can be compiled and asserted alone — `tools/test_cut_selection.swift`.
  `cut(ids:atTime:keeping:)` now RETURNS the pieces it produced (`@discardableResult`), which is
  NOT the same thing as the selection any more — `object.split_at`'s answer keeps `ids` naming the
  pieces (so `tools/scenario_families.py`'s pre-existing split fixture, which reads
  `halves["ids"]`, did not have to change) and gains a `selection` field for the new rule. The same
  function also closes two things left dangling by a cut: a `selectedAnnotation` naming a marker
  the cut swallowed (the same pruning `applySnapshot` already does after an undo), and a
  `selectedCrossfade` naming one of the objects cut — left standing, ⌫ would have aimed at a zone
  that may no longer exist. `object.ripple_cut` had the same fault in its own shape
  (`EditViewModel+Ripple.swift`, an outright `selectedIDs = []`) and lost it the same way: what
  `carveTimeRange` swallows is pruned by `remove(id:)`, what survives keeps its id (`keep: "left"`
  truncates it in place, `"right"` only advances its start), so the selection simply has nothing
  to rewrite.
  The one trap worth knowing for whoever next touches a ripple from a script: its scope with NO
  container is the WHOLE TIMELINE (documented already, easy to forget) — a ripple test fixture
  left at the top level reaches every other lane's matter at that instant, which is exactly what
  broke three unrelated, pre-existing assertions the first time this was tested (an old split
  fixture on another lane vanished into a ripple's hole 300 ms away). Fixed by giving each such
  fixture its OWN one-member group first, and by sweeping every object this session's new test
  block introduces before it hands back to the rest of the file (an object.list diff, taken before
  and after) — a stray fixture at a high lane number shifts where the pre-existing "last row"
  assertions expect the floor to be, which is its own lesson: **a test fixture that outlives its
  own test is a fixture the NEXT test has to know about.**
  Verified with no screen: a Debug build, no new warning; `tools/test_cut_selection.swift`, 15
  assertions (the arithmetic alone: 80%/20%/exact-middle splits, the 1e-9 tolerance either side of
  a tie, a negative-start object, `keeping` overriding duration outright, a six-case sweep);
  `tools/scenario_families.py` grown to 185 OK (18 new assertions driving the rule end to end
  through the API — nothing selected, the untouched neighbour, the shorter piece inheriting a
  plain division, the tie, a whole multi-object selection, an object selected but not cut, `ids`
  vs `selection` in the same answer, `keep: "left"/"right"`, `object.ripple_cut` both ways, a
  GROUP, a CHILD of an open group, and an undo bringing the object back whole); `scenario_markers.py`
  ALL PASS; `scenario_plugin_selection.py` 58; `scenario_export_preview.py` 35 OK;
  `scenario_relink.py` ALL PASS; `scenario_plugin_state_undo.py` 5; the five other standalone Swift
  suites 22 / 21 / 31 / 27 / 36; `smoke.jsonl` clean; i18n 429 keys, no orphans; and no window on
  the headless pid.
  **Not seen, not felt**: every pixel of it — the Cut tool's drag (nothing/⌥/⌘ orientation), a
  marker or a crossfade zone actually catching the loss on screen rather than through
  `annotationExists`/`selectedCrossfade` read back over the socket, and whether losing the
  selection on a bare, unselected cut (the case the whole rule was written for) reads as help or as
  one fewer thing confirmed by the eye.

- **The waveform cache stops costing what the sounds cost** (22-23 September 2026) — three
  complaints, one cache: it weighed almost as much as the sources it described, it was slow on a
  first open, and a project's `waveforms/` folder received `.wfc` of sounds that project had never
  heard of. Eleven commits, each buildable and revertable alone, because the two levers on SIZE had
  to stay SEPARABLE — the representation (int16) and the resolution (one mipmap level fewer) touch
  no function in common, so either can be reverted on its own and the two compared by eye.
  **int8 was the plan and int8 is wrong**, and the arithmetic is worth keeping because it will come
  back the next time somebody wants the cache smaller: `maxBlockHeight` is the VIEWPORT's height, so
  a block reaches ~900 px and `mid ≈ 450`; `maxWaveformDB` is 24 and the gain multiplies `mid`. Half
  a quantisation step × gain × mid puts int8 at **28 px of stair-stepping** and int16 at 0.11 px —
  and those 28 px land in the QUIET material, which is precisely what the gain exists to inspect. No
  arrangement of 8 bits escapes it (the question was asked): what the drawing needs is RELATIVE
  precision, because `clampY` hides the error on loud values, and 1/900 relative is ~10 bits of
  mantissa. A minifloat gives 14 px; *block floating point* gives 1.8 px until a transient sits
  beside its own tail, which is the material this program is for. **~14-15 bits is what the problem
  demands, which is what int16 is**, and the prize for going to 8 bits would have been 12 MB.
  **Dropping the 10 000 peaks/s level** (90% of a mipmap's weight) hands the 3 000–30 000 px/s band
  to the PCM path that already existed and costs nothing to store. It needed a prerequisite nobody
  had noticed: the samples mode drew ONE interpolated point per pixel — true at 1.6 samples/px, an
  alias at 16 — so the waveform would have THINNED on crossing the new threshold, with moire on the
  scroll. Hence a real min/max envelope per pixel, degenerating to the old interpolation under one
  sample per pixel so nothing changes where the mode used to start. And with it a region LRU keyed
  by `(path, slice)` instead of by path alone: at 3 000 px/s the canvas shows 20-40 lanes at once,
  where 30 000 px/s showed 0.05 s of timeline and one region per file was enough.
  **The spill was real** and was proven in isolation — a new project with ZERO objects, saved into a
  virgin folder, received a 92 MB `.wfc` of a file it had never opened, because
  `waveformsDirectory.didSet` wrote the WHOLE memory cache into whichever folder became current. The
  memory cache stays shared between projects on purpose (that is a benefit, not the bug); the flush
  is filtered through what the INCOMING project names, and `load` re-reads the target folder on the
  main actor JUST BEFORE writing — a big file takes a second, and a second is enough for a Save As
  to move the target.
  **And the envelope read channel 0 alone** while its comment claimed a mono mixdown. A mixdown
  would be worse, not better: out-of-phase channels cancel, so it would draw SILENCE over real
  sound. Peaks take the UNION of the channels' envelopes, a sample region takes the channel of
  largest magnitude with its sign, so the two paths agree either side of the threshold. Visible on
  existing projects: stereo material sitting on one side now draws LOUDER than it did.
  **The bug the testing found**, and the one to remember: a region is about as wide as the slot it
  is filed under, so a replacement is the ORDINARY case — and its memory was freed without the byte
  count hearing about it. The count climbed on memory nobody held, crossed `regionByteCap`, and from
  then on every region was evicted the instant it was decoded, each eviction forcing the re-decode
  that inflated the count again. Its signature is an eviction for EVERY decode: 18 705 of each at
  10 000 px/s with 40 lanes, where the regions actually resident came to 15 MB against a 48 MB cap.
  The widened-window constants were the suspect and were innocent.
  **The trap every test here is built around, and it produced a false negative during the
  investigation**: `--headless` proves NOTHING about this cache. With no Canvas,
  `ensureWaveformsLoaded` never fires, so nothing is computed and a headless run concludes there is
  no problem with a cache it never touched. `waveform.preload` exists for that, and answers
  `available: false` in headless so a scenario can refuse to pretend.
  Measured, RELEASE build, real 1.2 GB project, cache emptied first, driven over the API in UI mode:
  `waveforms/` **485 MB → 19.7 MB (÷24.6)**, RSS max 3.76 GB → **968 MB**, mipmap compute 1.82 s
  cumulative. Thrash at 10 000 px/s / 40 lanes: 18 705 decodes → **258**, decode work 106.4 s →
  **2.57 s**. `tools/test_waveform_peaks.swift` 54/54 including the assertion that IS the int16
  decision (`maxAbsoluteError × 15.85 × 450 < 0.5` px); the `.wfc` header checked byte by byte.
  Non-regression: smoke clean, families 185, markers ALL PASS, plugin-selection 58, export-preview
  35, relink ALL PASS, plugin-state-undo 5, the six standalone Swift suites, i18n 429 keys, no
  orphans, no visible string added. Session format untouched; `.wfc` format 2 → **3**, a v2 file
  being rejected and recomputed once per project, which is what `loadFromDisk` has always done.
  New commands: `perf.waveforms`, `waveform.preload`.
  **A figure NOT to trust, and why**: no comparison against `main` under this protocol is possible,
  the bench reading instrumentation `main` does not have. The 3.14 s quoted during the investigation
  came from standalone benchmarks of the compute stage alone and is NOT comparable to the 5.45 s
  wall measured here. What IS comparable is Debug against Release on one protocol: the compute stage
  runs **40× faster optimised** (72.1 s → 1.82 s). A lag felt at high zoom from Xcode's Play is
  largely that — `sampleEnvelope` costs 185 ms/frame at `-Onone` and 0.91 ms at `-O`.
  **Not seen on screen — not one pixel of any of it.** The reading that DECIDES: a dense, bright
  sound (cymbal, noise), block stretched to full height, the waveform pill at **+24 dB**, compared
  between the int16-only build and the complete one — no stair-stepping expected, and if there is
  any, the arithmetic above is wrong. Then the 3 000 → 30 000 px/s band by steps with scroll,
  watching the envelope's THICKNESS on crossing 3 000 (a sudden thinning means the aliasing is not
  solved), holes, and moire. Then two clips of one take at distant source offsets, a compressed
  source, and an open group in deep zoom — its composite band has NO samples path
  (`GroupWaveformView`), so it caps at 1 000 peaks/s and will show steps where top-level blocks are
  smooth; that is the main argument if the eye rejects the level removal, and the documented
  fallback is `[100, 1000, 3000]`, the same one-line array. **For an A/B, give each build its OWN
  copy of the project folder** (`cp -R`): two builds on one folder invalidate each other's cache at
  every launch.
  **Still doubted besides**: one assertion of `tools/scenario_waveform_cache.py` FAILS reproducibly
  — reopening a project already seen in the same process reads one mipmap off disk where zero was
  expected (waste, not a wrong result; the suspect is the macOS `/private/var` vs `/var` split
  showing as two spellings of one path in a dictionary keyed by string, the class of bug
  `PathRelink` already knows — a hypothesis, not a proof). `regionMinSpan`'s constants (×8, ceiling
  6 s) were chosen and never measured. Orphaned `.wfc` are NOT collected, deliberately: the cause is
  closed and the existing files are left alone, so they become ~80% of a `waveforms/` folder — an
  ugly ratio over an absolute size that no longer grows. And a `.wfc` is still named by BASENAME
  alone, so two sources sharing a file name share a cache file and invalidate each other:
  pre-existing, out of scope, worth knowing the day an unexplained recompute appears.

- **Automation is selected by a STRETCH OF TIME, and transformed as a block** (22-23 September
  2026, merged into `main` on the 23rd, then rebuilt the same day on the first real use).
  A curve was read point by point, so halving a crescendo meant taking every point by hand:
  deciding on a NUMBER where the ear only asked for a RATIO. One draws round a portion now and
  transforms it whole, with the eight grips the timeline's other surfaces already have.
  **The selection is a STRETCH OF TIME, and it is the TIMELINE'S OWN** — there is no second kind,
  and the day there briefly was one is the lesson: ↑ and ↓ moved one frame or the other depending
  on what had last been touched, and nothing on screen said which. It collapses on a fact already
  in the model — `SoundObject.automationSpan` says "one row = one lane", and a band's row `i` is
  laid at `entry.displayLane + 1 + i` — so a curve's row is nameable by `TimeSelection.lanes`
  exactly as an object's lane is. `stepTimeSelectionLanes` then walks onto it and off it again,
  the caret appears there and playback starts from it, none of which had to be written.
  A rectangle would frame THE MATTER IT FOUND; a stretch of time goes on existing when it is
  EMPTY, which is the only reason a passage of automation can be copied at all — a bounding box of
  points has no length to replace and nowhere to put a silence.
  **What belongs to automation is a READING, not a state**: `automationRowsOnScreen()` says which
  rows are unfolded and at which lane, `automationRowsInTimeSelection()` filters them. Empty means
  the selection is on objects, and that is how the keys tell the two apart — nothing stored,
  nothing to keep in step. The point selection stays stored (points can also be picked one by one)
  and is read off the frame by ONE hook, `timeSelection`'s own `didSet`: tracing, ⇧-extending,
  the arrows and undo all pass through that property, so none of them can forget to bring the
  points along. Picking points on their own clears the frame BEFORE laying them down, since that
  hook would otherwise undo the very call making it.
  Times travel in ABSOLUTE timeline seconds; a row's zero is its object's start, so the conversion
  lives at one door (`AutomationRowOnScreen.origin`), taken the way the LAYOUT takes it — an
  infinite bus has no start and its band begins at the timeline's zero whatever its object says.
  **⌫ is gated on `automationSurfaceHasKeyboard` and not on the point set**, and that is a trap
  rather than a nicety: a selection lying on automation rows must SWALLOW ⌫ even holding no point,
  because falling through hands those lanes to the object deletion, which resolves a display lane
  back to a BASE lane — and the base lane of a row inside a band is the band's OWNER.
  **The CLICK rules are the timeline's, called and not copied** —
  `EditViewModel.handleTimeSelectionClick` holds the caret, ⇧ and ⌘ for both surfaces, lifted out
  of the tap handler where they sat between two hit tests. A plain click lays the caret on the lane
  aimed at (so `onSeekToTime` no longer clears it: the ruler's "no caret on a lane" contract is
  what a row being a lane retires, and the caret is where the arrows and ⌘V start from); ⇧ extends
  from an anchor that does not move, so a second ⇧-click aimed back inside SHORTENS the range; ⌘
  toggles one lane. Clicking a POINT keeps priority over all three — the hand was aiming at a
  point, not an instant — which is the ordering the drag already used.
  **A TIME SELECTION HOLDS ONE KIND OF LANE**, decided by where the gesture started
  (`EditViewModel.confine`). Not tidiness: object lanes and automation rows answer the same keys
  differently (⌘C copies clips or a passage of curve, ⌫ deletes objects or points), so a mixed
  selection has to pick one and silently drop the other — and before the rule, a rubber band
  dragged over objects whose bands happened to be open quietly became a selection of automation
  points. The cost is stated: no passage can cover a clip AND its own curve, and nothing will be
  able to express that without lifting the rule.
  **The grips show over the ZONE**, not over any row the box crosses — a row runs the band's whole
  width, and the old reading lit eight squares up with the hand screens away from them.
  **Copy / cut / paste** sit beside the MIDI notes' clipboard and are modelled on it. A passage
  lands ON THE SELECTION — its rows and its start — which is what makes the arrows worth having:
  copy a passage of volume, walk the frame down onto pan, paste, and the curve arrives at the SAME
  INSTANT on the other parameter. The range is REPLACED, not added to (an automation is a function
  of time: two sets of points over one stretch interleave into a curve that is neither); onto the
  same parameter the values are exact, onto a different one they keep their PROPORTIONS.
  **A pre-existing bug repaired on the way**, and it is the one to remember:
  `updateAutomationPoints` clamped `t` to zero across the WHOLE lane rather than on the points
  touched, so moving a single point on an object cropped at the left piled silently onto zero
  everything waiting behind the edge — material `AutomationPoint` and `shifted(by:)` both declare
  legitimate (@see the negative-time convention). Clamping time belongs to the GESTURE. With it
  came `updateAutomationRows`: `pushAutomation` pushes ALL of an object's curves, so N rows
  mutated one by one cost N × M engine writes per frame on a gesture running at screen speed.
  Decisions worth keeping. **ONE `DragGesture`** — the zone and the transform are MODES of the one
  that existed, concurrent `DragGesture`s firing about half the time on macOS. The ORDER of
  `beginDrag`'s branching is half the feature: grip, then point, then line, then a zone — the grip
  tested BEFORE the row, a bottom grip being able to fall a pixel outside the band, and hit-tested
  on the box that is DRAWN (with a zone the two rectangles differ). `beginAutomationEdit` is
  SKIPPED for a zone (selecting must not leave an empty undo entry), the snap applies to the
  GRIP'S TARGET and never to the points one by one, and **no box is drawn for a SINGLE point** —
  eight grips round one point say nothing a point does not already say. ⌘ does not flip a
  selection during a drag; it inverts the SNAP, as everywhere else in the band. Points are
  addressed by STORAGE INDEX, as the whole existing API already does; the price is paid in one
  place and in full — the selection is PURGED at any structural change, undo included.
  **⌥ is what tells LOOKING from EDITING over a curve, on the wheel as on the drag** (23
  September). The wheel bent whatever segment the pointer rested on with no modifier at all, so
  scrolling to READ the timeline edited it — and by accident far more often than on purpose. The
  drag had always told the two apart (plain = move a point, ⌥ = bend the segment); the wheel now
  reads the same key, and without it is not swallowed at all. One key, one meaning, whatever the
  hand is doing. And **a passage traced in the band puts the caret on its start**: playback reads
  `viewModel.cursorPosition` and nothing else (@see `ObjekatSession.play`), so the band — the only
  surface that made a time selection without moving the cursor — let one select a stretch of curve
  and then hear somewhere else. It now ends on `onSeekToTime(range.lowerBound)`, as the timeline's
  own rubber band does, and at the END of the drag only: the cursor is not something to drag about.
  Verified: Debug build clean; `tools/test_automation_transform.swift` 62 assertions;
  `scenario_families.py` 185 OK, `scenario_markers.py` ALL PASS, `scenario_plugin_selection.py`
  58, `smoke.jsonl` clean; i18n 433 keys, three languages, nothing missing.
  **What no machine here can reach is the gesture itself**: the command API still has no
  `automation.*` family, so nothing headless can lay a point and read back what it is worth (the
  oldest debt in this memo, and the fourth entry to name it). The assertions prove the
  ARITHMETIC of the box, the half with no model behind it. Standing questions for the eye: whether a SNAPPED zone helps or
  gets in the way at a coarse grid (⌘ inverts it, but the first reflex on a zone that took
  nothing will not be to reach for ⌘); whether 4 px points are right or now too heavy on a
  sixteen-pixel row; whether pasting onto the same instant of another row is the gesture wanted,
  or whether the hand will expect the playhead more often than the frame; whether ⌘ toggling a
  WHOLE row reads as useful on a band of two or three; and that the arrows now walk the frame OUT
  of the band and on down the timeline — the consistency that was asked for,
  and also a passage leaving the curve it was taken from in one keystroke.

- **"Sound object" (the baked/shared kind) becomes "consolidated object"** (24 September 2026, ON
  THE BRANCH `refactor/consolidate`, NOT on `main`) — a pure rename, decided ahead of time in
  `plan_consolidate.md`: what a reader sees, the command names and the Swift/ObjC identifiers all
  move to "consolidate/consolidated/deconsolidate"; `SoundObject` (the type) and "sound object" in
  its GENERIC sense (any object on the timeline, Schaeffer's own term) are UNCHANGED — the two
  senses had shared one English word since July, and that is exactly what made the vocabulary hard
  to read. **The disk key never moves**: `definitionID` / `objectDefinitions` /
  `dependsOn[].definitionID` stay those exact JSON keys forever (an explicit `CodingKeys` mapping
  pins each one by hand, e.g. `case consolidateID = "definitionID"` — cas E7 of the plan, the whole
  reason blind renaming was safe). New bakes land in `samples/consolidate/`; a project from before
  this branch keeps its content in `samples/objects/`, read by a 3-candidate resolver
  (`ConsolidateFolders.swift`) that also falls back on an existing instance's own folder (Q3,
  fixing a Save-As-to-a-new-folder trap). The old `definition.*` command family answers as hidden
  aliases (`CommandRegistry.aliases`, resolved by `execute`, absent from bare `help`, named via
  `alias_of`). Session format 15 → 16 for the `_readme` text alone — no old build can EDIT a
  consolidated object made by a new one (its wave sits in a folder the old build never reads), but
  it plays the project whole; accepted, forward incompatibility only.
  Nine steps, one commit each: (1) the resolver + its standalone test,
  `tools/test_consolidate_folders.swift`, 17/17; (2) the Swift identifier rename (`\b`-bounded,
  longest names first) + the three CodingKeys pins + three file `git mv`s
  (`ObjectDefinition.swift` → `ConsolidateDefinition.swift` among them); (3) the ObjC bridge
  (`OBJEngineCore.h`/`.mm`) — including its **auto-synthesized backing ivars**, which a renamed
  `@property` moves silently and would otherwise have failed to compile; (4) the `consolidate.*`
  command family + the alias mechanism; (5) 20 `Localizable.xcstrings` keys renamed, 2 rewritten in
  place, 2 new tooltips (`menu.context.consolidate.help` / `.deconsolidate.help`) — `check` 435
  keys clean, `orphans` empty, a JSON diff against `main` confirming nothing else in the catalogue
  moved; (6) the format bump, and a bug this same rename surfaced: step 2's blind identifier
  substitution had also renamed a PROSE sentence in `SessionSchema`'s own `_readme` text into
  saying the JSON key was `consolidateDefinitions` — it never was and never will be, so the note
  was actively lying about the file format until this step corrected it back to `objectDefinitions`;
  (7) this entry, plus `glossary.md`, `command_api.md` (incl. fixing a pre-existing `freezingIDs` →
  `bakingIDs` drift), `architecture_decisions.md`, `README.md:12`.
  **Deviation worth knowing**: step 2's own bare-word `\bmakeObject\b` substitution (needed for the
  Swift FUNCTION `makeObject` → `consolidate`) silently reached into ONE xcstrings key reference
  living inside a Swift string literal, `L("menu.context.makeObject")` →
  `L("menu.context.consolidate")`, a whole step ahead of the i18n step that was supposed to own
  that rename. It happened to land on exactly the name step 5 needed, verified by diffing against
  `main`, so nothing broke — but it is the kind of accident a word shared between an identifier
  table and a string literal will keep producing, worth watching for on the next such rename.
  Verified with no screen, through step 7: a Debug build after every step, no new warning;
  `tools/scenario_families.py` grown with three assertions on the alias mechanism, 191 OK; the
  xcstrings check/orphans above. **Not yet run, at the time of this entry** (done since — see the
  next entry): the dedicated
  migration scenario (`tools/scenario_consolidate.py`, T3 of the plan — an old-format project
  built with `objects/`, opened and edited by the new build) and `project.save_copy`, both still to
  come as steps 8–9 of the same plan. **Not seen, not heard**: every pixel of the rename — the
  "Consolider" / "Dé-consolider" menu entries and their tooltips in the three languages, the
  synoptic's badges on a closed consolidated object, dé-consolidating a nested instance while its
  parent is open, and a real user project opened on a copy.

- **Consolidate, steps 8–9 and three older bugs fixed** (24 September 2026, still ON THE BRANCH
  `refactor/consolidate`, not merged, nothing pushed). Step 9 = `project.save_copy {path}` (the
  menu's "Save a copy with audio files" without its panel, awaits the last write, answers a
  `SaveCopyReport`). Step 8 = `tools/scenario_consolidate.py`: phase A has the ARCHIVED OLD BUILD
  (`../objekat 2026-09-23 13-00-42.app`) make a real `samples/objects/` project (A, A nested in B,
  C), phase B drives the new build through B1–B14 of the plan plus X-checks. It found two bugs of
  the rename, fixed in their own commits: `consolidate.list` ordered by name only over a dictionary
  (flaky B6 — now name then id), and E17 (a read-only project ended its commit on a bare "render
  failed" — `ensureConsolidateFolder` now throws and the session stays open). Then three bugs
  OLDER than the rename (reproduced on the 23 September build), one commit each:
  1. **Data loss — "Save a copy" onto the project's own folder erased its consolidated waves.**
     The copy writes "remove the destination, then copy the source"; there, the destination of
     each wave IS its source. `performSaveCopy` (so the menu, and the API through it) now refuses
     a destination that is, lies inside, or contains a folder the copy READS from — the project
     folder AND the old project folder waves are still read from after a Save As (Q3) — with a
     localised alert (5 keys `saveCopy.error.destination.*`, 440 keys, check/orphans clean);
     identity by `fileResourceIdentifier`, so case (APFS), symlinks, `..`, `/tmp` vs
     `/private/tmp` are seen through. Last line of defence in the I/O loop: a file whose
     destination is the same file is left in place. API: `bad_params` + `details.source`
     (was `invalid_state`, equality only).
  2. **Undoing `consolidate.edit_commit` detached the instance** (a plain group). The commit's
     `pushUndo()` ran while the placement was still MATERIALISED, and the session is not in the
     snapshot. Now the commit's undo point is the state with the session CANCELLED (the linked
     instance from before the opening, root curves kept), taken after the mirrors are back and
     before the registry moves — other instances and nested definitions return to their previous
     revision; redo gives the committed state. Each `ConsolidateEditSession` records
     `undoDepthAtOpen`; commit AND cancel cut the stack back to it (a materialised snapshot must
     never outlive its session — the undo after a cancel had the same flaw). Consequence to know:
     gestures made OUTSIDE the content during a session fold into the commit's single undo point;
     a nested session cuts only its own points. `edit.undo` over the API INSIDE an open session
     still restores items without touching the session stack (the UI's ⌘Z cancels instead) —
     tested only for the nested-commit case, where it is coherent.
  3. **The copy lost `snapEnabled` and `viewport`**: `performSaveCopy` built its own
     `ProjectDocument` and the initialiser defaults them to nil. One builder now,
     `projectDocument(items:consolidateDefinitions:)`, shared by save/get_state and the copy.
  **Verified with no screen** (Debug build after each fix, no new warning):
  `scenario_consolidate.py` ALL PASS, 137 checks, phase A made by the real old build, the
  former KNOWN check now strict; T2 — `smoke.jsonl` (`--exec`) rc 0, `scenario_families` 191 OK,
  `scenario_markers` 93 ALL PASS, `scenario_relink` 46 ALL PASS, `scenario_plugin_selection` 58,
  `scenario_plugin_state_undo` 5 ALL PASS; the nine standalone Swift tests of `tools/` all pass.
  **Not verified**: the save panel itself and the alert on screen (the refusal is exercised
  through the same `performSaveCopy`, the alert only as a recorded dialogue); the viewport's
  SCROLL end to end (restored by the TimelineView, absent headless — only the zoom is checked
  through a reopening; a headless save writes scroll 0, pre-existing); ⌘Z in the UI around a
  session; the "no window on the headless pid" check of the plan; and everything the previous
  entry lists as never seen or heard.

- **Scroll and zoom driven by script, and the frames they cost** (24 September 2026, on `main`)
  — `view.*`, `input.*`, `perf.frames.*`: a scroll or zoom from a script now goes the hand's
  own way, through real `CGEvent`s posted with `NSApp.postEvent`, so it passes the timeline's
  `NSEvent` monitors, the dead zone, the axis lock and the scroll view's deceleration. A
  `CADisplayLink` on the timeline's view and a run-loop observer then measure what it cost.
  There are no thresholds and no verdicts: the reports give distributions, meant for comparing
  two situations. Pinch was left out because ⇧+scroll does the same. The contract and the
  measured variance are in `command_api.md` ("Synthetic navigation"). Three facts found along the
  way, because they apply beyond this feature:
  1. **`postToPid` never delivers** on macOS 15.
  2. **An `NSEvent` made from a `CGEvent` has no window** unless raw field 51 and the private
     `CGEventSetWindowLocation` are set. Without them the monitors see the event but the view
     never moves. This is **private API**, and `input.selftest` is the canary for it.
  3. **A synthetic event's timestamp changes how far it scrolls**: the same swipe travelled
     1503 px undated and 2200 px dated.

  The ⇧-zoom needs a hover. A synthetic event cannot move the cursor, so a test hook lays the
  hover (`TrackerView.simulateHover`). Every gesture answers only once the view is at rest.
  **UI mode only**: in headless mode these commands answer `invalid_state`.
  Verified with no screen: Debug and Release builds with no new warning;
  `tools/scenario_navigation.py`, 43 assertions ALL PASS against a Release instance in UI mode;
  `smoke.jsonl` clean. A first comparison with `tools/bench_navigation.py` (Release, 1 object
  against 480), which **the numbers say and no one has yet looked at**:
  - **zooming is what gives way**: horizontal zoom falls from 117 to 14.5 fps, with frame p95
    8 → 159 ms and busy p95 ×16–32. Vertical zoom falls to 25 fps.
  - scrolling holds its p95 but adds 11–12 late frames per horizontal pass, which look like
    ~120 ms stalls. The unconfirmed suspect is the 512 px notches of `cullScrollX`.

  **Not seen, not felt**: whether a real trackpad gesture, recorded with `input.record.*` and
  then replayed, feels like the original. The only recordings made so far were of synthetic
  events.

- **Tabs, INC1 — several projects, ONE engine** (24 September 2026, on `main`) — the absolute rule
  the whole design answers to: there is exactly one `OBJEngineCore` in this process, its callbacks
  are `__unsafe_unretained`, and it is never destroyed nor duplicated. So a tab is not a second
  session — it is a **parked document** the one `EditViewModel` and the one engine take turns
  showing. `Workspace` (new, `App/Workspace.swift`) owns the session and the tab list;
  `EditViewModel`/`ObjekatSession` know nothing about tabs at all — `parkProject()` /
  `restoreParkedProject(_:)` / `tabSwitchBlocker` (new, `EditViewModel+Tabs.swift`) are the only
  three points of contact. A switch is always the same three moves: park the outgoing document
  (its `ProjectDocument`, undo/redo stacks, selection, caret, loop, viewport — everything a
  document needs carried between the file and the screen), load the incoming one through the
  SAME door a project opening already uses (`applyProjectDocumentAsync`, made non-cancellable for
  this call — `EditViewModel+ProjectLoad.swift` gained `ProjectLoadState.cancellable` for it, and
  `ProjectLoadOverlay` hides its Cancel button accordingly), then unpark what it carried. No
  engine patch, no second `OBJEngineCore`, no "warm" tab.
  **A switch is refused, not queued**, the same four reasons `tabSwitchBlocker` already reads off
  existing `@Observable` flags: a project loading, an export running, a bake/consolidate render in
  flight, or a consolidated object open for editing — refusing is simpler than making any of those
  four cope with the ground moving under them mid-gesture, and it is what a script sees as
  `invalid_state`. `Quiescence` gained one more reason (`workspace.isSwitching`) so `wait_idle`
  covers a tab switch exactly as it covers a load.
  **A file already open in another tab is not opened twice.** `tab.open` (always a NEW tab) and
  `project.open` (the historical, tabs-unaware door — replaces the ACTIVE tab's document, as
  before) both check every other tab's URL by FILE-SYSTEM IDENTITY (`FolderIdentity`, already used
  by `project.save_copy`'s own destination guard) before doing any work: a match switches to that
  tab instead (`already_open: true`) rather than loading a second copy that would silently orphan
  whatever the first tab holds in memory. `project.save_as` refuses the same way
  (`EditViewModel.saveAsURLConflictCheck`, the one hook `EditViewModel` needed to ask `Workspace`
  a question without knowing it exists) — writing over a file another tab already has open would
  orphan that tab the next time IT saves.
  **Closing never destroys silently.** `discard` must be explicitly `true` to close a tab carrying
  unsaved changes (checked on the ACTIVE tab's live `isDirty`, or on an inactive tab's PARKED
  `isDirty` — both read the same way, one function), and the last tab never closes — the app
  always shows one project or more, never zero. `WorkspaceTabBar`'s own ✕ found the sharp edge
  here during implementation: an inactive tab's dirty-close must ask the SAME confirmation an
  active one's does, only the save mechanism differing (the active tab's own `save()`/`saveAs()`;
  an inactive one with a path writes its parked document directly via the new
  `EditViewModel.writeDocument(_:to:projectFolder:)`; one with no path yet is switched to, so the
  hand can Save As in the flesh) — a first draft silently discarded any dirty INACTIVE tab, which
  would have been real data loss.
  **⌘T new tab, ⌘W close tab, ⌃⇥ / ⌃⇧⇥ next/previous, ⌘1…9 go to tab** — verified beforehand to
  collide with NOTHING (a static `grep` across every `keyboardShortcut` / `keyEquivalent` /
  `addLocalMonitorForEvents` in the app, then an empirical `NSApp.mainMenu` dump confirming no
  existing item answers to any of them; the "Window" menu had only Minimize/Zoom/Bring-All-to-
  Front). ⌘W falls back to the OS's own `performClose` whenever the key window is not the document
  window (a plugin editor, a panel) or there is only one tab — closing a tool window must not be
  read as a request to close the project. The bar itself (`WorkspaceTabBar`, new) shows only at
  two tabs or more, so a single-project session looks exactly as it always has.
  **One simplification against the plan, flagged rather than silently made**: the plan called for
  a new `documentSessionID: UUID` on the parked/restored state, to let stale UI caches know a
  reload happened underneath them. `EditViewModel.projectLoadToken` (existing, already bumped on
  every load — sync or async, `restoreParkedProject`'s call to `applyProjectDocumentAsync`
  included — and already read by `TimelineView.onChange` to reset sticky state) already IS that
  invalidation signal; adding a second one next to it would have been a duplicate with nothing to
  distinguish it by.
  Session format, command contract and on-disk layout are UNCHANGED — a tab is pure runtime state,
  nothing new is written to a project file. New commands: `tab.list` / `tab.new` / `tab.select`
  (`id` or 1-based `index`) / `tab.close` (`discard`) / `tab.open`; `app.info` gains `tab_count` /
  `active_tab`; `project.open` and `project.save_as` gained the tabs-aware behaviour above.
  Verified with no screen: a from-scratch clean Debug build, **1518 warnings before and after**
  (the documented baseline, confirmed by an exact recount — 0 new); `tools/scenario_tabs.py` (new),
  47 assertions, ALL PASS — the sequence above end to end, including a round trip through another
  tab and back proving `project.get_state` comes back byte-identical (modulo a plugin's internal
  Tracktion `EditItemID`, reassigned by every graph rebuild and unrelated to anything a user or the
  API's own stable `plugin.id` can see), two undos afterwards restoring the object to its exact
  original position, and playback stopping on a switch. Full non-regression, each against its OWN
  fresh headless instance (a stale instance was found to leak state between unrelated scenario
  runs — pre-existing, not a tabs regression, worth remembering next time two scenarios are chained
  on one process): `smoke.jsonl` clean, `scenario_families.py` 191 OK, `scenario_markers.py` ALL
  PASS, `scenario_plugin_selection.py` 58, `scenario_plugin_state_undo.py` 5 ALL PASS,
  `scenario_relink.py` ALL PASS, `scenario_export_preview.py` 35 OK, `scenario_consolidate.py` ALL
  PASS; i18n 461 keys, no orphans; `CGWindowListCopyWindowInfo` on every headless pid used: no
  window, throughout.
  **Not seen, not felt, and there is no path to it from here**: every pixel and every gesture — the
  bar itself, the dirty dot, a tab's name truncating, ⌘T/⌘W/⌃⇥/⌃⇧⇥/⌘1…9 under a real hand, the
  per-tab viewport actually restoring scroll and zoom on screen, quitting with two modified tabs
  (one of them untitled), and a plugin editor open in one tab closing cleanly when the hand
  switches away from it. No Accessibility/Automation permission is available in this environment
  and no tool here drives a native macOS window, so none of this could be attempted, headless or
  otherwise — it needs the user's own screen.

- **Tabs, INC2 — cross-project paste** (25 September 2026, on `main`) — copying in one tab and
  pasting in another goes through `CrossProjectImport.plan(clipboard, target)`, a PURE function
  that reads only what the clipboard already froze and mutates nothing on the target side. The
  danger it exists for: **V1/V2 project versions share UUIDs** (a Save-As-derived version, or two
  tabs opened on the same file's two revisions), and the ordinary plugin-cloning path
  (`copiedPlugins`, `EditViewModel+Plugins.swift`) reads `engine?.getPluginStateXML(p.id)` off the
  LIVE engine and rewrites the original via `update(id:)` — both keyed by an id a clipboard object
  can share with an unrelated object in the paste target, which would silently corrupt it. So
  `CrossProjectImport` is "cold": every plugin (leaf, rack voice or instrument) is rebuilt only
  from `ObjectPlugin.stateXML` as the clipboard captured it at copy time
  (`withCapturedPluginStates`, taken while the source's engine was still live) — the target's
  engine and its `items` are never touched by the plan itself.
  Fresh ids for every object, plugin, and MIDI note; automation follows through a `ParamRef`
  remap built alongside. **Plugin links stay internal to the pasted batch**: a `linkGroupID` is
  remapped to a NEW group scoped to this paste, never attached to a target-side group and never
  invented for a plugin that had none (no "link by default" backfill on a cross-project paste,
  unlike some intra-project gestures). **Sends**: to an aux that rides along inside the batch, the
  send is remapped and kept; to one that does not, the send AND its automation are dropped
  outright — nothing dangling survives. **Everything lands on Main**, no stem carried over, no
  dialogue. **A consolidated object is always a NEW definition** with a fresh id, `dependsOn`
  remapped recursively for nesting, and its wave stays read from the ORIGIN project's folder — a
  new `consolidateOriginFolders: [UUID: URL]` map on `EditViewModel`, transient and unpersisted,
  feeds the existing `consolidateFallbackDirs` "Q3" resolver. **Media is never copied**: a clip's
  file path stays absolute, pointing at its source project. **MIDI keeps its musical measures and
  beats as they were** — no tempo conversion, even across two projects at different tempi.
  Placement reuses the ordinary paste primitives (`add`/`addChild`/`resyncAllSends`/
  `resolveOverlaps`) and pushes no undo point of its own — `pasteCrossProjectPlan` mirrors
  `paste()`'s own doctrine there, so the single undo point comes for free from whatever already
  wraps the call (`vm.edit { }`, or the command bus's `undo: .bus`).
  **The mechanism, in three small pieces.** `EditViewModel` gained two hooks
  (`clipboardDidChangeHook`, `crossProjectPasteHook`), the same shape as the existing
  `saveAsURLConflictCheck`: it knows nothing about tabs, so `Workspace` is what decides whether a
  paste is genuinely cross-project. `copySelected()` calls the first hook once its local
  `clipboard` is set, letting `Workspace` hoist a `CrossProjectClipboardRecord` (origin tab id,
  tempo, and a `CrossProjectImport.Clipboard`) OUTSIDE that tab's own state. `paste()` calls the
  second hook FIRST, before it ever looks at its own `clipboard`; if the active tab differs from
  the record's origin, `Workspace` calls `pasteCrossProjectPlan` and the ordinary path never runs.
  Intra-project paste (no hook, or the hook declining) is byte-for-byte what it always was.
  This rides on tabs INC1's `preservingClipboard` plumbing (`resetTransientSessionState` /
  `performStructureSetup` / `runProjectLoadAsync` / `applyProjectDocumentAsync`, only
  `Workspace.restoreParkedProject` passing `true`): without it, switching tabs would already have
  emptied the local clipboard before any of this ever ran.
  Verified with no screen: a Debug build, **0 new warning** against the 1518 baseline (a `git
  stash`/diff confirmed the apparent +1 was a line-number shift, not a real one);
  `tools/test_cross_project_import.swift`, 26/26 assertions, standalone (fresh ids, V1/V2-safe
  link remapping never colliding with a target's own group, no link backfill, stems forced to
  Main, dangling sends removed with their automation, consolidated objects becoming new
  definitions with `dependsOn` remapped recursively, MIDI musical times preserved, and a
  pure-function/no-mutation check); `tools/scenario_cross_paste.py`, a real `project.save_as` +
  `tab.open` fork reproducing the exact UUID collision end to end, 31/31 assertions, including the
  target's own plugin surviving untouched at a colliding id and the paste landing as ONE undo
  step. Full non-regression, each against its OWN fresh headless instance: `smoke.jsonl` clean,
  `scenario_families.py` 191 OK, `scenario_markers.py` ALL PASS, `scenario_plugin_selection.py`
  58, `scenario_plugin_state_undo.py` 5 ALL PASS, `scenario_relink.py` ALL PASS,
  `scenario_export_preview.py` 35 OK, `scenario_consolidate.py` 137 ALL PASS, `scenario_tabs.py`
  47 ALL PASS; i18n 461 keys, no orphans (no new visible string — the feature adds no UI of its
  own yet); no window on any headless pid used.
  **Not seen, not felt, and there is no path to it from here**: there is no HAND gesture for any
  of this yet — no menu entry, no keyboard path a person would use to copy in one tab and paste in
  another, only the command-API/clipboard-object route the scenario drives. Nothing about the
  actual on-screen paste position, the overlap resolution it triggers, or a V1/V2 collision made
  by hand (Save As, then editing both copies side by side) has been read on a real screen.

- **Seven requests, one commit each** (25 September 2026, on the branch
  `claude/great-pascal-7we4j9`, NOT on `main`; **written on a Linux machine: nothing compiled, nothing
  run, nothing seen** — only `xcstrings.py check`/`orphans` (464 keys) and `py_compile` on the
  scenarios. A read-only review pass acted as the compiler and found no certain compile error.)
  **The time readout follows the cursor while stopped** — it read the playhead, which nothing moves
  while stopped; it reads `ObjekatSession.displayedPosition` now (cursor stopped, playhead playing
  or paused). `transport.state` gains `displayed`.
  **Tabs reorder by drag** — `Workspace.moveTab`, the maths in `Shared/TabReorder.swift`
  (`tools/test_tab_reorder.swift`), `tab.move`. The capsule became content + `onTapGesture` (the
  stem bar's reason). Known gap: a drag CANCELLED by the system (no `onEnded`) leaves the tab offset
  until its next drag.
  **Consolidation shows a filling circle** — the job records its object, `renderProgressForObject:`
  reads the `EditRenderer` handle like `exportProgress`; a 10 Hz poll armed by the `didSet` of
  `bakingIDs` / `recomputingConsolidateIDs` writes a SEPARATE observable store
  (`RenderProgressStore`) that only the ring reads. `consolidate.state` answers `renders`.
  **⌘W, the ✕ and ⌘Q ask ONE question** (`Workspace.settleUnsavedChanges`): a failed write no
  longer closes or quits behind the hand, an untitled tab gets a modal Save As at once, ⌘Q asks
  every dirty tab in turn. Found on the review and fixed in the same commit: `select` wrote
  `parked = nil` through an index read BEFORE its await, and `close` did not refuse during a switch
  — a ✕ on a neighbour mid-switch could erase another tab's parked document.
  **A direct solo is heard past its groups' windows** — for as long as it lasts, the groups on its
  path (not a LOOPING one) get the infinite window on the ENGINE side only
  (`soloOpensWindow`, read by `syncGroupWindow` / `syncAuxWindow`). Cost: the ancestors' own fades
  are not heard during the solo. The regression's origin could not be found — this clone has no
  history before 23 September. New `solo.get|set|clear` (with `opened_windows`), an export+RMS
  block in `scenario_export_preview.py`.
  **Sessions are `.objekat`** — an exported UTI `org.labelpeche.objekat.session` (conforms to
  `public.json`) and a document type, in a NEW `objekat/Info.plist` merged with the generated one
  (`INFOPLIST_FILE` + a membership exception in `project.pbxproj` — the riskiest edit of the lot).
  `SessionFile.swift` is the one definition. Legacy `.json` still opens and keeps its path; every
  NEW name takes `.objekat`. The Finder hands over through `application(_:open:)` AND `onOpenURL`
  into one queue (`Workspace.openFromOutside`); the cold launch by double-click is the least
  certain part.
  **Stereo draws as two lanes** — exactly 2 channels only (3+ stay merged), per-channel peaks and
  sample regions, `.wfc` format 3 → **4** (a lane count in the header), both drawing regimes through
  the same helpers, a group's composite stays merged. `perf.waveforms` gains `stereo_mipmaps`.
  **Every line of the above waits on a Mac**: a build against the 1518-warning baseline, the new
  Swift tests, the scenarios (tabs, consolidate, export-preview, waveform-cache in UI mode), and the
  eye/ear list the commits' own messages give — above all the stereo drawing at +24 dB and across
  the 3 000 px/s threshold, and a cold launch by double-click on a `.objekat`.
  **Settled on 26 September 2026, on a Mac, and merged into `main`**: a Debug build passes first
  time; `test_tab_reorder.swift` 38 and `test_waveform_peaks.swift` 96 pass; `scenario_tabs.py` 58,
  `scenario_export_preview.py` 62 (the solo's export+RMS block included), `scenario_families.py` 191,
  all headless; Spotlight types a saved `.objekat` as `org.labelpeche.objekat.session`, so the
  Info.plist merge holds. **A cold launch by the Finder WORKS** (27 September, Release in
  `/Applications`): `open` on a `.objekat` with the app closed puts up one window on that project,
  a second file lands in a new tab, re-opening the first switches to its tab. The first failure seen
  by hand was LaunchServices still pointing the type at a deleted scratch build — a claim on a
  document type follows whatever bundle registered last, so a build in a temporary folder makes
  the Finder's double-click break the day that folder goes (`lsregister -u` it, `-f` the real one).
  A "no window when the binary is exec'd directly" seen on 26 September did NOT reproduce the next
  day, Debug or Release, with or without `CFBundleDocumentTypes`; the likeliest reading is the first
  launches of a freshly signed binary (@see the per-build TCC prompt), not proven. And `project.save_as` over the API takes its
  path LITERALLY (no `.objekat` appended) — the machine's door, consistent, worth knowing.

- **The title bar carries the audio device really in use** (28 September 2026, ON THE BRANCH
  `feature/titlebar-audio-device`, NOT on `main`) — «selected sound card — 44k — 512», in grey,
  to the right of the project's name, on the SAME line: `NSWindow.subtitle`, measured rather
  than assumed to draw inline on this toolbar-less window (a debug-only `debug.titlebar` command
  walked the title bar's `NSTextField`s to confirm it, kept afterwards as a low-cost permanent
  diagnostic). One source of truth for all THREE readers — the title, the wrench menu's tick,
  and a script — `AudioDeviceStatus` (`@MainActor @Observable`, "write only on change," the
  project's own rule), fed by `OBJEngineCore.audioDeviceSnapshot()` which tests the device's
  `isOpen()` rather than trusting the requested setup, and refreshed on a real
  `juce::AudioIODeviceCallback`/`ChangeBroadcaster` message (`OBJDeviceChangeWatcher`), never on
  a timer. The wrench menu's own bug — it ticked the REQUESTED device, not the one JUCE actually
  opened — is fixed the same way, reading the same snapshot. A first, disabled attempt
  (`AudioStatusTitleView`/`AudioTitlebarStatus`, a titlebar accessory + a 0.5 s poll) was removed
  outright rather than left commented out.
  New family `audio.*` (`status`, `devices`, `set_buffer_size`, `set_sample_rate`,
  `set_device`) — `status.live` re-reads the engine at the instant of the call, so a script can
  assert it agrees with the cached fields the title bar shows, instead of taking either on
  trust; the three `set_*` touch the REAL hardware and rewrite
  `~/Library/objekat/Settings.xml`, exactly like the wrench menu, and a script using them is
  responsible for restoring what it changed. `app.info` now reads the same snapshot instead of
  the engine's raw getters (`output_device`, `sample_rate`, `buffer_size`, new `audio_running`).
  **Two findings, both left open on purpose, out of this plan's scope, documented rather than
  fixed.** (1) `--no-audio` does not reliably keep the device closed: once
  `~/Library/objekat/Settings.xml` holds a saved device with no explicit channel-count attribute
  (`useDefaultOutputChannels`, the ordinary case after any real run of the app), Tracktion's own
  `DeviceManager::loadSettings()` opens the real device regardless of the 0-channel request —
  traced into JUCE/Tracktion's channel negotiation, not fully resolved there, and not an engine
  patch this plan's scope covers. `audio.status`/`app.info` stay honest about it either way (they
  report what the engine actually opened), and `tools/scenario_audio_device.py`'s phase A detects
  the condition and adapts its assertions instead of failing on a machine where it is present.
  (2) At pure launch, before any command that touches edit state, neither `window.title` nor
  `window.subtitle` has settled — SwiftUI's `WindowGroup` has not yet ceded the title to our own
  assignment (`window.title` alone reproduces it: it reads the bundle name, "objekat", until
  then). The FIRST state-touching command (`project.new`, `object.add`, a dirty flag…) makes
  `updateWindowTitle()` reassert both, and they hold from then on — a pre-existing trait of the
  title mechanism this work piggybacks on, not a defect of the subtitle itself; a real session
  always has a `project.new` at launch before any script attaches. `scenario_audio_device.py`'s
  phase C triggers that one command before reading "at start," rather than asking the app to
  settle with nothing having touched it yet.
  Verified with no screen: a Debug build, no new warning against the baseline;
  `tools/test_audio_status_text.swift` 21/21 (locale-independent, the `11025 → "11.03k"` rounding
  pinned by measurement); `tools/scenario_audio_device.py` 42/42 across its three phases, each on
  its own fresh instance (phase B backs up and restores `~/Library/objekat/Settings.xml` byte for
  byte — confirmed, its mtime is untouched by the run); i18n 465 keys, three languages, nothing
  missing, no orphans; no window on the phase-A headless pid.
  **Not seen, not felt**: every pixel of it — the grey subtitle itself under a real eye, whether
  the name or the subtitle truncates first in a narrow window, the wrench menu's tick following a
  device change made from Audio MIDI Setup, and the ~0.3 s the retry logic allows a device that
  needs a moment to report itself running after a switch.

- **The device text goes grey after all — 4b, not 4a** (28 September 2026, SAME BRANCH, the same
  day, on the user's own reading of the entry above: "can this part of the text be greyed").
  4a's own measurement is exactly why it could not: `NSWindow.subtitle` fuses onto the title's
  OWN `NSTextField`, one colour for the whole line — greying the device half would have greyed
  the project's name with it. So `updateWindowSubtitle` now sets `window.subtitle` to `""` and
  never anything else, and the device text lives in a SECOND field laid by hand beside the
  title's own: `Shared/TitleBarDeviceLabel.swift`, white at 25 % (tuned for a dark title bar), the title's own font,
  not selectable, no background — CLAMPED to the title bar's RIGHT edge since (asked for on
  screen: a status, not part of the name), no leading "— ", giving way leftwards no closer than
  16 pt to the title's end — found (never guessed) by the same `NSTextField` walk
  `debug.titlebar` already used to measure 4a. **Fails silent** if that walk cannot find a title
  field at all (a future macOS whose title-bar internals differ) — nothing drawn beats something
  misplaced over the project's own name.
  Re-laid on every door that can move it, no polling anywhere: the audio text itself
  (`AudioDeviceStatus`'s own on-change hook), the title field's `frameDidChangeNotification`
  (best-effort — AppKit does not document posting it for a private view, so this is belt and
  braces, not the only mechanism), and the window's own resize/key notifications; a title/dirty
  change, a tab switch and a Save As already ran through `updateWindowTitle()` →
  `updateWindowSubtitle()` and needed nothing new. Entering or leaving full screen re-discovers
  the title field from scratch rather than merely relaying out — the chrome that holds it can be
  REPLACED by that transition, not just moved. Never drawn past the trailing edge: the available
  width stops at the nearest sibling view to the right of the title (a native tab-bar control, a
  full-screen button once shown) or, finding none, a fixed inset from the chrome's own width —
  truncated with an ellipsis inside that space, hidden entirely below a floor width.
  **The bug this found, worth keeping in mind for anywhere else a hand-laid sibling view joins
  AppKit's own title-bar chrome**: `title.frame` is in the coordinate space of the title field's
  OWN immediate superview, a small private AppKit container — NOT the outer theme frame
  (`chrome`) the label is actually added to (chosen so a sibling control elsewhere in the chrome
  is still found for the trailing-edge check). Laying the label out with `title.frame`'s raw
  numbers, unconverted, put it near the WINDOW'S BOTTOM instead of beside the title — caught by
  `debug.titlebar`'s own geometry, not by eye, which is the whole reason that command carries a
  title-field frame beside the label's. Fixed with one `convert(_:to:)` at the top of
  `relayout()`, done once, every number after it in `chrome`'s own space, label included.
  New `debug.titlebar` fields (DEBUG only): `label_frame`, `label_hidden`, `label_color`,
  `label_text`, `title_field_frame` — `window_subtitle` itself now stays `""` always, by design.
  New `debug.resize_window` (DEBUG only): the one way a script can drive the narrow-window
  behaviour without a hand on the window. **A limitation found using it, and it is the debug
  harness's, not the label's**: `window.setFrame` genuinely changes `NSWindow.frame` (its own
  readback confirms the exact width asked, every time), but AppKit's PRIVATE title-bar centring
  does not always re-run its own layout off a purely PROGRAMMATIC resize the way it does for a
  hand-driven one — measured moving without fully re-centring for the new width. Worked around
  in the scenario by driving the SAME computation deterministically through the title's own
  length instead (a very long project name leaves no room for the label — hides it — a short one
  brings it back), which is what actually proves the trailing-edge floor rather than a resize
  whose result this harness cannot fully control.
  `audio.status.window_subtitle` now answers the label's own displayed string (leading separator
  included, `"— Device — 48k — 512"`), never `NSWindow.subtitle` — `null` when nothing is shown,
  whether from the fail-silent guard or the floor-width hide, which is the honest answer to "what
  does the hand actually see" rather than "what was asked for."
  Verified with no screen: Debug AND Release build, **zero new warnings** — confirmed by an exact
  clean-build recount either side of this work (1550 warnings both times, not merely an
  incremental diff), `OBJEngineCore.h`/`.mm` untouched throughout (confirmed by an empty `git
  diff`, the file the lead's own nullability-completeness trap lives in); six
  `MainActor.assumeIsolated` wrappers needed around the new `NotificationCenter` closures, the
  same pattern already used by `EditViewModel+MissingFiles.swift`'s own watch.
  `tools/test_audio_status_text.swift` 21/21; `tools/scenario_audio_device.py` grown to **62/62**
  across its three phases (18 new assertions: the label's geometry against the title's own frame,
  its colour, a tab switch, a Save As, a resize, the trailing-edge floor forced by title length);
  i18n 465 keys unchanged, no orphans; `~/Library/objekat/Settings.xml` confirmed byte-identical
  (MD5) before and after a full run of phase B, not merely mtime.
  A disk-full mid-session (a clean rebuild used the machine's last free megabytes) was resolved by
  clearing other projects' `DerivedData` — none of `objekat`'s own working tree or the user's files
  — and cost only time, not any lost work (the in-progress changes were safely under `git stash`
  throughout).
  **Not seen, not felt**: every pixel of it, again — the grey field beside a real title under a
  real eye, whether the gap and the separator read right, the ellipsis truncating gracefully
  rather than looking cut off, and the floor-width hide as it would actually happen under a real
  hand-driven resize rather than this harness's own workaround for it.

- **A vertical lane snap, and the zoom clamped at 90 %** (28 September 2026, merged into `main`
  the same day) — once a lane's block passes **70 %** of
  the available height (`viewportHeight − rulerHeight`, the block measured against — never
  `laneStep`, the 4 pt gap is not "the lane"), the vertical view SNAPS to the lanes: it settles
  framed on one, and moving walks it to the next. The vertical zoom is clamped so a lane can
  never exceed **90 %**. Completely independent of the TIME snap (`snapEnabled`): nothing here
  reads or writes the grid.
  The arithmetic lives ALONE, `objekat/Timeline/VerticalLaneSnap.swift` — no view, no model, the
  reason `SendColumns` / `PianoRollFraming` / `CutSelection` are units — with its five tunable
  constants named at the top: `enterRatio` (0.70), `maxRatio` (0.90), `trackpadStepThreshold`
  (24 pt), `easeOutDuration` (0.18 s), `zoomSettleDebounce` (0.2 s), and `framing` (`.centre`,
  the one line to flip for `.top` after the feel test). The clamp (`maxBlockHeight`) replaces the
  old `max(120, …)` floor, which could exceed a small window outright.
  **The clamp reaches every door through ONE catch-all**: `enforceVerticalZoomBounds()`, hung off
  `.onChange(of: viewModel.blockHeight)` — idempotent, so `view.set`'s raw write, a project load,
  a tab restore and the transport pill's nil-closure fallback all land on the same 90 % ceiling
  with no second implementation. A window resize or a marker row shown/hidden keeps the RATIO
  while snapped (`resizedBlockHeight`) rather than merely reclamping — enlarging the window must
  not silently drop a 75 % lane under 70 % (the mode switching off under the hand), and shrinking
  must not clamp to 90 % and then hold it there once the window grows back.
  **Framing is centred** (a 5–15 % sliver of the previous/next lane stays visible, saying "there
  is more, this way"), with lane 0 the one accepted exception — it cannot be centred upward, and
  rests top-aligned. `frameLane(_:animated:)` is the one function every door converges on: the
  scroll monitor's step, ↑/↓ in snap mode (`revealDisplayLane` branches on `verticalSnapActive`
  before its own least-scroll logic), the end-of-zoom settle, the idle safety net, and a project
  reopen.
  **The scroll gesture is owned by the monitor**, not by SwiftUI's own scroll-target machinery —
  the same doctrine ⇧-zoom already uses. A branch at the very END of `registerScrollMonitor`
  (after ⇧-zoom, ⌥-curve and the three tools, which keep priority): a trackpad steps ONE lane per
  GESTURE, fired as soon as 24 pt of travel is crossed, the rest — momentum included — swallowed;
  a wheel steps ONE lane per NOTCH, notches arriving mid-animation accumulating onto its running
  target (`TimelineView.neighbourLane`) rather than the lane read back in flight. **A genuine bug
  the new scenario found and fixed on the same day**: the axis lock's 3 pt dead zone, copied
  outright from ⇧-zoom's own (where it merely delays a CONTINUOUS gesture by an imperceptible
  amount), was EATING whole wheel notches deciding the axis — a notch already IS the unit, and
  three of them landed only one lane. A wheel (`!hasPreciseScrollingDeltas`) now decides its axis
  on the single current event's dx/dy, no dead zone; a trackpad keeps the 3 pt one.
  **The end of a zoom session settles the lane** (D8): never per notch — that would fight the
  zoom's own anchor, which keeps the viewport centre fixed on screen for the whole session. Every
  notch cancels and rearms a 0.2 s debounce (`zoomSettleDebounce` — shorter than the zoom
  session's own 0.4 s idle gap on purpose, so it reads as an immediate settle); at its end, if the
  snap is active, the lane nearest the viewport centre is framed. A notch that changes nothing
  because it is already at the 90 % cap still ends the session and re-frames, harmlessly. The
  pill drag closes its OWN session explicitly (`endVerticalZoomDrag`) rather than waiting on the
  debounce. An idle safety net (`.onScrollPhaseChange`, `.idle`) catches everything else that can
  leave the scroll off-grid while snapped — the scroller dragged by hand, a drag-follow scroll, a
  stray gesture — converging in one animated move.
  `view.state` gains a `vsnap` object (`available_h`, `max_block_height`, `lane_step`, `ratio`,
  `active`, `lane`, `on_grid`, `pending`, `ruler_h`), `null` with no interface; `waitViewAtRest`
  also waits while `pending` is true, otherwise a test samples mid-settle. New debug door:
  `debug.resize_window` (already existed, reused rather than duplicated as `window_h` on
  `view.set` — the plan's own recommendation, the divergence noted in it).
  Verified: a Debug build, **1550 warnings, unchanged**; `tools/test_vertical_lane_snap.swift`,
  **1137 assertions** (the clamp, the exact 0.70 threshold, the centred framing and lane 0's
  exception, the round trip `nearestLane(scrollY(forLane: i)) == i` for every lane, the neighbour
  walk's `nil` at both ends, the 0.5 pt on-grid tolerance, the ratio kept across a resize, and a
  sweep over available × ratio proving targets increase monotonically to the clamp);
  `tools/scenario_vertical_snap.py` (new, UI mode only, never `--headless`), **33/33** — the 90 %
  clamp via `view.set` and via ⇧-zoom, the free continuous mode under 70 %, the D7 safety net, the
  trackpad step (a 60 pt swipe and a 600 pt one WITH momentum both landing exactly one lane, a
  10 pt sub-threshold swipe landing none), the wheel's three-notches-three-lanes (the bug above,
  caught by this very assertion), the horizontal pass-through, the two ends, ⇧'s priority intact,
  crossing the threshold while zooming and settling on the viewport-centre lane, the ratio surviving
  a shrink and a regrow, ↑/↓ framing via `caret.step_lane`, and the time snap toggled with no
  effect on any `vsnap` field. `tools/scenario_navigation.py` in UI mode: **43/43**, no
  regression — its own vertical-zoom assertions (×0.5, ×1.6 from a 121.5 pt start) stay far under
  the new 70 % threshold on this machine's window, so nothing needed restarting lower.
  **Not seen, not felt**: every pixel of it — the 5–15 % slivers either side of a centred lane and
  whether they read as "there is more, this way"; the 24 pt trackpad threshold and the 0.18 s
  ease-out under a real hand (does a flick feel eaten, does a slow drag feel late); a fast wheel
  spin; the ruler/marker header during the animated step, staying behind the content rather than
  jumping ahead of it; crossing 70 % while zooming — is the 0.2 s settle a pleasant landing or a
  surprise jump, and is the viewport-centre anchor the right lane (a hover-anchored follow-up is
  explicitly out of scope); a piano roll walked in its two halves and an automation row as a lane
  under real use; the resize keeping the ratio versus simply clamping (D3's alternative, one line
  to flip if the feel test disagrees); legacy (always-visible) scrollbars, whose ~15 pt eaten out
  of `viewportHeight` is a known, accepted imprecision; and dragging the vertical scroller's own
  knob while snapped, releasing into the D7 re-frame.
  **And the vertical zoom is anchored on what one is working on** (D12, the same day): a zoom
  used to anchor on the viewport's centre, so zooming far drifted the selected object downwards
  off screen (pre-existing). It now holds FIXED on screen, read once when the gesture opens
  (`selectionAnchorLaneCentre`, `TimelineView.swift`): the selected objects' lane span, else a
  traced time selection's lanes, else the caret's lane, else the viewport centre as before; the
  end-of-zoom framing lands on that lane. **Felt by the user and approved; NOT measured** — the
  drift assertions planned for `scenario_vertical_snap.py` (selection top/middle/bottom, the
  caret alone, the last lane where the scroll clamps) were never written: the agent was stopped
  before running them. Only a Debug build verifies it.

- **A first third-party script cutting into an object: "Voice separator"** (28 September 2026, ON
  THE BRANCH `feature/separateur-voix`, merged into `main` on 29 September) — a new app command, `object.explode
  {id, cuts, lanes, names?, group_name?}`, cuts a plain audio clip at several instants and gathers
  the pieces into a fresh group, one sub-lane per piece, in ONE undo (chained `_splitInternal`
  calls, each targeting the RIGHT half of the previous cut — the ORIGINAL fade-in/fade-out land on
  the first/last piece for free, every interior edge born bare, exactly `object.split_at`'s own
  rule). Generic on purpose, not tied to voices. Built for it: the third-party-script mechanism
  gained a **`context: "object"`** manifest field — such an entry shows in the object's own context
  menu (a new "Scripts" submenu) instead of the bar's, receives `OBJEKAT_OBJECT_IDS` /
  `OBJEKAT_LANGUAGE`, and a non-zero exit is now REPORTED (`viewModel.notify`, an 8 KB stderr tail
  captured) rather than only logged — a script dying used to leave no visible trace at all. New
  `script.list` / `script.run {script, entry?, ids?}` open the same door to a headless test (no
  `pid` in the answer — a deliberate simplification, `{"started": true}`, since nothing here waits
  on the process; @see the plan's own "Écarts"). `object.get` gained a plain `loop` (bool) field,
  missing until now, so a script can refuse a looping object without going through the WRITING door
  `object.set_loop`.
  The script itself, `tools/scripts/separateur-voix/`: Whisper (`mlx-whisper`,
  `whisper-large-v3-turbo`) situates the WORD, frame-by-frame band energy (25 ms window / 10 ms
  hop) situates the BREATH or the FRICTION at 10 ms resolution — no forced aligner (MFA), on
  purpose: separating does not correct anything, a boundary a few ms off changes nothing since the
  pieces stay jointive. `detect.py` is pure (numpy/scipy, no socket, no Whisper import at module
  scope) and carries its own standalone test, `test_detect.py`, against a SYNTHETIC 3 s signal
  (voiced harmonics, a band-noise breath, two "s", one "ch") — both with fake Whisper word
  timestamps (±15 ms tolerance) and without (`--no-asr`, ±25 ms). Two real bugs surfaced and fixed
  while closing that test, both general beyond this script: `feats.times[k]` names a frame's
  START, and closing a detected run on `+ hop_s` (10 ms) instead of the frame's own length
  (`FRAME_MS`, 25 ms) under-ran every boundary by 15 ms — fixed at the three sites that closed a
  range that way; and a raw-envelope halfway-threshold refinement, reused unmodified from the
  sibilant path, was nibbling a breath's tail down to its single loudest 5 ms window (a breath's
  envelope being closer to flat noise than to a rise-then-fall shape) — removed from the breath
  path entirely, kept only for a sibilant's OWN HF-band-peak refinement (`_refine_hf_bounds`),
  which reads the same measurement the coarse detector already used rather than a raw envelope
  that can disagree with it.
  `install.sh` was RUN FOR REAL by this session — the venv, `mlx-whisper`/`numpy`/`scipy`/
  `soundfile`, and the full `whisper-large-v3-turbo` model download, all succeeded and are usable
  today at `~/Library/Application Support/Objekat/venvs/separateur-voix`, on this machine's system
  Python (3.9.6 — the plan named "≥ 3.10", untested and unenforced; nothing here failed on it).
  Session format, on-disk layout: unchanged.
  Verified with no screen: `test_detect.py`, both modes (ASR and `--no-asr`), full pass; i18n
  (`tools/i18n/xcstrings.py check`) 470 keys, 3 languages, nothing missing. **NOT verified by this
  session**: no Debug `xcodebuild` was run (the exe/build step is left to whoever runs the build
  count against the 1550 baseline next); `tools/scenario_voice_split.py` (T2, `object.explode`
  end to end — structure, refusals, one undo, an export+RMS proof the sound is unchanged, the
  `script.run`/`OBJEKAT_OBJECT_IDS` path) was WRITTEN but never RUN.
  **Not seen, not heard, not felt, at all**: a real recording of a real voice in any of the three
  languages has never been through this pipeline — every acoustic threshold in `detect.py`
  (`hf_lf_ratio_db > 4.0`, `zcr > 0.12`, the breath's `flatness > 0.08`, all tuned down from D2's
  own starting figures to catch the SYNTHETIC "ch") is tuned against synthetic noise bursts, not
  against a mouth. The context-menu entry, the error dialogue, and Whisper's real transcription
  time on a long take are equally unseen. @see `validations-en-attente.md` for the standing list.

- **Evaluating breaths: a script overlay, a script panel, and the one-sample hole closed**
  (29 September 2026, branch `feature/separateur-voix`, merged into `main` the same day) — the voice separator
  gains "Evaluate breaths…": the detector's breaths are laid over the object as zones, nine
  criteria (a box and a slider each) move them live, Apply cuts what is shown. Three pieces of app
  machinery came out of it, all generic. **`overlay.*`** — words and coloured zones a script draws
  over an object (one `Canvas` above the blocks, both drawing regimes covered, binary search on the
  visible stretch); **`script.panel.*`** — a window a script declares and the app draws, exchanged by
  LONG POLL (`script.panel.wait`) and never a sweep. Both belong to the socket CONNECTION that made
  them (a task-local, `CommandCallContext`): the script dying, however it dies, clears them; neither
  is an edit, saved, or in an undo snapshot. `script.panel.update` never moves `rev` (it would wake
  the script's own wait). **A cut left a sample at zero** on about half of all cuts, and it was NOT
  the script: the clip cuts on a ROUNDED sample index, the object's window (`OBJWindowFadePlugin`)
  compared continuous times, so a cut whose position in samples had a fractional part in (0 ; 0.5)
  dropped `floor(c·sr)` on both sides. Measured first (hole at exactly that index, 48 and 44.1 kHz),
  fixed by counting the window in samples with the clip's own rule — it benefits every cut, not just
  the separator. Residual: a cut at EXACTLY .5 sample is a float tie and can still zero one sample.
  Python side: features vectorised (identical to the old loops to 1e-14), `breath_mask` pure and
  re-run in ~2 ms for ten minutes of audio, an analysis cache under `~/Library/Caches/Objekat/`.
  Verified with no screen: Debug build with no new warning (no new line from any touched file);
  `test_breath_mask.py` (features == the old loops, mask, cache, speed), `test_detect.py` in both
  modes; `tools/scenario_breath_eval.py` against a headless instance (the sample hole before/after,
  overlay, panel, the script end to end with Apply / Cancel / SIGKILL, no window on the pid).
  **Not seen, not heard**: the overlay itself (white 30 % on every hue, words fitted at strong zoom
  and gone at low zoom, the > 100-object regime), the panel window and how the sliders feel with the
  zones following, Whisper on a real voice, whether the thresholds mean anything on a real breath,
  and whether the cuts are now free of any click to the ear. Full regression suites were left to
  the test pass.

- **The breath evaluation keeps four criteria, and the text becomes a display** (29 September 2026,
  same branch `feature/separateur-voix`) — Whisper's timing was too loose to detect with. The panel
  now has voicing, energy under speech **after a low-pass** (cutoff 100–8000 Hz, default 6000),
  minimum length, and a margin before the FIRST VOICED FRAME that follows a zone; words no longer
  reach the detection. Frames are centred on a 2.5 ms grid (voicing on 25 ms, energy on 12 ms), and
  the low-pass is a CUMULATIVE SUM over each frame's own spectrum stored per 100 Hz cutoff, so moving
  the cutoff refilters nothing: edges land within 4 ms on the synthetic signal, a slider drag re-runs
  in ~7 ms for ten minutes. 6 kHz is measured, not guessed: on a `say -v Thomas` voice, cutoffs
  under 3 kHz flag the unvoiced consonants as breaths (13 zones), from 6 kHz only the pauses (5).
  Silence is ALSO a zone — nothing in the four criteria tells a pause from a breath.
  New generic panel control **`choice`** (`options: [{id,label}]`, value = option id; app + API +
  `command_api.md`). The panel's "text shown" choice transcribes on a background thread (the panel
  stays live), cached per model on disk; a model not installed is a label, not a crash. Backends
  (`transcribe.py`): Whisper (installed), Parakeet TDT v3 via `parakeet-mlx` in its OWN venv (needs
  Python ≥ 3.10, the main one is 3.9), Whisper + wav2vec2 CTC forced alignment (numpy Viterbi).
  `install.sh --with-parakeet / --with-align`, guarded by a free-disk check.
  **NOT installed here, and not tested on a real run: Parakeet and the alignment model.** This
  machine had 1.3 GB free (0.3 GB by the end) against ~2.5 GB and ~1.3 GB of weights, and no
  Python ≥ 3.10 for Parakeet. Their code paths are written and their pure halves tested (the Viterbi,
  the availability checks, the "not installed" panel path); the `parakeet_worker.py` word grouping
  and the transformers call in `align_segments` are UNRUN. Whisper measured: 19 words, 8.0 s.
  Verified: Debug build (no warning in the touched files), `test_breath_mask.py` ALL PASS,
  `scenario_breath_eval.py` 75 ok ALL PASS, `scenario_voice_split.py` ALL PASS, i18n 472 keys.
  **Not seen**: the pop-up menu and the panel's layout with a second slider under the energy box.

- **Voice separation evaluated as two INDEPENDENT blocks** (29 September 2026, same branch) — the
  panel "Evaluate voice separation…" keeps only the text model and the progress bar as global; then a
  BREATHS block (voicing 0.2-0.6/0.4, gap 3-15 dB/10, low-pass 100-1000 Hz/200, min length 80-200
  ms/120) and a CONSONANTS block (SS/CH and every other fricative / burst: ONE set of settings — the
  optional and OFF "not voiced", HF/LF -20..20/-6, zero crossings 0.05-0.4/0.12, HF energy 0-30/10,
  min length 10-150/30, refine 3-30/12). Each block owns its own hole filling (0-100 ms/20) and its own
  "use the text" + tolerance (50-800 ms/500): `b_fill`, `b_tolerance`, `s_fill`, `s_tolerance`; no
  shared detection setting remains (`CommonParams` is gone). Text criterion: breaths near a word GAP,
  consonants near a WORD (any word, no spelling filter). Overlap: consonants win, the only coupling.
  Lanes read Voix / Respirations / Consonnes. Real `say -v Thomas` pass: 6 breaths, 26 consonant
  zones, 63 pieces. Verified with no screen: `test_breath_mask.py`, `test_consonant_mask.py` (renamed;
  independence checks), `scenario_breath_eval.py`, `scenario_voice_split.py` ALL PASS, i18n 472 keys.
  **Not heard on a real recorded mouth.**

- **Script panels remember what was validated** (29 September 2026, ON THE BRANCH
  `feature/panel-remember`, merged into `main` the same day) — `script.panel.open` takes `remember` (a key, or `true` =
  the title); the APP keeps the values last VALIDATED (never on Cancel) in `UserDefaults`
  `scriptPanel.<key>` (`Shared/ScriptPanelMemory.swift`), applies those that still fit (id, kind, range,
  options) at the next opening, and adds a Reset button (`press: "reset"`) that returns to the
  DECLARED values and erases the entry. Under `--no-recent` or `--headless` the memory is the
  process's own and the real domain is never touched. The voice separator opens with it. Verified
  headless: Debug build, `scenario_breath_eval.py` section g (incl. `defaults read` shows no panel
  key). **Not seen**: the Reset button in the window.

- **FX link — a bin of plugins several objects share** (29 September 2026, ON THE BRANCH
  `feature/fx-link-bac`, NOT on `main`; seven commits, one per step of the plan). A named bin
  (`FXLink`, `SoundObject/FXLink.swift`) that objects or buses share: the design is **MIRROR
  INSTANCES** — every host keeps its OWN engine instances, and an instance of a bin's plugin carries
  `linkGroupID == the definition plugin's id`, which is what the existing engine mirror
  (`rewireLinkGroups`) already turns into synchronised parameters, so the engine needed no new
  synchronisation. The bin is ONE entry in a host's chain (`ObjectPlugin.fxBlock`, an `FXLinkBlock`:
  `linkID`, `isDetached`, the host's instances, an optional `local` output), reorderable like a
  parallel `rack`, framed and named in the signal view. It carries an OUTPUT SECTION (volume, pan,
  mute — an end-of-series gain stage, `ObjGain`) and a common on/off. Order, add, remove and on/off
  are linked to every attached member; **a gesture aimed at an attached instance is a gesture on the
  DEFINITION** (`fxDefinition(ofInstance:on:)`), so an instance is never edited on its own. Detaching
  is per host and undoable (an independent copy, its own `local` output); reattaching realigns the
  host on the bin, never the reverse.
  Creation: the synoptic's right click (cards and canvas: "Create an FX link", and a "Join" submenu),
  the timeline menu's LAST entry on a multiple selection, and AUTOMATICALLY through `copiedPlugins`
  (cut, split, duplicate, ⌥-copy, paste, overlap fragments) — which no longer writes a legacy
  `linkGroupID` on the original. The old manual ⌘-links are untouched and cohabit. Cross-project paste
  and consolidation recreate a NEW bin, never share one (`CrossProjectImport.cloneBlock`,
  `deepFreshCopy`; a sidecar has no registry, so an attached block's output is frozen into `local`).
  Persistence: optional `fxLinks` registry, **session format 16 → 17** (only the referenced bins are
  written, definitions carrying the members' freshest state). API: the `fxlink.*` family (19
  commands, `undo: .handled`), documented in `command_api.md`.
  **The trap that shaped the automatic creation, worth keeping**: `copiedPlugins` cannot convert the
  ORIGINAL on the spot — some callers re-read it from the model afterwards, others write back a
  value they took BEFORE the call, and a conversion made in between would be crushed by the stale
  copy while the engine had compiled the converted chain. The conversion is DEFERRED and idempotent
  (`fxPendingSources`, `adoptPendingFXSources`, applied at `rewireLinkGroups` / `syncPlugins`), and it
  dies with the gesture (`pushUndo`, an undo/redo, a new project, a load) — an undo restores plain
  plugins with the very same ids, and adopting them again would undo the undo. Same family as the
  `automationTouchOrder` rule: anything recorded outside the undo stack makes objects
  unrecoverable if the snapshot compares it.
  Verified with no screen: a Debug build after every step, no new warning against the 1550 baseline;
  `tools/scenario_fxlink.py` 91 assertions (creation, propagation, order, on/off, detach / reattach,
  undo, save / reopen, split, duplicate, paste, cross-project, consolidate, and an **export + RMS**
  proof that the ENGINE followed — the output section heard per member, detached or not);
  `tools/test_cross_project_import.swift` 34; `tools/test_synoptic_fxblock.swift` (the frame's
  geometry against the layout); i18n 489 keys, no orphans.
  **Not seen, not heard, not felt**: every pixel of the block in the signal view — the frame's colour
  against the dark stem colours, the header's controls in a 176 pt block, the footer's mute / volume /
  pan, the dashed frame once detached, the inline rename, the drag of a block by its name, the
  right-click menus (whether the card's menu reads right when a card outside the selection is
  clicked), the timeline entry; and by ear, **the mirrored parameters under a real AU** and the
  output section of a bin heard while playing. Known holes: a bin cannot hold a rack or a legacy
  ⌘-linked plugin (a run is broken by them, so the plugin never changes place); a bin's block only
  moves within the root series or a rack's branch, never into another block; the header's colour
  dot cycles the palette rather than opening it.

- **Hundreds of pieces: the scroll, the voice separator's panel, and a perf patch taken back**
  (29 September 2026, on `main`) — a voice separation of a long take left several hundred blocks in
  one open group, and the timeline fell to **1.6 fps** on horizontal scroll (Debug, UI mode, 600
  pieces). The cause was ONE function: `SoundObject.occupiedLanes` filtered every child for every
  child (N² copies of a large struct, read at every frame). It is O(N log N) now (**98 fps**).
  The general rule that came out of it, worth applying before any "it is slow with many objects":
  **what a frame reads must cost in proportion to what is SHOWN, not to what is HELD** — the same
  shape was found in `recomputeSoloAudible` (`parentGroup(for:)` once per leaf: ~1 s at every press
  of S with 600 pieces, now 0.12 s through one `parentIDMap()`). And a trap on the way:
  `URL(fileURLWithPath:)` without `isDirectory:` does a `stat()` on the disk — never in anything
  read while drawing (`displayName`, `fileName` use `(path as NSString).lastPathComponent`).
  Measured with `sample` on the UI instance and a synthetic 600-piece `object.explode`
  (`input.scroll` / `input.zoom` + `perf.frames`); **not measured in Release, nor on a real
  project.** Horizontal zoom stays at ~25 fps (Debug): the cost left is SwiftUI's graph update over
  the open group's blocks — a real fix means drawing an open group's children in the batched Canvas.
  **Taken back, and why it is written here**: an engine patch (Tracktion re-sorts a track's clips
  once per moved child, cubic through `ValueTree::indexOf`) was published as `0034` and reverted the
  same day — it showed up in ONE profile, but the explode did not get faster and nothing proved the
  freeze depended on it. A perf patch with no measured win is a fork to maintain for nothing.
  The next engine patch is still `0034`. A `composedGroupName` rewrite was dropped for the same
  reason. **Known and untreated**: undoing a cut inside a 600-piece group takes ~1.3 s in Debug
  (the group is rebuilt whole: `isPatchable` does not compare a group's children).
  **`object.explode` gained `group_lanes`** (each sub-lane's pieces gathered into a collapsed group,
  the answer carries `lane_groups`) and **script panels gained `advanced`** on a control (hidden
  until the window's "Expert" button; presentation only). The voice separator now has ONE menu
  entry — the panel — with "Create groups" (on by default), the spoken language (interface language
  by default, remembered like the rest) and every detection setting behind Expert.
  Verified with no screen: builds; `scenario_families` 191, `scenario_voice_split`,
  `scenario_plugin_selection` 58, `scenario_export_preview` 62, `scenario_breath_eval` (its one
  failure, section g, is environmental: the real `scriptPanel.separateur-voix.eval` key exists in the
  user's defaults). **Not seen**: the Expert button and the window's refit, the three named sub-groups on
  the timeline, the language switch during a real transcription, and by ear the edges of the
  sub-groups' windows. Known and left: model labels ("not installed") are computed with the
  INTERFACE language, not the remembered spoken one.

- **Export, `regions` scope: one file per region** (30 September 2026, ON THE BRANCH
  `feature/export-regions`, NOT on `main`; **written on a Linux machine: nothing compiled, nothing
  run, nothing seen** — only `xcstrings.py check`/`orphans` (528 keys) and `py_compile` on the
  scenario; the code was read as a compiler would). The span selector gets a third value beside
  whole project / IN–OUT: the window lists every region of the marker band (hidden rows included and
  flagged; object-carried marks and plain markers are not regions here), each a ONE-line row: a
  checkbox, the output file name WITH its extension and the region's own duration (no in/out, no
  total, no "N of M" summary — simplified on 30 September on the user's reading; the only bulk
  control is ONE all/none button in each marker lane's header, acting on that lane's regions), and the export renders the MASTER
  over each ticked region into `<folder>/<region name>.<ext>`. The design choice worth keeping: **a
  batch is not a second export machinery** — each region is an ordinary `runExport` with an imposed
  `explicitRange` (the API's own way of saying "this range, leave the IN/OUT alone"); the batch only
  sits above (`ExportBatch`, `EditViewModel+ExportRegions`), chaining the next region from the two
  places where a render ends (`placeExportResult`, `finishExportWithFailure` → `exportBatchRegionDidEnd`).
  So progress, waveform, listening, cancel and the MP3 path are unchanged. Three traps: the next
  region is launched ASYNCHRONOUSLY (`DispatchQueue.main.async`) — started from inside the ending
  render's callback, the new `.preparing` job would be mistaken by `runExport`'s own tail for the job
  it just launched and flipped to `.rendering`, and the next launch's guard would then never fire;
  the batch counts as running BETWEEN two regions (`exportBatch.isActive`: `followExport`,
  `export.cancel`, `Quiescence`, `openExportPanel`) or a poller sees a finished job in the gap;
  and the batch PINS the active document for its whole length even for a render on a copy
  (`exportPinsActiveDocument`, `tabSwitchBlocker`) — every region clones the live Edit afresh.
  The ticks are the set of UNTICKED regions (`exportRegionsDeselected`, transient, emptied by
  `resetTransientSessionState`): all ticked the first time, a later region ticked by default, no
  session-format change. File names are pure (`Export/RegionExportNaming.swift`,
  `tools/test_region_export_naming.swift`): sanitised (no `/ : \`, control chars or leading dot, 100
  characters / 200 bytes), empty → `Region <n>` (n = place among ALL regions), collisions ` (2)` in
  start order, compared case- and Unicode-form-insensitively, resolved among the TICKED regions only.
  The overwrite question is asked once for the batch. A failure does not stop the others; one modal
  at the end names them; Cancel interrupts the region under way and never starts the rest.
  New commands `export.regions`, `export.set_regions`; `export.run` takes `scope`/`range: "regions"`,
  `folder`, `regions`; `export.status` and the `job.wait` result gain `batch`. Documented in
  `command_api.md` ("The `regions` scope"). 24 new i18n keys (`export.regions.*`,
  `export.range.regions`, `export.error.noRegions.*`).
  **Not compiled, not run**: the Swift (a Debug build against the 1550-warning baseline is the first
  thing to do), `tools/test_region_export_naming.swift`, `tools/scenario_export_regions.py` (headless,
  `--language=en`: the fallback name is localised). **Not seen, not heard**: the whole picker — the lit /
  dimmed rows, the summary line, the warning triangles, the 210 pt scroll area in a 460 pt sheet, the
  three-segment selector, the per-row outcome icons, the batch line in the panel and the strip, the
  grey-out while a batch runs — in three languages.
- **A plugin id is unique in the project: detected at load, repaired on demand; the engine no longer steals**
  (1 October 2026, ON THE BRANCH `fix/fxlink-bypass-au-chargement`) — sessions reopened with some objects of an FX
  bin playing DRY (Pro-Q 4 of the DPA / KANUN / MOM / POP / VAHO bins, Pro-C 2 of DAF), "fixed" by switching the
  link off and on, back at the next opening. Cause, PROVEN (headless, 24-bit export re-read at peak):
  the file held the same `ObjectPlugin.id` under 4 to 6 hosts (JSON retouched outside the app: block
  entries copied from one object to another with a NEW block id but the SAME instance ids). The id IS the
  engine's plugin key (`_pluginMap`, one instance per key); `compileSeries` reused the existing instance
  and `movePluginBefore` → `removeFromParent` tore it out of the previous host's chain, so only the LAST
  host compiled kept the plugin. The save rewrote the same duplicates, hence the bug at every reopening;
  the "off/on" that seemed to cure it was a detach / reattach, which recompiles one host and steals from
  the other. **v2 decision (same day): NO silent repair.** The user wants the file's duplicates to be a
  DECISION, so four layers: (1) DETECTION at every load — `PluginIDUniqueness.duplicateDetails` (pure,
  `SoundObject/PluginIDUniqueness.swift`) runs in `performStructureSetup`, the funnel of every load, and
  returns each duplicated id with its sites (host, plugin, bin, exact JSON path). (2) REPAIR on request only —
  `PluginIDUniqueness.deduplicated`: the FIRST occurrence keeps its id, later ones get fresh ids (leaves, rack
  carriers, bin blocks and instances, instruments, group children, stem chains), the automation of the
  re-keyed HOST follows (partial per-host table — `SoundObject.remapping(_:with:)` would DROP an unmapped
  reference), `linkGroupID` / state / colour untouched. Asked through `enum PluginIDRepairChoice { ask, repair,
  keep }`, resolved BEFORE the load from the decoded document (one load, whatever the answer;
  `resolvePluginIDRepair`): `.ask` (menu, Cmd+O, Finder, recent projects — `Workspace.open`,
  `loadProjectAsync`) opens the alert (`askPluginIDRepair`: Repair / Copy report / Don't repair; Copy puts
  `PluginIDReport.text` on the pasteboard and opens the file as it is); an automatic policy or a session with no
  interface journals `"not repaired"` and NEVER repairs, even under `assume_yes`. The API passes `.repair` or
  `.keep` only (`repair_plugin_ids` on `project.open` / `tab.open`, default false) — never an alert; tab
  restoration and `--project` never ask. **Only a repaired load leaves the project MODIFIED**
  (`settleDirtyAfterLoad`); an unrepaired one is clean. `project.load_status` `last_load` reports
  `repaired_plugin_ids`, `duplicate_plugin_id_count`, `duplicate_plugin_ids` and `plugin_id_report` (English
  ASCII instructions for a language model to fix the file by hand: `PluginIDReport`, asserted word for word by
  the pure test); the session `_readme` states the rule in an "IDS" section (format number unchanged, 18).
  (3) The engine's net, now also on the operations ADDRESSED BY (key, host): `_pluginOwnerHost` /
  `_compilingHostKey` — the first host to compile a key owns the instance; `compileSeries` AND `removePlugin`,
  `setPlugin:enabled`, `movePlugin`, `setVoiceGain`, plugin-target automation and
  `applyPluginStateXML:forPlugin:forObjectID:` refuse a foreign host (`[FX] … ignored`,
  `foreignPluginKeyRefusals`), without claiming it and without reporting it missing. Methods that only receive
  the key stay ambiguous by nature (documented in `OBJEngineCore.mm`). An unrepaired project therefore plays
  ONE host per duplicated id, the others dry, and nothing gets stolen. No Tracktion patch. (4) DEBUG:
  `debug.plugin_id_audit` (duplicates in the live model + refusals). `tools/scenario_fxlink.py` asserts the
  audit clean after each big phase, which would catch an IN-APP path minting duplicates.
  `tools/test_plugin_id_uniqueness.swift` (detection, paths, agreement with the repair, the report),
  `tools/scenario_fxlink_duplicate_ids.py` (paths A keep / B repair / C tabs, a simulated language model
  following the report, gestures on a dry copy, save / reopen). Out of scope: `consolidateDefinitions` and the
  bins' definition plugins (never compiled; their ids are NAMED by the members' `linkGroupID`). Not heard in
  real playback: the bench measures exports, not the live graph. Not seen: the alert itself (three languages,
  the eight-line list, the Copy button).

- **A fade handle that overhangs a crossfade is the crossfade's, and the drag follows the selection**
  (1 October 2026, ON THE BRANCH `feat/ui-2026-10-01`) — a block's handle band was a quarter of its
  width (up to 50 px; since 5 October a FIXED 40 px, see the next note) and a crossfade is usually narrower: the part of the band beyond the zone fell
  through to the per-block fade, which changed ONE fade, so the pair stopped satisfying
  `isCrossfadePair` (both fades == overlap) and the clips stayed superposed (the double click had
  the same fault and zeroed one fade). `crossfadeHit` now falls back, when no zone is under the
  point, on `selectionZoneHover` (the block's own carve-up): a fade-in handle whose object has a
  crossfade partner on its LEFT drives that zone's END side, a fade-out with a partner on its right
  its START side — the edge NEAREST the hand, since the overhang of a fade-in lies past the zone's
  end (`CrossfadeGrab.pair(forFade:…)`, pure; INVERTED on 5 October 2026, rule A: it was fade-in →
  START, so a hand leaving the zone's right-hand triangle by one pixel swapped to the far edge); the
  zone is looked up in `visibleCrossfadeZones`
  (absolute time), never `crossfadeZone(leftID:rightID:)` (container time). Hover, drag, double click
  (`closeCrossfade`, both fades) and the solo/slip guards all go through `crossfadeHit`; trim/resize
  handles and objects with no partner on that side keep the plain gesture. The vertical bend is not
  carried by that grab (accepted). **Several objects selected**: the drag takes the selection's other
  crossfades along (`CrossfadeGrab.followers`): a side drives each selected object's crossfade on the
  same side, the whole zone every crossfade touching a selected object, and a grab whose owning object
  is not selected goes alone. Through an overhanging handle it is the HELD FADE that owns the grab and
  names the side that follows (`heldFade:` — a held fade-in drives every selected object's LEFT
  crossfade, by the zone's end), not the part. The grabbed zone alone snaps; all zones are laid down from the SAME
  shift (`CrossfadeGrab.target`), each keeping its width, place and starting curves; one undo point.
  Verified with no screen: a full Debug build, the 34 Swift warnings IDENTICAL before/after (every Swift
  file recompiled both times); `tools/test_crossfade_grab.swift` 38; `tools/scenario_crossfade_grab.py`
  (the model calls under the gesture) ALL PASS; `scenario_families.py` 261 OK, `scenario_markers.py`
  ALL PASS, `smoke.jsonl` 15/15 ok (the process stays alive afterwards, base build too: the API
  preference keeps `--exec` serving). **Not seen, not felt**: the gesture itself — the grab on the
  overhanging band, the cursor, the followers moving together, the hover veil that no longer shows on
  that band (the crossfade cursor takes the pixel), and the pre-existing question below.
  **Left open**: the crossfade drag feeds the model ABSOLUTE canvas time (`idealStart`, `pin`) where
  `openCrossfade` clamps in the container's time — equal at the top level, apart by the group's offset
  for the children of an open group. Not touched here; to check on screen before relying on it.

- **Side handles are a FIXED 40 px (capped at a quarter of the block) at every zoom; the nearest zone edge follows the hand**
  (5 October 2026, on `main`; 20 px first, 40 px the same day at the user's request). `ClipEditZone.handleWidth(blockWidth:)` (the one
  definition; `TimelineView.handleWidth` forwards to it) is `bw < 30 ? 0 : min(40, bw / 4)`: upper half = fade,
  lower half = trim/resize, the quarter keeps a middle on a narrow block (as the old rule did). The OLD rule —
  `bw < 60 ? 0 : min(50, bw * 0.25)` — made a block below 60 px lose its fade and trim zones
  altogether and the band change width under the hand at every notch of zoom. The crossfade zone's
  lower half uses the same function on the ZONE's width (the same 30 px threshold).
  `ClipEditZone.resolve` now tests the HANDLES before the fade triangles: a set fade is always
  grabbable by at least its handle however short it is on screen (it used to need > 1 px of
  triangle), and a long fade from the opposite edge can no longer confiscate the other edge's band;
  the hover veil covers triangle ∪ handle band. Rule "nearest edge": a fade handle overhanging a
  crossfade drives the zone edge NEAREST the hand (`CrossfadeGrab.pair(forFade:)`, see the note
  above). **Not seen, not felt, no test run** (user's instruction: one build, no tests).

- **No more Lagrange: clips resample with sinc, and engine patch `0034` makes sinc usable at any speed**
  (2 October 2026, ON THE BRANCH of the `agent-a67a141ea5337b0c9` worktree, NOT merged, fork NOT
  republished). Tracktion's default `ResamplingQuality` is `lagrange`, whose reader re-aims its source on
  a ROUNDED position at every block: one sample of jump from time to time, a crackle as soon as the file
  and the output rates differ (44.1 ↔ 48, 96 → 44.1, and every non-integer ratio). MEASURED on 24-bit
  exports of sines and band-limited noise: exact only at the same rate and speed 1 (SINAD ~137 dB) or an
  integer ratio of 2; any other pair gives SINAD 27–34 dB at 1 kHz, 7–14 dB at 10 kHz, a lag of up to
  ±4 samples. The Lagrange reader itself is NOT fixed (decision: stop using it). The app now asks for
  `sincMedium` (`OBJEngineBehaviour::getClipDefaults`, plus an explicit `setResamplingQuality` in
  `configureFreshClip`, since `ClipOwner::insertClip` applies the defaults to AudioTrack owners only),
  and for `sincBest` on the CLONE of a render (`objUpgradeResamplingForRender`, in `renderTrackToFileAsync`
  and in the on-copy branch of `exportMixToFileAsync`) — never on the live Edit. **Consequence worth
  knowing: an export launched with `background: false` renders the LIVE Edit, hence in `sincMedium`; only
  `background: true` (a copy) and the bakes get `sincBest`.** Sinc after: SINAD 117–139 dB (sincMedium),
  ~136 dB (sincBest), 19 kHz kept at 44.1 → 48, lag 0.00, no jump, for the 9 rate pairs.
  **The latent defect that sinc exposed — engine patch `0034`**: `HighQualityResamplerReader` (the
  libsamplerate reader) advanced its `readPosition` by `numFramesToDo`, while `setPosition()` compares it
  with the caller's position, in clip SOURCE time (× the clip's speed). At speed ≠ 1 the gap exceeded the
  1-sample tolerance on EVERY chunk (256 frames) and the reader `src_reset()`: a click per chunk, a
  varispeed (the patch `0002` feature) unusable in sinc (SINAD 4–39 dB measured at 1.07 and 0.5). One
  line, `readPosition += numFramesToDo * speedRatio` — what the TimeStretchReaders already did. Measured
  after: SINAD 122–138 dB at speeds 1.07 and 0.5, no jump. The commit (`b945d566f0a`) is on the fork
  now (`objekat-patches-3.5`, an ancestor of `17215d464fb`, checked 5 October 2026).
  Measuring it: `tools/scenario_resample_quality.py` (the matrix source × output ∈ {44.1, 48, 96} kHz ×
  speed {1, 1.07, 0.5}, 24-bit export re-read, `--quick`, `--bench`, `--background`, `--expect sinc`) with
  `tools/analyze_resample.py` (SINAD by sine fit, a Hilbert-phase detector of TIMING jumps — a residual-
  MAD click detector does not see phase steps, found the hard way — pitch in cents, noise lag and SNR
  against an offline ideal; `--compare a.json b.json`). The Lagrange 'before' was taken with a TEMPORARY
  `getenv` switch, never committed. Cost, RELEASE, 20 clips × 50 s on top of each other, `--bench`: CPU
  5.4 s (lagrange) → 10.2 s (sincMedium, same rate) → 17 s (96 → 44.1) → 25–29 s (sincBest on the clone,
  52 s for 96 → 44.1): roughly ×2 live, ×5 for a render on a copy. **A guard 'same rate and speed 1 →
  keep Lagrange' was evaluated and NOT done**: it is simple in `buildAudioReaderGraph` but is an engine
  change of its own (now a `0037` at the earliest — `0035`/`0036` went to the FX link fixes), and it buys CPU only — sinc at the same rate is already ~120–137 dB, so
  nothing audible; worth doing only if the live cost of sinc is felt on a big project.
  **Not heard, not measured on a real project**: nobody has listened to it, the CPU of the live graph on
  a real session (the bench measures offline renders), and varispeed under playback (only exports).

- **Sidechain for AU/VST3 plugins — the audio bridge, phase 1** (4 October 2026, branch
  `feature/sidechain`, MERGED into `main` on 6 October 2026, `ce6eed04`; **written on a Linux machine, then built and tested on a Mac on
  5 October 2026 (see below): nothing yet HEARD or SEEN**). A plugin's sidechain input keyed by another object or by a stem —
  across stems and across groups, latency-aligned whether the key is younger or older. Design, the
  user's decisions, the review rulings and the numbered steps: `docs/plan_sidechain.md`; the API in
  `command_api.md` ("A plugin's sidechain"); the decision in `architecture_decisions.md`.
  **Why a bridge.** Tracktion's native sidechain takes tracks as sources (OBJEKAT's tracks are
  scheduling compartments with no plugins) and travels through graph edges, which a container — a
  closed local graph — lets neither in nor out. So the key is a BUFFER that outlives the graph: an
  engine-only TAP plugin (`OBJBridgeTapPlugin.h`, never a model plugin, so plugin-id uniqueness is
  untouched) at the end of the source's chain — post-fader, post-window, what is HEARD of it, so a
  muted source stops keying — holds a ring indexed by STREAM sample (the device clock every graph
  shares: the ring IS the delay line); a READER node replaces the `ReturnNode` at the plugin's
  sidechain input and declares a latency; RANK tiers (hidden pool tracks `(stem, lane, rank)`,
  bounded by stems × lanes × ranks; per-rank combiners inside a container) order writers before
  readers. Engine patch **`0037`** (`engine-patches/3.5/`, submodule branch `objekat-bridge-0037`
  at `1508f752f62`, on top of `17215d464fb`; **published on the fork 5 October 2026 as its own
  branch `objekat-bridge-0037`**, and the gitlink points at it — on `main` too since the merge; the
  fork's `objekat-patches-3.5` was fast-forwarded onto it the same day, `1508f752f62`). The next engine patch is `0038`.
  **Latency, both ways**: reader declares `X = max(L_d, L_s)`, delays by `X − L_s`; a key older than
  its host makes the sidechain sum delay the DIRECT input and the host's declared latency rises. `X`
  is needed when the reader is built but the tap's age only once the tap is: each tap caches its age
  of the previous build, `BridgeBuild::finalise` checks the true ages at the end of the pass and a
  late or over-declared reader makes `createNodeForEdit` build again (8 at most, none in steady
  state, renders converge in their own call).
  **The rules live in ONE pure unit, `Shared/BridgeScope.swift`** — scope (everything but the host's
  ancestors, aux, Main), cycles (per scheduling unit), ranks, and what a deleted source becomes (the
  key stays, inactive, `unknownSource`) — because the user has not yet confirmed them: changing one
  means changing that file and its case table `tools/fixtures/bridge_scope_cases.json`. The model
  field is `ObjectPlugin.sidechain` (session format 19); validity, ranks and taps are DERIVED on every
  sync (`EditViewModel+Bridge`), never stored or snapshotted (the `automationTouchOrder` lesson); the
  engine-side marks (source id, wires, rank, the compressor's trigger) are stripped from every state
  the model keeps; a key change is PATCHABLE on undo (`adoptingPluginStates`: no rebuild, no AU
  reload). UI: right click on a card with a sidechain input → a Sidechain submenu (selection / objects
  at the same time / stems, refused entries disabled with their reason), and a glyph on the card whose
  tooltip says "Key: Kick". API: `plugin.sidechain_sources`, `plugin.set_sidechain`, `sidechain` in
  `plugin.list`, DEBUG `debug.bridge_report` / `debug.add_test_plugin` / `debug.set_plugin_property`.
  Phase 0's probe (`debug.plugin_buses`, `tools/probe_sidechain.py`) is still the first thing to run.
  **What was verified, and where** (first Mac session, 5 October 2026; Debug build). **Compiled**:
  engine patch `0037` applies onto `17215d464fb` and builds; Swift and Objective-C++ build after
  three fixes (an explicit `NS_SWIFT_NAME` on `setSidechainForPlugin:`, `pluginPayload` mapped
  through a closure, one `@MainActor` nested func). Clean Debug build: 1551 `warning:` lines against
  the 1550 baseline, none on a line this branch added (the +1 is not attributed: the baseline is
  older than the branch's base). **Run, all green**: `test_bridge_core.cpp` 65, `test_bridge_scope.swift`
  27, `test_bridge_scope_reference.py` 27, `test_cross_project_import.swift` 37 (its compile line was
  stale), `scenario_sidechain.py` 55, `scenario_bridge_latency.py` 66 (cases A–J, sample-exact in
  both latency directions), and the whole non-regression set on a fresh instance each (smoke clean,
  families 261, markers, plugin_state_undo 5, plugin_selection 58, export_preview 76, fxlink 132,
  consolidate, tabs 104, cross_paste 31, channel_mode 50, relink), `debug.plugin_id_audit` 0, no window
  on the headless pid. **One engine bug found and fixed** (in `0037`, re-exported): a keyed plugin
  processes main + key (4 channels) then a `ChannelRemappingNode` trims to 2, and the `CombiningNode`
  sized its buffers on the chain's OUTPUT — a Debug assertion in `tracktion_CombiningNode.cpp`, a
  crash on the first export of a keyed project; the buffers now cover the widest internal node.
  **Two scenario premises were wrong, learnt the hard way**: (1) an EXPORT MIXES DETACHED STEMS TOO
  (`stem.route_to_main false` does not silence the stem in a render — not decided here, see the
  report) so the ducking is measured on the host's own 220 Hz tone; (2) a MONO object is duplicated
  left -> right at the end of its chain, which overwrites the probe's key on R: with the old mono
  host `scenario_bridge_latency` passed whatever the reader did (a mutant ignoring the delay now
  fails case C). The LIVE graph exists only once the playback context is allocated (a play or an
  export), so `debug.bridge_report` answers `engine: null` before that. **Probe** (`debug.plugin_buses`):
  FabFilter Pro-C 2 (AU and VST3), UADx API 2500 and SSL G Bus Compressor (AU) are all `OK`, a
  second 2-channel input bus enabled: no `DISABLED`. **Still not seen, not heard**: the card's menu
  and glyph, the three languages, and above all the SOUND — a real kick keying a real AU compressor,
  with and without a look-ahead limiter on the kick; stop/start, loops, seeking; the CPU on a real
  session; the fluidity of the signal view on a big project.
  **The checklist for the Mac, in order**: (1) `git submodule update`: the engine must be the fork
  commit `1508f752f62` (branch `objekat-bridge-0037`, i.e. `17215d464fb` + patch `0037`);
  (2) a Debug build, **warnings against the 1550 baseline**; (3) `swiftc -parse-as-library
  objekat/Shared/BridgeScope.swift tools/test_bridge_scope.swift -o /tmp/bs && /tmp/bs`, and
  `tools/test_cross_project_import.swift` (its header has the compile line); the C++ test again
  (`clang++ -std=c++17 -Wall -Wextra -Werror -I tracktion_engine/modules/tracktion_engine/plugins
  tools/test_bridge_core.cpp -o /tmp/bc && /tmp/bc`); (4) `smoke.jsonl` and the non-regression suites
  (`scenario_families`, `scenario_markers` — it pins format 19 now —, `scenario_plugin_state_undo`,
  `scenario_plugin_selection`, `scenario_export_preview`, `scenario_fxlink`, `scenario_consolidate`,
  `scenario_tabs`, `scenario_cross_paste`, `scenario_channel_mode`, `scenario_relink`) — no route
  anywhere means one pass, no gate, identical graphs, so any change there is a bug of this branch;
  (5) the probe `tools/probe_sidechain.py` on the sidechain plugins actually used (a `DISABLED`
  verdict on one that matters inserts a layout step before the UI is trusted); (6)
  `scenario_sidechain.py` then `scenario_bridge_latency.py`, each against its OWN fresh headless
  instance (`--headless --api --no-recent --language=en` — NO `--no-audio` for these two: the bridge
  reads the device's clock, and they exit 2 if `app.info.audio_running` is false), a Debug build; the first re-pass
  with asserts on (latency case B/H) is the proof that discarding a pass is safe; case J prints
  whether the renderer compensates absolute latency; (7) `debug.plugin_id_audit` and
  `CGWindowListCopyWindowInfo` on the headless pid; (8) by hand: the menu, the glyph, a kick keying a
  bass through a real AU, the CPU of the live graph on a real session with a few routes (rank tiers
  reduce parallelism). Known holes, in the plan: Q4 (a MIDI child changing rank during playback may
  leave a note stuck), Q6 (a muted GROUP or STEM still keys — the mute sits downstream of the tap),
  Q7 (speed compensation silences keys with a delay), phase 2 (sends over the bridge) and phase 3
  (bake with key sources) are not started.
- **An ARA source on an audio object — Melodyne** (7–8 October 2026, branch `feature/ara-melodyne`, engine
  `objekat-ara-0038`, patch `0038`; **LOCAL COMMITS ONLY, merged nowhere, pushed nowhere; built and driven by
  `tools/scenario_ara.py` (131 OK) but nothing yet HEARD or SEEN in the interface**). An audio object can
  carry `SoundObject.araSource` (`ARASource {plugin, archive}`): the clip plays THROUGH a Melodyne VST3 ahead of
  its chain (not an insert). The plan, its Q1–Q5 rulings and the execution journal: `docs/ara_melodyne_plan.md`;
  the API: `command_api.md` ("An ARA source (Melodyne)"); the decision: `architecture_decisions.md`.
  **Model.** Session format **20**; the archive (Melodyne's retouches) travels in the session, captured live
  at save / copy / undo-push (`ARAUndoPolicy.adoptingLive`: OBJEKAT's undo NEVER touches a live retouch, Q1);
  a FRESH plugin id on every copy (`copiedForNewObject()`, never linked); one instance per object (Q3); loops
  refused on such an object and on a looping group holding one (Q5); a consolidated object cannot carry one.
  Only the VST3 is an ARA source (Q2: no AU twin). Rules in `Shared/ARAEligibility.swift` + its case table.
  **Engine.** `0038`: the `ARANode` is the clip's SOURCE and goes through `createNodeForClips` (rank, lane
  latency, container `CombiningNode`); `getOwningTrackForARA` for a container's child; host transport hook.
  **Bridge** (`OBJEngineCore.mm`): set / remove / capture / status / notes / editor; renders (bake, targeted
  render, export on a copy) clone the edit and STAMP the archive on the clone's clip props, the ARADOCUMENT
  child of the copy being removed (`objStampARAArchives`); `shouldLoadPlugin` accepts a parentless ARA plugin.
  **UI.** The picker has its OWN "ARA source" section (the FX path is untouched); the audio zone locks speed /
  reverse / loop, and the source is shown in the signal view as the FIRST plugin CARD under the "audio file"
  frame (`SynopticLayout.diagram` `araCard`; an "ARA" tag like the sidechain's; double-click opens Melodyne, ✕
  removes, spinner while analysing; no power button, link, VU or drag). The candidates are a PRE-FILTER (moduleinfo.json category, else the
  string "ARA Main Factory" in the binary: RX, Ozone, Trash and WaveShell are false positives); the app's scan
  never loads a VST3 binary, so the confirmation is `resolveARAPluginInfo` AT PLACEMENT, and a false positive is
  REFUSED with a message (remembered for the session — ONLY when the module was loaded and declares no ARA:
  `resolveARAPluginInfo:definitive:` tells a verdict from a failure to judge, which comes back as
  `ara_setup_failed` and leaves the row offered). The rows are computed at every picker opening
  (`araPickerCandidates`); `debug.ara_picker` reproduces the "+" click (scenario section P). Measured (Debug): archive ~650 KB/min of melody
  (1.8 MB for 3 min, capture 208 ms); 40 sources load in 2.7 s, ~20 MB RSS each; `pushUndo` with 40 STALE
  archives 1.5 s (one stale: 40 ms).
  **Traps.** (1) Without a retouch Melodyne returns the audio: RMS or pitch cannot prove the path. The proof is
  its SIGNATURE — a fade-out of the last ~2.4 ms of the source, which exists ONLY when Melodyne renders at a rate
  DIFFERENT from its file's (it resamples; at the file's own rate it is the identity, measured 44.1x44.1 and 48x48:
  no fade; 44.1x48, 48x44.1, 96x44.1/48: fade), and which a dry render never has. **A bake renders at the DEVICE's
  rate** (`OBJRenderFileSpec.sampleRate` 0), which is the machine's state, not the project's: a headless
  `--no-audio` instance opens the output device anyway when there is one (48 kHz here since 8 October ~20h) and
  runs at 44.1 kHz when there is none. A proof of "the bake went through Melodyne" must therefore use a source file
  whose rate differs from `app.info.sample_rate` (`scenario_ara.py` section J does; it failed 3/3 for a whole
  evening with a 48 kHz file on a 48 kHz device — the bake was then a perfect copy of the dry file, and CORRECT). (2) The ARA description must be set BEFORE the time-stretch mode. (3) `Clip::getTrack()` is null
  inside a container: use the owning track. (4) The render filter must keep the ARA plugin. (5) A cut MUST call
  `syncARASource` for the right half (a split clip had no source). (6) SourceKit "Cannot find type" in these
  files is noise; only `xcodebuild` counts.

- **Three fixes read off the hand: ⌥-click in the ruler, a fine start for automation, an export sheet that stays 460 pt**
  (4 October 2026, on `main`, **written on a Linux machine: nothing compiled, nothing run, nothing
  seen** — only `xcstrings.py check` / `orphans` and a careful re-read).
  **⌥-click in the time ruler makes the playhead jump** (`ObjekatSession.jumpPlayhead`, the ruler's click
  and the end of a ruler click-without-travel read ⌥ through `onJumpPlayhead`). Read as a FEATURE: playing,
  playback carries on from there; paused, it stays paused and ⇧space resumes at that point; stopped, it is
  a plain cursor move. A jump out of the loop region disarms the engine loop (the tick re-arms it on entry).
  **Automation drag and wheel lose their dead-zone jump.** The drag measured from the mouse-down, so the
  first frame past 3 px jumped; it measures from an ANCHOR (where the gesture was recognised) now, a
  point's time stays put under 4 px of sideways travel (`timeDeadZonePx`), and the vertical travel is FINE
  near the anchor (`AutomationHandTravel`: 4 px per detent step, a knee at 6 steps, then the row's own
  geometry — continuous, the whole range stays reachable). A multi-row selection softens with the grabbed
  row's parameter. The notch wheel gives exactly ONE step per notch (`automationWheelSteps`); the trackpad
  keeps its accumulation. The three constants are first guesses.
  Read off the hand the same day, twice: the wheel over a LINE (precise deltas — trackpad, Magic Mouse,
  smooth-scrolling mouse) needed a hard push at 10 pt per step, then at 3 pt sat still and ran off. It now
  reads the gesture's TOTAL travel through `AutomationHandTravel.wheelSteps`: first step at 8 pt (1 pt was still
  far too quick), then 20 pt per step up to 4 steps (at most one per event there), then 6 pt; every event keeps the hold alive
  (no second undo on a slow finger). A notch wheel stays one step per notch; the ⌥ curvature wheel 10 pt.
  **The export sheet no longer widens with a long folder path** (path with idealWidth 0, lowered priority,
  `.help` with the full path; the footer, batch label and region names likewise).
  **To check**: a build against the 1550-warning baseline; `tools/test_automation_hand_travel.swift`;
  by hand, the feel of the automation drag (the 4 px / 6 steps / 4 px values) and of the wheel on a notch
  mouse and a trackpad; ⌥-click during play, pause and a loop; the export sheet with a long path in the
  three languages and in Regions scope.

- **A spectral gain editor: `script.canvas.*` and the script "Spectral gain"** (6 October 2026, ON THE
  BRANCH `feature/spectral-gain`, NOT merged into `main`, nothing pushed). iZotope-RX-like, GAIN ONLY:
  right-click ONE object, Scripts, "Spectral edit…" opens a floating window with the object's
  spectrogram (log frequency), a Rectangle and a Brush (formerly "Eraser", renamed in revision 3), an
  undo/redo of its own, ONE Original / Result / Difference listening switch (revision 3; it was A/B + a Delta
  toggle); Validate lays the result back like `retouche-externe` (a new row at the same instant,
  "<name> (spectral)", the original MUTED, ONE batch = ONE undo), Cancel touches nothing. Authority:
  `docs/spec_spectral_editor.md` (confirmed 4 October) and `docs/plan_spectral_editor.md` (revision 2, then
  revision 3 on 6 October, section 9 — which wins; see the paragraph at the end of this entry).
  **The split is the point.** The app owns a GENERIC surface, `script.canvas.*` (`command_api.md`, "A
  canvas a script asks for"): gestures (`rect`, `stroke`, `point`, always a Hand), the history and its
  traces, image layers the script supplies, three audio slots with a transport. It knows NOTHING about
  FFTs, dB or a mask: each op records its geometry and a snapshot of the controls its tool declares, and
  the script reads them. All the gain mathematics lives in ONE file, `tools/scripts/spectral-editor/mask.py`
  (rectangle with a feathered edge, brush (then called the eraser) as dabs deposited by DISTANCE, never by time, so a still hand
  deposits nothing; everything adds up in dB). The rest of the script is numpy only: `dsp.py` (STFT and
  weighted overlap-add, exact to -300 dB with an empty history), `image.py` (the base spectrogram),
  `veil.py` (the mask drawn as a layer), `wavio.py`, `canvasfile.py` (the two raw image formats
  `OBJKCNV1` / `OBJKRGB1`), `decide.py` (the pure decisions: depth class, rates, 120 s warning and 600 s
  refusal, mono, names). `object.get` gained `source_sample_rate` / `source_bit_depth` / `source_format`,
  `object.add` a `name` (so the return path is one `batch`).
  **What comes back**: the sample rate and the depth CLASS of the source (16 to 16, 24 to 24, 32-bit float
  to float, anything else to 24; a group takes the highest and asks for a rate if its files disagree), MONO
  if the render's two channels are identical sample for sample, stereo otherwise. No dither.
  **Traps worth keeping.** (1) A connection serves its requests one after another, so the script is ONE
  loop (wait, compute, update) and `script.canvas.wait` carries the sidebar values AND the history in one
  long poll. (2) The timeline's NSEvent monitors are app-wide and never looked at which window an event
  came from: with the canvas key, a bare ⌘Z undid the PROJECT; they now check (`TimelineKeyHandler`,
  `TimeRulerView`) and any future app-wide monitor must too. (3) The app draws only a raw TRACE of an op
  the script has not yet reflected (`history_rev` on a layer says which ops it covers); a layer is never
  trusted to be current, and `history.unreflected` makes the rule testable headless. (4) A canvas that
  has ended stays LISTED, state `closed`, until the document changes: a test that asks "is there a
  canvas?" must filter on `open` (it cost the first full run two false failures). (5) `script.canvas.get`
  was added to the manifest's `requires` beyond the plan's list, since the script calls it.
  Verified with no screen, on this Mac: Python unit tests 133 (`run_tests.sh`, with the system numpy 1.26
  AND the venv's 2.5); `tools/test_script_canvas_geometry.swift` 125 and
  `tools/test_script_canvas_image.swift` 46, both compiled standalone (their headers said "not
  compiled" until today); a Debug build, no warning attributed to a file of this branch;
  `tools/scenario_spectral_editor.py`, 217 assertions in six sections, against a headless `--no-audio` instance: (a) the API
  additions, (b) the canvas contract, (c) END TO END with the REAL script launched as its own process
  (rect at -24 dB measured -24 on the result by Goertzel and on the veil's pixel alpha; undo back within
  0.2 dB; the brush (then the eraser) calibrated, one pass -3, two passes -6 within the tolerances of the plan; an expert
  change keeping the ops; Validate; a WAV export of the session compared with the one made before: 3 kHz
  -6.00 dB, 300 Hz 0.00; one `edit.undo` takes it all back), plus the app's own launch through
  `script.run`, (d) the formats (44.1 kHz / 16-bit mono, float, stereo L != R, stereo L == R),
  (e) a 601 s group refused with a message and no canvas, Cancel changing nothing, a SIGKILLed script
  taking its canvas with it, a missing file refused, (f) no window on the headless pid.
  Computing cost measured OUTSIDE the app on a synthetic 120 s stereo signal (white noise, one rectangle
  and one 400-point stroke): base image 0.7 s, veil 0.07 s, result 0.9 s.
  **NOT seen, NOT heard, NOT felt, and no path to it from here: every pixel and every second.**
  The window itself: the plot, the rulers and the readout, the zoom and the pan, the tool bar, the cursors
  over the plot, the trace of a gesture and its hand-over to the veil, the colours of the veil, the
  "computing" indicator, the Expert button, the window's own ⌘Z and the guards of the two monitors, and
  the context-menu entry itself (the script is seen as available by `script.list`, a click on it has
  never been made). THE EAR: A/B, Delta and the position kept across a swap have never been heard
  (a second `AVAudioEngine`, three player nodes; the plan's risk R4, an aligned swap that might click, is
  untested), nor whether the preview is fast enough to compare step by step. REAL MATERIAL: everything
  above ran on synthetic tones, never on a recorded sound; the 120 s warning, the rate-choice panel of a
  group with mixed rates, a MIDI object and a mixed-depth group have never been run through the app.
  The answers N1 to N3 of the plan stand at their defaults (a blocky veil at strong zoom, the old veil
  showing an undone op for the length of a recompute, traces disappearing once reflected).
  Cost to know: `install.sh` was run on this machine; it made the venv
  `~/Library/Application Support/Objekat/venvs/spectral-editor` and a symlink in
  `~/Library/Application Support/Objekat/Plugins/spectral-editor`.

  **Revision 3 (6 October 2026 asked, 7 October built, same branch, nothing pushed).** The user tried the
  first version and decided six things; `plan_spectral_editor.md` §9 is the authority. (1) ONE three-state
  switch Original / Résultat / Différence. (2) Two MODES, opt-in at `open` (`modes: true`): **Instant** (a
  gesture is a history step at once) and **Sélection** (gestures are DRAFTS building a weighted selection,
  intensity 0–100 %, that the hand tunes live — gain and the two feathers, never a history step — before
  **Appliquer** seals ONE step; Appliquer is not Valider). (3) **Dessiner / Effacer** in Sélection (⌘ held
  flips it, read at mouseDown and frozen for the gesture); a rectangle in Effacer clears what it encloses.
  (4) Right click (or ⌃-click) in the plot only moves the playhead; a left click there only draws; a left
  click in the time ruler still seeks. (5) No Hand tool (wheel = pan, ⇧-wheel = zoom, pinch, Fit). (6)
  Gomme / Eraser → **Pinceau / Brush / Pincel** everywhere; ONE shared gain, a pass deposits `quantity`
  (default 25 %) of it, so −12 dB × 25 % = −3 dB per pass, capped at the gain inside one stroke.
  **The split still holds**: the canvas owns modes, entries (`draft` | `step` with a snapshot of every hand
  value), polarity, commit and the shape of undo (⌘Z peels the pending gestures one by one, then whole
  steps; a step's selection does not come back) — in `Shared/ScriptCanvasHistory.swift`, pure, with its own
  standalone test; `mask.py` alone knows what a step MEANS (S ← min(1, S + q·D) / max(S, W) …, G = Σ gain·S,
  pro rata); the script draws two layers, the veil (committed steps only) and an amber `selection` layer
  (alpha 0.6·S), and a live tweak moves only the audio (and the selection layer for a feather).
  **The user's answers of 7 October**: switching Sélection → Instant with a selection pending, and Valider
  with one, show an alert **Appliquer / Ignorer / Annuler** on the window (Annuler stays) — this replaced the
  plan's default (switch disabled / included as heard); through the API the store still throws
  `invalid_state` on `mode` while pending, and the script writes what is heard. Q-C, Q-D, Q-E kept.
  **Traps.** (1) A `NSSegmentedControl` bound to a store value that REFUSES the change keeps showing the
  clicked segment: the window bumps a counter used as `.id` to rebuild it (mode switch, listen). (2) The
  ⌘ state for the Draw / Erase label is read from `.flagsChanged` in `ScriptCanvasPanel.sendEvent`, cleared on
  `resignKey` — and the plot reads `NSEvent.modifierFlags` itself at mouseDown, never that observable. (3) The
  step's feathers are the STEP's (`params`), not the rectangle's op, so a selection's edges can be retuned
  live; do not put them back in a tool's `params`. (4) `set_image` with the same world KEEPS the layers; a new
  world drops them — the script resends both layers after a base image change. (5) `Localizable.xcstrings`
  cannot get a new key from `xcstrings.py set` (it refuses unknown keys): edit the JSON with the same
  `sort_keys` dump (the file round-trips byte for byte).
  Verified with no screen, on this Mac: Python unit tests 184 (`run_tests.sh`, system numpy 1.26 AND the venv's
  2.5.3); `tools/test_script_canvas_geometry.swift` 125, `_image` 46, `_history` 78; a Debug build, no new warning
  attributed to a canvas file; `tools/scenario_spectral_editor.py` 294 assertions in seven sections (27 s):
  (b) updated to entries / modes / polarity / commit, (c) END TO END in Instant (rect −24 on the result and the
  veil; brush one pass −3, two steps −6, ONE out-and-back stroke −6; expert change; Validate −6.00 dB on a WAV
  export), (g) END TO END in Sélection (selection layer alpha 0.60, result −12 with `history.rev` UNCHANGED, the
  gain −6 then −12 and a feather tuned live, a brush pass at 50 % = −6 pro rata, an Erase pass back to 0, Apply =
  ONE step of 3 ops + the selection layer gone + the veil −12, a gain moved afterwards changes nothing, undo
  takes the whole step, Validate with a selection pending writes −12.00 dB); `scenario_breath_eval.py` b and c.
  **Live-tweak cost, measured through the real app on a 30 s stereo noise object** (gain moved while a
  selection is pending, change of `gain` to the new result path with `busy` off): 248–284 ms with a rectangle
  and a 500-point stroke, 273–322 ms with eight gestures (default 2048 / overlap 4). Plan §9's condition for
  `dsp.process_range` (R3-8, recompute only the frames the selection touches) is "> 300 ms": NOT met on the
  typical case, touched with eight gestures, so R3-8 was NOT built (overlap 8 costs about 1.6 ×; outside the app,
  a heavy selection without the compiled-primitive cache was 615 ms).
  **NOT seen, NOT heard, NOT felt (no screen capture permission here: `screencapture` returns the wallpaper
  only; the window was opened on a UI instance and driven through the API, and survived):** the mode and Draw /
  Erase switches and the Appliquer button (look, widths in three languages), the alert sheet on the panel
  (never shown: that it appears on a non-activating utility panel is unverified), the ⌘ flip label and the
  cursor (the circle with a minus; the cursor only refreshes on the next mouse move), right-click seek,
  the amber selection over magma, the white Erase traces and the dashed Erase rectangle, how fast a live tweak
  FEELS and whether a slider drag keeps up, and every sound (the Original / Résultat / Différence swap, still never
  heard since the first version).
  **Revision 4 (7 October 2026, same branch, nothing pushed), after the user tried it.** (1) NO MORE VEIL: after
  an Instant gesture, Apply, undo or redo the script recomputes the SPECTROGRAM from the result audio and sends it
  with `set_image {history_rev}` (new: the base image counts, with the layers, in `reflectedRev`, so the raw traces
  go); only the amber selection layer remains. `veil.py` became `selection.py`; the picture and the ear share ONE
  STFT pass (`Editor.committed_result`) when nothing is pending. Measured through the real app, 30 s stereo, Debug:
  about 410 ms from a gesture to a settled picture + audio (instant, undo, redo, Apply alike). (2) `set_audio
  {listen}` (new) so the script opens on Result. (3) A canvas with `remember` now remembers LIVE (values, mode,
  tool: `scriptPanel.<key>` + `scriptPanel.<key>.canvas`; Reset erases only the first). For tests the script reads
  `OBJEKAT_SPECTRAL_REMEMBER`, because one headless process serves every scenario section and the app remembers
  live. (4) "Fondu en temps" 0..1000 ms. (5) Renamed "Spectral editor", folder and id `spectral-editor` (own commit; no
  `scriptPanel.spectral-gain` entry existed on the machine, so no migration of the remember key). Authority: `plan_spectral_editor.md` §10.
  Verified: Python 178 (the veil tests left, `test_editor.py` came), Swift standalone 125 / 46 / 78 / 11
  (`test_script_canvas_memory.swift`), scenario 320 assertions.
  **NOT seen / heard:** the picture refreshing under the hand (flash? how it feels at 30 s), the persisted tool and
  mode showing in the window, the 1 s feather slider's feel.
  **Revision 5 (7 October 2026, branch `feature/spectral-editor-r5`, nothing pushed).** (1) The in-progress Draw trace
  is YELLOW. (2) A LISTENING LEVEL −20…+20 dB (`input.monitor_db`, `transport.monitor_db`): an `AVAudioUnitEQ` gain in
  `ScriptCanvasAudition`, remembered in the PROJECT (`ProjectDocument.canvasSettings`, optional key, version stays 19), not in
  UserDefaults. (3) `set_image {slot}`: the picture follows the listening switch (Original / Difference / Result). (4) Overlap
  investigated, NO bug (`test_overlap.py`). Authority: `plan_spectral_editor.md` §11. **NOT seen / heard:** yellow over magma,
  the slider, the level while playing (the EQ wiring was only checked offline), persistence after a real save and reopen.
  **Revision 6 (7 October 2026, branch `feature/spectral-editor-r6`, nothing pushed, not merged).** (1) DISPLAY RANGE:
  `db_floor` (−120…−20, −100) / `db_ceiling` (−60…0, 0), `advanced` controls IN THE SCRIPT (`image.build_db` + `quantize`;
  the Editor keeps the dB of the three pictures and `recolour()` re-sends them with the same slot / history rev, no transform;
  the file's v0/v255 carry the range). `advanced` on purpose: (2) restores only non-advanced, non-tool hand values.
  (2) In Selection mode (canvas with `modes`) an undo of an applied step REVEALS it: `ScriptCanvasHistory.undoRevealing`,
  one draft per op, gain and feathers back in the controls; redo right after restores the same step, anything else forgets
  it; Instant unchanged. It depends on the mode AT UNDO TIME (a step made in Instant reveals too). (3) `CanvasOp.slot` (the
  audio slot heard when drawn, recorded only; `op.slot` in the JSON) and `mask.py`: a `delta` op acts on the Difference,
  `G' = 1 − (1 − G)·g` (`linear_gain_grid`), step target = its first op's, difference boost floored at −300 dB. Authority:
  `plan_spectral_editor.md` §12. Verified: Python 224 (system AND venv), Swift standalone 128 / 46 / 106 / 27, scenario 418
  assertions in ten sections (35 s; (b) and (g) changed for the reveal, (i) and (j) new), `xcstrings.py check` / `orphans`
  clean (the script's strings are in-script `tr()`, no app key added), Debug build with no new warning. **NOT seen /
  heard:** the display-range controls in the Expert section and how fast a drag recolours at 30 s stereo, the amber
  selection reappearing under ⌘Z in the window (and the controls jumping), the Difference gestures by ear.
  **Revision 6b (7 October 2026, same branch, nothing pushed).** The gain is a row of buttons −60 / −24 / −12 / −6 / −3 / +3 dB
  (default −12), no longer a slider. GENERIC app side: a `number` control may declare `presets` (a segmented row; every value that
  comes in — hand, `input`, `update`, remembered, restored by the undo that reveals — is snapped to the nearest preset, tie → first
  listed; the value stays a plain number: `ScriptControlPresets.swift`, `ScriptControls.fit`, `ScriptPanelMemory.applicable`,
  `ScriptControlsForm`); the script only declares it (`decide.GAIN_PRESETS`). An old remembered −7 comes back −6; an older step
  keeps its exact gain in its own math. Authority: `plan_spectral_editor.md` §12.5. **NOT seen:** the row of buttons in the window
  (width in the 300 pt sidebar, the selected look), the click heard live in Selection.

- **Sends on the audio bridge — INC 1 of the sends rework** (9 October 2026, branch
  `feature/sends-inc1-scope`, **MERGED into `main` and pushed on 11 October 2026 (merge `036c06a2`)**, engine patch `0039` on the fork branch
  `objekat-sends-0039`). A send is no longer an `ObjAuxSendPlugin` read through a delay line: it is a ROUTE of the audio
  bridge (`ObjBridgeSendPlugin` at the end of the sender's chain, tap in COPY mode, level applied once per block on the
  copy, read by `ObjAuxReturnNode` through the same `BridgeReader`s as a sidechain). The legacy path survives ONLY behind
  `OBJ_SENDS_LEGACY=1` (read once), as the null-test oracle; it goes away in INC 2. Rule of the scope, in
  `Shared/BridgeScope.swift` (`hostNotAux`, `stemSource`, `outOfStem`, `ancestorSource`, `cycle`): any aux of the sender's
  stem or of the Main, at any depth; sibling stems do not see each other; one send per (object, aux); a send that the
  rule refuses STAYS in the model (status `refused`, reason shown, silent) and sounds again when the situation allows
  it; sends once silent for scope in an old project are left to sound; orphan sends are purged with their automation at
  one undo point. A group's mute cuts its children's sends to an aux outside the group (`sendIsGated`); the group's
  fader, FX and fades do not act on it. A new send starts at −inf. Session format **21**. UI: the Aux tool, the signal
  view's sends zone and the multi-selection inspector show all reachable auxes (order: same group, rest of the stem,
  the Main), inactive rows greyed with the reason, wires drawn to the visible group when the aux is in a closed group.
  API: `send.list` (`status`, `refusal`, `reachable_auxes`), `send.candidates`, `send.remove`, `debug.bridge_report`
  (`sends_path`, `send_routes`, `send_refused`). Authority: `docs/plan_sends_rework.md` (decisions, journal, numbers).
  **Measured (Debug, headless, WITH audio):** `scenario_bridge_sends.py` sections A to T 223 / 0; Q8 (level automated)
  was −6 dB under its curve with a ±1.5 dB wobble on `main`, now 0.00 dB (flat) and within 0.19 dB (ramp, lag 45 ms);
  legacy-vs-bridge null test 0.00 LSB on the six in-scope cases; 200 send readers, one build pass; a stem change costs
  one rebuild. **NOT heard / seen:** the wires and the greyed rows on screen, the group mute by ear, the Q8 automation
  curve by ear (procedure in `plan_sends_rework.md` C.5).

- **A positionable send, and the send card — INC 2 of the sends rework** (9-10 October 2026, branch
  `feature/sends-inc2-position`, stacked on `feature/sends-inc1-scope`, **MERGED into `main` and pushed on 11 October 2026 (merge `036c06a2`), no engine
  patch**: `0039` stays the last one, the next free number is `0040`). A send taps its sender at `input`, in the
  `chain` (between two plugins of the trunk), `pre_fader` or `post_fader` (default). Session format **22**. The
  pre-bridge send path (`ObjAuxSendPlugin`, `OBJ_SENDS_LEGACY`) is DELETED. Authority: `docs/plan_sends_rework.md`
  D.1 (design, steps 2.0-2.12, journal with every deviation); decisions: `architecture_decisions.md`; API:
  `command_api.md` (`send.create`, `send.set_position`, `send.retarget`, `consolidate.make` `mid_chain_sends`).
  **Permanent point: the trunk position is a MARKER, not a plugin.** `SendMarker {auxID}` is a third container kind of
  `ObjectPlugin` (`isContainer`, no child series, no plugin identity, top level only); it is NOT an engine plugin.
  Any hand-rolled walk of a chain (`if rack ... else if fxBlock ... else LEAF`) that rebuilds an `ObjectPlugin`
  field by field MUST keep or deliberately drop the marker with its send, or the marker comes back as an EMPTY plugin
  (`debug.send_marker_audit` reports it as `phantom`). The engine places each send in ONE function
  (`applySendPositionsForKey:`). `chain(i)` counts top-level NON-marker entries. A send before the fader follows the
  sender's window and fades (envelope on the node's COPY of the signal) but not its volume or pan; a sender silenced by
  mute, solo or a stem mute feeds no aux wherever it taps (Q-U12). Consolidating asks about the sends that tap
  `input` or inside the chain (fold to post-fader / delete / cancel; `mid_chain_sends` on the API, default refuse);
  a `pre_fader` send makes it REFUSE outright instead, "for the moment" (alert with one OK; API `invalid_state`
  `pre_fader_send`, whatever `mid_chain_sends` is; wins over the question; decided 10 October 2026).
  The engine plugin list holds 20 entries: 16 user plugins without a send, 15 with one (`chainFull` refusal, no more
  silent absence). UI: every outgoing send is a card in a column beside the trunk of the signal view (drag to move,
  "Send to..." menu, "+" in the post-fader slot, "Change target...", timeline "choose an object" mode = `RoutePick`).
  **Measured (Debug, headless, WITH audio):** `scenario_bridge_sends.py` sections Q2 R2 V2 K2 S2 T2 U2 W2 (212 checks)
  X2 Y2 RT2 (42) on top of A to T; position proof: the wet equals the sum of the gains upstream of the tap; undo / redo
  of a move patched in place (0 rebuilt, 1 patched); a post-fader send's export equals INC 1's bit for bit. Pure tests:
  `test_send_position` 83, `test_send_bake_policy`, `test_synoptic_send_cards` 71, `test_send_drop` 21,
  `test_send_target_menu` 14. **Final gate, 10 October 2026:** `scenario_bridge_sends.py` 881 OK / 0 FAILED (all sections, with the
  save / reopen section Z2 and the format-21 / broken-marker file section PF), two mutants caught (no-op
  `applySendPositionsForKey:` -> 40 failures in Q2 R2 V2; `setEnvelopeSource` never called -> 6 in S2), every other
  scenario of the plan's list green, a clean Debug build with no new warning. Note: the machine's output device may run at
  96 kHz, the live graph follows it (ages in samples double), the exports stay 48 kHz. **NOT seen, NOT heard:** the cards, the drag, the insertion bands, the menus and the
  cursors on screen; the 50 ms gate ramp of a muted sender by ear; the pre-fader wet by ear. **Settled "for the moment"
  (10 October 2026):** a pre-fader send's wet changed at consolidate by the clip's fader (-21 to -41 dB with a -20 dB
  fader), the plan said it would not; consolidating an object that carries a pre-fader send is now refused (cause of
  the gap not investigated).

- **The signal view rework: gain stages, the object frame, the "+" gestures, sends below** (12-13 October
  2026, branch `feat/synoptic-rework`, MERGED into `main` and pushed on 13 October 2026; engine patch
  **`0041`** on the fork branch `objekat-gainstage-0041`, `8f3e51a6beb`, published on the fork the same day,
  `objekat-patches-3.5` fast-forwarded onto it; the next free number is `0042`). Authority: `docs/plan_synoptic_rework.md` (the user's
  requests 1–12, decisions D1–D8, lots L0 → L8, journal H with every measurement); the decision in
  `architecture_decisions.md` ("The signal view rework").
  **Session format 25: the trims and the FX link's output section are GONE**, model and engine. An old file's
  non-neutral trim (or one with a curve) becomes a GAIN STAGE at the head / the tail of the chain, an FX
  output a "gain · pan" stage at the end of the bin (one mirrored instance per attached member), at load, by
  ONE pure function (`LegacyGainMigration`), the load staying clean. A gain stage (`ObjGainStagePlugin`, two
  faces) is an ORDINARY plugin leaf — every walker carries it — with no bypass, no editor, never in the
  browser, the hand clamped to ±20 dB. The send anchors `input` / `pre_fader` are the user segment's bounds
  now. Proven by a null test against the format-24 build (`scenario_gain_migration.py`, every section 0 LSB,
  needs `--base-app`).
  **The view**: the object drawn in a frame of its colour, clip on top and mixer at the bottom straddling it;
  a "+" that shows on hover, and dragged — right = a gain stage, further = gain · pan · mute, right-down = a
  parallel branch, right-up = a send from there (`SynopticPlusGesture`, pure); the clip's options folded by
  default (a pill says when a hidden one is not neutral), an FX link foldable by double click; sends below
  the stems, their wire leaving the trunk by the LEFT (`SendWire`, pure; a handle beside the "+" moves the
  send); a send's plugins drawn as chain cards; the diagnostic gone. **An FX link takes its object's name**
  and follows its renaming until renamed by hand (`user_named`, `name_source`); ⌘R renames the bin when the
  signal view holds the keyboard and its selection designates ONE bin (a header click selects the block).
  **A trap worth keeping**: removing the first `ObjGain` of a MONO chain doubled it (+6.02 dB) —
  `ChannelRemappingNode`'s explicit mapping ADDED into a destination that, in a linear chain, is its own
  input. That is patch `0041`; it was invisible while a trim sat in front.
  Verified with no screen (L8, 13 October): Debug build, no new warning; the pure tests (12 suites, 14 s in
  parallel) and the headless D.3 suite in ~3 min 30 s of execution — `scenario_gain_stage` 42/0,
  `scenario_gain_migration` 80/0, `scenario_fxlink` 188/0, `scenario_plugin_selection` 64, `smoke.jsonl`
  15/15, `scenario_send_plugins_reopen` 53/0; no window on the headless pids checked; i18n clean.
  **Not seen, not heard, not felt — none of it**: every pixel of the view (plan D.4 is the list), the four
  drag gestures and their thresholds under a hand, and BY EAR an old project with trims and FX outputs
  opened in the new build (the null test proves the export, not the live graph).

- **The plugin editor's expert functions: presets, gain reduction, trims, gain match** (19-20 October 2026; **the gain-reduction meter was REMOVED on 21 October 2026** — API `plugin.gain_reduction` / `plugin.choose_gain_reduction`, `GainReductionReading`, engine `pluginMeterParameters:` gone; the rest holds,
  branch `feat/plugin-expert`, NOT merged, nothing pushed; engine patch **`0045`** on the local engine branch
  `objekat-probe-0045`, `8a8b5b453c0`, published on the fork since). The decisions:
  `architecture_decisions.md` ("The plugin editor's expert functions"); the API: `command_api.md`.
  **Presets** in the editor's title bar: OBJEKAT's own, per plugin TYPE, one global library (temporary under
  `--no-recent`), factory programs read-only beside them, a type's default laid on a FRESH insertion only, a
  load propagated to the actively linked instances (`preset.*`). **A bar at the bottom of every editor**
  (`Inspector/PluginExpertBar.swift`, under the Sidechain strip): the GAIN REDUCTION the plugin PUBLISHES (a
  read-only parameter chosen by name, remembered per type; dB parsed from the plugin's text), the TRIMS (input
  before the plugin, output after it, ±24 dB, moved by ONE coupled drag: +n in / −n out, double click = 0), and
  the GAIN MATCH (one click while playing: the output trim that makes the K-weighted output as loud as the
  input over the last 5 s played). A card whose trims are not neutral carries a small badge.
  **Session format 29** (`ObjectPlugin.inputTrimDb` / `outputTrimDb`, absent when 0 — written as 27 on its branch,
  renumbered 29 at the merge because `main` had reached 28 with the mono fold). **PERMANENT POINT**: a walker that rebuilds an `ObjectPlugin` field by field must carry the trims
  (`withTrims(of:)`), as it carries the sidechain and the link.
  The probe (`OBJPluginProbe.h`): patch `0045` calls it only while the plugin really processes, so a BYPASS
  bypasses the trims; one `OBJProbeState` per plugin KEY survives an instance rebuilt; a render clone gets a
  probe on a COPY of the gains, found by `EditItemID`; the measurement only while the bar is shown, never in an
  offline render.
  Verified with no screen: Debug build; `tools/test_gain_reduction_reading.swift` 27; the new
  `tools/scenario_plugin_expert.py` 35/35 against an instance WITH audio (trims heard to 0.05 dB live and on a
  copy, bypass, ±24, undo patched, link both ways, duplicate, save / reopen in format 29, gain match refused
  stopped and bringing the export back to the dry level within 0.5 dB); the non-regression suites (see the
  branch's commit). **Not seen, not heard, not felt**: the bar itself, the GR meter on a real compressor, the
  coupled drag and its detents, the badge on the card, the preset menu in the title bar, and the gain match by
  ear on real material.

- **The modifiers rework, and the single-instance manual link is gone** (22 October 2026, branch
  `feat/modifiers-rework`, MERGED into `main` on 22 October 2026 (merge `7babc9df`), nothing pushed, no engine patch). The user's
  validated plan (`plan_modifiers_rework.md`): ONE meaning per modifier. **⇧ = fine adjustment of every
  value**, a tenth of the travel (`Shared/FineAdjust.swift`, `factor = 0.1`), read CONTINUOUSLY and
  RE-ANCHORED when ⇧ flips mid-gesture (the effective travel earned so far is banked, the origin of the raw
  travel is reset, so the value is continuous at the switch and only the slope changes); the boxes
  (`DragValueBox`), the Volume / Pan / Send tools and their wheels, the pencil and the points of an
  automation band, the plugin trims, the piano-roll velocity (⌘⇧). A box of whole semitones has no fine
  mode (`allowsFine: false`); a pan drag keeps its detent on the tenth and ⇧ lifts it to the percent.
  **⌘ = the other side**: grid snap inversion on a drag, ZOOM on the wheel (`cmdZoomLock`), the BIG step on
  an arrow (box ×10, but a level in dB takes ±3 and a pan ±0.5, boxes and tools alike — `FineAdjust.dbBigStep` / `panBigStep`; BPM ±10) and the piano-roll octave (⌘↑/↓; ⇧↑/↓ on notes is a
  semitone). **⌥** takes what ⇧ used to carry in the transport: ⌥space = pause / resume, ⌥R / ⌥T = vertical
  zoom. In a plugin drop ⌘ does NOTHING and ⌥ copies; in a file drop the end-to-end layout is ⌥. ⌃ is no
  longer excluded from the digits (stems) and the F key. **Arrows**: Volume ↑ ±1 dB / ⇧ ±0.5 / ⌘ ±3, Pan
  ↑ ±0.1 / ⇧ ±0.01 / ⌘ ±0.5; `stepTimeSelectionLanes` / `stepCaretLane` still ignore ⌘.
  **The ⌘-link of ONE plugin to instances on other objects no longer exists** (gesture, `plugin.link` /
  `unlink`, drop outcome, badge, overlays). The FX link (a bin several objects share) is the only way left of
  sharing parameters. What stays: `linkGroupID` / `detachedLinkGroupID` as FIELDS, the engine mirror
  (`OBJParamMirror`, `rewireLinkGroups`) — a bin's instance names its definition plugin through them. The
  discriminant of a manual link is WHERE the field sits: on a plugin outside every `fxBlock` (or on an
  instrument) = manual link. **Session format 32**: `LegacyManualLinkMigration` (pure, presence-driven,
  idempotent, load stays clean) clears both fields of every such plugin at load, on the three roots and on
  the stems, consolidated sidecars included; the plugin stays with its settings and plays on its own.
  `tools/test_manual_link_migration.swift` and `tools/test_fine_adjust.swift` assert the two halves.
  **The volume is kept to a TENTH of a dB** (a follow-up of the same day; it was whole dB, which swallowed
  every ⇧ step): `EditViewModel.roundedVolume` is the one rounding (`updateVolume`, `adjustVolumeDB`), the
  model stores the Float as is, so NO format change and no engine change (a file written with whole dB reads
  the same). The bare drag of the Volume tool still moves in whole dB (it rounds the TRAVEL), ⇧ moves in
  tenths; the labels show the tenth only when there is one (`abs(v - v.rounded()) >= 0.05`). ⌘↑/↓ = ±3 dB
  (±10 was refused by the user as too easy to confuse). `object.set_gain` keeps its value to the tenth.
  **The automation band follows ⇧ too**: the grips of the transform box are RE-ANCHORED when ⇧ flips
  (`AutomationTransform.FineTravel`, two `FineAdjust` fed with `k - 1` or the time shift; the scale is bounded
  at 0 again, banking can otherwise mirror the curve), and ⇧ is the fine mode of the three wheels: the line
  by value (`AutomationLineWheel.effectiveSteps`, a Double), the ⌥ curvature (⌥⇧ = fine) and the pencil's
  writing wheel. A mouse's ⇧ + wheel arrives as `scrollingDeltaX` with a zero Y: `automationWheelDeltas`
  reads it as the vertical one over an editable line or curve, so the timeline does not scroll sideways.
  **Three chords on held keys** (`TimelineKeyHandler`, the state is `SoloChordState`, synchronous, cleared on
  keyUp and when the app resigns): **F held + Esc** hides / shows EVERY plugin editor window, native and
  built-in (`EditViewModel.togglePluginEditorsVisibility`, engine `hideVisiblePluginEditors` /
  `showPluginEditors`; a toggle read off what is on screen, the editors stay OPEN, the keyboard focus is not
  taken); **a stem digit N held + S** toggles stem N's solo and arms NOTHING else (no `beginHeldSolo`; S
  first then the digit is the older chord and is unchanged); **S held + Esc** = `clearAllSolo` only (like
  S + ⌫). The three come FIRST in the Escape case, ahead of "choose object" and of the cancellation of a
  consolidated edit (which rolls back): holding a key is an explicit combination, the other branches answer a
  bare Esc by what the app is in the middle of, and a destructive rollback must not hide behind a solo chord.
  Esc alone is unchanged. Cheat sheet: the F tool lists ⎋, the stem HUD ends with "· S = solo".
  **Not seen, not felt**: the feel of the re-anchoring under a hand (a flip of ⇧ in the middle of a drag, on a
  volume drag a whole-dB step comes back at the release of ⇧: a jump of up to 0.5 dB), ⇧ + mouse-wheel
  arriving as a sideways delta (the SIGN of `scrollingDeltaX` is assumed to match), the labels that still
  round (the pan label whole percent: a fine step is invisible in the display; the inspector's dB box shows
  tenths only when there is one), F + Esc itself (no command opens or reads a plugin editor, so only its
  negative half is asserted: Esc does nothing else), the cheat sheet rows, and the three languages of the
  changed texts.

- **Audio recording on armed groups** (29 October 2026, branch `feat/audio-recording`, NOT on `main`;
  increments 5 and 6 of `docs/plan_enregistrement_audio.md`, after the inputs, the pairs and the zones).
  The transport's record button (and `rec.start` / `rec.stop`, shortcut **⌘⇧R** since batch 2 (⌘⌥R removed) — tested BEFORE
  the ⌘-only branch, ⌘R stays "rename") records the inputs of the ARMED groups on hidden per-input tracks
  through Tracktion's own transport, which compensates the card's and the graph's latency: stopped, play and
  record from the caret; playing, a punch-in at the position (the graph is pre-warmed at arm time, so the
  press rebuilds nothing). ONE 32-bit float WAV per input and per take, at the card's rate, in
  `<project>/samples/rec/` (`Name YYYY-MM-DD HH-MM-SS.wav`, " (2)" for same-name inputs), shared by every
  group armed on that input (`RecordFileNaming`, pure). At the stop each group gets a TAKE: a child with
  HANDLES (cropped to the group's window, `sourceOffset` into the file), on the lane ABOVE the previous takes (newest on top since batch 2, the older ones shifted down one lane),
  the unmuted previous ones that cross the window MUTED whole (since lot T at the START, see below), all in ONE undo (`RecordTakePlanner`, pure). A
  take that does not cross the window is still created over the whole capture (grey zone) and mutes nothing.
  Guards: unsaved project (record refused), tab switch / `tab.new` / `project.new` refused while recording
  (`tabSwitchBlocker`, `Quiescence`), **the stereo pairing refused while recording** (`input.pair|unpair|set_pairs`
  → `invalid_state`, the Inputs tab's *Link as stereo* / *Remove the pair* greyed; `EditViewModel.inputPairsLocked`,
  checked in the three doors; changing the pairs re-describes the engine's devices, which stopped the take and lost
  it), a card change during the recording (`OBJDeviceChangeWatcher`) and the
  application quitting END it cleanly with the files kept and the takes in the project; a disk full relies
  on Tracktion's own check (not testable here).
  **Lot T (29 October 2026, branch `feat/rec-lotT`)**: (1) the **previous takes are muted when the recording
  STARTS**, not at the stop (`beginRecording(startTime:)` pushes the undo point BEFORE the first change, mutes
  through `setMuted` = model + `pushMix`, THEN starts the engine, so they are silent from the first instant;
  `RecordTakePlanner.mutesAtStart`: same takes as the stop's rule, none when the press is already past the
  window's end). `completeRecording` adds the takes to that same point — ONE ⌘Z — and `plan(mutedAtStart:)`
  reads the children as they were before the early mute; a capture that does not cross the window comes back
  with `unmuteIDs` (the early mutes given back); an engine refusal at the start or a recording that gives
  no take gives the mutes back and drops the point when nothing else was pushed on top. (2) **The take in
  progress IS drawn**: a translucent red block (`RecordingProgressOverlay`, its own view like `PlayheadLine`,
  mounted only while recording, reading the playhead through a closure) on the LANE WHERE THE TAKE WILL LAND
  (the zone's own row when the group is closed), bounded to the group's window, growing from the press to the
  playhead; pure `RecordProgress` (`span`, `displayLane`), `EditViewModel.recordingStartTime`,
  `recordProgressBlocks(head:)`; `rec.status` exposes `recording_start` and `progress`. (3) **Dragging several
  inputs**: select N rows in the Inputs tab and drag one — `InputDragSession` carries `[InputRef]` (the old
  one-input payload is still read); `RecordZonePlanner.planMany` takes one lane per input DOWNWARDS in channel
  order, EACH with its own end (40 % of the view or the next object), EXCEPT on a time selection: ALL the lanes take its
  in/out (those outside the selection's lanes too — same length for all), and only a lane whose object starts before
  the selection's end stops at that object (an object covering the selection's start refuses the lot), a GLOBAL refusal if one lane is refused (all ghosts red), a lane holding a group = the input
  assigned to it; `dropRecordInputs` = ONE undo, the zones selected; `rec.drop` accepts `inputs: [{first,count}]`.
  (4) The hand cursor over a live [ o ] (Selection tool), and all the armed zones' blinks start from a common
  origin (`blinkEpoch`, synchronised).
  **Batch 2 (30 October 2026, lots A/B/C merged on `feat/audio-recording`)**. (A) **Take mode per zone**
  (session format 34): `SoundObject.recordTakeMode: RecordTakeMode?` (nil = `mute`, written only for `add`);
  `mute` mutes the audible previous takes at the press as before, `add` mutes nothing (the old takes stay
  heard). In both modes the NEW take lands on the TOP lane of the zone (min of the children's lanes) and every
  existing child moves down one lane (`RecordTakePlanner.Plan.shiftIDs`), at the stop; the red block is drawn
  on that top lane (it overlaps the previous take until the stop); ONE ⌘Z undoes mutes, shift and take. Takes
  saved in the old order are not reordered. `rec.set_take_mode {group|groups, mode}` (accepted while
  recording, counts from the next take: a zone freezes its mode at the press), `rec.status.zones[].take_mode`.
  `rec.assign`/`assignRecordInput` → `invalid_state` while recording (`rec.drop` is not guarded). **Synoptic
  « Entrée » block** above the object, outside its frame, for every recordable zone (counterpart of the Stems
  block): a menu in two sections (mono / stereo inputs, « Aucune » last), the cable has 1 or 2 wires after the
  input (`WireSource.recordInput`, no channel-count choice), an absent input = greyed block « absente », locked
  while recording; under it the take-mode menu, applied to the whole selection when the displayed object is in
  it. (B) **Inputs tab**: sections « Entrées mono » then « Entrées stéréo » (empty one hidden); selection =
  pure `Shared/ListClickSelection` (bare click, ⌘ toggle, ⇧ range from the selection's ENDS, ⌘A, ↑/↓, ⇧↑/⇧↓
  grow only, click in the void clears; since batch 3 the name has no gesture, ⌘R renames), keys via `KeyboardClaim`
  claimant `.inputs` (↑/↓ only; ⌘A through `KeyboardClaim.shared.performSelectAll()` at the head of
  `performSelectAllShortcut`); the level dot is replaced by `Shared/VULevelBar` (extracted from
  `SynopticCardVULine`, unchanged there), one bar for a mono, two thin L/R bars (per-channel
  `audioInputPeaksDb`) for a pair, on `VUScale`; the listening-gain box sits RIGHT of the speaker. (C) A zone
  is born WITHOUT a label: its default name is its input's (`EditViewModel.displayName(of:)`, follows the
  input's rename); only a typed name is a group name, and the TIMELINE then writes « [mic] Input → [folder]
  Name » (Canvas and rich view, hidden while renaming; pure `RecordZoneName.prefix(label:inputName:)`, a label
  equal to the input's name = default, for old projects; `rec.status.zones[].input_prefix`). Known gaps: a
  parent group's composed name and the sound list's text filter still read the raw name. Clicking the [ o ] of
  a SELECTED zone arms/disarms the whole selection (`armTargets(clicked:)`, the zones without a present input
  ignored silently; outside the selection = that zone alone); `rec.arm {groups:[…]}` answers `ignored`. The
  unused-files cleanup includes `samples/rec/` (`ProjectFileUsage.Kind.recording`, label « Enregistrements »;
  muted takes count as used; cleanup and FLAC conversion `busy` while recording). Shortcut ⌘⇧R.
  Verified with no screen: Debug build of the merge; planner 52, list selection 43, zone name 8, file usage
  111, cross-project 76, object frame 550; `scenario_record` 276 (lot A), `scenario_record_zones` 85,
  `scenario_disk_cleanup` (section F), `scenario_inputs` 52 (lot B). Not seen on screen.
  **Batch 3 / rec3-ui (30 October 2026)**. (1) Stereo above mono everywhere: the Inputs tab lists « Entrées
  stéréo » BEFORE « Entrées mono » (`orderedRows = stereoRows + monoRows`), the synoptic Entrée menu too (« Aucune »
  last); `input.list` already returned pairs first; a multi-row drag keeps CHANNEL order. (2) ⌘R renames, a click no
  longer does (Inputs names, stem names in the stem popover), routed by the pure `Shared/RenameShortcutRoute`
  (`tools/test_rename_shortcut_route.swift`): FX link bin (with a stem popover open, only if the selection's host is
  that stem) → the stem whose popover is open (`EditViewModel.openStemPopoverID`, `renamingStemID`, Main = nothing) →
  `KeyboardClaim.owner == .inputs` with exactly ONE selected row (none/several = nothing, no fallback on the timeline
  object) → the one selected object → the one selected annotation. The Inputs selection lives in the model
  (`selectedRecordInputs`, purged after pair/unpair/set_pairs, emptied at tab switch / `tab.new` / `project.new`);
  `input.select {inputs}` / `input.selection`; `debug.rename_shortcut {claim:"inputs", stem_popover}`. (3) Rows like
  the object list (`Inputs/InputRowStyle`): divider under each row, padding 8×6, min height 34, name 11 pt, selection
  accent 12 %; the meter on a second line under the name, 40 % of the panel's width. Verified with no screen:
  `test_rename_shortcut_route` 25, `test_list_click_selection` 43, `scenario_inputs` new section, `scenario_fxlink` 187.
  **The calibration is to the SAMPLE (engine patch `0047`, 2026-10-29)**: an impulse played at 1.000 s
  through a loopback is recorded at 1.000 s, error 0 (the scenarios accept +-1), at every buffer size
  (64 / 128 / 256 / 512 / 1024), started cold (seek 0 + `rec.start`) or punched in during playback,
  on the virtual card (loopback) AND on a real CoreAudio loop (BlackHole 16ch, `tools/calib_record_device.py`).
  Before it, the error was a whole number of BLOCKS, varying from take to take (0, +-1, +-2 blocks). Three
  causes, all closed: (D1) the engine converted the input block's stream time through a reference that had
  not advanced yet (`DeviceManager` hands the inputs over BEFORE `fillNextNodeBlock`), so every block landed
  one block too early — `0047` asks the context for the edit time of the block about to be rendered
  (`EditPlaybackContext::getUnloopedEditTimeOfNextBlock`); (D2) a start race: `performRecord` posts the
  position then the play, the play is consumed before the inputs but the position only in `process()`, so
  the first block was mapped with a stale play head — the block is now skipped for a context that has not
  started while `hasPendingImmediatePositionChange()` (seen at bs 512 / 1024 started cold: every take on the virtual card, 2 of 6 and 6 of 6 on BlackHole); (D3)
  the negative-adjustment branch (first block later than the compensation, frequent at bs 64 where the
  press lands 3-5 blocks into the stream) wrote the silence and LOST the block — it now adds it. And (D4)
  the virtual card announced `inlat`/`outlat` WITHOUT the buffers while JUCE CoreAudio includes them
  (`deviceLatency + safetyOffset + framesInBuffer + streamLatency`): it now announces `inlat + bs` /
  `outlat + bs` (`audio.virtual.status.announced_*_latency`, sum = `loopback_delay`). The patch is in
  `engine-patches/3.5/0047-*.patch`, branch `objekat-record-0047`, published on the
  fork since (`0048` followed it, see below). Not touched: MIDI, retrospective recording, resync, export.
  Residual (not a defect): on a card whose latency is ~0, the block skipped by the D2 guard is real audio
  replaced by silence at the very start of a take — no real card has that latency.
  A trap found measuring: a record pressed within ~250 ms of a change of DECLARED latency (an FX with latency
  added) compensates the OLD one for that take, the PDC resync (`checkLatencyAndRebuild`) running on a tick.
  Verified with no screen: Debug build, 0 new warning; `test_record_take_planner.swift` 28 and
  `test_record_file_naming.swift` 14; `tools/scenario_record.py` 77 assertions on `--virtual-audio` (file, WAV
  header, content, handles and the edge pulled, two zones one file, " (2)", mute and lane order, one undo,
  outside-window take, pairs 1-2 / 2-3 identical on the shared channel, punch-in without rebuild, refusals,
  calibration, buffer-size change during a recording); non-regression suites green; Settings.xml byte-identical.
  Commands: `rec.start`, `rec.stop`; `rec.status` gains `recording` and `last_takes`.
  **Not seen, not heard**: the record button (red, turning into a stop), the ⌘⇧R shortcut (no key event
  can be sent headless), the takes on screen (handles, grey zone, muted ones), the file really heard back, a
  real card (latency of a real interface, a device unplugged mid-recording), a disk really full.
  **A take no longer cuts itself when the main thread is late (engine patch `0048`, 2026-10-30, branch `feat/rec3-bugfix`)**.
  Symptom: "sometimes the record stops after one block" — a file of exactly 512 samples (11.6 ms at 44.1 kHz) while
  the transport went on; 10 takes of 19 on BlackHole 16ch, Debug build from Xcode. Cause (H1, confirmed by the BWAV
  time references of the real files: the short takes had tref = the press, the "good" ones press + 1..4 blocks): pressing
  record does `setRecordingEnabled(target, true)` and `transport.record()` in the SAME main-thread turn; the arm
  schedules `InputDeviceInstance::updateRecordingStatus` on an async update, which runs one turn later, finds the
  destination ALREADY recording, stops it (`prepareToStopRecording` + `stopRecording`) and relaunches it only if that
  stop produced no clip. A main thread late by more than ~10 ms of written audio (Debug build, SwiftUI redrawing at the
  press) meant a clip existed, nothing restarted, and the input stopped recording under a running transport; a main
  thread prompt enough gave a RESTARTED take, with 1-4 blocks lost at its head. Headless the main thread is free, so
  the calibration had only ever measured the restarted take. `0048` (`objekat-record-0048`, published on the fork since,
  on top of `0047`) makes `updateRecordingStatus` skip a destination that is armed AND already recording
  (`isRecordingEnabled(id) && isRecording(id)`); disarming is unchanged. Companion fixes: (H2) `OBJDeviceChangeWatcher`
  used to end the take at EVERY `juce::AudioDeviceManager` broadcast (CoreAudio device list, MIDI list, a start/stop of
  the same device); it now compares the card with the one at the press (type, name, rate, buffer, active input AND output
  channels, `objRecordCardSignature`) and ends the take only when it differs; (H3) `EditViewModel.seekEngineUnlessRecording`
  — no timeline / sound-list click moves the ENGINE's playhead during a take (Tracktion ends a take on any position
  change; the caret alone moves), the deliberate gestures (`transport.seek`, ⌥-click in the ruler, return to zero) still
  end it; (H4) the workgroup rebind (which destroys the `InputDeviceInstance`s) now runs BEFORE they are collected in
  `startRecordingInputs`. Permanent trace, quiet: `[REC] +ms` lines (ms since the press) for the press, `aboutToStart`,
  `aboutToStop`, `finished` (clip length, `transport.isRecording`), `stopped`, a `seekTo` during a take and the watcher's
  decision (old / new card signature, "keep recording" / "STOP"). Test hooks: `rec.start {debug_stall_ms}` (usleep on the
  main thread right after the take started) and `audio.debug.broadcast_change` (a device-change broadcast that changes
  nothing; `--virtual-audio` only). Measured on the virtual card, 44.1 kHz bs 512, 2 s takes: before, a stall of 60 ms
  cold / 30 ms punched in cut the take to 31 / 20 ms (66-89 ms at 100, 217-240 ms at 250); after, every take lasts the
  recording (2.0 s + the stall) with ONE start, ONE stop and ONE `recordingFinished` per input. `tools/scenario_record.py`
  section R covers it (stall 0/15/30/60/100/250 x cold/punch-in x bs 512/64, bs 128/256/1024 at 0 and 100 ms, 10 quick
  2 s cycles in "mute" mode, a no-op broadcast during a take), and F / F2 are replayed with a 100 ms stall: error 0 samples
  at every buffer size. Note: the BWAV time reference equals the press exactly when cold; punched in it sits 0..~25 ms
  after it (the file is opened 5-15 ms after the press in a Debug build, often exactly one block), which is not a lost
  head — the single `aboutToStart` is the proof. The next free number is `0049`. Not seen: the real BlackHole loop (`tools/calib_record_device.py`), H3 on screen.
  ```
  **MIDI recording (rec3-midi, 2026-10-30, no engine patch).** A MIDI input is a recording source like a card input:
  the Inputs tab lists the MIDI inputs ABOVE the card's (also while the card inputs are closed), "All MIDI Ins"
  (`all_midi_in`) first, each row with a keys glyph and a velocity bar (`MidiInputsSection`, selection
  `selectedMidiInputs`, no rename in v1). A row is dragged like a card input (`InputDragSession.begin(sources:)`,
  payload key `midi`; a mixed drag takes one lane per source, MIDI first) onto the timeline to make a MIDI recording
  zone, or onto a group to give it the input. A zone has ONE source (`SoundObject.recordSource`: `.audio(InputRef)` or
  `.midi(MidiInputRef)`, computed over `recordInput` / `recordMidiInput`, session format 35); a MIDI input is found
  again by id, else by its unique name (`MidiInputResolver`), else "absent" (kept, cannot be armed). A MIDI zone's
  instrument is the GROUP's instrument (stored in `SoundObject.instruments`, JSON key `zoneInstruments` for groups),
  chosen on the synoptic's instrument card; a zone without instrument still records (muted take, discreet warning).
  **Since E4 (30 October 2026, format 36) arming no longer plays the instrument on a hidden track — see the paragraph
  "MIDI groups and input chains" below; the hidden-track playing, the temporary editor instance and the copy of the
  instrument into each take that this paragraph first described are gone.** Takes are `.midiClip` children with
  handles, newest on top, in mute/add mode like audio takes, one undo, and always EMPTY clips (played by the zone's
  instrument). Rules: sustain (CC
  64), other CC, pitch bend and pressures are kept beside the notes since 19 December 2026 (before: folded / ignored), no quantisation, a capture without note
  makes no take (an EMPTY take since 19 December 2026), a take outside the window is the whole capture (`MidiTakePlanner`, pure). Notes are timed against the
  sound HEARD (output latency compensated, MIDI rescan suspended during a take). Headless: `--virtual-midi` creates a virtual device; commands `input.list.midi_inputs`,
  `input.levels.midi_activity`, `midi.virtual.status`, `midi.virtual.send`; `rec.assign`/`rec.drop` accept `midi`,
  `rec.status` reports `zones[].source`/`midi_input`/`instrument` and `last_takes[].source`/`notes`. Tests:
  `tools/scenario_midi_record.py` (72 OK, the one failure being the Settings.xml check rewritten by a GUI instance
  running beside it), `tools/test_midi_take_planner.swift` 23, `tools/test_input_drag_payload.swift` 17. Measured on
  the virtual card: a recorded note sits -8.6 ms [-10.0; -5.9] from the heard attack. **Not seen, not played**:
  everything on screen, a real USB keyboard, a third-party AU/VST editor on a disarmed zone.
  **MIDI groups and input chains (30 October 2026, branch `main`, engine patch `0049` local, session format 36).**
  Plan and the step-by-step record with every divergence: `docs/plan_groupes_midi.md` (E0-E12); decisions in
  `architecture_decisions.md`; API in `command_api.md` ("Input chains", "Group instruments"). (1) **A group carries
  the instrument**; the notes of an EMPTY MIDI clip (no instrument of its own) rise to the first ancestor group that
  has one, else they are silent. One pure rule, `GroupInstrumentRule`, behind one door (`EditViewModel+GroupInstrument`:
  `refusesAdding`, `refusesInstrument`, `refusesAudioInput`...): below an instrument group no audio, no aux, no
  consolidated instance, no second instrument, no audio input; a refused gesture is refused WHOLE before its undo point
  (`invalid_state` + `details.reason`). No migration, no dormant instrument: no old project recorded MIDI. An empty
  clip is muted by the clip's NATIVE mute (`setMidiClipMuted`, driven by the effective silence of the clip and its
  groups up to the host) and its FX are compiled but DISABLED engine-side (`isChainPassive`, `engineEnabled(_:onHost:)`:
  every bypass path goes through it, or a click would wake a passive FX); consolidating an empty clip or a sub-group
  under a host is refused; `derivedCopy` has `instruments: []` by default, so every group copy site passes
  `copiedInstruments(of:)`. Patch `0049` fixes the sticky mute (`wasMute`), the held note at a window's end and the MIDI
  timestamps after sub-blocks; the next free patch number was `0050` (taken, see the loop recording entry: the next one is `0051`). (2) **An input carries a chain** (`InputChains`:
  FX for a card input, one instrument for a MIDI input; `ProjectDocument.inputChains`, OPTIONAL key of format 36, in
  the undo, parked with a tab; `EditViewModel+InputChains`). The chain colours what is HEARD: the recording is taken
  from the device before the hidden track, so it is identical with or without. The chain is addressed by a stable
  `hostID` like a stem's (`chainPlugins` / `updateChainPlugins` fall back on it, so `plugin.*`, `SynopticBoundView` and
  the editors work unchanged). **Lazy mounting is the rule that matters**: `syncInputChains()` (idempotent, the only
  decider) mounts a chain only while its input is HEARD, or it is open (`openInputHosts`: a popover, a script) or an
  editor is open on one of its plugins (`editorHeldInputHosts`, `holdInputHost(_:forEditorOf:)`, released by
  `editorDidClose(plugin:)`); unmounting captures the live states into the model first. Trap: the engine's Edit outlives
  the project, so `_monitoredMidiInputs` survives `project.new` — `setInputChains` (the load door, also called by a new
  project) switches every MIDI monitor off. Render clones are stripped of the hidden tracks
  (`stripHiddenTracksFromRenderCopy:`). UI (replaced by the strips of 3 November 2026, see below): `Inspector/Synoptic/PluginPickerSheet.swift` (picker extracted from the synoptic),
  greyed strips for absent inputs. (3) **A zone CREATED from an input inherits a COPY** (`inheritedChain(for:)`,
  `dropRecordSources` `.create`; `rec.drop` answers `inherited`); `.assign` never touches a zone. Tests:
  `tools/scenario_input_chains.py` (80: engine I1-I6, model M1-M6, inheritance H1-H6),
  `tools/test_input_chains_codable.swift` 12, `scenario_group_instrument_doors.py` 87, `scenario_group_ui.py` 17,
  `scenario_midi_mute.py`, `scenario_group_midi_proof.py` (P1-P13). The debug doors `debug.mount_instrument`,
  `debug.midi_mute` (the proof scenarios still use them), `debug.input_host` and `debug.transport_loop` exist in DEBUG
  builds only. **Not seen, not heard**: every pixel of E7 and E10 (instrument card, greyed empty-clip rows, FX popover,
  instrument button, absent-input rows), a real MIDI keyboard through an input instrument, and a native editor
  window kept alive by `holdInputHost` while its popover closes. The engine commit `f0648743dc2` (branch
  `objekat-group-midi-0049`, patch `engine-patches/3.5/0049-...`) is published on the fork since.
  **Inputs panel as rectangles (3 November 2026, lot A, `main`, no engine patch, format 36 unchanged, nothing pushed).**
  Commits `924fc866`..`ad7ceded` + docs; record in `docs/plan_groupes_midi.md` ("Lot A"). (1) A MIDI input's chain is
  [instrument, FX]: `MidiInputChain.plugins` (optional key), same compile, `fx_count`. (2) Every input is a STRIP like a
  stem's (`Shared/StripStyle.swift`, `Inputs/InputStrip.swift`, `InputStripClick` pure): a click opens ONE popup
  (`openInputStrip`, closed with the tab or the panel) with the synoptic of its chain, the chain held mounted meanwhile;
  `input.strip`. `InputFXButton` is gone; `InputsPanelView.enableBar` stays (lot D). (3) **Drop rule**: a chain is COPIED only
  when an input is dragged and dropped (new zone, or a group ENTIRELY empty: `RecordDropInheritance`,
  `giveInheritedChain`); recording and the synoptic's source menu copy nothing. (4) **Instrument drag** out of the popup: move
  by default, ⌥ copy, moving cuts the input's listening (`takeInstrumentOffInput`); refused on a stem, an audio clip/group,
  an audio input; `instrumentRefusal(on:)` is the SILENT read for cursors, `refusesInstrument(on:)` the loud one. (5) Drops of
  plugins on a strip: `Shared/PluginStripDropDelegate.swift` (shared with the stems; `inputHostDropRefusal`: recording, absent
  input, FX link bin). (6) MIDI listening level: an ObjGain after the chain remembered by identity (`_midiListenGain`),
  `input.set_monitor_gain {midi}`, not saved. Tests: `scenario_input_chains.py` 146, `test_input_strip_click` 9,
  `test_object_feature_badges` 62, `test_rename_shortcut_route` 31. **Not seen on screen**: every pixel of the strips, the popup and
  the drags.
  **Inputs on AirPods are refused, not opened** (29 October 2026, lot D). AirPods are TWO CoreAudio devices with
  one name (speaker = output only, microphone = input only); `openAudioInputs` named the output's name as the
  input, JUCE built an `AudioIODeviceCombiner`, the switch to the call profile made CoreAudio republish both
  devices and the combiner restarted itself from the `HALC_ShellPlugIn Connection Queue` thread while the main
  thread was still inside `setAudioDeviceSetup`: `EXC_BAD_ACCESS`. `objekat/Shared/OBJCoreAudioProbe.h` (pure
  `classify` + a thin CoreAudio layer, property queries only: no device opened, no microphone prompt) asks the
  system whether the output device carries input channels ITSELF; with several same-name devices the verdict is
  cautious (every output-capable one must, else refused). `openAudioInputs` refuses BEFORE any
  `setAudioDeviceSetup` (`OBJInputsSeparateDeviceReason`), `OBJAudioDeviceSnapshot.inputsSeparate` /
  `AudioDeviceSnapshot.inputsSeparate` carry it to the Inputs tab (a message in place of the button) and to
  `audio.status.inputs_separate` / `input.list.inputs_separate`; `input.enable` answers `invalid_state` with
  `details.reason = "inputs_on_separate_device"`. `--virtual-audio=...,splitin:1` reaches the same refusal with
  no hardware (`tools/scenario_inputs_split_device.py`, `tools/test_coreaudio_probe.cpp`). Not seen: the message
  on screen, and a real pair of AirPods (not touched).

  **The computer keyboard as a MIDI input (2 November 2026, branch `main`, steps K1-K6, no engine patch, no format change).**
  « Computer Keyboard » is an ordinary MIDI input (a Tracktion virtual device, `createVirtualMidiDevice` ONCE at launch in
  `OBJEngineCore.mm`, never at a mode switch: a list change rebuilds every input instance), always listed second after
  "All MIDI Ins", name localised by `MidiInputInfo.displayName` (internal name `Computer Keyboard` is a constant, never shown).
  Its notes go straight into the device (`sendComputerKeyboardNote:velocity:on:`), never through "All MIDI Ins". The virtual
  device list is now in memory unconditionally (`OBJPropertyStorage`): nothing new reaches `Settings.xml`. The MODE (keys =
  notes) is `EditViewModel.computerKeyboardOn` (off at launch, kept across tabs, not saved, not in the undo; buttons in the
  transport bar and on the input's row, **no shortcut by decision**); octave 0…108 by 12 (`w` / `x`, base 60 = "C4"),
  velocity 100. Table + decision are PURE (`Shared/ComputerKeyboardMap.swift`, `route(...)`, test
  `tools/test_computer_keyboard_map.swift` 68), shared by the key monitor and `midi.keyboard.status|set|octave|key`. Rules: keys
  by PHYSICAL keyCode; not taken with ⌘⌃⌥⇧ (so `s f e p t m` go through ⇧ while the mode is on — a tool taken with ⇧ is the
  LOCKED one —, `l` is the loop button or ⌘L); note-off from the table filled at the press; the monitor takes the keys BEFORE a
  plugin window is served (after our text fields, `KeyboardClaim` and the plugin browser, synchronously) and reads the RELEASE
  before any early exit; `allNotesOff()` on ⌘ appearing, app resign, monitor removal, mode off and `parkProject()` (tab switch).
  Sites: `Timeline/TimelineKeyHandler` (monitor), `EditViewModel+ComputerKeyboard`, `CommandAPI/Commands+ComputerKeyboard`,
  `Inputs/ComputerKeyboardRowControls` (isolated: the Inputs rows are being reshaped). **Verified with no screen**: build and
  the commands through a headless instance (the note reaches the device, velocity 100 on `input.levels.midi_activity`,
  `Settings.xml` untouched). **Not seen, not heard, not run**: the AppKit monitor itself (needs a window, so `input.key` refuses
  headless), the transport button and the row, a note played from a plugin window in front, ⇧ + letter tools while the mode is
  on, a recording of the keyboard into a zone.

### What is owed

**The debt is listening, not code.** Everything implemented without ever having been
heard or seen is gathered into a single list: **[[validations-en-attente]]**. Do not keep
a second one elsewhere. The most exposed points:

- denormalising a curve onto a **built-in** plugin parameter (a `lowpass` runs from 10 to
  22000 Hz, and a 0…1 curve would be crushed there onto 10 Hz);
- the signal path corrected on 12 August: a group's tap post-fades, the FX tail cut at the
  bounds, a stem mute that also cuts the wet;
- `ContainerClipNode` only cuts the AUDIO at its bounds, not the MIDI — **to be listened to before
  fixing it pre-emptively**;
- the temporary `[MIXFOCUS]` logs in `Inspector/Synoptic/SynopticView.swift` (4 `NSLog`s), to be
  removed as soon as the volume/pan fix is confirmed at runtime;
- the three languages of the interface, never seen on screen: neither the layout under a longer
  text, nor the plurals, nor `--language=`. The labels of 2 September sharpen the point, since
  they live in narrow pills: "rogner" / "recortar" against "crop" in the piano-roll's band,
  "invertido" against "reverse" in a 9 pt pill of the synoptic.

### Scope rules worth knowing (they are surprising)

- **An object's window cuts its chain, fades included.** A container has the same chain tail
  as a clip (`ObjGain` then `ObjWindowFade`). A bus that must let its tail ring declares itself
  **infinite**. A corollary: the fades OF a container's CLIP are held at zero, otherwise they
  would apply twice.
- **The scope of a send** (sends rework, INC 1 — on `feature/sends-inc1-scope`, see its entry): an
  object reaches ANY aux of its own stem or of the Main, at ANY group depth (an aux inside another group
  too: the return then comes out in that group and goes through its fader and FX). Two sibling stems still
  do not see each other; a stem and the Main do not send; an AUX sends since format 42 (lot C, to an aux of its stem or of the Main, of its own group level or above: `auxDescends`); one send per (object, aux). The rule is
  ONE pure unit, `Shared/BridgeScope.swift` (`SendIndex`), read by every site — the engine keeps no copy.
  Accepted costs: the wet of an aux OUTSIDE the sender's group does not obey that group's fader, FX or
  fades (the tap is upstream of them) but does obey its MUTE; the wet leaves its stem, so "Σ stems = mix"
  assumes the Main is delivered as a stem.
- **Plugins on a send — INC 3 of the sends rework** (10 October 2026, branch `feature/sends-inc3-plugins`, stacked
  on `feature/sends-inc2-position`, **MERGED into `main` and pushed on 11 October 2026 (merge `036c06a2`)**; engine patch **`0040`**, fork branch
  `objekat-sends-0040` published on the fork on 11 October (as is `objekat-patches-3.5`) — `engine-patches/3.5/0040-*.patch` is its backup; the next free number is
  `0041`). A send carries a mini-chain of plain plugins that process the SENT signal only, between the tap and the
  send's level (level AFTER the plugins); a latency there ages the tap and never delays the dry. Session format
  **23** (`sends[].plugins`). Authority: `docs/plan_sends_rework.md` D.2 (design, steps 3.0-3.12, journal with every
  deviation); decisions: `architecture_decisions.md`; API: `command_api.md` (`chain_host`, the three refusals).
  In the signal view a send's box has its PLUGINS ON TOP and the line aux / level / switch AT THE BOTTOM.
  **NO LINK of any kind on a send's plugins** (no manual link, no FX link bin; ⌘-drag to or from a send = plain
  copy; every copy of a sender re-keys them). Leaves only (no instrument, parallel block, bin, marker), 20 per send.
  **Order on a send's copy: plugins → envelope (the object's window and fades) → level / gate → ring** (10 October,
  Q-U18): an effect's tail on a send follows the object's fade-out and is silent past the window's end, like a
  plugin of the object's chain; the envelope is laid ONCE (a post-fader send that CARRIES plugins sits between the
  fader and the window-fade in the engine's list and lays it itself; without plugins it stays last and is INC 2 to
  the sample). The send's plugins see the UN-faded signal. Patch `0040` was REGENERATED for it (fork commit
  amended, `e69b952520a`).
  **The cut of an aux duplicates the send WITH its curves** (`SoundObject.duplicatingSend`: the level's lane and
  the lanes of the send's plugins, re-aimed at the COPIES' ids; one undo point with the cut).
  Permanent tests added the same day: scenario sections I5, AU3 (a REAL Apple AULowpass on a send), SC3 (the
  rank-change crash), D3, PL3, and `tools/scenario_send_plugins_reopen.py <objekat.app>` (save, KILL, reopen in a
  new process — it launches its own headless instances).
- **PERMANENT RULE — an object's plugins have THREE roots**: `plugins`, `instruments`, and each send's `plugins`.
  Walk them through `SendChain.allRoots`, never by hand: a walker that names two roots silently forgets the third
  (state capture, undo patching, id audit, automation targets, sidechain topology, copies). A send's mini-chain is
  a chain HOST (`SendChain.hostID`), and the engine knows it by its SENDER (`engineHostKey`): every engine call
  `forObjectID:` that receives a chain host passes through `engineHostKey`.
- **A nested `PluginList` keeps RAW owner pointers** (`setTrackAndClip`): a clip changes pool track when its rank
  changes (a sidechain key, a stem or lane change), so `ObjBridgeSendPlugin::refreshChainOwners` runs at every
  access and in `moveClipToOwner`. `OBJParallelBlockPlugin` has the same set-once pattern, untouched so far.
- **A send's position is part of its identity** (sends rework, INC 2 - see its entry): moving a send, retargeting it,
  copying or deleting its sender all carry the position and the marker with it; a send never changes position by a
  scope change. A sender silenced by mute / solo / a stem mute feeds no aux whatever its position.
- Sends that are refused (another stem, a scheduling loop between two groups, a group to an aux it
  contains) stay in the model, silent, shown inactive with their reason. Nothing is deleted by a scope
  change; only a send whose aux was deleted is purged (with its automation, in the same undo point).

- **MIDI recording through a loop: the earlier passes were heard again (engine patch `0051` LOCAL, 25 November 2026).** Tracktion's
  `MidiInputDeviceNode` has a « live play-over » (overdub of the loop): the notes played while a device records through a loop are kept
  and replayed at each lap into the node's own output. A MIDI input heard through an instrument (`input.set_instrument` +
  `input.monitor`, hidden track `_midiInputTracks`) has such a node and sees `isRecording()` true as soon as one target of the device
  (the zone's) records, so it played passes 1..N-1 again under pass N; the takes laid were muted and no clip mute can cut it (the note is
  not in the model). Patch `0051` (same switch as `0050`, `OBJ_REC_STOCK=1` brings the replay back) keeps nothing and replays nothing.
  Branch of the submodule `objekat-record-playover-0051` (`c568be26795`, on `objekat-record-loop-0050`), published since. Proven by
  `tools/scenario_record_loop_midi_playover.py`. TRAP: the old probes put the instrument on the ZONE and never opened the input's
  monitoring, so they could not hear it; and the DLS rings ~1.8 s after a note-off, a window of silence must start well after.
  **The next free patch number is `0052`.**
- **Recording feedback of 19 December 2026 (branch `feat/rec-midi-expressions`, NOT merged, session format 54).** Details and
  decisions: `docs/plan_enregistrement_audio.md` §7. (1) The record button ends the recording ONLY, playback and loop go on
  (`stopRecordingOnly`; `rec.stop {keep_playing}`). (2) An open zone with NO child shows the finished passes of a loop too
  (`recordGhostLanes`, transient). (3) Disarming a zone while it records suspends it, re-arming resumes: one take per armed stretch, one LANE
  per pass (`RecordArming` pure, cut at the stop; `armedGroupIDs.didSet` is the one door). Nothing armed = the recording waits
  (`rec.status.waiting`). (4) A MIDI recording always gives a take, even empty. (5) **MIDI expressions** (`MidiExpressions` pure,
  `SoundObject.midiExpressions`): bend, controllers, pressures, stored beside the notes, a value HOLDS until the next point. **The
  expressions follow the notes through the same door** (`midiPiece` / `adopt`, `absorbingMidiSequence`, `healMidiContent`): every piece keeps
  ALL the points, masked outside its window, like its notes; never cut a clip's content anywhere else; an edit goes
  through `setMidiExpressions`, which detaches a loop take. The engine gets them in `syncMidiNotes` with the value in force at the
  edge and a return to rest at the end. The sustain pedal is no longer folded into new takes' notes. Not seen on screen.
- **Recording through a loop, audio and MIDI (3-4 November 2026, branch `main`, engine patch `0050`, session format 37,
  nothing pushed).** Commits E1..E8 (`7928b677` is E1); plan, decisions and deviations: `docs/plan_enregistrement_audio.md` §6;
  decisions: `architecture_decisions.md`; API: `command_api.md` (`rec.status`, `rec.stop`, "MIDI takes through a loop").
  The loop is KEPT under a recording: the input stays ONE file (or one MIDI sequence), each pass that crosses a zone's window
  becomes one take, the newest on the top lane (`RecordLoopPlanner`, pure, `tools/test_record_loop_planner.swift`). **The engine
  patch gives a recording a clock of its own** (monotone, anchored by the audio thread at the first block, never rebased by a loop
  edit) and a journal `(clock, timeline)` of the head's jumps (`OBJEngineCore.lastRecordJournal`, live: `recordPassNow`); the
  behaviour flag `recordsThroughLoop()` is true except with `OBJ_REC_STOCK=1` (A/B against stock). The submodule branch
  `objekat-record-loop-0050` (`10e6401b937`, on `objekat-group-midi-0049` `f0648743dc2`) is published since. The punch-in defect of the
  stock (a file all silent for the length of the press when playing in a loop) is fixed by the clock alone: there is no dedicated fix.
  **MIDI**: one immutable `MidiSequence` per capture (`EditViewModel.midiSequences`, outside the undo, written only while a clip names
  it), a take = a `.midiClip` with `midiSequence {id, offsetBeats}` whose notes are its WINDOW (the notes that BEGIN in it); the window
  resolves again in `applyTrim` / `updateDuration` only. TRAP, worth knowing before touching MIDI notes: **a reference is alive only
  while `signature(notes)` still matches** (`SoundObject.liveMidiSequence`, transient, recomputed at load), so a site that rebuilds notes
  without knowing about sequences degrades to a classic clip, and **the `midiNotes` setter detaches** (every edit goes through it). Exact
  offsets are kept at the two cut sites of `EditViewModel+Cut` only. Loop edits under a recording go to the engine at once, except the
  ruler's bound drag (on release); a region under 250 ms is ignored; the relay is `EditViewModel.loopRelay`, not a SwiftUI `.onChange`.
  Verified with no screen: Debug builds, `test_record_loop_planner` 96, `test_record_take_planner` 56, `test_midi_sequence_window` 56,
  `scenario_record_loop_proof.py` 29 OK (stock vs new, journal = render to the sample), `scenario_record_loop_midi.py` 40 OK, the
  calibration non-regression after E1 and E5. `tools/scenario_*.py` that read "format 36" now read 37. **Not seen, not heard**: the red
  block restarting at each lap on screen, the ruler bound drag, a real card and a real MIDI keyboard through a loop, and the whole
  test campaign (the `test` agent's).

- **An input card other than the output card (4 November 2026, branch `main`, no engine patch — the next is still `0051`,
  nothing pushed).** Lot D, nine steps, one commit each (`8815a3c5` is step 0). Plan: the lot D brief (not in the repository);
  decisions: `architecture_decisions.md`; API: `command_api.md` ("An input card other than the output card"). The inputs come from
  the output card unless another is CHOSEN (`audio.set_input_device`, a CoreAudio UID; the audio menu's « Input » section, « Same
  card as the output » first; remembered in `pref.inputDevice`, never by a script). **The engine opens it as ONE private aggregate**
  (`Shared/OBJAggregateDevice.h`, input card first, output card as the clock), never JUCE's combiner; the aggregate's name is
  masked everywhere (lists, status, channel names, `Settings.xml`, and a recording's card signature uses the real UIDs). The output
  decides the frequency (the input aligns or the choice is refused with both rates named). A Bluetooth microphone goes through a
  state machine (`stabilising`, `audio.status.inputs_state`) and AirPods' separate microphone is opened as that card instead of
  refused; a card that disappears (judged by UID after a quiet second) closes the inputs, keeps a running take and resets the
  choice. Pure units: `Shared/OBJInputCardPolicy.h`, `Shared/AudioMenuModel.swift`, `Shared/TreePickerModel.swift` (the sidechain
  picker and the audio menu share it). **Traps**: JUCE hands PACKED active channels and Tracktion indexes by packed position (an
  aggregate with J > 0 describes its outputs over the packed range); `OBJEngineCore.mm` is MRC (blocks stored in C++ need
  `Block_copy`, dispatch objects `dispatch_release`: one crash came from there); **anything that touches a real card goes under
  `tools/audio_state_guard.py run -- CMD`**, which restores rates, defaults, preferences and `Settings.xml`. Verified with no screen: Debug builds
  after each step; `scenario_input_device.py` 60 OK, `scenario_input_device_real.py` 20 OK (BlackHole 16ch + the MacBook microphone,
  under the guard), `scenario_inputs_split_device.py` 29, `scenario_inputs.py` 85, `scenario_record.py` 544, `test_input_card_policy`,
  `test_aggregate_device`, `test_coreaudio_probe` 27, `test_tree_picker_model`, `test_audio_menu_model` 27. **Not seen, not heard**:
  every pixel of the menu section and of the Inputs tab; a signal through the aggregate (microphone permission), the latency, real
  AirPods in either direction, the output card disappearing under an aggregate. Checklist for the user: AirPods, a USB interface, a
  card unplugged mid-take, a rate mismatch, a Bluetooth switch, a project reopened with the choice remembered.

- **The feedback of 4 November 2026 — ten requests, eleven lots, one commit each** (branch `claude/retours-2026-11-04`, NOT on
  `main`, pushed to origin, not merged, no engine patch — the next is still `0051`, no session-format change; **written on a Linux machine:
  NOTHING COMPILED, NOTHING RUN, NOTHING SEEN** — only `xcstrings.py check`/`orphans` and `py_compile` on the scenarios, and every
  edited region re-read as a compiler would). Plan, decisions and what each lot owes the eye: `docs/plan_retours_2026-11-04.md`;
  decisions: `architecture_decisions.md` ("The feedback of 4 November 2026"); API: `command_api.md`.
  L1 no keyboard button in the transport bar (the Inputs row is the only one). L2 Esc disarms every recording zone
  (`disarmAllRecordZones`, `rec.disarm_all`, also while recording: the take runs on zones frozen at the press). L3 the audio menu is a
  TREE: the shared `TreePickerPopover` gains `.branch` rows (inline, accordion, current value at the right); four folded lines.
  L4 the computer keyboard input is named after the layout (AZERTY / QWERTY / QWERTZ, Carbon TIS, `KeyboardLayoutWatcher`;
  `midi.keyboard.status.layout_*`). L5 input strips in the Main's colour, a 56 pt leading column, the meter ends under the name,
  the badges never drop (`keepsBadges`), the keyboard button on the left. L6 a group's block draws its audible MIDI takes' notes.
  L7 the signal view's instrument slot takes a dropped instrument. L8 a loop recording leaves ONE UNDO STEP PER PASS (16 at most),
  undo/redo refused while recording (`invalid_state`), a stretched MIDI take shows its notes during the drag. L9 recording opens an
  empty top lane (the previous takes are REALLY one lane down, inside the press's undo point) and each finished pass leaves a ghost.
  L10 a MIDI input's meter: a few blue pixels for the notes, the instrument's OUTPUT under them when it has one
  (`MidiActivityMeter`; `input.levels.midi_activity.instrument_level`). L11 the red block draws what the take has made so far, notes
  or loudness (`RecordLiveCapture`, pure; a ring of note events and a separate peak accumulator in `OBJEngineCore`; the tick is 30 Hz).
  **The two engine-file lots are the ones to build first**: L10 and L11 touch `OBJEngineCore.mm` (MRC) and `.h`. L10 skips the
  `isCurrentlyPlaying` condition of `audioLevelForPluginKey:forObjectID:` for an INPUT host — tested on the host key the caller
  names, NOT on `_pluginOwnerHost` as the plan said: an instrument has no owner entry. L11: `OBJMidiActivity` keeps a fixed ring of
  1024 events while `capturing` (producers only TRY the `SpinLock`, an event that finds it busy or the ring full is dropped; the
  drain, on the main thread, takes the lock); `OBJInputMeter::recPeak` is read by `audioInputRecordPeaksDb`, never by the Inputs tab's
  meters; `capturing` goes on in `startRecordingInputs:` and off in `finishRecording`. **Known approximations**, all on purpose: the
  live picture is dated from the playhead (not latency-corrected, a few tens of ms); a drain straddling a lap is split around the jump
  by the time since it (`RecordLiveCapture.split`); an event the ring dropped leaves a note open until the next note-on of its pitch.
  **To do on the Mac, in order**: (1) a Debug build against the 1550-warning baseline — the likely snags are the new
  `@MainActor` / `Sendable` edges (`Canvas` closures, `Timer`), `import Carbon` in L4, and the ObjC++ of L10/L11; (2) the pure Swift
  tests (`test_tree_picker_model`, `test_audio_menu_model`, `test_keyboard_layout_name`, `test_midi_notes_drawing`,
  `test_record_progress`, `test_record_loop_planner`, `test_record_live_capture`, `test_object_feature_badges`); (3) the scenarios
  (`scenario_record` — calibration F, F2, R must stay at 0 samples —, `scenario_record_zones` L, `scenario_record_loop_undo`,
  `scenario_record_loop_midi`, `scenario_record_loop_proof`, `scenario_input_chains` M13, `scenario_computer_keyboard` D2 with
  the transport STOPPED — the first proof that the input host's level reads while stopped —, `scenario_plugin_expert`);
  (4) `xcstrings.py check` / `orphans`. **Not seen, not heard, not felt, at all**: the audio menu's four folded lines and its
  accordion; the layout name in the three languages and the tooltips' letters; the blue strips, the 56 pt column, the keyboard
  button and its octave selector; the notes in a group's block in both drawing regimes; the instrument slot lighting up under a
  drag; ⌘Z pass by pass and the notes appearing while a MIDI take is stretched; the empty top lane in red at the press and the
  ghosts going down at each lap (nothing should jump at the stop); the blue mark and the instrument's bar on a MIDI row, stopped
  and playing; the live notes and the live envelope in red, the ghosts keeping theirs, and above all **no stutter of the timeline
  while recording** (the overlay redraws at 30 Hz) and **no change to the recording itself** (the calibration scenarios are the
  proof; the WAV was NOT compared byte for byte with a run before the change, which would need the input signal to be identical from take to take, not established).

- **Cut / copy / paste of MIDI notes follows the piano roll that was clicked (18 November 2026, branch `main`, no engine
  patch, no format change, nothing pushed).** ⌘V now reads the NOTES' clipboard (still apart from the objects') when notes are
  selected OR a piano roll holds the keyboard (`pasteGoesToMidiNotes`; `focusedPianoRollClipID` = `focusedMidiClipID` re-validated
  at the read: the clip exists, its piano roll is open and not under the automation band, its row is displayed). Destination:
  that piano roll's clip > the source clip > a selected MIDI clip. After the paste: copies selected, caret at the END of the
  pasted block through `seekRequest` (⌘V ⌘V chains), and a non-looping clip the notes run past is lengthened to the last note's end
  through `updateDuration` (the mouse's right-edge door) — all in ONE undo step; a looping clip is left alone. A click in the
  timeline now also lets go of the notes selected (`TimelineView+TapHandler`), `caret.set` too. API: `midi.piano_roll`,
  `midi.select_notes`, `midi.focus`; `selection.get` carries `selected_note_ids` and `focused_midi_clip`; `edit.paste` drains
  `seekRequest` itself on the `midi_notes` branch (a headless session has no window to do it). Contract: `command_api.md` ("The edit
  shortcuts"). To test: the plan's scenario `tools/scenario_midi_clipboard.py` (not written yet).

- **An object's loop, six retouches (18 November 2026, branch `main`, no engine patch, no format change, nothing pushed).**
  (1) The IN/OUT markers are ORANGE (`LoopRangeMarkersView.loopColor`, shared with the ruler's transport loop) in the four places
  they are drawn; the repeat dashes keep the object's colour. (2) `object.set_loop false` on a looping AUDIO clip crops
  `duration` onto its matter, `(fileDuration − sourceOffset)/speed` (left edge and offset fixed, fades recalled as in
  `applyDuration`, one undo step); a group and a MIDI clip keep their window. (3) A tempo remap scales `loopRangeStart/End` by the
  ratio: a looping GROUP in BPM mode (`resyncPositionsFromTracktion`), a MIDI clip in both modes (+ `rescaleMidiClipDurations`);
  an audio clip's loop stays in file seconds. The auto-alignment of the group's end on its content is untouched and still wins
  over the scaled duration when the window hugged the content (a looping group normally overruns it). (4) After a left trim the
  stored IN lies in `]−P, 0]` (storage and engine UNCHANGED); the markers are now DRAWN, GRABBED, hovered and previewed on the
  first cycle that starts at or after the left edge, `IN + k·P`, k minimal (`LoopRetrim.displayShift`, `SoundObject.loopMarkerDisplay`,
  `BlockPreviewGeometry.loopMarkerRange`); the waveform's fold keeps the STORED bounds. A drag freezes that shift
  (`LoopRangeDragState.shift`) and writes `shown − shift`. Known: after the release the shift is recomputed from the new period, so
  a marker whose period changed can land one cycle off from where the hand left it; a block shorter than the distance to the
  shown IN shows no marker at all (reopen the edge). (5) Trimming the START of a looping GROUP crops into the loop
  (`applyTrim` → `portholeRebased(extending: true)` → `LoopRetrim.porthole`): children and bounds are laid on the repeat that
  starts at or before the new edge; an edge pulled OUT beyond the grid's origin moves the children by whole periods (possibly before
  0). The cut / delete path keeps its rule (k ≥ 0). The mouse preview of that trim still slides the pattern (the model is right on
  release). (6) API: `project.set_tempo` (undoable), `project.set_grid_mode`; contract in `command_api.md` ("The tempo and the grid
  mode, from a script"). Verified: Debug build, no new warning; `tools/test_loop_retrim.swift` 47 assertions; a 10-assertion smoke
  run through the socket (set_tempo/set_grid_mode, audio loop off + undo, looped-group trim and back, 120→100 BPM and undo). **To do**:
  the planned scenarios (`scenario_object_loop_tempo.py`, `scenario_trim_loop.py` L1–L4 + group trim; its T9 changes), the
  non-regression set, and a look at the screen (orange, the markers after a trim, the drag).

- **Consolidated object: leave it, apply everywhere, or fork a variant** (20 November 2026, ON THE BRANCH
  `feat/consolidate-variant`, from `main` f4c5ad09, NOT merged, nothing pushed; plan `docs/plan_consolidate_variant.md`,
  Q1-Q13 accepted, vocabulary variant A). Five commits, one per increment. **INC 0**: a CLOSED instance shows its audio zone
  in the synoptic (speed, BPM, reverse, loop; no channel choice, no ARA) and keeps speed AND reversal through an
  open/close session (`instanceSpeed`/`instanceReversed` on the session, `closedInstance` gives them back, durations/fades/
  automation/markers divided by the speed, offset in SOURCE seconds). **INC 1**: `ConsolidateCloseMode` (ask | propagate |
  variant) on the DEFINITION, key `closeMode` in `objectDefinitions[]`, tolerant decode, default ask; format 37 -> 38;
  `consolidate.set_close_mode`, `close_mode` / `instance_count` / `linked` in `consolidate.list|state`. **INC 2**: closing in
  `variant` mode makes a NEW definition D' (fresh id, revision 1, name "Name N" first free, same closeMode, `dependsOn`
  recomputed), the instance is re-aimed on D' and labelled with its name; no `propagateConsolidateUpdate`, no
  `markConsolidateResynced`; live mirrors are cut in that mode; ONE undo point (the state with the session cancelled).
  `consolidate.edit_commit {mode?}`: without mode, closeMode ask and other instances -> `invalid_state` "mode required"
  (never a modal from a command). The violet link traits follow (`consolidateLinkID(of:)`, `consolidateLinkPlan`): a forked
  instance is no longer tied to the others, only to the instances of D'. **INC 3**: the "Ask" box (3 buttons Everywhere / New
  variant / Cancel; Cancel keeps the session open, no undo point), asked only when other instances exist (nested uses
  count). **INC 4**: 3-position selector "Modifications" in a header row above the synoptic frame, beside the Content pill,
  visible open or closed; vocabulary of the plan in FR/EN/ES (i18n check: only the 1 pre-existing empty-key line and 3
  pre-existing orphans). Docs: `command_api.md` (new section), `glossary.md` (rows "modifications", "variante").
  Verified with no screen (Debug build, no new warning; every suite on its OWN fresh headless instance, no window on the
  headless pid): `scenario_consolidate_variant.py` 123 ALL PASS (new), `test_consolidate_realign.swift` 49,
  `test_synoptic_object_frame.swift` 559, `scenario_consolidate.py` 139, `scenario_consolidate_instance_level.py` 150,
  `scenario_cross_paste.py` 40, `scenario_tabs.py` 106, `scenario_families.py` 313 OK, `scenario_markers.py`, `smoke.jsonl`.
  Pre-existing and left alone: `test_consolidate_content_root|format26` and `test_cross_project_import.swift` no longer
  compile with the file list in their header (`MidiSequenceRef`, `LoopRetrim` missing from it).
  Known limits / choices: a session plays the instance at speed 1 and forward (accepted v1); Dé-consolider cannot keep speed
  or reversal (a group has no speedRatio); a variant needs ANOTHER instance (decision of 20 November: "Variante grisé si un seul"): with a single
  one (`variant_available` false, same count as the box and `instance_count`) the "Variant" position is greyed (tooltip
  "Only one instance: nothing to preserve."), a closing always applies everywhere whatever the stored `closeMode` or the
  `mode` of `edit_commit` (no error, answer `forked: false`), and the stored setting is NOT rewritten — it shows as stored
  (even a greyed-out Variant stays the highlighted segment) and takes effect again with a second instance; closing with unchanged content never forks and needs no mode; the "New variant" button cannot be
  driven by the dialog policy (assume_yes = Everywhere, assume_no = Cancel) so the variant is tested through `mode`;
  nested uses count in the box but no violet trait can show them. Sessions pinned to format 37 in ~17 scenarios now read 38,
  and 7 scenarios committing a session pass `mode="propagate"`.
  **Not seen on screen, not heard**: the selector (width 164, labels 10 pt, tooltips), the 3-button box and its wording,
  the audio zone next to the Content pill, the violet link traits after a variant (and when selecting a forked instance),
  speed/reversal of an instance after reopening (by ear), and an observed engine oddity not investigated: a reversed
  render shows tone also in the 0.8-1.0 s bucket of a test.

- **Consolidated object: feedback lot** (20 November 2026, ON THE BRANCH `feat/consolidate-feedback-2026-11-20`, NOT on
  `main`; plan `docs/plan_consolidate_feedback_2026-11-20.md`, five increments, one or more commits each). **(1) The
  "Edits" selector is greyed WHOLE** when the object has a single instance (stored `closeMode` kept and shown, one
  tooltip, `set_close_mode` still allowed): `consolidateVariantAvailable` became `consolidateHasOtherInstances`.
  **(2) "Remember"** check box in the Ask box (`NSAlert` suppression button): the answer becomes the object's
  `closeMode`, written in `finishCloseConsolidate` AFTER `closeSessionUndo` and BEFORE the variant is built, so ONE ⌘Z
  undoes the closing and the memorising; nothing is written on a failed render or Cancel; Everywhere + Remember gives
  `propagate`, Variant + Remember sets `variant` on the old definition and the variant inherits it. API:
  `consolidate.edit_commit {mode, remember}` (`remember` without `mode` is `bad_params`). **(3) Adding a sound to an open
  content that is a LONE CLIP**: `addChild` is the funnel of the three doors (file drop, ⌘V, reparent); the first
  addition ENVELOPS A in a new neutral group A' (A's window, lane 0) which becomes `contentRootID` (a `var`), the mirrors
  are laid again, no auto-growth of the instance's window. `addChild(_:toResolvedGroupID:)` never touches the engine or
  the undo when the target is not a group, and a file drop that places nothing leaves no undo point and no dirty flag.
  **(4) Neutral content root** (`SoundObject.isNeutralContentRoot`, pure, evaluated live, `consolidate.state`
  `content_root_neutral`): a group that is a mere frame (no plugin / gain stage / instrument / ARA, 0 dB, centred,
  unmuted, no fade, send, automation, loop, marker, recording input, `.lr`, window = the envelope of its children —
  the root's own `bakeSpan` would hide a window WIDER than the children). `consolidate.unmake` flattens it (one level,
  same RMS). **NOT DONE: hiding it in the session display** (the plan's option A): `laneEntries.parentID` and the frame
  helpers (`commentFrameOrigin/Siblings`, `containerGroupEntry`, the drag's `sourceGroupID`, ripple, lane insertion…) take
  a group's row as its container, so a lifted level needs a decision (see the report of that day), nothing was
  guessed. **(5) Crossing the content's edge** (Q8 a'/Q9): the gate lets objects leave AND enter; the session reads the
  traffic against `ConsolidateEditSession.itemsAtOpen` and `openedSubtree` at its end (`EditViewModel+ConsolidateTraffic`,
  pure `sessionTraffic` / `revertingTraffic`, no recording at the doors): Cancel and the ⌘Z of a commit put the exited
  sounds out of the world again (the wave holds them: no duplicate) and the entered ones back at their original
  parent / lane / start — the old build LOST an object dragged in then cancelled (test written first, failed, then
  passed). The stage and the content root still cannot be taken out of place.
  Verified headless (Debug build, 0 new warning): `tools/scenario_consolidate_feedback.py` (INC 3, 4 and 5: file drop /
  ⌘V / `group.reparent` into a lone clip, no second envelope, cancel = same model AND same exported mix, neutral
  predicate live, unmake one level with the same RMS, enter-then-cancel, enter-commit-undo, exit-cancel, exit-commit-undo,
  reparent to another group), the "Remember" and greyed-selector sections of `scenario_consolidate_variant.py`,
  `tools/test_consolidate_neutral_root.swift` (33). **Left to see on screen**: the greyed selector and its tooltip, the
  "Remember" box in three languages, the envelope appearing in the open content (and its row), dragging a sound in and
  out of an open object with the mouse then cancelling, and a drop AFTER A's end (A' keeps A's window, so that sound
  falls outside the bake until the window is extended). Not tested (out of scope): an object dropped into another
  instance's live MIRROR, which is replaced when the session ends.

- **Export name templates, and the export window's memory per project** (1 December 2026, ON THE BRANCH
  `feat/export-name-prefs`, six commits, NOT merged, nothing pushed). **Names.** A file is named by a
  TEMPLATE with `{keys}` in it: `{project}` `{region}` `{n:02}` `{date}` (yyyy-MM-dd) `{time}` (HH-mm)
  `{format}` `{rate}` `{bits}`. The arithmetic is a unit of its own, `Export/ExportNameTemplate` (no view,
  no `L()`: `tools/test_export_name_template.swift`), beside `RegionExportNaming`. Canonical keys are
  English and are what is STORED; what one types may use the aliases of the three interface languages
  (`{projet}`, `{fréq}`, `{fecha}`…, case and accents ignored), rewritten by `canonicalized`. An unknown
  `{key}` is kept as typed and flagged, a stray brace is text. A key with nothing to say (`{region}` outside
  a regions export, `{bits}` in MP3) is EMPTY, and the separators it leaves behind are cleaned up (a
  literal made only of ` -_–—.,·` is a separator; neighbours merge keeping the left one; none at either
  end) — so `{project} - {region}` gives `proj` outside a regions export. A batch resolves EVERY file
  against ONE instant (one `Date()`), frozen into `ExportBatch.Target.fileBase`; the ` (2)` deduplication is
  unchanged. Cost, accepted: the final trim of separators means a region named `Verse -` loses its dash
  (the old `sanitise` alone kept it). **The panel starts from `{project}` and `{project} - {region}`; the API
  keeps naming its files as it always did** (the project's name, the regions' own names) unless given a
  `name_template`: **the API reads no UI preference** is still the doctrine, and a region exported from the
  panel is now `Project - Verse`, which is intended. **Memory.** Session format 40 → 41, optional key
  `exportPrefs` (`ExportProjectPrefs`: every field optional, strings/numbers/bools/UUIDs ONLY — an enum in
  that sub-structure would make a value from a later build fail the WHOLE document). It holds the last
  scope, ticked regions, format, rate, depth, dithering, templates, folder, background flag and IN/OUT unit.
  OUTSIDE the undo and it never marks the project modified (like the viewport): a panel export updates it in
  memory and it reaches the file at the next save. The ticks stay LIVE in `exportRegionsDeselected` and are
  merged (filtered on existing regions, sorted) when the document is built; the load empties them, then gives
  back the stored ids that still name a region. The folder is ABSOLUTE in memory, the parked tab included, and
  relative in the three writers (save, save a copy, an inactive tab's save) — `.` for the project folder
  itself, so a copy made in the Finder does not export into the original. Opening priority, FIELD by field:
  project > app preferences > defaults; a stored "regions" with no region or "in-out" with no zone opens on
  the whole project (no marker is ever laid to honour a memory), a folder that is gone or unwritable falls
  back on the project folder. The app preferences live in memory under `--headless`/`--no-recent` and the
  user's real domain is neither read nor written there (`ExportPreferenceStore`). A build before 41 ignores
  the key and loses it at its next save. API: `export.prefs.get` (`stored` / `effective`), `export.prefs.set`,
  `export.run {remember: true}` (launch as the panel does), `export.name_preview`, `name_template` on
  `export.run` / `export.regions`. `tools/scenario_export_prefs.py` asserts it end to end.
  Verified with no screen (Debug, each scenario on its OWN fresh headless instance, `--no-recent --language=en`):
  `tools/scenario_export_prefs.py` 68 ALL PASS (first run); `scenario_export_regions` ALL PASS,
  `scenario_export_preview` 83, `scenario_families` 313, `scenario_markers` ALL PASS, `scenario_tabs` 106,
  `scenario_consolidate` ALL PASS, `scenario_spectral_editor` ALL PASS; `smoke.jsonl` 15/15 ok;
  `test_export_name_template.swift` 118 and `test_region_export_naming.swift` 28; i18n 1163 keys (+8), none of
  them an orphan; no window on any headless pid. A Debug build adds no warning in any touched file.
  Two things the series CHANGED outside its brief: `enum ProjectPaths` moved, unchanged, into its own file
  (`EditViewModel/ProjectPaths.swift`) so the standalone tests that compile `ProjectDocument` can link
  `ExportProjectPrefs` without dragging `EditViewModel` in; and four tests got that on their `swiftc` line
  (`test_control_router`, `test_control_mapping_codable`, `test_mapping_cut_planner`, `test_user_key_router`).
  **Red before this series, still red**: `scenario_plugin_expert` (`plugin.gain_reduction` was removed by
  324f1ba8), `scenario_consolidate_variant` (a race on a REVERSED consolidated render: `sp1.0r` / `sp1.3r`
  fail one run in two, on a Nov-28 Debug build as well as here), 26 standalone tests whose `swiftc` line is
  stale (`LoopRetrim`, `MidiSequenceRef`, `MonoFold`, `LeftPanelState`, `Perception`…), and
  `test_video_player_loop` (wants a corpus argument).
  **Not seen on screen**: nothing of the window itself — the folder falling back, the picker opening with its
  boxes as left, the file names the picker now shows. **Not in this series**: a field in the panel to EDIT the
  templates (the key labels exist, `ExportNameTemplate+Labels`, with no reader yet) — until then they are set
  through the API (`export.prefs.set`) and the panel only uses them.

- **The export queue: freeze the project, render later from the frozen copy** (2 December 2026, ON THE
  BRANCH `feat/export-name-prefs`, steps C1-C7 of step 3, NOT merged, nothing pushed; the interface is step 4).
  **The engine.** `exportMixToFileAsync:…onEditCopy:` used to do three things in one: read the live Edit
  (flush, scopes, union of clips, trims), clone it, render. It is now `freeze` (`OBJExportSnapshot`: a COPY of
  the Edit's state tree plus the scopes, the union of clips and the trim table, all frozen) + `cloneForExport`
  (a `forRendering` clone made from that copy, `ExportScope` still a static global set only during the
  synchronous clone) + `startExportRender`. The bridge exposes the three: `freezeExportSnapshotForRanges:`,
  `exportMixToFileAsync:fromSnapshot:rangeIndex:…`, `releaseExportSnapshot:` / `releaseAllExportSnapshots`
  (`exportSnapshotCount`). A regions batch is ONE snapshot with one range per region, each region its own
  clone from a fresh `createCopy()` of the frozen tree (a clone consumes the state it is made from). The
  plugins are instantiated only at the element's turn, from the frozen copy, never from the live Edit.
  **The queue** (`Export/ExportQueue.swift`) is a PURE generic FIFO — states, collisions on a path key, pause,
  one summary — assertable alone (`tools/test_export_queue.swift`); the runner is
  `EditViewModel+ExportQueue.swift`: `addToExportQueue` (flush the bridge sync, refuse a direct render, ask the
  overwrite question once, freeze), `pumpExportQueue` (always deferred one turn of the main loop, so the render
  that just ended finishes its own bookkeeping first), hooks at the end of every render
  (`exportQueueRenderDidEnd`, called once per element: a batch calls it at its own end), and the quit question
  (`confirmQuitDespiteExports`, ONE question before the recording ones). `runExport` gained a `source`
  (`live` / `snapshot`): a render from a snapshot neither closes the export panel, nor pins the active
  document, nor suspends the bridge sync after `.preparing` — the project in front may be edited, closed or
  replaced. API: `export.queue.*` (`docs/command_api.md`, "Export queue").
  **A bug fixed on the way**: a cancel asked during the ~80 ms of `.preparing` was lost (the deferred launch
  never read the flag); it now fails the job with "Cancelled".
  **Accepted differences**: a render from a copy is not guaranteed identical to a direct render (same sound
  within RMS tolerance; a copy export and a queue export of the same project compare by hash).
  Verified with no screen (Debug, each scenario on its OWN fresh headless instance, `--no-audio --no-recent
  --language=en`): `tools/test_export_queue.swift` 79/79; `tools/scenario_export_queue.py` ALL PASS (54
  assertions, twice): the key test (a queued A and B render as they were frozen, by hash of the `data` chunk,
  whatever was edited or closed meanwhile; a guard proves the test is not empty), a delay tail not leaking into
  the next element, a regions batch as ONE element (region 2 = that region exported alone), collisions
  renamed, move/remove/clear/cancel_current/`export.cancel`, the overwrite question asked once, deferred
  failures with ONE summary, `export.run` refused while the queue is active, `wait_idle` naming
  `export queue`, `tab.select` working while an element renders, `snapshot_count` back to 0, no window.
  Non-regression: `scenario_export_regions` ALL PASS, `scenario_export_prefs` 68, `scenario_export_preview`
  76 (its output-device block, 7 assertions, is skipped without an audio device), `scenario_tabs` 106,
  `scenario_consolidate` ALL PASS (phase A forged with the new build: no legacy app here), `scenario_families`
  313, `scenario_markers` ALL PASS, `smoke.jsonl` 15/15 ok, `test_export_name_template` 118,
  `test_region_export_naming` 28; i18n 1176 keys (+13), no new orphan; Debug AND Release build, the only
  warnings on lines of the series are two `-Wnullability-completeness` ones on the new block parameter of
  `OBJEngineCore.h` (the file's whole convention). The scenario found one bug the code review had not: an
  element failing at its own turn (folder or source gone) never pumped the queue again (fixed, 19aaa8ac).
  **Not run**: `scenario_plugin_expert` (needs an audio device; red before the series).
  **Not seen on screen**: how long the UI freezes at an element's start (AU instantiation), editing in B
  while an element renders, real AU / ARA plugins in a frozen copy, the memory of a freeze on a big session,
  and the question asked when quitting.

- **The export window, redone in SwiftUI** (2 December 2026, ON THE SAME BRANCH `feat/export-name-prefs`,
  step 4, steps C1-C8, NOT merged, nothing pushed). Three `CapsuleCard`s (`Shared/CapsuleCard.swift`: Export /
  Format / Name and destination, the title straddling the top edge) in a 600 pt column, and a 340 pt column on
  its right (`ExportQueueColumn`) as soon as the queue holds an element; the render (`ExportRenderView`, lifted
  out of the old panel with its Cancel button's action handed in) sits under the cards, or at the head of the
  queue column when there is one. The column shrinks to 280 pt if the parent is narrow (`ContentView` measures
  itself and hands `parentSize`; minimum window 700).
  **What is pure, and tested alone** (`Export/ExportPanelState.swift`, `tools/test_export_panel_state.swift`, 116
  assertions): the BUTTONS TABLE (`ExportPanelButtons.compute`: which of Add / Export is on, what Cancel
  cancels, whether the queue column shows — a live render locks the settings; a queue element does NOT, Add
  stays, Export is off with a help line while the queue is active), the template editing (`insert` at a
  UTF-16 selection with surrogate safety, canonical <-> displayed keys, the chips offered per scope, the live
  preview), and the reorder arithmetic (`ExportQueueReorder`, the frames frozen at drag start).
  **A queue element is not "the" job of the window.** It renders from a frozen copy, so everything the window
  reads about the LIVE export (settings lock, range fields, exported seconds, the outcome icon, the regions
  picker's batch) filters on `!rendersFromSnapshot` / `queueItemID == nil`; the queue column reads the others.
  `openExportPanel()` no longer alerts "already running" (key removed): it opens on fresh settings, over a
  queue element too; `reopenExportPanel()` re-shows a DIRECT render's own settings. The first element added
  to an empty queue lets the column open for 350 ms before the freeze (`pendingQueueReveal`), and the render
  that follows waits 0.4 s (`launchDelay`) so the window is not resized under the engine's first moments.
  **The template field is an `NSTextField`** (`ExportTemplateField`) because a chip clicked beside it must
  insert its key where the caret WAS, and SwiftUI gives no caret: the coordinator keeps the last selection
  (`didChangeSelectionNotification`), the click hands the focus back, restores it and types through
  `insertText(_:replacementRange:)` (a real typing: undo, `controlTextDidChange`). It shows the interface's key
  labels and stores canonical keys; it is not rewritten from the model while edited, or the caret would jump.
  **The strip** says `· queue: N waiting` on a queue render and shows a paused queue that still holds
  elements (Show / Resume). **API/tooling**: `export.panel {open: true}` over a queue element is accepted
  (`panel_open: true`, no refusal); `view.snapshot {region: "sheet", appearance: "light"|"dark"}` photographs the
  export sheet; `tools/shoot_export_panel.py` drives seven states in both appearances (UI instance only, NEVER
  run by a suite, asserts nothing). i18n: +the `export.card.*`, `export.queue.*`, `export.template.*`,
  `export.strip.queue*` keys, -`export.field.name`, -`export.error.alreadyRunning.*`.
  Verified with no screen: see the final tests in the branch's last commit message; the scenarios gained the
  two `export.panel` assertions (queue element: opened, no refusal; direct render: shown again).
  **NOT SEEN ON SCREEN, and it is the whole of what remains**: the window at 600 and 940 pt; the first-add
  transition (column opening, then the render); drag and drop of a waiting element (preview, drop); the
  chips, the focus and the caret; IN / OUT fields and the BPM unit; light and dark; the height in regions mode
  (the cards scroll past `parentSize.height - 210`); the listening; the fallback strip; macOS 12 (no
  `ViewThatFits` / `Layout` / `scrollContentBackground` was used, but nothing ran there).

- **Marker rows: the label at the right, a row one can select, rename by right click and ⌘R** (6 December
  2026, ON THE BRANCH `feat/marker-lane-label-right`, NOT on `main`) — two requests read off the hand: the row's
  name stood at the LEFT, over a region that begins at 0 s (which could then be neither taken, dragged nor cropped
  by its own edge), and a row could be renamed only by a double click.
  **The label « Name ● » is pinned to the viewport's RIGHT edge**, just before the flag button, the dot glued to
  the button at a FIXED distance and the name to its left. The arithmetic is one pure unit,
  `Shared/MarkerLaneHeaderGeometry` (Foundation only, asserted in `tools/test_marker_band_gesture.swift`), read by
  BOTH the view that draws the label and the canvas that answers the hand. The name still gives way to the marks
  (the room there is, an ellipsis, nothing), but it is now pulled by a mark's RIGHT edge — a region's END, a
  marker's instant — and not by its start: a region that begins at 0 and runs on under the label is no reason for
  the name to go. `MarkerLaneHeaderView.drawnNameWidth` is the one function that measures it, and the `Text` is
  framed to exactly that width, so the hit-test is exact by construction.
  **The label takes no click of its own any more** (`allowsHitTesting(false)`, except while the rename field is
  up): the canvas resolves it (`TimelineView.markerLaneLabelHit`), for the reason `markerLaneDotHit` already gave
  — an AppKit local monitor sees a right click before the view hierarchy does. The inert zone of the band is the
  label's REAL width plus the flag button, not a fixed 137 px column: `MarkerBandGesture.inPinnedControls` takes the
  label's range, and **`route` now tests `inHeader` BEFORE `zoneHit`** — the label takes the press, and a drag that
  starts on it must not carry off the mark hidden under it. It was the other way round only because the SwiftUI pill
  used to swallow that drag itself; with an exact zone, it can come first without masking anything else.
  **A row can be SELECTED** (`EditViewModel.selectedMarkerLaneID`, rules P-SEL1…P-SEL7 of the plan, validated by the
  user): a plain left click on the label (dot or name; ⇧ / ⌘ change nothing, a second click keeps it selected, the
  cursor does not move), a right click on it too (the menu speaks about what is lit). Drawn with an accent outline
  of 1.5 pt round the pill and the name in `.primary`. EXCLUSIVE with every other selection — objects, crossfade,
  time range, marks, notes, automation points — and TRANSIENT (not in the undo snapshot, not in the file): the
  other slots let it go through the `didSet`s they already had (`selectedIDs`, `selectedAnnotations`,
  `timeSelection`) or got (`selectedMidiNoteIDs`, `selectedAutomationPoints`), and `markerLanes`' own `didSet`
  lets go of a row that is deleted, hidden, or gone with an undo, a new project or a load. Any left click that is
  not on a label deselects it (`handleCanvasTap`'s door, beside the rename), and so does Esc. ⌫ / ⌘C / ⌘V / ⌘D do
  nothing with a selected row (a row is deleted from the flag button's menu).
  **⌘R renames the selected row**, after an object or a mark (`RenameShortcutRoute` gains `markerLane`, last in
  line); the right click on a label opens « Rename… » (`menu.context.rename`, no key equivalent shown), a
  separator and the colour grid that sets the row's default. **The double click on the label no longer renames.**
  `renameMarkerLane` pushes no undo when the name does not change.
  Verified with no screen: a Debug build after each of the four commits, with no new warning;
  `tools/test_marker_band_gesture.swift` and `tools/test_rename_shortcut_route.swift` (the rename route, 40
  assertions). **Written and NOT RUN**: the « marker row selection » block of `tools/scenario_markers.py`
  (`marker_lane.select`, `selected` in `marker_lane.list`, target `marker_lane` of `debug.rename_shortcut`, the
  exclusivity both ways, the release on hide / remove / undo, the undo of a rename) — the campaign belongs to the
  test agent. New command: `marker_lane.select`.
  **Not seen on screen, nor felt**: where the label sits and its outline (the headless run has no view); a region at
  0 s taken, dragged and cropped by hand; the click on a label that selects and the click elsewhere that lets go;
  Esc; ⌘R at the keyboard; the right-click menu and its grid; the double click doing nothing; how the name's
  retreat feels on the right. Known costs, unfixed: a mark under the label, at the right edge of the viewport, is no
  longer grabbable there (one scrolls); the hover over a label still shows the grab cursor of a mark hidden under it;
  the tooltip of the dot (`markers.lane.color.help`) is inert now that the label takes no hit.
- **Aux to aux sends (lot C, 6 December 2026)** — branch `feat/aux-to-aux` (off `main` 4400538b), NOT merged, nothing
  pushed; session format **42** (no migration: nothing is rewritten, a build before 42 keeps such sends written and
  silent); engine patch **`0053`** (`objekat-aux-to-aux-0053`), published on the fork since. Plan and journal: `docs/plan_retouches_2026-12-06_C_aux_vers_aux.md`; the test:
  `tools/scenario_aux_to_aux.py` (written, NOT run).
  **What changed.** An aux sends like any object (cards in its signal view, "Send to…", position, plugins on the send,
  automation, copy / paste, cut — the right half of a cut aux carries copies of the sends). The `isAux` filters of the
  model, the bridge topology, the hand and the API are lifted. **Under the Aux tool an aux block has NO send button by
  default** (a rare use must not clutter it): the buttons appear as soon as the aux holds a send entry (made from "Send
  to…" in the signal view) and the aux-to-aux wire leaves the first of them, like any object's; the last send removed,
  they go (`SoundObject.showsSendButtons`, read by `sendToolAuxes`, the three sites of the timeline and the hit-test).
  The "Send to…" menu, the card refusal text, `send.list`'s `available_auxes` and the pick read `sendOfferAuxes`. The
  refusal `auxSource` is gone for sends (key and text removed; it stays for a sidechain key).
  **The rule (`BridgeScope`)**: an aux reaches the auxes of its own stem or of the Main, and ONLY of a group of its own
  level or ABOVE it (`auxDescends` refuses the other way, so the order between two auxes is always a plain level
  order and never needs a rank); a loop is `cycle` as for any send. The aux-to-aux order of two siblings is an explicit
  engine edge of weight 0 (no rank, no gate) carried by `0053`: an `ObjAuxReturnNode` waits for the auxes of its level
  whose chain feeds it (Kahn order, ties by the model's order; a loop that the plan never lets through is ignored with a
  DBG, never a blocked graph). With no aux-to-aux send the graph is the one of `0039`, node for node.
  **Solo**: an audible sender opens the auxes it sends to, an aux included, a directly soloed one too (fixed point):
  soloing A also lets B be heard, and what B feeds. The solo of B hears the whole chain that ENDS in it (wet only,
  upstream closure in `wetListening`), and what B feeds.
  **Verified** (test campaign of 7 December): the null test (no aux-to-aux send) is byte-identical to `main`, and
  0053 is proven NECESSARY (without it AA1 is silent, non-deterministically). **NOT SEEN**: the buttons and the wire
  of an aux under the Aux tool, the signal view of an aux.
  **Infinite aux / group, lot H (9 December 2026, branch `fix/infinite-aux-send-button`, NOT merged)**: the band of an
  INFINITE bus (`InfiniteBusBandView`) now carries the Send tool's knob column — the same `ToolSendLayer`, laid at the
  LEFT edge of the band (`sendColumnsLayout` convention, 60 px a column), following the scroll since the band is set on
  the visible window. Before, an infinite aux that sent (and every infinite GROUP) showed no button and no wire, but
  kept PHANTOM wheels on its old stored window (`sendClipHits` read `startTime`/`duration`). ONE definition of the band's
  span, `Timeline/InfiniteBusBandGeometry.span(scrollX:viewportWidth:)` = `(scrollX + 3, max(80, viewport − 6))`, read by
  the view, by `sendClipHits` (hit-test) and by `drawSendLinks` (the wire's start); `clipRect` is NOT changed. Test:
  `tools/test_send_columns.swift` (band geometry) and AA14b of `tools/scenario_aux_to_aux.py`. NOT SEEN: the column,
  its wire and its gestures on an infinite band.

- **Tabs, INC2 — paste into a brand-new tab, and the other clipboards (lot G, 9 December 2026)** — branch
  `fix/paste-new-tab` (off `main` f8f725d2), NOT merged, nothing pushed; no session format change, no engine patch.
  Plan: `docs/plan_retouches_2026-12-09_G_collage_onglet_neuf.md`; the test: `tools/scenario_paste_new_tab.py`.
  **Three causes, all in the same corner.** (1) `copyTimeSelection()` never called `clipboardDidChangeHook`
  (only `copySelected()` did), so ⌘C / ⌘X over a ZONE hoisted nothing: a new tab pasted nothing, or the OLD
  objects of an earlier copy, and an existing tab went down the ordinary `paste()` with the source's raw ids.
  (2) ⌘T (`newProjectDiscardingChanges`) emptied the local clipboards, where a tab SWITCH keeps them
  (`preservingClipboard`): `Workspace.newTab` now passes `true` (safe: in a new tab the hoisted record always has
  another origin, so `paste()` goes through `CrossProjectImport` and never reads a raw id); `project.new` and the
  New menu still empty them. And the API's `clipboard.paste` refused on `vm.clipboard == nil` BEFORE the hook:
  it also accepts `crossProjectPastePendingHook` now (a record hoisted from another tab). (3) A plugin-card /
  send selection (`selectedPluginHostID`, `selectedSendSenderID`) survived ⌘T and swallowed ⌘C / ⌘V in the new
  tab (branch `plugins`, nothing pasted): `newProjectDiscardingChanges` calls `clearObjectBoundTransientState()`
  — for ⌘T AND for `project.new` in the same tab (Q8).
  **A zone pasted across tabs comes back as a zone (Q1).** `CrossProjectImport.Clipboard` gained
  `selectionDuration` / `lanes` (optional, defaulted); `pasteCrossProjectPlan` ends in `paste()`'s own state
  (selection recreated over the pasted span, on the lanes shifted by the caret's).
  **Where a clipboard comes from.** `ClipboardKind` (objects, midiNotes, automation, plugins, sends);
  `clipboardDidChangeHook(kind)` is called by the six copies, `clipboardIsForeignHook(kind)` asks at paste time
  whether it was filled in another tab. `Workspace.clipboardOrigins` keeps the tab; when a tab's document is
  REPLACED in place (`replaceActive`, `open(inNewTab: false)`, `reopen`) its origins become a sentinel
  (`replacedDocumentOrigin`): the same tab no longer means the same project. NOT covered: `project.open` over the
  API (it goes through `vm.loadProjectAsync` directly, a gap that only matters for the sidechain keys).
  **What a foreign clipboard changes.** Notes (`midiPasteTargetClipID`): no repli on `sourceClipID` (a Save As
  sibling holds a clip of the same id) — the target stays the focused piano roll, else the selected MIDI clip,
  else nothing. Plugin cards (`pastePlugins`): a COLD clone (`coldCopy`, the state frozen at the copy, nothing read
  off the engine) and the sidechain key dropped (Q4), as `CrossProjectImport.remapSidechain` does. Sends
  (`sendPasteJobs`): the mini-chain's sidechain keys dropped; an aux the target lacks is still ignored
  (`laid: 0`, a beep, no undo point of its own, no aux created — Q5). ⌘V with only cards copied and no host
  chosen stays on the objects (Q6). The automation clipboard needed nothing.
  Verified with no screen, Debug build of the worktree, a fresh headless instance per suite:
  `tools/scenario_paste_new_tab.py` (new) 46 assertions ALL PASS (N1–N12 zone and objects into a new tab,
  M1–M3 notes, A1–A2 automation, P1–P3 cards, S1–S2 sends, Q8); `tools/test_cross_project_import.swift` 110/110
  (two new assertions on the zone fields); non-regression, each on its own fresh instance: `scenario_cross_paste.py`
  40, `scenario_tabs.py` 106, `scenario_fxlink.py`, `scenario_plugin_selection.py` 127, `scenario_midi_clipboard.py`,
  `scenario_automation_clipboard.py`, `scenario_consolidate_variant.py`, `scenario_families.py` 313 OK,
  `scenario_bridge_sends.py` 1775 OK: all pass. `scenario_group_comments.py`: all pass but T37, which needs the
  instance launched with `--diag-log` (not a regression). `scenario_send_clipboard.py`: 2 failures
  ("an aux is not a target", "an empty paste leaves no undo point") that predate this lot — the aux-to-aux sends
  of lot C made an aux a valid send target and the scenario still assumes it is not; to be fixed in that scenario.
  **A trap for the next test on a Debug build**: the FIRST `tab.new` of a process takes minutes (every
  `@Perceptible` read symbolicates a call stack in `PerceptionRegistrar.isInSwiftUIBody`; the first lookups in
  `objekat.debug.dylib` are very slow, the following `tab.new` are instant), so a client timeout under ~10 minutes
  fails on a healthy app. A Release build has no such check.
  **Not seen on screen**: ⌘C / ⌘V by hand across two tabs (a zone with the caret in another lane, a card with a
  sidechain, a note in a piano roll), the zone re-drawn after the paste, and the beep of an ignored send.

### A parked project

`claude/tracktion-au-seamless-swap-j2t708` — "switching an FX with no seam". One unmerged
commit, laid on 19 August: plan a **rebase**, not a blind merge. It is now **local only** —
it left the remote when the history was squashed — and it shares no ancestor with the
published `main`, so a cherry-pick is the likely tool rather than a merge.
[[tracktion-au-seamless-swap]].

---

## macOS 12 compatibility (deployment target 12.0, universal arm64 + x86_64)

`main` builds for **macOS 12.0** and ships a universal Release (since the merge of `feat/macos12-intel`, November 2026;
the study and the decisions D1–D15 are in `OBJEKAT - claude project/docs/plan_macos12_intel.md`). The build refuses what is
too recent and unguarded; it does NOT see the four traps below, which are silent on a Mac 14+ — so the rules are:

- **Observation is `Perception`** (`import Perception` in the file itself — `MemberImportVisibility` is on): `@Perceptible`,
  `@PerceptionIgnored`, `@Perception.Bindable`, `withPerceptionTracking`. Never `@Observable` / `@Bindable` /
  `@ObservationIgnored` / `import Observation`. On 14+ it delegates to Observation, so nothing changes there.
- **Every `body` that reads a Perceptible object** (the view-model, the session, the workspace, a `.shared` store,
  `\.synopticLevels`) is `var body: some View { WithPerceptionTracking { … } }` — and so is every closure SwiftUI
  evaluates OUTSIDE the body: `GeometryReader`, the rows of a `ForEach` in a lazy container, `.popover` / `.sheet` /
  `.contextMenu` content, `ScrollViewReader`. A miss is silent on 14+ and a view that never refreshes on 12/13 (Debug
  log: "Perceptible state was accessed"). A `Canvas` captures VALUES only (read in the body, `let x = vm.x`). A
  `Binding(get:)` handed to a `.popover(isPresented:)` must capture a value read in the body, not read the model.
- **Never reuse a SwiftUI name that is newer than 12**: use the helpers of `objekat/Shared/Compat/` (`onChangeCompat`,
  `onKeyPressCompat` + `KeyCompat`, `CompatClock` / `CompatDuration` / `Task.compatSleep`, `scrollDriverCompat` /
  `ScrollPositionCompat`, `onLocatedTapCompat`, `onContinuousHoverCompat`, `onGeometryChangeCompat`, `CompatSymbols.name`,
  `UnevenRoundedRectangleCompat`…). A shadowing overload makes the type-checker give up on `TimelineView.body`.
  `KeyEquivalent` is `Equatable` only from macOS 14: compare `KeyCompat`, never `press.key ==` on a native `KeyPress`.
  SF Symbols newer than 12 go through `CompatSymbols.name(_, fallback:)`.
- **Command-line builds pass `-skipMacroValidation`** (the Perception macro; Xcode's GUI asks "Trust & Enable" once).
  `tools/release.sh` does.
- **`tools/check_macos12_compat.sh`** greps what the build cannot see (forbidden tokens, `KeyEquivalent ==`, SF symbols newer
  than 12 against the system's `name_availability.plist`, an unwrapped body reading a Perceptible object — a heuristic with a
  commented exception list). `tools/release.sh` runs it first and stops on a finding. Run it before committing UI code.
- Debug a build on a real macOS 12 and read `log stream --predicate 'eventMessage CONTAINS[c] "Perceptible state was accessed"'`
  while walking the UI before saying "it works on 12": nothing on a dev Mac replaces it. `OBJ_FORCE_LEGACY_BUILD`
  (Swift flag, Release arm64) forces the fallback paths of the Compat layer on a recent Mac.
- **Video preview** (`objekat/Video/`): `CAMetalDisplayLink` is macOS 14+, so below it — and under `CompatPolicy.forceLegacy` — the
  preview runs on a `CVDisplayLink` (`VideoDisplay`, `CVLinkClock`); never `Synchronization` / `Atomic` (macOS 15: the clock's
  anchor is an `os_unfair_lock`, and `otool -L` must show no `libswiftSynchronization`); a Metal TEXTURE is `.managed` + a blit
  `synchronize`, never `.shared` (invalid on Intel GPUs). The picture's fades and silence follow the sound's (`video.layers`). A crossfade between two pictures is opacity (incoming one in front); picture against sound is refused (`mixedMedia`).

## Permanent points of attention

- **Crash or reported problem: run `python3 tools/diag_latest.py`** (sessions in
  `~/Library/Logs/Objekat/sessions/`; `list`, `show <session>`, `--oslog`). Crash ou problème
  signalé : lancer `python3 tools/diag_latest.py` ; sessions dans `~/Library/Logs/Objekat/sessions/`.
  The journal is off by default (menu OBJEKAT ▸ Diagnostic); the app only writes it, the script reads
  it. Format and `diag.*` commands in `OBJEKAT - claude project/docs/command_api.md`.
- **No visible sentence lives in a `.swift`.** Every interface text goes through `L("key")`
  (or `Ln("key", n, …)` for a singular/plural), and the keys are SYMBOLIC —
  `export.panel.title`, never the sentence. The values live in
  `objekat/Resources/Localizable.xcstrings`; `tools/i18n/xcstrings.py check` says what is missing,
  `orphans` what is no longer used — and `check` also compares the `%@` / `%d` of one language
  against another: a translation that has not got the same ones reads the argument stack askew.
  A missing key shows as it is: the oversight is visible. The vocabulary is fixed by
  `docs/glossary.md`.
  What does NOT go through it: the `NSLog`s, the perf labels, the session file's header, and everything
  the command API returns — that is a machine contract, it stays in English and monolingual.
- **A literal inside a `Text(…)` is a translation KEY, not a string** — and Xcode pours it into
  the catalogue by itself. SwiftUI types `Text("infini")` as a `LocalizedStringKey`: it looks the
  word up, finds nothing, and displays it as it is. It works — in all three languages, which IS
  the bug, and one that only shows the day the interface is read in English. Then Xcode's
  extraction harvests every such literal at build time and WRITES it into the catalogue: a
  `Localizable.xcstrings` that changed with no session having touched it comes from a build
  launched in the IDE. The cost is not tidiness, it is that `check` then reports those keys as
  untranslated for ever, and the one real oversight hides among the noise. Three fixes, sorted by
  a single question — does this text mean anything to translate?
    - yes (`infini`, `crop`) → `L("key")`;
    - no — a glyph (`—`, `⌘`, `›`), a unit (`dB`, `%`, `bpm`), a number or a format
      (`"\(n) dB"`) → `Text(verbatim:)`, which says "this is a `String`, show it as it is";
    - a label deliberately left empty (`TextField("")`, `Picker("")`, `Toggle("")`) →
      `TextField(noLabel, …)`: a `String` variable picks SwiftUI's `StringProtocol` overload
      instead, so no `LocalizedStringKey` is ever formed. Nothing changes on screen — what
      changes is which overload Swift resolves to. Same trap and same fix for
      `Label("\(prefix)\(name)", systemImage:)`, which yields a `%@%@`.
  A format is the dangerous one: `"%lld dB"` is a template with a hole in it, and a translation
  that loses its `%lld` makes `String(format:)` read the argument stack askew.
- **`--language=fr|en|es`** forces the language for one launch (a volatile argument domain, nothing
  is persisted); `app.info` returns `language`.

- **Every test launch goes through `--no-recent`** — an `--exec` scenario, an `--api` socket, or a trial
  by hand in the app: a test's throwaway projects have NO business in "Recent
  projects", which keeps only ten and loses that many of the user's real projects. The flag
  holds with or without `--headless`; `app.info` returns `records_recent_projects` to check
  the instance being driven BEFORE having it open anything at all. The same spirit for everything
  persisted outside the project: a test does not write into the user's settings.
- **OBJEKAT is under the AGPLv3** (`LICENSE`, `NOTICE`, copyright Nicolas Vair). The Affero clause
  is inherited, not chosen: Tracktion cannot run without JUCE, and the free option of JUCE 8 is
  the AGPLv3, which the GPLv3 §13 bridge carries over to the whole. The practical consequence
  for a session: **every new dependency must be AGPLv3-compatible** — no MIT-only-in-appearance
  library whose transitive dependencies are not, and nothing under a licence that forbids
  redistribution. In doubt, ask rather than add.
  The legal notice an interactive programme owes its user (copyright, absence of warranty,
  licence, where the sources are) sits at the HEAD of `objekat/Resources/Credits.rtf`, which the
  "About objekat" panel shows. `INFOPLIST_KEY_NSHumanReadableCopyright` was REMOVED on 17 October
  2026 (the panel printed it under the credits, a duplicate that read oddly). It does not go
  through `L()`: a legal notice is not translated lightly. Keep it in English and in step with
  `NOTICE`.
  The same panel shows `objekat/Resources/Credits.rtf` (third-party components, licences, links; English,
  no hardcoded text colour so dark mode works) — keep it in step with `NOTICE` too, which ships in the
  bundle along with `LICENSE`. `CFBundleVersion` is the commit count (`git rev-list --count HEAD`), written
  into the PRODUCT's Info.plist by the "Build number" Run Script phase (`tools/scripts/set-build-number.sh`,
  before the signature; user-script sandboxing is off for the target; falls back to
  `CURRENT_PROJECT_VERSION` without git, never fails the build). `MARKETING_VERSION` stays manual.
- **The engine comes down on its own since 3 September 2026** — `git clone --recurse-submodules`
  and nothing else. The submodule points at the fork `nicolasvair/tracktion_engine_for_objekat`,
  which carries `objekat-patches-3.5`; `modules/juce` stays on the official `37c894f83d3`. Before
  that, the gitlink named a branch pushed nowhere and a third-party clone got `upload-pack: not
  our ref`. The consequence for a session: **after any engine commit, the branch has to be pushed
  to the fork and the gitlink realigned** (`tools/publish-engine-forks.sh`), otherwise the clone
  breaks again for everyone but this machine. `engine-patches/3.5/` is now the safety net rather
  than the way in — `tools/rebuild-engine.sh` reconstitutes everything. The procedure and the
  traps: `INSTALL.md`.
- **The project signs ad hoc, with no development team, and that is deliberate.** `DEVELOPMENT_TEAM`
  is empty and `CODE_SIGN_IDENTITY` is `"-"` so that anyone can build with no Apple account. A
  team ID committed into `project.pbxproj` would stop every contributor at the signing step. If
  Xcode writes one back in (it does as soon as you touch Signing & Capabilities), **do not commit
  it**. The entitlements are hardened-runtime exceptions for hosting plugins, and need no
  provisioning profile — verified, they survive the ad-hoc signature.
- **With `--headless`, NOTHING may open a window** — and the trap is that opening one is a SIDE
  EFFECT of a gesture that is about something else: adding a plugin opens its editor, so a plain
  `plugin.add` from a script put a plugin's UI on the screen of whoever was working (found and
  fixed 14 September 2026, a built-in `4bandEq` added by `scenario_families.py`; the API's own
  contract had said "no command opens a plugin editor" since day one, which is exactly how nobody
  noticed). The guard is at the TWO functions that open an editor — `openPluginEditor` and
  `openBuiltInPluginEditor`, through `EditViewModel.hasInterface` — and not at their callers: a
  guard at each caller is a guard the next caller forgets. Anything else that shows a window has to
  do the same.
  It can be VERIFIED with no screen: `CGWindowListCopyWindowInfo` filtered on the headless process's
  pid must return an empty list (`python3 -c "import Quartz; …"`, no permission needed, unlike
  System Events).
- **Launch arguments as `--key=value`** only — an orphan argument starts the
  app with NO window, silently.
- **Visual and aural verification belongs to the user.** I verify what can be verified with no
  screen (a build + a headless CLI test), then I say explicitly what has NOT been seen or heard.
  No testing by screenshot, no reading meters. An export re-read in the CLI is in
  **24 bits**: re-reading it as `int16` makes it look like time stretched by a factor of 1.5.
- **A letter shortcut read from `event.characters` loses ⌥.** macOS composes: with ⌥ held, the C
  key gives `"ç"`, not `"c"`. The `case` never matches, the key goes back unconsumed and AppKit
  **beeps** — and the beep is only the symptom: no ⌥+letter shortcut is reachable at all, which is
  how the Cut tool became unreachable under ⌥, i.e. exactly the ripple-cut gesture (found
  9 September 2026). The fix is NOT to read the whole switch from `charactersIgnoringModifiers`:
  that also undoes ⇧, and ⇧ is what MAKES `<` and `>` on most layouts. A **letter** is read without
  its modifiers, **punctuation** with them. Same family of trap as the digits, which are identified
  by their PHYSICAL keyCode because AZERTY needs ⇧ for them — other remedy, same lesson: what a key
  MEANS and what it TYPES are two different questions.
- **An arrow key is NEVER "bare": macOS stamps it `.function` + `.numericPad`** (`0xA00000`), and
  caps lock leaves its own flag on besides. So `flags.isEmpty` as the test for "no modifier held" is
  false for ↑ ↓ ← → whatever the hand does — the branch never fires, the key goes back to AppKit
  unconsumed, and it BEEPS (found 15 September 2026, on the ↑ / ↓ that slide the time selection; and
  the beep is the same one the ⌥+letter trap makes, one family of bug up). The test is an EMPTY
  INTERSECTION with the modifiers a hand actually holds: `flags.intersection(heldModifiers).isEmpty`
  (`TimelineKeyHandler.heldModifiers` = ⌘⇧⌥⌃). Lesson shared with the ⌥+letter trap: a key that
  beeps has been consumed by nobody — read the condition before the body.
- **Never lay a cursor with `NSCursor.set()` / `push()` / `pop()`** — go through
  `objekat/Shared/CursorClaim.swift`. It does not hold otherwise.
- `toRawUTF8()`: always on a local `juce::String` variable, never on a temporary.
- Thread safety: Tracktion mutations from the main thread only.
- Rendering: do not modify the Edit during an export.
- **A slow gesture is almost always an AudioUnit instantiation on the main thread** —
  not the view, not the graph, not the undo. All three have been measured innocent. And an AU
  CANNOT be instantiated off the main thread: it is a JUCE constraint, measured.
- Timeline performance: ZStack+offset is fine up to ~100 objects, a Canvas is required beyond that.
- `NSEvent.addLocalMonitorForEvents`: a `@State` token, removed in `.onDisappear`.
- **A session JSON edited outside the app must mint FRESH ids for every copied plugin, container or
  bin block.** A plugin id is the engine's key for ONE instance: the same id under two hosts makes the
  last chain compiled steal the instance from the others (they play dry, silently). The load DETECTS it
  and offers a repair (the alert's Repair, or `repair_plugin_ids` on the API) — it never repairs on its own —
  and the engine refuses to steal, but the file should not carry duplicates: the `_readme` states the rule,
  and `project.load_status` hands a fixing recipe (`plugin_id_report`). `debug.plugin_id_audit` says whether
  a live project holds any.
- **A click that makes a window key is THROWN AWAY unless the view under it accepts it** — and no
  SwiftUI view does (`acceptsFirstMouse` is false by default). So any window of ours opened beside
  the main one — a plugin editor above all, JUCE's or our own — costs the next click made back in
  the main window, spent on nothing. The remedy is laid once and app-wide in
  `Shared/FirstClickThrough.swift`: a local monitor makes the clicked window key BEFORE the event
  is dispatched (a monitor runs inside `NSApp.sendEvent`, ahead of the window's `sendEvent:`) and
  returns the event untouched. It holds only while the app is ACTIVE, and leaves panels and modals
  alone. Nothing to do when adding a window — but everything to know the day a click is lost again.
- The sources in `objekat/` + the Xcode project `objekat.xcodeproj`; the documentation in `OBJEKAT - claude project/`.
- SourceKit's "Cannot find type … in scope" diagnostics = false positives (isolated indexing);
  only `xcodebuild` is the authority.
- Timeline blocks = pure presentation; tap/drag/click resolved geometrically by the parent canvas
  (`TimelineView+TapHandler`).
- **A file memory-mapped on a volume that is forcibly unmounted = `SIGBUS`** (Tracktion's
  `AudioFileCache` / `BufferedAudioFileManager` map WAV, FLAC, MP3…). Engine patch `0054` +
  `OBJEngineBehaviour::canMemoryMapAudioFile` (`OBJEngineCore.mm`) keep the mapping to the boot disk only:
  never bring a map back outside it. The rest — releasing the objects of an ejected volume and relaunching
  them at the remount — is `EditViewModel+VolumeEject` (invariant: an object whose volume is offline has
  NO engine clip). A DiskArbitration approval callback runs on its own queue and must answer within ~2 s.
  Removing a clip does NOT close its file by itself: the REPLACED playback graph (whose nodes own the readers)
  stays alive in `LockFreeObject`'s pending slot until the next graph push — the second part of engine patch `0054`
  (`releaseStalePlaybackGraph`) frees it, and the eject approval calls it while it polls the descriptors.

- **Comments behave like objects** (9 December 2026, lot I, branch `feat/group-comments-as-objects`, plan
  `docs/plan_retouches_2026-12-09_I_commentaires_objets.md`, option A, session format 43 UNCHANGED). A comment is a
  BOX of the same rank as an object for everything that is about space and time, and stays out of everything that is
  about matter (it never enters `selectedIDs`: the selection keeps `selectedAnnotations` for it). **I1** one
  rectangular rule for both: `TimelineFootprint` / `FootprintRules` (pure, `Shared/`) + `EditViewModel+Footprints`
  — rubber band, ⇧-click extension, ↑/↓ and ⌘A take the comments the rectangle ENCLOSES; constants in `CommentRules`
  (`commentsAreSnapTargets`, `selectAllTakesComments`, `commentRowsBlockWindowChange` = false). **I2** ONE move gesture:
  the body of a comment starts `beginMoveFromComment` → `MoveDragState.heldComment` (ids may be empty), shared commit
  `commitSelectionMove` (drag release AND `debug.move_drop`): snap on the two edges of the held box (`snapMove`),
  comment edges are snap targets for everything, ⌥ copy, floor at 0 over objects AND comments, frame decided at the
  release, insertion between two rows for comments alone (Q-I7, `laneInsertionPlan(... carried:)`). `CommentDragState`
  only crops now. **I3** a ZONE is carried like any other, comments included (`EditViewModel+TimeSelectionTranslate`:
  `beginTimeSelectionTranslate` / `commitTimeSelectionTranslate`, DEBUG `debug.timesel_translate`; a comment grabbed
  inside a zone that starts in it starts the zone's translate). **I4** ripple and insert time work by ROWS
  (`RippleRow(parent, lane)`): the comments of the SELECTED rows slide, an unselected comments-only row does not block
  a group's window change (Q-I8); from the ruler a comment moves ONCE (`skipTimelineComments`, the timeline's comments
  are already moved wholesale with the markers); ⌥⌫ on comments ALONE ripples their span (`rippleDeleteSelectedComments`,
  Q-I2), a MIXED ⌥⌫ is rippled "like an object" too (user decision of 9 December, replaces Q-D5: O 0–1 s, C 2–4 s, X at 6 s, O and C selected → X arrives at 3 s; `rippleDeleteSelectedObjects` takes the selected FREE comments as spans, same last-to-first order and scope; a comment a selected group carries goes with the group). **I5** a window-only cut COPIES the comments into
  both halves (right half: fresh ids) and `group.heal` gives the original back (`TimelineComment.joined`, pure: a
  twin = same row, start and length; the half whose window shows the note supplies the text); the part of a comment
  outside its group's window is veiled like a child's (`PlacedComment.window`, `comment.list` `masked`) — and, like the
  children since 19 October 2026, the veil is only a DIM, still grabbable: ONE switch, `LaneClip.veilIsInert` (false),
  turns both inert (**this replaces D2 of lot D "a comment is always drawn" only for the dim**). **I6**
  `CommentCrop` (pure): several comments cropped by one edge, same delta for all, the tightest holds
  (`cropComments`, `comment.crop {ids, edge, dt}`); an object's trim/resize in a mixed selection crops the selected
  comments by the same delta, one undo (`commitEdgeTrim`, DEBUG `debug.trim_drop`; the comments change at the release,
  no live preview). Not done to a comment: the cutter (Q-I3), the overlap resolution. Tests:
  `tools/scenario_group_comments.py` (T40–T57), `tools/test_group_comments.swift` (U7–U9). **Left to see on screen**: the
  hand gestures (comment body drag, ⌥ copy, ghosts, insertion line, the zone grabbed from a comment, edge crop of several),
  the veil on a comment across a group's window, the snap feel, the object trim cropping the selected comments (no
  preview).

- **A regions export in the background pins nothing; the window opens on the whole project** (18 December 2026,
  branch `fix/export-background`). `runRegionsExport` with `renderInBackground` freezes the project ONCE at the launch
  (`freezeExportSnapshot`, every region's range in one copy, released by `finishExportBatch`) and the batch's `source`
  is that `.snapshot`: tabs, New and Open are free, an edit during region 1 does not reach region 2. A DIRECT batch
  still reads the live Edit and pins it. So `rendersFromSnapshot` no longer means "of the queue": that is
  `queueItemID != nil`. A video batch freezes its picture beside the copy (`exportBatchVideoFrame`).
  `openingRangeMode`: a loop zone alone no longer opens the window on IN-OUT (it exported the loop instead of the
  piece); only a stored "in-out" does. `launchToken` (= `projectLoadToken`) on the job and the batch: the window brought
  back from another tab offers THAT tab's settings. The journal has a `RENDU` category (5 letters at most): scope and
  range at the start, the file's real length at the end, `ÉCART` when they differ.
  Test: `tools/scenario_export_background.py` (Debug build). **Not seen on screen**; the video batch not exercised.
- **Infinite buses, exact edges and zones** (19 December 2026, branch `feat/duplicate-time-infinite-aux`). ⌥⌘D is
  called "Duplicate time". **A zone never copies an infinite bus** (`makeTimeSelectionFragmentsCapturing`: ⌥⌘D, ⌘D,
  ⌘C, ⌥ drag): its stored window is a leftover and used to make a second bus whenever the zone met it. The content of
  an infinite group is copied INSIDE it — open, by its rows; folded, by `duplicateSelected` (`joinCopyZone`), for ⌥⌘D
  and ⌘D only: ⌘C and the ⌥ drag of a zone do not see a folded infinite group's content. Delete time closes up the
  inside of an infinite group too, and shortens an infinite bus's curves (`rippleInfiniteBus`). **Join on an exact edge**: duplicating a zone that a group /
  aux covers and ends WITH offers to join, and lengthens it (`blankOpensInside`, `zoneStart`); INSERT time at an
  object's end still leaves it alone. **Several infinite buses move as one block**: grabbing one carries every
  top-level selected object, rows only (`infiniteBlockIDs` / `infiniteBlockLanding` / `moveInfiniteBlock`, the single
  bus's rule now included); the buses met take the rows left; refused whole if an infinite bus would cover matter.
  **The stored window of an infinite bus never counts**: carried with a clip it changes rows but not time
  (`timedStarts`), a zone carried without ⌥ leaves it, ⌥⌫ on objects takes no span from it, `_resolveTopLevel` ignores
  it both ways (a clip dropped on its row used to cut it in two). After a change of row it gets a row of its own below
  what it meets (`giveInfiniteBusesOwnRow`, the paste's rule).
  Test: `tools/scenario_duplicate_time_infinite.py`. **Left to see on screen**: the drag, its refusal, the question.

- **Locked editor windows** (18 December 2026, branch `feat/plugin-window-lock`, session format 52). A padlock beside
  the close button of every editor window (native, built-in, ARA, image effect: ONE view, `EditorLockButton`). Esc and
  f + H pass over a locked window; with only locked ones open, Esc deselects. `ProjectDocument.editorLocks` = editor id
  → top-left corner + `open`, beside the plugins (a copy is not locked), outside the undo. Pure rules in
  `Shared/EditorWindowLock.swift`, the rest in `EditViewModel+EditorLocks`. The place follows the hand
  (`NSWindow.didMoveNotification`, one observer) WITHOUT marking the project modified; locking and unlocking do. Screen
  gone: the nearest one, the stored place kept until the hand moves the window. Open ones reopen at their place after a
  load or a tab return (`lockedEditorsHeldOpen` carries "open" while no window exists, headless included). A batch
  opens them at their place, the mosaic lays the others. A window with no remembered place is born centred on the screen
  one CLICKED on (it was always the main one). Tests: `tools/test_editor_window_lock.swift`,
  `tools/scenario_editor_locks.py`. **Left to see on screen**: the padlock, two screens, unplugging one, the reopening.
- **A MIDI clip is a window on all its notes; "Réunir" joins any kind** (19 December 2026, branch
  `feat/midi-join-trim`, session format unchanged). Every piece made of a MIDI clip (cut, zone copy / hole / carve, deep
  group cut, trim) goes through ONE function, `EditViewModel.midiPiece` (`EditViewModel+MidiWindow`, pure rules in
  `SoundObject/MidiContentWindow`): ALL the notes shifted into its frame, those outside `[0, length[` masked — pulling an
  edge out gives them back. Anything new carried by a MIDI clip (a CC, a pitch bend) must be shifted and joined THERE. A take of a
  recording through a loop keeps its window on the shared sequence; whatever makes it stop following it (a note edit, a loop, a paste
  into another project) first absorbs the whole capture (`absorbingMidiSequence`). ⌘A in the roll takes the shown notes only.
  **Looping MIDI clip**: the pattern stays anchored when the head moves, so IN may be negative; the engine range starts at 0
  at the least, hence `engineLoop` lifts notes and bounds and gives a PHASE, laid on the clip's offset (`_midiLoopPhaseMap`,
  `offsetOfMidiClipForKey:`). `disableLooping` rewrites length and offset: the position is put back after it.
  **Réunir** (`EditViewModel+GroupHeal`, its header has the rules): groups, MIDI, auxes, continuous audio; gaps stay silent;
  the left one's settings win; a curve only the right one had is kept. Tests: `tools/scenario_midi_join_trim.py`,
  `tools/test_midi_content_window.swift`. **Left to see on screen**: the menu and its tooltips, a looping MIDI clip under the trim hand.

---

- **Monitoring a group** (22 December 2026, branch `feat/group-monitor`, engine patch 0059). The speaker right of a
  zone's [ o ] (`RecordZoneIcon.monitorRect` / `drawMonitor`, accent disc when on; none when the block is too narrow;
  NOT headphones, those are solo) plays the zone's input, audio or MIDI, LIVE through the group's real chain (FX or
  instrument, fader, stem, Main) at the session's latency. Heard only while the playhead is inside the group, playing
  or stopped. Its own switch: it does not arm, does not replace the Inputs tab's listening (both on = both heard),
  several groups may play one input, takes keep playing, the recording stays raw, no render contains it. Clicks follow
  the [ o ]'s rules (selection, double-click gives back). `EditViewModel.monitoredGroupIDs` is SESSION state like
  `armedGroupIDs`; `syncGroupMonitors()` (`EditViewModel+GroupMonitor`) pushes the set through
  `OBJEngineCore.setMonitoredGroups:`, which only names devices on the ContainerClips; whatever recreates a container or
  the input devices must end in the bridge's `syncGroupMonitors` (today: `updateGroupWindow:`, `syncInputMonitors`).
  API `rec.monitor {group | groups, on}`, `rec.status.monitored` / `monitored_live`; `tools/scenario_group_monitor.py`.
  Known gap: for a zone NESTED in a group, a transport loop ending exactly on the zone's end cuts a held key at each
  pass (the top-level zone keeps it). Not seen on screen.

- **A render waits for its reversed sources** (22 December 2026, branch `fix/inversion-rendu`). Consolidating,
  rendering an object alone or exporting in the background right after a reversal wrote the sound the right way
  round: a render clone adopts the reversed copy only if it is already made (patch 0044). `OBJReversedSourceWait`
  (`OBJEngineCore.mm`) now holds the render until the copy is there, without blocking the main thread.
  `tools/scenario_reverse_then_render.py`.

- **An export keeps the sends' fades and silence; a bus can be keyed by its own object** (23 December 2026, branch
  `fix/export-envois-cles`, engine patch 0062). Two faults found by comparing the app with the Rust engine prototype.
  (1) A render on a COPY (background export, queue, consolidation) lost what a send holds outside the tree: its gate
  (a child of a muted group was heard through its aux) and the window-fade it follows (input, pre-fader, in-chain
  sends and sends with plugins ignored the object's fades and window). `OBJSendLink`, frozen in `OBJExportSnapshot` next
  to the trims. (2) A stem or the Main keyed by one of its own objects was never compressed, playback included
  (`plan_sidechain.md` believed the data order was enough). **Exports, consolidations and, for (2), the playback of
  the projects concerned sound different from before.** Consolidations already written keep their old wave.
  `tools/scenario_export_sends_keys.py`. Not heard.

- **The end of a group is no longer cut by the latency of what it holds** (28 December 2026, S-MIX-30, engine patch 0067,
  first written as 0063 on 23 December). A group holding a plugin with latency lost that many samples at its end, also when
  the plugin sits in a child's send. The Rust engine never had the fault. Trap met while laying it over 0064: just after a loop
  goes back to its start, a late send still delivers the END of the previous pass, so a time in the past is found by folding again
  at each level, never by a subtraction (`ContainerFrame::materialPosition`). `tools/scenario_group_end_latency.py`. Not heard.

## History — where the current model comes from

Condensed; the detail is in `architecture_decisions.md` and in the memory notes.

- **July 2026 — the "sound objects" rework** (renamed "consolidated objects" on 24 September 2026 —
  see Current state; the type `SoundObject` and the term's GENERIC sense are untouched, only the
  shared/baked kind's own name moved). A sound object is a group that can be instantiated in N
  places. Two accepted regimes: **baked** (a closed object, every instance reads a wave) and
  **live** (an open object, the other instances are mirrors of the origin, with no render).
  Opening on a double-click, cancelling with `Esc` / `⌘Z`. Freezing was taken out of the UI, but its
  machinery still carries the bake — and the `freeze` vocabulary was renamed `bake`.
- **8 → 13 August 2026 — the containerclip base.** A group is ONE clip
  (`ContainerClip` + `ContainerClipNode`), no longer a `FolderTrack` + N tracks: 1000 groups of which only
  one plays cost one group (measured). In the same run: decoupling lane from track, MIDI inside a
  container, the PDC of the send taps and of the lanes, the stems rewired as a submix `FolderTrack`, inter-stem
  auxes. A constraint never to be violated: **no policy may make the number of
  tracks proportional to the number of objects.**
