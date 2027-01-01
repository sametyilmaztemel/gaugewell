#!/bin/bash
# Builds the .deb and the AppImage into out/. Run it on the oldest Ubuntu that should work.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(python3 -c 'import json; print(json.load(open("app/tauri.conf.json"))["version"])')
(cd app && ${TAURI:-npx --yes @tauri-apps/cli@2.13.1} build --bundles deb,appimage ${CONFIG:+--config "$CONFIG"})
bundle="${CARGO_TARGET_DIR:-target}/release/bundle"
mkdir -p out
cp "$bundle/deb/Gaugewell_${version}_amd64.deb" "$bundle/appimage/Gaugewell_${version}_amd64.AppImage" out/
ls -la out
