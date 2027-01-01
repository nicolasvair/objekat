//! Compile l'hôte JUCE (`hote/`) et le plugin témoin. JUCE est le sous-module du dépôt.
fn main() {
    let juce = std::path::absolute("../../../JUCE").expect("chemin");
    assert!(juce.join("CMakeLists.txt").exists(), "JUCE absent : git submodule update --init JUCE");
    println!("cargo:rerun-if-changed=hote");
    let out = cmake::Config::new("hote")
        .define("JUCE_DIR", &juce)
        // Le C++ toujours optimisé : en Debug, JUCE se lie à une autre bibliothèque d'exécution sous Windows.
        .profile("Release")
        .build_target("tout")
        .build();
    println!("cargo:rustc-env=ESSAI_SORTIE={}", out.join("build/sortie").display());
}
