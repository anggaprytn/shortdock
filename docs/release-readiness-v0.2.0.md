# ShortDock v0.2.0 release readiness

Audit date: 2026-12-25. The feature freeze is in effect. Sentinel remains deferred until its authenticated health summary API is ready. This audit initiated no production Coolify requests; all polling measurements used fixtures.

## Recommendation

**GO for v0.2.0 publication.** Local Stage 2 and GitHub Actions pass, the signed canonical candidate is version 0.2.0/build 3, and the previous working bundle was preserved. The owner reports manually testing the current application and confirming that existing functionality works. The detailed physical acceptance matrix was not recorded here, and no seven-day endurance test has been performed. ShortDock was not launched or restarted during release preparation.

## Confirmed defects and severity

| Severity | Finding | Result |
| --- | --- | --- |
| Medium | Per-application history requests ran on every 10-second active poll. At 50 applications, the previous audit estimated 442,080 GETs/day. | Fixed with independent active, discovery, and history schedules. The 50-application one-page fixture estimates 23,328 GETs/day. |
| Medium | History only read the first 25 records, with no indication that deeper results were skipped. | Fixed by following `skip`/`take` pages up to a 200-request reconciliation budget. Unfinished apps are marked incomplete and the connection reports stale. |
| Medium | A terminal detail lookup returning 404 changed a tracked deployment to unknown and stopped further confirmation attempts. | Fixed. A 404 remains unknown and pending; later active polls retry the detail lookup. |
| Medium | HTTP 429 responses did not honor `Retry-After`. | Fixed. Retry delay is parsed and shared across the three schedules; absent or invalid headers use a 60-second fallback. |
| Medium | Portable backup and pre-import recovery snapshots omitted Coolify deployment and failure acknowledgment state. | Fixed in the previous audit. Non-secret state is exported and restored; Keychain credentials remain excluded. |
| Medium | The macOS 15 Intel CI SDK did not expose `swapped_count` on its imported VM statistics struct, so the Stage 2 target failed to compile. | Fixed by deriving the same revision-one Mach statistics word count from the preceding stable field. Local Stage 2, x86_64 SDK typecheck, signed build, and GitHub Actions pass. |
| Low | Stage 2 compiled Spotify's metadata AppleScript through the installed app dictionary even when Spotify was absent; the CI runner has no Spotify installation. | Fixed by skipping dictionary compilation when Spotify is unavailable while continuing to verify the script's source fields. GitHub Actions passes without Spotify installed. |

Provider API and physical acceptance risks remain below.

## Coolify polling measurements

The global active endpoint is requested at the configured interval (10 seconds by default). Application discovery and paginated history reconciliation each run every five minutes. A tracked deployment absent from the active list gets an on-demand detail lookup during the active poll. Each active poll looks up at most four pending deployments and rotates through the queue. One fixture request is used for the active list regardless of application count. Each schedule is single-flight; at most one request from each schedule can be in flight per connection. History pages are serialized with a 100 ms gap.

The table compares fixture-verified schedule counts against the previous audit. The optimized numbers assume each application fits in one history page (fewer than 25 rows), no terminal detail lookups, and uninterrupted operation.

| Applications | Previous audit GETs/day | Optimized GETs/day | Reduction |
| ---: | ---: | ---: | ---: |
| 1 | 18,720 | 9,216 | 50.8% |
| 10 | 96,480 | 11,808 | 87.8% |
| 25 | 226,080 | 16,128 | 92.9% |
| 50 | 442,080 | 23,328 | 94.7% |

The estimate is `8,640 active + 288 discovery + 288 × app count` requests/day. If each of 50 applications requires two history pages per reconciliation, the estimate is 37,728/day. The 200 history-request budget gives a ceiling of 66,528/day before terminal lookups. A maximum of four terminal lookups per active cycle adds at most 34,560 GETs/day in the extreme case where four deployments remain pending every cycle. An active deployment that remains listed adds no application-specific request. A missing tracked deployment remains unknown after a 404 and is retried through the rotated queue.

The one-application mock returned 28,422 bytes across one discovery, one active, and one history GET. The fixture included 27,800 bytes of synthetic logs and configuration snapshots the decoder ignores. This measures fixture bytes, not production payloads. Coolify documents no field projection for these endpoints, so those unused response bytes still cross the network.

| Validation | Measured result | Scope |
| --- | ---: | --- |
| Active detection | 10.8–13.8 ms | Four fixture runs with accelerated schedules and an 8 ms request delay. |
| Historical terminal detection | 21.5–22.1 ms | Four fixture runs with accelerated schedules; after fixture discovery. |
| Peak concurrent GETs | 2 observed; code bound 3 | Independent schedules; one request per schedule. |
| History request burst | 1 concurrent | Serialized pagination fixture. |
| Pagination beyond the first page | 2 GETs found a terminal failure at offset 25 | 30-row fixture with an explicit `skip=25` response. |
| Budget behavior | 200 GETs; all unfinished applications marked incomplete | 50-app fixture with 500 advertised rows per app. |
| Duplicate notification state | 1 failure after active and repeated history observations | Same deployment UUID across both paths. |
| 429 handling | `Retry-After: 17` parsed as 17 seconds | Fixture response. |
| Disconnect/reconnect/outage | Passed | Local fixture; polling stops, resumes immediately, and recovers after 503. |
| Unchanged LCD output | 1 frame across 10 polls | Render fingerprint deduplication fixture. |
| Coolify persistence | 3.19–7.28 ms wall / 3.01–3.99 ms CPU per save | Four local atomic saves of a 341-deployment fixture. |

These request counts and timings come from fixtures and schedule arithmetic, not production Coolify traffic. Active deployments are detected on the configured cadence. A deployment that starts and finishes between active polls can be discovered later by historical reconciliation: typically within one five-minute history interval for an existing app, and within up to five minutes of application discovery plus scan time for a newly added app. The page budget and API ordering limits below are detection gaps, not proof of complete history.

## API limitations and operational risks

- Coolify does not document stable history ordering or retention. Offset pages can shift while a scan is running.
- A scan that reaches 200 history GETs reports incomplete and stale. The next scan starts from offset zero, so records deeper than that budget may remain undiscovered.
- Pruned records and terminal records without useful creation timestamps can prevent notification classification. Unrecognized status strings remain unknown.
- A tracked deployment detail 404 is retried but remains unknown until a terminal status is returned. Four detail lookups are allowed per active poll, in rotating order.
- Request payloads include logs/configuration snapshots with no documented field projection. Use a read-only token.
- A history run with many slow pages can take longer than five minutes. It never overlaps another history run; active polling remains separate. Each request is limited by the existing eight-second request timeout.
- ShortDock cannot confirm successful physical LCD delivery because the N3 protocol does not acknowledge output reports.
- GitHub Actions reports that `actions/checkout@v4` targets Node.js 20 while the runner forces Node.js 24. The workflow passes; update the action in routine maintenance.

Outages back off exponentially up to five minutes. A 429 response applies `Retry-After` as a shared cooldown, with a 60-second fallback. Reconnection starts active polling and application discovery immediately. Changes to the discovered app set trigger an immediate history pass.

## Resource efficiency

The active page shares one provider instance per source key. Coolify is shared by connection ID. Coolify's three tasks stop on device disconnect, and the other Live Tile monitors stop with the device. Agent Radar's local Herdr Core subscription remains active while the app runs if any page uses it.

| Provider | Trigger/cadence | Work and limits |
| --- | --- | --- |
| Agent Radar | Local event stream | Unix socket subscription; remains active while disconnected if configured. |
| Tokens Today | 60 seconds | Up to 1,440 Tokscale subprocesses/day while active. |
| Network | 1-second throughput, 15-second latency | Up to 86,400 local samples and 5,760 TCP probes/day. Four Stage 2 runs measured 0.156–0.177 ms wall/sample and 15.611–17.726 ms process CPU per 100 samples. |
| System Stats | 2 seconds; disk every 60 seconds | Up to 43,200 native samples/day; Stage 2 measured 0.004 ms per native sample. |
| Spotify Now Playing | 2.5 seconds while active | AppleScript metadata reads; album art is requested only on an uncached cover URL. |
| Coolify Deployments | Configured active interval; discovery/history every five minutes | Counts above; bounded history pagination and up to four rotating on-demand detail lookups per active poll. |
| Custom Live Tiles | 10–3,600 seconds; default 60 | One subprocess per refresh, global limit of two local commands. User-authored commands may perform their own network work. |

Spotify source artwork is held in a 16-entry/8 MiB in-memory LRU; rendered frames are capped at 24 entries/384 KiB; failed-artwork retry records are capped at 32. These are implementation bounds. The test harness did not inspect private live-process cache occupancy. Custom Live Tile command fixtures took 27.74–34.74 ms per refresh across runs; unchanged Coolify render fixtures produced one LCD fingerprint across ten polls.

The previous read-only process sample on a static-art page showed about 0.59 seconds cumulative CPU over 10 seconds and 29.6–63.2 MiB RSS. That sample did not attribute work to providers and did not cover all providers active together. No live subprocess or production network tracing was performed for this change.

## Configuration durability and artwork

A fresh pre-build backup was made in isolated local storage. The complete ShortDock Application Support tree and preference file were hash-verified (563 support entries; 601,254,607 copied bytes including preferences). The previous canonical bundle was also preserved and signature-verified before the new v0.2.0/build 3 bundle was prepared. No restore or cleanup was performed. Keychain contents are not part of the backup.

No active configuration or artwork was restored or overwritten. Provider state can continue changing while the application is running; the backup is a hash-verified point-in-time copy. Keychain credentials were excluded.

The active profile has 48 artwork files: 18 referenced files (10.7 MB), 30 unreferenced files (43.9 MB), and zero missing references. Ten automatic profile snapshots occupy about 546 MB and include copies of profile artwork. Existing artwork was left untouched. Portable backup/restore fixtures cover all profiles and pages, key and rotary mappings, artwork and Live Tile settings, non-secret connections, preferences, Coolify failure acknowledgment state, corruption refusal, and credential exclusion.

## Automated validation

`Tools/verify-stage2.sh` passed after the final source changes. It covered schedule separation, request estimates, pagination and request budget, terminal state confirmation, baseline suppression, duplicate failure prevention, failure acknowledgment persistence, 429 retry delay, outage/reconnect, disconnected pause, unchanged LCD fingerprints, rapid input/page behavior, concurrent providers, overlays, network recovery, and canonical preview orientation. The new Mach statistics count also passed an x86_64 SDK typecheck. The canonical bundle passed deep strict code-signature verification, and `plutil -lint Resources/Info.plist` passed.

The release build script also produced an ad-hoc development bundle; deep strict signature verification and `plutil -lint` passed. GitHub Actions [run 51670227601](https://github.com/anggaprytn/shortdock/actions/runs/51670227601) passed patch formatting, Stage 2 reliability checks, and the app build on macOS 15 Intel. The new bundles were not launched, and ShortDock was not restarted. A gitleaks scan of the 2.43 MB tracked release tree found no leaks, and a source/document scan found no absolute user paths or local account identifiers. README links resolve, and the three protocol-reference URLs returned HTTP 200. The replacement hero is 2,298 × 1,728 pixels at 462,941 bytes, down from 1,282,606 bytes at the same dimensions; visual review found no noticeable degradation or visible credentials, endpoints, or personal paths.

Fixture validation does not exercise the production Coolify API, physical USB timing, N3 rendering, or sustained daily use.

### Manual physical acceptance

The owner reports that the current application was manually tested and existing functionality worked. That manual test preceded the final SDK portability fix; no physical retest of the rebuilt bundle is claimed. This report does not claim a specific unrecorded test matrix. Lower-button and rotary protocol codes remain unverified on this unit, LCD output has no device acknowledgement, and seven-day endurance testing has not occurred.

## v0.2.0 changelog

See the verified release summary in [CHANGELOG.md](../CHANGELOG.md). No Sentinel or Notify integration is included.
