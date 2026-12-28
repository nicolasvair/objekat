# Engine patches — the tracktion 3.5 base

This is the **live** series: `main` has been running on it since 2026-08-08. The app is on
**tracktion 3.5.0** (`origin/develop` of the official repository, base `494e91d2ff5`) and JUCE
**8.0.13** (`37c894f`). It is also the ONLY series this repository carries: the four archives
of the abandoned 3.2 base left on 2026-09-04, when the repository was opened, and were deleted
the same day — they insured nothing but the local branch `sav-moteur-en-pistes`, which is
published nowhere. What they rebuilt survives all the same: the engine branch `objekat-patches`
(head `8d4f23711df`, base Tracktion v3.2.0) is still in the local clone of `tracktion_engine/`
on the author's machine, which is now its only copy.

The submodule pointer is tracked by git, so:

```sh
git checkout main && git submodule update --init --recursive
```

is enough to switch the engine, **including on a fresh clone** — since 3 September 2026. The
submodule points at the fork `nicolasvair/tracktion_engine_for_objekat`, which carries the
`objekat-patches-3.5` branch; `modules/juce` stays on the official `37c894f83d3`, public at
juce-framework.

Until that day the gitlink named a branch pushed nowhere, and a third-party clone got
`upload-pack: not our ref` — these archives were then the only way in. They are now a **safety
net**: what makes it possible to reconstitute the engine if a fork moves, is renamed or goes
private. `tools/rebuild-engine.sh` automates the "from scratch" procedure below, and
`tools/publish-engine-forks.sh` republishes the result.

## Contents

The 3.5 ports of the three performance patches of the old 3.2 branch (its `0003`, `0004` and
`0005`, now in the archive outside this repository).
Checked as still biting: `develop` still had the linear `std::find`.

- `0001` — removes two N²s in the rebuilding of the graph (`VisitedNodes` with a
  hash set, `findNodeWithID` through `equal_range`), a real shock absorber on
  `restartPlayback`, plus the `OBJ_GRAPH_PROFILE` probe.
- `0002` — a 120 ms damper and an `OBJ_GRAPH_CENSUS` count of the nodes by type.
- `0003` — removes the useless `LiveMidiOutputNode` / `LiveMidiInjectingNode` (~18% of the graph).
- `0004` — **set aside**, see `pending/`: froze the JUCE pin on the patched JUCE. It existed
  only to record `0010`.
- `0005` — switches `USE_DYNAMIC_OFFSET_CONTAINER_CLIP` to 0 (step 1) and makes it overridable
  from the build settings.
- `0006` — `ContainerClipNode::getInternalNodes()` returns `{}`: the enclosing graph kept
  in `sortedNodes` raw pointers to nodes belonging to the container's local
  graph. A crash on grouping (`EXC_BAD_ACCESS` in `findNode`).
- `0007` (INERT, undone by `0017`; kept for the numbering) — the container's internal PDC through reading ahead (phase 1 of step 2). The content
  is read `L` samples early, `getHead()`/`getTail()` widen the activation window,
  `LatencyMaskingNode` declares 0 towards the outside and `Clip::compensatesOwnPluginLatency()`
  takes those clips out of the `clipsHaveLatency` test. Without this, a single latency plugin on a group
  made the whole track fall back on a `SummingNode` processed continuously.
- `0008` (INERT, undone by `0017`) — fixes `0007`, which cut the group's first `L` milliseconds off.
  `PluginNode` moves the edit time back by the upstream latency; that no longer holds inside a container
  that reads ahead, where the material of block `t` belongs to `t + L - Lc`.
  `setReadAheadNumSamples` restores that time — indispensable as soon as a plugin uses
  `PluginRenderContext::editTime` as a gate. It also replaces `LatencyMaskingNode`
  (inserted into a `TimedNode` chain, where `numOutputNodes` is `-1`: an invalid buffer share,
  and a node seen by two schedulers) with an `ignoreLatency` flag on
  `CombiningNode::addInput`.
- `0009` — `CombiningNode::TimedNode` accepts branching chains: a de-duplicated post-order DFS
  instead of the linear descent (`assert (inputNodes.size() == 1)`), readiness over every
  leaf, and a buffer of its own for each node when the chain branches — the single shared
  buffer is only valid in series. A prerequisite for the parallel plugin block (step 2b).
- `0010` — **set aside**, see `pending/`: the only JUCE patch, removing the
  `jassert (factory != nullptr)` from the VST3 scan.
- `0031` — names juce over **HTTPS** in tracktion's own `.gitmodules`, which inherited
  `git@github.com:` from upstream. Without it a `git clone --recurse-submodules` gets
  tracktion from the fork and then fails on juce, for want of an SSH key. Same repository,
  same commit — only the way of naming it changes.
- `0011` — unfolding a parallel plugin block: a `ParallelPluginBlock` interface,
  expansion into `SummingNode { branch… }` with fan-out through `ConnectedNode`, latency = the longest
  branch. Completes `0009` by transforming a `TimedNode`'s chain when it
  branches, without which `SummingNode::createLatencyNodes()` would never run. The code moved from
  `juce_audio_processors/format_types/juce_VST3PluginFormat.cpp` to
  `juce_audio_processors_headless/format_types/juce_VST3PluginFormatImpl.h`.
- `0012` — fixes `0009`: the branching path left each node to allocate its buffer, but
  `NodePlayer` **adds into** them and ~15 types declare `ClearBuffers::no` counting on the
  `CombiningNode` to clear. Nobody cleared any more → accumulation block after block, feedback
  as soon as a parallel branch appeared. The `TimedNode` owns and clears those buffers.
- `0013` — removes the fallback to a `SummingNode` when a clip has latency, which took
  the whole lane out of the `CombiningNode` (hence out of lazy processing) for a single clip. Replaced
  by: `Clip::getHead/getTail` generalised (an L pre-roll, a 2L tail, what `ContainerClip`
  already did), latency declared normally + a global PDC, and the inputs equalised against
  one another by `LatencyNode` in `createNodeForClips`.
- `0014` (REPLACED by `0015`) — completes `0013`: purging a latency FIFO is not silent, what gets chased out of it
  is the tail of the previous activation and it came out during the pre-roll, hence **before** the
  clip (audible when replaying the same place twice). The pre-roll is set to zero up to
  "start + the latency reported to the outside" by a `FadeInOutNode` with empty fades.
- `0015` — fixes `0014`: that gag was set on a **position** in the Edit, so it
  struck at every turn of the loop and the start of the loop went silent. The tail
  held in the FIFOs is not always illegitimate — at a loop's join it *is*
  what should be heard. The criterion becomes **continuity**: `LatencyPrimingNode` counts
  the samples processed without interruption and only gags the first N that follow
  a non-contiguous resumption. Looping is not one.
- `0016` — on a transport loop (in/out), the `ContainerClipNode` realigned its local playhead
  with `setPosition()`, hence with a `userInteraction()`: the internal `WaveNode`s saw a
  jump and purged their readers, silence + a fade exactly at the start of the loop, at every
  turn. `isContiguousWithPreviousBlock()` is false on a loop although nothing has jumped — the
  correct criterion is `didPlayheadJump()`.
- `0017` — **undoes the reading ahead of `0007`/`0008`.** Reading `L` early assumes having
  run `L` before the group; on coming back from a loop whose IN falls on the start of the group,
  that run-up does not exist and the first `L` milliseconds were missing at every turn. Reading
  ahead served only to have the container report a null latency so as to escape
  `clipsHaveLatency`, removed in `0013`: the container now declares its latency like any
  clip. `PluginNode::setReadAheadNumSamples` and the `ContainerClipNode` parameter stay in
  place but are no longer used.

- `0018` — the `jassert` of `PluginList::initialise` enumerates the legitimate hosts of a
  plugin chain (tracks, clips, master); since `0011` a branch of a parallel
  block is one too, its chain living in a `<BRANCH>` child of the plugin's
  state. So every creation of a parallel block broke in the debugger in Debug,
  although the path is right. The tag becomes a declaration of the interface
  (`ParallelPluginBlock::branchTreeType`) instead of a literal copied out on either
  side of the app/engine boundary.

- `0019` (its `ContainerAuxSend` sweep is moot since `0039`) — an aux bus INTERNAL to a `ContainerClip`. A child marked `objAuxBus` is no longer
  a source: `createNodeForContainerClip` takes it out of its siblings' `CombiningNode` and
  substitutes a return branch for it — `ObjAuxReturnNode` (the sum of the send taps) → the aux's FX
  → its fades — summed with the dry output through a `SummingNode`. The return declares the
  `CombiningNode` as a DIRECT INPUT although it consumes none of its audio: that edge alone
  guarantees that the sends have written before they are read (two siblings of a `SummingNode`
  have no relative order). The send is a PLUGIN (a `ContainerAuxSend` interface) and not a
  node, because `CombiningNode::getInternalNodes()` exposes to the enclosing graph every
  node of the clip chains — the trap that had killed `LatencyMaskingNode`. Scope:
  the sender and the aux being DIRECT children of the same container; the container is a graph
  boundary and nothing crosses it.

- `0020` (same remark as `0019`) — the same arrangement, but for **top-level** auxes, grafted at the ROOT of the Edit:
  above the sum of the tracks, just before the master chain. Why there and not track by
  track: "a lane = a track", so a top-level sender and the aux it aims at are on different
  `AudioTrack`s — depending on each sending track would take a fan-out per track
  and would open cycles (lane 3 → the lane 0 aux while lane 0 → the lane 3 aux, whereupon
  `areThereAnyCycles` asserts). Depending on the sum of the tracks makes cycles impossible by
  construction. `createAuxReturns` is factored out between the two levels, and now looks for the
  sends in `PluginList`s rather than in clips (at the top level, a MIDI clip's chain
  lives on its dedicated track). A restricted render (baking an object) has no returns.
  **An accepted cost:** a top-level return is scheduled on every block — one cost per top-level
  aux, not per group. It cannot be gated inside a `TimedNode`: that chain is
  not scheduled by the enclosing graph although it is exposed to it (the
  `LatencyMaskingNode` trap), and a sleeping return would stop consuming the taps (the `0014` trap).

- `0021` — a `ContainerClip` can host **MIDI**. `canContainMIDI` refused it whereas
  `canContainAudio`, just below, accepts it: that was the only lock. Everything else was
  already there — `createNodeForClip` dispatches `MidiClip` from the container's INTERNAL
  `CombiningNode`, and `ContainerClipNode::process` passes `pc.buffers.midi` to its local player, so the
  MIDI comes out and crosses the container's plugin list, where the app lays the virtual instrument at
  index 0. An Objekat MIDI object thus becomes an object like any other (chain, window,
  fades, lane, group, aux, bake, sharing) instead of a dedicated `AudioTrack` — and above all it can
  ENTER a group's container, which repairs a bake that lost the MIDI in silence.
  With: a null guard on `MidiClip::scaleVerticallyToFit` (no carrying track inside a
  container) and an update of the comment on `createTopLevelAuxReturns`, which invoked "a
  MIDI clip's dedicated track" — it no longer exists on the app side.

- `0022` (its delay lines are moot since `0039`) — **PDC alignment of the send taps.** A tap is taken in the MIDDLE of the graph (the end of
  its sender's chain) whereas all the latency equalisation happens downstream: the
  padding that brings the clips of a lane into agreement with one another, then the `SummingNode`'s
  `LatencyNode`s. So the wet copy lacked that delay, and by an amount *different per
  sender* — a sender with 1000 samples of latency came out 1000 samples behind
  its own dry, while its neighbour with no plugin landed right. The rule of the fix: delay tap
  `i` by `reference − tapLatency_i` and **declare** `reference` (= the latency of the content node
  the return will be summed with); it is enough for `tapLatency_i + delay_i` to equal the declared
  latency for the downstream equalisation to land right. `createPluginNodeForList` reads
  `tapLatency_i` off the send's input node — the graph's number, not a reconstruction
  on the model side. `ObjAuxReturnNode` carries a circular delay line per send (allocated
  only if the delay is non-null, and which advances on every block even with no tap), and now
  reads the bounds of the aux's window off the age of the MATERIAL.

- `0023` — **lane equalisation on NODE latencies.** The same family as `0022`, the same broken
  criterion, elsewhere. `createNodeForClips` computed `laneLatency` and its padding with
  `Clip::getPluginLatencySeconds()`, which counts only THE CLIP's plugin list — exact as long as a
  clip was only a source and its chain, wrong ever since a `ContainerClip` also declares the
  latency of its CONTENT (`ContainerClipNode::nodeProperties = input->getNodeProperties()`, and
  nothing overrides `getPluginLatencySeconds()` for it). A group carrying a latency plugin
  was therefore not equalised with its track siblings, although the `CombiningNode` reported the REAL
  max: it is the sibling WITHOUT latency that came out early by that latency (1000 samples
  ≈ 21 ms at 48 kHz). The nodes are now built first, `laneLatency` is the max of their
  `latencyNumSamples`, and each branch is padded by `lane − its own node latency` —
  the node is the single source of truth, and it is the node that delays. The priming follows (after
  padding, every branch that is not self-compensated delays by exactly `lane`), and the
  special "a single clip" path, identical to the general case, disappears.

- `0024` — **a stem's aux buses are mounted INSIDE its submix folder.** `0020` grafted every
  top-level return at the root, above the sum of ALL the tracks — hence above the
  submix `FolderTrack`s. The wet of an object assigned to a stem came out outside that stem:
  absent from its meter and from its bounce, and above all deaf to its mute and to its "to the Main"
  (cutting the bus let through the reverb of the objects it held). "Σ stems = mix" became
  false as soon as one send existed. A return's mounting level is now that of the bus that
  carries the aux: `createNodeForSubmixTrack` grafts the returns of the auxes of ITS sub-tree onto the
  sum of its child tracks, upstream of the folder's chain, of its meter and of its
  `TrackMutingNode`; `createTopLevelAuxReturns` now sees only the tracks with no submix ancestor.
  It is the exact transposition of what a container does for its internal auxes. The scheduling
  constraint follows the same move — the return depends on the sum of the tracks of ITS
  folder, so only the senders of that folder are guaranteed upstream: the scope of a top-level
  send becomes "the same stem", which the app enforces on both sides
  (`canRouteSend` / `-isSend:routableToAux:`). As at the root, depending on a sum makes
  cycles impossible by construction.
- `0025` — **an aux at the root recruits its senders from the stems.** The "same stem" of
  `0024` forbade a single reverb shared by several stems, a common case. An aux's level
  does not move — it stays its folder — but its recruitment reaches down:
  `createTopLevelAuxReturns` gathers the senders across the whole Edit and keeps as auxes only
  those of the root tracks. This is the graph's asymmetry and not a favour: a stem's submix
  folder is one of the inputs of the sum that return depends on (`createNodeForEdit` pushes it
  into the output device's vector, and even detached from the Main it enters it wrapped in a
  `SinkNode`), so everything that lives inside a stem is upstream by construction. The reverse stays
  impossible — a sender at the root is not upstream of the sum of a stem's child tracks,
  and two sibling stems cannot see each other: `createSubmixAuxReturns` still counts only
  its own tracks. The PDC has nothing to add (`0022` aligns on the reference latency, which
  the downstream equalisation makes land right whatever the crossing). An accepted cost:
  the wet leaves the sender's stem, so "Σ stems = mix" assumes the Main is delivered as a
  stem.
- `0026` — **the container clears its output MIDI buffer.** The same family as `0012`, on the MIDI
  side. `ContainerClipNode` declares `ClearBuffers::no`, which exempts `Node::process` from clearing
  BOTH of the node's buffers — audio *and* midi — and `midiBuffer` is a MEMBER of the node, persisting from one
  block to the next. The "somebody else clears" contract was honoured for the audio only: the
  `CombiningNode` does `tempAudioBuffer.clear()`, the `TimedNode` of `0012` clears its `ownedBuffers`;
  neither touches the MIDI. Yet the local player only **adds** into it
  (`NodePlayer`: `pc.buffers.midi.mergeFrom`). So the previous block's messages stayed in
  place with their timestamp — sitting in `[0, block size)`, hence always valid — and
  left again on the next block: the instrument laid at the head of the container's plugin list received
  the same note-on on **every** block (~90/s at 512 samples), the list grew without bound
  (O(N²) in messages), the voices piled up and it saturated. The clearing is done **before** the window
  guard, otherwise a block outside the window — which returns writing nothing — would re-emit the last block
  played (the pending-tap trap of `0014`). Scope: one single `clear()` at the head of
  `ContainerClipNode::process`, nothing else is touched. The bug is as old as the node but
  is only audible since `0021` — before, no container produced MIDI and its `midiBuffer`
  stayed empty; so it strikes every MIDI object, inside a group or not, since it is the same node
  in both cases. An alternative set aside: putting the node back on `ClearBuffers::yes`, which would also cover
  an arrangement outside a `CombiningNode` but would pay a redundant audio `clear()` on every block —
  and `createNodeForClips` always returns a `CombiningNode`, so the non-combiner arrangement does not
  exist.

- `0027` — **`findClipForID` descends into nested containers.** The function promises "the
  clip of this ID if it is in the Edit" but only descended ONE level: it sweeps the
  `ContainerClip`s laid DIRECTLY on the track (`getTrackItemsOfType` does not recurse), then
  delegated to the `findClipForID (ClipOwner&, EditItemID)` overload, flat as well. Depth
  0 and 1: found; depth ≥ 2: `nullptr`, silently — the caller loses the clip's
  properties without anything failing. Yet two groups grouped into a third put the clips at
  depth 2. `Plugin::getOwnerClip()` is the most exposed consumer (it delegates
  straight here): `ObjGainPlugin` no longer saw the channel configuration of the carrying clip there,
  `sourceIsMono` stayed false, and a mono file never went to the right — the symptom "my
  mono samples go to the left when I group two groups". `createNodeForPlugin` likewise loses
  its `maxNumChannels` ceiling there. A local recursive helper, a short circuit at the first match, a
  descent on `dynamic_cast<ClipOwner*>` to follow the idiom of `getClipsOfTypeRecursive`. The
  `ClipOwner&` overload is NOT touched: its documentation says "if the ClipOwner contains it", and its
  callers do ask that question. **Still affected by the same defect**, not fixed for want
  of being able to measure the effects: `visitAllTrackItems` (hence `findClipForState (const Edit&,
  ValueTree)`, which derives from it) and `containsClip`.
  On the app side, the workaround laid in `ObjGainPlugin::initialise` (reading the channel count off
  the graph) stays in place and keeps its value: it is reliable at any depth and depends
  on no engine patch.

- `0028` — **the tempo remap descends into nested containers.** The same defect as `0027`,
  elsewhere: `EditTimecodeRemapperSnapshot::savePreChangeState` takes the snapshot in beats of
  everything that will have to move, but only descended ONE level into the container clips. The
  direct children of a group entered it, those of a sub-group did not — and a clip absent from
  the snapshot is never repositioned by `remapEdit`. The symptom: in bpm grid mode,
  changing the tempo realigned everything EXCEPT the clips of a sub-group, which kept their earlier
  seconds. The descent made recursive (`addClipTree`), over the track clips as over those of the
  clip slots.

- `0029` — **an aux purges its tail when its blocks no longer follow one another.** An aux's FX live
  in the INTERNAL graph of the `ContainerClip` that hosts it (`createAuxReturns` grafts the branch
  above the children's `CombiningNode`), and that graph is only processed within the container's
  window. Outside the window an aux's reverb does not decay: it FREEZES, and starts again as it was at
  the next reactivation. In a loop, with a group shorter than the loop, the previous turn's tail was
  heard again on the next. `ObjAuxReturnNode` now holds the list of the plugins
  of its aux's chain and `reset()`s them as soon as the end of the last block processed no longer coincides
  with the start of the current block — one single test for three discontinuities: looping, a transport
  jump, leaving the window. Neutralised when stopped, where the transport replays the same slice of
  time block after block.
- `0030` — **disarming the local playhead's loop when the range becomes empty.**
  `ContainerClipNode::process` only knew how to ARM (`if (! loopRangeSamples.isEmpty() && …)
  setLoopRange (true, …)`); an empty range — the way the model says "no more loop" —
  triggered nothing. Of no consequence if the playhead died with the graph, but it belongs
  to the `PlayerContext` that `prepareToPlay` takes over from the previous graph for continuity: it
  SURVIVES rebuilds. Cutting a group's loop did rebuild the graph and did lay
  `ContainerClip::setLoopRange({})` again, and the container went on folding — in a
  loop until the app was restarted. An `else if (localPlayHead.isLooping())` restores the
  symmetry: what arms disarms.
- `0032` — **the rebuild probe was corrupting the heap.** `prepareToPlay` runs on SEVERAL
  threads at once — one Edit rebuilding its graph while another player rebuilds its own — and
  the probe's own log has always said so: the indices come out in disorder, a heavy `#145`
  finishing after the `#146`…`#162` that overtook it. Its state, though, lives in FUNCTION
  statics, hence shared: `objPreviousCensus` is a `std::map` one thread assigns while another
  reads it. A measuring probe that kills the process it measures — and worse, kills it anywhere,
  long afterwards, poisoning the diagnosis of every other Debug crash. A mutex now covers the
  statics AND the two writes. Debug only (`OBJ_GRAPH_PROFILE` follows `JUCE_DEBUG`).
- `0033` — **no more `findClipForID` per plugin on a rebuild.** `createNodeForPlugin` only asks
  "is this plugin on a clip?", and `getOwnerClip()` answered by searching the whole Edit for the
  clip — O(N) per plugin, O(N²) per rebuild, since every object's chain lives on its clip's
  plugin list. `Clip::isClipState (parent)` gives the same answer in O(1). PERREO WUB 2: 75 % of
  the rebuild's time, i.e. most of the interface freeze on a cut during playback.
- `0034` — **the sinc resampler follows its position at the clip's speed.**
  `HighQualityResamplerReader` (the libsamplerate reader, any `ResamplingQuality` but `lagrange`)
  keeps `readPosition` and compares it, in `setPosition()`, with the position its caller hands it
  (`TimeRangeReader` → `tr.getStart()`, the clip's SOURCE time, i.e. edit time × the clip's speed,
  in dest-rate samples) — with a tolerance of one sample, beyond which it repositions the source
  and calls `src_reset()`. But it advanced `readPosition` by `numFramesToDo` per block, where the
  caller's position moves by `numFramesToDo × speed`. At speed 1 the two agree and the defect is
  invisible; at any other speed they drift apart by more than a sample on EVERY block, so the
  reader reset its state on every block (its chunk, 256 frames — measured: the timing jumps of a
  sine rendered at speed 1.07 sit one chunk apart): one transient (a click) per chunk, i.e. a
  varispeed that clicks a few hundred times a second. The fix is the factor, `readPosition += numFramesToDo * speedRatio` — what the
  two `TimeStretchReader`s already did (`playbackSpeedRatio`). It lay dormant because Tracktion's
  default is Lagrange, which does not go through this reader; OBJEKAT stopped using Lagrange (it
  re-aims its source on a rounded position at every block, a crackle as soon as file and output rates
  differ) and asks for `sincMedium`, which is what exposed it. One file, one line; the timestretch
  path is unaffected (the resampler's `speedRatio` stays 1 under a stretcher).
- `0035` — **the parameter list is only rebuilt when the plugin says the LIST changed.**
  `ExternalPlugin::ProcessorChangedManager::updateFromPlugin` called `refreshParameterList()` on
  EVERY `audioProcessorChanged`, whatever the reason. For an AudioUnit that call recreates every
  `AUInstanceParameter` with its cached value set to the parameter's DEFAULT, without re-reading the
  unit, and `refreshParameterValues()` then announces those defaults as "changed by the plugin". An
  AU announces a new "present preset" (`kAudioUnitProperty_PresentPreset`, JUCE: `programChanged`)
  late, after a state has been restored — a race, sometimes ~50 ms after a project load has settled —
  and the host's listeners were handed the factory settings. OBJEKAT's FX link mirror carried them by
  index to the whole group, the next save froze them, and the bin's definition follows its first
  member: PHA-979 delays to 0, Weiss Deess and Pro-C 2 to their factory settings, in other words an
  open + save that silently destroyed the settings of linked instances. Now `audioProcessorChanged`
  remembers `ChangeDetails::parameterInfoChanged` and `updateFromPlugin` rebuilds only then; after a
  program change JUCE has already resynchronised its caches (`sendAllParametersChangedEvents`), so
  `refreshParameterValues()` relays the REAL values. Known risk: a plugin that changes its list
  without raising `parameterInfoChanged` would no longer be rebuilt (AU raises it through the
  `ParameterList` property, VST3 `restartComponent` and VST2 raise it too; nothing observed). One
  file. Guarded by `tools/scenario_fxlink_state_persistence.py`.
- `0036` — **after an AudioUnit's list IS rebuilt, its defaults are not relayed.** `0035` left one
  path open: an AU that really posts `kAudioUnitProperty_ParameterList` (some do when a state is
  restored, and `debug.plugin_force_processor_changed` with `details: "paraminfo"` reproduces it).
  The recreated `AUInstanceParameter`s still cache their DEFAULTS, and `refreshParameterValues()`
  still relayed them. Now, after a rebuild of an AU's list, `refreshParameterValues()` is skipped
  and `AUParameterListenerNotify (kAUParameterListener_AnyParameter)` is posted instead — public
  AudioToolbox API, the second half of JUCE's private `sendAllParametersChangedEvents()`: the unit's
  event system delivers one `ParameterValueChange` per parameter carrying the value read off the
  unit, JUCE's own listener updates each cache and notifies the host with the REAL value. Nothing is
  written to the unit. Measured on real AUs (Pro-Q 4, PHA-979, Weiss Deess): after a forced
  `paraminfo`, values AND display strings identical to before, where `0035` alone put the first
  forced member back on its defaults. Relied on empirically: Apple documents the AnyParameter notify
  for "all parameters changed", not that every AU answers it synchronously. Other formats unchanged
  (VST2's `getValue()` reads the plugin live). Two files (an `AudioUnitUtilities.h` include).
- `0037` — **the audio bridge: taps, readers, ranks, and latency compensation both ways.**
  Tracktion's sidechain cannot serve OBJEKAT: its sources are tracks (ours are scheduling
  compartments with no plugins) and it travels through `SendNode`/`ReturnNode` edges, which a
  container — a closed local graph — lets neither in nor out. The bridge carries a key by a buffer
  that outlives the graph instead. A TAP (`BridgeTapNode`, built in place of an engine-only
  `BridgeTapSource` plugin at the end of a source's chain) passes its input through unchanged and
  records it in an `objbridge::Ring` held by the tap PLUGIN (so it survives rebuilds), indexed by
  STREAM sample — the device clock every graph shares, containers' local players included — which
  makes the ring itself the delay line. A READER (`BridgeReaderNode`, built in
  `createSidechainInputNodeForPlugin` when the sidechain source names a tap; a source naming a track
  still takes the native `ReturnNode`) reads it `D` stream samples back and declares a latency `X`.
  The pure core (`tracktion_ObjBridgeCore.h`, no JUCE, asserted by `tools/test_bridge_core.cpp`)
  holds the ring (single writer, any readers, runs of contiguous samples, a seqlock that only
  DETECTS an ordering bug) and the arithmetic.
  **Latency, two cases** (`docs/plan_sidechain.md` §4): with `L_s` the tap's age and `L_d` the age of
  the destination plugin's direct input, the reader declares `X = max(L_d, L_s)` and delays by
  `D = X - L_s`. Key younger (`L_s <= L_d`): `D = L_d - L_s`, the reader is as old as the direct
  input, nothing in the graph changes. Key older: `X = L_s`, `D = 0`, and the sidechain
  `SummingNode`'s own `createLatencyNodes` delays the DIRECT input by the difference — the plugin's
  declared latency, hence the clip's, rises, and the lane equalisation (`0013`/`0023`) and every sum
  downstream re-align with no other change. The proof needs only that the reader's true age equals
  its declared one.
  **The pass loop.** `X` must be known when the reader is CONSTRUCTED, but `L_s` only when its tap
  is, and the builder may reach the destination first (another track, another depth). Each tap
  plugin caches the age its node had at the previous build; a reader declares `X` from it;
  `BridgeBuild::finalise` at the end of the pass resolves every reader against the true ages, and if
  one is LATE or OVER-declared, `createNodeForEdit` (both overloads, through
  `buildWithBridgePasses`) throws the pass away — never prepared, so safe to drop — and builds
  again, at most 8 times. No extra pass in steady state or for a key younger than its destination;
  one the first time a route is laid; renders converge in their own call. A reader whose tap is not
  built in the pass (a restricted render) is `sourceAbsent`, silent, and asks for nothing.
  Rings are sized only for the pass that is KEPT (`allocateRings`, just before `publish`), so a
  discarded pass never replaces a tap's ring and drops its history. A reader with no direct channel
  is refused (it would sum its key into itself in a linear `TimedNode` chain).
  **Order.** A reader must run after the writer of the same block. Units get a RANK: a
  `CombiningNode` is now a `BridgeRankedNode` (rank 0 by default) with an optional ordering gate
  (`BridgeGateNode`), which waits for every ranked node of a LOWER rank in the enclosing graph and
  refuses any whose subgraph reaches the gate (a wrong rank must never hang the player). Never an
  edge to a tap itself (it lives inside a `TimedNode`: patch `0019`'s trap). The rank comes from the
  `objBridgeRank` property: on a pool track (one gated combiner per rank), and on a container's
  children (`createNodeForContainerClip` builds one combiner per rank, summed, rank 0 keeping the
  container's own id). With no route nothing changes: no tap, no reader, one pass, no gate, one
  combiner per container.
  Not in this patch: the app side (the tap and probe plugins, the pool-slot rank, the transaction —
  step 1.6) and phase 2 (sends over the bridge; `BridgeTapSource` already has the hooks). Invariant
  to keep: no node reads ahead (`Clip::compensatesOwnPluginLatency()` stays false everywhere — a
  debug check in `createNodeForClips` complains if a clip carrying a tap ever overrides it).
  Written on a machine with no compiler for the engine: see `docs/plan_sidechain.md` for what the
  Mac still has to build and measure.
- `0038` — **an ARA source (Melodyne) plays through its clip's chain, inside a group, inside the
  bridge.** Tracktion played an ARA clip OUTSIDE the clip pipeline: `createClipsNode` built a bare
  `ARANode` per track (no clip plugins, no fade, no `CombiningNode`, hence no rank, lane latency or
  head/tail), and a clip inside a `ContainerClip` crashed because `Clip::getTrack()` is null there.
  **A.** `createNodeForAudioClip`: the `ARANode` is the clip's SOURCE and follows the same tail as a
  file (clip plugins, then `FadeInOut`); `ARANode::getNodeProperties` gives it a stable `nodeID`
  derived from the clip (mixed with an "ara" constant so it never collides with another node holding
  the same `EditItemID`). **B.** `createNodeForClip` passes `includeARA = true`, so the ARA clip goes
  through `createNodeForClips` like any other (track OR container `CombiningNode`, ranks, lane
  latency, `allowedClips`); `createClipsNode` no longer calls `createARAClipsNode` (it would play
  the clip twice; the function stays, `[[maybe_unused]]`). **C.** `getOwningTrackForARA`: the region
  sequence of a container's child is that of the track carrying the outermost container (same rule
  as the app's `objOwningTrack`); with no owning track no region is created and `setupARA` fails
  cleanly; a changed owning track rebuilds the regions (`PlaybackRegionAndSource::owningTrackMatches`);
  the ID migration uses it as well; and `notifyARAContentChanged` goes through `visitAllTrackItems`,
  which descends into containers (the old loop over the tracks' direct clips would have missed a
  child's edit). **E.** `ARAHostTransportHook::handler`: the host can intercept the transport requests
  of the plugin (start / stop / position / cycle range / cycle on-off) instead of letting it drive
  `TransportControl` directly; with no handler the behaviour is unchanged.
  Not in this patch: **D** (the ARA node following a looping container's local `ProcessState`, so a
  looping group holding Melodyne stays refused in v1) and the app side (`OBJEngineCore` bridge).
  Six files; most of the 350 lines of `tracktion_EditNodeBuilder.cpp` in the diff are the
  re-indentation of the file branch of `createNodeForAudioClip` (`git diff -w` shows ~20). Written
  with `docs/ara_melodyne_plan.md` §3 step 2; the runtime proof comes with the app bridge (step 3).
- `0039` — **sends on the audio bridge (docs/plan_sends_rework.md, INC 1).** A send is now an
  engine-only plugin (`ObjBridgeSendPlugin`, app side) laid at the END of the sender's chain; the
  builder turns it into a `BridgeTapNode` in **copy mode** (`BridgeTapSource::processesTapCopy()`):
  the node runs the plugin's `applyToBuffer` on its COPY of the signal, ONCE per block (never in
  128-sample sub-blocks), and writes that copy to the ring — the signal passing through is never
  touched. That removes the "an automated send overwrites its own tap" defect of the legacy
  `ObjAuxSendPlugin` (measured ~6 dB under the curve on `main`). The aux return
  (`ObjAuxReturnNode`, `tracktion_ContainerClipNode.*`) reads the rings through ONE `BridgeReader` per
  send, all sharing one declared latency X (`BridgeBuild::registerAuxReaders`, `resolveGroup` in
  `tracktion_ObjBridgeCore.h`: `X = max(L_ref, max over the group of the cached tap ages)`, each reader
  delaying by `X - age`), the aux clip listing its sends in the state property `objBridgeSends`
  (comma-separated plugin ids, written by the app in the commit of the bridge transaction). A
  container holding only auxes used to produce NO node (`createNodeForContainerClip` returned `{}`):
  it now gets a `SilentNode` as its content. Files: `tracktion_ObjBridgeCore.h`, `tracktion_ObjBridge.*`,
  `tracktion_ObjBridgeNodes.*`, `tracktion_ContainerClipNode.*`, `tracktion_EditNodeBuilder.cpp`.
  **INC 2 of the sends rework (positionable sends, session format 22) adds NO patch**: where a send taps is decided by
  the app (`applySendPositionsForKey:` in `OBJEngineCore.mm` moves the engine-only send plugin in the sender's list,
  the envelope of a pre-fader send is applied by the plugin itself on the node's copy); the fork needed nothing new.
  The code of `0037` / `0039` that served the deleted pre-bridge path (the `ContainerAuxSend` scan in the aux return)
  is left in place, DORMANT: it is a type test that no plugin of the app satisfies any more. Removing it is a
  patch of its own, not worth a fork commit on its own.
- `0040` — **plugins on a send (docs/plan_sends_rework.md §D.2, INC 3).** `BridgeTapSource` gains two
  virtuals: `getTapChain()` (the send's mini-chain, a `PluginList`; null by default) and
  `processTapEnvelope()` (the envelope the send lays on its copy AFTER its plugins and before its level —
  the sender's window and fades; a no-op by default). When the chain holds at least one ENABLED plugin
  (and the tap plugin itself is enabled), `createPluginNodeForList` shares the tapped node between the
  `BridgeTapNode` (the dry, passed through untouched, as before) and a WET branch: `BridgeTapHeadNode`
  (a plain 2-channel copy), the chain's nodes (`createPluginNodeForList` on the mini-chain, so the same
  priming rules as any chain), then a `LatencyPrimingNode` for the branch's whole latency. The tap's age —
  what `registerTap` receives and what the aux's readers align on — is the WET's latency (upstream + the
  mini-chain's): a latent plugin on a send ages the tap at the aux return and never delays the signal
  that passes through. `BridgeTapNode` then calls `processTapEnvelope` and the plugin's `applyToBuffer`
  (the level) on the wet branch's output instead of its own copy, both at `block time - the wet's
  latency`: an effect's tail follows the owner's fade-out and dies at its window's end, and a latent
  mini-chain keeps the envelope on the sample. Without a chain the builder makes the exact node of
  `0039` (the only addition on that path is the call of `processTapEnvelope`, empty unless the app
  overrides it). **Regenerated on 10 October** (the fork commit was AMENDED, not followed by a `0041`:
  the first version, `2cd66f2668f`, called the hook `processTapHead` and ran it in the head node, BEFORE
  the plugins — a tail rang past the owner's end). Branch `objekat-sends-0040`, commit
  `e69b952520a`, **published on the fork on 11 October** (with `objekat-sends-0039`, the tag
  `objekat-sends-0040-v1` on the first version, and `objekat-patches-3.5` moved to it). Files:
  `tracktion_ObjBridge.h`, `tracktion_ObjBridgeNodes.*`, `tracktion_EditNodeBuilder.cpp`.
- `0041` — **an explicit channel remap no longer adds its input onto itself (docs/plan_synoptic_rework.md,
  lot M).** `ChannelRemappingNode`'s explicit mapping ADDS each source into its destination, right only on a
  cleared buffer. In a linear `CombiningNode::TimedNode` chain — a clip's plugin list — every node processes
  in ONE shared view (`prepareToPlay`, the `isLinearChain` path), so the destination IS the input: the
  `ChannelMap::conversion (1, 2)` that `createNodeForPlugin` lays before the first plugin of a MONO clip's
  chain gave **+6.02 dB on both channels**, and a remap could read a source it had already overwritten. It
  stayed hidden as long as every chain began with the app's `trimIn` (an `ObjGainPlugin`, which widens the
  mono itself — `singlePassThrough`, no conversion node); format 25 removed the trims (gain stages) and it
  surfaced (measured: mono 0.25 → `4bandEq` → 0.5; stereo unchanged). The node now copies its input aside
  when the two views overlap (a buffer allocated in `prepareToPlay`), clears the destination and maps from
  the copy — what a cleared, non-aliased destination receives; a non-aliased remap is unchanged sample for
  sample. Every explicit remap benefits: the plugin conversion (l.~1732), the rack input conversion
  (l.~1795), the clips' channel matching (l.~1252), the sidechain direct / key maps (l.~1637, ~1672 — the
  `0037` refusal of a bridge reader without a direct channel, written against this very defect, is left in
  place). Branch `objekat-gainstage-0041` (published on the fork), commit on top of `objekat-sends-0040`.
  File: `tracktion_ChannelRemappingNode.*`.

- `0042` — **an optional OUTPUT meter on a plugin (per-plugin VU of the signal view).** `Plugin` gains a
  `LevelMeasurer objOutputMeasurer` (RMS mode, set in the constructor) and an `std::atomic<bool>
  objOutputMeteringEnabled`; at the end of `PluginNode::process`, only when the flag is set, the plugin is
  enabled and the graph is not rendering, the plugin's own output buffer is fed to the measurer. No node is
  added to the graph and nothing is measured for a plugin nobody registered (one relaxed atomic load). The
  bridge (`OBJEngineCore.mm`) attaches a `LevelMeasurer::Client` per metered plugin; it must be removed from
  the living measurer before it is destroyed. `tracktion_LevelMeasurer.h` is included before `Plugin.h` in
  `tracktion_engine.h` (Plugin holds the measurer by value). Branch `objekat-plugin-meters-0042` (local, NOT
  published), commit on top of `objekat-gainstage-0041`. Files: `tracktion_Plugin.*`,
  `tracktion_PluginNode.cpp`, `tracktion_engine.h`.
- `0043` — **proxy clips play through `WaveNodeRealTime` (the 2-sample FLAC lag).** A clip with
  `canUseProxy()` (compressed sources, reversed clips) was built as the legacy `WaveNode` /
  `SpeedRampWaveNode`, whose `LagrangeInterpolator` is never compensated for its base latency: +2 SOURCE
  samples at every rate pair, and Lagrange whatever the `ResamplingQuality`. The proxy branch of
  `createNodeForAudioClip` now builds a `WaveNodeRealTime` on the proxy file; the frozen-track and
  group-freeze nodes, `createWaveNodeForFile`, the tape start/stop effect and the comp render move too, so
  no legacy wave node is built outside the engine's own tests. Branch `objekat-proxy-wavenode-0043`
  (published on the fork 18 October 2026, `objekat-patches-3.5` fast-forwarded onto it, `faf50d8821b`),
  commit on top of `objekat-plugin-meters-0042`. Files: `tracktion_EditNodeBuilder.cpp`,
  `tracktion_ClipEffects.cpp`, `tracktion_CompManager.cpp`.
- `0044` — **a render clone adopts the rendered source of a reversed clip.** An Edit loaded `forRendering`
  cannot play, so `WaveAudioClip::needsRender()` answers no there and `AudioClipBase::initialise()` never
  switched a reversed (or clip-effects) clip to its rendered file: `render_isolated` and an export on a copy
  read the ORIGINAL file and played it forward. When the Edit does not play, `initialise()` now adopts the
  file `RenderManager::getAudioFileForHash` names for the clip's hash if it already exists (the clone shares
  the live Edit's temp directory). Limit: a clone made before the live Edit has finished that render still
  reads the original. Branch `objekat-reverse-render-0044`
  (published on the fork 19 October 2026, `objekat-patches-3.5` fast-forwarded onto it, `dc3d5198809`), commit on top of
  `objekat-proxy-wavenode-0043`. File: `tracktion_AudioClipBase.cpp`.
- `0045` — **a probe around a plugin.** `te::Plugin::ObjProbe`, installed once per instance by the host
  (`objInstallProbe`), is called by `PluginNode::process` just before and just after the plugin, with the
  plugin's buffer, the sample rate and `isRendering`, and ONLY while the plugin really processes
  (`shouldProcessPlugin && isEnabled`): a bypass bypasses the probe with it. The input call comes after the
  input has been copied for the bypass / latency path, so a bypass replays the untouched signal. OBJEKAT
  uses it for the editor bar's input / output trims and the gain match's K-weighted measurement
  (`OBJPluginProbe.h`). Branch `objekat-probe-0045` (`8a8b5b453c0`, published on the fork), commit on top
  of `objekat-reverse-render-0044`. Files: `tracktion_Plugin.h`, `tracktion_PluginNode.cpp`.
- `0046` — **a proxy clip whose played file is not there yet takes the original's channels.** Right after
  a reverse, or after its source file is reloaded, the reversed render is being made again in the
  background, so `getOutputChannelConfiguration()` (read from the PLAYED file) answered 0 channels and the
  `WaveNodeRealTime` of `0043` built a 0-channel sinc resampler — an assertion in `sinc_state_new` in Debug,
  silence otherwise. `createNodeForAudioClip` now falls back on the ORIGINAL file's channel count (the
  render has the same), and builds no node at all if that is 0 too. Branch `objekat-patches-3.5` locally
  (`2790081b5da`, published on the fork), commit on top of `objekat-probe-0045`. File:
  `tracktion_EditNodeBuilder.cpp`.
- `0047` — **recorded wave input blocks map to the edit time of the block being rendered (calibration to
  the sample).** `DeviceManager` hands the audio inputs over after `nextBlockStarted()` and before
  `fillNextNodeBlock()`, i.e. while the context's reference range is still the previous block's;
  `WaveInputDeviceInstance::acceptInputBuffer` mapped the device stream time through it, so every block
  was placed one block too early, and the start-of-play jitter (position applied in `process()`, after the
  hand-over) made the error vary from take to take. `EditPlaybackContext` gains
  `getUnloopedEditTimeOfNextBlock()` and `hasPendingImmediatePositionChange()` (audio thread, between the
  two calls); `acceptInputBuffer` uses the first, skips the block for a context that has not started while
  the second is true, and, in the negative-adjustment branch, adds the block after the silence (it was
  lost). Measured: error 0 samples at bs 64..1024, cold and punch-in, on the virtual card and BlackHole.
  Branch `objekat-record-0047` (`c629811cdc8`, published on the fork), commit on top of
  `objekat-patches-3.5` (`2790081b5da`, 0046). Files: `tracktion_EditPlaybackContext.{h,cpp}`,
  `tracktion_WaveInputDevice.cpp`.
- `0048` — **arming a destination that is already recording does not punch it out ("the record cuts itself
  after one block").** `InputDeviceInstance::updateRecordingStatus` is an async update, run one message-loop
  turn after `valueTreePropertyChanged(armed / targetID)`. The host arms the input and starts the transport's
  record in the SAME turn, so when the update runs the destination is already recording: it was stopped
  (`prepareToStopRecording` + `stopRecording`) and restarted (`prepareAndPunchRecord`) only if that stop produced
  no clip. After more than ~10 ms written (`WaveInputDevice::applyRecording`) the clip exists, nothing restarts,
  and the input stops recording while the transport goes on — a file of exactly one block (512 samples) when the
  main thread is late (Debug build, SwiftUI redraw at the press); and when it is NOT late enough, the take is
  the RESTARTED one, with 1 to 4 blocks lost at its head. The update now `continue`s past a destination that is
  armed AND recording (`isRecordingEnabled(id) && isRecording(id)`), keeping `restartPlayback` /
  `wasLivePlayActive` bookkeeping; disarming and a destination that is not recording behave as before.
  Reproduced and measured with `rec.start {debug_stall_ms}` on the virtual card (`tools/scenario_record.py`,
  section R). Branch `objekat-record-0048` (`3ce916aa05e`, published on the fork), commit on top of
  `objekat-record-0047` (`c629811cdc8`). File: `tracktion_InputDevice.cpp`.
- `0049` — **a group's instrument keeps its notes** (docs/plan_groupes_midi.md, E1; proven by
  `tools/scenario_group_midi_proof.py` P4, P9, P12). Three defects, found with an instrument mounted on a
  group's container and empty MIDI clips inside. (a) `MidiNode` / `LoopingMidiNode`: `wasMute` was only ever
  set, so the first mute sent its note-offs and the next ones none (note stuck 0.390 vs 0.023 after the 2nd mute);
  it is reset when the clip is not muted. (b) `ContainerClipNode`: the chain around the node (the instrument) is
  only processed inside the node's activation window, so a note held at its end was never ended and sounded
  again on re-entry (0.344 / 0.047 before the note, control 0); the node follows the notes it hands out (fixed
  array, no allocation) and ends the held ones in the last block it is called for; a jump of the playhead
  forgets them. (c) `PluginNode`: with automation the plugin runs in sub-blocks of 128 samples and sees its MIDI
  relative to the sub-block, but the output was merged without putting the offset back: notes in a sub-block > 0
  moved EARLIER (-128 samples = -2.67 ms under a flat volume curve); `mergeFromWithOffset`. Branch
  `objekat-group-midi-0049` (`f0648743dc2`, published on the fork), commit on top of `objekat-record-0048`
  (`3ce916aa05e`). Files: `tracktion_MidiNode.cpp`, `tracktion_LoopingMidiNode.cpp`,
  `tracktion_ContainerClipNode.{h,cpp}`, `tracktion_PluginNode.cpp`.
- `0050` — **recording through a loop: a monotone recording clock and a journal of the passes**
  (docs/plan_enregistrement_audio.md, "Rec en boucle"; proven by `tools/scenario_record_loop_proof.py`). Behind
  `EngineBehaviour::recordsThroughLoop()` (false in the stock engine; objekat's behaviour returns true unless the
  environment variable `OBJ_REC_STOCK` is set, which is how the scenario compares). The recorder was paired with the play
  head's UNLOOPED clock, rebased by every `setLoopRange` / `setPosition`: a punch-in during a play that already loops was
  N laps off (a 1.5 s take gave a 2.000 s file entirely silent) and a loop switched on under a recording ended it
  (`valueTreePropertyChanged(looping)` -> `stopIfRecording`). Under the flag: a recording clock anchored by the audio
  thread at the first playing block after the arm, to the head's LOOPED position, then one sample per sample and never
  rebased (it replaces the unlooped time in `getUnloopedEditTimeOfNextBlock`, `getUnloopedPosition`,
  `globalStreamTimeToEditTimeUnlooped`); a lock-free journal of `(clock, timeline)` at every discontinuity written in
  `NodePlaybackContext::process` from `referenceSampleRangeToSplitTimelineRange` and drained by the transport's tick
  (`EditPlaybackContext::getRecordJournal`); `PlayHead::setLoopRangeRollingIn`; no 2 s minimum, start from the caret, a
  change of the loop applied at once (`TransportControl::applyLoopToPlayHeadNow`); `isLooping=false` at the stop in the
  wave and MIDI recorders (no `_take_N`, one continuous file); the file never deleted when the end time looks earlier; no
  hole in the written blocks; monotone MIDI stamps; the take starts at the press and not at the loop's start
  (`getDefaultRecordingParameters`). Branch `objekat-record-loop-0050` (`10e6401b937`, published on the fork),
  commit on top of `objekat-group-midi-0049` (`f0648743dc2`). Files: `tracktion_EditPlaybackContext.{h,cpp}`,
  `tracktion_TransportControl.{h,cpp}`, `tracktion_WaveInputDevice.cpp`, `tracktion_MidiInputDevice.cpp`,
  `tracktion_EditUtilities.cpp`, `tracktion_EngineBehaviour.h`, `tracktion_PlayHead.h`.
- `0051` — **recording MIDI through a loop: no live play-over of the earlier passes**
  (`tools/scenario_record_loop_midi_playover.py`). Same switch as `0050` (`EngineBehaviour::recordsThroughLoop()`, so
  `OBJ_REC_STOCK=1` gives the stock behaviour back). `MidiInputDeviceNode` keeps every note played while its device records
  through a loop (`liveRecordedMessages`, stamped on the looped timeline) and REPLAYS them at each lap into its own output (the
  stock overdub of the loop). A MIDI input monitored through an instrument has its own hidden track and node, which sees
  `isRecording()` true as soon as ONE target of the device records: the player heard every earlier pass again under the new
  one, cumulatively, while the takes laid were muted as they should be (no clip mute can cut it: the note is not in the model).
  Under the flag `isLivePlayOverActive()` is false (nothing is kept) and `processSection` never replays what a buffer may hold.
  Branch `objekat-record-playover-0051` (`c568be26795`, published on the fork), commit on top of `objekat-record-loop-0050`
  (`10e6401b937`). File: `tracktion_MidiInputDeviceNode.cpp`.
- `0052` — **an input-message filter the host can consume with** (`tools/scenario_mapping_consume.py`,
  `tools/test_control_midi_filter.cpp`; docs/plan_midi_mapping.md, increment 2). `MidiInputDevice::handleIncomingMidiMessage
  (juce::MidiInput*, ...)` — the one door of CoreMIDI, of the injected virtual device and of the computer keyboard — first asks an
  optional `MidiInputMessageFilter` (a process-wide atomic pointer, `MidiInputDevice::setIncomingMessageFilter`): a message it
  consumes reaches nothing else (no device instance, no recording, no `keyboardState`, no « All MIDI Ins » mirror). With no filter
  installed the path is the old one. `handleIncomingMidiMessageReportingConsumption` is the same door returning whether the message
  was consumed (for a caller that mirrors by hand). Branch `objekat-mapping-0052` (`abc8e6281fa`, published on the fork),
  commit on top of `objekat-record-playover-0051`. Files: `tracktion_MidiInputDevice.{h,cpp}`.
- `0053` — **an aux return waits for the auxes of its level that send to it** (`tools/scenario_aux_to_aux.py`,
  docs/plan_retouches_2026-12-06_C_aux_vers_aux.md). `createAuxReturns` mounted every aux of a level as SIBLING branches of one
  SummingNode, with no order between them: an aux whose chain holds an `ObjBridgeSendPlugin` aimed at another aux of the same level
  could be read by its target before it had written the block (silence, `blocks_uncovered`). `ObjAuxReturnNode` takes an optional list
  of ORDERING inputs (last constructor parameter, empty by default; direct inputs whose audio is not consumed, awaited by
  `isReadyToProcess`); `createAuxReturns` builds the returns in a stable topological order (Kahn, ties by the order of `auxClips`)
  from the enabled `BridgeTapSource`s that aim at an aux reader, and enters a sending aux in the sum through a `ConnectedNode`. A loop
  (which the application's plan never lets through) is ignored, logged in a debug build. With no aux-to-aux send the graph is that of
  `0039`, node for node. Commit `69a59c51200`, on top of `objekat-mapping-0052`. Files:
  `tracktion_ContainerClipNode.{h,cpp}`, `tracktion_EditNodeBuilder.cpp`.
- `0054` — **the host decides which files may be memory-mapped** (`tools/scenario_volume_eject.py`;
  docs/plan_retouches_2026-12-06_E_ejection_disque.md). Tracktion's `AudioFileCache` MAPS every WAV / AIFF / float file it plays
  (`CachedFile` → `AudioFileUtils::createMemoryMappedReader`) and `BufferedAudioFileManager` maps the whole COMPRESSED file
  (FLAC, MP3…) that `WaveNodeRealTime` reads (`createMappedFileAndReaderFor`). A volume force-unmounted under such a file revokes
  its vnode and the next touch of a mapped page is a `SIGBUS` (`KERN_MEMORY_ERROR`) — on the `CacheRefresher` thread (every 250 ms
  stopped, 10 ms playing), on the audio thread, in an offline render; a mapped file also keeps the volume « busy », so the normal
  eject is refused. New `EngineBehaviour::canMemoryMapAudioFile (const juce::File&)`, default `true` (the stock behaviour, byte for
  byte). Asked at three doors: `AudioFileCache::getOrCreateCachedFile` (after the `activeFiles` lookup, BEFORE the memory-mapped
  format manager — it must be there: a gate only in `createMemoryMappedReader` would leave a `CachedFile` whose every open fails and
  a clip silent for ever; a null answer sends `createReader()` to its existing fallback, `createReaderFor` + `BufferingAudioReader`,
  which holds a descriptor), and `AudioFileUtils::createMemoryMappedReader` / `createMappedFileAndReaderFor` (belt and braces; the
  second cuts the compressed formats' mapped path: `BufferedAudioFileManager::get` answers null and `buildAudioReaderGraph` falls on
  `cache.createReader()`). Objekat answers `true` only for files of the BOOT disk (`OBJEngineBehaviour`, `statfs` + `f_fsid`).
  **Second part (was a separate `0055` until 9 December 2026, folded in before publishing): a graph the audio thread swapped out
  can be freed on request** (lot E, found by the first test run: a normal eject was
  still refused « Resource busy »). `LockFreeObject::retainRealTime()` swaps the pushed object with the one it replaces, so the
  REPLACED playback graph stays alive in the pending slot until the NEXT `pushNonRealTime()` — and its nodes own the file readers
  (a descriptor each). Removing a clip and rebuilding the graph therefore did not close its file, for as long as nothing else
  rebuilt (an empty edit builds nothing: for ever). New `LockFreeObject::releaseStaleNonRealTime()` (under the push mutex, which
  the real-time side only try-locks; clears the pending slot when no pushed object waits), exposed by
  `LockFreeMultiThreadedNodePlayer::releaseStaleGraph()`, `TracktionNodePlayer::releaseStaleGraph()` and
  `EditPlaybackContext::releaseStalePlaybackGraph()`. Nothing changes unless a host calls it. Called by
  `-[OBJEngineCore releaseStalePlaybackGraph]` while the eject approval polls the process's descriptors.
  Commit `2cedc0c5a29`, on top of 0053. Files: `tracktion_EngineBehaviour.h`, `tracktion_AudioFileCache.cpp`,
  `tracktion_AudioFileUtils.cpp`, `tracktion_LockFreeObject.h`, `tracktion_LockFreeMultiThreadedNodePlayer.h`,
  `tracktion_TracktionNodePlayer.h`, `tracktion_EditPlaybackContext.{h,cpp}`.
- **0053 and 0054 (retouches of 6 December 2026) are published on the fork (9 December 2026): `objekat-patches-3.5` =
  `objekat-retouches-0054` = `69a59c51200` → `2cedc0c5a29`, on top of `abc8e6281fa`. `0055` no longer exists (folded into 0054).
  The next free number is `0055`.**
- `0055` — **a clip's speed can follow a curve** (automation of the speed, 11 December 2026;
  `tools/scenario_speed_automation.py`, `tools/test_speed_warp.swift`). `EditToClipTimeReader` mapped clip time to source
  time as `clipTime × speedRatio`; under a `ClipTimeWarp` (new PUBLIC header `tracktion_ClipTimeWarp.h`, included by
  `tracktion_engine.h` so the host computes the same W) it maps through `W(t) = ∫₀ᵗ 2^(st/12)`, a piecewise-linear curve in
  semitones integrated in closed form. `TimeRangeReader` already resamples each block at its mean speed, so nothing else in the
  chain changes; the playhead's file time follows W too. The curve rides in the clip's state as `objSpeedWarp`
  (`"t:st;t:st;…"`, read by `createNodeForAudioClip`, folded into the node's state hash), so a render clone carries it. The host
  keeps `speedRatio` at 1 under a curve and lays the offset itself (`-[OBJEngineCore setSpeedWarp:forID:]`, `updatePosition:`).
  Commit `e5b903a5698`, on top of 0054. **Published on the fork (11 December 2026): `objekat-patches-3.5` = `e5b903a5698`.**
- `0056` — **the mirrored-plugin timer stops being quadratic** (12 December 2026, perf audit item 5;
  `tools/bench_audit_perf.py`). `Edit::MirroredPluginUpdateTimer::pluginChanged` ran a linear
  `addIfNotAlreadyThere` on every property write of every plugin, over a list growing by one plugin per
  object loaded or pasted, and its timer broadcast each queued plugin to every plugin of the Edit.
  Objekat sets no mirror (`masterPluginID`). Membership is a hash set of item IDs (not addresses: a
  plugin born where a deleted one lived is still queued), and nothing is broadcast when no plugin of the
  Edit is mirrored. Release, 1200 objects: opening 1.07 s → 0.28 s. Commit `b8b1b91acfd`, on top of 0055. **Published on the fork (13 December
  2026): `objekat-patches-3.5` = `objekat-perf-0056` = `b8b1b91acfd`.**
- `0057` — **a looping reader folds a position nobody set** (21 December 2026, audit pont 2026-11-16,
  constat 0; `tools/scenario_loop_phase.py`). The fold `IN + (pos mod L)` lived only in `setPosition`, and
  the resampler skips it when the requested position equals its own (0 at construction): a render reaching
  a looping clip at position 0 read the file linearly from 0, head included. `AudioFileCache::Reader` and
  `LoopReader` fold any position outside the loop on read. Commit `7c63850c4ad` (local branch
  `objekat-loop-0057`, on top of 0056), published on the fork.
- `0058` — **a looping container's local time may be negative** (21 December 2026, audit pont 2026-11-16,
  constat 5; `tools/scenario_loop_phase.py`). A looping group pulled below zero must keep the part of its
  pattern that falls there, so its descendants keep their true (negative) position inside the container.
  `Clip::setPositionAllowingNegativeTime` (start and offset unfloored), `setOffset` / `setEnd` keep a start
  already below zero, and a `ContainerClip`'s loop start is no longer floored at 0
  (`AudioClipBase::setLoopRange`, `ContainerClip::setLoopRangeBeats`). Only the bridge places a negative start,
  and only under a looping group (`hasLoopingAncestorForKey:`). Commit `ccb20147613` (local branch
  `objekat-loop-0057`, on top of 0057), published on the fork.
- `0059` — **a container plays live inputs through its own chain** (22 December 2026, group monitoring;
  `tools/scenario_group_monitor.py`). `ContainerClip::setObjLiveInputs (deviceIDs)`, runtime only (never in
  the ValueTree), and `ObjLiveInputNode`: the devices' input nodes summed with the container's content, in front
  of its plugins, never in a render. Heard only while the playhead is in the container's window, playing or
  stopped; nothing is targeted, no monitor mode is read. The live is not delayed by the content's latency.
  MIDI: a key held when the head leaves the window, or when the devices change, is ended (state on the clip,
  it outlives the graphs); a transport loop that goes straight back inside keeps it. An empty container
  with live inputs has a silent content instead of no node. Also: STOPPED, the block has no length, and a
  head standing exactly on the start of a clip is outside it (`CombiningNode`, `ContainerClipNode`); for a container
  that plays live inputs, or holds one that does (`playsObjLiveInputs`), it is inside, within one sample. Every other
  clip keeps the strict edge. Commit `41896d48928` (local branch
  `objekat-monitor-0059`, on top of 0058), published on the fork 23 December 2026.
- `0060` — **the block in which the latency ends is written from its middle** (23 December 2026;
  `tools/scenario_render_latency_start.py`). A render drops the graph's latency from its start; when that latency
  ended inside a block, `NodeRenderContext::writeAudioBlock` ignored the view's offset and wrote the block's
  beginning instead of its end: up to one block wrong at the start of every export, consolidation or isolated
  render, on every object, as soon as one plugin had latency. `toAudioBuffer` keeps the offset. Same fault in
  `ClipEffects`' writer (not used by OBJEKAT, fixed by reading). Commit `923eeb8eff0` (local branch
  `objekat-latency-0060`, on top of 0059), published on the fork 23 December 2026.
- `0061` — **a loop's start follows the clip's speed, like its length** (23 December 2026;
  `tools/scenario_loop_speed_in_point.py`). `WaveNodeRealTime` receives the loop in clip time, as it does the
  offset, and only scaled its LENGTH (`loop.rescaled (loop.getStart(), speed)`): with a speed other than 1, a loop
  that does not start at 0 in the file played the right period from IN / speed. A clip trimmed on its left was
  touched even with IN on its edge. Both bounds are multiplied now, as the old `WaveNode` did. Nothing compensated
  for it, neither the bridge nor the drawing, so nothing else changes; speed 1 is identical to the bit. **A project
  holding such a loop sounds different from before**: it now plays what its waveform shows. Commit `c42c6c7be9a`
  (local branch `objekat-patches-0061`, on top of 0060), published on the fork 23 December 2026.
- `0062` — **the key of a bus waits for the bus's own input** (23 December 2026;
  `tools/scenario_export_sends_keys.py`, sections K and L). A stem or the Main keyed by one of its OWN objects was not
  driven at all, in playback as in an export: the tap is upstream of the host, no rank tells them apart, and a
  `BridgeReaderNode` of rank 0 had no input, so it was processed before the tap had written the block. Outside a
  clip's chain the reader now declares the host's input as one of its own, shared with the direct side through a
  `ForwardingNode` (a `SummingNode` absorbs the inputs of a sum it is given, and would free the shared one).
  Every key on a bus gets that edge, whatever its source. **A project holding such a key sounds different from before**:
  it is now compressed. Commit `237c1a93c5a` (local branch `objekat-patches-0062`, on top of 0061), published on the fork
  23 December 2026.
- `0064` — **a tap knows the containers it plays in** (27 December 2026; `tools/scenario_send_follow.py`). A child's send that
  leaves its group follows the group's window, fades, volume and pan (S-MIX-16), which live on the GROUP's time, while the child
  of a looping group reads a folded one. `ContainerClipNode` names its frame (clip, time, the outer frame) on the thread that
  processes its content, and `BridgeTapNode` hands the chain of frames to the source (`processTapAncestors`). A tap in no
  container receives null. Commit `29f0820276d` (local branch `delicat/tout`, on top of 0062; alone, `6d52266a178` on `delicat/0064-envoi-suit-groupes`), published on the fork (`objekat-patches-3.5`).
  `0063` is a hole for good: that fix waited on a local branch and became `0067`.
- `0065` — **a clip cut while playing is heard as if it had not been cut** (27 December 2026; `tools/scenario_live_cut.py`).
  Five things made the handover audible: the sinc reader started with an empty filter (some 25 wrong samples: it now reads what
  precedes the position first, at the exact phase); a new `WaveNodeRealTime` always faded in (it no longer does when it takes up at
  the very sample, of the stream and of the file, where another left the same matter); `ContainerClipNode` handed its PLAYER to
  the next graph, which gave the new content to the old graph (it now hands over its time only); a reversed or proxied clip
  released its file 600 ms after ANY change, silencing every clip that reads it; and nobody could tell when the audio thread had
  taken the new graph (`isNewPlaybackGraphPending`). Commit `a7f2e261044` (local branch `delicat/tout`, on top of
  0064; alone, `a54fec25221` on `delicat/0065-coupe-en-lecture`: the two meet in `ContainerClipNode::process`), published on the fork (`objekat-patches-3.5`).
- `0066` — **a clip under a speed curve keeps to the curve, and an abandoned reversal leaves no file** (27 December 2026;
  `tools/scenario_loop_reverse_speed.py`). The resampler slides from the ratio of one block to the next one's over the block, so
  under a curve it read less than the block spans and lagged by some 130 samples x (speed - 1): the block is now read in slices of
  16 to 32 frames, each at its own mean speed and from its own place in the file. And a `ReverseRenderJob` cancelled because its
  last clip had gone (grouped, undone, another project opened) took the cancellation for a failure and copied the FORWARD file in
  place of the reversed one: every later clip on that file, played backwards, was heard forwards for the whole session. **A project
  with a speed curve sounds a few milliseconds at most away from before.** Commit `7f9bfa1cecd` (local branch
  `delicat/tout`, on top of 0065; alone, `d008a77a036` on `delicat/0066-courbe-a-l-heure`), published on the fork (`objekat-patches-3.5`).
- `0067` — **the end of a container waits for the latency of its content** (28 December 2026; `tools/scenario_group_end_latency.py`).
  First written as `0063` (`6c53e97e23e`, on top of 0062, never published). It is numbered after 0066 because it can only be applied
  after it: it is written on the frames of 0064 and the transport of 0065, and the series is applied in the order of its numbers.
  `ContainerClipNode` cut at its own end what a child's plugins deliver late: the group lost its last samples, as many as the
  latency. The end is now counted on what comes OUT, and the content is processed until a child's send has finished coming out of
  its OWN plugins (`drainNumSamples`), with neither sound nor notes of the content going further. A child's send leaves by the
  bridge and not through the container: `BridgeTapNode` cuts its copy to the windows of the containers around it, at its age.
  That age is what 0064 missed: just after a loop went back to its start, a latent send still delivers the END of the previous
  pass, and a plain subtraction put it before the group's start, where the group's window silenced it. `ContainerFrame` now finds
  the time of a PAST sample by folding again at each level (`materialPosition`, in place of `materialTime`), and
  `processTapAncestors` receives the age in samples. Not covered: a sidechain KEY taken in a cropped group still spills over; and
  where a looping GROUP goes back to its start, a child whose own window ends there still loses its latency (its window reads the
  clock without the folding; the Rust engine has neither). **Groups concerned sound different from before.** Commit `f8e9fefeb61`
  (local branch `objekat-0067`, on top of 0066), NOT published on the fork yet. The next free number is `0068`.

**Not carried over:** the 3.2 series' `0002-wavenode-dynamic-offset-time-for-varispeed` (the
`.patch` file no longer exists anywhere; the commit it carried survives only on the local engine
branch `objekat-patches`) and the commit
"A dynamic time offset for clips in nested groups". They serve only the
`DynamicOffsetNode` path, which this branch abandons in favour of `ContainerClipNode`
(step 1). `develop` has its own `setDynamicOffsetBeats` anyway.

## Rebuilding the engine branch from scratch

The series is a **history**, not a set of independent fixes: it applies
whole and in order. Several patches undo or fix an earlier one
(`0017` undoes `0007`/`0008`, `0015` fixes `0014`, `0012` fixes `0009`); skipping
one does not give an engine missing that feature, it simply does not apply.

**Every patch in the active series is tracktion.** The only two that touched juce, `0004` and
`0010`, were set aside on 3 September 2026 — see `pending/README.md` for what they did and what
it costs to be without them. There is therefore only one repository to rebuild, and `modules/juce`
simply stays on the commit the base already pins.

```sh
# the pinned base (develop at 2026-08-08) + the whole active series
git -C tracktion_engine checkout -b objekat-patches-3.5 494e91d2ff5
git -C tracktion_engine am --keep-cr $(ls engine-patches/3.5/0*.patch | sed 's|^|../|')
```

**`--keep-cr` is belt and braces, not a requirement — since 3 September 2026.** The option
protects the CRs of CRLF sources: without it, the `mailinfo` of `git am` strips them from the
body of the patch, which then stops matching the file, and you get a `patch does not apply` on a
patch that is perfectly sound (`git apply` accepts it, for its part, which makes the diagnosis
confusing). Only the JUCE sources were in that case, and `0010` was the only patch to touch
them. Verified on the active series: the 28 patches of the time applied with **and without** the option. It is
kept anyway, so that putting `0010` back does not silently break the procedure.

The other snag on a fresh clone **used to be** the tracktion `.gitmodules`, which named juce as
`git@github.com:juce-framework/JUCE.git`, over SSH — needing a key registered on GitHub. That
broke a plain `git clone --recurse-submodules` one level down, and `tools/rebuild-engine.sh`
only papered over it (it rewrites URLs at rebuild time, `--ssh` to stop it) — a recursive clone
does not go through the script. Patch `0031` settles it in the branch itself: juce is named over
HTTPS, same repository, same commit.

Verification: `git -C tracktion_engine log --oneline 494e91d2ff5..HEAD | wc -l`
must give as many as there are archives in the active series — today **64** (`0001`→`0067`, holes at
`0004`, `0010` and `0063`). On THIS machine's branch it gives **66**: the history there also
holds a perf patch and its revert (`a1d7c5b13ae`, `43f32a1e866`), whose sum is nothing. That number moves
with every patch added and with every one set aside; `ls engine-patches/3.5/0*.patch | wc -l`
says it without getting it wrong.

There is **no gitlink to realign any more**: with `0004` set aside, `modules/juce` stays on the
commit the base pins, `37c894f83d379179b2070d437ccd0f1cd9af9576`, which is public at
juce-framework. That was the whole point of taking those two patches out — see `pending/README.md`.

What has not changed is that the tracktion HEAD obtained cannot equal `main`'s gitlink:

```sh
git -C tracktion_engine rev-parse HEAD   # DIFFERENT from main's gitlink, that is normal
```

`git am` remakes the commits with a different committer and a different date, so the SHAs are
necessarily other than the original machine's.

The submodule will therefore stay "modified" in `git status`. Do not commit that change, and
above all **never run `git submodule update` again**: it would go back to the original commit,
unfindable on any server, and would lose the rebuilt branch.

### After a new engine commit

Regenerate the archive and add it to the series, otherwise the commit exists only in the
local submodule and disappears at the first `git submodule update`:

```sh
git -C tracktion_engine format-patch -1 --start-number <N> -o ../engine-patches/3.5
```

## On the Xcode project side

JUCE 8.0.13 forces three adaptations, already committed on this branch:

- the `juce_audio_processors_headless` module (new, and `juce_audio_processors` depends on it) →
  `objekat/JUCEModules/juce_audio_processors_headless_impl.mm`;
- `juce_gui_basics` split into 5 compilation units →
  `juce_gui_basics_{2,3,4,5}_impl.mm`;
- the VST3 SDK followed the headless module → the path added to `HEADER_SEARCH_PATHS`
  (the old one is kept, so that the project stays valid on both versions).
