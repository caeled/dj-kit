#!/usr/bin/env bash
# convert-ogg.sh
# Converts every .ogg / .oga file in a folder to .mp3 or .m4a, beside the original.
# Originals are never touched. Files that already have a converted copy are skipped.
#
# Usage:
#   ./convert-ogg.sh              -> MP3, this folder only
#   ./convert-ogg.sh m4a          -> M4A instead
#   ./convert-ogg.sh mp3 -r       -> include subfolders
#   ./convert-ogg.sh mp3 /path/to/folder
#
# Requires ffmpeg on PATH.

set -u

FORMAT="mp3"
RECURSE=0
DIR="."

for arg in "$@"; do
  case "$arg" in
    mp3|m4a) FORMAT="$arg" ;;
    -r|--recurse) RECURSE=1 ;;
    *) DIR="$arg" ;;
  esac
done

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ffmpeg was not found on this machine, and this script needs it." >&2
  echo "Install it (Windows):  winget install Gyan.FFmpeg" >&2
  echo "Install it (Debian/Ubuntu):  sudo apt install ffmpeg" >&2
  exit 1
fi

done_count=0; skipped=0; failed=0

convert_one() {
  local in="$1"
  local out="${in%.*}.$FORMAT"
  if [ -e "$out" ]; then
    echo "Skip (already converted): $in"
    skipped=$((skipped+1))
    return
  fi
  if [ "$FORMAT" = "mp3" ]; then
    ffmpeg -hide_banner -loglevel error -i "$in" -vn -codec:a libmp3lame -q:a 2 "$out"
  else
    ffmpeg -hide_banner -loglevel error -i "$in" -vn -codec:a aac -b:a 192k "$out"
  fi
  if [ $? -eq 0 ] && [ -f "$out" ]; then
    echo "Converted: $in -> $out"
    done_count=$((done_count+1))
  else
    echo "FAILED: $in" >&2
    rm -f "$out"
    failed=$((failed+1))
  fi
}

if [ "$RECURSE" -eq 1 ]; then
  find "$DIR" -type f \( -iname '*.ogg' -o -iname '*.oga' \) -print0 |
  while IFS= read -r -d '' f; do convert_one "$f"; done
  echo ""
  echo "Done."
else
  shopt -s nullglob nocaseglob
  files=("$DIR"/*.ogg "$DIR"/*.oga)
  if [ ${#files[@]} -eq 0 ]; then
    echo "No .ogg files found in $DIR."
    exit 0
  fi
  for f in "${files[@]}"; do convert_one "$f"; done
  echo ""
  echo "Done. Converted: $done_count   Skipped: $skipped   Failed: $failed"
fi
