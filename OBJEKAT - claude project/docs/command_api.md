# OBJEKAT — the command API

*The contract for external driving. A living document: `help` is the authority, this file explains.*

---

## What it is

A UNIX socket speaking JSON-lines, through which **everything the interface does can be
asked for from the outside**: a script, a test harness, an assistant. The API is not a
layer running alongside the model — every command calls the method the corresponding
button already calls. That is the condition for it never to lie: there are not two
paths that could diverge.

**Enabling it**: nothing to do in the windowed app, which always listens.
A `--headless` launch asks for it with `--api`.

**Socket**: `~/Library/Application Support/Objekat/objekat.sock`, or `--socket=<path>`.

**Several apps open**: each has its own socket and never touches another's. The first one has the usual address; the
next ones take `objekat-<pid>.sock` in the same folder. A script launched from an app receives that app's address
(`OBJEKAT_SOCKET`). From outside, `tools/objekat_cli.py --list` lists the open apps with their project and socket. An
explicit `--socket=` already in use is refused.

> ⚠️ **Two limits that cost dear if ignored.**
> 1. Arguments with a value are written **`--key=value`**, never `--key value`: `NSUserDefaults`
>    pairs each `-` token with the next, the leftover becomes a "file to open"
>    for AppKit, and the app starts **with no window at all**.
> 2. A socket path must be **under 104 bytes** (`sockaddr_un.sun_path`). Beyond that,
>    the system reports nothing whatsoever; the app now refuses explicitly.

---

## The protocol

One request per line, one response per line, UTF-8.

```json
{"id": 1, "cmd": "object.add", "params": {"path": "/sounds/kick.wav", "lane": 2, "start": 4}}
{"id": 1, "ok": true, "result": {"id": "…", "lane": 2, "start": 4, "duration": 1.83}}
```

The parameters can also be laid **flat** beside `cmd`, purely as command-line
ergonomics (`{"cmd": "transport.seek", "seconds": 3}`). As soon as `params` is present, that is
what counts.

On failure:

```json
{"id": 1, "ok": false, "error": {"code": "not_found", "message": "unknown object: …"}}
```

### Error codes — a stable contract

A script must branch on the `code`, never on the `message` (which is English meant for
a human and may be rewritten).

| code | meaning |
|---|---|
| `unknown_command` | the name does not exist in the registry |
| `bad_params` | a parameter is missing, mistyped, or not one of the choices |
| `not_found` | the object, stem, plugin or job named does not exist |
| `invalid_state` | the app is not in a state that allows the operation |
| `engine_error` | the audio engine refused or failed |
| `timeout` | the wait expired (`wait_idle`, `job.wait`) |
| `internal_error` | an untyped error reported by an adapter |

**A value beyond its limits is brought back to them, not refused, and the answer says so**: its `result` then carries
`limited`, `{parameter: the value kept}` (for a list of points, how many were brought back). No `limited` = everything was
taken as given. A gain rounded to the tenth of a dB is not a limit.

---

## Describing itself

```
help                    → every command, its parameters, its undo policy
help {"name": "…"}      → the detail of a single one
```

**`help` is the source of truth.** The MCP shim generates its tools from it, and nothing in the
repository copies the list out — a duplicated list diverges at the first addition, and nobody
notices before a call fails.

**Hidden aliases.** A command family renamed keeps its old names answering, transparently —
today that is the `consolidate.*` family, whose names were `definition.*` before 24 September
2026. `execute` resolves an alias to its target before dispatch, so behaviour and undo policy are
identical either way; a bare `help` never lists an alias (a script discovering the API fresh is
only ever offered the current name), and `help {"name": "definition.make"}` answers
`consolidate.make`'s own description with an added `"alias_of": "consolidate.make"`, which is how
a script can find the name to move to. Nothing else in the repository is aliased at the moment.

The rename only ever touches what a reader sees — commands, labels, error messages. The
`consolidate.*` family's own response fields, and the session's JSON keys, are a DATA CONTRACT
and keep their historical names on purpose: `consolidate.list`'s `definitions` / `placements`,
`consolidate.state`'s `definition`, `perf.census`'s `object_definitions` / `object_instances`, and
the session file's `definitionID` / `objectDefinitions` / `dependsOn[].definitionID` (@see
`SessionSchema`). A script written against any of these needs no change.

---

## Undo is carried by the bus

A script **never** has to worry about laying an undo entry. Each command declares (and
`help` publishes) one of three policies:

| policy | what happens |
|---|---|
| `none` | a pure read, or a gesture the interface itself does not make undoable |
| `bus` | the bus lays the undo beforehand, and **removes it if nothing moved** |
| `handled` | the method called already pushes its own; wrapping it would make two entries for one gesture |

Two useful consequences: a command that changes nothing does not pollute the stack, **and does not
cost the pending redo** (redoing stays possible after a no-op — the interface does not go that far).

Two gestures are deliberately on `none` although they modify something:
`group.expand` (the interface does not make opening a group undoable) and
`plugin.set_param` (the state lives in the engine instance, it is only captured into the model at
the serialisation points — an undo would put nothing back there, and claiming otherwise would be worse
than abstaining).

---

## Determinism: `wait_idle`, jobs, batches

### `wait_idle`

The model defers a lot of work (sound-object mirrors, re-bake cascades, plugin
scanning). So a read launched just after a write can observe an intermediate state.

```json
{"cmd": "wait_idle", "params": {"timeout_ms": 5000, "settle_ms": 0}}
```

Quiescence **reads the existing state** (`bakingIDs`, `recomputingConsolidateIDs`,
`isCascadingRebake`, `isScanning`, the pending debounced work) instead of instrumenting the
hot paths: no counter to unbalance. In exchange, **the engine's deferred work
stays invisible** — that would take modifying `OBJEngineCore`. Hence `settle_ms`: a grace delay to
ask for explicitly when the measurement that follows depends on the audio graph and not on the model alone.

A `timeout` returns in `details` **what was still in flight**: a wait that expires without
saying what it was waiting for cannot be diagnosed.

### Jobs

Long commands return a `job_id` at once rather than lie about unfinished
work: `plugin.scan`, `consolidate.make`, `consolidate.edit_commit`.

```json
{"cmd": "consolidate.make", "params": {"id": "…"}}      → {"job_id": "job-1"}
{"cmd": "job.wait", "params": {"id": "job-1", "timeout_ms": 30000}}
```

`job.status`, `job.list` complete the set.

`plugin.scan`'s result: `plugin_count`, `scanned` (how many were read), `progress` (`told`: how many times the browser's bar was
told where the scan is, `ordered`: never backwards, `last_name`).

**How far a consolidated render has got.** While a bake runs, `consolidate.state` answers
`renders`: one entry per render in flight, `{"kind": "bake", "object": …, "progress": …}` for a
bake or a commit (the object wearing the veil), `{"kind": "rebake", "definition": …, "progress":
…}` for a cascade's automatic re-bake (keyed by the definition, whose instances all show it).
`progress` is 0…1, rounded to the hundredth, `null` until the engine has answered for that render,
and it is the value the filling circle on the block DRAWS — the one store the circles read, not a
second reading of the engine. The list is empty once no render runs. It is the engine's own
`EditRenderer` count (the export's), polled at 10 Hz, so a render shorter than a tick may never
show a reading at all.

### Closing a consolidated object: everywhere, or as a variant (`consolidate.set_close_mode`, `consolidate.edit_commit`)

A consolidated object carries ONE setting, `close_mode`, that says what closing an edit session does
when the content changed: `ask` (the default, and what a file written before format 38 reads as),
`propagate` (every instance takes the new content) or `variant` (the instance that was opened leaves
for a NEW consolidated object: new definition, new id, revision 1, its own wave and sidecar, named like
the original with its number incremented — "Kick" → "Kick 2" — and the same name copied onto the
instance's label; the other instances and the original definition are not touched, nothing is
re-baked, no cascade). The setting belongs to the object (its definition), not to an instance.

- `consolidate.set_close_mode {id, mode}` — `id` is the definition id (as `consolidate.list` gives it),
  `mode` is `ask`, `propagate` or `variant`. One undo point, none if nothing changes. Changing it while
  the object is open acts at once on the other instances: in `variant` they are given back their baked
  clip (nothing mirrors the edit), otherwise they are mirrored again.
- `consolidate.list` — every definition gains `close_mode`, `instance_count` (its placements, plus the
  definitions whose content holds it: an instance nested in another consolidated object counts, though
  nothing on the timeline shows it), `linked` (the placements the violet link traits join together) and
  `variant_available` (`instance_count > 1`: a closing needs somebody else to answer to. The name is
  historical: it now drives the greying of the WHOLE 3-position selector, not the "Variant" position alone).
- `consolidate.list` — `picture` `{file, width, height, fps}` of a definition whose content shows an image: the
  ProRes movie written beside its wave (same name, `.mov`). null without an image.
- `consolidate.video_format {format?}` — reads, or sets, the ProRes flavour of those movies: `lt`, `422`, `hq` (a
  preference of the app). A content with holes or fades is written in 4444 whatever the choice.
- `consolidate.state` — gains `close_mode`, `instance_count` and `variant_available` of the open object, and `linked_with`
  (what the open instance is joined to; EMPTY while the object closes in `variant`: that instance is on
  its way out of the group).
- `consolidate.edit_commit {mode?, remember?}` — `remember` (default false; needs `mode`, otherwise
  `bad_params`) also stores `mode` as the object's own setting (`close_mode`), as the "Remember" box of the
  Ask dialogue does. The setting is written by the closing itself, AFTER its undo point and BEFORE a variant
  is built (so the variant inherits it): one undo gives back the content AND the setting. Nothing is
  written for a closing with nothing changed, a failed render or a Cancel. The answer (immediate and
  `job.wait`) carries `remembered`. `mode` (`propagate` or `variant`) decides THIS commit and wins over
  the setting, without changing it. Without it the setting applies; with `ask`, a changed content and
  other instances using it, the answer is `invalid_state` ("mode required") and the session stays open
  — a command never opens a box (the interface's box is the one that asks). An object nobody else uses
  has nothing to ask about (it propagates), and a closing with NOTHING changed forks and re-bakes
  nothing and needs no mode. **Everything here needs another instance**: with a single one
  (`variant_available` false, the whole selector greyed) the closing applies everywhere whatever the setting or the `mode` says —
  no error, no fork — and the stored `close_mode` is NOT rewritten (`set_close_mode` still accepts
  `variant`; it takes effect again as soon as a second instance exists). The answer carries `forked`
  (`true` only when this commit really leaves for a new object; false when applied everywhere or when
  nothing changed), in the immediate reply and in the `job.wait` result.
  One undo point for the whole commit: undoing it gives back the object as it was before the opening,
  the variant gone; redo brings it back.
- The interface's own closing (the double click on the open object) with `ask`, a changed content and
  other instances using it raises ONE box — "Apply the changes to “name”?", the count of the others,
  Everywhere / New variant / Cancel (Cancel: the session stays open, no undo point). The box carries a
  "Remember" check box (`NSAlert` suppression button): ticked, the answer (Everywhere or New variant) becomes
  the object's `close_mode` when the closing succeeds, so the box is not asked again; Cancel remembers
  nothing. A script meets it only through the dialogue policy, which answers in its place and
  records it (`app.dialogs`): `assume_yes` = Everywhere (`answer: "everywhere"`, never remembered), `assume_no` and a
  session with no interface = Cancel (`answer: "cancel"`). No box when nothing changed, when the setting
  is not `ask`, or when nobody else uses the content.
- Closing a variant INSIDE another consolidated object's open content points that instance at the
  variant: the parent's `dependsOn` records the new definition when the parent closes.
- A consolidated object pasted into another tab is a new definition and keeps its `close_mode`.
- A closed instance takes `object.set_speed` / `object.set_reversed` like any clip, and opening then
  closing keeps both (the session plays the content at speed 1 and forwards).
- `consolidate.state` — `content_root_neutral`: whether the open content root is a NEUTRAL frame
  (a non-infinite group with no plugin / instrument / ARA source, 0 dB, centred, unmuted, no fade, no send,
  no automation, no loop, no marker, no recording input, and a window equal to the span of its children),
  read LIVE; null when no session is open.
- `consolidate.unmake` on an instance whose content root is neutral leaves that root out: the detached
  group holds the sounds directly (one level, same sound, same mix). A root that is not neutral stays
  a group below the detached one. No format change.
- **Crossing the content's edge** (`group.reparent`, `group.eject`, a drag): an object may be taken OUT of the
  open content (to the root, or to another group) and an object from outside may be dropped INTO it. The stage
  and the content root themselves still cannot be taken out of place (`invalid_state`). The session reads what
  crossed, against the project as it was before the opening: **Cancel** puts the sounds that left out of the world
  again (the instance gives the content back whole, no duplicate) and the sounds that entered back where they were
  (same parent, lane and start — the old build lost them); the **⌘Z of the commit** does the same. After a commit
  the sounds that left stay outside as ordinary objects, the content no longer holds them.
- **`edit.undo` / `edit.redo` go through the door of ⌘Z / ⇧⌘Z**, an open object included: one step at a time, the object stays
  open, the mirrors follow after the usual 0.6 s. Undoing the step of `edit_begin` closes it as it was, `edit.redo` opens it again.
  During the render of an `edit_commit`, `edit.undo` stops that render and nothing else: the object is still open. After a commit
  its steps are one. `edit_cancel` asks for `discard` only when something is left to lose. Each marks the project modified.
- Session format 37 → 38: `objectDefinitions[].closeMode` (absent or unknown = `ask`).
- Session format 38 → 39: `video` on a clip (the picture of an imported movie: `pixelSize`, `nominalFPS`); absent = an
  ordinary clip, which is every session written before 39. See "Video: the picture" below.
- Session format 39 → 40: top-level `controlMappings` (the control mappings: a MIDI CC / note / key tied to a FIXED target);
  absent = none, which is every session written before 40. See "Control mapping" below.
- **Dropping into an open object whose content is a lone clip** (`debug.file_drop`, `clipboard.paste`,
  `group.reparent`, any door onto `addChild`): the content root A is ENVELOPED in a new neutral group A'
  (A's window, lane 0) on the first addition, the new material lands inside A', and the session's
  `content_root_id` of `consolidate.state` becomes A'. A second addition finds A' already a group and
  wraps nothing. A group content is untouched. No auto-growth: A' keeps A's window. Cancelling the
  session restores the model exactly (same `export.run` mix as before); a drop that places nothing
  pushes no undo point and leaves the project unmodified.

`tools/scenario_consolidate_variant.py` asserts all of it.

### `batch`

Runs a sequence under **a single undo**.

```json
{"cmd": "batch", "params": {"commands": [{"cmd": "…"}, {"cmd": "…"}], "stop_on_error": true}}
```

> ⚠️ **`coalesce` is `false` by default, and must stay so.** Under coalescence, the lane
> flattening cache is frozen for the whole length of the batch: a command that reads it
> works on a stale photograph and **does nothing without saying so** (observed: a coalesced
> `object.duplicate` returns "ok, failed=0" and duplicates nothing). That cache is read in
> around a hundred sites — selection, cut, clipboard, groups, aux, MIDI, sound objects.
> Coalescing gains one cache rebuild; it costs a command that lies.
> Only turn it on for a batch of **pure independent writes**.

### Loading a project — progress, cancellation, reentrance

`project.open`'s contract is unchanged: by default it waits for the whole load (teardown,
structure, plugins, stems/routing, finalise) before answering, exactly as before the progress
overlay existed.

```json
{"cmd": "project.open", "params": {"path": "/…/Project.objekat"}}
→ {"path": "…", "name": "Project", "object_count": 42}
```

`repair_plugin_ids` (required for such a file: without it the opening is refused) `true` re-keys plugin ids that the file holds under several
hosts — see "Duplicated plugin ids" below.

Pass `"async": true` to get an immediate answer instead, and follow the load with
`project.load_status` and/or `wait_idle`:

```json
{"cmd": "project.open", "params": {"path": "/…/Project.objekat", "async": true}}
→ {"path": "…", "status": "loading"}

{"cmd": "project.load_status"}
→ {"loading": true, "phase": "plugins", "fraction": 0.62,
   "project_name": "Project", "elapsed_ms": 1840,
   "plugin_index": 7, "plugin_total": 11, "current_plugin": "Saturn 2"}

{"cmd": "wait_idle", "params": {"timeout_ms": 30000}}   // also blocks on a load in flight
```

`fraction` is **monotonic** over the whole load (0…1); the weights behind it are fixed
(`0.05`/object, `1` per FX chain compiled, `2` per instrument, `2` for teardown-per-plugin and
finalise) and are **never learned or remembered** from one load to the next. `phase` is one of
`teardown`, `structure`, `plugins`, `stems_routing`, `finalize`; `plugin_index`/`plugin_total`/
`current_plugin` are only present during `plugins`. Once the load is over, `loading` goes back to
`false` and a `last_load` object appears (`success`, `cancelled`, `duration_ms`, `path`, and
`error` on a decode failure) — read it if a poll arrives after the load has already ended.
**Duplicated plugin ids — detected at every load, repaired only on request.** A session whose JSON
was edited outside the app can carry the same `ObjectPlugin.id` under several hosts; the engine holds
ONE instance per id, so only one of them gets the plugin and the others play dry. The load always
DETECTS it and never repairs on its own: `project.open` and `tab.open` take `repair_plugin_ids`
(bool). A file with such duplicates needs the answer: without it the opening is refused, nothing changed. `false` leaves the file's duplicates in the model (the engine copes: the first
host to compile an id keeps the instance, the others play without it, and the operations addressed by
(plugin, host) are refused for a foreign host); `true` gives a fresh id to every later occurrence
(the first keeps its id, the host's automation follows) and the project opens **modified**
(`app.info` `dirty: true`; nothing is written until a save). The API NEVER raises the alert the
interface shows (Repair / Copy report / Don't repair), with or without a window. There is no command to repair after the load: reopen with `repair_plugin_ids: true`.
`last_load` carries:

- `repaired_plugin_ids`: the ids re-keyed (`0` for a sound file, or when not asked to repair);
- `duplicate_plugin_id_count`: how many ids the FILE held more than once (repaired or not);
- `duplicate_plugin_ids`: `[{id, sites: [{host_id, host_kind ("object" | "stem"), host_name,
  plugin_name, fx_link, fx_link_id, json_path, keeps_id}]}]`, in file order — `json_path` is a path
  from the root of the manifest (`items[3].kind.children[1].plugins[0].fxBlock.plugins[2]`,
  `stems[2].plugins[4]`, `….rack.voices[0][2]`, `….instruments[0]`), and `keeps_id` is true on the
  first site only (the entry that keeps its id);
- `plugin_id_report`: a plain-ASCII English text (`null` when the file is sound) that tells a language
  model how to fix the file by hand (new UUID per FIX entry, that object's own automation re-pointed,
  nothing else touched). It is what the alert's "Copy report" puts on the pasteboard.
- `fx_link_divergence_count`, `fx_link_divergences`, `fx_link_divergence_report`: the FX link bins
  whose ATTACHED members do not decode to one state, as the FILE held them (F4, 4 October 2026 —
  see `fxlink.divergences` below for the entries' shape). Detected at every load, NEVER repaired by
  it: an opening by a hand (menu, ⌘O, Finder, recent projects, a tab reload) then shows the alert
  "Some FX links in this project have members that do not sound alike" (Repair / Copy report / Don't
  repair, and a box "Align on the state most members share rather than on the definition"); the API
  never shows it, and repairs only through `fxlink.repair_divergences`.
- `newer_format`: the file's format number when it is NEWER than this app's, else `null`. Such a project opens
  after a warning (`app.dialogs`), and `project.save` / `tab.save` refuse to write over it: `project.save_as`
  elsewhere. A file of format 24 or older is refused (`invalid_state`, the message names the format).

**While a project is loading, almost every other command answers `invalid_state` ("project
loading")** — the model is being rewritten under it. The only exceptions: `app.info`,
`project.load_status`, `wait_idle`, `app.dialogs`, and `project.cancel_load` (below). `wait_idle`'s
`in_flight` also names `"project loading"` explicitly.

`project.cancel_load` requests that a load in flight stop at its next SAFE point — between two
plugin compiles, never mid-compile — and settle on an empty, coherent project (the same teardown
`project.new` uses). It is an addition to the command surface made to verify the overlay's Annuler
button headlessly; it was not in the original plan's own list of API changes.

```json
{"cmd": "project.cancel_load"}   → {"ok": true}
```

Internally, the engine reads the document only once the load is over
(`OBJEngineCore.beginBulkLoad`/`endBulkLoad`). Each phase's own duration is logged as `[LOAD] <phase> <ms> ms` (the
plugin phase adds `, <n> plugins`), plus `[LOAD] total <ms> ms` at the end
(`[LOAD] cancelled after <ms> ms` on a cancellation) — English, machine-facing, not through `L()`.

### Tabs (`tab.*`) — several projects, one engine

**One `OBJEngineCore`, one `EditViewModel`, several project documents taking turns being the
active one.** A per-tab engine was ruled out: `OBJEngineCore`'s callbacks are
`__unsafe_unretained`, so a second instance — or tearing the one there is down and rebuilding it —
is exactly the crash the project's engine rule exists to prevent. A tab switch is therefore always
the same three moves: park the outgoing document, load the incoming one through the very door a
project opening uses (non-cancellable), unpark what it carried (undo history, selection, cursor,
caret, time selection, loop, viewport).

**The context stays the ACTIVE tab.** Every command outside this family — `object.*`, `plugin.*`,
`transport.*`, `project.get_state`… — keeps reading and writing the session exactly as before;
`tab.*` is the only door onto the workspace itself. `app.info` carries `tab_count` and
`active_tab` alongside its usual fields.

```json
{"cmd": "tab.list"}
→ {"tabs": [{"id": "…", "index": 1, "name": "Mix 1", "path": "/…/Mix 1.objekat",
             "dirty": false, "active": true},
            {"id": "…", "index": 2, "name": "Untitled", "path": null,
             "dirty": true, "active": false}],
   "count": 2}

{"cmd": "tab.new"}                          → the new tab's own object (as above), now active
{"cmd": "tab.select", "params": {"index": 2}}   → that tab's object, now active
{"cmd": "tab.select", "params": {"id": "…"}}    → same, by id

{"cmd": "tab.open", "params": {"path": "/…/Other.objekat"}}           // + "repair_plugin_ids": true, see "Loading a project"
→ {…, "already_open": false, "reloaded": false}   // opened in a NEW tab
→ {…, "already_open": true,  "reloaded": true}    // a tab already held it: brought forward and
                                                  // RELOADED from disk (back to the last save)
{"cmd": "tab.open", "params": {"path": "/…/Other.objekat", "discard": true}}
                                                  // same, even if that tab has unsaved changes

{"cmd": "tab.move", "params": {"index": 3, "to": 1}}   → the moved tab's object, "index": 1
{"cmd": "tab.move", "params": {"id": "…", "to": 2}}    // same, by id

{"cmd": "tab.close"}                             // the active tab, if clean
→ {"ok": true}
{"cmd": "tab.close", "params": {"discard": true}}   // even if modified
{"cmd": "tab.close", "params": {"id": "…", "discard": true}}   // a specific, inactive tab
```

`tab.select`/`tab.close` accept `id` (from `tab.list`) or a 1-based `index` in the SAME order
`tab.list` shows. `tab.close` on the last remaining tab, or on a modified tab without
`"discard": true`, answers `invalid_state`. A switch refused because a DIRECT export (or
any export still `preparing` — a background render on its own copy does NOT block, @see "Tabs and
exports" in the Export section), a recording or a load is under way (`tab.select`/`tab.new`/`tab.open` all check this BEFORE
touching anything, so a refusal never half-parks a tab) also answers `invalid_state`, naming the
reason in English.

**A work goes on in its own tab.** A consolidation, the edit of a consolidated object and a video import do not hold the
tab: it can be left, and the result is laid in ITS project when the tab comes back. `tab.list` says it in `"work"`
(`render`, `consolidateEdit`, `videoImport`, or null). Until then:
- `tab.close` on that tab, and `tab.open` on its file, answer `invalid_state`, `"discard": true` or not;
- `job.wait` on its render, and the answer of its `video.import`, come only once the tab is back: a script that leaves the
  tab sends `video.import` from another connection;
- `wait_idle` only speaks of the tab in front.
Two tabs holding two versions of one project cannot render the SAME object at the same time: the second is refused.

Opening a file a tab ALREADY holds (the active one or another) never opens a second copy: that
tab is brought forward and its document is RELOADED from disk — the state of the last save, which
is how one goes back after a mistake (the app's Open…, Recent projects and a Finder double-click
do the same, asking Save / Don't Save / Cancel first when the tab is modified). For `tab.open`, a
modified tab is refused (`invalid_state`, "tab has unsaved changes — pass discard: true") unless
`"discard": true`, and the refusal is decided BEFORE any switch: nothing moves. The reload is not
cancellable, the undo/redo history starts over (as at any opening), and it is refused for the same
four reasons as a switch. A clean tab reloads with no condition.

`tab.move` is the tab bar's drag-to-reorder without the hand: the tab named by `id`/`index` ends
up at the 1-based position `to` (`1…count`, anything else is `bad_params`), the others closing up
around it. It changes the ORDER and nothing else — the active tab stays the active one, no
document is parked or loaded — and everything that names a tab by position (`index` here,
⌘1…9, ⌃⇥ / ⌃⇧⇥ in the app) reads the new order straight away. Moving a tab to where it already
is succeeds and changes nothing. It is not refused by an export, a render or a
consolidated-object edit (a reorder touches no document); it IS refused, `invalid_state`, during
the short span of a tab switch itself, when the workspace is between parking one document and
restoring another.

Two commands outside this family are tabs-AWARE without becoming part of it, for backward
compatibility: `project.open` on a path already open in a tab brings that tab forward and reloads
it in place from disk, WITHOUT confirmation as ever for this command (`{"already_open": true,
"reloaded": true, "tab": "…"}` added to its usual answer — reopening the ACTIVE tab's own file
reloaded it in place before tabs existed, and another tab's file now does the same);
`project.save_as` onto a path another tab already has open answers `invalid_state` rather than
write over it (writing there would silently orphan whatever that other tab still holds in memory
the next time IT saves).

`project.save` / `project.save_as` that could not write answer `invalid_state` with the reason in
parentheses (folder gone, or the system's own words: disk full, protected folder). The menu's Save and
Save As show it instead; `debug.save_menu [path]` (DEBUG) runs those doors, `tools/scenario_save_failure.py`
checks them.

`tab.list` is one of the few commands still answered while a project is loading (alongside
`app.info`, `wait_idle`, `app.dialogs`, `project.load_status`, `project.cancel_load`) — the tab
strip itself must stay readable through a switch. `wait_idle`'s `in_flight` names `"tab switch"`
for the short span between parking the outgoing tab and the incoming one's own load actually
starting, which `project loading` alone does not cover.

All `tab.*` commands carry undo policy `.none`: switching, opening or closing a tab is a WORKSPACE
operation, with nothing an `EditSnapshot` has anything to say about.

### Measurement

`perf.measure` separates `model_ms` (the model's work) from `frame_ms` (the time during which
the main loop stayed busy afterwards: SwiftUI invalidations, relayout). That
distinction is the heart of the project's measuring method. `perf.census` counts the project.

`perf.census` also carries `regimes`: which regime the timeline's VISIBLE blocks were last drawn in
(`Shared/TimelineRegimeMeter.swift`). A block reaches the screen as a row of the batched Canvas or
as a rich SwiftUI view of its own, and the two cost very differently, so this is the number every
"it is slow with many objects" question starts with. Fields: `clips_canvas`, `clips_rich` (every
block that is not a group and kept a SwiftUI view — an aux and a MIDI clip always do),
`groups_canvas`, `groups_rich` (a group's block, or an infinite group's band), `group_bands_canvas`
(the tinted inline bands of the open groups — one per OPEN group, culled or not) — all of them the
counts of the LAST evaluation of the blocks layer, never summed across frames, visible blocks only
(the viewport plus an 80 px margin) — and the two cumulative `passes` (evaluations of the blocks
layer) and `canvas_draws` (draws of the batched Canvas), zeroed by `perf.census {reset: true}`.
`groups_canvas` counts the groups drawn by the Canvas; a group stays rich (`groups_rich`) when it is an infinite bus, renamed, baking, an open consolidated object, under the volume / pan / aux tools (or hovered under the stem tool), previewing a drag / trim / resize / fade, or having one of its loop bounds dragged. Zero everywhere in
`--headless` mode: nothing is drawn there. `tools/bench_groups.py` prints them on its `setup` line.

`regimes.rich_reasons` says WHY the rich blocks are rich: a histogram with one entry per block
(`clips_rich + groups_rich` in all), counted in the same loop as the partition, from the very
answer that put the block there — the FIRST rule met, in the order `TimelineView.clipRichReason` /
`groupRichReason` test them, so a block that is both renamed and under the Volume tool counts as
`rename`. Every key is present, at 0 when unused: `tool_hover` (Volume / Pan / Aux armed and the block aimed at), `tool_span` (the same tools, a block a viewport edge cuts), `stem_hover`
(Stem tool armed and the pointer on the block), `midi` (a MIDI clip whose piano roll is open),
`aux` (never produced any more: an aux is drawn by the Canvas, an infinite one counts as `infinite`),
`consolidate` (an instance whose definition is being re-baked), `rename`, `bake`, `infinite` (an infinite bus, group or aux), `editing` (an open consolidated object). `regimes.foreach_layers` / `foreach_total` give the element count of
each `ForEach` layer of the timeline's body that is evaluated on every pass (`rich_blocks`,
`piano_rolls`, `automation_bands`, `automation_bezels`) and their sum — an element is the root of
one SwiftUI subtree, so this is the number a layer is paid in. The layers that used to be there and
are now ONE Canvas each, culled to the viewport, no longer report (`lane_rows` and `range_masks` and
`piano_roll_tints` since E1).

`perf.audio_probe {action: "reset", pair?}` keeps the outputs of a pair (1, the default, = 1-2). `perf.audio_probe {action: "stats"}` summarises what the audio probe recorded since the last `reset` (app launched
with `OBJ_AUDIO_PROBE=1`; add `OBJ_AUDIO_PROBE_MUTE=1` to measure without sound): `probe.cpu_mean` / `cpu_p99` / `cpu_max`
(the figure compared to the 0.98 limit), `late_callbacks` (a gap between two callbacks above
1.5 blocks), `max_gap_ms`, `muted_blocks` (cpu above 0.98: the next block is cut), `block_size`, `sample_rate`. It also
answers, with or without the probe (`probe_installed`), the parallelism set-up: `threads` (`requested` = compute
threads, audio thread included, `worker_threads` = what the engine pool really gets, `performance_cores`,
`logical_cpus`, `pool_strategy`) and `workgroup` (`wanted`, `device_offers`, `active`, `max_parallel_threads`,
`rebind_pending`). Environment variables, read at launch so that two builds need not differ: `OBJ_AUDIO_WORKGROUP=0`
(no Apple audio workgroup; default on), `OBJ_AUDIO_THREADS=N` (default: the performance cores,
`hw.perflevel0.physicalcpu`), `OBJ_THREAD_POOL_STRATEGY=<conditionVariable|realTime|hybrid|semaphore|lightweightSemaphore|lightweightSemHybrid|0-5>`.
`tools/cpu_threads.py` gives the matching per-thread view of the process (see its header for the `sample` /
`xctrace` recipes).

`perf.xruns` returns `count`, the audio xrun counter (callbacks whose processing outlasted the block duration,
cumulative since the output device was last opened; `null` without an open device) and `device_generation`
(`AudioDeviceStatus.generation`: a reopen zeroes the count and moves it, so only compare two readings with the
same generation). Needs no probe. A budget-overrun count, not a hardware dropout detector: JUCE's CoreAudio
backend reports no native count.

`perf.waveforms` snapshots the waveform cache's own counters (mipmaps computed vs. read from
disk, bytes written, region decodes/evictions, in-flight/peak concurrency), plus the current
densities, sample-mode threshold, `.wfc` format version and the project's `waveforms/` folder.
`stereo_mipmaps` counts, among the mipmaps computed or read, those that carry TWO lanes — a
stereo source, drawn as two stacked waveforms (left above, right below); a mono file and a file
of three channels or more carry one. A stereo file weighs twice a mono one in
`peak_bytes_in_memory`, in `bytes_written` and in `region_bytes_in_memory`. Format version 4
(since 25 September 2026) is the one that stores the lanes; a v3 `.wfc` is rejected and
recomputed once.
It answers even with no project open — the counters are process-wide statics — and `reset: true`
zeroes them first, for a bench that wants to measure from a known zero.

`perf.thumbs` is the same for the timeline thumbnails of a picture (`Video/VideoThumbnailCache.swift`):
`generated` / `failed` / `generate_seconds` / `batches`, the drawing's `hits` / `fallbacks` (a
neighbouring image shown while the exact one is made) / `misses`, `evictions`, `entries`,
`bytes_in_memory` / `peak_bytes_in_memory` against `byte_capacity` (64 MB), `in_flight`. Memory only,
never on disk. Only a drawn timeline asks for thumbnails, so a `--headless` instance stays at zero.
`reset: true` zeroes the counters, `clear: true` empties the cache.

The file-change counters (`invalidations`, `file_change_scans`, `file_change_stats`,
`file_change_reloads`, `file_change_stat_seconds`, `file_change_reload_seconds`,
`file_change_deferred`) belong to `files.check_changes` below.

### A source file rewritten on disk (`files.check_changes`)

The app asks the disk, silently, whether a source file the project names has changed (size or
modification time) at three moments: when a project is opened, when the application comes back to
the foreground (2 s anti-bounce), and when a tab comes back to the front (that tab's paths only).
It costs ONE `stat` per distinct path, off the main thread; no watching, no hashing. A path that
changed is reloaded once, whatever the number of objects on it: the engine re-reads the file
(the engine's derived files — the reversed render, the proxy of a compressed format — are purged,
they are keyed by the path alone), every object is rebuilt with its window fitted to the new
length (the relink rule: the window slides back, then is cropped; fades stay valid), `file_duration`
follows, the waveform is redone. The reload is outside the undo history and does not dirty the
project. Put off while the transport runs (applied at the stop) and while a tab switch would be
refused (load, export, bake, consolidated object open). Left alone: ARA objects (the analysis is not
relaunched, the retouches stay), instances of consolidated objects, and the project's own
`samples/sources|consolidate|objects`.

`files.check_changes` (`reason`: `api` default, or `foreground` to go through the anti-bounce) runs
the same scan and answers `scanned`, `changed`, `reloaded_paths`, `reloaded_objects`, `ara_skipped`,
`unreadable`, `deferred_by` (`transport`, `tab_switch`, `loading`, …, or `null`) and `skipped`
(`anti_bounce`, `in_flight`, `no_files`, `document_changed`). The first scan of a document learns the
identities (a path never seen is not "changed"); an opening is compared with the size recorded in the
project. Contract tested by `tools/scenario_file_changed.py`.

`waveform.preload` is the one door a script has onto the peaks: the timeline only ever computes
a waveform when its block is drawn on a Canvas, so a headless run — or a UI run that has simply
never scrolled a file into view — would otherwise measure an empty cache and conclude, wrongly,
that there is nothing to compute. It returns `available: false` (and computes nothing) when the
instance has no interface; `available: true` with a `paths` count otherwise.

---

## Synthetic navigation and frame measurement (`view.*`, `input.*`, `perf.frames.*`)

What these commands are for: **comparing** how the timeline behaves under a scroll or a zoom
in two situations (50 objects against 500, one build against the next). They report raw
distributions and never a verdict.

**UI mode only.** Every command in this family needs the timeline on screen. In `--headless`
there is nothing to scroll and nothing is drawn, so they answer `invalid_state`. By default
each gesture brings the window to the front (`activate: true`); with `activate: false` the
gesture refuses a window that is not key. While a gesture runs, keep your hands off the
trackpad and the mouse: any real event the monitors see during it sets `contaminated: true`
(with `real_events_seen`).

### The hand's own path

A gesture is not a call into the view model. Each command builds real `CGEvent`s: continuous
pixel scrolls with their `began/changed/ended` phases and optional momentum, or keyDown/keyUp
with modifiers. It dates every event on a schedule kept by a dedicated thread, and posts it
through `NSApp.postEvent`. So the events go through the same local `NSEvent` monitors
(`TimelineKeyHandler`) and the same `NSScrollView` as a finger's, including the timeline's
dead zone, its axis lock and the scroll view's own deceleration.

Three facts the implementation depends on, all found by measurement:

- **`CGEvent.postToPid` never delivers** (macOS 15). The `cgevent` route is kept only so that
  `input.selftest` can go on reporting it. `post` is the working route and the default.
- An `NSEvent` built from a `CGEvent` has **no window** unless the event carries one: its
  `window` is nil and the scroll view ignores it, even though the monitors see it. Two fields
  fix this: the raw `CGEventField` 51 (the window number `NSEvent(cgEvent:)` reads) and the
  location in the window, set through the private `CGEventSetWindowLocation` (resolved with
  `dlsym`, and skipped silently if it is ever missing). **These are private API.** If a
  future macOS breaks them, `input.selftest` is the first thing to fail.
- AppKit reads a pixel scroll's deltas as **integer points**. The shapes therefore carry the
  rounding error forward from one event to the next, so the total matches what was requested.
  The **timestamps matter** too: the scroll view uses them for its velocity, so an event left
  undated travels differently (1503 px against 2200 for the same swipe).

`input.selftest` sends a 40 pt swipe on every route and then brings the view back. For each
route it reports whether every event was seen, whether the phases came through, whether the
deltas were precise and whether the view moved. Later gestures use the first route that passes
(`auto`).

**Hover (option B).** A modifier+scroll zoom only applies while the pointer is over the
timeline, and a synthetic event cannot move the real cursor. So `input.scroll` / `input.zoom`
first **lay a hover** through a test hook (`TrackerView.simulateHover`) at `x`, `y` (viewport
points, centre by default), using the same `onHover` path the tracking area uses.
`hover: false` leaves that out: a ⇧-scroll then zooms nothing, exactly as for a hand off the
timeline. `input.hover {x, y}` or `{leave: true}` sets or clears it by hand.

**Settle.** A command answers only once the view is **at rest**: every posted event has been
seen, and then the scroll offset, pps and block height have stayed the same for 150 ms (4 s at
most). The scroll view keeps coasting for about 0.5 s after the last event. `settle_ms` says how
long that took, and `view_after` is read after it.

### The commands

| command | what it does |
|---|---|
| `view.state` | `pps` (6 decimals), `min_pps` / `max_pps` (the zoom bounds: `min_pps` = viewport / max(session end × 1.05, 60 s), floor 1e-4), `block_height`, `scroll_x/y` (read from the view itself), `model_scroll_x/y`, viewport and content size, `visible_time`, `window_key`, `app_active` |
| `view.set` | puts `pps` / `block_height` / `scroll_x` / `scroll_y` directly, not a gesture: the starting point of a measurement. A `pps` outside the bounds is clamped to them (`view.state` answers the result) |
| `view.reveal` | `ids` — brings those objects into view exactly as selecting them in the sound list does (the selection is not touched). The groups hiding them are unfolded (`unfolded` names them; an open automation band is closed to give the content back). One object: scroll only, never a zoom; several that fit in the window: scroll; several that do not: zoom out to ~80 % of the width (within `min_pps` / `max_pps`) then centre. A box already entirely visible moves nothing. Vertically: no zoom, the first lane is brought in (framed by the lane snap when it is active). Answers `view_before` and `view` (a `view.state`). UI mode only: `invalid_state` with `--headless`; `not_found` for an unknown id |
| `input.scroll` | `direction` (`up/down/left/right`) + `distance_px`, or raw `dx`/`dy`; `style: trackpad` (`duration_ms`, `rate_hz`, `momentum`) or `wheel` (`notches`, `interval_ms`); `modifiers` |
| `input.zoom` | `factor`, `axis` (`horizontal/vertical`), `via: cmd_scroll` (a ⌘ + two-finger swipe; the timeline's law, e^(0.01·dx), e^(0.012·dy) vertically) or `keys` (`t`/`r` = ×/÷1.5, ⌥ for vertical); answers `requested_factor`, `achieved_factor`, `presses` |
| `input.key` | `key`, `modifiers`, `repeat`, `interval_ms`, `hold_ms`; `claimed` / `claimed_by` says whether a text field or a `KeyboardClaim` owner took it before the timeline; `monitor_outcome` (`consumed` \| `passed` \| `unseen`: what the timeline's key monitor did with the first press — the app's own shortcut or a USER mapping consumed it, or nobody did), `user_mapping` (id of the mapping that served it, `null` = none), `key_outcomes` (one entry per press) |
| `view.state.hover` | what the hover has resolved at the pointer: `position` (canvas) / `viewport` (visible area), the active `tool`, `hovered_id` (the block aimed at, resolved by whichever tool keeps it: `tool_hovered_id` under Volume / Pan / Stem, the block of `zone` under the selection tool — `fadeIn`, `fadeOut`, `trimLeft`, `resizeRight`, `timeSelect`, `move`, `loopIn`, `loopOut` — and `cut_hover {id, local_x}` under Cut; each is null under the other tools), `send_focus` (Aux), `help`, the `cursor` the timeline wants (a name: `arrow`, `iBeam`, `openHand`, `resizeUpDown`, `edge_open_LR`, `fade_in`…, `custom`) and `cursor_owned`. Read-only. The hover resolves inside the hover callback itself, but its redraw does not — `wait_idle` before reading what is on screen. UI mode only |
| `input.hover` | lays or clears the hover (see above) |
| `input.record.start` / `.stop` | records what the timeline's monitors see (real or synthetic), with `t` relative to the first event |
| `input.replay` | replays a recording through the same pump (`speed` stretches time) |
| `input.scenario` | `steps: [{cmd, params} | {wait_ms}]`, measured as a whole plus a report per step (the steps' own `measure` is forced off) |
| `input.drag` / `input.release` | a left-button drag and the release of one kept down (see the E7 note below) |
| `input.selftest` | see above, plus the drag canary |
| `perf.frames.start` / `.stop` | a frame recording wrapped around anything, for long tests (`samples: true` adds every interval) |

Shared parameters of the gestures: `x`, `y`, `route`, `activate`, `hover`, `measure`
(default true), `samples`. Every gesture answers `route`, `events_posted`, `events_seen`,
`pump_duration_ms`, `pump_max_lateness_ms`, `settle_ms`, `contaminated`, `view_before`,
`view_after`, `frames` and `build` (`debug`/`release`: Debug draws the timeline up to ×40
slower, so never compare across the two).

### The vertical lane snap (`vsnap`)

Once a lane's block passes **70 %** of the available height (`viewportHeight − rulerHeight`,
the block measured against — never `laneStep`, the 4 pt gap is not "the lane"), the vertical
view snaps lane to lane instead of scrolling continuously: it settles framed on one, and moving
walks it to the next. The vertical zoom itself is clamped so a lane can never exceed **90 %**.
Completely independent of the TIME snap (`snapEnabled` / `project.set_snap`): nothing about it
reads or writes the grid. The arithmetic lives in `objekat/Timeline/VerticalLaneSnap.swift`
(no view, no model — asserted alone by `tools/test_vertical_lane_snap.swift`); the door onto a
hand's own gesture is the scroll monitor, exactly as ⇧-zoom is.

`view.state` (hence every gesture's `view_before`/`view_after`) carries a `vsnap` object, `null`
with no interface:

| field | meaning |
|---|---|
| `available_h` | the lane area under the sticky header |
| `max_block_height` | the 90 % cap for `available_h` as it stands |
| `lane_step` | `block_height` + the 4 pt gap |
| `ratio` | `block_height / available_h` |
| `active` | `ratio > 0.70` |
| `lane` | the display row currently framed (nearest to the scroll position); `null` when not active |
| `on_grid` | whether the scroll position sits exactly on that lane's own target |
| `pending` | an end-of-gesture re-frame is armed and has not landed yet — `waitViewAtRest` also waits on this, otherwise a test can sample mid-settle |
| `ruler_h` | the sticky header's height, marker rows included |

A trackpad gesture steps **one lane per gesture** (24 pt of travel, momentum swallowed for the
rest of it); a wheel steps **one lane per notch**, notches arriving mid-animation accumulating
onto its target. A horizontal-dominant gesture is left to the ordinary `NSScrollView` untouched.
`caret.step_lane` / `timesel.step_lane` (↑ / ↓) FRAME the lane in snap mode rather than scrolling
the least it takes. `project.save_as` / `project.open` / `tab.*` keep the FRAMED LANE across a
reopen, not the raw scroll pixel it was saved at.

**`debug.windows`**, **`debug.window_move`**, **`debug.mouse`** (`#if DEBUG`, `Commands+View.swift`, UI mode) list the app's windows,
panels and sheets included, move one step by step, and click or drag at a point of any of them, title bar included.

**`debug.resize_window`** (`#if DEBUG`, `Commands+Runtime.swift`) resizes the document window's
frame — the only door a script has onto `available_h` changing (a marker row shown/hidden moves
it too, with no command needed: it is read live). There is no `window_h` on `view.set` — this
already does exactly that, so the plan for this feature does not duplicate it.

### The frame report

A `CADisplayLink` on the timeline's own view gives one tick per refresh of **that** screen. The
expected interval is read from the link (`targetTimestamp - timestamp`) and never assumed to be
16.7 ms, since ProMotion screens run at 120 Hz. A `CFRunLoopObserver` measures how long each turn
of the main run loop stayed busy, which explains *why* a frame came late. Fields: `frames`,
`duration_ms`, `expected_frame_ms`, `refresh_hz`, `fps_mean`, `frame_ms` (count / p50 / p95 /
p99 / max / mean), `late_frames` (intervals of 2 frames or more), `dropped_frames_est`,
`hitch_ms_per_s`, `main_busy_ms` (a distribution), `main_busy_total_ms`. Each recording is also an
`OSSignposter` interval (subsystem `com.objekat.perf`), so it can be viewed in Instruments.

### Variance, measured (24 September 2026)

- A plain swipe lands on the **same pixel 5 times out of 6**, and one event away otherwise
  (1090 / 1077).
- A ⇧-zoom falls short of the requested factor by at most the timeline's 3-point dead zone
  (×1.954 for ×2). The keys are exact.
- Replaying a recording lands on the **same zoom**. The scroll lands within ±3.5 % when the
  swipe had momentum, in steps of exactly one finger event. The pump's schedule is exact to a
  millisecond or two, so the spread comes from the scroll view folding one event into a
  different frame, and a hand is subject to that too.

### The tool and the colour a harness needs (`tool.*`, `object.set_color`)

Two things nothing headless could set before, and that decide how the timeline draws its blocks
(@see `perf.census.regimes.rich_reasons`): the ACTIVE TOOL and an object's CUSTOM COLOUR (the latter no longer decides the regime).

- `tool.set {tool, stem?}` arms `selection | cut | volume | pan | aux | fx | stem` and writes exactly
  what the ⇧ branches of the key handler (and the palette's buttons) write: `activeTool`,
  `isToolPermanent = true`, `heldToolKeyCode = nil`. It is the LOCKED form on purpose: a held key
  is released by a key-up, and a script has no key to release. `tool.set {tool: "selection"}` is how
  a tool is released; Esc also does. `stem` (1-based, 1 = Main; default 1) goes with `stem` alone.
  `tool.get` answers `tool`, `locked`, `held_by_key`, and for the stem tool `stem` / `stem_name`.
  Session state: undo policy `.none`, never saved.
- `tool.fx_strip {id, w?, h?}` — what the FX tool's mini signal view (F, hovering an object: drawn
  INSIDE the block, over its darkened content) shows: `entries` in chain order (`{id, kind: instrument
  | plugin | gain_stage | rack, name, enabled, editor, bin, branches, rack, branch}` — the
  instruments first; a parallel block is a CARRIER entry (`rack`,
  with its branch count) followed by its plugins, each an entry of its own carrying
  `rack` (the carrier's index) and `branch`, drawn as stacked rows between a split and a join wire;
  an FX link's plugins carry `bin`, an index into `bins: [{id, name, detached}]`, drawn framed; a
  send's place on the trunk is skipped), `tree` (the chain as nested lists: an entry index, or
  `{rack, branches: [[…]]}`), and `size {w, h}` — the smallest area the labeled reading needs
  (**changed 21 October 2026**: it was the floating strip's size). With `w` and `h`, `layout` says how
  it is drawn in a block area of that size: `detail` (`labeled` = boxes with a
  truncated name (no power button), `dots` = pastilles wearing the plugin's initials (rounded rectangles), `folded_dots` = each parallel block folded into one
  pastille, `count` = "n FX", `empty` = "no plugins", `none`), `boxes [{entry, x, y, w, h,
  folded}]`, and the `wires` / `bins` counts. A read: a double click on a box the plugin's window (nothing opens without an
  interface), any other click selects the object. The geometry is `FXStripLayout`
  (`tools/test_fx_strip_layout.swift`); `view.state.hover` reports the object whose view is up.
- `object.set_color {color_hex?, color_index?, ids?}` — one undo point for the whole batch (`undo:
  handled`; none when nothing changes). An object holds ONE colour in one of two storages, and
  writing either clears the other: **`color_hex`** (`"#RRGGBB"`, the `#` optional, case free; six
  hexadecimal digits or `bad_params`) is the FREE colour the context menu offers (seven base colours
  plus the ones the hand added with the "+", @see `ObjectColorChoice`), stored as
  `SoundObject.colorHex`; **`color_index`** 0…15 into the 16 old pastels (`SoundObject.colorIndex`)
  is what a project written before the free colours carries, and stays writable. If both are given
  `color_hex` wins; neither (or both null) goes back to the stem's colour. The answer carries
  `count`, `color_index` and `color_hex` (null for the storage not used). For a consolidated
  object the colour is synchronised across every placement of the definition. Writing a colour
  through the API does NOT add it to the menu's list (that list is the app's preferences, filled only by
  the "+" grid; ephemeral under `--headless` / `--no-recent`). `object.get` / `object.list` answer
  **`color_hex`** (`"#RRGGBB"` or null) beside `color_index` (int or null). Session format 24 writes
  `colorHex` as the text `"#RRGGBB"` (only when set); the name band is drawn at
  `ObjectColorChoice.bandOpacity` (0.60, 0.85 selected), a coloured clip is drawn by the batched
  Canvas like any other (its name band and its border are part of phase 1), so painting 600 clips
  no longer puts anything on the rich path.
- **`input.drag` / `input.release` (E7).** A synthetic left-button drag through the app's queue,
  the way `input.scroll` goes: a press, `dragged` events along a straight line, a release. They are
  real `CGEvent`s (`leftMouseDown/Dragged/Up`, click state 1, pressure 1 then 0, one event number per
  gesture) stamped with the same raw field 51 and the private `CGEventSetWindowLocation` as the
  scroll, so `NSApp.sendEvent` hands them to the timeline's window, which hit-tests
  `locationInWindow` and gives them to the same SwiftUI `DragGesture` as a hand's. Parameters:
  `x`, `y` (where the button goes down), `to_x`/`to_y` or `dx`/`dy` (both inside the VISIBLE
  timeline), `duration_ms` (default 600), `rate_hz` (120), `hold_ms` (0), `release` (default true),
  `modifiers`. `release: false` keeps the button down at the end, so the state UNDER the gesture
  can be read (`perf.census`, `view.state.hover`, `object.get`…); `input.release` then lets go at
  the point the drag ended on and answers once the view is at rest. The answer is the usual gesture
  report (`frames` cover the press and the moves, not the release when it is deferred) plus `drag`.
  Traps: (1) the window must be KEY — a press on a window that is not is a "first mouse" that AppKit
  swallows; with the screen locked or the display asleep the app cannot come to the front and the
  command answers `invalid_state` (and `perf.frames` would count 0 frames anyway: `caffeinate -u`
  wakes the display, an unlock is the user's). A merely background app is brought to the front by `open <path>/objekat.app` (LaunchServices; `NSApp.activate` no longer steals the focus on macOS 14+). (2) The drag handlers read the HARDWARE's modifiers
  (`NSEvent.modifierFlags`) and the events' own flags do not change them: a ⌥-copy or a ⇧-drag
  cannot be driven from here. (3) The zone the press falls on decides the gesture, exactly as for a
  hand (the upper half of a block is the time-selection zone, the lower half moves it): aim with
  `view.state.hover`. (4) The mouse monitor that counts the events is installed only while a
  command listens. `input.selftest` ends with a drag canary (`drag` in its answer): a 60 pt drag on an
  empty spot that must reach the monitors, carry the right window and point, and start a gesture (a
  time selection appears; it, the caret, the selection and the cursor are put back); `ran: false`,
  `ok: null` when there is no empty spot or the selection tool is not armed.

### The tools

- `tools/scenario_navigation.py SOCKET`: 43 assertions (the selftest, the directions,
  repeatability, the ⇧-zoom law, no hover means no zoom, the keys, record → replay, perf.frames,
  scenario).
- `tools/bench_navigation.py SOCKET --label L --out F.json [--repeat N]`, then
  `--compare A.json B.json`: the same eight-step walk (scroll in four directions, zoom in and
  out on each axis), each step started from the same view, keeping the median of each metric.
  It warns when the two runs come from different builds.

---

## Dialogues: not freezing a script on a modal

An `NSAlert.runModal()` waits for a click nobody will make. Hence an explicit policy,
carried by the session:

```json
{"cmd": "app.set_dialog_policy", "params": {"policy": "assume_yes"}}
```

`ask` (the default, the interface's behaviour) · `assume_yes` (yes / carry on) · `assume_no`
(no / cancel). To be laid down **at the head of a script**.

Removing the modals and nothing more would be replacing a freeze with a silence: every dialogue settled
automatically is **journalled** and re-readable through `app.dialogs`.

**A whole-project export lets the tails finish** (M-EXP-14): `range: "project"` goes from 0 to the end of the last
object — an infinite bus does not count, the objects in an infinite group do — then until every channel has stayed
under -90 dBFS for half a second, 10 s at most. `start` / `end` and the IN/OUT range keep their exact length.

**A direct export locks the project** (M-EXP-04): while it runs, a command that would change the project, and
`export.panel {open:false}`, answer `invalid_state`.

**A question becomes a parameter** (M-APP-10). Under `ask`, a command that meets one does NOT open a window, and
does not answer for you either, window or not: it is refused (`invalid_state`, "this command needs an answer, nothing was
done: …"), changes nothing, and names the parameter to pass (`details.question` holds the question). The parameters:
`discard`, `overwrite`, `allow_missing` (a sound of the exported range not found, or a coded image effect whose extension is missing), `cut_routes` (any command whose effect closes a loop of sends or keys, or puts the aux of a live send out of reach: true cuts the link at fault, otherwise nothing is done), `stem` (`group.create`, `timesel.group`), `missing_plugins`, `normal_speed` (`consolidate.unmake`),
`mode`, `join_groups`, `mapping_on_cut`, `mid_chain_sends`, `repair_plugin_ids`. One exception: `copied_plugins` (`link`, `copy` or
`none`, on `object.duplicate`, `object.split_at`, `object.split_at_caret`, `clipboard.paste`, `timesel.duplicate_time`) links without an answer. `assume_yes` / `assume_no` still answer for a
whole script.

One case is worth knowing: on the "project modified" guard, `assume_yes` means
**carry on without saving**, and not "save". A script that asks to continue wants
to move on; triggering a write it did not ask for would be the opposite of predictable
driving. The explicit path exists (`project.save`, then the operation).

---

## The windowless mode

"No UI" means **no window**, not no AppKit: JUCE requires an `NSApplication` and its
run loop. So the app is indeed there, simply invisible (`.prohibited`), with no SwiftUI scene.

```bash
objekat.app/Contents/MacOS/objekat --headless --no-audio --no-recent \
    --project=/path/project.objekat --exec=scenario.jsonl
objekat.app/Contents/MacOS/objekat --headless --api --socket=/tmp/o.sock
```

| argument | effect |
|---|---|
| `--headless` | no window |
| `--api` | starts the command server in `--headless` (the windowed app always starts it) |
| `--socket=<path>` | an explicit socket (several instances side by side) |
| `--project=<path>` | opens a project on startup |
| `--exec=<script.jsonl>` | replays a JSON-lines scenario (`#` for a comment, `{DIR}` = the script's folder) |
| `--no-audio` | opens no output device |
| `--virtual-audio[=in:4,out:2,in2:0,sr:48000,bs:256,inlat:64,outlat:96,splitin:0,hfp:0]` | replaces EVERY sound card with the virtual one, paced on the wall clock, with synthetic inputs (see "The audio device"). `splitin:1` declares the card's inputs to be ANOTHER device with the same name (the AirPods layout): `input.enable` then refuses, unless `in2:N` gives a second, input-only card ("OBJ Virtual In 2", N channels) that can be its microphone. `hfp:1` makes that second card play a Bluetooth microphone (opening it waits for the system to settle, see "An input card other than the output card"). Every key is optional; an unknown key or a bad value falls back to the default. `--no-audio` outranks it |
| `--no-recent` | writes nothing into "Recent projects" (with or without a window); also keeps the script panels' `remember` memory in the process instead of `UserDefaults` (as `--headless` does) |
| `--language=<fr\|en\|es>` | forces the interface's language for this launch |
| `--diag-log` | turns the diagnostic journal on for this launch (see "The diagnostic journal"). Under `--headless` it is the ONLY way: a test instance never writes the user's journals |
| `--diag-dir=<folder>` | the journal's root instead of `~/Library/Logs/Objekat` (tests) |
| `--diag-max-mb=<n>` | the session file's size before it rotates to `.log.1` (default 20) |

Exit codes: `0` success · `1` a command of the script failed · `2` a usage error
(an unreadable project, neither `--api` nor `--exec`, an impossible socket).

### Not polluting "Recent projects"

A test opens and saves throwaway projects. Each one enters "Recent projects", which keeps
only ten: a few scenarios are enough to chase the user's real projects out of it.
`--no-recent` cuts the registering for that launch — the existing list stays **readable** (the
sub-menu still serves to open a real project) but **nothing is written into it**, neither on opening, nor
on saving, nor on clearing. The persisted setting comes back intact on the next launch.

The argument is not reserved for the windowless mode: a trial by hand deserves the same discretion
as an automated harness. `app.info` returns `records_recent_projects` (`false` under `--no-recent`),
enough to check that a discreet instance is indeed the one being driven before having it open anything at
all.

### The interface's language

The app follows the system's language and falls back on English if it is neither French nor
Spanish. `--language=` forces it for ONE launch, which makes a test reproducible whatever
the machine that runs it:

```
objekat.app/Contents/MacOS/objekat --headless --api --socket=/tmp/o.sock --language=es
```

Nothing is persisted: the value lives only in the argument domain of `NSUserDefaults`, which
dies with the process — a test does not move the user's language, just as it does not write
into their "Recent projects". `app.info` returns `language` (the code actually in force).

The API's responses, for their part, are NEVER translated: error messages, command
descriptions and the dialogue journal stay in English whatever the interface's language.
It is a machine contract — a script that tests a response must not depend on the settings of
the machine that hosts it.

**A known reservation**: exiting in the windowless mode goes through `exit()` without
`shutdownJuce_GUI()`; JUCE's leak detector protests in Debug on quitting.
That is end-of-process noise, with no effect on the result.

---

## The command families

`help` gives the exact list. An overview:

| family | what it covers |
|---|---|
| `app.*` | version, current project, engine state, dialogue policy, journal |
| `project.*` | new, open, save, save as, **save a copy with the audio files**, serialised state, the snap, the format notice |
| `transport.*` | play, stop, seek, state (including the **displayed** position: `playhead` is the red line, `displayed` what the time readout shows — the playhead while playing or paused, the cursor while stopped) |
| `selection.*` | all, clear, set, read, **context_click** (the decision of a right click on an object or an empty lane, minus the menu) |
| `object.*` | add, delete, move, duplicate, cut, gain, pan, mute, **colour**, fades **and their shapes**, speed, direction, duration, trim, slip, rename, **infinite**, detail |
| `tool.*` | the timeline's active tool: `tool.set` arms selection / cut / volume / pan / aux / stem, LOCKED as ⇧ + the key does (a script holds no key), `tool.get` reads it |
| `group.*` | create, dissolve, open/close, bring in, take out, **audio or MIDI** (`set_type`, see below) |
| `stem.*` | list, create, delete, rename, recolour, **reorder**, assign, gain, mute, routing to the Main, level |
| `solo.*` | the confirmed solo: read, set / unset objects, clear — and which windows a direct solo holds open; the held "s" key (hold, click, release) |
| `plugin.*` / `instrument.*` | catalogue, chain, add, remove, bypass, move, copy, link, unlink, parameters, **a selection of several cards** |
| `fxlink.*` | **FX links**: a named bin of plugins several objects or buses share — create, edit the definition, output section, attach / detach / reattach / release |
| `aux.*` / `send.*` | create an auxiliary, lay and set sends |
| `midi.*` | create a clip, list/add/delete/modify notes, transpose |
| `consolidate.*` | consolidated objects: creation, editing, deconsolidating (the old `definition.*` names still answer, as hidden aliases — see below) |
| `export.*` | render the mix into a file (or one file per region), follow the progress and the waveform as it grows, cancel |
| `crossfade.*` | open the seam between two neighbours into a crossfade, resize it, shut it, list them |
| `marker_lane.*` / `marker.*` | the rows of the marker band (including `marker_lane.select`, the click on a row's label), and the markers and regions on them — including picking several (`marker.select`, `marker.selection`, `marker.remove_selected`) |
| `object.add_marker` … | the markers an OBJECT carries, in its own frame of reference |
| `comment.*` | free texts laid over a span of the timeline |
| `timesel.*` / `clipboard.*` | time selection, copy, cut, delete, **ripple delete**, group, paste |
| `audio.*` | the output device really in use — status, the list, switching device / rate / buffer — and the INPUT card (`audio.devices.inputs`, `audio.set_input_device`) |
| `wait_idle`, `batch`, `job.*`, `perf.*` | determinism and measurement |

### A plugin's sidechain (the audio bridge)

A plugin's sidechain input can be keyed by another object or by a stem — a compressor on the bass
keyed by the kick — across stems and across groups. The key is what is HEARD of the source (tapped
after its fader and its window, like a send): a muted source stops keying. Design and rules:
`plan_sidechain.md`.

| | |
|---|---|
| `plugin.list` | each plugin (leaf or instrument) also carries `sidechain`: `null`, or `{source, active, reason}` — `reason` is the refusal's raw value, null when active |
| `plugin.list` (racks) | a parallel block (`is_rack: true`) also carries `voices`: its branches in order, each a list of entries in the same shape (13 October 2026) |
| `plugin.sidechain_sources` | `host` + `plugin` → `{can_sidechain, current, sources: [{id, kind, name}], refused: [{id, kind, name, reason}]}`. `kind` is object / group / stem. `can_sidechain` false = the live instance has no sidechain input, or is still loading (`wait_idle`, ask again). Reads only |
| `plugin.set_sidechain` | `host` + `plugin` + `source` (a uuid; null or absent clears) → `{ok, active, reason}`. One undo step, and undoing it does not rebuild the object. `bad_params` with `details.reason` when refused; `invalid_state` when the live plugin has no sidechain input; `not_found` when `plugin` is not a leaf of `host` |
| `plugin.editor_locks` | the LOCKED editor windows (format 52): `{locks: [{editor, kind, host, x, y, open}]}` — `editor` = plugin, ARA source plugin or image effect id, `x`/`y` = top-left corner (macOS screen coordinates), `open` = reopens with the project. Reads only |
| `plugin.editor_lock` | `editor` + `locked` (+ `x`, `y`, needed when no window is open; `open`, default true). Opens no window, outside the undo. Answers like `plugin.editor_locks` |

An instrument takes a key like any plugin, when it has a sidechain input (`can_sidechain`).

Refusal reasons: `unknownSource` (a deleted source: the key stays written and silent, and comes back
active if the deletion is undone), `unknownHost`, `selfSource`, `ancestorSource` (the source contains
the host: its group, or its stem), `auxSource` (an aux is never the source of a key), `mainSource`, `cycle` (a chain of keys that would
loop, decided per scheduling unit — the rule lives in `BridgeScope`). A key whose source is refused is
written in the model and silent in the engine.

### Sends (since the sends rework, INC 1)

A send is a route on the same bridge (`plan_sends_rework.md`): an object reaches ANY aux of its own stem
or of the Main, at any group depth — including an aux stored inside another group, whose return then comes
out in that group and goes through its fader and FX. Two sibling stems still do not see each other; an aux,
a stem and the Main do not send; ONE send per (object, aux). A group's MUTE silences the sends its children
make to an aux OUTSIDE that group; the group's fader, FX and fades do not act on them (the tap is upstream).

| | |
|---|---|
| `send.list` | `id` → `{sends: [{aux, level_db, enabled, routed, status, refusal, automated, position, index, after_plugin, before_plugin, follows_mix}], reachable_auxes, available_auxes}`. `status` is `off` (not alive: disabled or at -inf with no curve), `active` (the bridge lays it) or `refused`; `refusal` is the raw reason when refused (`outOfStem`, `hostNotAux`, `ancestorSource`, `selfSource`, `auxDescends`, `stemSource`, `mainSource`, `cycle`, `unknownSource`, `unknownHost`; an AUX as sender is accepted since format 42, `auxSource` only refuses a sidechain key). `routed` = `status == active`. `reachable_auxes` = the static rule (any time); `available_auxes` = what the tools offer (reachable AND overlapping in time), ordered same group, then rest of the stem, then the Main. For an AUX sender these are the same lists (`sendOfferAuxes`: the Aux tool itself still offers nothing on an aux block) | **Position (INC 2).** `position` is `input` / `chain` / `end`; for `chain`, `index` is the number of top-level plugins before the send and `after_plugin` / `before_plugin` name its two neighbours (null at an end); `follows_mix` says whether the volume and the pan of the sender, and of the groups between it and the aux, act on the send (their windows and fades always do). `refusal` may now also be `chainFull` (the engine's plugin list holds 20 entries: the fader and the window take two, each laid send one, the rest is the user's — plugins and gain stages alike: 18 without a send, 17 with one. Since format 25; before it the two trims took two more, 16 / 15).|
| `send.candidates` | `id` → `{candidates: [{aux, name, group_path, stem, overlaps, refusal}]}` — every aux of the project seen from the sender; `refusal` null = a send would be accepted now (a scheduling loop with the keys already laid included) |
| `send.remove` | `id` + `aux` → deletes the entry and its automation lane (one undo step). There was no other way to take an entry out of the model |
| `send.create` | `id` + `aux` [+ `position`, `index` / `before_plugin` / `after_plugin`] → creates a send at -inf (silent; raise it with `send.set_level`), already at the requested position (default `end`) [+ `follows_mix`, default true]. Refused like the hand refuses it (`invalid_state`, `send refused: <reason>`: scope, loop, stem, `auxDescends` — an aux sends since format 42, but not into an aux of a group of its own level or deeper). One send per (object, aux): an existing one is MOVED, not duplicated. Answers `level_db` and the position fields of `send.list`. One undo step |
| `send.set_position` | `id` + `aux` + `position` (`input` / `chain` / `end`) and / or `follows_mix` [+ `index` — before the i-th top-level plugin, clamped past the end — or `before_plugin` / `after_plugin` = a top-level plugin id]. `chain` is the place BETWEEN two plugins of the trunk; `before_plugin` / `after_plugin` must name a TOP-LEVEL plugin of the chain (`not_found` otherwise: the marker rides at the top level, never inside a parallel block or an FX link bin); `chain` needs one of `index` / `before_plugin` / `after_plugin` (`bad_params`). `not_found` when no send exists. One undo step; undo and redo of the move are PATCHED in place (no rebuild, the plugin instances stay) |
| `send.retarget` | `id` + `aux` + `to` → re-aims the send at another aux (the card's "Change target..."): same level, switch, position (marker included), automation lane and touch order. Refused with the reason when the sender has no send to `aux` (`not_found`), when `to` is not an aux, when `to` already has a send from this object, or when the scope / the plan refuses it (`invalid_state`) |
| `send.set_level` / `send.adjust_level` / `send.enable` | unchanged contracts. `set_level` and `enable` are the machine's doors: a send that cannot run is kept but OFF, with its level and its reason (`status: refused`, `refusal`), and `enable` refuses to turn it on (`send refused: <reason>`); the HAND's doors (the Aux tool, the signal view's rows, the inspector) beep and lay nothing |

| `send.select` | `id` [+ `auxes`, `mode`] → selects send CARDS of an object in the signal view (`replace` default · `add` · `toggle` · `range`: from the cards held to the first of `auxes`, in the sender's order of sends) and gives them the keyboard (⌫ ⌘C ⌘V). Exclusive with the plugin cards' selection (`plugin.select` lets the send cards go and the other way round). `auxes` empty = nothing chosen, the cards still hold the keyboard |
| `send.selection` / `send.deselect` | the cards selected (`id` = their sender, `auxes` in the sender's order, `count`, `has_keyboard`, `clipboard`, `clipboard_live`) / clears them and gives the keyboard back to the timeline |
| `send.copy` | ⌘C on the selected cards: level, switch, POSITION (input, chain marker, end), whether it follows the volume, the mini-chain's plugins (a deep copy, live states) and the level's CURVE go on a send clipboard of their own (the plugins' own curves do not). `invalid_state` when no card is selected |
| `send.paste` | [`ids`] → ⌘V of the send clipboard onto `ids` (default: the objects selected): each send is laid towards its aux, and one that already goes there is OVERWRITTEN (level, switch, position, plugins under fresh ids, level curve). Ignored: a target the plan refuses (`sendCreationRefusal`), an aux the project does not hold (a clipboard from another tab), an aux or a picture. `laid` = how many sends were laid over all the targets (0 = nothing done, no undo point); ONE undo point for the whole paste |
| `send.remove_selected` | ⌫ on the selected send cards: deletes them in ONE undo step (entry, marker, level curve, plugins) and gives the keyboard back; `invalid_state` when none is selected. `removed` = how many |
| `send.reset_level` | `id`, `aux` → the Send tool's DOUBLE CLICK: the send goes back to -inf (`sendResetDb`), and so does that send of every other selected object (the drag's reach); a send under a curve is left alone. `changed` = whether anything moved; ONE undo point |
| `send.reset_selected` | ⌫ with the Send tool: EVERY send of the selected objects goes to -inf (the objects stay; an automated send is left alone). `reset` = how many sends moved; ONE undo point, none when nothing moved |

A send created by a hand starts at -inf. A send whose aux is deleted is purged with its automation, in the
same undo point (and at load). An older session opens with its sends exactly as they were: the ones once
silent because out of scope now SOUND (nothing is disabled at migration).

DEBUG: `debug.bridge_report`'s `model.send_routes` / `model.send_refused` say which sends are laid and which are refused, and why.

**Position of a send (INC 2).** A send taps where its position says: `input` (before the chain, after the
instrument of a MIDI object), `chain` (between two plugins of the trunk, held in the model by a MARKER entry,
`sendMarker`, that has no plugin identity and is not an engine plugin), or `end` (the default). Wherever it taps, it
follows by default the volume and the pan of the sender and of every group between the sender and the aux, curves
included; `follows_mix` false cuts that. Their windows and fades act in any case; the groups' plugins never do. The names
of before format 57 are still read: `pre_fader` = `end` without following, `post_fader` = `end` following. A send is silent whenever the sender itself is (mute, a solo elsewhere,
a stem mute): the mute sits downstream of such a tap. In `plugin.list` / `plugin.add` answers, a marker is not counted
and not listed; `pluginCount` counts plugins only. `consolidate.make` takes `mid_chain_sends`
(`refuse` default | `fold` | `remove`): the object's own sends that tap elsewhere than at the end, or do not follow its volume, would not survive the bake, nor would, for a group, those of its children towards an aux outside it.
`refuse` fails with `invalid_state` and lists them (`object`, `aux`, `position`, `lost`: a child's), `fold` takes the
object's own at the end, following the volume, `remove` deletes them (entry, marker, curve) — both as one undo point of their own,
taken before the bake. The `lost` ones go with the children whatever the choice.

DEBUG, INC 2: `debug.send_marker_audit {}` -> `{violations, markers, ok}`
(model rules: `orphan`, `duplicate`, `nested`, `on_aux`, `on_stem`, `in_instruments`, `phantom`); a measuring gain on a
chain's ends is now two gain stages (`plugin.add_gain_stage`, `debug.set_chain_gain` is gone);
`debug.add_test_plugin` also takes `gainTester` (+ `gain_db`) and `beatProbe` (what a plugin is told of the tempo, constant over
each block: left bpm / 1000, right position in crotchets / 1000; `what` 1: left the crotchet its bar opens at / 1000, right (numerator × 100 +
denominator) / 10000);
`debug.send_target_menu {id, retargeting?}` -> the data of the signal view's "Send to..." menu as the pure builder
makes it (`sections` [{tier, title_key, entries [{aux, name, enabled, reason}]}]); `debug.route_pick {action,...}`
drives the timeline's "choose an object" mode without a screen (`begin_send` with `id` and a position,
`refusal`, `commit`, `end`, `state`; the mode is `none` | `sidechain` | `send`).

**Plugins ON a send (INC 3, session format 23).** A send carries a mini-chain of its own: plain plugins that
process the SENT signal only, between the tap and the send's level (the level acts AFTER them; the dry signal is
never touched; a latency in the mini-chain ages the tap, it does not delay the dry). The mini-chain is a third kind
of CHAIN HOST beside an object and a stem: `send.list` rows carry **`chain_host`** (a derived id, stable for a
(sender, aux) pair, present even when the send has no plugin, so a script can lay the first one) and **`plugins`**
(`[{id, name, enabled}]`, processing order). Every `plugin.*` command takes that id as `host` / `from` / `to`:
`plugin.add`, `plugin.remove`, `plugin.toggle`, `plugin.move`, `plugin.copy`, `plugin.drop`, `plugin.drop_at`
(`series: "root"` only), `plugin.select` / `selection` / `duplicate_selected` / `copy_selected` / `paste` /
`remove_selected` / `toggle_selected`, `plugin.set_param` / `get_params`, `plugin.sidechain_sources` /
`plugin.set_sidechain` (the key is aligned to the sample with the sent signal, measured). `plugin.list` on such a
host answers `is_send_chain: true`, `sender` and `aux`. `object.get` and the runtime counts gain
`plugins_on_sends` (the existing plugin counts are unchanged). `debug.add_test_plugin` accepts a send host, and the
type `clipTester` (+ `ceiling_db`).

What a send's chain refuses, always `invalid_state` with `details.reason`:
- `send_chain_leaves_only` — an instrument, a parallel block, an FX link bin or a send marker (a send takes plain
  plugins only; `plugin.drop_at` answers it as `refused` / `reason`);
- `chainFull` — more than 20 plugins on one send (its own limit, apart from the 20 entries of the trunk);
- `send_plugins_never_linked` — `fxlink.create` with a send as `host`, `fxlink.attach` to a send.
  **A plugin on a send is never linked** (no bin, no mirror): and every copy of a sender (duplicate, split, paste, cross-project paste, consolidation,
  the split of an aux) gives the send's plugins fresh ids and independent states.
An unknown host (a removed send's `chain_host` included) is `not_found`. `send.retarget` keeps the plugins and their
live instances (the `chain_host` changes with the aux); `send.remove` forgets them and their automation in the same
undo point; `send.set_position` does not touch them. A send that carries plugins exists in the engine even when it
is at -inf or disabled (a silent carrier), so its plugins can be opened and set before the level is raised.
`debug.send_marker_audit` also answers `send_plugins` (count) and `linked_send_plugins` (must be empty);
The sender's window and fades are laid on the send's copy AFTER its plugins (an effect's tail follows the
fade-out and is silent past the window's end).

DEBUG builds add `debug.bridge_report {}` → `{model}`: the plan of the sends and the side-chain keys. `debug.add_test_plugin {host, type,
latency_ms?}` adds `objKeyProbe` (output left = direct signal, right = the key, for alignment
measures by export) or `latencyTester` through the normal model path; `debug.set_plugin_property
{plugin, property, value}` sets a numeric property on a live plugin (the latency tester's `time`, in
seconds).

### A group is audio or MIDI, and one branch per instrument

`object.get` answers `group_type` (`audio` / `midi`, null on anything that is not a group). `group.set_type {id, type}`
changes it: the input of the other type goes, the effects stay, one undo point. Refused (`invalid_state`, `details.reason`)
when the content forbids MIDI (`audioChild`, `auxChild`, `consolidatedChild`, `childWithInstrument`), or, towards audio,
while an instrument (`instrumentLeft`) or several branches (`branchesLeft`) remain, or inside a MIDI group
(`insideMIDIGroup`). `instrument.set` / `instrument.add` and `rec.assign {midi}` turn an audio group to MIDI by themselves.

With several instruments each has a BRANCH: an ordinary parallel block, first in the chain. `instrument.list` answers
`block` (its id, null with one branch) and `branches` (the instrument of each, null where the slot is empty);
`plugin.set_voice` sets a branch's gain and mute or removes it with its instrument, `plugin.drop_at` lays effects in it.
`instrument.set {branch}` chooses the branch (default: the first empty one, else the first); `instrument.remove` leaves
the branch and its effects, silent.

### An ARA source (Melodyne)

An audio object can carry an **ARA source**: a Melodyne VST3 that the clip plays THROUGH (the plugin
reads the file, retouches it, and its output is the clip's sound). It is not an insert: it comes
first, it is unique per object, and a copy of the object gets its own fresh instance (never linked).
Design, rules and the user's decisions (Q1–Q5): `ara_melodyne_plan.md`.

It is added and removed with the plugin commands; the `object.ara.*` family reads it and switches it on and off.
**No command opens an editor** (the window is a user gesture); `object.ara.set_enabled` is the only edit here.

**On / off (the card's power button).** The ARA card is a plugin card (on/off column, name, ✕, VU line) minus link,
drag and selection. OFF means: the object plays its dry file, the Melodyne instance is UNLOADED (no cost, the
editor closes), and the model KEEPS the source with `plugin.enabled = false` and the archive captured on the way
out — the retouches are not lost. ON loads the source again from that archive. A bypassed object stays bypassed
through a cut, a paste, a duplicate, an undo, a save and a tab round trip, and keeps its archive (a copy gets its
own plugin id as always). Speed / reverse / loop stay locked while it is off. The plugin commands (`plugin.toggle`…)
still refuse the source (`slot = ara_source`): `object.ara.set_enabled` is the one door. One undo step.

| | |
|---|---|
| `plugin.add` | `host` = an audio object, `plugin` = an ARA-capable VST3 → `{host, slot: "ara_source", plugin}`: the plugin becomes the object's source, it is not an insert. Refused (`invalid_state`, `details.reason`) when the object cannot carry one (below). One undo step |
| `plugin.list` | the source comes FIRST in `plugins`, with `slot: "ara_source"` |
| `plugin.remove` | on the source's id: the clip plays its file again, retouches are lost (undo brings them back from the archive). Every other plugin command (`set_param`, `set_bypass`, `move`, `link`, `set_sidechain`…) answers `invalid_state` with `details.slot = "ara_source"` |
| `object.ara.status` | `{has_source, enabled, plugin, engine_valid, analysing, regions, archive_bytes, archive_stale, model_archive_bytes, model_archive_sha1, sync_failure}`. `enabled` false = bypassed (`engine_valid` is then false and `mode` not `ara`, `model_archive_*` is what the model keeps). Reads only |
| `object.ara.set_enabled` | `id`, `enabled` (bool) → `{id, enabled, changed, ara_valid}`. Exactly the power button of the card (`undo: handled`: one undo step, none when already in that state). `invalid_state` when the object has no source. OFF reads the live archive into the model first; ON may leave the object dry with `sync_failure` if the plugin cannot be loaded |
| `object.ara.wait_analysis` | `id`, `timeout_ms` (default 120000) → like `status` + `waited_ms`. `timeout` when Melodyne does not finish; `invalid_state` when the source cannot be set up or is switched off |
| `object.ara.capture` | reads the archive from the live instance NOW → `{bytes, ms, sha1, source_id, modification_id, stale_before}`. Not an undo point; marks the project modified when the archive changed |
| `object.ara.notes` | the notes Melodyne analysed, `[{pitch, start, duration, velocity}]` (seconds from the source's start) |

Refusal reasons (`details.reason`, the raw value of `ARARefusal`): `notAClip` (only an audio clip can
carry one), `consolidatedInstance` (a consolidated object cannot), `alreadySource`, `speedNotOne` and
`reversed` (ARA reads the file at its own speed and direction: `object.set_speed` / `set_reversed` on a
source are refused too, as is putting a source on such an object), `looped` and `ancestorLooped` (a loop
on the object, or on a looping group that contains it), `fileMissing`, `pluginNotARA` and
`setupFailed` (the engine could not set the instance up; the engine's reason is in `message`).

Undo (Q1): OBJEKAT's undo NEVER touches the retouches made live in Melodyne. The model keeps an ARA
archive only to RECREATE the instance (load, copy, tab return, undo of a removal); an undo that keeps
the same plugin id keeps the live archive. The archive is refreshed at each undo point and, debounced
(0.5 s), after a retouch.

DEBUG builds add `debug.ara_tempo {id}` → `{told: {tempo: [[second, crotchet]], bars: [[crotchet, numerator, denominator]], context,
reads}}` (what Melodyne is told of the tempo), and `debug.ara_report {}` (instances alive, failures, stale count, capture counters,
archive bytes, `rss_mb`), `debug.ara_mark_stale {ids?}` (simulates a retouch: the next undo point pays
one capture each) and `debug.ara_probe {identifier, format, name?}` (does a plugin act as an ARA source,
read from the module's real factory; opens no window) and `debug.ara_picker {host, pick?, search?}` (the ARA
rows the "+" picker would offer for that object NOW, and the click on one of them, exactly as the row does it:
`{candidates, refusal, has_source, disproved, picked?}`).

### Gain stages (session format 25)

A **gain stage** is a plugin leaf of a chain — `identifier` `objGainStage` (face `gain`, name "Gain") or
`objGainPanMute` (face `gain_pan_mute`, name "Gain · Pan") — with ONE parameter list: index 0 gain (dB,
−24…24), 1 pan (−1…1), 2 mute (0/1). It replaces the chain's old trims (in / out) and an FX link's old output
section: since format 25 neither exists, and an older file is refused. Everything a plugin does, a stage does — `plugin.list` (a row says `gain_stage`:
the face, `null` on any other plugin), `plugin.remove` / `move` / `copy` / `drop`, `plugin.set_param` /
`get_params` (a set is an undo point), automation, copies, cut, cross-project paste, consolidation, a send's
mini-chain, an FX link's definition (mirrored on every member). Except: it has NO bypass (`plugin.toggle` /
`toggle_selected` / `fxlink.set_plugin_enabled` refuse it, `invalid_state`, `gain_stage_no_bypass`) — a bin's
common on/off still bypasses it with the rest of the bin — and no editor window.

- `plugin.add_gain_stage {host, face, series?, index?, gain_db?, pan?, muted?}` lays one (the "+" drag's
  gesture). `series`: `"root"` (default), `{voice: {block, index}}`, `{block}` (an FX link's block: in an
  ATTACHED block the stage joins the bin's definition and every member gets a linked instance — the answer
  then names the `definition`; in a DETACHED block it stays in that copy), `{send: aux}` (the mini-chain of
  `host`'s send towards `aux`). `index`: the view's index in that series (send markers do not count at the
  root; default the end). A gain or a pan out of range is brought back
  to it (`limited`). Refused: an unknown series (`not_found`), a full chain (`invalid_state`, `chainFull`). One undo
  point. Answers `{host, plugin}` (+ `definition`).
- `plugin.gain_stage {plugin}` → `{plugin, host, face, gain_db, pan, muted}`, read from the live instance.

A stage counts like any plugin: in a send's `chain` index (a stage at index 0 makes `chain 1` the place after
it), in the engine's list, and in the chain's capacity (20 entries: fader + window + one per laid send + the
user's plugins and stages — 18 at most without a send; a plugin past that is refused, `engine_error`, and a
send past it is `refused` / `chainFull`).

### A plugin's output level (the synoptic's VU)

The signal view draws a thin line under each card: the plugin's OUTPUT (RMS, engine patch `0042`). Nothing is
measured unless a view registered the plugin; no node is added to the graph.

- `plugin.meter {host, plugins?, owner?}` → `{host, owner, plugins}` — registers the plugins `owner` (default
  `"api"`) wants measured on `host` (an object, a stem, the Main or a send's mini-chain); an omitted or empty
  `plugins` withdraws that owner. The engine measures the UNION of every owner's list (two synoptics on one
  object do not unregister each other). What the open synoptic does on its own, at 30 Hz, only while on screen
  and playing.
- `plugin.level {host, plugin}` → `{plugin, level, db}` — `level` is the 0..1 value the card draws, mapped from
  -60..+6 dBFS (`VUScale`, NOT `stem.level`'s -60..0: the headroom shows the red zone; `db` = `level * 66 - 60`). 0 when the plugin is not registered, is
  bypassed/disabled, or the transport is stopped; an export never feeds it. A read EMPTIES the engine's
  peak-hold (the answer is the maximum since the previous read; two reads within 15 ms return the same value).
  `not_found` for an unknown host or plugin. A gain stage and an instrument are plugins like the others.
  Tested by `tools/scenario_plugin_meters.py` (a live audio device is required: not `--no-audio`).

### Plugin presets (`preset.*`)

OBJEKAT's own presets, per plugin TYPE (format + identifier), in ONE global library (a `--no-recent` process
uses a temporary one, never the user's). The plugin's own factory programs are offered read-only beside them.
A type has ONE default at most, laid on a FRESH insertion only (a copy, a duplicate, a paste keep their
state): a named preset, or the state a plugin had when "Set the current state as default" was chosen (an
anonymous state, never listed among the presets, named "Default" in the title bar). The last one chosen
wins, whichever kind. A
load lays the state on the live instance (same id, no rebuild) and on every instance ACTIVELY linked to it,
as ONE undo point, and keeps the instance's own bypass. The current preset's name is transient (not saved);
a state changed through the plugin's own chunk only is not seen as "modified".

- `preset.library` → `{root}`.
- `preset.list {plugin}` → `{plugin, host, identifier, format, presets, default, default_kind, factory, status}` —
  `default` the named default or `null`, `default_kind` `none` / `named` / `state`; `status` `{name, factory, modified}` or `null`.
- `preset.save {plugin, name}` → `{name, status}` (overwrites a preset of that name).
- `preset.load {plugin, name? | factory?}` → `{status}` (`factory` = an index into `preset.list`'s `factory`).
- `preset.delete {plugin, name}` (takes the default with it if it was the default).
- `preset.set_default {plugin, name? | current?}` → `{default, default_kind}`: `name` a preset, `current: true`
  the live state as an anonymous default (`bad_params` with both); neither (or `name: null`) forgets the default.
  Writes the library only, no undo point.
- `preset.restore_default {plugin}` → `{status}` — lays the type's default (named or anonymous) on the plugin
  and on every instance actively linked to it; one undo point; `not_found` when the type has none.
Tested by `tools/scenario_presets.py`.

### The editor's expert bar: trims, compensation, gain match (session formats 29 and 30, engine patch `0045`)

A bar at the bottom of every plugin editor (under the Sidechain strip when there is one).

**Trims and compensation** — an input gain before the plugin, an output gain after it, and a COMPENSATION
after the output trim (`ObjectPlugin.inputTrimDb` / `outputTrimDb` / `compensationDb`, each absent when 0;
the compensation is format 30), three separate gains, ±24 dB each, applied by the probe patch `0045` puts around the plugin, live AND in
every render, ramped over one block, and BYPASSED with the plugin. Not automatable. Carried by undo (patched,
never a rebuild), the session file, copies, duplicates and an FX link's active members (a set
on one moves every instance actively linked to it). `plugin.list` carries `trims {input_db, output_db,
compensation_db}` on a plugin where one of the three is not neutral.
- `plugin.trims {plugin}` → `{plugin, input_db, output_db, compensation_db}`.
- `plugin.set_trims {plugin, input?, output?, compensation?}` — an absent one is kept; one undo point.
- `plugin.nudge_trims {plugin, delta}` — the coupled gesture: +delta in, −delta out, cut so neither leaves
  ±24; the compensation stays; one undo point.

**Gain match** — sets the COMPENSATION (and only it) so that what leaves the plugin (measured AFTER its
output trim, before the compensation) is as loud, K-weighted (BS.1770, gated at −70 LUFS), as what enters it
(before its input trim), over the last 5 s PLAYED. Both trims are untouched, and a later coupled gesture
keeps the compensation. Only moments the plugin REALLY processed are measured: never while OBJEKAT bypasses
it, never while its own bypass parameter is on (`getBypassParameter`: a VST3's kIsBypass is the plugin's own
switch; an AU's BypassEffect is the host property, not necessarily the button in its interface — that one is
NOT detectable). The window is not reset on a bypass: a bypassed moment simply adds nothing. The measurement
runs only while asked (the bar asks for it while shown) and never during an offline render.
- `plugin.measure_loudness {plugin, on}`.
- `plugin.loudness {plugin, seconds?}` → `{blocks, total, input_lufs, output_lufs, plugin_bypassed}` (100 ms sub-blocks above the gate; `total` counts every block ever measured; a LUFS is `null` when nothing was read).
- `plugin.gain_match {plugin}` → the gains laid (as `plugin.trims`); `invalid_state` when the transport is stopped or when fewer
  than 10 sub-blocks (1 s) above the gate were read. One undo point.
Tested by `tools/scenario_plugin_expert.py` (an instance WITH audio: not `--no-audio`).

### A selection of plugin cards

The signal view picks several cards at once — a rectangle drawn on the canvas, ⇧ for the box that
holds them, ⌘ one by one — and then acts on the lot. What the mouse does there is geometry and
stays in the view; what it RESULTS IN is a selection that lives in the model, which is what these
commands drive.

| | |
|---|---|
| `plugin.select` | `host` + `plugins` (a list) + `mode`: `replace` (default) · `add` · `toggle` |
| `plugin.selection` | what is selected, IN THE CHAIN'S ORDER, plus `host`, `has_keyboard`, `clipboard` |
| `plugin.deselect` | clears it, and gives the keyboard back to the timeline |
| `plugin.remove_selected` | ⌫ — every selected card, in one undo step |
| `plugin.toggle_selected` | on/off over the lot, in one undo step. Mixed states go to OFF: one still on turns them all off |
| `plugin.duplicate_selected` | ⌘D — independent copies, just after the LAST selected card, in ITS series |
| `plugin.copy_selected` / `plugin.paste` | ⌘C / ⌘V, through a clipboard of their own |
| `plugin.drop` | the DROP itself — `mode` move/copy (`move_command` / `copy_command` add ⌘ on top, which changes nothing: for a script to assert it) — onto an object or onto a bus's strip; `plugin` may also be an FX link's BLOCK id (what the bin's header carries); answers `outcome`, `refused`, `reason` |
| `plugin.drop_at` | the same drop at a PLACE of a host's chain — `series` (`"root"`, `{"block": id}` = into a bin, `{"voice": id, "index": n}` = a parallel branch) and `at` — with `dry_run` returning the resolver's `outcome` and refusal `reason` without touching anything |
| `plugin.branch` | a PARALLEL BRANCH, as the signal view makes it (13 October 2026): from a '+' — `series` (`"root"` default, `{"voice": id, "index": n}`) and `at` (the '+''s index, markers not counted; default the tail '+') — or from a card's menu — `plugin`. The host's CURRENT card selection decides the run: a '+' takes the element under it (the one above it for the tail '+'), or the selected run that STARTS there (going up from the last one for the tail '+'); a card takes the selected run round it, or itself alone when it is not selected. A non-contiguous selection keeps the part touching the start; a send's marker stops a run; a '+' with nothing under it makes an EMPTY branch (a block of two empty branches — the dry signal twice, +6 dB). One run of several → a 2-branch block `[[run], []]` in its place; one block → one more empty branch on it. A bin's series or instance is refused (`invalid_state`). One undo point. Answers `branched` (ids, in order; `[]` = an empty branch), `empty_branch`, `block` (the block the run went into) and the root `plugins` |

Three things are worth knowing before driving them:

- **The order of a batch is the CHAIN's, never the caller's.** A selection has no order of its own,
  and plugins laid down in the wrong one are a different sound. `plugin.selection` therefore answers
  in reading order, parallel branches walked in place — not in the order they were named.
- **One undo step per gesture, not one per card.** `plugin.move` with three plugins is one `edit.undo`
  away from being back — and so is a bypass over five, which since 15 September 2026 pushes a point
  where it used to push none. A realtime flag is not an edit on the graph, but it changes what is
  HEARD, and that is what qualifies a gesture for ⌘Z (`plugin.toggle` likewise, and it moved from
  `undo: .bus` to `.handled` because the method now pushes its own).
- **A bus is aimed at by its STRIP.** A stem has no block of its own in the timeline, so the strip
  in the toolbar is the only thing a hand can drop a card on; `plugin.drop` is that door for both
  targets, and what it adds over `plugin.move|copy|link` is the modifier reading and the selection
  following its cards into the chain it landed in.
- **The selection carries the KEYBOARD.** As long as it names a host, ⌫ ⌘C ⌘V ⌘D aim at the cards
  rather than at the timeline's objects. `plugin.select` with an empty list therefore means something
  precise — claim the keyboard for that chain, choose nothing — which is what lets `plugin.paste`
  land in a chain that has no card yet to click on. `has_keyboard` reports it.

**What a drop does — one resolver, for the hand and the API alike** (`pluginDropOutcome`; the cursor, the
band at the bottom of the timeline and the drop itself all read it, so what the hand is told is what
happens). `outcome` is one of `move`, `copy` (a plain plugin: nothing / ⌥; ⌘ does nothing since 22 October 2026 — the
single-instance manual link is gone), `move_block` / `copy_block` (a block dragged by its header: the target joins the bin and the
source loses its block, or — ⌥ — keeps it; every copy of a bin stays on the bin; a DETACHED block
moves as it is, local output and all, with fresh instance ids), `adopt_into_bin` (a plain plugin let go
INSIDE an attached bin joins its definition: its instance keeps its id, every other member gets one —
from another host it is moved first), `copy_into_bin` (⌥: an independent copy is added to the definition),
`extract_from_bin` (an instance let go OUTSIDE its bin leaves it for EVERY member and stays a plain
plugin: same id, live state) or `refuse` (`reason` says why: an instance moved onto another
host, a bin onto a host that already holds it or into another bin, a plugin that is linked or already in
a block). A refused drop places nothing and pushes no undo point. Every other outcome is ONE `edit.undo`.

`plugin.move` and `plugin.copy` take **`plugins`** (a list) in place of `plugin`: one
card or a whole selection, the same two gestures either way.

### FX links (`fxlink.*`)

An **FX link** is a named bin of plugins that several hosts (objects, or buses) share. What is worth
knowing before driving one:

- **The design is MIRROR INSTANCES**, not one processor fed by many. Every host keeps its OWN engine
  instances of the bin's plugins; the parameters travel through the existing link machinery (an
  instance carries `link_group == the definition plugin's id`). So `plugin.set_param` on any member's
  instance reaches the others, and editing the bin never reloads a live plugin (an instance keeps its id).
- **In a host's chain the bin is ONE entry**, a block (`is_fx_block: true`, with `link`, `detached`
  and its instances under `plugins`). It is placed anywhere in the chain and reordered like any
  other plugin (`fxlink.move_block`, or the synoptic's drop). It carries a **common on/off** (the bin's
  while the block follows it) that bypasses every leaf, gain stages included. Since format 25 a bin has
  **no output section**: its level, pan and mute are a `gain_pan_mute` GAIN STAGE among its plugins
  (`plugin.add_gain_stage {host, face: "gain_pan_mute", series: {block}}`, then `plugin.set_param` on any
  member's instance); an old file's output section becomes one at load. `fxlink.set_output` is gone.
- **Two kinds of id**, and telling them apart is the family's trap: the DEFINITION plugin's id
  (`plugins[].id` of a link — what `add_plugin` returns and `remove_plugin` / `move_plugin` /
  `set_plugin_enabled` take) and the INSTANCE's id (`members[].instances[].id` — an ordinary plugin of
  one host, the id `plugin.*` and the automation address). `instances[].definition` names the one
  a given instance mirrors.
- **Order, add, remove and on/off are linked to every attached member**; a gesture aimed at an
  attached instance (`plugin.toggle`, `plugin.remove`, a reorder in the synoptic) is a gesture on the
  DEFINITION. An instance is never edited on its own.
- **Detaching is per host** (`fxlink.detach`): the block stays where it is but stops following; the host
  keeps an independent copy with the settings of the moment (its gain stages included), and its own
  on/off (`fxlink.set_local_output {host, link|block, enabled}`; `gain_db` / `pan` / `muted` are refused,
  `bad_params`). `fxlink.reattach` realigns the host on the bin — it adopts the bin's
  settings, never the reverse. `fxlink.release` leaves for good and keeps the plugins as plain ones;
  `fxlink.remove_block` drops the block and its plugins from this host; `fxlink.delete` dissolves the
  bin everywhere (every block replaced by its plugins, inline and independent);
  `fxlink.remove_everywhere` removes it everywhere, every block going WITH its plugins (the ✕ menu's
  four choices; the two « everywhere » ask in the UI, never over the API).
- **Creation**: `fxlink.create {host, plugins}` makes the plugins of ONE series of one host (plain,
  none already in a bin) the definition, the host's own instances becoming its
  block at the place of the first (nothing reloads). `fxlink.create {objects}` — the timeline menu's
  last entry — takes the first object (timeline order) with plain plugins as the source, and the
  others receive a block of it at the END of their chain, their own plugins untouched.
- **Naming** (format 25, `plan_synoptic_rework.md` B.9). A new bin takes the name of the host it is made
  from (an object's `displayName`, a stem's name; `fxlink.create {objects}` → the FIRST object in time; a
  cut / paste's automatic bin → the copied object, its source being the ORIGINAL), made unique among the
  bins still in use: "Kick", "Kick 2", "Kick 3"… With no host name, "FX link N". The bin REMEMBERS that host
  (`name_source`) and FOLLOWS its renaming (`object.rename`, `stem.rename`) in the same undo point,
  through the same uniqueness — in registry order, so two bins of "Kick" renamed "Kik" come out "Kik" and
  "Kik 2". A group whose COMPOSED name changes because its children changed is not a rename: not followed.
  A deleted source freezes the name. An explicit `name` on `fxlink.create`, `fxlink.rename` and the
  signal view's inline field set `user_named: true` for good: the bin never follows an object again.
  Every bin payload carries `user_named` (bool) and `name_source` (uuid or null). A paste into another
  project re-aims `name_source` at the pasted copy of the source, or drops it when the source is not in
  the batch; a consolidation's fresh copy keeps `user_named` and re-aims `name_source` inside the copied
  subtree.
  DEBUG builds add `debug.rename_shortcut {}`: presses ⌘R as the timeline would. While the signal view
  holds the keyboard and its plugin selection designates ONE bin (its header clicked, or every selected
  card inside one bin), the bin's inline rename opens; otherwise the one selected object / marker / marker
  row is put in rename (a row selected by `marker_lane.select`, after an object or a mark). Optional `claim: "inputs"` (the Inputs list holds the keyboard: exactly one selected input is
  renamed, otherwise nothing) and `stem_popover: <uuid>` (that stem's FX popover is open: the stem is renamed,
  the Main never). Answers `{target: "fxlink"|"stem"|"input"|"object"|"annotation"|"marker_lane"|"none", id, first?, count?,
  renaming_fxlink, renaming_stem, renaming_input, renaming_id}`.
- **Automatic creation.** A cut / split, a duplicate, ⌥-copy, a paste or an overlap's fragment of an
  object whose plugins are plain no longer writes a `link_group` on them: the copy joins a NEW bin and
  the original joins it too. (The single-instance manual link no longer exists: a file of format 31 or older is cleared of it at load, session format 32.)
- **Crossing a project** (paste into another tab) and **consolidating** never share a bin: they
  recreate a NEW one from the plugins' states as they were.
- **Undo**: every mutator pushes ONE point (`undo: handled`), the registry restoring with the chains.
  `fxlink.set_local_output` is hot (no recompile).
- **A resting-state sync backs the parameter mirror up** (external plugins only, same plugin model,
  instance loaded). The mirror carries what the plugin PUBLISHES to the host; a plugin like FabFilter
  Pro-Q 4 keeps other settings (86 parameters the host cannot write, such as a dynamic band's
  "Spectral" switch) in its binary chunk alone, and rewrites some parameters without notifying. So the
  engine also compares CHUNKS: when a member's chunk differs from the reference it held (its chunk at
  the last sync, or at editor opening), that chunk is laid on the other members of its group
  (`restorePluginStateFromValueTree`, then the host-visible parameters are re-read). It is triggered
  ~300 ms after a parameter gesture ends, every 500 ms while an editor of a group of two or more is
  open (the timer only runs then), when such an editor closes, and before every undo snapshot, save and
  copy (`flushLinkedStateSync`). Without `force` it demands STABILITY (no gesture open, same chunk as the
  previous tick — hence two ticks) and skips a plugin model whose two successive reads differ
  ("unstable", learned once); with `force` (close, snapshot, save) it pushes as is. A member that has
  just received a chunk is deaf for 600 ms (its parameter notifications are the echo of the write).
  **Two members' chunks are not byte-comparable**: a plugin re-encodes what it is given (Pro-Q's reads
  back 2798 vs 2802 bytes for the same settings), so assert on a CHANGE propagating, never on equal
  chunks. `flushLinkedStateSync` is not an API command; `fxlink.sync {plugin}` is its repair form for
  a bin whose members had already drifted apart (that instance's chunk prevails, whatever the reference
  says; `pushed` lists the instances overwritten; `undo: none`, marks the project modified).
- **Bins at odds with themselves (F4, 4 October 2026).** `fxlink.divergences {live?}` reports, per
  definition plugin, the bins whose attached members do not decode to one state: `{count, divergences:
  [{link, link_name, definition, plugin_name, definition_in_majority, divergent_count, members: [{host,
  host_name, block, instance, matches_definition, state_class}]}]}` — `state_class` 0 is the state most
  members share (a tie goes to the definition's). States are compared on what the plugin PLAYS, never on
  raw chunks (sound members differ there: Pro-Q 4 writes the instance's name at the end of its chunk,
  TDR Prism numbers its instances): Pro-Q 4's 576 floats, PHA-979's `VoxPluginState` records (its AU
  "data" block is all zeros), any other Audio Unit's "data" parameters; a plugin none of these reads
  is NOT compared (no false positive, no detection either). `live: false` reads the model's stored
  states. `fxlink.repair_divergences {reference?: "definition"|"majority", link?}` lays the reference
  on every member that differs, on the live instance AND in the model: `"definition"` (default) the
  definition's state; `"majority"` the state of class 0, which the definition then takes too. Returns
  `{reference, bins, instances: [ids laid], definitions: [definition ids laid]}`; ONE undo step
  (`edit.undo` gives the former states back), no undo point and empty lists when everything agrees.
  The target keeps its identity: only the `state` / `programNum` of its PLUGIN tree are replaced.
- **Only a HAND drives the bin** (4 October 2026). The parameter mirror relays a member's change only
  when it is user-originated: a parameter gesture open on that instance (or ended < 1 s ago), a host
  write through `plugin.set_param` / the inspector < 1 s ago, or that instance's native editor open
  (GUIs that send no gesture brackets). A value the PLUGIN reports on its own — a late preset
  announcement, a list rebuild, its internal logic, an automation curve playing on one member — stays
  on that member (`debug.link_state.param_refused` counts them). The member that carried the last
  real edit (mirror or resting sync) is the bin's **authority** (`debug.link_state.authority`,
  group → plugin): the definition saved, the state a reattached block adopts and the reference a
  relink adopts all come from it; with no authority yet, the definition keeps the state it already
  holds (it no longer follows the first member). A relink lays the authority's whole CHUNK, not only
  its host-visible parameters.
  `plugin.get_state {plugin, include_chunk?}` reads an external instance's LIVE chunk (`state`: standard
  base64, `size` in bytes; `invalid_state` for a built-in or an unloaded instance). DEBUG builds add
  `debug.plugin_inject_state {plugin, state}` (lays a chunk with no sync and no reference: a change of
  state nothing announced, like a native GUI's), `debug.link_state_tick {plugin, force?}` (one sync tick
  on one instance: `{pushed: [ids], pending}` — wait > 600 ms after a previous push to that instance,
  and call it twice without `force`) and `debug.link_state {}` (`pushes_total`, `pushes` by source,
  `baselines` = reference chunk size per instance, `gesture_open`, `pending`, `unstable_types`,
  `timer_running`, `param_propagations` / `param_refused` = mirror relays done / refused as not user-originated, `authority` = group → plugin). None of them opens an editor, so headless can drive the whole path except the
  editor-bound triggers (timer, close).
  `debug.plugin_hand {plugin, action, index?, value?}` makes a plugin say what its window makes it say, with no
  window (`open`, `seen`, `begin`, `set`, `end`, `state`, `hear`, `close`): a setting is a step of ⌘Z (M-EDI-30).
  `debug.plugin_force_processor_changed {plugin, details?: "program"|"paraminfo"}` makes an external
  instance emit the notification an AudioUnit sends when it announces a new "present preset" after a
  state load (`audioProcessorChanged(programChanged)`): it re-hands the unit its own state, lifts the
  values JUCE re-read into the parameters, then — 300 ms later, on the main thread — posts the
  notification (`paraminfo` adds `parameterInfoChanged`, the case where the list really changed).
  It is the deterministic form of a race: neither may move a value, on the instance or in its FX link. Answers `{plugin, details}`
  at once (`invalid_state` for a built-in or an unloaded instance); wait > 0.5 s before reading.
  DEBUG builds also add `debug.fxlink_create_empty {host, index?, block?}` → `{id, name}`: the plugin
  browser's "New FX link" — an EMPTY bin whose block is laid on `host` at `index` (end by default), ONE
  undo point; `block` aims inside a bin's own block and is refused (`invalid_state`: a bin does not hold a bin).
  DEBUG builds also add `debug.plugin_id_audit {}` → `{duplicates: [{id, hosts}], count,
  engine_foreign_refusals}`: every plugin id held more than once in the live project (leaves, rack
  carriers, bin blocks and their instances, instruments, bus chains) with the hosts holding it, and
  the number of compiles the engine refused because another host's chain still held the key. A sound
  project answers `0` and `0`; a non-zero `count` mid-session means an in-app path minted a copy
  without fresh ids — or that the project was opened with its duplicates left as they are (the
  default of `project.open`): then `count` is what the file held and `engine_foreign_refusals`
  counts the operations the engine refused for a foreign host.
  DEBUG builds also add `debug.plugin_buses {plugin}` — the sidechain probe (phase 0 of
  `plan_sidechain.md`). Read-only. It answers `{plugin, name, type, format?, enabled, host,
  can_sidechain, in_rack, te_input_channels, te_output_channels, sidechain_source, wires: [{src, dst}],
  loaded, total_input_channels?, total_output_channels?, input_buses, output_buses}`, each bus being
  `{index, name, channels, enabled, enabled_by_default, main, layout}`. The `te_*` channel names are
  the engine's view; the buses are JUCE's, as negotiated with the
  AU/VST3. A sidechain is usable when a SECOND input bus is `enabled` with `channels` > 0 (and then
  `total_input_channels` > the main bus's). `loaded: false` = an external instance still loading,
  buses `null` — ask again. `not_found` = no live instance under that key.
- **`synoptic.cards {host}`** reads back how the signal view DRAWS each card of a host's chain, in
  reading order: `enabled` (its own bypass) and `in_fx_block` (the block's frame and header carry the link).
  `greyed` is true for the cards of a block whose common on/off is OFF (the bin's while attached, the
  block's own while detached): the card keeps its own `enabled` and its identity colours and is drawn
  greyed — the plugin's own bypass is never touched.
- **`plugin.link_overlay {plugin}`** answers what the timeline's link overlay (the halo and the star drawn
  while a plugin's editor is open) shows for that plugin: `source` (its object), `members` (the objects
  joined to it), `color_index` (a palette index) and `fx_link` (the bin, or null). For a plugin held by a
  bin's block the colour is the BIN's (`fxlink.set_color`) and the members are the hosts sharing the bin
  through an ATTACHED block (a detached block stands alone, in the bin's colour); for a plain
  plugin it is the plugin's own colour (`color_index` on every plugin payload) and no member.
- `fxlink.list` lists only the bins some block still refers to (an orphan is what a deleted object
  leaves for the undo). Every answer carries `members[]` with `host`, `is_stem`, `block`, `detached`,
  `instances` and, when detached, `local`.

Persisted as the optional `fxLinks` registry of the session file (**format 17**; a file with no key
opens as before; an older build has no notion of the block entry, so a project holding bins is not
meant to be edited by one). `tools/scenario_fxlink.py` (headless, the export + RMS proof that the
ENGINE followed) is the reference for every rule above; `tools/scenario_fxlink_drag.py` (headless, 91
assertions: block and plugin drags, refusals by dry run, one undo each, save / reopen, export at 24 bit)
is the one for the drag gestures.

### Fade shapes

A fade has a length (`object.set_fade`) and a SHAPE (`object.set_fade_curve`), and the two are
independent: a shape laid on an object with no fade changes nothing audible and shows up the moment
one is pulled. A shape is itself two things — a **family**, which way the curve leaves the straight
line, and a **bend**, how far it leaves it:

| | |
|---|---|
| `in` / `out` | the family: `linear`, `convex`, `concave`, `sCurve`, `sCurveInverse` |
| `in_bend` / `out_bend` | 0…1. `0` is the straight line whatever the family, `1` the extreme |

A family with no bend means the full bend; a bend with no family bends the family already there,
which is what lets a script open one curve progressively without naming it again at every step.
`object.get` reports the four as `fade_in_curve` / `fade_out_curve` and `fade_in_bend` /
`fade_out_bend`.

The bend is a **continuum and not five values**: the gesture that lays it down is a vertical travel,
and the curve follows it pixel by pixel. `bend` is what the hand says, 0…1 of that travel; the curve
is driven by the exponent it maps to, `8 ^ bend` — geometric rather than proportional, because that
is what the eye and the ear read as an even progression.

They are **closed forms evaluated per sample**, never automation points: a fade drawn with points
would cost memory proportional to its length, would quantise exactly what the ear hears best (the
start of a fade in), and would have to be redrawn at every trim. A power `a^p` rather than a
quarter-sine or a logarithm: a whole family where those are single shapes, so the bend has somewhere
to go, and it still reaches exactly 0 and 1 at its ends with no clamp pulled out of nowhere at the
silent end.

The convention that makes the vocabulary hold on both edges: the argument is the fade's
**progress**, 0 = silence and 1 = full level, so the outgoing edge reads the time it has LEFT.
`convex` therefore means the same thing entering and leaving — the curve that stands ABOVE the
diagonal, the level reached at once. `concave` is its exact reflection through the diagonal, and the
two S's are the same power applied to each half with the second one turned over (`sCurve` = hollow
then bulge, `sCurveInverse` = the other way round).

Every object wears them, clip and group alike: ALL fades act at the end of the object's chain — so there is one shape implementation and not two.

**Two gestures shorten an object, and they do NOT treat its fades alike** — which is worth knowing
before asserting on one.

*Moving an EDGE* — `object.set_duration`, `object.trim`, and the crop / trim handles under the hand
— **does not change the size of a fade**. A fade belongs to the edge it is anchored to and travels
with it: crop an object whose fade-out lasts a second and it still lasts a second, against the new
end. The only thing that can shorten it there is the object becoming too short to hold both fades,
which is a physical limit and not a rule of its own. Pulling the edge back OUT likewise leaves the
fade alone.

*Taking MATTER away* — `timesel.delete` over an object's head or tail, `object.ripple_cut --keep
left`, a relink onto a shorter file — **shortens the fade by exactly what went**. A fade-out starts
at a point IN the sound, not at a distance from the edge: that point stays opposite the same
material and the fade ends earlier, still reaching silence; a fade-in keeps the instant it reaches
full level and starts later. A deletion PAST the curve's far end leaves no fade at all — the whole
of it was inside the piece that went. In both cases the SHAPE is untouched (`fade_in_curve` /
`fade_out_curve` are separate fields): a shorter fade is the same curve read over less room.

*DIVIDING the matter* — `object.split_at`, the cut by dragging, a hole pierced by `timesel.delete`
or by an object dropped over another — is neither. Each half keeps the edge it already had, fade
and SHAPE, and gains a NEW one at the cut: the fade-out goes with the right-hand half, the one that
still ends where it ended, the fade-in with the left, and the two faces of the cut are born bare.
Bare means the shape too (`fade_out_curve` / `fade_out_bend` back to `linear` / `0` on the left
half, `fade_in_*` on the right): a curve left on a fade of no length shows nowhere and would come
out bent the first time that edge was pulled. It is the rule of the double click that clears a
fade, which clears its shape with its length.

**A division does not re-aim the SELECTION either — the selection follows the matter.** An object
that was not selected has none of its pieces selected afterwards: a cut is not a pick. An object
that WAS selected hands its selection to whichever piece survives it; when an oriented cut (`keep`)
leaves only one, that one gets it, there being no other candidate. When BOTH halves survive (a
plain division, `keep` absent), the selection goes to the SHORTER one — cutting is most often done
to throw a small scrap away (a breath, a click, a count-in), and handing the selection to the piece
about to be discarded saves the click that would otherwise follow. A tie goes LEFT, and costs
nothing: the left half always keeps the object's own id (every branch of the split hands the fresh
UUID to the right piece, never the left), so "equal duration → left" does not even touch
`selection.get`'s answer. An object selected but not itself among the ones cut is left exactly as
it was. The rule holds for `object.split_at` (oriented or not) and for `object.ripple_cut` alike —
neither empties the selection outright the way a naive "cut clears the selection" would.

`object.split_at` takes an optional `keep` (`"left"` / `"right"`, same vocabulary as
`object.ripple_cut`'s) for the oriented cut — absent, it is a plain division and both halves stay.
Its answer keeps `ids` naming the PIECES the cut produced, as it always has (not the selection,
which the cut may or may not have touched), and gains a `selection` field — the selection as it
stands right after, for a caller that wants to check the rule above without a screen.

`object.split_at` also takes `window_only` (default `false`). The **Cut tool** (a click or a drag,
the caret cut, the cut at the time selection's bounds) cuts a GROUP's *window* only: the children
stay whole in both halves and the right half carries independent copies of them (new ids, no link).
The command keeps the deep cut (the children distributed, as for a zone deletion) unless
`window_only` is true — it is the way a script reproduces the tool.

### Joining objects ("Réunir": `group.heal`, `timesel.heal`, menu entry `heal_groups`)

`group.heal {ids}` makes ONE object out of two or more of the same kind — groups, MIDI clips, finite
auxes, audio clips — that follow each other on one lane of one parent.

- **A gap is fine**, it stays a silence inside the result; another object lying in it is refused. An
  overlap is refused, except for MIDI clips, whose notes mix.
- **Audio clips** join only when they are one source, continuous (*the speed taken into account*) and
  touching: one clip cannot hold a silence nor two files.
- **The LEFT one's settings win**: id, name, instrument, plugins, sends, gain. The window is the union, the
  fade-in the left's, the fade-out the last one's, none at a junction. What aimed at the right one (a send,
  a sidechain key) aims at the survivor; a sender that fed both halves of an aux keeps one send.
- **Curves** are joined end to end. One only the right one carried is kept, held at the left one's own
  setting until then; it is dropped only when the left one has nothing it could drive (no such plugin, no send
  to that aux).
- **Notes** masked behind the two outer edges stay masked; those masked at a junction go; a note a cut went
  through is whole again.
- **Groups**: the children of both are first cropped to their own piece at the junction, then what touches there
  with the same settings is joined too. After a window-only cut the original comes back exactly.

`timesel.heal` takes the objects the time selection crosses and joins only the junctions (the whole gap
included) the range *covers*. Refused with `invalid_state` (no undo point left): fewer than two objects, different
parents, lanes or kinds, a looping object, an infinite bus, a consolidated group, an ARA source, an open
session's stage, a render under way. ONE undo point. Answer: `merged`, `absorbed`, `removed_children`, `glued`.
`selection.context_action heal_groups` is the menu entry (greyed, with its reason, when refused).
Driven by `tools/scenario_group_heal.py` and `tools/scenario_midi_join_trim.py`.

### The channel choice of a stereo clip (`object.set_channel_mode`)

A stereo audio clip — a file of **exactly two channels** — can be heard through one of its channels
only, non-destructively and per clip:

| `mode` | what is heard |
|---|---|
| `lr` | the clip as it is (the default) |
| `l` | the LEFT channel alone, on both sides |
| `r` | the RIGHT channel alone, on both sides |
| `c` | the mono sum `(L + R) / 2`, on both sides |

`object.set_channel_mode {id, mode}` refuses anything that is not a stereo audio clip with
`invalid_state` and a message naming the failed condition (a mono or multichannel file, a group, an
aux, a MIDI clip, a consolidated instance, a file that cannot be read); an unknown `mode` is
`bad_params`. `lr` is a way back and is accepted on any clip. One undo point, and none at all when
nothing changes (`undo: handled`). `object.get` answers `channel_mode` (the model), `channels` (the
SOURCE file's channel count, `null` for anything that has no file) and `engine_channel_mode` (what
the engine is really playing, on a clip) — a script can assert that the model and the engine agree,
after an undo above all.

The engine carries it as a small service plugin, `ObjChannelMode`, at the HEAD of the clip's chain —
before the effects (gain stages included) and the fader, so what follows works on the channel that was chosen. It
exists only while the mode is not `lr`. Export and consolidation therefore follow with nothing to
do: they render the engine's graph, and a consolidated wave carries the choice baked in (its
placement is `lr` again). The choice follows the clip through a cut, a duplication, a paste
(cross-project included) and a session save/reopen. It is stored as `channelMode` on the clip,
written **only when it is not `lr`** (session format **18**; no key = `lr`, so every earlier file
opens as before, and an earlier build simply ignores the key).

The engine attenuates a centred stereo signal by 3 dB (its pan law), so compare renders **against
the `lr` export of the same clip** and not against absolute levels: `l` and `r` put the kept channel
on both sides at the level that side had in `lr`, and `c` sits 6 dB under `l` for a signal that lives
in one channel only. `tools/scenario_channel_mode.py` is the reference.

### A channel choice on each cable (`chain.cables`, `chain.set_cable`; session format 31)

Every wire of a chain — the one entering each card, and the tail — can carry a CHOICE of channel for a
stereo signal: `stereo` (the cable as it is, nothing written), `left`, `right` or `sum` = `(L + R) / 2`.
Whatever is chosen, what follows is MONO (the chosen channel on both sides). A choice is stored as a
**pick**, a fourth container entry of an `ObjectPlugin` series (`channelPick: {mode}`, no plugin identity,
its own id): it stands on the cable point before the card of visible index `i`, ahead of the send markers
of that gap. `plugin.list` marks it `is_channel_pick` / `channel_pick: {mode}`.

`chain.cables {host}` reads every cable point of an object, a stem or the Main (a send's mini-chain takes
no choice: empty list), series by series — `root`, then `voice-<block id>-<n>` for the branches of a
parallel block and `block-<block id>` for an FX bin — each row `{series, index, width_in, choice,
explicit, offered, pick, file_level, inert, entering, into_one_input, engine_mode?}`:

| field | meaning |
|---|---|
| `index` | the wire entering the card of visible index `i` of its series; the last index is the tail |
| `width_in` | channels arriving there, BEFORE the choice written there (a stereo cable is 2, a wire a pick or a mono plugin made mono is 1) |
| `choice` | the pick of that cable; else, into a one-input plugin, its inherited fold (a plugin with no key plays `sum`); else `stereo` |
| `explicit` | a choice is WRITTEN (a pick, the file's channel mode, or the plugin's own key) |
| `offered` | what a hand may choose: empty on a mono cable, `left` / `right` / `sum` into a one-input plugin (it cannot receive a pair), the four elsewhere |
| `file_level` | the head of a stereo audio clip: the choice IS the file's `channelMode` (one menu, never a pick) |
| `inert` | a pick on a cable already made mono upstream: kept, no effect, back in force if the cable becomes stereo again |
| `engine_mode` | present when the engine holds the pick: `left` / `right` / `sum` |

`chain.set_cable {host, series?, index, choice}` writes one: `stereo` takes the pick away, the others put
one there (a pick already there keeps its id and its place). One undo step, none when nothing changes
(`changed: false`). A cable that enters a ONE-input plugin hands that plugin's own fold over to the pick
(its key is cleared); the head cable of a stereo clip writes `channelMode`; a cable inside an ATTACHED FX bin
is the bin's (the definition is written, every member follows). Refusals: `bad_params` with `details.reason` `bad_choice`, `no_such_series`, `out_of_range`,
`not_offered` (stereo into a one-input plugin); `invalid_state` with `mono_cable` (nothing to choose on
one wire) or `send_chain`; `not_found` for an unknown host. Nothing is refused while playing.

`plugin.set_mono_fold` stays as an ALIAS: for a loaded one-input plugin of an object or a bus whose entering
cable is still stereo it writes the pick on that cable (so a script and a hand say the same thing —
`plugin.channel_layouts` then reports `mono_fold_from_cable: true`); anywhere else it keeps writing the
plugin's own record. Note that at the head of a stereo clip the alias therefore writes the clip's
`channelMode`. `tools/scenario_channel_picks.py` is the reference (E2 model, E3 engine, E4 this API).

### How a clip's file is stored (`object.get` `source_*`), and naming at `object.add`

`object.get` answers three more fields on an audio clip, read from the file's OWN header (not the
32-bit float AVFoundation decodes to) and remembered per path like `channels`:

| field | meaning |
|---|---|
| `source_sample_rate` | the file's sample rate in Hz (a number) |
| `source_bit_depth` | bits per sample of a linear-PCM file (16, 24, 32…), `null` for a compressed one |
| `source_format` | `pcm_int`, `pcm_float` or `compressed` |

All three are `null` for anything that is not an audio clip (a group, an aux, a MIDI clip), and for a
clip whose file cannot be read. It is what a script needs to hand back a file "like the source": a
16-bit source comes back at 16 bits, a float one as float, and no resolution is invented.

`object.add` accepts `name`: the object's label, set BEFORE the clip is laid down, so it costs no
second undo step. It is what lets a script place a file and name it inside ONE `batch` (a
sub-command cannot use the id an earlier sub-command returned). Empty or absent = the file's name.

### Importing a folder as a group

**`object.import_folder {path, lane?, start?, mode?}`** is the scriptable twin of dropping a FOLDER on the
timeline (undo: the bus, so the whole import is **ONE undo**). The folder becomes **one folded group named
after it**, the hierarchy kept: one lane per audio file, then one lane per sub-folder — each sub-folder a
folded sub-group, to the depth the disk has. Always recursive.

| param | |
|---|---|
| `path` | the folder (`not_found` if it does not exist, `bad_params` if it is a file — `object.add` is for those) |
| `lane`, `start` | where it lands, like `object.add` (a **display** lane — inside an OPEN group's band the new group nests in that group, on that group's stem; `start` in seconds, default 0) |
| `mode` | `stacked` (default): everything starts together, one lane per file and per sub-folder; `sequential`: one lane, end to end in the listed order (the drop's ⌘). A sub-folder is laid out by the same rule inside itself |

What is read: audio files by extension (`wav aif aiff mp3 m4a flac caf ogg`), the files first then the
sub-folders, each sorted the way the Finder sorts (`take 2` before `take 10`). Hidden entries (a leading dot),
packages (`.logicx`, `.app`…) and symlinked folders are ignored; folders with no audio below are left out; a
folder with no audio at all is `invalid_state` and creates nothing. A folder holding ONE file still yields a
group.

**A group's bounds are the union of its children**, never an infinite extent (an unbounded container is
processed by the engine at every block and stutters from ~20 of them): `start` is the earliest child start,
`duration` runs to the latest child end.

Bounds: **8 levels** below the folder are read (deeper folders holding audio are left out and counted in
`omitted_deep_folders`); **more than 2000 audio files refuse the whole import** (`bad_params`, nothing
created). Over 200 files the drop on the timeline asks for a confirmation — **the command never does**.

Returns `{id, parent, files, omitted_deep_folders, mode, lane, start, duration, tree}`, where `tree` is the
nested `{id, name, kind: "group"|"clip", lane, start, duration, expanded?, children?, path?}` of what was
laid down (a child's `lane` is relative to its group; `start` is absolute). A folded group shows only itself
in `object.list`: open it (`group.expand`) to list what it holds.

`tools/scenario_import_folder.py` asserts all of this headless (structure, bounds heard through an export,
one undo / redo, save and reopen, import into an open group and its stem, the refusals, the two bounds, no
confirmation for 230 files); the rules alone (scan, plan, bounds) are `tools/test_folder_import.swift`.

### Exploding an object into sub-lanes

**`object.explode {id, cuts:[…], lanes:[…], names?:[…], group_name?, group_lanes?, fade_ms?}`** cuts a plain audio clip at
several instants and gathers the `cuts.count + 1` pieces into a **fresh group**, one sub-lane per
piece — **ONE undo** for the whole thing. Written for the "voice separator" script
(`tools/scripts/separateur-voix/`), generic to any "cut this object into several tagged pieces"
gesture:

| param | meaning |
|---|---|
| `id` | the clip to explode |
| `cuts` | absolute timeline instants, strictly increasing, each strictly inside the object |
| `lanes` | `cuts.count + 1` values — the sub-lane (0-based, **relative to the new group**) each piece lands on; several pieces may share a sub-lane, they simply follow one another on it |
| `names` | optional, one name **per sub-lane** (size = the highest value in `lanes` + 1) — a piece takes the name of the sub-lane it lands on, which is what makes the group's own composed name come out right for free |
| `group_name` | optional, the new group's own label; absent = the composed name |
| `group_lanes` | optional (default false): each sub-lane's pieces are gathered into a collapsed group of their own (labelled by `names`, on that sub-lane), so the new group holds one block per sub-lane instead of hundreds — the timeline draws and hit-tests every block of an open group. The sub-group carries the label; the pieces keep whatever label the source clip had, and `pieces[].child_lane` still names the SUB-LANE of the outer group (each piece sits on row 0 of its own sub-group, so `object.get` on a piece reads `lane: 0`). |
| `fade_ms` | optional number ≥ 0 (default 0 = bare edges, exactly as before): a **crossfade** of that length on every internal cut — see below |

Answers `{"group": <uuid>, "lane_groups": [<uuid>…] (empty unless `group_lanes`), "pieces": [{"id", "start", "duration", "child_lane", "fade_in_ms", "fade_out_ms", "fade_applied_ms"}, …]}`.
`start` / `duration` are the pieces' FINAL geometry (extended by the overlap when `fade_ms` > 0).
`fade_in_ms` / `fade_out_ms` are the crossfade laid on the cut that opens / closes the piece (0 for
the first piece's left edge, the last one's right edge, or with no `fade_ms`); `fade_applied_ms` is
the larger of the two.

**`fade_ms` — the one exception to "interior edges are born bare".** On each internal cut `c`,
`f = min(fade_ms/1000, min(left piece duration, right piece duration) / 3)` (the ceiling `d/3`
keeps a piece's fade-in and fade-out from ever meeting), `h = f/2`. The left piece grows by `h`
to the right and carries a **linear, bend-0** fade-out of `f`; the right piece grows by `h` to
the left (`start -= h`, `sourceOffset -= h × speed`) and carries a linear fade-in of `f`, so the two
overlap by `f` centred on the cut and their gains sum to unity: the group renders the original
sample for sample (a null test). The first piece keeps the original's fade-in and the last one its
fade-out. A **reversed** clip gets no crossfade (`f = 0`); a source offset that could not go back
by `h` shrinks the fade instead of going negative. Everything is done on the pieces' copies before
the group reaches the engine and it is still ONE undo.

Why an app command rather than N × `object.split_at` driven by the script: each cut manufactures
the id the next one has to aim at, so N separate script-driven calls could never be chained into a
single ⌘Z; hundreds of cuts stay one round trip, one `beginPlaybackEdit`, one rebuild; and the
geometry (sub-lanes, fades) stays with the model, which the script does not have to know about.
The chain of splits targets the RIGHT half of the previous cut, in increasing order — the same
edges rule as `object.split_at` applies at each one: the fade-in stays on the very first piece, the
fade-out on the very last, every interior edge is born bare. **Refuses** (`bad_params` /
`invalid_state`): a group or a MIDI clip (only a plain audio clip, v1), a missing file, a looping
object, `cuts` not strictly increasing or one outside the object, `lanes`/`names` the wrong size,
or a resulting piece shorter than 5 ms. It does **not** refuse a changed `speed` or a reversed
clip — `object.split_at`'s own machinery already recomputes source offsets correctly for either;
a caller with a narrower need (like the voice separator, whose detection would not line up with a
resampled or reversed file) enforces that itself before calling, reading `speed` and `reversed` off
`object.get` — which also gained a plain `loop` (bool) field for exactly this: a script refusing a
looping object on its own account, without going through `object.set_loop` (which WRITES the flag
rather than reading it).

### Crossfades

A crossfade is **the zone two neighbours share**, and nothing else. There is no crossfade object and
no flag saying a pair is crossfaded: two objects of one lane overlap, the left one fades out right
across the common zone and the right one fades in across it, and that IS the crossfade. Because it
is pure geometry, saving, reloading and undo carry it with no help, and `crossfade.list` derives it
rather than reads it back.

It is born from the **seam** and from nowhere else. Dropping an object onto another still overwrites
it, exactly as before — the overwrite policy has not moved. What creates a crossfade is taking the
join between two ADJACENT objects and opening it:

    crossfade.open --left UUID --right UUID --width 2.0
    crossfade.open --at 4.0 --lane 0 --width 2.0      # the seam nearest that time
    crossfade.open --left UUID --right UUID --width 0 # shut, same as crossfade.close

Opening is free because OBJEKAT's trim is **non-destructive**: a clip's window is a view on the file
(`sourceOffset` + `fileDuration`), so the matter an earlier trim or overwrite hid is still there.
Opening re-exposes it, it does not fabricate any. Hence the rules a script has to expect:

- the zone opens **symmetrically** when both sides have file left, each giving half the width;
- when one side has none, the other gives the **whole** width — the seam slides rather than refusing;
- when neither has any, it refuses (`no material left on either side`). A group or a MIDI clip has
  no file and therefore no limit: a group opened past its content crossfades into silence, which is
  the answer that was asked for, not an error;
- the width is **clamped, never refused for being too big**: a width is what a hand pulls and a hand
  pulls past the end. Compare `requested_width` with the `zone.width` you were handed. The ceiling
  also keeps each object some matter of its own — a zone that swallowed one whole would not be a
  crossfade but one object hidden under another;
- a **looping** container refuses it, the same rule as the ripple's and for the same reason.

An edge engaged in a crossfade **has no fade length of its own** any more: the zone commands, and
setting the width sets both fades. The SHAPE stays each edge's own business — `object.set_fade_curve`
on each side — which is what lets a crossfade be equal-gain or equal-power at will. The default,
`linear` on both, is equal-gain: the amplitudes sum to exactly 1 across the zone (measured). Exact
equal-**power** is `convex` at a bend of ⅓: the exponent is then 8^(1/3) = 2 and the gain √α, so
α + (1−α) = 1 the whole way (measured, power sum flat to 3·10⁻⁴).

The same moves exist as a gesture on the timeline, and `start` is what expresses them: the zone's
**body** slides the seam (same width, new start) and its **edges** widen or narrow it (new width,
the opposite edge kept). A **vertical** drag bends both curves at once, measured from the object's
own row exactly as on a fade, ⌥ flipping them to the S.

An edge can be taken by two different doors, and they part company at the LIMIT. Taken by the fade
triangle above, the travel left past the shut seam grows a plain fade on the object being held —
the road that made the crossfade, walked backwards. Taken by the CROP band in the lower half, the
same edge is merely being cropped, and cropping grows no fade anywhere in OBJEKAT: it goes on
cropping, and opens the gap a crop opens. Both wear a block's own edge cursor there, arrows
included, and an arrow goes out when the file — or the object's own length — has nothing more to
give.

A crop can push an object clean out of its own crossfade, and coming BACK had to be possible in the
same movement. So a fade pulled outwards looks for a neighbour within its own file's REACH and not
only one it already touches: the travel crosses the gap as an ordinary extension, and only what is
left over opens a zone. `cross_gap: "left"` / `"right"` says the same thing to a script — that
object's facing edge travels across the gap first — and without it a gap is still refused, since two
objects that do not meet have no seam. It is what stopped an edge pulled towards a neighbour it
could not see from simply running over it and having `resolveOverlaps` eat it.

Either way the OPPOSITE edge is **pinned**, and `pin` is what says so. Given only a width, the seam
gives what it can and takes the rest out of whichever side still has it: that is right for opening a
seam — it is what lets a side with no file left still get a crossfade — and wrong under a hand
holding an edge, which watched the zone go on growing out of the end it was not touching. `pin:
"start"` or `pin: "end"` holds that edge of the zone described by `start` and `width`, and clamps
the WIDTH instead. Compare `requested_width` with `zone.width` to know that it bit.

Two more facts about the gesture, neither of which a script can reach (the API has no pointer) —
the arithmetic underneath them is `crossfade.open` with `start`/`pin`, asserted by
`tools/scenario_crossfade_grab.py`. A **fade handle of an object engaged in a crossfade is that
crossfade's side, wherever on the handle band the hand lands**: the band is a quarter of the block
(up to 50 px), the zone is often narrower, and the part of the band beyond the zone used to change
ONE fade and leave the other at the old overlap — which stops the pair being a crossfade. Its
fade-in is the zone's start side, its fade-out the end side; a double click there closes the
crossfade (both fades) like a double click in the zone. And with **several objects selected**, a
drag of a crossfade takes the others of the selection along, by the SAME travel, each keeping its
own width and place: a side drives every selected object's crossfade on that same side, the whole
zone (top and bottom triangles) every crossfade touching a selected object; a zone grabbed with
the object that owns what is held unselected (a side's edge belongs to one object, the whole zone
to both) moves alone, as a fade grabbed on an unselected object does. One undo point for the whole
drag. The decisions are
`Shared/CrossfadeGrab.swift`, asserted by `tools/test_crossfade_grab.swift`.

A crossfade is **created by pulling a fade out past its object's edge** onto the neighbour it
touches: the fade overflows the join, and the overlap it makes IS the crossfade. The join itself is
not a target — it is a line with no surface, exactly where the two blocks' own trim and resize
handles already meet, whereas the fade handle is visible, already under the hand, and says what it
is about to do. Past that edge the travel is bounded by what the CROSSFADE can hold and not by the
object's own file, so a side with nothing left still opens the zone from the other side.

A zone **FOLLOWS the objects that hold it**. `object.move`, `object.trim` and `object.set_duration`
each note the pairs the object belongs to before touching it and re-form them after: move the right
one of a pair 20 px to the right and the overlap loses 20 px off its LEFT — the left object has not
budged, and the zone shortens rather than sliding. **Cropping** that same edge takes exactly as much
off it, for exactly the same reason: a zone is the span the two have in common, and it cannot tell a
displaced edge from a cropped one. It is the same arithmetic in every direction, so acting on the
left object changes the zone off its right instead, and cropping an object's FAR end leaves the zone
alone. Three ends to that:

- shrunk to **nothing** — the objects merely meet — the crossfade is gone and what is left is an
  ordinary join, then an ordinary gap;
- widened past what the pair can hold (one object swallowing the other, or a lane or container
  change) the fades go too, and `resolveOverlaps` takes over with its normal overwrite;
- carried PAST its neighbour, right through to the far side, the crossfade ends there as well. The
  two ids are a ROLE each and not a sort order: an object that crosses over would need its outgoing
  edge to become an incoming one, which would put a fade nobody asked for on each of their opposite
  ends;
- anywhere in between, both fades are reset to the new overlap, equal on the two sides.

The fades go **with** the zone in the first two cases, and that is the point of doing it here: an
edge engaged in a crossfade has no fade length of its own, so a crop that ended the zone and left
the old fade standing would leave a two-second fade inside an object overlapping nothing — a fade
that looks as though it had grown, the object's edge having come to meet it.

`resolveOverlaps` leaves such a zone alone — it recognises it by that same geometry, so a drop that
merely LANDS on an object, having no matching fades, still overwrites.

#### Crossfade between pictures

Two **picture** objects (video objects, `.clip` carrying a picture facet) side by side on one lane
crossfade exactly as two sounds do — same geometry, same commands, same undo — and what the zone
means is **opacity**: each half fades with the audio's own curve, so the two opacities add up to full
at every instant, `video.layers` answers two layers across the zone and `video.render_frame` composes
them. Rules a script has to expect:

- **Siblings only.** The two pictures must be neighbours of one lane inside one container (both at
  the root, or both children of one group). The pair of a group's picture and a picture of ANOTHER
  group is refused (`bad_params`): the message names both groups, and `details` carries `left_group`,
  `right_group`, `left_group_name`, `right_group_name` and `groups_are_neighbours` — crossfade the two
  GROUPS instead (a group's own fade multiplies its picture's). No switch changes that.
- **A picture against a sound is refused** (`bad_params`, reason `mixedMedia`, both orders): nothing
  can cross-fade a picture into a sound. A picture against a **group** is accepted — the group's
  fade multiplies whatever it holds. A pair already in that mixed state (a session written before
  this rule) is left as it is: neither the refusal nor any command rewrites it.
- **The incoming picture is in front**: through the whole zone the later-starting object is drawn
  over the other one (at an equal lane path the object that starts later wins; it used to be the
  outgoing one). Last layer of `video.layers` = front-most.
- **The matter is re-exposed** like a sound's: both halves read the source at the same instant at the
  seam (`source_time` is continuous), nothing is fabricated.
- **Mute** of one half leaves the other ALONE at its own opacity (0.25 a quarter of the way in, not 1):
  the silence of one side does not turn the survivor opaque. Solo and stem mute follow the sound's rules.
- **Curves** follow the sound's mirror rule: pulling a fade out onto a neighbour gives the facing
  fade the MIRROR of the shape drawn (convex ↔ concave of the same bend). `object.set_fade_curve`
  alone sets ONE side. The sum of the two opacities is 1 for straight fades; shaped ones keep each
  side's own gain, exactly like the sound.
- **At most two layers** at an instant: `video.layers` keeps the two front-most (maxLayers = 2). A
  third picture under a crossfade is not drawn there; this is the preview's cap and is not lifted.
- The **live preview** follows the hand: dragging an existing zone, or pulling a fade out onto a
  neighbour (which CREATES the crossfade), shows the pictures as they will be at the drop, the model
  untouched until the release (one write, one undo point). A fade dragged over several selected
  pictures shows them all.

Two debug-build commands (absent from Release) make the preview assertable with no mouse:
`debug.crossfade_drag` now takes `video_t` (array of instants) and answers `video_layers_preview` (the
layers the preview window would show on the last frame, before the release) and `video_layers_after`
(what `video.layers` says once released — they must agree); `debug.crossfade_spill_preview {left,
right, width, side?, t?, curve?}` answers the layers a fade pulled onto its neighbour would show
(`side` `out` anchors the zone on the right object's start, `in` on the left object's end), with
`items_writes` and `undo_pushes` at 0. `tools/scenario_video_fade_mute.py` asserts all of it.

### Markers, regions and comments

Purely visual, all of it: not one command in these families changes a sample of what is heard. A
script that has just moved a region and hears no difference has not found a bug.

A **region is a marker that has an end**. One type, one set of commands: `duration` 0 = a point,
greater than zero = a span (`is_region` says which in the answers). There is no `region.*` family,
and that is a decision rather than an omission.

They live on **rows** (`marker_lane.*`) one can show or hide, because a project passes through
several hands and each pass wants to leave its own marks without erasing the previous ones.
`marker_lane.set_visible` gives a row's pixels back while keeping everything on it — it is
`marker_lane.remove` that deletes.

A row can be **selected** (a click on its label, at the band's right edge, just before the flag
button): `marker_lane.select {lane?}` does the same for a script, and no `lane` lets go. Exclusive with
every other selection of the timeline (objects, marks, range, notes, automation points are let go of, and
the reverse), transient (not in the undo, not in the file), and released when the row is hidden, deleted
or gone with an undo. `marker_lane.list` answers `selected` (the row's id or null) at the root and `selected`
(bool) on each row. A hidden row refuses with `invalid_state`. ⌘R (`debug.rename_shortcut`, target
`marker_lane`) then puts its name in rename; ⌫ / ⌘C / ⌘V / ⌘D do nothing with a selected row.

**Two frames of reference, and this is the trap.** A marker on a ROW carries an ABSOLUTE time. A
marker carried by an OBJECT (`object.add_marker`) carries a time RELATIVE to that object's start,
exactly like an automation point and for the same reason: the object is then free to move, change
lane or have its right edge trimmed at no cost. `object.list_markers` returns both readings —
`time` (stored, in the object's frame) and `absolute_time` (the same instant on the timeline,
container nesting included) — so that no caller has to do the sum itself.

An object's markers **follow its matter** through the editing gestures, through the same five
transformations as its curves: a cut distributes them and rebases the right-hand ones on the cut
(a region straddling it is divided, both halves keeping the name), a trim of the left edge rebases
them, a reverse mirrors them, a varispeed scales them, a ripple takes out those whose passage has
gone. A marker pushed BEHIND an edge is not lost: it keeps a negative time and comes back if the
edge is reopened, which is what `audible: false` reports.

A **comment** (`comment.*`) is a free text laid over a span. It is not a sound object: it has no
engine object at all. A comment of the TIMELINE stays where it was put until somebody moves it. A comment
held by a GROUP (below) behaves like one of the group's children. Its text is markdown, inline only
(bold, italic, code, links).

Its `lane` is a **base row**, the same frame as `object.add`'s and not the visual row index, so
that opening a group above it pushes the comment down with everything else instead of leaving the
note beside somebody else's lane. `comment.list` answers with both: `lane` as stored, and
`display_lane` as it is actually drawn once every unfolded zone above it — an open group's
children, an open piano roll, the automation bands — has taken its rows.

**A comment can live INSIDE a group, recursively** (`parent`, on `comment.create` and
`comment.move`; `parent: null` in an answer = the timeline). Inside a group it changes FRAME for its
`lane` only, exactly as the group's children do: its `lane` becomes a row of the group's band (0 =
the first row under it), while its time stays ABSOLUTE, like a child's (session format 43; before,
it was relative to the group). So it follows the group when it is **moved or copied** and goes with
the group when that is deleted, but a **trim** of the group's edge leaves it where it stands, a
**cut** gives it, whole, to the side where it STARTS (`start < t` left, otherwise right; a looping
group's right half gets a shifted COPY), a **ripple** / `timesel.insert_time` inside the group slides
it like the children, and a **dissolution** brings it up to the timeline (a negative time is kept).
It is drawn even where the group's window no longer reaches it.

`comment.list` answers: `start` / `end` ABSOLUTE; `abs_start` / `abs_end` (the same, kept for
scripts); `start_in_group` (the offset from the carrying group, `null` for a timeline comment);
`parent` (the carrying group, `null` = the timeline); `lane` (the base row in its frame); and
`display_lane`, **null** when the comment is not on screen at all (its group is folded, or is
showing its automation band, so there is no row for it). `comment.create`'s `from` / `to` and
`comment.move`'s `at` are always ABSOLUTE. On `comment.move`, `parent` absent leaves the frame
alone and an explicit `null` brings the comment back onto the timeline.

**Comments in the clipboard and the selection** (Lot D). A comment is copied, cut, pasted and
duplicated with the same keys as the objects. `clipboard.copy` / `clipboard.cut` / `edit.copy` /
`edit.cut` work on a selection of comments alone and answer `comments` (how many) beside `copied`;
`clipboard.paste` answers `comment_ids` beside the objects it laid. A comment copied alone is pasted at
the cursor, on the row of the caret (the frame — timeline or an open group's band — is decided by
that row). The comments of a copied group travel INSIDE it. Comments and objects can be selected
**together** (`selection.set` for the objects, then `marker.select` with `mode: toggle` for the
comments): a mixed selection is moved, copied, grouped (⌘G brings in the selected comments of the
same frame) and deleted as one. `selection.delete {option}` is ⌫ (⌥⌫ with `option`) on such a
selection, through the key handler's own decision: objects and comments go in ONE undo step; under
the Volume, Pan or Send tool it is the tool's reset on the objects and the comments are left alone;
with `option` the objects AND the selected comments are rippled away (each span closes, like an object). It answers
`objects_before` / `objects_after` / `comments_before` / `comments_after`. A time selection takes the
comments of its zone (those that START in `[from, to)`, on a row of the zone or carried by a group
the zone captures): `timesel.copy` / `timesel.cut` answer `comments`, `timesel.delete` answers
`comments_before` / `comments_after`. `object.duplicate` without `ids` is ⌘D on that selection (comments alone, objects and comments, or a
time selection) and answers `comment_ids`. A plain click on an object lets go of the comments.

**Double click** — `selection.click {double: true}` opens or closes what the block showed last; with
`option: true` it goes to the automation band. `object.get` / `object.list` answer `content_open` and
`automation_open`. `tools/scenario_double_click_open.py`.

**Comments behave like objects** (Lot I; a comment is never in `selectedIDs`, it is a `comment_ids` list
beside `ids` in the selection payloads — `selection.get`, `selection.all`, `timesel.set {select_objects}`,
`selection.click`). One rectangular rule serves both (`FootprintRules`): the rubber band, ⇧-click extension,
↑/↓ and ⌘A take the comments the rectangle ENCLOSES, with the objects. What the hand does with the body of a
comment is the object's gesture:

- **Move** — alone, mixed with objects, ⌥ copy, snap on its two edges (comment edges are also snap targets for
  everything else), floor at 0 (the earliest of the selection holds), frame decided at the release by the row
  (`commentAnchor`); alone, dropped BETWEEN two rows it opens a row like an object. DEBUG doors:
  `debug.move_drop {comment | comments, dt, dl, alt, …}` (answers `decision: "none"` for comments alone, plus
  `comment_ids`), `debug.move_snap {comment | comments, raw_dt}` (the pure snap), and
  `debug.timesel_translate {dt, dl, alt, grab_lane, grab_time}` (a ZONE carried by the hand: a zone that holds
  comments only is carried like any other, one that takes nothing is `invalid_state`).
- **Crop** — `comment.crop {ids, edge: "start"|"end", dt}`: every comment takes the same delta of the edge, the
  tightest (0.05 s minimum length, floor at 0 for a start) holds all; one undo; answers `dt` applied. In a mixed
  selection an object's trim/resize crops the SELECTED comments by the same delta (one undo, DEBUG door
  `debug.trim_drop {id, edge, dt}` = the release of the handle).
- **Ripple / insert time by ROWS** — `timesel.ripple_delete` / `timesel.insert_time` / `selection.delete
  {option}` slide the comments of the SELECTED rows only (a comments-only row counts as a row; a comment held
  by a group slides with that group's frame). From the ruler, every comment of the timeline moves once, with
  the markers. `selection.delete {option}` on comments ALONE ripples their span (the comments after slide
  back); a MIXED selection is rippled like an object too: the selected comments' spans are removed with the objects' (last to first, one scope), so O 0–1 s + C 2–4 s selected, X at 6 s → X at 3 s; one undo. An UNSELECTED comments-only row does
  not stop a group's window from changing at a ripple (`CommentRules.commentRowsBlockWindowChange`).
- **Not done to a comment**: the cutter does not cut it; the overlap resolution (`resolveOverlaps`) never trims
  the matter below it.
- **Window-only cut** (`object.split_at {window_only}`) COPIES the comments: both halves hold all of them, the
  right half under fresh ids; `group.heal` brings the original back (same id, text of the half that shows it).
  `comment.list` answers `masked: true` for a comment with no part inside its group's window — it is dimmed
  (veil) like a child outside the window; both stay grabbable while `LaneClip.veilIsInert` is false.

**Colour is INHERITED until it is asked for**, and `color_index: null` in an answer says so —
null is not "no colour", it is "the one I take from what carries me": its ROW for a mark of the
band (`marker_lane.set_color` therefore recolours a whole layer at once), and WHITE for a comment
and for a mark carried by an object. White is the point, for a comment: it is not in the object
palette, so a note never reads as one more object laid on the lane. To go back to inheriting, send
`marker.set_color` / `object.set_marker_color` / `comment.set_color` **with no `color_index`** —
absent and null are one thing here.

`marker.set_lane` moves a mark to another row **keeping its identity**: the same id, hence the same
handle for a script holding it, and the same time — a row is a layer of reading, not a place on the
timeline.

`marker.move` carries both bounds: `at` alone moves a mark, `at` + `duration` **crops** a region,
which is also the hand's gesture since 16 September (its two ends pull, the far one anchoring, the
same vocabulary a clip and a comment speak). It answers with the mark's real `at` and `duration`
after the move. With `snap: true` both bounds go through the timeline's own snap, and the mark is
left **out of its own targets** — the door the band's drag uses, and the reason the flag exists:
the drag writes into the model on every frame, so a mark left in its own list would be its own
magnet and would refuse to move at all.

`object.move_marker` is the same gesture for a mark an OBJECT carries, and it takes both readings:
`at` for the instant a hand would point at, `rel` for the object's own frame — it is stored relative
either way. `snap` behaves exactly as `marker.move`'s, the mark left out of its own targets. A
negative `rel` is legal and is NOT clamped here: that is a mark pushed behind an edge, kept and not
drawn. The HAND's drag clamps to the object's window instead, because a mark that vanished under
the hand moving it would have no way back but ⌘Z.

**Several marks can be selected at once** — markers and regions of the band, markers carried by
objects, comments — and the three commands below speak exactly what the hand's clicks do (they call
`handleMarkBandClick` and `removeAnnotations`, the code of the click and of ⌫):

- `marker.select {items, mode}` — `items` are `{lane, marker}` (band), `{object, marker}` (carried
  by an object) or `{comment}`. `mode: replace` (default): the first item is a plain click — the
  selection becomes it alone, and for a mark of the band the **cursor goes to its start** — and
  the others are ⌘-clicks; an empty list is a click on nothing and lets go of everything.
  `toggle`: each item is a ⌘-click (in or out, the cursor left alone). `extend`: each item is a
  ⇧-click — the marks of the band between the **anchor** (the last plain or ⌘ clicked mark) and
  the item, in time (a region counts when it overlaps the span) AND in rows, replace the
  selection; the anchor holds still, so a second ⇧-click aimed back inside shortens it. With no
  usable anchor it just adds the mark. An unknown mark is refused (`not_found`).
- `marker.selection` — the marks selected, in the order they were picked (`kind` =
  `lane_marker` / `object_marker` / `comment`, plus their ids — the shape `marker.select` takes
  back), the `anchor` and the `cursor`.
- `marker.remove_selected` — deletes them all: **one undo step**, whatever their kinds.

The selection is **exclusive with the objects'** (`selection.get` answers empty while marks are
selected, and selecting an object lets go of the marks) and is **pruned** when its targets go —
an undo, a cut that moved a mark onto another half, a deleted row or group, a new project. The
hand's drag of a group (in time only, one undo) and the right-click menu are not reachable from
here.

`tools/scenario_markers.py` asserts all of the above against a running instance;
`tools/scenario_group_comments.py` asserts the comments held by a group, the mixed selection and
the comments in the clipboard (written for Lot D, to be run on a Mac).

### An infinite bus changes row

`object.toggle_infinite` clicks the synoptic's box, the one door of the interface: within a selection that can
all be infinite it answers for the whole of it, and a mixed one becomes all infinite.
`object.set_infinite` turns an aux's or a group's infinite on or off — top level only, a child of a
group is refused (`invalid_state`) rather than answered with the interface's alert, an alert being a
window. Turning it on gives the bus a row of ITS OWN, inserted just below, so the lane in the answer
is not always the one it set off from. `object.get` reports the state as `infinite`.

An infinite bus has neither a start nor an end: its band takes the whole width of its row, so the
only thing a move can mean for it is a change of ROW. `object.move` with a `lane` is that move, and
it answers by the band's own rule rather than writing the lane as given:

- an **empty** row takes it;
- an occupied row **refuses** it (`invalid_state`, `details.reason = "infiniteRow"`), even when what it holds
  is another infinite bus, and nothing moves at all.

The other way round, the row of an infinite bus takes nothing else: a drop, a paste, an import, a creation or an
`object.add` / `object.move` that would put a finite object there is refused whole, with the same reason. Only a COPY
of an infinite bus asks for nothing: it gets a row of its own, just below.

Asking for the row it already sits on is a no-op and answers its current lane. A `start` sent
ALONGSIDE a `lane` is left alone — a band has nowhere to start — while a `start` on its own still
writes the stored window, which is the one a bus goes back to when its infinite is turned off. The
same rule is what the hand's vertical drag on the band obeys, and it is one definition, not two.

### The snap belongs to the project

`project.set_snap` turns it on or off, and it is **saved with the file**: a session built off the
grid reopens off the grid, without anyone having to turn the snap off again on every open. A file
with no `snapEnabled` key — anything written before format 13 — opens WITH the snap, which is also
where the app and a fresh project start. Read it back from `project.get_state`, field `snapEnabled`.

**The time lock** (`project.set_time_lock {locked}`, the toolbar's padlock) is its neighbour: locked,
a MOVE changes rows only — the drag, a carried time selection, `debug.move_drop` /
`debug.timesel_translate` keep every start (entering / leaving a group and ⌥ copies included), and
`object.move` with a different `start` answers `invalid_state`. Trims, fades, cuts, insert / delete
time and paste are untouched. Saved with the file as `timeLocked` (written only when on); a fresh
project and a file without the key are unlocked.

What the snap LANDS ON, besides the grid: the two edges of every top-level object, and the **marks**
— a marker's instant, a region's two bounds, and the marks an object carries, converted into edit
time. A mark names an instant in the piece; an edge one has to eyeball onto it is a mark doing half
its job. Only VISIBLE rows count (a hidden row keeps its content but has stopped saying anything),
and a mark pushed behind an edge by a trim does not count either — it is not drawn, so it must not
pull. The tolerance is 8 px, so it follows the zoom.

`object.move` and `marker.move` take a `snap` flag, **false** by default: the API positions exactly
unless asked otherwise. A mark asking for the snap excludes ITSELF from the targets — see
`marker.move` above.

**A file dropped on the timeline** (the Finder's or the library's) snaps its START through ONE door,
`EditViewModel.fileDropStart(atTime:)` — the ghost under the cursor and the release both call it. ⌘
inverts the snap during the hover as well as at the release: the modifiers are read off the keyboard
(`FileDropModifiers.fileDropSnapOn`, asserted alone by `tools/test_file_drop_modifiers.swift`) because a
drag session starves the app's key monitor. `debug.file_drop` (DEBUG) takes an optional `snap` (bool):
the `start` is then snapped through that same door, the project's snap forced to the value and ⌘
neutralised (`start` 1.23 s, `snap: true` → the grid; `snap: false` → 1.23). Absent: `start` is taken as is.
A MIDI file among the `paths` (spec M-MID-24) becomes a clip or a group; when its tempo is not the project's, the
drop's question is answered by `tempo`: `project` or `file` (`tools/scenario_midi_file_drop.py`).

It does NOT decide any VALUE, and that is a rule and not an exception for the pan. The snap is the
GRID's, hence TIME's: it says where a thing is PLACED — an object, a mark, an automation point. What
a thing is WORTH answers to a DETENT of its own, which is **unconditional**: the pan's tenth, the
whole dB of a volume, of a send level and of an automation curve laid on either. A detent is there
to lower the precision, which is wanted whether or not one is working on the grid, and ⌘ does not
lift it — a modifier that leaves 13 % or -3.4 dB behind in the file is the intermediate value under
another name. Until 19 September 2026 the automation band's VERTICAL axis was wired to
`project.set_snap` along with its horizontal one: turning the snap off to place a point freely also
took the dB off their round figures. It no longer is.

The detent lives at the HAND's doors, and the machine's write what they are given: `object.set_pan`,
`object.set_send_level`, and what a curve pushes to the engine. A plugin parameter has no detent at
all — its 0…1 is normalised, so there is no unit to round to. The one exception is
**`object.set_gain`**, whose resolution lives in the model rather than at the door and therefore
applies to a script too. **Since 22 October 2026 that resolution is a TENTH of a dB, not a whole dB**:
⇧ is the fine adjustment of every value, and a fine step (the Volume tool's ⇧↑ / ⇧↓ is half a dB, a
⇧-held drag or wheel a tenth of the travel) would have been rounded away otherwise. `updateVolume`
rounds to the tenth, so `object.set_gain {db: -2.5}` reads back -2.5 (it read -2 before); the BARE
hand gestures still land on whole dB (the timeline drag snaps its travel, the boxes snap to their
step), so a file only holds a tenth when the fine adjustment put it there. The session stores the
Float as is: no format change, and a file written with whole dB reads the same.

### The tempo and the grid mode, from a script

`project.set_tempo` (`bpm`) is the transport's BPM field: clamped to [20, 300], rounded the way the field rounds it,
**one undo step** (none when the value does not change). It answers `{tempo, previous, changed, grid_mode}`.
`project.set_grid_mode` (`mode`: `time` or `bpm`, case-insensitive) is the project's grid switch — saved with the file
(`project.get_state`, field `gridMode`, written `Time` / `BPM`), no undo step, as the interface's switch has none.
The pair is what a scenario needs to drive a tempo remap: in **`bpm`** mode a tempo change stretches the positions by
old/new, in **`time`** mode nothing moves in seconds and only the musical (MIDI) content follows.

`project.set_time_signature` (`numerator`, `denominator`) sets the first marker of signature, one undo step. A bar lasts what the fraction says
(spec M-TMP-04): 6/8 is three crotchets and its beats are quavers, in the grid, the ruler and the `bar:beat:tick` times alike. The tempo
stays in crotchets. `tools/scenario_time_signature.py`.

`project.tempo_map` (`times`?) reads the project's tempo map: `points` ({`at`, `bpm`}) and `signatures` ({`at`, `numerator`,
`denominator`}), `at` in CROTCHETS from the project's start, `varies`, and for each instant of `times` (seconds) its `crotchet`, `bpm`
and `bar` (`bar:beat:tick`). `project.set_tempo_map` (`points`?, `signatures`?, `continuing`?) replaces either list, or both: one undo
step (`continuing: true` = the next value of the same gesture, no new step). Between two points the tempo goes in a straight line in
TIME; two points at one place are a jump. Grid in bars, everything keeps its musical place; grid in seconds, nothing moves and the
notes are counted again; a signature moves nothing. While the tempo varies `project.set_tempo` answers `invalid_state`.
`project.set_tempo_passage` (`from`, `to`, in crotchets, `bpm`?, `numerator`? with `denominator`?, `group`?) gives a passage a
tempo, a signature, or both; what held before resumes at its end. Debug builds only as gestures: `debug.tempo_drag` (`from`, `to` as
[crotchet, bpm], `pick`?, `steps`?, `fine`?, `snap`?, `group`?) is a drag on the « Tempo » band, `debug.tempo_band` (`show`?, `pick`?,
`signature`?, `zone`?, `act`? = delete, copy, cut, paste, or `mark` and `carry` with `at` and `snap`, and `sign` with `choice`) its selection, keyboard and markers of signature;
it answers the rows drawn with a group's own bars (`grid_rows`). Test: `tools/scenario_tempo_map.py`.

`group.tempo` (`id`, `times`?) reads the map the content of a group follows, with `own` and `origin` (the instant of its bar 1).
`group.set_own_tempo` (`id`, `on`) gives it one, a copy of the map it followed told from its start (nothing moves), or takes it away
(grid in bars: its content is laid by the map above; in seconds: nothing moves). `group.set_tempo_map` (`id`, `points`?,
`signatures`?, `continuing`?) sets it: the content follows, the start stays. `invalid_state` on an infinite group, an open
consolidated object, or a group with no tempo of its own. Test: `tools/scenario_group_tempo.py`.
`debug.snap_time` (`time`, `zoom`, `object`? or `lane`?) says where the grid of a place brings an instant.

What a tempo change does to an object's LOOP bounds (`object.get`: `loop_start` / `loop_end`, seconds local to the object):
a looping **group** in `bpm` mode and a **MIDI clip** in both modes have them multiplied by the same ratio as their
duration (the bounds name a place in musical content; without it the period handed to the engine stayed the old one on a
stretched content). A looping **audio** clip keeps its bounds (the loop reads seconds of the file). Undo restores them.

### An object's loop: the edits that change its window

An audio clip can loop, be reversed and carry a speed curve at once, in whatever order the three are set. `source_offset`
may then be NEGATIVE on a looping reversed clip (its window is longer than what precedes the place it enters the file at).

- `object.set_reversed` on a looping **audio clip** turns each lap round in its own place: edges, laps, curves and
  markers do not move. Without a loop the whole window is mirrored, its curves and markers with it.
- `object.set_source_offset` on a looping **audio clip** slides the pattern inside the file, its bounds with it.
- `debug.synoptic_side {id, side?}` -> `{side}`: the side of an object's synoptic, `image` or `sound` (I-PLG-06); `side` puts it
  there, as a click on the switch. Refused for an object that has only one side. Asserted by `tools/scenario_synoptic_side.py`.
- `debug.waveform_reading {id, times, trim?, resize?}` = what the DRAWING of an audio clip reads: `file` (the second of the
  file shown at each of `times`, local seconds) and `laps` (where a lap starts). With `trim` / `resize` (seconds), what is
  shown while the hand holds an edge that far, before the release. Changes nothing.

- `object.set_loop {enabled: false}` on a looping **audio clip** crops it onto its matter: `duration` becomes
  `min(duration, (file_duration - source_offset) / speed)` (what is left of the file from its entry, whatever the direction and the curve) — the left edge and the offset stay where they are, what lay
  beyond the end of the file (the loop was filling it) goes, the fades are recalled as the right-edge crop recalls them.
  The same undo step as the toggle. A group and a MIDI clip keep their window.
- `object.trim` (and the mouse's left-edge trim) on a looping **group** crops INTO the loop, as it does for a clip: the
  pattern does not slide, it keeps its place in time and cycles go (or come, when the edge goes out past the grid's
  origin). The group's children and its bounds are laid on the repeat that starts at or before the new edge (the bounds
  come out ≤ 0, as the right half of a cut), so going out and back is the identity. Children can end up before the
  group's start, and before 0 when an edge is pulled out near the head — the usual negative-time convention.
- The IN / OUT **markers** are drawn, grabbed and previewed on the first cycle that starts at or after the left edge
  (stored IN + k·P, k minimal): after a left trim the stored IN sits before the edge (`loop_start` ≤ 0, still what
  `object.get` answers) and the marker is one period on. Dragging it moves the stored bound by the same amount.
  Nothing stored or sent to the engine changes. `view.state.hover` reports the zone `loopIn` / `loopOut` over the shown marker.

### The pan clicks onto the tenths, always

`object.adjust_pan` moves the pan BY a delta — the path every hand gesture takes (the Pan tool, the
inspector's box, the ±0.1 arrows, the wheel) — and each held object's result lands on the nearest
TENTH, however many are held. The detent is **unconditional**: it answers neither to `project.set_snap`
nor to ⌘, because the values between the tenths are not wanted at all. **One exception since
22 October 2026: ⇧ is the fine adjustment of every value**, the pan's included — `fine: true` lifts the detent
down to the hundredth (the Pan tool's ⇧↑ / ⇧↓ step is 0.01, a ⇧-held drag or wheel is a tenth of the travel).
What this is NOT is the
quantum that used to live in the model and cancelled a multiple drag outright: that one compounded,
rounding each ~0.0125 delta back onto the tenth it came from until nothing moved at all. Here the
gesture works from ANCHORS and hands over its TOTAL travel, so the rounding lands on the result and
never feeds the next frame — a slow drag simply waits until the total crosses the half-step.
Accepted cost: an object whose pan was not on a tenth is brought onto one, so the spread between
objects can shift by up to half a step.

`object.set_pan` is the other door, and it stays EXACT: it sets an absolute value, writes it as
given, and never quantises — a script asking for 0.37 gets 0.37, as does a pan automation curve. The
detent belongs to the hand.

### An automated send does not answer the hand

The same split, one family along. As soon as a send's level carries an automation point, the CURVE
is what is heard and the static value is no longer — that is the whole automation doctrine, no
offset and no composition. So a hand that went on lowering that send would be turning a knob that
changes nothing, which is the one thing an interface must never offer.

`send.list` says so, per send: **`automated`** beside `level_db`, `enabled` and `routed`.

`send.adjust_level` is the HAND's door — relative, over the current selection (or the `ids` given),
the path the Send tool's knob, the wheel and the inspector's box all take. It leaves an automated
send alone and names it: the answer carries `moved` and `locked` side by side, so a script can tell
"out of scope" from "held by a curve".

`send.set_level` is the machine's door and stays EXACT, under a curve as anywhere else: it writes
the static value as given — which is also how an automation lays its own starting point down.

The on/off SWITCH is deliberately outside all this. Cutting a send is an explicit intention of
silence and keeps the last word over any curve, so `send.enable` answers under automation exactly
as it does without.

### Automation curves (`automation.*`)

The first doors onto an object's curves: before them nothing headless could lay a point. A
parameter (`param`) is `"volume"`, `"pan"`, `"send:<aux uuid>"`, `"plugin:<plugin uuid>:<paramID>"`,
or the session file's own object form. Points are addressed by their STORAGE index (the band's own
addressing), `t` in seconds RELATIVE to the object's start, `c` the curvature of the segment the
point STARTS (−1…1, 0 = straight).

| Command | What it does |
|---|---|
| `automation.list` | `id` → `lanes: [{param, points: [{index, t, v, c}]}]`, storage order |
| `automation.set_points` | `id`, `param`, `points: [{t, v, c?}]` → replaces that curve (an empty list removes it). Values clamped to the parameter's range, `c` to −1…1. Drops the point selection. One undo step (bus) |
| `automation.select_points` | `id`, `param`, `indices` → the POINT selection (what clicks in a band pick); drops the time selection. No undo |
| `automation.straighten` | `id`, `param`, `index?` → c = 0 on that segment's left point (no `index`: every segment of the curve); or `selection: true` → every segment whose TWO ends are selected, on every object. What ⌥ + double click on a segment does. ONE undo point, none when nothing was bent. Answers `straightened` (how many were bent) and `segments` (how many were named) |
| `automation.drag_point` | `id`, `param`, `index`, `t`, `v?`, `new_gesture` (default true: opens the gesture and its undo point), `end` (default false: closes it) → one frame of the hand dragging a point, through the hand's door (a speed point held at the end of the sound, every frame re-derived from the gesture's first); no snap |
| `automation.wheel_curvature` | `id`, `param`, `index`, `steps` (notches, + = the curve rises), `new_gesture` (default true: opens an undo point, as a pause in the wheel does) → the ⌥-wheel over a segment, through its straight-line detent |
| `automation.open` | `id`, `open?` (absent = toggle) → unfolds or folds the object's automation band (for a group, without folding its children). Pure UI state, no undo |
| `automation.rows` | → `rows` (every row on screen, display order: `object`, `param`, `lane` = the DISPLAY lane `timesel.set` speaks in, `origin`, `span_start` / `span_end` = the window the row exists over, `null` for an infinite bus, `infinite`), `covered` (the rows the time selection reaches — by lane AND by time: two objects on one lane are told apart by their window, a zone touching a window at one instant does not reach it), `caret` (the row a plain click in a band laid the caret on: the band whose window holds the cursor), `selected_points` |

**The straight-line detent.** The ⌥-wheel counts it in NOTCHES: the notch that reaches or crosses
straight lands EXACTLY on it, the next one in the same direction is held there, the one after leaves
by one notch — whatever phase the knob started on. The state is carried from call to call for as long
as the curve is the one the wheel last laid on that segment; `new_gesture` opens an undo point, not a
new detent. The ⌥-DRAG has the same detent in hand travel (about 12 px held when crossing, 6 px to
leave straight); it is not reachable from the API.

**The edit shortcuts.** `edit.copy` / `edit.cut` / `edit.paste` are ⌘C / ⌘X / ⌘V through the same door as the
keyboard and the Edit menu (`performCopyShortcut` …): whichever surface holds the keyboard takes the key, and
`branch` says which one did — `sends` | `plugins` | `automation` | `automation_caret` | `midi_notes` | `time_selection` |
`objects` | `none` (the `objects` branch takes a selection of comments alone too). `automation_caret` is ⌘V after a plain click in a band (a caret on the row, nothing traced) with a
passage of automation copied: it lays the passage at the cursor (snapped like a paste), on the row whose window
holds the cursor, instead of pasting the OBJECT clipboard. A zone over a band's lane but outside its object's
window still belongs to the band for ⌫ / ⌘C / ⌘X (it must not fall through to the objects), it just reaches no row.
One undo point per paste.

**Send cards (signal view) and the Send tool.** The cards of an object's sends are selected like the plugin cards
(`send.select`), and then hold the keyboard: ⌫ deletes them (`removeSelectedSends`, ONE undo step, then the keyboard
goes back), ⌘C copies them (`branch: sends`), ⌘V pastes onto the selected objects; ⌘X and ⌘D are dead keys there.
The sends are also pasted from the TIMELINE when they are the last thing copied (every other copy ends that: the
`clipboard_live` of `send.selection`) and objects are selected, the Send tool apart. In the timeline's Send tool, a
double click on a knob column sets the send to -∞ (`sendResetDb`, the signal view's reset too), like the drag it acts on
the selected objects that send to that aux, a send under a curve is left alone, and the pair leaves ONE undo point;
⌫ with that tool sets EVERY send of the selected objects to -∞ (one undo step) instead of deleting the objects.

**Notes in the piano roll (⌘X / ⌘C / ⌘V on notes).** The notes have their own clipboard, apart from the objects':
the context decides which one ⌘V reads. `midi_notes` is the branch when notes are selected, **or when a piano roll
holds the keyboard** (a click on its background, or a ⌘X that emptied the selection) and notes were copied; the
notes then land in THAT piano roll's clip — not in the clip they came from — at the cursor (the caret, snapped like
a note drawn), pitches and rhythm kept. The copies become the note selection, **the caret goes to the end of the
pasted block** (as an objects' paste does, so a second ⌘V chains onto the first), and a non-looping clip whose end
the notes run past is **lengthened** to the end of the last note (a note past the end would be mute) — all in the
ONE undo point. A click in the timeline (or `caret.set`) leaves the piano-roll context AND lets go of the notes
selected: ⌘V pastes objects again. With the piano roll closed, folded away (its group folded) or under the
automation band, there is no piano-roll context.

`midi.piano_roll` (`id`, `open`, optional `place` clip | dock | window) opens or closes a MIDI clip's piano roll (view
state, no undo; opening another one or closing lets go of the notes selected). `dock` is the zone at the bottom of the
timeline, shared with the MIDI mapping list: opening one closes the other. `window` answers `invalid_state` under
`--headless`. It answers `place`, `null` when closed. Without `place`, one already open stays where it is. `midi.select_notes` (`id`, `note_ids`) is a click on notes: it REPLACES the note selection
(`[]` = none), selects the clip and, when its piano roll is open, makes it the piano-roll context. `midi.focus`
(`id`, optional `time`) is a click on the BACKGROUND of the open piano roll: notes let go of, the clip selected and
in context, the time selection dropped, and with `time` the cursor goes there; `invalid_state` when the piano roll is
not open on screen. The three answer like `selection.get`, which now carries **`selected_note_ids`** (sorted) and
**`focused_midi_clip`** (the clip whose open piano roll holds the keyboard, or `null`). In a headless session
`edit.paste` on the `midi_notes` branch moves the cursor itself (no window drains the request).

`midi.stretch_notes` (`id`, `note_ids`, `edge` left | right, `to` in beats) pulls an edge of the frame round two notes
or more: starts and lengths follow in proportion, the other edge stands still, the left one stops at the clip's start.
One undo; answers `notes` and `factor`.

`midi.set_mpe` (`id`, `enabled`) is a clip's MPE box: on, each note plays on a channel of its own with its curves; off, the
curves are kept, silent. `midi.set_note_curve` (`id`, `note_id`, `kind`, `points`) replaces one of them: `bend` in semitones
(-48…48), `pressure` and `timbre` 0…1, points `[beat, value, curvature?]` from the start of the NOTE; empty = none. One undo
each. `midi.list_notes` answers `mpe` and, on each note, the curves it has. Scenario: `tools/scenario_mpe.py`.

**The reference** (M-MID-39 to 44). `midi.set_tuning_role {id, role}`: an MPE clip is `reference` (it dictates the heights), `follows` (each of
its notes takes the height of the chord the reference plays where it starts) or `free`. Nothing is written: `midi.list_notes` answers
`tuning_role` and, in a clip that follows, each note's `tuning_lift` (semitones added to its bend) and `tuning_detached`.
`midi.set_notes_following {following, note_ids?}` detaches notes (they keep their height) or puts them back; `midi.freeze_tuning {id}`
writes the heights and frees the clip. `midi.pitch_grid {mode: "reference"}` draws the chords. Tested by
`tools/scenario_reference_tuning.py`, the rules alone by `tools/test_reference_tuning.swift`.

**« Tune… »** (M-MID-45). An extension whose manifest says `"tuner": true` computes the heights of the reference.
`extension.tune {id}` launches it on a clip that is the reference, as the menu does; it reads `midi.reference_notes` (the notes of all
the reference's clips along the timeline, a loop's at each turn) and lays `midi.tune_notes {id, heights: {note_id: semitones}, panel_id?}`:
where each note starts, its curve keeping its shape. With `panel_id`, one undo for all the panel lays; unless it is validated,
everything goes back (cancelled, closed, program dead, other tab). `selection.get` gives the picked notes in `selected_note_ids`. Tested by
`tools/scenario_tune_reference.py`, the calculation alone by `tools/scripts/just-intervals/test_tune.py`.

`midi.select_curve_points` (`id`, `kind`, optional `points` `[[note_id, index], …]`) shows that curve in the open piano roll and
selects points of it (all, without `points`): `edit.copy`, `edit.cut` and `edit.paste` act on them, a paste going to the notes
selected. `invalid_state` when MPE is off or the piano roll closed.

A take (`rec.stop`) and a MIDI file recognised as MPE (`Shared/MpeDecoder.swift`, spec M-MID-35 to 37) give a clip with `mpe` on,
each note with its curves. `midi.virtual.send` with a `channel` per event plays such a controller.

### Control mapping (`mapping.*`)

A **mapping** ties a control (a MIDI CC, a MIDI note, a key of the computer keyboard) to a FIXED target of the project:
a parameter of an object (`volume`, `pan`, a send, a plugin parameter), a parameter of a plugin of a bus (the Main
included), a switch (`mute`), or an action of the transport / the navigation. The target is an id, not a place: a mapping
follows neither a copy (`object.duplicate`) nor a paste across projects, and a target that has gone is an ORPHAN — the
mapping stays in the file, inert, and works again if the target comes back (an undo of the delete). Design:
`docs/plan_midi_mapping.md`. **Increments 1, 2, 3, 7 and 8**: the list, its CRUD and its place in the project file (1), LISTENING to MIDI —
the consumption filter, the event bus and its tail (2, engine patch `0052`) — and APPLYING it: the router, the activity under
the head, the takeover, the buttons, the actions and the undo (3, see « Applying a controller » below) — and the **Expert** settings (7: invert, min / max, the three modes, « send back »; see « Expert » below) — and the USER's KEYS (8: a key of the computer keyboard as a controller, the catalogue of what the app already uses; see « The user's keys » below).

Making, changing or removing a mapping is ONE undo point (a bound swept by hand is one gesture), marks the project modified,
and ⌘Z of anything else leaves the mappings alone, except what a CUT did to them (« What a cut does to the mappings » below); they are saved in the project (**session format 40**, key `controlMappings`, absent when there is none, so a
format 39 file opens with none). Defaults are not written: a mapping that is a CC on a volume is `id` + `source` + `target`.

Two spellings, on purpose. A **source** is spelled as the session file spells it, so what `mapping.list` returns can be
handed back to `mapping.add`: `{type: "midiCC", device: {id, name?}, channel: 1…16, number: 0…127}`,
`{type: "midiNote", device, channel, note}`, `{type: "key", keyCode, modifiers?: ["alt","cmd","ctrl","shift"], display?}`
(`keyCode` is the PHYSICAL key; `display` is a label for the human and plays no part in what the mapping is). A **target** is
spelled the way the rest of this API spells things: `{type: "param", object_id, param}` with `param` as in `automation.*`
(`"volume"`, `"pan"`, `"send:<aux uuid>"`, `"plugin:<plugin uuid>:<paramID>"`), `{type: "stemPlugin", stem_id, plugin_key,
param_id}` (`stem_id: "main"` is the Main bus), `{type: "objectSwitch", object_id, kind: "mute"|"solo"}` (a solo is a state of listening: no undo point, the project is not modified),
`{type: "action", action}`. The actions are `transport.playStop`, `.play`, `.stop`, `.pause`, `.record`, `.loop`,
`.toStart`, and `nav.nextMarker`, `.prevMarker`, `.zoomIn`, `.zoomOut`, `.scrollLeft`, `.scrollRight`. An action id the build does not
know is refused by `add`, but one read from a file is KEPT verbatim and inert (`target.known: false`), so a file from a later
build loses nothing here.

| Command | What it does |
|---|---|
| `mapping.list` | `source?` (`midi` / `key` / `all`), `active_only?` (only the mappings whose target is active at the head), `t?` (read the activity at this instant) → `mappings`, `count`, `total`, in the order they were made. Each: `id`, `source`, `target`, `mode`, `effective_mode`, `takeover`, `invert`, `min`, `max` (the FILE's, `null` = the target's default), `range` (`{min, max}` really used, in the target's units; `null` for a switch or an action), `display` (the same travel as the window's Expert columns show it — `{min, max, invert}` with `min ≤ max`, a stored `min > max` read as a ticked `invert`; `null` for a switch or an action), `modes` (the modes the window offers this pair, in order: `continuous` only for a CC on a parameter, nothing for an action), `feedback`, `target_found` (a MODEL question: the object, the bus, the plugin are in the project), `active_now`, `device_present` (the device is plugged in; a key always is), `source_label` / `target_label` (what the window shows), `conflict` (`{kind: app \| system \| reserved, label, shortcut_id}` for a key mapping whose key the app, the system or the Computer Keyboard has taken — inert, `active_now` false; `null` otherwise) |
| `mapping.add` | `source`, `target`, `mode?`, `takeover?`, `invert?`, `min?`, `max?`, `feedback?` → `mapping`, `count`. The target must exist (`not_found`). Refused (`bad_params`): `continuous` for anything but a CC on a parameter; an end for a target with no travel; an unknown source type or action. A **key** the app, its menu or the system already uses is refused (`invalid_state`, `details.taken_by` = `{id, label, kind}`), and so is a bare letter of the Computer Keyboard input (`details.reserved`) — see « The user's keys » |
| `mapping.update` | `id` + any of the fields of `add` (`min` / `max` `null` = back to the default) → `mapping`. A source or target change that leaves a `continuous` mapping on a pair that cannot be continuous, with no `mode` given, makes it `toggle`. Same refusals as `add` (the taken-key refusal only when `source` is given: a mapping loaded on a taken key can still have its mode or its ends edited); `not_found` for an unknown `id`. An edit of `min` / `max` moves the target AT ONCE to where the controller stands on the new travel (one undo point per gesture); nothing moves for a controller whose position is not known yet, a target that is not active under the head, a button, or during a render |
| `mapping.remove` | `id` → `removed`, `count`; `not_found` for an unknown `id` |
| `mapping.midi_filter` | `learning?` (bool), `reset_counters?` (bool) → the state of the engine's MIDI filter: `installed`, `learning`, `devices` (`[{id, cc, notes}]`: how many CC and note sources are mapped per device id — what the engine was last told), `held_notes` (`[{id, held}]`: note-ons let through whose note-off has not come), counters `consumed`, `passed`, `ignored`, `dropped`, `coalesced`, `delivered`, `queued`, and `bus_published`, `bus_subscribers`. `learning` is the consume-everything switch (session-only, never saved; a project load drops it) — the learning commands of a later increment will own it |
| `mapping.events.tail` | `n?` (default 50, max 512), `clear?` → `events` (oldest first; each `{source, payload, raw, origin, timestamp, age_ms, outcomes}`, `payload` = `{type: "value", value 0…1}` for a CC, `{type: "press", velocity}` / `{type: "release"}` for a note or a key; `origin` `"midi"`, `"inject"` or `"key"` (a user key, increment 8); **`outcomes`** (increment 3) = what the router made of the event, one entry per mapping that DID something or was refused: `{mapping_id, kind: "write"\|"action", ran, reason, value, action}`; `reason` is why it did not run — `"unchanged"` (the target already had that value), `"target_not_found"`, `"target_not_ready"` (a plugin parameter the instance does not expose yet), `"no_sound"` (a picture), `"legacy_target"`, `"mismatch"`, or, for an action, `"already_playing"`, `"no_armed_zone"`, `"no_loop_region"`, `"no_marker"`, `"no_interface"`, `"recording"`, `"loading"`; `value` = what was laid, in the target's units (dB, −1…1, 0…1 for a plugin, 1 / 0 for a switch); `outcomes` is `[]` when nothing mapped listens, the first message of a knob was absorbed, or the target is not under the head), `count`, `total` |
| `mapping.inject` | `source` + exactly one of `value` (0…1, a `midiCC`), `press` (`true` or a velocity 0…1, a `midiNote` or a `key`), `release` (`true`, same) → `published`, `total`. Publishes the event on the bus as a device would; the engine's filter is not involved (nothing is consumed). **Since increment 3 the event is ROUTED like a device's** (the mapped targets move, the tail shows the `outcomes`); its device must be one that is plugged in, like a mapping's, or it routes to nothing. A payload that does not fit the source is `bad_params` |
| `mapping.state` | `t?`, `reset?` → what each mapping is doing: `position` / `position_source` (`"cursor"` while stopped, `"playhead"` while rolling, `"paused"`, `"given"` when `t` is passed), `mappings` (in the project's order: `id`, `target_found`, `source_live` (the device is plugged in), `active_now`, `is_button`, `last_controller_value` (0…1 as sent, `null` before the first message), `synced` (its last write put the target on the controller's position, `null` before one), `engaged` (a momentary press whose release is still to come)), `count`, `router` (session counters: `events_routed`, `writes_applied`, `undo_points_opened`, `activity_builds` (O(N) walks of the tree), `activity_adopted` (the router's own writes that kept the index valid instead of costing a walk), `sources_tracked`), `keys` (increment 8: `held` (user keys taken on their press, release still to come), `presses`, `repeats_swallowed`, `releases`, `forced_releases` (a release made for a key whose keyUp was lost, or at a loss of focus), `conflicts` (key mappings in conflict with the app)). `reset: true` first forgets the router's memory (the knobs' positions, the buttons' edges, the toggles, the undo gesture) and zeroes the counters — **a test's start**: the next CC of every source is « the first » and is absorbed |
| `mapping.activity` | `t?` → which mapped targets a controller would drive at `t` (default: the head): `active` (`[{mapping_id, target}]`), `inactive` (mapping ids: the object is elsewhere, or the source is absent), `orphans` (mapping ids whose target is gone), `active_count`, `position`, `position_source` |
| `mapping.overrides` | `clear?` → the automated parameters a controller holds over right now (INC 4, plan 2.9): `overrides` (`[{object_id, param, automated, engine_bypassed}]`, in the order they were taken), `count`, `engine_count` (what the engine remembers), `raised` / `lifted` (session counters), `rendering` (a render is under way: the controllers are inert), `ignored_render` (messages heard and not obeyed during a render, session counter). `clear: true` lets go of everything, as a start of rolling does. Outside the undo |
| `mapping.debug.param_value` | `object_id`, `param` (`volume`, `pan`, `send:<aux uuid>`, `plugin:<plugin uuid>:<paramID>`) → what the ENGINE holds: `value` (in the parameter's own unit), `bypassed` (the curve's flag), `points`. A debug reading, never the model's; `not_found` when the object or its parameter is not there |
| `mapping.set_cut_policy` | `policy` (`ask` / `left` / `right` / `both` / `remove`) → `policy`. The session's answer to the question of a cut (see below). `ask` = the default; any other value answers without asking. Not saved with the project. `bad_params` for anything else |
| `mapping.cut_policy` | → `policy`, and `last` = what the last cut did (`choice`, `asked`, `cancelled`, `retargeted`, `added`, `removed`, `unresolved`) |
| `mapping.actions` | → `actions` (`[{id, needs_interface}]`: the closed catalogue; zoom and scroll need the interface and answer `no_interface` headless), `count` |
| `mapping.learn.start` | `sources?` (`midi` / `key` / `all`, default: the last choice) → the learning status (below). Enters **mapping mode**: the filter consumes EVERYTHING a device sends and what comes in is learned. `invalid_state` while a project loads |
| `mapping.learn.pick` | `target` (spelled as in `mapping.add`) or `clear: true` → the status. Designates the function the next controller will drive, as touching it in the app does. `invalid_state` outside mapping mode; `not_found` for a target that is not in the project; `bad_params` for one nothing can be mapped to (a legacy trim, the volume / pan / send / mute of a picture) |
| `mapping.learn.status` | → `active`, `source_filter`, `pending` (the target waiting, `mapping.list`'s spelling, `null` = none), `pending_label` (what the window calls it), `bound_mapping` (the mapping a controller made for it since it was designated), `last` (`{kind: created | replaced | existing, mapping_id}`), `picks`, `bindings` (session counters), `filter_learning`, `key_refusal` (`{key, kind: app \| system \| reserved, label, shortcut_id}`: the last key the learning refused, `null` = none) and `key_refusals` (counter) |
| `mapping.learn.stop` | → the status (inactive). The pending function is forgotten, the filter consumes only what is mapped again; the mappings made stay |
| `mapping.window.open` | → `mapping.window.status`. Opens (or fronts) the « MIDI mapping » list, the one the Window menu opens — at the bottom of the timeline, or in its window when it was last detached; `invalid_state` with `--headless`: no window is ever created then |
| `mapping.window.close` | → `mapping.window.status`. Closes it (which also leaves mapping mode); closing nothing is not an error |
| `mapping.window.status` | `active_only?`, `source_filter?`, `expert?` (set the window's filters and its Expert switch, no window needed) → `has_interface`, `open`, `docked` (the list belongs at the bottom of the timeline, not in its window), `active_only`, `source_filter`, `expert`, `learning`, `hint` (the sentence under the top bar), `rows` (what the list shows with those filters), `total` |
| `mapping.shortcuts` | `include_menu?` (default true) → `shortcuts`, `count`, `has_menu`, `menu_undeclared`, `reserved_computer_keyboard`, `layout`. The catalogue of the keys the app already uses (increment 8): `{id, key: {char} \| {key_code}, modifiers: {rule: exact \| any \| without \| with, modifiers?}, label, label_key, context, kind: app \| menu \| system, live}`. A letter is named by what it types WITHOUT modifiers (so it follows the layout), a digit / arrow / space / return… by its physical key code; `any` = whatever is held, `without` = every combination holding none of these, `with` = every one holding all of them. With an interface the main menu's items are read live and merged (`live: true`) and `menu_undeclared` lists those the declaration does not know; headless `has_menu` is false. `reserved_computer_keyboard` = the key codes of the notes and octaves of the Computer Keyboard input (taken bare only). Outside the undo |
| `mapping.key` | `key_code` (PHYSICAL), `modifiers?` (alt, cmd, ctrl, shift), `down?` (default true), `repeat?` (an auto-repeat of a key down) → `display`, `decision` (`app` \| `system` \| `reserved` \| `user` \| `none`), `taken_by`, `outcome`, `consumed`, `mapping_ids?`, `held`. Presses or releases ONE key the way the key monitor serves the user's keys: the same pure router (`UserKeyRouter`) and table of held keys, headless. `outcome`: `learn_accepted` / `learn_refused` / `learn_cancel` (mapping mode was waiting for a key), `user` (a mapping took the press and published it on the bus), `repeat` (the auto-repeat of a held key, swallowed), `released` / `no_hold` (a key up), `app` / `system` / `reserved` (the key is NOT the user's — the app's own shortcut is not run from here), `passed` (nobody's). NOT covered: the monitor's early exits (text field, value box, plugin window) and the app's own shortcuts — `input.key` in UI mode is that test. Outside the undo (what a mapping writes lays its own point) |

**Listening to MIDI (increment 2).** The engine carries a filter in front of every incoming MIDI message (engine patch `0052`, in
`MidiInputDevice::handleIncomingMidiMessage`): a message whose SOURCE is mapped — device, channel, CC or note — is CONSUMED, whether
or not its target is active at that moment (the filter knows sources, never the activity), so it reaches no instrument, no recording
and no « All MIDI Ins ». It arrives instead on the main thread as a normalised `ControlEvent` on the bus (`mapping.events.tail` shows
it, `origin: "midi"`). While `learning` is on, EVERY message of a device is consumed (notes and CCs are queued as events; the other
kinds are eaten silently). Never looked at (`ignored`): « All MIDI Ins » (a mirror) and the computer keyboard. Rules worth knowing:
- **no stuck notes** — a note-on that was let through (unmapped) leaves a bit behind; its note-off passes too, even if a mapping took
  the note, or learning started, meanwhile (`held_notes`). The reverse — a consumed note-on whose mapping is gone before its note-off —
  lets the note-off pass, which an instrument ignores;
- the queue between the MIDI thread and the main thread is bounded (4096): a consumed message that finds it full is lost and counted in
  `dropped`; at the drain, CCs of one source are coalesced (only the last of a run stays, except values 0 and 127, which a button
  sends);
- the snapshot of mapped sources is recompiled at every change of the mappings, of the device list and of the project (a project
  LOADING consumes nothing; a tab switch goes through that); a mapping names its device by id and falls back on its name (as a
  recording zone does); a device that is not there leaves the mapping inert;
- `midi.virtual.send` takes the real road: its messages pass the same filter, and a consumed one is not mirrored to « All MIDI Ins ».
  Counters can be read before and after, `reset_counters` zeroes them.

**Applying a controller (increment 3).** An event goes: engine filter (MIDI thread) → queue → main → bus → **router** → targets. All on the
main thread, through the same setters as the interface (`updateVolume`, `updatePan`, `setSendLevel`, `setMute`, `setPluginParam`):
no graph rebuild on a knob move, nothing the UI does not already do.
- **Active = under the head.** An object is driven only while the head is in its window, SEEN FROM THE ROOT — through the windows of
  every group above it and through the fold of every LOOPING group (« active on every lap », as the video's own fold). The head is the
  playhead while rolling, the pause point while paused, the caret (`cursor`) when stopped. An infinite bus or aux, a plugin of a stem
  or of the Main, and an action are always active. A **muted object stays active** (that is what lets a controller un-mute it). Several
  active targets on one source move together; one CC can carry several mappings.
- **A mapping on a device that is not plugged in is inert** (`source_live: false`); a controller is told apart by its LIVE device id, so a
  device whose id changed is found again by name, as for the recording zones.
- **Takeover**, per mapping: `jump` lays the knob's value at once; `scaled` (the default, Ableton's *Value Scaling*) brings the target
  across in proportion — going up `p' = p + (c1 − c0)(1 − p)/(1 − c0)`, going down `p' = p − (c0 − c1)p/c0` — and meets the knob EXACTLY
  at the ends of its travel; when the two already agree (within half a 7-bit step) it simply follows. **The first message of a source
  (its position unknown) is absorbed**: it fixes `c0` and writes nothing, for both takeovers. A knob that moves while its target is
  inactive keeps being followed, so it acts at once when the head arrives. No pickup, no relative encoder.
- **Buttons** (a note, a key, a switch, an action, any mode but `continuous`): pressed = a CC at 64/127 or more, a note-on, a key down;
  the **rising edge** acts, never the first message's absorption, no takeover. `toggle`: a switch flips; a continuous target alternates
  between its two ends. `momentary`: pressed = `max` (a switch: on), released = `min` (off) — and the RELEASE acts even if the target is
  no longer under the head (otherwise the object would stay muted for good). An action runs on the rising edge whatever its mode.
- **Undo.** The controller's movements on targets are in the history. A knob's sweep is ONE undo point (the wheel's
  coalescing: 0.5 s of rest, per source; a point pushed by somebody else or a ⌘Z in between cuts it), a button press is a point of its
  own, a momentary release never is, an event that changes nothing opens none, several targets of one event share one point, and an
  action pushes none. The point is laid BEFORE the first modification (never pushed-then-popped).
- **The controller never writes automation, and it wins over a curve (increment 4, 2.9).** It lays the static value through the
  ordinary setters; when the target carries a curve (`.param` targets only — stems and mutes have none), the curve is HELD
  (`OBJEngineCore setAutomationOverride:`) so the parameter keeps the controller's
  value while rolling. The hold lasts until the transport next STARTS rolling from stop or pause — `play`, a resume after a pause,
  a recording begun from either (`ObjekatSession.willStartRolling`); a lap of a loop is not a start and keeps it. Opening or
  resetting a project lifts it too. It is a state of play: not in the undo, not in the file; the engine re-applies the flag when a
  curve is pushed again (a recompilation drops it). `mapping.overrides` lists the holds, `mapping.debug.param_value` reads the
  engine's side. **Renders.** An export ALWAYS renders the
  automation: every hold is lifted at the START of an export (direct, in the background, each region of a batch), exactly as the
  next start of rolling would, and is not given back at the end. And for the WHOLE length of a render that reads the live project — a direct export
  (a regions batch included), a bake, a consolidation, the cascade of re-bakes, the copy an export in the background is made
  from — the controllers drive nothing (an export in the background, once its copy is made, blocks them in no tab): the
  filter has consumed the message (it reaches no instrument), the router never sees it, so no write, no hold, no undo point, no
  action, no learning capture; the event's outcomes read `ignored_render` (`ran: false`, one per mapping of the source) and
  `mapping.overrides` counts them (`ignored_render`; `rendering` says whether such a render is under way). The router's takeover
  state is left as it was. A render starts on the curve's value at its start time: the object's gain plugin (`ObjGainPlugin`)
  re-seeds its smoothing at the first block it processes after `initialise`, when the parameter already holds the curve's
  value — it used to glide for ~50 ms from the static value a controller had left.
- Outcomes are the way a headless run sees all this: `mapping.events.tail` after a `mapping.inject` or a `midi.virtual.send`
  (`settle` on `midi.virtual.status` + `mapping.midi_filter` `queued == 0` first), `mapping.state`, `mapping.activity`.
- Scenarios: `tools/test_control_router.swift` (the pure router / activity / coalescer), `scenario_mapping_apply.py`, `_stems.py`,
  `_actions.py`, `_activity.py`, `_takeover.py`, `_undo.py`, `_orphan.py`, `_automation.py` (increment 4: hold, lift on play / resume / recording,
  loop laps, recompilation, export lifts the holds, inert controllers during a render).

**Learning (increment 5).** « Mapping mode », Ableton's way: one POINTS at a function, then MOVES a controller; the first thing that
comes in becomes the mapping (`takeover: scaled`, `mode` by the button rule: a CC on a parameter is continuous, anything else a
toggle). While it is on:
- the filter consumes EVERYTHING of a device (`midi_filter.learning` is true) — nothing plays or records, a note nobody mapped included —
  and **no mapping drives its target**: the router is shown the events (so that knobs' positions stay true) but serves nobody, which is
  what lets one turn an already mapped knob to give it a second job;
- a function is designated by TOUCHING it, as in the interface: a fader (`object.set_gain`, the inspector, the synoptic's boxes), a pan, a
  send's level, a plugin parameter of an object, of a stem or of the Main (a built-in's slider through `plugin.set_param`, a knob
  grabbed in a VST's own window through the engine's gesture hook), or by `mapping.learn.pick`. **Touching a fader still moves it**; a
  **mute** button does not (it has no touch that is not a toggle): it only designates, no undo point is left. A selection of several
  objects designates the last touched, a mute of several designates nothing;
- the pending function stays pending after it has been bound: moving ANOTHER controller **replaces** the source of the mapping just
  made (`last.kind: "replaced"`), the same one going on changes nothing, and designating another function closes the binding. A pair
  (source, function) that already exists is not duplicated (`last.kind: "existing"`). One CC may have several mappings: no refusal;
- with nothing pending a controller makes nothing (and is consumed all the same); a key release never makes a mapping; the computer
  keyboard is not learned yet (`sources: "key"` listens to nothing in this build);
- mapping mode is session state: never saved, never in the undo, dropped when a project loads, a tab changes, the mapping window
  closes or `mapping.learn.stop` / `mapping.midi_filter {learning: false}` is called.
Scenario: `tools/scenario_mapping_learn.py` (the real road, headless).

**The window (increment 6).** Opened from the Window menu only (« MIDI mapping », no shortcut), a window of its own. Top bar: **Mapping mode**
(the learning of increment 5: start / stop), **Active objects** (the list narrows to the mappings whose target is active under the head —
under the caret when stopped), an **Expert** switch (increment 7, below) and the sources MIDI / Keyboard / All (also the source filter of
the learning; the keys are inert until the keyboard is learned). Under it, the sentence of what mapping mode waits for, then the
**actions** (enabled in mapping mode: clicking one designates it), then the list: activity dot (a warning triangle when the target is no
longer in the project or the device is not plugged in), controller, function (owner in bold), takeover (Scaled / Jump, continuous
mappings only; greyed when the mapping has been put in toggle / momentary), ✕. **Expert** (increment 7) adds, before the takeover, **Invert**, **Min**, **Max** and **Mode**, and after it « Send back » (saved, greyed, marked « step 2 » until the output step). ↑ / ↓ move the selection, ⌫ / ⌦ remove the mapping selected (and never
the objects of the project). Closing the window, loading a project and switching tab leave mapping mode. Headless, no window is ever
created: `mapping.window.*` and `mapping.list`'s `active_only` / `t` are what the scenarios read (`scenario_mapping_window_headless.py`).

**Docked list and visible mapping mode (2026-12-22).** The list opens at the bottom of the timeline (height dragged on its top edge); an icon
detaches it into its window, the same icon there attaches it again, ✕ closes it. Docked or detached, and the height, are remembered in the
user defaults, never in the project. While mapping mode is on: an orange border and a « MAPPING » banner over the main window, an orange
outline on a mappable control under the mouse, a filled one with « move a controller… » on the control designated, and a tag (« CC 12 »)
on a control already mapped (`MappingHighlight`). Controls inside a plugin's own window and the handles drawn on the timeline have no outline.

**A gain stage's mute (2026-12-22)** (`plugin:<id>:mute`, objects and buses) is a SWITCH like the object's: `toggle` or `momentary`, no
travel. A mapping saved as `continuous` before that reads as `toggle` (`effective_mode`). The model and the drawn waveform follow the
stage's gain, pan and mute moved by a controller. Scenario, with the live Min / Max: `tools/scenario_mapping_gain_stage.py`.

**Expert (increment 7).** The router already applied every one of these settings (increment 3); the increment adds the window's columns
and nothing the controller does. Per mapping: **Invert**; **Min** / **Max** in the TARGET's units (dB for a volume or a send, −1…1 for a
pan, 0…1 for a plugin or a bus plugin), linear between them, held inside the target's limits and never crossing one another in the window
(to run the other way, tick Invert); **Mode** — `continuous` (a CC on a parameter only), `toggle`, `momentary` (a switch, a note or a key
cannot be continuous; an action has no mode to choose, it runs on the rising edge). The file and the API accept `min > max`: it is the
same travel as a ticked `invert` (`mapping.list`'s `display` shows it normalised), and the window rewrites a pair in that canonical form —
`min ≤ max`, an end equal to the target's default left out — as soon as one edits it. The Expert switch itself is a habit of whoever sits
at the machine (remembered in the user defaults, `mapping.window.status.expert`), not a setting of the project. Min and Max are the usual
value boxes (drag, ↑ / ↓, a typed number, double click or ⌫ for the default) and take the keyboard through `KeyboardClaim` like every one
of them. A change of setting is outside the undo and marks the project modified when it changes something. The same settings will apply
to a key of the computer keyboard (a mapping on a key is a button, so `toggle` / `momentary` and min / max). Scenario:
`tools/scenario_mapping_expert.py`; the pure part (`ControlExpert`: the displayed travel, the canonical form, the modes) in
`tools/test_control_router.swift`.

**What a cut does to the mappings (increment 3b).** A mapping names its object by id, and a cut that leaves TWO pieces gives the
right one a NEW id (the left keeps the original's). So a cut that would leave both pieces of an object carrying mappings **asks
once** (one question per GESTURE, whatever the number of objects): **Left** (the default button: the mappings stay), **Right** (they
move to the new piece), **Both** (they stay, and an INDEPENDENT copy — new id, same source and options, no memory of its own — aims
at the right piece, right after its original in the list) or **Remove** (they go); Esc / **Cancel** cancels the whole cut: nothing moves,
no undo point. A plugin parameter follows the plugin of its piece (the right piece's plugins are clones under new ids). A cut that
keeps ONE side (the Cut tool dragged, `keep`, a crop) asks nothing: the mappings follow the survivor, the right one included. Not asked:
the descendants of a cut group, the isolation of a time selection, `splitAtTimeSelectionBounds`. Asked for: the Cut tool,
`object.split_at`, a time selection's ⌘X / ⌫ / ⌥⌫ (only for the objects the hole cuts in two — a tail or a head crop asks nothing),
and the ripples (`object.ripple_cut` / `object.ripple_delete` act on the grabbed lanes, where nothing can straddle: nothing asked).
- **The effect is in the undo**: ⌘Z of the cut also undoes what it did to the mappings (retargeting, copies, removals), ⇧⌘Z does it
  again with the SAME ids. It touches only the mappings it names, and only if they are still there: a mapping the hand removed since
  stays removed, one it added since is left alone. A batch / a consolidate session that folds its undo points folds the effects too.
- **Runtime**: a re-aimed mapping forgets what the router kept about its OLD target (`synced` back to `null`, the toggle state), not the
  knob's position (`last_controller_value`); a copy starts with none.
- **Headless**: no dialogue, ever. The question is journalled in `app.dialogs` (`kind: "mapping_cut"`, `objects`, `mappings`, and the
  `answer`), and answered by `mapping_on_cut` if the command has it (`left` / `right` / `both` / `remove`), else by the session's policy
  (`mapping.set_cut_policy`), else `left`. In the interface the dialogue honours the dialogue policy like any other (`assume_yes` =
  Left).
- **`mapping_on_cut`** (optional, on `object.split_at`, `object.ripple_cut`, `object.ripple_delete`, `timesel.cut`, `timesel.delete`,
  `timesel.ripple_delete`) wins over the policy. These commands answer `mapping_cut_choice` (`null` when nothing was at stake),
  `mapping_retargeted`, `mapping_added`, `mapping_removed`, `mapping_unresolved` (ids of mappings that could not follow the right piece:
  they stayed on the left one). `bad_params` for an unknown value.
- Scenarios: `tools/test_mapping_cut_planner.swift` (the pure planner and the effect's replay), `tools/scenario_mapping_cut.py`.

**The button rule** is derived, never stored: a note, a key, a switch or an action is a BUTTON (`toggle` or `momentary`); only
a CC on a parameter can be `continuous`, and it is the default mode there. A file that says `continuous` for a note is read as
`toggle` (`effective_mode`), and stays as written.

**The travel** is linear in the target's units. A volume defaults to **−96…0 dB** (CC 0 → −96 dB, CC 64 → about −47.6 dB,
CC 127 → 0 dB), a send to **−60…0 dB** (its own floor to unity), a pan to −1…1, a plugin parameter to 0…1. `min` > `max` runs it backwards (the same as `invert`). The limits
of the ends: volume −96…+40 dB, send −60 dB (its floor) up to the send ceiling (+6 dB), pan −1…1, plugin 0…1.

**The user's keys (increment 8).** A key of the computer keyboard can be the control of a mapping, as a button: the press is the rising edge, the release the falling one, never any takeover. A key is identified by its PHYSICAL key code and the modifiers held (⌘ ⇧ ⌥ ⌃; never « no modifier » by default) and is saved as `{type: "key", keyCode, modifiers?, display?}`. Where it sits in the order of the keyboard: a text field → `KeyboardClaim` → the Computer Keyboard (as MIDI) → a plugin window → the app's shortcuts → **the user's keys, served LAST** and only for what the app did not take. Rules:
- **What is taken is declared, not guessed.** `AppShortcutCatalog` lists what the app, its menu and macOS use (`mapping.shortcuts`); the monitor's final `return event` is NOT « nobody used this » (⌫, Esc, the arrows, `m` act and fall through), so a key is served to a mapping only if the catalogue says the app does not use it. `tools/test_app_shortcut_catalog.py` reads `TimelineKeyHandler` and `objekatApp` and fails when a key or a menu shortcut is missing from the declaration; `scenario_shortcut_catalog_ui.py` (UI mode, written to be run on request) compares the declaration with the real monitor and the live menu.
- **A taken key is refused**, in learning (the key is consumed: the app does NOT act on it; `mapping.learn.status.key_refusal` says why, the window shows it under the top bar) and in `mapping.add` / `mapping.update` (`invalid_state`, `details.taken_by`). A bare Esc cancels the wait. A project loaded with a mapping on a taken key keeps it in the file, `conflict`-flagged (a red mark in the window) and **inert**; it works again if the app gives the key back.
- **The Computer Keyboard's letters** (the notes and the two octave keys) are refused BARE; the same letter with ⌘ ⌥ ⌃ or ⇧ is free if the combination is.
- **Physical, not typed.** The key code is stored; the catalogue resolves letters through the keyboard layout in force (`layout`), so a layout change moves conflicts rather than corrupting the file.
- **No stuck key.** The auto-repeat of a held key is swallowed (a toggle is not flipped thirty times a second); the release is found again BY KEY CODE (the modifier may be let go first); a fresh press of a key the table still holds releases the old one first (lost keyUp); losing the focus (⌘-Tab, a dialogue) releases every held key (`mapping.state.keys.forced_releases`).
- Scenarios: `tools/test_user_key_router.swift` (pure), `tools/test_app_shortcut_catalog.py` (static), `tools/scenario_mapping_keys.py` (headless, through `mapping.key`), `tools/scenario_shortcut_catalog_ui.py` (UI mode — not run by the increment's author).

**Not checked**: that a device is plugged in,
a duplicate (source, target) pair (that is the learning's rule, not the file's). A repaired plugin id (`project.open` with
`repair_plugin_ids`, or the repair on demand) is FOLLOWED by the mappings aimed at the re-keyed plugin of that same host.

### Sliding the time selection

`timesel.step_lane` (`by`: -1 one row up, +1 one row down, any step) moves **THE TRACED PASSAGE and
nothing else**: the range keeps its span of time and its height — three rows stay three rows — it
simply lands on other lanes. Not one object changes lane, nothing sounds different, and no undo is
pushed. It is the bare ↑ / ↓ arrows of the interface.

It travels over **displayed** rows, and an EMPTY row is a row like any other here — unlike an object
selection, a time range on an empty lane means something: it is where a paste lands and where a
comment is laid. At the two ends — row 0, and the last row the timeline draws (one free row under
the lowest object, the open groups' children and the unfolded bands counted in) — nothing moves and
the selection is kept whole rather than clipped.

With **objects selected and no range traced**, the frame they FILL is adopted and travels instead:
from the first one's start to the last one's end, over the display rows they sit on. An object is a
passage one can see, so one selects it rather than tracing over it — the same reading `ripple_delete`
makes of an object selection. That first call materialises the frame AND moves it, in one step, and
the objects are **deselected**: the frame has left them, and objects still selected under a range
lying elsewhere would give `⌫` two answers. Not one of them changes lane for all that. An INFINITE
BUS is left out of the frame — its band has neither start nor end, and the window it still stores is
not a passage anybody traced.

With neither a time selection nor a usable object selection it answers `invalid_state`. At an end it
returns having touched NOTHING, the object selection included. The answer is the selection payload,
plus `moved`.

### What a carried time selection lands on

Dragging a traced range by its body (without ⌥ it moves the matter it covers, with ⌥ it copies) goes
through ONE snap whose subject is the **range**, not the object grabbed inside it. The precedence,
the first step that finds something deciding:

1. a **real mark** — an object's edge, a marker, a region's bound; the grid is *not* one — within
   8 px of the range's **start** (the caret): the start lands on it, **even if the end is nearer** to a
   mark of its own (the start has priority, 17 November 2026). A real mark is never beaten by the grid,
   even a nearer one;
2. else a real mark within 8 px of the range's **end**: the end lands on it;
3. else the **grid**, on the range's **start** (never on the end).

The grabbed object's own edges are never a reference (the range's two bounds are the only ones).
A plain MOVE of objects (no range) follows the same rule on the grabbed object's two edges
(`ObjectMoveSnap`, asserted alone by `tools/test_object_move_snap.swift`; `debug.move_snap`'s shape is
unchanged, its `use_end` is true only when the start had no real mark within reach).

With the snap off (or ⌘ held, which inverts it) the range follows the hand. The range itself stops at
**zero**: it is the selection that is walled, so an object lying later than the range's start does not
limit the travel. Without ⌥ the scraps the cut leaves at the two bounds are kept out of the targets
(otherwise the range would stick to a travel of zero, a magnet on itself); with ⌥ nothing is cut, the
originals stay in place and **are** targets.

`timesel.snap_probe` (`dt`, optional `copy`, `grab`, `snap`) asks that snap without touching anything
— no move, no undo, no change of selection — over the current time selection. It answers `dt` (the
travel the drag would apply), `guide_time` (where the guide line would stand), `on_target` (a real
mark was hit: the yellow guide), `edge` (`start` | `end` | `object_start` | `object_end`), `clamped`
(the wall at zero stopped it) and the range's bounds after the travel (`start`, `end`).
`invalid_state` without a time selection. The decision table is asserted alone by
`tools/test_selection_move_snap.swift`, the model half by `tools/scenario_selection_snap.py`. What
neither reaches is the gesture itself.

### What a right click decides

`selection.context_click` (`id`, optional `zone` `time` | `body`, `lane`, `time`, `apply`) plays the part
of the timeline's right-click monitor that comes BEFORE the menu is built: `ContextMenuPlan` (pure,
asserted alone by `tools/test_context_menu_plan.swift`) and the selection a click on an object's BODY
makes (`EditViewModel.selectForContextClick`, the left click's own: range cleared, object selected,
cursor on its absolute start).

With `id`, the click is on that object: `zone` is the half of the block (the upper half is TIME, the
lower the OBJECT); the point's lane is the object's display lane and `time` its instant (default: the
object's middle). Without `id`, the click is on an EMPTY lane (no object under the point, which the
caller states): `lane` (the display row) and `time` are then both required, and `zone` is ignored.

It answers `layout` — `range_annotations_menu` (the point lies INSIDE the time selection AND on the
UPPER half of an object's block: the object marker and the comment alone, as it has always been; nothing
is selected, cleared or moved; no entries), `range_object_menu` (INSIDE the time selection AND on the
LOWER half: the OBJECT's own menu applied to the ZONE — see below — with neither marker nor comment, and
nothing is selected, cleared or moved), `range_menu` (today's menu: group, aux clip, MIDI clip, comment.
The point lands on NO object while a time selection exists ANYWHERE, inside the range or not, on its
lanes or not — a click on an empty lane has never cared where the range lies),
`group_selection_menu` ('Group the clip / the selection (N)' alone: an empty lane, NO time selection,
and at least one clip or MIDI clip that is not a consolidated instance selected — the click selects
nothing, the selection is what the menu is about), `object_time_menu` (upper half: the object marker
only), `object_body_menu` (lower half: the object's own menu) or `nothing` (no menu, the event goes on
to the views: an empty lane with no time selection and nothing groupable selected) — plus `selects_object`, `offers_object_marker`, `offers_comment`, `applied`, the `scope` the entries
apply to (`zone` for `range_object_menu` and `range_menu`, `objects` for the body menu, `none`
otherwise — `range_annotations_menu` included), the `entries` the menu lists and the resulting `selection`. On an OBJECT, a range lying elsewhere does not drive the menu. An object ALREADY selected
is never re-selected (the multiple selection is kept, the range too); a click on an empty lane never
selects. `apply: false` only asks. The menu itself is not reachable from here, but its content is:
`entries` is read off `EditViewModel.objectMenuEntries(clicked:scope:)`, the very list the AppKit menu
is built from. Each entry is `{action, title, enabled}`, plus `reason` when it is greyed (`action` = the machine name: `disband_group`,
`consolidate_group`, `consolidate_clip`, `consolidate_linked`, `consolidate_each`, `deconsolidate`,
`group_selection`, `create_aux`, `create_midi_clip`, `set_color` (+ `checked`, `color_index`),
`run_script` (+ `plugin`, `entry`), `baking`).
`tools/scenario_context_click.py` asserts the rest.

#### One object menu, two scopes

The object's menu has ONE definition and two scopes (`ObjectActionScope`):

- **objects** — the right click on an object's lower half: the entries act on the selection, the
  object clicked having been selected first (unless it already was);
- **zone** — the right click INSIDE the time selection, on the LOWER half (body) of an object's block
  (the upper half keeps the annotation items, marker + comment): the same entries, applied to
  the part of the objects inside the range and to nothing else (`consolidate_linked`,
  which is about whole objects, is greyed). The objects the range crosses, on the display rows
  it covers (an infinite bus excepted; a child leaves with its ancestor when that one is crossed too),
  are first CUT at the range's two bounds (`isolateTimeSelection`, the ordinary `cut`), and the action
  then applies to the pieces inside — top-level object, child of an open group or group alike, there
  is no branch for the depth.

Undo in zone scope: `disband_group`, `deconsolidate` and `set_color` run
`isolate; action` inside ONE undo step (`singleUndoStep`): one ⌘Z gives the objects back whole.
`consolidate_group`, `consolidate_clip`, `consolidate_each` and `run_script` have an undo point of
their own that comes AFTER (a render in the background, a script), so the isolation is a step of its
own and the action another: TWO ⌘Z for a group (isolation, bake) and for a script — an accepted cost.
`consolidate_clip` takes THREE (isolation, wrapping the piece in a group, bake). `group_selection`, `create_aux` and
`create_midi_clip` are the range's own entries and keep their own cut and single undo.

`selection.context_action` (`action`, optional `id`, `args`, `apply_to_zone`, `dry_run`) performs an
entry by its machine name. `id` is the object under the click (omit it for an empty lane). The scope
is the selection by default (the object clicked is selected first, as the right click does), or the
time selection with `apply_to_zone` (`invalid_state` without one). An entry that is not offered in
that scope, or greyed, answers `invalid_state` (with the list of the `offered` ones). `args`:
`color_hex` ("#RRGGBB") or `color_index` (int; or null / both absent for the stem's) for `set_color` (the entries answer both); `plugin` (name) and `entry` (index,
default 0) for `run_script`. `dry_run` checks and says what the action WOULD apply to, touching
nothing. It answers `action`, `scope`, `target_ids` (in zone scope: the objects the range crosses),
`needs_isolation` (zone scope: an object straddles a bound, so a cut will happen) and the resulting
`selection`; `consolidate_each` answers `async: true` at once and the renders go on in the
background (`consolidate.state`). The undo is handled by the command itself (`undo: handled`).

### The left click

`selection.click` (`id` + optional `zone` `time` | `body`, or `lane` + `time`; `shift`, `cmd`,
`option`, `double`, `snap`) plays the select tool's LEFT click on the lanes — `EditViewModel.
handleLaneClick`, the code the timeline runs, after the probe `TimelineView.lanePointProbe` that
resolves what lies under the point (the right click and the API read the same probe). ONE rule
whatever the depth: a top-level object, a child of an open group and a sub-group's child are all
entries of `laneEntries`, selected, extended (⇧: rectangle display lanes × absolute time), toggled
(⌘) and double-clicked identically. On TIME (the upper half, or an empty lane) a plain click lays
the caret and ⇧ / ⌘ trace or grow a time selection; ⇧ after an object selection extends FROM the
frame those objects fill (`baseTimeSelection` = `timeSelection ?? selectedObjectsFrame()`, children
of a group included): the whole object plus the zone up to the click. `time` is taken literally
unless `snap` is true. No undo (selecting is not an edit). Answers the selection.

### Walking the insertion caret

With **nothing selected at all** the arrows are not idle: a plain click in the timeline lays a
CARET — a point of insertion, a row and an instant — and `caret.step_lane` (`by`: -1 up, +1 down) is
what the bare ↑ / ↓ then move. The same road as above: displayed rows, empty ones counted, a stop at
row 0 and at the last row the timeline draws, nothing modified and no undo. The ⇧-extension origin
travels with the caret, keeping its instant, so a following ⇧-click traces from where the caret
actually is. It answers `invalid_state` when there is no caret, and when a range or an object
selection is holding the arrows — that case is `timesel.step_lane`'s.

`caret.set` (`lane`, optional `time`) lays the caret as a plain click does: the selections are let
go of (the notes selected and the piano-roll context too), and `time` moves the cursor with it. The selection payload now carries **`caret`**
(`lane` + `time`) whenever there is one.

### Ripple

`timesel.ripple_delete`, `object.ripple_delete` and `object.ripple_cut` do not merely remove
matter: they **close the gap behind it**, everything that followed sliding back onto the hole's
left edge. What makes them worth a command of their own is their **scope**, which is the container
and nothing wider: a ripple laid inside a group moves objects of that group, and leaves the group's
neighbours, its parent and the rest of the timeline exactly where they were.

What a script has to know about:

- **Only the SELECTED lanes are hollowed out and slide back** — the lanes of the time selection
  (`timesel.ripple_delete`), the lanes the given objects sit on (`object.ripple_delete`), the lane
  of the object cut (`object.ripple_cut`). The other lanes of the container stay exactly as they
  were. This is a deliberate choice, and its **cost is that the synchronisation between the lanes
  is no longer guaranteed**: an object on an unselected lane that straddles the hole is spared, so
  the selected lanes can end up out of step with it. (Until 29 September 2026 every lane of the
  scope was hollowed out.) A ripple on ALL the lanes of a container gives the old behaviour back.
- What slides is decided per selected lane, by **unit**: the shallowest object whose row is
  selected goes whole, with everything under it — a group whose own row is selected is one unit,
  its children's rows selected or not. A sub-group only **partially** selected (some of its
  children's rows, not its own) keeps its window where it is, and the selected children slide
  inside it in absolute time (so one may slide out past the window's start).
- The container's own window **shrinks only if every lane of the scope was selected** (an infinite
  bus does not count). Otherwise it does not move.
- The scope is the **shallowest** container the gesture touches; selected lanes outside it are left
  alone. `timesel.ripple_delete` and `object.ripple_delete` return it as `container` (`null` = the
  whole timeline): read it back rather than assuming it.
- `object.ripple_cut` reads the hole off the object it is given — `keep: "left"` removes
  `[seconds, that object's end]`, `keep: "right"` removes `[its start, seconds]`. The answer says
  which span went, in `removed_from` / `removed_to`.

A ripple whose scope is a **looping** group is refused (`false`, no undo step): that group's window
is a porthole onto a repeating pattern, and shortening the pattern would change every repeat at
once, including those the gesture never aimed at.

`object.ripple_cut` no longer empties the selection. It goes through no separate id at all — the
surviving matter is TRIMMED in place, never re-split — so the grabbed object simply keeps answering
to its own id, and, if it was selected, to its own selection too. Same rule as an ordinary division
(@see "DIVIDING the matter" above): the selection follows the matter, and a ripple does not touch
it when the object it is given was not selected to begin with.

### Insert time

`timesel.insert_time` is the ripple's mirror: it opens a **blank** the length of the time
selection **at its start**, and what followed slides forward. It is the ruler's right-click entry
"Insert time" (shown only for a range traced in the RULER); there is no shortcut. Same scope rules
as the ripple (the shallowest container touched, the SELECTED lanes only, a container's window
grows only if every lane of the scope was selected), plus:

- An object (or MIDI clip) that **straddles the start** is cut there and its right half slides; a
  group is cut in depth. One that merely starts at the instant slides, one that ends at it stays.
- An **infinite** aux or group is neither cut nor moved: its curves take the blank and its finite
  children slide.
- With a range traced in the ruler (`timesel.set from_ruler`) and no container, the **marker
  band** follows too (a point at or after the start slides, a region containing it is
  lengthened), and so do the timeline's **comments** (those starting at or after it slide) and
  the **playback loop** (it slides if it starts after the instant, is lengthened if it contains
  it); the answer says it in `markers_follow`. A selection traced in the timeline leaves them alone.
- Afterwards the time selection is the blank (same range, still the ruler's), the caret and the
  cursor are at its start and no object is selected. ONE undo gives everything back (the loop is
  not part of the undo snapshot, as ever).
- `invalid_state` (and no undo step) if there is no selection, if nothing moved, or if the gesture
  is refused: a consolidated object open for editing, a looping container.

The answer: `inserted` (seconds), `cut_count`, `shifted_count`, `markers_follow`, `container`.
`timesel.ripple_delete` now carries the comments the same way when the marks follow (one starting
inside the removed span goes, one after it slides back).

A **stem has no level** (nor the Main): `stem.set_gain` always answers `invalid_state` and names what to do instead, a
gain stage in its chain (`plugin.add_gain_stage {host: <stem>, face: "gain", gain_db}`). `stem.recolor` takes `color_index`
(0…8) or `color_hex` (`"#RRGGBB"`; one of the palette's is taken as the palette's); `stem.list` answers both.

`stem.set_output {id, output}` — `main` (the default), a pair of the card (`1-2`, `3-4`…), or `none` (computed, heard nowhere).
The Main only takes a pair. A pair the card does not have is kept and answered `output_absent: true`: the Main then plays on 1-2,
another stem is silent. `stem.set_latency {id, frames}` — how far ahead a stem that leaves by the card (the Main too) is computed
while « complex latency » is on: 0 (the card's), or a power of two up to 2048, 512 to begin with; answers `latency` (the choice) and
`played` (never less than the card's). `stem.list` carries `output`, `output_absent`, `latency`, `own_latency`. Both are undone in one
step, and refused during a recording. `stem.route_to_main` = `set_output` with `main` or `none`.

### Solo, and the windows it holds open

`solo.set` puts objects into the **confirmed** solo layer (`on: false` takes them out), exactly as
the inspector's solo button does, one object at a time through the same door; `ids` defaults to the
selection. `solo.clear` is Esc: every solo off, confirmed and temporary. `solo.get` reads the state
without changing it. The three answer the same object: `active`, `confirmed`, `stems`, `temporary`
(`null` unless the "s" key is being held), `audible` (the closure the dimming reads) and `opened_windows`. Undo policy `none`:
a solo is a listening state, outside the undo and never saved.

`solo.hold`, `solo.click {id}` and `solo.release` are the hand's gesture: "s" pressed, a click on an
object's body while it is held, "s" released. A click brings the object into or out of the
listening; taking the **last** one out keeps the mode on with an empty layer (`temporary: []`,
`active: true`), so nothing is heard until the next click or the release. `solo.click` without a
hold answers `invalid_state`. A script that holds must release (or `solo.clear`).

`solo.stem {id}` is a click on a stem's S, on its badge while "s" is held, or "s" + its digit: it follows the hold like an
object's click. `temporary_stems` are the stems of the temporary layer (`null` when "s" is not held).

`opened_windows` is the half of the rule no fader shows. A group's window cuts its content, and a
child can hang past it (a window is a frame over absolute positions, not a crop of the children).
A **direct** solo — the object itself among the roots — is heard whatever stands in its way: the
mute of a group it goes through (since 24 August) and, since 25 September, that group's **window**:
for as long as the solo lasts, the engine window of every group on the path is pushed open the way
an infinite group's is, together with the auxes those groups host, and put back when the solo
moves off. The model's window is not touched — `object.get` still answers the bounds that were
set. Two exceptions: a **looping** group keeps its window (a porthole onto a pattern, not an edge),
and an **inherited** solo opens nothing — soloing a group or a stem is asking to hear it as it is,
window included. The cost: while a child is soloed, its ancestors' own fades are not heard, a fade
belonging to the edge the solo has lifted. `tools/scenario_export_preview.py` re-reads the rendered
files to prove the engine followed.

### Video: the picture (`video.*`)

`video.import` lays a video file down as a group (the picture object, which has no engine clip, plus one audio
clip per audio track) in one undo; `video.import_status` / `video.import_cancel` follow and stop the extraction.
`video.import_status` lists its `jobs`, one per running import (`file`, `lane`, `start`, `fraction`, `shown`: its veiled
block is on the timeline, i.e. an audio track is being copied); `fraction` at the top is their mean.
The rest of the family reads the picture back, and none of it needs a window:

- `video.probe {path}` reads a file WITHOUT importing it: `kind` is `video` (size, fps, codec, durations, audio
  tracks), `audio_only`, or `refused` with the same `reason` codes `video.import` gives (`unsupported_container`,
  `unreadable`, `undecodable_codec`, `empty_picture`).
- `video.layers {t}` answers which pictures are visible at timeline second `t` (default: the displayed position),
  BOTTOM first, the front-most last, however many (S-VID-03). Each: `object_id`, `file`, `source_time` (the instant of the
  FILE shown), `rate` (the object's speed), `reversed`, `fps`, `opacity` (0…1: the product of the fades from the
  root to the picture, see below). It is the pure resolver the preview and `video.render_frame` call
  (`Shared/VideoTimeMap.swift`): a group's window cuts, a group's and an object's loop fold, speed and offset
  apply, and the front-most picture is the one on the highest lane (the smallest lane number, compared along the
  path from the root).

  **The picture is an object like a sound for fades and silence.** FADES are opacity, with the audio's own curve
  (`WaveformShaping.fadeEnvelope`, `FadeCurve`): `object.set_fade` / `object.set_fade_curve` on the picture, and on
  each group above it (their fades multiply; an infinite bus has none). A group's fade is read on the group's window
  time before its loop folds, the picture's own on its window time before its own loop folds (a reversed picture
  fades at its entry). A layer whose opacity falls under 1/255 is not a layer and does not count towards the cap of
  two. Two groups cross-faded add up to full opacity at every instant (the mix is made in the encoded colour space,
  and two layers whose opacities sum to 1 or less are added: no dip towards black). SILENCE hides the picture
  exactly where a sound object at its place would be silenced (`AudibilitySnapshot.isSilenced`, the rule the
  engine's faders and the timeline's veil read): its own mute, its group's mute, its STEM's mute (a picture follows
  its group's stem), and a solo elsewhere. The solo of its group keeps it; the solo of its audio child, of another
  object or of another group hides it; the solo of the picture itself keeps it; the mute of the audio child
  leaves it alone. `object.set_mute`, `object.set_fade`, `object.set_fade_curve`, `solo.*` and `stem.mute` therefore
  all show up in `video.layers`. A crossfade between two pictures is the ordinary one, see "Crossfade between pictures" under `crossfade.*`.
- `video.render_frame {time, path, width?, height?}` writes the picture at `time` as a PNG through the SAME
  CoreImage graph as the preview window (black background, each layer fitted and centred, bottom to top, exact
  frames, sRGB). The default size is the front-most picture's. With no picture at that instant the frame is
  black (`layers: 0`); `decoded` below `layers` means a file could not be decoded. It uses short-lived players
  of its own, so it never disturbs the preview.
- **The Transform effect** (session format 57, `docs/spec/modele/video.md` M-VID-09): `video.effect.add {id, kind:
  "transform", transform?}` and `video.effect.set {id, effect, transform}`, in real units: `zoom` or `width` and `height`
  (1 = 100 %, 0 to 8), `x` and `y` (frames of the picture, right and up, -2 to 2), `angle` (degrees, clockwise, -360 to
  360), `locked` (the padlock: the height follows the width, in the proportions it had). `video.effect.list` answers the
  same object. `values` and the automation (`video:<effect>:width|height|x|y|angle`) keep the 0…1 of every image effect,
  0.5 doing nothing. A height given opens the padlock. On a group it moves the whole as ONE image.
- **The Hydra effect** (session format 56, `docs/spec/modele/video.md`), brought by the extension `tools/scripts/hydra/`
  (`image_effect` below). Without it `video.effect.add` and a new `code` are refused (invalid_state), the card is kept and answers
  `available: false`, the picture goes through; `export.run` in mp4 / mov, `consolidate.make` and `consolidate.edit_commit` then
  need `allow_missing: true` when such a card is concerned. `video.effect.add {id, kind: "hydra", code?}` and
  `video.effect.set {id, effect, code}` lay a Hydra code on a picture or a group; `code` on another kind is refused. The card in
  `video.effect.list` answers `code`, `sliders` (`name`, `value`, `min`, `max`, `step`: one per `slider("name", value, min, max, step?)`
  of the code, set through `values` as 0…1 and automated as `video:<effect>:<name>`), `role` (`effect` when the code
  reads `s0`, the picture; `source` otherwise, laid over it), `memory`, and `error {message, line?}`: the text is then
  kept as written and the last code that worked goes on drawing. A code may take 1 s to answer, no more.
  `video.hydra.models` lists the ready-made codes of the languages installed (`language`), the shipped ones and the user's, by `group` (`generator`, `geometry`,
  `color`, `combine`: Hydra's functions one by one; `source`, `effect`: the finished ones); `video.effect.add {id, model}` lays
  one, `video.hydra.save_model {id, effect, name}` keeps a card as one, `video.hydra.delete_model {name}` deletes one of
  the user's (a process under `--no-recent` or `--headless` has a library of its own).
  A source also answers `mix` (`blend`, `add`, `mult`, `diff`, `modulate`; set by `video.effect.set {mix}`), its amount
  being the value `hydra.mix`: 1 unless touched, 0.5 for a model laid after another card.
  On a GROUP, whatever it holds, a card makes ONE image of it: `video.layers` then answers `{object_id, group: true,
  opacity, layers: […]}` for it. With no picture in the project the export and the default still are 1920 × 1080.
- `video.clock {av_offset?}` takes one sample of the clock the picture follows: `audible` (the engine's audible
  position), `output_latency`, `av_offset`, the anchor (`anchor_position`, `anchor_advancing`, `epoch`),
  `position_now` (the anchor extrapolated to now) and the preview's counters (`players`, `ticks`, `presented`,
  `skipped`) and `display_mode`: `metal` (a `CAMetalDisplayLink`, macOS 14+), `cv` (a `CVDisplayLink`: below
  macOS 14, or under `OBJ_FORCE_LEGACY_UI` / a build with `OBJ_FORCE_LEGACY_BUILD`) or `none` (no window).
  `av_offset` (seconds, positive moves the picture shown FORWARD) is a runtime setting, not saved in V1.
- `video.preview {action}` shows, hides or toggles the preview window (`show|hide|toggle`). Under `--headless` it
  opens nothing and answers `open: false`. Below macOS 14 the window draws through a `CVDisplayLink` (same
  composer, same clock): `video.clock` says `display_mode: "cv"` and the counters are those of that link.

The preview window itself is a floating panel (Window menu, "Video Preview"; it also appears when a picture
first shows up in a project). The audio is the master clock; the picture never commands the engine.

### The audio device (`audio.*`)

`audio.status` answers the device REALLY in use — read from the open `juce::AudioIODevice`, never
the requested `AudioDeviceSetup` (JUCE may have picked the nearest rate/buffer to what was asked)
and never the user's persisted choice (`AudioOutputDevice.shared`, which survives an unplug). It is
the SAME object the window shows beside the project's name, in grey. `device: null` means no output
device is OPEN — under `--no-audio`, `getCurrentAudioDevice()` can be non-null with a real name
although nothing plays; the truth test is `isOpen()`. `running` tells an open-but-dead device (a
restart gap, a device that died) from one really producing sound. `live` re-reads the engine at the
instant of the call, so a script can assert it agrees with the cached fields the title bar shows —
they are refreshed only on a real `juce::AudioDeviceManager` change message (device opened/closed/
restarted, rate or buffer changed, device list changed), never on a timer: `generation` bumps on
every such change and stays put otherwise, which is what a script checks to tell "nothing changed"
from "the reading missed something".

**`window_subtitle` is not `NSWindow.subtitle`.** Measured (a `debug.titlebar` diagnostic command
walking the title bar's `NSTextField`s) that `NSWindow.subtitle` draws INLINE on the SAME field as
the title, one colour for both — no way to grey only the device half and leave the project's own
name exactly as AppKit draws it. So the device text lives in a SECOND `NSTextField`, laid by hand
clamped to the title bar's RIGHT edge, apart from the title (`TitleBarDeviceLabel`, white at 25 % —
tuned for a dark title bar — the title's own font, never closer than 16 pt to the title's end), and
`window.subtitle` itself is set to `""` and never anything else. `window_subtitle` answers that
label's OWN displayed string — `"Device — 48k — 512"`, no leading separator — and `null`
when nothing is actually shown (no title field found in a macOS whose title-bar internals differ
from the ones measured here — fails silent rather than draw something misplaced; or the window too
narrow to fit even a truncated word of it, which the label detects on its own and hides). Never the
text that was ASKED for if the hand would see nothing of it — `audio.status.text` is that request;
`window_subtitle` is the answer. `debug.titlebar` (DEBUG builds only) additionally reports the
label's own frame, colour and hidden state, and the title field's frame it is laid beside, in WINDOW
coordinates — enough for a script to assert the label starts at or after the title's trailing edge
and shares its vertical centre, without which "beside the title" is merely asserted, not measured.

`audio.devices` lists what the engine currently offers (outputs, sample rates, buffer sizes),
re-scanned live. `audio.set_buffer_size` / `audio.set_sample_rate` / `audio.set_device` apply
through the SAME setters the wrench menu uses (never `AudioOutputDevice.shared` — a script must
not write the user's persisted choice) and wait (up to 3 s, `settled: false` past that) for
`generation` to move before answering the new status. **They touch the real hardware**:
`set_sample_rate` changes the device's nominal rate for the WHOLE system (CoreAudio), not only for
OBJEKAT, and every one of the three rewrites `~/Library/objekat/Settings.xml` — a script that
changes them is responsible for setting them back before it quits.

**The card's own sample rate is ADOPTED, not imposed.** OBJEKAT no longer replays the rate of the
last session (`Settings.xml`'s `audioDeviceRate` is ignored when it is READ — the file itself is not
rewritten by that), and switching to another card no longer carries the previous card's rate over:
the card keeps the rate it already runs at, which a CoreAudio rate change would otherwise impose on
the WHOLE system. `audio.status` (cached level, and `live`) says what was decided:
`rate_decision` is `adopt` (the card's rate is taken as it is — the normal case, and what an explicit
`audio.set_sample_rate` leaves), `fallback` (the rate was unusable — outside 22.05–192 kHz, or not
in the list the card offers — and the card was switched to another it offers: 48 k, else 44.1 k, else
the offered rate nearest to 48 k; `device_rate_before` is the one that was refused), `out_of_range`
(unusable and nothing better on offer: kept, `device_rate_before` equal to `sample_rate`) or
`unknown` (no output device open). A decision the card has since left — the system or another
application changed the rate — is reported as `adopt`: that change is followed, not fought.
`device_rate_before` is the rate the card had when the decision was taken (`adopt`: the same as
`sample_rate`). `audio.set_device`'s answer carries both fields. The decision itself is the pure
`objDecideSampleRate` (`objekat/Shared/OBJSampleRatePolicy.h`, `tools/test_sample_rate_policy.cpp`);
the export keeps its own, distinct rate (`export.run`'s `sample_rate`). Under `--no-audio` nothing is
ever switched.

A known limitation, seen with the former engine and not measured again since: once
`~/Library/objekat/Settings.xml` holds a saved device with no explicit channel-count attributes
(the normal case after any real run — `useDefaultOutputChannels` then wins), `--no-audio` fails to
keep the engine from opening the real device. So on a machine that has ever run the app for real,
`audio.status.device` / `app.info.output_device` can stay non-null even under `--no-audio`. Both
fields still answer the truth of whatever the engine actually opened; it is `--no-audio`'s own
guarantee that is short here. `tools/scenario_audio_device.py`'s phase A detects this and adapts
its assertions rather than failing on a machine where it is present.

#### The virtual card (`--virtual-audio`, `audio.virtual.*`)

Audio tests with no hardware. `--virtual-audio` registers ONE device type, "OBJ Virtual"
(`objekat/OBJVirtualAudioDevice.h`), BEFORE the device manager initialises — so no system type is
ever created and the run cannot reach a real card, whatever Settings.xml says. Its device calls the
audio callback from a thread paced on the wall clock (one block every `bs / sr` seconds, absolute
deadlines: no drift), so `transport.play` advances at real time. Defaults: 4 inputs, 2 outputs,
48 kHz, 256 frames, announced latencies 64 (in) and 96 (out) frames.

`splitin:1` (default `0`) makes the card say that its inputs live on ANOTHER device that has the same name — the
AirPods layout, a speaker and a microphone being two CoreAudio devices with one name. Nothing else about the
card changes; it is only the answer to "does the output device own its inputs?", so that the refusal of
`input.enable` (below) can be exercised with no hardware (`tools/scenario_inputs_split_device.py`).
`audio.virtual.status` reports it as `split_inputs`.

`in2:N` (default `0`) adds a SECOND card, input-only, "OBJ Virtual In 2", with N channels of its own: the input card
to choose (`audio.set_input_device`) when it is not the output card. `hfp:1` (default `0`) makes it play a Bluetooth
headset's microphone: the engine's state machine then waits for a burst of device-list changes (simulated, a quarter of
a second apart) to calm down before it opens. `hfpdrop:1` makes the second output card (`out2:N`) leave the list for a moment during
that burst, as a headset's speaker does. `insr2:R` = the second input card offers that rate only. `group:1` = the second output
card is itself a group of devices (AirPlay, multi-output), which no aggregate can hold. The inputs of another card open through
an aggregate, simulated too: the same code as on real cards (`tools/scenario_audio_inputs_output.py`). The card can be unplugged and plugged back with `audio.virtual.set_present`.

The virtual card **never reaches `~/Library/objekat/Settings.xml`**: while it is on, the engine's
property storage neither reads nor writes any device setting (`audio_device_setup`, the default
wave in/out, the wave in/out items, the layout presets). A normal launch afterwards finds the
file as it was — `tools/scenario_virtual_audio.py` asserts it by hash.

* `audio.virtual.status` — the configuration, what each input carries right now, `loopback_delay`
  and the latencies the device ANNOUNCES to the host (`announced_input_latency`,
  `announced_output_latency` = `input_latency` / `output_latency` plus one buffer each, the way
  CoreAudio reports them; their sum equals `loopback_delay`). `{"active": false}` on a normal
  launch (and under `--no-audio`).
* `audio.virtual.capture {on, seconds?, path?, pair?}` (`pair`: 1, the default, = outputs 1-2, 2 = 3-4…) — keeps what the card PLAYS (`on: true`, 30 s by default, 120 at most), then
  writes it to `path` (`on: false`; stereo, 32-bit float). The only proof of what is heard while playing: an export renders again.
* `audio.lock {setting?, on?}` — the padlocks of the audio menu (`output`, `input`, `rate`, `buffer`, `other` = the « complex latency » option, the latency of the inputs and the isolation of the plugins, together): locks what is in
  force now to the project, or gives it back to the machine. Under a lock, the matching `audio.set_*` is refused.
  `audio.status.locks` carries the same answer (`awaited_output`: the locked card is not there, nothing plays).
* `audio.set_complex_latency {on?, input_latency?}` — off (the default), what is heard live is computed at the card's buffer and the rest
  at 512, or the card's if it is larger. On, the inputs (`input_latency`: 0 = the card's, or a power of two up to 2048), the Main and each
  stem that leaves by the card (`stem.set_latency`) have their own. Neither an export nor the place of a take changes. Not remembered by the
  machine (only the menu is), refused during a recording or under the project's lock. Also `audio.status.other`.
* `audio.set_plugin_isolation {mode?, plugins?}` — « isolate plugins »: `off` (the default), `all`, `unmonitored` (all but what is heard live), `chosen` (the
  identifiers of `plugins`). Same rules as `audio.set_complex_latency`. Also `audio.status.other`.
* `plugin.isolation {stop?, restart?}` — what the isolated plugins are doing: `mode`, `hosts` (pids), `falls`, `not_answering` (`request`, `name`, `seconds`), `plugins`.
  `stop`: switches off the plugin of a `request`; `restart`: another chance to a plugin that is off.
* `plugin.latency {host, plugin}` — what hovering a plugin's card says: `plugins` (`name`, `samples`, `off`; the whole selection when the plugin is
  part of it), `plugins_total` (the longest path), `buffer`, `min`, `total`, `text`.
* `stem.latency {stem}` — the same for a stem: `latency: {plugins, buffer, min, total, text}`, the plugins being all those crossed to the card.
* `debug.isolation_menu {host, plugin}` — the « Isolate » line of a plugin card's right click (`null`: none, another mode than `chosen`).
* `debug.isolated_editor {host, plugin, open?, action?}` — the window of an isolated plugin, which its own process makes (made but never shown in `--headless`): `open`,
  `frame`, `layout` (where OBJEKAT's controls sit in it, from the bottom left; `one`: all in that window). `action`: what a hand does on one of them, e.g. `{"trims": {"_0": {"input": 4, "output": -4}}}`.
* `debug.isolation_fault {plugin, fault, value?}` — breaks an isolated plugin's process: `crash`, `hang`, `freeze`, `abort`, `latency`, `freeze_open`.
* `audio.outputs` — the pairs of the card, `{pair, names, present}`, plus those the project goes to and the card does not have; `open` =
  how many pairs are open (a pair is opened when a project goes to it: the card is reopened, the playback goes on).
* `audio.monitor_delay {input | midi | group}` — the delay an input is heard with, or would be: `{samples, ms, card, chosen, plugins,
  worst, worst_ms, worst_name, text}`, or `delay: null` when nothing can be heard. `text` is what the input's card says on hover (not for a `group`).
* `audio.virtual.set_present {present, card?, broken?}` (`broken`, with `card: output`: listed, but it refuses to open) (`card: output` = the second OUTPUT card, `out2:N`, at the rate `sr2:`) — "unplugs" (`false`) or "plugs back" (`true`) the second card (`in2:N`): it leaves
  or rejoins the list the audio system publishes, like a card pulled from the machine. `invalid_state` outside
  `--virtual-audio`. Answers like `audio.virtual.status`.
* `audio.virtual.set_input {channel, signal, frequency?, amplitude?, period?}` — what input
  `channel` carries: `silence` (default), `sine` (`frequency` Hz at `amplitude`, phase-continuous
  across a change of frequency), `impulse` (one sample of `amplitude` every `period` seconds, the
  first at once) or `loopback` (the output's first channel, delayed by `loopback_delay`). Refused
  with `invalid_state` when the card is not active, `bad_params` for a channel outside the card or an
  impossible value.

The loopback models a cable from the output back to an input: the real round trip is one buffer
out, the latencies `inlat` and `outlat`, one buffer in — `loopback_delay = 2 * bs + inlat + outlat`
frames (672 with the defaults). The device announces `inlat + bs` and `outlat + bs` to the host
(`announced_input_latency`, `announced_output_latency`), the way JUCE's CoreAudio device does —
the buffer INCLUDED — so a host that adds the two lands exactly on `loopback_delay`. Never less than
a block: a block-based callback cannot hand back samples it has not produced yet.

#### The card's inputs (`input.enable` / `disable` / `list` / `levels` / `set_pairs` / `pair` / `unpair` / `set_name` / `monitor`)

Recording starts from the card's INPUTS, and they are **closed at launch**: opening them on a real
card makes macOS ask for the microphone (and wakes a Bluetooth headset into its call profile), so
nothing opens them until a command — the "Inputs" tab's *Enable inputs* button — asks. They are the
inputs of the output device unless ANOTHER card is chosen for them (`audio.set_input_device`, below). A card whose
inputs are another device with the same name (AirPods) used to be refused outright: opening them made JUCE aggregate the
two devices, and the switch to the call profile made CoreAudio restart the aggregate from its own thread in the middle of
the opening (a crash). JUCE's aggregation is therefore never used. The engine asks the system first
(`objekat/Shared/OBJCoreAudioProbe.h`: the output device must carry input channels ITSELF; with several same-name devices,
every output-capable one must); when it does not, the microphone half is looked up (`siblingInputUID`) and taken as THE
INPUT CARD, opened through the engine's own private aggregate once the Bluetooth state machine says the system is calm.
Only with no microphone to be found is the old refusal kept, before anything is touched. These nine `input.*` names sit beside the
synthetic-navigation ones (`input.scroll`, `input.record.*`, ...) and share only the prefix.

* `input.enable` — opens the inputs (the output device's, or the chosen input card's), waits for the device to settle
  (`audio.status.generation` moves), answers like `input.list`. With a Bluetooth microphone it waits while the state is
  `stabilising` (1 s of calm, 6 s at most, 12 s for the call). A no-op when already open.
  `invalid_state` with no device open (`--no-audio`, or the open failed), `invalid_state` too with
  `details.reason = "inputs_on_separate_device"` when the inputs are a separate device (AirPods; the output is not
  touched, not even restarted: `generation` does not move), `engine_error` when the
  card refuses (the output keeps playing: the previous setup is restored).
* `input.disable` — closes them again (cancelling a Bluetooth opening still stabilising); the output is untouched.
* `input.list` — `{open, device, channels, channel_names, pairs, inputs, engine_devices, record_inputs}`.
  `inputs` is what can be recorded from RIGHT NOW: the enabled devices, each
  `{index, name, first, count, stereo, enabled}` (`first` 0-based, `count` 1 or 2).
  `engine_devices` is everything the engine describes: **2N - 1 devices for N channels** (N monos,
  then N - 1 neighbouring pairs), enabled or not. `record_inputs` is what the Inputs tab lists —
  in the order of the channels, a pair in the place of its two monos — each `{first, count, stereo, name, custom,
  monitored}`: `name` is the project's (`custom` when one was typed, else "In 3" / "In 1-2"),
  `monitored` whether it is being heard, `monitor_gain_db` its LISTENING level in dB (0 until
  `input.set_monitor_gain` set one). All are empty while closed, `--no-audio` included — never
  an error.
* `input.levels` — `{open, channels: [{channel, peak_db}], inputs: [{index, name, first, count,
  peak_db}]}`: the peak of each channel since the PREVIOUS call, in dB (floor -120), then cleared,
  so poll at the rate you want to see. A stereo input reports the louder of its two channels.
* `input.set_pairs {pairs: [int]}` — which neighbouring channels form ONE stereo input (the FIRST
  channel of each pair, 0-based). A pair takes the place of its two monos. Of two
  pairs that overlap the first is kept (format 59; an input group may hold the other one); a pair outside the card is ignored; `[]` goes back to all-mono. The pairs belong
  to the PROJECT (`recordInputs.pairs`, format 33): outside the undo, but the project is marked
  modified. While the inputs are closed they are kept as given (a pair the card cannot hold is
  just not offered). The pure rule is `objekat/Shared/OBJInputLayout.h`, asserted by
  `tools/test_input_layout.cpp`.
* `input.pair {first}` / `input.unpair {first}` — adds / removes ONE pair, the Inputs tab's
  *Link as stereo* / *Unlink*. A no-op when there is nothing to change; unpairing keeps the names.
  **`input.set_pairs`, `input.pair` and `input.unpair` answer `invalid_state` while a recording is
  running** (changing the pairs re-describes the engine's input devices, which would stop the take and
  lose it): nothing moves, the recording goes on; they are accepted again once it has stopped. In the
  Inputs tab the two entries of the context menu are greyed meanwhile.
* `input.set_name {first, count?, name}` — names an input (`count` 1 = mono, the default, or 2 =
  stereo pair; `first` 0-based). Blank = back to the default name. Kept in the project
  (`recordInputs.names`, keyed "3" or "1-2", 1-based), outside the undo, project marked modified.
  Works whether or not the inputs are open.
* `input.monitor {first, count?, on}` — hears an input in the mix (or stops). The engine plays it
  through a hidden track the project does not know, so the app's solo does not silence it, it works
  with the transport stopped, and it goes through the Main's FX. `invalid_state` when the inputs are
  closed or the input does not exist. NOT saved and NOT the project's: it survives a new or opened
  project and a tab switch, and stops when the inputs close, when the card changes, or when a pairing
  swallows the input.
* `input.set_monitor_gain {first, count?, db}` — sets the LISTENING level of an input in dB (`db` is held
  to −24…+24, the synoptic's gain range; `first`, `count` as in `input.set_name`): a true gain on the
  input's hidden track, heard whether or not the input is monitored (it only matters while it is).
  Hearing only: a recording is taken BEFORE it, so the file is the same whatever the level. `invalid_state`
  when the inputs are closed or the input does not exist. NOT saved: forgotten when the inputs close or
  the input stops existing. Answers like `input.list` (`monitor_gain_db` in `record_inputs`).

**Recording zones (`rec.*`).** A zone is a GROUP with a `recordInput` (saved with the object, in the
undo). These are the doors of the drop, the assignment, the arming and the recording itself.

* `rec.drop {first, count?, lane, time, visible_secs?, dry_run?}` or `rec.drop {inputs: [{first, count?}],
  lane, time, ...}` — what releasing a row (or several selected rows) of the Inputs tab on the timeline
  does (same planner, `RecordZonePlanner`). On empty room: a new empty group named
  after the input, from `time` for 40 % of the view (`visible_secs`, default 100) or up to the next
  object of the lane, at least max(1 s, 24 px). Over the time selection: its in/out (stopping at an object of the lane that starts inside it; `overlap` if an object covers its start). Over a group that
  can record: the input is assigned to it. Over a clip, a group that cannot record (infinite, looping,
  consolidated) or with less room than the floor: refused. In an open group's sub-lane the zone is a
  sub-group (`parent`). `time` is NOT snapped. Answers `outcome` (`create` | `assign` | `refuse`),
  `reason` (`onObject`, `notRecordable`, `parentNotRecordable`, `tooShort`, `overlap`), `start`, `end`,
  `parent`, `target`, `group`, `applied`. One undo point for a change, none for a refusal.
  SEVERAL inputs (`inputs`, an empty list or a `count` other than 1 / 2 is `bad_params`): one lane per
  input, DOWNWARDS from `lane` in the order given, EACH with its own end (the rule above applies lane by
  lane: the next object of THAT lane) — except when the point lies on a time selection: ALL the lanes, those
  outside the selection's lanes included, take its in/out (same length), and only a lane with an object that
  starts before the selection's end stops at that object (an object covering the selection's start: `overlap`,
  and the lot is refused); ONE refused lane
  refuses the lot (nothing created, no undo point); a lane holding a group takes the input as an assignment.
  The answer is `applied`, `refused` and `drops`: one object per lane (`outcome`, `reason`, `start`, `end`,
  `parent`, `target`, `lane`, `group`). One undo point for the lot; the new zones end up selected.
* `input.select {inputs: [{first, count?}]}` — REPLACES the Inputs tab's selection (`[]` empties it);
  `invalid_state` while the inputs are closed, `bad_params` for an input the tab does not list. No undo.
* `input.selection` — the selected inputs, in the tab's order. Read-only.

**Input chains (FX on a card input, an instrument on a MIDI input).** An input can carry a chain of its own: FX for a
card input (`inputChains.audio`, keyed like the names, "3" or "1-2"), ONE instrument for a MIDI input,
plus the audio FX BEHIND it (`inputChains.midi`, by device id, found again by name when the id changes; the FX list is the
optional key `plugins` of a MIDI chain, no format bump: a chain saved without it opens with none). They belong to the PROJECT (optional key of
format 36, in the undo, parked and restored with a tab) and colour what is HEARD of the input: **a recording is taken
from the device, before any chain** — the file is the same with or without them. A chain is addressed by a `host_id`
(a uuid, stable as long as the chain exists), so `plugin.list` / `plugin.add` / `plugin.remove` / `plugin.set_param`... take
it as their `host`, like a stem's. **MOUNTING is lazy**: the engine instantiates a chain only while its input is heard
(`input.monitor`) or the chain is open; otherwise the plugin states live in the model, and a project with five input
instruments does not load five instruments. A chain whose input is absent (a smaller card, a missing MIDI device) is kept,
dormant.

* `input.host {first, count?, open?}` or `{midi, open?}` — the host of an input's chain, made if there is none (an empty
  chain is not written to the file). `open: true` (the default) mounts it and holds it mounted; `open: false` lets it go
  (unmounted again unless the input is heard; the plugin states are kept). Answers `{host_id, kind: "audio" | "midi",
  mounted, live, plugins, instrument}`. `plugin.add` or any `plugin.*` edit on an audio host opens it too, and it stays open until
  `input.host {open: false}`. A MIDI host carries the instrument AND the FX behind it (order [instrument, FX], proved by measure):
  `plugin.list` shows its `instruments` and its FX, the instrument is set with `input.set_instrument` or dropped
  (`plugin.drop`), the FX go through `plugin.add` / `plugin.drop` like any host's. `fx_count` is in the answer. `plugin.list` of an input host carries `is_input_host`.
* `input.set_instrument {midi, identifier|name, format?}` — puts an instrument on a MIDI input (replacing any; the FX behind it stay). `bad_params`
  for a plugin that is not an instrument. One undo point. Answers `midi_inputs` like `input.list.midi_inputs`.
* `input.remove_instrument {midi}` — takes it off; the input stops being heard (its FX stay in the chain). One undo point, none without one.
* `input.monitor {midi, on}` — hears a MIDI input through its instrument (the card form is above). `invalid_state` without
  an instrument. Not saved, not in the undo; ends with a new project or an opening.
* `input.list` — `record_inputs[]` gain `host_id` (null without a chain) and `fx_count`. `input.list.midi_inputs` —
  `{midi_inputs, zones, dormant_chains}`: `midi_inputs[]` is `{id, name, virtual, enabled, computer_keyboard, heard, instrument,
  host_id}` per device (`computer_keyboard` is true for the computer keyboard's input, listed second after "All MIDI Ins";
  `instrument` is the plugin's name or null; `heard` is true only while monitored AND an instrument is there; `fx_count` the
  FX behind it; `monitor_gain_db` its listening level),
  `zones` the MIDI recording zones, `dormant_chains` the chains whose device is not there (`host_id`, `midi_input`,
  `instrument`).
* `rec.drop` — **the drop rule (3 November 2026)**: a chain is COPIED only by the gesture of dragging an input and dropping
  it, never by recording and never by the synoptic's source menu. A zone CREATED from an input that carries FX (card input) or
  an instrument and the FX behind it (MIDI input) starts with an independent copy of it: new ids, the live state (the model's
  when the chain is not mounted), no parameter link, a FX link bin flattened to its plugins. An EXISTING group that is
  ENTIRELY empty (no child, no instrument, no FX, no send) takes the copy too (`outcome: "assign"`, the source is set AND the
  chain copied); a group that holds anything keeps its chain and only its source changes. `assign_source` (the menu) copies
  nothing. The answer says so in `inherited` `{fx, instrument}`; absent when nothing was taken. The input itself is unchanged.
  The copy is worked out before the undo point, so a re-drop of the same source on a still-empty group copies again.
* `input.strip {first, count?|midi, open?}` — the RECTANGLES of the Inputs tab and their popup. With an input and `open` true
  (default) opens that input's popup as a click on its rectangle does (the chain is held mounted while it is open, a popup
  open elsewhere closes); `open: false` closes it; no input: only reads. Answers `open` (the open popup's input or null),
  `host_id`, `mounted` and `strips` `[{kind, first/count or id, name, selected, open, badges}]` (`badges` are the sound
  list's: fx, fxLink, sidechainReception; a lone instrument has none). `invalid_state` for a card input the tab does not
  list. Not saved, outside the undo.
* **Dragging an instrument (3 November 2026).** `plugin.drop` / `plugin.drop_at` with an instrument from a MIDI input's host:
  it MOVES by default and COPIES with `mode: copy` (⌥). It goes to a MIDI clip, a group the rule allows (`GroupInstrumentRule`),
  or another MIDI input (it replaces that one's instrument, its FX stay). Moving it off an input also cuts that input's
  listening (`takeInstrumentOffInput`). Refused: onto a stem / bus, an audio clip, an audio group, an audio input, the same
  host; and always `an input's chain does not change during a recording`, `this input is not on the card now`, `this MIDI
  input is not here now`. Drops of plugins on an input's rectangle go through the same door (`PluginStripDropDelegate`, shared
  by the stems and the inputs, which refuses an input being dragged); `dry_run` and `outcome` carry the reason.
* **Input groups (`input.group.*`, format 59).** Several inputs taken together, saved in `inputChains.groups`, each with a
  COPY of the names, pairs and effects of the list, independent from there. `list`, `create {inputs, name?}`, `selected`
  (⌘G), `ungroup {group}`, `rename {group, first?/count?, name}`, `pair` / `unpair {group, first}`: one undo point each,
  refused during a recording except `rename`. `monitor {group, first?/count?|midi?, on}` and `set_monitor_gain {…, db}`: with
  no input, the group itself; not saved, nothing is heard until asked. `host {group, first?/count?|midi?, open?}` gives the id
  `plugin.*` and `instrument.*` take. An input is heard through its own chain, then its group's, then the Main.
  `rec.drop {input_group, lane, time}` drops the whole group on ONE lane (a group with its effects, one zone per input);
  with `inputs`, only those. Over an existing group: `inputGroupOnGroup`. `rec.arm` / `rec.monitor` on a group that only holds
  zones act on them. `input.strip` takes `group` too.
* `input.set_monitor_gain {midi, db}` — the same listening level for a MIDI input: an ObjGain after its instrument and its
  FX (the "listening" gain is remembered by identity, the user's gain stages are ObjGains too). −24…+24 dB, hearing only,
  NOT saved. `monitor_gain_db` in `input.list.midi_inputs`.
* `debug.input_host {op, ...}` (DEBUG builds) drives the ENGINE's input chains directly (register / unregister / live /
  add_plugin / set_instrument / remove_instrument / level reads), without the model, the undo or the file — it is what
  `tools/scenario_input_chains.py` uses for the engine-level cases. `debug.transport_loop {start, end, enabled?}`
  (DEBUG) sets the transport's loop region on the view-model, since the public API has no door onto it.

**The computer keyboard as a MIDI input.** « Computer Keyboard » is an ordinary MIDI input of the engine (a
virtual device created ONCE at launch, always listed — `input.list.midi_inputs` marks it `computer_keyboard: true`, its `name` is
localised, its `id` is `vmidiin_<hash of the constant internal name>`, stable from one launch to the next). It is armed, dropped on
the timeline, recorded, given an instrument (`input.set_instrument`) and heard (`input.monitor`) like any other. It is NOT fed by
"All MIDI Ins" and does not feed it. What is specific is the MODE: while it is on, the key monitor turns the letter keys into
notes on that device (velocity 100, channel 1). The mode is a flag of the app — it never changes the engine's device list — off at
launch, kept across tabs, not saved, not in the undo; there is deliberately no keyboard shortcut for it (a button on the input's row in the Inputs tab, none in the transport
bar since 4 November 2026). Keys are read by PHYSICAL keyCode (AZERTY home row: `q` C, `z` C#, `s` D, `e` D#, `d` E, `f` F,
`t` F#, `g` G, `y` G#, `h` A, `u` A#, `j` B, `k` C+1, `o` C#+1, `l` D+1, `p` D#+1, `m` E+1); `w` / `x` move the octave down / up
(base MIDI note under `q`: 60 = "C4" at launch, 0…108 by 12). With any of ⌘ ⌃ ⌥ ⇧ held a key is not taken, so while the mode is on
the tool keys are `⇧S ⇧F ⇧E ⇧P ⇧T ⇧M` and the loop is its button or `⌘L`. A plugin window in front is served AFTER the
computer keyboard for these keys only (our text fields, a plugin editing text and the plugin browser win over it). The
note-off is read from a table filled at the press, so an octave change never hangs a note; `allNotesOff` runs when ⌘ appears, the
app resigns, the mode goes off, the monitor goes away and on a tab switch.
* `midi.keyboard.status` — `{on, octave, octave_name, held: [{key_code, note}], device_id, layout_family, layout_name}`.
  `layout_family` is `"azerty"`, `"qwerty"` or `"qwertz"` when the physical Q W E R T Y keys type one of them, else null; `layout_name`
  is what the input is named after in the interface — the family's title, else the system's localized layout name, null when
  neither is known. They depend on the machine (read by `KeyboardLayoutWatcher`, refreshed when the layout changes in the menu
  bar) and are never part of a project. The input's internal name (`Computer Keyboard`) does not change.
* `midi.keyboard.set {on}` — the mode (the transport button's twin). Off releases every note. Answers the status.
* `midi.keyboard.octave {base | delta}` — exactly one: `base` the MIDI note under `q` (a multiple of 12, 0…108; `bad_params`
  otherwise), `delta` a number of octaves (clamped). Answers the status.
* `midi.keyboard.key {key_code, down?, repeat?, flags?}` — one PHYSICAL key through the SAME router as the monitor
  (`ComputerKeyboardMap.route`), so a headless test proves the routing the hand gets (not the monitor's own early exits: text
  field, plugin browser, plugin window — those need a window). `flags` is a list of `cmd` `ctrl` `alt` `shift`. Answers
  `decision` (`note_on` + `note`, `note_off` + `note`, `octave` + `octave`, `swallow`, `pass_through`) with the status fields.
  `pass_through` is also the answer while the mode is off. The note reaches the device: `input.levels.midi_activity` shows
  velocity 100 on it.

* `input.levels.midi_activity` — the meter of a MIDI input's row. `activity[]` is `{id, name, velocity, instrument_level}` for the
  inputs that played a note since the PREVIOUS call (`velocity` the loudest note-on, 0…127; reading clears it);
  `instrument_levels[]` is `{id, name, instrument_level}` for EVERY input that carries an instrument. `instrument_level` is the
  level (0…1, the VU scale of the plugin cards) at the OUTPUT of the input's instrument — before its FX and the listening
  gain — and is **0 while the input is not heard** (monitor off) or silent. It reads **while the transport is
  stopped** too: an input's hidden track is live whatever the transport does (the cards of a signal view stay at 0 while it is
  stopped, as before). The call asks the engine to measure those instruments (measuring owner `api.midi_activity`, kept), so the
  FIRST call answers 0: poll. Reading empties the engine's peak hold.

**Group instruments.** A GROUP can carry an instrument (`instrument.set` / `instrument.remove` accept any eligible group,
beside a MIDI clip): it plays the notes of the EMPTY MIDI clips below it (a MIDI clip with no instrument of its own), a
recorded take included. The rule (`GroupInstrumentRule`, one source for the hand and the API): below an instrument group
there is no audio clip, no consolidated instance, no aux, no second instrument, and an audio input cannot be assigned to
the group. Every gesture or command that would break it is refused WHOLE before its undo point, with `invalid_state`
and `details.reason` (`audioChild`, `auxChild`, `childWithInstrument`, `consolidatedChild`, `audioInput`,
`insideInstrumentGroup`). An empty clip is muted natively (`object.get`: `engine_midi_muted`), and `instrument_host` /
`instrument_state` say who plays it; its FX are compiled but disabled on the engine side. Consolidating an empty clip or a
sub-group under a host is refused (`consolidatedChild`).
**MIDI takes through a loop (session format 37).** `object.get` of a MIDI clip says `midi_sequence {id, offset_beats}` when the clip is a
TAKE of a recording made through a loop and has not been edited since: the clip's `notes` are only its WINDOW of the shared
sequence (the sequence's notes that BEGIN in `[offset_beats, offset_beats + length)`, rebased on the clip), and `object.trim` /
`object.resize` resolve that window again — pulling an edge out reveals the capture's notes there, pushing it back hides them. The first
edit of the notes (`midi.add_note`, `midi.update_note`, `midi.delete_notes`, `midi.transpose`, the piano roll) drops the field: the clip is a
classic one from then on. The field is absent for every other clip. In the file: `midiSequences` (the sequences a clip still names) and
`midiSequence {id, offsetBeats}` on the takes.
* `rec.assign {group, first?, count?}` — gives a group its input, or takes it away when `first` is
  absent (which disarms it). `invalid_state` for a group that cannot record, and while a recording is
  under way. One undo point.
* `rec.set_take_mode {group | groups: [uuid], mode: "mute" | "add"}` — the take mode of the zones (saved,
  format 34; absent = `mute`). `mute`: the audible previous takes are muted at the press; `add`: nothing is
  muted. In both modes the new take lands on the TOP lane and the previous ones move down one lane.
  `bad_params` (mode/group missing), `not_found`, `invalid_state` (not a recordable zone) — nothing changed
  then. One undo point, none when nothing changes. Accepted while recording: counts from the next take.
* `rec.arm {group | groups: [uuid], on}` — arms or disarms. With `groups`, the ids that cannot change
  state are skipped and listed in `ignored`; `invalid_state` only when none could be armed. SESSION state: not saved, not in the undo, forgotten by a
  new project or an opening. `invalid_state` when the group has no input, when its input is not on the
  card (or the inputs are closed) and for a group that cannot record. Several zones can be armed, on
  the same input too.
* `rec.disarm_all` — no parameter: every recording zone becomes not armed (what Esc does in the timeline). Answers `rec.status`;
  the same answer when nothing was armed. Allowed WHILE recording: the take in progress finishes normally (the zones it records
  are frozen at the press), the next one starts with nothing armed. SESSION state, no undo point.
* `rec.monitor {group | groups: [uuid], on}` — plays the zone's input (audio or MIDI) live through the group's own chain
  (FX or instrument, volume, pan, stem, Main), heard only while the playhead is inside the group, playing or stopped.
  Independent of `rec.arm`, `input.monitor` and what is recorded. Same refusals and `ignored` as `rec.arm`; SESSION state, no
  undo point. `rec.status` gives `monitored` (the zones) and `monitored_live` (those the engine is feeding).
* `rec.status` — `zones` (`id`, `name` — the input's name while the zone has no typed name —, `input`, `input_present`,
  `recordable`, `armed`, `input_prefix` — the input's name when the zone has a typed name, else null —,
  `take_mode`), `armed` (ids
  armed AND still able to record), `can_record` (the transport's record button is live: something
  armed and a saved project), `project_saved`, `recording` (a recording is under way),
  `recording_start` (the instant of the press on the timeline, null otherwise), `progress` (while
  recording, the red blocks the timeline draws: `{group, lane, start, end, current, pass}` — `lane` the
  display lane the take will land on (the TOP lane of the zone, which is EMPTY while recording: since the press the zone's
  previous children are one lane down, and one more for every finished pass of a loop, inside the undo point of the press;
  the zone's own row when it is closed); `start`..`end` the part of the zone's window between the press and the playhead;
  `current` true for the pass being recorded (`pass` = the lap the head is on), false for a GHOST: recording THROUGH a loop
  each finished pass that crossed the window of an OPEN zone with something to push down leaves one, on the lane it will
  have at the stop (pass `i` of `L` finished on top + `L` - `i`), only on rows the zone reserves; a zone the head has not
  reached has no current block; the current block restarts at the start of each pass; `live_notes` / `live_peaks` count what the
  block draws inside itself so far — the notes played on a MIDI input / the loudness points of an audio one, for the pass the
  block stands for: a SIMPLIFIED picture at 30 Hz (the peak of each tick, not the file's waveform), never touching the recording),
  `lap` (recording through a loop: how many times the head has
  jumped back since the press, 0 otherwise — the passes so far are `lap + 1`), `pass_start` (where the pass that runs began on
  the timeline, null when not recording or the recording clock is not anchored yet) and
  `last_takes` (the takes of the last recording, below).
* `rec.start {seconds?}` — the transport's record button. Stopped: plays AND records from the cursor (or
  from `seconds`); playing: punches in at the current position (the graph is not rebuilt). It records the
  inputs of the ARMED zones and compensates
  the latency of the card and of the graph. ONE 32-bit float WAV per input and per take, at the card's
  rate, in `<project>/samples/rec/` (`Name YYYY-MM-DD HH-MM-SS.wav`, " (2)" for an input of the same
  name), shared by every zone armed on that input. `invalid_state` when nothing is armed, the project is
  unsaved, the inputs are closed or a recording is already under way. The previous takes the new one will
  replace (the unmuted children crossing a zone's window) are MUTED AT THE PRESS, before the engine
  starts, in the undo point of the take — except when the press is already past the window's end; a
  recording the engine refuses, or that gives no take, gives them back. While it lasts a tab switch,
  `tab.new`/`tab.open`/`project.new`/`project.open` are refused, so are `input.pair`/`input.unpair`/`input.set_pairs`
  (`invalid_state`), `wait_idle` is not idle, and a seek or
  `transport.play` ends it first.
* `rec.stop` — ends the recording and playback; answers like `rec.status`. Each armed zone receives its
  TAKE: a child of the group holding the whole capture, cropped to the group's window with HANDLES
  (`source_offset` points into the file), on the TOP lane, the previous takes moved down one lane, whose unmuted ones that
  cross the window are MUTED whole (already at the press, see `rec.start`; `muted` lists them). A take that
  does not cross the window is created anyway over the whole capture and mutes nothing (`outside_window`;
  the mutes of the press are given back). ONE undo point for the press and the stop together. `last_takes`:
  `{group, object, path, start, duration, source_offset, lane, outside_window, muted, source, notes, pass, passes,
  partial, audible}` (`source` "audio" / "midi"; `notes` the notes of a MIDI take, `[]` for audio).
  **Through a loop** (engine patch `0050`; the loop is kept under the recording; the public API has no door onto the loop, the DEBUG-only
  `debug.transport_loop` is what the scenarios use, and a loop edit made while recording is applied to the engine at once): the file stays ONE per input, and the zone receives ONE take per pass that crosses its window
  (`pass` 0 = the first, `passes` how many there were, `partial` the pass the stop cut short — kept —, `audible`
  false for the takes laid down muted: in "mute" mode only the LAST crossing pass is heard, in "add" mode all are).
  The takes differ by `source_offset` only (no `_take_N`, nothing is cut); the newest is on the top lane and every
  older child goes down one lane per take. A zone the loop never crosses keeps the out-of-window rule (ONE take over the last pass,
  `outside_window`, nothing muted). A loop shorter than 250 ms counts for none (linear recording). The group's window never
  grows. **MIDI**: the takes of a MIDI zone look through ONE shared sequence (below, `midi_sequence`); a recording in one pass makes none.
  **One undo point PER PASS** (a pass that gave at least one take, across every zone; 16 at most, the earliest merge into the
  first): `edit.undo` takes the LAST pass away only and leaves the zone as it was when the pass before was the last one (that pass
  on the top lane, audible again in "mute" mode); the next one does the same with the pass before; the file / the MIDI sequence
  stays, so the remaining takes can still be pulled out into it. A recording with one pass (or a zone whose take lies outside its
  window) is ONE point. The loop is never in the undo. **`edit.undo` and `edit.redo` answer `invalid_state` while a recording is
  under way** (the recording counts on the stack not moving; ⌘Z only beeps).
  `invalid_state` when not recording. A change of the card (rate, buffer, device) during a recording, and
  the application quitting, end it the same way: the files are kept and the takes land in the project.
  Calibration (virtual card, loopback): the impulse comes back to the SAMPLE (error 0, +-1 accepted in the
  scenarios; engine patch `0047`), at every buffer size, cold or punched in, also with a latency plugin on the Main; a recording pressed within
  ~250 ms of a change of declared latency still compensates the previous one (the PDC resync tick).

`tools/test_record_zone_planner.swift` asserts the planner alone; `tools/scenario_record_zones.py`
asserts the zones against the virtual card; `tools/test_record_take_planner.swift` and
`tools/test_record_file_naming.swift` assert the take planning and the file names;
`tools/scenario_record.py` records for real on the virtual card (file, header, content, handles, mute at the
press, red block, lane order, one undo, punch-in, calibration, card change during recording);
`tools/test_record_progress.swift` asserts the red block's span and lane;
`tools/scenario_record_loop_proof.py` (proofs of the loop recording against the stock engine: journal, punch-in, rebase, MIDI cost),
`tools/scenario_record_loop_undo.py` (one undo per pass, audio and MIDI, "mute" and "add", no undo while recording),
`tools/scenario_record_loop_midi.py` (MIDI takes through a loop: partition of the notes, mutes, one undo per pass, the window following the
edges, detachment on edit, format 37, orphan sequences), `tools/test_record_loop_planner.swift` and
`tools/test_midi_sequence_window.swift` assert the planners alone; `tools/scenario_record_multi_drop.py`
asserts the drop of several inputs.
The keyboard shortcut ⌘⌥R (provisional) is the record button; ⌘R stays "rename".

`audio.status` gains `input_channels` (the number of input channels OPEN; 0 while closed) and `inputs_separate` (the
inputs listed under the output device's name belong to ANOTHER device — AirPods; the Inputs tab then shows a message
in place of its *Enable inputs* button; also in `live`, and in `input.list`).
Changing the output device closes the inputs; a rate or buffer change keeps them.

**Settings.xml.** The inputs are on demand, so the engine's property storage never reads or writes
the `wavein` items, and strips the input attributes (`audioInputDeviceName`, `audioDeviceInChans`)
from the saved device setup: a launch always starts with the inputs closed, whatever a previous
run left. An `audioDeviceName` from an older file is read as the OUTPUT name.

Built app: the entitlement `com.apple.security.device.audio-input` and `NSMicrophoneUsageDescription`
(localised: en/fr/es, `Resources/InfoPlist.xcstrings`) are what let the hardened runtime ask.
`tools/scenario_inputs.py` asserts the family against the virtual card (a sine at 0.5 reads about
-6 dB, silence below -90 dB, a loopback of the bip reads its peak); `tools/scenario_input_monitor.py`
asserts the names, the pairs, their round trip through the project file and the monitoring (the
Main's level through `stem.level`).

#### An input card other than the output card (`audio.devices.inputs`, `audio.set_input_device`)

The inputs are taken from the OUTPUT card unless another card is CHOSEN. The choice is a CoreAudio UID (a name is not an
identity: two identical interfaces, or the two halves of a pair of AirPods, share one) and is only a choice while the inputs
are closed: it is used when they open.

* `audio.devices.inputs` — `{inputs: [{uid, name, channels, same_as_output, selected}], input_device}`, re-read from the
  system. The output card's own entry is `same_as_output` (choosing it is choosing `null`). The engine's private aggregate
  is never listed. Under `--virtual-audio`: the virtual cards.
* `audio.set_input_device {uid?}` — chooses the card; `null` or the output card's UID = the same card. With the inputs
  open they are closed and opened again on the new card. `invalid_state` for an unknown UID, while a recording is running,
  or when the new card would not open (the previous choice is then kept in the engine as the failed one:
  `inputs_state` says `failed`). It NEVER writes the user's remembered choice (`pref.inputDevice`): the menu does, a script
  must not.
* `audio.status` (and `live`) gains `input_device` (`{uid, name}` or `null`), `inputs_state` (`closed`, `stabilising`,
  `open`, `failed`) and `inputs_message` (why, after a failure). `inputs_separate` keeps its meaning (the output card's
  inputs are another device) even when a microphone can be named for them.

**One device for the engine.** When the input card is not the output card, the engine builds a PRIVATE aggregate device
(`objekat/Shared/OBJAggregateDevice.h`): the input card first (so the input window is `[0, N)`), the output card as the
master clock, the input card drift-compensated. JUCE sees ONE CoreAudio device, so its own combiner is never involved. The
aggregate is invisible: the output card's name is what every list, `audio.status`, the title bar, the channel names and
`Settings.xml` carry (the file never learns it), and the recording's card signature uses the REAL UIDs. Leaving it
(`input.disable`, choosing the same card, changing the output, the card disappearing) restores the output card alone.

**The frequency is the output's.** The input card aligns on the project's rate (it is asked to move to it) or the choice is
REFUSED, with a message naming both rates ("X does not offer 48000 Hz, the rate of the output card (it runs at 44100 Hz)"),
never the other way round and never a resampling nobody asked for. A CoreAudio nominal rate belongs to the card for every
application: this costs what the output's own change costs.

**Bluetooth microphones.** Opening the microphone of a headset flips it from music to the call profile: CoreAudio retires
and republishes its devices and changes its rate in bursts. A Bluetooth input therefore goes through a state machine
(`closed -> stabilising -> open | failed`, pure, `objekat/Shared/OBJInputCardPolicy.h`): a throw-away IOProc provokes the
switch, the machine waits for 1 s without a change of the device list, of the rate or of the channel counts, and gives up
at 6 s (`failed`, with the message the interface shows).

**A card that goes away.** Absence is judged BY UID, once the system's list has been stable for a second (`OBJAbsenceJudge`:
a headset republishes its devices when its profile changes). The inputs then close; a running recording is ended with its
take KEPT (one notification); the choice goes back to the output card's own and the remembered preference is reset. Nothing
switches back when the card returns. The output card disappearing keeps the input choice.

Asserted by `tools/scenario_input_device.py` (phases A-E on the virtual cards: the choice, the Bluetooth burst, the
`splitin` sibling, the disappearance, the inputs following an output change), `tools/test_input_card_policy.cpp`,
`tools/test_aggregate_device.cpp`, `tools/test_coreaudio_probe.cpp`, and on REAL cards, under the state guard,
`tools/scenario_input_device_real.py`. **The guard**: any test that touches real cards runs as
`tools/audio_state_guard.py run -- CMD`, which snapshots and restores the cards' rates, the system defaults, the
preferences and `Settings.xml`. What none of it can prove: the signal through the aggregate (the microphone permission is
the user's), the latency, and the behaviour of real AirPods.

### The diagnostic journal (`diag.*`)

A text journal meant to be READ AFTER THE FACT — by Claude — when the app has crashed or something went wrong.
**Off by default** (`pref.diagnosticLog`, menu OBJEKAT ▸ Diagnostic ▸ Journal de diagnostic, immediate effect; or
`--diag-log` for one launch). Off, a call costs the reading of one integer and the message is not even built;
on, one line costs a median of ~3 µs (`debug.diag_flood`, Debug build). **The app only WRITES**: the journal, the
`CRASH` line, the session's meta. It prepares nothing at the next launch and never alerts; everything that interprets
a dead session lives in `tools/diag_latest.py`, run by hand when the user says "look at the last crash".

Files, under `~/Library/Logs/Objekat/` (its `README.md` explains itself):

| path | content |
|---|---|
| `sessions/<date>_<time>_pid<N>.log` (+ `.log.1`) | the journal of one run |
| `sessions/<date>_<time>_pid<N>.meta.json` | pid, start, version, project, `clean_exit` (false until the run ends normally) |

A line: `HH:MM:SS.mmm +seconds CAT message` (`+seconds` since the session start; UUIDs cut to 8 characters; a message
is one line, at most ~4 KB). Categories: `PROJ` (open / save / new / tabs), `KEY` (shortcuts — never the text typed in a
field), `MENU`, `MOUSE` (clicks with the view hit; wheel and pinch as ONE start/end with their sum), `EDIT` (an undo point
was pushed: `function File.swift:line` of the gesture, thanks to the defaults of `pushUndo`), `UNDO`, `API` (`name {params}`
BEFORE the command runs — a command that crashes the app is the last line — then `name → ok|erreur … ms`), `TRANS`,
`PLUG` (add, editor, and the bridge's instance creation / state restore), `AUDIO`, `TE` (every message of the engine),
`DLG`, `ISSUE "note"` (a reported problem), `CRASH`, `EXIT`.

How a crash is caught: `SIGSEGV/SIGBUS/SIGILL/SIGTRAP/SIGABRT/SIGFPE` handlers that only call `write()` (the line
`CRASH signal …` and the raw return addresses), then restore the previous handler and re-fault, so macOS still writes its
`.ips`; an Objective-C exception adds `CRASH objc_exception name= reason=` and its stack (AppKit REPLACES the
uncaught-exception handler when the launch ends, so it is put back, chained, afterwards). `SIGTERM`/`SIGINT` are
`EXIT external`, not crashes.

| command | |
|---|---|
| `diag.status` | `enabled`, `root`, `log` (the session file, null while off). Nothing else: no crash list, no pending reports. Not journaled itself |
| `diag.tail {lines, since}` | the last lines of THIS session (rotated file included); `invalid_state` while off. Not journaled itself |
| `diag.mark {note}` | the script door of "Signaler un problème…" (⌃⌥⌘I): ONE `ISSUE "note"` line, nothing else; `invalid_state` while off |
| `diag.set_enabled {on, persist}` | turns it on/off for this run; `persist: true` also writes the preference |
| `debug.crash {kind}` | **Debug builds only.** A REAL crash: `segv`, `abort`, `objc_exception` (raised on a background thread: on the main one AppKit swallows it), `swift_fatal`, `stack_overflow`. Leaves a real `.ips` in `~/Library/Logs/DiagnosticReports`: one try per kind, never in a loop |
| `debug.diag_flood {lines, width}` | **Debug only.** Writes N lines and answers `median_us`, `p95_us`, the file counters |

**Reading it — `tools/diag_latest.py`** (stdlib, run by Claude):

| call | |
|---|---|
| `diag_latest.py` | the newest abnormal session OR session holding an `ISSUE` line, in full: header, `CRASH` lines, `ISSUE` lines (with the 12 lines before each), the system report, the tail of the journal |
| `diag_latest.py list [-n N]` | recent sessions: `ok` (clean exit), `alive`, `CRASH/<signal>` (a `CRASH` line), `ABNORMAL` (meta `clean_exit:false`, pid gone or reused, no `EXIT`: kill -9, force quit, power cut), `ISSUE×n` |
| `diag_latest.py show <session>` | one session: its name, its pid, a part of its name, or `latest` |
| options | `--lines N` (tail, default 40), `--minutes M` (the last M minutes of the session instead), `--oslog` (adds `log show --predicate 'processIdentifier == PID'` over the session's window), `--json`, `--dir PATH` |

The system report is looked up by pid in `~/Library/Logs/DiagnosticReports` (exception, signal, the 20 first frames of
the faulting thread, the Objective-C exception's stack): macOS writes it asynchronously, up to a minute after the crash,
and a kill -9 leaves none — the output says so. Rotation (the app's): 20 MB per session file, 30 sessions, 300 MB.
Asserted by `tools/scenario_diag_log.py` (headless, `--diag-dir` on a temporary folder; the five `debug.crash` kinds are
real crashes, one each; a missing `.ips` is reported, not failed). **Not covered**: the menu and the note alert on
screen, and the local `NSEvent` monitors (keys, clicks, wheel) — they only exist with a window.

### Export

`export.run` returns a `job_id`: the render runs on its own thread, and `job.wait` closes the
loop. Its defaults are **not** the window's — MP3 44.1 kHz over the whole project, where
it offers WAV 48/24. The window serves to deliver, the API to check quickly.

`export.run`'s `format` is `mp3` (default), `wav` or `flac`. FLAC is lossless but **integer** (16 or 24 bits,
`bit_depth` as for WAV, dithering likewise): unlike the 32-bit float WAV bakes it has no headroom, so anything
the mix does above 0 dBFS is clipped in the file. The engine renders a FLAC export as a WAV of that depth (the
file in progress is a growing WAV, so `export.preview`'s `audible_seconds` grows as for a WAV export and the
listening works during the render); the WAV is then converted to FLAC, read back and compared sample for
sample, and deleted — the same road as the MP3. `export.regions`' `format` accepts the same three.

`format: "mp4"` or `"mov"` exports a **video** when the project shows a picture (`bad_params` otherwise). An mp4 is
in H.264 or H.265 (`video_codec: "h264"|"h265"`) with AAC, at half, once or twice the usual bit rate
(`video_quality: "light"|"normal"|"high"`); a mov is in ProRes (`prores: "lt"|"422"|"hq"`) with the mix in 24-bit
PCM, sample for sample. `width` + `height` (16 to 8192, made even) and `fps` (1 to 120) set the frame, brought back
beyond and said in `limited`; without them, those of the first picture of the RANGE. A picture of another shape is
fitted, black around. The engine renders the mix as a
WAV first (`phase` `rendering`), then `phase` `video` composes every frame through `video.layers` — the same
resolver and the same composition as the preview and `video.render_frame`, so fades, mute and image effects
come through — and writes it with the sound (`sample_rate` 44100 or 48000 in mp4; AAC 256 kb/s stereo). Frame `n` shows
the timeline at `start + n / fps`. The pixels are encoded for a BT.709 file read with macOS's 1.961 gamma, so the
file re-imported renders what `video.render_frame` renders. `export.cancel` stops it and deletes the partial
file. In the export queue its image is frozen with the copy of the project, when it is added.

**`object.render_isolated {id, path, start?, end?, sample_rate?, bit_depth?}`** renders ONE object — just the
object — into a wav — or a flac when `path` ends in `.flac` (integer, 16 or 24 bits; the `job.wait` result then also carries
`peak_linear` and `clipped`, the level handed to the writer, since a FLAC cannot hold more than 0 dBFS)
(asynchronous: a `job_id`, then `job.wait`). The file carries everything that belongs to the object (its
own plugins, gain and pan, fades, window, speed; its content for a group or MIDI object) and nothing around it:
not its parent groups' chains, not the stem or the master, no aux or sends. Laid back at the same `start` as a
bare clip, it is iso with the object as it sounded alone. Unlike a consolidation bake, the object's own fader and
fades stay active in the render. The range is written to the sample (no tail margin; default: the object's own
span), 48000 Hz / 24-bit by default, no dither. The audibility is the live graph's: put the object in direct solo
first if it may be muted. `invalid_state` for an aux or an infinite bus.

The API **neither reads nor writes** any preference. The window, for its part, picks up the settings of the last
manual export: if a command inherited them, a script's result would depend on what was
ticked the day before. And symmetrically, a script rendering a check MP3 has no business changing what
the window will offer next (`runExport(_:persistingPreferences:)`).

Since 2026-08-18, the window starts from the **same defaults**: MP3 44.1 kHz, 320 kbit/s. That only
concerns the first export — after that, the last format kept takes precedence.

**Everything the window sets, the API sets.**

| window | command |
|---|---|
| Span: The whole project / IN–OUT / Regions | `range: "project"` (default) / `"inout"` / `"regions"` (`scope` is an alias) |
| The IN and OUT fields | `start` / `end` |
| The Time / BPM unit selector | the shape of `start` and `end` (see below) |
| Format | `format` |
| Quality of a video | `video_codec`, `video_quality` (mp4), `prores` (mov) |
| Size and rate of a video | `width`, `height`, `fps` |
| Rate | `sample_rate` |
| 16 / 24 bits | `bit_depth` (WAV) |
| Dithering | `dithering` (WAV) |
| Location + Name | `path` (regions scope: the folder, `folder`) |
| Render in the background | `background` |

`start` and `end` accept the three notations of the window's fields, told apart by the number
of colons: a **number** means seconds, `"1:30,5"` is a clock time, `"3:1:0"` a
**bar:beat:tick** position converted at the project's tempo. Refusing the string would force every
musical script to redo that conversion in its own corner — that is to say, to get it wrong one day.

Giving `start` and `end` imposes the span **without touching the IN/OUT markers**. The window, for its part,
moves them as soon as you type in its fields: `set_markers: true` reproduces that behaviour when
it is really wanted. The default stays the opposite — a script has no business leaving traces in the
project in order to produce a file.

Two of the window's settings have **no** equivalent, and deliberately so: the Time/BPM selector
is only an input unit (it changes nothing in the render — here it is the shape of `start` that says
so), and the "Choose…" button opens a folder picker, which has no purpose when `path` already carries
the path.

Format constraints, refused with a message that names the values allowed: MP3 knows
only 44 100 and 48 000 Hz and its bitrate is fixed at 320 kbit/s (the window does not set it either);
depth (16/24) and dithering exist in WAV only.

#### The `regions` scope: one file per region

The span selector has a third value beside *whole project* and *IN–OUT*: **Regions**. The window then
lists every region of the project with a checkbox, and the export renders the **master** over each
ticked region's own span — exactly the way the IN–OUT scope renders its range (same engine path, same
format, rate, bit depth, dither and MP3 settings) — into **one file per region**, named after it, in
the chosen **folder**. The "Location" row is the destination folder; there is no name field.

**Which regions.** A region is a marker with a length (`duration > 0`) on a row of the marker band.
Rows that are **hidden** count: hiding a row is a display choice, not a deletion — the picker flags
them with a slashed eye (`lane_visible: false`). Plain markers (points) and the marks an object
carries are not regions for this purpose. They are listed in **start-time order** (a total order: start,
end, the row's place in the band, then the id), grouped by row in the window.

**Which are ticked.** All of them the first time, and a region laid later is ticked too — the state is
kept as the set of *unticked* regions. The ticks live in the session's memory only (not in the project
file, no format bump), and are emptied whenever a project is loaded or a tab is switched to. The window
makes it plain which files will be written: each region is one line (checkbox, output file name with its
extension, the region's duration), a ticked row is lit and an unticked one dimmed, and each marker lane's
header has one all/none button for that lane's regions. The list is read live, so a region renamed,
added or removed while the window is open shows at once.

**File names** (`objekat/Export/RegionExportNaming.swift`, asserted by `tools/test_region_export_naming.swift`).
The region's name, with `/` `:` `\`, control characters and leading dots stripped, trimmed, and cut to
200 bytes (a character is never cut in two). An empty result falls back on `Region <n>` (localised; `n` is the region's
place among ALL the project's regions, so it does not change when another one is ticked). Names that still
collide are left as they are and the export is refused (`invalid_state`, M-EXP-13); the comparison ignores case and Unicode form, because
APFS does. Collisions are looked for among the **ticked** regions only — a file that will not be written
cannot collide, so unticking the first "Verse" frees the second. Warnings shown on a row (and
returned as `warnings`): `empty_name`, `duplicate_name`, `file_exists` (a file of that name is already in
the folder). The overwrite question is asked **once** for the whole batch (`dialog policy` applies as
for any export), never once per region.

**The batch.** Regions are rendered **one after the other** — never two at once, and the Edit is not
modified during an export. Each region is an ordinary export job; the batch sits above them and pins the
active document for its whole length (even a render on a copy: every region clones the live Edit afresh, so
`tab.*`, `project.new` and `project.open` answer `invalid_state` until it is over). A region that fails does
not stop the others: the batch goes on, then reports which ones failed. **Cancel** (`export.cancel`, the
window's button) interrupts the region under way and never starts the following ones (`cancelled`); the files
already written stay, and no working file or half-written region is left behind.

| command | what it does |
|---|---|
| `export.regions {format?, folder?, name_template?, sample_rate?, bit_depth?}` | Lists the regions: `id`, `lane`, `lane_name`, `lane_visible`, `name`, `start`, `end`, `duration`, `number`, `selected`, `file_name` (with extension; `null` if unticked) and `warnings`. `format` (default mp3) decides the extension, `folder` (default: the project folder) is what `file_exists` is checked against. `name_template` (default `{region}`, the region's own name, which is what `export.run` writes) names the files — see « Name templates » below — and `sample_rate` / `bit_depth` feed `{rate}` / `{bits}`; the answer carries the `name_template` in its canonical form. Read-only. |
| `export.set_regions {action, regions?}` | `action`: `select` / `deselect` (with `regions`), `only` (ticks exactly `regions`), `all`, `none`, `invert`. Answers `selected_count` and `selected`. `not_found` for an unknown id. The ticks **belong to the project** since session format 41: the unticked regions are saved with it (`exportPrefs.deselectedRegions`) and come back at the next opening; changing them does not mark the project modified. |
| `export.run {scope: "regions", folder?, regions?, name_template?, …}` | Launches the batch. `regions` (marker ids) is used as given and **leaves the ticks alone**; absent, the ticked regions. `folder` must exist (default: the project folder). `path`, `start` and `end` are refused (`bad_params`): each region brings its own span and the files are named after the regions — or by `name_template` (default `{region}`, i.e. the regions' own names alone). `invalid_state` if nothing is ticked, `not_found` for an unknown id, `engine_error` if the launch is refused (an overwrite turned down by the dialogue policy). Answers `job_id`, `destination` (the folder) and `regions` (`id`, `name`, `file`, `start`, `end` — the files to come, resolved once at the launch and frozen), plus `name_template` (canonical) and `unknown_keys` when there are some. `job.wait` resolves when the **whole batch** is over. |
| `export.status` | Gains `batch` while a regions export exists (and until it is cleared): `active`, `total`, `current` (1-based, the region under way; `total` when over), `name`, `file`, `progress` (0…1 over the whole batch), `done` / `failed` / `cancelled`, `cancel_requested`, `folder`, and `results` (per region: `id`, `name`, `file`, `path`, `start`, `end`, `status` = pending / running / done / failed / cancelled, `error`). The top-level `phase` / `progress` / `destination` are those of the region under way; once the batch is over `phase` is `finished` if every region was written and `failed` (with `error` = the summary) if any failed or was cancelled. |

#### Name templates

`export.run` (every scope) and `export.regions` take a `name_template`; `export.name_preview` resolves one
without exporting. A template is a string with `{keys}` in it:

| key | value |
|---|---|
| `{project}` | the project's name (whole; « Export » for an unsaved project) |
| `{region}` | the region's name, or « Region n » when it has none — empty outside the regions scope |
| `{n:02}` | the region's number among ALL the project's regions, two digits (3 → `03`, 105 stays `105`) — empty outside the regions scope |
| `{date}` | `yyyy-MM-dd`, local time, at the launch |
| `{time}` | `HH-mm`, local time, at the launch |
| `{format}` | `WAV`, `MP3`, `FLAC` |
| `{rate}` | `44.1k`, `48k`, `88.2k`, `96k` |
| `{bits}` | `16` or `24` — empty in MP3 |

What one types may use the aliases of the three interface languages (`{projet}`, `{région}`, `{heure}`,
`{fréq}`, `{fecha}`, `{proyecto}`…), case, accents and the spaces inside the braces being ignored;
`canonical` (in `export.name_preview`) is the English form that would be stored. A `{key}` that is not
known is **not an error**: it is kept as typed in the file name and listed in `unknown_keys`; `{n}`,
`{line}`, `{bpm}`, `{version}` are such. A brace with no partner is plain text.

A key with nothing to say disappears, and so do the separators it leaves behind: a *separator* is a literal
made only of spaces and `- _ – — . , ·`; two neighbouring ones become one (the left one is kept), one at the
start or the end goes. So `{project} - {region}` gives `proj` outside the regions scope, and
`{project}_{bits}_{rate}` gives `proj_44.1k` in MP3. A literal holding anything else, like `({region})`, is
never touched. The result is sanitised for the file system (no `/ : \`, no leading dot, 200 bytes), and if nothing is left the default name is taken (the project's default export name, or
« Region n »). Regions that still collide are refused: add `{n:02}`.

`name_template` and `path` both name the file: giving the two is `bad_params`. Without `name_template` the
API names its files as it always did (the project's name; the regions' own names). The panel starts from
`{project}` (a single file) and `{project} - {region}` (regions).

| command | what it does |
|---|---|
| `export.name_preview {template, scope?, format?, sample_rate?, bit_depth?, folder?}` | Read-only. Answers `template` (as given), `canonical`, `unknown_keys`; scope `project` (default) adds `name`, `file_name` and `fell_back`; scope `regions` adds `names`: one entry per **ticked** region (`id`, `name`, `file_name`, `warnings` as in `export.regions`), made unique among them. |

#### The window's memory, per project (session format 41)

What the export window was last used with is kept **for each project** — scope, ticked regions, format, rate,
depth, dithering, the two name templates, the folder, background render, the unit of the IN/OUT fields — under
the project file's optional `exportPrefs` key (every field optional; a build that does not know the key
ignores it and loses it at its next save). It lives outside the undo history and **never marks the project
modified**: the prefs reach the file at the next save. The folder is written relative to the project folder
when it lies inside it (`.` for the folder itself), absolute otherwise; in memory and in the API it is always
absolute. A new project starts with none.

The window opens field by field on: the project's value, else the app's last export (the preferences), else
the defaults — the templates having no app-wide equivalent. A stored scope that means nothing here opens on the
whole project (regions with no region left, in-out with no zone: no marker is ever laid to honour a memory),
and a stored folder that is gone or not writable falls back on the project folder (then the desktop). Under
`--headless` or `--no-recent` the app-wide preferences live in memory (the user's real ones are neither read
nor written), so a scenario is reproducible; `-export.format wav` style command-line arguments are still read.

| command | what it does |
|---|---|
| `export.prefs.get` | Read-only. `stored`: the project's own prefs as they stand in memory (`null` when none; snake_case fields `scope`, `deselected_regions`, `format`, `sample_rate`, `bit_depth`, `dithering`, `project_name_template`, `regions_name_template`, `folder`, `render_in_background`, `time_field_unit`; only the fields that are set). `effective`: the settings the window WOULD open on, computed without opening anything, plus `name` (the file name it would propose). |
| `export.prefs.set {clear?, scope?, format?, sample_rate?, bit_depth?, dithering?, video_codec?, video_quality?, prores?, width?, height?, fps?, project_name_template?, regions_name_template?, folder?, render_in_background?, time_field_unit?}` | Writes those fields into the project's prefs (`clear: true` drops every stored field first); templates are canonicalised (`{projet}` → `{project}`). `scope` is `project`, `inout` or `regions`. `undo: none`, the project is not marked modified. Answers like `export.prefs.get`. |
| `export.run {…, remember: true}` | Launches as the panel does: the settings become the window's next ones (the app's preferences AND the project's prefs), the project is not marked modified. Default `false`: a script's export writes no preference, as it always was. |

The `job.wait` result of an `export.run` carries the same `batch` object. A script never opens a window
here either: `export.run` keeps the export panel, it does not open one, and on an instance with no
interface the picker is state only (`tools/scenario_export_regions.py` asserts no window on the pid).
The scenario also re-reads the written files at 24 bits: each as long as its region, signal where the
master has signal and silence where it has none.

#### Where a render shows itself, and what it shows

`export.panel` opens or closes the export window, and that decides where a render is WATCHED: with
the window open, a **direct** render stays in it — the waveform grows there, the progress runs
along its bottom edge, and one can listen to the file while it is written. A **background** render
closes it and the strip under the transport takes over. Closing the window by hand during a direct
render falls back to the strip too: the rule is one and the same, the strip shows whenever a job
exists with no window to show it in. `export.status` answers `panel_open` for that.

`panel_open` is a **state** — what `export.panel` set, what the strip reads — not a statement
about the screen. `panel_visible` is the reality: `panel_open` AND an interface able to show a
window, so it is always `false` with `--headless` (where `export.panel {open: true}` still sets
`panel_open`, on purpose: the scenarios read the state through it) and equals `panel_open` in the
UI mode. A script that wants to know whether somebody can SEE the panel reads `panel_visible`.

`export.run` **keeps** a window, it never opens one — same doctrine as the plugin editors: an
export driven by a script must not put a window on the screen of whoever is working.

**Bringing the window back onto a running render** (the strip's *Show* button): while a job runs,
`export.panel {open: true}` does not open on fresh settings and does not refuse with "already
running" — it brings the window back onto THAT render. The window then shows the job's own settings
and span (greyed, frozen at the launch), never the active tab's: the render may have been launched
from another one. On an instance with no interface (`--headless`) it only sets the state, readable as
`export.status.panel_open` (with `panel_visible: false`); no window ever appears there (`CGWindowListCopyWindowInfo` on the pid
returns nothing, and `tools/scenario_tabs.py` / `scenario_export_preview.py` assert it). With no
job, or a finished one, `open: true` is the window's ordinary opening on fresh settings.

**The window and the queue** (step 4 of the export rework). The window is 600 pt wide (three cards: Export,
Format, Name and destination) and gains a right column of 340 pt as soon as the queue holds an element: the
queue's own card (state, files, progress, regions of a batch, reorder by dragging a handle, remove, stop the
running one, pause/resume, clear) and, at its head, the waveform of the element that renders. So:

- `export.panel {open: true}` **during a queue element** (running, waiting or paused) is NOT refused any more:
  it opens the window on the active tab's FRESH settings, with the queue column showing the element
  (`export.status.panel_open: true`). The settings are those of a live export and stay editable while an
  element renders; only a DIRECT render greys them. The "Export" button is off while the queue is active
  (help text: add to the queue instead) and "Add to queue" stays available; `export.run` itself is still
  refused (`invalid_state`) while the queue is active — see "Export queue".
- `export.panel {open: true}` **during a direct render** shows that render again (its own settings, greyed),
  as above.
- A queue element renders from its frozen copy and is never "the live job" of the window: the window's
  settings, range fields and the "Export" outcome icon read the live job only (`ExportJob.rendersFromSnapshot`
  / `queueItemID` tell them apart).
- With the window closed, the strip under the transport also shows a **paused queue that still holds waiting
  elements** (no element rendering): *Show* opens the window, *Resume* resumes the queue; a running element
  carries `· queue: N waiting`.

**Looking at the window with no hand.** `view.snapshot {region: "sheet", appearance?: "light"|"dark",
method?: "cache"|"layer", path}` writes a PNG of the SHEET attached to the document window (the export window),
whole, whatever its place on the screen; `appearance` draws it in that appearance whatever the system's (the
sheet's own is put back afterwards), so one run shoots both. `invalid_state` if no sheet is attached, `bad_params`
for `method: "window"` (a sheet is not a region of the window). It needs a UI instance (`--headless` has no
window: `invalid_state`). `tools/shoot_export_panel.py <socket> <folder>` drives the whole set of states (idle,
IN–OUT in BPM, regions, an unknown template key, a paused queue, a running queue element, a direct render) in
both appearances and lists the pictures with the sheet's size in `shots.txt`; it is a tool for the human's eye,
asserts nothing and is never part of the suites.

`export.status` (and the result of `job.wait` on an `export.run`) carries `project_name` — the
project the render was **launched from**, frozen, so it still says so after the hand has moved to
another tab — and `background` (the regime).

**Tabs and exports.** A render on a **copy** (`background: true`) owns its own Edit once it is under
way: `tab.new`, `tab.select`, `tab.open` and `tab.close` all work while it renders, and it finishes
as if nothing had happened (the file is the same sound, sample for sample, as one rendered without
moving — asserted by `scenario_tabs.py`). Two cases pin the document in front and answer
`invalid_state`, for `tab.*` **and** for `project.new` / `project.open` (which tear the active Edit
down exactly as a switch does): a **direct** render (it reads the live Edit end to end) and the
`preparing` phase of any render (the clone is being made; a switch slipping in before it existed would
have the wrong project cloned).

`export.preview` reports what the window draws, read from the engine and from the file rather than
from the display's own cache:

| field | what it says |
|---|---|
| `peaks_filled` / `peaks_total` | how far the waveform has grown. The engine taps every rendered block (`OBJEngineCore.exportPeaks`); the buckets are a fixed resolution over the whole range, so the memory does not depend on the length. |
| `peak_amplitude` | the loudest sample seen so far, 0…1. It is the FILE's own peak — that is what makes the drawing checkable. |
| `audible_seconds` | how much can be listened to right now. |
| `rendered_duration` | the range being rendered, frozen at the start. |
| `source` | the file being listened to: the render's temporary wave, then the final file. |
| `output_device` | the sound card the listening goes out on, READ BACK from the listening engine's own AudioUnit (`null` if unreadable). It is OBJEKAT's card — the name `audio.status` publishes — not the system's default output; a name that cannot be resolved falls back on the default output, said in the log (`[EXPORT-AUDITION]`). |

`export.preview` also takes an optional `listen` (bool): `true` starts the listening from the start
of the range, `false` stops it — the machine's door onto the listen button, and it **really plays**
on the card. If OBJEKAT's card changes while one listens, the pass stops, is reconfigured on the
new card and resumes at the same position. `tools/scenario_export_preview.py` compares
`output_device` with `audio.status.device` whenever a device is open, and skips that block when
none is (`--no-audio`).

**Under `--virtual-audio`, the export audition still sounds on the REAL card.** The listening runs on its
own `AVAudioEngine`, outside the engine's `AudioDeviceManager` where the virtual card lives; it cannot
resolve the name "OBJ Virtual", falls back on the system's default output (said in the log,
`[EXPORT-AUDITION]`), and `output_device` then names that real device, not the virtual one. So a scenario
run on the virtual card must not call `export.preview {listen: true}` (it would play out loud), and
`output_device` can differ from `audio.status.device` there. Nothing else of the virtual card leaks: this
is the only audio path that bypasses it.

`audible_seconds` is deliberately **not** the progress: the render runs ahead of the writer, which
flushes its header every six seconds of audio (`numSamplesPerFlush`). That flush is what makes the
file in progress a VALID wave one can open and play — no engine patch, no partial-header parsing.

Nothing of a render exists while it **prepares**: the engine's tap is only remade when the render
is really launched, and only zeroed when its graph is built, so it still answers the previous
export's shape in between. `peaks_filled` is 0 throughout that phase rather than the last render's
count.

**Loudness while it renders (ITU-R BS.1770-4 / EBU R128, Tech 3341 / 3342).** The same tap that
draws the waveform measures the loudness of every rendered block, after dithering and just before the
write: K-weighting computed for the render's actual sample rate, energy per 100 ms sub-block, true peak
at 4× oversampling (BS.1770-4 Annex 2 FIR). The signal half is `objekat/Shared/OBJLoudness.h` (plain C, one
implementation shared with `tools/test_loudness.swift`); the windows and gates are
`Export/LoudnessAnalysis.swift`. The engine hands the sub-blocks over incrementally
(`OBJEngineCore.exportLoudnessBlocksFrom:`), lock-free (release / acquire), in memory sized once when the
render starts. The result survives the end of the render, like the peaks, and — like them — nothing of
it shows while the export **prepares**.

`export.status.loudness` (an object; `null` when there is no export at all):

| field | what it says |
|---|---|
| `integrated` | LUFS. Blocks of 400 ms every 100 ms, gated at −70 LUFS (absolute) then −10 LU under the power mean of what survived (relative). |
| `lra` | LU. The short-term (3 s) values gated at −70 LUFS and −20 LU (relative), then the spread between their 10th and 95th percentiles. `null` until 3 s of material have passed the gates. |
| `true_peak` | dBTP, the loudest of all channels over the whole render so far. |
| `momentary` / `short_term` | the LATEST 400 ms / 3 s windows, LUFS. `null` until the window has filled. |
| `momentary_max` / `short_term_max` | the highest of each so far, LUFS. |
| `blocks` | how many 100 ms sub-blocks have been measured (the render's progress in tenths of a second; a final partial one is dropped). |

Any value that does not exist yet **or is silence (−∞)** is `null` — JSON has no infinity. The gated
readings sit in 0.1 LU histograms (as libebur128 does), each bin keeping the exact sum of the energies
it holds: the mean over the kept bins is exact, only the gate thresholds are quantised (≤ 0.1 LU).

`export.loudness {points?}` (1…5000, default 200) returns the three curves cut down to at most `points`
samples, evenly spread over the sub-blocks: `times` (s, the instant each window **ends**), `momentary`,
`short_term`, and `integrated` (the gated value as it stood at that instant — what the meter would have
read had the render stopped there), all in LUFS and `null` where the window has not filled or the value
is silence; plus `blocks`, `duration` and `summary` (the same object as `export.status.loudness`).
`invalid_state` with no export. `tools/scenario_loudness.py` asserts all of it against generated WAVs
(a 997 Hz stereo sine at −23 dBFS reads −23.0 LUFS; two levels 10 LU apart read an LRA of 10).

### Export queue

An **export queue element** is an export whose project was **frozen when it was added**: the engine keeps a
copy of its state tree (an *export snapshot*), and the render is made later from that copy, whatever became of
the project since (edited, closed, another tab in front). Elements are rendered **strictly one after the other**,
always on a copy (never directly on the live project). A regions batch is ONE element: one freeze, one file per
region. The queue is never saved with the project and does not resume at the next launch.

| command | what it does |
|---|---|
| `export.queue.add {…}` | The parameters of `export.run` (same parsing), except `background` (only `true` is accepted) and `set_markers` (refused). Flushes the engine←model sync, freezes, and answers when the freeze is taken: `item_id`, `position` (0 = next), `project`, `files`, `snapshot_ms`, plus `name_template` / `unknown_keys` as `export.run`. The overwrite question for existing files is asked ONCE, here (dialogue policy `app.set_dialog_policy`); declined → `engine_error`, nothing added. `invalid_state` when a file is already another element's or a render's in progress, while a DIRECT export is running, while a project loads or a tab switches, or when the range / folder / regions are unusable. |
| `export.queue.list` | `paused`, `active`, `current`, `snapshot_count` (frozen copies the engine holds), `summary`, and `items`: `id`, `project`, `label`, `state` (pending / running / done / failed / cancelled), `message`, `warnings`, `progress`, `files` (`[{path, state, error?}]`), `batch` (`total` / `done` / `failed` / `cancelled`, regions only), `added_at` / `started_at` / `ended_at` (ISO 8601 or `null`). |
| `export.queue.remove {id}` | Removes a waiting or finished element (releases its frozen copy). `invalid_state` for the running one, `not_found` for an unknown id. |
| `export.queue.clear {cancel_current?}` | Empties the queue; the running element goes on unless `cancel_current: true`. |
| `export.queue.cancel_current` | Cancels the running element (it ends `cancelled`, its working file is removed, the queue goes on). `export.cancel` does the same. `invalid_state` when nothing runs. |
| `export.queue.move {id, to}` | Moves a WAITING element to a place among the waiting ones (0 = next). |
| `export.queue.pause` / `export.queue.resume` | A paused queue does not start its next element (the running one finishes). |
| `export.queue.wait {id?, timeout_ms?}` | Waits for the element to end, or for the queue to be empty of unfinished elements. `timeout` (with the list in `details`) when the budget runs out. |

**`active`** means an element is running, or elements wait and the queue is not paused. While the queue is
active, `export.run` is **refused** with `invalid_state` and a message asking to add the
export to the queue; a paused queue lets it through and the queue waits for it. The WINDOW is not refused
(`export.panel {open: true}` opens it, "Add to queue" being its way in; its "Export" button is simply off
while the queue is active). `wait_idle` counts an active
queue (reason `export queue`); a paused one does not count. `job.wait` / `export.status` carry
`queue_item_id` on a render that is a queue element.

At the element's turn the runner also waits for the end of a **recording** (not of playback). A source file
gone since the freeze fails the element (`sourceMissing`); one whose size or date changed is rendered with a
`warnings` entry. The FLAC archive and the disk clean-up are refused while any element is unfinished. The
controllers stay inert for the whole queue. When the last element ends, ONE summary of the failures is raised
(a `notify` dialogue, journalled in `app.dialogs`), and kept in `summary`.

### Saving a copy with the audio files

`project.save_copy {path}` is the menu's "Save a copy with audio files…" without its panel: `path`
is the capsule's **folder** (created if absent), and the manifest inside is named after it
(`/x/My copy/` → `/x/My copy/My copy.objekat`). The command **waits for the last write** before it
answers — no job, no polling:

```json
{"cmd": "project.save_copy", "params": {"path": "/tmp/capsule"}}
→ {"path": "/tmp/capsule", "manifest": "/tmp/capsule/capsule.objekat",
   "copied_files": 3, "missing": []}
```

What goes in is what the project **plays**, and nothing more. The source files are copied into
`samples/sources/` (de-duplicated by name). The consolidated objects are carried by transitive
closure through their sidecars (a consolidated object nested in another one comes along), each wave
copied from **wherever it is actually read** — `samples/consolidate/`, the legacy
`samples/objects/`, or another project's folder — into the capsule's `samples/consolidate/`, with
its sidecar rewritten to name the capsule's paths. The copy is therefore what **normalises** a
project from before the consolidate rename: the capsule never has a `samples/objects/`. Orphan
waves (older revisions, a consolidation undone) and definitions without an instance stay behind.
The `.wfc` caches of the included files travel along when they exist.

It copies the project **as it is in memory**, unsaved changes included. The current project is not
touched: it stays the open one, with the same path and the same dirty flag — this is not a Save As.

- `missing`: what could not be carried (an absent source, a sidecar, a definition); the copy still
  succeeds and those links are left as they were.
- A write failure throws `invalid_state` with `details.errors`; the capsule is then incomplete.
- `bad_params` (with `details.source`) if `path` overlaps a folder the copy **reads** from — the
  project's own folder, a folder inside it, a folder containing it, or the folder of an older
  project whose consolidated waves are still read (after a Save As). A copy there would remove each
  wave before copying it from itself: that was a real data loss through the menu. Identity is the
  file system's, so another case (APFS), a symbolic link, `..` or `/tmp` vs `/private/tmp` are all
  seen through. The refusal is the menu's own and records its alert. Nothing is read or written.
- A source file that already sits exactly where the copy would put it (an unsaved project playing
  `<dest>/samples/sources/x.wav`) is left in place, never removed "to be replaced".
- The end-of-copy report goes through the dialogue policy like any other (`app.dialogs` under a
  script, a modal under `ask`).

### Missing files, and repairing a link

A clip names a file on disk, and that file can go: a drive unplugged, a folder moved, a take
renamed outside the project. The engine already draws its own conclusion — a file it cannot open
makes the clip give up **before it is created**, so an object whose file went missing is a ghost
down there: no clip, no chain, no fades, no sends, no plugins. Two consequences a script has to
know about:

- **a repair CREATES the object, it does not correct a path.** The whole clip is born again on the
  new file and given back everything the birth does not carry, so a relink is never a cheap write;
- **it is therefore visible** — `object.get` and `object.list` carry `missing` (a bool) and
  `missing_reason` (`absent`, `volumeOffline`, or `null`) on every object, whether or not it names
  a file at all. A script does not have to know which kinds can be missing.

**`missing` is a lookup, never a disk access.** The predicate is read by the timeline's canvas once
per block per frame, so the file system is asked in exactly ONE place: `project.rescan_missing`.
Everything else — `project.missing_files`, the two fields above — reads what that scan found.

| | |
|---|---|
| `project.rescan_missing` | asks the disk again about every path the project names; answers `path_count` and `object_count` |
| `project.missing_files` | the detail of the LAST scan: `files` (`path`, `reason`, `object_count`), plus `path_count` and `object_count` |
| `project.relink_preview` | `from` + `to`: what that pair would teach and what else it would mend. Changes nothing |
| `project.relink_path` | `from` + `to` (+ `propagate`): repairs a missing path, and optionally the others it resolves |
| `project.relink_folder` | `folder`: sweeps it and repairs every missing path whose FILE NAME is found there |
| `object.replace_source` | `id` + `path`: points ONE clip at another file — a sound at an audio file, a PICTURE (the image of an imported video) at a movie. The deliberate gesture |

**The unit of a repair is the PATH, not the object**, which is why two of the four are named
`project.*` although they mend clips: one file lost breaks the N objects that name it, and putting
it back mends all N in **one undo point**. Hence the two figures every answer keeps apart —
`path_count` is what a repair works in, `object_count` is what a human counts ("four sounds are
broken"). A command taking an object id would be lying about what it does.

**A group is never `missing`** — it owns no file, whatever its content. It answers the separate
question instead: `object.get` carries `missing_descendant`, true when anything in its sub-tree is
broken, so a group folded shut can say that something inside it needs attention. The two are kept
apart on purpose: only the clips the first one counts can be relinked, never the group. A clip
nested in a folded group is scanned, counted and repaired exactly like a top-level one.

**Two gestures, and the line between them is the design.** `object.replace_source` is "I have
re-edited that sound outside": one object, deliberate, **never propagated, never a question**, and
available whether or not the current file is missing. `project.relink_path` is "that file is gone":
an accident — and accidents come by packets, so a repair can propagate what it learned.

**The menus only carry the first, and the folder search** (7 December 2026). Right click on a block of
the TIMELINE, when a file is missing in the project: « Search in Folder… » alone (plus a disabled line
« Volume "X" not connected » when that is why the block is red) — never « Replace File… ». Right click
on a row of the sound LIST: « Replace File… » (a sound or a picture; « … of N Sounds/Pictures… » on a
selection) and, when anything is missing, « Search in Folder… ». « Repair Link… » is in no menu any more:
a file renamed on the disk is mended by replacing it, one by one. `project.relink_path` and
`project.relink_preview` (and the propagation by prefix they carry) stay as **commands of a script, with no
equivalent in a menu**. Both panels (« Search in Folder… », and « Replace File… » on a missing file) open
near the lost file; on an unmounted volume, in the last relink folder of the session, else the project's
folder. « Replace File… » is **greyed unless the objects it acts on all read the same file** (sounds and
pictures alike) and it asks « replace the others too? » about the objects of the same kind that read that
file.

**A picture takes a movie.** `object.replace_source` on a picture object (the image of an imported video)
wants an MP4 or MOV, probed first like an import: a movie OBJEKAT refuses (an audio file, an MKV, an
unreadable or undecodable picture) is `invalid_state`, with the import's own `details.reason`, and nothing
changes. The answer then carries `"picture": true`, `pixel_width`, `pixel_height`, and `file_duration` =
the new movie's length; the picture's size and clock are those of the new movie, and its window is fitted
by the rule below. **Only the image is replaced**: the audio clips the import extracted into the same group
(`samples/video/`) are not touched. One `edit.undo` gives the old movie back. `missing` goes back to false
when the picture was broken and the new file is there. A consolidated object's instance is still refused
(`invalid_state`).

**Propagation is a prefix substitution.** Repairing `/Volumes/SSD/sessions/x/bell.wav` onto
`/Users/n/Sons/x/bell.wav` teaches `/Volumes/SSD/sessions` → `/Users/n/Sons`: the two paths are
compared BY COMPONENTS and the longest common suffix — the part the move did not touch, and
therefore the part that says nothing — is taken away. The substitution is reported as
`{"from": …, "to": …}`, or `null` when the pair teaches nothing generalisable: two differently
named files (that is a replacement, not a repair), or a suffix covering the whole of one of the
two paths, which would give a rule matching every path in the session.

`propagate: true` then applies it to the **other missing paths**, and only to those it resolves
onto a file that **really exists** — relinking onto the wrong file is worse than leaving it
missing, since a missing file says so and a wrong one simply plays. The match is on a component
boundary, never on the raw characters: `Sons2` is not inside `Sons`. The whole thing, the
propagated paths included, is **one `edit.undo` away** from what it was.

`project.relink_preview` is that same computation with nothing written: the substitution, and each
other missing path it would mend with `path`, `new_path` and `object_count`. It is what the
interface's propagation prompt shows, and what makes the propagation assertable with no screen.

**The sweep** (`project.relink_folder`) matches on the file NAME alone, and settles homonyms by the
file's **size**, recorded when the clip was laid down (`fileSize`, **session format 14**; absent in
anything written before it, and the sweep then falls back on the name). Best candidate first, and
a path with no match is simply left missing — finding nothing is a legitimate answer and not an
error. The walk is **bounded** (eight levels below the folder, four thousand directories) because
it runs on the main thread: pointing it at a whole drive would freeze the app, so it stops instead.
A package (`.app`, `.logicx`) is never entered.

**The window is fitted to the new file, never past its end.** A repaired or replaced clip may come
out SHORTER, in two steps and in this order: the window first **slides back** as far as it must —
the length that was chosen is worth more than the exact place it was taken from — and only if the
file is shorter than the window ITSELF is the **length cut**, the window then starting at the very
beginning of the file. `object.replace_source` answers `clamped: true` when either happened, beside
`duration`, `source_offset` and `file_duration`. The arithmetic reads the file range a clip
consumes, `[source_offset, source_offset + duration × speed]`, so the speed counts and the playback
direction does not. A length that cannot be read clamps nothing at all.

Two refusals worth branching on (a picture also refuses a movie OBJEKAT does not take, @see above): `object.replace_source` on an **instance of a consolidated
object** is `invalid_state` (it reads its definition's wave, and the next re-bake would silently
put that wave back), and so is pointing a clip at the file it already reads. Everything else
missing — the object, the file, the folder — is `not_found`.

**`volumeOffline` is not `absent`**: a path under a `/Volumes/<name>` that is not mounted says the
file is on a disk in a drawer, not that it is lost. The app watches the mount notifications and
rescans by itself when the drive comes back, so that state mends itself with nobody asking. The
boot volume never reads as offline.

It does not make the path unrepairable, though: every door above (`project.relink_path`,
`project.relink_preview` and its propagation, `project.relink_folder`, `object.replace_source`)
accepts a `volumeOffline` path exactly like an `absent` one — a drive that is never coming back
has to be repairable too. The menus say the same: « Search in Folder… » is offered for both reasons, and
`volumeOffline` only adds a disabled line naming the volume above it (`RelinkMenuRules`).

`tools/scenario_relink.py` asserts all of the above against a running instance, making and moving
its own wav files on disk.
`tools/scenario_video_replace.py` asserts the picture's half (the movie, the window, the undo, a missing
movie, the refusals, the untouched sound).

### Ejecting a volume

A file the engine plays is held open. Until engine patch `0054` it was also **memory-mapped**, and a
volume forced out from under a mapped file killed the process (`SIGBUS` on the next touch of a mapped
page, in the engine's `CacheRefresher` thread). Now only files on the **boot disk** are mapped
(`OBJEngineBehaviour::canMemoryMapAudioFile`, the engine asking the host); everything else is read
through ordinary descriptors, which a vanished volume turns into read errors. Nothing here is a command
a script sends — it is what the app does when a volume moves, and what a script can observe:

- **A volume that is ASKED to go** (Finder eject, `hdiutil detach`, `diskutil unmount`): a DiskArbitration
  approval callback makes OBJEKAT release the volume's objects (they lose their engine clip and become
  ghosts, red, `missing_reason: volumeOffline`, exactly like the objects of a project opened while the drive
  was away), let the engine drop its descriptors (it rebuilds the playback graph and frees the replaced one, whose
  nodes own the readers: engine patch `0054`, its second part), then approve the unmount. The model keeps everything
  and the live state of plugins is written into it first; nothing enters the undo stack and the project
  is not marked modified. During an **export, a consolidation, a load, a recording or a tab switch the
  eject is refused** (busy), with the reason in the journal.
- **A volume that goes WITHOUT being asked** (forced, pulled): the unmount notification releases whatever
  was still alive. The process survives.
- **A volume that COMES BACK**: the paths that were `volumeOffline` and no longer are get their objects
  relaunched with the repair's own sequence — at once, or, while the transport runs or a load / export /
  bake is under way, at the next good moment (the stop of the transport, or a 1 s retry). An object that
  carries an ARA source and an instance of a consolidated object are NOT relaunched (not proven safe): they
  stay silent until the project is reopened, and the journal says so (`volume … laissés muets`).
- An eject another process refuses (a foreign descriptor) leaves the volume mounted: the objects are
  relaunched about 5 s later.
- Not covered: a video object, a third-party plugin that streams its own samples from the volume, a
  project whose own folder is on the volume.

The journal (`~/Library/Logs/Objekat/LATEST.md`, category `proj`) carries one line per event, all starting
with `volume `: mounted, unmounted, eject asked (objects released, descriptors left), refused, relaunched.

**`debug.volume_eject_state {volume}`** (DEBUG builds only, read-only) — what the bookkeeping holds for the
volume (`volume` = its mount point, e.g. `/Volumes/NAME`): `released` (ids of the objects let go of, which a
remount relaunches), `silenced` (let go of and not relaunchable), `pending_restore` (paths recovered by a
mount and waiting for a good moment), `open_files` (descriptors the process holds under the volume right
now) and `last_approval` (`volume`, `decision` = `nothing_to_do` | `refused` | `released`, `reason`, `ms`;
null before the first one).

`tools/scenario_volume_eject.py` asserts all of it against a running instance on a throw-away `hdiutil`
image (attached without `-nobrowse`: a hidden volume sends no notification).

### The session file: `.objekat`, which is JSON

A session is written as `<name>.objekat` since 25 September 2026 — **the content is the same JSON
it always was**. The extension exists so that the file belongs to OBJEKAT: the app's `Info.plist`
exports the type `org.labelpeche.objekat.session` (conforming to `public.json`, so anything that
reads JSON still reads it) and claims it as its owner, which is what makes a double-click in the
Finder open the session in OBJEKAT rather than in a text editor. One definition in the code,
`SessionFile` (`objekat/EditViewModel/SessionFile.swift`), which the plist must stay in step with.

- **A legacy `<name>.json` still opens** — from File › Open (the panel accepts both), from
  "Recent projects", through `project.open` / `tab.open` / `--project=`. It is never renamed
  behind the user's back: `project.save` (and ⌘S) write where they read, so a `.json` stays a
  `.json` until somebody gives it a NEW name.
- **A new name takes `.objekat`**: the menu's Save As (the name typed is a plain name, the
  extension is laid by the app) and `project.save_copy`'s manifest (`<folder>.objekat`).
- **The API writes the path it is given**, whatever its extension, as it always has:
  `project.save_as {"path": "/x/session.json"}` writes `session.json`. Scripts that name their
  files `*.json` keep working unchanged.
- The name shown for a project strips ONE of the two extensions, in any case: `Mix.objekat` and
  `Mix.json` are both "Mix", and a `p.objekat.json` stays "p.objekat".
- **Opening from the Finder** (double-click, a file dropped on the Dock icon, `open -a`) follows
  `tab.open`'s rules: the same file is never opened twice (its tab is brought forward and
  reloaded from disk, after the Save / Don't Save / Cancel question if it is modified — the same
  file arriving again within 1.5 s of being opened from outside is taken for an echo and
  dropped), and it opens
  in a NEW tab — except over an untouched "Untitled" tab (no file, not modified, empty), which is
  reused, the ordinary case of a cold launch by a double-click. A refusal (a load, an export under
  way…) or an unreadable file is reported by an alert, the hand being in the Finder. There is no
  command for it: it is AppKit's own door, and `tab.open` already is its scripted equivalent.

### Reading a project without the app

Every manifest (`<name>.objekat`, or `<name>.json` before 25 September 2026) carries its own notice, under the `_readme` key, **at the head of the file**:
the keys are sorted on writing and "_" comes before the lowercase letters, so it falls first
under a reader's eye — human or model. It says the essential of what the file does not show:
that `items` is a tree, that the times are in seconds **except MIDI, in musical time**,
that `lane` is not the displayed row, that the paths are relative to the project folder.

`project.schema` serves **the same text**, from the same constant (`SessionSchema`): the API cannot
describe a format the files no longer follow. And `ProjectDocument.version` derives from it —
bumping the format forces you to open the file that carries the notice.

Cost: ~3 kB per version file. Negligible on a real project, visible on an empty one.

A few points of vocabulary that save mistakes:

- **A time selection's lanes are DISPLAY lanes.** An open group shifts everything
  below it. `object.list` returns `display_lane` beside `lane` — the first is the one to
  aim at. `object.list` / `object.get` also carry `expanded_span` (read-only int): the number
  of display lanes the object occupies once unfolded (an open group or piano-roll takes more than
  one). The first free lane under a root object is `display_lane + expanded_span`.
- **An FX chain host is indifferently an object or a stem.** "A reverb on the Voice
  stem" and "on this clip" are the same gesture, with the same host identifier.
- **A send can be refused**: the model keeps it, silent, until a change (of stem, of
  grouping) makes it acceptable. So `send.*` returns `routed` and `status`/`refusal` beside `enabled` — and
  `automated`, which says a curve holds the level and no hand may move it.
- **MIDI notes are counted in beats**, never in seconds: it is the only unit that survives
  a change of tempo.
- **No command opens a plugin editor.** With no graphics context allocated, that would
  only lead to a crash. Parameters are set through `plugin.set_param`.
- **There is no `freeze.*`.** Freezing is no longer a user action; `shared.*` replaces it.

---

## Disk usage and clean-up of the project folder

The sound list's footer line ("1,2 GB · 340 MB unused") and its popover are two commands. A project
folder piles up files nothing reads any more — above all the old revisions of consolidated waves
(`samples/consolidate/<name>_<def8>[_vN].wav`, 32-bit float — `.flac` once the project has been converted by `project.convert_to_flac`, or written by the short-lived FLAC renders of 18 October 2026 — + `_objectstate.json`, every re-bake keeps the
previous one), embedded sources (`samples/sources`) and orphan `waveforms/*.wfc` caches. **Only
those folders are ever listed**; nothing else of the project folder can be offered, whatever a
script asks for — with ONE exception: a `.wav` anywhere else in the folder that has a `.flac` of the
same name beside it (kind `archivedOriginal`: the original `project.convert_to_flac` left behind; a
WAV with no FLAC twin stays out). A nested consolidated instance named inside a sidecar does NOT
keep its OLD wave in use (sidecars are never rewritten: opening the content re-aims it onto its
definition's current wave); only the definition's current wave counts (fixed 20 October 2026).

| | |
|---|---|
| `project.disk_usage` | `scope?` (`session` default, `folder`), `refresh?` (default true: a fresh scan). Answers `total_bytes`, `used_bytes`, `unused_bytes` (nobody reads them), `cleanable_bytes`, `used_elsewhere_bytes`, `protected_bytes`, `cleanable` (units `path`, `name`, `kind`, `folder`, `size`, `files`, and `used_by` when another version reads the unit), `used_elsewhere` (the units another version of the folder reads, with `used_by`), `protected`, `versions`, `unreadable_versions`, `blocked`, `computed_at`. **`session` scope = EVERYTHING this session (and what protects it: clipboard, open/parked tabs, consolidated edit, bake, the saved copy while modified) does not read — `cleanable` then includes the `used_elsewhere` units, which the UI leaves unticked; an unreadable version does not stand in the way (it is only named in `unreadable_versions`). `folder` scope = only what NO version reads: `cleanable` is `null` while a version cannot be read.** So `session` ⊇ `folder`. Refused (`invalid_state`) for a project never saved |
| `project.clean_unused` | `scope?`, `paths?` (folder-relative, as listed; **absent = every unit nobody reads — never the units another version reads: those must be named in `paths`**), **`dry_run` (true by default)**. Answers `would_trash` (dry run) or `trashed` (each unit with its `trash` paths, and `used_by` when other versions read it: they will show it missing), `used_by_other_versions` (count), `count`, `bytes`, `rejected` (`path` + `reason`: `used`, `protected`, `used_elsewhere` — only in `folder` scope —, `unknown`), `failed`. Refused (`invalid_state`, `details.reason`: `unsaved`, `busy`, `unreadable_versions` — `folder` scope only —, `scan_failed`) with nothing moved |
| `project.convert_to_flac` | **`dry_run` (true by default)**. Converts to FLAC, without loss, the WAVs of the project folder the project reads (consolidated waves and embedded sources) and re-aims the project onto them (the project becomes modified, no undo point). Integer 16/24-bit → FLAC of the same depth (bit-exact); float → FLAC 24 only if its peak is ≤ 0 dBFS; anything else stays a WAV and is listed in `kept` with its `reason` (`float_over_full_scale` + `peak_db`, `too_many_channels`, `unsupported_depth`, `unreadable`, `empty`, `encode_failed`, `read_by_consolidated_content`, `ara_source`). Every FLAC is read back and compared before anything points at it. The original WAVs are NOT deleted (after a save, `project.clean_unused` offers them). Answers `converted` (`path`, `role`: `source`/`consolidated_wave`, `bits`, `bytes_before`, `bytes_after`, `flac`), `kept`, `count`, `bytes_before`, `bytes_after`, `outside_count` (WAVs read from outside the folder: never touched), `rebound`. Refused (`invalid_state`, `details.reason`: `unsaved`, `busy`, `project_changed`) with nothing changed |
| `project.flac_progress` | No parameter, read-only. Where the running `project.convert_to_flac` stands — what the clean-up popover's bar and the footer show: `running`, `progress` (`dry_run`, `done`, `total`, `current`: the folder-relative file being read, null at the end of a pass) or null when none runs, and `last`, the final state of the last pass that ended (`done == total`), null before any. A connection serves its requests one after another, so poll it from ANOTHER connection while the conversion runs on the first. |

- **Never a deletion.** Every file goes through `FileManager.trashItem`. A wave and its sidecar
  (and its `.wfc`) travel as ONE unit, both ways.
- **What "used" means.** The version in front is read from memory; while it has unsaved changes its
  SAVED file is read too (and protected), so closing without saving never leaves a file pointing
  at the Trash. Every other `*.objekat` / `*.json` of the folder is read from its file: what it
  reads is `held` (listed apart, never offered, names the versions). The clipboards, the parked
  tabs and a consolidated object being edited are `protected`.
- **`session` vs `folder`.** The cleanable set is the same; `folder` additionally refuses to answer
  while a version of the folder is unreadable (invalid JSON among the manifests) — its files could
  not be told apart from the unused ones. A foreign valid JSON is ignored, not "unreadable".
  Sessions saved OUTSIDE the folder are invisible and may still read these files.
- **Everything is recomputed right before trashing**, and a clean-up is refused during a load, a
  bake or a consolidated edit (`busy`), even as a dry run.
- **Undo is not protected, it is repaired.** `edit.undo` / `edit.redo` / a paste that puts a cleaned
  file back in play first fetches it from the Trash to its original place, silently, before the
  engine loads it. If the Trash was emptied, nothing is invented: `project.rescan_missing` reports
  the file the usual way.
- Tested by `tools/scenario_disk_cleanup.py` and `tools/test_project_file_usage.swift`.

---

## The clients provided

| file | role |
|---|---|
| `tools/objekat_cli.py` | a command-line client, stdlib only, which also serves as usage documentation |
| `tools/objekat_mcp.py` | a stdio MCP server, **its tools generated from `help`** |
| `tools/smoke.jsonl` | an `--exec` scenario (with no identifiers reused) |
| `tools/scenario_families.py` | a non-regression scenario, 131 steps and assertions over the eight families |
| `tools/scenario_markers.py` | markers / regions / comments: 78 assertions, including a cut, a reverse, an undo, a reload, the marks as snap targets, a region cropped and a mark that does not catch on itself |
| `tools/scenario_group_comments.py` | comments held by a group (Lot D): trim, cut, ripple, disband, heal, clipboard, mixed selection, time selection, cross-tab paste, format 43 and its migration, consolidated objects; T1-T39 of the plan, written and NOT yet run |
| `tools/scenario_import_folder.py` | `object.import_folder`: a folder → one folded group, hierarchy kept; 43 assertions (stacked / end to end, bounds heard through an export, one undo, save / reopen, into an open group and its stem, refusals, depth and size bounds) |
| `tools/scenario_input_groups.py` | the input groups: copies, independence, hearing, file, drop, takes, undo |
| `tools/scenario_plugin_selection.py` | several plugin cards at once: 58 assertions (order, one undo per batch, stems, move/copy/link) |
| `tools/scenario_plugin_state_undo.py` | undoing a plugin's state: 10 assertions, a built-in and (with `--external=IDENTIFIER`) an AU — the value comes back, the plugin answers straight away, and the undo stays under 150 ms, which no reload can |
| `tools/scenario_stem_plugin_state.py` | the state of a plugin on a bus (Main, stem) is written into the file and does not leak between projects sharing the Main's UUID (V1/V2, Save As, copies, tabs): 39 assertions, launches its own headless instances (`--app=PATH`); the external half (Pro-Q 4 by default) needs a DEBUG build |
| `tools/scenario_selection_snap.py` | what a carried time selection lands on, through `timesel.snap_probe`: 21 assertions (the range's start on a mark, real mark over grid, object edge second, the end, snap off, the wall at zero, ⌥ and the cut scraps) |
| `tools/scenario_context_click.py` | what a right click decides, through `selection.context_click`: 50 assertions (the body selects like a left click, an already-selected object changes nothing, the upper half selects nothing, a point inside the range builds, on the upper half, the annotations alone (marker + comment) and, on the lower half, the object's menu on the zone (no marker, no comment), and touches nothing, an empty lane gives the range's menu wherever the range lies, 'Group the selection' when clips are selected and no range, and no menu otherwise, a child, an infinite bus) |
| `tools/test_selection_move_snap.swift` | the precedence of that snap, compiled standalone: 17 assertions, no app needed |
| `tools/test_object_move_snap.swift` | the precedence of a plain move's snap (start first, then end, then the grid on the start), compiled standalone: 11 assertions, no app needed |
| `tools/test_file_drop_modifiers.swift` | ⌘ inverting a file drop's snap, compiled standalone: 8 assertions, no app needed |
| `tools/test_send_columns.swift` | the Send tool's knob columns, compiled standalone: 22 assertions, no app needed |
| `tools/test_synoptic_marquee.swift` | the marquee and ⇧'s box, compiled standalone: 21 assertions, no app needed |
| `tools/test_piano_roll_framing.swift` | where a piano roll opens — the notes framed, the window on a C: 31 assertions, no app needed |
| `tools/scenario_spectral_editor.py` | the spectral editor, app side: 418 assertions in ten sections, standard library only. (a) the API additions — `object.get` `source_*`, `object.add` `name`, a `batch [add, mute]` undone in ONE `edit.undo`; (b) the `script.canvas.*` contract (the test client plays the script): entries, modes, polarity, `commit`, the 3-state `listen`, `set_image.history_rev`, `set_audio.listen`, the live remember of values + mode + tool; (c) END TO END, Instant mode, with the real script (`tools/scripts/spectral-editor/run.sh --object ID`): a rectangle, an undo, calibrated brush strokes (one pass −3 dB, two steps −6, one out-and-back stroke −6), an expert change, Validate, checked on the base image's pixels (no veil: the spectrogram shows what is applied), on the result's tones (Goertzel) and on a WAV export of the session before / after; (d) the formats the file comes back in; (e) the 601 s refusal, Cancel, a SIGKILLed script, a missing file; also the app's own launch through `extension.run`; (f) no window on the headless pid; (g) END TO END, Selection mode: a weighted selection (rectangle, brush pass at 50 %, Erase pass), the gain and a feather tuned LIVE with the history not moving, Apply (one step, the selection layer gone, the picture refreshed), undo, Validate with a selection pending; (c) ends with two more sessions that must find everything remembered; (i) REVISION 6, canvas side: the op's `slot`, the undo that reveals a step's selection (settings restored, redo, Instant unchanged); (j) REVISION 6, end to end: working on the Difference (G' = 1 - (1 - G) g, Result + Difference = Original, pending selection included) and the display range (recoloured in place, remembered). (c), (d), (e), (g), (j) skip when the script's venv is missing. `SECTIONS=` picks sections |
| `tools/test_script_canvas_geometry.swift` | the canvas's axes, viewport, trace discs, ticks and number formats, compiled standalone: 125 assertions, no app needed |
| `tools/test_script_canvas_image.swift` | the two raw image files (`OBJKCNV1`, `OBJKRGB1`) against the committed fixtures, compiled standalone: 46 assertions, no app needed |
| `tools/test_script_canvas_memory.swift` | what a canvas remembers besides its values (mode and tool, the rule of what still fits), compiled standalone: 11 assertions, no app needed |
| `tools/test_script_canvas_history.swift` | the canvas's history as ENTRIES (drafts, steps, commit, discard, undo / redo peeling one entry, `active_since`), compiled standalone (incl. the undo that reveals): 106 assertions, no app needed |
| `tools/scenario_shader_absent.py` | a coded image effect whose extension goes away and comes back: 24 assertions, launches its own instance |
| `tools/scripts/hydra/` | the Hydra extension: `install.sh`, the compiler, the models, and in its README the contract for another language. The `scenario_video_hydra*.py` and `scenario_consolidate_video.py` need an app launched with `OBJEKAT_EXTENSIONS_DIR` = a folder holding a link to it |
| `tools/scripts/spectral-editor/` | the "Spectral editor" third-party script (folder and id `spectral-editor`) (`install.sh`, `run.sh`, `manifest.json`, README) and its Python unit tests (`run_tests.sh [python]`, 178 tests: STFT round trip, the whole gain mathematics, the images, the selection layer, the Editor's messages, the WAV reader / writer, the pure decisions) |
| `tools/example-script/` | an example third-party script, to be copied into the scripts folder |

The MCP is declared like this on the client side:

```json
{"mcpServers": {"objekat": {"command": "/path/to/tools/objekat_mcp.py"}}}
```

MCP tool names not allowing the dot, `object.set_gain` becomes `object_set_gain`; the
reverse correspondence is kept in a table, never guessed.

---

## Extensions (third-party scripts)

A script is **not** run inside the app: it is a separate process that connects to the
socket like any other client. That choice is structural — embedding an interpreter would put
third-party code in the thread that drives the audio engine, where an exception or an infinite loop
would cost the sound. Here, the worst a script can do is die.

**Location**: `~/Library/Application Support/Objekat/Extensions/<name>/manifest.json`
(the Extensions ▸ "Open the extensions folder" menu leads there; an old `Plugins/` folder is moved there once).
`OBJEKAT_EXTENSIONS_DIR` replaces it (tests). Called « scripts » until 2026-12-11; the `script.*` names still answer.

```json
{
  "name": "Project report",
  "description": "Writes a summary of the open project and shows it.",
  "version": "1.0",
  "executable": "report.py",
  "arguments": [],
  "requires": ["app.info", "perf.census"],
  "menu": [
    { "title": "Project report", "arguments": [] },
    { "title": "Detailed report", "arguments": ["--detail"] }
  ]
}
```

| field | rule |
|---|---|
| `executable` | **relative to the script's folder**, must stay in it (`..` refused) and carry the execute bit |
| `image_effect` | `{language, compiler, models?}`: a language of coded image effects, read by the app and run in a closed JavaScript world; `executable` may then be absent. The contract: `tools/scripts/hydra/README.md`. `extension.list` answers its `language` |
| `tuner` | `true`: its program tunes the reference (`extension.tune`, « Tune… ») and shows in no menu of the extensions. The contract: `tools/scripts/just-intervals/README.md` |
| `tunings` | a file of the folder: the true height of the twelve degrees, drawn by the piano roll of an MPE clip; `executable` may then be absent. The contract: `tools/scripts/just-intervals/README.md`. `extension.list` answers them, `extension.tuning.set {script, tuning, root}` picks one and its reference note for the project (nothing = none) `midi.pitch_grid {mode?, snap?, just?}` chooses what the piano roll shows and holds to (semitones, these intervals, the reference, frequencies), and the one true interval drawn round the note selected (`just`: a ratio, or `none`). |
| `intervals` | a file of the folder: the true intervals the piano roll can draw round the note selected, one at a time (`midi.pitch_grid {just}`), each a name and a ratio; `executable` may then be absent. The contract: same README. `extension.list` answers them with their size in semitones. |
| `requires` | the commands needed, checked against the registry **at load time**: an entry one of whose commands is missing is greyed out, with the reason in a tooltip |
| `context` | `"app"` (the default, absent = `"app"`) or `"object"` — where the entry shows (see below). Set on the manifest (every entry) or on one `menu` entry (that entry alone, overriding the manifest's) |
| `menu` | absent ⇒ a single entry, carrying the script's name (none when there is a `tool` or a `panel`) |
| `tool` | `{ "title", "key"?, "arguments"? }` — one tool in the timeline's bar (see "What stays" below) |
| `panel` | `{ "title", "arguments"? }` — one permanent panel (same) |

The app reads the manifests **at launch**; Scripts ▸ "Reload the scripts" reads them again.

### `context`: the bar, or an object's own menu

An `"app"` entry (the default) shows in the bar's **Scripts** menu and receives no target — it
would have none to give it. An `"object"` entry has no business there either (nothing selected,
nothing to hand it): it shows instead in a **"Scripts"** submenu of an object's own context menu,
and is the one shape that receives `OBJEKAT_OBJECT_IDS` below. A manifest can mix the two, one
entry of each, or declare `context` once for all its entries.

The script receives environment variables:

| variable | content |
|---|---|
| `OBJEKAT_SOCKET` | the path of the socket to connect to |
| `OBJEKAT_PLUGIN_DIR` | its own folder (to write its files into) |
| `OBJEKAT_OBJECT_IDS` | **`"object"`-context entries only** — comma-separated uuids: the effective selection if the object right-clicked is part of it, otherwise the object right-clicked alone |
| `OBJEKAT_LANGUAGE` | the app's own UI language (`fr`/`en`/`es`), a default for anything the script itself localises |

The socket path goes through the environment and **never hard-coded**: that is what lets a
script work under `--socket=` too, hence facing several instances.

The app **does not wait** for the script to finish (it may work for minutes; blocking the main
loop would freeze the interface **and** the socket it is trying to use). If the API is not
enabled, the menu entry says so instead of leaving the script to fail on a "connection refused"
in its own error output.

**An extension never outlives the app.** On a quit it receives SIGTERM; on a crash or a `kill -9`,
a guardian (`ChildReaper`, a tiny `/bin/sh` whose stdin is a pipe only the app holds) sees the
pipe close and sends SIGTERM to the extension's whole process group, then SIGKILL 2 s later. Custom
scripts and extensions are both covered. On its side, a script **exits when its socket closes**: a
`recv` returning empty bytes means the app is gone — never loop on it (incident 2026-12-11: a probe
that did spun 15 h at 100 % CPU).

### What stays: a tool, a panel, data in the project

Still a separate process each time, with one more variable: `OBJEKAT_EXTENSION_TOKEN`, which says whose it is. It is void as
soon as the process is stopped, and the connections it was shown on are cut. Examples to copy:
`tools/example-tool-extension/`, `tools/example-panel-extension/`. Test: `tools/scenario_extensions_stay.py`.

**A tool.** `"tool": { "title": "Number", "key": "n" }` adds a button after Objekat's own. A click on the timeline launches the
program ONCE, with `OBJEKAT_OBJECT_IDS` (the object clicked, or the whole selection when it is part of it, in the order it
plays; absent = a click in the void), `OBJEKAT_TOOL_TIME` (seconds, on the grid) and `OBJEKAT_TOOL_LANE`. While it works,
another click of that tool is refused; Esc gives the selection tool back and stops it (SIGTERM, SIGKILL 2 s later).
`key` is ONE letter a–z: held = the tool for the hold, ⇧ = locked. Objekat's keys always win, then the project's control
mappings; between two extensions the first by folder name has it. Who loses keeps its button, whose tooltip says why.

**A panel.** `"panel": { "title": "Checklist" }` adds a tick to the extension's menu. The program is launched when it opens and
runs for as long as it stays open; it declares its controls with `extension.panel.open {token, controls}` (no Validate, no
Cancel), then loops on `extension.panel.wait`. The project keeps whether it is open, and opens it again. A program that ends
leaves its window greyed, with the reason; it is not launched again by itself.

**Data.** `extension.data.set {token, values}` keeps up to 1 MB of JSON in the project for THIS extension: saved, undone and
redone with the objects. Put it in one `batch` with the edits it goes with: one ⌘Z takes back the whole. In the file: the key
`extensions`, `{folder: {name, tool?, panel?, data?}}`. When the extension is not installed, its button and its panel are
greyed with its name, and the entry is written back as it was read.

- **`extension.data.get {token}`** → `{data, data_rev}`; **`extension.data.set {token, values}`** → `{data_rev}` (null removes a
  key, the others stay). `data_rev` moves at every change, an undo included; `extension.panel.get` / `wait` answer it too, and a
  change the panel did not make itself wakes its `wait`. `invalid_state` once the token is void.
- **`extension.project`** → `{tools: [{script, title, name, key, key_reason, reason, running}], panels: [{script, title, name,
  state: running|stopped|absent, reason, panel_id}], absent, stored}`.
- **`extension.tool.click {id?, time?, lane?}`** — a click with the tool in hand (`tool.set` `extension:<folder>`, or its key by
  `mapping.key`, outcome `extension_tool`); not waited for.
- **`extension.panel.show {script, shown?}`** — the menu's tick, the window's ✕. **`extension.reload`** — reads the manifests again.

### A failure is surfaced, not merely logged

A non-zero exit code is **reported to the user**, through the same dialogue mechanism as
anything else (`app.dialogs` in headless mode) — not left in the console for nobody to read. The
convention a script is asked to follow: **write your human-readable message on stderr, and exit
≠ 0**. The app captures an 8 KB rolling tail of stderr; on a non-zero exit it shows
`extension.run.failed` with that tail, or `extension.error.exitCode` (just the code) when stderr said
nothing at all.

### Custom scripts (`custom_script.*`, `control.events.wait`, `control.send`, `midi.out.send`)

**Not extensions**: a custom script lives in its own folder, `~/Library/Application Support/Objekat/Custom Scripts/<folder>/`
(`OBJEKAT_CUSTOM_SCRIPTS_DIR` replaces it; headless, nothing runs without it), beside a `README.md` the app writes there —
the user's and an LLM's reference (layout, manifest, lifecycle, events, an example: `objekat/Resources/CustomScriptsREADME.md`).
UI: MIDI mapping window → « Custom scripts » sheet. Manifest: `executable`, `name?`, `description?`, `arguments?`,
`controls?` (NAMES), `serial?`, `requires?`.

**Bindings are the PROJECT's** (format 48, key `customScripts`, outside the undo, mark the project modified):
`{folder: {enabled, controls: {name: source}, devices: [{id, name}], oscPrefixes: []}}`. A named control is bound to a
MIDI CC / note or an OSC address (learnt or `custom_script.bind`); a whole device hands the script every note and CC (all
2048 slots of the engine filter); an OSC prefix (`/a`, `/a/`, `/a/*`) every address under it. While the script runs what
it is bound to is its alone: consumed by the filter, mappings on it set aside (LEDs too).
**Life**: runs when switched on AND one input is there (a bound device present, OSC on with an OSC binding, its serial
port); SIGTERM when the last goes; a `device` event (no relaunch) when one comes or goes; a crash is reported
(`customScript.failed` + its output) and not relaunched until its inputs go and come back or it is switched off / on.
Nothing is launched or stopped while a project loads. Env: `OBJEKAT_SOCKET`, `OBJEKAT_SCRIPT_TOKEN`,
`OBJEKAT_SCRIPT_DIR`, `OBJEKAT_SERIAL_PORT`, `OBJEKAT_LANGUAGE`; stdout + stderr → the log (400 lines).

- **`custom_script.list`** — folder, scripts (status off | waiting | running | crashed | unavailable, controls,
  declared_controls, devices, osc, serial, inputs, pid, delivered, launches / stops / failures, last_exit,
  waits_for_replug), `learning`, `unplugged`, `midi_sent`.
- **`custom_script.reload`**, **`custom_script.set_enabled {script, enabled}`**, **`custom_script.bind {script, control,
  source?}`** (null unbinds; a key is refused), **`custom_script.learn {script, control}` / `{cancel: true}`** (the next
  MIDI note / CC or OSC message; everything consumed meanwhile), **`custom_script.set_devices {script, devices}`**,
  **`custom_script.set_osc {script, prefixes}`**, **`custom_script.new {name}`** (from the template),
  **`custom_script.log {script, clear?}`**.
- **`control.events.wait {token, since?, timeout_ms?}`** — long poll (≤ 5000 ms): `{events: [{seq, type:
  value|press|release, value 0…1, control (name or null), source, raw, timestamp} | {seq, type: device, device,
  present}], last, dropped}`. Queue of 1024.
- **`control.send {token, control, value}`** — lights a named control back (CC × 127, note on ≥ 0.5, OSC float).
- **`midi.out.send {token?|device?, status, data1, data2?}`** — raw, to the output named like the device (default: the
  script's first bound device). `{output, delivered}`.
- **`midi.virtual.plug {device, connected}`** — TEST: the supervisor takes an input (or serial port) as unplugged.

Examples: `tools/example-controller-script/`, `tools/example-serial-script/`. Test: `tools/scenario_custom_scripts.py`.

### OSC (`osc.*`) and serial scripts

**OSC is a source like MIDI**: `{"type": "osc", "address": "/1/fader1"}` in `mapping.add`, the learning
(`sources: osc`), custom-script bindings, LED feedback. Per PROJECT (format 46, key `osc`): `{enabled, listenPort,
replyPort}`, off / 8000 / 9000 by default, set in the mapping window or by `osc.settings`. While on, a HELPER process
(this binary relaunched with `--osc-helper <port>`) owns the UDP socket and the parsing; a helper that dies is relaunched,
one whose port is taken is not (`error: bind…`). Value = the first numeric argument, 0…1 (an int > 1 is read as 0…127, no
argument = 1); a button target takes ≥ 0.5 as pressed. Bundles are opened. Feedback and `osc.send` go to the last sender,
on the reply port.

- **`osc.status`** — settings, `running`, `ready`, `pid`, `launches`, `restarts`, `received`, `sent`, `last_sender`,
  `error`, `recent` (address → last value).
- **`osc.settings {enabled?, listen_port?, reply_port?}`** — marks the project modified.
- **`osc.send {address, args?, host?, port?}`** — numbers as floats, strings, `{"i": n}` as int32. `{delivered}`.
- **`osc.helper_kill`** — TEST: a crash.

**Serial is for custom scripts only** (see above): a manifest's `"serial"` piece of a `/dev/cu.*` name, polled every second;
the app never opens the port. `OBJEKAT_SERIAL_DIR` replaces `/dev` (tests). On SIGTERM / SIGINT the app stops its scripts.
Test: `tools/scenario_mapping_osc.py`.

### Driving a script from another client (`script.*`)

The same door a menu click uses, open to a script or to a headless test — without it, an
`"object"`-context entry and its `OBJEKAT_OBJECT_IDS` could only be exercised by a real click in a
real menu, which `--headless` has none of.

- **`extension.list`** — the installed scripts (manifests read at launch, or since the last reload):
  `{"scripts": [{"name", "display_name", "available", "unavailable_reason", "entries": [{"title",
  "context"}], "tool", "panel"}]}`.
- **`extension.run {script, entry?, ids?}`** — launches a script exactly as a menu click would: a
  **separate process**, not waited for (`{"started": true}` on success — no `pid`, nothing here
  tracks the launch beyond that; a failure is reported through `app.dialogs`, never by this call's
  own return, which only reports a **failure to start**, e.g. an unknown script or entry). `ids`
  (an array of uuids) feeds `OBJEKAT_OBJECT_IDS` for an `"object"`-context entry.

### What a script shows: `overlay.*`

A layer of PRESENTATION laid over an object by a script — words a transcription found, passages a
detector marked. Not an edit: `undo: none`, the project is not made dirty, nothing is written to
the session file or into an undo snapshot. Times are seconds **relative to the object's start**
(the frame an object's own marks live in), so the layer travels with the object.

**Lifetime.** A layer belongs to the **socket connection** that laid it (a task-local
`CommandCallContext.connectionID`; commands run by `--exec` share one owner). It is cleared by
`overlay.clear`, by that connection closing (a script that crashed or was killed leaves nothing
behind), by the object disappearing (deleted, undone, exploded) and by a document change (project
load, tab switch).

- **`overlay.set {id, texts?, zones?, replace?}`** — `texts`: `[{start, end, text}]`; `zones`:
  `[{start, end, color?, opacity?}]` with `color` one of `white|red|yellow|green|blue` (default
  white) and `opacity` 0…1 (default 0.3). A field that is **absent is kept**; a field that is
  present **replaces** that field; `replace: ["texts"|"zones"]` empties the named fields even when
  no new value comes with them (so a script can send only its zones at every setting, and only
  once the thousands of words). Sorted by the app. Answers `{id, texts, zones, rev}` (counts).
  `not_found` for an unknown object; `bad_params` for `start > end`, an unknown colour, or more
  than 20 000 elements in a field.
- **`overlay.clear {id?}`** → `{cleared: n}`; with no `id`, every overlay the **calling connection**
  laid.
- **`overlay.get {id, detail?}`** → `{id, texts: n, zones: [{start, end, color, opacity}], rev,
  owner_is_caller}`; `detail: true` adds `words`. `not_found` when there is none.
- **`overlay.list`** → `{overlays: [{id, texts, zones}]}`.

### A window a script asks for: `script.panel.*`

A script has no window (it is a separate process); it **declares** a panel and the app draws it — a
floating `NSPanel`, hidden with the app, opened only when there is an interface (**headless: the
panel exists and no window opens**). One panel per connection (a second `open` replaces the first).
Nothing here is an edit. Same lifetime as the overlays; also closed when its `object` disappears.

Controls: `{id, kind: "bool"|"number"|"button"|"choice"|"progress"|"section", label, value?, min?, max?, step?, unit?,
enabled_by?, options?, presets?, advanced?}`. A `number` needs `min < max` and `step > 0` and a `value` in range (default
`min`); a `choice` (drawn as a pop-up menu) needs a non-empty `options: [{id, label}]` (unique ids),
its `value` is an option **id** (default: the first option) and `values[id]` reads back that id as a
string — `input` / `update` refuse an id that is not one of the options (`bad_params`), and the
option labels, like every label, are the script's own data; a `bool` defaults to false; `enabled_by` names a `bool` control whose being unchecked greys this
one ("a box and a threshold" — the window draws that pair inline). A `number` may declare **`presets`** (revision 6b): an
ordered list of the only values it can hold (at least one, finite, inside `min…max`, no duplicate; refused on any other
kind; a declared `value` must be one of them, default = the first). The window then draws a row of buttons — the number
alone on each (a true minus, an explicit plus: "−60", "+3"), one selected at a time, the `label` and `unit` over it —
instead of a slider, and EVERY door a value comes in by snaps it to the NEAREST preset (a tie goes to the one listed
first): the hand, `input`, `update`, a value remembered under `remember` (even one outside `min…max`, e.g. the value of
an older slider), a step's setting put back by the undo that reveals. The value stays a plain number everywhere
(`values`, a step's `params`, the memory); a step that already holds another number keeps it as it is (only the
control snaps, never history). `advanced: true` hides a control until the hand presses the window's **Expert** button (presentation only: the value is still read back, remembered and settable through `input`). The labels are the SCRIPT's own
data; the app's only texts are Validate / Cancel / Reset / Expert and the default title.

Two kinds are the script's own drawing and hold nothing a hand can set (`input` refuses them):
a `progress` is a bar the script drives — `value` 0…1, or `null` for "working, no idea how far"
(absent = 0); `extension.panel.update` moves it (`values: {id: 0.4}` / `{id: null}`, clamped to 0…1)
and can rename what it says it is doing (`labels: {id: "Transcribing…"}`) — and a `section` is a
heading (a divider and its label) that groups the rows under it. Both are read back in `values`
(`section` has none).

- **`extension.panel.open {title?, controls, object?, status?, busy?, remember?}`** → `{panel_id, rev: 0}`.
  `remember` (a key string, or `true` = the title): see "A panel that remembers" below; `get` answers it as `remember`.
  `bad_params`: duplicate id, `min >= max`, `step <= 0`, value out of range, `enabled_by` not a
  bool, a `choice` with no / duplicate options or a value outside them.
- **`extension.panel.get {panel_id}`** → `{panel_id, rev, state: "open"|"validated"|"cancelled"|"closed",
  values, events: [{button}], status, busy}`. **Reading drains `events`.**
- **`extension.panel.wait {panel_id, since_rev, timeout_ms?}`** — a **long poll**: answers as soon as
  `rev > since_rev` or the state is no longer `open`; at the timeout (≤ 5000, default 1000) it
  answers the current state, **no error** (the timeout is the script's heartbeat — it loops). The
  other connections keep being served while it waits.
- **`extension.panel.update {panel_id, status?, busy?, values?, labels?}`** — the script writes back a status
  line, the busy flag, recalibrated values, progress values, control labels. **Never moves `rev`**: it would wake the script's own
  next `wait`. `rev` moves only when the hand acts.
- **`extension.panel.close {panel_id}`** → `{closed: true}`; the connection closing does the same.
- **`extension.panel.input {panel_id, values?, press?}`** — the HAND's door, for a headless test (the
  window goes through the same store function): sets values (numbers clamped to their range) and/or
  presses a button id, `"validate"` or `"cancel"`. Moves `rev` at once; the window's own slider
  drag coalesces `rev` to 30 Hz with a trailing bump so the last value is never lost.
- **`extension.panel.list`** → `{panels: [{panel_id, title, state, object}]}`.

**A panel that remembers (`remember`).** Each validated setting becomes the default of the next
opening — the memory is the APP's and generic, the script writes nothing. (1) On `open`, every
hand-settable control (bool, number, choice — never a button, a progress or a section) takes the
remembered value if there is one and it still fits: same id, same kind of value, a number within
`min…max`, a choice among the current options; anything else is ignored value by value.
`values` in the answer of `get` already carry them. (2) Only **Validate** stores (`input`
`press: "validate"`); Cancel and the window closing store nothing. (3) The app adds a **Reset**
button to such panels (`input` `press: "reset"`, refused as `bad_params` on a panel without
`remember`): every control returns to the value the script DECLARED, `rev` moves like any hand's
input so the script re-reads them, and the stored entry is erased. (4) Storage: `UserDefaults`,
key `scriptPanel.<remember>`, a flat `{control id: bool | number | string}`. **Under `--no-recent`
or `--headless` nothing is read from or written to the real domain**: the entries live in a
dictionary of the process, with the same behaviour, so a scenario can assert it
(`tools/scenario_breath_eval.py`, section g, also checks that `defaults read` of the bundle shows
no `scriptPanel` key).

### A canvas a script asks for: `script.canvas.*`

**Purpose, and what the app does NOT know.** A script that edits a SIGNAL (a spectrogram it computed, a
mask it wants painted) needs more than a form: a resizable plot, gestures drawn on it, a history, image
layers, a transport. It declares a **canvas** and the app draws it. The app knows **gestures** (a
rectangle, a stroke, a click), the **history** of those gestures (undo / redo), the **layers** of pixels
the script supplies and **playback**. It knows nothing about what a gesture MEANS: each op records its
geometry, its polarity and a snapshot of the values of the controls its tool declares, and the script
interprets them. There is no gain, no dB and no mask anywhere in the app. Reference:
`docs/plan_spectral_editor.md` §2–§3 and §9 (revision 3: modes, entries, polarity);
the test client is `tools/scenario_spectral_editor.py` (section b).

**Lifetime and headless.** Nothing here is an edit: `undo: none`, no dirty flag, nothing saved, nothing in
an undo snapshot. The owner is the connection. A canvas ends (state `closed`, its audio stopped, its window
closed) when `extension.canvas.close` is called, when its connection closes (the record is then removed), when
its `object` disappears, or when the document changes (`project.new`, a load, a tab switch). A second `open`
on a connection replaces its first canvas, which ends `closed`. A connection may hold one panel and one
canvas at once. Headless, the canvas exists but no window opens and no audio device is touched: the
viewport is a nominal plot of 1000 × 500 points fitted to the world, and the transport is a wall-clock model.

**Controls** are exactly the `extension.panel.open` vocabulary (the same parser, the same messages), `remember`
included — but a canvas remembers **live** (revision 4): every change of a hand value is kept for the next
opening, whatever way the window ends (Validate, Cancel, close), and so are its **mode** (when it has `modes`)
and its **tool**, under a second entry `scriptPanel.<key>.canvas` that `press: "reset"` leaves alone (Reset
restores the declared values and erases `<key>`). A remembered tool the canvas no longer declares, or a mode on
a canvas without `modes`, is ignored. The polarity and the listened slot are not remembered. The key is
`scriptPanel.<key>`, and it is ephemeral under `--no-recent` or `--headless`.

**Tools** are gesture kinds: `rect` (a box in data units), `stroke` (a polyline in data units with a diameter
in SCREEN POINTS read from a bound control) and `point` (a click). There is **no Hand tool** any more
(navigation is the wheel, ⇧-wheel, the pinch and Fit; `"hand"` is an ordinary, unknown id); the first
declared tool is active, and with none declared a left click in the plot does nothing. A tool is `{id, kind, label, icon?, params?, size_control?}`: `label` is the script's own text; `icon` an SF
Symbol name (default `rectangle.dashed` / `scribble` / `smallcircle.filled.circle` by kind); `params` lists the
hand-value controls (bool, number or choice) snapshotted into every op of that tool; `size_control` is
required for `stroke` and refused otherwise, and must name a `number` control (the diameter in points, clamped
to 1…1000 when used).

**Axes and warped units.** An axis is `{min, max, unit?, mapping?}`. `unit "s"` gives time rulers, `"Hz"`
Hz / kHz rulers, anything else a number plus the unit. `mapping` is `"lin"` (default) or `"log"` (needs
`min > 0`). Every LENGTH is expressed in WARPED units: axis units on a `lin` axis, octaves on a `log` axis
(`warp(v) = log2(v)`). That is what turns a diameter in points into data units: `size_x = size_pt /
pointsPerX`, `size_y = size_pt / pointsPerY`, with `pointsPerX = plotWidth / warped x span`, frozen when the
gesture starts. Zoom keeps its anchor's warped value fixed; the visible span is bounded to world/10000 on x
and world/1000 on y, and the window stays inside the world.

**Images.** Two raw formats, little-endian, row-major, **row 0 = the top** (y max), column 0 = x min, rows and
columns uniform in warped coordinates: `OBJKCNV1` (indexed: `"OBJKCNV1"`, u32 W, u32 H, f32 value of index 0,
f32 value of index 255, u32 0, a 256 × RGB palette, W·H uint8 indices; size exactly 796 + W·H; it feeds the
pointer readout `v0 + idx·(v255 − v0)/255`, index 0 read "≤ v0") and `OBJKRGB1` (`"OBJKRGB1"`, u32 W, u32 H,
8 zero bytes, W·H premultiplied RGBA; size exactly 24 + 4·W·H). Extensions `.objkcnv` / `.objkrgb`. Any file
ImageIO can read is also accepted, with no readout. Caps: width ≤ 16384, height ≤ 4096, W × H ≤ 32 M.
Writers: `tools/scripts/spectral-editor/canvasfile.py`; the committed fixtures are in `tools/fixtures/spectral/`.

**Layers, `history_rev`, traces.** The BASE image (`set_image`) fixes the world. A **layer** always covers
the world rectangle exactly (the app scales it), is drawn above the base in ascending `z`, and may say which
history revision it reflects. Each history ENTRY carries `active_since`, the history rev at which it last
became active (when added, sealed, and again when redone). `reflected_rev` is the largest `history_rev` any
layer carries (−1 when none does). The app draws the raw TRACE of an op iff its entry's `active_since >
reflected_rev`; `history.unreflected` lists those OP ids, so the rule is testable headless. An undone op's trace disappears at once, while the layer
keeps showing it until the script sends a new one (the window shows "computing" in that gap).

**Modes and polarity** (opt-in: `open {modes: true}`). Two modes — **Instant** (each gesture is applied at
once: one history step, as before) and **Selection** (gestures build a pending selection the hand tunes while
listening, then `commit` makes ONE step). Each gesture carries a **polarity**, `"add"` or `"subtract"`
(Draw / Erase): a property of the gesture, frozen when it starts; the app records it and does not know what
"subtract" does. Without `modes` the canvas is Instant only and no op is ever `subtract`. The mode at opening
is `instant`, or the one remembered when the canvas has a `remember` key (see above). The window, not the script, owns the question "a selection is pending: apply
or ignore?" (a mode switch or Validate); headless, `commit` is "Apply" and `discard` "Ignore".

**History = entries.** ONE linear stack of ENTRIES, a `cursor` over it (the active entries are
`entries[:cursor]`):
- a **draft** — one selection gesture not yet applied: `{"id","kind":"draft","active_since","ops":[op]}`;
- a **step** — a committed step: `{"id","kind":"step","active_since","params":{…},"ops":[op,…]}`. `params` is the
  snapshot of EVERY hand-value control (bool, number, choice) at the moment it was sealed; the app does not
  choose which.

Rules: in Instant a gesture appends a step of one op (`params` = the values at that moment); in Selection it
appends a draft. `commit` REPLACES the trailing active drafts (always contiguous at the top) by ONE step holding
their ops in order, `params` = the values now, and drops the redo tail; with no pending draft it is a no-op.
`discard` REMOVES the trailing active drafts and the redo tail (nothing of them can be redone). Any new entry
drops the redo tail. **`undo` is one ENTRY back**: the last selection gesture alone if the top is a draft, a
WHOLE applied step otherwise (the drafts it was sealed from do not come back); `redo` is one entry forward, a
step coming back whole. Entry ids are monotonic and never reused. `history.pending` = the number of trailing
active drafts. (The pure rules are `objekat/Shared/ExtensionCanvasHistory.swift`, asserted standalone by
`tools/test_script_canvas_history.swift`.)

**An undo that REVEALS (revision 6, Selection mode only).** In a canvas with `modes`, in Selection mode, when the top
of the history is an applied STEP (no draft pending), `undo` removes that step AND brings its selection back as
PENDING: one draft per op, in order (fresh entry ids, same op content and `slot`), and the controls the step had
snapshotted are put back — only the hand values that are not `advanced` and not owned by a tool (a tool's
`params`, its `size_control`): in the spectral editor the gain and the two feathers, not the brush's amount /
hardness / size nor the analysis and display settings. The hand can then tweak and Apply again (a NEW step). With a
selection pending, `undo` is the usual one (the last gesture alone). Instant mode, and a canvas with no `modes`,
undo as before (the whole step is simply removed). **`redo` right after a reveal** puts the original step back
exactly (same ids, same `params`; the pending drafts it came from are removed; the controls are NOT reverted); any
other change of the history (a new gesture, Apply, Ignore, an undo) forgets that redo. The top-level answer of
`input` is unchanged; the revealed selection shows in `history` (`pending`, `entries`) and `values`.

**Op JSON.** `id` is a monotonic integer per canvas, from 1 (also across entries). `params` is the snapshot of
the tool's declared controls AT THE MOMENT of the gesture; later changes of a control never touch an earlier
op. `polarity` is `"add"` or `"subtract"` (always `add` in Instant). `slot` (revision 6, `original | result | delta`) is
the audio slot HEARD when the gesture was drawn: the app only records it (the script reads it: it is how a gesture
made while listening to the Difference acts on the difference); it is kept when a selection is brought back by the
undo below. `active_since` is on the ENTRY, not the op.

```json
{"id":7,"kind":"rect","tool":"rect","x0":…,"x1":…,"y0":…,"y1":…,"params":{"gain":-12},"polarity":"add"}
{"id":8,"kind":"stroke","tool":"brush","points":[[x,y],…],"size_pt":32,"size_x":…,"size_y":…,"params":{…},"polarity":"subtract"}
{"id":9,"kind":"point","tool":"…","x":…,"y":…,"params":{…},"polarity":"add"}
```

**Audio and transport.** Three slots — `original`, `result`, `delta` — each a file path. `offset` is the x
value at which a file's sample 0 plays (default 0). The model
(the store's, the window's and the headless clock's): while playing, `position = anchor + (now − since)`;
stopped, `position = caret`. `listen` is ONE three-state switch, `original | result | delta`: it selects the
slot that is heard (volumes, never a restart). Play starts at the caret and stops the PROJECT's transport; **stop
returns the position to the caret**; reaching the end (the longest file placed at `offset`) is a stop; a seek
while playing jumps there and moves the caret, clamped to [0, end]; a `listen` change touches no clock.

- **`extension.canvas.open {title?, object?, controls?, tools, status?, busy?, modes?, remember?}`** → `{canvas_id,
  rev: 0}`. `modes` (bool, default false) offers the Instant / Selection modes and the draw / erase polarity.
  `bad_params`: a control error (as for a panel), a missing or non-array `tools`, a tool with no id / kind /
  label, a duplicate tool id, an unknown kind, an unknown or non-hand-value control in
  `params`, a missing, unknown, non-number or (on a non-stroke tool) present `size_control`. `not_found`:
  unknown `object`.
- **`extension.canvas.set_image {canvas_id, path, x, y, value_unit?, history_rev?}`** → `{width, height, has_values}`. Sets the
  BASE image and the world. Same axes as before: the view and the layers are kept; otherwise the view is
  refitted and every layer dropped. `history_rev` (revision 4) is the history revision the new picture
  reflects — a script that redraws the spectrogram to show the RESULT says so, and the app counts it with the
  layers' when it decides which raw traces to hide; absent = it reflects nothing (`image.history_rev` in `get`). `not_found` (file), `bad_params` (format, size, caps, `min >= max`, a log
  axis with `min <= 0`, an unknown mapping), `invalid_state` (the canvas is not open). Never moves `rev`.
  **`slot`** (revision 5, `original | result | delta`): the file is then that audio slot's PICTURE, covering the
  SAME world as the base image (a base image must exist; `x` / `y` are ignored; `bad_params` for an unknown slot).
  The plot draws the picture of the slot being HEARD and the base image when that slot has none, so switching
  `listen` switches the picture with no round trip. `path: null` with `slot` removes it. `history_rev` is stored
  per slot picture and counts, with the base image's and the layers', in `reflected_rev`. A new world (new axes)
  drops every slot picture. Never moves `rev`.
- **`extension.canvas.set_layer {canvas_id, layer, path?, history_rev?, opacity?, z?}`** → `{layers: [{layer,
  width, height, path, z, opacity, history_rev}]}` in draw order. `path: null` removes. An existing id is
  replaced: same `z` / `opacity` unless given, `history_rev` as given (none = reflects nothing). `opacity`
  0…1 (default 1), `z` an integer (default 0), at most 8 layers. `invalid_state`: no base image yet.
  `bad_params` / `not_found` as for `set_image`; an empty layer id and a ninth layer are `bad_params`.
- **`extension.canvas.set_audio {canvas_id, original?, result?, delta?, offset?, history_rev?, listen?}`** → `{slots,
  durations, playing, position, caret}`. A slot is a path, `null` to clear it, absent to keep it; every file
  is opened first (`not_found`, `bad_params` if unreadable) so a refused call changes nothing. `history_rev`
  is the revision the files reflect: while `history.rev` is ahead of it the window shows "computing". A
  cleared `result` or `delta` that is being heard (`listen`) falls back to `original`, a cleared `original`
  stops playback. If a playing slot's path changes it is swapped at the same position. `listen`
  (`original | result | delta`, revision 4) chooses the slot heard, applied with the files of the same call:
  `invalid_state` if that slot would be empty (nothing stored), `bad_params` if unknown.
- **`extension.canvas.get {canvas_id, known_history_rev?}`** and **`extension.canvas.wait {canvas_id, since_rev,
  timeout_ms?, known_history_rev?}`** — the panel's long poll (the answer comes as soon as `rev > since_rev`
  or the state is no longer `open`; at the timeout, ≤ 5000 ms, default 1000, it answers the CURRENT state
  with no error). **Reading drains `events`.** `history.entries` is omitted when `known_history_rev ==
  history.rev`.

```json
{"canvas_id","rev","state":"open|validated|cancelled|closed","values":{},"events":[{"button":"id"}],
 "status","busy","remember":null,"tool":"rect"|null,"modes":false,"mode":"instant|select","polarity":"add|subtract",
 "history":{"rev":3,"cursor":2,"count":3,"pending":0,"unreflected":[8],"entries":[…]},
 "image":{"path","width","height","has_values","history_rev",
         "slots":{"original"?:{"path","width","height","history_rev"},…},"shown":"<path drawn now>"}|null,
 "layers":[{"layer","path","width","height","z","opacity","history_rev"}],
 "world":{"x":{"min","max","unit","mapping"},"y":{…}}|null,
 "view":{"x0","x1","y0","y1","width","height"}|null,
 "transport":{"playing","position","caret","listen":"original|result|delta","monitor_db":0.0,
              "slots":{"original":null,"result":null,"delta":null},"durations":{},"audio_history_rev":null}}
```

  `history.entries` lists every entry, undone ones included; the active ones are `entries[:cursor]`. `modes`,
  `mode` and `polarity` are the toggles' state (the window's ⌘ flip is not in it: it only decides the polarity of
  the gesture being drawn). `tool` is `null` when no tool was declared. `view` is in data units, `null` until
  there is a world.
- **`extension.canvas.input {canvas_id, values?, press?, tool?, mode?, polarity?, view?, op?, commit?, discard?,
  undo?, redo?, seek?, listen?, monitor_db?, play?}`** → `{rev, history_rev, cursor, pending, added, committed, discarded}` —
  the HAND's door (the window goes through the same store functions). Applied in this order: values, tool, mode,
  polarity, view, op, commit, discard, undo, redo, seek, listen, monitor_db, play, press.
  - `op` is `{kind: "rect", x0, x1, y0, y1, polarity?}` (sorted and clamped to the world; zero area gives
    `added: false`), `{kind: "stroke", points: [[x, y], …], view_scale?: {x, y}, polarity?}` (2…20000 points,
    kept as given — not clamped; `view_scale` is points per WARPED unit, default the current viewport; a path
    shorter than 1 point on screen gives `added: false`) or `{kind: "point", x, y, polarity?}`. It uses the active
    tool when its kind matches, otherwise the first tool of that kind. `polarity` defaults to the toggle's
    (Selection) or `add` (Instant). `invalid_state`: no world yet, no tool of that kind, `subtract` in Instant.
    `bad_params`: non-finite values, a stroke of too few or too many points, a point at `x <= 0` / `y <= 0` on a
    log axis, a polarity that is neither `add` nor `subtract`.
  - In **Instant** an added op is a history STEP at once (`params` = every hand value then); in **Selection** it
    is a DRAFT (`pending` grows). `commit: true` seals the pending drafts into ONE step (see *History = entries*):
    `committed: true`, and `added: true` too; with nothing pending it is a no-op (`added: false`, `rev`
    unmoved). `discard: true` throws the pending selection away (`discarded`). `undo` / `redo` move ONE entry (in
    Selection mode an undo of an applied step reveals its selection: see *An undo that REVEALS*) and,
    at either end of the history, are no-ops (`rev` unmoved). `added` is true when an op was added or a commit
    sealed something.
  - `tool` takes a declared tool id (`"hand"` is `bad_params`: unknown tool). `mode` is `"instant"` or
    `"select"`: `invalid_state` without `modes` and while a selection is pending (commit or discard it first —
    the window asks); going to Instant puts the polarity toggle back to `add`. `polarity` is the toggle: `"subtract"`
    is `invalid_state` in Instant.
  - `monitor_db` (revision 5) is the LISTENING level in dB, clamped to -20…+20 (0 = unity). It is applied by the
    app on the output of the window's audition (an output gain), so it never touches a file the script wrote, is
    instant, and does not move `rev`. It is the PROJECT's, not the user's: a canvas that declares `remember` keeps
    it in the project document (`canvasSettings[<remember key>].monitorDB`, optional additive key, format version
    unchanged) and `extension.canvas.open` restores it; another project opens at 0 dB.
  - `view` is `{x0, x1, y0, y1}` in data units, clamped to the world. `seek` is clamped to [0, end]. `listen` is
    `"original"`, `"result"` or `"delta"` (`invalid_state` if that slot is empty; there is no separate `delta`
    field any more); `play` true is `invalid_state` without an `original`, and stops the PROJECT's transport;
    `play` false stops. `press` is a button id, `"validate"`, `"cancel"` or (remember canvases) `"reset"`. A canvas
    that is not open answers `invalid_state`.
  - **`rev` moves** on a values change, an added op, a commit, a discard, an undo, a redo and a press; **not** on a
    tool, mode, polarity, view or transport change, nor on anything the script writes back. `history.rev` moves
    only when the active list of entries changes (so a value change with a pending selection moves `rev` but not
    `history.rev`). The fields are applied one after the other: a refusal midway leaves the earlier ones applied
    (the `values` batch alone is all-or-nothing).
- **`extension.canvas.update {canvas_id, status?, busy?, values?, labels?}`** — as for panels; never moves `rev`.
- **`extension.canvas.close {canvas_id}`** → `{closed: true}`.
- **`extension.canvas.list`** → `{canvases: [{canvas_id, title, state, object}]}` (it prunes the canvases whose
  object has gone first).

**Reserved, not implemented:** detail on demand — a future `events` entry `{"detail": {…}}` and a `region`
field on `set_image` and `set_layer`. Version 1 never emits them.

---

## Known reservations

- **Two concurrent clients can interleave their undos** on the asynchronous commands with the
  `bus` policy (laying the undo, then `await`). Harmless in sequential use. The fix
  would be a serialised queue **in the registry**, not a patch in the adapters.
- **The engine's deferred work is not observable** from Swift (see `wait_idle`).
- **`engine_nodes` is `null`** in `perf.census`: the audio graph's node count lives on the
  engine side and exposing it would take modifying `OBJEngineCore`.
