#!/bin/bash
# Builds "Claude Manager.app" into build/. With --install, also copies it to /Applications and starts it.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product ClaudeManager
app="build/Claude Manager.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/ClaudeManager" "$app/Contents/MacOS/ClaudeManager"
cp THIRD_PARTY.md "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ClaudeManager</string>
<key>CFBundleIdentifier</key><string>com.x13.claude-manager.menubar</string>
<key>CFBundleName</key><string>Claude Manager</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.9.0</string>
<key>CFBundleVersion</key><string>10</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>LSMultipleInstancesProhibited</key><true/>
</dict></plist>
P
codesign --force --sign - "$app"
echo "Ready: $app"
if [ "${1:-}" = "--install" ]; then
  osascript -e 'if application id "com.x13.claude-manager.menubar" is running then tell application id "com.x13.claude-manager.menubar" to quit' 2>/dev/null || true
  for _ in $(seq 50); do pgrep -x ClaudeManager >/dev/null || break; sleep 0.2; done
  if pgrep -x ClaudeManager >/dev/null; then
    echo "Claude Manager did not quit. Quit it from its settings and try again." >&2
    exit 1
  fi
  rm -rf "/Applications/Claude Manager.app"
  ditto "$app" "/Applications/Claude Manager.app"
  open "/Applications/Claude Manager.app"
fi
