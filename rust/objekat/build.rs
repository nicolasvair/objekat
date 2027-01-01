//! Sous Windows, le fil principal n'a que 1 Mo de pile : autant que sur les deux autres systèmes, pour lire des groupes imbriqués.
fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        println!("cargo:rustc-link-arg-bins=/STACK:8388608");
    }
}
