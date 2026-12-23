#!/bin/zsh
# Prototype du moteur Rust : compile dans build/. JUCE est LU dans le checkout voisin, jamais modifié.
#   ./build.sh [arch ...]      défaut : arm64. « arm64 x86_64 » fait le binaire universel (cible Rust x86_64 requise).
set -e; setopt pipefail
# Un seul build à la fois sur cette machine : refuse si une autre session compile.
if pgrep -x xcodebuild cargo >/dev/null; then echo "refus : un autre build tourne"; ps -o pid,command -p $(pgrep -x xcodebuild cargo | paste -sd, -) | cut -c1-140; exit 9; fi
HERE=${0:A:h}; OUT=$HERE/build; ARCHS=(${@:-arm64}); export PATH=$HOME/.cargo/bin:$PATH
JUCE_DIR=${JUCE_DIR:-$HERE/../../../objekat/tracktion_engine/modules/juce/modules}; SRC_DIR=$JUCE_DIR/../../3rd_party/libsamplerate
DEFS=(-DJUCE_GLOBAL_MODULE_SETTINGS_INCLUDED=1 -DJUCE_STANDALONE_APPLICATION=1 -DJUCE_PLUGINHOST_AU=1 -DJUCE_PLUGINHOST_VST3=1 -DJUCE_PLUGINHOST_ARA=0
      -DJUCE_USE_CURL=0 -DJUCE_WEB_BROWSER=0 -DNDEBUG=1 -DJUCE_DISPLAY_SPLASH_SCREEN=0 -DJUCE_USE_MP3AUDIOFORMAT=1)
FW=(-framework Cocoa -framework Foundation -framework IOKit -framework Security -framework Accelerate -framework CoreAudio -framework CoreMIDI -framework AudioToolbox -framework CoreAudioKit -framework QuartzCore -framework Carbon -framework WebKit -framework Metal -framework MetalKit)
BINS=()
for A in $ARCHS; do
  O=$OUT/$A; mkdir -p $O; T=${${A/arm64/aarch64}}-apple-darwin
  FLAGS=(-O3 -ffp-contract=off -arch $A -mmacosx-version-min=12.0 -w)
  CXX=(clang++ -x objective-c++ -std=c++20 $FLAGS $DEFS -I$JUCE_DIR -I$JUCE_DIR/juce_audio_processors_headless/format_types/VST3_SDK -I$HERE)
  pids=()
  for m in juce_core juce_events juce_data_structures juce_audio_basics juce_audio_formats juce_audio_devices juce_audio_processors_headless juce_graphics juce_gui_basics juce_gui_extra juce_audio_processors; do
    [[ -f $O/$m.o ]] || { $CXX -c $JUCE_DIR/$m/$m.mm -o $O/$m.o & pids+=$!; }; done
  # Les morceaux de l'interface de JUCE que ses .mm n'incluent pas (fenêtres des plugins, hôte seulement).
  for x in juce_graphics/juce_graphics_Harfbuzz juce_gui_basics/juce_gui_basics_{2,3,4,5}; do [[ -f $O/${x:t}.o ]] || { $CXX -c $JUCE_DIR/$x.cpp -o $O/${x:t}.o & pids+=$!; }; done
  [[ -f $O/sheenbidi.o ]] || { clang $FLAGS $DEFS -I$JUCE_DIR -c $JUCE_DIR/juce_graphics/juce_graphics_Sheenbidi.c -o $O/sheenbidi.o & pids+=$!; }
  [[ -f $O/ctime.o ]] || { $CXX -c $JUCE_DIR/juce_core/juce_core_CompilationTime.cpp -o $O/ctime.o & pids+=$!; }
  [[ -f $O/sinc.o ]] || { clang $FLAGS -I$SRC_DIR -c $HERE/sinc_tables.c -o $O/sinc.o & pids+=$!; }
  $CXX -Wno-unguarded-availability -Wno-unguarded-availability-new -c $HERE/host.cpp -o $O/host.o & pids+=$!
  (cd $HERE/engine && MACOSX_DEPLOYMENT_TARGET=12.0 cargo build --release --offline --quiet --target $T) & pids+=$!
  for p in $pids; do wait $p; done
  clang++ -arch $A -mmacosx-version-min=12.0 $O/*.o $HERE/engine/target/$T/release/libobjproto.a $FW -o $O/op-proto; BINS+=$O/op-proto
done
AA=(); for A in $ARCHS; do AA+=(-arch $A); done; clang -dynamiclib -O2 -w $AA -mmacosx-version-min=12.0 $HERE/spy.c -o $OUT/spy.dylib
lipo -create $BINS -output $OUT/op-proto; codesign -s - -f $OUT/op-proto 2>/dev/null; echo "ok: $OUT/op-proto ($(lipo -archs $OUT/op-proto))"
