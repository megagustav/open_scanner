#!/bin/zsh
# Builds libusb for the oldest macOS the app supports, and prints the library's path.
# Homebrew's copy only works on the macOS it was made for: the macOS 27 one uses pipe2(), which older systems
# don't have. The source is the official release, checked against its SHA-256, and built once into .build/.
set -euo pipefail
cd "${0:A:h}/.."

VERSION=1.0.30
SHA256=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
export MACOSX_DEPLOYMENT_TARGET=15.0

DIR=$PWD/.build/libusb-$VERSION-macos$MACOSX_DEPLOYMENT_TARGET
LIB=$DIR/install/lib/libusb-1.0.0.dylib
if [[ ! -f $LIB ]]; then
    rm -rf "$DIR"
    mkdir -p "$DIR/src"
    TAR=$DIR/libusb.tar.bz2
    curl -fsSL -o "$TAR" "https://github.com/libusb/libusb/releases/download/v$VERSION/libusb-$VERSION.tar.bz2"
    echo "$SHA256  $TAR" | shasum -a 256 -c - >&2
    tar -xjf "$TAR" -C "$DIR/src" --strip-components 1
    cd "$DIR/src"
    # A newer SDK has pipe2() even when building for an older macOS: configure would find it and use it.
    { ac_cv_func_pipe2=no ./configure --prefix="$DIR/install" --disable-static --disable-dependency-tracking \
        && make -j4 && make install } > "$DIR/build.log" 2>&1 || { tail -20 "$DIR/build.log" >&2; exit 1; }
fi
echo "$LIB"
