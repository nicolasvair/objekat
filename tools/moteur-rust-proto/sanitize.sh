#!/bin/zsh
# Le prototype sous un détecteur, dans build/<nom>/op-proto. Rien à installer : les moteurs d'exécution viennent d'Xcode et de Rust stable.
#   ./sanitize.sh tsan        accès concurrents (ThreadSanitizer), Rust et hôte C++
#   ./sanitize.sh cov         couverture du Rust : lancer avec LLVM_PROFILE_FILE=X-%p.profraw, puis voir invariants/README.md
# build.sh d'abord : les objets de JUCE en viennent, tels quels.
set -e; HERE=${0:A:h}; K=$1; O=$HERE/build/$K; A=$HERE/build/arm64; T=aarch64-apple-darwin; mkdir -p $O; export PATH=$HOME/.cargo/bin:$PATH
if pgrep -x xcodebuild cargo >/dev/null; then echo "refus : un autre build tourne"; exit 9; fi
JUCE_DIR=${JUCE_DIR:-$HERE/../../../objekat/tracktion_engine/modules/juce/modules}
eval "$(grep -E '^(DEFS=|      -DJUCE_USE|FW=)' $HERE/build.sh)"
case $K in
  tsan) R="-Zsanitizer=thread -Cunsafe-allow-abi-mismatch=sanitizer"; C=(-fsanitize=thread);;
  cov)  R="-Cinstrument-coverage"; C=(-fprofile-instr-generate);;
  *) sed -n 2,5p $0; exit 2;; esac
(cd $HERE/engine && RUSTC_BOOTSTRAP=1 RUSTFLAGS="$R -Cdebuginfo=1" MACOSX_DEPLOYMENT_TARGET=12.0 cargo build --release --offline --quiet --target $T --target-dir $O/target)
HC=($C); [[ $K == cov ]] && HC=()
clang++ -x objective-c++ -std=c++20 -O1 -g -ffp-contract=off -arch arm64 -mmacosx-version-min=12.0 -w $DEFS $HC -I$JUCE_DIR -I$JUCE_DIR/juce_audio_processors_headless/format_types/VST3_SDK -I$HERE -c $HERE/host.cpp -o $O/host.o
# Quatre routines de personnalité, une de trop pour la table compacte.
clang++ $C -Wl,-no_compact_unwind -arch arm64 -mmacosx-version-min=12.0 ${(f)"$(ls $A/*.o | grep -v /host.o)"} $O/host.o $O/target/$T/release/libobjproto.a $FW -o $O/op-proto
codesign -s - -f $O/op-proto 2>/dev/null; echo "ok: $O/op-proto"
