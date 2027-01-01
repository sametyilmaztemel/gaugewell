#!/bin/bash
# Builds the app for both kinds of Mac and packs it into out/: a .dmg for people, a .tar.gz for the updater.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(python3 -c 'import json; print(json.load(open("app/tauri.conf.json"))["version"])')
(cd app && ${TAURI:-npx --yes @tauri-apps/cli@2.13.1} build --target universal-apple-darwin --bundles app)
app="${CARGO_TARGET_DIR:-target}/universal-apple-darwin/release/bundle/macos/Gaugewell.app"
codesign --verify --deep --strict "$app"
mkdir -p out
# Without these, macOS adds entries for its own attributes, and the updater cannot unpack them.
COPYFILE_DISABLE=1 tar --no-xattrs -C "$(dirname "$app")" -czf "out/Gaugewell_${version}_universal.app.tar.gz" Gaugewell.app
python3 - "out/Gaugewell_${version}_universal.app.tar.gz" <<'P'
import sys, tarfile
entries = tarfile.open(sys.argv[1]).getmembers()
assert entries[0].isdir() and entries[0].name == "Gaugewell.app", entries[0].name
assert not [e.name for e in entries if e.name.split("/")[-1].startswith("._")]
P
stage=$(mktemp -d)
ditto "$app" "$stage/Gaugewell.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname Gaugewell -srcfolder "$stage" -format UDZO "out/Gaugewell_${version}_universal.dmg"
rm -r "$stage"
ls -la out
