# OBJEKAT

**An object-oriented audio editor (current support is macOS only).**

Following a 2016 graduation thesis of Nicolas Vercambre (ENS Louis Lumière, Sound department). The central idea: replace the *audio track* with the *sound object* (in Pierre Schaeffer's sense) as the structuring primitive of the interface.

**[The original thesis is available here (PDF, in French)](OBJEKAT%20-%20claude%20project/M%C3%A9moire%20-%20Objekat%20-%20Nicolas%20Vercambre%202016.pdf)**


## Progress

The app runs: an object timeline, nested groups, stems and auxiliaries, an FX chain shown by the synoptic, MIDI clips + a basic piano roll, **automation**, and the **loop** of a clip, of a group or of a MIDI clip. I also introduced **consolidated objects**, which are basically a freeze or wav render of a clip or a group, but that you can revert back to a previous "live" state if needed.

It can also be driven **with no interface**: a command API over a UNIX socket (~105 commands) gives outside access to everything the interface does — it is the project's test harness. See [`docs/command_api.md`](OBJEKAT%20-%20claude%20project/docs/command_api.md).

It has been thought out to be usable by an AI like Claude. The projects are JSON, easy to understand / edit, and it can also run the app headless to automate some things.

There is also a starting point to add custom scripts / extensions. It hasn't been deeply tested so don't expect much from it so far.

Not yet implemented: audio / MIDI recording, advanced export options (stems / objects).

Everything is fully vibe coded with Claude Code, closely monitored in the first steps and not so much since Opus 5. The program runs well but the .md documents are quite a mess.


## Technical stack

- **macOS 12.0** (Monterey) as the deployment target, **universal binary (arm64 + x86_64)**, SwiftUI. Observation is backed by [swift-perception](https://github.com/pointfreeco/swift-perception) so the same code runs on macOS 12 and 13, where SwiftUI's own Observation does not exist; newer SwiftUI features have a fallback below macOS 14/15 (`objekat/Shared/Compat/`). Built with Xcode 26.2: a Swift 6 compiler, driving the target in language mode 5.
- **Audio engine**: OBJEKAT's own, written in Rust (`tools/moteur-rust-proto/`). [JUCE](https://github.com/juce-framework/JUCE) 8.0.13, a submodule in `JUCE/`, reads the files, hosts the plugins and drives the sound cards. Until December 2026 the app ran on a patched Tracktion Engine; the tag `avec-tracktion` is the last commit that has it.
- **Swift ↔ C++ bridge**: an Objective-C++ (`.mm`) wrapper exposing a simple API to Swift.
- **Build**: Xcode (`objekat.xcodeproj`) and Rust (`cargo`): the engine is built by a phase of the Xcode project, JUCE's modules are compiled inside the target.


## Folder structure

```
objekat/
├── README.md                     # this file
├── INSTALL.md                    # installing and building on a fresh machine
├── CLAUDE.md                     # the continuity memo, loaded automatically by Claude Code
├── LICENSE  NOTICE               # the AGPLv3, and the third-party components
├── objekat/                      # Swift sources + the Obj-C++ bridge
├── objekat.xcodeproj             # the Xcode project — target and scheme `objekat`
├── lame-3.100/                   # LAME, vendored and cut down to what is compiled
├── tools/                        # CLI, MCP, test scenarios, i18n
│   └── moteur-rust-proto/        # the audio engine, in Rust
├── JUCE/                         # a submodule, on an official JUCE commit
├── ARA_SDK/                      # two submodules (Melodyne and other ARA plugins)
├── third_party/libsamplerate/    # the tables of its sinc filters
└── OBJEKAT - claude project/     # the reference documents
    ├── OBJEKAT_thesis_digest.md  # a structured digest of the 2016 thesis
    ├── OBJEKAT_work_plan.md      # the 2026 plan/roadmap
    ├── Mémoire - Objekat - Nicolas Vercambre 2016.pdf
    └── docs/                     # architecture decisions, command API, glossary
```

> The submodules come down with a `git clone --recurse-submodules`. On a fresh machine, see
> [`INSTALL.md`](INSTALL.md).


## Guiding principles

1. **The sound object is the primitive everywhere** — the Swift model, the bridge's API, the structure inside the engine. No engine concept may leak into the UI layer.
2. **A strict UI ↔ engine decoupling** — the Swift layer has no direct dependency on JUCE. Everything goes through the Obj-C++ bridge's API.
3. **Short iterations** in the Lean Startup spirit — one testable deliverable at each phase.
4. **Test on real editing sessions as soon as possible** — the conclusion of the 2016 thesis was clear: only prolonged use reveals the inconsistencies.


## Getting started

```sh
git clone --recurse-submodules https://github.com/nicolasvair/objekat
cd objekat
xcodebuild -project objekat.xcodeproj -scheme objekat -configuration Debug build
```

macOS 12.0 or newer to run (Apple Silicon and Intel), Xcode 26.2 to build. The `--recurse-submodules` is not optional: it is what brings the
patched engine down. The project signs ad hoc — no Apple account, no development team.

- The detail, and what to do if the clone fails: [INSTALL.md](INSTALL.md).
- Picking up the thread of development: [CLAUDE.md](CLAUDE.md) — the state of play and the traps.


## Thanks

The signed and notarised releases are made possible by **Label Pêche**, who lend the project
their Apple developer account. OBJEKAT is not otherwise affiliated with them — many thanks.


## Contact

Questions, bug reports, patches: **ruisseaux-chances-1r@icloud.com**.


## Licence

OBJEKAT is free software, under the **[GNU Affero General Public License v3](LICENSE)** or
later. Copyright © 2026 Nicolas Vair.

The Affero clause is inherited rather than chosen: the app is built on JUCE, and the free option
of JUCE 8 is the AGPLv3. For a desktop application
run on one's own machine that clause never comes into play — it is about users interacting with
the software remotely, over a network.

The third-party components and their respective licences — JUCE
(AGPLv3), Tracktion Engine (GPL3, parts reproduced in the engine), LAME (LGPL2 or later), libsamplerate (BSD) — are listed in [NOTICE](NOTICE), which also sets out the
reasoning in full.
