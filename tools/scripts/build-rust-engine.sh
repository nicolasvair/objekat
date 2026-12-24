#!/bin/sh
# Run Script build phase "Rust engine": tools/moteur-rust-proto/engine → ${TARGET_TEMP_DIR}/libobjproto.a, one slice per
# architecture of this build. Always in release: a debug build of an audio engine is of no use. cargo decides what is stale.
set -e
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v cargo >/dev/null 2>&1; then echo "error: Rust is missing (https://rustup.rs), needed by the Rust engine"; exit 1; fi
SRC="${SRCROOT}/tools/moteur-rust-proto/engine"; OUT="${TARGET_TEMP_DIR}/libobjproto.a"; WORK="${TARGET_TEMP_DIR}/rust"
set --
for A in ${ARCHS}; do
    case "$A" in arm64) T=aarch64-apple-darwin ;; *) T=x86_64-apple-darwin ;; esac
    # Xcode's own variables (SDKROOT, …) would reach the linker of build scripts.
    env -i HOME="$HOME" PATH="$PATH" MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET}" CARGO_TARGET_DIR="$WORK" \
        cargo build --release --offline --quiet --manifest-path "$SRC/Cargo.toml" --target "$T"
    set -- "$@" "$WORK/$T/release/libobjproto.a"
done
lipo -create "$@" -output "$OUT.new"
if cmp -s "$OUT.new" "$OUT"; then rm "$OUT.new"; else mv "$OUT.new" "$OUT"; fi
