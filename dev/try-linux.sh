#!/bin/bash
# try-linux.sh <folder with the packages> <demo tools> <pictures>
# Installs the .deb on a test machine and runs it and the AppImage with made-up data. Used by CI.
# Needs: xvfb openbox wmctrl imagemagick dbus-x11 python3-dbus python3-gi
set -euo pipefail
if [ -z "${INSIDE:-}" ]; then INSIDE=1 exec dbus-run-session -- xvfb-run -a -s "-screen 0 1280x900x24" "$0" "$@"; fi
here=$(cd "$(dirname "$0")" && pwd) packages=$(realpath "$1") tools=$(realpath "$2")
mkdir -p "$3"; out=$(realpath "$3")
check() { if "${@:2}"; then echo "ok: $1"; else echo "FAILED: $1"; picture failed; tail -n 30 "$home/log" 2>/dev/null; exit 1; fi; }
picture() { import -window root "$out/$1.png" || true; }
# Tries a command for up to 30 seconds.
soon() { for _ in $(seq 60); do "$@" > /dev/null 2>&1 && return 0; sleep 0.5; done; return 1; }
shown() { wmctrl -l | grep -q ' Gaugewell$'; }
gone() { ! shown; }
home=$(mktemp -d)
"$tools/fixture" "$home"
mkdir -p "$home/.local/bin"
cp "$tools/fake_tool" "$home/.local/bin/claude"; cp "$tools/fake_tool" "$home/.local/bin/codex"
export GAUGEWELL_HOME="$home"
openbox > /dev/null 2>&1 &
python3 "$here/tray.py" watch "$home/tray" & tray=$!
sleep 1
limits() { python3 -c 'import json,sys; a={x["kind"]: x["limits"]["windows"][0]["used"] for x in json.load(open(sys.argv[1]))["accounts"]}; sys.exit(a != {"claude": 37, "codex": 42})' "$home/Gaugewell/accounts.json"; }
counted() { python3 "$here/tray.py" labels "$home/tray" | grep -Eq '^[0-9.]+[KMB] tokens today$'; }

sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$packages"/*.deb > /dev/null
check "installed" test -x /usr/bin/gaugewell
gaugewell > "$home/log" 2>&1 & app=$!
check "the window opens" soon shown
check "history saved" soon test -s "$home/Gaugewell/history.bin"
check "limits of Claude and Codex" soon limits
check "a tray icon" soon test -s "$home/tray"
check "the tray menu shows the tokens" soon counted
python3 "$here/tray.py" labels "$home/tray"
sleep 2; picture "deb"
wmctrl -c Gaugewell
check "the window closes" soon gone
check "it keeps running" kill -0 $app
python3 "$here/tray.py" click "$home/tray" Open
check "the tray menu opens the window" soon shown
wmctrl -c Gaugewell
check "the window closes again" soon gone
gaugewell > /dev/null 2>&1 || true
check "another start opens the window" soon shown
check "and there is one app" test "$(pgrep -cx gaugewell)" = 1
python3 "$here/tray.py" click "$home/tray" Quit
check "quits" soon bash -c "! kill -0 $app 2>/dev/null"
gaugewell --background > "$home/log" 2>&1 & app=$!
sleep 8
check "a start with the computer shows no window" gone
check "but runs" kill -0 $app
kill $app; wait $app 2>/dev/null || true
# The first start after an update that nobody clicked for.
version=$(dpkg-query -W -f '${Version}' gaugewell)
python3 -c 'import json,sys; p=sys.argv[1]; s=json.load(open(p)); s.update(knowsTray=True, lastVersion="0.1.0", quietUpdate=sys.argv[2]); json.dump(s, open(p, "w"))' "$home/Gaugewell/settings.json" "$version"
gaugewell > "$home/log" 2>&1 & app=$!
told() { grep -q "^Gaugewell was updated to $version | " "$home/tray.notices"; }
check "a notification names the new version" soon told
sleep 3
check "and no window opens" gone
kill $app; wait $app 2>/dev/null || true

# A desktop without a tray.
kill $tray; rm "$home/tray"
image=$(echo "$packages"/*.AppImage); chmod +x "$image"
"$image" > "$home/log" 2>&1 & app=$!
check "the AppImage opens without a tray" soon shown
sleep 5; picture "appimage"
check "and keeps running" kill -0 $app
pkill -x gaugewell; wait $app 2>/dev/null || true
no_tools() { ! pgrep -f "$home/.local/bin"; }
check "no tool left behind" soon no_tools
sudo apt-get remove -y -qq gaugewell > /dev/null
check "removed" test ! -e /usr/bin/gaugewell
