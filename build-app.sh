#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="${1:-$HOME/Applications/ShortDock.app}"
if [[ "$APP_PATH" != /* ]]; then
  APP_PATH="$ROOT_DIR/$APP_PATH"
fi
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
  -framework ImageIO \
  -framework CoreAudio \
  -framework Network \
  -framework IOKit \
  -framework CoreFoundation \
  -framework UniformTypeIdentifiers \
  -framework Security \
  "$ROOT_DIR"/Sources/*.swift \
  -o "$CONTENTS/MacOS/ShortDock"

SIGNING_IDENTITY="${SHORTDOCK_SIGNING_IDENTITY:-}"
if [[ -z "$SIGNING_IDENTITY" ]]; then
  case "$APP_PATH" in
    "$ROOT_DIR"/build/*)
      SIGNING_IDENTITY="-"
      ;;
    *)
      SIGNING_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F '"' '/Apple Development:/ { print $2; exit }')"
      if [[ -z "$SIGNING_IDENTITY" ]]; then
        printf 'No valid Apple Development identity was found. Set SHORTDOCK_SIGNING_IDENTITY, or build an ad-hoc copy under %s/build.\n' "$ROOT_DIR" >&2
        exit 1
      fi
      ;;
  esac
fi

if [[ "$SIGNING_IDENTITY" == "-" ]]; then
  case "$APP_PATH" in
    "$ROOT_DIR"/build/*) ;;
    *)
      printf 'Ad-hoc signing is limited to temporary bundles under %s/build.\n' "$ROOT_DIR" >&2
      exit 1
      ;;
  esac
else
  if ! security find-identity -v -p codesigning 2>/dev/null | awk -v identity="$SIGNING_IDENTITY" 'index($0, identity) > 0 { found = 1 } END { exit !found }'; then
    printf 'The configured signing identity is unavailable. Install it or set SHORTDOCK_SIGNING_IDENTITY to a valid local Apple Development identity.\n' >&2
    exit 1
  fi
fi

codesign --force --sign "$SIGNING_IDENTITY" "$APP_PATH"
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
  printf 'Signed ad-hoc for a temporary build artifact.\n'
else
  printf 'Signed with the configured stable Apple Development identity.\n'
fi
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
printf 'Built %s\n' "$APP_PATH"
