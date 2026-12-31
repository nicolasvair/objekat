# Hydra, an extension of OBJEKAT

Image effects written in the language of [Hydra](https://hydra.ojack.xyz): pictures made out of nothing, or a clip's
picture treated, with knobs that automate like any effect. OBJEKAT itself holds only a shader engine; the language, its
functions and its ready-made models are in this folder.

## Install, remove

```bash
tools/scripts/hydra/install.sh
```

It links this folder into `~/Library/Application Support/Objekat/Extensions`. Then reload the extensions from OBJEKAT's
Extensions menu, or relaunch. To remove it, delete the link and reload.

Without it, a project that uses Hydra opens and saves with nothing lost: its cards are greyed, keep their code, knobs
and curves, and let the picture through. They work again once the extension is back. The models you saved yourself are
in OBJEKAT's own preset folder and are never touched.

## Files

| file | what it is |
|---|---|
| `manifest.json` | the extension, and the language it brings |
| `hydra.js` | the compiler: eight modules of hydra-synth 1.4.0, then the small world a code runs in |
| `models.json` | the ready-made codes, their groups and the names of their knobs, in French, English and Spanish |
| `NOTICE`, `LICENSE` | Hydra's authors, and the GNU AGPL v3 that covers it |

Not there: the camera, the screen, video or image files, the sound (`a.fft` is silence), any loading from the network.

## The contract: bringing another language

An extension brings a language of image effects with `image_effect` in its `manifest.json`. It then needs no `executable`.

```json
{ "name": "Hydra", "image_effect": { "language": "hydra", "compiler": "hydra.js", "models": "models.json" } }
```

`language` is what the projects record: never change it once published. Two extensions cannot bring the same one.
`models` is optional.

**The compiler** is one JavaScript file, run in JavaScriptCore with no file, network, page or timer. Each card has a
world of its own. The file leaves a global object `__objekat`, which the app takes away before the user's code runs:

| function | role |
|---|---|
| `begin()` | before the user's code is evaluated |
| `describe(trial)` | after it. JSON text: `{ shown, sliders: [{ name, value, min, max, step? }], passes: [{ output, frag, uniforms: [[name, type]], textures: [name] }] }`. `trial`: evaluate one frame, to find every slider |
| `frame(json)` | the values of one frame. Receives `{ time, bpm, sliders: { name: number }, step, width, height }`, answers `{ time, passes: [{ output, values }] }`, one value per uniform, in order. `time * bpm / 60` is the beats gone by: where the tempo varies, `bpm` is its mean since `time` 0 |
| `read(code)` | optional. JSON text `{ memory, chain, follows }`, from the text alone: the picture depends on the ones before; the code is one plain chain; that chain continues from the entering picture |
| `join(codes)` | optional. Chains that follow each other as one code, or null. The knob `Angle` of the second is then named `1\|Angle` |
| `mix(code, mode, knob)` | optional. A chain mixed with the entering picture (`blend`, `add`, `mult`, `diff`, `modulate`), the amount being the knob `knob`; or null |

`frag` is a GLSL ES fragment shader; the app turns it into Metal. The outputs are `o0` to `o3`, and `s0` is the entering
picture. The same frame must always give the same values: the preview and the export are drawn apart. An error thrown may
carry `reason` (`sliderName`, `sliderNumbers`, `unavailable`, `unknown`) and `name`, which the app says in its own words.

**The models**: `{ empty, about, errors, groups: [{ id, source, title }], knobs: { key: name }, models: [{ id, group, name,
code: [lines] }] }`. A text is a string, or `{ "en": …, "fr": …, "es": … }`. `empty` is a new card's code. In a model,
`"{key}"` takes the knob's name from `knobs`. The user's own models are listed in the groups `source` and `effect`.
