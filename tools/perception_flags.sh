#!/bin/bash
# Flags swiftc to compile a standalone test whose sources `import Perception` (a `@Perceptible`
# store: FinderSlotStore, PluginCategoryStore, TimelineHoverStore…).
#
# The package (swift-perception 1.6.0, pinned in the project's Package.resolved) is NOT rebuilt here:
# its macro needs swift-syntax, which takes minutes. We reuse what an Xcode build of the app already
# left in DerivedData — the most recent Debug products holding `Perception.swiftmodule` — so ONE Debug
# build of the `objekat` scheme (Xcode, or `xcodebuild … -skipMacroValidation`) is the prerequisite.
# Prints: -I <products> -load-plugin-executable <products>/PerceptionMacros#PerceptionMacros and the
# three object files to link (Perception, PerceptionCore, IssueReporting).
#
# OBJ_PRODUCTS = the products of a build made elsewhere (`-derivedDataPath`), looked at with the others.
#
# Use, in a test's header (cwd = tools/):
#     swiftc -parse-as-library $(./perception_flags.sh) ../objekat/….swift test_x.swift -o /tmp/x && /tmp/x
set -e
m=$(ls -t ${OBJ_PRODUCTS:+"$OBJ_PRODUCTS"/Perception.swiftmodule} ~/Library/Developer/Xcode/DerivedData/objekat-*/Build/Products/Debug/Perception.swiftmodule 2>/dev/null | head -1)
if [ -z "$m" ]; then
    echo "perception_flags.sh: no Debug build of the app in DerivedData (Perception.swiftmodule) — build the objekat scheme once." >&2
    exit 1
fi
p=$(dirname "$m")
echo "-I $p -load-plugin-executable $p/PerceptionMacros#PerceptionMacros $p/Perception.o $p/PerceptionCore.o $p/IssueReporting.o"
