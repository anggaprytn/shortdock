#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="$ROOT_DIR/build/verification/ui-review"
mkdir -p "$OUTPUT_DIR"

swiftc \
  -swift-version 5 \
  -D SHORTDOCK_UI_REVIEW \
  -target arm64-apple-macosx14.0 \
  -framework AppKit \
  -framework SwiftUI \
  -framework UniformTypeIdentifiers \
  -framework IOKit \
  -framework CoreFoundation \
  "$ROOT_DIR"/Sources/*.swift \
  "$ROOT_DIR/Tools/RenderUIReview.swift" \
  -o "$OUTPUT_DIR/RenderUIReview"

"$OUTPUT_DIR/RenderUIReview" "$OUTPUT_DIR" "$ROOT_DIR"
