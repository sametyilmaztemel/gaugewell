#!/bin/bash
# Takes the pictures for the README from the preview with made-up data. Needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")/.."
chrome="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" out="docs" port=8766
mkdir -p "$out"
python3 -m http.server $port --bind 127.0.0.1 >/dev/null 2>&1 & server=$!
profile="$(mktemp -d)"; trap 'kill $server; rm -rf "$profile"' EXIT
sleep 1
chrome_does() { "$chrome" --headless=new --user-data-dir="$profile" --hide-scrollbars --force-device-scale-factor=2 --default-background-color=00000000 --virtual-time-budget=2500 "$@" 2>/dev/null; }
for scheme in dark light; do
  for shot in panel chart history models limits; do
    page="http://127.0.0.1:$port/dev/preview.html?shot=$shot" colours="--blink-settings=preferredColorScheme=$([ $scheme = dark ] && echo 0 || echo 1)"
    height=$(chrome_does --window-size=500,1400 "$colours" --dump-dom "$page" | sed -n 's/.*data-height="\([0-9]*\)".*/\1/p' | head -1)
    chrome_does --window-size=500,"$height" "$colours" --screenshot="$out/$shot-$scheme.png" "$page" >/dev/null
    echo "$shot-$scheme $height"
  done
done
