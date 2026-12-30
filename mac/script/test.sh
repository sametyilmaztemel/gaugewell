#!/bin/bash
# Runs the tests. With only the Command Line Tools installed, Swift Testing needs its path spelled out.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(xcode-select -p)"
if [ -d "$root/Library/Developer/Frameworks/Testing.framework" ]; then
  f="$root/Library/Developer/Frameworks" l="$root/Library/Developer/usr/lib"
  exec swift test -Xswiftc -F -Xswiftc "$f" -Xlinker -F -Xlinker "$f" -Xlinker -rpath -Xlinker "$f" -Xlinker -rpath -Xlinker "$l" "$@"
fi
exec swift test "$@"
