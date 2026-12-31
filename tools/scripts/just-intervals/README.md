# Just intervals, an extension of OBJEKAT

A piano divides the octave in twelve equal steps, so that every key sounds alike. Two notes sound perfectly still together
when their frequencies are in a simple ratio, and those fall a little beside the steps: a true major third (5/4) is 14
hundredths of a semitone lower than the piano's, a true fifth (3/2) 2 higher. This extension draws where they are, in the
piano roll of an MPE clip, counted from a reference note: usually the root of the chord or the key.

It changes no sound. Show the pitch of the notes, choose a tuning in the « grid »
selector, then bend each one: it snaps to the lines (⌘ lets go, ⇧ is finer).

| tuning | for |
|---|---|
| Just | thirds and sixths that do not beat: chords held long |
| Just, natural seventh | the same, with the seventh of the harmonics (7/4), very low: sevenths that melt into the chord |
| Pythagorean | made of true fifths only: melodies, open fifths; its thirds are tense |

## Install, remove

```bash
tools/scripts/just-intervals/install.sh
```

It links this folder into `~/Library/Application Support/Objekat/Extensions`. Then reload the extensions from OBJEKAT's
Extensions menu, or relaunch. To remove it, delete the link and reload: a project that used it keeps its choice.

## The contract: bringing other tunings

`"tunings": "tunings.json"` in a `manifest.json`; no `executable` is needed. The file:

```json
{ "tunings": [ { "id": "just", "name": { "en": "Just", "fr": "Juste" }, "ratios": ["1/1", "16/15", "…"] } ] }
```

`id` is what the projects record: never change it once published. `name` is a string, or one per language. `ratios`: twelve,
one per semitone from the reference note up, the first `1/1`, each within half a semitone of its step.
