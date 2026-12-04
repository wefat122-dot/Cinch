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

# libass lives under Homebrew; FFmpeg needs its pkg-config files and headers.
BREW_PREFIX="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
export PKG_CONFIG_PATH="$BREW_PREFIX/lib/pkgconfig:$BREW_PREFIX/opt/libass/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

for lib in libass freetype2 fribidi harfbuzz; do
    if ! pkg-config --exists "$lib" 2>/dev/null; then
        echo "Missing pkg-config for $lib; install with:" >&2
        echo "  brew install libass fribidi freetype harfbuzz" >&2
        exit 1
    fi
done

echo "Build dir: $WORKDIR"
echo "Install prefix: $PREFIX"
mkdir -p "$WORKDIR"

# --- x265 (multi-bit-depth: 8 + 10 + 12) --------------------------------------
# Needed so that libx265 accepts yuv420p10le (HDR10) and not only yuv420p.
# Build order per x265 upstream docs: 12-bit → 10-bit → 8-bit (which links the
# others in), then static-merge the three into one libx265.a.
if [ ! -d "$WORKDIR/x265" ]; then
    git clone --depth 1 https://bitbucket.org/multicoreware/x265_git.git "$WORKDIR/x265"
fi
cd "$WORKDIR/x265"
rm -rf build-12bit build-10bit build-8bit

mkdir build-12bit && cd build-12bit
cmake -G "Unix Makefiles" ../source \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DHIGH_BIT_DEPTH=ON -DMAIN12=ON \
    -DEXPORT_C_API=OFF \
    -DENABLE_SHARED=OFF -DENABLE_CLI=OFF \
    -DENABLE_HDR10_PLUS=OFF
make -j"$JOBS"
cd ..

mkdir build-10bit && cd build-10bit
cmake -G "Unix Makefiles" ../source \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DHIGH_BIT_DEPTH=ON \
    -DEXPORT_C_API=OFF \
    -DENABLE_SHARED=OFF -DENABLE_CLI=OFF \
    -DENABLE_HDR10_PLUS=OFF
make -j"$JOBS"
cd ..

mkdir build-8bit && cd build-8bit
ln -sf ../build-10bit/libx265.a libx265_main10.a
ln -sf ../build-12bit/libx265.a libx265_main12.a
cmake -G "Unix Makefiles" ../source \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DEXTRA_LIB="x265_main10.a;x265_main12.a" \
    -DEXTRA_LINK_FLAGS=-L. \
    -DLINKED_10BIT=ON -DLINKED_12BIT=ON \
    -DENABLE_SHARED=OFF -DENABLE_CLI=OFF \
    -DENABLE_HDR10_PLUS=OFF
make -j"$JOBS"
# Merge the three .a files into one.
mv libx265.a libx265_main.a
libtool -static -o libx265.a libx265_main.a libx265_main10.a libx265_main12.a
make install                         # installs headers + libx265.pc
cp libx265.a "$PREFIX/lib/libx265.a"  # overwrite with the merged archive
cd "$WORKDIR"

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
    --enable-libass \
    --pkg-config-flags=--static \
    --extra-cflags="-I$PREFIX/include -I$BREW_PREFIX/include" \
    --extra-ldflags="-L$PREFIX/lib -L$BREW_PREFIX/lib" \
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
