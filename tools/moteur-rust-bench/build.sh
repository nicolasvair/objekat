#!/bin/zsh
# Banc de latence Rust + C++ : compile dans build/. JUCE est LU dans le checkout voisin (jamais modifié).
set -e; setopt pipefail
HERE=${0:A:h}; OUT=$HERE/build; mkdir -p $OUT/obj
JUCE_DIR=${JUCE_DIR:-$HERE/../../../objekat/tracktion_engine/modules/juce/modules}
DEFS=(-DJUCE_GLOBAL_MODULE_SETTINGS_INCLUDED=1 -DJUCE_STANDALONE_APPLICATION=1 -DJUCE_PLUGINHOST_AU=1 -DJUCE_PLUGINHOST_VST3=1
      -DJUCE_PLUGINHOST_ARA=0 -DJUCE_USE_CURL=0 -DJUCE_WEB_BROWSER=0 -DNDEBUG=1 -DJUCE_DISPLAY_SPLASH_SCREEN=0)
FLAGS=(-std=c++20 -O3 -ffp-contract=off -arch arm64 -mmacosx-version-min=14.4 -I$JUCE_DIR
       -I$JUCE_DIR/juce_audio_processors_headless/format_types/VST3_SDK -I$HERE -w)
FW=(-framework Cocoa -framework Foundation -framework IOKit -framework Security -framework Accelerate -framework CoreAudio
    -framework CoreMIDI -framework AudioToolbox -framework CoreAudioKit -framework QuartzCore)
typeset -A SRC
for m in juce_core juce_events juce_audio_basics juce_audio_processors_headless; do SRC[$m]=$JUCE_DIR/$m/$m.mm; done
SRC[juce_ctime]=$JUCE_DIR/juce_core/juce_core_CompilationTime.cpp
pids=()
for m f in ${(kv)SRC}; do [[ -f $OUT/obj/$m.o ]] || { clang++ -x objective-c++ $FLAGS $DEFS -c $f -o $OUT/obj/$m.o & pids+=$!; }; done
for f in bench plughost pingpong; do clang++ -x objective-c++ $FLAGS $DEFS -c $HERE/$f.cpp -o $OUT/obj/$f.o & pids+=$!; done
clang++ $FLAGS -Wall -c $HERE/engine_cpp.cpp -o $OUT/obj/engine_cpp.o & pids+=$!
(cd $HERE/engine-rs && MACOSX_DEPLOYMENT_TARGET=12.0 cargo build --release --offline --quiet) & pids+=$!
for p in $pids; do wait $p; done
J=($OUT/obj/juce_*.o)
clang++ -arch arm64 $OUT/obj/bench.o $OUT/obj/engine_cpp.o $J $HERE/engine-rs/target/release/libobjengine.a $FW -o $OUT/mrb-bench
clang++ -arch arm64 $OUT/obj/plughost.o $J $FW -o $OUT/mrb-plughost
clang++ -arch arm64 $OUT/obj/pingpong.o $FW -o $OUT/mrb-pingpong
echo "ok: $OUT"
