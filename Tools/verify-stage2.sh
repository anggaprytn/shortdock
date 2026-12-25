#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="$ROOT_DIR/build/verification"
HOST_ARCH="$(uname -m)"
mkdir -p "$OUTPUT_DIR"

swiftc \
  -swift-version 5 \
  -parse-as-library \
  -target "${HOST_ARCH}-apple-macosx14.0" \
  -framework AppKit \
  -framework Combine \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework CoreAudio \
  -framework Network \
  -framework ApplicationServices \
  -framework Security \
  "$ROOT_DIR/Sources/Models.swift" \
  "$ROOT_DIR/Sources/ExternalConnections.swift" \
  "$ROOT_DIR/Sources/CoolifyDeploymentRadar.swift" \
  "$ROOT_DIR/Sources/ConfigurationStore.swift" \
  "$ROOT_DIR/Sources/PortableBackup.swift" \
  "$ROOT_DIR/Sources/AgentRadar.swift" \
  "$ROOT_DIR/Sources/LCDPageTransition.swift" \
  "$ROOT_DIR/Sources/LCDArtworkPipeline.swift" \
  "$ROOT_DIR/Sources/AnalogClock.swift" \
  "$ROOT_DIR/Sources/CalendarDial.swift" \
  "$ROOT_DIR/Sources/LiveTiles.swift" \
  "$ROOT_DIR/Sources/SystemStats.swift" \
  "$ROOT_DIR/Sources/NetworkLiveTile.swift" \
  "$ROOT_DIR/Sources/HIDInputParser.swift" \
  "$ROOT_DIR/Sources/SystemVolumeFeedback.swift" \
  "$ROOT_DIR/Sources/SpotifyNowPlaying.swift" \
  "$ROOT_DIR/Sources/InputPermissionStatus.swift" \
  "$ROOT_DIR/Sources/KeyArtRenderer.swift" \
  "$ROOT_DIR/Sources/ShellCommandRunner.swift" \
  "$ROOT_DIR/Sources/MacroRunner.swift" \
  "$ROOT_DIR/Tests/Stage2Checks.swift" \
  -o "$OUTPUT_DIR/ShortDockStage2Checks"

SHORTDOCK_ANALOG_CLOCK_OUTPUT="${SHORTDOCK_ANALOG_CLOCK_OUTPUT:-$OUTPUT_DIR/analog-clock}" \
SHORTDOCK_CALENDAR_DIAL_OUTPUT="${SHORTDOCK_CALENDAR_DIAL_OUTPUT:-$OUTPUT_DIR/calendar-dial}" \
  "$OUTPUT_DIR/ShortDockStage2Checks"
