# Changelog

## 0.3.2 · Agent Radar Reliability — 2026-12-29

- Project current Agent Radar state from Herdr Core snapshots and lifecycle events, so a recovered session reflects its latest status and stale or removed sessions leave the live display.
- Keep current blocked and failed sessions visible ahead of working agents; historical failures no longer occupy live radar slots.
- Persist status history separately from the current projection and keep completed-session feedback temporary.

## 0.3.1 · Contextual Overlay Reliability — 2026-12-29

- Keep global Coolify deployment feedback temporary: verified success and failure outcomes expire automatically, active deployments remain visible, and the latest configured artwork returns without another poll.
- Keep historical failure records in Activity without replaying persisted failures after upgrade.
- Show the same active global overlay in the software preview and on the configured LCD key.

## 0.3.0 · Contextual Intelligence — 2026-12-26

- Add native Analog Clock and Calendar Dial artwork using the local macOS time, date, and timezone.
- Add global Coolify deployment awareness across pages, with failure and active-state priority, configurable success feedback, and automatic restoration of the latest configured artwork.
- Keep each LCD key's Action independent from its Display, including when deployment feedback is acknowledged.

## 0.2.0 · Ambient Intelligence — 2026-12-25

- Add three-page profiles with independent action and display configuration, rotary controls, and versioned LCD synchronization.
- Add adaptive Live Tiles for Agent Radar, Tokscale daily AI usage, native system stats, network telemetry, Spotify Now Playing, custom commands, and Coolify deployments.
- Add Spotify track-change artwork and system-volume feedback, plus persistent Coolify lifecycle and failure notifications.
- Add atomic configuration writes, recovery snapshots, and portable profile, artwork, and settings backup and restore; keep external API credentials in macOS Keychain and out of backups.
- Improve LCD orientation consistency, frame deduplication, page transitions, and serialized HID output.
- Reduce Coolify polling with independent active, discovery, and historical reconciliation schedules, explicit terminal confirmation, pagination budgets, and rate-limit handling.

## 0.1.0 — 2026-12-23

- Initial source release for the Mirabox Stream Dock N3 family.
- Add local profiles, six LCD keys, image and text art, brightness, and Mac actions.
- Add menu bar runtime, reconnect handling, and bounded, cancellable shell execution.
- Document hardware capabilities that still need physical verification.
