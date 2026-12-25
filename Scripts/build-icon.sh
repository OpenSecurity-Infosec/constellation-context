#!/usr/bin/env bash
# Build a macOS .icns from an SVG app icon (1024 grid, rounded square, shadow included).
#
#   Scripts/build-icon.sh                                  # Brand/context-icon.svg -> Apps/Context/Resources/Context.icns
#   Scripts/build-icon.sh Brand/alternatives/b-icon.svg    # switch to B
#   Scripts/build-icon.sh Brand/alternatives/c-icon.svg [out.icns]
#
# A sibling "<name>-small.svg" (for example c-icon-small.svg) is used for the 16, 32 and 64
# pixel sizes when it exists: a hand-tuned version with less detail.
# Needs Google Chrome (headless) to draw the SVG and sips and iconutil, which ship with macOS.
# Set CHROME to use another Chrome binary. Nothing is installed and no app is launched.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
svg="${1:-$root/Brand/context-icon.svg}"
out="${2:-$root/Apps/Context/Resources/Context.icns}"
chrome="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
[[ -f "$svg" ]] || { echo "no such SVG: $svg" >&2; exit 1; }
[[ -x "$chrome" ]] || { echo "Chrome not found at $chrome (set CHROME)" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Draw one SVG at 1024 x 1024 on a transparent page.
render() { # svg png
  local page="$work/page.html" profile="$work/profile-$RANDOM" pid i
  printf '<html><body style="margin:0;background:transparent"><img src="file://%s" width="1024" height="1024" style="display:block"></body></html>' "$1" > "$page"
  rm -f "$2"
  "$chrome" --headless=new --disable-gpu --user-data-dir="$profile" --allow-file-access-from-files \
    --hide-scrollbars --default-background-color=00000000 --force-device-scale-factor=1 \
    --window-size=1024,1024 --screenshot="$2" "file://$page" >/dev/null 2>&1 &
  pid=$!
  for i in $(seq 1 60); do sleep 0.5; [[ -s "$2" ]] && { sleep 1; break; }; done
  kill "$pid" 2>/dev/null || true   # Chrome can hang after writing the file; stop only our own process
  wait "$pid" 2>/dev/null || true
  [[ -s "$2" ]] || { echo "Chrome did not write $2" >&2; exit 1; }
}

render "$svg" "$work/full.png"
small_svg="${svg%.svg}-small.svg"
if [[ -f "$small_svg" ]]; then render "$small_svg" "$work/small.png"; else cp "$work/full.png" "$work/small.png"; fi

set="$work/Context.iconset"
mkdir -p "$set"
make() { # pixels name source
  sips -z "$1" "$1" "$3" --out "$set/$2" >/dev/null
}
make 16   icon_16x16.png      "$work/small.png"
make 32   icon_16x16@2x.png   "$work/small.png"
make 32   icon_32x32.png      "$work/small.png"
make 64   icon_32x32@2x.png   "$work/small.png"
make 128  icon_128x128.png    "$work/full.png"
make 256  icon_128x128@2x.png "$work/full.png"
make 256  icon_256x256.png    "$work/full.png"
make 512  icon_256x256@2x.png "$work/full.png"
make 512  icon_512x512.png    "$work/full.png"
cp "$work/full.png" "$set/icon_512x512@2x.png"

mkdir -p "$(dirname "$out")"
iconutil -c icns "$set" -o "$out"
echo "$out"
