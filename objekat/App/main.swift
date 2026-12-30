import AppKit
import SwiftUI

// An EXPLICIT entry point, in place of `@main` on `objekatApp`.
//
// With no argument, the SwiftUI app starts exactly as before: `objekatApp.main()` is what the
// `@main` attribute used to call for us. With `--headless`, no scene is instantiated and we
// enter a run loop with no window — see HeadlessRunner for why AppKit is still required.
//
// This file MUST be called main.swift: it is the only name where Swift accepts top-level code,
// and its presence in turn demands that `objekatApp` no longer carry `@main` (two entry points
// would be a compile error).

// `--osc-helper <port>`: this binary relaunched as the OSC helper process (@see OSCHelper) — nothing else is built.
if let i = CommandLine.arguments.firstIndex(of: "--osc-helper") {
    let port = CommandLine.arguments.count > i + 1 ? Int(CommandLine.arguments[i + 1]) ?? 8000 : 8000
    OSCHelper.run(port: port)
}

// `pluginhost …`: this binary relaunched as the host of isolated plugins (@see RustEngine/OBJRustPluginHost.h).
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "pluginhost" {
    MainActor.assumeIsolated { PluginHostControls.install() }
    objRunPluginHost(CommandLine.argc, UnsafeRawPointer(CommandLine.unsafeArgv).assumingMemoryBound(to: UnsafePointer<CChar>?.self))
}

let launchArguments = LaunchArguments.process

// Before any view: `Bundle` freezes the language on the first text asked of it, and a window
// already built does not get retranslated.
Localization.applyLaunchOverride(launchArguments)

// The diagnostic journal comes BEFORE the engine, so that what the engine does while it builds
// (opening the card, scanning plugins) is already on record — and a crash there too. The app only
// WRITES it; reading a dead session is `tools/diag_latest.py`'s job, run by hand.
if Diag.shouldStartAtLaunch(preference: UserDefaults.standard.bool(forKey: "pref.diagnosticLog")) {
    Diag.start()
}

// Before the engine is built: it is `-[OBJEngineCore init]` that opens the audio device.
OBJEngineCore.setAudioDisabled(launchArguments.noAudio)
// Same moment, same reason. `--no-audio` outranks it (the engine drops the virtual card then).
OBJEngineCore.setVirtualAudio(launchArguments.virtualAudio, spec: launchArguments.virtualAudioSpec)

// `--virtual-midi`: the in-process MIDI input of the tests (before the engine, like the card).
OBJEngineCore.setVirtualMidi(launchArguments.virtualMidi)

if launchArguments.headless {
    MainActor.assumeIsolated { HeadlessRunner.run(launchArguments) }
} else {
    if #available(macOS 13, *) {
        objekatApp.main()
    } else {
        objekatAppLegacy.main()
    }
}
