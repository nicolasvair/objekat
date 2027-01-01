#!/bin/sh
# Fabrique l'app Mac universelle (Apple Silicon et Intel), signée ad hoc. Sur un Mac :
#     tools/portage/app_mac.sh DOSSIER        -> DOSSIER/Objekat.app
# Identifiant à part, pour ne pas se confondre avec l'app Swift installée. Dans ce lot, elle n'a pas de fenêtre : elle se lance
# avec --headless --api.
set -eu
RUST=$(cd "$(dirname "$0")/../../rust" && pwd)
mkdir -p "$1"; APP=$(cd "$1" && pwd)/Objekat.app
cd "$RUST"                                  # .cargo/config.toml : macOS 12
VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
# Le nombre de commits, comme l'app Swift ; rien si l'historique est incomplet.
if [ "$(git rev-parse --is-shallow-repository)" = false ]; then OBJEKAT_BUILD=$(git rev-list --count HEAD); export OBJEKAT_BUILD; fi
rustup target add aarch64-apple-darwin x86_64-apple-darwin
cargo build --release --locked -p objekat --target aarch64-apple-darwin --target x86_64-apple-darwin
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
lipo -create -output "$APP/Contents/MacOS/objekat" target/aarch64-apple-darwin/release/objekat target/x86_64-apple-darwin/release/objekat
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Objekat</string>
<key>CFBundleIdentifier</key><string>org.labelpeche.objekat.rust</string>
<key>CFBundleExecutable</key><string>objekat</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>${OBJEKAT_BUILD:-1}</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
lipo "$APP/Contents/MacOS/objekat" -verify_arch arm64 x86_64
for arch in arm64 x86_64; do                 # M-APP-01 : chaque moitié vise bien macOS 12
    min=$(vtool -arch $arch -show-build "$APP/Contents/MacOS/objekat" | awk '$1 == "minos" || $1 == "version" { print $2; exit }')
    echo "$arch : macOS $min"; [ "$min" = 12.0 ]
done
