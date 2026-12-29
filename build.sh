#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
out="$PWD/build/Codex Touch Bar.app"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp Info.plist "$out/Contents/Info.plist"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun --sdk macosx clang -O2 -fobjc-arc -fblocks -Wall -Wextra \
  -isysroot "$sdk" -mmacosx-version-min=13.0 \
  Sources/*.m \
  -framework AppKit -framework ApplicationServices -framework AVFoundation \
  -framework AudioToolbox -framework CoreAudio -framework CoreGraphics \
  -framework IOKit -framework QuartzCore -framework Carbon -lsqlite3 \
  -o "$out/Contents/MacOS/CodexTouchBar"
identity="${CODE_SIGN_IDENTITY:--}"
codesign --force --sign "$identity" --entitlements Resources/Entitlements.plist --options runtime --timestamp=none "$out"
codesign --verify --strict --verbose=2 "$out"
echo "$out"
