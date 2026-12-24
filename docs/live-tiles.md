# Custom Live Tile contract

A custom tile is a local command that prints one JSON object to standard output. The contract is independent of the Stream Dock hardware:

```json
{
  "version": 1,
  "value": "42%",
  "label": "memory",
  "status": "normal"
}
```

`version` and a single-line string `value` of at most 10 characters are required. `label` is optional and limited to 15 single-line characters. `status` is optional. Status values are `normal`, `warning`, `critical`, and `error`; only these values receive a semantic color marker. Extra JSON fields are ignored.

ShortDock starts a command only after the user selects Custom Live Tile and tests or saves a command. It runs through `/bin/zsh -lc` as the signed-in macOS user. Automatic refreshes run only while the configured page is active and the N3 is connected. The Test command button is an explicit one-time run and works without a connected device.

Each run stops after 8 seconds, accepts at most 4 KB of combined standard output and error, and runs inside its own process group so obsolete work and child processes can be terminated. A command may contain at most 4,096 characters. Refresh intervals are limited to 10 seconds through one hour. At most two Live Tile commands run at once; repeated refreshes of the same source do not overlap. A failure shows unavailable before the first valid result, or retains the last result as stale.

## macOS memory free

`memory_pressure -Q` reports the system-wide free-memory percentage. This example marks low free memory as warning or critical:

```sh
free=$(memory_pressure -Q | awk -F': ' '/System-wide memory free percentage:/ {gsub("%", "", $2); print $2; exit}')
case "$free" in ''|*[!0-9]*) exit 1;; esac
if [ "$free" -le 10 ]; then tile_status=critical; elif [ "$free" -le 20 ]; then tile_status=warning; else tile_status=normal; fi
printf '{"version":1,"value":"%s%%","label":"mem free","status":"%s"}\n' "$free" "$tile_status"
```

## Local disk utilization

This example reports the Data volume's used percentage and marks high utilization:

```sh
used=$(df -P /System/Volumes/Data | awk 'NR == 2 {gsub("%", "", $5); print $5}')
case "$used" in ''|*[!0-9]*) exit 1;; esac
if [ "$used" -ge 95 ]; then tile_status=critical; elif [ "$used" -ge 80 ]; then tile_status=warning; else tile_status=normal; fi
printf '{"version":1,"value":"%s%%","label":"disk used","status":"%s"}\n' "$used" "$tile_status"
```

## Deterministic fixture

Use this when checking the display layout without relying on system readings:

```sh
printf '%s\n' '{"version":1,"value":"42%","label":"fixture","status":"normal"}'
```

Tokens Today remains a specialized Tokscale provider. It shares the Live Tile state, 64 × 64 renderer, page gating, frame deduplication, and HID orientation path, while preserving Tokscale's local daily aggregation and executable discovery.

## System Stats

System Stats uses native macOS Mach counters and does not launch Stats.app, shell commands, or subprocesses. CPU utilization comes from deltas between successive aggregate user, system, idle, and nice tick counters. RAM utilization is based on active, inactive, speculative, wired, and compressed pages, minus purgeable and file-backed pages, relative to `hw.memsize`. This estimates memory in use after reclaimable cache; it is not the kernel's actual memory-pressure level.

The SSD percentage is `(total blocks - blocks available to unprivileged processes) / total blocks` from `statfs` on `/System/Volumes/Data`. This defines the primary storage volume as macOS's writable Data volume and includes capacity reserved from ordinary user processes as unavailable. APFS shared-container behavior and volume quotas are reflected by the mounted volume's `statfs` values. CPU and RAM update every 2 seconds, while storage capacity updates every 60 seconds. A single shared sampler serves all System Stats keys on the active page.

Each key stores its own metric selection, warning and critical thresholds, and semantic colors. The default output is monochrome and displays CPU, RAM, and SSD vertically on a pure black 64 × 64 frame. System Stats uses the common Live Tile stale and unavailable states, render fingerprint deduplication, page transition gate, JPEG orientation correction, and HID output queue.
