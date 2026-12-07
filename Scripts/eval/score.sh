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

die() { echo "score.sh: $*" >&2; exit 1; }
is_num() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ || "$1" == "inf" ]]; }

FPS="$("$FFPROBE" -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$REF")" \
  || die "ffprobe r_frame_rate failed for $REF"
[ -n "$FPS" ] || die "no frame rate for $REF"
count_frames() {
  local n
  n="$("$FFPROBE" -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 "$1")" \
    || die "ffprobe frame count failed for $1"
  [[ "$n" =~ ^[0-9]+$ ]] || die "bad frame count '$n' for $1"
  echo "$n"
}

# All metrics use the reference's frame count (NREF). The legacy encoder's CFR resampling
# appends a few duplicate frames at the clip end; they have no reference counterpart and
# would distort the scores, so every metric (including detail/yavg) ignores frames past NREF.
NREF="$(count_frames "$REF")"

# mean_metric <file> <label> <filter-chain ending before metadata>: mean over frames of YAVG.
mean_metric() {
  local file="$1" label="$2" chain="$3" out="$TMP/m.txt"
  rm -f "$out"
  "$FFMPEG" -nostdin -v error -i "$file" -map 0:v:0 -an -sn -frames:v "$NREF" \
    -vf "$chain,metadata=print:key=lavfi.signalstats.YAVG:file=$out" -f null - \
    || die "ffmpeg failed computing $label for $file"
  [ -s "$out" ] || die "no $label data for $file"
  awk -F= -v f="$file" -v l="$label" '/YAVG/{s+=$2;n++} END{if(!n){print "score.sh: no " l " samples for " f > "/dev/stderr"; exit 1} printf "%.6f", s/n}' "$out" \
    || die "$label failed for $file"
}
# Full-frame detail: mean |Y - gblur(Y)|.
detail() { mean_metric "$1" detail "format=yuv420p10le,extractplanes=y,split[a][b];[b]gblur=sigma=2[c];[a][c]blend=all_mode=difference,signalstats"; }
yavg() { mean_metric "$1" yavg "signalstats"; }

# Input 0 = encoded, input 1 = reference: xpsnr/ssim treat the SECOND input as the reference.
ALIGN="[0:v]trim=end_frame=$NREF,setpts=N/($FPS*TB)[a];[1:v]trim=end_frame=$NREF,setpts=N/($FPS*TB)[b]"
# pair_metric <enc> <name> <sed-expr>: runs filter [a][b]<name>, extracts first capture of the summary line.
pair_metric() {
  local enc="$1" name="$2" expr="$3" log val
  log="$("$FFMPEG" -nostdin -i "$enc" -i "$REF" -fps_mode passthrough \
    -filter_complex "$ALIGN;[a][b]$name" -f null - 2>&1)" || { echo "$log" | tail -5 >&2; die "ffmpeg $name failed for $enc"; }
  val="$(printf '%s\n' "$log" | sed -nE "$expr" | tail -1)"
  is_num "$val" || die "could not parse $name for $enc (got '$val')"
  echo "$val"
}

REF_DETAIL="$(detail "$REF")"
REF_YAVG="$(yavg "$REF")"

for ENC in "$@"; do
  kbps="$("$FFPROBE" -v error -show_entries format=bit_rate -of csv=p=0 "$ENC" | awk '{printf "%.0f", $1/1000}')"
  is_num "$kbps" || die "bad bit_rate for $ENC"
  frames="$(count_frames "$ENC")"
  xpsnr="$(pair_metric "$ENC" xpsnr 's/.*XPSNR  *y: *([0-9.]+|inf).*/\1/p')"
  ssim="$(pair_metric "$ENC" ssim 's/.*SSIM Y:([0-9.]+).*/\1/p')"
  d="$(detail "$ENC")"; y="$(yavg "$ENC")"
  ratio="$(awk -v a="$d" -v b="$REF_DETAIL" 'BEGIN{if(!b) exit 1; printf "%.4f", a/b}')" || die "reference detail is zero"
  diff="$(awk -v a="$y" -v b="$REF_YAVG" 'BEGIN{printf "%.3f", a-b}')"
  echo "$(basename "$ENC"),$kbps,$frames,$xpsnr,$ssim,$ratio,$diff"
done
