# Installing OBJEKAT on a fresh machine

## Prerequisites

- macOS 12.0 (Monterey) or newer, Apple Silicon or Intel — that is the project's deployment target. The Release build is universal (arm64 + x86_64).
- **Xcode 26.2 or newer.** That is the only version the project has been built with; nothing
  lower has been tried, so "or newer" is a fact and the floor is a guess. What the project
  actually asks of it: the macOS 26 SDK, a Swift 6 compiler driving the target in **language
  mode 5** (`SWIFT_VERSION = 5.0`), and a deployment target of macOS 12.0. If an older Xcode
  builds it, so much the better — but you will be the first to know.
- **Rust** (`cargo`, from <https://rustup.rs>), stable: the audio engine, `tools/moteur-rust-proto/engine`, is built by a phase
  of the Xcode project. No crate is downloaded. The Release build is universal, so it needs both targets:
  `rustup target add aarch64-apple-darwin x86_64-apple-darwin`.
- `git`.

## Clone

```sh
git clone --recurse-submodules https://github.com/nicolasvair/objekat
```

The submodules are JUCE (official commit `37c894f83d3`, 8.0.13, no patch) and the ARA SDK. On a clone made without
`--recurse-submodules`: `git submodule update --init JUCE ARA_SDK/ARA_API ARA_SDK/ARA_Library`.

A clone from before 28 December 2026 still holds the old engine: after pulling, `git submodule sync`, the command above, then delete the
leftover folder `tracktion_engine/`.

## The ARA SDK (Melodyne and other ARA plugins)

`ARA_SDK/ARA_API` and `ARA_SDK/ARA_Library` are two small submodules (Celemony's official
repositories, tag `releases/2.3.0`, Apache-2.0). They come down with the clone.

## Building

```sh
open objekat.xcodeproj
```

Target and scheme `objekat`. JUCE and the engine are built inside the target: no
separate build, but the first compilation is long. From the command line, without opening
anything:

```sh
xcodebuild -project objekat.xcodeproj -scheme objekat -configuration Debug build
```

### Signing: nothing to arrange

The project is committed with **no development team**, and signs **ad hoc** (`CODE_SIGN_IDENTITY
= "-"`, what Xcode calls "Sign to Run Locally"). It therefore builds and runs with no Apple
account of any kind — that is the point: a repository that demands somebody else's team is a
repository nobody can build.

The app's entitlements survive that signature. They are hardened-runtime exceptions
(`disable-library-validation`, `allow-unsigned-executable-memory`) needed to host plugins, and
they call for no provisioning profile. Verified: the build signs `adhoc`, the entitlements are
present in the binary, and the headless smoke scenario runs.

You only need a real identity to **distribute** the app — notarised, opened on someone else's
machine. In that case, in Xcode ▸ Signing & Capabilities, pick your team and switch signing back
to Automatic. **Do not commit that change**: it is yours, not the project's. Or, to leave the
project file untouched:

```sh
xcodebuild -project objekat.xcodeproj -scheme objekat \
    DEVELOPMENT_TEAM=YOURTEAMID CODE_SIGN_STYLE=Automatic build
```

## Checking that it runs

With no window opened, using the repository's smoke scenario:

```sh
objekat.app/Contents/MacOS/objekat --headless --no-audio --no-recent \
    --exec=tools/smoke.jsonl
```

`--no-recent` keeps a trial run out of "Recent projects". Arguments are **always** written as
`--key=value`: an orphan argument starts the app with no window, silently. The complete command
API is documented in
[`OBJEKAT - claude project/docs/command_api.md`](OBJEKAT%20-%20claude%20project/docs/command_api.md).
