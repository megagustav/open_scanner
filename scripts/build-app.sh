#!/bin/zsh
# Builds dist/OpenFF680W.app from the Swift package.
# Needs: Xcode command-line tools, and `brew install boost libusb`.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product OpenFF680W
BIN=$(swift build -c release --show-bin-path)
APP=dist/OpenFF680W.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$BIN/OpenFF680W" "$APP/Contents/MacOS/OpenFF680W"
cp App/Info.plist "$APP/Contents/Info.plist"
# SwiftPM resource bundles (the scanner's model info) go in Contents/Resources.
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp Sources/ScannerCore/epson/COPYING "$APP/Contents/Resources/LGPL-2.1.txt"

# libusb (LGPL) ships as a separate, replaceable library inside the app.
LIBUSB=$(otool -L "$APP/Contents/MacOS/OpenFF680W" | awk '/libusb/ {print $1}')
cp "$LIBUSB" "$APP/Contents/Frameworks/"
chmod u+w "$APP/Contents/Frameworks/"*.dylib
install_name_tool -id "@rpath/$(basename "$LIBUSB")" "$APP/Contents/Frameworks/$(basename "$LIBUSB")"
install_name_tool -change "$LIBUSB" "@rpath/$(basename "$LIBUSB")" "$APP/Contents/MacOS/OpenFF680W"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/OpenFF680W" 2>/dev/null || true

# Ad-hoc signature for local use (a Developer ID signature and notarisation come later).
codesign --force --sign - "$APP/Contents/Frameworks/"*.dylib
codesign --force --sign - "$APP"
echo "Built $APP"
