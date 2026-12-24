# ShortDock v0.2.0 release readiness

Audit date: 2026-12-25. Sentinel integration is deferred until its authenticated health summary API is ready. No production Coolify request was made during this audit.

## Recommendation

**NO-GO for release approval until physical acceptance and daily-use testing pass.** Stage 2 checks pass and the signed local candidate is prepared. The N3 hardware path, physical input latency, and device-rendered LCD output still need user acceptance.

The signed candidate is installed at `~/Applications/ShortDock.app` as version 0.2.0, build 2. The previous bundle is preserved at `~/Applications/ShortDock.app.previous-ReleaseAudit-20261225` and in the release-audit backup folder. The existing ShortDock process was left running and was not restarted; it does not load the new candidate code until you start it yourself later.

## Confirmed defects and changes

| Severity | Finding | Result |
| --- | --- | --- |
| Medium | Portable backups and pre-import recovery snapshots omitted `CoolifyDeployments.json`, losing tracked failures and acknowledgments on restore. | Fixed. The non-secret state is exported, integrity checked, previewed, restored, and included in the pre-import snapshot. Keychain credentials remain excluded. |
| Low | Every 10-second Coolify poll repeated application discovery even though the application list rarely changes. | Fixed. Discovery now refreshes every 60 seconds; active and history polling continue at the configured interval. |

No additional code defect was confirmed by Stage 2 checks. The provider/API and physical acceptance risks below remain.

## Coolify polling audit

The collector uses one global active-deployment request, one recent-history request per known application, and application discovery on cache refresh. A previously active deployment absent from both lists gets one explicit detail lookup, so a successful cycle is `2 + N + D` GETs on discovery refresh and `1 + N + D` on cached cycles. `N` is known applications; `D` is tracked active deployments missing from the active and history lists. History requests are capped at four concurrent requests; detail lookups are sequential.

At the default 10-second interval, fixture-tested base volume is:

| Applications | Before: GETs/poll | After: GETs/poll | Before: GETs/day | After: GETs/day |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 3 initial | 2 cached | 25,920 | 18,720 |
| 10 | 12 initial | 11 cached | 103,680 | 96,480 |
| 25 | 27 initial | 26 cached | 233,280 | 226,080 |
| 50 | 52 initial | 51 cached | 449,280 | 442,080 |

Daily estimates assume 8,640 polling cycles and 1,440 discovery refreshes, with no terminal detail lookups. This saves 7,200 discovery requests/day per connection. Percent savings decline as application count rises because the per-application history checks remain in place for fast terminal-failure detection.

The mock fixture returned 28,422 bytes for a one-application initial poll and 28,288 bytes when discovery was cached. It included 27,800 bytes of synthetic `logs` and configuration snapshot data that the DTO ignores. These are measured fixture sizes, not production response sizes. Coolify documents no field projection for these endpoints, and the client buffers the complete JSON response before decoding. A read-only token is still important to limit sensitive response fields.

Idle deployments continue to receive active and history checks. During active deployments the same checks continue, and a missing tracked deployment gets a detail lookup to confirm its terminal status. A disappearance is never inferred as success; `404` becomes visible unknown state. On outage, the first retry waits the configured interval, then backs off exponentially to five minutes. Reconnection starts a fresh poll immediately and reuses cached discovery until expiry. A stale application UUID returning `404` triggers a discovery refresh and a same-poll retry.

The discovery cache adds up to 60 seconds before a newly added application enters per-application history checks. A fast terminal deployment can still be found by the first history request after discovery if it remains in the endpoint's first 25 records. It may be missed if it falls outside that page or history has been pruned before discovery refresh and it did not overlap a global active-list poll. Known applications keep their 10-second history checks. The API also does not promise history ordering or retention; records outside the first 25, missing creation times, or pruned history remain possible gaps.

## Runtime efficiency

Providers are shared by identical active-page source keys. Normal Live Tiles stop on device disconnect; Coolify is shared by connection ID across profile pages and also stops on disconnect. Provider collection runs off the main actor with at most two local commands in flight, while HID writes use a separate serial queue. The input callback delivers directly on the main run loop. Unchanged provider frames are fingerprinted before LCD upload; the Coolify fixture produced no additional bitmap fingerprint changes across ten unchanged polls.

| Provider | Cadence or trigger | Measured/derived work |
| --- | --- | --- |
| Agent Radar | Local Herdr Core event stream; no periodic provider poll | Uses a Unix socket. It remains subscribed while ShortDock runs if any profile page has Agent Radar configured, including while the device is disconnected. This is the one continuing provider activity in that state. |
| Tokens Today | 60 seconds | One Tokscale subprocess per active refresh; up to 1,440/day. |
| Network | Throughput every 1 second; TCP latency every 15 seconds | Up to 86,400 local samples and 5,760 TCP probes/day while active. Stage 2 measured 0.257 ms wall time and 0.215 ms process CPU per fixture sample. |
| System Stats | Every 2 seconds; disk capacity every 60 seconds | Up to 43,200 samples/day. Stage 2 measured 0.004 ms per native sample. |
| Spotify Now Playing | Every 2.5 seconds while the Spotify tile is active | Up to 34,560 AppleScript reads/day while Spotify is running. Artwork downloads are only attempted for an uncached cover URL; artwork download failures retry after 20 seconds. |
| Coolify Deployments | Configured interval; default 10 seconds | Request counts above; active and history checks remain on every poll. |
| Custom Live Tiles | Configurable 10–3,600 seconds; default 60 | One bounded subprocess per refresh, with a global limit of two local commands. User-authored commands can perform their own network work. |

Artwork caches are bounded: Spotify source artwork is capped at 16 entries/8 MiB, rendered Spotify frames at 24 entries/384 KiB, and failed-artwork retry entries at 32. The Stage 2 process peak was 24.4 MiB; this is the test harness, not a live app memory measurement.

The already-running ShortDock process was sampled read-only for 10 seconds on its saved static-art page: cumulative CPU time rose about 0.59 seconds (~5.9% of one CPU over that interval); RSS ranged from 29.6 to 63.2 MiB across samples. That observation is not attributable to a specific provider and does not measure a page with all providers active. No subprocess or network tracing was performed against the running instance.

Before/after Stage 2 fixture results:

| Measurement | Before | After | Notes |
| --- | ---: | ---: | --- |
| Coolify fixture GETs | 3/poll | 3 initial, then 2 cached | Application count: 1. |
| Coolify fixture wall time | 17.52 ms | 14.73 ms on cached recovery poll | Mock transport; includes 5 ms per request fixture delay. |
| Coolify fixture response bytes | Not captured | 28,422 initial; 28,288 cached | Includes synthetic unused logs/configuration data. |
| Coolify state save, 341 deployments | Not captured | 3.12 ms wall, 2.96 ms CPU per atomic save | Temporary-directory fixture; state persistence remains synchronous. |
| Stage 2 harness peak RSS | 24.1 MiB | 22.5 MiB | Run-to-run variance; test-process measurement only. |
| Network 100-sample review | 0.308 ms wall/sample, 22.0 ms CPU total | 0.221 ms wall/sample, 19.4 ms CPU total | Native fixture; no code change in the sampler. |
| System Stats native sample | 0.006 ms/sample | 0.004 ms/sample | No code change in the sampler. |
| Local Live Tile subprocess fixture | 29.93 ms/refresh | 29.39 ms/refresh | Timing varies by run; no subprocess code change. |
| 64 × 64 Live Tile render | 0.17 ms/frame | 0.14 ms/frame | Timing varies by run; no renderer change in this audit. |

The current profile has one saved profile, three pages, 18 page-level action mappings, nine rotary mappings, six non-static tile displays, one provider connection, 341 tracked Coolify deployments, zero unacknowledged Coolify failures, and 11 Agent Radar sessions. No credentials are stored in the connection JSON.

## Configuration durability and artwork

Before source changes, the complete `Application Support/ShortDock` tree and `local.shortdock.app.plist` were copied to `~/Library/Application Support/ShortDock-ManualBackups/ReleaseAudit-20261225`. The copy contains 563 files and 574 MiB. Source and copy SHA-256 manifests matched; the preference plist matched byte-for-byte. Keychain contents were not copied. The active configuration still matches the verified backup after the audit.

The active profile contains 48 artwork files: 18 referenced files totaling 10.7 MB, 30 unreferenced files totaling 43.9 MB, and zero missing references. No files were deleted. The ten rotating automatic profile snapshots each occupy about 54.6 MB, together about 546 MB; they copy the profile artwork on configuration saves. This explains most support-folder usage and is bounded by the existing ten-snapshot limit.

Portable backup and restore checks used isolated temporary directories and covered every profile/page, per-page actions and Live Tile settings, rotary mappings, artwork references, provider connection configuration, preferences, Coolify failure acknowledgment state, pre-import recovery snapshots, corruption refusal, and credential exclusion. No restore was run against the active configuration.

## Reliability regression

Automated results: `Tools/verify-stage2.sh` passed; the v0.2.0 build passed strict deep code-signature verification; and `plutil -lint Resources/Info.plist` passed. Stage 2 validated rapid page transition supersession, rotary parsing and volume math, concurrent provider refresh limits, Spotify and volume overlay state, Coolify failure priority and acknowledgment persistence, disconnect/reconnect provider lifecycle, network recovery, image orientation through the canonical JPEG pipeline, and profile/Coolify configuration corruption handling. The tests are local fixtures; they do not verify USB timing, the N3's physical rendering, or behavior against the production Coolify API.

### Manual physical acceptance checklist

- Verify preview and all six physical LCD keys have the same orientation.
- Switch pages rapidly while turning and pressing each rotary control; confirm the latest page wins and no action is dropped.
- Exercise Spotify next/previous and volume overlays, then confirm an unacknowledged Coolify failure keeps priority until acknowledged.
- Disconnect and reconnect the N3 during provider activity; confirm stale status, prompt resync, and restored page artwork.
- Test network loss and recovery with the actual configured probe host.
- Confirm a Coolify terminal failure, success, cancellation, and unknown status each behave as expected without treating disappearance as success.
- Leave the device in normal daily use and check CPU, memory, and artwork persistence before approving release.

## Remaining risks and proposed changelog

- Coolify's API has no documented response field projection, pagination ordering guarantee, or history retention guarantee. `take=25` and the 60-second discovery cache leave the detection gaps described above.
- ShortDock cannot confirm that the N3 rendered a successful HID write; the device protocol does not acknowledge output reports.
- Spotify metadata polling uses AppleScript while the Spotify tile is active. A live connected Spotify session was not exercised by Stage 2.
- Agent Radar keeps its local event subscription while the physical device is disconnected if configured in any page.
- Physical N3 input, LCD orientation, reconnect behavior, and sustained daily use remain unverified by this audit.

Proposed v0.2.0 changelog:

- Add three-page profiles, rotary presets, System Volume feedback, and versioned page synchronization.
- Add shared System Stats, Network, Tokens Today, Spotify Now Playing, Agent Radar, Custom, and Coolify Live Tiles.
- Add portable profile/artwork backup and restore, rotating recovery snapshots, and persisted Coolify failure acknowledgment state.
- Improve N3 LCD orientation handling and serialize versioned HID artwork writes.
- Reduce repeated Coolify application discovery requests while retaining active/history polling and explicit terminal confirmation.
- Defer Sentinel integration until its authenticated health summary API is ready.
