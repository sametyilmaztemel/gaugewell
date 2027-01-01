#!/bin/bash
# Installs the app from its .dmg on a test machine and runs it with made-up data. Used by CI.
set -euo pipefail
dmg=$1 tools=$2 out=$3
mkdir -p "$out"
check() { if "${@:2}"; then echo "ok: $1"; else echo "FAILED: $1"; exit 1; fi; }
volume=$(mktemp -d)
hdiutil attach -quiet -nobrowse -mountpoint "$volume" "$dmg"
ditto "$volume/Gaugewell.app" /Applications/Gaugewell.app
hdiutil detach -quiet "$volume"
home=$(mktemp -d)
"$tools/fixture" "$home"
mkdir -p "$home/.local/bin" "$home/Desktop profiles/Claude" "$home/Desktop profiles/Claude-Account2"
cp "$tools/fake_tool" "$home/.local/bin/claude"
cp "$tools/fake_tool" "$home/.local/bin/codex"
echo '{"lastKnownAccountUuid":"11111111-1111-4111-8111-111111111111"}' > "$home/Desktop profiles/Claude/config.json"
GAUGEWELL_HOME="$home" /Applications/Gaugewell.app/Contents/MacOS/gaugewell --pinned & app=$!
sleep 20
screencapture -x "$out/panel-mac.png" || true
check "still running" kill -0 $app
check "history saved" test -s "$home/Gaugewell/history.bin"
limits() { python3 -c 'import json,sys; a={x["kind"]: x["limits"]["windows"][0]["used"] for x in json.load(open(sys.argv[1]))["accounts"]}; print(a); sys.exit(a != {"claude": 37, "codex": 42})' "$home/Gaugewell/accounts.json"; }
check "limits of Claude and Codex" limits
kill $app; wait $app 2>/dev/null || true
check "no tool left behind" bash -c "! pgrep -f '$home/.local/bin'"
rm -rf "$home"
