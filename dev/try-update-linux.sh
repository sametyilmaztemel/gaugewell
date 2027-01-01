#!/bin/bash
# try-update-linux.sh <folder with the older packages> <new version> <folder with the new packages>
# Lets the older .deb and AppImage update themselves. Used by CI.
# Needs: xvfb dbus-x11 pkexec, and libegl1 libgles2 libgl1, which every desktop has and an AppImage does not carry.
set -euo pipefail
if [ -z "${INSIDE:-}" ]; then INSIDE=1 exec dbus-run-session -- xvfb-run -a "$0" "$@"; fi
older=$(realpath "$1") version=$2 newer=$(realpath "$3")
check() { if "${@:2}"; then echo "ok: $1"; else echo "FAILED: $1"; tail -n 30 "$GAUGEWELL_HOME/log"; exit 1; fi; }
soon() { for _ in $(seq 60); do "$@" > /dev/null 2>&1 && return 0; sleep 1; done; return 1; }
GAUGEWELL_HOME=$(mktemp -d); export GAUGEWELL_HOME
# Stands in for the password that a desktop asks for.
echo 'polkit.addRule(function(a, s) { if (a.id == "org.freedesktop.policykit.exec") return polkit.Result.YES; });' > "$GAUGEWELL_HOME/rules"
printf '[test]\nIdentity=unix-user:*\nAction=org.freedesktop.policykit.exec\nResultAny=yes\nResultInactive=yes\nResultActive=yes\n' > "$GAUGEWELL_HOME/pkla"
sudo install -D -m 644 "$GAUGEWELL_HOME/rules" /etc/polkit-1/rules.d/00-test.rules
# Ubuntu 22.04 reads the older form.
sudo install -D -m 644 "$GAUGEWELL_HOME/pkla" /etc/polkit-1/localauthority/50-local.d/test.pkla
sleep 2
check "pkexec works without a password" timeout 20 pkexec true

image="$GAUGEWELL_HOME/Gaugewell.AppImage"; cp "$older"/*.AppImage "$image"; chmod +x "$image"
"$image" --update > "$GAUGEWELL_HOME/log" 2>&1 &
check "the AppImage is the new one" soon cmp "$image" "$newer"/*.AppImage
sleep 8; check "and runs" pgrep -x gaugewell
pkill -x gaugewell; sleep 2

sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$older"/*.deb > /dev/null
installed() { [ "$(dpkg-query -W -f '${Version} ${Status}' gaugewell)" = "$version install ok installed" ]; }
/usr/bin/gaugewell --update > "$GAUGEWELL_HOME/log" 2>&1 &
check "the .deb is the new one" soon installed
sleep 8; check "and runs" pgrep -x gaugewell
check "from the new file" bash -c '! readlink /proc/$(pgrep -ox gaugewell)/exe | grep -q deleted'
pkill -x gaugewell
