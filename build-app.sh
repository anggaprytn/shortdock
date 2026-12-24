#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="${1:-$ROOT_DIR/dist/ShortDock.app}"
CONTENTS="$APP_PATH/Contents"

mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

swiftc \
  -swift-version 5 \
  -target arm64-apple-macosx14.0 \
  -framework AppKit \
  -framework SwiftUI \
  -framework CoreGraphics \
  -framework CoreAudio \
  -framework IOKit \
  -framework CoreFoundation \
  -framework UniformTypeIdentifiers \
  "$ROOT_DIR"/Sources/*.swift \
  -o "$CONTENTS/MacOS/ShortDock"

codesign --force --sign - "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
printf 'Built %s\n' "$APP_PATH"
