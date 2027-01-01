#!/bin/bash
# Builds the app for both kinds of Mac and packs it into out/. It carries no Apple certificate: CI signs releases in a job of its own.
set -euo pipefail
cd "$(dirname "$0")/.."
(cd app && ${TAURI:-npx --yes @tauri-apps/cli@2.13.1} build --target universal-apple-darwin --bundles app)
app="${CARGO_TARGET_DIR:-target}/universal-apple-darwin/release/bundle/macos/Gaugewell.app"
codesign --verify --deep --strict "$app"
./dev/pack-mac.sh "$app" out
