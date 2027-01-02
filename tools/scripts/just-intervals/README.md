# Just intervals, an extension of OBJEKAT

A piano divides the octave in twelve equal steps, so that every key sounds alike. Two notes sound perfectly still together
when their frequencies are in a simple ratio, and those fall a little beside the steps: a true major third (5/4) is 14
hundredths of a semitone lower than the piano's, a true fifth (3/2) 2 higher. This extension draws where they are, in the
piano roll of an MPE clip, counted from a reference note: usually the root of the chord or the key.

It also tunes a clip for you (below). The lines change no sound. Show the pitch of the notes, choose a tuning in the « grid »
selector, then bend each one: it snaps to the lines (⌘ lets go, ⇧ is finer).

| tuning | for |
|---|---|
| Just | thirds and sixths that do not beat: chords held long |
| Just, natural seventh | the same, with the seventh of the harmonics (7/4), very low: sevenths that melt into the chord |
| Pythagorean | made of true fifths only: melodies, open fifths; its thirds are tense |

## One interval round a note

Under an MPE clip, the « interval » selector beside the grid chooses one true interval, or none: octave, fifth, fourth, sixths,
thirds, natural seventh, from the simplest ratio to the least, each with its size in semitones. Select one note: two green lines
show where that interval is, above it and below it, and the other notes snap there when bent.

## Tune the reference

In the « Tuning » menu of an MPE clip that is the *reference* of the project, « Tune… » opens a panel; what it does is seen and
heard while you move it. « Hear the tuning » off gives the notes back as they were, to compare; the panel stays open and keeps its
settings. Validate keeps the tuning, on or off (one undo), Cancel gives everything back. With notes selected, they alone move, and
the others hold them.

Three forces pull on each note, like springs, and it rests where they balance:

- the notes it sounds with, each towards the true interval;
- the piano, which stops the whole from drifting;
- the chord before, for a note both have in common.

| setting | from | to |
|---|---|---|
| Purity | the piano | pure chords |
| Held notes | a note two chords have in common moves to suit each | it keeps its height |
| Seventh | classic (9/5 or 16/9) | natural (7/4), in the chords that have one: a major third and a seventh over the same root |

It sets where each note starts, at most a quarter tone from the piano, and keeps the shape of its pitch curve. It always starts
again from the piano, so doing it twice adds nothing up. Nothing is computed again behind your back: the clips that follow the
reference go with it by themselves.

The calculation is `tune.py` (the Python of macOS, nothing to install), and `python3 test_tune.py` checks it alone.

## Install, remove

```bash
tools/scripts/just-intervals/install.sh
```

It links this folder into `~/Library/Application Support/Objekat/Extensions`. Then reload the extensions from OBJEKAT's
Extensions menu, or relaunch. To remove it, delete the link and reload: a project that used it keeps its choice.

## The contract: bringing other tunings

`"tunings": "tunings.json"` in a `manifest.json`; no `executable` is needed for that. The file:

```json
{ "tunings": [ { "id": "just", "name": { "en": "Just", "fr": "Juste" }, "ratios": ["1/1", "16/15", "…"] } ] }
```

`id` is what the projects record: never change it once published. `name` is a string, or one per language. `ratios`: twelve,
one per semitone from the reference note up, the first `1/1`, each within half a semitone of its step.

## The contract: bringing other intervals

`"intervals": "intervals.json"` in a `manifest.json`; no `executable` is needed for that either. The file:

```json
{ "intervals": [ { "ratio": "3/2", "name": { "en": "Fifth", "fr": "Quinte" } } ] }
```

The selector keeps their order and works out the semitones. `ratio`: above 1, once each; it is what the projects record. Two
extensions that bring the same ratio: the first in alphabetical order names it.

## The contract: another way to tune

`"tuner": true` with an `executable`: « Tune… » launches it with the clip in `OBJEKAT_OBJECT_IDS`. It reads `midi.reference_notes`,
opens a panel (`extension.panel.open`) and lays its heights with `midi.tune_notes {id, heights, panel_id}`, as often as it likes:
the app keeps the shape of the curves, makes it one undo, and gives everything back unless the panel is validated. If several
extensions tune, the first in alphabetical order is used.
