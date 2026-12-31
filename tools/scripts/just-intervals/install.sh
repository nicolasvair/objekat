#!/bin/bash
# Links this folder into OBJEKAT's own Extensions folder. Nothing to download, nothing to build.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXTENSIONS="$HOME/Library/Application Support/Objekat/Extensions"
LINK="$EXTENSIONS/just-intervals"
mkdir -p "$EXTENSIONS"
if [ -L "$LINK" ] || [ -e "$LINK" ]; then
  echo "Already there: $LINK"
else
  ln -s "$HERE" "$LINK"
  echo "Linked: $LINK -> $HERE"
fi
echo "Done. Reload the extensions in OBJEKAT (Extensions menu) or relaunch the app."
