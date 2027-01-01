#!/bin/bash
# Builds "Gaugewell.app" into build/. With --install, also copies it to /Applications and starts it.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Gaugewell
app="build/Gaugewell.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Gaugewell" "$app/Contents/MacOS/Gaugewell"
cp ../THIRD_PARTY.md ../LICENSE "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Gaugewell</string>
<key>CFBundleIdentifier</key><string>app.gaugewell.mac</string>
<key>CFBundleName</key><string>Gaugewell</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>14</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>LSMultipleInstancesProhibited</key><true/>
</dict></plist>
P
# With your own certificate the Keychain remembers the app after an update: SIGN_AS="Apple Development" script/build.sh
codesign --force --sign "${SIGN_AS:--}" "$app"
echo "Ready: $app"
if [ "${1:-}" = "--install" ]; then
  osascript -e 'if application id "app.gaugewell.mac" is running then tell application id "app.gaugewell.mac" to quit' 2>/dev/null || true
  for _ in $(seq 50); do pgrep -x Gaugewell >/dev/null || break; sleep 0.2; done
  if pgrep -x Gaugewell >/dev/null; then
    echo "Gaugewell did not quit. Quit it from its settings and try again." >&2
    exit 1
  fi
  rm -rf "/Applications/Gaugewell.app"
  ditto "$app" "/Applications/Gaugewell.app"
  open "/Applications/Gaugewell.app"
fi
