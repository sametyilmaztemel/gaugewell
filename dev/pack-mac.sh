#!/bin/bash
# pack-mac.sh <Gaugewell.app> <folder>: a .dmg for people and a .tar.gz for the updater.
set -euo pipefail
app=$1 out=$2
version=$(defaults read "$(cd "$app" && pwd)/Contents/Info" CFBundleShortVersionString)
mkdir -p "$out"
# Without these, macOS adds entries for its own attributes, and the updater cannot unpack them.
COPYFILE_DISABLE=1 tar --no-xattrs -C "$(dirname "$app")" -czf "$out/Gaugewell_${version}_universal.app.tar.gz" Gaugewell.app
python3 - "$out/Gaugewell_${version}_universal.app.tar.gz" <<'P'
import sys, tarfile
entries = tarfile.open(sys.argv[1]).getmembers()
assert entries[0].isdir() and entries[0].name == "Gaugewell.app", entries[0].name
assert not [e.name for e in entries if e.name.split("/")[-1].startswith("._")]
# Every user of the Mac has to be able to open it.
assert all(e.mode & 0o055 == 0o055 if e.isdir() or e.mode & 0o100 else e.mode & 0o044 == 0o044 for e in entries), [oct(e.mode) for e in entries]
P
stage=$(mktemp -d)
ditto "$app" "$stage/Gaugewell.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname Gaugewell -srcfolder "$stage" -format UDZO "$out/Gaugewell_${version}_universal.dmg"
rm -r "$stage"
ls -la "$out"
