#!/bin/bash
# Usage: make-clips.sh <outdir> <E01.mp4> <E03.mp4>
# Cuts the two 22 s video-only evaluation clips (530 frames each, keyframe-aligned starts).
set -euo pipefail
[ $# -eq 3 ] || { echo "usage: $0 <outdir> <E01.mp4> <E03.mp4>" >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FFMPEG="$ROOT/Cinch/Resources/ffmpeg"
OUT="$1"
mkdir -p "$OUT"
"$FFMPEG" -nostdin -y -loglevel error -ss 708.70834 -i "$2" -t 22 -map 0:v:0 -c copy -tag:v hvc1 -an -sn "$OUT/clipA.mp4"
"$FFMPEG" -nostdin -y -loglevel error -ss 1761.5417 -i "$3" -t 22 -map 0:v:0 -c copy -tag:v hvc1 -an -sn "$OUT/clipB.mp4"
echo "wrote $OUT/clipA.mp4 $OUT/clipB.mp4"
