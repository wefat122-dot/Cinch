#!/bin/bash
# Build a static arm64 ffmpeg + libx265 for embedding into Cinch.app.
# Run from anywhere; result is copied into Cinch/Resources/ffmpeg(+ffprobe).
#
# One-time setup; run it again only when bumping ffmpeg or x265.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORKDIR="${CINCH_BUILD_DIR:-$HOME/cinch-build}"
PREFIX="$WORKDIR/install"
JOBS="$(sysctl -n hw.ncpu)"

# --- Pre-flight: fail fast if build tooling is missing. ----------------------
MISSING=()
for tool in cmake nasm pkg-config make; do
    command -v "$tool" >/dev/null 2>&1 || MISSING+=("$tool")
done
if [ ${#MISSING[@]} -gt 0 ]; then
    echo "Missing build tools: ${MISSING[*]}" >&2
    echo "Install with: brew install ${MISSING[*]}" >&2
    exit 1
fi

echo "Build dir: $WORKDIR"
echo "Install prefix: $PREFIX"
mkdir -p "$WORKDIR"

# --- x265 ---------------------------------------------------------------------
if [ ! -d "$WORKDIR/x265" ]; then
    git clone --depth 1 https://bitbucket.org/multicoreware/x265_git.git "$WORKDIR/x265"
fi
mkdir -p "$WORKDIR/x265/build"
cd "$WORKDIR/x265/build"
cmake -G "Unix Makefiles" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DENABLE_SHARED=OFF \
    -DENABLE_CLI=OFF \
    -DENABLE_HDR10_PLUS=OFF \
    ../source
make -j"$JOBS"
make install

# --- ffmpeg -------------------------------------------------------------------
if [ ! -d "$WORKDIR/ffmpeg" ]; then
    git clone --depth 1 -b release/7.1 https://git.ffmpeg.org/ffmpeg.git "$WORKDIR/ffmpeg"
fi
cd "$WORKDIR/ffmpeg"
./configure \
    --prefix="$PREFIX" \
    --arch=arm64 \
    --cc="clang -arch arm64" \
    --enable-static --disable-shared \
    --disable-debug --enable-stripping \
    --enable-videotoolbox \
    --enable-gpl --enable-libx265 \
    --extra-cflags="-I$PREFIX/include" \
    --extra-ldflags="-L$PREFIX/lib" \
    --extra-libs="-lc++" \
    --disable-ffplay --disable-doc \
    --disable-network \
    --disable-protocols --enable-protocol=file,pipe
make -j"$JOBS"

# --- Install into the app bundle resources -----------------------------------
DEST="$REPO_ROOT/Cinch/Resources"
mkdir -p "$DEST"
cp "$WORKDIR/ffmpeg/ffmpeg"  "$DEST/ffmpeg"
cp "$WORKDIR/ffmpeg/ffprobe" "$DEST/ffprobe"
chmod +x "$DEST/ffmpeg" "$DEST/ffprobe"

echo
echo "Installed binaries:"
du -h "$DEST/ffmpeg" "$DEST/ffprobe"
echo
echo "Next: xcodegen generate && open Cinch.xcodeproj"
