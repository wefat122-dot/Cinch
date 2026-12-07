#!/bin/bash
# Usage: score.sh <ref> <encoded>...
# One CSV line per encoded file: file,kbps,frames,xpsnr_y,ssim,detail_ratio,yavg_diff
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: $0 <ref> <encoded>..." >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FFMPEG="$ROOT/Cinch/Resources/ffmpeg"
FFPROBE="$ROOT/Cinch/Resources/ffprobe"
REF="$1"; shift
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

FPS="$("$FFPROBE" -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$REF")"

# Mean over all frames of YAVG of |Y - gblur(Y)| (full frame). Prints the mean.
detail() {
  "$FFMPEG" -nostdin -v error -i "$1" -map 0:v:0 -an -sn \
    -vf "format=yuv420p10le,extractplanes=y,split[a][b];[b]gblur=sigma=2[c];[a][c]blend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=$TMP/d.txt" \
    -f null - 2>/dev/null
  awk -F= '/YAVG/{s+=$2;n++} END{printf "%.6f", n?s/n:0}' "$TMP/d.txt"; rm -f "$TMP/d.txt"
}
# Mean over all frames of YAVG of the plain video.
yavg() {
  "$FFMPEG" -nostdin -v error -i "$1" -map 0:v:0 -an -sn \
    -vf "signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=$TMP/y.txt" -f null - 2>/dev/null
  awk -F= '/YAVG/{s+=$2;n++} END{printf "%.6f", n?s/n:0}' "$TMP/y.txt"; rm -f "$TMP/y.txt"
}

REF_DETAIL="$(detail "$REF")"
REF_YAVG="$(yavg "$REF")"
# Compare only the reference's frame count, so extra trailing frames in an encode are ignored.
NREF="$("$FFPROBE" -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 "$REF")"
ALIGN="[0:v]trim=end_frame=$NREF,setpts=N/($FPS*TB)[a];[1:v]trim=end_frame=$NREF,setpts=N/($FPS*TB)[b]"

for ENC in "$@"; do
  kbps="$("$FFPROBE" -v error -show_entries format=bit_rate -of csv=p=0 "$ENC" | awk '{printf "%.0f", $1/1000}')"
  frames="$("$FFPROBE" -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 "$ENC")"
  xpsnr="$("$FFMPEG" -nostdin -i "$REF" -i "$ENC" -fps_mode passthrough \
    -filter_complex "$ALIGN;[a][b]xpsnr" -f null - 2>&1 | sed -n 's/.*XPSNR.*y: *\([0-9.inf]*\).*/\1/p' | tail -1)"
  ssim="$("$FFMPEG" -nostdin -i "$REF" -i "$ENC" -fps_mode passthrough \
    -filter_complex "$ALIGN;[a][b]ssim" -f null - 2>&1 | sed -n 's/.*SSIM Y:\([0-9.]*\).*/\1/p' | tail -1)"
  d="$(detail "$ENC")"; y="$(yavg "$ENC")"
  ratio="$(awk -v a="$d" -v b="$REF_DETAIL" 'BEGIN{printf "%.4f", b?a/b:0}')"
  diff="$(awk -v a="$y" -v b="$REF_YAVG" 'BEGIN{printf "%.3f", a-b}')"
  echo "$(basename "$ENC"),$kbps,$frames,$xpsnr,$ssim,$ratio,$diff"
done
