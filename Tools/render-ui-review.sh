#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="$ROOT_DIR/build/verification/ui-review"
mkdir -p "$OUTPUT_DIR"
find "$OUTPUT_DIR" -maxdepth 1 -type f -name '*.png' -delete

swiftc \
  -swift-version 5 \
  -D SHORTDOCK_UI_REVIEW \
  -target arm64-apple-macosx14.0 \
  -framework AppKit \
  -framework SwiftUI \
  -framework CoreGraphics \
  -framework CoreAudio \
  -framework Network \
  -framework UniformTypeIdentifiers \
  -framework IOKit \
  -framework CoreFoundation \
  "$ROOT_DIR"/Sources/*.swift \
  "$ROOT_DIR/Tools/RenderUIReview.swift" \
  -o "$OUTPUT_DIR/RenderUIReview"

"$OUTPUT_DIR/RenderUIReview" "$OUTPUT_DIR" "$ROOT_DIR"
