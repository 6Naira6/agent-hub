#!/bin/bash
# Build Agent Hub without Xcode or SwiftPM (only Command Line Tools needed).
#   ./build.sh          → build/Agent Hub.app
#   ./build.sh test     → run the core tests
#   ./build.sh run      → build and open the app
set -euo pipefail
cd "$(dirname "$0")"

TARGET="arm64-apple-macos13"
OUT="build"
LIB="$OUT/lib"
APP="$OUT/Agent Hub.app"
mkdir -p "$LIB"

core_sources() { find Sources/Core -name '*.swift' | sort; }

if [[ "${1:-}" == "test" ]]; then
  { core_sources; echo Tests/main.swift; } | tr '\n' '\0' | xargs -0 swiftc -O -target "$TARGET" -o "$OUT/core-tests"
  "$OUT/core-tests"
  exit 0
fi

# 1. SwiftTerm static library (rebuilt only when its sources change).
STAMP="$LIB/.stamp"
if [[ ! -f "$LIB/libSwiftTerm.a" || -n "$(find vendor/SwiftTerm -newer "$STAMP" -name '*.swift' 2>/dev/null | head -1)" ]]; then
  echo "› building SwiftTerm"
  find vendor/SwiftTerm -name '*.swift' | sort | tr '\n' '\0' | xargs -0 swiftc -O -parse-as-library \
    -module-name SwiftTerm -emit-library -static -emit-module -emit-module-path "$LIB/" \
    -o "$LIB/libSwiftTerm.a" -target "$TARGET"
  touch "$STAMP"
fi

# 2. App binary.
echo "› building Agent Hub"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
{ core_sources; find Sources/App -name '*.swift' | sort; } | tr '\n' '\0' | xargs -0 swiftc -O -parse-as-library \
  -I "$LIB" -L "$LIB" -lSwiftTerm -target "$TARGET" -o "$APP/Contents/MacOS/AgentHub"

# 3. Bundle metadata + icon.
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ ! -f "$OUT/AppIcon.icns" || Resources/make_icon.swift -nt "$OUT/AppIcon.icns" ]]; then
  echo "› drawing icon"
  rm -rf "$OUT/AppIcon.iconset"
  swiftc -O -target "$TARGET" Resources/make_icon.swift -o "$OUT/make_icon"
  "$OUT/make_icon" "$OUT/AppIcon.iconset"
  iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"
fi
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$APP/Contents/Resources/web" && cp -R Resources/web "$APP/Contents/Resources/web"
rm -rf "$APP/Contents/Resources/bin" && cp -R Resources/bin "$APP/Contents/Resources/bin" && chmod +x "$APP/Contents/Resources/bin/"*
sips -s format png -Z 180 "$OUT/AppIcon.icns" --out "$APP/Contents/Resources/web/icon.png" >/dev/null
cp vendor/SwiftTerm/LICENSE "$APP/Contents/Resources/SwiftTerm-LICENSE.txt"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "✓ $APP"

if [[ "${1:-}" == "run" ]]; then
  pkill -x AgentHub 2>/dev/null || true
  open "$APP"
fi
