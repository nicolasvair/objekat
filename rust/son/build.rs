//! Compile la part de JUCE des fichiers son et des cartes (L3-2), et les tables de sinc.
use std::path::Path;

fn main() {
    let racine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let (modules, sinc) = (racine.join("JUCE/modules"), racine.join("third_party/libsamplerate"));
    assert!(modules.join("juce_core").is_dir(), "JUCE absent : git submodule update --init JUCE");
    let systeme = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    let mac = systeme == "macos";

    let mut c = cc::Build::new();
    c.cpp(true)
        .std("c++20")
        .include(&modules)
        .include("hote")
        .include(modules.join("juce_audio_processors_headless/format_types/VST3_SDK"))
        .warnings(false)
        .opt_level(2);
    for (nom, valeur) in [
        ("JUCE_GLOBAL_MODULE_SETTINGS_INCLUDED", "1"),
        ("JUCE_STANDALONE_APPLICATION", "1"),
        ("JUCE_USE_CURL", "0"),
        ("JUCE_DIRECTSOUND", "0"),
        ("JUCE_WEB_BROWSER", "0"),
        ("JUCE_USE_MP3AUDIOFORMAT", "1"),
        ("JUCE_PLUGINHOST_VST3", "1"),
        ("NDEBUG", "1"),
    ] {
        c.define(nom, valeur);
    }
    if mac {
        c.define("JUCE_PLUGINHOST_AU", "1");
    }
    if systeme == "windows" {
        c.flag("/EHsc").flag("/bigobj");
    } else if !mac {
        // Sur Mac, comme l'app Swift : un réglage de plugin se joue au dernier bit.
        c.flag("-ffp-contract=off");
    }
    for module in [
        "juce_core",
        "juce_events",
        "juce_data_structures",
        "juce_audio_basics",
        "juce_audio_formats",
        "juce_audio_devices",
        "juce_audio_processors_headless",
    ] {
        c.file(modules.join(module).join(format!("{module}.{}", if mac { "mm" } else { "cpp" })));
    }
    c.file(modules.join("juce_core/juce_core_CompilationTime.cpp"))
        .file("hote/fichiers.cpp")
        .file("hote/cartes.cpp")
        .file("hote/plugins.cpp");
    c.compile("hote");

    cc::Build::new().include(sinc).file("hote/sinc.c").warnings(false).compile("sinc");

    println!("cargo:rerun-if-changed=hote");
    println!("cargo:rerun-if-changed={}", modules.join("juce_core/system/juce_StandardHeader.h").display());
    let cadres: &[&str] = match systeme.as_str() {
        "macos" => {
            &["Foundation", "AppKit", "IOKit", "Security", "Accelerate", "CoreAudio", "CoreMIDI", "AudioToolbox", "AudioUnit"]
        }
        _ => &[],
    };
    cadres.iter().for_each(|f| println!("cargo:rustc-link-lib=framework={f}"));
    let autres: &[&str] = match systeme.as_str() {
        "linux" => &["asound", "dl", "pthread", "rt"],
        "windows" => &["ole32", "oleaut32", "shell32", "user32", "winmm", "avrt"],
        _ => &[],
    };
    autres.iter().for_each(|l| println!("cargo:rustc-link-lib={l}"));
}
